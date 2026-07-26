import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge, Timer


META_FIELDS = [
    ("meta_valid", 1),
    ("meta_parse_error", 1),
    ("meta_eth_is_ipv4", 1),
    ("meta_ip_is_udp", 1),
    ("meta_dst_mac", 48),
    ("meta_src_mac", 48),
    ("meta_eth_type", 16),
    ("meta_frame_length", 16),
    ("meta_src_ip", 32),
    ("meta_dst_ip", 32),
    ("meta_src_port", 16),
    ("meta_dst_port", 16),
    ("meta_udp_length", 16),
    ("meta_rule_match", 1),
    ("meta_rule_id", 8),
    ("meta_drop", 1),
    ("meta_ingress_ts", 32),
]


def encode_packet_meta(meta):
    value = 0

    for name, width in META_FIELDS:
        value = (value << width) | (int(meta.get(name, 0)) & ((1 << width) - 1))

    return value


def make_meta(*, is_ipv4=True, is_udp=True, parse_error=False, udp_length=26):
    return encode_packet_meta(
        {
            "meta_parse_error": int(parse_error),
            "meta_eth_is_ipv4": int(is_ipv4),
            "meta_ip_is_udp": int(is_udp),
            "meta_eth_type": 0x0800,
            "meta_udp_length": udp_length,
            "meta_ingress_ts": 0x12345678,
        }
    )


async def reset_dut(dut):
    dut.rst.value = 1
    dut.s_axis_tdata.value = 0
    dut.s_axis_tvalid.value = 0
    dut.s_axis_tlast.value = 0
    dut.s_axis_tuser.value = 0
    dut.m_axis_tready.value = 1
    dut.packet_meta_in.value = make_meta()

    for _ in range(3):
        await RisingEdge(dut.clk)

    dut.rst.value = 0
    await RisingEdge(dut.clk)


async def send_frame(dut, frame, *, tuser_last=0):
    for index, byte in enumerate(frame):
        dut.s_axis_tdata.value = byte
        dut.s_axis_tvalid.value = 1
        dut.s_axis_tlast.value = int(index == len(frame) - 1)
        dut.s_axis_tuser.value = int(tuser_last and index == len(frame) - 1)

        while True:
            await RisingEdge(dut.clk)
            if int(dut.s_axis_tready.value):
                break

    dut.s_axis_tvalid.value = 0
    dut.s_axis_tlast.value = 0
    dut.s_axis_tuser.value = 0


async def collect_payload(dut, expected_len, *, timeout_cycles=300):
    data = []
    last_seen = False
    user_seen = 0

    for _ in range(timeout_cycles):
        await RisingEdge(dut.clk)
        if int(dut.m_axis_tvalid.value) and int(dut.m_axis_tready.value):
            data.append(int(dut.m_axis_tdata.value))
            user_seen |= int(dut.m_axis_tuser.value)
            if int(dut.m_axis_tlast.value):
                last_seen = True
                break

    assert len(data) == expected_len, f"expected {expected_len} payload bytes, got {len(data)}"
    if expected_len:
        assert last_seen, "payload stream did not assert tlast"
    return data, user_seen


@cocotb.test()
async def extracts_udp_payload(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    frame = bytearray(range(80))
    dut.packet_meta_in.value = make_meta(udp_length=26)

    send_task = cocotb.start_soon(send_frame(dut, frame))
    payload, user = await collect_payload(dut, 18)
    await send_task

    assert payload == list(frame[42:60])
    assert user == 0


@cocotb.test()
async def suppresses_zero_payload_and_non_udp(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    frame = bytearray(range(64))

    dut.packet_meta_in.value = make_meta(udp_length=8)
    await send_frame(dut, frame)
    await Timer(20, unit="ns")
    assert int(dut.m_axis_tvalid.value) == 0

    dut.packet_meta_in.value = make_meta(is_udp=False, udp_length=26)
    await send_frame(dut, frame)
    await Timer(20, unit="ns")
    assert int(dut.m_axis_tvalid.value) == 0


@cocotb.test()
async def obeys_payload_backpressure(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    frame = bytearray(((0x80 + index) & 0xFF) for index in range(96))
    dut.packet_meta_in.value = make_meta(udp_length=34)

    async def ready_driver():
        rng = random.Random(123)
        while True:
            dut.m_axis_tready.value = 1 if rng.randrange(3) else 0
            await RisingEdge(dut.clk)

    cocotb.start_soon(ready_driver())
    send_task = cocotb.start_soon(send_frame(dut, frame))
    payload, _ = await collect_payload(dut, 26, timeout_cycles=500)
    await send_task

    assert payload == list(frame[42:68])


@cocotb.test()
async def ends_payload_on_truncated_frame(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    frame = bytearray(range(50))
    dut.packet_meta_in.value = make_meta(udp_length=26)

    send_task = cocotb.start_soon(send_frame(dut, frame, tuser_last=1))
    payload, user = await collect_payload(dut, 8)
    await send_task

    assert payload == list(frame[42:50])
    assert user == 1

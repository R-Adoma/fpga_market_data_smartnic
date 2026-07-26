import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge


PACKET_META_FIELDS = [
    ("meta_valid", 1),
    ("meta_parse_error", 1),
    ("meta_heartbeat", 1),
    ("meta_end_session", 1),
    ("meta_session", 80),
    ("meta_first_seq", 64),
    ("meta_next_seq", 64),
    ("meta_msg_count", 16),
    ("meta_messages_emitted", 16),
]

MSG_META_FIELDS = [
    ("meta_valid", 1),
    ("meta_session", 80),
    ("meta_msg_seq", 64),
    ("meta_msg_index", 16),
    ("meta_msg_length", 16),
]


def _decode(value, fields):
    value = int(value)
    shift = sum(width for _, width in fields)
    decoded = {}

    for name, width in fields:
        shift -= width
        decoded[name] = (value >> shift) & ((1 << width) - 1)

    return decoded


def decode_packet_meta(dut):
    return _decode(dut.packet_meta_out.value, PACKET_META_FIELDS)


def decode_msg_meta(dut):
    return _decode(dut.msg_meta_out.value, MSG_META_FIELDS)


def session_int(session):
    return int.from_bytes(session, "big")


def make_mold_payload(session=b"TESTSESS01", seq=1, messages=None, count=None):
    messages = [] if messages is None else messages
    if count is None:
        count = len(messages)

    payload = bytearray()
    payload += session
    payload += int(seq).to_bytes(8, "big")
    payload += int(count).to_bytes(2, "big")

    for message in messages:
        payload += len(message).to_bytes(2, "big")
        payload += message

    return payload


async def reset_dut(dut):
    dut.rst.value = 1
    dut.s_axis_tdata.value = 0
    dut.s_axis_tvalid.value = 0
    dut.s_axis_tlast.value = 0
    dut.s_axis_tuser.value = 0
    dut.m_axis_tready.value = 1

    for _ in range(3):
        await RisingEdge(dut.clk)

    dut.rst.value = 0
    await RisingEdge(dut.clk)


async def send_payload(dut, payload, *, tuser_last=0):
    for index, byte in enumerate(payload):
        dut.s_axis_tdata.value = byte
        dut.s_axis_tvalid.value = 1
        dut.s_axis_tlast.value = int(index == len(payload) - 1)
        dut.s_axis_tuser.value = int(tuser_last and index == len(payload) - 1)

        while True:
            await RisingEdge(dut.clk)
            if int(dut.s_axis_tready.value):
                break

    dut.s_axis_tvalid.value = 0
    dut.s_axis_tlast.value = 0
    dut.s_axis_tuser.value = 0


async def monitor(dut, cycles):
    data = []
    last_positions = []
    user_positions = []
    msg_meta = []
    packet_meta = []

    for _ in range(cycles):
        await RisingEdge(dut.clk)

        if int(dut.m_axis_tvalid.value) and int(dut.m_axis_tready.value):
            data.append(int(dut.m_axis_tdata.value))
            if int(dut.m_axis_tlast.value):
                last_positions.append(len(data) - 1)
            if int(dut.m_axis_tuser.value):
                user_positions.append(len(data) - 1)

        msg = decode_msg_meta(dut)
        if msg["meta_valid"]:
            msg_meta.append(msg)

        packet = decode_packet_meta(dut)
        if packet["meta_valid"]:
            packet_meta.append(packet)

    return data, last_positions, user_positions, msg_meta, packet_meta


@cocotb.test()
async def parses_two_messages(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    session = b"ABCDEFGHIJ"
    messages = [b"A0123", b"Eabcdef"]
    payload = make_mold_payload(session=session, seq=100, messages=messages)

    mon = cocotb.start_soon(monitor(dut, 200))
    await send_payload(dut, payload)
    data, lasts, users, msg_meta, packet_meta = await mon

    assert bytes(data) == b"".join(messages)
    assert lasts == [len(messages[0]) - 1, len(messages[0]) + len(messages[1]) - 1]
    assert users == []

    assert len(msg_meta) == 2
    assert msg_meta[0]["meta_session"] == session_int(session)
    assert msg_meta[0]["meta_msg_seq"] == 100
    assert msg_meta[0]["meta_msg_index"] == 0
    assert msg_meta[0]["meta_msg_length"] == len(messages[0])
    assert msg_meta[1]["meta_msg_seq"] == 101
    assert msg_meta[1]["meta_msg_index"] == 1
    assert msg_meta[1]["meta_msg_length"] == len(messages[1])

    assert len(packet_meta) == 1
    packet = packet_meta[0]
    assert packet["meta_parse_error"] == 0
    assert packet["meta_heartbeat"] == 0
    assert packet["meta_end_session"] == 0
    assert packet["meta_session"] == session_int(session)
    assert packet["meta_first_seq"] == 100
    assert packet["meta_next_seq"] == 102
    assert packet["meta_msg_count"] == 2
    assert packet["meta_messages_emitted"] == 2


@cocotb.test()
async def detects_heartbeat(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    session = b"HEARTBEA10"
    payload = make_mold_payload(session=session, seq=500, messages=[], count=0)

    mon = cocotb.start_soon(monitor(dut, 80))
    await send_payload(dut, payload)
    data, lasts, users, msg_meta, packet_meta = await mon

    assert data == []
    assert lasts == []
    assert users == []
    assert msg_meta == []
    assert len(packet_meta) == 1
    assert packet_meta[0]["meta_parse_error"] == 0
    assert packet_meta[0]["meta_heartbeat"] == 1
    assert packet_meta[0]["meta_next_seq"] == 500
    assert packet_meta[0]["meta_messages_emitted"] == 0


@cocotb.test()
async def obeys_message_backpressure(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    messages = [bytes([0x41 + index]) * (3 + index) for index in range(3)]
    payload = make_mold_payload(session=b"BACKPRESR1", seq=9000, messages=messages)

    async def ready_driver():
        rng = random.Random(7)
        while True:
            dut.m_axis_tready.value = 1 if rng.randrange(4) else 0
            await RisingEdge(dut.clk)

    cocotb.start_soon(ready_driver())
    mon = cocotb.start_soon(monitor(dut, 400))
    await send_payload(dut, payload)
    data, lasts, users, msg_meta, packet_meta = await mon

    expected = b"".join(messages)
    assert bytes(data) == expected
    assert lasts == [
        len(messages[0]) - 1,
        len(messages[0]) + len(messages[1]) - 1,
        len(expected) - 1,
    ]
    assert users == []
    assert [m["meta_msg_seq"] for m in msg_meta] == [9000, 9001, 9002]
    assert packet_meta[-1]["meta_parse_error"] == 0


@cocotb.test()
async def flags_truncated_header(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    payload = b"short"

    mon = cocotb.start_soon(monitor(dut, 80))
    await send_payload(dut, payload)
    data, _, _, msg_meta, packet_meta = await mon

    assert data == []
    assert msg_meta == []
    assert len(packet_meta) == 1
    assert packet_meta[0]["meta_parse_error"] == 1


@cocotb.test()
async def flags_truncated_message_and_extra_bytes(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    header = make_mold_payload(session=b"TRUNCMSG01", seq=77, messages=[], count=1)
    truncated = header + (5).to_bytes(2, "big") + b"XY"

    mon = cocotb.start_soon(monitor(dut, 120))
    await send_payload(dut, truncated)
    data, lasts, users, _, packet_meta = await mon

    assert bytes(data) == b"XY"
    assert lasts == [1]
    assert users == [1]
    assert packet_meta[0]["meta_parse_error"] == 1

    await reset_dut(dut)
    good_one = make_mold_payload(session=b"EXTRABYTE1", seq=10, messages=[b"A"])
    extra = good_one + b"Z"

    mon = cocotb.start_soon(monitor(dut, 120))
    await send_payload(dut, extra)
    _, _, _, _, packet_meta = await mon

    assert packet_meta[0]["meta_parse_error"] == 1

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ReadOnly, RisingEdge, Timer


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

INGRESS_META_FIELDS = [
    ("frame_start", 1),
    ("frame_complete", 1),
    ("in_frame", 1),
    ("frame_length", 16),
    ("ingress_ts", 32),
    ("mac_error", 1),
]


def encode_packet_meta(meta):
    value = 0

    for name, width in META_FIELDS:
        value = (value << width) | (int(meta.get(name, 0)) & ((1 << width) - 1))

    return value


def encode_ingress_meta(meta):
    value = 0

    for name, width in INGRESS_META_FIELDS:
        value = (value << width) | (int(meta.get(name, 0)) & ((1 << width) - 1))

    return value


def decode_packet_meta(dut):
    value = int(dut.meta_out.value)
    shift = sum(width for _, width in META_FIELDS)
    meta = {}

    for name, width in META_FIELDS:
        shift -= width
        meta[name] = (value >> shift) & ((1 << width) - 1)

    return meta


def make_meta_context(
    *,
    is_ipv4=True,
    is_udp=True,
    upstream_error=False,
    frame_length=60,
):
    return {
        "meta_valid": 0,
        "meta_parse_error": int(upstream_error),
        "meta_eth_is_ipv4": int(is_ipv4),
        "meta_ip_is_udp": int(is_udp),
        "meta_dst_mac": 0x112233445566,
        "meta_src_mac": 0xAABBCCDDEEFF,
        "meta_eth_type": 0x0800 if is_ipv4 else 0x86DD,
        "meta_frame_length": frame_length,
        "meta_src_ip": 0xC0A8010A,
        "meta_dst_ip": 0xC0A80164,
        "meta_src_port": 0xDEAD,
        "meta_dst_port": 0xBEEF,
        "meta_udp_length": 0xCAFE,
        "meta_rule_match": 0,
        "meta_rule_id": 0xA5,
        "meta_drop": 0,
        "meta_ingress_ts": 0x12345678,
    }


def make_udp_frame(
    *,
    length=60,
    src_port=1234,
    dst_port=9000,
    udp_length=26,
    seed=0,
):
    frame = bytearray(((seed + index) & 0xFF) for index in range(length))

    def set_be16(index, value):
        if index < len(frame):
            frame[index] = (value >> 8) & 0xFF

        if index + 1 < len(frame):
            frame[index + 1] = value & 0xFF

    set_be16(34, src_port)
    set_be16(36, dst_port)
    set_be16(38, udp_length)

    if 40 < len(frame):
        frame[40] = 0

    if 41 < len(frame):
        frame[41] = 0

    return bytes(frame)


def read_partial_u16(frame, start):
    return int.from_bytes(bytes(frame[start : start + 2]).ljust(2, b"\x00"), "big")


def expected_meta(frame, context, *, has_tuser_error=False):
    expected = dict(context)
    parsing_udp = bool(context["meta_eth_is_ipv4"] and context["meta_ip_is_udp"])

    expected["meta_valid"] = 1

    if parsing_udp:
        expected["meta_src_port"] = read_partial_u16(frame, 34)
        expected["meta_dst_port"] = read_partial_u16(frame, 36)
        expected["meta_udp_length"] = read_partial_u16(frame, 38)
        expected["meta_parse_error"] = int(
            context["meta_parse_error"]
            or len(frame) < 14
            or len(frame) < 34
            or len(frame) < 42
            or expected["meta_udp_length"] < 8
        )
    else:
        expected["meta_src_port"] = 0
        expected["meta_dst_port"] = 0
        expected["meta_udp_length"] = 0
        expected["meta_parse_error"] = int(
            context["meta_parse_error"]
            or len(frame) < 14
            or (context["meta_eth_is_ipv4"] and len(frame) < 34)
        )

    return expected


def check_meta(got, expected, label):
    for name, exp in expected.items():
        assert got[name] == exp, (
            f"{label}: {name} expected 0x{exp:X}, got 0x{got[name]:X}"
        )


async def leave_read_only():
    await Timer(1, unit="ps")


async def reset_dut(dut):
    dut.rst.value = 1
    dut.s_axis_tdata.value = 0
    dut.s_axis_tvalid.value = 0
    dut.s_axis_tlast.value = 0
    dut.s_axis_tuser.value = 0
    dut.m_axis_tready.value = 1
    dut.meta_in.value = 0
    dut.ingress_meta.value = 0

    for _ in range(3):
        await RisingEdge(dut.clk)

    dut.rst.value = 0
    await RisingEdge(dut.clk)


async def start_test(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    await reset_dut(dut)


async def send_frame(
    dut,
    frame,
    context,
    *,
    tuser_error_index=None,
    stall_cycles_by_index=None,
    random_stall_probability=0.0,
    idle_after=True,
):
    stall_cycles_by_index = stall_cycles_by_index or {}
    dut.meta_in.value = encode_packet_meta(context)
    dut.ingress_meta.value = encode_ingress_meta(
        {
            "frame_length": len(frame),
            "ingress_ts": context["meta_ingress_ts"],
        }
    )

    for index, byte in enumerate(frame):
        dut.s_axis_tdata.value = byte
        dut.s_axis_tvalid.value = 1
        dut.s_axis_tlast.value = int(index == len(frame) - 1)
        dut.s_axis_tuser.value = int(index == tuser_error_index)

        forced_stalls = stall_cycles_by_index.get(index, 0)

        while True:
            random_stall = random.random() < random_stall_probability
            stalled = forced_stalls > 0 or random_stall
            dut.m_axis_tready.value = int(not stalled)

            await RisingEdge(dut.clk)

            if stalled:
                if forced_stalls > 0:
                    forced_stalls -= 1
                continue

            assert int(dut.s_axis_tready.value) == 1
            break

    if idle_after:
        dut.s_axis_tvalid.value = 0
        dut.s_axis_tlast.value = 0
        dut.s_axis_tuser.value = 0
        dut.m_axis_tready.value = 1


async def send_and_check(dut, frame, context, label, **kwargs):
    await send_frame(dut, frame, context, **kwargs)
    await ReadOnly()
    check_meta(
        decode_packet_meta(dut),
        expected_meta(
            frame,
            context,
            has_tuser_error=kwargs.get("tuser_error_index") is not None,
        ),
        label,
    )
    await leave_read_only()


@cocotb.test()
async def parses_udp_header(dut):
    await start_test(dut)

    frame = make_udp_frame(src_port=0x1234, dst_port=0x5678, udp_length=8)
    await send_and_check(dut, frame, make_meta_context(), "valid UDP")


@cocotb.test()
async def rejects_truncated_or_invalid_udp_headers(dut):
    await start_test(dut)

    cases = [
        ("13-byte runt", make_udp_frame(length=13)),
        ("IPv4 header truncated", make_udp_frame(length=33)),
        ("UDP header truncated", make_udp_frame(length=41)),
        ("UDP length below header size", make_udp_frame(udp_length=7)),
    ]

    for label, frame in cases:
        context = make_meta_context(frame_length=len(frame))
        await send_and_check(dut, frame, context, label)


@cocotb.test()
async def accepts_minimum_ethernet_frame(dut):
    await start_test(dut)

    frame = make_udp_frame(length=60, src_port=53, dst_port=9000, udp_length=26)
    await send_and_check(dut, frame, make_meta_context(), "60-byte minimum frame")


@cocotb.test()
async def clears_udp_fields_outside_udp_context(dut):
    await start_test(dut)

    frame = make_udp_frame()
    cases = [
        ("IPv4 non-UDP", make_meta_context(is_udp=False)),
        ("non-IPv4", make_meta_context(is_ipv4=False, is_udp=False)),
        (
            "non-IPv4 upstream error",
            make_meta_context(is_ipv4=False, is_udp=False, upstream_error=True),
        ),
    ]

    for label, context in cases:
        await send_and_check(dut, frame, context, label)


@cocotb.test()
async def propagates_upstream_error_without_reinterpreting_tuser(dut):
    await start_test(dut)

    frame = make_udp_frame()
    await send_and_check(
        dut,
        frame,
        make_meta_context(upstream_error=True),
        "upstream parse error",
    )

    for index in [0, len(frame) // 2, len(frame) - 1]:
        await send_and_check(
            dut,
            frame,
            make_meta_context(),
            f"raw tuser byte {index}",
            tuser_error_index=index,
        )


@cocotb.test()
async def survives_backpressure_during_udp_fields(dut):
    await start_test(dut)

    frame = make_udp_frame(src_port=0x0A01, dst_port=0x230A, udp_length=0x0020)
    await send_and_check(
        dut,
        frame,
        make_meta_context(),
        "stalled UDP header",
        stall_cycles_by_index={34: 2, 35: 1, 36: 2, 37: 1, 38: 2, 39: 1, 41: 2},
        random_stall_probability=0.08,
    )


@cocotb.test()
async def handles_back_to_back_frames_without_idle_cycles(dut):
    await start_test(dut)

    cases = [
        (
            "back-to-back UDP",
            make_udp_frame(src_port=1, dst_port=2, udp_length=8, seed=1),
            make_meta_context(),
        ),
        (
            "back-to-back IPv4 non-UDP",
            make_udp_frame(seed=2),
            make_meta_context(is_udp=False),
        ),
        (
            "back-to-back short UDP",
            make_udp_frame(length=41, seed=3),
            make_meta_context(frame_length=41),
        ),
        (
            "back-to-back invalid length",
            make_udp_frame(udp_length=7, seed=4),
            make_meta_context(),
        ),
    ]

    for index, (label, frame, context) in enumerate(cases):
        await send_frame(dut, frame, context, idle_after=index == len(cases) - 1)
        await ReadOnly()
        check_meta(decode_packet_meta(dut), expected_meta(frame, context), label)

        if index != len(cases) - 1:
            await leave_read_only()


@cocotb.test()
async def resets_cleanly_during_partial_frame(dut):
    await start_test(dut)

    partial = make_udp_frame(length=38)
    dut.meta_in.value = encode_packet_meta(make_meta_context(frame_length=len(partial)))
    dut.ingress_meta.value = encode_ingress_meta(
        {
            "frame_length": len(partial),
            "ingress_ts": 0x12345678,
        }
    )

    for byte in partial:
        dut.s_axis_tdata.value = byte
        dut.s_axis_tvalid.value = 1
        dut.s_axis_tlast.value = 0
        dut.s_axis_tuser.value = 0
        dut.m_axis_tready.value = 1
        await RisingEdge(dut.clk)

    await reset_dut(dut)

    clean = make_udp_frame(src_port=0xCAFE, dst_port=0xBABE, udp_length=8)
    await send_and_check(dut, clean, make_meta_context(), "post-reset clean frame")


@cocotb.test()
async def random_regression(dut):
    await start_test(dut)

    rng = random.Random(0x0D09)
    tuser_errors = 0

    for case_id in range(250):
        length = rng.randint(1, 128)
        frame = bytearray(rng.getrandbits(8) for _ in range(length))
        is_ipv4 = bool(rng.getrandbits(1))
        is_udp = bool(rng.getrandbits(1))

        if is_ipv4 and is_udp and length >= 42 and rng.random() < 0.6:
            frame[34:40] = bytes(
                [
                    rng.getrandbits(8),
                    rng.getrandbits(8),
                    rng.getrandbits(8),
                    rng.getrandbits(8),
                    0,
                    rng.randint(8, min(length - 34, 255)),
                ]
            )

        upstream_error = case_id == 0 or rng.randrange(32) == 0
        tuser_error = case_id == 1 or rng.randrange(32) == 0
        tuser_index = rng.randrange(length) if tuser_error else None
        tuser_errors += int(tuser_error)

        context = make_meta_context(
            is_ipv4=is_ipv4,
            is_udp=is_udp,
            upstream_error=upstream_error,
            frame_length=length,
        )

        await send_and_check(
            dut,
            bytes(frame),
            context,
            f"random frame {case_id}",
            tuser_error_index=tuser_index,
        )

    dut._log.info("random regression passed: 250 frames, %d tuser errors", tuser_errors)

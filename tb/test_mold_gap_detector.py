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


def _encode(fields, values):
    value = 0
    for name, width in fields:
        value = (value << width) | (int(values.get(name, 0)) & ((1 << width) - 1))
    return value


def session_int(text):
    data = text if isinstance(text, bytes) else text.encode("ascii")
    assert len(data) == 10
    return int.from_bytes(data, "big")


def packet_meta(
    *,
    session=b"SESSION001",
    first_seq=1,
    msg_count=1,
    parse_error=0,
    heartbeat=0,
    end_session=0,
):
    next_seq = int(first_seq) + (0 if heartbeat or end_session else int(msg_count))
    return _encode(
        PACKET_META_FIELDS,
        {
            "meta_valid": 1,
            "meta_parse_error": parse_error,
            "meta_heartbeat": heartbeat,
            "meta_end_session": end_session,
            "meta_session": session_int(session),
            "meta_first_seq": first_seq,
            "meta_next_seq": next_seq,
            "meta_msg_count": msg_count,
            "meta_messages_emitted": 0 if heartbeat or end_session else msg_count,
        },
    )


async def reset_dut(dut):
    dut.rst.value = 1
    dut.packet_meta_in.value = 0
    for _ in range(3):
        await RisingEdge(dut.clk)
    dut.rst.value = 0
    await RisingEdge(dut.clk)


async def send_packet_meta(dut, value):
    dut.packet_meta_in.value = value
    await RisingEdge(dut.clk)
    dut.packet_meta_in.value = 0
    await RisingEdge(dut.clk)


@cocotb.test()
async def advances_on_contiguous_packets(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    await send_packet_meta(dut, packet_meta(first_seq=100, msg_count=3))
    assert int(dut.feed_seen.value) == 1
    assert int(dut.feed_healthy.value) == 1
    assert int(dut.expected_next_seq.value) == 103
    assert int(dut.gap_count.value) == 0

    await send_packet_meta(dut, packet_meta(first_seq=103, msg_count=2))
    assert int(dut.feed_healthy.value) == 1
    assert int(dut.expected_next_seq.value) == 105
    assert int(dut.gap_count.value) == 0
    assert int(dut.packet_count.value) == 2


@cocotb.test()
async def detects_gap_and_resyncs(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    await send_packet_meta(dut, packet_meta(first_seq=10, msg_count=2))
    await send_packet_meta(dut, packet_meta(first_seq=15, msg_count=1))

    assert int(dut.gap_count.value) == 1
    assert int(dut.feed_healthy.value) == 0
    assert int(dut.gap_start_seq.value) == 12
    assert int(dut.gap_end_seq.value) == 14
    assert int(dut.expected_next_seq.value) == 16

    await send_packet_meta(dut, packet_meta(first_seq=16, msg_count=1))
    assert int(dut.feed_healthy.value) == 1
    assert int(dut.expected_next_seq.value) == 17


@cocotb.test()
async def detects_duplicate_without_rewinding(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    await send_packet_meta(dut, packet_meta(first_seq=40, msg_count=2))
    await send_packet_meta(dut, packet_meta(first_seq=40, msg_count=2))

    assert int(dut.duplicate_count.value) == 1
    assert int(dut.duplicate_first_seq.value) == 40
    assert int(dut.expected_next_seq.value) == 42


@cocotb.test()
async def ignores_heartbeat_for_sequence_advance(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    await send_packet_meta(dut, packet_meta(first_seq=1000, msg_count=1))
    await send_packet_meta(dut, packet_meta(first_seq=9999, msg_count=0, heartbeat=1))

    assert int(dut.expected_next_seq.value) == 1001
    assert int(dut.feed_healthy.value) == 1
    assert int(dut.gap_count.value) == 0


@cocotb.test()
async def parse_error_is_counted_but_not_trusted(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    await send_packet_meta(dut, packet_meta(first_seq=7, msg_count=1))
    await send_packet_meta(dut, packet_meta(first_seq=8, msg_count=1, parse_error=1))

    assert int(dut.parse_error_count.value) == 1
    assert int(dut.feed_healthy.value) == 0
    assert int(dut.expected_next_seq.value) == 8


@cocotb.test()
async def session_change_reinitializes_expected_sequence(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    await send_packet_meta(dut, packet_meta(session=b"SESSION001", first_seq=1, msg_count=1))
    await send_packet_meta(dut, packet_meta(session=b"SESSION002", first_seq=500, msg_count=2))

    assert int(dut.current_session.value) == session_int(b"SESSION002")
    assert int(dut.expected_next_seq.value) == 502
    assert int(dut.feed_healthy.value) == 1


@cocotb.test()
async def status_outputs_are_one_cycle_pulses(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    await send_packet_meta(dut, packet_meta(first_seq=10, msg_count=1))
    await send_packet_meta(dut, packet_meta(first_seq=12, msg_count=1))

    assert int(dut.gap_valid.value) == 1
    assert int(dut.gap_start_seq.value) == 11
    assert int(dut.gap_end_seq.value) == 11

    await RisingEdge(dut.clk)
    assert int(dut.gap_valid.value) == 0
    assert int(dut.duplicate_valid.value) == 0
    assert int(dut.parse_error_valid.value) == 0
    assert int(dut.session_change_valid.value) == 0


@cocotb.test()
async def end_session_marks_feed_unhealthy_without_sequence_advance(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    await send_packet_meta(dut, packet_meta(first_seq=20, msg_count=2))
    assert int(dut.feed_healthy.value) == 1
    assert int(dut.expected_next_seq.value) == 22

    await send_packet_meta(
        dut,
        packet_meta(session=b"SESSION001", first_seq=999, msg_count=0, end_session=1),
    )

    assert int(dut.feed_healthy.value) == 0
    assert int(dut.expected_next_seq.value) == 22
    assert int(dut.gap_count.value) == 0

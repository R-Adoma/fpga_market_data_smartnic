import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ReadOnly, RisingEdge, Timer


RX_STATUS_OK = 0
RX_STATUS_GAP = 1
RX_STATUS_DUPLICATE = 2
RX_STATUS_PARSE_ERROR = 3
RX_STATUS_SESSION_CHANGE = 4
RX_STATUS_UNHEALTHY = 5
RX_STATUS_OVERFLOW = 6


ITCH_EVENT_FIELDS = [
    ("event_valid", 1),
    ("parse_error", 1),
    ("unsupported", 1),
    ("msg_type", 8),
    ("msg_seq", 64),
    ("msg_index", 16),
    ("msg_length", 16),
    ("stock_locate", 16),
    ("tracking_number", 16),
    ("timestamp", 48),
    ("event_code", 8),
    ("order_ref", 64),
    ("new_order_ref", 64),
    ("side", 8),
    ("shares", 32),
    ("stock", 64),
    ("price", 32),
    ("executed_shares", 32),
]

DECISION_EVENT_FIELDS = [
    ("event", sum(width for _, width in ITCH_EVENT_FIELDS)),
    ("feed_healthy", 1),
    ("rx_status", 4),
    ("expected_next_seq", 64),
]


def _encode(fields, values):
    value = 0
    for name, width in fields:
        value = (value << width) | (int(values.get(name, 0)) & ((1 << width) - 1))
    return value


def _decode(value, fields):
    value = int(value)
    shift = sum(width for _, width in fields)
    decoded = {}
    for name, width in fields:
        shift -= width
        decoded[name] = (value >> shift) & ((1 << width) - 1)
    return decoded


def encode_itch_event(**overrides):
    values = {
        "event_valid": 1,
        "parse_error": 0,
        "unsupported": 0,
        "msg_type": ord("A"),
        "msg_seq": 123,
        "msg_index": 2,
        "msg_length": 36,
        "stock_locate": 0x1234,
        "tracking_number": 0x5678,
        "timestamp": 0x010203040506,
        "order_ref": 0x1122334455667788,
        "side": ord("B"),
        "shares": 1000,
        "stock": int.from_bytes(b"AAPL    ", "big"),
        "price": 1234500,
    }
    values.update(overrides)
    return _encode(ITCH_EVENT_FIELDS, values)


def decode_decision_event(dut):
    decision = _decode(dut.decision_event_out.value, DECISION_EVENT_FIELDS)
    decision["event_decoded"] = _decode(decision["event"], ITCH_EVENT_FIELDS)
    return decision


async def reset_dut(dut):
    dut.rst.value = 1
    dut.itch_event_in.value = 0
    dut.feed_healthy.value = 1
    dut.expected_next_seq.value = 0
    dut.gap_valid.value = 0
    dut.gap_start_seq.value = 0
    dut.duplicate_valid.value = 0
    dut.parse_error_valid.value = 0
    dut.session_change_valid.value = 0
    dut.overflow_valid.value = 0
    for _ in range(3):
        await RisingEdge(dut.clk)
    dut.rst.value = 0
    await RisingEdge(dut.clk)


async def drive_once(dut, *, event=0, feed_healthy=1, expected=0, gap_start=None, **flags):
    dut.itch_event_in.value = event
    dut.feed_healthy.value = feed_healthy
    dut.expected_next_seq.value = expected
    dut.gap_start_seq.value = expected if gap_start is None else gap_start
    dut.gap_valid.value = flags.get("gap_valid", 0)
    dut.duplicate_valid.value = flags.get("duplicate_valid", 0)
    dut.parse_error_valid.value = flags.get("parse_error_valid", 0)
    dut.session_change_valid.value = flags.get("session_change_valid", 0)
    dut.overflow_valid.value = flags.get("overflow_valid", 0)
    await RisingEdge(dut.clk)
    await ReadOnly()
    decision = decode_decision_event(dut)
    await Timer(1, unit="ps")
    return decision


@cocotb.test()
async def forwards_clean_event_with_ok_status(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    event = encode_itch_event(msg_seq=500, shares=2500, price=987650)
    decision = await drive_once(dut, event=event, expected=501)

    assert int(dut.decision_event_valid.value) == 1
    assert decision["feed_healthy"] == 1
    assert decision["rx_status"] == RX_STATUS_OK
    assert decision["expected_next_seq"] == 501

    event_decoded = decision["event_decoded"]
    assert event_decoded["event_valid"] == 1
    assert event_decoded["msg_seq"] == 500
    assert event_decoded["shares"] == 2500
    assert event_decoded["price"] == 987650


@cocotb.test()
async def emits_status_only_event_when_feed_problem_has_no_itch_event(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    decision = await drive_once(
        dut,
        event=encode_itch_event(event_valid=0),
        expected=1000,
        gap_start=999,
        gap_valid=1,
    )

    assert int(dut.decision_event_valid.value) == 1
    assert decision["event_decoded"]["event_valid"] == 0
    assert decision["rx_status"] == RX_STATUS_GAP
    assert decision["expected_next_seq"] == 999


@cocotb.test()
async def priority_encoder_selects_highest_severity_status(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    decision = await drive_once(
        dut,
        event=encode_itch_event(parse_error=1),
        expected=77,
        gap_start=76,
        gap_valid=1,
        duplicate_valid=1,
        parse_error_valid=1,
        session_change_valid=1,
        overflow_valid=1,
    )
    assert decision["rx_status"] == RX_STATUS_PARSE_ERROR

    decision = await drive_once(
        dut,
        event=encode_itch_event(parse_error=0),
        expected=78,
        gap_start=77,
        gap_valid=1,
        duplicate_valid=1,
        session_change_valid=1,
        overflow_valid=1,
    )
    assert decision["rx_status"] == RX_STATUS_OVERFLOW

    decision = await drive_once(
        dut,
        event=encode_itch_event(parse_error=0),
        expected=79,
        gap_start=78,
        gap_valid=1,
        duplicate_valid=1,
        session_change_valid=1,
        overflow_valid=0,
    )
    assert decision["rx_status"] == RX_STATUS_GAP
    assert decision["expected_next_seq"] == 78


@cocotb.test()
async def unhealthy_feed_without_specific_pulse_is_carried_without_status_spam(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    decision = await drive_once(
        dut,
        event=encode_itch_event(),
        feed_healthy=0,
        expected=900,
    )

    assert int(dut.decision_event_valid.value) == 1
    assert decision["feed_healthy"] == 0
    assert decision["rx_status"] == RX_STATUS_OK


@cocotb.test()
async def duplicate_status_marks_real_event_without_empty_status_event(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    status_only = await drive_once(
        dut,
        event=encode_itch_event(event_valid=0),
        expected=701,
        duplicate_valid=1,
    )

    assert int(dut.decision_event_valid.value) == 0
    assert status_only["event_decoded"]["event_valid"] == 0
    assert status_only["rx_status"] == RX_STATUS_OK

    real_event = await drive_once(
        dut,
        event=encode_itch_event(event_valid=1, msg_seq=700),
        expected=701,
        duplicate_valid=1,
    )

    assert int(dut.decision_event_valid.value) == 1
    assert real_event["event_decoded"]["event_valid"] == 1
    assert real_event["event_decoded"]["msg_seq"] == 700
    assert real_event["rx_status"] == RX_STATUS_DUPLICATE

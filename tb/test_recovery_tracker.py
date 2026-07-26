import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge

RX_STATUS_OK = 0
RX_STATUS_DUPLICATE = 2
RX_STATUS_PARSE_ERROR = 3
RX_STATUS_SESSION_CHANGE = 4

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

DECISION_EVENT_FIELDS = (
    [("itch_event", sum(width for _, width in ITCH_EVENT_FIELDS))]
    + [("feed_healthy", 1), ("rx_status", 4), ("expected_next_seq", 64)]
)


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


def itch_event(seq, shares=0, price=0):
    return _encode(
        ITCH_EVENT_FIELDS,
        {
            "event_valid": 1,
            "msg_type": ord("A"),
            "msg_seq": seq,
            "msg_index": 0,
            "msg_length": 36,
            "timestamp": seq,
            "order_ref": 0x1000 + seq,
            "side": ord("B"),
            "shares": shares,
            "stock": 0x4141504C20202020,
            "price": price,
        },
    )


def decision_event(seq, shares=0, price=0, rx_status=RX_STATUS_OK):
    return _encode(
        DECISION_EVENT_FIELDS,
        {
            "itch_event": itch_event(seq, shares, price),
            "feed_healthy": 1,
            "rx_status": rx_status,
            "expected_next_seq": seq + 1,
        },
    )


def recovered_seq(dut):
    packed = _decode(dut.recovered_event.value, DECISION_EVENT_FIELDS)
    itch = _decode(packed["itch_event"], ITCH_EVENT_FIELDS)
    return itch["msg_seq"]


async def reset_dut(dut):
    dut.rst.value = 1
    dut.clear.value = 0
    dut.gap_valid.value = 0
    dut.gap_start_seq.value = 0
    dut.gap_end_seq.value = 0
    dut.event_in_valid.value = 0
    dut.event_in.value = 0
    dut.normal_fifo_overflow.value = 0
    dut.recovery_request_ready.value = 0
    dut.recovered_event_ready.value = 0

    for _ in range(3):
        await RisingEdge(dut.clk)
    dut.rst.value = 0
    await RisingEdge(dut.clk)


async def start(dut):
    cocotb.start_soon(Clock(dut.clk, 8, unit="ns").start())
    await reset_dut(dut)


async def add_gap(dut, start, end):
    dut.gap_start_seq.value = start
    dut.gap_end_seq.value = end
    dut.gap_valid.value = 1
    await RisingEdge(dut.clk)
    dut.gap_valid.value = 0
    await RisingEdge(dut.clk)
    await RisingEdge(dut.clk)
    await RisingEdge(dut.clk)


async def send_event(dut, seq, shares=0, price=0):
    dut.event_in.value = decision_event(seq, shares, price)
    dut.event_in_valid.value = 1
    await RisingEdge(dut.clk)
    dut.event_in_valid.value = 0
    await RisingEdge(dut.clk)
    await RisingEdge(dut.clk)
    await RisingEdge(dut.clk)


async def send_decision_event(dut, event):
    dut.event_in.value = event
    dut.event_in_valid.value = 1
    await RisingEdge(dut.clk)
    dut.event_in_valid.value = 0
    await RisingEdge(dut.clk)
    await RisingEdge(dut.clk)
    await RisingEdge(dut.clk)


async def accept_request(dut):
    for _ in range(12):
        if int(dut.recovery_request_valid.value) == 1:
            break
        await RisingEdge(dut.clk)
    else:
        assert int(dut.recovery_request_valid.value) == 1

    seq = int(dut.recovery_request_seq.value)
    dut.recovery_request_ready.value = 1
    await RisingEdge(dut.clk)
    dut.recovery_request_ready.value = 0
    await RisingEdge(dut.clk)
    return seq


async def consume_recovered(dut):
    await wait_recovered_valid(dut)
    seq = recovered_seq(dut)
    dut.recovered_event_ready.value = 1
    await RisingEdge(dut.clk)
    dut.recovered_event_ready.value = 0
    await RisingEdge(dut.clk)
    return seq


async def wait_recovered_valid(dut, cycles=12):
    for _ in range(cycles):
        if int(dut.recovered_event_valid.value) == 1:
            return
        await RisingEdge(dut.clk)
    assert int(dut.recovered_event_valid.value) == 1


@cocotb.test()
async def reset_starts_idle_and_healthy(dut):
    await start(dut)

    assert int(dut.recovery_active.value) == 0
    assert int(dut.freeze_normal_fifo.value) == 0
    assert int(dut.feed_unhealthy.value) == 0
    assert int(dut.missing_count.value) == 0


@cocotb.test()
async def gap_inserts_missing_sequence_requests(dut):
    await start(dut)
    await add_gap(dut, 101, 102)

    assert int(dut.recovery_active.value) == 1
    assert int(dut.freeze_normal_fifo.value) == 1
    assert int(dut.missing_count.value) == 2

    assert await accept_request(dut) == 101
    assert await accept_request(dut) == 102
    assert int(dut.recovery_request_valid.value) == 0


@cocotb.test()
async def invalid_gap_range_is_ignored(dut):
    await start(dut)

    dut.gap_start_seq.value = 200
    dut.gap_end_seq.value = 199
    dut.gap_valid.value = 1
    await RisingEdge(dut.clk)
    dut.gap_valid.value = 0
    await RisingEdge(dut.clk)

    assert int(dut.recovery_active.value) == 0
    assert int(dut.freeze_normal_fifo.value) == 0
    assert int(dut.feed_unhealthy.value) == 0
    assert int(dut.missing_count.value) == 0


@cocotb.test()
async def multiple_small_gaps_append_to_recovery_queue(dut):
    await start(dut)

    await add_gap(dut, 10, 11)
    await add_gap(dut, 12, 13)

    assert int(dut.recovery_active.value) == 1
    assert int(dut.missing_count.value) == 4

    for seq in (10, 11, 12, 13):
        assert await accept_request(dut) == seq


@cocotb.test()
async def out_of_order_recovery_replays_in_sequence_order(dut):
    await start(dut)
    await add_gap(dut, 101, 102)

    await send_event(dut, 102, shares=20)
    assert int(dut.recovered_event_valid.value) == 0

    await send_event(dut, 101, shares=10)
    await wait_recovered_valid(dut)
    assert int(dut.recovered_event_valid.value) == 1
    assert recovered_seq(dut) == 101

    assert await consume_recovered(dut) == 101
    await wait_recovered_valid(dut)
    assert recovered_seq(dut) == 102

    assert await consume_recovered(dut) == 102
    assert int(dut.recovery_active.value) == 0
    assert int(dut.freeze_normal_fifo.value) == 0


@cocotb.test()
async def duplicate_status_missing_packet_replays_as_clean_event(dut):
    await start(dut)
    await add_gap(dut, 101, 101)
    assert await accept_request(dut) == 101

    await send_decision_event(
        dut,
        decision_event(101, shares=77, price=1234, rx_status=RX_STATUS_DUPLICATE),
    )

    await wait_recovered_valid(dut)
    assert int(dut.recovered_event_valid.value) == 1
    assert recovered_seq(dut) == 101

    packed = _decode(dut.recovered_event.value, DECISION_EVENT_FIELDS)
    itch = _decode(packed["itch_event"], ITCH_EVENT_FIELDS)
    assert packed["rx_status"] == RX_STATUS_OK
    assert packed["feed_healthy"] == 1
    assert itch["shares"] == 77


@cocotb.test()
async def future_events_are_held_until_missing_sequences_replay(dut):
    await start(dut)
    await add_gap(dut, 101, 101)

    await send_event(dut, 102, shares=20)
    assert int(dut.recovered_event_valid.value) == 0
    assert int(dut.recovery_active.value) == 1

    await send_event(dut, 101, shares=10)
    await wait_recovered_valid(dut)
    assert int(dut.recovered_event_valid.value) == 1
    assert recovered_seq(dut) == 101

    assert await consume_recovered(dut) == 101
    await wait_recovered_valid(dut)
    assert recovered_seq(dut) == 102

    assert await consume_recovered(dut) == 102
    assert int(dut.recovery_active.value) == 0
    assert int(dut.freeze_normal_fifo.value) == 0


@cocotb.test()
async def recovered_event_backpressure_holds_head_entry_stable(dut):
    await start(dut)
    await add_gap(dut, 300, 301)

    await send_event(dut, 300, shares=30)
    await send_event(dut, 301, shares=31)

    await wait_recovered_valid(dut)
    assert int(dut.recovered_event_valid.value) == 1
    assert recovered_seq(dut) == 300

    dut.recovered_event_ready.value = 0
    for _ in range(5):
        await RisingEdge(dut.clk)
        assert int(dut.recovered_event_valid.value) == 1
        assert recovered_seq(dut) == 300
        assert int(dut.missing_count.value) == 2

    assert await consume_recovered(dut) == 300
    await wait_recovered_valid(dut)
    assert recovered_seq(dut) == 301
    assert await consume_recovered(dut) == 301
    assert int(dut.recovery_active.value) == 0


@cocotb.test()
async def unrelated_events_do_not_satisfy_recovery(dut):
    await start(dut)
    await add_gap(dut, 10, 10)

    await send_event(dut, 11)
    await send_event(dut, 9)

    assert int(dut.recovery_active.value) == 1
    assert int(dut.recovered_event_valid.value) == 0
    assert int(dut.missing_count.value) == 1


@cocotb.test()
async def too_many_held_future_events_marks_feed_unhealthy(dut):
    await start(dut)
    await add_gap(dut, 10, 10)

    for seq in (11, 12, 13, 14):
        await send_event(dut, seq)
        assert int(dut.feed_unhealthy.value) == 0

    await send_event(dut, 15)

    assert int(dut.feed_unhealthy.value) == 1
    assert int(dut.recovery_active.value) == 0
    assert int(dut.missing_count.value) == 0


@cocotb.test()
async def fatal_error_during_recovery_marks_feed_unhealthy(dut):
    await start(dut)
    await add_gap(dut, 101, 101)

    await send_decision_event(
        dut,
        decision_event(102, rx_status=RX_STATUS_PARSE_ERROR),
    )

    assert int(dut.feed_unhealthy.value) == 1
    assert int(dut.recovery_active.value) == 0
    assert int(dut.recovered_event_valid.value) == 0
    assert int(dut.missing_count.value) == 0


@cocotb.test()
async def session_change_during_recovery_marks_feed_unhealthy(dut):
    await start(dut)
    await add_gap(dut, 201, 201)

    await send_decision_event(
        dut,
        decision_event(202, rx_status=RX_STATUS_SESSION_CHANGE),
    )

    assert int(dut.feed_unhealthy.value) == 1
    assert int(dut.recovery_active.value) == 0


@cocotb.test()
async def too_large_gap_marks_feed_unhealthy_and_clears_queue(dut):
    await start(dut)
    await add_gap(dut, 1, 5)

    assert int(dut.feed_unhealthy.value) == 1
    assert int(dut.recovery_active.value) == 0
    assert int(dut.missing_count.value) == 0
    assert int(dut.recovery_request_valid.value) == 0


@cocotb.test()
async def normal_fifo_overflow_wins_over_recovered_event(dut):
    await start(dut)
    await add_gap(dut, 77, 77)

    dut.event_in.value = decision_event(77)
    dut.event_in_valid.value = 1
    dut.normal_fifo_overflow.value = 1
    await RisingEdge(dut.clk)
    dut.event_in_valid.value = 0
    dut.normal_fifo_overflow.value = 0
    await RisingEdge(dut.clk)

    assert int(dut.feed_unhealthy.value) == 1
    assert int(dut.recovery_active.value) == 0
    assert int(dut.recovered_event_valid.value) == 0
    assert int(dut.missing_count.value) == 0


@cocotb.test()
async def clear_resets_unhealthy_latch_and_queue(dut):
    await start(dut)
    await add_gap(dut, 1, 5)
    assert int(dut.feed_unhealthy.value) == 1

    dut.clear.value = 1
    await RisingEdge(dut.clk)
    dut.clear.value = 0
    await RisingEdge(dut.clk)

    assert int(dut.feed_unhealthy.value) == 0
    assert int(dut.recovery_active.value) == 0
    assert int(dut.missing_count.value) == 0

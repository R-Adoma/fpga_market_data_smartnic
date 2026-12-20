import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge, Timer

RX_STATUS_OK = 0
RX_STATUS_GAP = 1
RX_STATUS_DUPLICATE = 2
RX_STATUS_PARSE_ERROR = 3
RX_STATUS_SESSION_CHANGE = 4
RX_STATUS_UNHEALTHY = 5
RX_STATUS_OVERFLOW = 6

RULE_ACTION_NO_ACTION = 0
RULE_ACTION_ALERT = 1
RULE_ACTION_RISK_BLOCK = 2

RULE_REASON_NONE = 0x00
RULE_REASON_BID_SIZE = 0x03
RULE_REASON_CANCEL_SIZE = 0x05

CTRL_ACTION_NONE = 0
CTRL_ACTION_ALERT = 1
CTRL_ACTION_RISK_BLOCK = 2
CTRL_ACTION_RECOVERY_REQUEST = 3
CTRL_ACTION_STATE_RESET = 4

CTRL_REASON_NONE = 0x00
CTRL_REASON_RULE_ALERT = 0x01
CTRL_REASON_GAP = 0x03
CTRL_REASON_DUPLICATE = 0x04
CTRL_REASON_PARSE_ERROR = 0x05
CTRL_REASON_SESSION_CHANGE = 0x06
CTRL_REASON_UNHEALTHY = 0x07
CTRL_REASON_OVERFLOW = 0x08
CTRL_REASON_UNSUPPORTED = 0x09
CTRL_REASON_CACHE_MISS = 0x0B
CTRL_REASON_RECOVERY_REQUEST = 0x0C

MSG_ADD_ORDER = ord("A")
MSG_ORDER_EXECUTED = ord("E")
MSG_ORDER_CANCEL = ord("X")
MSG_ORDER_DELETE = ord("D")
MSG_ORDER_REPLACE = ord("U")
SIDE_BUY = ord("B")
SIDE_SELL = ord("S")

STOCK_AAPL = 0x4141504C20202020
STOCK_TSLA = 0x54534C4120202020
STOCK_NVDA = 0x4E56444120202020
STOCK_SAUD = 0x5341554420202020
STOCK_IGNORED = 0x5A5A5A5A20202020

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
    ("itch_event", sum(width for _, width in ITCH_EVENT_FIELDS)),
    ("feed_healthy", 1),
    ("rx_status", 4),
    ("expected_next_seq", 64),
]

RULE_CONFIG_FIELDS = [
    ("enabled", 1),
    ("max_bid_live_shares", 32),
    ("max_ask_live_shares", 32),
    ("max_bid_cancelled_shares", 32),
    ("max_ask_cancelled_shares", 32),
    ("max_bid_executed_shares", 32),
    ("max_ask_executed_shares", 32),
    ("max_abs_imbalance", 32),
    ("stale_timeout_cycles", 32),
]

RULE_FIELD_IDS = {
    "enabled": 0,
    "max_bid_live_shares": 1,
    "max_ask_live_shares": 2,
    "max_bid_cancelled_shares": 3,
    "max_ask_cancelled_shares": 4,
    "max_bid_executed_shares": 5,
    "max_ask_executed_shares": 6,
    "max_abs_imbalance": 7,
    "stale_timeout_cycles": 8,
}

TX_ACTION_FIELDS = [
    ("valid", 1),
    ("action", 3),
    ("reason", 8),
    ("rule_reason", 8),
    ("symbol_id", 16),
    ("msg_seq", 64),
    ("order_ref", 64),
    ("price", 32),
    ("shares", 32),
    ("timestamp", 32),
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


def encode_rule_config(**kwargs):
    defaults = {
        "enabled": 1,
        "max_bid_live_shares": 20_000,
        "max_ask_live_shares": 20_000,
        "max_bid_cancelled_shares": 10_000,
        "max_ask_cancelled_shares": 10_000,
        "max_bid_executed_shares": 15_000,
        "max_ask_executed_shares": 15_000,
        "max_abs_imbalance": 12_000,
        "stale_timeout_cycles": 1_000_000,
    }
    defaults.update(kwargs)
    return _encode(RULE_CONFIG_FIELDS, defaults)


def encode_itch_event(**kwargs):
    defaults = {
        "event_valid": 1,
        "parse_error": 0,
        "unsupported": 0,
        "msg_type": MSG_ADD_ORDER,
        "msg_seq": 1,
        "msg_index": 0,
        "msg_length": 36,
        "stock_locate": 1,
        "tracking_number": 1,
        "timestamp": 100,
        "event_code": 0,
        "order_ref": 0x1000,
        "new_order_ref": 0,
        "side": SIDE_BUY,
        "shares": 100,
        "stock": STOCK_AAPL,
        "price": 10_000,
        "executed_shares": 0,
    }
    defaults.update(kwargs)
    return _encode(ITCH_EVENT_FIELDS, defaults)


def encode_decision_event(**kwargs):
    itch_values = kwargs.pop("itch", {})
    defaults = {
        "itch_event": encode_itch_event(**itch_values),
        "feed_healthy": 1,
        "rx_status": RX_STATUS_OK,
        "expected_next_seq": itch_values.get("msg_seq", 1) + 1,
    }
    defaults.update(kwargs)
    return _encode(DECISION_EVENT_FIELDS, defaults)


def decode_tx_action(value):
    return _decode(value, TX_ACTION_FIELDS)


async def reset_dut(dut):
    dut.rst.value = 1
    dut.normal_event_valid.value = 0
    dut.normal_event.value = 0
    dut.recovered_event_valid.value = 0
    dut.recovered_event.value = 0
    dut.recovery_freeze_normal_fifo.value = 0
    dut.recovery_feed_unhealthy.value = 0
    dut.recovery_request_valid.value = 0
    dut.recovery_request_seq.value = 0
    dut.normal_fifo_overflow.value = 0
    dut.current_ts.value = 1000
    dut.cfg_wr_valid.value = 0
    dut.cfg_wr_index.value = 0
    dut.cfg_wr_field.value = 0
    dut.cfg_wr_value.value = 0
    dut.tx_action_ready.value = 1

    dut.watch_stock_0.value = STOCK_AAPL
    dut.watch_stock_1.value = STOCK_TSLA
    dut.watch_stock_2.value = STOCK_NVDA
    dut.watch_stock_3.value = STOCK_SAUD
    dut.watch_symbol_id_0.value = 0xA001
    dut.watch_symbol_id_1.value = 0xA002
    dut.watch_symbol_id_2.value = 0xA003
    dut.watch_symbol_id_3.value = 0xA004

    for _ in range(3):
        await RisingEdge(dut.clk)
    dut.rst.value = 0
    await RisingEdge(dut.clk)
    await Timer(1, unit="ns")


async def start(dut):
    cocotb.start_soon(Clock(dut.clk, 8, unit="ns").start())
    await reset_dut(dut)


async def write_rule(dut, index, **cfg):
    for field_name, value in cfg.items():
        dut.cfg_wr_index.value = index
        dut.cfg_wr_field.value = RULE_FIELD_IDS[field_name]
        dut.cfg_wr_value.value = value
        dut.cfg_wr_valid.value = 1
        await RisingEdge(dut.clk)
        await Timer(1, unit="ns")
        assert int(dut.cfg_wr_ready.value) == 1
        dut.cfg_wr_valid.value = 0
        await RisingEdge(dut.clk)
        await Timer(1, unit="ns")


async def wait_idle(dut, cycles=80):
    for _ in range(cycles):
        await RisingEdge(dut.clk)
        await Timer(1, unit="ns")
        if int(dut.normal_event_ready.value) == 1 and int(dut.tx_action_valid.value) == 0:
            return
    raise AssertionError("controller did not return to idle")


async def send_event(dut, event_value, recovered=False):
    valid = dut.recovered_event_valid if recovered else dut.normal_event_valid
    event = dut.recovered_event if recovered else dut.normal_event
    ready = dut.recovered_event_ready if recovered else dut.normal_event_ready

    for _ in range(40):
        await Timer(1, unit="ns")
        if int(ready.value) == 1:
            break
        await RisingEdge(dut.clk)
    assert int(ready.value) == 1

    event.value = event_value
    valid.value = 1
    await RisingEdge(dut.clk)
    await Timer(1, unit="ns")
    valid.value = 0


async def wait_tx(dut, cycles=120, consume=True):
    for _ in range(cycles):
        await RisingEdge(dut.clk)
        await Timer(1, unit="ns")
        if int(dut.tx_action_valid.value) == 1:
            got = decode_tx_action(dut.tx_action.value)
            assert got["valid"] == 1
            if consume:
                await RisingEdge(dut.clk)
                await Timer(1, unit="ns")
            return got
    raise AssertionError("timed out waiting for tx_action_valid")


async def assert_no_tx(dut, cycles=50):
    for _ in range(cycles):
        await RisingEdge(dut.clk)
        await Timer(1, unit="ns")
        assert int(dut.tx_action_valid.value) == 0


def add_event(seq=1, order=0x1000, stock=STOCK_AAPL, shares=100, price=10_000, side=SIDE_BUY):
    return encode_decision_event(
        itch={
            "msg_type": MSG_ADD_ORDER,
            "msg_seq": seq,
            "order_ref": order,
            "stock": stock,
            "shares": shares,
            "price": price,
            "side": side,
            "timestamp": 100 + seq,
        }
    )


def cancel_event(seq=2, order=0x1000, shares=40):
    return encode_decision_event(
        itch={
            "msg_type": MSG_ORDER_CANCEL,
            "msg_seq": seq,
            "order_ref": order,
            "shares": shares,
            "timestamp": 100 + seq,
        }
    )


def delete_event(seq=2, order=0x1000):
    return encode_decision_event(
        itch={
            "msg_type": MSG_ORDER_DELETE,
            "msg_seq": seq,
            "order_ref": order,
            "shares": 0,
            "timestamp": 100 + seq,
        }
    )


def execute_event(seq=3, order=0x1000, shares=30):
    return encode_decision_event(
        itch={
            "msg_type": MSG_ORDER_EXECUTED,
            "msg_seq": seq,
            "order_ref": order,
            "shares": shares,
            "executed_shares": shares,
            "timestamp": 100 + seq,
        }
    )


@cocotb.test()
async def reset_exposes_ready_interfaces(dut):
    await start(dut)

    assert int(dut.normal_event_ready.value) == 1
    assert int(dut.recovered_event_ready.value) == 1
    assert int(dut.recovery_request_ready.value) == 0
    assert int(dut.tx_action_valid.value) == 0


@cocotb.test()
async def add_for_watched_symbol_updates_state_and_alerts_on_rule(dut):
    await start(dut)
    await write_rule(
        dut,
        0,
        max_bid_live_shares=50,
        max_abs_imbalance=0,
    )

    await send_event(dut, add_event(seq=10, shares=100, price=12_345))
    got = await wait_tx(dut)

    assert got["action"] == CTRL_ACTION_ALERT
    assert got["reason"] == CTRL_REASON_RULE_ALERT
    assert got["rule_reason"] == RULE_REASON_BID_SIZE
    assert got["symbol_id"] == 0xA001
    assert got["msg_seq"] == 10
    assert got["order_ref"] == 0x1000
    assert got["price"] == 12_345


@cocotb.test()
async def unwatched_symbol_is_ignored_without_tx_noise(dut):
    await start(dut)

    await send_event(dut, add_event(seq=11, stock=STOCK_IGNORED))
    await assert_no_tx(dut, cycles=30)
    assert int(dut.normal_event_ready.value) == 1


@cocotb.test()
async def cancel_uses_order_cache_to_update_symbol_state(dut):
    await start(dut)
    await write_rule(
        dut,
        0,
        max_bid_cancelled_shares=10,
        max_abs_imbalance=0,
    )

    await send_event(dut, add_event(seq=20, order=0x2222, shares=100, price=50_000))
    await assert_no_tx(dut, cycles=35)
    await wait_idle(dut)

    await send_event(dut, cancel_event(seq=21, order=0x2222, shares=40))
    got = await wait_tx(dut)

    assert got["action"] == CTRL_ACTION_ALERT
    assert got["reason"] == CTRL_REASON_RULE_ALERT
    assert got["rule_reason"] == RULE_REASON_CANCEL_SIZE
    assert got["symbol_id"] == 0xA001
    assert got["msg_seq"] == 21
    assert got["order_ref"] == 0x2222
    assert got["price"] == 50_000


@cocotb.test()
async def execute_deletes_empty_cache_entry_then_later_cancel_misses(dut):
    await start(dut)

    await send_event(dut, add_event(seq=30, order=0x3333, shares=25))
    await assert_no_tx(dut, cycles=35)
    await wait_idle(dut)

    await send_event(dut, execute_event(seq=31, order=0x3333, shares=25))
    await assert_no_tx(dut, cycles=45)
    await wait_idle(dut)

    await send_event(dut, cancel_event(seq=32, order=0x3333, shares=1))
    got = await wait_tx(dut)

    assert got["action"] == CTRL_ACTION_ALERT
    assert got["reason"] == CTRL_REASON_CACHE_MISS
    assert got["msg_seq"] == 32
    assert got["order_ref"] == 0x3333


@cocotb.test()
async def unsupported_and_cache_miss_emit_alerts(dut):
    await start(dut)

    unsupported = encode_decision_event(
        itch={
            "unsupported": 1,
            "msg_type": ord("Q"),
            "msg_seq": 40,
            "order_ref": 0x4444,
        }
    )
    await send_event(dut, unsupported)
    got = await wait_tx(dut)
    assert got["action"] == CTRL_ACTION_ALERT
    assert got["reason"] == CTRL_REASON_UNSUPPORTED
    assert got["msg_seq"] == 40

    await wait_idle(dut)
    await send_event(dut, cancel_event(seq=41, order=0x9999))
    got = await wait_tx(dut)
    assert got["action"] == CTRL_ACTION_ALERT
    assert got["reason"] == CTRL_REASON_CACHE_MISS
    assert got["order_ref"] == 0x9999


@cocotb.test()
async def replace_is_unsupported_and_does_not_insert_order(dut):
    await start(dut)

    old_order = 0xA100
    new_order = 0xA101
    replace = encode_decision_event(
        itch={
            "msg_type": MSG_ORDER_REPLACE,
            "msg_seq": 42,
            "order_ref": old_order,
            "new_order_ref": new_order,
            "stock": STOCK_AAPL,
            "side": SIDE_BUY,
            "shares": 250,
            "price": 12_345,
        }
    )
    await send_event(dut, replace)
    got = await wait_tx(dut)

    assert got["action"] == CTRL_ACTION_ALERT
    assert got["reason"] == CTRL_REASON_UNSUPPORTED
    assert got["msg_seq"] == 42
    assert got["order_ref"] == old_order

    # If Replace had followed the old Add path, the old reference would now be
    # cached. A cancel must instead miss, proving no cache mutation occurred.
    await wait_idle(dut)
    await send_event(dut, cancel_event(seq=43, order=old_order, shares=1))
    got = await wait_tx(dut)
    assert got["action"] == CTRL_ACTION_ALERT
    assert got["reason"] == CTRL_REASON_CACHE_MISS
    assert got["order_ref"] == old_order


@cocotb.test()
async def cancel_missing_order_does_not_corrupt_known_symbol_state(dut):
    await start(dut)
    await write_rule(
        dut,
        0,
        max_bid_cancelled_shares=150,
        max_abs_imbalance=12_000,
    )

    await send_event(dut, add_event(seq=42, order=0x4200, shares=100))
    await assert_no_tx(dut, cycles=35)
    await wait_idle(dut)

    await send_event(dut, cancel_event(seq=43, order=0xDEAD_BEEF, shares=1000))
    got = await wait_tx(dut)
    assert got["action"] == CTRL_ACTION_ALERT
    assert got["reason"] == CTRL_REASON_CACHE_MISS
    assert got["order_ref"] == 0xDEAD_BEEF

    await wait_idle(dut)
    await send_event(dut, cancel_event(seq=44, order=0x4200, shares=100))
    await assert_no_tx(dut, cycles=60)
    await wait_idle(dut)

    await send_event(dut, cancel_event(seq=45, order=0x4200, shares=1))
    got = await wait_tx(dut)
    assert got["action"] == CTRL_ACTION_ALERT
    assert got["reason"] == CTRL_REASON_CACHE_MISS
    assert got["order_ref"] == 0x4200


@cocotb.test()
async def execute_missing_order_reports_cache_miss_without_state_update(dut):
    await start(dut)

    await send_event(dut, execute_event(seq=46, order=0xBAD0, shares=25))
    got = await wait_tx(dut)

    assert got["action"] == CTRL_ACTION_ALERT
    assert got["reason"] == CTRL_REASON_CACHE_MISS
    assert got["msg_seq"] == 46
    assert got["order_ref"] == 0xBAD0


@cocotb.test()
async def delete_existing_order_removes_cache_entry_and_later_execute_misses(dut):
    await start(dut)
    await write_rule(
        dut,
        0,
        max_bid_cancelled_shares=50,
        max_abs_imbalance=12_000,
    )

    await send_event(dut, add_event(seq=47, order=0xD100, shares=75))
    await assert_no_tx(dut, cycles=35)
    await wait_idle(dut)

    await send_event(dut, delete_event(seq=48, order=0xD100))
    got = await wait_tx(dut)
    assert got["action"] == CTRL_ACTION_ALERT
    assert got["reason"] == CTRL_REASON_RULE_ALERT
    assert got["rule_reason"] == RULE_REASON_CANCEL_SIZE
    assert got["order_ref"] == 0xD100

    await wait_idle(dut)
    await send_event(dut, execute_event(seq=49, order=0xD100, shares=1))
    got = await wait_tx(dut)
    assert got["action"] == CTRL_ACTION_ALERT
    assert got["reason"] == CTRL_REASON_CACHE_MISS
    assert got["order_ref"] == 0xD100


@cocotb.test()
async def controller_cache_holds_four_same_set_orders_then_flags_evicted_fifth(dut):
    await start(dut)

    same_set_ids = [(tag << 5) | 0x7 for tag in (0x10, 0x20, 0x30, 0x40, 0x50)]

    for i, order_id in enumerate(same_set_ids[:4]):
        await send_event(
            dut,
            add_event(seq=90 + i, order=order_id, shares=100 + i, price=10_000 + i),
        )
        await assert_no_tx(dut, cycles=35)
        await wait_idle(dut)

    for i, order_id in enumerate(same_set_ids[:4]):
        await send_event(dut, cancel_event(seq=100 + i, order=order_id, shares=1))
        await assert_no_tx(dut, cycles=45)
        await wait_idle(dut)

    await send_event(dut, add_event(seq=110, order=same_set_ids[4], shares=500))
    await assert_no_tx(dut, cycles=35)
    await wait_idle(dut)

    await send_event(dut, cancel_event(seq=111, order=same_set_ids[0], shares=1))
    got = await wait_tx(dut)
    assert got["action"] == CTRL_ACTION_ALERT
    assert got["reason"] == CTRL_REASON_CACHE_MISS
    assert got["order_ref"] == same_set_ids[0]


@cocotb.test()
async def each_rx_status_has_a_defined_controller_action(dut):
    await start(dut)

    cases = [
        (RX_STATUS_GAP, CTRL_ACTION_ALERT, CTRL_REASON_GAP),
        (RX_STATUS_DUPLICATE, CTRL_ACTION_ALERT, CTRL_REASON_DUPLICATE),
        (RX_STATUS_PARSE_ERROR, CTRL_ACTION_RISK_BLOCK, CTRL_REASON_PARSE_ERROR),
        (RX_STATUS_SESSION_CHANGE, CTRL_ACTION_STATE_RESET, CTRL_REASON_SESSION_CHANGE),
        (RX_STATUS_UNHEALTHY, CTRL_ACTION_RISK_BLOCK, CTRL_REASON_UNHEALTHY),
        (RX_STATUS_OVERFLOW, CTRL_ACTION_RISK_BLOCK, CTRL_REASON_OVERFLOW),
    ]

    for seq, (status, action, reason) in enumerate(cases, start=50):
        await send_event(
            dut,
            encode_decision_event(
                itch={"msg_seq": seq, "order_ref": 0x5000 + seq},
                rx_status=status,
            ),
        )
        got = await wait_tx(dut)
        assert got["action"] == action
        assert got["reason"] == reason
        assert got["msg_seq"] == seq
        await wait_idle(dut)


@cocotb.test()
async def event_level_parse_error_blocks_and_feed_healthy_is_diagnostic(dut):
    await start(dut)

    await send_event(
        dut,
        encode_decision_event(
            itch={"msg_seq": 60, "parse_error": 1},
        ),
    )
    got = await wait_tx(dut)
    assert got["action"] == CTRL_ACTION_RISK_BLOCK
    assert got["reason"] == CTRL_REASON_PARSE_ERROR

    await wait_idle(dut)
    await send_event(
        dut,
        encode_decision_event(
            itch={"msg_seq": 61},
            feed_healthy=0,
        ),
    )
    for _ in range(100):
        await RisingEdge(dut.clk)
        await Timer(1, unit="ns")
        assert int(dut.tx_action_valid.value) == 0
    await wait_idle(dut)

    dut.tx_action_ready.value = 0
    dut.recovery_feed_unhealthy.value = 1
    await RisingEdge(dut.clk)
    await Timer(1, unit="ns")
    dut.recovery_feed_unhealthy.value = 0
    got = await wait_tx(dut, consume=False)
    assert got["action"] == CTRL_ACTION_RISK_BLOCK
    assert got["reason"] == CTRL_REASON_UNHEALTHY
    dut.tx_action_ready.value = 1
    await RisingEdge(dut.clk)
    await Timer(1, unit="ns")


@cocotb.test()
async def external_overflow_and_recovery_unhealthy_clear_state(dut):
    await start(dut)

    dut.tx_action_ready.value = 0
    dut.normal_fifo_overflow.value = 1
    await RisingEdge(dut.clk)
    await Timer(1, unit="ns")
    dut.normal_fifo_overflow.value = 0
    got = await wait_tx(dut, consume=False)
    assert got["action"] == CTRL_ACTION_RISK_BLOCK
    assert got["reason"] == CTRL_REASON_OVERFLOW
    dut.tx_action_ready.value = 1
    await RisingEdge(dut.clk)
    await Timer(1, unit="ns")

    await wait_idle(dut)
    dut.tx_action_ready.value = 0
    dut.recovery_feed_unhealthy.value = 1
    await RisingEdge(dut.clk)
    await Timer(1, unit="ns")
    dut.recovery_feed_unhealthy.value = 0
    got = await wait_tx(dut, consume=False)
    assert got["action"] == CTRL_ACTION_RISK_BLOCK
    assert got["reason"] == CTRL_REASON_UNHEALTHY
    dut.tx_action_ready.value = 1
    await RisingEdge(dut.clk)
    await Timer(1, unit="ns")


@cocotb.test()
async def recovery_request_has_priority_and_backpressure(dut):
    await start(dut)

    dut.tx_action_ready.value = 0
    dut.recovery_request_seq.value = 0xABC
    dut.recovery_request_valid.value = 1
    await RisingEdge(dut.clk)
    await Timer(1, unit="ns")

    assert int(dut.tx_action_valid.value) == 1
    assert int(dut.recovery_request_ready.value) == 0
    got = decode_tx_action(dut.tx_action.value)
    assert got["action"] == CTRL_ACTION_RECOVERY_REQUEST
    assert got["reason"] == CTRL_REASON_RECOVERY_REQUEST
    assert got["msg_seq"] == 0xABC

    dut.tx_action_ready.value = 1
    await Timer(1, unit="ns")
    assert int(dut.recovery_request_ready.value) == 1
    await RisingEdge(dut.clk)
    await Timer(1, unit="ns")
    dut.recovery_request_valid.value = 0

    await RisingEdge(dut.clk)
    await Timer(1, unit="ns")
    assert int(dut.tx_action_valid.value) == 0


@cocotb.test()
async def recovered_event_is_processed_while_normal_fifo_is_frozen(dut):
    await start(dut)
    await write_rule(
        dut,
        0,
        max_bid_live_shares=10,
        max_abs_imbalance=0,
    )

    dut.recovery_freeze_normal_fifo.value = 1
    dut.normal_event.value = add_event(seq=70, shares=100)
    dut.normal_event_valid.value = 1
    await RisingEdge(dut.clk)
    await Timer(1, unit="ns")
    assert int(dut.normal_event_ready.value) == 0

    await send_event(dut, add_event(seq=71, shares=100), recovered=True)
    dut.normal_event_valid.value = 0
    got = await wait_tx(dut)

    assert got["action"] == CTRL_ACTION_ALERT
    assert got["reason"] == CTRL_REASON_RULE_ALERT
    assert got["msg_seq"] == 71


@cocotb.test()
async def tx_backpressure_holds_action_and_blocks_new_events(dut):
    await start(dut)
    await write_rule(
        dut,
        0,
        max_bid_live_shares=10,
        max_abs_imbalance=0,
    )

    dut.tx_action_ready.value = 0
    await send_event(dut, add_event(seq=80, shares=100))

    got = await wait_tx(dut, consume=False)
    assert got["msg_seq"] == 80
    assert int(dut.normal_event_ready.value) == 0

    for _ in range(4):
        await RisingEdge(dut.clk)
        await Timer(1, unit="ns")
        assert int(dut.tx_action_valid.value) == 1
        assert int(dut.normal_event_ready.value) == 0

    dut.tx_action_ready.value = 1
    await RisingEdge(dut.clk)
    await Timer(1, unit="ns")
    await wait_idle(dut)

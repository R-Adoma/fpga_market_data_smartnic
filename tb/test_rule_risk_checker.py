import cocotb
from cocotb.triggers import Timer

RULE_ACTION_NO_ACTION = 0
RULE_ACTION_ALERT = 1
RULE_ACTION_RISK_BLOCK = 2

RULE_REASON_NONE = 0x00
RULE_REASON_DISABLED = 0x01
RULE_REASON_STALE = 0x02
RULE_REASON_BID_SIZE = 0x03
RULE_REASON_ASK_SIZE = 0x04
RULE_REASON_CANCEL_SIZE = 0x05
RULE_REASON_EXEC_SIZE = 0x06
RULE_REASON_IMBALANCE = 0x07
RULE_REASON_FEED_UNHEALTHY = 0x08

SYMBOL_STATE_FIELDS = [
    ("valid", 1),
    ("symbol_id", 16),
    ("bid_live_shares", 32),
    ("ask_live_shares", 32),
    ("bid_added_shares", 32),
    ("ask_added_shares", 32),
    ("bid_cancelled_shares", 32),
    ("ask_cancelled_shares", 32),
    ("bid_executed_shares", 32),
    ("ask_executed_shares", 32),
    ("last_price", 32),
    ("last_event_ts", 32),
    ("event_count", 16),
    ("stale", 1),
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

RULE_RESULT_FIELDS = [
    ("valid", 1),
    ("action", 2),
    ("reason", 8),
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


def encode_symbol_state(**kwargs):
    defaults = {
        "valid": 1,
        "symbol_id": 0x1234,
        "bid_live_shares": 100,
        "ask_live_shares": 120,
        "last_price": 100_000,
        "last_event_ts": 1000,
        "event_count": 1,
        "stale": 0,
    }
    defaults.update(kwargs)
    return _encode(SYMBOL_STATE_FIELDS, defaults)


def encode_rule_config(**kwargs):
    defaults = {
        "enabled": 1,
        "max_bid_live_shares": 1000,
        "max_ask_live_shares": 1000,
        "max_bid_cancelled_shares": 500,
        "max_ask_cancelled_shares": 500,
        "max_bid_executed_shares": 700,
        "max_ask_executed_shares": 700,
        "max_abs_imbalance": 600,
        "stale_timeout_cycles": 10_000,
    }
    defaults.update(kwargs)
    return _encode(RULE_CONFIG_FIELDS, defaults)


def decode_rule_result(value):
    return _decode(value, RULE_RESULT_FIELDS)


async def settle(dut):
    await Timer(1, unit="ns")
    return decode_rule_result(dut.rule_result.value)


async def drive(dut, *, valid=1, healthy=1, current_ts=1100, state=None, cfg=None):
    dut.eval_valid.value = valid
    dut.feed_healthy.value = healthy
    dut.current_ts.value = current_ts
    dut.symbol_state.value = state if state is not None else encode_symbol_state()
    dut.rule_config.value = cfg if cfg is not None else encode_rule_config()
    return await settle(dut)


@cocotb.test()
async def invalid_eval_suppresses_result(dut):
    got = await drive(dut, valid=0)
    assert got == {
        "valid": 0,
        "action": RULE_ACTION_NO_ACTION,
        "reason": RULE_REASON_NONE,
    }


@cocotb.test()
async def normal_state_produces_no_action(dut):
    got = await drive(dut)
    assert got["valid"] == 1
    assert got["action"] == RULE_ACTION_NO_ACTION
    assert got["reason"] == RULE_REASON_NONE


@cocotb.test()
async def disabled_rule_is_no_action_with_disabled_reason(dut):
    got = await drive(dut, cfg=encode_rule_config(enabled=0))
    assert got["valid"] == 1
    assert got["action"] == RULE_ACTION_NO_ACTION
    assert got["reason"] == RULE_REASON_DISABLED


@cocotb.test()
async def unhealthy_feed_blocks_before_threshold_alerts(dut):
    state = encode_symbol_state(bid_live_shares=10_000)
    got = await drive(dut, healthy=0, state=state)
    assert got["valid"] == 1
    assert got["action"] == RULE_ACTION_RISK_BLOCK
    assert got["reason"] == RULE_REASON_FEED_UNHEALTHY


@cocotb.test()
async def stale_state_blocks(dut):
    got = await drive(dut, state=encode_symbol_state(stale=1))
    assert got["action"] == RULE_ACTION_RISK_BLOCK
    assert got["reason"] == RULE_REASON_STALE


@cocotb.test()
async def age_timeout_marks_state_stale(dut):
    cfg = encode_rule_config(stale_timeout_cycles=50)
    state = encode_symbol_state(last_event_ts=1000)
    got = await drive(dut, current_ts=1100, state=state, cfg=cfg)
    assert got["action"] == RULE_ACTION_RISK_BLOCK
    assert got["reason"] == RULE_REASON_STALE


@cocotb.test()
async def live_bid_and_ask_thresholds_alert(dut):
    got = await drive(dut, state=encode_symbol_state(bid_live_shares=1001))
    assert got["action"] == RULE_ACTION_ALERT
    assert got["reason"] == RULE_REASON_BID_SIZE

    got = await drive(dut, state=encode_symbol_state(ask_live_shares=1001))
    assert got["action"] == RULE_ACTION_ALERT
    assert got["reason"] == RULE_REASON_ASK_SIZE


@cocotb.test()
async def cancel_and_execute_thresholds_alert(dut):
    got = await drive(dut, state=encode_symbol_state(bid_cancelled_shares=501))
    assert got["action"] == RULE_ACTION_ALERT
    assert got["reason"] == RULE_REASON_CANCEL_SIZE

    got = await drive(dut, state=encode_symbol_state(ask_executed_shares=701))
    assert got["action"] == RULE_ACTION_ALERT
    assert got["reason"] == RULE_REASON_EXEC_SIZE


@cocotb.test()
async def imbalance_threshold_alerts(dut):
    state = encode_symbol_state(bid_live_shares=900, ask_live_shares=100)
    got = await drive(dut, state=state)
    assert got["action"] == RULE_ACTION_ALERT
    assert got["reason"] == RULE_REASON_IMBALANCE


@cocotb.test()
async def zero_threshold_disables_that_specific_check(dut):
    cfg = encode_rule_config(
        max_bid_live_shares=0,
        max_ask_live_shares=20_000,
        max_abs_imbalance=20_000,
    )
    state = encode_symbol_state(bid_live_shares=10_000, ask_live_shares=9_900)
    got = await drive(dut, state=state, cfg=cfg)
    assert got["action"] == RULE_ACTION_NO_ACTION
    assert got["reason"] == RULE_REASON_NONE

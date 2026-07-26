import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge, ReadOnly, Timer

CTRL_ACTION_ALERT = 1
CTRL_ACTION_RISK_BLOCK = 2
CTRL_ACTION_RECOVERY_REQUEST = 3

CTRL_REASON_RULE_ALERT = 0x01
CTRL_REASON_RULE_RISK_BLOCK = 0x02
CTRL_REASON_RECOVERY_REQUEST = 0x0C

RULE_REASON_NONE = 0x00
RULE_REASON_IMBALANCE = 0x07
RULE_REASON_STALE = 0x02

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


def encode_tx_action(**kwargs):
    defaults = {
        "valid": 1,
        "action": CTRL_ACTION_ALERT,
        "reason": CTRL_REASON_RULE_ALERT,
        "rule_reason": RULE_REASON_IMBALANCE,
        "symbol_id": 0x1111,
        "msg_seq": 1,
        "order_ref": 0xABC,
        "price": 100_000,
        "shares": 100,
        "timestamp": 0x1111_2222,
    }
    defaults.update(kwargs)
    return _encode(TX_ACTION_FIELDS, defaults)


async def reset_dut(dut):
    dut.rst.value = 1
    dut.clear.value = 0
    dut.s_action_valid.value = 0
    dut.s_action.value = 0
    dut.m_axis_tready.value = 1
    await RisingEdge(dut.clk)
    await RisingEdge(dut.clk)
    dut.rst.value = 0
    await RisingEdge(dut.clk)


async def push_action(dut, action_value):
    dut.s_action.value = action_value
    dut.s_action_valid.value = 1

    while True:
        await ReadOnly()
        ready = int(dut.s_action_ready.value)
        await RisingEdge(dut.clk)
        if ready:
            break

    dut.s_action_valid.value = 0
    dut.s_action.value = 0


async def collect_frame(dut, max_cycles=250):
    frame = []

    for _ in range(max_cycles):
        await ReadOnly()
        if int(dut.m_axis_tvalid.value) and int(dut.m_axis_tready.value):
            frame.append(int(dut.m_axis_tdata.value))
            if int(dut.m_axis_tlast.value):
                await RisingEdge(dut.clk)
                return bytes(frame)
        await RisingEdge(dut.clk)

    raise AssertionError("Timed out waiting for TX frame")


def action_byte(frame):
    return frame[20]


def reason_byte(frame):
    return frame[21]


def msg_seq(frame):
    return int.from_bytes(frame[26:34], "big")


@cocotb.test()
async def queues_two_actions_and_serializes_them_in_order(dut):
    cocotb.start_soon(Clock(dut.clk, 8, unit="ns").start())
    await reset_dut(dut)

    dut.m_axis_tready.value = 0

    await push_action(dut, encode_tx_action(msg_seq=10))
    await push_action(
        dut,
        encode_tx_action(
            action=CTRL_ACTION_RISK_BLOCK,
            reason=CTRL_REASON_RULE_RISK_BLOCK,
            rule_reason=RULE_REASON_STALE,
            msg_seq=11,
        ),
    )

    await ReadOnly()
    assert int(dut.fifo_empty.value) == 0

    await RisingEdge(dut.clk)
    dut.m_axis_tready.value = 1

    frame0 = await collect_frame(dut)
    frame1 = await collect_frame(dut)

    assert action_byte(frame0) == CTRL_ACTION_ALERT
    assert reason_byte(frame0) == CTRL_REASON_RULE_ALERT
    assert msg_seq(frame0) == 10

    assert action_byte(frame1) == CTRL_ACTION_RISK_BLOCK
    assert reason_byte(frame1) == CTRL_REASON_RULE_RISK_BLOCK
    assert msg_seq(frame1) == 11
    await ReadOnly()
    assert int(dut.frame_count.value) == 2


@cocotb.test()
async def clear_flushes_pending_fifo_action(dut):
    cocotb.start_soon(Clock(dut.clk, 8, unit="ns").start())
    await reset_dut(dut)

    dut.m_axis_tready.value = 0
    await push_action(dut, encode_tx_action(msg_seq=20))
    await push_action(
        dut,
        encode_tx_action(
            action=CTRL_ACTION_RECOVERY_REQUEST,
            reason=CTRL_REASON_RECOVERY_REQUEST,
            rule_reason=RULE_REASON_NONE,
            msg_seq=21,
        ),
    )

    dut.clear.value = 1
    await RisingEdge(dut.clk)
    dut.clear.value = 0
    await RisingEdge(dut.clk)

    await ReadOnly()
    assert int(dut.fifo_empty.value) == 1

    await RisingEdge(dut.clk)
    dut.m_axis_tready.value = 1
    await Timer(500, unit="ns")
    assert int(dut.frame_count.value) == 0


@cocotb.test()
async def recovery_request_packet_survives_fifo_path(dut):
    cocotb.start_soon(Clock(dut.clk, 8, unit="ns").start())
    await reset_dut(dut)

    missing_seq = 0x1234_5678_9ABC_DEF0
    await push_action(
        dut,
        encode_tx_action(
            action=CTRL_ACTION_RECOVERY_REQUEST,
            reason=CTRL_REASON_RECOVERY_REQUEST,
            rule_reason=RULE_REASON_NONE,
            symbol_id=0,
            msg_seq=missing_seq,
            order_ref=0,
            price=0,
            shares=0,
        ),
    )

    frame = await collect_frame(dut)
    assert frame[14:19] == b"SMNIC"
    assert action_byte(frame) == CTRL_ACTION_RECOVERY_REQUEST
    assert reason_byte(frame) == CTRL_REASON_RECOVERY_REQUEST
    assert msg_seq(frame) == missing_seq

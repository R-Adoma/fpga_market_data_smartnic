import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge, ReadOnly

CTRL_ACTION_ALERT = 1
CTRL_ACTION_RECOVERY_REQUEST = 3

CTRL_REASON_RULE_ALERT = 0x01
CTRL_REASON_RECOVERY_REQUEST = 0x0C

RULE_REASON_NONE = 0x00
RULE_REASON_IMBALANCE = 0x07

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
        "symbol_id": 0x1234,
        "msg_seq": 0x0102_0304_0506_0708,
        "order_ref": 0x1112_1314_1516_1718,
        "price": 123_456,
        "shares": 900,
        "timestamp": 0xAABB_CCDD,
    }
    defaults.update(kwargs)
    return _encode(TX_ACTION_FIELDS, defaults)


async def reset_dut(dut):
    dut.rst.value = 1
    dut.clear.value = 0
    dut.action_valid.value = 0
    dut.action_in.value = 0
    dut.m_axis_tready.value = 1
    await RisingEdge(dut.clk)
    await RisingEdge(dut.clk)
    dut.rst.value = 0
    await RisingEdge(dut.clk)


async def start_action(dut, action_value):
    dut.action_in.value = action_value
    dut.action_valid.value = 1

    while True:
        await ReadOnly()
        ready = int(dut.action_ready.value)
        await RisingEdge(dut.clk)
        if ready:
            break

    dut.action_valid.value = 0
    dut.action_in.value = 0


async def collect_frame(dut, max_cycles=200):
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


async def send_and_collect(dut, action_value):
    await start_action(dut, action_value)
    return await collect_frame(dut)


def assert_common_header(frame):
    assert len(frame) == 60
    assert frame[0:6] == bytes.fromhex("ffffffffffff")
    assert frame[6:12] == bytes.fromhex("020000000001")
    assert frame[12:14] == bytes.fromhex("88b6")
    assert frame[14:19] == b"SMNIC"
    assert frame[19] == 2


@cocotb.test()
async def serializes_alert_frame_with_expected_layout(dut):
    cocotb.start_soon(Clock(dut.clk, 8, unit="ns").start())
    await reset_dut(dut)

    frame = await send_and_collect(dut, encode_tx_action())

    assert_common_header(frame)
    assert frame[20] == CTRL_ACTION_ALERT
    assert frame[21] == CTRL_REASON_RULE_ALERT
    assert frame[22] == RULE_REASON_IMBALANCE
    assert frame[23] == 1
    assert int.from_bytes(frame[24:26], "big") == 0x1234
    assert int.from_bytes(frame[26:34], "big") == 0x0102_0304_0506_0708
    assert int.from_bytes(frame[34:42], "big") == 0x1112_1314_1516_1718
    assert int.from_bytes(frame[42:46], "big") == 123_456
    assert int.from_bytes(frame[46:50], "big") == 900
    assert int.from_bytes(frame[50:54], "big") == 0xAABB_CCDD
    assert frame[54:60] == bytes(6)
    await ReadOnly()
    assert int(dut.frame_count.value) == 1


@cocotb.test()
async def serializes_recovery_request_sequence(dut):
    cocotb.start_soon(Clock(dut.clk, 8, unit="ns").start())
    await reset_dut(dut)

    missing_seq = 0x0000_0000_0000_1234
    frame = await send_and_collect(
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
            timestamp=0x1020_3040,
        ),
    )

    assert_common_header(frame)
    assert frame[20] == CTRL_ACTION_RECOVERY_REQUEST
    assert frame[21] == CTRL_REASON_RECOVERY_REQUEST
    assert frame[22] == RULE_REASON_NONE
    assert int.from_bytes(frame[26:34], "big") == missing_seq
    assert int.from_bytes(frame[50:54], "big") == 0x1020_3040


@cocotb.test()
async def holds_last_byte_under_backpressure(dut):
    cocotb.start_soon(Clock(dut.clk, 8, unit="ns").start())
    await reset_dut(dut)

    await start_action(dut, encode_tx_action())

    frame = []

    while len(frame) < 59:
        await ReadOnly()
        if int(dut.m_axis_tvalid.value) and int(dut.m_axis_tready.value):
            frame.append(int(dut.m_axis_tdata.value))
        await RisingEdge(dut.clk)

    dut.m_axis_tready.value = 0
    held_last_values = []
    for _ in range(3):
        await RisingEdge(dut.clk)
        await ReadOnly()
        held_last_values.append((int(dut.m_axis_tdata.value), int(dut.m_axis_tlast.value)))

    await RisingEdge(dut.clk)
    dut.m_axis_tready.value = 1

    while True:
        await ReadOnly()
        if int(dut.m_axis_tvalid.value) and int(dut.m_axis_tready.value):
            frame.append(int(dut.m_axis_tdata.value))
            if int(dut.m_axis_tlast.value):
                await RisingEdge(dut.clk)
                break
        await RisingEdge(dut.clk)

    assert len(frame) == 60
    assert held_last_values == [(0, 1), (0, 1), (0, 1)]
    await ReadOnly()
    assert int(dut.frame_count.value) == 1


@cocotb.test()
async def ready_is_low_while_sending(dut):
    cocotb.start_soon(Clock(dut.clk, 8, unit="ns").start())
    await reset_dut(dut)

    dut.m_axis_tready.value = 0
    await start_action(dut, encode_tx_action())

    await ReadOnly()
    assert int(dut.m_axis_tvalid.value) == 1
    assert int(dut.action_ready.value) == 0

    await RisingEdge(dut.clk)
    dut.m_axis_tready.value = 1
    frame = await collect_frame(dut)
    assert len(frame) == 60

    await ReadOnly()
    assert int(dut.action_ready.value) == 1

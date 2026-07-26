import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge, Timer

MSG_ADD_ORDER = 0x41
MSG_ADD_ORDER_MPID = 0x46
MSG_ORDER_EXECUTED = 0x45
MSG_ORDER_EXEC_PRICE = 0x43
MSG_ORDER_CANCEL = 0x58
MSG_ORDER_DELETE = 0x44
MSG_ORDER_REPLACE = 0x55
MSG_SYSTEM_EVENT = 0x53
SIDE_BUY = 0x42
SIDE_SELL = 0x53

SYMBOL_UPDATE_FIELDS = [
    ("symbol_id", 16),
    ("msg_type", 8),
    ("side", 8),
    ("shares", 32),
    ("price", 32),
    ("timestamp", 32),
    ("stale", 1),
]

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

def encode_symbol_update(symbol_id, msg_type, side, shares, price, timestamp, stale=0):
    return _encode(
            SYMBOL_UPDATE_FIELDS,
            {
                "symbol_id": symbol_id,
                "msg_type": msg_type,
                "side": side,
                "shares": shares,
                "price": price,
                "timestamp": timestamp,
                "stale": stale,
            },
    )

def decode_symbol_state(dut):
    return _decode(dut.state_out.value, SYMBOL_STATE_FIELDS)


def side_value(side):
    if side == "bid":
        return SIDE_BUY
    elif side == "ask":
        return SIDE_SELL
    raise ValueError(f"unknown side {side!r}")


async def send_update(
    dut,
    *,
    symbol_id,
    msg_type,
    side,
    shares,
    price,
    timestamp,
    update_index=0,
    stale=0,
):

    await RisingEdge(dut.clk)
    await Timer(1, unit="ns")

    dut.update_in.value = encode_symbol_update(
        symbol_id=symbol_id,
        msg_type=msg_type,
        side=side_value(side),
        shares=shares,
        price=price,
        timestamp=timestamp,
        stale=stale,
    )
    dut.update_index.value = update_index
    dut.update_valid.value = 1

    while int(dut.update_ready.value) == 0:
        await RisingEdge(dut.clk)

    await RisingEdge(dut.clk)
    await Timer(1, unit="ns")
    dut.update_valid.value = 0

    for _ in range(8):
        if int(dut.state_valid.value) == 1:
            return decode_symbol_state(dut)
        await RisingEdge(dut.clk)
        await Timer(1, unit="ns")

    raise AssertionError("symbol state response did not arrive")


async def add_update(dut, symbol_id, side, shares, price, timestamp, update_index=0, stale=0):
    return await send_update(
        dut,
        symbol_id=symbol_id,
        msg_type=MSG_ADD_ORDER,
        side=side,
        shares=shares,
        price=price,
        timestamp=timestamp,
        update_index=update_index,
        stale=stale,
    )


async def add_mpid_update(dut, symbol_id, side, shares, price, timestamp, update_index=0, stale=0):
    return await send_update(
        dut,
        symbol_id=symbol_id,
        msg_type=MSG_ADD_ORDER_MPID,
        side=side,
        shares=shares,
        price=price,
        timestamp=timestamp,
        update_index=update_index,
        stale=stale,
    )


async def cancel_update(dut, symbol_id, side, shares, price, timestamp, update_index=0, stale=0):
    return await send_update(
        dut,
        symbol_id=symbol_id,
        msg_type=MSG_ORDER_CANCEL,
        side=side,
        shares=shares,
        price=price,
        timestamp=timestamp,
        update_index=update_index,
        stale=stale,
    )


async def delete_update(dut, symbol_id, side, shares, price, timestamp, update_index=0, stale=0):
    return await send_update(
        dut,
        symbol_id=symbol_id,
        msg_type=MSG_ORDER_DELETE,
        side=side,
        shares=shares,
        price=price,
        timestamp=timestamp,
        update_index=update_index,
        stale=stale,
    )


async def replace_update(dut, symbol_id, side, shares, price, timestamp, update_index=0, stale=0):
    return await send_update(
        dut,
        symbol_id=symbol_id,
        msg_type=MSG_ORDER_REPLACE,
        side=side,
        shares=shares,
        price=price,
        timestamp=timestamp,
        update_index=update_index,
        stale=stale,
    )


async def system_event_update(dut, symbol_id, timestamp, update_index=0, stale=0):
    return await send_update(
        dut,
        symbol_id=symbol_id,
        msg_type=MSG_SYSTEM_EVENT,
        side="bid",
        shares=0,
        price=0,
        timestamp=timestamp,
        update_index=update_index,
        stale=stale,
    )


async def execute_update(
    dut,
    symbol_id,
    side,
    shares,
    price,
    timestamp,
    update_index=0,
    stale=0,
    msg_type=MSG_ORDER_EXECUTED,
):
    return await send_update(
        dut,
        symbol_id=symbol_id,
        msg_type=msg_type,
        side=side,
        shares=shares,
        price=price,
        timestamp=timestamp,
        update_index=update_index,
        stale=stale,
    )


async def reset_dut(dut):
    dut.rst.value = 1
    dut.update_valid.value = 0
    dut.update_index.value = 0
    dut.update_in.value = 0
    dut.state_ready.value = 1

    await RisingEdge(dut.clk)
    await RisingEdge(dut.clk)

    dut.rst.value = 0
    await RisingEdge(dut.clk)
    await Timer(1, unit="ns")


@cocotb.test()
async def add_buy_updates_bid_state(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    state = await add_update(
        dut,
        symbol_id=0x1234,
        side="bid",
        shares=100,
        price=50_000,
        timestamp=10,
        update_index=0,
    )

    assert int(dut.state_valid.value) == 1
    assert int(dut.state_index.value) == 0
    assert state["valid"] == 1
    assert state["symbol_id"] == 0x1234
    assert state["bid_live_shares"] == 100
    assert state["bid_added_shares"] == 100
    assert state["ask_live_shares"] == 0
    assert state["ask_added_shares"] == 0
    assert state["last_price"] == 50_000
    assert state["last_event_ts"] == 10
    assert state["event_count"] == 1
    assert state["stale"] == 0

    state = await add_update(
        dut,
        symbol_id=0x1234,
        side="bid",
        shares=50,
        price=50_100,
        timestamp=11,
        update_index=0,
    )

    assert state["bid_live_shares"] == 150
    assert state["bid_added_shares"] == 150
    assert state["ask_live_shares"] == 0
    assert state["event_count"] == 2
    assert state["last_price"] == 50_100
    assert state["last_event_ts"] == 11

    state = await add_update(
        dut,
        symbol_id=0x1234,
        side="ask",
        shares=25,
        price=50_200,
        timestamp=12,
        update_index=0,
    )

    assert state["bid_live_shares"] == 150
    assert state["ask_live_shares"] == 25
    assert state["ask_added_shares"] == 25
    assert state["event_count"] == 3


@cocotb.test()
async def cancel_and_execute_update_live_shares(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    state = await add_update(dut, 0x1234, "bid", 100, 50_000, 10)
    assert state["bid_live_shares"] == 100
    assert state["bid_added_shares"] == 100

    state = await cancel_update(dut, 0x1234, "bid", 40, 49_900, 11)
    assert state["bid_live_shares"] == 60
    assert state["bid_cancelled_shares"] == 40
    assert state["bid_executed_shares"] == 0
    assert state["event_count"] == 2
    assert state["last_price"] == 49_900
    assert state["last_event_ts"] == 11

    state = await execute_update(dut, 0x1234, "bid", 10, 49_800, 12)
    assert state["bid_live_shares"] == 50
    assert state["bid_cancelled_shares"] == 40
    assert state["bid_executed_shares"] == 10
    assert state["event_count"] == 3


@cocotb.test()
async def ask_side_cancel_and_execute_are_separate(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    state = await add_update(dut, 0x4321, "ask", 200, 10_000, 20)
    assert state["ask_live_shares"] == 200
    assert state["ask_added_shares"] == 200
    assert state["bid_live_shares"] == 0

    state = await cancel_update(dut, 0x4321, "ask", 25, 10_010, 21)
    assert state["ask_live_shares"] == 175
    assert state["ask_cancelled_shares"] == 25
    assert state["bid_cancelled_shares"] == 0

    state = await execute_update(
        dut,
        0x4321,
        "ask",
        50,
        10_020,
        22,
        msg_type=MSG_ORDER_EXEC_PRICE,
    )
    assert state["ask_live_shares"] == 125
    assert state["ask_executed_shares"] == 50
    assert state["bid_executed_shares"] == 0
    assert state["event_count"] == 3


@cocotb.test()
async def cancel_and_execute_saturate_at_zero(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    state = await add_update(dut, 0xAAAA, "bid", 30, 1_000, 30)
    assert state["bid_live_shares"] == 30

    state = await cancel_update(dut, 0xAAAA, "bid", 100, 1_000, 31)
    assert state["bid_live_shares"] == 0
    assert state["bid_cancelled_shares"] == 100

    state = await add_update(dut, 0xAAAA, "ask", 20, 1_010, 32)
    assert state["ask_live_shares"] == 20

    state = await execute_update(dut, 0xAAAA, "ask", 99, 1_010, 33)
    assert state["ask_live_shares"] == 0
    assert state["ask_executed_shares"] == 99
    assert state["event_count"] == 4


@cocotb.test()
async def different_indices_keep_independent_state(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    state0 = await add_update(dut, 0x1111, "bid", 100, 1000, 40, update_index=0)
    state1 = await add_update(dut, 0x2222, "ask", 70, 2000, 41, update_index=1)

    assert state0["symbol_id"] == 0x1111
    assert state0["bid_live_shares"] == 100
    assert state1["symbol_id"] == 0x2222
    assert state1["ask_live_shares"] == 70

    state0 = await cancel_update(dut, 0x1111, "bid", 15, 1005, 42, update_index=0)
    assert int(dut.state_index.value) == 0
    assert state0["symbol_id"] == 0x1111
    assert state0["bid_live_shares"] == 85
    assert state0["ask_live_shares"] == 0

    state1 = await execute_update(dut, 0x2222, "ask", 20, 1995, 43, update_index=1)
    assert int(dut.state_index.value) == 1
    assert state1["symbol_id"] == 0x2222
    assert state1["ask_live_shares"] == 50
    assert state1["bid_live_shares"] == 0


@cocotb.test()
async def state_ready_backpressure_holds_update_ready_low(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    dut.state_ready.value = 0
    state = await add_update(dut, 0x9999, "bid", 10, 100, 50)
    assert int(dut.state_valid.value) == 1
    assert int(dut.update_ready.value) == 0
    assert state["bid_live_shares"] == 10

    await RisingEdge(dut.clk)
    await Timer(1, unit="ns")
    assert int(dut.update_ready.value) == 0

    dut.state_ready.value = 1
    await RisingEdge(dut.clk)
    await Timer(1, unit="ns")
    assert int(dut.update_ready.value) == 1


@cocotb.test()
async def add_with_mpid_counts_like_normal_add(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    state = await add_mpid_update(dut, 0x2468, "bid", 125, 12_500, 60)
    assert state["symbol_id"] == 0x2468
    assert state["bid_live_shares"] == 125
    assert state["bid_added_shares"] == 125
    assert state["ask_live_shares"] == 0
    assert state["event_count"] == 1


@cocotb.test()
async def delete_removes_live_shares_like_full_cancel(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    state = await add_update(dut, 0x1357, "ask", 90, 13_000, 70)
    assert state["ask_live_shares"] == 90

    state = await delete_update(dut, 0x1357, "ask", 90, 13_000, 71)
    assert state["ask_live_shares"] == 0
    assert state["ask_cancelled_shares"] == 90
    assert state["ask_executed_shares"] == 0
    assert state["event_count"] == 2


@cocotb.test()
async def replace_adds_new_order_contribution(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    state = await add_update(dut, 0xBEEF, "bid", 100, 20_000, 80)
    assert state["bid_live_shares"] == 100

    # Contract: the controller/order cache accounts for old-order removal.
    # This table treats U as the new replacement order contribution.
    state = await replace_update(dut, 0xBEEF, "bid", 150, 20_050, 81)
    assert state["bid_live_shares"] == 250
    assert state["bid_added_shares"] == 250
    assert state["bid_cancelled_shares"] == 0
    assert state["event_count"] == 2
    assert state["last_price"] == 20_050


@cocotb.test()
async def system_event_only_updates_bookkeeping_fields(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    state = await add_update(dut, 0xCAFE, "bid", 40, 3_000, 90)
    assert state["bid_live_shares"] == 40
    assert state["event_count"] == 1

    state = await system_event_update(dut, 0xCAFE, timestamp=91, stale=1)
    assert state["valid"] == 1
    assert state["symbol_id"] == 0xCAFE
    assert state["bid_live_shares"] == 40
    assert state["ask_live_shares"] == 0
    assert state["event_count"] == 1
    assert state["last_event_ts"] == 91
    assert state["stale"] == 1

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge

CACHE_OP_LOOKUP = 0
CACHE_OP_INSERT = 1
CACHE_OP_UPDATE = 2
CACHE_OP_DELETE = 3

SIDE_BUY = 0x42
SIDE_SELL = 0x53


def oid(tag, index):
    return (int(tag) << 3) | int(index)


async def reset_dut(dut):
    dut.rst.value = 1
    dut.cache_clear.value = 0
    dut.cache_freeze.value = 0
    dut.cmd_valid.value = 0
    dut.cmd_op.value = 0
    dut.cmd_order_id.value = 0
    dut.cmd_symbol_index.value = 0
    dut.cmd_side.value = 0
    dut.cmd_price.value = 0
    dut.cmd_remaining_shares.value = 0
    dut.resp_ready.value = 1

    await RisingEdge(dut.clk)
    await RisingEdge(dut.clk)
    dut.rst.value = 0
    await RisingEdge(dut.clk)


async def send_cmd(
    dut,
    op,
    order_id,
    symbol_index=0,
    side=SIDE_BUY,
    price=0,
    remaining=0,
):
    dut.cmd_op.value = op
    dut.cmd_order_id.value = order_id
    dut.cmd_symbol_index.value = symbol_index
    dut.cmd_side.value = side
    dut.cmd_price.value = price
    dut.cmd_remaining_shares.value = remaining
    dut.cmd_valid.value = 1

    await RisingEdge(dut.clk)
    assert int(dut.cmd_ready.value) == 1
    dut.cmd_valid.value = 0

    for _ in range(16):
        await RisingEdge(dut.clk)
        if int(dut.resp_valid.value) == 1:
            break
    else:
        raise AssertionError("cache response did not arrive")

    response = {
        "hit": int(dut.resp_hit.value),
        "blocked": int(dut.resp_blocked.value),
        "symbol_index": int(dut.resp_symbol_index.value),
        "side": int(dut.resp_side.value),
        "price": int(dut.resp_price.value),
        "remaining": int(dut.resp_remaining_shares.value),
        "set": int(dut.resp_set_index.value),
        "way": int(dut.resp_way_index.value),
    }

    for _ in range(16):
        if int(dut.cmd_ready.value) == 1:
            break
        await RisingEdge(dut.clk)
    else:
        raise AssertionError("cache did not become ready after response")

    return response


async def start(dut):
    cocotb.start_soon(Clock(dut.clk, 8, unit="ns").start())
    await reset_dut(dut)


@cocotb.test()
async def insert_then_lookup_hits(dut):
    await start(dut)

    order_id = oid(0x1234, 3)
    resp = await send_cmd(
        dut,
        CACHE_OP_INSERT,
        order_id,
        symbol_index=2,
        side=SIDE_SELL,
        price=125_000,
        remaining=900,
    )
    assert resp["hit"] == 0
    assert resp["set"] == 3

    resp = await send_cmd(dut, CACHE_OP_LOOKUP, order_id)
    assert resp["hit"] == 1
    assert resp["blocked"] == 0
    assert resp["symbol_index"] == 2
    assert resp["side"] == SIDE_SELL
    assert resp["price"] == 125_000
    assert resp["remaining"] == 900


@cocotb.test()
async def four_way_set_holds_four_colliding_orders(dut):
    await start(dut)

    ids = [oid(tag, 5) for tag in (0x10, 0x20, 0x30, 0x40)]

    for i, order_id in enumerate(ids):
        await send_cmd(
            dut,
            CACHE_OP_INSERT,
            order_id,
            symbol_index=i,
            side=SIDE_BUY if i % 2 == 0 else SIDE_SELL,
            price=1000 + i,
            remaining=100 + i,
        )

    for i, order_id in enumerate(ids):
        resp = await send_cmd(dut, CACHE_OP_LOOKUP, order_id)
        assert resp["hit"] == 1
        assert resp["symbol_index"] == i
        assert resp["price"] == 1000 + i
        assert resp["remaining"] == 100 + i


@cocotb.test()
async def fifth_colliding_insert_evicts_round_robin_way_zero(dut):
    await start(dut)

    ids = [oid(tag, 6) for tag in (0x10, 0x20, 0x30, 0x40, 0x50)]

    for i, order_id in enumerate(ids):
        await send_cmd(
            dut,
            CACHE_OP_INSERT,
            order_id,
            symbol_index=i & 0x3,
            price=2000 + i,
            remaining=200 + i,
        )

    resp = await send_cmd(dut, CACHE_OP_LOOKUP, ids[0])
    assert resp["hit"] == 0

    for order_id in ids[1:]:
        resp = await send_cmd(dut, CACHE_OP_LOOKUP, order_id)
        assert resp["hit"] == 1


@cocotb.test()
async def deleted_way_is_reused_before_evicting_live_entries(dut):
    await start(dut)

    ids = [oid(tag, 4) for tag in (0x11, 0x22, 0x33, 0x44)]
    replacement = oid(0x55, 4)

    for i, order_id in enumerate(ids):
        await send_cmd(
            dut,
            CACHE_OP_INSERT,
            order_id,
            symbol_index=i,
            price=3000 + i,
            remaining=300 + i,
        )

    resp = await send_cmd(dut, CACHE_OP_DELETE, ids[1])
    assert resp["hit"] == 1

    await send_cmd(
        dut,
        CACHE_OP_INSERT,
        replacement,
        symbol_index=3,
        side=SIDE_SELL,
        price=3555,
        remaining=355,
    )

    resp = await send_cmd(dut, CACHE_OP_LOOKUP, ids[1])
    assert resp["hit"] == 0

    for order_id in (ids[0], ids[2], ids[3], replacement):
        resp = await send_cmd(dut, CACHE_OP_LOOKUP, order_id)
        assert resp["hit"] == 1


@cocotb.test()
async def duplicate_insert_updates_existing_entry_without_consuming_a_way(dut):
    await start(dut)

    order_id = oid(0x66, 7)

    await send_cmd(
        dut,
        CACHE_OP_INSERT,
        order_id,
        symbol_index=0,
        side=SIDE_BUY,
        price=111,
        remaining=10,
    )

    resp = await send_cmd(
        dut,
        CACHE_OP_INSERT,
        order_id,
        symbol_index=2,
        side=SIDE_SELL,
        price=222,
        remaining=20,
    )
    assert resp["hit"] == 1

    resp = await send_cmd(dut, CACHE_OP_LOOKUP, order_id)
    assert resp["hit"] == 1
    assert resp["symbol_index"] == 2
    assert resp["side"] == SIDE_SELL
    assert resp["price"] == 222
    assert resp["remaining"] == 20

    for tag in (0x77, 0x88, 0x99):
        await send_cmd(dut, CACHE_OP_INSERT, oid(tag, 7), price=tag, remaining=tag)

    resp = await send_cmd(dut, CACHE_OP_LOOKUP, order_id)
    assert resp["hit"] == 1
    assert resp["price"] == 222


@cocotb.test()
async def response_backpressure_holds_ready_low_until_response_is_accepted(dut):
    await start(dut)

    dut.resp_ready.value = 0
    dut.cmd_op.value = CACHE_OP_INSERT
    dut.cmd_order_id.value = oid(0x123, 0)
    dut.cmd_symbol_index.value = 1
    dut.cmd_side.value = SIDE_BUY
    dut.cmd_price.value = 444
    dut.cmd_remaining_shares.value = 44
    dut.cmd_valid.value = 1

    await RisingEdge(dut.clk)
    assert int(dut.cmd_ready.value) == 1
    dut.cmd_valid.value = 0

    for _ in range(16):
        await RisingEdge(dut.clk)
        assert int(dut.cmd_ready.value) == 0
        if int(dut.resp_valid.value) == 1:
            break
    else:
        raise AssertionError("cache response did not arrive under backpressure")

    dut.cmd_valid.value = 1
    dut.cmd_order_id.value = oid(0x456, 0)
    await RisingEdge(dut.clk)
    assert int(dut.cmd_ready.value) == 0

    dut.cmd_valid.value = 0
    dut.resp_ready.value = 1
    await RisingEdge(dut.clk)

    resp = await send_cmd(dut, CACHE_OP_LOOKUP, oid(0x123, 0))
    assert resp["hit"] == 1
    assert resp["price"] == 444


@cocotb.test()
async def update_and_delete_existing_entry(dut):
    await start(dut)

    order_id = oid(0x77, 1)
    await send_cmd(
        dut,
        CACHE_OP_INSERT,
        order_id,
        symbol_index=1,
        side=SIDE_BUY,
        price=321,
        remaining=1000,
    )

    resp = await send_cmd(dut, CACHE_OP_UPDATE, order_id, remaining=625)
    assert resp["hit"] == 1

    resp = await send_cmd(dut, CACHE_OP_LOOKUP, order_id)
    assert resp["hit"] == 1
    assert resp["remaining"] == 625

    resp = await send_cmd(dut, CACHE_OP_DELETE, order_id)
    assert resp["hit"] == 1

    resp = await send_cmd(dut, CACHE_OP_LOOKUP, order_id)
    assert resp["hit"] == 0


@cocotb.test()
async def freeze_blocks_mutation_but_preserves_existing_entries(dut):
    await start(dut)

    old_id = oid(0xabc, 2)
    new_id = oid(0xdef, 2)

    await send_cmd(
        dut,
        CACHE_OP_INSERT,
        old_id,
        symbol_index=3,
        side=SIDE_SELL,
        price=555,
        remaining=44,
    )

    dut.cache_freeze.value = 1
    resp = await send_cmd(
        dut,
        CACHE_OP_INSERT,
        new_id,
        symbol_index=0,
        side=SIDE_BUY,
        price=999,
        remaining=99,
    )
    assert resp["blocked"] == 1
    assert resp["hit"] == 0

    dut.cache_freeze.value = 0
    resp = await send_cmd(dut, CACHE_OP_LOOKUP, old_id)
    assert resp["hit"] == 1
    assert resp["price"] == 555

    resp = await send_cmd(dut, CACHE_OP_LOOKUP, new_id)
    assert resp["hit"] == 0


@cocotb.test()
async def clear_invalidates_all_entries(dut):
    await start(dut)

    ids = [oid(0x1, 0), oid(0x2, 1), oid(0x3, 2)]
    for i, order_id in enumerate(ids):
        await send_cmd(
            dut,
            CACHE_OP_INSERT,
            order_id,
            symbol_index=i,
            price=700 + i,
            remaining=70 + i,
        )

    dut.cache_clear.value = 1
    await RisingEdge(dut.clk)
    dut.cache_clear.value = 0
    await RisingEdge(dut.clk)

    for order_id in ids:
        resp = await send_cmd(dut, CACHE_OP_LOOKUP, order_id)
        assert resp["hit"] == 0

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge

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
    return _encode(RULE_CONFIG_FIELDS, kwargs)


def decode_rule_config(value):
    return _decode(value, RULE_CONFIG_FIELDS)


def expected_default(index):
    return {
        "enabled": 1,
        "max_bid_live_shares": 20_000 + index * 5_000,
        "max_ask_live_shares": 20_000 + index * 5_000,
        "max_bid_cancelled_shares": 10_000 + index * 2_500,
        "max_ask_cancelled_shares": 10_000 + index * 2_500,
        "max_bid_executed_shares": 15_000 + index * 2_500,
        "max_ask_executed_shares": 15_000 + index * 2_500,
        "max_abs_imbalance": 12_000 + index * 2_000,
        "stale_timeout_cycles": 1_000_000,
    }


async def reset_dut(dut):
    dut.rst.value = 1
    dut.rd_valid.value = 0
    dut.rd_index.value = 0
    dut.rd_resp_ready.value = 1
    dut.cfg_wr_valid.value = 0
    dut.cfg_wr_index.value = 0
    dut.cfg_wr_field.value = 0
    dut.cfg_wr_value.value = 0

    await RisingEdge(dut.clk)
    await RisingEdge(dut.clk)
    dut.rst.value = 0
    await RisingEdge(dut.clk)


async def start(dut):
    cocotb.start_soon(Clock(dut.clk, 8, unit="ns").start())
    await reset_dut(dut)


async def read_rule(dut, index):
    dut.rd_index.value = index
    dut.rd_valid.value = 1
    await RisingEdge(dut.clk)
    assert int(dut.rd_ready.value) == 1
    dut.rd_valid.value = 0

    await RisingEdge(dut.clk)
    assert int(dut.rd_resp_valid.value) == 1
    assert int(dut.rd_resp_index.value) == index
    return decode_rule_config(dut.rd_resp_config.value)


async def write_field(dut, index, field_name, value):
    dut.cfg_wr_index.value = index
    dut.cfg_wr_field.value = RULE_FIELD_IDS[field_name]
    dut.cfg_wr_value.value = value
    dut.cfg_wr_valid.value = 1
    await RisingEdge(dut.clk)
    assert int(dut.cfg_wr_ready.value) == 1
    dut.cfg_wr_valid.value = 0
    await RisingEdge(dut.clk)


async def write_rule(dut, index, config):
    for name, _width in RULE_CONFIG_FIELDS:
        await write_field(dut, index, name, config[name])


@cocotb.test()
async def reset_initializes_reasonable_defaults(dut):
    await start(dut)

    for index in range(4):
        got = await read_rule(dut, index)
        assert got == expected_default(index)


@cocotb.test()
async def runtime_write_overrides_one_symbol_rule(dut):
    await start(dut)

    custom = {
        "enabled": 1,
        "max_bid_live_shares": 111,
        "max_ask_live_shares": 222,
        "max_bid_cancelled_shares": 333,
        "max_ask_cancelled_shares": 444,
        "max_bid_executed_shares": 555,
        "max_ask_executed_shares": 666,
        "max_abs_imbalance": 777,
        "stale_timeout_cycles": 888,
    }

    await write_rule(dut, 2, custom)

    got = await read_rule(dut, 2)
    assert got == custom

    untouched = await read_rule(dut, 1)
    assert untouched == expected_default(1)


@cocotb.test()
async def same_cycle_write_and_read_returns_new_config(dut):
    await start(dut)

    custom = {
        "enabled": 0,
        "max_bid_live_shares": 1001,
        "max_ask_live_shares": 1002,
        "max_bid_cancelled_shares": 1003,
        "max_ask_cancelled_shares": 1004,
        "max_bid_executed_shares": 1005,
        "max_ask_executed_shares": 1006,
        "max_abs_imbalance": 1007,
        "stale_timeout_cycles": 1008,
    }

    dut.cfg_wr_index.value = 3
    dut.cfg_wr_field.value = RULE_FIELD_IDS["max_abs_imbalance"]
    dut.cfg_wr_value.value = custom["max_abs_imbalance"]
    dut.cfg_wr_valid.value = 1
    dut.rd_index.value = 3
    dut.rd_valid.value = 1

    await RisingEdge(dut.clk)
    assert int(dut.cfg_wr_ready.value) == 1
    assert int(dut.rd_ready.value) == 1
    dut.cfg_wr_valid.value = 0
    dut.rd_valid.value = 0

    await RisingEdge(dut.clk)
    assert int(dut.rd_resp_valid.value) == 1
    expected = expected_default(3)
    expected["max_abs_imbalance"] = custom["max_abs_imbalance"]
    assert decode_rule_config(dut.rd_resp_config.value) == expected


@cocotb.test()
async def read_response_backpressure_holds_result(dut):
    await start(dut)

    dut.rd_resp_ready.value = 0

    dut.rd_index.value = 0
    dut.rd_valid.value = 1
    await RisingEdge(dut.clk)
    assert int(dut.rd_ready.value) == 1
    dut.rd_valid.value = 0

    await RisingEdge(dut.clk)
    assert int(dut.rd_resp_valid.value) == 1
    assert int(dut.rd_ready.value) == 0
    assert decode_rule_config(dut.rd_resp_config.value) == expected_default(0)

    dut.rd_index.value = 1
    dut.rd_valid.value = 1
    await RisingEdge(dut.clk)
    assert int(dut.rd_ready.value) == 0
    dut.rd_valid.value = 0

    dut.rd_resp_ready.value = 1
    await RisingEdge(dut.clk)

    got = await read_rule(dut, 1)
    assert got == expected_default(1)

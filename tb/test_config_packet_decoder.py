import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ReadOnly, RisingEdge, Timer

CFG_OPCODE_RULE_FIELD_WRITE = 0x01

RULE_CFG_FIELD_ENABLED = 0
RULE_CFG_FIELD_MAX_ABS_IMBALANCE = 7
RULE_CFG_FIELD_STALE_TIMEOUT = 8

CONFIG_ERROR_SHORT = 1
CONFIG_ERROR_MAGIC = 2
CONFIG_ERROR_FIELD = 6
CONFIG_ERROR_AXIS_TUSER = 7


def cfg_packet(index, field, value, *, magic=b"SC", version=1, opcode=CFG_OPCODE_RULE_FIELD_WRITE):
    return bytes(
        [
            magic[0],
            magic[1],
            version & 0xFF,
            opcode & 0xFF,
            index & 0xFF,
            field & 0xFF,
            (value >> 24) & 0xFF,
            (value >> 16) & 0xFF,
            (value >> 8) & 0xFF,
            value & 0xFF,
        ]
    )


async def reset_dut(dut):
    dut.rst.value = 1
    dut.s_axis_tdata.value = 0
    dut.s_axis_tvalid.value = 0
    dut.s_axis_tlast.value = 0
    dut.s_axis_tuser.value = 0
    dut.cfg_wr_ready.value = 1
    await RisingEdge(dut.clk)
    await RisingEdge(dut.clk)
    dut.rst.value = 0
    await RisingEdge(dut.clk)
    await Timer(1, unit="ns")


async def start(dut):
    cocotb.start_soon(Clock(dut.clk, 8, unit="ns").start())
    await reset_dut(dut)


async def send_payload(dut, payload, *, tuser_at=None):
    tuser_at = set(tuser_at or [])
    for index, byte in enumerate(payload):
        dut.s_axis_tdata.value = byte
        dut.s_axis_tvalid.value = 1
        dut.s_axis_tlast.value = int(index == len(payload) - 1)
        dut.s_axis_tuser.value = int(index in tuser_at)

        for _ in range(64):
            await Timer(1, unit="ns")
            await ReadOnly()
            if int(dut.s_axis_tready.value):
                await RisingEdge(dut.clk)
                await Timer(1, unit="ns")
                break
            await RisingEdge(dut.clk)
        else:
            raise AssertionError(f"decoder input stalled while sending byte {index}")

    dut.s_axis_tvalid.value = 0
    dut.s_axis_tlast.value = 0
    dut.s_axis_tuser.value = 0


async def expect_no_write(dut, cycles=4):
    for _ in range(cycles):
        assert int(dut.cfg_wr_valid.value) == 0
        await RisingEdge(dut.clk)
        await Timer(1, unit="ns")


@cocotb.test()
async def valid_config_packet_emits_one_field_write(dut):
    await start(dut)

    await send_payload(
        dut,
        cfg_packet(2, RULE_CFG_FIELD_MAX_ABS_IMBALANCE, 0x12345678),
    )

    assert int(dut.cfg_wr_valid.value) == 1
    assert int(dut.cfg_wr_index.value) == 2
    assert int(dut.cfg_wr_field.value) == RULE_CFG_FIELD_MAX_ABS_IMBALANCE
    assert int(dut.cfg_wr_value.value) == 0x12345678
    assert int(dut.cfg_error_valid.value) == 0
    assert int(dut.cfg_packet_count.value) == 1

    await RisingEdge(dut.clk)
    await Timer(1, unit="ns")
    assert int(dut.cfg_wr_valid.value) == 0


@cocotb.test()
async def write_valid_holds_until_downstream_ready(dut):
    await start(dut)
    dut.cfg_wr_ready.value = 0

    await send_payload(dut, cfg_packet(1, RULE_CFG_FIELD_STALE_TIMEOUT, 0x01020304))

    assert int(dut.cfg_wr_valid.value) == 1
    assert int(dut.s_axis_tready.value) == 0

    for _ in range(3):
        await RisingEdge(dut.clk)
        await Timer(1, unit="ns")
        assert int(dut.cfg_wr_valid.value) == 1

    dut.cfg_wr_ready.value = 1
    await RisingEdge(dut.clk)
    await Timer(1, unit="ns")
    assert int(dut.cfg_wr_valid.value) == 0


@cocotb.test()
async def malformed_packets_raise_errors_without_writes(dut):
    await start(dut)

    await send_payload(dut, b"SC\x01")
    assert int(dut.cfg_error_valid.value) == 1
    assert int(dut.cfg_error_code.value) == CONFIG_ERROR_SHORT
    await expect_no_write(dut)

    await send_payload(dut, cfg_packet(0, RULE_CFG_FIELD_ENABLED, 1, magic=b"NO"))
    assert int(dut.cfg_error_valid.value) == 1
    assert int(dut.cfg_error_code.value) == CONFIG_ERROR_MAGIC
    await expect_no_write(dut)

    await send_payload(dut, cfg_packet(0, 0xFF, 1))
    assert int(dut.cfg_error_valid.value) == 1
    assert int(dut.cfg_error_code.value) == CONFIG_ERROR_FIELD
    await expect_no_write(dut)


@cocotb.test()
async def tuser_on_any_payload_byte_rejects_packet(dut):
    await start(dut)

    await send_payload(
        dut,
        cfg_packet(0, RULE_CFG_FIELD_ENABLED, 1),
        tuser_at={5},
    )

    assert int(dut.cfg_error_valid.value) == 1
    assert int(dut.cfg_error_code.value) == CONFIG_ERROR_AXIS_TUSER
    await expect_no_write(dut)

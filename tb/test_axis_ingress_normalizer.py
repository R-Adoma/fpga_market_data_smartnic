import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ReadOnly, RisingEdge, Timer


def bits(value, msb, lsb=None):
    if lsb is None:
        lsb = msb
    return (value >> lsb) & ((1 << (msb - lsb + 1)) - 1)


def decode_ingress_meta(dut):
    value = int(dut.ingress_meta.value)
    return {
        "frame_start": bits(value, 51),
        "frame_complete": bits(value, 50),
        "in_frame": bits(value, 49),
        "frame_length": bits(value, 48, 33),
        "ingress_ts": bits(value, 32, 1),
        "mac_error": bits(value, 0),
    }


async def leave_read_only():
    await Timer(1, unit="ps")


async def reset_dut(dut):
    dut.rst.value = 1
    dut.current_ts.value = 0
    dut.s_axis_tdata.value = 0
    dut.s_axis_tkeep.value = 1
    dut.s_axis_tvalid.value = 0
    dut.s_axis_tlast.value = 0
    dut.s_axis_tuser.value = 0
    dut.m_axis_tready.value = 1

    for _ in range(3):
        await RisingEdge(dut.clk)

    dut.rst.value = 0
    await RisingEdge(dut.clk)


async def start_test(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    await reset_dut(dut)


async def drive_beat(dut, byte, *, last=False, tuser=False, tkeep=True, ts=0):
    dut.current_ts.value = ts
    dut.s_axis_tdata.value = byte
    dut.s_axis_tkeep.value = int(tkeep)
    dut.s_axis_tvalid.value = 1
    dut.s_axis_tlast.value = int(last)
    dut.s_axis_tuser.value = int(tuser)

    await Timer(1, unit="ns")
    await ReadOnly()
    meta = decode_ingress_meta(dut)
    assert int(dut.m_axis_tdata.value) == byte
    assert int(dut.m_axis_tvalid.value) == 1
    assert int(dut.s_axis_tready.value) == int(dut.m_axis_tready.value)
    await RisingEdge(dut.clk)
    await leave_read_only()
    return meta


@cocotb.test()
async def tracks_timestamp_length_and_boundaries(dut):
    await start_test(dut)

    first = await drive_beat(dut, 0x11, ts=0x12345678)
    middle = await drive_beat(dut, 0x22, ts=0x99999999)
    final = await drive_beat(dut, 0x33, last=True, ts=0xAAAAAAAA)

    assert first == {
        "frame_start": 1,
        "frame_complete": 0,
        "in_frame": 0,
        "frame_length": 1,
        "ingress_ts": 0x12345678,
        "mac_error": 0,
    }
    assert middle["frame_length"] == 2
    assert middle["ingress_ts"] == 0x12345678
    assert final["frame_complete"] == 1
    assert final["frame_length"] == 3
    assert final["ingress_ts"] == 0x12345678


@cocotb.test()
async def accumulates_tuser_and_invalid_tkeep(dut):
    await start_test(dut)

    await drive_beat(dut, 0x10, ts=0x42)
    errored = await drive_beat(dut, 0x20, tuser=True, ts=0x43)
    final = await drive_beat(dut, 0x30, last=True, ts=0x44)

    assert errored["mac_error"] == 1
    assert final["mac_error"] == 1

    await drive_beat(dut, 0x40, ts=0x55)
    final = await drive_beat(dut, 0x50, last=True, tkeep=False, ts=0x56)
    assert final["mac_error"] == 1


@cocotb.test()
async def does_not_advance_while_backpressured(dut):
    await start_test(dut)

    dut.m_axis_tready.value = 0
    dut.s_axis_tdata.value = 0xAB
    dut.s_axis_tkeep.value = 1
    dut.s_axis_tvalid.value = 1
    dut.s_axis_tlast.value = 0
    dut.s_axis_tuser.value = 1
    dut.current_ts.value = 0x11111111

    for _ in range(3):
        await RisingEdge(dut.clk)
        await ReadOnly()
        assert decode_ingress_meta(dut)["frame_start"] == 0
        await leave_read_only()

    dut.m_axis_tready.value = 1
    accepted = await drive_beat(dut, 0xAB, ts=0x22222222)
    final = await drive_beat(dut, 0xCD, last=True, ts=0x33333333)

    assert accepted["frame_start"] == 1
    assert accepted["ingress_ts"] == 0x22222222
    assert final["frame_length"] == 2

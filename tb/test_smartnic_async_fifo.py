import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge, ReadOnly


async def reset_dut(dut):
    dut.wr_rst.value = 1
    dut.rd_rst.value = 1
    dut.wr_valid.value = 0
    dut.wr_data.value = 0
    dut.rd_ready.value = 0

    for _ in range(4):
        await RisingEdge(dut.wr_clk)
    for _ in range(4):
        await RisingEdge(dut.rd_clk)

    dut.wr_rst.value = 0
    dut.rd_rst.value = 0
    await RisingEdge(dut.wr_clk)
    await RisingEdge(dut.rd_clk)


async def push(dut, value):
    dut.wr_data.value = value
    dut.wr_valid.value = 1
    while True:
        await ReadOnly()
        ready = int(dut.wr_ready.value)
        await RisingEdge(dut.wr_clk)
        if ready:
            break
    dut.wr_valid.value = 0


async def pop(dut):
    dut.rd_ready.value = 1
    while True:
        await ReadOnly()
        valid = int(dut.rd_valid.value)
        value = int(dut.rd_data.value)
        await RisingEdge(dut.rd_clk)
        if valid:
            dut.rd_ready.value = 0
            return value


@cocotb.test()
async def transfers_words_between_unrelated_clocks_in_order(dut):
    cocotb.start_soon(Clock(dut.wr_clk, 8, unit="ns").start())
    cocotb.start_soon(Clock(dut.rd_clk, 5, unit="ns").start())
    await reset_dut(dut)

    for value in [0x11, 0x22, 0x33, 0x44]:
        await push(dut, value)

    out = []
    for _ in range(4):
        out.append(await pop(dut))

    assert out == [0x11, 0x22, 0x33, 0x44]


@cocotb.test()
async def reports_overflow_when_writer_ignores_full(dut):
    cocotb.start_soon(Clock(dut.wr_clk, 8, unit="ns").start())
    cocotb.start_soon(Clock(dut.rd_clk, 11, unit="ns").start())
    await reset_dut(dut)

    dut.rd_ready.value = 0
    for value in range(6):
        dut.wr_data.value = value
        dut.wr_valid.value = 1
        await RisingEdge(dut.wr_clk)

    dut.wr_valid.value = 0
    await ReadOnly()
    assert int(dut.wr_overflow.value) == 1


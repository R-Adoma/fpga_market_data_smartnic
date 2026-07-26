from pathlib import Path

from cocotb_tools.runner import get_runner


ROOT = Path(__file__).resolve().parents[1]
BUILD_DIR = ROOT / "tb" / "sim_build" / "smartnic_async_fifo"


def test_smartnic_async_fifo():
    runner = get_runner("icarus")
    runner.build(
        sources=[ROOT / "rtl" / "smartnic_async_fifo.sv"],
        hdl_toplevel="smartnic_async_fifo",
        parameters={"WIDTH": 8, "DEPTH": 4},
        always=True,
        build_args=["-g2012"],
        build_dir=BUILD_DIR,
    )
    runner.test(
        hdl_toplevel="smartnic_async_fifo",
        test_module="test_smartnic_async_fifo",
        build_dir=BUILD_DIR,
        waves=True,
        plusargs=["-fst"],
    )


if __name__ == "__main__":
    test_smartnic_async_fifo()


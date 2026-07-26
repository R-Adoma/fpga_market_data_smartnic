from pathlib import Path
from cocotb_tools.runner import get_runner

ROOT = Path(__file__).resolve().parents[1]
BUILD_DIR = ROOT / "tb" / "sim_build" / "order_id_cache"


def test_order_id_cache():
    runner = get_runner("icarus")
    runner.build(
        sources=[
            ROOT / "rtl" / "order_id_cache.sv",
        ],
        hdl_toplevel="order_id_cache",
        parameters={
            "SET_COUNT": 8,
            "WAY_COUNT": 4,
            "SYMBOL_INDEX_W": 2,
        },
        always=True,
        build_args=["-g2012"],
        build_dir=BUILD_DIR,
    )
    runner.test(
        hdl_toplevel="order_id_cache",
        test_module="test_order_id_cache",
        build_dir=BUILD_DIR,
        waves=True,
        plusargs=["-fst"],
    )


if __name__ == "__main__":
    test_order_id_cache()

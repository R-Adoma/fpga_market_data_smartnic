from pathlib import Path
from cocotb_tools.runner import get_runner

ROOT = Path(__file__).resolve().parents[1]
BUILD_DIR = ROOT / "tb" / "sim_build" / "symbol_state_table"

def test_symbol_state_table():
    runner = get_runner("icarus")
    runner.build(
        sources=[
            ROOT / "rtl" / "mvp_types_pkg.sv",
            ROOT / "rtl" / "symbol_state_table.sv",
            ROOT / "tb" / "symbol_state_table_tb.sv",
        ],
        hdl_toplevel="symbol_state_table_tb",
        always=True,
        build_args=["-g2012"],
        build_dir=BUILD_DIR,
    )
    runner.test(
        hdl_toplevel="symbol_state_table_tb",
        test_module="test_symbol_state_table",
        build_dir=BUILD_DIR,
        waves=True,
        plusargs=[
            "-fst",
        ],
    )

if __name__ == "__main__":
    test_symbol_state_table()

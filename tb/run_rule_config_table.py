from pathlib import Path
from cocotb_tools.runner import get_runner

ROOT = Path(__file__).resolve().parents[1]
BUILD_DIR = ROOT / "tb" / "sim_build" / "rule_config_table"


def test_rule_config_table():
    runner = get_runner("icarus")
    runner.build(
        sources=[
            ROOT / "rtl" / "mvp_types_pkg.sv",
            ROOT / "rtl" / "rule_config_table.sv",
        ],
        hdl_toplevel="rule_config_table",
        parameters={
            "SYMBOL_COUNT": 4,
        },
        always=True,
        build_args=["-g2012"],
        build_dir=BUILD_DIR,
    )
    runner.test(
        hdl_toplevel="rule_config_table",
        test_module="test_rule_config_table",
        build_dir=BUILD_DIR,
        waves=True,
        plusargs=["-fst"],
    )


if __name__ == "__main__":
    test_rule_config_table()

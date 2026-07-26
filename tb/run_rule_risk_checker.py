from pathlib import Path
from cocotb_tools.runner import get_runner

ROOT = Path(__file__).resolve().parents[1]
BUILD_DIR = ROOT / "tb" / "sim_build" / "rule_risk_checker"


def test_rule_risk_checker():
    runner = get_runner("icarus")
    runner.build(
        sources=[
            ROOT / "rtl" / "mvp_types_pkg.sv",
            ROOT / "rtl" / "rule_risk_checker.sv",
        ],
        hdl_toplevel="rule_risk_checker",
        always=True,
        build_args=["-g2012"],
        build_dir=BUILD_DIR,
    )
    runner.test(
        hdl_toplevel="rule_risk_checker",
        test_module="test_rule_risk_checker",
        build_dir=BUILD_DIR,
        waves=True,
        plusargs=["-fst"],
    )


if __name__ == "__main__":
    test_rule_risk_checker()

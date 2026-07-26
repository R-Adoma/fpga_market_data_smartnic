from pathlib import Path

from cocotb_tools.runner import get_runner


ROOT = Path(__file__).resolve().parents[1]
BUILD_DIR = ROOT / "tb" / "sim_build" / "decision_controller"


def test_decision_controller():
    runner = get_runner("icarus")
    runner.build(
        sources=[
            ROOT / "rtl" / "mvp_types_pkg.sv",
            ROOT / "rtl" / "order_id_cache.sv",
            ROOT / "rtl" / "symbol_state_table.sv",
            ROOT / "rtl" / "rule_config_table.sv",
            ROOT / "rtl" / "rule_risk_checker.sv",
            ROOT / "rtl" / "decision_controller.sv",
        ],
        hdl_toplevel="decision_controller",
        always=True,
        build_args=["-g2012"],
        build_dir=BUILD_DIR,
    )
    runner.test(
        hdl_toplevel="decision_controller",
        test_module="test_decision_controller",
        build_dir=BUILD_DIR,
        waves=True,
        plusargs=["-fst"],
    )


if __name__ == "__main__":
    test_decision_controller()

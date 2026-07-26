from pathlib import Path

from cocotb_tools.runner import get_runner


ROOT = Path(__file__).resolve().parents[1]
BUILD_DIR = ROOT / "tb" / "sim_build" / "rx_decision_event_adapter"


def test_rx_decision_event_adapter():
    runner = get_runner("icarus")
    runner.build(
        sources=[
            ROOT / "rtl" / "mvp_types_pkg.sv",
            ROOT / "rtl" / "rx_decision_event_adapter.sv",
        ],
        hdl_toplevel="rx_decision_event_adapter",
        always=True,
        build_args=["-g2012"],
        build_dir=BUILD_DIR,
    )
    runner.test(
        hdl_toplevel="rx_decision_event_adapter",
        test_module="test_rx_decision_event_adapter",
        build_dir=BUILD_DIR,
    )


if __name__ == "__main__":
    test_rx_decision_event_adapter()

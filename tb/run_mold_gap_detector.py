from pathlib import Path

from cocotb_tools.runner import get_runner


ROOT = Path(__file__).resolve().parents[1]
BUILD_DIR = ROOT / "tb" / "sim_build" / "mold_gap_detector"


def test_mold_gap_detector():
    runner = get_runner("icarus")
    runner.build(
        sources=[
            ROOT / "rtl" / "mvp_types_pkg.sv",
            ROOT / "rtl" / "mold_gap_detector.sv",
        ],
        hdl_toplevel="mold_gap_detector",
        always=True,
        build_args=["-g2012"],
        build_dir=BUILD_DIR,
    )
    runner.test(
        hdl_toplevel="mold_gap_detector",
        test_module="test_mold_gap_detector",
        build_dir=BUILD_DIR,
    )


if __name__ == "__main__":
    test_mold_gap_detector()

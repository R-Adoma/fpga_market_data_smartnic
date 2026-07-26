from pathlib import Path
from cocotb_tools.runner import get_runner

ROOT = Path(__file__).resolve().parents[1]
BUILD_DIR = ROOT / "tb" / "sim_build" / "recovery_tracker"


def test_recovery_tracker():
    runner = get_runner("icarus")
    runner.build(
        sources=[
            ROOT / "rtl" / "mvp_types_pkg.sv",
            ROOT / "rtl" / "recovery_tracker.sv",
        ],
        hdl_toplevel="recovery_tracker",
        parameters={
            "RECOVERY_DEPTH": 4,
        },
        always=True,
        build_args=["-g2012"],
        build_dir=BUILD_DIR,
    )
    runner.test(
        hdl_toplevel="recovery_tracker",
        test_module="test_recovery_tracker",
        build_dir=BUILD_DIR,
        waves=True,
        plusargs=["-fst"],
    )


if __name__ == "__main__":
    test_recovery_tracker()

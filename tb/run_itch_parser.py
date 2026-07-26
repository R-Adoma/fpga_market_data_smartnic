from pathlib import Path

from cocotb_tools.runner import get_runner


ROOT = Path(__file__).resolve().parents[1]
BUILD_DIR = ROOT / "tb" / "sim_build" / "itch_parser"


def test_itch_parser():
    runner = get_runner("icarus")
    runner.build(
        sources=[
            ROOT / "rtl" / "mvp_types_pkg.sv",
            ROOT / "rtl" / "itch_parser.sv",
        ],
        hdl_toplevel="itch_parser",
        always=True,
        build_args=["-g2012"],
        build_dir=BUILD_DIR,
    )
    runner.test(
        hdl_toplevel="itch_parser",
        test_module="test_itch_parser",
        build_dir=BUILD_DIR,
    )


if __name__ == "__main__":
    test_itch_parser()

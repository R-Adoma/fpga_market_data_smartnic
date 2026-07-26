from pathlib import Path

from cocotb_tools.runner import get_runner


ROOT = Path(__file__).resolve().parents[1]
BUILD_DIR = ROOT / "tb" / "sim_build" / "moldudp64_parser"


def test_moldudp64_parser():
    runner = get_runner("icarus")
    runner.build(
        sources=[
            ROOT / "rtl" / "mvp_types_pkg.sv",
            ROOT / "rtl" / "moldudp64_parser.sv",
        ],
        hdl_toplevel="moldudp64_parser",
        always=True,
        build_args=["-g2012"],
        build_dir=BUILD_DIR,
    )
    runner.test(
        hdl_toplevel="moldudp64_parser",
        test_module="test_moldudp64_parser",
        build_dir=BUILD_DIR,
    )


if __name__ == "__main__":
    test_moldudp64_parser()

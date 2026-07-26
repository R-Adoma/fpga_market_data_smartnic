from pathlib import Path

from cocotb_tools.runner import get_runner


ROOT = Path(__file__).resolve().parents[1]
BUILD_DIR = ROOT / "tb" / "sim_build" / "axis_ingress_normalizer"


def test_axis_ingress_normalizer():
    runner = get_runner("icarus")
    runner.build(
        sources=[
            ROOT / "rtl" / "mvp_types_pkg.sv",
            ROOT / "rtl" / "axis_ingress_normalizer.sv",
        ],
        hdl_toplevel="axis_ingress_normalizer",
        always=True,
        build_args=["-g2012"],
        build_dir=BUILD_DIR,
    )
    runner.test(
        hdl_toplevel="axis_ingress_normalizer",
        test_module="test_axis_ingress_normalizer",
        build_dir=BUILD_DIR,
    )


if __name__ == "__main__":
    test_axis_ingress_normalizer()

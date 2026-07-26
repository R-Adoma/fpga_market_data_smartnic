from pathlib import Path
from cocotb_tools.runner import get_runner

ROOT = Path(__file__).resolve().parents[1]
BUILD_DIR = ROOT / "tb" / "sim_build" / "eth_parser"

def test_eth_parser():
    runner = get_runner("icarus")
    runner.build(
        sources=[
            ROOT / "rtl" / "mvp_types_pkg.sv",
            ROOT / "rtl" / "axis_ingress_normalizer.sv",
            ROOT / "rtl" / "eth_parser.sv",
            ROOT / "tb" / "eth_parser_normalized_wrapper.sv",
        ],
        hdl_toplevel="eth_parser_normalized_wrapper",
        always=True,
        build_args=["-g2012"],
        build_dir=BUILD_DIR,
    )
    runner.test(
        hdl_toplevel="eth_parser_normalized_wrapper",
        test_module="test_eth_parser",
        build_dir=BUILD_DIR,
    )

if __name__ == "__main__":
    test_eth_parser()

from pathlib import Path

from cocotb_tools.runner import get_runner


ROOT = Path(__file__).resolve().parents[1]
BUILD_DIR = ROOT / "tb" / "sim_build" / "udp_mold_itch_integration"


def test_udp_mold_itch_integration():
    runner = get_runner("icarus")
    runner.build(
        sources=[
            ROOT / "rtl" / "mvp_types_pkg.sv",
            ROOT / "rtl" / "udp_payload_extractor.sv",
            ROOT / "rtl" / "moldudp64_parser.sv",
            ROOT / "rtl" / "itch_parser.sv",
            ROOT / "tb" / "udp_mold_itch_wrapper.sv",
        ],
        hdl_toplevel="udp_mold_itch_wrapper",
        always=True,
        build_args=["-g2012"],
        build_dir=BUILD_DIR,
    )
    runner.test(
        hdl_toplevel="udp_mold_itch_wrapper",
        test_module="test_udp_mold_itch_integration",
        build_dir=BUILD_DIR,
    )


if __name__ == "__main__":
    test_udp_mold_itch_integration()

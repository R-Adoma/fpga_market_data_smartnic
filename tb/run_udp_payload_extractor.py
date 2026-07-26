from pathlib import Path

from cocotb_tools.runner import get_runner


ROOT = Path(__file__).resolve().parents[1]
BUILD_DIR = ROOT / "tb" / "sim_build" / "udp_payload_extractor"


def test_udp_payload_extractor():
    runner = get_runner("icarus")
    runner.build(
        sources=[
            ROOT / "rtl" / "mvp_types_pkg.sv",
            ROOT / "rtl" / "udp_payload_extractor.sv",
        ],
        hdl_toplevel="udp_payload_extractor",
        always=True,
        build_args=["-g2012"],
        build_dir=BUILD_DIR,
    )
    runner.test(
        hdl_toplevel="udp_payload_extractor",
        test_module="test_udp_payload_extractor",
        build_dir=BUILD_DIR,
    )


if __name__ == "__main__":
    test_udp_payload_extractor()

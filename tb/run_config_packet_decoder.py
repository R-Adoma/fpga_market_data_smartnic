from pathlib import Path
from cocotb_tools.runner import get_runner

ROOT = Path(__file__).resolve().parents[1]
BUILD_DIR = ROOT / "tb" / "sim_build" / "config_packet_decoder"


def test_config_packet_decoder():
    runner = get_runner("icarus")
    runner.build(
        sources=[
            ROOT / "rtl" / "mvp_types_pkg.sv",
            ROOT / "rtl" / "config_packet_decoder.sv",
        ],
        hdl_toplevel="config_packet_decoder",
        parameters={
            "SYMBOL_COUNT": 4,
        },
        always=True,
        build_args=["-g2012"],
        build_dir=BUILD_DIR,
    )
    runner.test(
        hdl_toplevel="config_packet_decoder",
        test_module="test_config_packet_decoder",
        build_dir=BUILD_DIR,
        waves=True,
        plusargs=["-fst"],
    )


if __name__ == "__main__":
    test_config_packet_decoder()

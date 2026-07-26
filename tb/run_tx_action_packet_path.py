from pathlib import Path
from cocotb_tools.runner import get_runner

ROOT = Path(__file__).resolve().parents[1]
BUILD_DIR = ROOT / "tb" / "sim_build" / "tx_action_packet_path"


def test_tx_action_packet_path():
    runner = get_runner("icarus")
    runner.build(
        sources=[
            ROOT / "rtl" / "mvp_types_pkg.sv",
            ROOT / "rtl" / "tx_action_fifo.sv",
            ROOT / "rtl" / "tx_action_packet_builder.sv",
            ROOT / "rtl" / "tx_action_packet_path.sv",
        ],
        hdl_toplevel="tx_action_packet_path",
        always=True,
        build_args=["-g2012"],
        build_dir=BUILD_DIR,
    )
    runner.test(
        hdl_toplevel="tx_action_packet_path",
        test_module="test_tx_action_packet_path",
        build_dir=BUILD_DIR,
        waves=True,
        plusargs=["-fst"],
    )


if __name__ == "__main__":
    test_tx_action_packet_path()

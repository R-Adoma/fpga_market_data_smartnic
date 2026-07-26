from pathlib import Path

from cocotb_tools.runner import get_runner


ROOT = Path(__file__).resolve().parents[1]
BUILD_DIR = ROOT / "tb" / "sim_build" / "logic_wrapper"


def test_logic_wrapper():
    runner = get_runner("icarus")
    runner.build(
        sources=[
            ROOT / "rtl" / "mvp_types_pkg.sv",
            ROOT / "rtl" / "axis_ingress_normalizer.sv",
            ROOT / "rtl" / "eth_parser.sv",
            ROOT / "rtl" / "ipv4_parser.sv",
            ROOT / "rtl" / "udp_parser.sv",
            ROOT / "rtl" / "feed_admission_filter.sv",
            ROOT / "rtl" / "udp_payload_extractor.sv",
            ROOT / "rtl" / "config_packet_decoder.sv",
            ROOT / "rtl" / "moldudp64_parser.sv",
            ROOT / "rtl" / "itch_parser.sv",
            ROOT / "rtl" / "mold_gap_detector.sv",
            ROOT / "rtl" / "rx_decision_event_adapter.sv",
            ROOT / "rtl" / "timestamp_unit.sv",
            ROOT / "rtl" / "logic_wrapper.sv",
        ],
        hdl_toplevel="logic_wrapper",
        always=True,
        build_args=["-g2012"],
        build_dir=BUILD_DIR,
    )
    runner.test(
        hdl_toplevel="logic_wrapper",
        test_module="test_logic_wrapper",
        build_dir=BUILD_DIR,
    )


if __name__ == "__main__":
    test_logic_wrapper()

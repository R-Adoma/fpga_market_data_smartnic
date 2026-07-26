from pathlib import Path

from cocotb_tools.runner import get_runner


ROOT = Path(__file__).resolve().parents[1]
BUILD_DIR = ROOT / "tb" / "sim_build" / "smartnic_core"


def test_smartnic_core():
    runner = get_runner("icarus")
    runner.build(
        sources=[
            ROOT / "rtl" / "mvp_types_pkg.sv",
            ROOT / "rtl" / "smartnic_async_fifo.sv",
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
            ROOT / "rtl" / "order_id_cache.sv",
            ROOT / "rtl" / "symbol_state_table.sv",
            ROOT / "rtl" / "rule_config_table.sv",
            ROOT / "rtl" / "rule_risk_checker.sv",
            ROOT / "rtl" / "recovery_tracker.sv",
            ROOT / "rtl" / "decision_controller.sv",
            ROOT / "rtl" / "tx_action_fifo.sv",
            ROOT / "rtl" / "tx_action_packet_builder.sv",
            ROOT / "rtl" / "tx_action_packet_path.sv",
            ROOT / "rtl" / "smartnic_core.sv",
        ],
        hdl_toplevel="smartnic_core",
        always=True,
        build_args=["-g2012"],
        build_dir=BUILD_DIR,
    )
    runner.test(
        hdl_toplevel="smartnic_core",
        test_module="test_smartnic_core",
        build_dir=BUILD_DIR,
        waves=True,
        plusargs=["-fst"],
    )


if __name__ == "__main__":
    test_smartnic_core()

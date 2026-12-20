`timescale 1ns/1ps
`default_nettype none

// AXI-stream middle stage for the full-PL Ethernet datapath.
//
// The hardware behavior is still deliberately simple on the forwarding side:
// - Pass every MAC RX frame through to MAC TX unchanged.
// - Parse Ethernet II, fixed-header IPv4, UDP, MoldUDP64, and the supported
//   ITCH subset in parallel.
// - Expose completed packet/feed/decision metadata for ILA and later TX logic.
module logic_wrapper
    import mvp_types_pkg::*;
(
    input  wire          logic_clk,
    input  wire          logic_rst,
    input  wire          rx_overflow,

    input  wire [7:0]    s_axis_rx_tdata,
    input  wire          s_axis_rx_tkeep,
    input  wire          s_axis_rx_tvalid,
    output logic         s_axis_rx_tready,
    input  wire          s_axis_rx_tlast,
    input  wire [0:0]    s_axis_rx_tuser,

    output logic [7:0]   m_axis_tx_tdata,
    output logic         m_axis_tx_tkeep,
    output logic         m_axis_tx_tvalid,
    input  wire          m_axis_tx_tready,
    output logic         m_axis_tx_tlast,
    output logic [0:0]   m_axis_tx_tuser,

    output packet_meta_t packet_meta_out,
    output logic         decision_event_valid,
    output decision_event_t decision_event_out,
    output logic         cfg_wr_valid,
    input  wire          cfg_wr_ready,
    output logic [1:0]   cfg_wr_index,
    output rule_config_field_t cfg_wr_field,
    output logic [31:0]  cfg_wr_value,
    output logic         cfg_error_valid,
    output config_error_t cfg_error_code,
    output logic [31:0]  ts_counter
);

logic [7:0] eth_axis_tdata;
logic       eth_axis_tvalid;
logic       eth_axis_tready;
logic       eth_axis_tlast;
logic [0:0] eth_axis_tuser;

logic [7:0] ingress_axis_tdata;
logic       ingress_axis_tkeep;
logic       ingress_axis_tvalid;
logic       ingress_axis_tready;
logic       ingress_axis_tlast;
logic [0:0] ingress_axis_tuser;

logic [7:0] ipv4_axis_tdata;
logic       ipv4_axis_tvalid;
logic       ipv4_axis_tready;
logic       ipv4_axis_tlast;
logic [0:0] ipv4_axis_tuser;

logic [7:0] udp_axis_tdata;
logic       udp_axis_tvalid;
logic       udp_axis_tready;
logic       udp_axis_tlast;
logic [0:0] udp_axis_tuser;

logic [7:0] payload_axis_tdata;
logic       payload_axis_tvalid;
logic       payload_axis_tready;
logic       payload_axis_tlast;
logic [0:0] payload_axis_tuser;

logic [7:0] config_payload_axis_tdata;
logic       config_payload_axis_tvalid;
logic       config_payload_axis_tready;
logic       config_payload_axis_tlast;
logic [0:0] config_payload_axis_tuser;

logic [7:0] feed_axis_tdata;
logic       feed_axis_tvalid;
logic       feed_axis_tready;
logic       feed_axis_tlast;
logic [0:0] feed_axis_tuser;

logic [7:0] config_axis_tdata;
logic       config_axis_tvalid;
logic       config_axis_tready;
logic       config_axis_tlast;
logic [0:0] config_axis_tuser;

logic [7:0] itch_axis_tdata;
logic       itch_axis_tvalid;
logic       itch_axis_tready;
logic       itch_axis_tlast;
logic [0:0] itch_axis_tuser;

packet_meta_t eth_meta;
packet_meta_t eth_meta_current;
packet_meta_t ipv4_meta;
packet_meta_t udp_meta;
packet_meta_t feed_meta;
packet_meta_t config_meta;
ingress_meta_t ingress_meta;
mold_packet_meta_t mold_packet_meta;
mold_msg_meta_t mold_msg_meta;
itch_event_meta_t itch_event_meta;

logic        feed_seen;
logic        feed_healthy;
logic [79:0] current_session;
logic [63:0] expected_next_seq;
logic        gap_valid;
logic [63:0] gap_start_seq;
logic [63:0] gap_end_seq;
logic        duplicate_valid;
logic [63:0] duplicate_first_seq;
logic        mold_parse_error_valid;
logic        session_change_valid;
logic [31:0] mold_packet_count;
logic [31:0] mold_gap_count;
logic [31:0] mold_duplicate_count;
logic [31:0] mold_parse_error_count;
logic        payload_extract_tready;
logic        config_payload_extract_tready;
logic        feed_accept;
logic        config_accept;
logic        udp_side_accept;

// tkeep is always high for valid bytes on this 8-bit stream. It bypasses the
// parsers because they do not modify the frame.
assign m_axis_tx_tkeep = ingress_axis_tkeep;
assign packet_meta_out = udp_meta;

axis_ingress_normalizer u_axis_ingress_normalizer (
    .clk          (logic_clk),
    .rst          (logic_rst),
    .current_ts   (ts_counter),
    .s_axis_tdata (s_axis_rx_tdata),
    .s_axis_tkeep (s_axis_rx_tkeep),
    .s_axis_tvalid(s_axis_rx_tvalid),
    .s_axis_tready(s_axis_rx_tready),
    .s_axis_tlast (s_axis_rx_tlast),
    .s_axis_tuser (s_axis_rx_tuser),
    .m_axis_tdata (ingress_axis_tdata),
    .m_axis_tkeep (ingress_axis_tkeep),
    .m_axis_tvalid(ingress_axis_tvalid),
    .m_axis_tready(ingress_axis_tready),
    .m_axis_tlast (ingress_axis_tlast),
    .m_axis_tuser (ingress_axis_tuser),
    .ingress_meta (ingress_meta)
);

eth_parser u_eth_parser (
    .clk          (logic_clk),
    .rst          (logic_rst),
    .ingress_meta (ingress_meta),
    .s_axis_tdata (ingress_axis_tdata),
    .s_axis_tvalid(ingress_axis_tvalid),
    .s_axis_tready(ingress_axis_tready),
    .s_axis_tlast (ingress_axis_tlast),
    .s_axis_tuser (ingress_axis_tuser),
    .m_axis_tdata (eth_axis_tdata),
    .m_axis_tvalid(eth_axis_tvalid),
    .m_axis_tready(eth_axis_tready),
    .m_axis_tlast (eth_axis_tlast),
    .m_axis_tuser (eth_axis_tuser),
    .meta_out     (eth_meta),
    .meta_current (eth_meta_current)
);

ipv4_parser u_ipv4_parser (
    .clk          (logic_clk),
    .rst          (logic_rst),
    .s_axis_tdata (eth_axis_tdata),
    .s_axis_tvalid(eth_axis_tvalid),
    .s_axis_tready(eth_axis_tready),
    .s_axis_tlast (eth_axis_tlast),
    .s_axis_tuser (eth_axis_tuser),
    .m_axis_tdata (ipv4_axis_tdata),
    .m_axis_tvalid(ipv4_axis_tvalid),
    .m_axis_tready(ipv4_axis_tready),
    .m_axis_tlast (ipv4_axis_tlast),
    .m_axis_tuser (ipv4_axis_tuser),
    .ingress_meta (ingress_meta),
    .meta_in      (eth_meta_current),
    .meta_out     (ipv4_meta)
);

udp_parser u_udp_parser (
    .clk          (logic_clk),
    .rst          (logic_rst),
    .s_axis_tdata (ipv4_axis_tdata),
    .s_axis_tvalid(ipv4_axis_tvalid),
    .s_axis_tready(ipv4_axis_tready),
    .s_axis_tlast (ipv4_axis_tlast),
    .s_axis_tuser (ipv4_axis_tuser),
    .m_axis_tdata (udp_axis_tdata),
    .m_axis_tvalid(udp_axis_tvalid),
    .m_axis_tready(udp_axis_tready),
    .m_axis_tlast (udp_axis_tlast),
    .m_axis_tuser (udp_axis_tuser),
    .ingress_meta (ingress_meta),
    .meta_in      (ipv4_meta),
    .meta_out     (udp_meta)
);

// The payload/Mold/ITCH chain observes the same UDP-stage stream used for
// forwarding.  Gate each side observer with TX readiness so side parsers only
// advance when the byte really leaves the UDP stage.
assign udp_side_accept = m_axis_tx_tready && feed_axis_tready && config_axis_tready;
assign udp_axis_tready = udp_side_accept;

feed_admission_filter #(
    .MATCH_DST_PORT(1'b1),
    .DST_PORT      (16'd9000),
    .MATCH_SRC_IP  (1'b0),
    .SRC_IP        (32'hC0A8_0201),
    .MATCH_SRC_MAC (1'b0),
    .SRC_MAC       (48'hDEAD_BEEF_FEED)
) u_feed_admission_filter (
    .clk            (logic_clk),
    .rst            (logic_rst),
    .s_axis_tdata   (udp_axis_tdata),
    .s_axis_tvalid  (udp_axis_tvalid && m_axis_tx_tready && config_axis_tready),
    .s_axis_tready  (feed_axis_tready),
    .s_axis_tlast   (udp_axis_tlast),
    .s_axis_tuser   (udp_axis_tuser),
    .m_axis_tdata   (feed_axis_tdata),
    .m_axis_tvalid  (feed_axis_tvalid),
    .m_axis_tready  (payload_extract_tready),
    .m_axis_tlast   (feed_axis_tlast),
    .m_axis_tuser   (feed_axis_tuser),
    .packet_meta_in (udp_meta),
    .packet_meta_out(feed_meta),
    .feed_accept    (feed_accept)
);

feed_admission_filter #(
    .MATCH_DST_PORT(1'b1),
    .DST_PORT      (16'd9001),
    .MATCH_SRC_IP  (1'b0),
    .SRC_IP        (32'hC0A8_0201),
    .MATCH_SRC_MAC (1'b0),
    .SRC_MAC       (48'hDEAD_BEEF_FEED)
) u_config_admission_filter (
    .clk            (logic_clk),
    .rst            (logic_rst),
    .s_axis_tdata   (udp_axis_tdata),
    .s_axis_tvalid  (udp_axis_tvalid && m_axis_tx_tready && feed_axis_tready),
    .s_axis_tready  (config_axis_tready),
    .s_axis_tlast   (udp_axis_tlast),
    .s_axis_tuser   (udp_axis_tuser),
    .m_axis_tdata   (config_axis_tdata),
    .m_axis_tvalid  (config_axis_tvalid),
    .m_axis_tready  (config_payload_extract_tready),
    .m_axis_tlast   (config_axis_tlast),
    .m_axis_tuser   (config_axis_tuser),
    .packet_meta_in (udp_meta),
    .packet_meta_out(config_meta),
    .feed_accept    (config_accept)
);

udp_payload_extractor u_udp_payload_extractor (
    .clk           (logic_clk),
    .rst           (logic_rst),
    .s_axis_tdata  (feed_axis_tdata),
    .s_axis_tvalid (feed_axis_tvalid),
    .s_axis_tready (payload_extract_tready),
    .s_axis_tlast  (feed_axis_tlast),
    .s_axis_tuser  (feed_axis_tuser),
    .m_axis_tdata  (payload_axis_tdata),
    .m_axis_tvalid (payload_axis_tvalid),
    .m_axis_tready (payload_axis_tready),
    .m_axis_tlast  (payload_axis_tlast),
    .m_axis_tuser  (payload_axis_tuser),
    .packet_meta_in(feed_meta)
);

udp_payload_extractor u_config_payload_extractor (
    .clk           (logic_clk),
    .rst           (logic_rst),
    .s_axis_tdata  (config_axis_tdata),
    .s_axis_tvalid (config_axis_tvalid),
    .s_axis_tready (config_payload_extract_tready),
    .s_axis_tlast  (config_axis_tlast),
    .s_axis_tuser  (config_axis_tuser),
    .m_axis_tdata  (config_payload_axis_tdata),
    .m_axis_tvalid (config_payload_axis_tvalid),
    .m_axis_tready (config_payload_axis_tready),
    .m_axis_tlast  (config_payload_axis_tlast),
    .m_axis_tuser  (config_payload_axis_tuser),
    .packet_meta_in(config_meta)
);

config_packet_decoder #(
    .SYMBOL_COUNT(4),
    .SYMBOL_INDEX_W(2)
) u_config_packet_decoder (
    .clk             (logic_clk),
    .rst             (logic_rst),
    .s_axis_tdata    (config_payload_axis_tdata),
    .s_axis_tvalid   (config_payload_axis_tvalid),
    .s_axis_tready   (config_payload_axis_tready),
    .s_axis_tlast    (config_payload_axis_tlast),
    .s_axis_tuser    (config_payload_axis_tuser),
    .cfg_wr_valid    (cfg_wr_valid),
    .cfg_wr_ready    (cfg_wr_ready),
    .cfg_wr_index    (cfg_wr_index),
    .cfg_wr_field    (cfg_wr_field),
    .cfg_wr_value    (cfg_wr_value),
    .cfg_error_valid (cfg_error_valid),
    .cfg_error_code  (cfg_error_code),
    .cfg_packet_count(),
    .cfg_error_count ()
);

moldudp64_parser u_moldudp64_parser (
    .clk            (logic_clk),
    .rst            (logic_rst),
    .s_axis_tdata   (payload_axis_tdata),
    .s_axis_tvalid  (payload_axis_tvalid),
    .s_axis_tready  (payload_axis_tready),
    .s_axis_tlast   (payload_axis_tlast),
    .s_axis_tuser   (payload_axis_tuser),
    .m_axis_tdata   (itch_axis_tdata),
    .m_axis_tvalid  (itch_axis_tvalid),
    .m_axis_tready  (itch_axis_tready),
    .m_axis_tlast   (itch_axis_tlast),
    .m_axis_tuser   (itch_axis_tuser),
    .packet_meta_out(mold_packet_meta),
    .msg_meta_out   (mold_msg_meta)
);

itch_parser u_itch_parser (
    .clk           (logic_clk),
    .rst           (logic_rst),
    .s_axis_tdata  (itch_axis_tdata),
    .s_axis_tvalid (itch_axis_tvalid),
    .s_axis_tready (itch_axis_tready),
    .s_axis_tlast  (itch_axis_tlast),
    .s_axis_tuser  (itch_axis_tuser),
    .msg_meta_in   (mold_msg_meta),
    .event_meta_out(itch_event_meta)
);

mold_gap_detector u_mold_gap_detector (
    .clk                  (logic_clk),
    .rst                  (logic_rst),
    .packet_meta_in       (mold_packet_meta),
    .feed_seen            (feed_seen),
    .feed_healthy         (feed_healthy),
    .current_session      (current_session),
    .expected_next_seq    (expected_next_seq),
    .gap_valid            (gap_valid),
    .gap_start_seq        (gap_start_seq),
    .gap_end_seq          (gap_end_seq),
    .duplicate_valid      (duplicate_valid),
    .duplicate_first_seq  (duplicate_first_seq),
    .parse_error_valid    (mold_parse_error_valid),
    .session_change_valid (session_change_valid),
    .packet_count         (mold_packet_count),
    .gap_count            (mold_gap_count),
    .duplicate_count      (mold_duplicate_count),
    .parse_error_count    (mold_parse_error_count)
);

rx_decision_event_adapter u_rx_decision_event_adapter (
    .clk                 (logic_clk),
    .rst                 (logic_rst),
    .itch_event_in       (itch_event_meta),
    .feed_healthy        (feed_healthy),
    .expected_next_seq   (expected_next_seq),
    .gap_valid           (gap_valid),
    .gap_start_seq       (gap_start_seq),
    .duplicate_valid     (duplicate_valid),
    .parse_error_valid   (mold_parse_error_valid),
    .session_change_valid(session_change_valid),
    .overflow_valid      (rx_overflow),
    .decision_event_valid(decision_event_valid),
    .decision_event_out  (decision_event_out)
);

always_ff @(posedge logic_clk) begin
    if (logic_rst) begin
        ts_counter <= 32'd0;
    end else begin
        ts_counter <= ts_counter + 32'd1;
    end
end

// For now, the parsed frame is transmitted unchanged.
assign m_axis_tx_tdata  = udp_axis_tdata;
assign m_axis_tx_tvalid = udp_axis_tvalid;
assign m_axis_tx_tlast  = udp_axis_tlast;
assign m_axis_tx_tuser  = udp_axis_tuser;

endmodule

`default_nettype wire

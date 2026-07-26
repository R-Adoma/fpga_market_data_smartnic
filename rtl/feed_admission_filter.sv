`timescale 1ns/1ps
`default_nettype none

// Lightweight feed admission stage.
//
// The AXI-stream data path is currently pass-through: every UDP-stage byte is
// forwarded to the next side-parser stage.  Admission is expressed by filtering
// the packet metadata that drives UDP payload extraction.  This keeps the
// module cheap while preventing random LAN traffic from being interpreted as
// MoldUDP64/ITCH market data.
//
// The parameters deliberately mirror the future configurable version.  For now
// they synthesize as constants; later they can be replaced with BRAM/MMIO rule
// table outputs without changing the surrounding parser structure.
module feed_admission_filter
    import mvp_types_pkg::*;
#(
    parameter logic        MATCH_DST_PORT = 1'b1,
    parameter logic [15:0] DST_PORT       = 16'd9000,
    parameter logic        MATCH_SRC_IP   = 1'b0,
    parameter logic [31:0] SRC_IP         = 32'hC0A8_0201,
    parameter logic        MATCH_SRC_MAC  = 1'b0,
    parameter logic [47:0] SRC_MAC        = 48'hDEAD_BEEF_FEED
) (
    input  wire          clk,
    input  wire          rst,

    input  wire [7:0]    s_axis_tdata,
    input  wire          s_axis_tvalid,
    output logic         s_axis_tready,
    input  wire          s_axis_tlast,
    input  wire [0:0]    s_axis_tuser,

    output logic [7:0]   m_axis_tdata,
    output logic         m_axis_tvalid,
    input  wire          m_axis_tready,
    output logic         m_axis_tlast,
    output logic [0:0]   m_axis_tuser,

    input  packet_meta_t packet_meta_in,
    output packet_meta_t packet_meta_out,
    output logic         feed_accept
);

logic dst_port_match;
logic src_ip_match;
logic src_mac_match;
logic basic_udp_match;

always_comb begin
    dst_port_match = !MATCH_DST_PORT || (packet_meta_in.meta_dst_port == DST_PORT);
    src_ip_match   = !MATCH_SRC_IP   || (packet_meta_in.meta_src_ip   == SRC_IP);
    src_mac_match  = !MATCH_SRC_MAC  || (packet_meta_in.meta_src_mac  == SRC_MAC);

    basic_udp_match = packet_meta_in.meta_eth_is_ipv4
                   && packet_meta_in.meta_ip_is_udp
                   && !packet_meta_in.meta_parse_error;

    feed_accept = basic_udp_match
               && dst_port_match
               && src_ip_match
               && src_mac_match;

    s_axis_tready = m_axis_tready;

    m_axis_tdata  = s_axis_tdata;
    m_axis_tvalid = s_axis_tvalid;
    m_axis_tlast  = s_axis_tlast;
    m_axis_tuser  = s_axis_tuser;

    packet_meta_out = packet_meta_in;
    packet_meta_out.meta_rule_match = feed_accept;
    packet_meta_out.meta_rule_id    = feed_accept ? 8'd1 : 8'd0;
    packet_meta_out.meta_drop       = !feed_accept;

    // The payload extractor treats non-UDP metadata as "do not emit payload".
    // This prevents non-feed UDP packets from reaching Mold/ITCH without
    // needing to physically suppress the side-stream bytes.
    if (!feed_accept) begin
        packet_meta_out.meta_ip_is_udp = 1'b0;
    end
end

endmodule

`default_nettype wire

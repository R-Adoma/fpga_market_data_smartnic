`timescale 1ns/1ps
`default_nettype none
import mvp_types_pkg::*;

// Test harness preserving the Ethernet parser's original MAC-facing stimulus
// while exercising the new ingress-normalizer boundary.
module eth_parser_normalized_wrapper (
    input  wire         clk,
    input  wire         rst,
    input  wire [31:0]  ingress_ts,

    input  wire [7:0]   s_axis_tdata,
    input  wire         s_axis_tvalid,
    output wire         s_axis_tready,
    input  wire         s_axis_tlast,
    input  wire [0:0]   s_axis_tuser,

    output wire [7:0]   m_axis_tdata,
    output wire         m_axis_tvalid,
    input  wire         m_axis_tready,
    output wire         m_axis_tlast,
    output wire [0:0]   m_axis_tuser,

    output packet_meta_t meta_out
);

wire [7:0] normalized_tdata;
wire       normalized_tkeep;
wire       normalized_tvalid;
wire       normalized_tready;
wire       normalized_tlast;
wire [0:0] normalized_tuser;

ingress_meta_t ingress_meta;

axis_ingress_normalizer u_axis_ingress_normalizer (
    .clk          (clk),
    .rst          (rst),
    .current_ts   (ingress_ts),
    .s_axis_tdata (s_axis_tdata),
    .s_axis_tkeep (1'b1),
    .s_axis_tvalid(s_axis_tvalid),
    .s_axis_tready(s_axis_tready),
    .s_axis_tlast (s_axis_tlast),
    .s_axis_tuser (s_axis_tuser),
    .m_axis_tdata (normalized_tdata),
    .m_axis_tkeep (normalized_tkeep),
    .m_axis_tvalid(normalized_tvalid),
    .m_axis_tready(normalized_tready),
    .m_axis_tlast (normalized_tlast),
    .m_axis_tuser (normalized_tuser),
    .ingress_meta (ingress_meta)
);

eth_parser u_eth_parser (
    .clk          (clk),
    .rst          (rst),
    .ingress_meta (ingress_meta),
    .s_axis_tdata (normalized_tdata),
    .s_axis_tvalid(normalized_tvalid),
    .s_axis_tready(normalized_tready),
    .s_axis_tlast (normalized_tlast),
    .s_axis_tuser (normalized_tuser),
    .m_axis_tdata (m_axis_tdata),
    .m_axis_tvalid(m_axis_tvalid),
    .m_axis_tready(m_axis_tready),
    .m_axis_tlast (m_axis_tlast),
    .m_axis_tuser (m_axis_tuser),
    .meta_out     (meta_out)
);

endmodule

`default_nettype wire

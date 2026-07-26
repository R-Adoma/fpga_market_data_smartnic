`timescale 1ns/1ps
`default_nettype none

module udp_mold_itch_wrapper
    import mvp_types_pkg::*;
(
    input  wire              clk,
    input  wire              rst,

    input  wire [7:0]        s_axis_tdata,
    input  wire              s_axis_tvalid,
    output logic             s_axis_tready,
    input  wire              s_axis_tlast,
    input  wire [0:0]        s_axis_tuser,

    input  packet_meta_t     packet_meta_in,
    output mold_packet_meta_t mold_packet_meta_out,
    output itch_event_meta_t  itch_event_meta_out
);

logic [7:0] payload_axis_tdata;
logic       payload_axis_tvalid;
logic       payload_axis_tready;
logic       payload_axis_tlast;
logic [0:0] payload_axis_tuser;

logic [7:0] itch_axis_tdata;
logic       itch_axis_tvalid;
logic       itch_axis_tready;
logic       itch_axis_tlast;
logic [0:0] itch_axis_tuser;

mold_msg_meta_t mold_msg_meta;

udp_payload_extractor u_udp_payload_extractor (
    .clk           (clk),
    .rst           (rst),
    .s_axis_tdata  (s_axis_tdata),
    .s_axis_tvalid (s_axis_tvalid),
    .s_axis_tready (s_axis_tready),
    .s_axis_tlast  (s_axis_tlast),
    .s_axis_tuser  (s_axis_tuser),
    .m_axis_tdata  (payload_axis_tdata),
    .m_axis_tvalid (payload_axis_tvalid),
    .m_axis_tready (payload_axis_tready),
    .m_axis_tlast  (payload_axis_tlast),
    .m_axis_tuser  (payload_axis_tuser),
    .packet_meta_in(packet_meta_in)
);

moldudp64_parser u_moldudp64_parser (
    .clk            (clk),
    .rst            (rst),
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
    .packet_meta_out(mold_packet_meta_out),
    .msg_meta_out   (mold_msg_meta)
);

itch_parser u_itch_parser (
    .clk           (clk),
    .rst           (rst),
    .s_axis_tdata  (itch_axis_tdata),
    .s_axis_tvalid (itch_axis_tvalid),
    .s_axis_tready (itch_axis_tready),
    .s_axis_tlast  (itch_axis_tlast),
    .s_axis_tuser  (itch_axis_tuser),
    .msg_meta_in   (mold_msg_meta),
    .event_meta_out(itch_event_meta_out)
);

endmodule

`default_nettype wire

`timescale 1ns/1ps
`default_nettype none

module tx_action_packet_path
    import mvp_types_pkg::*;
#(
    parameter int FIFO_DEPTH = 8,
    parameter logic [47:0] DEST_MAC = 48'hFFFF_FFFF_FFFF,
    parameter logic [47:0] SRC_MAC  = 48'h0200_0000_0001,
    parameter logic [15:0] ETH_TYPE = 16'h88B6
)(
    input  wire                   clk,
    input  wire                   rst,
    input  wire                   clear,

    input  wire                   s_action_valid,
    output logic                  s_action_ready,
    input  controller_tx_action_t s_action,

    output logic [7:0]            m_axis_tdata,
    output logic                  m_axis_tkeep,
    output logic                  m_axis_tvalid,
    input  wire                   m_axis_tready,
    output logic                  m_axis_tlast,
    output logic [0:0]            m_axis_tuser,

    output logic                  fifo_full,
    output logic                  fifo_empty,
    output logic                  tx_busy,
    output logic [31:0]           frame_count
);

controller_tx_action_t fifo_action;
logic                  fifo_action_valid;
logic                  fifo_action_ready;

tx_action_fifo #(
    .DEPTH(FIFO_DEPTH)
) u_tx_action_fifo (
    .clk           (clk),
    .rst           (rst),
    .clear         (clear),
    .s_action_valid(s_action_valid),
    .s_action_ready(s_action_ready),
    .s_action      (s_action),
    .m_action_valid(fifo_action_valid),
    .m_action_ready(fifo_action_ready),
    .m_action      (fifo_action),
    .full          (fifo_full),
    .empty         (fifo_empty),
    .level         ()
);

tx_action_packet_builder #(
    .DEST_MAC(DEST_MAC),
    .SRC_MAC (SRC_MAC),
    .ETH_TYPE(ETH_TYPE)
) u_tx_action_packet_builder (
    .clk          (clk),
    .rst          (rst),
    .clear        (clear),
    .action_valid (fifo_action_valid),
    .action_ready (fifo_action_ready),
    .action_in    (fifo_action),
    .m_axis_tdata (m_axis_tdata),
    .m_axis_tkeep (m_axis_tkeep),
    .m_axis_tvalid(m_axis_tvalid),
    .m_axis_tready(m_axis_tready),
    .m_axis_tlast (m_axis_tlast),
    .m_axis_tuser (m_axis_tuser),
    .busy         (tx_busy),
    .frame_count  (frame_count)
);

endmodule

`default_nettype wire

`timescale 1ns/1ps
`default_nettype none

// Top-level SmartNIC datapath wrapper. Small FIFOs isolate the streaming RX
// parser from the multi-cycle decision/recovery/action path.
module smartnic_core
    import mvp_types_pkg::*;
#(
    parameter int EVENT_FIFO_DEPTH = 16,
    parameter int CONFIG_FIFO_DEPTH = 8,
    parameter int TX_FIFO_DEPTH = 8,
    parameter logic [47:0] TX_DEST_MAC = 48'hFFFF_FFFF_FFFF,
    parameter logic [47:0] TX_SRC_MAC  = 48'h0200_0000_0001,
    parameter logic [15:0] TX_ETH_TYPE = 16'h88B6
)(
    input  wire          rx_clk,
    input  wire          rx_rst,
    input  wire          decision_clk,
    input  wire          decision_rst,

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

    output packet_meta_t          packet_meta_out,
    output decision_event_t       decision_event_debug,
    output logic                  decision_event_debug_valid,
    output controller_tx_action_t tx_action_debug,
    output logic                  tx_action_debug_valid,
    output logic [31:0]           rx_ts_counter,
    output logic                  event_fifo_overflow,
    output logic                  config_fifo_overflow
);

localparam int DECISION_EVENT_W = $bits(decision_event_t);
localparam int CONFIG_WRITE_W = $bits(rule_config_write_t);

logic [7:0] parser_tx_tdata;
logic       parser_tx_tkeep;
logic       parser_tx_tvalid;
logic       parser_tx_tready;
logic       parser_tx_tlast;
logic [0:0] parser_tx_tuser;

logic                  rx_decision_event_valid;
decision_event_t       rx_decision_event;
logic                  rx_cfg_wr_valid;
logic                  rx_cfg_wr_ready;
logic [1:0]            rx_cfg_wr_index;
rule_config_field_t    rx_cfg_wr_field;
logic [31:0]           rx_cfg_wr_value;
logic                  cfg_error_valid;
config_error_t         cfg_error_code;
rule_config_write_t    rx_cfg_fifo_data;

logic                  decision_event_fifo_valid;
logic                  decision_event_fifo_ready;
logic                  controller_normal_event_ready;
logic                  controller_recovered_event_ready;
decision_event_t       decision_event_fifo_data;
logic                  cfg_fifo_valid;
logic                  cfg_fifo_ready;
rule_config_write_t    cfg_fifo_data;

logic                  controller_tx_action_valid;
logic                  controller_tx_action_ready;
controller_tx_action_t controller_tx_action;

logic tx_fifo_full;
logic tx_fifo_empty;
logic tx_busy;
logic [31:0] tx_frame_count;
logic [31:0] decision_ts_counter;
logic event_fifo_overflow_decision_sync1;
logic event_fifo_overflow_decision_sync2;
decision_event_t zero_decision_event;

logic                  recovery_gap_valid;
logic [63:0]           recovery_gap_start_seq;
logic [63:0]           recovery_gap_end_seq;
logic                  recovery_active;
logic                  recovery_freeze_normal_fifo;
logic                  recovery_feed_unhealthy;
logic                  recovery_request_valid;
logic [63:0]           recovery_request_seq;
logic                  recovery_request_ready;
logic                  recovered_event_valid;
decision_event_t       recovered_event;
logic [3:0]            recovery_missing_count;
logic                  session_rearm_toggle_rx;
logic                  session_rearm_sync1;
logic                  session_rearm_sync2;
logic                  session_rearm_sync2_d;
logic                  session_rearm_pulse;

assign parser_tx_tready = 1'b1;
assign decision_event_debug = rx_decision_event;
assign decision_event_debug_valid = rx_decision_event_valid;
assign tx_action_debug = controller_tx_action;
assign tx_action_debug_valid = controller_tx_action_valid;
assign zero_decision_event = '0;

assign rx_cfg_fifo_data.index = rx_cfg_wr_index;
assign rx_cfg_fifo_data.field = rx_cfg_wr_field;
assign rx_cfg_fifo_data.value = rx_cfg_wr_value;
assign session_rearm_pulse = session_rearm_sync2 ^ session_rearm_sync2_d;

// A clean Mold session change is the protocol boundary at which state can be
// rebuilt. Use a toggle synchronizer so the one-cycle RX indication cannot be
// missed even when the two structural clock ports are driven differently in a
// robustness simulation. The deployed design drives both from the same 125 MHz
// clock.
always_ff @(posedge rx_clk) begin
    if (rx_rst) begin
        session_rearm_toggle_rx <= 1'b0;
    end else if (rx_decision_event_valid
              && (rx_decision_event.rx_status == RX_STATUS_SESSION_CHANGE)) begin
        session_rearm_toggle_rx <= ~session_rearm_toggle_rx;
    end
end

always_ff @(posedge decision_clk) begin
    if (decision_rst) begin
        session_rearm_sync1   <= 1'b0;
        session_rearm_sync2   <= 1'b0;
        session_rearm_sync2_d <= 1'b0;
    end else begin
        session_rearm_sync1   <= session_rearm_toggle_rx;
        session_rearm_sync2   <= session_rearm_sync1;
        session_rearm_sync2_d <= session_rearm_sync2;
    end
end

logic_wrapper u_logic_wrapper (
    .logic_clk           (rx_clk),
    .logic_rst           (rx_rst),
    .rx_overflow         (event_fifo_overflow),
    .s_axis_rx_tdata     (s_axis_rx_tdata),
    .s_axis_rx_tkeep     (s_axis_rx_tkeep),
    .s_axis_rx_tvalid    (s_axis_rx_tvalid),
    .s_axis_rx_tready    (s_axis_rx_tready),
    .s_axis_rx_tlast     (s_axis_rx_tlast),
    .s_axis_rx_tuser     (s_axis_rx_tuser),
    .m_axis_tx_tdata     (parser_tx_tdata),
    .m_axis_tx_tkeep     (parser_tx_tkeep),
    .m_axis_tx_tvalid    (parser_tx_tvalid),
    .m_axis_tx_tready    (parser_tx_tready),
    .m_axis_tx_tlast     (parser_tx_tlast),
    .m_axis_tx_tuser     (parser_tx_tuser),
    .packet_meta_out     (packet_meta_out),
    .decision_event_valid(rx_decision_event_valid),
    .decision_event_out  (rx_decision_event),
    .cfg_wr_valid        (rx_cfg_wr_valid),
    .cfg_wr_ready        (rx_cfg_wr_ready),
    .cfg_wr_index        (rx_cfg_wr_index),
    .cfg_wr_field        (rx_cfg_wr_field),
    .cfg_wr_value        (rx_cfg_wr_value),
    .cfg_error_valid     (cfg_error_valid),
    .cfg_error_code      (cfg_error_code),
    .ts_counter          (rx_ts_counter)
);

smartnic_async_fifo #(
    .WIDTH(DECISION_EVENT_W),
    .DEPTH(EVENT_FIFO_DEPTH)
) u_decision_event_fifo (
    .wr_clk     (rx_clk),
    .wr_rst     (rx_rst),
    .wr_valid   (rx_decision_event_valid),
    .wr_ready   (),
    .wr_data    (rx_decision_event),
    .wr_overflow(event_fifo_overflow),
    .rd_clk     (decision_clk),
    .rd_rst     (decision_rst),
    .rd_valid   (decision_event_fifo_valid),
    .rd_ready   (decision_event_fifo_ready),
    .rd_data    (decision_event_fifo_data),
    .full       (),
    .empty      ()
);

assign decision_event_fifo_ready = recovery_freeze_normal_fifo
                                 ? 1'b1
                                 : controller_normal_event_ready;

assign recovery_gap_valid = decision_event_fifo_valid
                          && decision_event_fifo_ready
                          && (decision_event_fifo_data.rx_status == RX_STATUS_GAP);
assign recovery_gap_start_seq = decision_event_fifo_data.expected_next_seq;
assign recovery_gap_end_seq   = (decision_event_fifo_data.itch_event.msg_seq >
                                 decision_event_fifo_data.expected_next_seq)
                              ? (decision_event_fifo_data.itch_event.msg_seq - 64'd1)
                              : decision_event_fifo_data.expected_next_seq;

recovery_tracker #(
    .RECOVERY_DEPTH(8)
) u_recovery_tracker (
    .clk                   (decision_clk),
    .rst                   (decision_rst),
    .clear                 (session_rearm_pulse),
    .gap_valid             (recovery_gap_valid),
    .gap_start_seq         (recovery_gap_start_seq),
    .gap_end_seq           (recovery_gap_end_seq),
    .event_in_valid        (decision_event_fifo_valid && decision_event_fifo_ready),
    .event_in              (decision_event_fifo_data),
    .normal_fifo_overflow  (event_fifo_overflow_decision_sync2),
    .recovery_active       (recovery_active),
    .freeze_normal_fifo    (recovery_freeze_normal_fifo),
    .feed_unhealthy        (recovery_feed_unhealthy),
    .recovery_request_valid(recovery_request_valid),
    .recovery_request_seq  (recovery_request_seq),
    .recovery_request_ready(recovery_request_ready),
    .recovered_event_valid (recovered_event_valid),
    .recovered_event       (recovered_event),
    .recovered_event_ready (controller_recovered_event_ready),
    .missing_count         (recovery_missing_count)
);

smartnic_async_fifo #(
    .WIDTH(CONFIG_WRITE_W),
    .DEPTH(CONFIG_FIFO_DEPTH)
) u_config_fifo (
    .wr_clk     (rx_clk),
    .wr_rst     (rx_rst),
    .wr_valid   (rx_cfg_wr_valid),
    .wr_ready   (rx_cfg_wr_ready),
    .wr_data    (rx_cfg_fifo_data),
    .wr_overflow(config_fifo_overflow),
    .rd_clk     (decision_clk),
    .rd_rst     (decision_rst),
    .rd_valid   (cfg_fifo_valid),
    .rd_ready   (cfg_fifo_ready),
    .rd_data    (cfg_fifo_data),
    .full       (),
    .empty      ()
);

decision_controller #(
    .SYMBOL_COUNT(4),
    .SYMBOL_INDEX_W(2)
) u_decision_controller (
    .clk                        (decision_clk),
    .rst                        (decision_rst),
    .normal_event_valid         (decision_event_fifo_valid && !recovery_freeze_normal_fifo),
    .normal_event_ready         (controller_normal_event_ready),
    .normal_event               (decision_event_fifo_data),
    .recovered_event_valid      (recovered_event_valid),
    .recovered_event_ready      (controller_recovered_event_ready),
    .recovered_event            (recovered_event),
    .recovery_freeze_normal_fifo(recovery_freeze_normal_fifo),
    .recovery_feed_unhealthy    (recovery_feed_unhealthy),
    .recovery_request_valid     (recovery_request_valid),
    .recovery_request_seq       (recovery_request_seq),
    .recovery_request_ready     (recovery_request_ready),
    .normal_fifo_overflow       (event_fifo_overflow_decision_sync2),
    .current_ts                 (decision_ts_counter),
    .watch_stock_0              (64'h4141_504C_2020_2020),
    .watch_stock_1              (64'h5453_4C41_2020_2020),
    .watch_stock_2              (64'h4E56_4441_2020_2020),
    .watch_stock_3              (64'h5341_5544_2020_2020),
    .watch_symbol_id_0          (16'd1),
    .watch_symbol_id_1          (16'd2),
    .watch_symbol_id_2          (16'd3),
    .watch_symbol_id_3          (16'd4),
    .cfg_wr_valid               (cfg_fifo_valid),
    .cfg_wr_ready               (cfg_fifo_ready),
    .cfg_wr_index               (cfg_fifo_data.index),
    .cfg_wr_field               (cfg_fifo_data.field),
    .cfg_wr_value               (cfg_fifo_data.value),
    .tx_action_valid            (controller_tx_action_valid),
    .tx_action_ready            (controller_tx_action_ready),
    .tx_action                  (controller_tx_action)
);

always_ff @(posedge decision_clk) begin
    if (decision_rst) begin
        decision_ts_counter <= 32'd0;
        event_fifo_overflow_decision_sync1 <= 1'b0;
        event_fifo_overflow_decision_sync2 <= 1'b0;
    end else begin
        decision_ts_counter <= decision_ts_counter + 32'd1;
        event_fifo_overflow_decision_sync1 <= event_fifo_overflow;
        event_fifo_overflow_decision_sync2 <= event_fifo_overflow_decision_sync1;
    end
end

tx_action_packet_path #(
    .FIFO_DEPTH(TX_FIFO_DEPTH),
    .DEST_MAC  (TX_DEST_MAC),
    .SRC_MAC   (TX_SRC_MAC),
    .ETH_TYPE  (TX_ETH_TYPE)
) u_tx_action_packet_path (
    .clk           (decision_clk),
    .rst           (decision_rst),
    .clear         (1'b0),
    .s_action_valid(controller_tx_action_valid),
    .s_action_ready(controller_tx_action_ready),
    .s_action      (controller_tx_action),
    .m_axis_tdata  (m_axis_tx_tdata),
    .m_axis_tkeep  (m_axis_tx_tkeep),
    .m_axis_tvalid (m_axis_tx_tvalid),
    .m_axis_tready (m_axis_tx_tready),
    .m_axis_tlast  (m_axis_tx_tlast),
    .m_axis_tuser  (m_axis_tx_tuser),
    .fifo_full     (tx_fifo_full),
    .fifo_empty    (tx_fifo_empty),
    .tx_busy       (tx_busy),
    .frame_count   (tx_frame_count)
);

endmodule

`default_nettype wire

`timescale 1ns/1ps
`default_nettype none

// Compress RX-side market/feed metadata into the record that crosses into the
// decision domain.
//
// The decision side should not need to understand every diagnostic pulse from
// the RX path.  It receives one semantic ITCH event plus the highest-priority
// RX/feed status reason that could make the event unsafe to act on.
module rx_decision_event_adapter
    import mvp_types_pkg::*;
(
    input  wire              clk,
    input  wire              rst,

    input  itch_event_meta_t itch_event_in,

    input  wire              feed_healthy,
    input  wire [63:0]       expected_next_seq,

    input  wire              gap_valid,
    input  wire [63:0]       gap_start_seq,
    input  wire              duplicate_valid,
    input  wire              parse_error_valid,
    input  wire              session_change_valid,
    input  wire              overflow_valid,

    output logic             decision_event_valid,
    output decision_event_t  decision_event_out
);

rx_status_code_t rx_status_next;

always_comb begin
    rx_status_next = RX_STATUS_OK;

    if (parse_error_valid || itch_event_in.parse_error) begin
        rx_status_next = RX_STATUS_PARSE_ERROR;
    end else if (overflow_valid) begin
        rx_status_next = RX_STATUS_OVERFLOW;
    end else if (gap_valid) begin
        rx_status_next = RX_STATUS_GAP;
    end else if (session_change_valid) begin
        rx_status_next = RX_STATUS_SESSION_CHANGE;
    end else if (duplicate_valid && itch_event_in.event_valid) begin
        rx_status_next = RX_STATUS_DUPLICATE;
    end
end

always_ff @(posedge clk) begin
    if (rst) begin
        decision_event_valid              <= 1'b0;
        decision_event_out                <= '0;
        decision_event_out.feed_healthy   <= 1'b1;
        decision_event_out.rx_status      <= RX_STATUS_OK;
    end else begin
        decision_event_valid <= itch_event_in.event_valid
                             || (rx_status_next != RX_STATUS_OK);

        decision_event_out.itch_event        <= itch_event_in;
        decision_event_out.feed_healthy      <= feed_healthy;
        decision_event_out.rx_status         <= rx_status_next;
        decision_event_out.expected_next_seq <= gap_valid ? gap_start_seq : expected_next_seq;
    end
end

endmodule

`default_nettype wire

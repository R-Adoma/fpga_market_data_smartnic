`timescale 1ns/1ps
`default_nettype none

// Simple MoldUDP64 sequence gap detector.
//
// The detector observes completed Mold packet metadata.  It does not inspect
// message bytes; it only trusts packet-level sequence metadata from the
// MoldUDP64 parser.
module mold_gap_detector
    import mvp_types_pkg::*;
(
    input  wire              clk,
    input  wire              rst,

    input  mold_packet_meta_t packet_meta_in,

    output logic             feed_seen,
    output logic             feed_healthy,
    output logic [79:0]      current_session,
    output logic [63:0]      expected_next_seq,

    output logic             gap_valid,
    output logic [63:0]      gap_start_seq,
    output logic [63:0]      gap_end_seq,

    output logic             duplicate_valid,
    output logic [63:0]      duplicate_first_seq,

    output logic             parse_error_valid,
    output logic             session_change_valid,

    output logic [31:0]      packet_count,
    output logic [31:0]      gap_count,
    output logic [31:0]      duplicate_count,
    output logic [31:0]      parse_error_count
);

logic same_session;
logic data_packet;

assign same_session = feed_seen && (packet_meta_in.meta_session == current_session);
assign data_packet  = packet_meta_in.meta_valid
                    && !packet_meta_in.meta_parse_error
                    && !packet_meta_in.meta_heartbeat
                    && !packet_meta_in.meta_end_session
                    && (packet_meta_in.meta_msg_count != 16'd0);

always_ff @(posedge clk) begin
    if (rst) begin
        feed_seen            <= 1'b0;
        feed_healthy         <= 1'b1;
        current_session      <= 80'd0;
        expected_next_seq    <= 64'd0;
        gap_valid           <= 1'b0;
        gap_start_seq       <= 64'd0;
        gap_end_seq         <= 64'd0;
        duplicate_valid     <= 1'b0;
        duplicate_first_seq <= 64'd0;
        parse_error_valid   <= 1'b0;
        session_change_valid <= 1'b0;
        packet_count        <= 32'd0;
        gap_count           <= 32'd0;
        duplicate_count     <= 32'd0;
        parse_error_count   <= 32'd0;
    end else begin
        gap_valid            <= 1'b0;
        duplicate_valid      <= 1'b0;
        parse_error_valid    <= 1'b0;
        session_change_valid <= 1'b0;

        if (packet_meta_in.meta_valid) begin
            packet_count <= packet_count + 32'd1;

            if (packet_meta_in.meta_parse_error) begin
                parse_error_valid <= 1'b1;
                parse_error_count <= parse_error_count + 32'd1;
                feed_healthy      <= 1'b0;
            end else if (packet_meta_in.meta_heartbeat) begin
                if (!feed_seen) begin
                    current_session <= packet_meta_in.meta_session;
                end else if (!same_session) begin
                    current_session       <= packet_meta_in.meta_session;
                    session_change_valid  <= 1'b1;
                end
            end else if (packet_meta_in.meta_end_session) begin
                if (feed_seen && !same_session) begin
                    current_session      <= packet_meta_in.meta_session;
                    session_change_valid <= 1'b1;
                end
                feed_healthy <= 1'b0;
            end else if (data_packet) begin
                if (!feed_seen) begin
                    feed_seen         <= 1'b1;
                    feed_healthy      <= 1'b1;
                    current_session   <= packet_meta_in.meta_session;
                    expected_next_seq <= packet_meta_in.meta_next_seq;
                end else if (!same_session) begin
                    feed_healthy         <= 1'b1;
                    current_session      <= packet_meta_in.meta_session;
                    expected_next_seq    <= packet_meta_in.meta_next_seq;
                    session_change_valid <= 1'b1;
                end else if (packet_meta_in.meta_first_seq == expected_next_seq) begin
                    feed_healthy      <= 1'b1;
                    expected_next_seq <= packet_meta_in.meta_next_seq;
                end else if (packet_meta_in.meta_first_seq > expected_next_seq) begin
                    gap_valid        <= 1'b1;
                    gap_start_seq    <= expected_next_seq;
                    gap_end_seq      <= packet_meta_in.meta_first_seq - 64'd1;
                    gap_count        <= gap_count + 32'd1;
                    feed_healthy     <= 1'b0;
                    expected_next_seq <= packet_meta_in.meta_next_seq;
                end else begin
                    duplicate_valid     <= 1'b1;
                    duplicate_first_seq <= packet_meta_in.meta_first_seq;
                    duplicate_count     <= duplicate_count + 32'd1;
                end
            end
        end
    end
end

endmodule

`default_nettype wire

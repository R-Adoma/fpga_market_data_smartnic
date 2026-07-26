`timescale 1ns/1ps
`default_nettype none

// Streaming UDP payload slicer for the fixed-header IPv4 MVP path.
//
// The input stream is still the full Ethernet frame.  The output stream emits
// only UDP payload bytes, with byte 0 of the output corresponding to the first
// byte after the UDP header.  This keeps deeper payload parsers independent of
// Ethernet/IP/UDP frame offsets.
module udp_payload_extractor
    import mvp_types_pkg::*;
(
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

    input  packet_meta_t packet_meta_in
);

localparam logic [15:0] UDP_PAYLOAD_OFFSET = 16'd42;

logic        in_frame;
logic        payload_active;
logic [15:0] skip_remaining;
logic [15:0] payload_remaining;
logic        frame_payload_candidate;
logic [15:0] frame_payload_len;

logic [15:0] payload_len;
logic        payload_is_candidate;
logic        payload_starts_here;
logic        emit_current;
logic [15:0] current_remaining;
logic        output_last;
logic        accept_beat;
logic        output_ready;
logic        skipping_header;
logic        meta_eth_is_ipv4;
logic        meta_ip_is_udp;
logic        meta_parse_error;
logic [15:0] meta_udp_length;
logic        meta_payload_candidate;
logic [15:0] meta_payload_len;

assign meta_eth_is_ipv4 = packet_meta_in.meta_eth_is_ipv4;
assign meta_ip_is_udp   = packet_meta_in.meta_ip_is_udp;
assign meta_parse_error = packet_meta_in.meta_parse_error;
assign meta_udp_length  = packet_meta_in.meta_udp_length;

always_comb begin
    meta_payload_len   = meta_udp_length - 16'd8;
    meta_payload_candidate = meta_eth_is_ipv4
                           && meta_ip_is_udp
                           && !meta_parse_error
                           && (meta_udp_length > 16'd8);

    payload_len        = frame_payload_len;
    payload_is_candidate = frame_payload_candidate;

    skipping_header = !payload_active && (skip_remaining != 16'd0);
    payload_starts_here = !payload_active
                        && payload_is_candidate
                        && (skip_remaining == 16'd0);

    emit_current      = payload_active || payload_starts_here;
    current_remaining = payload_active ? payload_remaining : payload_len;
    output_last       = emit_current && ((current_remaining <= 16'd1) || s_axis_tlast);
    output_ready      = !m_axis_tvalid || m_axis_tready;

    // Non-payload bytes are always consumed. Payload bytes obey downstream
    // backpressure so no payload byte can be dropped.
    s_axis_tready = emit_current ? output_ready : 1'b1;
end

assign accept_beat = s_axis_tvalid && s_axis_tready;

always_ff @(posedge clk) begin
    if (rst) begin
        in_frame          <= 1'b0;
        payload_active    <= 1'b0;
        skip_remaining    <= UDP_PAYLOAD_OFFSET;
        payload_remaining <= 16'd0;
        frame_payload_candidate <= 1'b0;
        frame_payload_len <= 16'd0;
        m_axis_tdata      <= 8'd0;
        m_axis_tvalid     <= 1'b0;
        m_axis_tlast      <= 1'b0;
        m_axis_tuser      <= 1'b0;
    end else begin
        if (m_axis_tvalid && m_axis_tready) begin
            m_axis_tvalid <= 1'b0;
        end

        if (accept_beat) begin
            if (!in_frame) begin
                frame_payload_candidate <= 1'b0;
                frame_payload_len <= 16'd0;
                skip_remaining <= UDP_PAYLOAD_OFFSET - 16'd1;
            end else if (skipping_header) begin
                frame_payload_candidate <= meta_payload_candidate;
                frame_payload_len <= meta_payload_len;
                skip_remaining <= skip_remaining - 16'd1;
            end

            if (emit_current) begin
                m_axis_tdata  <= s_axis_tdata;
                m_axis_tvalid <= 1'b1;
                m_axis_tlast  <= output_last;
                m_axis_tuser  <= s_axis_tuser;
            end

            if (emit_current && !output_last) begin
                payload_active    <= 1'b1;
                payload_remaining <= current_remaining - 16'd1;
            end else begin
                payload_active    <= 1'b0;
                payload_remaining <= 16'd0;
            end

            if (s_axis_tlast) begin
                in_frame   <= 1'b0;
                skip_remaining <= UDP_PAYLOAD_OFFSET;
                frame_payload_candidate <= 1'b0;
                frame_payload_len <= 16'd0;
            end else begin
                in_frame   <= 1'b1;
            end
        end
    end
end

endmodule

`default_nettype wire

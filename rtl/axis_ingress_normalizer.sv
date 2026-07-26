`timescale 1ns/1ps
`default_nettype none
import mvp_types_pkg::*;

// Stable ingress boundary between the Ethernet MAC and the owned datapath.
//
// The stream is forwarded unchanged. The sideband describes the current frame
// with accepted-beat semantics: a byte exists only when both TVALID and TREADY
// are high. This keeps MAC-facing details out of later parsers.
module axis_ingress_normalizer (
    input  wire         clk,
    input  wire         rst,
    input  wire [31:0]  current_ts,

    input  wire [7:0]   s_axis_tdata,
    input  wire         s_axis_tkeep,
    input  wire         s_axis_tvalid,
    output wire         s_axis_tready,
    input  wire         s_axis_tlast,
    input  wire [0:0]   s_axis_tuser,

    output wire [7:0]   m_axis_tdata,
    output wire         m_axis_tkeep,
    output wire         m_axis_tvalid,
    input  wire         m_axis_tready,
    output wire         m_axis_tlast,
    output wire [0:0]   m_axis_tuser,

    output ingress_meta_t ingress_meta
);

wire accept_beat = s_axis_tvalid && s_axis_tready;

logic [15:0] byte_count;
logic [31:0] ingress_ts_reg;
logic        frame_error;
logic        in_frame;

// The normalizer is intentionally transparent: backpressure propagates
// directly to the MAC and no cycle of buffering is introduced.
assign s_axis_tready = m_axis_tready;
assign m_axis_tdata  = s_axis_tdata;
assign m_axis_tkeep  = s_axis_tkeep;
assign m_axis_tvalid = s_axis_tvalid;
assign m_axis_tlast  = s_axis_tlast;
assign m_axis_tuser  = s_axis_tuser;

// Describe the current accepted beat. This keeps EOF metadata aligned with
// TLAST without delaying the stream by a cycle.
always_comb begin
    ingress_meta.frame_start    = accept_beat && !in_frame;
    ingress_meta.frame_complete = accept_beat && s_axis_tlast;
    ingress_meta.in_frame       = in_frame;
    ingress_meta.frame_length   = byte_count;
    ingress_meta.ingress_ts     = ingress_ts_reg;
    ingress_meta.mac_error      = frame_error;

    if (accept_beat) begin
        if (!in_frame) begin
            ingress_meta.frame_length = 16'd1;
            ingress_meta.ingress_ts   = current_ts;
        end else if (byte_count != 16'hFFFF) begin
            ingress_meta.frame_length = byte_count + 16'd1;
        end

        ingress_meta.mac_error = frame_error || s_axis_tuser[0]
                               || !s_axis_tkeep;
    end
end

always_ff @(posedge clk) begin
    if (rst) begin
        in_frame       <= 1'b0;
        byte_count     <= 16'd0;
        ingress_ts_reg <= 32'd0;
        frame_error    <= 1'b0;
    end else begin
        if (accept_beat) begin
            if (!in_frame) begin
                ingress_ts_reg <= current_ts;
                byte_count     <= 16'd1;
                frame_error    <= s_axis_tuser[0] || !s_axis_tkeep;
            end else begin
                if (byte_count != 16'hFFFF) begin
                    byte_count <= byte_count + 16'd1;
                end
                frame_error <= frame_error || s_axis_tuser[0] || !s_axis_tkeep;
            end

            if (s_axis_tlast) begin
                in_frame    <= 1'b0;
                byte_count  <= 16'd0;
                frame_error <= 1'b0;
            end else begin
                in_frame <= 1'b1;
            end
        end
    end
end

endmodule

`default_nettype wire

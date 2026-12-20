`timescale 1ns/1ps

import mvp_types_pkg::*;
`default_nettype wire

// Contract:
// - Ethernet II / IPv4-without-options parser for the v1 hot path.
// - IPv4 options are unsupported: version/IHL must be 0x45.
// - Full metadata correctness is guaranteed when meta_out.meta_valid pulses at EOF.
// - Mid-frame metadata is working state (meta_valid=0), forwarded for pipeline alignment.
// - meta_ip_is_udp becomes meaningful once IP protocol byte is parsed (byte 23).
// - meta_parse_error is sticky within a frame once an error condition is seen.

module ipv4_parser (
    input  logic         clk,
    input  logic         rst,

    input  logic [7:0]   s_axis_tdata,
    input  logic         s_axis_tvalid,
    output logic         s_axis_tready,
    input  logic         s_axis_tlast,
    input  logic [0:0]   s_axis_tuser,

    output logic [7:0]   m_axis_tdata,
    output logic         m_axis_tvalid,
    input  logic         m_axis_tready,
    output logic         m_axis_tlast,
    output logic [0:0]   m_axis_tuser,

    input  ingress_meta_t ingress_meta,
    input  packet_meta_t meta_in,
    output packet_meta_t meta_out
);

logic [15:0] byte_count;
logic        in_frame;
logic        ipv4_header_error;

logic [3:0]  ipv4_version;
logic [3:0]  ipv4_ihl_words;
logic        ipv4_is_udp;
logic [31:0] ipv4_src_ip;
logic [31:0] ipv4_dst_ip;

logic        accept_beat;
logic [3:0]  ipv4_version_final;
logic [3:0]  ipv4_ihl_words_final;
logic        ipv4_is_udp_final;
logic [31:0] ipv4_src_ip_final;
logic [31:0] ipv4_dst_ip_final;
logic        ipv4_header_error_final;

always_comb begin
    s_axis_tready = m_axis_tready;
    m_axis_tdata  = s_axis_tdata;
    m_axis_tvalid = s_axis_tvalid;
    m_axis_tlast  = s_axis_tlast;
    m_axis_tuser  = s_axis_tuser;
end

assign accept_beat = s_axis_tvalid && s_axis_tready;

// Build "final" parsed values including the current accepted beat.
always_comb begin
    if (!in_frame) begin
        ipv4_version_final      = 4'd0;
        ipv4_ihl_words_final    = 4'd0;
        ipv4_is_udp_final       = 1'b0;
        ipv4_src_ip_final       = 32'd0;
        ipv4_dst_ip_final       = 32'd0;
        ipv4_header_error_final = 1'b0;
    end else begin
        ipv4_version_final      = ipv4_version;
        ipv4_ihl_words_final    = ipv4_ihl_words;
        ipv4_is_udp_final       = ipv4_is_udp;
        ipv4_src_ip_final       = ipv4_src_ip;
        ipv4_dst_ip_final       = ipv4_dst_ip;
        ipv4_header_error_final = ipv4_header_error;
    end

    if (accept_beat && meta_in.meta_eth_is_ipv4) begin
        case (byte_count)
            16'd14: begin
                ipv4_version_final   = s_axis_tdata[7:4];
                ipv4_ihl_words_final = s_axis_tdata[3:0];
                ipv4_header_error_final = ((s_axis_tdata[7:4] != 4'd4) || (s_axis_tdata[3:0] != 4'd5));
            end
            16'd23: begin
                ipv4_is_udp_final = (s_axis_tdata == 8'h11);
            end
            16'd26: begin
                ipv4_src_ip_final[31:24] = s_axis_tdata;
            end
            16'd27: begin
                ipv4_src_ip_final[23:16] = s_axis_tdata;
            end
            16'd28: begin
                ipv4_src_ip_final[15:8] = s_axis_tdata;
            end
            16'd29: begin
                ipv4_src_ip_final[7:0] = s_axis_tdata;
            end
            16'd30: begin
                ipv4_dst_ip_final[31:24] = s_axis_tdata;
            end
            16'd31: begin
                ipv4_dst_ip_final[23:16] = s_axis_tdata;
            end
            16'd32: begin
                ipv4_dst_ip_final[15:8] = s_axis_tdata;
            end
            16'd33: begin
                ipv4_dst_ip_final[7:0] = s_axis_tdata;
            end
            default: begin
            end
        endcase
    end
end

always_ff @(posedge clk) begin
    if (rst) begin
        meta_out       <= '0;
        byte_count     <= 16'd0;
        in_frame       <= 1'b0;
        ipv4_header_error <= 1'b0;
        ipv4_version   <= 4'd0;
        ipv4_ihl_words <= 4'd0;
        ipv4_is_udp    <= 1'b0;
        ipv4_src_ip    <= 32'd0;
        ipv4_dst_ip    <= 32'd0;
    end else begin
        // Default low; raised for one cycle on EOF.
        meta_out.meta_valid <= 1'b0;

        if (accept_beat) begin
            if (!in_frame) begin
                in_frame       <= 1'b1;
                byte_count     <= 16'd0;
                ipv4_header_error <= 1'b0;
                ipv4_version   <= 4'd0;
                ipv4_ihl_words <= 4'd0;
                ipv4_is_udp    <= 1'b0;
                ipv4_src_ip    <= 32'd0;
                ipv4_dst_ip    <= 32'd0;
            end

            // Keep downstream metadata aligned to this frame (not previous frame).
            meta_out <= meta_in;
            meta_out.meta_valid     <= 1'b0;
            meta_out.meta_ingress_ts <= ingress_meta.ingress_ts;
            meta_out.meta_src_ip    <= meta_in.meta_eth_is_ipv4 ? ipv4_src_ip_final : 32'd0;
            meta_out.meta_dst_ip    <= meta_in.meta_eth_is_ipv4 ? ipv4_dst_ip_final : 32'd0;
            meta_out.meta_ip_is_udp <= meta_in.meta_eth_is_ipv4 ? ipv4_is_udp_final : 1'b0;

            if (meta_in.meta_eth_is_ipv4) begin
                meta_out.meta_parse_error <= meta_in.meta_parse_error
                                          || ingress_meta.mac_error
                                          || ipv4_header_error_final;
            end else begin
                meta_out.meta_parse_error <= meta_in.meta_parse_error
                                          || ingress_meta.mac_error;
            end

            // Update parser state with current beat included.
            ipv4_version      <= ipv4_version_final;
            ipv4_ihl_words    <= ipv4_ihl_words_final;
            ipv4_is_udp       <= ipv4_is_udp_final;
            ipv4_src_ip       <= ipv4_src_ip_final;
            ipv4_dst_ip       <= ipv4_dst_ip_final;
            ipv4_header_error <= ipv4_header_error_final;

            if (s_axis_tlast) begin
                in_frame <= 1'b0;

                meta_out.meta_valid     <= 1'b1;
                meta_out.meta_frame_length <= ingress_meta.frame_length;
                meta_out.meta_ingress_ts <= ingress_meta.ingress_ts;
                meta_out.meta_ip_is_udp <= meta_in.meta_eth_is_ipv4 ? ipv4_is_udp_final : 1'b0;

                if (meta_in.meta_eth_is_ipv4) begin
                    meta_out.meta_parse_error <= meta_in.meta_parse_error
                                              || ingress_meta.mac_error
                                              || ipv4_header_error_final
                                              || (byte_count < 16'd33);
                end else begin
                    meta_out.meta_parse_error <= meta_in.meta_parse_error
                                              || ingress_meta.mac_error;
                end

                byte_count <= 16'd0;
            end else begin
                // No fields are decoded beyond byte 33. Saturation prevents
                // long payloads wrapping around and overwriting the header.
                if (byte_count < 16'd34)
                    byte_count <= byte_count + 16'd1;
            end
        end
    end
end

endmodule

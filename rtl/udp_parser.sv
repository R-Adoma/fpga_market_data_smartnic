`timescale 1ns/1ps
`default_nettype wire
import mvp_types_pkg::*;

// Contract:
// - Fixed-offset UDP parser for Ethernet II + IPv4 without options.
// - UDP header is expected at frame bytes 34..41; UDP payload starts at byte 42.
// - UDP checksum bytes are required to be present but are not validated in v1.
// - Full metadata correctness is guaranteed when meta_out.meta_valid pulses at EOF.
// - Mid-frame metadata is working state (meta_valid=0), forwarded for pipeline alignment.
// - UDP fields are meaningful only for IPv4+UDP context; otherwise they are driven to 0.
// - meta_parse_error is sticky within a frame once an error condition is seen.

module udp_parser (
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
logic        accept_beat;

logic [15:0] udp_src_port;
logic [15:0] udp_dst_port;
logic [15:0] udp_length;

logic [15:0] udp_src_port_final;
logic [15:0] udp_dst_port_final;
logic [15:0] udp_length_final;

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
        udp_src_port_final = 16'd0;
        udp_dst_port_final = 16'd0;
        udp_length_final   = 16'd0;
    end else begin
        udp_src_port_final = udp_src_port;
        udp_dst_port_final = udp_dst_port;
        udp_length_final   = udp_length;
    end

    if (accept_beat && meta_in.meta_eth_is_ipv4 && meta_in.meta_ip_is_udp) begin
        case (byte_count)
            16'd34: udp_src_port_final[15:8] = s_axis_tdata;
            16'd35: udp_src_port_final[7:0]  = s_axis_tdata;
            16'd36: udp_dst_port_final[15:8] = s_axis_tdata;
            16'd37: udp_dst_port_final[7:0]  = s_axis_tdata;
            16'd38: udp_length_final[15:8]   = s_axis_tdata;
            16'd39: udp_length_final[7:0]    = s_axis_tdata;
            default: begin
            end
        endcase
    end
end

always_ff @(posedge clk) begin
    if (rst) begin
        meta_out      <= '0;
        byte_count    <= 16'd0;
        in_frame      <= 1'b0;
        udp_src_port  <= 16'd0;
        udp_dst_port  <= 16'd0;
        udp_length    <= 16'd0;
    end else begin
        // Default low; raised for one cycle on EOF.
        meta_out.meta_valid <= 1'b0;

        if (accept_beat) begin
            if (!in_frame) begin
                in_frame     <= 1'b1;
                byte_count   <= 16'd0;
                udp_src_port <= 16'd0;
                udp_dst_port <= 16'd0;
                udp_length   <= 16'd0;
            end

            // Keep downstream metadata aligned to this frame (not previous frame).
            meta_out <= meta_in;
            meta_out.meta_valid      <= 1'b0;
            meta_out.meta_ingress_ts <= ingress_meta.ingress_ts;
            meta_out.meta_src_port   <= (meta_in.meta_eth_is_ipv4 && meta_in.meta_ip_is_udp) ? udp_src_port_final : 16'd0;
            meta_out.meta_dst_port   <= (meta_in.meta_eth_is_ipv4 && meta_in.meta_ip_is_udp) ? udp_dst_port_final : 16'd0;
            meta_out.meta_udp_length <= (meta_in.meta_eth_is_ipv4 && meta_in.meta_ip_is_udp) ? udp_length_final : 16'd0;
            meta_out.meta_parse_error <= meta_in.meta_parse_error
                                      || ingress_meta.mac_error;

            udp_src_port <= udp_src_port_final;
            udp_dst_port <= udp_dst_port_final;
            udp_length   <= udp_length_final;

            if (s_axis_tlast) begin
                in_frame <= 1'b0;

                meta_out.meta_valid      <= 1'b1;
                meta_out.meta_frame_length <= ingress_meta.frame_length;
                meta_out.meta_ingress_ts <= ingress_meta.ingress_ts;
                meta_out.meta_src_port   <= udp_src_port_final;
                meta_out.meta_dst_port   <= udp_dst_port_final;
                meta_out.meta_udp_length <= udp_length_final;

	                if (meta_in.meta_eth_is_ipv4 && meta_in.meta_ip_is_udp) begin
	                    meta_out.meta_parse_error <= meta_in.meta_parse_error
	                                              || ingress_meta.mac_error
	                                              || (byte_count < 16'd13)
	                                              || (meta_in.meta_eth_is_ipv4 && (byte_count < 16'd33))
	                                              || (byte_count < 16'd41)
	                                              || (udp_length_final < 16'd8);
	                end else begin
                    meta_out.meta_parse_error <= meta_in.meta_parse_error
                                              || ingress_meta.mac_error
                                              || (byte_count < 16'd13)
                                              || (meta_in.meta_eth_is_ipv4 && (byte_count < 16'd33));
                end

                byte_count <= 16'd0;
            end else begin
                byte_count <= byte_count + 16'd1;
            end
        end
    end
end

endmodule

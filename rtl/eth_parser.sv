`timescale 1ns/1ps
// Contract:
// - Post-MAC Ethernet II parser: byte 0 is destination MAC.
// - Preamble, SFD, FCS, and inter-frame gap are not presented to this module.
// - VLAN-tagged frames are unsupported in v1; TPID 0x8100/0x88A8 is treated as a non-IPv4 EtherType.
// - Full metadata correctness is guaranteed when meta_out.meta_valid pulses at EOF.
// - Mid-frame metadata is working state (meta_valid=0), used by downstream parsers.
// - meta_current includes the presented byte; complete candidate correctness
//   is guaranteed on accepted beats only. It is not a registered valid pulse.
// - meta_eth_is_ipv4 becomes meaningful once EtherType is complete (byte 13).
// - Timestamp, accepted frame length, and sticky MAC errors come from the
//   ingress normalizer.
// - meta_parse_error is sticky within a frame once an error condition is seen.

module eth_parser 
    import mvp_types_pkg::*;
(
    input  logic       clk,
    input  logic       rst,
    input  ingress_meta_t ingress_meta,

    input  logic [7:0] s_axis_tdata,
    input  logic       s_axis_tvalid,
    output logic       s_axis_tready,
    input  logic       s_axis_tlast,
    input  logic [0:0] s_axis_tuser,

    output logic [7:0] m_axis_tdata,
    output logic       m_axis_tvalid,
    input  logic       m_axis_tready,
    output logic       m_axis_tlast,
    output logic [0:0] m_axis_tuser,

    output packet_meta_t meta_out,
    output packet_meta_t meta_current
);

always_comb begin
    s_axis_tready = m_axis_tready;
    m_axis_tdata  = s_axis_tdata;
    m_axis_tvalid = s_axis_tvalid;
    m_axis_tlast  = s_axis_tlast;
    m_axis_tuser  = s_axis_tuser;
end

logic [15:0] byte_count;
logic        in_frame;
logic        accept_beat;

logic [47:0] dst_mac_final;
logic [47:0] src_mac_final;
logic [15:0] eth_type_final;
logic        eth_is_ipv4_final;

assign accept_beat = s_axis_tvalid && s_axis_tready;

always_comb begin
    if (!in_frame) begin
        dst_mac_final     = 48'd0;
        src_mac_final     = 48'd0;
        eth_type_final    = 16'd0;
        eth_is_ipv4_final = 1'b0;
    end else begin
        dst_mac_final     = meta_out.meta_dst_mac;
        src_mac_final     = meta_out.meta_src_mac;
        eth_type_final    = meta_out.meta_eth_type;
        eth_is_ipv4_final = meta_out.meta_eth_is_ipv4;
    end

    if (s_axis_tvalid) begin
        unique case (byte_count)
            16'd0:  dst_mac_final[47:40] = s_axis_tdata;
            16'd1:  dst_mac_final[39:32] = s_axis_tdata;
            16'd2:  dst_mac_final[31:24] = s_axis_tdata;
            16'd3:  dst_mac_final[23:16] = s_axis_tdata;
            16'd4:  dst_mac_final[15:8]  = s_axis_tdata;
            16'd5:  dst_mac_final[7:0]   = s_axis_tdata;
            16'd6:  src_mac_final[47:40] = s_axis_tdata;
            16'd7:  src_mac_final[39:32] = s_axis_tdata;
            16'd8:  src_mac_final[31:24] = s_axis_tdata;
            16'd9:  src_mac_final[23:16] = s_axis_tdata;
            16'd10: src_mac_final[15:8]  = s_axis_tdata;
            16'd11: src_mac_final[7:0]   = s_axis_tdata;
            16'd12: eth_type_final[15:8] = s_axis_tdata;
            16'd13: begin
                eth_type_final[7:0] = s_axis_tdata;
                eth_is_ipv4_final   = ({eth_type_final[15:8], s_axis_tdata} == 16'h0800);
            end
            default: begin
            end
        endcase
    end
end

// Header candidates do not depend on READY. Ingress length/error/timestamp
// have accepted-beat semantics, so the full candidate is guaranteed only
// when VALID && READY. Nothing here drives the stream handshake.
always_comb begin
    meta_current = in_frame ? meta_out : '0;
    meta_current.meta_valid = s_axis_tvalid && s_axis_tlast;
    meta_current.meta_dst_mac = dst_mac_final;
    meta_current.meta_src_mac = src_mac_final;
    meta_current.meta_eth_type = eth_type_final;
    meta_current.meta_eth_is_ipv4 = eth_is_ipv4_final;
    meta_current.meta_ingress_ts = ingress_meta.ingress_ts;
    meta_current.meta_frame_length = ingress_meta.frame_length;
    meta_current.meta_parse_error = ingress_meta.mac_error ||
        (s_axis_tvalid && s_axis_tlast && byte_count < 16'd13);
end

always_ff @(posedge clk) begin
    if (rst) begin
        meta_out    <= '0;
        byte_count  <= 16'd0;
        in_frame    <= 1'b0;
    end else begin
        meta_out.meta_valid <= 1'b0; // 1-cycle pulse on EOF only

        if (accept_beat) begin
            meta_out <= meta_current;
            // Preserve the registered interface's EOF-only length update.
            if (!s_axis_tlast)
                meta_out.meta_frame_length <= in_frame ? meta_out.meta_frame_length : 16'd0;
            if (!in_frame) begin
                in_frame    <= 1'b1;
                byte_count  <= 16'd0;
            end


            if (s_axis_tlast) begin
                in_frame                <= 1'b0;
                byte_count              <= 16'd0;
            end else begin
                if (byte_count < 16'd14)
                    byte_count <= byte_count + 16'd1;
            end
        end
    end
end

endmodule

`default_nettype wire

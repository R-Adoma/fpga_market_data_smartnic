`timescale 1ns/1ps

module ethernet_formal (
    input logic clk,
    input logic rst,

    input logic [31:0] current_ts,

    input logic [7:0] s_axis_tdata,
    input logic       s_axis_tkeep,
    input logic       s_axis_tvalid,
    input logic       s_axis_tlast,
    input logic [0:0] s_axis_tuser,

    input logic       m_axis_tready
);

    import mvp_types_pkg::*;


    // =====================================================
    // Interface signals
    // =====================================================

    wire s_axis_tready;

    wire [7:0] norm_tdata;
    wire       norm_tkeep;
    wire       norm_tvalid;
    wire       norm_tready;
    wire       norm_tlast;
    wire [0:0] norm_tuser;

    ingress_meta_t ingress_meta;

    wire [7:0] m_axis_tdata;
    wire       m_axis_tvalid;
    wire       m_axis_tlast;
    wire [0:0] m_axis_tuser;

    packet_meta_t meta_out;
    packet_meta_t meta_current;


    // =====================================================
    // DUT: Ingress normalizer
    // =====================================================

    axis_ingress_normalizer normalizer (
        .clk           (clk),
        .rst           (rst),
        .current_ts    (current_ts),

        .s_axis_tdata  (s_axis_tdata),
        .s_axis_tkeep  (s_axis_tkeep),
        .s_axis_tvalid (s_axis_tvalid),
        .s_axis_tready (s_axis_tready),
        .s_axis_tlast  (s_axis_tlast),
        .s_axis_tuser  (s_axis_tuser),

        .m_axis_tdata  (norm_tdata),
        .m_axis_tkeep  (norm_tkeep),
        .m_axis_tvalid (norm_tvalid),
        .m_axis_tready (norm_tready),
        .m_axis_tlast  (norm_tlast),
        .m_axis_tuser  (norm_tuser),

        .ingress_meta  (ingress_meta)
    );


    // =====================================================
    // DUT: Ethernet parser
    // =====================================================

    eth_parser parser (
        .clk           (clk),
        .rst           (rst),

        .ingress_meta  (ingress_meta),

        .s_axis_tdata  (norm_tdata),
        .s_axis_tvalid (norm_tvalid),
        .s_axis_tready (norm_tready),
        .s_axis_tlast  (norm_tlast),
        .s_axis_tuser  (norm_tuser),

        .m_axis_tdata  (m_axis_tdata),
        .m_axis_tvalid (m_axis_tvalid),
        .m_axis_tready (m_axis_tready),
        .m_axis_tlast  (m_axis_tlast),
        .m_axis_tuser  (m_axis_tuser),

        .meta_out      (meta_out),
        .meta_current  (meta_current)
    );


    // =====================================================
    // Formal helper signals
    // =====================================================

    wire accept_beat =
        s_axis_tvalid && m_axis_tready;

    wire accepted_eof =
        accept_beat && s_axis_tlast;

    logic f_past_valid = 1'b0;
    packet_meta_t f_candidate;


    // =====================================================
    // Reference header and metadata state
    // =====================================================

    logic [111:0] f_header;
    logic [111:0] f_header_next;

    // Number of previously accepted header bytes.
    // Saturates at 14 once the header is complete.
    logic [3:0] f_position;

    packet_meta_t f_meta;
    packet_meta_t f_meta_next;


    // =====================================================
    // Reference model: combinational next state
    // =====================================================

    always_comb begin

        f_header_next = f_header;

        f_meta_next = f_meta;

        // Metadata validity is associated with EOF
        f_meta_next.meta_valid = 1'b0;


        if (accept_beat) begin

            // First byte of a new frame
            if (f_position == 0) begin

                f_header_next = '0;
                f_meta_next   = '0;

            end


            // Capture only the first 14 accepted bytes
            if (f_position < 14) begin

                f_header_next[
                    111 - 8*f_position -: 8
                ] = s_axis_tdata;

            end


            // Decode the assembled reference header
            f_meta_next.meta_dst_mac =
                f_header_next[111:64];

            f_meta_next.meta_src_mac =
                f_header_next[63:16];

            f_meta_next.meta_eth_type =
                f_header_next[15:0];


            // IPv4 classification becomes meaningful
            // when the final EtherType byte is accepted.
            f_meta_next.meta_eth_is_ipv4 =
                (f_position >= 13) &&
                (f_header_next[15:0] == 16'h0800);


            // The normalizer has already been verified
            // for timestamp and sticky error semantics.
            f_meta_next.meta_ingress_ts =
                ingress_meta.ingress_ts;

            f_meta_next.meta_parse_error =
                ingress_meta.mac_error;


            // Finalise metadata at EOF
            if (s_axis_tlast) begin

                f_meta_next.meta_valid = 1'b1;

                f_meta_next.meta_frame_length =
                    ingress_meta.frame_length;

                // Fewer than 14 accepted bytes
                // constitutes a truncated header.
                f_meta_next.meta_parse_error =
                    ingress_meta.mac_error ||
                    (f_position < 13);

            end

        end

    end


    // =====================================================
    // Candidate correctness is checked only on accepted beats, since ingress
    // sidebands deliberately have accepted-beat semantics.
    always_comb begin
        f_candidate = f_meta_next;
        f_candidate.meta_frame_length = ingress_meta.frame_length;
    end

    always @(posedge clk) begin
        if (f_past_valid && !rst && accept_beat)
            assert(meta_current == f_candidate);
        if (f_past_valid && !$past(rst)) begin
            if ($past(accept_beat)) begin
                if ($past(s_axis_tlast))
                    assert(meta_out == $past(meta_current));
                else begin
                    assert(meta_out.meta_dst_mac == $past(meta_current.meta_dst_mac));
                    assert(meta_out.meta_src_mac == $past(meta_current.meta_src_mac));
                    assert(meta_out.meta_eth_type == $past(meta_current.meta_eth_type));
                    assert(meta_out.meta_eth_is_ipv4 == $past(meta_current.meta_eth_is_ipv4));
                end
            end else begin
                assert($stable(parser.byte_count));
                assert($stable(parser.in_frame));
                assert($stable(meta_out.meta_dst_mac));
                assert($stable(meta_out.meta_src_mac));
                assert($stable(meta_out.meta_eth_type));
                assert($stable(meta_out.meta_parse_error));
            end
        end
    end

    // Reference model: sequential state
    // =====================================================

    always @(posedge clk) begin

        if (rst) begin

            f_position <= 4'd0;
            f_header   <= '0;
            f_meta     <= '0;

        end else begin

            f_header <= f_header_next;
            f_meta   <= f_meta_next;


            if (accept_beat) begin

                if (s_axis_tlast) begin

                    f_position <= 4'd0;

                end else if (f_position < 14) begin

                    f_position <= f_position + 4'd1;

                end

            end

        end

    end

    // =====================================================
    // Inductive state invariants
    // =====================================================

    always @(posedge clk) begin
        if (f_past_valid) begin

            // DUT and reference state alignment
            assert(parser.byte_count == {12'd0, f_position});
            assert(parser.in_frame == (f_position != 0));

            // Reference position bounds
            assert(f_position <= 4'd14);

            // Reference header and metadata consistency
            assert(f_header[111:64] == f_meta.meta_dst_mac);
            assert(f_header[63:16]  == f_meta.meta_src_mac);
            assert(f_header[15:0]   == f_meta.meta_eth_type);

            // Complete header classification
            if (f_position == 4'd14) begin
                assert(
                    f_meta.meta_eth_is_ipv4 ==
                    (f_header[15:0] == 16'h0800)
                );
            end

            // Incomplete header classification
            if (f_position > 4'd0 &&
                f_position < 4'd14) begin

                assert(!f_meta.meta_eth_is_ipv4);

            end

        end
    end


    // =====================================================
    // Formal assumptions
    // =====================================================

    always @(posedge clk) begin

        f_past_valid <= 1'b1;

        // Initialise both DUTs through reset
        if (!f_past_valid)
            assume(rst);


        // External AXIS source must obey the protocol
        if (f_past_valid && !rst && !$past(rst)) begin

            if ($past(s_axis_tvalid &&
                      !s_axis_tready)) begin

                assume(s_axis_tvalid);

                assume($stable(s_axis_tdata));
                assume($stable(s_axis_tkeep));
                assume($stable(s_axis_tlast));
                assume($stable(s_axis_tuser));

            end

        end

    end




    // =====================================================
    // Property group 1: AXIS transparency
    // =====================================================

    always @(posedge clk) begin

        assert(s_axis_tready == m_axis_tready);

        assert(m_axis_tdata  == s_axis_tdata);
        assert(m_axis_tvalid == s_axis_tvalid);
        assert(m_axis_tlast  == s_axis_tlast);
        assert(m_axis_tuser  == s_axis_tuser);

        // TKEEP is forwarded by the normalizer.
        // The Ethernet parser has no TKEEP port.
        assert(norm_tkeep == s_axis_tkeep);

    end


    // =====================================================
    // Property group 2: Output stability under stalls
    // =====================================================

    always @(posedge clk) begin

        if (f_past_valid && !rst && !$past(rst)) begin

            if ($past(m_axis_tvalid &&
                      !m_axis_tready)) begin

                assert(m_axis_tvalid);

                assert($stable(m_axis_tdata));
                assert($stable(m_axis_tlast));
                assert($stable(m_axis_tuser));
                assert($stable(norm_tkeep));

            end

        end

    end


    // =====================================================
    // Property group 3: Metadata timing
    // =====================================================

    always @(posedge clk) begin

        if (f_past_valid) begin

            if ($past(rst)) begin

                assert(!meta_out.meta_valid);

            end else begin

                // Exactly one metadata transaction
                // per accepted EOF.
                assert(
                    meta_out.meta_valid ==
                    $past(accepted_eof)
                );

            end

        end

    end


    // =====================================================
    // Property group 4: Header reconstruction
    // =====================================================

    always @(posedge clk) begin

        if (f_past_valid) begin

            assert(
                meta_out.meta_dst_mac ==
                f_meta.meta_dst_mac
            );

            assert(
                meta_out.meta_src_mac ==
                f_meta.meta_src_mac
            );

            assert(
                meta_out.meta_eth_type ==
                f_meta.meta_eth_type
            );

            assert(
                meta_out.meta_eth_is_ipv4 ==
                f_meta.meta_eth_is_ipv4
            );

        end

    end


    // =====================================================
    // Property group 5: Complete metadata correctness
    // =====================================================

    always @(posedge clk) begin

        if (f_past_valid) begin

            assert(
                meta_out.meta_parse_error ==
                f_meta.meta_parse_error
            );

            assert(
                meta_out.meta_ingress_ts ==
                f_meta.meta_ingress_ts
            );

            assert(
                meta_out.meta_frame_length ==
                f_meta.meta_frame_length
            );

            // Check the entire packed metadata structure,
            // including fields not populated by this stage.
            assert(meta_out == f_meta);

        end

    end


    // =====================================================
    // Property group 6: Frame isolation and reset
    // =====================================================

    always @(posedge clk) begin

        if (f_past_valid) begin

            // Synchronous reset clears all metadata
            if ($past(rst)) begin

                assert(meta_out == '0);

                assert(f_position == 0);

            end


            // First accepted byte of a new frame
            if (!$past(rst) &&
                $past(accept_beat) &&
                $past(f_position) == 0) begin

                assert(
                    meta_out.meta_dst_mac ==
                    {$past(s_axis_tdata), 40'd0}
                );

                assert(meta_out.meta_src_mac == 0);
                assert(meta_out.meta_eth_type == 0);
                assert(!meta_out.meta_eth_is_ipv4);

            end


            // Payload bytes must not overwrite
            // an already completed Ethernet header.
            if (!$past(rst) &&
                $past(f_position) == 14) begin

                assert($stable(meta_out.meta_dst_mac));
                assert($stable(meta_out.meta_src_mac));
                assert($stable(meta_out.meta_eth_type));
                assert($stable(meta_out.meta_eth_is_ipv4));

            end

        end

    end


    // =====================================================
    // Formal coverage
    // =====================================================

    always @(posedge clk) begin

        if (f_past_valid && !rst) begin

            // Single-byte malformed frame
            cover(
                accept_beat &&
                s_axis_tlast &&
                f_position == 0
            );


            // Truncated header
            cover(
                meta_out.meta_valid &&
                meta_out.meta_frame_length == 13 &&
                meta_out.meta_parse_error
            );


            // Complete clean IPv4 header
            cover(
                meta_out.meta_valid &&
                meta_out.meta_eth_is_ipv4 &&
                !meta_out.meta_parse_error
            );


            // Complete clean non-IPv4 header
            cover(
                meta_out.meta_valid &&
                meta_out.meta_frame_length >= 14 &&
                !meta_out.meta_eth_is_ipv4 &&
                !meta_out.meta_parse_error
            );


            // Corrupted frame with a complete header
            cover(
                meta_out.meta_valid &&
                meta_out.meta_frame_length >= 14 &&
                meta_out.meta_parse_error
            );


            // Backpressure on final beat
            cover(
                s_axis_tvalid &&
                !s_axis_tready &&
                s_axis_tlast
            );


            // Consecutive metadata transactions
            if (!$past(rst)) begin

                cover(
                    $past(meta_out.meta_valid) &&
                    meta_out.meta_valid
                );

            end


            // Reset during a partially received frame
            cover(
                $past(rst && f_position != 0) &&
                f_position == 0 &&
                !meta_out.meta_valid
            );

        end

    end

endmodule

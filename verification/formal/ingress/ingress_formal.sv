`timescale 1ns/1ps

module ingress_formal (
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

    wire s_axis_tready;

    wire [7:0] m_axis_tdata;
    wire       m_axis_tkeep;
    wire       m_axis_tvalid;
    wire       m_axis_tlast;
    wire [0:0] m_axis_tuser;

    ingress_meta_t ingress_meta;


    axis_ingress_normalizer dut (
        .clk           (clk),
        .rst           (rst),
        .current_ts    (current_ts),

        .s_axis_tdata  (s_axis_tdata),
        .s_axis_tkeep  (s_axis_tkeep),
        .s_axis_tvalid (s_axis_tvalid),
        .s_axis_tready (s_axis_tready),
        .s_axis_tlast  (s_axis_tlast),
        .s_axis_tuser  (s_axis_tuser),

        .m_axis_tdata  (m_axis_tdata),
        .m_axis_tkeep  (m_axis_tkeep),
        .m_axis_tvalid (m_axis_tvalid),
        .m_axis_tready (m_axis_tready),
        .m_axis_tlast  (m_axis_tlast),
        .m_axis_tuser  (m_axis_tuser),

        .ingress_meta  (ingress_meta)
    );


    wire accept_beat =
        s_axis_tvalid && s_axis_tready;

    wire beat_error =
        s_axis_tuser[0] || !s_axis_tkeep;


    logic f_past_valid = 1'b0;


    // =====================================================
    // Reference state
    // =====================================================

    logic        f_in_frame;
    logic [15:0] f_length;
    logic [31:0] f_timestamp;
    logic        f_error;


    always @(posedge clk) begin

        if (rst) begin

            f_in_frame  <= 1'b0;
            f_length    <= 16'd0;
            f_timestamp <= 32'd0;
            f_error     <= 1'b0;

        end else if (accept_beat) begin

            // Capture timestamp only at SOF
            if (!f_in_frame)
                f_timestamp <= current_ts;

            if (s_axis_tlast) begin

                // EOF terminates the current frame
                f_in_frame <= 1'b0;
                f_length   <= 16'd0;
                f_error    <= 1'b0;

            end else begin

                f_in_frame <= 1'b1;

                // Saturating accepted-beat counter
                if (f_length != 16'hFFFF)
                    f_length <= f_length + 16'd1;

                // Sticky error accumulation
                f_error <= f_error || beat_error;

            end

        end

    end


    // =====================================================
    // Formal assumptions
    // =====================================================

    always @(posedge clk) begin

        f_past_valid <= 1'b1;

        // Establish a legal initial state
        if (!f_past_valid)
            assume(rst);


        // Legal AXIS transmitter behaviour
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
    // Property group 1: Stream transparency
    // =====================================================

    always @(posedge clk) begin

        assert(s_axis_tready == m_axis_tready);

        assert(m_axis_tvalid == s_axis_tvalid);
        assert(m_axis_tdata  == s_axis_tdata);
        assert(m_axis_tkeep  == s_axis_tkeep);
        assert(m_axis_tlast  == s_axis_tlast);
        assert(m_axis_tuser  == s_axis_tuser);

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
                assert($stable(m_axis_tkeep));
                assert($stable(m_axis_tlast));
                assert($stable(m_axis_tuser));

            end

        end

    end


    // =====================================================
    // Property group 3: Internal state invariants
    // =====================================================

    always @(posedge clk) begin

        if (f_past_valid) begin

            assert(ingress_meta.in_frame == f_in_frame);

            // Outside a frame, length and error state
            // must have been cleared.
            if (!f_in_frame) begin

                assert(f_length == 0);
                assert(!f_error);

            end

            // No frame can be active without at least
            // one previously accepted beat.
            if (f_in_frame)
                assert(f_length != 0);

        end

    end


    // =====================================================
    // Property group 4: Metadata correctness
    // =====================================================

    always @(posedge clk) begin

        if (f_past_valid) begin

            // SOF and EOF must correspond to handshakes
            assert(
                ingress_meta.frame_start ==
                (accept_beat && !f_in_frame)
            );

            assert(
                ingress_meta.frame_complete ==
                (accept_beat && s_axis_tlast)
            );


            if (accept_beat) begin

                // Current beat is included in length
                if (f_length == 16'hFFFF)
                    assert(
                        ingress_meta.frame_length ==
                        16'hFFFF
                    );
                else
                    assert(
                        ingress_meta.frame_length ==
                        f_length + 16'd1
                    );


                // First beat captures the current timestamp
                if (!f_in_frame)
                    assert(
                        ingress_meta.ingress_ts ==
                        current_ts
                    );
                else
                    assert(
                        ingress_meta.ingress_ts ==
                        f_timestamp
                    );


                // Include errors on the current beat
                assert(
                    ingress_meta.mac_error ==
                    (f_error || beat_error)
                );

            end else begin

                // No accepted beat: expose stored state
                assert(
                    ingress_meta.frame_length ==
                    f_length
                );

                assert(
                    ingress_meta.ingress_ts ==
                    f_timestamp
                );

                assert(
                    ingress_meta.mac_error ==
                    f_error
                );

            end

        end

    end


    // =====================================================
    // Property group 5: Reset and frame isolation
    // =====================================================

    always @(posedge clk) begin

        if (f_past_valid) begin

            // Synchronous reset must terminate a frame
            if ($past(rst)) begin

                assert(!ingress_meta.in_frame);

                if (!accept_beat) begin

                    assert(ingress_meta.frame_length == 0);
                    assert(ingress_meta.ingress_ts == 0);
                    assert(!ingress_meta.mac_error);

                end

            end


            // An accepted EOF must terminate the frame
            if (!$past(rst) &&
                $past(accept_beat && s_axis_tlast)) begin

                assert(!ingress_meta.in_frame);

                if (accept_beat) begin

                    // Next packet starts independently
                    assert(ingress_meta.frame_start);
                    assert(ingress_meta.frame_length == 1);

                    assert(
                        ingress_meta.ingress_ts ==
                        current_ts
                    );

                    assert(
                        ingress_meta.mac_error ==
                        beat_error
                    );

                end else begin

                    assert(ingress_meta.frame_length == 0);
                    assert(!ingress_meta.mac_error);

                end

            end

        end

    end


    // =====================================================
    // Formal coverage
    // =====================================================

    always @(posedge clk) begin

        if (f_past_valid && !rst) begin

            // Beginning of a multi-byte frame
            cover(
                ingress_meta.frame_start &&
                !s_axis_tlast
            );

            // Single-byte frame
            cover(
                ingress_meta.frame_start &&
                ingress_meta.frame_complete
            );

            // Multi-byte frame completion
            cover(
                ingress_meta.frame_complete &&
                f_in_frame
            );

            // Backpressure during an active frame
            cover(
                f_in_frame &&
                s_axis_tvalid &&
                !s_axis_tready
            );

            // Error carried to EOF
            cover(
                ingress_meta.frame_complete &&
                f_error
            );

            // Corrupted frame followed immediately
            // by a clean frame
            if (!$past(rst)) begin

                cover(
                    $past(ingress_meta.frame_complete &&
                          ingress_meta.mac_error) &&
                    ingress_meta.frame_start &&
                    !ingress_meta.mac_error
                );

            end

            // Reset interrupted an active frame
            cover(
                $past(rst && f_in_frame) &&
                !ingress_meta.in_frame
            );

        end

    end

endmodule
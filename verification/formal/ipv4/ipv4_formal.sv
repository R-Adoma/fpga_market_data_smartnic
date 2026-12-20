`timescale 1ns/1ps
module ipv4_formal (
    input logic clk, rst,
    input logic [31:0] current_ts,
    input logic [7:0] s_axis_tdata,
    input logic s_axis_tkeep, s_axis_tvalid, s_axis_tlast,
    input logic [0:0] s_axis_tuser,
    input logic m_axis_tready
);
    import mvp_types_pkg::*;
    wire ip_ready;
    // Reuse the real upstream stages and their independent Ethernet checker.
    ethernet_formal upstream (
        .clk(clk), .rst(rst), .current_ts(current_ts),
        .s_axis_tdata(s_axis_tdata), .s_axis_tkeep(s_axis_tkeep),
        .s_axis_tvalid(s_axis_tvalid), .s_axis_tlast(s_axis_tlast),
        .s_axis_tuser(s_axis_tuser), .m_axis_tready(ip_ready)
    );
    wire [7:0] out_data;
    wire out_valid, out_last;
    wire [0:0] out_user;
    packet_meta_t actual;
    ipv4_parser dut (
        .clk(clk), .rst(rst),
        .s_axis_tdata(upstream.m_axis_tdata),
        .s_axis_tvalid(upstream.m_axis_tvalid),
        .s_axis_tready(ip_ready),
        .s_axis_tlast(upstream.m_axis_tlast),
        .s_axis_tuser(upstream.m_axis_tuser),
        .m_axis_tdata(out_data), .m_axis_tvalid(out_valid),
        .m_axis_tready(m_axis_tready), .m_axis_tlast(out_last),
        .m_axis_tuser(out_user), .ingress_meta(upstream.ingress_meta),
        .meta_in(upstream.meta_current), .meta_out(actual)
    );

    wire accept = s_axis_tvalid && m_axis_tready;
    logic past_valid = 0;
    logic [5:0] position;
    // Independent byte-vector reference: offsets are Ethernet-frame offsets.
    logic [159:0] header, next_header;
    packet_meta_t expected, next_expected;
    logic is_ip, bad_header;
    always_comb begin
        next_header = position == 0 ? '0 : header;
        if (accept && position >= 14 && position < 34)
            next_header[159 - 8*(position-14) -: 8] = s_axis_tdata;
        next_expected = expected;
        next_expected.meta_valid = 0;
        is_ip = upstream.f_candidate.meta_eth_is_ipv4;
        bad_header = position >= 14 && next_header[159:152] != 8'h45;
        if (accept) begin
            next_expected = upstream.f_candidate;
            next_expected.meta_valid = s_axis_tlast;
            next_expected.meta_src_ip = is_ip ? next_header[63:32] : 0;
            next_expected.meta_dst_ip = is_ip ? next_header[31:0] : 0;
            next_expected.meta_ip_is_udp = is_ip && position >= 23 &&
                                           next_header[87:80] == 8'h11;
            next_expected.meta_parse_error = upstream.f_candidate.meta_parse_error ||
                (is_ip && (bad_header || (s_axis_tlast && position < 33)));
        end
    end
    always @(posedge clk) begin
        past_valid <= 1;
        if (rst) begin
            position <= 0;
            header <= 0;
            expected <= 0;
        end else begin
            expected <= next_expected;
            if (accept) begin
                header <= next_header;
                if (s_axis_tlast) position <= 0;
                else if (position < 34) position <= position + 1;
            end
        end
        assert(ip_ready == m_axis_tready);
        assert(out_data == s_axis_tdata);
        assert(out_valid == s_axis_tvalid);
        assert(out_last == s_axis_tlast);
        assert(out_user == s_axis_tuser);
        if (past_valid) begin
            assert(actual == expected);
            assert(dut.byte_count == position);
            assert(dut.in_frame == (position != 0));
            assert(position <= 34);
            assert(upstream.f_position == (position < 14 ? position : 14));
            if (position != 0) begin
                for (int i = 0; i < 20; i++)
                    if (position <= i + 14)
                        assert(header[159-8*i -: 8] == 0);
                if (upstream.f_meta.meta_eth_is_ipv4) begin
                    assert(dut.ipv4_version == header[159:156]);
                    assert(dut.ipv4_ihl_words == header[155:152]);
                    assert(dut.ipv4_is_udp ==
                        (position > 23 && header[87:80] == 8'h11));
                end else begin
                    assert(dut.ipv4_version == 0);
                    assert(dut.ipv4_ihl_words == 0);
                    assert(!dut.ipv4_header_error);
                    assert(!dut.ipv4_is_udp);
                    assert(dut.ipv4_src_ip == 0);
                    assert(dut.ipv4_dst_ip == 0);
                    assert(expected.meta_src_ip == 0);
                    assert(expected.meta_dst_ip == 0);
                    assert(!expected.meta_ip_is_udp);
                end
            end
            // Strengthening invariants connect the independent header to state.
            if (position > 14) begin
                assert(dut.ipv4_header_error ==
                    (upstream.f_meta.meta_eth_is_ipv4 && header[159:152] != 8'h45));
            end
            if (position != 0) begin
                assert(dut.ipv4_src_ip == expected.meta_src_ip);
                assert(dut.ipv4_dst_ip == expected.meta_dst_ip);
                assert(dut.ipv4_is_udp == expected.meta_ip_is_udp);
                if (upstream.f_meta.meta_eth_is_ipv4) begin
                    assert(expected.meta_src_ip == header[63:32]);
                    assert(expected.meta_dst_ip == header[31:0]);
                end
            end
            if ($past(rst)) assert(actual == 0);
            else if (!$past(accept)) begin
                assert($stable(dut.byte_count));
                assert($stable(dut.ipv4_src_ip));
                assert($stable(dut.ipv4_dst_ip));
                assert($stable(dut.ipv4_header_error));
            end
            if (!rst) begin
                cover(actual.meta_valid && actual.meta_eth_is_ipv4 &&
                      !actual.meta_parse_error && actual.meta_ip_is_udp);
                cover(actual.meta_valid && actual.meta_eth_is_ipv4 &&
                      !actual.meta_parse_error && !actual.meta_ip_is_udp);
                cover(actual.meta_valid && actual.meta_eth_is_ipv4 &&
                      actual.meta_parse_error);
                cover(actual.meta_valid && !actual.meta_eth_is_ipv4);
                cover(position == 34 && accept && !s_axis_tlast);
                cover(position > 14 && s_axis_tvalid && !m_axis_tready);
                cover($past(rst && position != 0) && position == 0);
            end
        end
    end
endmodule

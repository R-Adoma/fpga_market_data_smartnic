class ipv4_predictor;
    static function packet_meta_item predict(axis_packet pkt);
        packet_meta_item expected;
        int unsigned n;

        // Obtain expected Ethernet and ingress metadata
        expected = ethernet_predictor::predict(pkt);

        n = pkt.data.size();

        // Only interpret IPv4 frames
        if(!expected.meta.meta_eth_is_ipv4)
            return expected;

        if(n >= 15) begin 
            if(pkt.data[14] != 8'h45)
                expected.meta.meta_parse_error = 1'b1;
        end

        // Determine whether the IP protocol is UDP
        if(n >= 24) begin 
            expected.meta.meta_ip_is_udp = (pkt.data[23] == 8'h11);
        end

        // Extract source IP address
        for(int i = 0; i < 4 && (i + 26) < n; i++) begin 
            expected.meta.meta_src_ip[31 - i*8 -: 8] = pkt.data[i + 26];
        end

        // Extract destination IP address
        for (int i = 0; i < 4 && (i + 30) < n; i++) begin
            expected.meta.meta_dst_ip[31 - i*8 -: 8] =
                pkt.data[i + 30];
        end

        // Detect incomplete IPv4 header
        if (n < 34)
            expected.meta.meta_parse_error = 1'b1;
        return expected;
    endfunction
endclass

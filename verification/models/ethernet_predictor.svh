class ethernet_predictor;
    static function packet_meta_item predict(axis_packet pkt);

        packet_meta_item expected; 
        int unsigned n; 

        expected = packet_meta_item::type_id::create("expected");

        //Initialise all metadata fields
        expected.meta = '0;

        n = pkt.data.size(); 

        // Completed Frame 
        expected.meta.meta_valid = 1'b1; 

        // Accepted frame length (saturating) 
        expected.meta.meta_frame_length =
            (n > 65535) ? 16'hFFFF : n[15:0];

        // Timestamp of first accepted beat 
        expected.meta.meta_ingress_ts = pkt.ingress_ts; 

        // Extract destination MAC 
        for (int i = 0; i < 6 && i < n; i++)
            expected.meta.meta_dst_mac[47 - i*8 -: 8] = pkt.data[i];

        for (int i = 0; i < 6 && (i + 6) < n; i++) begin
                expected.meta.meta_src_mac[47 - i*8 -: 8]
                    = pkt.data[i+6];
        end

        //Extract EtherType
        if (n >= 13)
            expected.meta.meta_eth_type[15:8] = pkt.data[12];

        if (n >= 14)
            expected.meta.meta_eth_type[7:0] = pkt.data[13];

        // IPv4 classification requires a complete EtherType
        expected.meta.meta_eth_is_ipv4 =
            (n >= 14) &&
            (expected.meta.meta_eth_type == 16'h0800);

        // Incomplete Ethernet header
        expected.meta.meta_parse_error = (n < 14);

        // Accumulate ingress errors across accepted beats
        foreach (pkt.data[i]) begin
            if (pkt.user[i] || !pkt.keep[i])
                expected.meta.meta_parse_error = 1'b1;
        end

        return expected;

    endfunction
endclass

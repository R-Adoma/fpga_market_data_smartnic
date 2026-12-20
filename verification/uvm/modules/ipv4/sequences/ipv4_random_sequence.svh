class ipv4_random_sequence extends uvm_sequence #(axis_packet);

    `uvm_object_utils(ipv4_random_sequence)

    int unsigned num_packets = 100;

    function new(string name = "ipv4_random_sequence");
        super.new(name);
    endfunction


    function axis_packet build_packet(
        int unsigned length,
        bit [15:0] ethertype,
        bit [7:0] version_ihl,
        bit [7:0] protocol
    );

        axis_packet pkt;

        pkt = axis_packet::type_id::create("ipv4_pkt");

        pkt.length = length;

        pkt.data = new[length];
        pkt.keep = new[length];
        pkt.user = new[length];

        // Populate random frame bytes and clean sidebands
        foreach (pkt.data[i]) begin

            pkt.data[i] = $urandom_range(255, 0);
            pkt.keep[i] = 1'b1;
            pkt.user[i] = 1'b0;

        end

        // Ethernet classification
        if (length >= 13)
            pkt.data[12] = ethertype[15:8];

        if (length >= 14)
            pkt.data[13] = ethertype[7:0];

        // Populate IPv4 fields when present
        if (ethertype == 16'h0800) begin

            if (length >= 15)
                pkt.data[14] = version_ihl;

            if (length >= 24)
                pkt.data[23] = protocol;

        end

        pkt.inter_byte_delay = 0;

        return pkt;

    endfunction


    task body();

        axis_packet pkt;

        bit [7:0] protocol;

        for (int i = 0; i < num_packets; i++) begin

            case (i)

                // Classification
                0: pkt = build_packet(64, 16'h0800, 8'h45, 8'h11);
                1: pkt = build_packet(64, 16'h0800, 8'h45, 8'h06);
                2: pkt = build_packet(64, 16'h0806, 8'h45, 8'h11);
                3: pkt = build_packet(64, 16'h8100, 8'h45, 8'h11);
                4: pkt = build_packet(64, 16'h86DD, 8'h45, 8'h11);

                // Unsupported version/IHL
                5: pkt = build_packet(64, 16'h0800, 8'h65, 8'h11);
                6: pkt = build_packet(64, 16'h0800, 8'h46, 8'h11);
                7: pkt = build_packet(64, 16'h0800, 8'h66, 8'h11);

                // Ethernet truncation
                8: pkt = build_packet(1,  16'h0800, 8'h45, 8'h11);
                9: pkt = build_packet(13, 16'h0800, 8'h45, 8'h11);

                // IPv4 header boundaries
                10: pkt = build_packet(14, 16'h0800, 8'h45, 8'h11);
                11: pkt = build_packet(15, 16'h0800, 8'h45, 8'h11);

                12: pkt = build_packet(23, 16'h0800, 8'h45, 8'h11);
                13: pkt = build_packet(24, 16'h0800, 8'h45, 8'h11);

                14: pkt = build_packet(26, 16'h0800, 8'h45, 8'h11);
                15: pkt = build_packet(29, 16'h0800, 8'h45, 8'h11);
                16: pkt = build_packet(30, 16'h0800, 8'h45, 8'h11);

                17: pkt = build_packet(33, 16'h0800, 8'h45, 8'h11);
                18: pkt = build_packet(34, 16'h0800, 8'h45, 8'h11);
                19: pkt = build_packet(35, 16'h0800, 8'h45, 8'h11);

                // MAC error propagation
                20: begin
                    pkt = build_packet(64, 16'h0800, 8'h45, 8'h11);
                    pkt.user[0] = 1'b1;
                end

                21: begin
                    pkt = build_packet(64, 16'h0800, 8'h45, 8'h11);
                    pkt.keep[20] = 1'b0;
                end

                22: begin
                    pkt = build_packet(64, 16'h0800, 8'h45, 8'h11);
                    pkt.user[63] = 1'b1;
                    pkt.keep[63] = 1'b0;
                end

                // Clean frame immediately following corrupted frame
                23: pkt = build_packet(64, 16'h0800, 8'h45, 8'h11);
                // Complete the version/IHL cross without changing its bins.
                24: pkt = build_packet(64, 16'h0800, 8'h44, 8'h11);
                25: pkt = build_packet(64, 16'h0800, 8'h64, 8'h06);
                // Supported version, unsupported short IHL
                24: pkt = build_packet(64, 16'h0800, 8'h44, 8'h11);
                // Unsupported version, unsupported short IHL 
                25: pkt = build_packet(64, 16'h0800, 8'h64, 8'h11);

                // Random traffic
                default: begin

                    if ($urandom_range(1, 0))
                        protocol = 8'h11;
                    else
                        protocol = $urandom_range(255, 0);

                    pkt = build_packet(
                        $urandom_range(256, 34),
                        16'h0800,
                        8'h45,
                        protocol
                    );

                    pkt.inter_byte_delay = $urandom_range(5, 0);

                end

            endcase

            start_item(pkt);
            finish_item(pkt);

            `uvm_info("IPV4_SEQ",
                $sformatf("Sent frame %0d: length=%0d",
                          i, pkt.length),
                UVM_MEDIUM)

        end

    endtask

endclass

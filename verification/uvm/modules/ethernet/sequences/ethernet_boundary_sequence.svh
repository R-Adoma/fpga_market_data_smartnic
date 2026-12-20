class ethernet_boundary_sequence
    extends uvm_sequence #(axis_packet);

    `uvm_object_utils(ethernet_boundary_sequence)

    int unsigned lengths[] = '{
        1, 5, 6,
        7, 11, 12,
        13, 14, 15,
        59, 60, 61,
        63, 64, 65,
        1513, 1514
    };

    // Frame length coverage (bytes, excluding FCS)
    //
    // Length  | Whats tested
    // --------|-------------------------------------------------------------
    // 1       | First beat is also the last beat
    // 5       | Destination MAC incomplete by one byte
    // 6       | Destination MAC just completed
    // 7       | First source MAC byte
    // 11      | Source MAC incomplete by one byte
    // 12      | Both MAC addresses complete
    // 13      | Only upper EtherType byte available
    // 14      | Exactly one complete Ethernet header
    // 15      | First payload byte
    // 59-61   | Around minimum untagged Ethernet length excluding FCS
    // 63-65   | Additional existing coverage boundaries
    // 1513    | Maximum frame minus one byte
    // 1514    | Maximum supported untagged frame excluding FCS

    function new(string name = "ethernet_boundary_sequence");
        super.new(name);
    endfunction


    // Modelling a frame cut short
    task body();
        ethernet_frame frame; 
        axis_packet full_pkt;
        axis_packet pkt; 

        foreach (lengths[i]) begin 
            // Generate a complete max-length ethernet frame
            frame = ethernet_frame::type_id::create("frame");

            if(!frame.randomize() with {
                payload.size() == 1500;
            })
                `uvm_fatal("ETH_BOUNDARY",
                    "Frame randomisation failed")

            full_pkt = frame.serialize();

            // Constrcut a packet with desired boundary length
            pkt = axis_packet::type_id::create("boundary_pkt");

            pkt.length = lengths[i];

            pkt.data = new[pkt.length];
            pkt.keep = new[pkt.length];
            pkt.user = new[pkt.length];

            pkt.inter_byte_delay = 0;

            // Copy only the required portion of the frame
            foreach (pkt.data[j]) begin

                pkt.data[j] = full_pkt.data[j];
                pkt.keep[j] = 1'b1;
                pkt.user[j] = 1'b0;

            end 

            start_item(pkt);
            finish_item(pkt);

            `uvm_info("ETH_BOUNDARY",
                $sformatf("Sent boundary frame: length=%0d",
                    pkt.length),
                UVM_MEDIUM)         

        end

    endtask

endclass

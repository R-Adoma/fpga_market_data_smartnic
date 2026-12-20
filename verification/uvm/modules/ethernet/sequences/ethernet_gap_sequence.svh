class ethernet_gap_sequence
    extends uvm_sequence #(axis_packet);

    `uvm_object_utils(ethernet_gap_sequence)

    int unsigned gaps[] = '{
        0, 1, 2, 3, 5, 6, 10
    };

    function new(string name = "ethernet_gap_sequence");
        super.new(name);
    endfunction


    function int unsigned get_num_packets();

        return gaps.size();

    endfunction


    task body();

        ethernet_frame frame;
        axis_packet pkt;

        foreach (gaps[i]) begin

            frame = ethernet_frame::type_id::create(
                "frame"
            );

            // Keep packets reasonably short
            if (!frame.randomize() with {
                payload.size() == 50;
            })
                `uvm_fatal("ETH_GAP",
                    "Frame randomisation failed")

            pkt = frame.serialize();

            // Configure delay between transmitted beats
            pkt.inter_byte_delay = gaps[i];

            start_item(pkt);
            finish_item(pkt);

            `uvm_info("ETH_GAP",
                $sformatf(
                    "Sent frame: length=%0d configured_gap=%0d",
                    pkt.length,
                    pkt.inter_byte_delay
                ),
                UVM_MEDIUM)

        end

    endtask

endclass

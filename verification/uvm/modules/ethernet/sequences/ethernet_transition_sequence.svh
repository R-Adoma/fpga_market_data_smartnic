class ethernet_transition_sequence
    extends uvm_sequence #(axis_packet);

    `uvm_object_utils(ethernet_transition_sequence)

    int unsigned gaps[] = '{0, 1, 5, 10};


    function new(string name = "ethernet_transition_sequence");
        super.new(name);
    endfunction


    function int unsigned get_num_packets();

        return gaps.size() * 4 * 2;

    endfunction


    function axis_packet create_packet(
        bit inject_error,
        int unsigned packet_gap
    );

        ethernet_frame frame;
        axis_packet pkt;

        frame = ethernet_frame::type_id::create("frame");

        if (!frame.randomize() with {
            payload.size() == 50;
        })
            `uvm_fatal("ETH_TRANS",
                "Frame randomisation failed")

        pkt = frame.serialize();

        pkt.inter_byte_delay = 0;
        pkt.inter_packet_delay = packet_gap;

        // Inject an error on the final beat
        if (inject_error)
            pkt.user[pkt.length - 1] = 1'b1;

        return pkt;

    endfunction


    task body();

        axis_packet first_pkt;
        axis_packet second_pkt;

        foreach (gaps[i]) begin

            for (int prev_err = 0; prev_err < 2; prev_err++) begin

                for (int curr_err = 0; curr_err < 2; curr_err++) begin

                    // Construct the packet pair
                    first_pkt = create_packet(
                        bit'(prev_err), 0
                    );

                    second_pkt = create_packet(
                        bit'(curr_err), gaps[i]
                    );

                    // Transmit first packet
                    start_item(first_pkt);
                    finish_item(first_pkt);

                    // Transmit second packet with specified gap
                    start_item(second_pkt);
                    finish_item(second_pkt);

                    `uvm_info("ETH_TRANS",
                        $sformatf(
                            "Sent transition: previous_error=%0b current_error=%0b requested_gap=%0d",
                            prev_err,
                            curr_err,
                            gaps[i]
                        ),
                        UVM_MEDIUM)

                end

            end

        end

    endtask

endclass

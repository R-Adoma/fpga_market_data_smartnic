class ethernet_single_sequence
    extends uvm_sequence #(axis_packet);

    `uvm_object_utils(ethernet_single_sequence)

    bit inject_error = 0;

    int unsigned error_index = 0;


    function new(string name = "ethernet_single_sequence");

        super.new(name);

    endfunction


    task body();

        ethernet_frame frame;
        axis_packet pkt;

        frame = ethernet_frame::type_id::create("frame");

        // Generate a complete 64-byte frame
        if (!frame.randomize() with {
            payload.size() == 50;
        })
            `uvm_fatal("ETH_SINGLE",
                "Frame randomisation failed")

        pkt = frame.serialize();

        pkt.inter_byte_delay = 0;
        pkt.inter_packet_delay = 0;

        // Optionally corrupt a particular byte
        if (inject_error) begin

            if (error_index >= pkt.length)
                `uvm_fatal("ETH_SINGLE",
                    "Invalid error index")

            pkt.user[error_index] = 1'b1;

        end

        start_item(pkt);
        finish_item(pkt);

    endtask

endclass

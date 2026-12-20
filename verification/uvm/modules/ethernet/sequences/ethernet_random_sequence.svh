class ethernet_random_sequence
    extends uvm_sequence #(axis_packet);

    `uvm_object_utils(ethernet_random_sequence)

    int unsigned num_packets = 100; 

    function new(string name = "ethernet_random_sequence");
        super.new(name); 
    endfunction

    task body();
        ethernet_frame frame;
        axis_packet pkt; 

        for (int i = 0; i < num_packets; i++) begin
            frame = ethernet_frame::type_id::create(
                $sformatf("frame_%0d", i)
            );

            if(!frame.randomize()) begin 
                `uvm_fatal("ETH_SEQ", "Frame randomisation failed")
            end

            pkt = frame.serialize(); 

            // Request and wait for permission from the sequencer
            start_item(pkt);

            // Submit the packet and wait for the driver to complete transmission
            finish_item(pkt);

            `uvm_info("ETH_SEQ",
                $sformatf(
                    "Sent frame %0d: length=%0d ethertype=0x%04h",
                    i, pkt.length, frame.ethertype
                ),
                UVM_MEDIUM)

        end


    endtask 

endclass

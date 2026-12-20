class axis_random_sequence extends uvm_sequence #(axis_packet);
    `uvm_object_utils(axis_random_sequence)
    int unsigned num_packets = 10;

    function new(string name = "axis_random_sequence");
        super.new(name);
    endfunction

    task body();
        axis_packet pkt;

        for (int unsigned i = 0; i < num_packets; i++) begin
            pkt = axis_packet::type_id::create($sformatf("pkt_%0d", i));
            start_item(pkt);
            if (!pkt.randomize() with { length inside {[1:8]}; }) begin
                `uvm_fatal("SEQ", "Randomisation failed")
            end
            finish_item(pkt);
        end
    endtask
endclass

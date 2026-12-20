class ethernet_model extends uvm_subscriber #(axis_packet); 

    `uvm_component_utils(ethernet_model)

    uvm_analysis_port #(packet_meta_item) ap; 

    function new(string name, uvm_component parent); 
        super.new(name, parent);
        ap = new("ap", this); 
    endfunction

    function void write(axis_packet t);

        packet_meta_item expected;

        expected = ethernet_predictor::predict(t);

        `uvm_info("ETH_PRED",
            $sformatf(
                "Predicted: dst=%012h src=%012h type=%04h len=%0d error=%b",
                expected.meta.meta_dst_mac,
                expected.meta.meta_src_mac,
                expected.meta.meta_eth_type,
                expected.meta.meta_frame_length,
                expected.meta.meta_parse_error
            ),
            UVM_MEDIUM)

        ap.write(expected);  

    endfunction

endclass

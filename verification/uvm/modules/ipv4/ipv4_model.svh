class ipv4_model extends uvm_subscriber #(axis_packet);

    `uvm_component_utils(ipv4_model)

    uvm_analysis_port #(packet_meta_item) ap;

    function new(string name, uvm_component parent);
        super.new(name, parent);
        ap = new("ap", this);
    endfunction

    function void write(axis_packet t);
        packet_meta_item expected;
        expected = ipv4_predictor::predict(t);

        `uvm_info("IPV4_PRED",
            $sformatf(
                "Predicted: ipv4=%b src_ip=%08h dst_ip=%08h is_udp=%b frame_len=%0d error=%b",
                expected.meta.meta_eth_is_ipv4,
                expected.meta.meta_src_ip,
                expected.meta.meta_dst_ip,
                expected.meta.meta_ip_is_udp,
                expected.meta.meta_frame_length,
                expected.meta.meta_parse_error
            ),
            UVM_MEDIUM)
            
        ap.write(expected);
    endfunction
endclass

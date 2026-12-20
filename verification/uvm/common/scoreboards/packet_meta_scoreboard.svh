class packet_meta_scoreboard extends uvm_scoreboard;

    `uvm_component_utils(packet_meta_scoreboard)

    uvm_tlm_analysis_fifo #(packet_meta_item) expected_fifo;
    uvm_tlm_analysis_fifo #(packet_meta_item) actual_fifo;

    int unsigned expected_count;
    int unsigned checked_count;

    int unsigned passed;
    int unsigned failed;

    bit comparison_pending;


    function new(string name, uvm_component parent);

        super.new(name, parent);

    endfunction


    function void build_phase(uvm_phase phase);

        super.build_phase(phase);

        expected_fifo = new("expected_fifo", this);
        actual_fifo   = new("actual_fifo", this);

    endfunction


    task run_phase(uvm_phase phase);

        packet_meta_item expected;
        packet_meta_item actual;

        forever begin

            expected_fifo.get(expected);

            comparison_pending = 1'b1;

            actual_fifo.get(actual);

            if (compare_metadata(expected, actual))
                passed++;
            else
                failed++;

            checked_count++;

            comparison_pending = 1'b0;

        end

    endtask


    function bit compare_metadata(
        packet_meta_item expected,
        packet_meta_item actual
    );

        bit is_match = 1'b1;

        if (expected.meta !== actual.meta) begin

            is_match = 1'b0;

            `uvm_error("META_SCB",
                $sformatf(
                    "Metadata mismatch for packet %0d",
                    checked_count + 1
                ))

            report_differences(expected, actual);

        end

        return is_match;

    endfunction


    function void report_differences(
        packet_meta_item expected,
        packet_meta_item actual
    );

        if (expected.meta.meta_dst_mac !==
            actual.meta.meta_dst_mac)

            `uvm_error("DST_MAC",
                $sformatf("Expected %012h, got %012h",
                    expected.meta.meta_dst_mac,
                    actual.meta.meta_dst_mac))

        if (expected.meta.meta_src_mac !==
            actual.meta.meta_src_mac)

            `uvm_error("SRC_MAC",
                $sformatf("Expected %012h, got %012h",
                    expected.meta.meta_src_mac,
                    actual.meta.meta_src_mac))

        if (expected.meta.meta_eth_type !==
            actual.meta.meta_eth_type)

            `uvm_error("ETH_TYPE",
                $sformatf("Expected %04h, got %04h",
                    expected.meta.meta_eth_type,
                    actual.meta.meta_eth_type))

        if (expected.meta.meta_eth_is_ipv4 !==
            actual.meta.meta_eth_is_ipv4)

            `uvm_error("IPV4",
                $sformatf("Expected %b, got %b",
                    expected.meta.meta_eth_is_ipv4,
                    actual.meta.meta_eth_is_ipv4))

        if (expected.meta.meta_src_ip !== actual.meta.meta_src_ip)
            `uvm_error("SRC_IP",
                $sformatf("Expected %08h, got %08h",
                    expected.meta.meta_src_ip, actual.meta.meta_src_ip))

        if (expected.meta.meta_dst_ip !== actual.meta.meta_dst_ip)
            `uvm_error("DST_IP",
                $sformatf("Expected %08h, got %08h",
                    expected.meta.meta_dst_ip, actual.meta.meta_dst_ip))

        if (expected.meta.meta_ip_is_udp !== actual.meta.meta_ip_is_udp)
            `uvm_error("IS_UDP",
                $sformatf("Expected %b, got %b",
                    expected.meta.meta_ip_is_udp, actual.meta.meta_ip_is_udp))

        if (expected.meta.meta_frame_length !==
            actual.meta.meta_frame_length)

            `uvm_error("LENGTH",
                $sformatf("Expected %0d, got %0d",
                    expected.meta.meta_frame_length,
                    actual.meta.meta_frame_length))

        if (expected.meta.meta_ingress_ts !==
            actual.meta.meta_ingress_ts)

            `uvm_error("TIMESTAMP",
                $sformatf("Expected %0d, got %0d",
                    expected.meta.meta_ingress_ts,
                    actual.meta.meta_ingress_ts))

        if (expected.meta.meta_parse_error !==
            actual.meta.meta_parse_error)

            `uvm_error("PARSE_ERROR",
                $sformatf("Expected %b, got %b",
                    expected.meta.meta_parse_error,
                    actual.meta.meta_parse_error))

        // Full struct dump also exposes discrepancies
        // in fields not individually reported above.
        `uvm_info("META_DUMP",
            $sformatf("Expected: %p\nActual: %p",
                expected.meta, actual.meta),
            UVM_LOW)

    endfunction


    function void check_phase(uvm_phase phase);

        super.check_phase(phase);

        if (checked_count != expected_count)

            `uvm_error("META_COUNT",
                $sformatf("Expected %0d comparisons, completed %0d",
                    expected_count, checked_count))

        if (comparison_pending)

            `uvm_error("META_PENDING",
                "Waiting for missing actual metadata")

        if (!expected_fifo.is_empty())

            `uvm_error("META_PENDING",
                "Unconsumed expected metadata")

        if (!actual_fifo.is_empty())

            `uvm_error("META_EXTRA",
                "Unexpected actual metadata")

    endfunction


    function void report_phase(uvm_phase phase);

        super.report_phase(phase);

        `uvm_info("META_SUMMARY",
            $sformatf(
                "Expected=%0d Checked=%0d Passed=%0d Failed=%0d",
                expected_count,
                checked_count,
                passed,
                failed
            ),
            UVM_LOW)

    endfunction

endclass

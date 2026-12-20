class axis_stream_scoreboard extends uvm_scoreboard;

    `uvm_component_utils(axis_stream_scoreboard)

    uvm_tlm_analysis_fifo #(axis_packet) expected_fifo;
    uvm_tlm_analysis_fifo #(axis_packet) actual_fifo;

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

        axis_packet expected;
        axis_packet actual;

        forever begin

            expected_fifo.get(expected);

            comparison_pending = 1'b1;

            actual_fifo.get(actual);

            if (compare_packets(expected, actual))
                passed++;
            else
                failed++;

            checked_count++;

            comparison_pending = 1'b0;

        end

    endtask


    function bit compare_packets(
        axis_packet expected,
        axis_packet actual
    );

        bit is_match = 1'b1;

        if (expected.data.size() != actual.data.size()) begin

            `uvm_error("AXIS_LENGTH",
                $sformatf("Expected %0d beats, got %0d",
                    expected.data.size(),
                    actual.data.size()))

            return 1'b0;

        end

        foreach (expected.data[i]) begin

            if (expected.data[i] !== actual.data[i]) begin

                is_match = 1'b0;

                `uvm_error("AXIS_DATA",
                    $sformatf(
                        "Beat %0d: expected %02h, got %02h",
                        i, expected.data[i], actual.data[i]
                    ))

            end

            if (expected.keep[i] !== actual.keep[i]) begin

                is_match = 1'b0;

                `uvm_error("AXIS_KEEP",
                    $sformatf("TKEEP mismatch at beat %0d", i))

            end

            if (expected.user[i] !== actual.user[i]) begin

                is_match = 1'b0;

                `uvm_error("AXIS_USER",
                    $sformatf("TUSER mismatch at beat %0d", i))

            end

        end

        return is_match;

    endfunction


    function void check_phase(uvm_phase phase);

        super.check_phase(phase);

        if (checked_count != expected_count)

            `uvm_error("AXIS_COUNT",
                $sformatf("Expected %0d packets, checked %0d",
                    expected_count, checked_count))

        if (comparison_pending)

            `uvm_error("AXIS_PENDING",
                "Waiting for missing output packet")

        if (!expected_fifo.is_empty())

            `uvm_error("AXIS_PENDING",
                "Unconsumed expected packets")

        if (!actual_fifo.is_empty())

            `uvm_error("AXIS_EXTRA",
                "Unexpected output packets")

    endfunction


    function void report_phase(uvm_phase phase);

        super.report_phase(phase);

        `uvm_info("AXIS_SUMMARY",
            $sformatf(
                "Expected=%0d Checked=%0d Passed=%0d Failed=%0d",
                expected_count, checked_count, passed, failed
            ),
            UVM_LOW)

    endfunction

endclass

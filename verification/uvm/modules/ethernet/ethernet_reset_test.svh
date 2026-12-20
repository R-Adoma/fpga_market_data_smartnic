class ethernet_reset_test extends uvm_test;

    `uvm_component_utils(ethernet_reset_test)

    ethernet_env env;

    virtual axis_if input_vif;


    function new(string name, uvm_component parent);

        super.new(name, parent);

    endfunction


    function void build_phase(uvm_phase phase);

        super.build_phase(phase);

        // Keep backpressure disabled for this test
        // to isolate reset behaviour.
        uvm_config_db#(int unsigned)::set(
            this,
            "env",
            "ready_probability",
            100
        );

        env = ethernet_env::type_id::create(
            "env", this
        );

        if (!uvm_config_db#(virtual axis_if)::get(
            this, "", "input_vif", input_vif
        ))
            `uvm_fatal("NOVIF",
                "Input interface missing")

    endfunction


    // Assert reset after a specified number
    // of successfully accepted bytes.
    task reset_after_beats(int unsigned num_beats);

        int unsigned accepted_beats;

        accepted_beats = 0;

        while (accepted_beats < num_beats) begin

            @(input_vif.mon_cb);

            if (input_vif.mon_cb.rst_n === 1'b1 &&
                input_vif.mon_cb.tvalid === 1'b1 &&
                input_vif.mon_cb.tready === 1'b1) begin

                accepted_beats++;

                if (input_vif.mon_cb.tlast === 1'b1)
                    `uvm_fatal("ETH_RST",
                        "Packet completed before reset")

            end

        end


        // Assert reset away from the sampling edge
        @(negedge input_vif.clk);

        input_vif.reset_request = 1'b1;

        `uvm_info("ETH_RST",
            $sformatf(
                "Reset asserted after %0d accepted bytes",
                accepted_beats
            ),
            UVM_MEDIUM)


        // Hold reset for five cycles
        repeat (5) @(negedge input_vif.clk);

        input_vif.reset_request = 1'b0;

        `uvm_info("ETH_RST",
            "Reset released",
            UVM_MEDIUM)


        // Allow reset deassertion to be sampled
        repeat (2) @(input_vif.mon_cb);

    endtask


    // Execute one reset scenario, followed by
    // transmission of a clean recovery packet.
    task run_reset_case(
        string case_name,
        int unsigned reset_position,
        bit inject_error
    );

        ethernet_single_sequence aborted_seq;
        ethernet_single_sequence recovery_seq;

        aborted_seq =
            ethernet_single_sequence::type_id::create(
                "aborted_seq"
            );

        recovery_seq =
            ethernet_single_sequence::type_id::create(
                "recovery_seq"
            );

        aborted_seq.inject_error = inject_error;

        // Corrupt byte index 2, before the planned reset
        aborted_seq.error_index = 2;

        recovery_seq.inject_error = 0;


        `uvm_info("ETH_RST",
            $sformatf("Starting reset case: %s", case_name),
            UVM_LOW)


        // Transmit and independently monitor for reset
        fork

            aborted_seq.start(env.input_agent.seqr);

            reset_after_beats(reset_position);

        join


        // The aborted sequence has terminated and
        // reset has now been released.
        recovery_seq.start(env.input_agent.seqr);


        `uvm_info("ETH_RST",
            $sformatf("Completed reset case: %s", case_name),
            UVM_LOW)

    endtask


    task run_phase(uvm_phase phase);

        phase.raise_objection(this);

        wait (input_vif.rst_n === 1'b1);

        repeat (2) @(input_vif.mon_cb);


        // Only the three recovery packets should complete
        env.stream_scb.expected_count = 3;
        env.meta_scb.expected_count = 3;


        // Scenario 1: Reset inside Ethernet header
        run_reset_case(
            "Partial Ethernet header",
            5,
            0
        );


        // Scenario 2: Reset inside payload
        run_reset_case(
            "Partial payload",
            30,
            0
        );


        // Scenario 3: Reset after ingress error
        run_reset_case(
            "Corrupted partial frame",
            20,
            1
        );


        // Wait for scoreboard completion
        fork

            begin

                wait (
                    env.stream_scb.checked_count >= 3 &&
                    env.meta_scb.checked_count >= 3
                );

            end

            begin

                #100us;

                `uvm_fatal("ETH_RST",
                    "Timeout waiting for recovery packets")

            end

        join_any

        disable fork;


        // Allow any unexpected late transactions
        // to reach the scoreboards
        repeat (10) @(input_vif.mon_cb);

        phase.drop_objection(this);

    endtask

endclass

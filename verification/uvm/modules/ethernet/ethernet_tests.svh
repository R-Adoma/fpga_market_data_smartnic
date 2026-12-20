class ethernet_test extends uvm_test;

    `uvm_component_utils(ethernet_test)

    ethernet_env env;

    int unsigned num_packets = 100;

    virtual axis_if input_vif;

    function new(string name, uvm_component parent);
        super.new(name, parent);
    endfunction


    function void build_phase(uvm_phase phase);

        super.build_phase(phase);

        env = ethernet_env::type_id::create("env", this);

        if (!uvm_config_db#(virtual axis_if)::get(
            this, "", "input_vif", input_vif
        ))
            `uvm_fatal("NOVIF", "Input interface missing")

        uvm_config_db#(int unsigned)::set(
            this,
            "env",
            "ready_probability",
            70
        );

    endfunction


    function void end_of_elaboration_phase(uvm_phase phase);

        super.end_of_elaboration_phase(phase);

        uvm_top.print_topology();

    endfunction


    task run_phase(uvm_phase phase);

        ethernet_random_sequence seq;

        // adding boundary seq 
        ethernet_boundary_sequence boundary_seq;

        ethernet_error_sequence error_seq;

        ethernet_gap_sequence gap_seq;

        ethernet_transition_sequence transition_seq;

        phase.raise_objection(this);

        // Wait for reset deassertion
        wait (input_vif.rst_n === 1'b1);

        // Construct and configure stimulus
        seq = ethernet_random_sequence::type_id::create("seq");

        boundary_seq = ethernet_boundary_sequence::type_id::create("boundary_seq");

        error_seq = ethernet_error_sequence::type_id::create(
            "error_seq"
        );

        gap_seq = ethernet_gap_sequence::type_id::create(
            "gap_seq"
        );

        transition_seq = ethernet_transition_sequence::type_id::create(
                "transition_seq"
        );

        seq.num_packets = num_packets;

        // Configure scoreboard expectations
        env.stream_scb.expected_count =
            num_packets +
            boundary_seq.lengths.size() +
            error_seq.get_num_packets() +
            gap_seq.get_num_packets() +
            transition_seq.get_num_packets();

        env.meta_scb.expected_count = env.stream_scb.expected_count;

        // Execute sequence on input agent
        seq.start(env.input_agent.seqr);

        boundary_seq.start(env.input_agent.seqr);

        error_seq.start(env.input_agent.seqr);

        gap_seq.start(env.input_agent.seqr);

        transition_seq.start(env.input_agent.seqr);

        // Wait for outstanding scoreboard comparisons
        fork

            begin
                wait (
                    // env.stream_scb.checked_count >= num_packets &&
                    // env.meta_scb.checked_count >= num_packets
                    env.stream_scb.checked_count >=
                        env.stream_scb.expected_count &&

                    env.meta_scb.checked_count >=
                        env.meta_scb.expected_count
                );
            end

            begin
                #100us;

                `uvm_error("TIMEOUT",
                    "Scoreboard completion timed out")
            end

        join_any

        disable fork;

        // Observe any unexpected additional outputs
        repeat (10) @(posedge input_vif.clk);

        phase.drop_objection(this);

    endtask

endclass

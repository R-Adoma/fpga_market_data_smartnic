class ipv4_test extends uvm_test;
    `uvm_component_utils(ipv4_test)

    ipv4_env env;
    virtual axis_if input_vif;
    int unsigned num_packets = 100;

    function new(string name, uvm_component parent);
        super.new(name, parent);
    endfunction

    function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        if (!uvm_config_db#(virtual axis_if)::get(this, "", "input_vif", input_vif))
            `uvm_fatal("NOVIF", "Input interface missing")

        uvm_config_db#(int unsigned)::set(this, "env", "ready_probability", 70);
        env = ipv4_env::type_id::create("env", this);
    endfunction

    function void end_of_elaboration_phase(uvm_phase phase);
        super.end_of_elaboration_phase(phase);
        uvm_top.print_topology();
    endfunction

    task run_phase(uvm_phase phase);
        ipv4_random_sequence seq;

        phase.raise_objection(this);
        wait (input_vif.rst_n === 1'b1);

        seq = ipv4_random_sequence::type_id::create("seq");
        seq.num_packets = num_packets;
        env.stream_scb.expected_count = num_packets;
        env.meta_scb.expected_count = num_packets;
        seq.start(env.input_agent.seqr);

        fork
            wait (env.stream_scb.checked_count >= num_packets &&
                  env.meta_scb.checked_count >= num_packets);
            begin
                #100us;
                `uvm_error("TIMEOUT", $sformatf(
                    "Expected %0d frames; stream checked %0d, metadata checked %0d",
                    num_packets, env.stream_scb.checked_count, env.meta_scb.checked_count))
            end
        join_any
        disable fork;

        repeat (10) @(posedge input_vif.clk);
        phase.drop_objection(this);
    endtask
endclass

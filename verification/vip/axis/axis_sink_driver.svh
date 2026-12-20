class axis_sink_driver extends uvm_component;

    `uvm_component_utils(axis_sink_driver)

    virtual axis_if vif;

    // Probability of asserting TREADY each cycle
    int unsigned ready_probability = 70;


    function new(string name, uvm_component parent);
        super.new(name, parent);
    endfunction


    function void build_phase(uvm_phase phase);

        super.build_phase(phase);

        if (!uvm_config_db#(virtual axis_if)::get(
            this, "", "vif", vif
        ))
            `uvm_fatal("NOVIF", "Sink interface missing")

    endfunction


    task run_phase(uvm_phase phase);

        forever begin

            @(vif.sink_cb);

            if (vif.sink_cb.rst_n !== 1'b1) begin

                vif.sink_cb.tready <= 1'b0;

            end else begin

                vif.sink_cb.tready <=
                    ($urandom_range(99, 0) < ready_probability);

            end

        end

    endtask

endclass

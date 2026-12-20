class axis_agent extends uvm_agent;
    `uvm_component_utils(axis_agent)

    axis_agent_config cfg;
    axis_monitor mon;
    axis_driver drv;
    axis_sequencer seqr;
    uvm_analysis_port #(axis_packet) ap;

    function new(string name, uvm_component parent);
        super.new(name, parent);
        ap = new("ap", this);
    endfunction

    function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        if (!uvm_config_db#(axis_agent_config)::get(this, "", "cfg", cfg) ||
            cfg == null || cfg.vif == null) begin
            `uvm_fatal("NOCFG", $sformatf("Missing agent configuration or interface for %s",
                       get_full_name()))
        end
        is_active = cfg.mode;
        uvm_config_db#(virtual axis_if)::set(this, "mon", "vif", cfg.vif);
        mon = axis_monitor::type_id::create("mon", this);

        if (get_is_active() == UVM_ACTIVE) begin
            uvm_config_db#(virtual axis_if)::set(this, "drv", "vif", cfg.vif);
            drv = axis_driver::type_id::create("drv", this);
            seqr = axis_sequencer::type_id::create("seqr", this);
        end
    endfunction

    function void connect_phase(uvm_phase phase);
        super.connect_phase(phase);
        mon.ap.connect(ap);
        if (get_is_active() == UVM_ACTIVE)
            drv.seq_item_port.connect(seqr.seq_item_export);
    endfunction
endclass

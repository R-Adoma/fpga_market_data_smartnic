class axis_agent_config extends uvm_object;
    `uvm_object_utils(axis_agent_config)

    virtual axis_if vif;
    uvm_active_passive_enum mode = UVM_PASSIVE;

    function new(string name = "axis_agent_config");
        super.new(name);
    endfunction
endclass

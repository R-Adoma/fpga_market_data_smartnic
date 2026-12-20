class ethernet_env extends uvm_env;

    `uvm_component_utils(ethernet_env)

    // AXIS agents
    axis_agent input_agent;
    axis_agent output_agent;

    // Agent configurations
    axis_agent_config input_cfg;
    axis_agent_config output_cfg;

    // Sink driver for variable backpressure
    axis_sink_driver sink_drv;

    int unsigned ready_probability = 100;

    // Metadata observation
    packet_meta_monitor meta_monitor;

    // Reference model
    ethernet_model predictor;

    // Scoreboards
    axis_stream_scoreboard stream_scb;
    packet_meta_scoreboard meta_scb;

    // Coverage
    ethernet_coverage eth_cov;


    function new(string name, uvm_component parent);
        super.new(name, parent);
    endfunction


    function void build_phase(uvm_phase phase);

        super.build_phase(phase);

        // Create agent configurations
        input_cfg = axis_agent_config::type_id::create(
            "input_cfg"
        );

        output_cfg = axis_agent_config::type_id::create(
            "output_cfg"
        );

        // Input agent generates and observes stimulus
        input_cfg.mode = UVM_ACTIVE;

        // Output agent only observes DUT traffic
        output_cfg.mode = UVM_PASSIVE;

        // Retrieve virtual interfaces
        if (!uvm_config_db#(virtual axis_if)::get(
            this, "", "input_vif", input_cfg.vif
        ))
            `uvm_fatal("NOVIF", "Input AXIS interface missing")

        if (!uvm_config_db#(virtual axis_if)::get(
            this, "", "output_vif", output_cfg.vif
        ))
            `uvm_fatal("NOVIF", "Output AXIS interface missing")

        // Distribute configurations to agents
        uvm_config_db#(axis_agent_config)::set(
            this, "input_agent", "cfg", input_cfg
        );

        uvm_config_db#(axis_agent_config)::set(
            this, "output_agent", "cfg", output_cfg
        );

        // Allow the test to configure backpressure
        void'(uvm_config_db#(int unsigned)::get(
            this, "", "ready_probability", ready_probability
        ));

        // Configure sink virtual interface
        uvm_config_db#(virtual axis_if)::set(
            this, "sink_drv", "vif", output_cfg.vif
        );

        // Create sink driver
        sink_drv = axis_sink_driver::type_id::create(
            "sink_drv", this
        );

        sink_drv.ready_probability = ready_probability;

        // Construct AXIS agents
        input_agent = axis_agent::type_id::create(
            "input_agent", this
        );

        output_agent = axis_agent::type_id::create(
            "output_agent", this
        );

        // Construct metadata monitor
        meta_monitor = packet_meta_monitor::type_id::create(
            "meta_monitor", this
        );

        // Construct reference predictor
        predictor = ethernet_model::type_id::create(
            "predictor", this
        );

        // Construct scoreboards
        stream_scb = axis_stream_scoreboard::type_id::create(
            "stream_scb", this
        );

        meta_scb = packet_meta_scoreboard::type_id::create(
            "meta_scb", this
        );

        eth_cov = ethernet_coverage::type_id::create(
            "eth_cov", this
        );

    endfunction


    function void connect_phase(uvm_phase phase);

        super.connect_phase(phase);

        // Observed input packets -> Ethernet reference model
        input_agent.ap.connect(
            predictor.analysis_export
        );

        // Observed input packets -> expected stream FIFO
        input_agent.ap.connect(
            stream_scb.expected_fifo.analysis_export
        );

        // Observed output packets -> actual stream FIFO
        output_agent.ap.connect(
            stream_scb.actual_fifo.analysis_export
        );

        // Predicted metadata -> expected metadata FIFO
        predictor.ap.connect(
            meta_scb.expected_fifo.analysis_export
        );

        // Observed DUT metadata -> actual metadata FIFO
        meta_monitor.ap.connect(
            meta_scb.actual_fifo.analysis_export
        );

        // Coverage subscriber
        input_agent.ap.connect(eth_cov.analysis_export);

    endfunction

endclass

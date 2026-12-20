`timescale 1ns / 1ps

module ipv4_tb;

    import uvm_pkg::*;
    import mvp_types_pkg::*;

    import axis_pkg::*;
    import packet_meta_vip_pkg::*;
    import ipv4_pkg::*;

    // Clock, reset and timestamp
    logic clk = 1'b0;
    wire rst;

    logic [31:0] current_ts;

    // 125 MHz clock
    always #4ns clk = ~clk;

    // Timestamp counter
    always_ff @(posedge clk) begin
        if (rst)
            current_ts <= '0;
        else
            current_ts <= current_ts + 1'b1;
    end

    // Physical verification interfaces
    axis_if input_if(clk);
    axis_if output_if(clk);

    packet_meta_if meta_if(clk);

    logic startup_rst;

    assign rst = startup_rst || input_if.reset_request;

    // Reset distribution
    assign input_if.rst_n  = ~rst;
    assign output_if.rst_n = ~rst;

    assign meta_if.rst = rst;

    // Timestamp observation
    assign input_if.current_ts  = current_ts;
    assign output_if.current_ts = current_ts;

    // Intermediate AXIS signals
    logic [7:0] norm_tdata;
    logic       norm_tkeep;
    logic       norm_tvalid;
    logic       norm_tready;
    logic       norm_tlast;
    logic [0:0] norm_tuser;

    // Intermediate ingress metadata
    ingress_meta_t ingress_meta;

    // Ingress normalizer
    axis_ingress_normalizer u_normalizer (

        .clk            (clk),
        .rst            (rst),
        .current_ts     (current_ts),

        // Input stream
        .s_axis_tdata   (input_if.tdata),
        .s_axis_tkeep   (input_if.tkeep),
        .s_axis_tvalid  (input_if.tvalid),
        .s_axis_tready  (input_if.tready),
        .s_axis_tlast   (input_if.tlast),
        .s_axis_tuser   (input_if.tuser),

        // Intermediate stream
        .m_axis_tdata   (norm_tdata),
        .m_axis_tkeep   (norm_tkeep),
        .m_axis_tvalid  (norm_tvalid),
        .m_axis_tready  (norm_tready),
        .m_axis_tlast   (norm_tlast),
        .m_axis_tuser   (norm_tuser),

        // Ingress metadata
        .ingress_meta   (ingress_meta)

    );

    logic [7:0] eth_tdata;
    logic eth_tvalid, eth_tready, eth_tlast, eth_tuser;
    packet_meta_t eth_meta;
packet_meta_t eth_meta_current;

    // Ethernet parser
    eth_parser u_eth_parser (

        .clk            (clk),
        .rst            (rst),

        // Ingress metadata
        .ingress_meta   (ingress_meta),

        // Intermediate stream
        .s_axis_tdata   (norm_tdata),
        .s_axis_tvalid  (norm_tvalid),
        .s_axis_tready  (norm_tready),
        .s_axis_tlast   (norm_tlast),
        .s_axis_tuser   (norm_tuser),

        // Output stream
        .m_axis_tdata   (eth_tdata),
        .m_axis_tvalid  (eth_tvalid),
        .m_axis_tready  (eth_tready),
        .m_axis_tlast   (eth_tlast),
        .m_axis_tuser   (eth_tuser),

        // Parsed Ethernet metadata
        .meta_out       (eth_meta),
    .meta_current (eth_meta_current)

    );

    ipv4_parser u_ipv4_parser (
        .clk           (clk),
        .rst           (rst),
        .s_axis_tdata  (eth_tdata),
        .s_axis_tvalid (eth_tvalid),
        .s_axis_tready (eth_tready),
        .s_axis_tlast  (eth_tlast),
        .s_axis_tuser  (eth_tuser),
        .m_axis_tdata  (output_if.tdata),
        .m_axis_tvalid (output_if.tvalid),
        .m_axis_tready (output_if.tready),
        .m_axis_tlast  (output_if.tlast),
        .m_axis_tuser  (output_if.tuser),
        .ingress_meta  (ingress_meta),
        .meta_in       (eth_meta_current),
        .meta_out      (meta_if.meta)
    );

    axis_assertions input_assertions (
        .clk    (clk),
        .rst_n  (input_if.rst_n),

        .tdata  (input_if.tdata),
        .tkeep  (input_if.tkeep),
        .tuser  (input_if.tuser),

        .tvalid (input_if.tvalid),
        .tready (input_if.tready),
        .tlast  (input_if.tlast)
    );

    axis_assertions output_assertions (
        .clk    (clk),
        .rst_n  (output_if.rst_n),

        .tdata  (output_if.tdata),
        .tkeep  (output_if.tkeep),
        .tuser  (output_if.tuser),

        .tvalid (output_if.tvalid),
        .tready (output_if.tready),
        .tlast  (output_if.tlast)
    );

    ethernet_assertions eth_assertions (
        .clk        (clk),
        .rst_n      (input_if.rst_n),

        .tvalid     (norm_tvalid),
        .tready     (norm_tready),
        .tlast      (norm_tlast),

        .meta_valid (eth_meta.meta_valid)
    );

    // Both parsers pass the stream through combinationally and have no TKEEP port.
    assign output_if.tkeep = norm_tkeep;

    // Reset generation
    initial begin

        startup_rst = 1'b1;

        repeat (5) @(negedge clk);

        startup_rst = 1'b0;

    end

    // Configure UVM and start test
    initial begin

        // Input interface for the test
        uvm_config_db#(virtual axis_if)::set(
            null,
            "uvm_test_top",
            "input_vif",
            input_if
        );

        // Input interface for the environment
        uvm_config_db#(virtual axis_if)::set(
            null,
            "uvm_test_top.env",
            "input_vif",
            input_if
        );

        // Output interface for the environment
        uvm_config_db#(virtual axis_if)::set(
            null,
            "uvm_test_top.env",
            "output_vif",
            output_if
        );

        // Metadata interface for the monitor
        uvm_config_db#(virtual packet_meta_if)::set(
            null,
            "uvm_test_top.env.meta_monitor",
            "vif",
            meta_if
        );

        // Global simulation watchdog
        uvm_top.set_timeout(10ms);

        // Execute default test
        run_test("ipv4_test");

    end

endmodule

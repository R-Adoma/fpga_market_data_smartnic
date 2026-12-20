interface axis_if(input logic clk);
    logic rst_n;
    logic [7:0] tdata;
    logic tvalid;
    logic tready;
    logic tlast;
    logic tkeep;
    logic tuser;
    logic [31:0] current_ts;
    // Testbench-only reset request
    bit reset_request = 1'b0;

    clocking drv_cb @(posedge clk);
        default input #1step output #0;
        input rst_n, tready;
        output tdata, tvalid, tlast, tuser, tkeep;
    endclocking

    clocking mon_cb @(posedge clk);
        default input #1step;
        input rst_n, tdata, tvalid, tready, tlast, tuser, tkeep, current_ts;
    endclocking

clocking sink_cb @(posedge clk);

    default input #1step output #0;

    input rst_n;
    input tvalid;
    input tlast;

    output tready;

endclocking

endinterface

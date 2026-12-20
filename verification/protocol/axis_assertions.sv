module axis_assertions #(
    parameter DATA_WIDTH = 8,
    parameter KEEP_WIDTH = DATA_WIDTH / 8,
    parameter USER_WIDTH = 1
)(
    input logic clk,
    input logic rst_n,

    input logic [DATA_WIDTH-1:0] tdata,
    input logic [KEEP_WIDTH-1:0] tkeep,
    input logic [USER_WIDTH-1:0] tuser,

    input logic tvalid,
    input logic tready,
    input logic tlast
);

    // TVALID must remain asserted until acceptance
    property p_valid_persistence;

        @(posedge clk)
        disable iff (!rst_n)

        tvalid && !tready |=> tvalid;

    endproperty

    a_valid_persistence:
        assert property (p_valid_persistence)
        else $error("AXIS: TVALID dropped during stall");


    // TDATA must remain stable during backpressure
    property p_data_stable;

        @(posedge clk)
        disable iff (!rst_n)

        tvalid && !tready |=> $stable(tdata);

    endproperty

    a_data_stable:
        assert property (p_data_stable)
        else $error("AXIS: TDATA changed during stall");


    // TLAST must remain stable during backpressure
    property p_last_stable;

        @(posedge clk)
        disable iff (!rst_n)

        tvalid && !tready |=> $stable(tlast);

    endproperty

    a_last_stable:
        assert property (p_last_stable)
        else $error("AXIS: TLAST changed during stall");


    // TKEEP must remain stable during backpressure
    property p_keep_stable;

        @(posedge clk)
        disable iff (!rst_n)

        tvalid && !tready |=> $stable(tkeep);

    endproperty

    a_keep_stable:
        assert property (p_keep_stable)
        else $error("AXIS: TKEEP changed during stall");


    // TUSER must remain stable during backpressure
    property p_user_stable;

        @(posedge clk)
        disable iff (!rst_n)

        tvalid && !tready |=> $stable(tuser);

    endproperty

    a_user_stable:
        assert property (p_user_stable)
        else $error("AXIS: TUSER changed during stall");


    // Confirm that stall assertions are exercised
    c_stall:
        cover property (
            @(posedge clk)
            disable iff (!rst_n)
            tvalid && !tready
        );


    // Confirm that final-beat stalls are exercised
    c_last_stall:
        cover property (
            @(posedge clk)
            disable iff (!rst_n)
            tvalid && !tready && tlast
        );

endmodule

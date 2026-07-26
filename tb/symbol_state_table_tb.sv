`timescale 1ns/1ps
`default_nettype none

module symbol_state_table_tb
    import mvp_types_pkg::*;
#(
    parameter int SYMBOL_COUNT = 4,
    parameter int SYMBOL_INDEX_W = (SYMBOL_COUNT <= 1) ? 1 : $clog2(SYMBOL_COUNT)
)(
    input  wire                         clk,
    input  wire                         rst,

    input  wire                         update_valid,
    output logic                        update_ready,
    input  wire [SYMBOL_INDEX_W-1:0]    update_index,
    input  wire symbol_update_t         update_in,

    output logic                        state_valid,
    input  wire                         state_ready,
    output logic [SYMBOL_INDEX_W-1:0]   state_index,
    output symbol_state_t               state_out
);

symbol_state_table #(
    .SYMBOL_COUNT(SYMBOL_COUNT),
    .SYMBOL_INDEX_W(SYMBOL_INDEX_W)
) dut (
    .clk         (clk),
    .rst         (rst),
    .update_valid(update_valid),
    .update_ready(update_ready),
    .update_index(update_index),
    .update_in   (update_in),
    .state_valid (state_valid),
    .state_ready (state_ready),
    .state_index (state_index),
    .state_out   (state_out)
);

initial begin
    $dumpfile("symbol_state_table.vcd");
    $dumpvars(0, symbol_state_table_tb);
end

endmodule

`default_nettype wire

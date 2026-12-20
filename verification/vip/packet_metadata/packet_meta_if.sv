`timescale 1ns/1ps

interface packet_meta_if(input logic clk);

    import mvp_types_pkg::*;

    logic rst;

    packet_meta_t meta;

    clocking mon_cb @(posedge clk);

        default input #1step;

        input rst;
        input meta;

    endclocking

    modport monitor (
        clocking mon_cb
    );

endinterface
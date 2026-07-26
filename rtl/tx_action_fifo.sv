`timescale 1ns/1ps
`default_nettype none

module tx_action_fifo
    import mvp_types_pkg::*;
#(
    parameter int DEPTH = 8,
    parameter int PTR_W = (DEPTH <= 1) ? 1 : $clog2(DEPTH)
)(
    input  wire                   clk,
    input  wire                   rst,
    input  wire                   clear,

    input  wire                   s_action_valid,
    output logic                  s_action_ready,
    input  controller_tx_action_t s_action,

    output logic                  m_action_valid,
    input  wire                   m_action_ready,
    output controller_tx_action_t m_action,

    output logic                  full,
    output logic                  empty,
    output logic [PTR_W:0]        level
);

controller_tx_action_t fifo_mem [DEPTH];

logic [PTR_W-1:0] wr_ptr_reg;
logic [PTR_W-1:0] rd_ptr_reg;
logic [PTR_W:0]   count_reg;

wire push = s_action_valid && s_action_ready;
wire pop  = m_action_valid && m_action_ready;

assign full           = (count_reg == (PTR_W+1)'(DEPTH));
assign empty          = (count_reg == '0);
assign level          = count_reg;
assign s_action_ready = !full;
assign m_action_valid = !empty;
assign m_action       = fifo_mem[rd_ptr_reg];

function automatic logic [PTR_W-1:0] ptr_next(
    input logic [PTR_W-1:0] ptr
);
    begin
        if (ptr == PTR_W'(DEPTH-1)) begin
            ptr_next = '0;
        end else begin
            ptr_next = ptr + PTR_W'(1);
        end
    end
endfunction

always_ff @(posedge clk) begin
    if (rst || clear) begin
        wr_ptr_reg <= '0;
        rd_ptr_reg <= '0;
        count_reg  <= '0;

        for (int i = 0; i < DEPTH; i++) begin
            fifo_mem[i] <= '0;
        end
    end else begin
        if (push) begin
            fifo_mem[wr_ptr_reg] <= s_action;
            wr_ptr_reg <= ptr_next(wr_ptr_reg);
        end

        if (pop) begin
            fifo_mem[rd_ptr_reg] <= '0;
            rd_ptr_reg <= ptr_next(rd_ptr_reg);
        end

        unique case ({push, pop})
            2'b10: count_reg <= count_reg + (PTR_W+1)'(1);
            2'b01: count_reg <= count_reg - (PTR_W+1)'(1);
            default: count_reg <= count_reg;
        endcase
    end
end

endmodule

`default_nettype wire

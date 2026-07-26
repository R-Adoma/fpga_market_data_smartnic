`timescale 1ns/1ps
`default_nettype none

module smartnic_async_fifo #(
    parameter int WIDTH = 8,
    parameter int DEPTH = 8,
    parameter int ADDR_W = (DEPTH <= 1) ? 1 : $clog2(DEPTH)
)(
    input  wire              wr_clk,
    input  wire              wr_rst,
    input  wire              wr_valid,
    output logic             wr_ready,
    input  wire [WIDTH-1:0]  wr_data,
    output logic             wr_overflow,

    input  wire              rd_clk,
    input  wire              rd_rst,
    output logic             rd_valid,
    input  wire              rd_ready,
    output logic [WIDTH-1:0] rd_data,

    output logic             full,
    output logic             empty
);

localparam int PTR_W = ADDR_W + 1;

logic [WIDTH-1:0] mem [DEPTH];

logic [PTR_W-1:0] wr_bin_reg;
logic [PTR_W-1:0] wr_gray_reg;
logic [PTR_W-1:0] rd_bin_reg;
logic [PTR_W-1:0] rd_gray_reg;

logic [PTR_W-1:0] rd_gray_wr_sync1_reg;
logic [PTR_W-1:0] rd_gray_wr_sync2_reg;
logic [PTR_W-1:0] wr_gray_rd_sync1_reg;
logic [PTR_W-1:0] wr_gray_rd_sync2_reg;

logic [PTR_W-1:0] wr_bin_next;
logic [PTR_W-1:0] wr_gray_next;
logic [PTR_W-1:0] rd_bin_next;
logic [PTR_W-1:0] rd_gray_next;

logic push;
logic pop;

assign wr_bin_next  = wr_bin_reg + PTR_W'(1);
assign wr_gray_next = (wr_bin_next >> 1) ^ wr_bin_next;
assign rd_bin_next  = rd_bin_reg + PTR_W'(1);
assign rd_gray_next = (rd_bin_next >> 1) ^ rd_bin_next;

assign full = (wr_gray_reg == {~rd_gray_wr_sync2_reg[PTR_W-1:PTR_W-2],
                               rd_gray_wr_sync2_reg[PTR_W-3:0]});
assign empty = (rd_gray_reg == wr_gray_rd_sync2_reg);

assign wr_ready = !full;
assign rd_valid = !empty;
assign push = wr_valid && wr_ready;
assign pop = rd_valid && rd_ready;
assign rd_data = mem[rd_bin_reg[ADDR_W-1:0]];

initial begin
    if (DEPTH < 2 || (DEPTH & (DEPTH-1)) != 0) begin
        $error("smartnic_async_fifo DEPTH must be a power of two and at least 2");
    end
end

always_ff @(posedge wr_clk) begin
    if (wr_rst) begin
        wr_bin_reg           <= '0;
        wr_gray_reg          <= '0;
        rd_gray_wr_sync1_reg <= '0;
        rd_gray_wr_sync2_reg <= '0;
        wr_overflow          <= 1'b0;
    end else begin
        rd_gray_wr_sync1_reg <= rd_gray_reg;
        rd_gray_wr_sync2_reg <= rd_gray_wr_sync1_reg;
        wr_overflow          <= wr_overflow || (wr_valid && full);

        if (push) begin
            mem[wr_bin_reg[ADDR_W-1:0]] <= wr_data;
            wr_bin_reg                  <= wr_bin_next;
            wr_gray_reg                 <= wr_gray_next;
        end
    end
end

always_ff @(posedge rd_clk) begin
    if (rd_rst) begin
        rd_bin_reg           <= '0;
        rd_gray_reg          <= '0;
        wr_gray_rd_sync1_reg <= '0;
        wr_gray_rd_sync2_reg <= '0;
    end else begin
        wr_gray_rd_sync1_reg <= wr_gray_reg;
        wr_gray_rd_sync2_reg <= wr_gray_rd_sync1_reg;

        if (pop) begin
            rd_bin_reg  <= rd_bin_next;
            rd_gray_reg <= rd_gray_next;
        end
    end
end

endmodule

`default_nettype wire

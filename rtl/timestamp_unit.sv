`timescale 1ns/1ps
`default_nettype wire
module timestamp_unit (
    input  logic       clk,
    input  logic       rst,
    input  logic       ts_capture_en,
    output logic [31:0] ts_counter,
    output logic [31:0] ts_captured_value
);

always_ff @(posedge clk) begin
    if (rst) begin
        ts_counter        <= 32'd0;
        ts_captured_value <= 32'd0;
    end else begin
        ts_counter <= ts_counter + 32'd1;
        if (ts_capture_en) begin
            ts_captured_value <= ts_counter;
        end
    end
end

endmodule



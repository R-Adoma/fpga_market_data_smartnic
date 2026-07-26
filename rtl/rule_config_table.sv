`timescale 1ns/1ps
`default_nettype none

module rule_config_table
    import mvp_types_pkg::*;
#(
    parameter int SYMBOL_COUNT = 4,
    parameter int SYMBOL_INDEX_W = (SYMBOL_COUNT <= 1) ? 1 : $clog2(SYMBOL_COUNT)
)(
    input  wire                       clk,
    input  wire                       rst,

    // Decision read side. Response is registered one cycle after rd_valid.
    input  wire                       rd_valid,
    output logic                      rd_ready,
    input  wire [SYMBOL_INDEX_W-1:0]  rd_index,

    output logic                      rd_resp_valid,
    input  wire                       rd_resp_ready,
    output logic [SYMBOL_INDEX_W-1:0] rd_resp_index,
    output rule_config_t              rd_resp_config,

    // Runtime config write side. This can later be driven by an Ethernet
    // config-packet parser. Writes update one field in one rule entry.
    input  wire                       cfg_wr_valid,
    output logic                      cfg_wr_ready,
    input  wire [SYMBOL_INDEX_W-1:0]  cfg_wr_index,
    input  wire rule_config_field_t   cfg_wr_field,
    input  wire [31:0]                cfg_wr_value
);

rule_config_t rule_table [SYMBOL_COUNT];

assign rd_ready     = !rd_resp_valid || rd_resp_ready;
assign cfg_wr_ready = 1'b1;

function automatic rule_config_t default_rule(input int unsigned index);
    rule_config_t cfg;
    begin
        cfg = '0;
        cfg.enabled                   = 1'b1;
        cfg.max_bid_live_shares       = 32'd20_000 + (32'(index) * 32'd5_000);
        cfg.max_ask_live_shares       = 32'd20_000 + (32'(index) * 32'd5_000);
        cfg.max_bid_cancelled_shares  = 32'd10_000 + (32'(index) * 32'd2_500);
        cfg.max_ask_cancelled_shares  = 32'd10_000 + (32'(index) * 32'd2_500);
        cfg.max_bid_executed_shares   = 32'd15_000 + (32'(index) * 32'd2_500);
        cfg.max_ask_executed_shares   = 32'd15_000 + (32'(index) * 32'd2_500);
        cfg.max_abs_imbalance         = 32'd12_000 + (32'(index) * 32'd2_000);
        cfg.stale_timeout_cycles      = 32'd1_000_000;
        return cfg;
    end
endfunction

function automatic rule_config_t apply_rule_field(
    input rule_config_t       base,
    input rule_config_field_t field,
    input logic [31:0]        value
);
    rule_config_t cfg;
    begin
        cfg = base;
        unique case (field)
            RULE_CFG_FIELD_ENABLED:           cfg.enabled                  = value[0];
            RULE_CFG_FIELD_MAX_BID_LIVE:      cfg.max_bid_live_shares      = value;
            RULE_CFG_FIELD_MAX_ASK_LIVE:      cfg.max_ask_live_shares      = value;
            RULE_CFG_FIELD_MAX_BID_CANCELLED: cfg.max_bid_cancelled_shares = value;
            RULE_CFG_FIELD_MAX_ASK_CANCELLED: cfg.max_ask_cancelled_shares = value;
            RULE_CFG_FIELD_MAX_BID_EXECUTED:  cfg.max_bid_executed_shares  = value;
            RULE_CFG_FIELD_MAX_ASK_EXECUTED:  cfg.max_ask_executed_shares  = value;
            RULE_CFG_FIELD_MAX_ABS_IMBALANCE: cfg.max_abs_imbalance        = value;
            RULE_CFG_FIELD_STALE_TIMEOUT:     cfg.stale_timeout_cycles     = value;
            default: begin
            end
        endcase
        return cfg;
    end
endfunction

always_ff @(posedge clk) begin
    if (rst) begin
        rd_resp_valid  <= 1'b0;
        rd_resp_index  <= '0;
        rd_resp_config <= '0;

        for (int i = 0; i < SYMBOL_COUNT; i++) begin
            rule_table[i] <= default_rule(i);
        end
    end else begin
        if (rd_resp_ready) begin
            rd_resp_valid <= 1'b0;
        end

        if (cfg_wr_valid && cfg_wr_ready) begin
            rule_table[cfg_wr_index] <= apply_rule_field(
                rule_table[cfg_wr_index],
                cfg_wr_field,
                cfg_wr_value
            );
        end

        if (rd_valid && rd_ready) begin
            rd_resp_valid  <= 1'b1;
            rd_resp_index  <= rd_index;
            if (cfg_wr_valid && cfg_wr_ready && cfg_wr_index == rd_index) begin
                rd_resp_config <= apply_rule_field(
                    rule_table[cfg_wr_index],
                    cfg_wr_field,
                    cfg_wr_value
                );
            end else begin
                rd_resp_config <= rule_table[rd_index];
            end
        end
    end
end

endmodule

`default_nettype wire

`timescale 1ns/1ps
`default_nettype none

module rule_risk_checker
    import mvp_types_pkg::*;
(
    input  wire          eval_valid,
    input  wire          feed_healthy,
    input  wire [31:0]   current_ts,
    input  symbol_state_t symbol_state,
    input  rule_config_t  rule_config,

    output rule_result_t  rule_result
);

logic [31:0] imbalance_abs;
logic        stale_by_age;

function automatic logic threshold_exceeded(
    input logic [31:0] value,
    input logic [31:0] threshold
);
    begin
        threshold_exceeded = (threshold != 32'd0) && (value > threshold);
    end
endfunction

always_comb begin
    if (symbol_state.bid_live_shares >= symbol_state.ask_live_shares) begin
        imbalance_abs = symbol_state.bid_live_shares - symbol_state.ask_live_shares;
    end else begin
        imbalance_abs = symbol_state.ask_live_shares - symbol_state.bid_live_shares;
    end

    stale_by_age = (rule_config.stale_timeout_cycles != 32'd0)
                && ((current_ts - symbol_state.last_event_ts) > rule_config.stale_timeout_cycles);

    rule_result = '0;

    if (eval_valid) begin
        rule_result.valid  = 1'b1;
        rule_result.action = RULE_ACTION_NO_ACTION;
        rule_result.reason = RULE_REASON_NONE;

        if (!feed_healthy) begin
            rule_result.action = RULE_ACTION_RISK_BLOCK;
            rule_result.reason = RULE_REASON_FEED_UNHEALTHY;
        end else if (!rule_config.enabled) begin
            rule_result.action = RULE_ACTION_NO_ACTION;
            rule_result.reason = RULE_REASON_DISABLED;
        end else if (!symbol_state.valid) begin
            rule_result.action = RULE_ACTION_NO_ACTION;
            rule_result.reason = RULE_REASON_NONE;
        end else if (symbol_state.stale || stale_by_age) begin
            rule_result.action = RULE_ACTION_RISK_BLOCK;
            rule_result.reason = RULE_REASON_STALE;
        end else if (threshold_exceeded(symbol_state.bid_live_shares,
                                        rule_config.max_bid_live_shares)) begin
            rule_result.action = RULE_ACTION_ALERT;
            rule_result.reason = RULE_REASON_BID_SIZE;
        end else if (threshold_exceeded(symbol_state.ask_live_shares,
                                        rule_config.max_ask_live_shares)) begin
            rule_result.action = RULE_ACTION_ALERT;
            rule_result.reason = RULE_REASON_ASK_SIZE;
        end else if (threshold_exceeded(symbol_state.bid_cancelled_shares,
                                        rule_config.max_bid_cancelled_shares)
                  || threshold_exceeded(symbol_state.ask_cancelled_shares,
                                        rule_config.max_ask_cancelled_shares)) begin
            rule_result.action = RULE_ACTION_ALERT;
            rule_result.reason = RULE_REASON_CANCEL_SIZE;
        end else if (threshold_exceeded(symbol_state.bid_executed_shares,
                                        rule_config.max_bid_executed_shares)
                  || threshold_exceeded(symbol_state.ask_executed_shares,
                                        rule_config.max_ask_executed_shares)) begin
            rule_result.action = RULE_ACTION_ALERT;
            rule_result.reason = RULE_REASON_EXEC_SIZE;
        end else if (threshold_exceeded(imbalance_abs,
                                        rule_config.max_abs_imbalance)) begin
            rule_result.action = RULE_ACTION_ALERT;
            rule_result.reason = RULE_REASON_IMBALANCE;
        end
    end
end

endmodule

`default_nettype wire

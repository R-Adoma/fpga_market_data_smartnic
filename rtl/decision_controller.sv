`timescale 1ns/1ps
`default_nettype none

// Decision-side sequencer. It arbitrates normal/recovered events, preserves
// recovery ordering, updates cache/state tables, and emits compact TX actions.
module decision_controller
    import mvp_types_pkg::*;
#(
    parameter int SYMBOL_COUNT = 4,
    parameter int SYMBOL_INDEX_W = (SYMBOL_COUNT <= 1) ? 1 : $clog2(SYMBOL_COUNT)
)(
    input  wire                       clk,
    input  wire                       rst,

    input  wire                       normal_event_valid,
    output logic                      normal_event_ready,
    input  decision_event_t           normal_event,

    input  wire                       recovered_event_valid,
    output logic                      recovered_event_ready,
    input  decision_event_t           recovered_event,

    input  wire                       recovery_freeze_normal_fifo,
    input  wire                       recovery_feed_unhealthy,
    input  wire                       recovery_request_valid,
    input  wire [63:0]                recovery_request_seq,
    output logic                      recovery_request_ready,

    input  wire                       normal_fifo_overflow,
    input  wire [31:0]                current_ts,

    input  wire [63:0]                watch_stock_0,
    input  wire [63:0]                watch_stock_1,
    input  wire [63:0]                watch_stock_2,
    input  wire [63:0]                watch_stock_3,
    input  wire [15:0]                watch_symbol_id_0,
    input  wire [15:0]                watch_symbol_id_1,
    input  wire [15:0]                watch_symbol_id_2,
    input  wire [15:0]                watch_symbol_id_3,

    input  wire                       cfg_wr_valid,
    output logic                      cfg_wr_ready,
    input  wire [SYMBOL_INDEX_W-1:0]  cfg_wr_index,
    input  wire rule_config_field_t   cfg_wr_field,
    input  wire [31:0]                cfg_wr_value,

    output logic                      tx_action_valid,
    input  wire                       tx_action_ready,
    output controller_tx_action_t     tx_action
);

localparam logic [7:0] MSG_ADD_ORDER        = 8'h41; // "A"
localparam logic [7:0] MSG_ADD_ORDER_MPID   = 8'h46; // "F"
localparam logic [7:0] MSG_ORDER_EXECUTED   = 8'h45; // "E"
localparam logic [7:0] MSG_ORDER_EXEC_PRICE = 8'h43; // "C"
localparam logic [7:0] MSG_ORDER_CANCEL     = 8'h58; // "X"
localparam logic [7:0] MSG_ORDER_DELETE     = 8'h44; // "D"
localparam logic [7:0] MSG_ORDER_REPLACE    = 8'h55; // "U"

localparam logic [1:0] CACHE_OP_LOOKUP = 2'd0;
localparam logic [1:0] CACHE_OP_INSERT = 2'd1;
localparam logic [1:0] CACHE_OP_UPDATE = 2'd2;
localparam logic [1:0] CACHE_OP_DELETE = 2'd3;

typedef enum logic [4:0] {
    ST_IDLE,
    ST_DISPATCH,
    ST_CACHE_CMD,
    ST_WAIT_CACHE,
    ST_CACHE_HIT_PREP,
    ST_CACHE_MAINT_CMD,
    ST_WAIT_CACHE_MAINT,
    ST_STATE_UPDATE,
    ST_WAIT_STATE,
    ST_RULE_READ,
    ST_WAIT_RULE,
    ST_RULE_CHECK,
    ST_EVAL_RULE,
    ST_EMIT
} state_t;

state_t state_reg;

decision_event_t       event_reg;
controller_tx_action_t action_reg;
symbol_update_t        update_reg;
symbol_state_t         updated_state_reg;
rule_config_t          rule_config_reg;
rule_result_t          rule_result_reg;
rule_result_t          rule_eval_result;

logic                      rule_eval_valid_reg;
logic                      rule_eval_feed_unhealthy_reg;
logic                      rule_eval_enabled_reg;
logic                      rule_eval_state_valid_reg;
logic                      rule_eval_state_stale_reg;
logic                      rule_eval_bid_live_exceeded_reg;
logic                      rule_eval_ask_live_exceeded_reg;
logic                      rule_eval_cancel_exceeded_reg;
logic                      rule_eval_exec_exceeded_reg;
logic                      rule_eval_stale_by_age_reg;
logic                      rule_eval_imbalance_exceeded_reg;
logic [31:0]               rule_eval_age_delta_reg;
logic [31:0]               rule_eval_imbalance_abs_reg;
logic [31:0]               rule_eval_stale_timeout_reg;
logic [31:0]               rule_eval_max_abs_imbalance_reg;

logic [1:0]                pending_cache_op;
logic [1:0]                maintain_cache_op;
logic [63:0]               maintain_order_id;
logic [31:0]               maintain_remaining_shares;
logic [SYMBOL_INDEX_W-1:0] selected_symbol_index;
logic [15:0]               selected_symbol_id;
logic                      selected_symbol_found;
logic [31:0]               applied_shares_reg;
logic [31:0]               remaining_after_reg;
logic [31:0]               cached_remaining_shares_reg;
logic [31:0]               cache_hit_requested_shares_reg;
logic [7:0]                cached_side_reg;
logic [31:0]               cached_price_reg;
logic [SYMBOL_INDEX_W-1:0] cached_symbol_index_reg;
logic [15:0]               cached_symbol_id_reg;
logic                      event_is_add_reg;
logic                      event_is_cancel_reg;
logic                      event_is_execute_reg;
logic                      event_is_delete_reg;
logic                      event_is_exec_price_reg;
logic [7:0]                event_side_reg;
logic [31:0]               event_price_reg;
logic [31:0]               event_state_shares_reg;
logic [31:0]               event_original_shares_reg;
logic [63:0]               event_order_ref_reg;

logic                      cache_clear_pulse;
logic                      state_clear_pulse;
logic                      cache_cmd_valid;
logic                      cache_cmd_ready;
logic [1:0]                cache_cmd_op;
logic [63:0]               cache_cmd_order_id;
logic [SYMBOL_INDEX_W-1:0] cache_cmd_symbol_index;
logic [7:0]                cache_cmd_side;
logic [31:0]               cache_cmd_price;
logic [31:0]               cache_cmd_remaining_shares;
logic                      cache_resp_valid;
logic                      cache_resp_hit;
logic                      cache_resp_blocked;
logic [SYMBOL_INDEX_W-1:0] cache_resp_symbol_index;
logic [7:0]                cache_resp_side;
logic [31:0]               cache_resp_price;
logic [31:0]               cache_resp_remaining_shares;

logic                      symbol_update_valid;
logic                      symbol_update_ready;
logic [SYMBOL_INDEX_W-1:0] symbol_update_index;
logic                      symbol_state_valid;
logic [SYMBOL_INDEX_W-1:0] symbol_state_index;
symbol_state_t             symbol_state_out;

logic                      rule_rd_valid;
logic                      rule_rd_ready;
logic [SYMBOL_INDEX_W-1:0] rule_rd_index;
logic                      rule_resp_valid;
logic [SYMBOL_INDEX_W-1:0] rule_resp_index;
rule_config_t              rule_resp_config;
logic [31:0]               cache_hit_applied_shares;
logic [31:0]               cache_hit_remaining_shares;

assign tx_action = action_reg;

always_comb begin
    cache_hit_applied_shares = (cache_hit_requested_shares_reg < cached_remaining_shares_reg)
                             ? cache_hit_requested_shares_reg
                             : cached_remaining_shares_reg;
    cache_hit_remaining_shares = cached_remaining_shares_reg - cache_hit_applied_shares;
end

assign normal_event_ready = (state_reg == ST_IDLE)
                         && !normal_fifo_overflow
                         && !recovery_feed_unhealthy
                         && !recovery_request_valid
                         && !recovered_event_valid
                         && !recovery_freeze_normal_fifo;

assign recovered_event_ready = (state_reg == ST_IDLE)
                            && !normal_fifo_overflow
                            && !recovery_feed_unhealthy
                            && !recovery_request_valid;

assign recovery_request_ready = (state_reg == ST_EMIT)
                             && tx_action_valid
                             && tx_action_ready
                             && (action_reg.action == CTRL_ACTION_RECOVERY_REQUEST);

always_comb begin
    selected_symbol_found = 1'b0;
    selected_symbol_index = '0;
    selected_symbol_id    = 16'd0;

    if (event_reg.itch_event.stock == watch_stock_0) begin
        selected_symbol_found = 1'b1;
        selected_symbol_index = SYMBOL_INDEX_W'(0);
        selected_symbol_id    = watch_symbol_id_0;
    end else if (event_reg.itch_event.stock == watch_stock_1) begin
        selected_symbol_found = 1'b1;
        selected_symbol_index = SYMBOL_INDEX_W'(1);
        selected_symbol_id    = watch_symbol_id_1;
    end else if (event_reg.itch_event.stock == watch_stock_2) begin
        selected_symbol_found = 1'b1;
        selected_symbol_index = SYMBOL_INDEX_W'(2);
        selected_symbol_id    = watch_symbol_id_2;
    end else if (event_reg.itch_event.stock == watch_stock_3) begin
        selected_symbol_found = 1'b1;
        selected_symbol_index = SYMBOL_INDEX_W'(3);
        selected_symbol_id    = watch_symbol_id_3;
    end
end

function automatic logic [15:0] symbol_id_for_index(
    input logic [SYMBOL_INDEX_W-1:0] index
);
    begin
        unique case (index)
            SYMBOL_INDEX_W'(0): symbol_id_for_index = watch_symbol_id_0;
            SYMBOL_INDEX_W'(1): symbol_id_for_index = watch_symbol_id_1;
            SYMBOL_INDEX_W'(2): symbol_id_for_index = watch_symbol_id_2;
            default:           symbol_id_for_index = watch_symbol_id_3;
        endcase
    end
endfunction

function automatic logic is_add_type(input logic [7:0] msg_type);
    begin
        is_add_type = (msg_type == MSG_ADD_ORDER)
                   || (msg_type == MSG_ADD_ORDER_MPID)
                   || (msg_type == MSG_ORDER_REPLACE);
    end
endfunction

function automatic logic is_cancel_type(input logic [7:0] msg_type);
    begin
        is_cancel_type = (msg_type == MSG_ORDER_CANCEL)
                      || (msg_type == MSG_ORDER_DELETE);
    end
endfunction

function automatic logic is_execute_type(input logic [7:0] msg_type);
    begin
        is_execute_type = (msg_type == MSG_ORDER_EXECUTED)
                       || (msg_type == MSG_ORDER_EXEC_PRICE);
    end
endfunction

function automatic logic [31:0] event_shares_for_state(
    input itch_event_meta_t itch_evt,
    input logic [31:0]      cached_remaining
);
    begin
        if (itch_evt.msg_type == MSG_ORDER_DELETE) begin
            event_shares_for_state = cached_remaining;
        end else if (is_execute_type(itch_evt.msg_type)) begin
            event_shares_for_state = (itch_evt.executed_shares != 32'd0)
                                   ? itch_evt.executed_shares
                                   : itch_evt.shares;
        end else begin
            event_shares_for_state = itch_evt.shares;
        end
    end
endfunction

function automatic logic [31:0] event_shares_for_state_predecoded(
    input logic        is_delete,
    input logic        is_execute,
    input logic [31:0] executed_shares,
    input logic [31:0] event_shares,
    input logic [31:0] cached_remaining
);
    begin
        if (is_delete) begin
            event_shares_for_state_predecoded = cached_remaining;
        end else if (is_execute) begin
            event_shares_for_state_predecoded = (executed_shares != 32'd0)
                                              ? executed_shares
                                              : event_shares;
        end else begin
            event_shares_for_state_predecoded = event_shares;
        end
    end
endfunction

function automatic logic [31:0] min_u32(
    input logic [31:0] a,
    input logic [31:0] b
);
    begin
        min_u32 = (a < b) ? a : b;
    end
endfunction

function automatic logic threshold_exceeded(
    input logic [31:0] value,
    input logic [31:0] threshold
);
    begin
        threshold_exceeded = (threshold != 32'd0) && (value > threshold);
    end
endfunction

function automatic logic [31:0] abs_diff_u32(
    input logic [31:0] a,
    input logic [31:0] b
);
    begin
        abs_diff_u32 = (a >= b) ? (a - b) : (b - a);
    end
endfunction

always_comb begin
    rule_eval_result = '0;

    if (rule_eval_valid_reg) begin
        rule_eval_result.valid  = 1'b1;
        rule_eval_result.action = RULE_ACTION_NO_ACTION;
        rule_eval_result.reason = RULE_REASON_NONE;

        if (rule_eval_feed_unhealthy_reg) begin
            rule_eval_result.action = RULE_ACTION_RISK_BLOCK;
            rule_eval_result.reason = RULE_REASON_FEED_UNHEALTHY;
        end else if (!rule_eval_enabled_reg) begin
            rule_eval_result.action = RULE_ACTION_NO_ACTION;
            rule_eval_result.reason = RULE_REASON_DISABLED;
        end else if (!rule_eval_state_valid_reg) begin
            rule_eval_result.action = RULE_ACTION_NO_ACTION;
            rule_eval_result.reason = RULE_REASON_NONE;
        end else if (rule_eval_state_stale_reg || rule_eval_stale_by_age_reg) begin
            rule_eval_result.action = RULE_ACTION_RISK_BLOCK;
            rule_eval_result.reason = RULE_REASON_STALE;
        end else if (rule_eval_bid_live_exceeded_reg) begin
            rule_eval_result.action = RULE_ACTION_ALERT;
            rule_eval_result.reason = RULE_REASON_BID_SIZE;
        end else if (rule_eval_ask_live_exceeded_reg) begin
            rule_eval_result.action = RULE_ACTION_ALERT;
            rule_eval_result.reason = RULE_REASON_ASK_SIZE;
        end else if (rule_eval_cancel_exceeded_reg) begin
            rule_eval_result.action = RULE_ACTION_ALERT;
            rule_eval_result.reason = RULE_REASON_CANCEL_SIZE;
        end else if (rule_eval_exec_exceeded_reg) begin
            rule_eval_result.action = RULE_ACTION_ALERT;
            rule_eval_result.reason = RULE_REASON_EXEC_SIZE;
        end else if (rule_eval_imbalance_exceeded_reg) begin
            rule_eval_result.action = RULE_ACTION_ALERT;
            rule_eval_result.reason = RULE_REASON_IMBALANCE;
        end
    end
end

task automatic build_action(
    input controller_action_t action,
    input controller_reason_t reason,
    input rule_reason_t       rule_reason,
    input logic [15:0]        symbol_id,
    input logic [63:0]        msg_seq,
    input logic [63:0]        order_ref,
    input logic [31:0]        price,
    input logic [31:0]        shares,
    input logic [31:0]        timestamp
);
    begin
        action_reg.valid       <= 1'b1;
        action_reg.action      <= action;
        action_reg.reason      <= reason;
        action_reg.rule_reason <= rule_reason;
        action_reg.symbol_id   <= symbol_id;
        action_reg.msg_seq     <= msg_seq;
        action_reg.order_ref   <= order_ref;
        action_reg.price       <= price;
        action_reg.shares      <= shares;
        action_reg.timestamp   <= timestamp;
        tx_action_valid        <= 1'b1;
    end
endtask

task automatic capture_event(
    input decision_event_t incoming_event
);
    begin
        event_reg               <= incoming_event;
        event_is_add_reg        <= is_add_type(incoming_event.itch_event.msg_type);
        event_is_cancel_reg     <= is_cancel_type(incoming_event.itch_event.msg_type);
        event_is_execute_reg    <= is_execute_type(incoming_event.itch_event.msg_type);
        event_is_delete_reg     <= (incoming_event.itch_event.msg_type == MSG_ORDER_DELETE);
        event_is_exec_price_reg <= (incoming_event.itch_event.msg_type == MSG_ORDER_EXEC_PRICE);
        event_side_reg          <= incoming_event.itch_event.side;
        event_price_reg         <= incoming_event.itch_event.price;
        event_original_shares_reg <= incoming_event.itch_event.shares;
        event_order_ref_reg     <= incoming_event.itch_event.order_ref;
        event_state_shares_reg  <= (is_execute_type(incoming_event.itch_event.msg_type)
                                 && incoming_event.itch_event.executed_shares != 32'd0)
                                 ? incoming_event.itch_event.executed_shares
                                 : incoming_event.itch_event.shares;
    end
endtask

task automatic clear_event_decode;
    begin
        event_is_add_reg        <= 1'b0;
        event_is_cancel_reg     <= 1'b0;
        event_is_execute_reg    <= 1'b0;
        event_is_delete_reg     <= 1'b0;
        event_is_exec_price_reg <= 1'b0;
        event_side_reg          <= 8'd0;
        event_price_reg         <= 32'd0;
        event_state_shares_reg  <= 32'd0;
        event_original_shares_reg <= 32'd0;
        event_order_ref_reg     <= 64'd0;
    end
endtask

task automatic build_event_status(
    input controller_action_t action,
    input controller_reason_t reason
);
    begin
        build_action(
            action,
            reason,
            RULE_REASON_NONE,
            16'd0,
            event_reg.itch_event.msg_seq,
            event_reg.itch_event.order_ref,
            event_reg.itch_event.price,
            event_reg.itch_event.shares,
            event_reg.itch_event.timestamp[31:0]
        );
    end
endtask

task automatic start_cache_cmd(
    input logic [1:0]                op,
    input logic [63:0]               order_id,
    input logic [SYMBOL_INDEX_W-1:0] symbol_index,
    input logic [7:0]                side,
    input logic [31:0]               price,
    input logic [31:0]               remaining_shares
);
    begin
        cache_cmd_valid           <= 1'b1;
        cache_cmd_op              <= op;
        cache_cmd_order_id        <= order_id;
        cache_cmd_symbol_index    <= symbol_index;
        cache_cmd_side            <= side;
        cache_cmd_price           <= price;
        cache_cmd_remaining_shares <= remaining_shares;
    end
endtask

task automatic start_symbol_update(
    input logic [SYMBOL_INDEX_W-1:0] index,
    input symbol_update_t            update
);
    begin
        symbol_update_valid <= 1'b1;
        symbol_update_index <= index;
        update_reg          <= update;
    end
endtask

order_id_cache #(
    .SET_COUNT(8),
    .WAY_COUNT(4),
    .SYMBOL_INDEX_W(SYMBOL_INDEX_W)
) u_order_id_cache (
    .clk                 (clk),
    .rst                 (rst),
    .cache_clear         (cache_clear_pulse),
    .cache_freeze        (recovery_feed_unhealthy),
    .cmd_valid           (cache_cmd_valid),
    .cmd_ready           (cache_cmd_ready),
    .cmd_op              (cache_cmd_op),
    .cmd_order_id        (cache_cmd_order_id),
    .cmd_symbol_index    (cache_cmd_symbol_index),
    .cmd_side            (cache_cmd_side),
    .cmd_price           (cache_cmd_price),
    .cmd_remaining_shares(cache_cmd_remaining_shares),
    .resp_valid          (cache_resp_valid),
    .resp_ready          (1'b1),
    .resp_hit            (cache_resp_hit),
    .resp_blocked        (cache_resp_blocked),
    .resp_symbol_index   (cache_resp_symbol_index),
    .resp_side           (cache_resp_side),
    .resp_price          (cache_resp_price),
    .resp_remaining_shares(cache_resp_remaining_shares),
    .resp_set_index      (),
    .resp_way_index      ()
);

symbol_state_table #(
    .SYMBOL_COUNT(SYMBOL_COUNT),
    .SYMBOL_INDEX_W(SYMBOL_INDEX_W)
) u_symbol_state_table (
    .clk          (clk),
    .rst          (rst || state_clear_pulse),
    .update_valid (symbol_update_valid),
    .update_ready (symbol_update_ready),
    .update_index (symbol_update_index),
    .update_in    (update_reg),
    .state_valid  (symbol_state_valid),
    .state_ready  (1'b1),
    .state_index  (symbol_state_index),
    .state_out    (symbol_state_out)
);

rule_config_table #(
    .SYMBOL_COUNT(SYMBOL_COUNT),
    .SYMBOL_INDEX_W(SYMBOL_INDEX_W)
) u_rule_config_table (
    .clk           (clk),
    .rst           (rst),
    .rd_valid      (rule_rd_valid),
    .rd_ready      (rule_rd_ready),
    .rd_index      (rule_rd_index),
    .rd_resp_valid (rule_resp_valid),
    .rd_resp_ready (1'b1),
    .rd_resp_index (rule_resp_index),
    .rd_resp_config(rule_resp_config),
    .cfg_wr_valid  (cfg_wr_valid),
    .cfg_wr_ready  (cfg_wr_ready),
    .cfg_wr_index  (cfg_wr_index),
    .cfg_wr_field  (cfg_wr_field),
    .cfg_wr_value  (cfg_wr_value)
);

always_ff @(posedge clk) begin
    if (rst) begin
        state_reg                  <= ST_IDLE;
        event_reg                  <= '0;
        action_reg                 <= '0;
        update_reg                 <= '0;
        updated_state_reg          <= '0;
        rule_config_reg            <= '0;
        rule_result_reg            <= '0;
        rule_eval_valid_reg        <= 1'b0;
        rule_eval_feed_unhealthy_reg <= 1'b0;
        rule_eval_enabled_reg      <= 1'b0;
        rule_eval_state_valid_reg  <= 1'b0;
        rule_eval_state_stale_reg  <= 1'b0;
        rule_eval_bid_live_exceeded_reg <= 1'b0;
        rule_eval_ask_live_exceeded_reg <= 1'b0;
        rule_eval_cancel_exceeded_reg <= 1'b0;
        rule_eval_exec_exceeded_reg <= 1'b0;
        rule_eval_stale_by_age_reg <= 1'b0;
        rule_eval_imbalance_exceeded_reg <= 1'b0;
        rule_eval_age_delta_reg    <= 32'd0;
        rule_eval_imbalance_abs_reg <= 32'd0;
        rule_eval_stale_timeout_reg <= 32'd0;
        rule_eval_max_abs_imbalance_reg <= 32'd0;
        pending_cache_op           <= CACHE_OP_LOOKUP;
        maintain_cache_op          <= CACHE_OP_LOOKUP;
        maintain_order_id          <= 64'd0;
        maintain_remaining_shares  <= 32'd0;
        applied_shares_reg         <= 32'd0;
        remaining_after_reg        <= 32'd0;
        cached_remaining_shares_reg <= 32'd0;
        cache_hit_requested_shares_reg <= 32'd0;
        cached_side_reg            <= 8'd0;
        cached_price_reg           <= 32'd0;
        cached_symbol_index_reg    <= '0;
        cached_symbol_id_reg       <= 16'd0;
        event_is_add_reg           <= 1'b0;
        event_is_cancel_reg        <= 1'b0;
        event_is_execute_reg       <= 1'b0;
        event_is_delete_reg        <= 1'b0;
        event_is_exec_price_reg    <= 1'b0;
        event_side_reg             <= 8'd0;
        event_price_reg            <= 32'd0;
        event_state_shares_reg     <= 32'd0;
        event_original_shares_reg  <= 32'd0;
        event_order_ref_reg        <= 64'd0;
        cache_clear_pulse          <= 1'b0;
        state_clear_pulse          <= 1'b0;
        cache_cmd_valid            <= 1'b0;
        cache_cmd_op               <= CACHE_OP_LOOKUP;
        cache_cmd_order_id         <= 64'd0;
        cache_cmd_symbol_index     <= '0;
        cache_cmd_side             <= 8'd0;
        cache_cmd_price            <= 32'd0;
        cache_cmd_remaining_shares <= 32'd0;
        symbol_update_valid        <= 1'b0;
        symbol_update_index        <= '0;
        rule_rd_valid              <= 1'b0;
        rule_rd_index              <= '0;
        tx_action_valid            <= 1'b0;
    end else begin
        cache_clear_pulse <= 1'b0;
        state_clear_pulse <= 1'b0;

        unique case (state_reg)
            ST_IDLE: begin
                action_reg <= '0;

                if (normal_fifo_overflow) begin
                    cache_clear_pulse <= 1'b1;
                    state_clear_pulse <= 1'b1;
                    event_reg         <= '0;
                    clear_event_decode();
                    build_action(
                        CTRL_ACTION_RISK_BLOCK,
                        CTRL_REASON_OVERFLOW,
                        RULE_REASON_NONE,
                        16'd0,
                        64'd0,
                        64'd0,
                        32'd0,
                        32'd0,
                        current_ts
                    );
                    state_reg <= ST_EMIT;
                end else if (recovery_feed_unhealthy) begin
                    cache_clear_pulse <= 1'b1;
                    state_clear_pulse <= 1'b1;
                    event_reg         <= '0;
                    clear_event_decode();
                    build_action(
                        CTRL_ACTION_RISK_BLOCK,
                        CTRL_REASON_UNHEALTHY,
                        RULE_REASON_NONE,
                        16'd0,
                        64'd0,
                        64'd0,
                        32'd0,
                        32'd0,
                        current_ts
                    );
                    state_reg <= ST_EMIT;
                end else if (recovery_request_valid) begin
                    event_reg <= '0;
                    clear_event_decode();
                    build_action(
                        CTRL_ACTION_RECOVERY_REQUEST,
                        CTRL_REASON_RECOVERY_REQUEST,
                        RULE_REASON_NONE,
                        16'd0,
                        recovery_request_seq,
                        64'd0,
                        32'd0,
                        32'd0,
                        current_ts
                    );
                    state_reg <= ST_EMIT;
                end else if (recovered_event_valid) begin
                    capture_event(recovered_event);
                    state_reg <= ST_DISPATCH;
                end else if (normal_event_valid && !recovery_freeze_normal_fifo) begin
                    capture_event(normal_event);
                    state_reg <= ST_DISPATCH;
                end
            end

            ST_DISPATCH: begin
                unique case (event_reg.rx_status)
                        RX_STATUS_OK: begin
                            if (!event_reg.itch_event.event_valid) begin
                                state_reg <= ST_IDLE;
                            end else if (event_reg.itch_event.parse_error) begin
                                build_event_status(CTRL_ACTION_RISK_BLOCK, CTRL_REASON_PARSE_ERROR);
                                state_reg <= ST_EMIT;
                            end else if (event_reg.itch_event.unsupported) begin
                                build_event_status(CTRL_ACTION_ALERT, CTRL_REASON_UNSUPPORTED);
                                state_reg <= ST_EMIT;
                            end else if (event_is_add_reg) begin
                                if (!selected_symbol_found) begin
                                    state_reg <= ST_IDLE;
                                end else begin
                                    pending_cache_op <= CACHE_OP_INSERT;
                                    start_cache_cmd(
                                        CACHE_OP_INSERT,
                                        event_order_ref_reg,
                                        selected_symbol_index,
                                        event_reg.itch_event.side,
                                        event_reg.itch_event.price,
                                        event_reg.itch_event.shares
                                    );
                                    state_reg <= ST_CACHE_CMD;
                                end
                            end else if (event_is_cancel_reg || event_is_execute_reg) begin
                                pending_cache_op <= CACHE_OP_LOOKUP;
                                start_cache_cmd(
                                    CACHE_OP_LOOKUP,
                                    event_order_ref_reg,
                                    '0,
                                    8'd0,
                                    32'd0,
                                    32'd0
                                );
                                state_reg <= ST_CACHE_CMD;
                            end else begin
                                build_event_status(CTRL_ACTION_ALERT, CTRL_REASON_UNSUPPORTED);
                                state_reg <= ST_EMIT;
                            end
                        end

                        RX_STATUS_GAP: begin
                            build_event_status(CTRL_ACTION_ALERT, CTRL_REASON_GAP);
                            state_reg <= ST_EMIT;
                        end

                        RX_STATUS_DUPLICATE: begin
                            build_event_status(CTRL_ACTION_ALERT, CTRL_REASON_DUPLICATE);
                            state_reg <= ST_EMIT;
                        end

                        RX_STATUS_PARSE_ERROR: begin
                            build_event_status(CTRL_ACTION_RISK_BLOCK, CTRL_REASON_PARSE_ERROR);
                            state_reg <= ST_EMIT;
                        end

                        RX_STATUS_SESSION_CHANGE: begin
                            cache_clear_pulse <= 1'b1;
                            state_clear_pulse <= 1'b1;
                            build_event_status(CTRL_ACTION_STATE_RESET, CTRL_REASON_SESSION_CHANGE);
                            state_reg <= ST_EMIT;
                        end

                        RX_STATUS_UNHEALTHY: begin
                            cache_clear_pulse <= 1'b1;
                            state_clear_pulse <= 1'b1;
                            build_event_status(CTRL_ACTION_RISK_BLOCK, CTRL_REASON_UNHEALTHY);
                            state_reg <= ST_EMIT;
                        end

                        RX_STATUS_OVERFLOW: begin
                            cache_clear_pulse <= 1'b1;
                            state_clear_pulse <= 1'b1;
                            build_event_status(CTRL_ACTION_RISK_BLOCK, CTRL_REASON_OVERFLOW);
                            state_reg <= ST_EMIT;
                        end

                        default: begin
                            build_event_status(CTRL_ACTION_RISK_BLOCK, CTRL_REASON_PARSE_ERROR);
                            state_reg <= ST_EMIT;
                        end
                endcase
            end

            ST_CACHE_CMD: begin
                if (cache_cmd_valid && cache_cmd_ready) begin
                    cache_cmd_valid <= 1'b0;
                    state_reg       <= ST_WAIT_CACHE;
                end
            end

            ST_WAIT_CACHE: begin
                if (cache_resp_valid) begin
                    if (cache_resp_blocked) begin
                        build_event_status(CTRL_ACTION_RISK_BLOCK, CTRL_REASON_UNHEALTHY);
                        state_reg <= ST_EMIT;
                    end else if (pending_cache_op == CACHE_OP_INSERT) begin
                        symbol_update_valid <= 1'b1;
                        symbol_update_index <= selected_symbol_index;
                        update_reg.symbol_id <= selected_symbol_id;
                        update_reg.msg_type  <= event_reg.itch_event.msg_type;
                        update_reg.side      <= event_side_reg;
                        update_reg.shares    <= event_state_shares_reg;
                        update_reg.price     <= event_price_reg;
                        update_reg.timestamp <= current_ts;
                        update_reg.stale     <= 1'b0;
                        state_reg <= ST_STATE_UPDATE;
                    end else if (!cache_resp_hit) begin
                        build_event_status(CTRL_ACTION_ALERT, CTRL_REASON_CACHE_MISS);
                        state_reg <= ST_EMIT;
                    end else begin
                        cached_remaining_shares_reg <= cache_resp_remaining_shares;
                        cache_hit_requested_shares_reg <= event_is_delete_reg
                                                       ? cache_resp_remaining_shares
                                                       : event_state_shares_reg;
                        cached_side_reg         <= cache_resp_side;
                        cached_price_reg        <= (event_is_exec_price_reg
                                                 && event_price_reg != 32'd0)
                                                 ? event_price_reg
                                                 : cache_resp_price;
                        cached_symbol_index_reg <= cache_resp_symbol_index;
                        cached_symbol_id_reg    <= symbol_id_for_index(cache_resp_symbol_index);
                        maintain_order_id       <= event_order_ref_reg;
                        state_reg <= ST_CACHE_HIT_PREP;
                    end
                end
            end

            ST_CACHE_HIT_PREP: begin
                applied_shares_reg        <= cache_hit_applied_shares;
                remaining_after_reg       <= cache_hit_remaining_shares;
                maintain_remaining_shares <= cache_hit_remaining_shares;
                maintain_cache_op         <= (cache_hit_remaining_shares == 32'd0)
                                           ? CACHE_OP_DELETE
                                           : CACHE_OP_UPDATE;
                state_reg                 <= ST_CACHE_MAINT_CMD;
            end

            ST_CACHE_MAINT_CMD: begin
                start_cache_cmd(
                    maintain_cache_op,
                    maintain_order_id,
                    cached_symbol_index_reg,
                    cached_side_reg,
                    cached_price_reg,
                    maintain_remaining_shares
                );
                state_reg <= ST_WAIT_CACHE_MAINT;
            end

            ST_WAIT_CACHE_MAINT: begin
                if (cache_cmd_valid && cache_cmd_ready) begin
                    cache_cmd_valid <= 1'b0;
                end

                if (cache_resp_valid) begin
                    symbol_update_valid <= 1'b1;
                    symbol_update_index <= cached_symbol_index_reg;
                    update_reg.symbol_id <= cached_symbol_id_reg;
                    update_reg.msg_type  <= event_reg.itch_event.msg_type;
                    update_reg.side      <= cached_side_reg;
                    update_reg.shares    <= applied_shares_reg;
                    update_reg.price     <= cached_price_reg;
                    update_reg.timestamp <= current_ts;
                    update_reg.stale     <= 1'b0;
                    state_reg <= ST_STATE_UPDATE;
                end
            end

            ST_STATE_UPDATE: begin
                if (symbol_update_valid && symbol_update_ready) begin
                    symbol_update_valid <= 1'b0;
                    state_reg           <= ST_WAIT_STATE;
                end
            end

            ST_WAIT_STATE: begin
                if (symbol_state_valid) begin
                    updated_state_reg <= symbol_state_out;
                    rule_rd_valid     <= 1'b1;
                    rule_rd_index     <= symbol_state_index;
                    state_reg         <= ST_RULE_READ;
                end
            end

            ST_RULE_READ: begin
                if (rule_rd_valid && rule_rd_ready) begin
                    rule_rd_valid <= 1'b0;
                    state_reg     <= ST_WAIT_RULE;
                end
            end

            ST_WAIT_RULE: begin
                if (rule_resp_valid) begin
                    rule_config_reg                      <= rule_resp_config;
                    rule_eval_valid_reg                  <= 1'b1;
                    rule_eval_feed_unhealthy_reg         <= recovery_feed_unhealthy;
                    rule_eval_enabled_reg                <= rule_resp_config.enabled;
                    rule_eval_state_valid_reg            <= updated_state_reg.valid;
                    rule_eval_state_stale_reg            <= updated_state_reg.stale;
                    rule_eval_bid_live_exceeded_reg      <= threshold_exceeded(
                        updated_state_reg.bid_live_shares,
                        rule_resp_config.max_bid_live_shares
                    );
                    rule_eval_ask_live_exceeded_reg      <= threshold_exceeded(
                        updated_state_reg.ask_live_shares,
                        rule_resp_config.max_ask_live_shares
                    );
                    rule_eval_cancel_exceeded_reg        <= threshold_exceeded(
                        updated_state_reg.bid_cancelled_shares,
                        rule_resp_config.max_bid_cancelled_shares
                    ) || threshold_exceeded(
                        updated_state_reg.ask_cancelled_shares,
                        rule_resp_config.max_ask_cancelled_shares
                    );
                    rule_eval_exec_exceeded_reg          <= threshold_exceeded(
                        updated_state_reg.bid_executed_shares,
                        rule_resp_config.max_bid_executed_shares
                    ) || threshold_exceeded(
                        updated_state_reg.ask_executed_shares,
                        rule_resp_config.max_ask_executed_shares
                    );
                    rule_eval_age_delta_reg              <= current_ts - updated_state_reg.last_event_ts;
                    rule_eval_imbalance_abs_reg          <= abs_diff_u32(
                        updated_state_reg.bid_live_shares,
                        updated_state_reg.ask_live_shares
                    );
                    rule_eval_stale_timeout_reg          <= rule_resp_config.stale_timeout_cycles;
                    rule_eval_max_abs_imbalance_reg      <= rule_resp_config.max_abs_imbalance;
                    rule_eval_stale_by_age_reg           <= 1'b0;
                    rule_eval_imbalance_exceeded_reg     <= 1'b0;
                    state_reg                            <= ST_RULE_CHECK;
                end
            end

            ST_RULE_CHECK: begin
                rule_eval_stale_by_age_reg       <= threshold_exceeded(
                    rule_eval_age_delta_reg,
                    rule_eval_stale_timeout_reg
                );
                rule_eval_imbalance_exceeded_reg <= threshold_exceeded(
                    rule_eval_imbalance_abs_reg,
                    rule_eval_max_abs_imbalance_reg
                );
                state_reg                        <= ST_EVAL_RULE;
            end

            ST_EVAL_RULE: begin
                    rule_result_reg     <= rule_eval_result;
                    rule_eval_valid_reg <= 1'b0;

                    if (rule_eval_result.valid
                     && rule_eval_result.action != RULE_ACTION_NO_ACTION) begin
                        build_action(
                            (rule_eval_result.action == RULE_ACTION_RISK_BLOCK)
                                ? CTRL_ACTION_RISK_BLOCK
                                : CTRL_ACTION_ALERT,
                            (rule_eval_result.action == RULE_ACTION_RISK_BLOCK)
                                ? CTRL_REASON_RULE_RISK_BLOCK
                                : CTRL_REASON_RULE_ALERT,
                            rule_eval_result.reason,
                            updated_state_reg.symbol_id,
                            event_reg.itch_event.msg_seq,
                            event_reg.itch_event.order_ref,
                            updated_state_reg.last_price,
                            event_reg.itch_event.shares,
                            event_reg.itch_event.timestamp[31:0]
                        );
                        state_reg <= ST_EMIT;
                    end else begin
                        state_reg <= ST_IDLE;
                    end
            end

            ST_EMIT: begin
                if (tx_action_valid && tx_action_ready) begin
                    tx_action_valid <= 1'b0;
                    action_reg      <= '0;
                    state_reg       <= ST_IDLE;
                end
            end

            default: begin
                state_reg <= ST_IDLE;
            end
        endcase
    end
end

endmodule

`default_nettype wire

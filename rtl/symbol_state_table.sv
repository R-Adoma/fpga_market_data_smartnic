`timescale 1ns/1ps
`default_nettype none

module symbol_state_table
    import mvp_types_pkg::*;
#(
    parameter int SYMBOL_COUNT = 4,
    parameter int SYMBOL_INDEX_W = (SYMBOL_COUNT <= 1) ? 1 : $clog2(SYMBOL_COUNT)
)(
    input  wire                         clk,
    input  wire                         rst,

    // Controller -> symbol table: one event-derived update for one watched row.
    input  wire                         update_valid,
    output logic                        update_ready,
    input  wire [SYMBOL_INDEX_W-1:0]    update_index,
    input  wire symbol_update_t         update_in,

    // Symbol table -> rule/controller: updated accumulated state for that row.
    output logic                        state_valid,
    input  wire                         state_ready,
    output logic [SYMBOL_INDEX_W-1:0]   state_index,
    output symbol_state_t               state_out
);

localparam logic [7:0] MSG_SYSTEM_EVENT       = 8'h53; // "S"
localparam logic [7:0] MSG_ADD_ORDER          = 8'h41; // "A"
localparam logic [7:0] MSG_ADD_ORDER_MPID     = 8'h46; // "F"
localparam logic [7:0] MSG_ORDER_EXECUTED     = 8'h45; // "E"
localparam logic [7:0] MSG_ORDER_EXEC_PRICE   = 8'h43; // "C"
localparam logic [7:0] MSG_ORDER_CANCEL       = 8'h58; // "X"
localparam logic [7:0] MSG_ORDER_DELETE       = 8'h44; // "D"
localparam logic [7:0] MSG_ORDER_REPLACE      = 8'h55; // "U"

symbol_state_t state_table [SYMBOL_COUNT];
symbol_state_t base_state_reg;
symbol_state_t next_state;
symbol_update_t update_reg;
logic [SYMBOL_INDEX_W-1:0] update_index_reg;
logic pending_valid_reg;

assign update_ready = !pending_valid_reg && (!state_valid || state_ready);

always_comb begin
    next_state = base_state_reg;
    unique case(update_reg.msg_type)
        MSG_ADD_ORDER,
        MSG_ADD_ORDER_MPID,
        MSG_ORDER_REPLACE: begin
            if (update_reg.side == 8'h42) begin
                next_state.bid_live_shares  = next_state.bid_live_shares + update_reg.shares;
                next_state.bid_added_shares = next_state.bid_added_shares + update_reg.shares;
            end else if (update_reg.side == 8'h53) begin
                next_state.ask_live_shares  = next_state.ask_live_shares + update_reg.shares;
                next_state.ask_added_shares = next_state.ask_added_shares + update_reg.shares;
            end
            next_state.event_count = next_state.event_count + 1;
        end

        MSG_ORDER_CANCEL,
        MSG_ORDER_DELETE: begin
            if (update_reg.side == 8'h42) begin
                if (next_state.bid_live_shares > update_reg.shares) begin
                    next_state.bid_live_shares = next_state.bid_live_shares - update_reg.shares;
                end else begin
                    next_state.bid_live_shares = 32'd0;
                end
                next_state.bid_cancelled_shares = next_state.bid_cancelled_shares + update_reg.shares;
            end else if (update_reg.side == 8'h53) begin
                if (next_state.ask_live_shares > update_reg.shares) begin
                    next_state.ask_live_shares = next_state.ask_live_shares - update_reg.shares;
                end else begin
                    next_state.ask_live_shares = 32'd0;
                end
                next_state.ask_cancelled_shares = next_state.ask_cancelled_shares + update_reg.shares;
            end
            next_state.event_count = next_state.event_count + 1;
        end

        MSG_ORDER_EXECUTED,
        MSG_ORDER_EXEC_PRICE: begin
            if (update_reg.side == 8'h42) begin
                if (next_state.bid_live_shares > update_reg.shares) begin
                    next_state.bid_live_shares = next_state.bid_live_shares - update_reg.shares;
                end else begin
                    next_state.bid_live_shares = 32'd0;
                end
                next_state.bid_executed_shares = next_state.bid_executed_shares + update_reg.shares;
            end else if (update_reg.side == 8'h53) begin
                if (next_state.ask_live_shares > update_reg.shares) begin
                    next_state.ask_live_shares = next_state.ask_live_shares - update_reg.shares;
                end else begin
                    next_state.ask_live_shares = 32'd0;
                end
                next_state.ask_executed_shares = next_state.ask_executed_shares + update_reg.shares;
            end
            next_state.event_count = next_state.event_count + 1;
        end

        default: begin
        end
    endcase

    next_state.valid         = 1'b1;
    next_state.symbol_id     = update_reg.symbol_id;
    next_state.last_event_ts = update_reg.timestamp;
    next_state.last_price    = update_reg.price;
    next_state.stale         = update_reg.stale;
end

always_ff @(posedge clk) begin
    if (rst) begin
        state_valid       <= 1'b0;
        state_index       <= '0;
        state_out         <= '0;
        base_state_reg    <= '0;
        update_reg        <= '0;
        update_index_reg  <= '0;
        pending_valid_reg <= 1'b0;

        for (int i = 0; i < SYMBOL_COUNT; i++) begin
            state_table[i] <= '0;
        end
    end else begin
        if (state_ready) begin
            state_valid <= 1'b0;
        end

        if (pending_valid_reg && (!state_valid || state_ready)) begin
            state_table[update_index_reg] <= next_state;
            state_index                   <= update_index_reg;
            state_out                     <= next_state;
            state_valid                   <= 1'b1;
            pending_valid_reg             <= 1'b0;
        end else if (update_valid && update_ready) begin
            update_index_reg  <= update_index;
            update_reg        <= update_in;
            base_state_reg    <= state_table[update_index];
            pending_valid_reg <= 1'b1;
        end
    end
end

endmodule

`default_nettype wire
`timescale 1ns/1ps
`default_nettype none

// Small set-associative cache for active ITCH orders. Cancel, delete, and
// execute events use it to recover symbol, side, price, and remaining shares.
module order_id_cache #(
    parameter int SET_COUNT = 32,
    parameter int WAY_COUNT = 4,
    parameter int SYMBOL_INDEX_W = 2,
    parameter int ORDER_ID_W = 64,
    parameter int PRICE_W = 32,
    parameter int SHARES_W = 32,
    parameter int INDEX_W = (SET_COUNT <= 1) ? 1 : $clog2(SET_COUNT),
    parameter int WAY_INDEX_W = (WAY_COUNT <= 1) ? 1 : $clog2(WAY_COUNT),
    parameter int TAG_W = ORDER_ID_W - INDEX_W
)(
    input  wire                         clk,
    input  wire                         rst,

    // Feed-health control from the decision FSM.
    input  wire                         cache_clear,
    input  wire                         cache_freeze,

    // One cache command at a time.
    input  wire                         cmd_valid,
    output logic                        cmd_ready,
    input  wire [1:0]                   cmd_op,
    input  wire [ORDER_ID_W-1:0]        cmd_order_id,
    input  wire [SYMBOL_INDEX_W-1:0]    cmd_symbol_index,
    input  wire [7:0]                   cmd_side,
    input  wire [PRICE_W-1:0]           cmd_price,
    input  wire [SHARES_W-1:0]          cmd_remaining_shares,

    // Registered response for the accepted command.
    output logic                        resp_valid,
    input  wire                         resp_ready,
    output logic                        resp_hit,
    output logic                        resp_blocked,
    output logic [SYMBOL_INDEX_W-1:0]   resp_symbol_index,
    output logic [7:0]                  resp_side,
    output logic [PRICE_W-1:0]          resp_price,
    output logic [SHARES_W-1:0]         resp_remaining_shares,
    output logic [INDEX_W-1:0]          resp_set_index,
    output logic [WAY_INDEX_W-1:0]      resp_way_index
);

localparam logic [1:0] CACHE_OP_LOOKUP = 2'd0;
localparam logic [1:0] CACHE_OP_INSERT = 2'd1;
localparam logic [1:0] CACHE_OP_UPDATE = 2'd2;
localparam logic [1:0] CACHE_OP_DELETE = 2'd3;

logic                         valid_table     [SET_COUNT][WAY_COUNT];
logic [TAG_W-1:0]             tag_table       [SET_COUNT][WAY_COUNT];
logic [SYMBOL_INDEX_W-1:0]    symbol_table    [SET_COUNT][WAY_COUNT];
logic [7:0]                   side_table      [SET_COUNT][WAY_COUNT];
logic [PRICE_W-1:0]           price_table     [SET_COUNT][WAY_COUNT];
logic [SHARES_W-1:0]          shares_table    [SET_COUNT][WAY_COUNT];
logic [WAY_INDEX_W-1:0]       replace_ptr     [SET_COUNT];

typedef enum logic [2:0] {
    ST_IDLE,
    ST_READ_SET,
    ST_COMPARE,
    ST_APPLY,
    ST_WAIT_RESP
} state_t;

state_t state_reg;

logic [1:0]                   op_reg;
logic [INDEX_W-1:0]           index_reg;
logic [TAG_W-1:0]             tag_reg;
logic [SYMBOL_INDEX_W-1:0]    symbol_index_reg;
logic [7:0]                   side_reg;
logic [PRICE_W-1:0]           price_reg;
logic [SHARES_W-1:0]          remaining_shares_reg;
logic                         freeze_reg;

logic                         way_valid_reg   [WAY_COUNT];
logic [TAG_W-1:0]             way_tag_reg     [WAY_COUNT];
logic [SYMBOL_INDEX_W-1:0]    way_symbol_reg  [WAY_COUNT];
logic [7:0]                   way_side_reg    [WAY_COUNT];
logic [PRICE_W-1:0]           way_price_reg   [WAY_COUNT];
logic [SHARES_W-1:0]          way_shares_reg  [WAY_COUNT];
logic [WAY_INDEX_W-1:0]       replace_way_reg;
logic                         compare_hit_reg;
logic [WAY_INDEX_W-1:0]       compare_lookup_way_reg;
logic [WAY_INDEX_W-1:0]       compare_write_way_reg;
logic                         compare_empty_found_reg;

logic                         lookup_hit;
logic [WAY_INDEX_W-1:0]       lookup_way;
logic                         empty_found;
logic [WAY_INDEX_W-1:0]       empty_way;
logic [WAY_INDEX_W-1:0]       write_way;

assign cmd_ready = (state_reg == ST_IDLE);

always_comb begin
    lookup_hit  = 1'b0;
    lookup_way  = '0;
    empty_found = 1'b0;
    empty_way   = '0;

    for (int w = 0; w < WAY_COUNT; w++) begin
        if (way_valid_reg[w] && way_tag_reg[w] == tag_reg) begin
            lookup_hit = 1'b1;
            lookup_way = w[WAY_INDEX_W-1:0];
        end

        if (!way_valid_reg[w] && !empty_found) begin
            empty_found = 1'b1;
            empty_way   = w[WAY_INDEX_W-1:0];
        end
    end

    if (lookup_hit) begin
        write_way = lookup_way;
    end else if (empty_found) begin
        write_way = empty_way;
    end else begin
        write_way = replace_way_reg;
    end
end

always_ff @(posedge clk) begin
    if (rst || cache_clear) begin
        state_reg             <= ST_IDLE;
        op_reg                <= CACHE_OP_LOOKUP;
        index_reg             <= '0;
        tag_reg               <= '0;
        symbol_index_reg      <= '0;
        side_reg              <= 8'd0;
        price_reg             <= '0;
        remaining_shares_reg  <= '0;
        freeze_reg            <= 1'b0;
        replace_way_reg       <= '0;
        compare_hit_reg       <= 1'b0;
        compare_lookup_way_reg <= '0;
        compare_write_way_reg <= '0;
        compare_empty_found_reg <= 1'b0;
        resp_valid            <= 1'b0;
        resp_hit              <= 1'b0;
        resp_blocked          <= 1'b0;
        resp_symbol_index     <= '0;
        resp_side             <= 8'd0;
        resp_price            <= '0;
        resp_remaining_shares <= '0;
        resp_set_index        <= '0;
        resp_way_index        <= '0;

        for (int w = 0; w < WAY_COUNT; w++) begin
            way_valid_reg[w]  <= 1'b0;
            way_tag_reg[w]    <= '0;
            way_symbol_reg[w] <= '0;
            way_side_reg[w]   <= 8'd0;
            way_price_reg[w]  <= '0;
            way_shares_reg[w] <= '0;
        end

        for (int s = 0; s < SET_COUNT; s++) begin
            replace_ptr[s] <= '0;
            for (int w = 0; w < WAY_COUNT; w++) begin
                valid_table[s][w]  <= 1'b0;
                tag_table[s][w]    <= '0;
                symbol_table[s][w] <= '0;
                side_table[s][w]   <= 8'd0;
                price_table[s][w]  <= '0;
                shares_table[s][w] <= '0;
            end
        end
    end else begin
        unique case (state_reg)
            ST_IDLE: begin
                if (resp_valid && resp_ready) begin
                    resp_valid <= 1'b0;
                end

                if (cmd_valid && cmd_ready) begin
                    op_reg                <= cmd_op;
                    index_reg             <= cmd_order_id[INDEX_W-1:0];
                    tag_reg               <= cmd_order_id[ORDER_ID_W-1:INDEX_W];
                    symbol_index_reg      <= cmd_symbol_index;
                    side_reg              <= cmd_side;
                    price_reg             <= cmd_price;
                    remaining_shares_reg  <= cmd_remaining_shares;
                    freeze_reg            <= cache_freeze;
                    state_reg             <= ST_READ_SET;
                end
            end

            ST_READ_SET: begin
                replace_way_reg <= replace_ptr[index_reg];

                for (int w = 0; w < WAY_COUNT; w++) begin
                    way_valid_reg[w]  <= valid_table[index_reg][w];
                    way_tag_reg[w]    <= tag_table[index_reg][w];
                    way_symbol_reg[w] <= symbol_table[index_reg][w];
                    way_side_reg[w]   <= side_table[index_reg][w];
                    way_price_reg[w]  <= price_table[index_reg][w];
                    way_shares_reg[w] <= shares_table[index_reg][w];
                end

                state_reg <= ST_COMPARE;
            end

            ST_COMPARE: begin
                compare_hit_reg         <= lookup_hit;
                compare_lookup_way_reg  <= lookup_way;
                compare_write_way_reg   <= write_way;
                compare_empty_found_reg <= empty_found;
                state_reg               <= ST_APPLY;
            end

            ST_APPLY: begin
                resp_valid     <= 1'b1;
                resp_hit       <= compare_hit_reg;
                resp_blocked   <= freeze_reg;
                resp_set_index <= index_reg;
                resp_way_index <= compare_hit_reg ? compare_lookup_way_reg : compare_write_way_reg;

                if (freeze_reg) begin
                    resp_hit              <= 1'b0;
                    resp_symbol_index     <= '0;
                    resp_side             <= 8'd0;
                    resp_price            <= '0;
                    resp_remaining_shares <= '0;
                    resp_way_index        <= '0;
                end else if (compare_hit_reg) begin
                    resp_symbol_index     <= way_symbol_reg[compare_lookup_way_reg];
                    resp_side             <= way_side_reg[compare_lookup_way_reg];
                    resp_price            <= way_price_reg[compare_lookup_way_reg];
                    resp_remaining_shares <= way_shares_reg[compare_lookup_way_reg];
                end else begin
                    resp_symbol_index     <= symbol_index_reg;
                    resp_side             <= side_reg;
                    resp_price            <= price_reg;
                    resp_remaining_shares <= remaining_shares_reg;
                end

                if (!freeze_reg) begin
                    unique case (op_reg)
                        CACHE_OP_LOOKUP: begin
                        end

                        CACHE_OP_INSERT: begin
                            valid_table[index_reg][compare_write_way_reg]  <= 1'b1;
                            tag_table[index_reg][compare_write_way_reg]    <= tag_reg;
                            symbol_table[index_reg][compare_write_way_reg] <= symbol_index_reg;
                            side_table[index_reg][compare_write_way_reg]   <= side_reg;
                            price_table[index_reg][compare_write_way_reg]  <= price_reg;
                            shares_table[index_reg][compare_write_way_reg] <= remaining_shares_reg;

                            if (!compare_hit_reg && !compare_empty_found_reg) begin
                                replace_ptr[index_reg] <= replace_ptr[index_reg] + 1'b1;
                            end
                        end

                        CACHE_OP_UPDATE: begin
                            if (compare_hit_reg) begin
                                shares_table[index_reg][compare_lookup_way_reg] <= remaining_shares_reg;
                            end
                        end

                        CACHE_OP_DELETE: begin
                            if (compare_hit_reg) begin
                                valid_table[index_reg][compare_lookup_way_reg] <= 1'b0;
                            end
                        end

                        default: begin
                        end
                    endcase
                end

                state_reg <= ST_WAIT_RESP;
            end

            ST_WAIT_RESP: begin
                if (resp_ready) begin
                    resp_valid <= 1'b0;
                    state_reg  <= ST_IDLE;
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

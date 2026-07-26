`timescale 1ns/1ps
`default_nettype none

// Fixed-format config payload decoder. A valid packet writes one rule-config
// field; malformed packets produce an error pulse and no write.
module config_packet_decoder
    import mvp_types_pkg::*;
#(
    parameter int SYMBOL_COUNT = 4,
    parameter int SYMBOL_INDEX_W = (SYMBOL_COUNT <= 1) ? 1 : $clog2(SYMBOL_COUNT)
)(
    input  wire                       clk,
    input  wire                       rst,

    input  wire [7:0]                 s_axis_tdata,
    input  wire                       s_axis_tvalid,
    output logic                      s_axis_tready,
    input  wire                       s_axis_tlast,
    input  wire [0:0]                 s_axis_tuser,

    output logic                      cfg_wr_valid,
    input  wire                       cfg_wr_ready,
    output logic [SYMBOL_INDEX_W-1:0] cfg_wr_index,
    output rule_config_field_t        cfg_wr_field,
    output logic [31:0]               cfg_wr_value,

    output logic                      cfg_error_valid,
    output config_error_t             cfg_error_code,
    output logic [31:0]               cfg_packet_count,
    output logic [31:0]               cfg_error_count
);

localparam logic [7:0] CONFIG_MAGIC_0 = 8'h53; // "S"
localparam logic [7:0] CONFIG_MAGIC_1 = 8'h43; // "C"
localparam logic [7:0] CONFIG_VERSION = 8'h01;

logic        accept_beat;
logic [15:0] byte_count;

logic [7:0]  magic0_reg;
logic [7:0]  magic1_reg;
logic [7:0]  version_reg;
logic [7:0]  opcode_reg;
logic [7:0]  index_reg;
logic [7:0]  field_reg;
logic [31:0] value_reg;
logic        user_error_seen_reg;

logic [7:0]  magic0_next;
logic [7:0]  magic1_next;
logic [7:0]  version_next;
logic [7:0]  opcode_next;
logic [7:0]  index_next;
logic [7:0]  field_next;
logic [31:0] value_next;
logic        user_error_seen_next;

assign accept_beat   = s_axis_tvalid && s_axis_tready;
assign s_axis_tready = !cfg_wr_valid || cfg_wr_ready;

function automatic logic valid_rule_field(input logic [7:0] field_id);
    begin
        unique case (field_id)
            RULE_CFG_FIELD_ENABLED,
            RULE_CFG_FIELD_MAX_BID_LIVE,
            RULE_CFG_FIELD_MAX_ASK_LIVE,
            RULE_CFG_FIELD_MAX_BID_CANCELLED,
            RULE_CFG_FIELD_MAX_ASK_CANCELLED,
            RULE_CFG_FIELD_MAX_BID_EXECUTED,
            RULE_CFG_FIELD_MAX_ASK_EXECUTED,
            RULE_CFG_FIELD_MAX_ABS_IMBALANCE,
            RULE_CFG_FIELD_STALE_TIMEOUT: valid_rule_field = 1'b1;
            default:                       valid_rule_field = 1'b0;
        endcase
    end
endfunction

function automatic config_error_t decode_error_code(
    input logic        user_error_seen,
    input logic [15:0] last_byte_index,
    input logic [7:0]  magic0,
    input logic [7:0]  magic1,
    input logic [7:0]  version,
    input logic [7:0]  opcode,
    input logic [7:0]  index,
    input logic [7:0]  field_id
);
    begin
        if (user_error_seen) begin
            decode_error_code = CONFIG_ERROR_AXIS_TUSER;
        end else if (last_byte_index < 16'd9) begin
            decode_error_code = CONFIG_ERROR_SHORT;
        end else if (magic0 != CONFIG_MAGIC_0 || magic1 != CONFIG_MAGIC_1) begin
            decode_error_code = CONFIG_ERROR_MAGIC;
        end else if (version != CONFIG_VERSION) begin
            decode_error_code = CONFIG_ERROR_VERSION;
        end else if (opcode != CONFIG_OPCODE_RULE_FIELD_WRITE) begin
            decode_error_code = CONFIG_ERROR_OPCODE;
        end else if (index >= SYMBOL_COUNT) begin
            decode_error_code = CONFIG_ERROR_INDEX;
        end else if (!valid_rule_field(field_id)) begin
            decode_error_code = CONFIG_ERROR_FIELD;
        end else begin
            decode_error_code = CONFIG_ERROR_NONE;
        end
    end
endfunction

always_comb begin
    magic0_next          = magic0_reg;
    magic1_next          = magic1_reg;
    version_next         = version_reg;
    opcode_next          = opcode_reg;
    index_next           = index_reg;
    field_next           = field_reg;
    value_next           = value_reg;
    user_error_seen_next = user_error_seen_reg;

    if (accept_beat) begin
        if (s_axis_tuser[0]) begin
            user_error_seen_next = 1'b1;
        end

        unique case (byte_count)
            16'd0: magic0_next        = s_axis_tdata;
            16'd1: magic1_next        = s_axis_tdata;
            16'd2: version_next       = s_axis_tdata;
            16'd3: opcode_next        = s_axis_tdata;
            16'd4: index_next         = s_axis_tdata;
            16'd5: field_next         = s_axis_tdata;
            16'd6: value_next[31:24]  = s_axis_tdata;
            16'd7: value_next[23:16]  = s_axis_tdata;
            16'd8: value_next[15:8]   = s_axis_tdata;
            16'd9: value_next[7:0]    = s_axis_tdata;
            default: begin
            end
        endcase
    end
end

always_ff @(posedge clk) begin
    if (rst) begin
        cfg_wr_valid        <= 1'b0;
        cfg_wr_index        <= '0;
        cfg_wr_field        <= RULE_CFG_FIELD_ENABLED;
        cfg_wr_value        <= 32'd0;
        cfg_error_valid     <= 1'b0;
        cfg_error_code      <= CONFIG_ERROR_NONE;
        cfg_packet_count    <= 32'd0;
        cfg_error_count     <= 32'd0;
        byte_count          <= 16'd0;
        magic0_reg          <= 8'd0;
        magic1_reg          <= 8'd0;
        version_reg         <= 8'd0;
        opcode_reg          <= 8'd0;
        index_reg           <= 8'd0;
        field_reg           <= 8'd0;
        value_reg           <= 32'd0;
        user_error_seen_reg <= 1'b0;
    end else begin
        cfg_error_valid <= 1'b0;

        if (cfg_wr_valid && cfg_wr_ready) begin
            cfg_wr_valid <= 1'b0;
        end

        if (accept_beat) begin
            magic0_reg          <= magic0_next;
            magic1_reg          <= magic1_next;
            version_reg         <= version_next;
            opcode_reg          <= opcode_next;
            index_reg           <= index_next;
            field_reg           <= field_next;
            value_reg           <= value_next;
            user_error_seen_reg <= user_error_seen_next;

            if (s_axis_tlast) begin
                config_error_t err;

                err = decode_error_code(
                    user_error_seen_next,
                    byte_count,
                    magic0_next,
                    magic1_next,
                    version_next,
                    opcode_next,
                    index_next,
                    field_next
                );

                cfg_packet_count <= cfg_packet_count + 1'b1;

                if (err == CONFIG_ERROR_NONE) begin
                    cfg_wr_valid <= 1'b1;
                    cfg_wr_index <= index_next[SYMBOL_INDEX_W-1:0];
                    cfg_wr_field <= rule_config_field_t'(field_next);
                    cfg_wr_value <= value_next;
                end else begin
                    cfg_error_valid <= 1'b1;
                    cfg_error_code  <= err;
                    cfg_error_count <= cfg_error_count + 1'b1;
                end

                byte_count          <= 16'd0;
                magic0_reg          <= 8'd0;
                magic1_reg          <= 8'd0;
                version_reg         <= 8'd0;
                opcode_reg          <= 8'd0;
                index_reg           <= 8'd0;
                field_reg           <= 8'd0;
                value_reg           <= 32'd0;
                user_error_seen_reg <= 1'b0;
            end else begin
                byte_count <= byte_count + 1'b1;
            end
        end
    end
end

endmodule

`default_nettype wire

`timescale 1ns/1ps
`default_nettype none

// Nasdaq TotalView-ITCH subset decoder.
//
// Input contract:
// - s_axis_* carries exactly one ITCH message per frame.
// - s_axis_tlast marks the final byte of the current ITCH message.
// - msg_meta_in is the MoldUDP64 metadata for this message.
//
// v1 extracts the useful fields from:
//   S     System Event
//   A/F   Add Order / Add Order with MPID
//   E/C   Order Executed / Order Executed with Price
//   X     Order Cancel
//   D     Order Delete
//   U     Order Replace
module itch_parser
    import mvp_types_pkg::*;
(
    input  wire             clk,
    input  wire             rst,

    input  wire [7:0]       s_axis_tdata,
    input  wire             s_axis_tvalid,
    output logic            s_axis_tready,
    input  wire             s_axis_tlast,
    input  wire [0:0]       s_axis_tuser,

    input  mold_msg_meta_t  msg_meta_in,
    output itch_event_meta_t event_meta_out
);

localparam logic [7:0] MSG_SYSTEM_EVENT       = 8'h53; // "S"
localparam logic [7:0] MSG_ADD_ORDER          = 8'h41; // "A"
localparam logic [7:0] MSG_ADD_ORDER_MPID     = 8'h46; // "F"
localparam logic [7:0] MSG_ORDER_EXECUTED     = 8'h45; // "E"
localparam logic [7:0] MSG_ORDER_EXEC_PRICE   = 8'h43; // "C"
localparam logic [7:0] MSG_ORDER_CANCEL       = 8'h58; // "X"
localparam logic [7:0] MSG_ORDER_DELETE       = 8'h44; // "D"
localparam logic [7:0] MSG_ORDER_REPLACE      = 8'h55; // "U"

logic [15:0] byte_count;
logic        in_message;
logic        accept_beat;

itch_event_meta_t event_work_reg;
itch_event_meta_t event_next;

logic [15:0] expected_length;
logic        supported_type;
logic        length_ok;

assign s_axis_tready = 1'b1;
assign accept_beat   = s_axis_tvalid && s_axis_tready;

always_comb begin
    event_next = in_message ? event_work_reg : '0;

    if (!in_message) begin
        event_next.msg_seq    = msg_meta_in.meta_msg_seq;
        event_next.msg_index  = msg_meta_in.meta_msg_index;
        event_next.msg_length = msg_meta_in.meta_msg_length;
    end

    if (accept_beat) begin
        case (byte_count)
            16'd0:  event_next.msg_type              = s_axis_tdata;
            16'd1:  event_next.stock_locate[15:8]    = s_axis_tdata;
            16'd2:  event_next.stock_locate[7:0]     = s_axis_tdata;
            16'd3:  event_next.tracking_number[15:8] = s_axis_tdata;
            16'd4:  event_next.tracking_number[7:0]  = s_axis_tdata;
            16'd5:  event_next.timestamp[47:40]      = s_axis_tdata;
            16'd6:  event_next.timestamp[39:32]      = s_axis_tdata;
            16'd7:  event_next.timestamp[31:24]      = s_axis_tdata;
            16'd8:  event_next.timestamp[23:16]      = s_axis_tdata;
            16'd9:  event_next.timestamp[15:8]       = s_axis_tdata;
            16'd10: event_next.timestamp[7:0]        = s_axis_tdata;

            16'd11: begin
                if (event_next.msg_type == MSG_SYSTEM_EVENT) begin
                    event_next.event_code = s_axis_tdata;
                end else begin
                    event_next.order_ref[63:56] = s_axis_tdata;
                end
            end
            16'd12: event_next.order_ref[55:48] = s_axis_tdata;
            16'd13: event_next.order_ref[47:40] = s_axis_tdata;
            16'd14: event_next.order_ref[39:32] = s_axis_tdata;
            16'd15: event_next.order_ref[31:24] = s_axis_tdata;
            16'd16: event_next.order_ref[23:16] = s_axis_tdata;
            16'd17: event_next.order_ref[15:8]  = s_axis_tdata;
            16'd18: event_next.order_ref[7:0]   = s_axis_tdata;

            16'd19: begin
                if ((event_next.msg_type == MSG_ADD_ORDER) || (event_next.msg_type == MSG_ADD_ORDER_MPID)) begin
                    event_next.side = s_axis_tdata;
                end else if ((event_next.msg_type == MSG_ORDER_EXECUTED)
                          || (event_next.msg_type == MSG_ORDER_EXEC_PRICE)
                          || (event_next.msg_type == MSG_ORDER_CANCEL)) begin
                    event_next.executed_shares[31:24] = s_axis_tdata;
                    event_next.shares[31:24]          = s_axis_tdata;
                end else if (event_next.msg_type == MSG_ORDER_REPLACE) begin
                    event_next.new_order_ref[63:56] = s_axis_tdata;
                end
            end
            16'd20: begin
                if ((event_next.msg_type == MSG_ADD_ORDER) || (event_next.msg_type == MSG_ADD_ORDER_MPID)) begin
                    event_next.shares[31:24] = s_axis_tdata;
                end else if ((event_next.msg_type == MSG_ORDER_EXECUTED)
                          || (event_next.msg_type == MSG_ORDER_EXEC_PRICE)
                          || (event_next.msg_type == MSG_ORDER_CANCEL)) begin
                    event_next.executed_shares[23:16] = s_axis_tdata;
                    event_next.shares[23:16]          = s_axis_tdata;
                end else if (event_next.msg_type == MSG_ORDER_REPLACE) begin
                    event_next.new_order_ref[55:48] = s_axis_tdata;
                end
            end
            16'd21: begin
                if ((event_next.msg_type == MSG_ADD_ORDER) || (event_next.msg_type == MSG_ADD_ORDER_MPID)) begin
                    event_next.shares[23:16] = s_axis_tdata;
                end else if ((event_next.msg_type == MSG_ORDER_EXECUTED)
                          || (event_next.msg_type == MSG_ORDER_EXEC_PRICE)
                          || (event_next.msg_type == MSG_ORDER_CANCEL)) begin
                    event_next.executed_shares[15:8] = s_axis_tdata;
                    event_next.shares[15:8]          = s_axis_tdata;
                end else if (event_next.msg_type == MSG_ORDER_REPLACE) begin
                    event_next.new_order_ref[47:40] = s_axis_tdata;
                end
            end
            16'd22: begin
                if ((event_next.msg_type == MSG_ADD_ORDER) || (event_next.msg_type == MSG_ADD_ORDER_MPID)) begin
                    event_next.shares[15:8] = s_axis_tdata;
                end else if ((event_next.msg_type == MSG_ORDER_EXECUTED)
                          || (event_next.msg_type == MSG_ORDER_EXEC_PRICE)
                          || (event_next.msg_type == MSG_ORDER_CANCEL)) begin
                    event_next.executed_shares[7:0] = s_axis_tdata;
                    event_next.shares[7:0]          = s_axis_tdata;
                end else if (event_next.msg_type == MSG_ORDER_REPLACE) begin
                    event_next.new_order_ref[39:32] = s_axis_tdata;
                end
            end
            16'd23: begin
                if ((event_next.msg_type == MSG_ADD_ORDER) || (event_next.msg_type == MSG_ADD_ORDER_MPID)) begin
                    event_next.shares[7:0] = s_axis_tdata;
                end else if (event_next.msg_type == MSG_ORDER_REPLACE) begin
                    event_next.new_order_ref[31:24] = s_axis_tdata;
                end
            end
            16'd24: begin
                if ((event_next.msg_type == MSG_ADD_ORDER) || (event_next.msg_type == MSG_ADD_ORDER_MPID)) begin
                    event_next.stock[63:56] = s_axis_tdata;
                end else if (event_next.msg_type == MSG_ORDER_REPLACE) begin
                    event_next.new_order_ref[23:16] = s_axis_tdata;
                end
            end
            16'd25: begin
                if ((event_next.msg_type == MSG_ADD_ORDER) || (event_next.msg_type == MSG_ADD_ORDER_MPID)) begin
                    event_next.stock[55:48] = s_axis_tdata;
                end else if (event_next.msg_type == MSG_ORDER_REPLACE) begin
                    event_next.new_order_ref[15:8] = s_axis_tdata;
                end
            end
            16'd26: begin
                if ((event_next.msg_type == MSG_ADD_ORDER) || (event_next.msg_type == MSG_ADD_ORDER_MPID)) begin
                    event_next.stock[47:40] = s_axis_tdata;
                end else if (event_next.msg_type == MSG_ORDER_REPLACE) begin
                    event_next.new_order_ref[7:0] = s_axis_tdata;
                end
            end
            16'd27: begin
                if ((event_next.msg_type == MSG_ADD_ORDER) || (event_next.msg_type == MSG_ADD_ORDER_MPID)) begin
                    event_next.stock[39:32] = s_axis_tdata;
                end else if (event_next.msg_type == MSG_ORDER_REPLACE) begin
                    event_next.shares[31:24] = s_axis_tdata;
                end
            end
            16'd28: begin
                if ((event_next.msg_type == MSG_ADD_ORDER) || (event_next.msg_type == MSG_ADD_ORDER_MPID)) begin
                    event_next.stock[31:24] = s_axis_tdata;
                end else if (event_next.msg_type == MSG_ORDER_REPLACE) begin
                    event_next.shares[23:16] = s_axis_tdata;
                end
            end
            16'd29: begin
                if ((event_next.msg_type == MSG_ADD_ORDER) || (event_next.msg_type == MSG_ADD_ORDER_MPID)) begin
                    event_next.stock[23:16] = s_axis_tdata;
                end else if (event_next.msg_type == MSG_ORDER_REPLACE) begin
                    event_next.shares[15:8] = s_axis_tdata;
                end
            end
            16'd30: begin
                if ((event_next.msg_type == MSG_ADD_ORDER) || (event_next.msg_type == MSG_ADD_ORDER_MPID)) begin
                    event_next.stock[15:8] = s_axis_tdata;
                end else if (event_next.msg_type == MSG_ORDER_REPLACE) begin
                    event_next.shares[7:0] = s_axis_tdata;
                end
            end
            16'd31: begin
                if ((event_next.msg_type == MSG_ADD_ORDER) || (event_next.msg_type == MSG_ADD_ORDER_MPID)) begin
                    event_next.stock[7:0] = s_axis_tdata;
                end else if (event_next.msg_type == MSG_ORDER_REPLACE) begin
                    event_next.price[31:24] = s_axis_tdata;
                end
            end
            16'd32: begin
                if ((event_next.msg_type == MSG_ADD_ORDER)
                 || (event_next.msg_type == MSG_ADD_ORDER_MPID)
                 || (event_next.msg_type == MSG_ORDER_EXEC_PRICE)) begin
                    event_next.price[31:24] = s_axis_tdata;
                end else if (event_next.msg_type == MSG_ORDER_REPLACE) begin
                    event_next.price[23:16] = s_axis_tdata;
                end
            end
            16'd33: begin
                if ((event_next.msg_type == MSG_ADD_ORDER)
                 || (event_next.msg_type == MSG_ADD_ORDER_MPID)
                 || (event_next.msg_type == MSG_ORDER_EXEC_PRICE)) begin
                    event_next.price[23:16] = s_axis_tdata;
                end else if (event_next.msg_type == MSG_ORDER_REPLACE) begin
                    event_next.price[15:8] = s_axis_tdata;
                end
            end
            16'd34: begin
                if ((event_next.msg_type == MSG_ADD_ORDER)
                 || (event_next.msg_type == MSG_ADD_ORDER_MPID)
                 || (event_next.msg_type == MSG_ORDER_EXEC_PRICE)) begin
                    event_next.price[15:8] = s_axis_tdata;
                end else if (event_next.msg_type == MSG_ORDER_REPLACE) begin
                    event_next.price[7:0] = s_axis_tdata;
                end
            end
            16'd35: begin
                if ((event_next.msg_type == MSG_ADD_ORDER)
                 || (event_next.msg_type == MSG_ADD_ORDER_MPID)
                 || (event_next.msg_type == MSG_ORDER_EXEC_PRICE)) begin
                    event_next.price[7:0] = s_axis_tdata;
                end
            end
            default: begin
            end
        endcase
    end
end

always_comb begin
    supported_type = 1'b1;
    expected_length = 16'd0;

    case (event_next.msg_type)
        MSG_SYSTEM_EVENT:     expected_length = 16'd12;
        MSG_ADD_ORDER:        expected_length = 16'd36;
        MSG_ADD_ORDER_MPID:   expected_length = 16'd40;
        MSG_ORDER_EXECUTED:   expected_length = 16'd31;
        MSG_ORDER_EXEC_PRICE: expected_length = 16'd36;
        MSG_ORDER_CANCEL:     expected_length = 16'd23;
        MSG_ORDER_DELETE:     expected_length = 16'd19;
        MSG_ORDER_REPLACE:    expected_length = 16'd35;
        default: begin
            expected_length = event_next.msg_length;
            supported_type = 1'b0;
        end
    endcase

    length_ok = (event_next.msg_length == expected_length)
             && ((byte_count + 16'd1) == expected_length);
end

always_ff @(posedge clk) begin
    if (rst) begin
        byte_count     <= 16'd0;
        in_message     <= 1'b0;
        event_work_reg <= '0;
        event_meta_out <= '0;
    end else begin
        event_meta_out.event_valid <= 1'b0;

        if (accept_beat) begin
            event_work_reg <= event_next;

            if (!in_message) begin
                in_message <= 1'b1;
                byte_count <= 16'd0;
            end

            if (s_axis_tlast) begin
                event_meta_out             <= event_next;
                event_meta_out.event_valid <= 1'b1;
                event_meta_out.unsupported <= !supported_type;
                event_meta_out.parse_error <= s_axis_tuser[0]
                                           || !supported_type
                                           || !length_ok;

                byte_count     <= 16'd0;
                in_message     <= 1'b0;
                event_work_reg <= '0;
            end else begin
                byte_count <= byte_count + 16'd1;
            end
        end
    end
end

endmodule

`default_nettype wire

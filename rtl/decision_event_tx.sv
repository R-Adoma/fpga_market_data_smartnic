`timescale 1ns/1ps
`default_nettype none

// Convert a completed RX decision event into a small Ethernet status frame.
//
// This is a bring-up/debug block, not the final trading action engine.  It
// emits one minimum-size Ethernet frame per accepted decision event so the
// parser result is visible directly in Wireshark.
module decision_event_tx
    import mvp_types_pkg::*;
(
    input  wire             clk,
    input  wire             rst,

    input  wire             decision_event_valid,
    input  decision_event_t decision_event_in,
    input  wire [31:0]      tx_timestamp,
    input  wire             tx_start_enable,

    output logic [7:0]      m_axis_tdata,
    output logic            m_axis_tkeep,
    output logic            m_axis_tvalid,
    input  wire             m_axis_tready,
    output logic            m_axis_tlast,
    output logic [0:0]      m_axis_tuser,

    output logic            busy,
    output logic            dropped_event
);

localparam int FRAME_BYTES = 60;

typedef enum logic [0:0] {
    STATE_IDLE = 1'b0,
    STATE_SEND = 1'b1
} state_t;

state_t state_reg;
decision_event_t event_reg;
decision_event_t pending_event_reg;
logic [31:0] timestamp_reg;
logic [31:0] pending_timestamp_reg;
logic [5:0]  byte_index_reg;
logic        pending_valid_reg;

wire axis_accept = m_axis_tvalid && m_axis_tready;
wire event_busy = (state_reg != STATE_IDLE) || pending_valid_reg;

assign busy = event_busy;

function automatic logic [7:0] frame_byte(
    input decision_event_t event_value,
    input logic [31:0] timestamp_value,
    input logic [5:0] index
);
    begin
        unique case (index)
            // Ethernet destination: broadcast, so the host always captures it.
            6'd0:  frame_byte = 8'hff;
            6'd1:  frame_byte = 8'hff;
            6'd2:  frame_byte = 8'hff;
            6'd3:  frame_byte = 8'hff;
            6'd4:  frame_byte = 8'hff;
            6'd5:  frame_byte = 8'hff;

            // Ethernet source: local/administered debug MAC.
            6'd6:  frame_byte = 8'h02;
            6'd7:  frame_byte = 8'h00;
            6'd8:  frame_byte = 8'h00;
            6'd9:  frame_byte = 8'h00;
            6'd10: frame_byte = 8'h00;
            6'd11: frame_byte = 8'h01;

            // Debug EtherType 0x88B6.
            6'd12: frame_byte = 8'h88;
            6'd13: frame_byte = 8'hb6;

            // Payload magic: "SMNIC".
            6'd14: frame_byte = 8'h53;
            6'd15: frame_byte = 8'h4d;
            6'd16: frame_byte = 8'h4e;
            6'd17: frame_byte = 8'h49;
            6'd18: frame_byte = 8'h43;

            // Version/status/flags/type.
            6'd19: frame_byte = 8'h01;
            6'd20: frame_byte = {4'd0, event_value.rx_status};
            6'd21: frame_byte = {
                4'd0,
                event_value.feed_healthy,
                event_value.itch_event.unsupported,
                event_value.itch_event.parse_error,
                event_value.itch_event.event_valid
            };
            6'd22: frame_byte = event_value.itch_event.msg_type;
            6'd23: frame_byte = event_value.itch_event.event_code;

            // expected_next_seq, big-endian.
            6'd24: frame_byte = event_value.expected_next_seq[63:56];
            6'd25: frame_byte = event_value.expected_next_seq[55:48];
            6'd26: frame_byte = event_value.expected_next_seq[47:40];
            6'd27: frame_byte = event_value.expected_next_seq[39:32];
            6'd28: frame_byte = event_value.expected_next_seq[31:24];
            6'd29: frame_byte = event_value.expected_next_seq[23:16];
            6'd30: frame_byte = event_value.expected_next_seq[15:8];
            6'd31: frame_byte = event_value.expected_next_seq[7:0];

            // Mold/ITCH message sequence, big-endian.
            6'd32: frame_byte = event_value.itch_event.msg_seq[63:56];
            6'd33: frame_byte = event_value.itch_event.msg_seq[55:48];
            6'd34: frame_byte = event_value.itch_event.msg_seq[47:40];
            6'd35: frame_byte = event_value.itch_event.msg_seq[39:32];
            6'd36: frame_byte = event_value.itch_event.msg_seq[31:24];
            6'd37: frame_byte = event_value.itch_event.msg_seq[23:16];
            6'd38: frame_byte = event_value.itch_event.msg_seq[15:8];
            6'd39: frame_byte = event_value.itch_event.msg_seq[7:0];

            // Order reference, big-endian.
            6'd40: frame_byte = event_value.itch_event.order_ref[63:56];
            6'd41: frame_byte = event_value.itch_event.order_ref[55:48];
            6'd42: frame_byte = event_value.itch_event.order_ref[47:40];
            6'd43: frame_byte = event_value.itch_event.order_ref[39:32];
            6'd44: frame_byte = event_value.itch_event.order_ref[31:24];
            6'd45: frame_byte = event_value.itch_event.order_ref[23:16];
            6'd46: frame_byte = event_value.itch_event.order_ref[15:8];
            6'd47: frame_byte = event_value.itch_event.order_ref[7:0];

            // Shares, price, and local TX timestamp.
            6'd48: frame_byte = event_value.itch_event.shares[31:24];
            6'd49: frame_byte = event_value.itch_event.shares[23:16];
            6'd50: frame_byte = event_value.itch_event.shares[15:8];
            6'd51: frame_byte = event_value.itch_event.shares[7:0];
            6'd52: frame_byte = event_value.itch_event.price[31:24];
            6'd53: frame_byte = event_value.itch_event.price[23:16];
            6'd54: frame_byte = event_value.itch_event.price[15:8];
            6'd55: frame_byte = event_value.itch_event.price[7:0];
            6'd56: frame_byte = timestamp_value[31:24];
            6'd57: frame_byte = timestamp_value[23:16];
            6'd58: frame_byte = timestamp_value[15:8];
            6'd59: frame_byte = timestamp_value[7:0];

            default: frame_byte = 8'h00;
        endcase
    end
endfunction

always_comb begin
    m_axis_tdata  = frame_byte(event_reg, timestamp_reg, byte_index_reg);
    m_axis_tkeep  = 1'b1;
    m_axis_tvalid = (state_reg == STATE_SEND);
    m_axis_tlast  = (byte_index_reg == FRAME_BYTES-1);
    m_axis_tuser  = 1'b0;
end

always_ff @(posedge clk) begin
    if (rst) begin
        state_reg       <= STATE_IDLE;
        event_reg       <= '0;
        pending_event_reg <= '0;
        timestamp_reg   <= 32'd0;
        pending_timestamp_reg <= 32'd0;
        byte_index_reg  <= 6'd0;
        pending_valid_reg <= 1'b0;
        dropped_event   <= 1'b0;
    end else begin
        dropped_event <= 1'b0;

        if (decision_event_valid) begin
            if (!event_busy) begin
                pending_event_reg <= decision_event_in;
                pending_timestamp_reg <= tx_timestamp;
                pending_valid_reg <= 1'b1;
            end else begin
                dropped_event <= 1'b1;
            end
        end

        if ((state_reg == STATE_IDLE) && pending_valid_reg && tx_start_enable) begin
            event_reg <= pending_event_reg;
            timestamp_reg <= pending_timestamp_reg;
            pending_valid_reg <= 1'b0;
            state_reg <= STATE_SEND;
            byte_index_reg <= 6'd0;
        end

        if (axis_accept) begin
            if (m_axis_tlast) begin
                state_reg <= STATE_IDLE;
                byte_index_reg <= 6'd0;
            end else begin
                byte_index_reg <= byte_index_reg + 6'd1;
            end
        end
    end
end

endmodule

`default_nettype wire

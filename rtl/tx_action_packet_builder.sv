`timescale 1ns/1ps
`default_nettype none

module tx_action_packet_builder
    import mvp_types_pkg::*;
#(
    parameter logic [47:0] DEST_MAC = 48'hFFFF_FFFF_FFFF,
    parameter logic [47:0] SRC_MAC  = 48'h0200_0000_0001,
    parameter logic [15:0] ETH_TYPE = 16'h88B6
)(
    input  wire                   clk,
    input  wire                   rst,
    input  wire                   clear,

    input  wire                   action_valid,
    output logic                  action_ready,
    input  controller_tx_action_t action_in,

    output logic [7:0]            m_axis_tdata,
    output logic                  m_axis_tkeep,
    output logic                  m_axis_tvalid,
    input  wire                   m_axis_tready,
    output logic                  m_axis_tlast,
    output logic [0:0]            m_axis_tuser,

    output logic                  busy,
    output logic [31:0]           frame_count
);

localparam int FRAME_BYTES = 60;

typedef enum logic [0:0] {
    STATE_IDLE = 1'b0,
    STATE_SEND = 1'b1
} state_t;

state_t state_reg;
controller_tx_action_t action_reg;
logic [5:0] byte_index_reg;

wire axis_accept = m_axis_tvalid && m_axis_tready;

assign busy         = (state_reg != STATE_IDLE);
assign action_ready = (state_reg == STATE_IDLE);

function automatic logic [7:0] frame_byte(
    input controller_tx_action_t action_value,
    input logic [5:0] index
);
    begin
        unique case (index)
            // Ethernet destination MAC.
            6'd0:  frame_byte = DEST_MAC[47:40];
            6'd1:  frame_byte = DEST_MAC[39:32];
            6'd2:  frame_byte = DEST_MAC[31:24];
            6'd3:  frame_byte = DEST_MAC[23:16];
            6'd4:  frame_byte = DEST_MAC[15:8];
            6'd5:  frame_byte = DEST_MAC[7:0];

            // Ethernet source MAC.
            6'd6:  frame_byte = SRC_MAC[47:40];
            6'd7:  frame_byte = SRC_MAC[39:32];
            6'd8:  frame_byte = SRC_MAC[31:24];
            6'd9:  frame_byte = SRC_MAC[23:16];
            6'd10: frame_byte = SRC_MAC[15:8];
            6'd11: frame_byte = SRC_MAC[7:0];

            // SmartNIC action EtherType.
            6'd12: frame_byte = ETH_TYPE[15:8];
            6'd13: frame_byte = ETH_TYPE[7:0];

            // Payload magic: "SMNIC".
            6'd14: frame_byte = 8'h53;
            6'd15: frame_byte = 8'h4D;
            6'd16: frame_byte = 8'h4E;
            6'd17: frame_byte = 8'h49;
            6'd18: frame_byte = 8'h43;

            // Version, action, reason, rule reason, flags.
            6'd19: frame_byte = 8'h02;
            6'd20: frame_byte = {5'd0, action_value.action};
            6'd21: frame_byte = action_value.reason;
            6'd22: frame_byte = action_value.rule_reason;
            6'd23: frame_byte = {7'd0, action_value.valid};

            // Symbol ID.
            6'd24: frame_byte = action_value.symbol_id[15:8];
            6'd25: frame_byte = action_value.symbol_id[7:0];

            // Message sequence.
            6'd26: frame_byte = action_value.msg_seq[63:56];
            6'd27: frame_byte = action_value.msg_seq[55:48];
            6'd28: frame_byte = action_value.msg_seq[47:40];
            6'd29: frame_byte = action_value.msg_seq[39:32];
            6'd30: frame_byte = action_value.msg_seq[31:24];
            6'd31: frame_byte = action_value.msg_seq[23:16];
            6'd32: frame_byte = action_value.msg_seq[15:8];
            6'd33: frame_byte = action_value.msg_seq[7:0];

            // Order reference.
            6'd34: frame_byte = action_value.order_ref[63:56];
            6'd35: frame_byte = action_value.order_ref[55:48];
            6'd36: frame_byte = action_value.order_ref[47:40];
            6'd37: frame_byte = action_value.order_ref[39:32];
            6'd38: frame_byte = action_value.order_ref[31:24];
            6'd39: frame_byte = action_value.order_ref[23:16];
            6'd40: frame_byte = action_value.order_ref[15:8];
            6'd41: frame_byte = action_value.order_ref[7:0];

            // Price, shares, timestamp.
            6'd42: frame_byte = action_value.price[31:24];
            6'd43: frame_byte = action_value.price[23:16];
            6'd44: frame_byte = action_value.price[15:8];
            6'd45: frame_byte = action_value.price[7:0];
            6'd46: frame_byte = action_value.shares[31:24];
            6'd47: frame_byte = action_value.shares[23:16];
            6'd48: frame_byte = action_value.shares[15:8];
            6'd49: frame_byte = action_value.shares[7:0];
            6'd50: frame_byte = action_value.timestamp[31:24];
            6'd51: frame_byte = action_value.timestamp[23:16];
            6'd52: frame_byte = action_value.timestamp[15:8];
            6'd53: frame_byte = action_value.timestamp[7:0];

            // Reserved/padding to the minimum Ethernet frame payload.
            default: frame_byte = 8'h00;
        endcase
    end
endfunction

always_comb begin
    m_axis_tdata  = frame_byte(action_reg, byte_index_reg);
    m_axis_tkeep  = 1'b1;
    m_axis_tvalid = (state_reg == STATE_SEND);
    m_axis_tlast  = (state_reg == STATE_SEND) && (byte_index_reg == FRAME_BYTES-1);
    m_axis_tuser  = 1'b0;
end

always_ff @(posedge clk) begin
    if (rst || clear) begin
        state_reg      <= STATE_IDLE;
        action_reg     <= '0;
        byte_index_reg <= 6'd0;
        frame_count    <= 32'd0;
    end else begin
        unique case (state_reg)
            STATE_IDLE: begin
                byte_index_reg <= 6'd0;

                if (action_valid && action_ready) begin
                    action_reg <= action_in;
                    state_reg  <= STATE_SEND;
                end
            end

            STATE_SEND: begin
                if (axis_accept) begin
                    if (m_axis_tlast) begin
                        state_reg      <= STATE_IDLE;
                        byte_index_reg <= 6'd0;
                        frame_count    <= frame_count + 32'd1;
                    end else begin
                        byte_index_reg <= byte_index_reg + 6'd1;
                    end
                end
            end

            default: begin
                state_reg <= STATE_IDLE;
            end
        endcase
    end
end

endmodule

`default_nettype wire

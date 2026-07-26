`timescale 1ns/1ps
`default_nettype none

// MoldUDP64 payload parser.
//
// Input contract:
// - s_axis_* carries UDP payload bytes only.
// - Byte 0 is MoldUDP64 Session[79:72].
//
// Output contract:
// - m_axis_* carries only Mold message payload bytes, i.e. ITCH bytes.
// - The 20-byte Mold packet header and each 2-byte message-length prefix are
//   consumed internally.
// - m_axis_tlast marks the end of each Mold message, not the end of the UDP
//   packet.
// - msg_meta_out.meta_valid pulses on the first emitted byte of each message.
// - packet_meta_out.meta_valid pulses when the UDP payload frame ends.
module moldudp64_parser
    import mvp_types_pkg::*;
(
    input  wire              clk,
    input  wire              rst,

    input  wire [7:0]        s_axis_tdata,
    input  wire              s_axis_tvalid,
    output logic             s_axis_tready,
    input  wire              s_axis_tlast,
    input  wire [0:0]        s_axis_tuser,

    output logic [7:0]       m_axis_tdata,
    output logic             m_axis_tvalid,
    input  wire              m_axis_tready,
    output logic             m_axis_tlast,
    output logic [0:0]       m_axis_tuser,

    output mold_packet_meta_t packet_meta_out,
    output mold_msg_meta_t    msg_meta_out
);

typedef enum logic [2:0] {
    STATE_HEADER,
    STATE_LEN_HI,
    STATE_LEN_LO,
    STATE_MESSAGE,
    STATE_DISCARD
} state_t;

state_t state_reg;

logic [4:0]  header_byte_count;
logic [79:0] session_reg;
logic [63:0] first_seq_reg;
logic [15:0] msg_count_reg;
logic [15:0] msg_index_reg;
logic [15:0] messages_emitted_reg;
logic [15:0] msg_length_reg;
logic [15:0] msg_remaining_reg;
logic        parse_error_reg;
logic        heartbeat_reg;
logic        end_session_reg;

logic [79:0] session_next;
logic [63:0] first_seq_next;
logic [15:0] msg_count_next;
logic        header_done;
logic        special_packet;
logic        emit_data;
logic        output_last;
logic        accept_beat;
logic        current_msg_first_byte;
logic [63:0] current_msg_seq;
logic [15:0] parsed_msg_length;
logic [79:0] final_session;
logic [63:0] final_first_seq;
logic [15:0] final_msg_count;
logic        final_special_packet;

always_comb begin
    session_next   = session_reg;
    first_seq_next = first_seq_reg;
    msg_count_next = msg_count_reg;

    case (header_byte_count)
        5'd0:  session_next[79:72]   = s_axis_tdata;
        5'd1:  session_next[71:64]   = s_axis_tdata;
        5'd2:  session_next[63:56]   = s_axis_tdata;
        5'd3:  session_next[55:48]   = s_axis_tdata;
        5'd4:  session_next[47:40]   = s_axis_tdata;
        5'd5:  session_next[39:32]   = s_axis_tdata;
        5'd6:  session_next[31:24]   = s_axis_tdata;
        5'd7:  session_next[23:16]   = s_axis_tdata;
        5'd8:  session_next[15:8]    = s_axis_tdata;
        5'd9:  session_next[7:0]     = s_axis_tdata;
        5'd10: first_seq_next[63:56] = s_axis_tdata;
        5'd11: first_seq_next[55:48] = s_axis_tdata;
        5'd12: first_seq_next[47:40] = s_axis_tdata;
        5'd13: first_seq_next[39:32] = s_axis_tdata;
        5'd14: first_seq_next[31:24] = s_axis_tdata;
        5'd15: first_seq_next[23:16] = s_axis_tdata;
        5'd16: first_seq_next[15:8]  = s_axis_tdata;
        5'd17: first_seq_next[7:0]   = s_axis_tdata;
        5'd18: msg_count_next[15:8]  = s_axis_tdata;
        5'd19: msg_count_next[7:0]   = s_axis_tdata;
        default: begin
        end
    endcase
end

assign header_done            = (state_reg == STATE_HEADER) && (header_byte_count == 5'd19);
assign special_packet         = (msg_count_next == 16'd0) || (msg_count_next == 16'hFFFF);
assign emit_data              = (state_reg == STATE_MESSAGE);
assign output_last            = emit_data && ((msg_remaining_reg <= 16'd1) || s_axis_tlast);
assign current_msg_first_byte = emit_data && (msg_remaining_reg == msg_length_reg);
assign current_msg_seq        = first_seq_reg + {48'd0, msg_index_reg};
assign parsed_msg_length      = msg_length_reg | {8'd0, s_axis_tdata};
assign final_session          = header_done ? session_next : session_reg;
assign final_first_seq        = header_done ? first_seq_next : first_seq_reg;
assign final_msg_count        = header_done ? msg_count_next : msg_count_reg;
assign final_special_packet   = (final_msg_count == 16'd0) || (final_msg_count == 16'hFFFF);

// Header and length bytes are always consumed. Message bytes obey downstream
// backpressure so message payload cannot be dropped.
always_comb begin
    s_axis_tready = emit_data ? m_axis_tready : 1'b1;

    m_axis_tdata  = s_axis_tdata;
    m_axis_tvalid = s_axis_tvalid && emit_data;
    m_axis_tlast  = output_last;
    m_axis_tuser  = s_axis_tuser | (emit_data && s_axis_tlast && (msg_remaining_reg > 16'd1));
end

assign accept_beat = s_axis_tvalid && s_axis_tready;

always_ff @(posedge clk) begin
    if (rst) begin
        state_reg             <= STATE_HEADER;
        header_byte_count     <= 5'd0;
        session_reg           <= 80'd0;
        first_seq_reg         <= 64'd0;
        msg_count_reg         <= 16'd0;
        msg_index_reg         <= 16'd0;
        messages_emitted_reg  <= 16'd0;
        msg_length_reg        <= 16'd0;
        msg_remaining_reg     <= 16'd0;
        parse_error_reg       <= 1'b0;
        heartbeat_reg         <= 1'b0;
        end_session_reg       <= 1'b0;
        packet_meta_out       <= '0;
        msg_meta_out          <= '0;
    end else begin
        packet_meta_out.meta_valid <= 1'b0;
        msg_meta_out.meta_valid    <= 1'b0;

        if (accept_beat) begin
            if (s_axis_tuser[0]) begin
                parse_error_reg <= 1'b1;
            end

            case (state_reg)
                STATE_HEADER: begin
                    session_reg   <= session_next;
                    first_seq_reg <= first_seq_next;
                    msg_count_reg <= msg_count_next;

                    if (header_done) begin
                        heartbeat_reg   <= (msg_count_next == 16'd0);
                        end_session_reg <= (msg_count_next == 16'hFFFF);
                        msg_index_reg   <= 16'd0;

                        if (special_packet) begin
                            if (!s_axis_tlast) begin
                                parse_error_reg <= 1'b1;
                                state_reg       <= STATE_DISCARD;
                            end
                        end else begin
                            state_reg <= STATE_LEN_HI;
                        end
                    end else begin
                        header_byte_count <= header_byte_count + 5'd1;
                    end
                end

                STATE_LEN_HI: begin
                    msg_length_reg <= {s_axis_tdata, 8'd0};
                    if (s_axis_tlast) begin
                        parse_error_reg <= 1'b1;
                        state_reg       <= STATE_HEADER;
                    end else begin
                        state_reg <= STATE_LEN_LO;
                    end
                end

                STATE_LEN_LO: begin
                    msg_length_reg    <= parsed_msg_length;
                    msg_remaining_reg <= parsed_msg_length;

                    msg_meta_out.meta_session    <= session_reg;
                    msg_meta_out.meta_msg_seq    <= current_msg_seq;
                    msg_meta_out.meta_msg_index  <= msg_index_reg;
                    msg_meta_out.meta_msg_length <= parsed_msg_length;

                    if (parsed_msg_length == 16'd0) begin
                        parse_error_reg <= 1'b1;
                        state_reg       <= s_axis_tlast ? STATE_HEADER : STATE_DISCARD;
                    end else if (s_axis_tlast) begin
                        parse_error_reg <= 1'b1;
                        state_reg       <= STATE_HEADER;
                    end else begin
                        state_reg <= STATE_MESSAGE;
                    end
                end

                STATE_MESSAGE: begin
                    if (current_msg_first_byte) begin
                        msg_meta_out.meta_valid      <= 1'b1;
                        msg_meta_out.meta_session    <= session_reg;
                        msg_meta_out.meta_msg_seq    <= current_msg_seq;
                        msg_meta_out.meta_msg_index  <= msg_index_reg;
                        msg_meta_out.meta_msg_length <= msg_length_reg;
                    end

                    if (s_axis_tlast && (msg_remaining_reg > 16'd1)) begin
                        parse_error_reg <= 1'b1;
                    end

                    if (output_last) begin
                        messages_emitted_reg <= messages_emitted_reg + 16'd1;

                        if (s_axis_tlast) begin
                            state_reg <= STATE_HEADER;
                        end else if ((msg_index_reg + 16'd1) >= msg_count_reg) begin
                            parse_error_reg <= 1'b1;
                            state_reg       <= STATE_DISCARD;
                        end else begin
                            msg_index_reg <= msg_index_reg + 16'd1;
                            state_reg     <= STATE_LEN_HI;
                        end
                    end else begin
                        msg_remaining_reg <= msg_remaining_reg - 16'd1;
                    end
                end

                STATE_DISCARD: begin
                    if (s_axis_tlast) begin
                        state_reg <= STATE_HEADER;
                    end
                end

                default: begin
                    state_reg       <= STATE_HEADER;
                    parse_error_reg <= 1'b1;
                end
            endcase

            if (s_axis_tlast) begin
                packet_meta_out.meta_valid            <= 1'b1;
                packet_meta_out.meta_parse_error      <= parse_error_reg
                                                      || s_axis_tuser[0]
                                                      || ((state_reg == STATE_HEADER) && !header_done)
                                                      || ((state_reg == STATE_LEN_HI) || (state_reg == STATE_LEN_LO))
                                                      || ((state_reg == STATE_MESSAGE) && (msg_remaining_reg > 16'd1))
                                                      || ((state_reg == STATE_DISCARD) && 1'b1)
                                                      || (!final_special_packet && (state_reg != STATE_HEADER)
                                                          && ((messages_emitted_reg
                                                               + ((state_reg == STATE_MESSAGE && output_last) ? 16'd1 : 16'd0))
                                                              != final_msg_count));
                packet_meta_out.meta_heartbeat        <= heartbeat_reg || (header_done && (final_msg_count == 16'd0));
                packet_meta_out.meta_end_session      <= end_session_reg || (header_done && (final_msg_count == 16'hFFFF));
                packet_meta_out.meta_session          <= final_session;
                packet_meta_out.meta_first_seq        <= final_first_seq;
                packet_meta_out.meta_next_seq         <= final_first_seq
                                                      + {48'd0, (final_special_packet ? 16'd0 : final_msg_count)};
                packet_meta_out.meta_msg_count        <= final_msg_count;
                packet_meta_out.meta_messages_emitted <= messages_emitted_reg
                                                      + ((state_reg == STATE_MESSAGE && output_last) ? 16'd1 : 16'd0);

                state_reg             <= STATE_HEADER;
                header_byte_count     <= 5'd0;
                session_reg           <= 80'd0;
                first_seq_reg         <= 64'd0;
                msg_count_reg         <= 16'd0;
                msg_index_reg         <= 16'd0;
                messages_emitted_reg  <= 16'd0;
                msg_length_reg        <= 16'd0;
                msg_remaining_reg     <= 16'd0;
                parse_error_reg       <= 1'b0;
                heartbeat_reg         <= 1'b0;
                end_session_reg       <= 1'b0;
            end
        end
    end
end

endmodule

`default_nettype wire

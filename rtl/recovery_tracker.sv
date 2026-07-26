`timescale 1ns/1ps
`default_nettype none

// Bounded ordering guard for MoldUDP64 sequence gaps. Missing packets are
// requested, future events are held, and recovered events replay first.
module recovery_tracker
    import mvp_types_pkg::*;
#(
    parameter int RECOVERY_DEPTH = 8,
    parameter int RECOVERY_INDEX_W = (RECOVERY_DEPTH <= 1) ? 1 : $clog2(RECOVERY_DEPTH)
)(
    input  wire             clk,
    input  wire             rst,
    input  wire             clear,

    input  wire             gap_valid,
    input  wire [63:0]      gap_start_seq,
    input  wire [63:0]      gap_end_seq,

    input  wire             event_in_valid,
    input  decision_event_t event_in,

    input  wire             normal_fifo_overflow,

    output logic            recovery_active,
    output logic            freeze_normal_fifo,
    output logic            feed_unhealthy,

    output logic            recovery_request_valid,
    output logic [63:0]     recovery_request_seq,
    input  wire             recovery_request_ready,

    output logic            recovered_event_valid,
    output decision_event_t recovered_event,
    input  wire             recovered_event_ready,

    output logic [RECOVERY_INDEX_W:0] missing_count
);

logic [63:0]       seq_table       [RECOVERY_DEPTH];
decision_event_t   event_table     [RECOVERY_DEPTH];
logic              valid_table     [RECOVERY_DEPTH];
logic              recovered_table [RECOVERY_DEPTH];
logic              request_table   [RECOVERY_DEPTH];

decision_event_t   hold_event_table [RECOVERY_DEPTH];
logic              hold_valid_table [RECOVERY_DEPTH];

logic [RECOVERY_INDEX_W-1:0] head_ptr;
logic [RECOVERY_INDEX_W-1:0] tail_ptr;
logic [RECOVERY_INDEX_W:0]   count_reg;
logic [RECOVERY_INDEX_W-1:0] hold_head_ptr;
logic [RECOVERY_INDEX_W-1:0] hold_tail_ptr;
logic [RECOVERY_INDEX_W:0]   hold_count_reg;
logic                        missing_nonzero_reg;
logic                        hold_nonzero_reg;
logic                        recovery_active_reg;

logic [RECOVERY_INDEX_W-1:0] request_idx;
logic                        request_found;
logic                        recovery_request_valid_reg;
logic [63:0]                 recovery_request_seq_reg;
logic [RECOVERY_INDEX_W-1:0] recovery_request_idx_reg;
logic                        missing_match_found;

logic [RECOVERY_INDEX_W:0]   gap_len_sat;
logic                        gap_range_valid;
logic                        gap_too_large;
logic                        pop_missing_recovered;
logic                        pop_hold_recovered;
logic [RECOVERY_INDEX_W:0]   count_after_pop;
logic [RECOVERY_INDEX_W:0]   hold_count_after_pop;
logic                        fatal_event_in;
logic                        hold_event_in;
logic                        gap_event_in;
logic                        event_stage_valid;
decision_event_t             event_stage;
logic                        gap_stage_valid;
logic [63:0]                 gap_start_stage;
logic [63:0]                 gap_end_stage;
logic                        cmd_event_valid;
decision_event_t             cmd_event;
logic                        cmd_fatal_event;
logic                        cmd_hold_event;
logic                        cmd_gap_event;
logic                        cmd_gap_range_valid;
logic                        cmd_gap_too_large;
logic [RECOVERY_INDEX_W:0]   cmd_gap_len_sat;
logic [63:0]                 cmd_gap_start_seq;
logic [RECOVERY_DEPTH-1:0]   cmd_missing_match_mask;
logic                        recovered_event_valid_reg;
decision_event_t             recovered_event_reg;
logic                        recovered_event_from_missing_reg;
logic                        pop_missing_recovered_reg;
logic                        pop_hold_recovered_reg;
logic                        recovered_event_accept;
logic                        recovered_event_pop_pending;
logic                        recovery_active_visible;
logic                        missing_recovered_available;
logic                        hold_recovered_available;

assign recovery_active_visible = ((count_after_pop != '0) || (hold_count_after_pop != '0))
                              && !feed_unhealthy;
assign recovery_active    = recovery_active_visible;
assign freeze_normal_fifo = recovery_active_visible;
assign missing_count      = count_after_pop;

assign missing_recovered_available = recovery_active_reg
                                   && missing_nonzero_reg
                                   && valid_table[head_ptr]
                                   && recovered_table[head_ptr];
assign hold_recovered_available    = recovery_active_reg
                                   && !missing_nonzero_reg
                                   && hold_nonzero_reg
                                   && hold_valid_table[hold_head_ptr];

assign recovered_event_valid = recovered_event_valid_reg;
assign recovered_event       = recovered_event_reg;
assign recovered_event_accept = recovered_event_valid
                             && recovered_event_ready;
assign recovered_event_pop_pending = pop_missing_recovered_reg
                                  || pop_hold_recovered_reg;
assign pop_missing_recovered = pop_missing_recovered_reg;
assign pop_hold_recovered    = pop_hold_recovered_reg;
assign count_after_pop       = count_reg - (RECOVERY_INDEX_W+1)'(pop_missing_recovered);
assign hold_count_after_pop  = hold_count_reg - (RECOVERY_INDEX_W+1)'(pop_hold_recovered);

assign fatal_event_in = event_stage_valid
                     && recovery_active
                     && ((event_stage.rx_status == RX_STATUS_PARSE_ERROR)
                      || (event_stage.rx_status == RX_STATUS_OVERFLOW)
                      || (event_stage.rx_status == RX_STATUS_SESSION_CHANGE)
                      || (event_stage.rx_status == RX_STATUS_UNHEALTHY)
                      || event_stage.itch_event.parse_error);

always_comb begin
    request_found = 1'b0;
    request_idx   = '0;

    for (int i = 0; i < RECOVERY_DEPTH; i++) begin
        if (!request_found && valid_table[i] && !recovered_table[i] && !request_table[i]) begin
            request_found = 1'b1;
            request_idx   = RECOVERY_INDEX_W'(i);
        end
    end
end

assign recovery_request_valid = recovery_request_valid_reg;
assign recovery_request_seq   = recovery_request_seq_reg;

always_comb begin
    missing_match_found = 1'b0;

    for (int i = 0; i < RECOVERY_DEPTH; i++) begin
        if (valid_table[i]
         && !recovered_table[i]
         && seq_table[i] == event_stage.itch_event.msg_seq) begin
            missing_match_found = 1'b1;
        end
    end
end

assign hold_event_in = event_stage_valid
                    && recovery_active
                    && !gap_range_valid
                    && event_stage.itch_event.event_valid
                    && !fatal_event_in
                    && !missing_match_found;

assign gap_event_in = gap_range_valid
                   && event_stage_valid
                   && event_stage.itch_event.event_valid
                   && !fatal_event_in;

always_comb begin
    gap_range_valid = gap_stage_valid && (gap_end_stage >= gap_start_stage);
    gap_len_sat     = '0;
    gap_too_large   = 1'b0;

    if (gap_range_valid) begin
        if ((gap_end_stage - gap_start_stage) >= 64'(RECOVERY_DEPTH)) begin
            gap_len_sat   = RECOVERY_INDEX_W'(RECOVERY_DEPTH);
            gap_too_large = 1'b1;
        end else begin
            gap_len_sat = (RECOVERY_INDEX_W+1)'((gap_end_stage - gap_start_stage) + 64'd1);
        end
    end
end

function automatic logic [RECOVERY_INDEX_W-1:0] wrap_add(
    input logic [RECOVERY_INDEX_W-1:0] base,
    input int unsigned offset
);
    int unsigned tmp;
    begin
        tmp = int'(base) + offset;
        if (tmp >= RECOVERY_DEPTH) begin
            tmp = tmp - RECOVERY_DEPTH;
        end
        wrap_add = RECOVERY_INDEX_W'(tmp);
    end
endfunction

function automatic decision_event_t recovered_event_copy(
    input decision_event_t event_in_raw
);
    begin
        recovered_event_copy                 = event_in_raw;
        recovered_event_copy.feed_healthy    = 1'b1;
        recovered_event_copy.rx_status       = RX_STATUS_OK;
    end
endfunction

task automatic clear_tables;
    begin
        for (int i = 0; i < RECOVERY_DEPTH; i++) begin
            valid_table[i]     <= 1'b0;
            recovered_table[i] <= 1'b0;
            request_table[i]   <= 1'b0;
            hold_valid_table[i] <= 1'b0;
        end
        head_ptr            <= '0;
        tail_ptr            <= '0;
        count_reg           <= '0;
        hold_head_ptr       <= '0;
        hold_tail_ptr       <= '0;
        hold_count_reg      <= '0;
        missing_nonzero_reg <= 1'b0;
        hold_nonzero_reg    <= 1'b0;
        recovery_active_reg <= 1'b0;
        recovery_request_valid_reg <= 1'b0;
        recovery_request_seq_reg   <= 64'd0;
        recovery_request_idx_reg   <= '0;
    end
endtask

task automatic reset_tables;
    begin
        for (int i = 0; i < RECOVERY_DEPTH; i++) begin
            seq_table[i]        <= 64'd0;
            event_table[i]      <= '0;
            valid_table[i]      <= 1'b0;
            recovered_table[i]  <= 1'b0;
            request_table[i]    <= 1'b0;
            hold_event_table[i] <= '0;
            hold_valid_table[i] <= 1'b0;
        end
        head_ptr            <= '0;
        tail_ptr            <= '0;
        count_reg           <= '0;
        hold_head_ptr       <= '0;
        hold_tail_ptr       <= '0;
        hold_count_reg      <= '0;
        missing_nonzero_reg <= 1'b0;
        hold_nonzero_reg    <= 1'b0;
        recovery_active_reg <= 1'b0;
        recovery_request_valid_reg <= 1'b0;
        recovery_request_seq_reg   <= 64'd0;
        recovery_request_idx_reg   <= '0;
    end
endtask

always_ff @(posedge clk) begin
    if (rst) begin
        feed_unhealthy <= 1'b0;
        event_stage_valid <= 1'b0;
        event_stage       <= '0;
        gap_stage_valid   <= 1'b0;
        gap_start_stage   <= 64'd0;
        gap_end_stage     <= 64'd0;
        cmd_event_valid        <= 1'b0;
        cmd_event              <= '0;
        cmd_fatal_event        <= 1'b0;
        cmd_hold_event         <= 1'b0;
        cmd_gap_event          <= 1'b0;
        cmd_gap_range_valid    <= 1'b0;
        cmd_gap_too_large      <= 1'b0;
        cmd_gap_len_sat        <= '0;
        cmd_gap_start_seq      <= 64'd0;
        cmd_missing_match_mask <= '0;
        recovered_event_valid_reg        <= 1'b0;
        recovered_event_reg              <= '0;
        recovered_event_from_missing_reg <= 1'b0;
        pop_missing_recovered_reg       <= 1'b0;
        pop_hold_recovered_reg          <= 1'b0;
        reset_tables();
    end else if (clear) begin
        feed_unhealthy <= 1'b0;
        event_stage_valid <= 1'b0;
        event_stage       <= '0;
        gap_stage_valid   <= 1'b0;
        gap_start_stage   <= 64'd0;
        gap_end_stage     <= 64'd0;
        cmd_event_valid        <= 1'b0;
        cmd_event              <= '0;
        cmd_fatal_event        <= 1'b0;
        cmd_hold_event         <= 1'b0;
        cmd_gap_event          <= 1'b0;
        cmd_gap_range_valid    <= 1'b0;
        cmd_gap_too_large      <= 1'b0;
        cmd_gap_len_sat        <= '0;
        cmd_gap_start_seq      <= 64'd0;
        cmd_missing_match_mask <= '0;
        recovered_event_valid_reg        <= 1'b0;
        recovered_event_reg              <= '0;
        recovered_event_from_missing_reg <= 1'b0;
        pop_missing_recovered_reg       <= 1'b0;
        pop_hold_recovered_reg          <= 1'b0;
        clear_tables();
    end else begin
        missing_nonzero_reg <= (count_reg != '0);
        hold_nonzero_reg    <= (hold_count_reg != '0);
        recovery_active_reg <= ((count_reg != '0) || (hold_count_reg != '0)) && !feed_unhealthy;
        pop_missing_recovered_reg <= 1'b0;
        pop_hold_recovered_reg    <= 1'b0;

        event_stage_valid <= event_in_valid;
        event_stage       <= event_in;
        gap_stage_valid   <= gap_valid;
        gap_start_stage   <= gap_start_seq;
        gap_end_stage     <= gap_end_seq;

        cmd_event_valid        <= event_stage_valid;
        cmd_event              <= event_stage;
        cmd_fatal_event        <= fatal_event_in;
        cmd_hold_event         <= hold_event_in;
        cmd_gap_event          <= gap_event_in;
        cmd_gap_range_valid    <= gap_range_valid;
        cmd_gap_too_large      <= gap_too_large;
        if (gap_range_valid) begin
            cmd_gap_len_sat        <= gap_len_sat;
            cmd_gap_start_seq      <= gap_start_stage;
        end
        for (int i = 0; i < RECOVERY_DEPTH; i++) begin
            cmd_missing_match_mask[i] <= valid_table[i]
                                      && !recovered_table[i]
                                      && seq_table[i] == event_stage.itch_event.msg_seq;
        end

        if (recovered_event_accept) begin
            recovered_event_valid_reg <= 1'b0;
            pop_missing_recovered_reg <= recovered_event_from_missing_reg;
            pop_hold_recovered_reg    <= !recovered_event_from_missing_reg;
        end else if (!recovered_event_valid_reg && !recovered_event_pop_pending) begin
            if (missing_recovered_available) begin
                recovered_event_valid_reg        <= 1'b1;
                recovered_event_reg              <= event_table[head_ptr];
                recovered_event_from_missing_reg <= 1'b1;
            end else if (hold_recovered_available) begin
                recovered_event_valid_reg        <= 1'b1;
                recovered_event_reg              <= hold_event_table[hold_head_ptr];
                recovered_event_from_missing_reg <= 1'b0;
            end
        end

        if (normal_fifo_overflow || cmd_fatal_event) begin
            feed_unhealthy <= 1'b1;
            event_stage_valid <= 1'b0;
            gap_stage_valid   <= 1'b0;
            cmd_event_valid        <= 1'b0;
            cmd_gap_range_valid    <= 1'b0;
            cmd_missing_match_mask <= '0;
            recovered_event_valid_reg        <= 1'b0;
            recovered_event_reg              <= '0;
            recovered_event_from_missing_reg <= 1'b0;
            pop_missing_recovered_reg       <= 1'b0;
            pop_hold_recovered_reg          <= 1'b0;
            clear_tables();
        end else if (!feed_unhealthy) begin
            if (recovery_request_valid_reg) begin
                if (!valid_table[recovery_request_idx_reg]
                 || recovered_table[recovery_request_idx_reg]) begin
                    recovery_request_valid_reg <= 1'b0;
                end else if (recovery_request_ready) begin
                    request_table[recovery_request_idx_reg] <= 1'b1;
                    recovery_request_valid_reg              <= 1'b0;
                end
            end else if (recovery_active_reg && request_found) begin
                recovery_request_valid_reg <= 1'b1;
                recovery_request_seq_reg   <= seq_table[request_idx];
                recovery_request_idx_reg   <= request_idx;
            end

            if (cmd_event_valid && recovery_active) begin
                for (int i = 0; i < RECOVERY_DEPTH; i++) begin
                    if (cmd_missing_match_mask[i]) begin
                        event_table[i]     <= recovered_event_copy(cmd_event);
                        recovered_table[i] <= 1'b1;
                    end
                end

                if (cmd_hold_event) begin
                    if (hold_count_after_pop >= RECOVERY_DEPTH) begin
                        feed_unhealthy <= 1'b1;
                        event_stage_valid <= 1'b0;
                        gap_stage_valid   <= 1'b0;
                        cmd_event_valid        <= 1'b0;
                        cmd_gap_range_valid    <= 1'b0;
                        cmd_missing_match_mask <= '0;
                        recovered_event_valid_reg        <= 1'b0;
                        recovered_event_reg              <= '0;
                        recovered_event_from_missing_reg <= 1'b0;
                        pop_missing_recovered_reg       <= 1'b0;
                        pop_hold_recovered_reg          <= 1'b0;
                        clear_tables();
                    end else begin
                        hold_event_table[hold_tail_ptr] <= recovered_event_copy(cmd_event);
                        hold_valid_table[hold_tail_ptr] <= 1'b1;
                        hold_tail_ptr                   <= wrap_add(hold_tail_ptr, 1);
                        hold_count_reg                  <= hold_count_after_pop + {{RECOVERY_INDEX_W{1'b0}}, 1'b1};
                        missing_nonzero_reg             <= (count_after_pop != '0);
                        hold_nonzero_reg                <= 1'b1;
                        recovery_active_reg             <= !feed_unhealthy;
                    end
                end
            end

            if (pop_missing_recovered) begin
                valid_table[head_ptr]     <= 1'b0;
                recovered_table[head_ptr] <= 1'b0;
                request_table[head_ptr]   <= 1'b0;
                head_ptr                  <= wrap_add(head_ptr, 1);
                count_reg                 <= count_after_pop;
                missing_nonzero_reg       <= (count_after_pop != '0);
                hold_nonzero_reg          <= (hold_count_after_pop != '0);
                recovery_active_reg       <= ((count_after_pop != '0) || (hold_count_after_pop != '0)) && !feed_unhealthy;
            end

            if (pop_hold_recovered) begin
                hold_valid_table[hold_head_ptr] <= 1'b0;
                hold_head_ptr                   <= wrap_add(hold_head_ptr, 1);
                hold_count_reg                  <= hold_count_after_pop;
                missing_nonzero_reg             <= (count_after_pop != '0);
                hold_nonzero_reg                <= (hold_count_after_pop != '0);
                recovery_active_reg             <= ((count_after_pop != '0) || (hold_count_after_pop != '0)) && !feed_unhealthy;
            end

            if (cmd_gap_range_valid) begin
                if (cmd_gap_too_large
                 || (count_after_pop + cmd_gap_len_sat) > RECOVERY_DEPTH
                 || (cmd_gap_event && hold_count_after_pop >= RECOVERY_DEPTH)) begin
                    feed_unhealthy <= 1'b1;
                    event_stage_valid <= 1'b0;
                    gap_stage_valid   <= 1'b0;
                    cmd_event_valid        <= 1'b0;
                    cmd_gap_range_valid    <= 1'b0;
                    cmd_missing_match_mask <= '0;
                    recovered_event_valid_reg        <= 1'b0;
                    recovered_event_reg              <= '0;
                    recovered_event_from_missing_reg <= 1'b0;
                    pop_missing_recovered_reg       <= 1'b0;
                    pop_hold_recovered_reg          <= 1'b0;
                    clear_tables();
                end else begin
                    for (int i = 0; i < RECOVERY_DEPTH; i++) begin
                        if (i < cmd_gap_len_sat) begin
                            seq_table[wrap_add(tail_ptr, i)]       <= cmd_gap_start_seq + 64'(i);
                            valid_table[wrap_add(tail_ptr, i)]     <= 1'b1;
                            recovered_table[wrap_add(tail_ptr, i)] <= 1'b0;
                            request_table[wrap_add(tail_ptr, i)]   <= 1'b0;
                        end
                    end

                    tail_ptr  <= wrap_add(tail_ptr, int'(cmd_gap_len_sat));
                    count_reg <= count_after_pop + cmd_gap_len_sat;
                    missing_nonzero_reg <= ((count_after_pop + cmd_gap_len_sat) != '0);

                    if (cmd_gap_event) begin
                        hold_event_table[hold_tail_ptr] <= recovered_event_copy(cmd_event);
                        hold_valid_table[hold_tail_ptr] <= 1'b1;
                        hold_tail_ptr                   <= wrap_add(hold_tail_ptr, 1);
                        hold_count_reg                  <= hold_count_after_pop + {{RECOVERY_INDEX_W{1'b0}}, 1'b1};
                        hold_nonzero_reg                <= 1'b1;
                        recovery_active_reg             <= 1'b1;
                    end else begin
                        hold_nonzero_reg                <= (hold_count_after_pop != '0);
                        recovery_active_reg             <= ((count_after_pop + cmd_gap_len_sat) != '0)
                                                        || (hold_count_after_pop != '0);
                    end
                end
            end
        end
    end
end

endmodule

`default_nettype wire

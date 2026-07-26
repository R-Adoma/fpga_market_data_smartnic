`timescale 1ns/1ps

package mvp_types_pkg;

typedef struct packed {
    logic        frame_start;
    logic        frame_complete;
    logic        in_frame;
    logic [15:0] frame_length;
    logic [31:0] ingress_ts;
    logic        mac_error;
} ingress_meta_t;

typedef struct packed {
    logic        meta_valid;
    logic        meta_parse_error;
    logic        meta_eth_is_ipv4;
    logic        meta_ip_is_udp;
    logic [47:0] meta_dst_mac;
    logic [47:0] meta_src_mac;
    logic [15:0] meta_eth_type;
    logic [15:0] meta_frame_length;
    logic [31:0] meta_src_ip;
    logic [31:0] meta_dst_ip;
    logic [15:0] meta_src_port;
    logic [15:0] meta_dst_port;
    logic [15:0] meta_udp_length;
    logic        meta_rule_match;
    logic [7:0]  meta_rule_id;
    logic        meta_drop;
    logic [31:0] meta_ingress_ts;
} packet_meta_t;

typedef struct packed {
    logic        meta_valid;
    logic        meta_parse_error;
    logic        meta_heartbeat;
    logic        meta_end_session;
    logic [79:0] meta_session;
    logic [63:0] meta_first_seq;
    logic [63:0] meta_next_seq;
    logic [15:0] meta_msg_count;
    logic [15:0] meta_messages_emitted;
} mold_packet_meta_t;

typedef struct packed {
    logic        meta_valid;
    logic [79:0] meta_session;
    logic [63:0] meta_msg_seq;
    logic [15:0] meta_msg_index;
    logic [15:0] meta_msg_length;
} mold_msg_meta_t;

typedef struct packed {
    logic        event_valid;
    logic        parse_error;
    logic        unsupported;

    logic [7:0]  msg_type;
    logic [63:0] msg_seq;
    logic [15:0] msg_index;
    logic [15:0] msg_length;

    logic [15:0] stock_locate;
    logic [15:0] tracking_number;
    logic [47:0] timestamp;

    logic [7:0]  event_code;
    logic [63:0] order_ref;
    logic [63:0] new_order_ref;
    logic [7:0]  side;
    logic [31:0] shares;
    logic [63:0] stock;
    logic [31:0] price;
    logic [31:0] executed_shares;
} itch_event_meta_t;

typedef enum logic [3:0] {
    RX_STATUS_OK             = 4'd0,
    RX_STATUS_GAP            = 4'd1,
    RX_STATUS_DUPLICATE      = 4'd2,
    RX_STATUS_PARSE_ERROR    = 4'd3,
    RX_STATUS_SESSION_CHANGE = 4'd4,
    RX_STATUS_UNHEALTHY      = 4'd5,
    RX_STATUS_OVERFLOW       = 4'd6
} rx_status_code_t;

typedef struct packed {
    itch_event_meta_t itch_event;
    logic             feed_healthy;
    rx_status_code_t  rx_status;
    logic [63:0]      expected_next_seq;
} decision_event_t;

typedef struct packed {
    logic        valid;
    logic [15:0] symbol_id;

    logic [31:0] bid_live_shares;
    logic [31:0] ask_live_shares;

    logic [31:0] bid_added_shares;
    logic [31:0] ask_added_shares;

    logic [31:0] bid_cancelled_shares;
    logic [31:0] ask_cancelled_shares;

    logic [31:0] bid_executed_shares;
    logic [31:0] ask_executed_shares;

    logic [31:0] last_price;
    logic [31:0] last_event_ts;

    logic [15:0] event_count;
    logic        stale;
} symbol_state_t;

typedef struct packed {
    logic [15:0] symbol_id;
    logic [7:0]  msg_type;
    logic [7:0]  side;
    logic [31:0] shares;
    logic [31:0] price;
    logic [31:0] timestamp;
    logic        stale;
} symbol_update_t;

typedef struct packed {
    logic        enabled;
    logic [31:0] max_bid_live_shares;
    logic [31:0] max_ask_live_shares;
    logic [31:0] max_bid_cancelled_shares;
    logic [31:0] max_ask_cancelled_shares;
    logic [31:0] max_bid_executed_shares;
    logic [31:0] max_ask_executed_shares;
    logic [31:0] max_abs_imbalance;
    logic [31:0] stale_timeout_cycles;
} rule_config_t;

typedef enum logic [7:0] {
    RULE_CFG_FIELD_ENABLED           = 8'd0,
    RULE_CFG_FIELD_MAX_BID_LIVE      = 8'd1,
    RULE_CFG_FIELD_MAX_ASK_LIVE      = 8'd2,
    RULE_CFG_FIELD_MAX_BID_CANCELLED = 8'd3,
    RULE_CFG_FIELD_MAX_ASK_CANCELLED = 8'd4,
    RULE_CFG_FIELD_MAX_BID_EXECUTED  = 8'd5,
    RULE_CFG_FIELD_MAX_ASK_EXECUTED  = 8'd6,
    RULE_CFG_FIELD_MAX_ABS_IMBALANCE = 8'd7,
    RULE_CFG_FIELD_STALE_TIMEOUT     = 8'd8
} rule_config_field_t;

typedef enum logic [7:0] {
    CONFIG_OPCODE_RULE_FIELD_WRITE = 8'h01
} config_opcode_t;

typedef enum logic [7:0] {
    CONFIG_ERROR_NONE       = 8'd0,
    CONFIG_ERROR_SHORT      = 8'd1,
    CONFIG_ERROR_MAGIC      = 8'd2,
    CONFIG_ERROR_VERSION    = 8'd3,
    CONFIG_ERROR_OPCODE     = 8'd4,
    CONFIG_ERROR_INDEX      = 8'd5,
    CONFIG_ERROR_FIELD      = 8'd6,
    CONFIG_ERROR_AXIS_TUSER = 8'd7
} config_error_t;

typedef enum logic [1:0] {
    RULE_ACTION_NO_ACTION  = 2'd0,
    RULE_ACTION_ALERT      = 2'd1,
    RULE_ACTION_RISK_BLOCK = 2'd2
} rule_action_t;

typedef enum logic [7:0] {
    RULE_REASON_NONE           = 8'h00,
    RULE_REASON_DISABLED       = 8'h01,
    RULE_REASON_STALE          = 8'h02,
    RULE_REASON_BID_SIZE       = 8'h03,
    RULE_REASON_ASK_SIZE       = 8'h04,
    RULE_REASON_CANCEL_SIZE    = 8'h05,
    RULE_REASON_EXEC_SIZE      = 8'h06,
    RULE_REASON_IMBALANCE      = 8'h07,
    RULE_REASON_FEED_UNHEALTHY = 8'h08
} rule_reason_t;

typedef struct packed {
    logic         valid;
    rule_action_t action;
    rule_reason_t reason;
} rule_result_t;

typedef struct packed {
    logic [1:0]             index;
    rule_config_field_t     field;
    logic [31:0]            value;
} rule_config_write_t;

typedef enum logic [2:0] {
    CTRL_ACTION_NONE             = 3'd0,
    CTRL_ACTION_ALERT            = 3'd1,
    CTRL_ACTION_RISK_BLOCK       = 3'd2,
    CTRL_ACTION_RECOVERY_REQUEST = 3'd3,
    CTRL_ACTION_STATE_RESET      = 3'd4
} controller_action_t;

typedef enum logic [7:0] {
    CTRL_REASON_NONE             = 8'h00,
    CTRL_REASON_RULE_ALERT       = 8'h01,
    CTRL_REASON_RULE_RISK_BLOCK  = 8'h02,
    CTRL_REASON_GAP              = 8'h03,
    CTRL_REASON_DUPLICATE        = 8'h04,
    CTRL_REASON_PARSE_ERROR      = 8'h05,
    CTRL_REASON_SESSION_CHANGE   = 8'h06,
    CTRL_REASON_UNHEALTHY        = 8'h07,
    CTRL_REASON_OVERFLOW         = 8'h08,
    CTRL_REASON_UNSUPPORTED      = 8'h09,
    CTRL_REASON_UNWATCHED        = 8'h0A,
    CTRL_REASON_CACHE_MISS       = 8'h0B,
    CTRL_REASON_RECOVERY_REQUEST = 8'h0C
} controller_reason_t;

typedef struct packed {
    logic               valid;
    controller_action_t action;
    controller_reason_t reason;
    rule_reason_t       rule_reason;
    logic [15:0]        symbol_id;
    logic [63:0]        msg_seq;
    logic [63:0]        order_ref;
    logic [31:0]        price;
    logic [31:0]        shares;
    logic [31:0]        timestamp;
} controller_tx_action_t;

typedef struct packed {
    logic        order_valid;
    logic        order_decode_error;

    logic [7:0]  message_type;
    logic [7:0]  side;
    logic [15:0] symbol_id;
    logic [31:0] qty;
    logic [31:0] price;
    logic [15:0] account_id;
    logic [31:0] order_id;

    logic [31:0] ingress_ts;
    logic [15:0] udp_dst_port;
} order_meta_t;

typedef enum logic [7:0] {
    DEC_REASON_ACCEPT             = 8'h00,
    DEC_REASON_PIPELINE_DISABLED  = 8'h01,
    DEC_REASON_PACKET_ERROR       = 8'h02,
    DEC_REASON_NOT_ORDER_PORT     = 8'h03,
    DEC_REASON_DECODE_ERROR       = 8'h04,
    DEC_REASON_UNSUPPORTED_MSG    = 8'h05,
    DEC_REASON_BAD_SIDE           = 8'h06,
    DEC_REASON_SYMBOL_DISABLED    = 8'h07,
    DEC_REASON_QTY_LIMIT          = 8'h08,
    DEC_REASON_PRICE_LOW          = 8'h09,
    DEC_REASON_PRICE_HIGH         = 8'h0A,
    DEC_REASON_NOTIONAL_LIMIT     = 8'h0B
} decision_reason_t;

typedef struct packed {
    logic              decision_valid;
    logic              accept;
    decision_reason_t  reason;

    logic [31:0]       order_id;
    logic [15:0]       symbol_id;
    logic [31:0]       qty;
    logic [31:0]       price;

    logic [31:0]       decision_ts;
    logic [31:0]       latency_cycles;
} decision_meta_t;



endpackage

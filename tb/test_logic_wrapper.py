import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ReadOnly, RisingEdge, Timer


META_FIELDS = [
    ("meta_valid", 1),
    ("meta_parse_error", 1),
    ("meta_eth_is_ipv4", 1),
    ("meta_ip_is_udp", 1),
    ("meta_dst_mac", 48),
    ("meta_src_mac", 48),
    ("meta_eth_type", 16),
    ("meta_frame_length", 16),
    ("meta_src_ip", 32),
    ("meta_dst_ip", 32),
    ("meta_src_port", 16),
    ("meta_dst_port", 16),
    ("meta_udp_length", 16),
    ("meta_rule_match", 1),
    ("meta_rule_id", 8),
    ("meta_drop", 1),
    ("meta_ingress_ts", 32),
]


def decode_packet_meta(dut):
    value = int(dut.packet_meta_out.value)
    shift = sum(width for _, width in META_FIELDS)
    meta = {}

    for name, width in META_FIELDS:
        shift -= width
        meta[name] = (value >> shift) & ((1 << width) - 1)

    return meta


def common_itch_header(msg_type, *, stock_locate=0x1234, tracking=0x5678, timestamp=0x010203040506):
    data = bytearray()
    data.append(ord(msg_type))
    data += stock_locate.to_bytes(2, "big")
    data += tracking.to_bytes(2, "big")
    data += timestamp.to_bytes(6, "big")
    return data


def itch_add_order():
    data = common_itch_header("A")
    data += (0x1122334455667788).to_bytes(8, "big")
    data += b"B"
    data += (1000).to_bytes(4, "big")
    data += b"AAPL    "
    data += (1234500).to_bytes(4, "big")
    return bytes(data)


def mold_payload(*, session=b"SMARTNIC01", seq=1, messages=None):
    messages = [] if messages is None else messages
    payload = bytearray()
    payload += session[:10].ljust(10, b" ")
    payload += seq.to_bytes(8, "big")
    payload += len(messages).to_bytes(2, "big")
    for message in messages:
        payload += len(message).to_bytes(2, "big")
        payload += message
    return bytes(payload)


def config_payload(index, field, value):
    return bytes(
        [
            ord("S"),
            ord("C"),
            1,
            1,
            index & 0xFF,
            field & 0xFF,
            (value >> 24) & 0xFF,
            (value >> 16) & 0xFF,
            (value >> 8) & 0xFF,
            value & 0xFF,
        ]
    )


def make_udp_frame(*, dst_port=9000, udp_payload=None):
    if udp_payload is None:
        udp_payload = bytes(18)

    frame = bytearray(max(60, 42 + len(udp_payload)))
    frame[0:6] = bytes.fromhex("020000000001")
    frame[6:12] = bytes.fromhex("deadbeeffeed")
    frame[12:14] = bytes.fromhex("0800")
    frame[14] = 0x45
    frame[16:18] = (20 + 8 + len(udp_payload)).to_bytes(2, "big")
    frame[23] = 0x11
    frame[26:30] = bytes.fromhex("c0a80201")
    frame[30:34] = bytes.fromhex("c0a80263")
    frame[34:36] = (1234).to_bytes(2, "big")
    frame[36:38] = dst_port.to_bytes(2, "big")
    frame[38:40] = (8 + len(udp_payload)).to_bytes(2, "big")
    frame[42:42 + len(udp_payload)] = udp_payload
    return bytes(frame)


def make_arp_frame():
    frame = bytearray(60)
    frame[0:6] = bytes.fromhex("ffffffffffff")
    frame[6:12] = bytes.fromhex("deadbeeffeed")
    frame[12:14] = bytes.fromhex("0806")
    frame[14:] = bytes(range(46))
    return bytes(frame)


async def leave_read_only():
    await Timer(1, unit="ps")


async def reset_dut(dut):
    dut.logic_rst.value = 1
    dut.rx_overflow.value = 0
    dut.s_axis_rx_tdata.value = 0
    dut.s_axis_rx_tkeep.value = 1
    dut.s_axis_rx_tvalid.value = 0
    dut.s_axis_rx_tlast.value = 0
    dut.s_axis_rx_tuser.value = 0
    dut.m_axis_tx_tready.value = 1
    dut.cfg_wr_ready.value = 1

    for _ in range(3):
        await RisingEdge(dut.logic_clk)

    dut.logic_rst.value = 0
    await RisingEdge(dut.logic_clk)


async def send_frame(dut, frame, *, tuser_error_index=None):
    first_ts = None

    for index, byte in enumerate(frame):
        dut.s_axis_rx_tdata.value = byte
        dut.s_axis_rx_tkeep.value = 1
        dut.s_axis_rx_tvalid.value = 1
        dut.s_axis_rx_tlast.value = int(index == len(frame) - 1)
        dut.s_axis_rx_tuser.value = int(index == tuser_error_index)

        await Timer(1, unit="ns")
        await ReadOnly()
        if index == 0:
            first_ts = int(dut.ts_counter.value)
        assert int(dut.m_axis_tx_tdata.value) == byte
        assert int(dut.m_axis_tx_tvalid.value) == 1
        assert int(dut.m_axis_tx_tlast.value) == int(index == len(frame) - 1)
        await RisingEdge(dut.logic_clk)
        await leave_read_only()

    dut.s_axis_rx_tvalid.value = 0
    dut.s_axis_rx_tlast.value = 0
    dut.s_axis_rx_tuser.value = 0
    await ReadOnly()
    return first_ts, decode_packet_meta(dut)


async def send_frame_with_stalls(dut, frame, ready_pattern):
    tx_bytes = []
    tx_last = []
    first_ts = None
    index = 0
    cycle = 0

    while index < len(frame) or len(tx_bytes) < len(frame):
        dut.m_axis_tx_tready.value = ready_pattern[cycle % len(ready_pattern)]

        if index < len(frame):
            dut.s_axis_rx_tdata.value = frame[index]
            dut.s_axis_rx_tkeep.value = 1
            dut.s_axis_rx_tvalid.value = 1
            dut.s_axis_rx_tlast.value = int(index == len(frame) - 1)
            dut.s_axis_rx_tuser.value = 0
        else:
            dut.s_axis_rx_tdata.value = 0
            dut.s_axis_rx_tkeep.value = 1
            dut.s_axis_rx_tvalid.value = 0
            dut.s_axis_rx_tlast.value = 0
            dut.s_axis_rx_tuser.value = 0

        await ReadOnly()

        input_fire = (
            index < len(frame)
            and int(dut.s_axis_rx_tvalid.value)
            and int(dut.s_axis_rx_tready.value)
        )
        output_fire = int(dut.m_axis_tx_tvalid.value) and int(dut.m_axis_tx_tready.value)

        if input_fire and index == 0:
            first_ts = int(dut.ts_counter.value)
        if output_fire:
            tx_bytes.append(int(dut.m_axis_tx_tdata.value))
            tx_last.append(int(dut.m_axis_tx_tlast.value))

        await RisingEdge(dut.logic_clk)
        await leave_read_only()

        if input_fire:
            index += 1
        cycle += 1

    dut.s_axis_rx_tvalid.value = 0
    dut.s_axis_rx_tlast.value = 0
    dut.s_axis_rx_tuser.value = 0
    dut.m_axis_tx_tready.value = 1
    await RisingEdge(dut.logic_clk)

    return first_ts, bytes(tx_bytes), tx_last, decode_packet_meta(dut)


async def monitor_decision_events(dut, cycles):
    valid_cycles = []
    for cycle in range(cycles):
        await RisingEdge(dut.logic_clk)
        if int(dut.decision_event_valid.value):
            valid_cycles.append(cycle)
    return valid_cycles


async def monitor_config_writes(dut, cycles):
    writes = []
    for cycle in range(cycles):
        await RisingEdge(dut.logic_clk)
        await Timer(1, unit="ns")
        if int(dut.cfg_wr_valid.value):
            writes.append(
                {
                    "cycle": cycle,
                    "index": int(dut.cfg_wr_index.value),
                    "field": int(dut.cfg_wr_field.value),
                    "value": int(dut.cfg_wr_value.value),
                }
            )
    return writes


@cocotb.test()
async def parses_normalized_ipv4_udp_frame_without_changing_stream(dut):
    cocotb.start_soon(Clock(dut.logic_clk, 5, unit="ns").start())
    await reset_dut(dut)

    frame = make_udp_frame()
    first_ts, meta = await send_frame(dut, frame)

    assert meta["meta_valid"] == 1
    assert meta["meta_parse_error"] == 0
    assert meta["meta_dst_mac"] == 0x020000000001
    assert meta["meta_src_mac"] == 0xDEADBEEFFEED
    assert meta["meta_eth_type"] == 0x0800
    assert meta["meta_frame_length"] == len(frame)
    assert meta["meta_src_ip"] == 0xC0A80201
    assert meta["meta_dst_ip"] == 0xC0A80263
    assert meta["meta_src_port"] == 1234
    assert meta["meta_dst_port"] == 9000
    assert meta["meta_udp_length"] == 26
    assert meta["meta_ingress_ts"] == first_ts


@cocotb.test()
async def propagates_normalized_mac_error_to_final_metadata(dut):
    cocotb.start_soon(Clock(dut.logic_clk, 5, unit="ns").start())
    await reset_dut(dut)

    frame = make_udp_frame()
    _, meta = await send_frame(dut, frame, tuser_error_index=len(frame) // 2)

    assert meta["meta_valid"] == 1
    assert meta["meta_parse_error"] == 1


@cocotb.test()
async def full_rx_passthrough_survives_downstream_stalls(dut):
    cocotb.start_soon(Clock(dut.logic_clk, 5, unit="ns").start())
    await reset_dut(dut)

    frame = make_udp_frame()
    first_ts, tx_frame, tx_last, meta = await send_frame_with_stalls(
        dut,
        frame,
        ready_pattern=[1, 1, 0, 1, 0, 1, 1],
    )

    assert tx_frame == frame
    assert tx_last.count(1) == 1
    assert tx_last[-1] == 1

    assert meta["meta_valid"] == 1
    assert meta["meta_parse_error"] == 0
    assert meta["meta_eth_is_ipv4"] == 1
    assert meta["meta_ip_is_udp"] == 1
    assert meta["meta_dst_port"] == 9000
    assert meta["meta_ingress_ts"] == first_ts


@cocotb.test()
async def full_rx_marks_non_ipv4_udp_as_unsupported_metadata(dut):
    cocotb.start_soon(Clock(dut.logic_clk, 5, unit="ns").start())
    await reset_dut(dut)

    frame = make_arp_frame()
    _, tx_frame, tx_last, meta = await send_frame_with_stalls(
        dut,
        frame,
        ready_pattern=[1],
    )

    assert tx_frame == frame
    assert tx_last.count(1) == 1
    assert tx_last[-1] == 1

    assert meta["meta_valid"] == 1
    assert meta["meta_parse_error"] == 0
    assert meta["meta_eth_type"] == 0x0806
    assert meta["meta_eth_is_ipv4"] == 0
    assert meta["meta_ip_is_udp"] == 0


@cocotb.test()
async def feed_admission_allows_only_configured_udp_port_to_decision_path(dut):
    cocotb.start_soon(Clock(dut.logic_clk, 5, unit="ns").start())
    await reset_dut(dut)

    payload = mold_payload(messages=[itch_add_order()])

    rejected = make_udp_frame(dst_port=9001, udp_payload=payload)
    mon = cocotb.start_soon(monitor_decision_events(dut, 300))
    _, rejected_meta = await send_frame(dut, rejected)
    rejected_events = await mon

    assert rejected_meta["meta_dst_port"] == 9001
    assert rejected_events == []

    accepted = make_udp_frame(dst_port=9000, udp_payload=payload)
    mon = cocotb.start_soon(monitor_decision_events(dut, 300))
    _, accepted_meta = await send_frame(dut, accepted)
    accepted_events = await mon

    assert accepted_meta["meta_dst_port"] == 9000
    assert accepted_events != []


@cocotb.test()
async def config_udp_port_emits_rule_field_write_without_decision_event(dut):
    cocotb.start_soon(Clock(dut.logic_clk, 5, unit="ns").start())
    await reset_dut(dut)

    frame = make_udp_frame(
        dst_port=9001,
        udp_payload=config_payload(index=2, field=7, value=0x12345678),
    )

    cfg_mon = cocotb.start_soon(monitor_config_writes(dut, 160))
    event_mon = cocotb.start_soon(monitor_decision_events(dut, 160))
    _, meta = await send_frame(dut, frame)
    writes = await cfg_mon
    events = await event_mon

    assert meta["meta_dst_port"] == 9001
    assert len(writes) == 1
    assert writes[0]["index"] == 2
    assert writes[0]["field"] == 7
    assert writes[0]["value"] == 0x12345678
    assert events == []
    assert int(dut.cfg_error_valid.value) == 0

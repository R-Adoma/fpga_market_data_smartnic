import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge


PACKET_META_FIELDS = [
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

MOLD_PACKET_META_FIELDS = [
    ("meta_valid", 1),
    ("meta_parse_error", 1),
    ("meta_heartbeat", 1),
    ("meta_end_session", 1),
    ("meta_session", 80),
    ("meta_first_seq", 64),
    ("meta_next_seq", 64),
    ("meta_msg_count", 16),
    ("meta_messages_emitted", 16),
]

ITCH_EVENT_FIELDS = [
    ("event_valid", 1),
    ("parse_error", 1),
    ("unsupported", 1),
    ("msg_type", 8),
    ("msg_seq", 64),
    ("msg_index", 16),
    ("msg_length", 16),
    ("stock_locate", 16),
    ("tracking_number", 16),
    ("timestamp", 48),
    ("event_code", 8),
    ("order_ref", 64),
    ("new_order_ref", 64),
    ("side", 8),
    ("shares", 32),
    ("stock", 64),
    ("price", 32),
    ("executed_shares", 32),
]


def _encode(fields, values):
    value = 0
    for name, width in fields:
        value = (value << width) | (int(values.get(name, 0)) & ((1 << width) - 1))
    return value


def _decode(value, fields):
    value = int(value)
    shift = sum(width for _, width in fields)
    decoded = {}
    for name, width in fields:
        shift -= width
        decoded[name] = (value >> shift) & ((1 << width) - 1)
    return decoded


def encode_packet_meta(*, udp_payload_len, parse_error=False, is_udp=True):
    return _encode(
        PACKET_META_FIELDS,
        {
            "meta_parse_error": int(parse_error),
            "meta_eth_is_ipv4": 1,
            "meta_ip_is_udp": int(is_udp),
            "meta_eth_type": 0x0800,
            "meta_frame_length": 42 + udp_payload_len,
            "meta_udp_length": udp_payload_len + 8,
        },
    )


def decode_mold_packet_meta(dut):
    return _decode(dut.mold_packet_meta_out.value, MOLD_PACKET_META_FIELDS)


def decode_itch_event(dut):
    return _decode(dut.itch_event_meta_out.value, ITCH_EVENT_FIELDS)


def common_header(msg_type, *, stock_locate=0x1234, tracking=0x5678, timestamp=0x010203040506):
    data = bytearray()
    data.append(ord(msg_type))
    data += stock_locate.to_bytes(2, "big")
    data += tracking.to_bytes(2, "big")
    data += timestamp.to_bytes(6, "big")
    return data


def add_order(symbol=b"AAPL    ", price=1234500, shares=1000):
    data = common_header("A")
    data += (0x1122334455667788).to_bytes(8, "big")
    data += b"B"
    data += shares.to_bytes(4, "big")
    data += symbol
    data += price.to_bytes(4, "big")
    return bytes(data)


def cancel_message(shares=25):
    data = common_header("X")
    data += (0x1111222233334444).to_bytes(8, "big")
    data += shares.to_bytes(4, "big")
    return bytes(data)


def make_mold_payload(session=b"INTEG00001", seq=100, messages=None, count=None):
    messages = [] if messages is None else messages
    if count is None:
        count = len(messages)

    payload = bytearray()
    payload += session
    payload += int(seq).to_bytes(8, "big")
    payload += int(count).to_bytes(2, "big")
    for message in messages:
        payload += len(message).to_bytes(2, "big")
        payload += message
    return bytes(payload)


def make_frame(udp_payload):
    return bytes([0xAA] * 42) + udp_payload


async def reset_dut(dut):
    dut.rst.value = 1
    dut.s_axis_tdata.value = 0
    dut.s_axis_tvalid.value = 0
    dut.s_axis_tlast.value = 0
    dut.s_axis_tuser.value = 0
    dut.packet_meta_in.value = encode_packet_meta(udp_payload_len=0)
    for _ in range(3):
        await RisingEdge(dut.clk)
    dut.rst.value = 0
    await RisingEdge(dut.clk)


async def send_frame(dut, frame, *, tuser_last=0):
    for i, byte in enumerate(frame):
        dut.s_axis_tdata.value = byte
        dut.s_axis_tvalid.value = 1
        dut.s_axis_tlast.value = int(i == len(frame) - 1)
        dut.s_axis_tuser.value = int(tuser_last and i == len(frame) - 1)
        while True:
            await RisingEdge(dut.clk)
            if int(dut.s_axis_tready.value):
                break
    dut.s_axis_tvalid.value = 0
    dut.s_axis_tlast.value = 0
    dut.s_axis_tuser.value = 0


async def monitor(dut, cycles):
    events = []
    mold_packets = []
    for _ in range(cycles):
        await RisingEdge(dut.clk)
        event = decode_itch_event(dut)
        if event["event_valid"]:
            events.append(event)
        packet = decode_mold_packet_meta(dut)
        if packet["meta_valid"]:
            mold_packets.append(packet)
    return events, mold_packets


@cocotb.test()
async def full_frame_to_two_itch_events(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    session = b"INTEG00001"
    messages = [add_order(), cancel_message()]
    mold_payload = make_mold_payload(session=session, seq=700, messages=messages)
    frame = make_frame(mold_payload)
    dut.packet_meta_in.value = encode_packet_meta(udp_payload_len=len(mold_payload))

    mon = cocotb.start_soon(monitor(dut, 400))
    await send_frame(dut, frame)
    events, mold_packets = await mon

    assert len(events) == 2
    assert events[0]["parse_error"] == 0
    assert events[0]["msg_type"] == ord("A")
    assert events[0]["msg_seq"] == 700
    assert events[0]["msg_index"] == 0
    assert events[0]["shares"] == 1000
    assert events[0]["stock"] == int.from_bytes(b"AAPL    ", "big")
    assert events[0]["price"] == 1234500

    assert events[1]["parse_error"] == 0
    assert events[1]["msg_type"] == ord("X")
    assert events[1]["msg_seq"] == 701
    assert events[1]["msg_index"] == 1
    assert events[1]["shares"] == 25

    assert len(mold_packets) == 1
    assert mold_packets[0]["meta_parse_error"] == 0
    assert mold_packets[0]["meta_session"] == int.from_bytes(session, "big")
    assert mold_packets[0]["meta_first_seq"] == 700
    assert mold_packets[0]["meta_next_seq"] == 702
    assert mold_packets[0]["meta_msg_count"] == 2
    assert mold_packets[0]["meta_messages_emitted"] == 2


@cocotb.test()
async def heartbeat_produces_no_itch_event(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    mold_payload = make_mold_payload(session=b"HEART00001", seq=99, messages=[], count=0)
    frame = make_frame(mold_payload)
    dut.packet_meta_in.value = encode_packet_meta(udp_payload_len=len(mold_payload))

    mon = cocotb.start_soon(monitor(dut, 160))
    await send_frame(dut, frame)
    events, mold_packets = await mon

    assert events == []
    assert len(mold_packets) == 1
    assert mold_packets[0]["meta_parse_error"] == 0
    assert mold_packets[0]["meta_heartbeat"] == 1
    assert mold_packets[0]["meta_next_seq"] == 99


@cocotb.test()
async def malformed_mold_propagates_to_bad_itch_event(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    header = make_mold_payload(session=b"TRUNC00001", seq=123, messages=[], count=1)
    mold_payload = header + (36).to_bytes(2, "big") + add_order()[:8]
    frame = make_frame(mold_payload)
    dut.packet_meta_in.value = encode_packet_meta(udp_payload_len=len(mold_payload))

    mon = cocotb.start_soon(monitor(dut, 220))
    await send_frame(dut, frame)
    events, mold_packets = await mon

    assert len(events) == 1
    assert events[0]["parse_error"] == 1
    assert len(mold_packets) == 1
    assert mold_packets[0]["meta_parse_error"] == 1

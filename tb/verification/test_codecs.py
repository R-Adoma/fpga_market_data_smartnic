from ipaddress import IPv4Address

import pytest

from .codecs import (
    CodecError,
    decode_ethernet,
    decode_itch,
    decode_mold,
    decode_tx_action,
    encode_ethernet,
    encode_itch,
    encode_mold,
    ipv4_header_checksum,
)
from .transactions import (
    AddOrder,
    ControllerAction,
    ControllerReason,
    EthernetFrame,
    IPv4Packet,
    MoldUDP64Packet,
    OrderCancel,
    OrderDelete,
    RuleReason,
    Side,
    UDPPacket,
)


def make_add(**overrides):
    values = dict(
        stock_locate=0x1234,
        tracking_number=0x5678,
        timestamp=0x010203040506,
        order_ref=0x1122334455667788,
        side=Side.BUY,
        shares=100,
        stock=b"AAPL    ",
        price=1_234_500,
    )
    values.update(overrides)
    return AddOrder(**values)


def test_add_order_matches_independent_known_byte_vector():
    expected = bytes.fromhex(
        "41 1234 5678 010203040506 1122334455667788 42 00000064 "
        "4141504c20202020 0012d644"
    )
    assert len(expected) == 36
    assert encode_itch(make_add()) == expected
    assert decode_itch(expected) == make_add()


def test_mold_encodes_and_decodes_multiple_messages_in_order():
    packet = MoldUDP64Packet(
        session=b"SMARTNIC01",
        sequence=500,
        messages=(
            make_add(order_ref=1),
            OrderCancel(order_ref=1, cancelled_shares=25),
            OrderDelete(order_ref=1),
        ),
    )
    raw = encode_mold(packet)

    assert raw[:10] == b"SMARTNIC01"
    assert int.from_bytes(raw[10:18], "big") == 500
    assert int.from_bytes(raw[18:20], "big") == 3
    assert decode_mold(raw) == packet
    assert packet.next_sequence == 503


def test_full_nested_market_frame_round_trip_and_lengths():
    mold = MoldUDP64Packet(session=b"SMARTNIC01", sequence=10, messages=(make_add(),))
    frame = EthernetFrame(
        destination=bytes.fromhex("020000000001"),
        source=bytes.fromhex("deadbeeffeed"),
        ether_type=0x0800,
        payload=IPv4Packet(
            source=IPv4Address("192.168.2.1"),
            destination=IPv4Address("192.168.2.99"),
            payload=UDPPacket(source_port=1234, destination_port=9000, payload=mold),
        ),
    )
    raw = encode_ethernet(frame)
    decoded = decode_ethernet(raw)

    assert len(raw) == 100  # 14 + 20 + 8 + 20 + 2 + 36
    assert decoded.payload.payload.payload == mold
    assert int.from_bytes(raw[16:18], "big") == 86  # IPv4 total length
    assert int.from_bytes(raw[38:40], "big") == 66  # UDP length
    assert ipv4_header_checksum(raw[14:34]) == 0


def test_ethernet_padding_is_outside_ip_and_udp_lengths():
    frame = EthernetFrame(
        destination=b"\x00" * 6,
        source=b"\x01" * 6,
        ether_type=0x0800,
        payload=IPv4Packet(
            source=IPv4Address("1.2.3.4"),
            destination=IPv4Address("5.6.7.8"),
            payload=UDPPacket(source_port=1, destination_port=2, payload=b""),
        ),
    )
    raw = encode_ethernet(frame)
    assert len(raw) == 60
    assert int.from_bytes(raw[16:18], "big") == 28
    assert int.from_bytes(raw[38:40], "big") == 8
    assert decode_ethernet(raw).payload.payload.payload == b""


def test_decode_tx_action_maps_wire_fields_to_logical_transaction():
    raw = bytearray(60)
    raw[14:19] = b"SMNIC"
    raw[19] = 2
    raw[20] = ControllerAction.ALERT
    raw[21] = ControllerReason.RULE_ALERT
    raw[22] = RuleReason.BID_SIZE
    raw[23] = 1
    raw[24:26] = (7).to_bytes(2, "big")
    raw[26:34] = (123).to_bytes(8, "big")
    raw[34:42] = (0x1122).to_bytes(8, "big")
    raw[42:46] = (45).to_bytes(4, "big")
    raw[46:50] = (67).to_bytes(4, "big")
    raw[50:54] = (89).to_bytes(4, "big")

    action = decode_tx_action(bytes(raw))
    assert action.action is ControllerAction.ALERT
    assert action.reason is ControllerReason.RULE_ALERT
    assert action.message_sequence == 123
    assert action.order_ref == 0x1122


def test_truncated_mold_message_is_rejected_with_context():
    raw = encode_mold(MoldUDP64Packet(session=b"SMARTNIC01", sequence=1, messages=(make_add(),)))
    with pytest.raises(CodecError, match="message 0 is truncated"):
        decode_mold(raw[:-1])

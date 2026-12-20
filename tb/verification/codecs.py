"""Binary codecs for SmartNIC verification transactions.

The functions in this module translate protocol meaning into bytes and back.
They contain no cocotb timing and no expected-DUT-behaviour logic.
"""

from __future__ import annotations

from ipaddress import IPv4Address

from .transactions import (
    AddOrder,
    AddOrderMPID,
    AxisFrame,
    ConfigWrite,
    ControllerAction,
    ControllerReason,
    EthernetFrame,
    IPv4Packet,
    ITCHMessage,
    MoldUDP64Packet,
    OrderCancel,
    OrderDelete,
    OrderExecuted,
    OrderExecutedWithPrice,
    RawITCHMessage,
    RuleConfigField,
    RuleReason,
    Side,
    SystemEvent,
    Transaction,
    TxAction,
    UDPPacket,
    UnsupportedReplace,
)


class CodecError(ValueError):
    """Raised when bytes cannot be decoded as the requested protocol."""


def _u(value: int, size: int) -> bytes:
    return value.to_bytes(size, "big")


def _need(data: bytes, size: int, protocol: str) -> None:
    if len(data) < size:
        raise CodecError(f"{protocol} requires {size} bytes, got {len(data)}")


def _common_itch(message: ITCHMessage) -> bytes:
    return (
        bytes([message.type_code])
        + _u(message.stock_locate, 2)
        + _u(message.tracking_number, 2)
        + _u(message.timestamp, 6)
    )


def encode_itch(message: ITCHMessage) -> bytes:
    """Encode one supported or intentionally raw ITCH message."""

    header = _common_itch(message)
    if isinstance(message, AddOrderMPID):
        return (
            header
            + _u(message.order_ref, 8)
            + bytes([message.side])
            + _u(message.shares, 4)
            + message.stock
            + _u(message.price, 4)
            + message.attribution
        )
    if isinstance(message, AddOrder):
        return (
            header
            + _u(message.order_ref, 8)
            + bytes([message.side])
            + _u(message.shares, 4)
            + message.stock
            + _u(message.price, 4)
        )
    if isinstance(message, OrderExecutedWithPrice):
        return (
            header
            + _u(message.order_ref, 8)
            + _u(message.executed_shares, 4)
            + _u(message.match_number, 8)
            + bytes([message.printable])
            + _u(message.execution_price, 4)
        )
    if isinstance(message, OrderExecuted):
        return (
            header
            + _u(message.order_ref, 8)
            + _u(message.executed_shares, 4)
            + _u(message.match_number, 8)
        )
    if isinstance(message, OrderCancel):
        return header + _u(message.order_ref, 8) + _u(message.cancelled_shares, 4)
    if isinstance(message, OrderDelete):
        return header + _u(message.order_ref, 8)
    if isinstance(message, UnsupportedReplace):
        return (
            header
            + _u(message.old_order_ref, 8)
            + _u(message.new_order_ref, 8)
            + _u(message.shares, 4)
            + _u(message.price, 4)
        )
    if isinstance(message, SystemEvent):
        return header + bytes([message.event_code])
    if isinstance(message, RawITCHMessage):
        return header + message.body
    raise TypeError(f"no ITCH encoder for {type(message).__name__}")


def decode_itch(data: bytes) -> ITCHMessage:
    """Decode exactly one ITCH message; unknown types become RawITCHMessage."""

    _need(data, 11, "ITCH header")
    common = {
        "stock_locate": int.from_bytes(data[1:3], "big"),
        "tracking_number": int.from_bytes(data[3:5], "big"),
        "timestamp": int.from_bytes(data[5:11], "big"),
    }
    msg_type = data[0]

    if msg_type == ord("S"):
        _need(data, 12, "ITCH System Event")
        return SystemEvent(event_code=data[11], **common)
    if msg_type in (ord("A"), ord("F")):
        expected = 40 if msg_type == ord("F") else 36
        if len(data) != expected:
            raise CodecError(f"ITCH {chr(msg_type)} must be {expected} bytes")
        values = dict(
            order_ref=int.from_bytes(data[11:19], "big"),
            side=Side(data[19]),
            shares=int.from_bytes(data[20:24], "big"),
            stock=data[24:32],
            price=int.from_bytes(data[32:36], "big"),
            **common,
        )
        return AddOrderMPID(attribution=data[36:40], **values) if msg_type == ord("F") else AddOrder(**values)
    if msg_type in (ord("E"), ord("C")):
        expected = 36 if msg_type == ord("C") else 31
        if len(data) != expected:
            raise CodecError(f"ITCH {chr(msg_type)} must be {expected} bytes")
        values = dict(
            order_ref=int.from_bytes(data[11:19], "big"),
            executed_shares=int.from_bytes(data[19:23], "big"),
            match_number=int.from_bytes(data[23:31], "big"),
            **common,
        )
        return (
            OrderExecutedWithPrice(
                printable=data[31],
                execution_price=int.from_bytes(data[32:36], "big"),
                **values,
            )
            if msg_type == ord("C")
            else OrderExecuted(**values)
        )
    if msg_type == ord("X"):
        if len(data) != 23:
            raise CodecError("ITCH X must be 23 bytes")
        return OrderCancel(
            order_ref=int.from_bytes(data[11:19], "big"),
            cancelled_shares=int.from_bytes(data[19:23], "big"),
            **common,
        )
    if msg_type == ord("D"):
        if len(data) != 19:
            raise CodecError("ITCH D must be 19 bytes")
        return OrderDelete(order_ref=int.from_bytes(data[11:19], "big"), **common)
    if msg_type == ord("U"):
        if len(data) != 35:
            raise CodecError("ITCH U must be 35 bytes")
        return UnsupportedReplace(
            old_order_ref=int.from_bytes(data[11:19], "big"),
            new_order_ref=int.from_bytes(data[19:27], "big"),
            shares=int.from_bytes(data[27:31], "big"),
            price=int.from_bytes(data[31:35], "big"),
            **common,
        )
    return RawITCHMessage(message_type=msg_type, body=data[11:], **common)


def encode_mold(packet: MoldUDP64Packet) -> bytes:
    encoded_messages = tuple(encode_itch(message) for message in packet.messages)
    return (
        packet.session
        + _u(packet.sequence, 8)
        + _u(len(encoded_messages), 2)
        + b"".join(_u(len(message), 2) + message for message in encoded_messages)
    )


def decode_mold(data: bytes) -> MoldUDP64Packet:
    _need(data, 20, "MoldUDP64 header")
    count = int.from_bytes(data[18:20], "big")
    offset = 20
    messages: list[ITCHMessage] = []
    for index in range(count):
        if offset + 2 > len(data):
            raise CodecError(f"MoldUDP64 message {index} has no length field")
        length = int.from_bytes(data[offset : offset + 2], "big")
        offset += 2
        if offset + length > len(data):
            raise CodecError(f"MoldUDP64 message {index} is truncated")
        messages.append(decode_itch(data[offset : offset + length]))
        offset += length
    if offset != len(data):
        raise CodecError(f"MoldUDP64 has {len(data) - offset} trailing payload bytes")
    return MoldUDP64Packet(
        session=data[:10],
        sequence=int.from_bytes(data[10:18], "big"),
        messages=tuple(messages),
    )


def encode_config(write: ConfigWrite) -> bytes:
    return b"SC" + bytes([1, 1, write.index, write.field]) + _u(write.value, 4)


def decode_config(data: bytes) -> ConfigWrite:
    if len(data) != 10:
        raise CodecError(f"config write must be 10 bytes, got {len(data)}")
    if data[:2] != b"SC":
        raise CodecError("invalid config magic")
    if data[2] != 1 or data[3] != 1:
        raise CodecError("unsupported config version or opcode")
    try:
        field = RuleConfigField(data[5])
    except ValueError as exc:
        raise CodecError(f"unknown config field {data[5]}") from exc
    return ConfigWrite(index=data[4], field=field, value=int.from_bytes(data[6:10], "big"))


def _encode_payload(payload: bytes | Transaction) -> bytes:
    if isinstance(payload, bytes):
        return payload
    if isinstance(payload, ITCHMessage):
        return encode_itch(payload)
    if isinstance(payload, MoldUDP64Packet):
        return encode_mold(payload)
    if isinstance(payload, ConfigWrite):
        return encode_config(payload)
    if isinstance(payload, UDPPacket):
        return encode_udp(payload)
    if isinstance(payload, IPv4Packet):
        return encode_ipv4(payload)
    if isinstance(payload, EthernetFrame):
        return encode_ethernet(payload)
    if isinstance(payload, AxisFrame):
        return payload.data
    raise TypeError(f"no payload encoder for {type(payload).__name__}")


def encode_udp(packet: UDPPacket) -> bytes:
    payload = _encode_payload(packet.payload)
    length = 8 + len(payload)
    if length >= (1 << 16):
        raise ValueError("UDP packet is too long")
    return _u(packet.source_port, 2) + _u(packet.destination_port, 2) + _u(length, 2) + b"\x00\x00" + payload


def decode_udp(data: bytes, *, decode_payload: bool = True) -> UDPPacket:
    _need(data, 8, "UDP header")
    length = int.from_bytes(data[4:6], "big")
    if length < 8 or length > len(data):
        raise CodecError(f"invalid UDP length {length} for {len(data)} bytes")
    raw_payload = data[8:length]
    payload: bytes | Transaction = raw_payload
    if decode_payload:
        if int.from_bytes(data[2:4], "big") == 9000:
            payload = decode_mold(raw_payload)
        elif int.from_bytes(data[2:4], "big") == 9001:
            payload = decode_config(raw_payload)
    return UDPPacket(
        source_port=int.from_bytes(data[0:2], "big"),
        destination_port=int.from_bytes(data[2:4], "big"),
        payload=payload,
    )


def ipv4_header_checksum(header: bytes) -> int:
    if len(header) % 2:
        header += b"\x00"
    total = sum(int.from_bytes(header[i : i + 2], "big") for i in range(0, len(header), 2))
    while total >> 16:
        total = (total & 0xFFFF) + (total >> 16)
    return (~total) & 0xFFFF


def encode_ipv4(packet: IPv4Packet) -> bytes:
    payload = _encode_payload(packet.payload)
    total_length = 20 + len(payload)
    if total_length >= (1 << 16):
        raise ValueError("IPv4 packet is too long")
    header = (
        b"\x45\x00"
        + _u(total_length, 2)
        + _u(packet.identification, 2)
        + b"\x00\x00"
        + bytes([packet.ttl, packet.protocol])
        + b"\x00\x00"
        + packet.source.packed
        + packet.destination.packed
    )
    checksum = ipv4_header_checksum(header)
    return header[:10] + _u(checksum, 2) + header[12:] + payload


def decode_ipv4(data: bytes, *, decode_payload: bool = True) -> IPv4Packet:
    _need(data, 20, "IPv4 header")
    version, ihl = data[0] >> 4, data[0] & 0x0F
    if version != 4 or ihl < 5:
        raise CodecError("unsupported IPv4 version or header length")
    header_length = ihl * 4
    _need(data, header_length, "IPv4 header")
    total_length = int.from_bytes(data[2:4], "big")
    if total_length < header_length or total_length > len(data):
        raise CodecError(f"invalid IPv4 total length {total_length}")
    raw_payload = data[header_length:total_length]
    payload: bytes | Transaction = raw_payload
    if decode_payload and data[9] == 17:
        payload = decode_udp(raw_payload)
    return IPv4Packet(
        source=IPv4Address(data[12:16]),
        destination=IPv4Address(data[16:20]),
        payload=payload,
        identification=int.from_bytes(data[4:6], "big"),
        ttl=data[8],
        protocol=data[9],
    )


def encode_ethernet(frame: EthernetFrame, *, pad_to_minimum: bool = True) -> bytes:
    raw = frame.destination + frame.source + _u(frame.ether_type, 2) + _encode_payload(frame.payload)
    return raw.ljust(60, b"\x00") if pad_to_minimum else raw


def decode_ethernet(data: bytes, *, decode_payload: bool = True) -> EthernetFrame:
    _need(data, 14, "Ethernet header")
    ether_type = int.from_bytes(data[12:14], "big")
    raw_payload = data[14:]
    payload: bytes | Transaction = raw_payload
    if decode_payload and ether_type == 0x0800:
        payload = decode_ipv4(raw_payload)
    return EthernetFrame(destination=data[:6], source=data[6:12], ether_type=ether_type, payload=payload)


def encode_axis(frame: EthernetFrame, *, user_error: bool = False) -> AxisFrame:
    return AxisFrame(data=encode_ethernet(frame), user_error=user_error)


def decode_tx_action(data: bytes) -> TxAction:
    """Decode the logical payload of the DUT's fixed 60-byte action frame."""

    if len(data) != 60:
        raise CodecError(f"SmartNIC action frame must be 60 bytes, got {len(data)}")
    if data[14:19] != b"SMNIC":
        raise CodecError("invalid SmartNIC action magic")
    if data[19] != 2:
        raise CodecError(f"unsupported SmartNIC action version {data[19]}")
    try:
        action = ControllerAction(data[20])
        reason = ControllerReason(data[21])
        rule_reason = RuleReason(data[22])
    except ValueError as exc:
        raise CodecError("unknown SmartNIC action enum value") from exc
    return TxAction(
        valid=bool(data[23] & 1),
        action=action,
        reason=reason,
        rule_reason=rule_reason,
        symbol_id=int.from_bytes(data[24:26], "big"),
        message_sequence=int.from_bytes(data[26:34], "big"),
        order_ref=int.from_bytes(data[34:42], "big"),
        price=int.from_bytes(data[42:46], "big"),
        shares=int.from_bytes(data[46:50], "big"),
        timestamp=int.from_bytes(data[50:54], "big"),
    )


__all__ = [
    "CodecError",
    "encode_itch",
    "decode_itch",
    "encode_mold",
    "decode_mold",
    "encode_config",
    "decode_config",
    "encode_udp",
    "decode_udp",
    "ipv4_header_checksum",
    "encode_ipv4",
    "decode_ipv4",
    "encode_ethernet",
    "decode_ethernet",
    "encode_axis",
    "decode_tx_action",
]

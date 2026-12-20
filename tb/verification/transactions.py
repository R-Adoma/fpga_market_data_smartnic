"""Protocol-level transaction objects used by the SmartNIC test environment.

These classes describe *what* crosses a protocol boundary. They deliberately do
not know how to encode bytes, drive clocks, predict DUT output, or interact with
cocotb. Those responsibilities belong to codecs, agents, and the reference
model respectively.
"""

from __future__ import annotations

from abc import ABC, abstractmethod
from dataclasses import dataclass
from enum import IntEnum
from ipaddress import IPv4Address
from typing import ClassVar


def _require_uint(name: str, value: int, bits: int) -> None:
    if not isinstance(value, int) or isinstance(value, bool):
        raise TypeError(f"{name} must be an integer")
    if not 0 <= value < (1 << bits):
        raise ValueError(f"{name} must fit in {bits} unsigned bits, got {value}")


def _require_bytes(name: str, value: bytes, length: int | None = None) -> None:
    if not isinstance(value, bytes):
        raise TypeError(f"{name} must be bytes")
    if length is not None and len(value) != length:
        raise ValueError(f"{name} must contain exactly {length} bytes")


class Transaction:
    """Marker base for immutable, protocol-level values.

    It intentionally defines no ``encode`` method. Binary representation is a
    codec concern and cycle-level behavior is an agent concern.
    """

    __slots__ = ()


class Side(IntEnum):
    BUY = ord("B")
    SELL = ord("S")


@dataclass(frozen=True, kw_only=True)
class ITCHMessage(Transaction, ABC):
    """Common NASDAQ ITCH header shared by the messages parsed by the RTL."""

    stock_locate: int = 0x1234
    tracking_number: int = 0x5678
    timestamp: int = 0x010203040506

    def __post_init__(self) -> None:
        _require_uint("stock_locate", self.stock_locate, 16)
        _require_uint("tracking_number", self.tracking_number, 16)
        _require_uint("timestamp", self.timestamp, 48)

    @property
    @abstractmethod
    def type_code(self) -> int:
        """One-byte ITCH message discriminator."""


@dataclass(frozen=True, kw_only=True)
class SystemEvent(ITCHMessage):
    event_code: int
    TYPE: ClassVar[int] = ord("S")

    @property
    def type_code(self) -> int:
        return self.TYPE

    def __post_init__(self) -> None:
        super().__post_init__()
        _require_uint("event_code", self.event_code, 8)


@dataclass(frozen=True, kw_only=True)
class AddOrder(ITCHMessage):
    order_ref: int
    side: Side
    shares: int
    stock: bytes
    price: int
    TYPE: ClassVar[int] = ord("A")

    @property
    def type_code(self) -> int:
        return self.TYPE

    def __post_init__(self) -> None:
        super().__post_init__()
        _require_uint("order_ref", self.order_ref, 64)
        if not isinstance(self.side, Side):
            raise TypeError("side must be a Side")
        _require_uint("shares", self.shares, 32)
        _require_bytes("stock", self.stock, 8)
        _require_uint("price", self.price, 32)


@dataclass(frozen=True, kw_only=True)
class AddOrderMPID(AddOrder):
    attribution: bytes
    TYPE: ClassVar[int] = ord("F")

    def __post_init__(self) -> None:
        super().__post_init__()
        _require_bytes("attribution", self.attribution, 4)


@dataclass(frozen=True, kw_only=True)
class OrderExecuted(ITCHMessage):
    order_ref: int
    executed_shares: int
    match_number: int = 0
    TYPE: ClassVar[int] = ord("E")

    @property
    def type_code(self) -> int:
        return self.TYPE

    def __post_init__(self) -> None:
        super().__post_init__()
        _require_uint("order_ref", self.order_ref, 64)
        _require_uint("executed_shares", self.executed_shares, 32)
        _require_uint("match_number", self.match_number, 64)


@dataclass(frozen=True, kw_only=True)
class OrderExecutedWithPrice(OrderExecuted):
    printable: int = ord("Y")
    execution_price: int = 0
    TYPE: ClassVar[int] = ord("C")

    def __post_init__(self) -> None:
        super().__post_init__()
        _require_uint("printable", self.printable, 8)
        _require_uint("execution_price", self.execution_price, 32)


@dataclass(frozen=True, kw_only=True)
class OrderCancel(ITCHMessage):
    order_ref: int
    cancelled_shares: int
    TYPE: ClassVar[int] = ord("X")

    @property
    def type_code(self) -> int:
        return self.TYPE

    def __post_init__(self) -> None:
        super().__post_init__()
        _require_uint("order_ref", self.order_ref, 64)
        _require_uint("cancelled_shares", self.cancelled_shares, 32)


@dataclass(frozen=True, kw_only=True)
class OrderDelete(ITCHMessage):
    order_ref: int
    TYPE: ClassVar[int] = ord("D")

    @property
    def type_code(self) -> int:
        return self.TYPE

    def __post_init__(self) -> None:
        super().__post_init__()
        _require_uint("order_ref", self.order_ref, 64)


@dataclass(frozen=True, kw_only=True)
class UnsupportedReplace(ITCHMessage):
    """Parsed ITCH Replace message, unsupported by decision-state logic."""

    old_order_ref: int
    new_order_ref: int
    shares: int
    price: int
    TYPE: ClassVar[int] = ord("U")

    @property
    def type_code(self) -> int:
        return self.TYPE

    def __post_init__(self) -> None:
        super().__post_init__()
        _require_uint("old_order_ref", self.old_order_ref, 64)
        _require_uint("new_order_ref", self.new_order_ref, 64)
        _require_uint("shares", self.shares, 32)
        _require_uint("price", self.price, 32)


@dataclass(frozen=True, kw_only=True)
class RawITCHMessage(ITCHMessage):
    """Raw body for unknown or intentionally malformed ITCH message classes."""

    message_type: int
    body: bytes = b""

    @property
    def type_code(self) -> int:
        return self.message_type

    def __post_init__(self) -> None:
        super().__post_init__()
        _require_uint("message_type", self.message_type, 8)
        _require_bytes("body", self.body)


@dataclass(frozen=True, kw_only=True)
class MoldUDP64Packet(Transaction):
    session: bytes
    sequence: int
    messages: tuple[ITCHMessage, ...] = ()

    def __post_init__(self) -> None:
        _require_bytes("session", self.session, 10)
        _require_uint("sequence", self.sequence, 64)
        if not isinstance(self.messages, tuple):
            raise TypeError("messages must be a tuple")
        if not all(isinstance(message, ITCHMessage) for message in self.messages):
            raise TypeError("every MoldUDP64 message must be an ITCHMessage")
        if len(self.messages) >= (1 << 16):
            raise ValueError("MoldUDP64 message count must fit in 16 bits")

    @property
    def next_sequence(self) -> int:
        """Sequence immediately after this packet, without defining wrap policy."""

        result = self.sequence + len(self.messages)
        if result >= (1 << 64):
            raise ValueError("MoldUDP64 sequence wrap is unspecified")
        return result


class RuleConfigField(IntEnum):
    ENABLED = 0
    MAX_BID_LIVE = 1
    MAX_ASK_LIVE = 2
    MAX_BID_CANCELLED = 3
    MAX_ASK_CANCELLED = 4
    MAX_BID_EXECUTED = 5
    MAX_ASK_EXECUTED = 6
    MAX_ABS_IMBALANCE = 7
    STALE_TIMEOUT = 8


@dataclass(frozen=True, kw_only=True)
class ConfigWrite(Transaction):
    index: int
    field: RuleConfigField
    value: int

    def __post_init__(self) -> None:
        _require_uint("index", self.index, 2)
        if not isinstance(self.field, RuleConfigField):
            raise TypeError("field must be a RuleConfigField")
        _require_uint("value", self.value, 32)


Payload = bytes | Transaction


@dataclass(frozen=True, kw_only=True)
class UDPPacket(Transaction):
    source_port: int
    destination_port: int
    payload: Payload

    def __post_init__(self) -> None:
        _require_uint("source_port", self.source_port, 16)
        _require_uint("destination_port", self.destination_port, 16)
        if not isinstance(self.payload, (bytes, Transaction)):
            raise TypeError("payload must be bytes or a Transaction")


@dataclass(frozen=True, kw_only=True)
class IPv4Packet(Transaction):
    source: IPv4Address
    destination: IPv4Address
    payload: Payload
    identification: int = 0
    ttl: int = 64
    protocol: int = 17

    def __post_init__(self) -> None:
        if not isinstance(self.source, IPv4Address):
            raise TypeError("source must be an IPv4Address")
        if not isinstance(self.destination, IPv4Address):
            raise TypeError("destination must be an IPv4Address")
        if not isinstance(self.payload, (bytes, Transaction)):
            raise TypeError("payload must be bytes or a Transaction")
        _require_uint("identification", self.identification, 16)
        _require_uint("ttl", self.ttl, 8)
        _require_uint("protocol", self.protocol, 8)


@dataclass(frozen=True, kw_only=True)
class EthernetFrame(Transaction):
    destination: bytes
    source: bytes
    ether_type: int
    payload: Payload

    def __post_init__(self) -> None:
        _require_bytes("destination", self.destination, 6)
        _require_bytes("source", self.source, 6)
        _require_uint("ether_type", self.ether_type, 16)
        if not isinstance(self.payload, (bytes, Transaction)):
            raise TypeError("payload must be bytes or a Transaction")


@dataclass(frozen=True, kw_only=True)
class AxisFrame(Transaction):
    """One already-encoded frame at the 8-bit streaming boundary."""

    data: bytes
    user_error: bool = False

    def __post_init__(self) -> None:
        _require_bytes("data", self.data)
        if not self.data:
            raise ValueError("an AXI frame must contain at least one byte")
        if not isinstance(self.user_error, bool):
            raise TypeError("user_error must be bool")


class ControllerAction(IntEnum):
    NONE = 0
    ALERT = 1
    RISK_BLOCK = 2
    RECOVERY_REQUEST = 3
    STATE_RESET = 4


class ControllerReason(IntEnum):
    NONE = 0x00
    RULE_ALERT = 0x01
    RULE_RISK_BLOCK = 0x02
    GAP = 0x03
    DUPLICATE = 0x04
    PARSE_ERROR = 0x05
    SESSION_CHANGE = 0x06
    UNHEALTHY = 0x07
    OVERFLOW = 0x08
    UNSUPPORTED = 0x09
    UNWATCHED = 0x0A
    CACHE_MISS = 0x0B
    RECOVERY_REQUEST = 0x0C


class RuleReason(IntEnum):
    NONE = 0x00
    DISABLED = 0x01
    STALE = 0x02
    BID_SIZE = 0x03
    ASK_SIZE = 0x04
    CANCEL_SIZE = 0x05
    EXEC_SIZE = 0x06
    IMBALANCE = 0x07
    FEED_UNHEALTHY = 0x08


@dataclass(frozen=True, kw_only=True)
class TxAction(Transaction):
    """Decoded logical contents of one 60-byte SmartNIC action frame."""

    action: ControllerAction
    reason: ControllerReason
    rule_reason: RuleReason = RuleReason.NONE
    symbol_id: int = 0
    message_sequence: int = 0
    order_ref: int = 0
    price: int = 0
    shares: int = 0
    timestamp: int = 0
    valid: bool = True

    def __post_init__(self) -> None:
        if not isinstance(self.action, ControllerAction):
            raise TypeError("action must be a ControllerAction")
        if not isinstance(self.reason, ControllerReason):
            raise TypeError("reason must be a ControllerReason")
        if not isinstance(self.rule_reason, RuleReason):
            raise TypeError("rule_reason must be a RuleReason")
        _require_uint("symbol_id", self.symbol_id, 16)
        _require_uint("message_sequence", self.message_sequence, 64)
        _require_uint("order_ref", self.order_ref, 64)
        _require_uint("price", self.price, 32)
        _require_uint("shares", self.shares, 32)
        _require_uint("timestamp", self.timestamp, 32)
        if not isinstance(self.valid, bool):
            raise TypeError("valid must be bool")


__all__ = [
    "Transaction",
    "Side",
    "ITCHMessage",
    "SystemEvent",
    "AddOrder",
    "AddOrderMPID",
    "OrderExecuted",
    "OrderExecutedWithPrice",
    "OrderCancel",
    "OrderDelete",
    "UnsupportedReplace",
    "RawITCHMessage",
    "MoldUDP64Packet",
    "RuleConfigField",
    "ConfigWrite",
    "UDPPacket",
    "IPv4Packet",
    "EthernetFrame",
    "AxisFrame",
    "ControllerAction",
    "ControllerReason",
    "RuleReason",
    "TxAction",
]

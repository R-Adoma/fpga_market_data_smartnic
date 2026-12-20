"""Independent transaction-level behavioral model for the SmartNIC.

This model describes architectural effects, not RTL pipelines. It deliberately
uses direct Python state updates instead of mirroring controller FSM states,
cache handshakes, FIFOs, or cycle latency.
"""

from __future__ import annotations

from dataclasses import dataclass, replace
from enum import Enum, auto
from typing import Protocol

from .transactions import (
    AddOrder,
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


class ModelUnsupportedError(RuntimeError):
    """The input is outside the currently implemented reference-model scope."""


class SequenceClass(Enum):
    FIRST = auto()
    IN_ORDER = auto()
    DUPLICATE = auto()
    GAP = auto()
    SESSION_CHANGE = auto()


@dataclass(frozen=True)
class WatchedSymbol:
    index: int
    stock: bytes
    symbol_id: int


@dataclass(frozen=True)
class OrderState:
    stock: bytes
    symbol_index: int
    symbol_id: int
    side: Side
    price: int
    remaining_shares: int


class OrderStore(Protocol):
    """Architectural interface used by the model's order lifecycle."""

    def get(self, order_ref: int) -> OrderState | None: ...
    def put(self, order_ref: int, order: OrderState) -> None: ...
    def remove(self, order_ref: int) -> None: ...
    def clear(self) -> None: ...


class IdealOrderStore:
    """Unbounded order map for semantic tests unrelated to cache eviction."""

    def __init__(self) -> None:
        self._orders: dict[int, OrderState] = {}

    def get(self, order_ref: int) -> OrderState | None:
        return self._orders.get(order_ref)

    def put(self, order_ref: int, order: OrderState) -> None:
        self._orders[order_ref] = order

    def remove(self, order_ref: int) -> None:
        self._orders.pop(order_ref, None)

    def clear(self) -> None:
        self._orders.clear()

    def __len__(self) -> int:
        return len(self._orders)


@dataclass
class SymbolState:
    valid: bool = False
    symbol_id: int = 0
    bid_live_shares: int = 0
    ask_live_shares: int = 0
    bid_added_shares: int = 0
    ask_added_shares: int = 0
    bid_cancelled_shares: int = 0
    ask_cancelled_shares: int = 0
    bid_executed_shares: int = 0
    ask_executed_shares: int = 0
    last_price: int = 0
    last_event_timestamp: int = 0
    event_count: int = 0
    stale: bool = False


@dataclass
class RuleConfig:
    enabled: bool = True
    max_bid_live_shares: int = 20_000
    max_ask_live_shares: int = 20_000
    max_bid_cancelled_shares: int = 10_000
    max_ask_cancelled_shares: int = 10_000
    max_bid_executed_shares: int = 15_000
    max_ask_executed_shares: int = 15_000
    max_abs_imbalance: int = 12_000
    stale_timeout_cycles: int = 1_000_000

    @classmethod
    def default_for_index(cls, index: int) -> "RuleConfig":
        return cls(
            max_bid_live_shares=20_000 + index * 5_000,
            max_ask_live_shares=20_000 + index * 5_000,
            max_bid_cancelled_shares=10_000 + index * 2_500,
            max_ask_cancelled_shares=10_000 + index * 2_500,
            max_bid_executed_shares=15_000 + index * 2_500,
            max_ask_executed_shares=15_000 + index * 2_500,
            max_abs_imbalance=12_000 + index * 2_000,
        )


RULE_FIELD_NAMES = {
    RuleConfigField.ENABLED: "enabled",
    RuleConfigField.MAX_BID_LIVE: "max_bid_live_shares",
    RuleConfigField.MAX_ASK_LIVE: "max_ask_live_shares",
    RuleConfigField.MAX_BID_CANCELLED: "max_bid_cancelled_shares",
    RuleConfigField.MAX_ASK_CANCELLED: "max_ask_cancelled_shares",
    RuleConfigField.MAX_BID_EXECUTED: "max_bid_executed_shares",
    RuleConfigField.MAX_ASK_EXECUTED: "max_ask_executed_shares",
    RuleConfigField.MAX_ABS_IMBALANCE: "max_abs_imbalance",
    RuleConfigField.STALE_TIMEOUT: "stale_timeout_cycles",
}


def threshold_exceeded(value: int, threshold: int) -> bool:
    """Zero disables a threshold; equality is permitted."""

    return threshold != 0 and value > threshold


def evaluate_rules(state: SymbolState, config: RuleConfig) -> RuleReason:
    """Return the first triggered rule according to architectural priority."""

    if not config.enabled or not state.valid:
        return RuleReason.NONE
    if state.stale:
        return RuleReason.STALE
    if threshold_exceeded(state.bid_live_shares, config.max_bid_live_shares):
        return RuleReason.BID_SIZE
    if threshold_exceeded(state.ask_live_shares, config.max_ask_live_shares):
        return RuleReason.ASK_SIZE
    if threshold_exceeded(state.bid_cancelled_shares, config.max_bid_cancelled_shares) or threshold_exceeded(
        state.ask_cancelled_shares, config.max_ask_cancelled_shares
    ):
        return RuleReason.CANCEL_SIZE
    if threshold_exceeded(state.bid_executed_shares, config.max_bid_executed_shares) or threshold_exceeded(
        state.ask_executed_shares, config.max_ask_executed_shares
    ):
        return RuleReason.EXEC_SIZE
    if threshold_exceeded(abs(state.bid_live_shares - state.ask_live_shares), config.max_abs_imbalance):
        return RuleReason.IMBALANCE
    return RuleReason.NONE


class SmartNICReferenceModel:
    """Stateful architectural model for clean, in-order SmartNIC traffic."""

    DEFAULT_WATCHLIST = (
        WatchedSymbol(0, b"AAPL    ", 1),
        WatchedSymbol(1, b"TSLA    ", 2),
        WatchedSymbol(2, b"NVDA    ", 3),
        WatchedSymbol(3, b"SAUD    ", 4),
    )

    def __init__(
        self,
        *,
        watchlist: tuple[WatchedSymbol, ...] = DEFAULT_WATCHLIST,
        order_store: OrderStore | None = None,
    ) -> None:
        self.watchlist = watchlist
        self.watch_by_stock = {entry.stock: entry for entry in watchlist}
        self.watch_by_index = {entry.index: entry for entry in watchlist}
        self.orders: OrderStore = order_store if order_store is not None else IdealOrderStore()
        self.symbols = {entry.index: SymbolState(symbol_id=entry.symbol_id) for entry in watchlist}
        self.rules = {entry.index: RuleConfig.default_for_index(entry.index) for entry in watchlist}
        self.session: bytes | None = None
        self.expected_sequence: int | None = None
        self.last_sequence_class: SequenceClass | None = None

    def clear_reconstructed_state(self) -> None:
        self.orders.clear()
        self.symbols = {
            entry.index: SymbolState(symbol_id=entry.symbol_id) for entry in self.watchlist
        }

    def process_frame(self, frame: EthernetFrame) -> list[TxAction]:
        """Process one decoded Ethernet transaction and return expected actions."""

        if frame.ether_type != 0x0800 or not isinstance(frame.payload, IPv4Packet):
            return []
        ip = frame.payload
        if ip.protocol != 17 or not isinstance(ip.payload, UDPPacket):
            return []
        udp = ip.payload
        if udp.destination_port == 9001 and isinstance(udp.payload, ConfigWrite):
            self.apply_config(udp.payload)
            return []
        if udp.destination_port == 9000 and isinstance(udp.payload, MoldUDP64Packet):
            return self.process_mold(udp.payload)
        return []

    def apply_config(self, write: ConfigWrite) -> None:
        if write.index not in self.rules:
            return
        name = RULE_FIELD_NAMES[write.field]
        value: int | bool = bool(write.value & 1) if write.field is RuleConfigField.ENABLED else write.value
        setattr(self.rules[write.index], name, value)

    def classify_sequence(self, packet: MoldUDP64Packet) -> SequenceClass:
        if self.session is None:
            return SequenceClass.FIRST
        if packet.session != self.session:
            return SequenceClass.SESSION_CHANGE
        assert self.expected_sequence is not None
        if packet.sequence == self.expected_sequence:
            return SequenceClass.IN_ORDER
        if packet.sequence < self.expected_sequence:
            return SequenceClass.DUPLICATE
        return SequenceClass.GAP

    def process_mold(self, packet: MoldUDP64Packet) -> list[TxAction]:
        sequence_class = self.classify_sequence(packet)
        self.last_sequence_class = sequence_class

        if sequence_class is SequenceClass.SESSION_CHANGE:
            self.clear_reconstructed_state()
            self.session = packet.session
            self.expected_sequence = packet.next_sequence
            return [
                TxAction(
                    action=ControllerAction.STATE_RESET,
                    reason=ControllerReason.SESSION_CHANGE,
                    message_sequence=packet.sequence,
                    timestamp=self._first_timestamp(packet),
                )
            ]

        if sequence_class is SequenceClass.DUPLICATE:
            raise ModelUnsupportedError("duplicate packet output policy is deferred with recovery modelling")
        if sequence_class is SequenceClass.GAP:
            detail = "gapped multi-message packet" if len(packet.messages) > 1 else "sequence gap"
            raise ModelUnsupportedError(f"{detail} requires the recovery model")

        self.session = packet.session
        self.expected_sequence = packet.next_sequence
        actions: list[TxAction] = []
        for index, message in enumerate(packet.messages):
            actions.extend(self.process_message(message, packet.sequence + index))
        return actions

    @staticmethod
    def _first_timestamp(packet: MoldUDP64Packet) -> int:
        return (packet.messages[0].timestamp & 0xFFFF_FFFF) if packet.messages else 0

    def process_message(self, message: ITCHMessage, sequence: int) -> list[TxAction]:
        if isinstance(message, UnsupportedReplace):
            return [self._status_action(message, sequence, ControllerReason.UNSUPPORTED)]
        if isinstance(message, RawITCHMessage):
            return [self._status_action(message, sequence, ControllerReason.UNSUPPORTED)]
        if isinstance(message, SystemEvent):
            return [self._status_action(message, sequence, ControllerReason.UNSUPPORTED)]
        if isinstance(message, AddOrder):
            return self._add(message, sequence)
        if isinstance(message, OrderCancel):
            return self._reduce(message, sequence, message.cancelled_shares, cancelled=True)
        if isinstance(message, OrderDelete):
            order = self.orders.get(message.order_ref)
            requested = order.remaining_shares if order is not None else 0
            return self._reduce(message, sequence, requested, cancelled=True)
        if isinstance(message, OrderExecuted):
            return self._reduce(message, sequence, message.executed_shares, cancelled=False)
        raise ModelUnsupportedError(f"unmodelled ITCH transaction {type(message).__name__}")

    def _add(self, message: AddOrder, sequence: int) -> list[TxAction]:
        watched = self.watch_by_stock.get(message.stock)
        if watched is None:
            return []
        order = OrderState(
            stock=message.stock,
            symbol_index=watched.index,
            symbol_id=watched.symbol_id,
            side=message.side,
            price=message.price,
            remaining_shares=message.shares,
        )
        self.orders.put(message.order_ref, order)
        state = self.symbols[watched.index]
        if message.side is Side.BUY:
            state.bid_live_shares += message.shares
            state.bid_added_shares += message.shares
        else:
            state.ask_live_shares += message.shares
            state.ask_added_shares += message.shares
        self._finish_update(state, watched.symbol_id, message.price, message.timestamp)
        return self._rule_action(message, sequence, watched.index, state)

    def _reduce(
        self,
        message: OrderCancel | OrderDelete | OrderExecuted,
        sequence: int,
        requested_shares: int,
        *,
        cancelled: bool,
    ) -> list[TxAction]:
        order = self.orders.get(message.order_ref)
        if order is None:
            return [self._status_action(message, sequence, ControllerReason.CACHE_MISS)]

        applied = min(requested_shares, order.remaining_shares)
        remaining = order.remaining_shares - applied
        if remaining:
            self.orders.put(message.order_ref, replace(order, remaining_shares=remaining))
        else:
            self.orders.remove(message.order_ref)

        state = self.symbols[order.symbol_index]
        if order.side is Side.BUY:
            state.bid_live_shares = max(0, state.bid_live_shares - applied)
            if cancelled:
                state.bid_cancelled_shares += applied
            else:
                state.bid_executed_shares += applied
        else:
            state.ask_live_shares = max(0, state.ask_live_shares - applied)
            if cancelled:
                state.ask_cancelled_shares += applied
            else:
                state.ask_executed_shares += applied
        price = message.execution_price if hasattr(message, "execution_price") and message.execution_price else order.price
        self._finish_update(state, order.symbol_id, price, message.timestamp)
        return self._rule_action(message, sequence, order.symbol_index, state)

    @staticmethod
    def _finish_update(state: SymbolState, symbol_id: int, price: int, timestamp: int) -> None:
        state.valid = True
        state.symbol_id = symbol_id
        state.last_price = price
        state.last_event_timestamp = timestamp & 0xFFFF_FFFF
        state.event_count += 1
        state.stale = False

    def _rule_action(
        self,
        message: ITCHMessage,
        sequence: int,
        symbol_index: int,
        state: SymbolState,
    ) -> list[TxAction]:
        reason = evaluate_rules(state, self.rules[symbol_index])
        if reason is RuleReason.NONE:
            return []
        return [
            TxAction(
                action=ControllerAction.RISK_BLOCK if reason is RuleReason.STALE else ControllerAction.ALERT,
                reason=(
                    ControllerReason.RULE_RISK_BLOCK
                    if reason is RuleReason.STALE
                    else ControllerReason.RULE_ALERT
                ),
                rule_reason=reason,
                symbol_id=state.symbol_id,
                message_sequence=sequence,
                order_ref=self._order_ref(message),
                price=state.last_price,
                shares=self._message_shares(message),
                timestamp=message.timestamp & 0xFFFF_FFFF,
            )
        ]

    @staticmethod
    def _order_ref(message: ITCHMessage) -> int:
        if isinstance(message, UnsupportedReplace):
            return message.old_order_ref
        return getattr(message, "order_ref", 0)

    @staticmethod
    def _message_shares(message: ITCHMessage) -> int:
        if isinstance(message, OrderCancel):
            return message.cancelled_shares
        if isinstance(message, OrderExecuted):
            return message.executed_shares
        return getattr(message, "shares", 0)

    def _status_action(
        self,
        message: ITCHMessage,
        sequence: int,
        reason: ControllerReason,
    ) -> TxAction:
        return TxAction(
            action=ControllerAction.ALERT,
            reason=reason,
            message_sequence=sequence,
            order_ref=self._order_ref(message),
            price=getattr(message, "price", 0),
            shares=self._message_shares(message),
            timestamp=message.timestamp & 0xFFFF_FFFF,
        )


__all__ = [
    "ModelUnsupportedError",
    "SequenceClass",
    "WatchedSymbol",
    "OrderState",
    "OrderStore",
    "IdealOrderStore",
    "SymbolState",
    "RuleConfig",
    "threshold_exceeded",
    "evaluate_rules",
    "SmartNICReferenceModel",
]

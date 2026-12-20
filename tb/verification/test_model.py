from ipaddress import IPv4Address

import pytest

from .model import ModelUnsupportedError, SequenceClass, SmartNICReferenceModel, threshold_exceeded
from .transactions import (
    AddOrder,
    ConfigWrite,
    ControllerAction,
    ControllerReason,
    EthernetFrame,
    IPv4Packet,
    MoldUDP64Packet,
    OrderCancel,
    OrderExecuted,
    RuleConfigField,
    RuleReason,
    Side,
    UDPPacket,
    UnsupportedReplace,
)


def add(order=1, shares=100, price=10_000, stock=b"AAPL    "):
    return AddOrder(order_ref=order, side=Side.BUY, shares=shares, stock=stock, price=price)


def market_frame(packet):
    return EthernetFrame(
        destination=b"\x02\x00\x00\x00\x00\x01",
        source=b"\xde\xad\xbe\xef\xfe\xed",
        ether_type=0x0800,
        payload=IPv4Packet(
            source=IPv4Address("192.168.2.1"),
            destination=IPv4Address("192.168.2.99"),
            payload=UDPPacket(source_port=1234, destination_port=9000, payload=packet),
        ),
    )


def config_frame(write):
    return EthernetFrame(
        destination=b"\x02\x00\x00\x00\x00\x01",
        source=b"\xde\xad\xbe\xef\xfe\xed",
        ether_type=0x0800,
        payload=IPv4Packet(
            source=IPv4Address("192.168.2.1"),
            destination=IPv4Address("192.168.2.99"),
            payload=UDPPacket(source_port=1234, destination_port=9001, payload=write),
        ),
    )


def test_threshold_equality_is_allowed_and_zero_disables():
    assert not threshold_exceeded(100, 100)
    assert threshold_exceeded(101, 100)
    assert not threshold_exceeded(1_000_000, 0)


def test_config_then_add_produces_rule_alert():
    model = SmartNICReferenceModel()
    assert model.process_frame(
        config_frame(ConfigWrite(index=0, field=RuleConfigField.MAX_BID_LIVE, value=50))
    ) == []
    actions = model.process_frame(
        market_frame(MoldUDP64Packet(session=b"SMARTNIC01", sequence=10, messages=(add(shares=100),)))
    )
    assert len(actions) == 1
    assert actions[0].action is ControllerAction.ALERT
    assert actions[0].reason is ControllerReason.RULE_ALERT
    assert actions[0].rule_reason is RuleReason.BID_SIZE
    assert actions[0].message_sequence == 10


def test_multi_message_order_lifecycle_uses_per_message_sequences():
    model = SmartNICReferenceModel()
    packet = MoldUDP64Packet(
        session=b"SMARTNIC01",
        sequence=100,
        messages=(
            add(order=0x1000, shares=100),
            OrderCancel(order_ref=0x1000, cancelled_shares=40),
            OrderExecuted(order_ref=0x1000, executed_shares=60),
        ),
    )
    assert model.process_mold(packet) == []
    assert model.expected_sequence == 103
    assert model.orders.get(0x1000) is None
    state = model.symbols[0]
    assert state.bid_live_shares == 0
    assert state.bid_cancelled_shares == 40
    assert state.bid_executed_shares == 60
    assert state.event_count == 3


def test_excess_cancel_clamps_without_underflow():
    model = SmartNICReferenceModel()
    packet = MoldUDP64Packet(
        session=b"SMARTNIC01",
        sequence=1,
        messages=(add(order=7, shares=25), OrderCancel(order_ref=7, cancelled_shares=100)),
    )
    assert model.process_mold(packet) == []
    assert model.orders.get(7) is None
    assert model.symbols[0].bid_live_shares == 0
    assert model.symbols[0].bid_cancelled_shares == 25


def test_missing_order_emits_cache_miss_without_state_update():
    model = SmartNICReferenceModel()
    message = OrderCancel(order_ref=0xBAD, cancelled_shares=10)
    actions = model.process_mold(
        MoldUDP64Packet(session=b"SMARTNIC01", sequence=1, messages=(message,))
    )
    assert len(actions) == 1
    assert actions[0].reason is ControllerReason.CACHE_MISS
    assert not model.symbols[0].valid


def test_replace_is_unsupported_and_does_not_create_order():
    model = SmartNICReferenceModel()
    message = UnsupportedReplace(old_order_ref=1, new_order_ref=2, shares=100, price=50)
    actions = model.process_mold(
        MoldUDP64Packet(session=b"SMARTNIC01", sequence=1, messages=(message,))
    )
    assert actions[0].reason is ControllerReason.UNSUPPORTED
    assert model.orders.get(1) is None
    assert model.orders.get(2) is None


def test_unwatched_add_is_ignored():
    model = SmartNICReferenceModel()
    actions = model.process_mold(
        MoldUDP64Packet(
            session=b"SMARTNIC01",
            sequence=1,
            messages=(add(stock=b"ZZZZ    "),),
        )
    )
    assert actions == []
    assert len(model.orders) == 0


def test_new_session_clears_state_and_starts_new_epoch():
    model = SmartNICReferenceModel()
    model.process_mold(MoldUDP64Packet(session=b"SMARTNIC01", sequence=1, messages=(add(),)))
    actions = model.process_mold(
        MoldUDP64Packet(session=b"SMARTNIC02", sequence=50, messages=(add(order=2),))
    )
    assert model.last_sequence_class is SequenceClass.SESSION_CHANGE
    assert actions[0].action is ControllerAction.STATE_RESET
    assert len(model.orders) == 0
    assert model.expected_sequence == 51


def test_gap_is_explicitly_deferred_instead_of_guessed():
    model = SmartNICReferenceModel()
    model.process_mold(MoldUDP64Packet(session=b"SMARTNIC01", sequence=1, messages=(add(),)))
    with pytest.raises(ModelUnsupportedError, match="recovery model"):
        model.process_mold(MoldUDP64Packet(session=b"SMARTNIC01", sequence=3, messages=(add(order=3),)))

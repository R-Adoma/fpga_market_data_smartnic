from dataclasses import FrozenInstanceError
from ipaddress import IPv4Address

import pytest

from .transactions import (
    AddOrder,
    ControllerAction,
    ControllerReason,
    EthernetFrame,
    IPv4Packet,
    MoldUDP64Packet,
    OrderCancel,
    RuleReason,
    Side,
    TxAction,
    UDPPacket,
)


def test_nested_market_transaction_describes_protocol_without_timing():
    add = AddOrder(
        order_ref=0x1122334455667788,
        side=Side.BUY,
        shares=100,
        stock=b"AAPL    ",
        price=1_234_500,
    )
    mold = MoldUDP64Packet(
        session=b"SMARTNIC01",
        sequence=100,
        messages=(add,),
    )
    udp = UDPPacket(source_port=1234, destination_port=9000, payload=mold)
    ip = IPv4Packet(
        source=IPv4Address("192.168.2.1"),
        destination=IPv4Address("192.168.2.99"),
        payload=udp,
    )
    frame = EthernetFrame(
        destination=bytes.fromhex("020000000001"),
        source=bytes.fromhex("deadbeeffeed"),
        ether_type=0x0800,
        payload=ip,
    )

    assert frame.payload.payload.payload.messages[0] == add
    assert mold.next_sequence == 101
    assert add.type_code == ord("A")


def test_transactions_are_immutable():
    cancel = OrderCancel(order_ref=1, cancelled_shares=10)
    with pytest.raises(FrozenInstanceError):
        cancel.cancelled_shares = 20


@pytest.mark.parametrize(
    ("kwargs", "message"),
    [
        ({"shares": 1 << 32}, "shares must fit"),
        ({"order_ref": -1}, "order_ref must fit"),
        ({"stock": b"AAPL"}, "stock must contain exactly 8"),
    ],
)
def test_add_order_rejects_values_that_do_not_fit_wire_fields(kwargs, message):
    values = {
        "order_ref": 1,
        "side": Side.BUY,
        "shares": 10,
        "stock": b"AAPL    ",
        "price": 100,
    }
    values.update(kwargs)
    with pytest.raises(ValueError, match=message):
        AddOrder(**values)


def test_sequence_wrap_is_explicitly_unspecified():
    packet = MoldUDP64Packet(
        session=b"SMARTNIC01",
        sequence=(1 << 64) - 1,
        messages=(OrderCancel(order_ref=1, cancelled_shares=1),),
    )
    with pytest.raises(ValueError, match="wrap is unspecified"):
        _ = packet.next_sequence


def test_tx_action_is_a_logical_output_transaction():
    action = TxAction(
        action=ControllerAction.ALERT,
        reason=ControllerReason.RULE_ALERT,
        rule_reason=RuleReason.BID_SIZE,
        symbol_id=1,
        message_sequence=100,
        order_ref=0x1234,
        shares=100,
        timestamp=0x3456,
    )
    assert action.action is ControllerAction.ALERT
    assert action.reason is ControllerReason.RULE_ALERT

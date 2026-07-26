#!/usr/bin/env python3
"""
Hardware smoke test for the 125 MHz SmartNIC build.

This sends raw Ethernet frames into the board:
  1. UDP/9001 config packet: lower AAPL max bid-live threshold.
  2. UDP/9000 MoldUDP64 packet: one ITCH Add Order for AAPL above threshold.

It then decodes SmartNIC action frames emitted by the board:
  Ethernet type 0x88B6, payload magic "SMNIC".

Windows note: raw L2 send/sniff needs Scapy and Npcap, usually from an
administrator terminal.
"""

from __future__ import annotations

import argparse
import ipaddress
import re
import sys
import time
from dataclasses import dataclass
from typing import Iterable


CONFIG_PORT = 9001
MARKET_PORT = 9000

CONFIG_OPCODE_RULE_FIELD_WRITE = 0x01
RULE_CFG_FIELD_MAX_BID_LIVE = 0x01

ACTION_NAMES = {
    0: "none",
    1: "alert",
    2: "risk_block",
    3: "recovery_request",
    4: "state_reset",
}

REASON_NAMES = {
    0x00: "none",
    0x01: "rule_alert",
    0x02: "rule_risk_block",
    0x03: "gap",
    0x04: "duplicate",
    0x05: "parse_error",
    0x06: "session_change",
    0x07: "unhealthy",
    0x08: "overflow",
    0x09: "unsupported",
    0x0A: "unwatched",
    0x0B: "cache_miss",
    0x0C: "recovery_request",
}

RULE_REASON_NAMES = {
    0x00: "none",
    0x01: "disabled",
    0x02: "stale",
    0x03: "bid_size",
    0x04: "ask_size",
    0x05: "cancel_size",
    0x06: "exec_size",
    0x07: "imbalance",
    0x08: "feed_unhealthy",
}


@dataclass(frozen=True)
class ActionFrame:
    dst_mac: str
    src_mac: str
    version: int
    action: int
    reason: int
    rule_reason: int
    valid: int
    symbol_id: int
    msg_seq: int
    order_ref: int
    price: int
    shares: int
    timestamp: int
    raw_len: int


def require_scapy():
    try:
        import scapy.all as scapy  # type: ignore
    except ImportError:
        print(
            "Missing dependency: scapy\n"
            "Install with: py -3 -m pip install --user scapy\n"
            "On Windows, also install Npcap and run the terminal as Administrator.",
            file=sys.stderr,
        )
        raise SystemExit(2)
    return scapy


def parse_int(text: str) -> int:
    return int(text.replace("_", ""), 0)


def parse_mac(text: str) -> bytes:
    clean = re.sub(r"[^0-9a-fA-F]", "", text)
    if len(clean) != 12:
        raise argparse.ArgumentTypeError(f"bad MAC address: {text!r}")
    return bytes.fromhex(clean)


def format_mac(data: bytes) -> str:
    return ":".join(f"{byte:02x}" for byte in data)


def parse_session(text: str) -> bytes:
    try:
        raw = text.encode("ascii")
    except UnicodeEncodeError as exc:
        raise argparse.ArgumentTypeError("session must be ASCII") from exc

    if len(raw) > 10:
        raise argparse.ArgumentTypeError("MoldUDP64 session must be at most 10 bytes")
    return raw.ljust(10, b" ")


def ipv4_checksum(header: bytes) -> int:
    if len(header) % 2:
        header += b"\x00"

    total = 0
    for index in range(0, len(header), 2):
        total += (header[index] << 8) | header[index + 1]
        total = (total & 0xFFFF) + (total >> 16)
    return (~total) & 0xFFFF


def ipv4_bytes(text: str) -> bytes:
    return ipaddress.IPv4Address(text).packed


def config_payload(index: int, field: int, value: int) -> bytes:
    return bytes(
        [
            ord("S"),
            ord("C"),
            1,
            CONFIG_OPCODE_RULE_FIELD_WRITE,
            index & 0xFF,
            field & 0xFF,
        ]
    ) + int(value).to_bytes(4, "big")


def common_itch_header(
    msg_type: str,
    *,
    stock_locate: int = 0x1234,
    tracking: int = 0x5678,
    timestamp: int = 0x010203040506,
) -> bytearray:
    data = bytearray()
    data.append(ord(msg_type))
    data += stock_locate.to_bytes(2, "big")
    data += tracking.to_bytes(2, "big")
    data += timestamp.to_bytes(6, "big")
    return data


def itch_add_order(
    *,
    symbol: bytes = b"AAPL    ",
    side: bytes = b"B",
    shares: int = 1000,
    price: int = 1_234_500,
    order_ref: int = 0x1122334455667788,
) -> bytes:
    if len(symbol) != 8:
        raise ValueError("ITCH stock symbol must be exactly 8 bytes")
    if side not in (b"B", b"S"):
        raise ValueError("ITCH side must be b'B' or b'S'")

    data = common_itch_header("A")
    data += int(order_ref).to_bytes(8, "big")
    data += side
    data += int(shares).to_bytes(4, "big")
    data += symbol
    data += int(price).to_bytes(4, "big")
    return bytes(data)


def mold_payload(*, session: bytes, seq: int, messages: Iterable[bytes]) -> bytes:
    message_list = list(messages)
    payload = bytearray()
    payload += session[:10].ljust(10, b" ")
    payload += int(seq).to_bytes(8, "big")
    payload += len(message_list).to_bytes(2, "big")
    for message in message_list:
        payload += len(message).to_bytes(2, "big")
        payload += message
    return bytes(payload)


def udp_ipv4_frame(
    *,
    dst_mac: bytes,
    src_mac: bytes,
    src_ip: str,
    dst_ip: str,
    src_port: int,
    dst_port: int,
    payload: bytes,
) -> bytes:
    udp_len = 8 + len(payload)
    ip_len = 20 + udp_len

    ip_header = bytearray(20)
    ip_header[0] = 0x45
    ip_header[2:4] = ip_len.to_bytes(2, "big")
    ip_header[4:6] = (0x1234).to_bytes(2, "big")
    ip_header[6:8] = (0x0000).to_bytes(2, "big")
    ip_header[8] = 64
    ip_header[9] = 17
    ip_header[12:16] = ipv4_bytes(src_ip)
    ip_header[16:20] = ipv4_bytes(dst_ip)
    ip_header[10:12] = ipv4_checksum(bytes(ip_header)).to_bytes(2, "big")

    udp_header = bytearray(8)
    udp_header[0:2] = int(src_port).to_bytes(2, "big")
    udp_header[2:4] = int(dst_port).to_bytes(2, "big")
    udp_header[4:6] = udp_len.to_bytes(2, "big")
    udp_header[6:8] = b"\x00\x00"  # IPv4 UDP checksum disabled.

    frame = dst_mac + src_mac + b"\x08\x00" + bytes(ip_header) + bytes(udp_header) + payload
    return frame.ljust(60, b"\x00")


def decode_action_frame(frame: bytes) -> ActionFrame | None:
    if len(frame) < 54:
        return None
    if frame[12:14] != b"\x88\xb6":
        return None
    if frame[14:19] != b"SMNIC":
        return None

    return ActionFrame(
        dst_mac=format_mac(frame[0:6]),
        src_mac=format_mac(frame[6:12]),
        version=frame[19],
        action=frame[20] & 0x07,
        reason=frame[21],
        rule_reason=frame[22],
        valid=frame[23] & 0x01,
        symbol_id=int.from_bytes(frame[24:26], "big"),
        msg_seq=int.from_bytes(frame[26:34], "big"),
        order_ref=int.from_bytes(frame[34:42], "big"),
        price=int.from_bytes(frame[42:46], "big"),
        shares=int.from_bytes(frame[46:50], "big"),
        timestamp=int.from_bytes(frame[50:54], "big"),
        raw_len=len(frame),
    )


def describe_action(action: ActionFrame) -> str:
    action_name = ACTION_NAMES.get(action.action, f"unknown_{action.action}")
    reason_name = REASON_NAMES.get(action.reason, f"unknown_0x{action.reason:02x}")
    rule_name = RULE_REASON_NAMES.get(action.rule_reason, f"unknown_0x{action.rule_reason:02x}")
    return (
        f"action={action_name}({action.action}) "
        f"reason={reason_name}(0x{action.reason:02x}) "
        f"rule={rule_name}(0x{action.rule_reason:02x}) "
        f"valid={action.valid} symbol_id={action.symbol_id} "
        f"seq={action.msg_seq} order_ref=0x{action.order_ref:016x} "
        f"price={action.price} shares={action.shares} "
        f"timestamp=0x{action.timestamp:08x} "
        f"src={action.src_mac} dst={action.dst_mac} len={action.raw_len}"
    )


def list_interfaces(scapy) -> None:
    print("Scapy interfaces:")
    try:
        for iface in scapy.conf.ifaces.values():
            name = getattr(iface, "name", str(iface))
            description = getattr(iface, "description", "")
            mac = getattr(iface, "mac", "")
            print(f"  {name}  {mac}  {description}")
    except Exception:
        for name in scapy.get_if_list():
            print(f"  {name}")


def build_alert_frames(args) -> list[tuple[str, bytes]]:
    dst_mac = parse_mac(args.dst_mac)
    src_mac = parse_mac(args.src_mac)
    session = parse_session(args.session)

    frames: list[tuple[str, bytes]] = []
    if not args.no_config:
        cfg = config_payload(
            index=args.rule_index,
            field=RULE_CFG_FIELD_MAX_BID_LIVE,
            value=args.threshold,
        )
        frames.append(
            (
                f"config UDP/{CONFIG_PORT}: rule[{args.rule_index}].max_bid_live={args.threshold}",
                udp_ipv4_frame(
                    dst_mac=dst_mac,
                    src_mac=src_mac,
                    src_ip=args.src_ip,
                    dst_ip=args.dst_ip,
                    src_port=args.src_port,
                    dst_port=CONFIG_PORT,
                    payload=cfg,
                ),
            )
        )

    add = itch_add_order(
        symbol=args.symbol.encode("ascii").ljust(8, b" ")[:8],
        side=args.side.encode("ascii"),
        shares=args.shares,
        price=args.price,
        order_ref=args.order_ref,
    )
    market = mold_payload(session=session, seq=args.seq, messages=[add])
    frames.append(
        (
            f"market UDP/{MARKET_PORT}: Mold seq={args.seq}, ITCH Add {args.symbol.strip()} {args.side} shares={args.shares}",
            udp_ipv4_frame(
                dst_mac=dst_mac,
                src_mac=src_mac,
                src_ip=args.src_ip,
                dst_ip=args.dst_ip,
                src_port=args.src_port,
                dst_port=MARKET_PORT,
                payload=market,
            ),
        )
    )
    return frames


def build_gap_frames(args) -> list[tuple[str, bytes]]:
    dst_mac = parse_mac(args.dst_mac)
    src_mac = parse_mac(args.src_mac)
    session = parse_session(args.session)

    frames: list[tuple[str, bytes]] = []
    for seq in (args.seq, args.seq + 2):
        add = itch_add_order(
            symbol=args.symbol.encode("ascii").ljust(8, b" ")[:8],
            side=args.side.encode("ascii"),
            shares=args.gap_shares,
            price=args.price,
            order_ref=args.order_ref + seq,
        )
        market = mold_payload(session=session, seq=seq, messages=[add])
        frames.append(
            (
                f"market UDP/{MARKET_PORT}: Mold seq={seq}, creates gap before {args.seq + 2}",
                udp_ipv4_frame(
                    dst_mac=dst_mac,
                    src_mac=src_mac,
                    src_ip=args.src_ip,
                    dst_ip=args.dst_ip,
                    src_port=args.src_port,
                    dst_port=MARKET_PORT,
                    payload=market,
                ),
            )
        )
    return frames



def build_recover_frames(args) -> list[tuple[str, bytes]]:
    dst_mac = parse_mac(args.dst_mac)
    src_mac = parse_mac(args.src_mac)
    session = parse_session(args.session)

    frames: list[tuple[str, bytes]] = []
    if not args.no_config:
        cfg = config_payload(
            index=args.rule_index,
            field=RULE_CFG_FIELD_MAX_BID_LIVE,
            value=args.threshold,
        )
        frames.append(
            (
                f"config UDP/{CONFIG_PORT}: rule[{args.rule_index}].max_bid_live={args.threshold}",
                udp_ipv4_frame(
                    dst_mac=dst_mac,
                    src_mac=src_mac,
                    src_ip=args.src_ip,
                    dst_ip=args.dst_ip,
                    src_port=args.src_port,
                    dst_port=CONFIG_PORT,
                    payload=cfg,
                ),
            )
        )

    for seq, shares, label in (
        (args.seq, args.gap_shares, "initial contiguous packet"),
        (args.seq + 2, args.gap_shares, "future packet that creates the gap"),
        (args.seq + 1, args.shares, "retransmitted missing packet"),
    ):
        add = itch_add_order(
            symbol=args.symbol.encode("ascii").ljust(8, b" ")[:8],
            side=args.side.encode("ascii"),
            shares=shares,
            price=args.price,
            order_ref=args.order_ref + seq,
        )
        market = mold_payload(session=session, seq=seq, messages=[add])
        frames.append(
            (
                f"market UDP/{MARKET_PORT}: Mold seq={seq}, {label}, shares={shares}",
                udp_ipv4_frame(
                    dst_mac=dst_mac,
                    src_mac=src_mac,
                    src_ip=args.src_ip,
                    dst_ip=args.dst_ip,
                    src_port=args.src_port,
                    dst_port=MARKET_PORT,
                    payload=market,
                ),
            )
        )
    return frames
def send_and_capture(scapy, args, frames: list[tuple[str, bytes]], expected: int) -> list[ActionFrame]:
    seen: list[ActionFrame] = []

    def on_packet(packet) -> None:
        decoded = decode_action_frame(bytes(packet))
        if decoded is None:
            return
        seen.append(decoded)
        print(f"[rx {len(seen)}] {describe_action(decoded)}")

    iface = args.iface or scapy.conf.iface
    print(f"Using interface: {iface}")

    sniffer = scapy.AsyncSniffer(iface=iface, prn=on_packet, store=False)
    try:
        sniffer.start()
    except Exception as exc:
        print(f"Could not start packet capture: {exc}", file=sys.stderr)
        raise SystemExit(3) from exc

    try:
        time.sleep(args.prelisten)
        for label, frame in frames:
            print(f"[tx] {label} ({len(frame)} bytes)")
            if not args.dry_run:
                scapy.sendp(frame, iface=iface, verbose=False)
            time.sleep(args.inter_frame_delay)

        deadline = time.time() + args.timeout
        while time.time() < deadline and len(seen) < expected:
            time.sleep(0.05)
    finally:
        try:
            sniffer.stop()
        except Exception:
            pass

    return seen


def listen_only(scapy, args) -> None:
    seen: list[ActionFrame] = []

    def on_packet(packet) -> None:
        decoded = decode_action_frame(bytes(packet))
        if decoded is None:
            return
        seen.append(decoded)
        print(f"[rx {len(seen)}] {describe_action(decoded)}")

    iface = args.iface or scapy.conf.iface
    print(f"Listening on interface: {iface}")
    print("Press Ctrl+C to stop.")
    try:
        scapy.sniff(iface=iface, prn=on_packet, store=False)
    except KeyboardInterrupt:
        print(f"\nCaptured {len(seen)} SmartNIC action frame(s).")


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Send SmartNIC hardware test packets and decode board action frames."
    )
    parser.add_argument("--list-ifaces", action="store_true", help="list Scapy capture interfaces and exit")
    parser.add_argument("--iface", help="Scapy interface name/GUID for the wired NIC connected to the board")
    parser.add_argument("--mode", choices=("alert", "gap", "recover", "recovery", "listen"), default="alert")
    parser.add_argument("--dry-run", action="store_true", help="build packets and start capture without transmitting")

    parser.add_argument("--src-mac", default="de:ad:be:ef:fe:ed", help="source MAC used in transmitted frames")
    parser.add_argument("--dst-mac", default="ff:ff:ff:ff:ff:ff", help="destination MAC used in transmitted frames")
    parser.add_argument("--src-ip", default="192.168.2.1")
    parser.add_argument("--dst-ip", default="192.168.2.99")
    parser.add_argument("--src-port", type=int, default=1234)

    parser.add_argument("--session", default="SMARTNIC01", help="MoldUDP64 session, up to 10 ASCII bytes")
    parser.add_argument("--seq", type=parse_int, default=200, help="MoldUDP64 first sequence number")
    parser.add_argument("--symbol", default="AAPL", help="ITCH stock symbol; default maps to RTL watch symbol ID 1")
    parser.add_argument("--side", choices=("B", "S"), default="B")
    parser.add_argument("--shares", type=parse_int, default=1000)
    parser.add_argument("--gap-shares", type=parse_int, default=100)
    parser.add_argument("--price", type=parse_int, default=1_234_500)
    parser.add_argument("--order-ref", type=parse_int, default=0x1122334455667788)

    parser.add_argument("--no-config", action="store_true", help="do not send the UDP/9001 threshold config packet")
    parser.add_argument("--rule-index", type=int, default=0, help="rule table index to configure; 0 is AAPL")
    parser.add_argument("--threshold", type=parse_int, default=500, help="max bid-live threshold for alert mode")

    parser.add_argument("--timeout", type=float, default=3.0, help="seconds to wait for board response")
    parser.add_argument("--prelisten", type=float, default=0.25, help="seconds to listen before first TX frame")
    parser.add_argument("--inter-frame-delay", type=float, default=0.10)
    parser.add_argument("--expect", type=int, help="number of action frames to wait for before exiting")
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    scapy = require_scapy()

    if args.list_ifaces:
        list_interfaces(scapy)
        return 0

    if args.mode == "listen":
        listen_only(scapy, args)
        return 0

    if args.mode == "gap":
        frames = build_gap_frames(args)
    elif args.mode in ("recover", "recovery"):
        frames = build_recover_frames(args)
    else:
        frames = build_alert_frames(args)
    expected = args.expect
    if expected is None:
        if args.mode == "gap":
            expected = 2
        elif args.mode in ("recover", "recovery"):
            expected = 3
        else:
            expected = 1

    seen = send_and_capture(scapy, args, frames, expected)

    if args.dry_run:
        print("Dry run complete; no frames were transmitted.")
        return 0

    if len(seen) < expected:
        print(
            f"Timed out after {args.timeout:.1f}s: captured {len(seen)} of {expected} expected action frame(s).",
            file=sys.stderr,
        )
        return 1

    print(f"Captured {len(seen)} SmartNIC action frame(s).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

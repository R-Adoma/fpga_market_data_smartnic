import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ReadOnly, RisingEdge, Timer, with_timeout

from verification.axis import AxisByteBus, AxisByteDriver, AxisByteMonitor
from verification.codecs import decode_tx_action
from verification.transactions import AxisFrame


CTRL_ACTION_ALERT = 1
CTRL_ACTION_RISK_BLOCK = 2
CTRL_ACTION_RECOVERY_REQUEST = 3
CTRL_ACTION_STATE_RESET = 4
CTRL_REASON_RULE_ALERT = 0x01
CTRL_REASON_GAP = 0x03
CTRL_REASON_UNHEALTHY = 0x07
CTRL_REASON_CACHE_MISS = 0x0B
CTRL_REASON_RECOVERY_REQUEST = 0x0C
CTRL_REASON_SESSION_CHANGE = 0x06
RULE_REASON_BID_SIZE = 0x03


def common_itch_header(msg_type, *, stock_locate=0x1234, tracking=0x5678, timestamp=0x010203040506):
    data = bytearray()
    data.append(ord(msg_type))
    data += stock_locate.to_bytes(2, "big")
    data += tracking.to_bytes(2, "big")
    data += timestamp.to_bytes(6, "big")
    return data


def itch_add_order(*, symbol=b"AAPL    ", side=b"B", shares=1000, price=1234500, order_ref=0x1122334455667788):
    data = common_itch_header("A")
    data += order_ref.to_bytes(8, "big")
    data += side
    data += shares.to_bytes(4, "big")
    data += symbol
    data += price.to_bytes(4, "big")
    return bytes(data)


def itch_order_cancel(*, order_ref=0x1122334455667788, cancelled_shares=100):
    data = common_itch_header("X")
    data += order_ref.to_bytes(8, "big")
    data += cancelled_shares.to_bytes(4, "big")
    return bytes(data)


def mold_payload(*, session=b"SMARTNIC01", seq=1, messages=None):
    messages = [] if messages is None else messages
    payload = bytearray()
    payload += session[:10].ljust(10, b" ")
    payload += int(seq).to_bytes(8, "big")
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
    frame[36:38] = int(dst_port).to_bytes(2, "big")
    frame[38:40] = (8 + len(udp_payload)).to_bytes(2, "big")
    frame[42 : 42 + len(udp_payload)] = udp_payload
    return bytes(frame)


async def reset_dut(dut):
    dut.rx_rst.value = 1
    dut.decision_rst.value = 1
    dut.s_axis_rx_tdata.value = 0
    dut.s_axis_rx_tkeep.value = 1
    dut.s_axis_rx_tvalid.value = 0
    dut.s_axis_rx_tlast.value = 0
    dut.s_axis_rx_tuser.value = 0
    dut.m_axis_tx_tready.value = 1

    for _ in range(5):
        await RisingEdge(dut.rx_clk)
    for _ in range(5):
        await RisingEdge(dut.decision_clk)

    dut.rx_rst.value = 0
    dut.decision_rst.value = 0
    await RisingEdge(dut.rx_clk)
    await RisingEdge(dut.decision_clk)


async def send_frame(dut, frame):
    for index, byte in enumerate(frame):
        dut.s_axis_rx_tdata.value = byte
        dut.s_axis_rx_tkeep.value = 1
        dut.s_axis_rx_tvalid.value = 1
        dut.s_axis_rx_tlast.value = int(index == len(frame) - 1)
        dut.s_axis_rx_tuser.value = 0

        while True:
            await ReadOnly()
            ready = int(dut.s_axis_rx_tready.value)
            await RisingEdge(dut.rx_clk)
            if ready:
                break

    dut.s_axis_rx_tvalid.value = 0
    dut.s_axis_rx_tlast.value = 0
    dut.s_axis_rx_tuser.value = 0


async def collect_tx_frame(dut, max_cycles=600):
    frame = []
    for _ in range(max_cycles):
        await ReadOnly()
        if int(dut.m_axis_tx_tvalid.value) and int(dut.m_axis_tx_tready.value):
            frame.append(int(dut.m_axis_tx_tdata.value))
            if int(dut.m_axis_tx_tlast.value):
                await RisingEdge(dut.decision_clk)
                return bytes(frame)
        await RisingEdge(dut.decision_clk)

    raise AssertionError("Timed out waiting for smartnic_core TX frame")


async def wait_cycles(clk, cycles):
    for _ in range(cycles):
        await RisingEdge(clk)


def tx_action(frame):
    return frame[20]


def tx_reason(frame):
    return frame[21]


def tx_rule_reason(frame):
    return frame[22]


def tx_symbol_id(frame):
    return int.from_bytes(frame[24:26], "big")


def tx_msg_seq(frame):
    return int.from_bytes(frame[26:34], "big")


async def collect_tx_frames(dut, count, max_cycles=1600):
    frames = []
    for _ in range(count):
        frames.append(await collect_tx_frame(dut, max_cycles=max_cycles))
    return frames


async def set_bid_live_threshold(dut, value):
    # Field 1 is max_bid_live_shares for watched symbol index 0 (AAPL).
    cfg = config_payload(index=0, field=1, value=value)
    await send_frame(dut, make_udp_frame(dst_port=9001, udp_payload=cfg))
    await wait_cycles(dut.decision_clk, 80)


async def send_aapl_add(dut, *, seq, order_ref, shares):
    payload = mold_payload(seq=seq, messages=[itch_add_order(order_ref=order_ref, shares=shares)])
    await send_frame(dut, make_udp_frame(dst_port=9000, udp_payload=payload))


async def send_cancel(dut, *, seq, order_ref, cancelled_shares):
    payload = mold_payload(
        seq=seq,
        messages=[
            itch_order_cancel(
                order_ref=order_ref,
                cancelled_shares=cancelled_shares,
            )
        ],
    )
    await send_frame(dut, make_udp_frame(dst_port=9000, udp_payload=payload))


def action_tuple(frame):
    return (tx_action(frame), tx_reason(frame), tx_msg_seq(frame))


@cocotb.test()
async def clean_event_crosses_cdc_without_spurious_tx(dut):
    cocotb.start_soon(Clock(dut.rx_clk, 8, unit="ns").start())
    cocotb.start_soon(Clock(dut.decision_clk, 5, unit="ns").start())
    await reset_dut(dut)

    payload = mold_payload(seq=100, messages=[itch_add_order(shares=100)])
    await send_frame(dut, make_udp_frame(dst_port=9000, udp_payload=payload))
    await wait_cycles(dut.decision_clk, 300)

    assert int(dut.event_fifo_overflow.value) == 0
    assert int(dut.config_fifo_overflow.value) == 0
    assert int(dut.m_axis_tx_tvalid.value) == 0


@cocotb.test()
async def config_crosses_cdc_then_later_event_emits_alert_packet(dut):
    cocotb.start_soon(Clock(dut.rx_clk, 8, unit="ns").start())
    cocotb.start_soon(Clock(dut.decision_clk, 5, unit="ns").start())
    await reset_dut(dut)

    await set_bid_live_threshold(dut, 500)

    rx_driver = AxisByteDriver(AxisByteBus.from_prefix(dut, "s_axis_rx"), dut.rx_clk)
    tx_monitor = AxisByteMonitor(
        AxisByteBus.from_prefix(dut, "m_axis_tx"),
        dut.decision_clk,
        reset=dut.decision_rst,
        name="smartnic TX",
    )
    tx_monitor.start()

    payload = mold_payload(seq=200, messages=[itch_add_order(shares=1000)])
    await rx_driver.send(AxisFrame(data=make_udp_frame(dst_port=9000, udp_payload=payload)))
    observed = await with_timeout(tx_monitor.get(), 20, "us")
    action = decode_tx_action(observed.frame.data)

    assert action.action == CTRL_ACTION_ALERT
    assert action.reason == CTRL_REASON_RULE_ALERT
    assert action.rule_reason == RULE_REASON_BID_SIZE
    assert action.symbol_id == 1
    assert action.message_sequence == 200


@cocotb.test()
async def mold_gap_emits_recovery_request_packet(dut):
    cocotb.start_soon(Clock(dut.rx_clk, 8, unit="ns").start())
    cocotb.start_soon(Clock(dut.decision_clk, 5, unit="ns").start())
    await reset_dut(dut)

    first = mold_payload(seq=100, messages=[itch_add_order(order_ref=0x1000, shares=100)])
    await send_frame(dut, make_udp_frame(dst_port=9000, udp_payload=first))
    await wait_cycles(dut.decision_clk, 120)

    skipped = mold_payload(seq=102, messages=[itch_add_order(order_ref=0x1002, shares=100)])
    await send_frame(dut, make_udp_frame(dst_port=9000, udp_payload=skipped))

    frames = await collect_tx_frames(dut, 2)
    actions = [action_tuple(frame) for frame in frames]

    assert (CTRL_ACTION_ALERT, CTRL_REASON_GAP, 102) in actions
    assert (CTRL_ACTION_RECOVERY_REQUEST, CTRL_REASON_RECOVERY_REQUEST, 101) in actions


@cocotb.test()
async def missing_sequence_retransmit_replays_before_held_future_event(dut):
    cocotb.start_soon(Clock(dut.rx_clk, 8, unit="ns").start())
    cocotb.start_soon(Clock(dut.decision_clk, 5, unit="ns").start())
    await reset_dut(dut)

    await set_bid_live_threshold(dut, 50)

    await send_aapl_add(dut, seq=100, order_ref=0x1000, shares=10)
    await wait_cycles(dut.decision_clk, 160)

    await send_aapl_add(dut, seq=102, order_ref=0x1002, shares=20)
    first_frames = await collect_tx_frames(dut, 2)
    first_actions = [action_tuple(frame) for frame in first_frames]

    assert (CTRL_ACTION_ALERT, CTRL_REASON_GAP, 102) in first_actions
    assert (CTRL_ACTION_RECOVERY_REQUEST, CTRL_REASON_RECOVERY_REQUEST, 101) in first_actions

    replay_task = cocotb.start_soon(collect_tx_frame(dut, max_cycles=3200))
    await send_aapl_add(dut, seq=101, order_ref=0x1001, shares=100)
    replay_frame = await replay_task

    assert tx_action(replay_frame) == CTRL_ACTION_ALERT
    assert tx_reason(replay_frame) == CTRL_REASON_RULE_ALERT
    assert tx_rule_reason(replay_frame) == RULE_REASON_BID_SIZE
    assert tx_msg_seq(replay_frame) == 101

    # The held seq102 add must be replayed into the controller/cache before
    # normal processing resumes.  Prove that by cancelling seq102's order:
    # if the held event was not inserted into the order cache, this becomes a
    # cache-miss alert instead of a rule alert.
    cancel_task = cocotb.start_soon(collect_tx_frame(dut, max_cycles=3200))
    await send_cancel(dut, seq=103, order_ref=0x1002, cancelled_shares=5)
    cancel_frame = await cancel_task

    assert tx_action(cancel_frame) == CTRL_ACTION_ALERT
    assert tx_reason(cancel_frame) != CTRL_REASON_CACHE_MISS
    assert tx_reason(cancel_frame) == CTRL_REASON_RULE_ALERT
    assert tx_rule_reason(cancel_frame) == RULE_REASON_BID_SIZE
    assert tx_msg_seq(cancel_frame) == 103


@cocotb.test()
async def multi_packet_gap_emits_one_recovery_request_per_missing_sequence(dut):
    cocotb.start_soon(Clock(dut.rx_clk, 8, unit="ns").start())
    cocotb.start_soon(Clock(dut.decision_clk, 5, unit="ns").start())
    await reset_dut(dut)

    await send_aapl_add(dut, seq=100, order_ref=0x2000, shares=10)
    await wait_cycles(dut.decision_clk, 160)

    await send_aapl_add(dut, seq=104, order_ref=0x2004, shares=10)
    frames = await collect_tx_frames(dut, 4, max_cycles=3200)
    actions = [action_tuple(frame) for frame in frames]

    assert (CTRL_ACTION_ALERT, CTRL_REASON_GAP, 104) in actions
    assert (CTRL_ACTION_RECOVERY_REQUEST, CTRL_REASON_RECOVERY_REQUEST, 101) in actions
    assert (CTRL_ACTION_RECOVERY_REQUEST, CTRL_REASON_RECOVERY_REQUEST, 102) in actions
    assert (CTRL_ACTION_RECOVERY_REQUEST, CTRL_REASON_RECOVERY_REQUEST, 103) in actions


@cocotb.test()
async def parse_error_during_recovery_fails_closed_with_unhealthy_packet(dut):
    cocotb.start_soon(Clock(dut.rx_clk, 8, unit="ns").start())
    cocotb.start_soon(Clock(dut.decision_clk, 5, unit="ns").start())
    await reset_dut(dut)

    await send_aapl_add(dut, seq=100, order_ref=0x3000, shares=10)
    await wait_cycles(dut.decision_clk, 160)

    await send_aapl_add(dut, seq=102, order_ref=0x3002, shares=10)
    gap_frames = await collect_tx_frames(dut, 2)
    gap_actions = [action_tuple(frame) for frame in gap_frames]
    assert (CTRL_ACTION_RECOVERY_REQUEST, CTRL_REASON_RECOVERY_REQUEST, 101) in gap_actions

    # Valid UDP/9000 frame but malformed MoldUDP64 payload while recovery is active.
    frame_task = cocotb.start_soon(collect_tx_frame(dut, max_cycles=2400))
    await send_frame(dut, make_udp_frame(dst_port=9000, udp_payload=b"bad"))
    frame = await frame_task

    assert tx_action(frame) == CTRL_ACTION_RISK_BLOCK
    assert tx_reason(frame) == CTRL_REASON_UNHEALTHY


@cocotb.test()
async def clean_new_session_rearms_unhealthy_recovery(dut):
    """Same-session traffic stays blocked; a clean new session rearms recovery."""
    cocotb.start_soon(Clock(dut.rx_clk, 8, unit="ns").start())
    cocotb.start_soon(Clock(dut.decision_clk, 8, unit="ns").start())
    await reset_dut(dut)

    await send_aapl_add(dut, seq=100, order_ref=0x4000, shares=10)
    await wait_cycles(dut.decision_clk, 160)

    # Nine missing messages exceed the configured recovery depth of eight.
    await send_aapl_add(dut, seq=110, order_ref=0x4010, shares=10)
    await wait_cycles(dut.decision_clk, 120)
    assert int(dut.recovery_feed_unhealthy.value) == 1

    # A well-formed packet in the damaged session must not restore trust.
    await send_aapl_add(dut, seq=111, order_ref=0x4011, shares=10)
    await wait_cycles(dut.decision_clk, 80)
    assert int(dut.recovery_feed_unhealthy.value) == 1

    # A different, clean Mold session is the explicit rearm boundary.
    new_session = mold_payload(
        session=b"SMARTNIC02",
        seq=1,
        messages=[itch_add_order(order_ref=0x5001, shares=10)],
    )
    await send_frame(dut, make_udp_frame(dst_port=9000, udp_payload=new_session))
    await wait_cycles(dut.decision_clk, 40)

    assert int(dut.recovery_feed_unhealthy.value) == 0
    assert int(dut.recovery_active.value) == 0
    assert int(dut.recovery_missing_count.value) == 0

    # Allow any already-buffered unhealthy/status actions to drain, then prove
    # useful processing resumes in the new observation epoch.
    await wait_cycles(dut.decision_clk, 700)
    await set_bid_live_threshold(dut, 5)

    resumed = mold_payload(
        session=b"SMARTNIC02",
        seq=2,
        messages=[itch_add_order(order_ref=0x5002, shares=10)],
    )
    resumed_task = cocotb.start_soon(collect_tx_frame(dut, max_cycles=3200))
    await send_frame(dut, make_udp_frame(dst_port=9000, udp_payload=resumed))
    resumed_frame = await resumed_task

    assert tx_action(resumed_frame) == CTRL_ACTION_ALERT
    assert tx_reason(resumed_frame) == CTRL_REASON_RULE_ALERT
    assert tx_rule_reason(resumed_frame) == RULE_REASON_BID_SIZE
    assert tx_msg_seq(resumed_frame) == 2

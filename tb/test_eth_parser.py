import cocotb 
from cocotb.clock import Clock
from cocotb.triggers import ReadOnly, RisingEdge, Timer
import random

def bits(value, msb, lsb=None):
    """Extract an inclusive bit range from an integer."""
    if lsb is None:
        lsb = msb
    width = msb - lsb + 1
    return (value >> lsb) & ((1 << width) - 1)


def decode_packet_meta(dut):
    """Decode the packed SystemVerilog packet_meta_t exposed by Icarus VPI."""
    value = int(dut.meta_out.value)
    return {
        "meta_valid":        bits(value, 285),
        "meta_parse_error":  bits(value, 284),
        "meta_eth_is_ipv4":  bits(value, 283),
        "meta_ip_is_udp":    bits(value, 282),
        "meta_dst_mac":      bits(value, 281, 234),
        "meta_src_mac":      bits(value, 233, 186),
        "meta_eth_type":     bits(value, 185, 170),
        "meta_frame_length": bits(value, 169, 154),
        "meta_src_ip":       bits(value, 153, 122),
        "meta_dst_ip":       bits(value, 121, 90),
        "meta_src_port":     bits(value, 89, 74),
        "meta_dst_port":     bits(value, 73, 58),
        "meta_udp_length":   bits(value, 57, 42),
        "meta_rule_match":   bits(value, 41),
        "meta_rule_id":      bits(value, 40, 33),
        "meta_drop":         bits(value, 32),
        "meta_ingress_ts":   bits(value, 31, 0),
    }

def generate_random_packet():
    dst_mac = random.randbytes(6)
    src_mac = random.randbytes(6)
    ethertype = b"\x08\x00" if random.randrange(5) == 0 else random.randbytes(2)
    payload = random.randbytes(random.randint(0, 128))
    return dst_mac + src_mac + ethertype + payload

def expected_out(frame, has_tuser_error=False):
    ethertype = int.from_bytes(frame[12:14], byteorder="big")
    return {
        "meta_valid": 1,
        "meta_dst_mac": int.from_bytes(frame[0:6], byteorder="big"),
        "meta_src_mac": int.from_bytes(frame[6:12], byteorder="big"),
        "meta_eth_type": ethertype,
        "meta_eth_is_ipv4": int(ethertype == 0x0800),
        "meta_frame_length": len(frame),
        "meta_parse_error": int(has_tuser_error),
    }


def check_expected_meta(got, expected, case_id):
    for field, expected_value in expected.items():
        assert got[field] == expected_value, (
            f"case {case_id}: {field}: expected 0x{expected_value:X}, "
            f"got 0x{got[field]:X}"
        )





# Reset the DUT and drive default AXI inputs.
async def reset_dut(dut):
    dut.rst.value = 1
    dut.s_axis_tvalid.value = 0
    dut.s_axis_tdata.value = 0
    dut.s_axis_tlast.value = 0
    dut.s_axis_tuser.value = 0
    dut.m_axis_tready.value = 1
    dut.ingress_ts.value = 0x12345678

    for _ in range(3):
        await RisingEdge(dut.clk)
    
    dut.rst.value = 0
    await RisingEdge(dut.clk)


async def leave_read_only():
    """Return to a phase where the testbench may drive signals."""
    await Timer(1, unit="ps")


async def send_frame(
    dut,
    frame: bytes,
    tuser_error_index=None,
    stall_cycles_by_index=None,
    random_stall_probability=0.0,
    idle_after=True,
):
    stall_cycles_by_index = stall_cycles_by_index or {}

    for index, byte in enumerate(frame):
        dut.s_axis_tdata.value = byte 
        dut.s_axis_tvalid.value = 1
        dut.s_axis_tlast.value = int(index == len(frame) - 1)
        dut.s_axis_tuser.value = int(index == tuser_error_index)

        stalls_remaining = stall_cycles_by_index.get(index, 0)

        # Wait for an AXI handshake. Keep the current beat stable while the
        # downstream side applies backpressure.
        while True:
            should_stall = stalls_remaining > 0 or (
                random_stall_probability
                and random.random() < random_stall_probability
            )
            dut.m_axis_tready.value = int(not should_stall)

            await RisingEdge(dut.clk)

            if should_stall:
                stalls_remaining -= int(stalls_remaining > 0)
                continue

            if dut.s_axis_tready.value:
                break

    if idle_after:
        dut.s_axis_tvalid.value = 0
        dut.s_axis_tlast.value = 0
        dut.s_axis_tuser.value = 0

    dut.m_axis_tready.value = 1


async def send_frames_back_to_back(dut, frames):
    """Send frames with no idle clock cycle between TLAST and the next byte."""
    observed = []

    for frame_index, frame in enumerate(frames):
        await send_frame(dut, frame, idle_after=(frame_index == len(frames) - 1))
        await ReadOnly()
        observed.append(decode_packet_meta(dut))

        if frame_index != len(frames) - 1:
            await leave_read_only()

    return observed


def make_frame(length=60, ethertype=0x0800, seed=0):
    assert length >= 14
    dst_mac = bytes.fromhex("020000000001")
    src_mac = bytes.fromhex("deadbeeffeed")
    header = dst_mac + src_mac + ethertype.to_bytes(2, byteorder="big")
    payload = bytes((seed + index) & 0xFF for index in range(length - 14))
    return header + payload


@cocotb.test()
async def parses_ethernet_header(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    frame = bytes.fromhex(
        "020000000001"  # destination MAC
        "deadbeeffeed"  # source MAC
        "0800"          # EtherType: IPv4
        "4500002e"      # arbitrary payload bytes 
    )

    await send_frame(dut, frame)
    await ReadOnly()

    meta = decode_packet_meta(dut)

    assert meta["meta_valid"] == 1
    assert meta["meta_dst_mac"] == 0x020000000001
    assert meta["meta_src_mac"] == 0xDEADBEEFFEED
    assert meta["meta_eth_type"] == 0x0800
    assert meta["meta_eth_is_ipv4"] == 1
    assert meta["meta_frame_length"] == len(frame)
    assert meta["meta_parse_error"] == 0

@cocotb.test()
async def random_regression(dut):
    # Generate random frames and compare parsed metadata against the software model.
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    error_cases = 0

    for case_id in range(250):
        frame = generate_random_packet()

        # Inject tuser on roughly one in 32 frames. Force the first case to
        # carry an error so this behavior is covered on every regression run.
        inject_tuser_error = (case_id == 0) or (random.randrange(32) == 0)
        tuser_error_index = random.randrange(len(frame)) if inject_tuser_error else None

        if inject_tuser_error:
            error_cases += 1

        await send_frame(dut, frame, tuser_error_index=tuser_error_index)
        await ReadOnly()

        got = decode_packet_meta(dut)
        expected = expected_out(frame, has_tuser_error=inject_tuser_error)
        check_expected_meta(got, expected, case_id)

        # Move out of the read-only phase before driving the next frame.
        await leave_read_only()

    dut._log.info("random regression passed: 250 frames, %d tuser errors", error_cases)


@cocotb.test()
async def header_length_boundaries(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    runt = bytes.fromhex("020000000001deadbeeffeed08")
    assert len(runt) == 13
    await send_frame(dut, runt)
    await ReadOnly()

    runt_meta = decode_packet_meta(dut)
    assert runt_meta["meta_valid"] == 1
    assert runt_meta["meta_frame_length"] == 13
    assert runt_meta["meta_parse_error"] == 1

    await leave_read_only()

    minimum_header = make_frame(length=14)
    await send_frame(dut, minimum_header)
    await ReadOnly()
    check_expected_meta(
        decode_packet_meta(dut),
        expected_out(minimum_header),
        "valid 14-byte header",
    )


@cocotb.test()
async def minimum_ethernet_frame(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    frame = make_frame(length=60)
    await send_frame(dut, frame)
    await ReadOnly()

    check_expected_meta(decode_packet_meta(dut), expected_out(frame), "60-byte frame")


@cocotb.test()
async def back_to_back_frames_without_idle_cycles(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    frames = [
        make_frame(length=60, ethertype=0x0800, seed=0x10),
        make_frame(length=74, ethertype=0x86DD, seed=0x20),
        make_frame(length=14, ethertype=0x0806, seed=0x30),
        make_frame(length=128, ethertype=0x0800, seed=0x40),
    ]

    observed = await send_frames_back_to_back(dut, frames)

    for case_id, (frame, got) in enumerate(zip(frames, observed)):
        check_expected_meta(got, expected_out(frame), f"back-to-back {case_id}")


@cocotb.test()
async def backpressure_during_header(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    frame = make_frame(length=96)
    await send_frame(
        dut,
        frame,
        stall_cycles_by_index={
            0: 2,   # destination MAC
            5: 3,   # destination MAC
            6: 2,   # source MAC
            11: 3,  # source MAC
            12: 4,  # EtherType high byte
            13: 4,  # EtherType low byte
        },
        random_stall_probability=0.10,
    )
    await ReadOnly()

    check_expected_meta(decode_packet_meta(dut), expected_out(frame), "backpressure")


@cocotb.test()
async def tuser_first_middle_and_final_byte(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    frame = make_frame(length=60)
    for case_id, error_index in (
        ("first", 0),
        ("middle", len(frame) // 2),
        ("final", len(frame) - 1),
    ):
        await send_frame(dut, frame, tuser_error_index=error_index)
        await ReadOnly()
        check_expected_meta(
            decode_packet_meta(dut),
            expected_out(frame, has_tuser_error=True),
            f"tuser {case_id}",
        )
        await leave_read_only()


@cocotb.test()
async def reset_during_partial_frame(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    partial_frame = make_frame(length=60)

    # Start a frame but deliberately stop before TLAST.
    for byte in partial_frame[:9]:
        dut.s_axis_tdata.value = byte
        dut.s_axis_tvalid.value = 1
        dut.s_axis_tlast.value = 0
        dut.s_axis_tuser.value = 0
        await RisingEdge(dut.clk)

    await reset_dut(dut)

    clean_frame = make_frame(length=60, ethertype=0x0806, seed=0x80)
    await send_frame(dut, clean_frame)
    await ReadOnly()

    check_expected_meta(
        decode_packet_meta(dut),
        expected_out(clean_frame),
        "clean frame after mid-frame reset",
    )

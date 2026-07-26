import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge


MOLD_MSG_META_FIELDS = [
    ("meta_valid", 1),
    ("meta_session", 80),
    ("meta_msg_seq", 64),
    ("meta_msg_index", 16),
    ("meta_msg_length", 16),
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


def encode_mold_msg_meta(*, seq=1000, index=0, length=0):
    return _encode(
        MOLD_MSG_META_FIELDS,
        {
            "meta_valid": 1,
            "meta_session": int.from_bytes(b"ITCHTEST01", "big"),
            "meta_msg_seq": seq,
            "meta_msg_index": index,
            "meta_msg_length": length,
        },
    )


def decode_event(dut):
    return _decode(dut.event_meta_out.value, ITCH_EVENT_FIELDS)


def common_header(msg_type, *, stock_locate=0x1234, tracking=0x5678, timestamp=0x010203040506):
    data = bytearray()
    data.append(ord(msg_type))
    data += stock_locate.to_bytes(2, "big")
    data += tracking.to_bytes(2, "big")
    data += timestamp.to_bytes(6, "big")
    return data


def add_order(msg_type="A"):
    data = common_header(msg_type)
    data += (0x1122334455667788).to_bytes(8, "big")
    data += b"B"
    data += (1000).to_bytes(4, "big")
    data += b"AAPL    "
    data += (1234500).to_bytes(4, "big")
    if msg_type == "F":
        data += b"MPID"
    return bytes(data)


def executed_with_price():
    data = common_header("C")
    data += (0x0102030405060708).to_bytes(8, "big")
    data += (75).to_bytes(4, "big")
    data += (0xAABBCCDDEEFF0011).to_bytes(8, "big")
    data += b"Y"
    data += (1234600).to_bytes(4, "big")
    return bytes(data)


def cancel_message():
    data = common_header("X")
    data += (0x1111222233334444).to_bytes(8, "big")
    data += (25).to_bytes(4, "big")
    return bytes(data)


def delete_message():
    data = common_header("D")
    data += (0x5555666677778888).to_bytes(8, "big")
    return bytes(data)


def replace_message():
    data = common_header("U")
    data += (0x1111111111111111).to_bytes(8, "big")
    data += (0x2222222222222222).to_bytes(8, "big")
    data += (500).to_bytes(4, "big")
    data += (900100).to_bytes(4, "big")
    return bytes(data)


async def reset_dut(dut):
    dut.rst.value = 1
    dut.s_axis_tdata.value = 0
    dut.s_axis_tvalid.value = 0
    dut.s_axis_tlast.value = 0
    dut.s_axis_tuser.value = 0
    dut.msg_meta_in.value = encode_mold_msg_meta()
    for _ in range(3):
        await RisingEdge(dut.clk)
    dut.rst.value = 0
    await RisingEdge(dut.clk)


async def send_message(dut, message, *, seq=1000, index=0, declared_len=None, tuser_last=0):
    if declared_len is None:
        declared_len = len(message)
    dut.msg_meta_in.value = encode_mold_msg_meta(seq=seq, index=index, length=declared_len)

    for i, byte in enumerate(message):
        dut.s_axis_tdata.value = byte
        dut.s_axis_tvalid.value = 1
        dut.s_axis_tlast.value = int(i == len(message) - 1)
        dut.s_axis_tuser.value = int(tuser_last and i == len(message) - 1)
        await RisingEdge(dut.clk)

    dut.s_axis_tvalid.value = 0
    dut.s_axis_tlast.value = 0
    dut.s_axis_tuser.value = 0

    await RisingEdge(dut.clk)
    return decode_event(dut)


@cocotb.test()
async def decodes_add_order_and_mpid_variant(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    event = await send_message(dut, add_order("A"), seq=42, index=3)
    assert event["event_valid"] == 1
    assert event["parse_error"] == 0
    assert event["msg_type"] == ord("A")
    assert event["msg_seq"] == 42
    assert event["msg_index"] == 3
    assert event["order_ref"] == 0x1122334455667788
    assert event["side"] == ord("B")
    assert event["shares"] == 1000
    assert event["stock"] == int.from_bytes(b"AAPL    ", "big")
    assert event["price"] == 1234500

    event = await send_message(dut, add_order("F"), seq=43, index=4)
    assert event["event_valid"] == 1
    assert event["parse_error"] == 0
    assert event["msg_type"] == ord("F")
    assert event["price"] == 1234500


@cocotb.test()
async def decodes_execute_cancel_delete_replace_and_system(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    event = await send_message(dut, executed_with_price(), seq=50)
    assert event["parse_error"] == 0
    assert event["msg_type"] == ord("C")
    assert event["order_ref"] == 0x0102030405060708
    assert event["executed_shares"] == 75
    assert event["price"] == 1234600

    event = await send_message(dut, cancel_message(), seq=51)
    assert event["parse_error"] == 0
    assert event["msg_type"] == ord("X")
    assert event["order_ref"] == 0x1111222233334444
    assert event["shares"] == 25

    event = await send_message(dut, delete_message(), seq=52)
    assert event["parse_error"] == 0
    assert event["msg_type"] == ord("D")
    assert event["order_ref"] == 0x5555666677778888

    event = await send_message(dut, replace_message(), seq=53)
    assert event["parse_error"] == 0
    assert event["msg_type"] == ord("U")
    assert event["order_ref"] == 0x1111111111111111
    assert event["new_order_ref"] == 0x2222222222222222
    assert event["shares"] == 500
    assert event["price"] == 900100

    system = common_header("S") + b"O"
    event = await send_message(dut, system, seq=54)
    assert event["parse_error"] == 0
    assert event["msg_type"] == ord("S")
    assert event["event_code"] == ord("O")


@cocotb.test()
async def flags_unsupported_bad_length_and_tuser(dut):
    cocotb.start_soon(Clock(dut.clk, 5, unit="ns").start())
    await reset_dut(dut)

    event = await send_message(dut, common_header("Z"), seq=60)
    assert event["event_valid"] == 1
    assert event["unsupported"] == 1
    assert event["parse_error"] == 1

    event = await send_message(dut, add_order("A")[:-1], seq=61, declared_len=36)
    assert event["event_valid"] == 1
    assert event["unsupported"] == 0
    assert event["parse_error"] == 1

    event = await send_message(dut, add_order("A"), seq=62, tuser_last=1)
    assert event["event_valid"] == 1
    assert event["parse_error"] == 1

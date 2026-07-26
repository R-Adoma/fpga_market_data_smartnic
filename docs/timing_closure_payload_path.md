# Payload Path Timing Closure

## Context

The first full-PL SmartNIC bring-up used the verilog-ethernet RGMII MAC at
125 MHz and placed the parser chain in the same clock domain:

```text
MAC RX -> ingress normalizer -> Ethernet -> IPv4 -> UDP
       -> UDP payload extractor -> MoldUDP64 -> ITCH -> decision event
```

The forwarding path still passes the received frame toward TX, while the
payload parser path observes the stream and produces metadata/status events.

## Problem

After adding MoldUDP64 and ITCH parsing, implementation failed timing by a
small margin on paths starting in `udp_payload_extractor` and ending in the
ITCH parser. The worst paths were setup paths in `clk_125_int`, with high
fanout from payload-extractor control into downstream decode registers.

The first version of the extractor used an absolute frame byte counter to ask:

```text
are we at full-frame byte 42 yet?
```

Byte 42 is the first UDP payload byte for the fixed Ethernet + IPv4 + UDP MVP
format. This was functionally correct, but the counter compare and payload
qualification logic landed on the same cycle as Mold/ITCH decode.

## First Improvement

The absolute byte counter was replaced with a smaller countdown:

```text
start of frame: skip_remaining = 42
byte 0 consumed -> 41
...
byte 41 consumed -> 0
byte 42 arrives -> emit UDP payload byte 0
```

This reduced the amount of byte-position logic, but the remaining control path
still narrowly missed timing on the target Artix-7.

## Final Solution

The final fix was to add a registered AXI-stream boundary at the output of the
UDP payload extractor:

```text
UDP parser -> payload extractor -> registered payload stream -> MoldUDP64 parser
```

This adds one `clk_125` cycle of latency to the payload analysis side path. It
does not buffer the full packet, and it does not change the main byte-per-cycle
forwarding path. Once payload emission starts, one payload byte can still be
accepted per cycle as long as downstream logic is ready.

The register boundary breaks the long combinational path from extractor
position/control logic into Mold/ITCH decode.

## Result

The design met timing after the registered boundary was added. Cocotb tests were
run to verify that the behavior did not change:

```text
run_udp_payload_extractor.py: 4/4 PASS
run_logic_wrapper.py:        4/4 PASS
```

## Lesson

The clean protocol boundary was worth keeping. The alternative would have been
to make the Mold parser count full Ethernet-frame byte numbers directly, but
that would couple MoldUDP64 parsing to Ethernet/IP/UDP framing.

The chosen solution keeps the module boundary clean:

```text
lower network stack: produces UDP payload bytes
Mold parser: consumes UDP payload bytes
```

The cost is one clock cycle on the analysis path, which is a good trade for
timing closure and maintainability on this board.

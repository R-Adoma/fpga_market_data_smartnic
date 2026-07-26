# Ethernet Config Plane

This note defines the intended control/configuration path for runtime rule
updates.

## Goal

The datapath should eventually support runtime configuration over Ethernet
without polluting the market-data parsing path.

Market data and configuration traffic should share the Ethernet/IP/UDP frontend,
then split into separate paths:

```text
Ethernet/IP/UDP parser
    |
    v
UDP admission/classifier
    |--------------------------\
    |                           \
    v                            v
market payload path              config payload path
MoldUDP64 -> ITCH                config parser -> rule table writes
```

## Why Split At UDP Classification?

The market-data path should stay focused on market-data formats:

```text
MoldUDP64 parser
ITCH parser
gap detector
decision event FIFO
```

Configuration packets are control-plane traffic. They should not require adding
"maybe config" bits to Mold, ITCH, decision events, order cache entries, or
symbol state.

The clean split is after UDP parsing, where the system already knows:

```text
src/dst MAC
src/dst IP
src/dst UDP port
UDP payload boundaries
```

## Implemented Classification

Use UDP destination ports:

```text
UDP dst port 9000 -> market data
UDP dst port 9001 -> config/control packet
otherwise         -> drop/ignore
```

The current RTL implements this with two parallel admission filters and two
parallel UDP payload extractors:

```text
                   +-> dst port 9000 filter -> payload extractor -> MoldUDP64
UDP-stage stream --|
                   +-> dst port 9001 filter -> payload extractor -> config parser
```

Both branches observe the same accepted UDP-stage frame. A non-matching filter
marks the metadata as non-UDP, so its payload extractor emits no bytes. This is
why config packets never leak into MoldUDP64/ITCH.

## Possible Later Payload Class Sideband

The current implementation uses two small side paths because that was the least
invasive change to the existing payload extractor. A later cleanup could make
one UDP payload extractor output a small class sideband:

```systemverilog
typedef enum logic [1:0] {
    PAYLOAD_DROP   = 2'd0,
    PAYLOAD_MARKET = 2'd1,
    PAYLOAD_CONFIG = 2'd2
} payload_class_t;
```

Then:

```text
PAYLOAD_MARKET -> MoldUDP64 / ITCH path
PAYLOAD_CONFIG -> config parser
PAYLOAD_DROP   -> no downstream parser
```

That would keep the hardware cost small:

- one or two UDP port comparisons
- one payload class register
- one demux
- a small config parser

## Config Packet Format

A first config payload can be fixed-format and small:

```text
byte 0: magic[0] = "S"
byte 1: magic[1] = "C"
byte 2: version
byte 3: opcode = 1 for rule field write
byte 4: symbol/rule index
byte 5: field ID
byte 6-9: value, big-endian
```

Example command:

```text
SC version=1 WRITE index=2 MAX_IMBALANCE value=10000
```

The config parser can translate this into the rule-table write interface:

```systemverilog
cfg_wr_valid
cfg_wr_index
cfg_wr_field
cfg_wr_value
```

## Rule Table Implication

The rule table should be designed as runtime-configurable from the start:

```systemverilog
// decision read side
rule_rd_index -> rule_config_t

// control write side
cfg_wr_valid, cfg_wr_index, cfg_wr_field, cfg_wr_value
```

The table resets to sensible default rules so it works as a fixed-policy table
even before any config packets are sent. Runtime config writes update exactly
one field in one table entry, instead of replacing the entire packed
`rule_config_t`.

## Staged Plan

```text
done:
    rule_config_table has reset defaults and a field-write port
    config_packet_decoder accepts UDP/9001 payloads
    logic_wrapper splits UDP/9000 market traffic from UDP/9001 config traffic

next:
    wire config writes into the full TX/controller integration point
    add a Python host script for rule updates over Ethernet
    optionally replace the two-path split with a payload-class sideband
```

## Design Principle

Keep data plane and control plane separate:

```text
market-data packets update trading/risk state
config packets update policy/configuration state
```

This makes the system easier to reason about, easier to verify, and easier to
explain.

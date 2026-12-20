# FPGA Market Data SmartNIC

This repository contains a 1 GbE FPGA SmartNIC prototype built around a streaming
Ethernet parser, MoldUDP64/ITCH market-data decoding, bounded gap recovery, and
a small risk/action pipeline.

The design targets the Nexys Video / Artix-7 class of board with an RGMII
Ethernet PHY. The active hardware bring-up build runs the RX parser, recovery
logic, decision controller, and TX action path in the 125 MHz MAC clock domain.

**Verification in progress:** UVM functional verification and formal verification
are being extended across the design. Ingress, Ethernet and IPv4 milestones are
complete; see the [verification checklist](verification/docs/verification_plan.md)
for scope and results.

## What It Does

- Accepts 1 GbE Ethernet frames over an 8-bit AXI-stream path.
- Parses Ethernet, IPv4, UDP, MoldUDP64, and a useful subset of ITCH.
- Detects MoldUDP64 sequence gaps, duplicates, parser errors, and session
  changes.
- Maintains order context in a small set-associative order-ID cache.
- Maintains per-symbol aggregate state for a small watched symbol set.
- Applies configurable rule thresholds after state updates.
- Emits compact Ethernet action/status frames for alerts, risk blocks, recovery
  requests, and state resets.
- Fails closed on overflow, unrecoverable recovery conditions, or unsafe feed
  state.

## Architecture

```text
RGMII RX
  -> verilog-ethernet MAC/RX FIFO
  -> AXI ingress normalizer
  -> Ethernet parser
  -> IPv4 parser
  -> UDP parser
  -> feed admission filter
  -> UDP payload extractor
  -> MoldUDP64 parser
  -> ITCH parser
  -> Mold gap detector
  -> RX decision event adapter
  -> decision event FIFO
  -> recovery tracker
  -> decision controller
       -> order-ID cache
       -> symbol state table
       -> rule config table
       -> rule evaluation
  -> TX action packet path
  -> RGMII TX
```

The RX side is a byte-streaming parser pipeline. The decision side is a
multi-cycle service FSM. That split is intentional: the parser keeps accepting
line-rate input while the decision controller spends several cycles per semantic
event updating state and checking rules.

## External IP / Credit

The RGMII MAC/RX FIFO boundary is based on Alex Forencich's [verilog-ethernet](https://github.com/alexforencich/verilog-ethernet) project. The parser, recovery tracker, decision controller, cache/table logic, and TX action path in this repository sit behind that MAC-side AXI-stream interface.

## Repository Layout

| Path | Purpose |
|---|---|
| `rtl/` | Main SystemVerilog RTL for the parser, recovery, decision, cache, rule, and TX action path. |
| `tb/` | cocotb testbenches and Python runners for individual modules and integration tests. |
| `docs/` | Design notes covering controller responsibilities, recovery, line-rate analysis, config path, and verification. |
| `decision_domain_timing.md` | Timing-closure notes and the main implementation lessons. |
| `tools/hw_smoke_test.py` | Scapy-based hardware smoke test for the programmed board. |

## Main RTL Blocks

### RX Parser

- `axis_ingress_normalizer.sv`
- `eth_parser.sv`
- `ipv4_parser.sv`
- `udp_parser.sv`
- `feed_admission_filter.sv`
- `udp_payload_extractor.sv`
- `moldudp64_parser.sv`
- `itch_parser.sv`
- `mold_gap_detector.sv`
- `rx_decision_event_adapter.sv`

### Decision / Recovery

- `smartnic_core.sv`
- `recovery_tracker.sv`
- `decision_controller.sv`
- `order_id_cache.sv`
- `symbol_state_table.sv`
- `rule_config_table.sv`
- `smartnic_async_fifo.sv`

### TX Action Path

- `tx_action_fifo.sv`
- `tx_action_packet_builder.sv`
- `tx_action_packet_path.sv`

## Requirements

Simulation:

- Python 3
- Icarus Verilog with SystemVerilog support
- cocotb / `cocotb_tools.runner`

Hardware bring-up:

- Vivado 2024.2 or compatible
- Nexys Video / Artix-7 RGMII Ethernet target
- Scapy for host-side packet injection/capture
- Npcap and an administrator terminal on Windows for raw L2 traffic

Install the Python-side dependencies with:

```powershell
py -3 -m pip install -r requirements.txt
```

Icarus Verilog and Vivado are external toolchain dependencies and are not installed by `requirements.txt`.

## Running Simulations

Each test runner builds the required RTL with Icarus and launches its cocotb
testbench.

Run the full SmartNIC core integration test:

```powershell
py -3 .\tb\run_smartnic_core.py
```

Useful subsystem tests:

```powershell
py -3 .\tb\run_logic_wrapper.py
py -3 .\tb\run_udp_mold_itch_integration.py
py -3 .\tb\run_decision_controller.py
py -3 .\tb\run_recovery_tracker.py
py -3 .\tb\run_order_id_cache.py
py -3 .\tb\run_symbol_state_table.py
py -3 .\tb\run_rule_config_table.py
py -3 .\tb\run_tx_action_packet_path.py
```

The final pre-synthesis stress pass documented these commands as passing:

```powershell
py -3 .\tb\run_smartnic_core.py
py -3 .\tb\run_decision_controller.py
py -3 .\tb\run_recovery_tracker.py
py -3 .\tb\run_rx_decision_event_adapter.py
py -3 .\tb\run_smartnic_async_fifo.py
py -3 .\tb\run_config_packet_decoder.py
```

Icarus may print warnings about constant selects in `always_*` blocks and
ignored `unique` case qualities. Those are simulator limitations/noise in this
flow, not the condition the project was debugging.

## Hardware Smoke Test

After programming the 125 MHz hardware build, the smoke test can send raw
Ethernet frames into the board and decode emitted SmartNIC action frames.

List available Scapy interfaces:

```powershell
py -3 .\tools\hw_smoke_test.py --list-ifaces
```

Run the default alert scenario:

```powershell
py -3 .\tools\hw_smoke_test.py --iface "<interface name>"
```

Other modes:

```powershell
py -3 .\tools\hw_smoke_test.py --iface "<interface name>" --mode gap
py -3 .\tools\hw_smoke_test.py --iface "<interface name>" --mode recover
py -3 .\tools\hw_smoke_test.py --iface "<interface name>" --mode listen
```

The smoke test uses:

- UDP/9000 for MoldUDP64/ITCH market data.
- UDP/9001 for runtime rule configuration.
- Ethernet type `0x88B6` and payload magic `SMNIC` for action frames emitted by
  the FPGA.

## Timing / Throughput Notes

The main implementation challenge was timing closure rather than functional
correctness. Early versions tried to do too much stateful work in one cycle:
cache lookup, tag comparison, share arithmetic, rule threshold checks, recovery
control, and TX action selection.

The final approach trades a small amount of latency for shorter routed paths:

- The order-ID cache is serialized into read, compare, apply, and response
  stages.
- Rule evaluation is staged inside the decision controller.
- Cache-hit share arithmetic has a dedicated preparation state.
- Recovery request and activity signals are registered.
- Wide debug probes were removed from timing-closure runs.

The 125 MHz build is still line-rate plausible for the tested traffic class. A
100-byte one-message Add Order packet has a wire cost of 124 byte-times:

```text
packet rate = 125e6 / 124
            ~= 1.008 million packets/s
```

A watched Add Order takes roughly 14 decision cycles:

```text
decision service rate = 125e6 / 14
                      ~= 8.93 million events/s
```

Cancel/execute/delete cache-hit paths are longer, around 20-22 cycles:

```text
125e6 / 22 ~= 5.68 million events/s
```

Both service rates are comfortably above the representative one-event-per-packet
input rate, so the design could afford extra pipeline stages to close timing.

The documented routed timing result for the Nexys Video bring-up project after the final
cache/recovery/control fixes was:

```text
WNS  +0.103 ns
TNS   0.000 ns
WHS  +0.023 ns
THS   0.000 ns
```

## Known Limits

- Recovery is intentionally bounded: the missing table and hold table are both
  small fixed-depth structures.
- Gaps larger than the supported recovery depth fail closed.
- Long recovery delays while future traffic continues at line rate can exhaust
  the hold table.
- Strict packet-level recovery ordering for gapped multi-message MoldUDP64
  packets is a future-work item, because packet-level gap status is known at
  packet end.
- Sustained one-action-per-ITCH-message traffic can become TX-output limited,
  since action packets are emitted as minimum-size Ethernet frames.

## Useful Design Notes

- `docs/controller_responsibilities.md`
- `docs/recovery_path.md`
- `docs/gap_recovery_architecture.md`
- `docs/line_rate_fifo_recovery_analysis.md`
- `docs/pre_synthesis_stress_testing.md`
- `docs/timing_closure_payload_path.md`
- `decision_domain_timing.md`

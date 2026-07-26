# Pre-Synthesis Stress Testing Notes

This note captures the final verification pass before synthesis/implementation of the
full SmartNIC core. The aim was not only to make the tests pass, but to clarify the
contracts between RX parsing, recovery, decision logic, and TX action generation.

## Baseline Contract

The RX path produces `decision_event_t` records from parsed MoldUDP64/ITCH traffic.
Those events cross into the decision side through FIFOs, where the controller updates
symbol state, consults the order-ID cache, applies rule/risk checks, and emits compact
TX action packets.

The key system invariant is:

- normal events must be consumed in sequence order;
- gaps stop normal event consumption;
- recovered missing events are replayed before held future events;
- overflow or unrecoverable recovery errors fail closed and clear unsafe state.

## Issue: Duplicate Packets Looked Like Real Errors

Early recovery tests treated duplicate sequence indications as status events that could
flow downstream. That was too noisy. In real feed handling, a duplicate packet is usually
diagnostic if it does not repair a missing sequence. It should not produce a new risk
action by itself.

The fix was to make duplicate status non-emitting in `rx_decision_event_adapter`. A
duplicate with no ITCH event produces no `decision_event_t`. If a duplicate packet is
actually the missing sequence currently being recovered, the recovery tracker may replay
it as a clean event.

Tests added:

- duplicate status alone is ignored;
- duplicate status with a real event carries the real event with OK status;
- duplicate missing packet can satisfy recovery and replay cleanly.

## Issue: Recovery Needed to Prove Ordered Replay

A simple gap test only proved that a recovery request packet was emitted. It did not prove
that later packets were held and replayed correctly after the missing sequence arrived.

The stronger test now sends:

1. sequence 100 normally;
2. sequence 102, causing a gap for 101;
3. retransmitted sequence 101;
4. a later cancel that depends on state from the held sequence 102.

The important observation is the cancel after recovery. If sequence 102 had not been
replayed into the controller state/cache, the cancel would have become a cache miss. The
test instead expects a normal rule-driven response, proving the held future event was
eventually processed.

Tests added:

- single missing sequence recovery;
- multi-packet gap with one recovery request per missing sequence;
- held future event replay before later dependent events;
- recovered event backpressure holds the replay entry stable.

## Issue: Errors During Recovery

The recovery machine needed a clear fail-closed behavior when something bad happens while
already recovering. The chosen rule is simple:

- parse error during recovery marks the recovery path unhealthy;
- session change during recovery marks the recovery path unhealthy;
- too-large gap marks the recovery path unhealthy and clears pending recovery work;
- normal FIFO overflow wins over any recovered event in the same window.

Once recovery is unhealthy, the decision controller emits an unhealthy/risk-block action
and clears unsafe internal state.

Tests added:

- parse error during recovery fails closed;
- session change during recovery fails closed;
- too-large recovery queue/gap fails closed;
- FIFO overflow has priority over replay.

## Misconception: `feed_healthy` as a Packet-Level Block

One subtle bug came from treating `feed_healthy` as if it were an authoritative per-packet
decision input. The gap detector can deassert `feed_healthy` when a gap is seen, then
reassert it when sequence order is restored. Because this is registered state, the first
good packet after recovery can still carry a stale low health snapshot.

That stale snapshot should not risk-block an otherwise clean packet.

The fix was to make explicit statuses and recovery-level latches authoritative:

- `RX_STATUS_PARSE_ERROR`, `RX_STATUS_OVERFLOW`, `RX_STATUS_GAP`, and
  `RX_STATUS_SESSION_CHANGE` are packet/action causes;
- `recovery_feed_unhealthy` is a controller-level fail-closed cause;
- plain `feed_healthy == 0` with `RX_STATUS_OK` is diagnostic only.

This keeps the system from punishing the first repaired packet after a gap.

## Testbench Gotcha: One-Cycle TX Actions

Some controller actions can be emitted and consumed in the same cycle if
`tx_action_ready` is high. A unit test that waits for `tx_action_valid` after the fact can
miss that one-cycle handshake.

For tests that need to inspect an externally generated action, the test now holds
`tx_action_ready = 0`, waits for `tx_action_valid`, checks the packet, then releases
backpressure. This is a testbench visibility issue, not an RTL issue.

## Current Confidence Coverage

The pre-synthesis stress suite now covers:

- clean event CDC through the SmartNIC core;
- runtime config packet crossing into the controller;
- rule threshold update followed by a triggering event;
- recovery request packet generation;
- missing-sequence recovery and held-future replay;
- multi-sequence gaps;
- parse error during recovery;
- duplicate packet handling;
- async FIFO overflow;
- cache hit/miss behavior;
- repeated same-set order insertion and eviction;
- cancel/execute/delete behavior against the order cache;
- all explicit RX status actions in the controller.

## Verified Commands

The following cocotb regressions passed after the fixes:

```text
py -3 .\SmartNIC\tb\run_smartnic_core.py
py -3 .\SmartNIC\tb\run_decision_controller.py
py -3 .\SmartNIC\tb\run_recovery_tracker.py
py -3 .\SmartNIC\tb\run_rx_decision_event_adapter.py
py -3 .\SmartNIC\tb\run_smartnic_async_fifo.py
py -3 SmartNIC\tb\run_config_packet_decoder.py
```

Icarus still prints warnings about constant selects in `always_*` blocks and ignored
`unique` case qualities. These are simulator limitations/noise in the current cocotb
flow; they are not the failing condition we were chasing. Vivado synthesis remains the
next authority for hardware timing and implementation behavior.

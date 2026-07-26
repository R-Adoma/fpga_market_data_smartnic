# RX Status Handling

This note defines how the RX path's feed/status conditions should be interpreted
by the downstream decision engine.

The RX path emits a `decision_event_t` record before the transition FIFO:

```systemverilog
typedef struct packed {
    itch_event_meta_t itch_event;
    logic             feed_healthy;
    rx_status_code_t  rx_status;
    logic [63:0]      expected_next_seq;
} decision_event_t;
```

`rx_status` is a compact priority-encoded summary of RX/feed health. It is not
intended to preserve every diagnostic detail from the RX path. Detailed counters
and exact gap ranges can remain in debug/status paths.

## Status Precedence

If multiple RX conditions occur together, the adapter reports the highest
severity condition:

```text
PARSE_ERROR > OVERFLOW > GAP > SESSION_CHANGE > DUPLICATE > UNHEALTHY > OK
```

This means the decision engine receives one deterministic reason code rather
than a bundle of partially overlapping flags.

## Status Policies

### RX_STATUS_OK

The event stream is believed to be contiguous and parse-clean.

Decision-side policy:

```text
process event normally
update order cache / symbol state
evaluate risk/rule table
emit NO_ACTION or ALERT as appropriate
```

### RX_STATUS_DUPLICATE

A packet/event sequence was older than the expected next sequence. This usually
means the receiver saw a duplicate or stale packet.

Decision-side policy:

```text
do not update state from the duplicate
optionally emit an ALERT/status packet
do not treat as fatal by itself
```

Duplicates are less dangerous than gaps because they do not imply missing
information. They should still be visible for diagnostics.

### RX_STATUS_GAP

The feed skipped ahead. At least one expected Mold/ITCH sequence was not seen.
The local order cache and per-symbol state may now be incomplete.

Decision-side policy:

```text
enter RECOVERY_WAIT
stop normal stateful decisions
buffer later live events if possible
emit RISK_BLOCK: GAP
resume only after the missing sequence is recovered or the system is rearmed
```

The important invariant is:

```text
stateful decisions must only be evaluated over a contiguous in-order event stream
```

### RX_STATUS_PARSE_ERROR

The RX path could not trust the current packet/message contents. This can mean a
malformed Mold packet, malformed ITCH message, or parser error propagated from
earlier layers.

Decision-side policy:

```text
mark feed unhealthy
emit RISK_BLOCK: PARSE_ERROR
stop stateful decisions
require recovery/reseed before trusting state again
```

Parse errors are treated similarly to recovery-required feed corruption. They
are not exactly the same as FIFO overflow, but they make downstream state unsafe
because the system may not know what semantic event was missed or corrupted.

### RX_STATUS_SESSION_CHANGE

The Mold session identifier changed. A new session means the previous sequence
context and reconstructed state may no longer apply.

Decision-side policy:

```text
clear/invalidate order cache
clear/invalidate per-symbol state
reset expected sequence/session context
emit ALERT/status: SESSION_CHANGE
resume after the new session is initialized by valid traffic
```

A session change is not necessarily a fault. It is a controlled boundary where
old state should not leak into the new session.

### RX_STATUS_UNHEALTHY

`UNHEALTHY` is a catch-all status used when the feed is already marked unsafe,
but no more specific one-cycle status pulse is active on this event.

More precisely, `UNHEALTHY` is selected when:

```text
feed_healthy == 0
gap_valid == 0
duplicate_valid == 0
parse_error_valid == 0
session_change_valid == 0
overflow_valid == 0
```

So `UNHEALTHY` is not a new fault pulse. It is the persistent state after an
earlier fault has made the feed untrusted and recovery has not completed yet.

Example:

```text
cycle N:
  packet 102 arrives while packet 101 is missing
  gap_valid = 1
  feed_healthy = 0
  rx_status = GAP

cycle N+1:
  another event arrives before recovery completes
  gap_valid = 0
  parse_error_valid = 0
  overflow_valid = 0
  session_change_valid = 0
  duplicate_valid = 0
  feed_healthy = 0
  rx_status = UNHEALTHY
```

The packet/event itself may parse correctly, but the state built from previous
events is no longer trustworthy.

Decision-side policy:

```text
block normal decisions
emit or maintain RISK_BLOCK: UNHEALTHY / RECOVERY_REQUIRED
wait for recovery, rearm, or session reset
```

In other words:

```text
UNHEALTHY means "this event might be individually well-formed, but the world
model downstream of RX is not currently trusted."
```

### RX_STATUS_OVERFLOW

The internal event buffering could not absorb incoming traffic/recovery delay.
Unlike a feed gap, this means the FPGA itself dropped or lost internal events.

Decision-side policy:

```text
enter OVERFLOW_FAULT
flush pending event/action FIFOs
invalidate order cache
invalidate per-symbol state
emit RISK_BLOCK: OVERFLOW
require explicit reset/recovery/reseed before resuming
```

Overflow is the most severe state-integrity failure after parse corruption
because the system cannot prove which events were lost internally.

## Simplified Decision Classes

The decision engine can map statuses into a smaller set of control actions:

```text
PROCESS:
  OK

WARN_OR_IGNORE:
  DUPLICATE

BLOCK_AND_RECOVER:
  GAP, PARSE_ERROR, UNHEALTHY

RESET_STATE:
  SESSION_CHANGE

FAULT_RESET:
  OVERFLOW
```

This keeps the first decision engine simple while preserving enough status
information for useful TX packets and debug.

## Design Principle

If the FPGA cannot prove that its event history is complete and ordered, it
should not produce normal stateful risk decisions.

For this project, that means:

```text
uncertain feed/state -> RISK_BLOCK, not silent confidence
```

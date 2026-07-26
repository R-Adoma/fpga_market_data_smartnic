# Recovery Path Architecture

This note captures the first-pass recovery design for the TX/control side of the
SmartNIC pipeline.

## Core Invariant

Events must be applied to cache, symbol state, and risk/rule logic in sequence
order.

If the feed jumps from sequence `100` to sequence `102`, event `102` must not
update state before event `101` has either been recovered or the system has
declared the feed unsafe.

## Normal Path

```text
RX parser path
  -> decision_event FIFO
  -> controller
  -> order-id cache
  -> symbol state table
  -> rule config table
  -> risk checker
  -> TX action/status packet
```

In the healthy case the controller consumes one event stream in order from the
normal event FIFO.

## Gap Path

```text
gap detected
  -> freeze normal FIFO consumption
  -> issue recovery request for missing sequence
  -> keep accepting RX traffic into the normal FIFO
  -> watch incoming parsed events for the missing sequence
  -> replay recovered event through controller
  -> resume normal FIFO consumption
```

The key idea is that RX can keep ingesting packets while the control path waits
for the missing event, but the controller does not mutate state with later events
until the missing event has been handled.

## Recovery Blocks

### Gap Manager

Tracks whether recovery is active.

Responsibilities:
- remember the missing sequence number
- remember the expected next sequence number
- freeze normal FIFO dequeue while recovery is active
- report unrecoverable conditions such as timeout or FIFO overflow

### Recovery Request Generator

Emits a small TX request/status packet asking for the missing sequence.

For the first demo this can be a custom Ethernet packet rather than a real
exchange retransmission protocol.

### Recovery Event Detector

Watches parsed incoming events while recovery is active.

If an incoming event has `msg_seq == missing_seq`, it is marked as the recovered
event.

### Controller Bypass Input

Recovered events get priority over the normal FIFO head:

```text
priority 1: recovered_event
priority 2: normal FIFO head
```

This lets the controller apply the missing event first, then resume with the
already-buffered later events.

## First-Pass FSM

```text
REC_IDLE
  Normal operation.

REC_REQUEST
  Gap detected. Emit recovery request packet.

REC_WAIT
  Stop consuming the normal FIFO. Keep accepting RX traffic into the FIFO.
  Watch for the missing sequence.

REC_REPLAY
  Present the recovered event to the controller bypass input.

REC_RESUME
  Clear recovery state and resume normal FIFO consumption.
```

## Overflow Policy

During recovery, later events may continue entering the normal FIFO. If that FIFO
overflows, the system can no longer guarantee in-order state reconstruction.

In that case the controller should treat the feed as unsafe:

```text
overflow during recovery
  -> mark feed unhealthy
  -> freeze or flush state
  -> emit risk-block/status packet
```

This keeps the failure mode conservative and easy to defend.

## Why Not a ROB Yet?

A reorder buffer would allow out-of-order arrivals to be stored and retired in
sequence order. That is powerful, but it is also a larger design:

- more storage
- more pointer/control logic
- harder verification
- more timing pressure
- more complexity on the normal path

For this project, the freeze plus recovery-bypass design is the better first
implementation. It preserves the important invariant while keeping the common
case fast and simple.

## Summary

The recovery path is designed around one rule:

```text
Never apply event N+1 before event N is known-good.
```

Normal traffic stays simple. Gaps temporarily stall state mutation. Recovered
events are replayed through a bypass path, then the controller resumes draining
the normal FIFO.

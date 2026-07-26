# Gap Recovery Architecture

This note captures the decision-side architecture for handling sequence gaps in
the market-data event stream.

## Design Goal

Normal market-data traffic is expected to arrive in sequence order. The common
case should therefore stay as short and deterministic as possible:

```text
decision_event FIFO -> decision FSM -> order cache / symbol state / rules
```

Gaps are treated as exceptional feed-integrity events, not as something the
normal path should pay for every cycle.

## Chosen First Architecture

The first serious architecture is:

```text
normal RX events -> decision_event FIFO -> decision FSM

gap detected:
    freeze normal FIFO retirement
    freeze cache/state/rule updates
    emit recovery request/status
    wait for recovered missing event on bypass path
    process recovered event
    resume normal FIFO retirement
```

The invariant is:

```text
Only contiguous in-order events may update stateful trading/risk state.
```

## Why Not A Full Reorder Buffer First?

A reorder buffer is architecturally attractive because it can accept events out
of order and retire them in sequence order:

```text
100 arrives -> retire
102 arrives -> store
103 arrives -> store
101 arrives -> store
retire 101, then 102, then 103
```

However, a ROB adds logic to the normal path even when the feed is perfectly
ordered:

- sequence-to-slot mapping
- valid bits
- tag/sequence checks
- retire pointer logic
- full/empty logic
- timeout and overflow policy

That increases control complexity and can add latency to the common case.

For this project, gaps are rare recovery events, so the low-latency normal path
should remain FIFO-based. Recovery can be handled by a separate bypass path
without forcing every event through reorder machinery.

## Recovery Bypass Policy

When a gap is detected:

```text
expected sequence = 101
main FIFO already contains 102, 103, ...
```

The decision FSM must not process 102 before 101. It should:

1. Stop reading from the main decision FIFO.
2. Mark cache/state/rules as frozen.
3. Emit a recovery/status packet for the missing sequence.
4. Wait for the recovered event on a bypass input.
5. If the recovered event has the expected sequence, process it.
6. Resume reading the main FIFO.

If recovery takes too long and the main FIFO overflows, the system must enter an
overflow/fault policy and invalidate state.

## FIFO Depth As A Recovery Budget

While the decision FSM is frozen, live events may continue filling the main FIFO.
The FIFO depth therefore defines the recovery latency budget:

```text
time until overflow = remaining FIFO capacity / incoming event rate
```

This gives a clear engineering tradeoff:

- deeper FIFO tolerates slower recovery
- faster recovery path permits smaller FIFO
- overflow forces cache/state invalidation

## Staged Implementation Plan

```text
v1:
    gap -> freeze/block decisions
    no recovered-event bypass yet

v2:
    add single missing-sequence recovery bypass

later:
    consider a small reorder buffer only if out-of-order recovery becomes a core requirement
```

## Rationale

A ROB is useful when out-of-order arrival is expected and frequent. In this
system, sequence gaps are exceptional. The design therefore optimizes for the
common ordered case and uses explicit recovery behavior when sequence integrity
is broken.

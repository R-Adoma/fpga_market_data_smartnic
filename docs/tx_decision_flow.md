# TX Decision Flow

The TX/decision side consumes decoded RX events from the transition FIFO and turns them into state updates, risk decisions, and optional Ethernet status/action packets.

## High-Level Flow

```text
RX parser/gap logic
    |
    v
decision_event FIFO
    |
    v
TX / decision subsystem
    |
    +--> per-symbol state table
    +--> order-ID cache
    +--> rule BRAM
    |
    v
decision result
    |
    v
TX packet builder
    |
    v
AXI-stream TX -> MAC -> Ethernet
```

The FIFO entry is the "one event happened" object. It contains the decoded ITCH event plus feed-health information such as gap, parse error, overflow, session change, timestamp, and expected sequence state.

The TX-side controller processes FIFO entries in order. This ordering matters because market data state is sequence-sensitive: event N can change how event N+1 should be interpreted.

## Normal Add Flow

For a normal add-order event, the controller should:

1. Read one event from the FIFO.
2. Check whether the symbol is in the watchlist.
3. If watched, update the per-symbol state table.
4. Insert the order into the order-ID cache so later cancel/execute/replace messages can recover its context.
5. Read rule thresholds from the rule BRAM.
6. Decide between no action, alert, and risk block.
7. Optionally emit a TX status/action packet.

## Cancel, Execute, And Replace Flow

For cancel, execute, and replace messages, the order-ID cache becomes important. These messages may reference an order ID without repeating the original symbol, side, or price.

The controller should:

1. Look up the order ID.
2. Recover the stored symbol, side, price, and remaining quantity.
3. Update the order-ID cache entry.
4. Update the corresponding per-symbol state.
5. Run the rule evaluator.
6. Emit a status/action packet if required.

## Feed Health Events

Some events do not represent normal market activity and should bypass normal state updates:

- `gap_seen`: stop trusting downstream state and emit a risk/recovery status.
- `overflow`: invalidate or flush TX-side state.
- `parse_error`: report malformed input and do not update trading state.
- `session_change`: reset session-local state.

## Suggested Build Order

1. Per-symbol state table
2. Rule BRAM/config module
3. Order-ID cache
4. Decision/rule evaluator
5. TX packet builder
6. Top-level controller FSM

The controller FSM is best written after the sub-block interfaces are stable, because it coordinates all of the other blocks.

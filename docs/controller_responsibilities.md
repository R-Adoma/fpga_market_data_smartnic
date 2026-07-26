# Decision Controller Responsibilities

The decision controller is the central coordinator for the TX/control side of
the SmartNIC. It should not do every calculation itself. Its job is to decide
which block acts, in what order, and whether the result is safe to trust.

## Controller Responsibilities

### 1. Event Selection

The controller chooses the next event to process.

Priority:

```text
1. recovered_event bypass
2. normal event FIFO, only when recovery is not freezing it
```

This enforces the core ordering invariant:

```text
Never apply event N+1 before event N is known-good.
```

### 2. RX Status Handling

The controller inspects `decision_event_t.rx_status` before mutating state.

Typical policy:

```text
RX_STATUS_OK
  Process normally.

RX_STATUS_GAP
  Recovery tracker owns the gap. Do not process later normal FIFO events yet.

RX_STATUS_OVERFLOW
  State can no longer be trusted. Clear or mark cache/state unsafe and emit a
  risk-block/status action.

RX_STATUS_PARSE_ERROR
  Do not mutate cache/state. Emit diagnostic or risk-block status.

RX_STATUS_DUPLICATE
  Ignore or emit diagnostic. Do not double-apply state.

RX_STATUS_SESSION_CHANGE
  Clear cache/state/recovery context and restart from the new session point.

RX_STATUS_UNHEALTHY
  Block action and preserve conservative state.
```

### 3. ITCH Event Classification

The controller decodes the already-parsed ITCH event type.

First supported event classes:

```text
Add order
  Insert into order-ID cache.
  Update symbol state from the event itself.

Cancel
  Lookup original order in cache.
  If hit, update cache remaining shares and symbol state.
  If remaining shares go to zero, delete cache entry.

Execute
  Lookup original order in cache.
  If hit, update cache remaining shares and symbol state.
  If remaining shares go to zero, delete cache entry.

Unsupported
  Ignore or emit alert/status.
```

### 4. Order-ID Cache Orchestration

The cache stores historical order context keyed by order reference.

The controller issues commands such as:

```text
insert(order_ref, symbol_index, side, price, remaining_shares)
lookup(order_ref)
update(order_ref, new_remaining_shares)
delete(order_ref)
clear()
freeze()
```

The cache is needed because cancel and execute messages refer back to prior
orders. They may not contain enough information to update symbol state by
themselves.

### 5. Symbol State Table Orchestration

The symbol table stores the current aggregate state for the small watchlist.

The controller sends `symbol_update_t` records to it after classification and,
where needed, cache lookup.

The symbol table returns the updated `symbol_state_t`, which becomes the input
to rule evaluation.

### 6. Rule Config Table Read

After the symbol state update, the controller reads the runtime-configurable
rule table for that symbol:

```text
symbol_index -> rule_config_t
```

The table has useful reset defaults, so the system works as a fixed-policy
design before the Ethernet config/control plane exists.

### 7. Risk Checker Evaluation

The controller presents:

```text
updated symbol_state_t
rule_config_t
feed_healthy
current timestamp
```

to the risk checker.

The risk checker produces:

```text
NO_ACTION
ALERT
RISK_BLOCK
```

plus a reason code.

### 8. Final Action Selection

The risk checker verdict is internal. The controller decides the external
response.

Examples:

```text
NO_ACTION
  Usually emit nothing.

ALERT
  Emit a status/action packet.

RISK_BLOCK
  Emit a stronger risk-block/status packet and possibly mark local state unsafe.
```

### 9. TX Request Generation

The controller should not construct raw Ethernet bytes.

It should emit a compact request to the TX packet builder, for example:

```text
tx_action_valid
tx_action_type
tx_reason
tx_symbol_id
tx_sequence
tx_timestamp
tx_state_snapshot
```

The packet builder converts that request into AXI-stream bytes for the MAC TX
path.

### 10. State Safety Control

The controller owns system-level safety decisions:

```text
cache_clear
symbol_state_clear
recovery_clear
feed_unhealthy latch
```

These are used on:

```text
overflow
session change
manual reset
config reset
unrecoverable recovery condition
```

### 11. Backpressure

The controller must not dequeue an event unless downstream blocks can accept the
work.

It coordinates ready/valid handshakes with:

```text
normal event FIFO
recovery tracker
order-ID cache
symbol state table
rule config table
TX action queue / packet builder
```

## TX-Side Connectivity

The TX/control system is connected as:

```text
normal decision_event FIFO
      |
      v
decision controller <--------- recovered_event bypass
      |
      +--> order_id_cache
      |
      +--> symbol_state_table
      |
      +--> rule_config_table
      |
      +--> rule_risk_checker
      |
      +--> TX action/status request
               |
               v
          TX packet builder
               |
               v
          AXI-stream MAC TX
```

The controller is the sequencing layer. The cache, state table, rule table, and
risk checker are deliberately smaller and more specialized.

## Recovery Connectivity

Recovery sits beside the normal event FIFO.

```text
gap detector
  -> recovery_tracker

parsed decision events
  -> normal event FIFO
  -> recovery_tracker spy input

recovery_tracker
  -> freeze_normal_fifo
  -> recovery_request_seq
  -> recovered_event bypass
  -> feed_unhealthy
```

The controller obeys:

```text
if recovered_event_valid:
    process recovered_event
else if !freeze_normal_fifo:
    process normal_fifo_event
else:
    wait
```

This lets the RX side keep accepting packets while the controller preserves
sequence-ordered state updates.

## Full System Connectivity

The full system is:

```text
RGMII RX
  -> Ethernet MAC RX
  -> AXI-stream ingress normalizer
  -> Ethernet parser
  -> IPv4 parser
  -> UDP parser
  -> feed/admission filter
  -> UDP payload extractor
  -> MoldUDP64 parser
  -> ITCH subset parser
  -> gap detector
  -> RX decision event adapter
  -> decision_event FIFO
  -> decision controller
  -> order-ID cache / symbol state / rule config / risk checker
  -> TX packet builder
  -> Ethernet MAC TX
  -> RGMII TX
```

The high-level split is:

```text
RX path:
  Turn Ethernet market data into ordered semantic events.

Recovery path:
  Preserve sequence correctness when gaps occur.

Decision path:
  Update local state, evaluate rules, and choose actions.

TX path:
  Make the decision visible on the wire.
```

## Design Intent

The controller gives the project its system-level behavior:

```text
ingest at line rate
preserve order
maintain bounded state
fail conservatively
emit visible low-latency decisions
```

Everything around it is intentionally modular so each part can be tested and
defended independently.

# Verification Plan

Checked entries indicate completed verification in the scope shown, not
exhaustive verification of every possible module behaviour.

## RX Parsing

Check that accepted frames produce the correct bytes, metadata and events.

| Verified | Module / Boundary | Checks / Evidence |
| --- | --- | --- |
| [x] | Ingress normalizer | Formal BMC, induction and cover passed. |
| [x] | Ethernet parser with ingress | Both UVM scoreboards: 210/210 passed; 100% functional coverage. Formal BMC, induction and cover passed, including current-beat metadata. |
| [x] | IPv4 parser with ingress and Ethernet | Both UVM scoreboards: 100/100 passed; 100% functional coverage. Formal 40-step BMC, induction and cover passed. |
| [ ] | UDP parser | Header extraction, classification, truncation and metadata alignment. |
| [ ] | Feed admission filter | Admit intended feeds and reject unrelated or malformed traffic. |
| [ ] | UDP payload extractor | Payload boundaries, lengths and backpressure. |
| [ ] | MoldUDP64 parser | Message boundaries, sequence numbers, lengths and malformed input. |
| [ ] | ITCH parser | Supported messages, field extraction and malformed input. |
| [ ] | Sequence gap detector | Contiguous traffic, gaps, duplicates and sequence boundaries. |
| [ ] | RX decision event adapter | Correct event contents, ordering and handshake behaviour. |

## Recovery

Check which events may reach the decision controller when messages are missing,
duplicated or delayed.

| Verified | Module / Boundary | Planned Checks |
| --- | --- | --- |
| [ ] | Decision event FIFO | Ordering, full/empty behaviour, overflow and backpressure. |
| [ ] | Recovery tracker | Missing-message and hold tables, replay duplicates, capacity limits and exhaustion. |
| [ ] | Recovery release boundary | Ordered release, gaps at recovery limits and fail-closed behaviour when recovery is impossible. |

## Decision and State

Check state updates and the actions generated from each released event.

| Verified | Module / Boundary | Planned Checks |
| --- | --- | --- |
| [ ] | Decision controller | Event sequencing, state-update ordering and action generation. |
| [ ] | Order-ID cache | Add, partial execution, cancellation, deletion, collisions and capacity limits. |
| [ ] | Symbol state table | Correct per-symbol totals and isolation across symbols. |
| [ ] | Rule configuration table | Configuration updates, lookup and event/configuration ordering. |
| [ ] | Rule evaluation | Rule boundaries, eligibility and resulting actions. |
| [ ] | Order lifecycle integration | Remaining shares, symbol totals and action correctness after each update. |

## TX Action Path

Check that each requested action becomes the intended MAC-facing frame.

| Verified | Module / Boundary | Planned Checks |
| --- | --- | --- |
| [ ] | TX action FIFO | Ordering, full/empty behaviour and backpressure. |
| [ ] | TX action packet builder | Requested action versus transmitted header and payload bytes. |
| [ ] | MAC-facing AXI output | Stable stalled beats, final-beat stalls and exactly-once frame completion. |

## End-to-End

| Verified | Scenario | Planned Checks |
| --- | --- | --- |
| [ ] | Gap, held event and replay | Inject a gap, a later order event and the missing message; check release order, order-cache updates, symbol totals and outgoing action frames. |
| [ ] | Full SmartNIC integration | Cross-domain ordering, reset, errors, capacity limits and sustained backpressure. |

The four domains above are functional verification boundaries, not necessarily
separate clock domains. The external MAC/RGMII IP is the stream boundary;
these checklists do not claim verification of the third-party IP internals.

## Evidence and Limits

Results above were obtained with Vivado XSim 2024.2 and SymbiYosys/Yosys
with the slang frontend and Boolector. Existing cocotb tests are separate
from this UVM/formal checklist; unchecked does not mean a module has no tests.

Functional coverage is measured against the implemented covergroups, not
all possible inputs. XSim ignores assertion cover statements; formal cover
results provide separate reachability evidence. Routed timing has not been
rerun after the IPv4 counter-saturation change.

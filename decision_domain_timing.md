# Decision-Domain Timing Notes

## 125 MHz RX vs 200 MHz Decision Logic

The Ethernet MAC presents one byte per cycle at 125 MHz for 1 Gb/s traffic. The decision side currently runs at 200 MHz, so the decision domain gets:

```text
200 / 125 = 1.6 decision cycles per received byte
```

A minimum Ethernet frame visible after the MAC is usually 60 bytes because the MAC strips the 4-byte FCS. At full line rate, that gives roughly:

```text
60 bytes * 1.6 = 96 decision-clock cycles
```

So if each packet produces one decision event, the decision/controller/cache/rule path has about 96 cycles to process a minimum-size packet before the next minimum-size packet arrives. Larger frames give proportionally more time. This is why a serialized multi-cycle cache is acceptable for the current design: even a 20-30 cycle decision path is still comfortably below the worst-case minimum-frame service budget.

The important caveat is burst shape. If one packet contains multiple ITCH messages, or if recovery stalls normal event consumption, FIFO depth becomes the safety margin. The RX path must continue accepting line-rate traffic while the decision domain drains events.

## Bring-Up Clock Choice

The 200 MHz decision-domain version exposed useful architectural timing issues, but the placed design was still missing timing after several local fixes. The latest reports showed the worst paths had moved from enormous decode/fanout cones into smaller but still expensive recovery/cache/controller paths:

```text
recovery_tracker valid/status state -> recovered event fields
order_id_cache tag/state            -> controller/cache update enables
```

That is progress, not circling: the worst slack improved and the path shapes changed as each fix landed. But the remaining failures still imply that the current decision subsystem is too wide and stateful for a comfortable 5 ns budget on this Artix-7 implementation.

For hardware bring-up, the top-level now runs the SmartNIC RX parser, decision controller, recovery tracker, cache, rule checker, and TX action packet generation all on the 125 MHz MAC AXI-stream clock. The MMCM still generates the 200 MHz clock so the faster-domain experiment can be restored later, but it is no longer used for the active decision path.

This is the pragmatic choice:

```text
125 MHz => 8 ns cycle
```

The MAC still presents one byte per cycle at 125 MHz, so a minimum 60-byte Ethernet frame gives roughly 60 clock cycles between minimum-size frames. The decision path is serialized, but it is not expected to consume anywhere near 60 cycles for ordinary events. Recovery stalls and multi-message packets are handled by FIFO depth and fail-closed overflow behaviour.

The 200 MHz version remains a valid future optimization target, but it likely needs a deeper architectural pass: fully registered recovery outputs, a more RAM-like order cache, and possibly a controller split into narrower stages.

## Cache Timing Problem

The original order-ID cache answered in one cycle. It used runtime indexing into multi-dimensional arrays:

```systemverilog
valid_table[cmd_index][way]
tag_table[cmd_index][way]
shares_table[cmd_index][way]
```

For a 4-way cache with multiple fields, Vivado had to build wide dynamic set muxes, tag comparators, replacement selection, and per-entry write-enable logic in one combinational path. The failing implementation paths showed high fanout from order-ID/index bits into cache storage enables, which is exactly the structure created by this style.

## Chosen Fix

The cache is now serialized and multi-cycle:

1. Accept one command only while idle.
2. Latch the command fields.
3. Read the selected set into local per-way registers.
4. Compare tags and choose the hit/empty/replacement way from those local registers.
5. Write/update/delete the selected entry and produce a registered response.
6. Hold `cmd_ready` low until the response is accepted.

This avoids a hazardous fully pipelined cache. A pipelined cache could accept a new command every cycle, but then it would need RAW/WAW hazard handling or forwarding for cases like insert followed immediately by cancel/update of the same order ID. For this design, the controller already serializes event processing, so a one-command-at-a-time cache is simpler and still fast enough.

## Second Timing Problem: Rule-to-Action Path

After the cache was serialized, the critical path moved into the controller's post-state-update decision logic. Vivado reported paths from `updated_state_reg` through the combinational rule checker and action selection logic into the `tx_action` packet fields.

The old flow effectively tried to do this in one 200 MHz cycle:

```text
updated symbol state
  -> rule threshold comparisons
  -> rule result/action selection
  -> build TX action packet fields
```

That is too much logic plus routing for the Nexys Video timing budget once the design is placed.

The fix is another explicit pipeline boundary. The controller now captures the combinational rule result in `rule_result_reg` during `ST_WAIT_RULE`, then evaluates that registered result in `ST_EVAL_RULE` on the following cycle. This costs one decision-domain cycle, but it breaks the long state-table-to-action-packet path and keeps the external controller behaviour unchanged.

## Third Timing Problem: Event Decode and Recovery Fanout

After the rule-result register was added, timing moved again. Two new path families showed up.

The first was inside the controller. The raw ITCH `msg_type` field was being repeatedly decoded while building symbol updates:

```text
event_reg.itch_event.msg_type
  -> add/cancel/execute/delete decode
  -> share/remaining-share selection
  -> symbol update fields
```

That is logically simple, but in the placed design it became a surprisingly expensive decode-and-route path. The fix was to predecode the message class when an event is accepted:

```systemverilog
event_is_add_reg
event_is_cancel_reg
event_is_execute_reg
event_is_delete_reg
event_is_exec_price_reg
```

The controller now carries these small registered flags through the FSM instead of rediscovering the message class from the 8-bit type field in later states. This is not a functional change; it is a timing/placement hygiene change.

The second was in the recovery tracker. `count_reg != 0` and related recovery-active logic fanned out into request generation, FIFO freezing, fatal handling, and table maintenance. Worse, runtime flushes were clearing wide payload tables even though those payload entries are meaningless once their valid bits are cleared.

The fix was:

1. Register recovery activity flags:

```systemverilog
missing_nonzero_reg
hold_nonzero_reg
recovery_active_reg
```

2. Use those flags for broad control decisions instead of rebuilding `count != 0` comparisons everywhere.
3. Split reset from runtime flush:
   - reset clears payload and valid bits for clean simulation,
   - runtime flush clears only valid/status bits and pointers.

Leaving stale payload behind `valid=0` is intentional. It reduces high-fanout control paths without changing observable behaviour.


## Fourth Timing Problem: 125 MHz Cache-Hit Share Arithmetic

The routed 125 MHz run in `trial_run_eth_pure_pl` showed the top setup path inside the controller cache-hit handling:

```text
smartnic_core_inst/u_decision_controller/event_reg_reg[itch_event][executed_shares]
  -> maintain_remaining_shares_reg
```

Vivado reported roughly 18 logic levels on this path, including a long carry chain and substantial routing delay. Structurally, this came from calculating the requested shares, min(applied, remaining), remaining-after, cache-maintenance operation, and maintenance payload all on the cache-response cycle.

The controller now adds an explicit `ST_CACHE_HIT_PREP` stage. `ST_WAIT_CACHE` captures the cache response and the requested share count; the following cycle computes the applied/remaining shares and selects update vs delete. This adds one cycle to cancel/execute cache-hit processing, but it removes the event/cache-response-to-maintenance arithmetic cone from the reported worst path.

## Additional 125 MHz Density Fixes

The symbol state table no longer performs a dynamic table read, wide add/subtract update, table write, and response generation on the same edge. It now accepts an update into a pending register, reads the selected row into a local base-state register, and produces the updated row on a later cycle. The controller already waits for `state_valid`, so this is a latency-only change at the subsystem boundary.

The recovery request output is now registered. Previously, `recovery_request_valid` and `recovery_request_seq` were driven directly from a scan over the missing-sequence table plus a dynamic sequence-table mux. The controller now consumes a registered request, cutting that table scan from the controller priority/action path. The request scan also skips entries that have already been recovered.

## Debug Probing Removed for Timing Runs

The latest implementation had low global utilization, but it still reported heavy local congestion. The integration XDC previously created large ILA probes on wide SmartNIC structs such as `decision_event_out`, `packet_meta_out`, and `tx_action_debug`; the routed report also showed debug-hub clock fanout and a local congestion hot spot.

For timing-closure runs, the generated ILA/debug-core XDC commands have been removed from `Nexys_video.xdc`, and the top-level `mark_debug` attributes have been removed from `nexys_eth_loopback_top.sv`. Re-enable only a small set of scalar probes after timing is clean.
## Fifth Timing Problem: Cache Compare-To-Write Enables

After debug removal and the first 125 MHz density fixes, the routed report improved to WNS -0.417 ns and TNS -56.888 ns. The worst repeated path was inside `u_order_id_cache`:

```text
tag_reg_reg[5]
  -> tag compare / hit and write-way selection
  -> price_table/tag_table write enables
```

The delay was route-heavy, with roughly two thirds of the data path in routing. The cache was already multi-cycle, but `ST_COMPARE` still performed tag comparison, selected the hit/empty/replacement way, generated the response, and mutated the table in the same cycle. That let the requested tag bit influence many table write-enable flops across the cache storage.

The cache now splits this into two stages:

1. `ST_COMPARE` registers `compare_hit_reg`, `compare_lookup_way_reg`, `compare_write_way_reg`, and `compare_empty_found_reg`.
2. `ST_APPLY` uses those registered decisions to write/update/delete the table and produce the response.

This adds one internal cache cycle, keeps the same external one-command-at-a-time interface, and specifically breaks the reported `tag_reg` to table-CE path.
## Sixth Timing Problem: Recovery Ready Feedback and Gap Allocation Fanout

The final routed failures in `trial_run_eth_pure_pl` were in the 125 MHz recovery/control path.

First, `recovered_event_ready` from the controller fed directly back into recovery-tracker table pop/count logic. That created a route-heavy loop from controller readiness back into the recovery tables. The tracker now captures an accepted recovered event into one-cycle pop-pending bits. The output valid/ready handshake still clears immediately, but table/count mutation is driven from registered local state.

Second, gap insertion was writing every field of `event_table` while allocating missing sequence slots, even though those payload entries are not meaningful until `recovered_table` is set. The gap allocator now leaves stale payload behind invalid/unrecovered entries and writes only sequence/valid/status bits. `cmd_gap_len_sat` is also only updated for a valid gap range, avoiding a 64-bit range calculation being mapped into the register reset path.

After these changes, the routed timing summary for `trial_run_eth_pure_pl` reports:

```text
WNS  +0.103 ns
TNS   0.000 ns
WHS  +0.023 ns
THS   0.000 ns
```

All user-specified timing constraints are met.
## Future Alternative

If the cache needs to scale, the next architecture should split the cache:

- keep valid/tag arrays narrow for parallel 4-way comparison,
- move wide payload fields such as symbol, side, price, and remaining shares into inferred synchronous RAM or BRAM,
- keep the multi-cycle handshake contract so timing closure does not depend on a huge single-cycle mux/decode cloud.

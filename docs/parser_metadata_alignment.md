# How a one-byte frame acquired two MAC addresses

The input to my FPGA SmartNIC was a single byte, `0xA2`. The IPv4 parser reported a destination MAC of `69:02:F0:62:06:5F`, a source MAC of `4B:6F:61:3C:D1:67`, and an IPv4 EtherType. Where had it found the other thirteen bytes?

The first clue was in the two UVM scoreboard summaries.

```text
AXIS_SUMMARY  Expected=100  Checked=100  Passed=100  Failed=0
META_SUMMARY  Expected=100  Checked=100  Passed=97   Failed=3
```

Every frame made it through the stream comparison. Three came out with the wrong description. Tracking down why took me from SystemVerilog scheduling to the physical path between two registers on an Artix-7 FPGA.

## How the test caught it

My 1 GbE market-data SmartNIC runs its receive path at 125 MHz. Behind the MAC, the ingress normaliser, Ethernet parser and IPv4 parser all see an eight-bit AXI-Stream. Each accepted transfer contributes one byte. The normaliser supplies the arrival timestamp, accepted length and accumulated ingress errors. Ethernet extracts the MAC addresses and EtherType. IPv4 uses that classification to decide whether to interpret the following bytes as an IP header.

For the UVM test, I deliberately injected truncated frames at the post-MAC interface. This lets me test the parser's error handling independently of which malformed frames a real MAC might discard.

The input monitor collected bytes only on `TVALID && TREADY`. At an accepted `TLAST`, it published the completed packet. Two checks then answered different questions.

- **Did the stream survive?** The stream scoreboard compared the monitored input and output packets.
- **Did the parser describe the frame correctly?** An independent predictor decoded the observed input bytes, starting with Ethernet and adding IPv4 fields. The metadata scoreboard compared that prediction with the DUT's completed record.

Using the input bytes as the reference was essential. If the IPv4 predictor had trusted the same Ethernet metadata that IPv4 sampled, both could have agreed on the wrong classification.

The sequence mixed random traffic with directed lengths. Reading the first mismatches together made the pattern clear.

| Scoreboard packet | Bytes | Expected at completion | Observed at IPv4 output |
|---|---:|---|---|
| 9 | 1 | Destination `A2:00:00:00:00:00`, zero source, no IPv4 classification | Two complete MAC addresses and IPv4 classification |
| 10 | 13 | High EtherType byte `08` retained, incomplete Ethernet header flagged | EtherType `0000`, no parse error |
| 11 | 14 | Complete EtherType `0800`, IPv4 recognised, missing IP header flagged | IPv4 flag clear, no parse error |

The log contained 11 UVM error messages. Three announced packet mismatches and eight identified the individual fields. Grouping them by packet turned a noisy log into three useful test cases.

## The edge that mattered

Ethernet II has six destination bytes, six source bytes and two EtherType bytes. With zero-based indexing, the EtherType occupies bytes 12 and 13. The first IPv4 byte would be byte 14. This parser supports a fixed 20-byte IPv4 header, so it needs at least 34 bytes in total for an IPv4 frame.

Consider packet 11. It ends immediately after the two EtherType bytes `08 00`. Ethernet has everything it needs to say “IPv4”. IPv4 has received zero bytes of the promised header and should signal truncation.

The original datapath had two different timing behaviours.

```text
                       same byte and TLAST
AXI-Stream  ─────► Ethernet parser ───────────────────► IPv4 parser
                         │                                   ▲
                         └─► Ethernet metadata register ─────┘
```

Both parsers sampled the same transfer on the same rising edge. The following fragments show the relevant assignments, with unrelated logic omitted.

```systemverilog
// Ethernet
meta_out.meta_eth_is_ipv4 <= eth_is_ipv4_final;

// IPv4, in a separate always_ff block
meta_out <= meta_in;
if (meta_in.meta_eth_is_ipv4 && s_axis_tlast && byte_count < 16'd33)
    meta_out.meta_parse_error <= 1'b1;
```

A non-blocking assignment schedules a register update. The other register sampling on that edge still sees the old value. Swapping the order of the two blocks in the source would have no effect.

| Accepted transfer | What Ethernet knows after the edge | What IPv4 sampled on that edge in the original design |
|---|---|---|
| Byte 12, `08` | High EtherType byte received. Classification still false. | No complete EtherType. |
| Byte 13, `00`, `TLAST=1` | EtherType complete. Classification true. | Classification still false. IPv4 skips its truncation check and finishes the record. |

**IPv4 got the frame boundary right. It used the wrong version of the metadata at that boundary.** Ethernet's newly registered flag became visible just after the edge on which IPv4 needed it.

This explains three otherwise puzzling details.

- A normal IPv4 packet has another transfer at byte 14. By then the registered classification is available in time for version and IHL decoding.
- A 13-byte frame ends as Ethernet receives the high EtherType byte. The predictor zero-fills the missing low byte, so the partial field reads `0800`. Its separate classification flag stays false because only one byte arrived. This is why comparing just the numeric EtherType would be insufficient.
- A one-byte frame starts and ends on the same transfer. The Ethernet register can still hold the preceding frame's fields when IPv4 samples it. Idle cycles between packets do not reliably cure this. The Ethernet header state is refreshed on the next accepted first byte.

The error is best described as being one **accepted update** behind. An arbitrary number of stalled clock cycles can separate two updates.

## Was it worth spending a clock cycle?

A straightforward fix was to register the stream so the byte, its sidebands and corresponding metadata arrived at IPv4 together. A correctly designed elastic stage can still accept one byte per cycle once full. A non-bypassing stage adds one clock of unloaded forward latency, which is **8 ns at 125 MHz**. That cost applies once per traversal, independent of packet length. A stall can add further delay.

I also considered delaying only the completed IPv4 record. This would require retaining the local result and matching it with the later Ethernet record, including when another frame immediately follows. It would also change when downstream logic sees completion.

Ethernet already calculated the header values it was about to register. Could IPv4 consume those values directly? That would keep the existing stream latency, at the cost of a longer combinational path. I checked how much timing margin the relevant paths had before committing to the approach.

## What Vivado revealed before the change

The original routed design had just +0.103 ns of worst setup slack overall. Slack is the time left between a signal's arrival and the latest time it can arrive while meeting the timing check. The global minimum tells you very little about the margin on a particular interface.

| Original routed path group | Worst setup slack | Data path delay |
|---|---:|---:|
| Ethernet registers → Ethernet registers | +3.746 ns | 4.193 ns |
| Ethernet registers → IPv4 registers | +4.061 ns | 3.782 ns |
| IPv4 registers → IPv4 registers | +4.370 ns | 3.611 ns |
| Any startpoint → Ethernet IPv4 classification register | +2.702 ns | 5.257 ns |

The last query taught me the most. Removing the restriction on the startpoint uncovered a path from a configuration FIFO's Gray-coded write pointer through receive backpressure logic to Ethernet's classification register.

```text
Configuration FIFO state → configuration control → RX TREADY
                         → accepted-beat logic → Ethernet classification register
```

The FIFO influenced **whether the parser updated**. The EtherType value still came from the incoming bytes. In a transparent stream, downstream capacity can affect register updates several modules upstream.

That distinction suggested a useful RTL change. I could compute the candidate header whenever a valid byte was presented and use readiness to decide whether to store it. The timing reports made that experiment worthwhile. Adding the delays on either side of the old register would have counted two register launches and assumed the same logic mapping and routes. A fresh implementation would give the actual answer.

## The RTL change

I kept the registered `meta_out` interface for existing consumers and exposed a second output, `meta_current`, for consumers sampling the current transfer. Both use Ethernet's existing candidate MAC, EtherType and classification calculations.

The useful distinction is between **calculating** a value and **committing** it. The following is a simplified view of the change.

```systemverilog
// Header candidate calculation in eth_parser.sv
// Begin with cleared fields on a new frame, or saved fields mid-frame.
if (s_axis_tvalid) begin
    // Decode the byte at byte_count into the *_final fields.
end

// Selected fields of the combinational candidate
meta_current.meta_eth_type    = eth_type_final;
meta_current.meta_eth_is_ipv4 = eth_is_ipv4_final;

// Inside the clocked, non-reset branch
meta_out.meta_valid <= 1'b0;
if (accept_beat) begin
    meta_out <= meta_current;
    // Advance the counter, or clear frame state on TLAST.
end
```

The full candidate includes the current frame's MAC addresses, timestamp and ingress errors. At EOF it includes the accepted length and Ethernet truncation result. The existing counter saturates at 14 so later payload bytes cannot wrap it back into the header.

In both `ipv4_tb.sv` and the production `logic_wrapper.sv`, the IPv4 input changed from the registered Ethernet record to the current-beat record.

```systemverilog
// Ethernet instance
.meta_out     (eth_meta),
.meta_current (eth_meta_current)

// IPv4 instance
.meta_in      (eth_meta_current)
```

On the decisive byte 13, both Ethernet's register and IPv4's logic now see the candidate classification of one. IPv4 can flag the missing IP header on the very edge that ends the frame.

What if the last byte stalls? With `TVALID=1` and `TREADY=0`, the header candidate can be computed, but neither parser advances. Once the handshake occurs, both consume that byte together. The full `meta_current` record is guaranteed for an accepted transfer because the normaliser's length, timestamp and error information also depends on acceptance. This distinction matters for any future consumer of the interface.

## Did it still work?

I kept the predictors and expected results unchanged. The IPv4 regression included the original three boundary cases. I also reran the Ethernet regression because the fix changed an already verified producer.

| Regression | Stream scoreboard | Metadata scoreboard | Functional coverage in the recorded run |
|---|---:|---:|---:|
| IPv4 before | 100/100 | 97/100 | — |
| IPv4 after | 100/100 | 100/100 | 93.33% |
| Ethernet after | 210/210 | 210/210 | 100% |

Both post-fix simulations reported zero UVM errors and zero fatals. Coverage measures which defined scenarios occurred. The comparisons established whether the observed results matched the predictions.

The ingress and existing Ethernet formal suites also passed bounded model checking, induction and cover. Those checks give regression evidence for the properties already written. The new interface has its own proof obligations, including same-beat classification at EOF, clearing on the first byte, and no state advancement during stalls. The figures above cover the reported regression and existing proofs only. XSim also warned that it did not support the simulation `cover property` statements, so I kept those separate from the UVM covergroup results and formal reachability checks.

## What the fix cost after routing

The routed Vivado report showed `eth_meta_current[meta_eth_is_ipv4]` directly in the path from Ethernet's byte counter to IPv4's header-error register. That confirmed the intended connection was present in the hardware build.

| Worst Ethernet → IPv4 path | Before | After |
|---|---:|---:|
| Logic levels | 4 | 6 |
| Logic delay | 1.244 ns | 1.534 ns |
| Routing delay | 2.538 ns | 3.997 ns |
| Total data path delay | 3.782 ns | 5.531 ns |
| Setup slack | +4.061 ns | +2.387 ns |

The worst path in the group changed endpoints. Previously it ran from the registered Ethernet classification to the IPv4 parse-error register. Now it ran through two Ethernet LUT levels and four IPv4 LUT levels before reaching the IPv4 header-error register. The group lost **1.674 ns of setup margin**. It still met the 8 ns clock requirement.

The wider query covering every path ending in IPv4 found a tighter +1.417 ns path through RX readiness into the byte counter's synchronous reset input. Restricting both ends of a timing query would have missed it.

| Whole routed design | Before | After |
|---|---:|---:|
| Clock period | 8 ns | 8 ns |
| Worst setup slack | +0.103 ns | +0.143 ns |
| Total negative setup slack | 0 ns | 0 ns |
| Worst hold slack | +0.023 ns | +0.008 ns |
| Total negative hold slack | 0 ns | 0 ns |

How could global setup slack improve while the parser path got longer? The revised design's limiting setup path was in the recovery tracker. Its gap-length calculation went through 15 CARRY4 primitives. The parser had enough local headroom to absorb the change without becoming the limiting path.

The two routed builds also differed in the implemented Ethernet counter width, with four counter bits in the newer build compared with sixteen previously. Placement and routing changed too. The 40 ps global improvement cannot be attributed to forwarding alone. The result I can defend is that the revised design met setup and hold at 125 MHz while preserving stream latency.

## What I would take into the next parser review

I now ask one question for every metadata field crossing a parser boundary. **On the edge accepting byte N, does the consumer need the field through byte N−1 or through byte N?**

For the first ordinary IPv4 header byte, the previous Ethernet update was enough. For a frame ending on the EtherType itself, the consumer needed the current update. Testing both sides of that boundary exposed a difference that valid traffic had hidden.

I would revisit elastic buffering if additional protocol layers used up the remaining timing margin or made the ready path difficult to close. At this boundary, the routed measurements supported keeping the existing latency.

---

## Short version for a technical interview

> My SmartNIC passed all 100 stream comparisons, but the metadata scoreboard failed on three short frames. The most revealing was a one-byte frame that came out with two complete MAC addresses. Ethernet and IPv4 sampled the same byte on the same edge, while Ethernet's registered metadata still described the previous accepted state.
>
> I considered a registered elastic stage. It could sustain one byte per cycle, but would add 8 ns at 125 MHz. I checked the routed paths, found local timing margin, and exposed Ethernet's combinational candidate metadata to IPv4. State still advances only on a handshake.
>
> The same IPv4 metadata checks went from 97 to 100 passes. The worst Ethernet-to-IPv4 setup slack fell from 4.06 to 2.39 ns, and the complete design still met setup and hold. That let me fix the boundary without adding a cycle.


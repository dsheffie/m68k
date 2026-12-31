# The 68k front end in RTL: design and conversion plan

Status (2026-11-24): the raw instruction queue and the 4-uop decode
(`dec68k.sv`, "The 4-uop decode" below) are implemented in simulation and
expand PLA instructions from the PLA ROM; everything upstream (fetch, align,
68k decode) and every flow that is not a fast PLA decode are still the C++
model (`fe68k.cc`, `fe68k_scope.hh`, `fe68k_mc.hh`, about 4,800 lines, behind
`fe.sv`). The plan is to replace the model one block at a time. The core
changed once, for the decode queue's 4-wide write (below).

## Why

The core synthesizes (SPARC-free TINY, out of context, ZU3EG: 58,437 LUTs,
82.8%) with the front end stubbed out: `fe.sv`'s non-Verilator branch
drives the lanes from an LFSR. Nothing boots on an FPGA until the 68k front
end is hardware. The budget is tight: about 12k LUTs remain on the part
before routing headroom, for the whole front end and the SoC glue.

## The interface it must keep

Everything the core sees crosses `fe.sv`. The RTL front end keeps that
boundary; the decode-queue port is the one change (the 4-uop decode):

| Direction | Signals | Meaning |
|---|---|---|
| FE → core | `fe_uop[4]`, `fe_n` | Up to four core uops a cycle, `fe_uop[0..fe_n-1]` written into the decode queue; no ack: the front end writes only what fits |
| core → FE | `be_dq_free` | The decode queue's free entries, from its count register alone (this cycle's allocation does not add to it) |
| core → FE | `be_dq_clear`, `restart_valid/pc/mc`, `restart_ack` | Clear and redirect; `restart_mc` says the pc is a millicode address |
| core → FE | `be_dec_active`, `be_dec_hold`, `be_arch_csp`, `be_gidx_*`, `be_xflush_req/op` | Decode control, the retired return-stack depth, the rdg / wrg replay index, an external flush replacing the next instruction |
| core → FE | `branch_pc_valid`, `branch_pc/target`, `took_branch`, `branch_type`, `branch_fault`, `branch_bpu_idx` | Retired-branch reports: predictor training and return-stack repair |
| core → FE | `be_exc_req/pc/upc/acc`, `be_exc_mis` | Assists, access faults, misaligned re-runs |
| core ↔ FE | `be_irq_level`, `irq_ack`, `irq_ack_level` | Interrupt level in, acknowledge out (after the interrupt routine retires) |
| core ↔ FE | `ic_inv_req/op/addr/ack` | CINV / CPUSH of the I-cache |
| core → FE | `g_mmu_regs`, `atc_flush`, `be_gsr_s`, `be_gsr_busy`, `be_iwalk_ok` | Committed MMU state for the ITLB, S for the fetch FC |
| FE ↔ walker | `iwalk_req/va/sup/ack`, `iwalk_rsp_valid/fault/mmusr/pa` | The shared `mmu040` walker (W6) |
| FE ↔ L2 | `ifill_req_valid/addr`, `ifill_rsp_valid/data`, `l2_drop_req/addr/line` | Instruction fills through the L2's L1I port, and the L2's L1I drops (FETCH-L2) |

## Proposed microarchitecture

```
                         L2 fill port            mmu040 walker
                              ^                        ^
   +--------------------------|------------------------|--------------+
   |  Branch predictor ---> ITLB + ITT match ---> L1I + predecode     |
   |  BTB, PHT, return     16 entries, PA out    PA-tagged, lengths   |
   |  stack                                                           |
   |                    Instruction buffer + aligner                  |
   |                    up to 2 instructions a cycle                  |
   |                                  |                               |
   |                    68k predecode: length, flow kind,             |
   |                    PLA base / len / clen                         |
   |                                  |                               |
   |                    Raw instruction queue (4)                     |
   |                                  |                               |
   |       decoder 0: up to 4 uops    |    decoder 1: up to 2 uops    |
   |       PLA rows ---------+--------+--------+--------- PLA rows    |
   |                         |                 |                      |
   |       not a fast PLA decode: decoder 0 starts the slow path      |
   |       long-flow ROM / millicode ROM, whole chunks of <= 4 uops   |
   |                                  |                               |
   |                  uisa_uop x4, packed into 4 write slots          |
   +----------------------------------|--------------------------------+
           ^ restart pc + mode        |  up to 4 uops   ^ be_dq_free
           |                          v                 | (registered)
                 core: decode queue (8), rename, ROB, ICQ
```

### Fetch

- **Branch predictor**: as the model: a BTB of 256 sets × 4 ways tagged by the
  line holding a taken branch's last byte, a 4K-entry PHT with a 12-bit global
  history, an 8-deep return stack, and a 64-entry bpu table the core's
  retire reports index. BTB and PHT go to BRAM / LUTRAM.
- **ITLB + ITT match**: 16 entries, fully associative, LRU, tagged
  {S, VA[31:12]}, an 8K page as two 4K entries, flushed by every
  `atc_flush`. ITT0/1 matched beside it. A miss asks the walker under W6's
  grant rule; a faulting walk marks its page so fetch makes a faulted block.
- **L1I + predecode**: 4 KB, 64 sets × 4 ways of 16-byte lines (the 68040's
  organisation), LRU, tagged and read by PA, inclusive in the L2 (the L2's
  drops invalidate it); CINV / CPUSH of the I-cache drop lines through
  `ic_inv_*`. Predecode keeps
  instruction lengths and classes per line, so the aligner can find the
  second instruction's start without the full decode. Fills: a 16-entry
  request queue, at most 8 in flight.

### Decode

- **Aligner**: up to two instructions a cycle into the raw instruction queue.
- **Predecode (length and flow select)**: the opword gives the flow kind (PLA,
  long flow, millicode, illegal), the brief-format length and, for a PLA
  flow, the template's row base, its length and its core-uop count `clen`
  (the PLA map, `pla68k_map`); a full-format extension word lengthens the
  instruction by its bd / od words (`Machine::scan_full`). Decode-time
  exceptions (privilege, F-line, illegal) and the fault-block rule (an
  instruction that does not fit before a faulted page becomes one fault uop)
  live here. This is the 68k's equivalent of Wong's length decode: what the
  accept needs is known before decode starts.

### The three flow sources

| | PLA (fast) | Long-flow ROM | Millicode |
|---|---|---|---|
| Opwords (of 65,536) | 61,970 (59,324 within 4 core uops) | 140 | 3,418 |
| Length | 1–4 core uops on the fast path; longer flows and index forms take the slow path | chunks of ≤ 8 uops, ≤ 6 stores | routine, any length |
| ICQ instruction | the whole flow | each chunk | each ROM word |
| Decoded by | decoder 0 or 1, whole, in one cycle | the slow path, from decoder 0 | the slow path, from decoder 0 |
| Backpressure | none inside: the room is reserved before decode | whole pieces of ≤ 4 core uops | whole pieces of ≤ 4 core uops |
| Restart inside | impossible (atomic) | back to row 0 (point-of-no-return rule) | resume at the uPC |
| Source of truth | `spec/flows.yaml` | `fe68k_scope.hh` `chunk_flow`, `lower_movem` | uisa `millicode/` (7,763 words) |

- **PLA templates.** `spec/flows.yaml` already builds every flow from three
  parts: source and destination addressing-mode fragments, an op template
  chosen by destination kind and size, and a store. `gen_pla68k.py` turns
  the 61,970 PLA opwords into 1,466 templates of 4,018 rows (61 bits each,
  six block RAMs per copy) and a 64K-entry map; a row's registers and
  immediate are filled from the opword and extension words (`pla_sub`,
  `pla_resolve`). The guest branches are renamed when the ROM is generated
  (`gen_pla68k.py`'s lowerer), so the rows hold lowered ops. The
  expanded table the C++ uses (`FLOW_UOPS`) is the equivalence reference.
- **Long-flow ROM.** A small ROM of rows with the chunk boundaries
  (`eoi`) as bits. MOVEM is one looping row over the register mask
  (find-first-set on the remaining mask), not 16 unrolled rows per form.
- **Millicode ROM.** 7,763 32-bit words (about 8 BRAM36), decoded with the
  generated uisa decoder (`uisa_pkg.sv`). The 5-uop entry sequence (x1 =
  opword, x2 / x3 = the next 8 bytes, x4 = pc + length, gpc = pc) and
  `gexit` (a predicted `gjr x48`) as today. `MC_ENTRY` (opword → routine,
  64K entries) must become a decode PLA too.

### The 4-uop decode

The design, and why: backpressure inside a 68k instruction is what made the
earlier uop sequencer complex (a step pointer the core's ack moved by 0, 1
or 2, `pair`, the rewind across slots), and the ack waited on the expansion
(next section). The 4-uop decode takes whole instructions instead, and the
only thing it stalls on is a registered count.

- **Raw instruction queue** (`dec68k.sv`, 4 entries). An entry is a raw
  instruction: the opword, the extension words at pc + 2 .. pc + 9, pc / npc,
  the prediction, and its predecode (base, len, clen). Until the slow path is
  RTL, an entry can instead be a piece of a C++ flow: up to four field uops
  the model made, at most 4 core uops, whole, the flow's last piece ending at
  its `eoi`.
- **Two decoders, all or nothing per instruction.**
  - Decoder 0 takes the head entry, up to 4 core uops (a writeback store is
    two).
  - Decoder 1 takes the next entry, up to 2 core uops, only when decoder 0's
    is 1 or 2 uops and the core's queue has room for both.
  - So a cycle writes at most 4 uops, and decoder 1's always follow decoder
    0's: decoder 0 fills lanes 0–3, decoder 1 lanes 2–3.
- **Cycle 1, the accept.** The head two entries' `clen` against the room:
  `be_dq_free` (the core's registered count) less what the decode register
  writes this cycle. In the same cycle the PLA ROM reads the head two
  entries' rows, six of them, addressed from the registered head (three
  dual-port copies: two for decoder 0's four rows, one for decoder 1's two).
  The read does not wait for the accept: an entry not taken is read again
  next cycle.
- **Cycle 2, the decode register.** The taken entries and the ROMs' output
  registers. The rows are expanded into field lanes, four `uisa_uop`s make
  the core uops (each lane's call / return depth after the lanes before
  it), and they are packed into the core's four write slots (`fe_uop`,
  `fe_n`). A writeback store's two uops go together.
- **Commit and rewind.** An entry leaves the queue when the instruction it
  ends has been written (`r_ihead`: the open instruction's first entry).
  `be_dq_clear` without a restart rewinds the head to `r_ihead` and drops
  the decode register; so does an external flush op written in place of the
  decode register (`xflush`, test-only). A restart drops every entry.
- **Decode hold.** With `be_dec_active` low or `be_dec_hold` high the decode
  register holds and the ROMs re-read its rows; nothing is accepted.
- **Interrupts** are entered only at 68k instruction boundaries, never inside
  a routine or a long flow.

### The slow path: decoder 0 starts it

Decoder 0 flags any instruction that has no fast PLA decode: a long flow, a
millicode instruction, a PLA flow of more than 4 core uops, an index form,
anything the predecode marks illegal or privileged. Decoder 1 never takes
one. The slow path then owns decode until the flow is written:

- It is the one sequencer left, for the long-flow ROM and the millicode ROM
  (and later index expansion): a row pointer or uPC that walks its ROM.
- It writes **whole pieces of at most 4 core uops**, each only when
  `be_dq_free` has room for it, by the same accept rule as the fast path.
  No piece is ever partly written, so no ack reaches the ROM address and
  there is no rewind inside a piece.
- The instruction stays at the queue's head until its last piece is
  written; then fast decode resumes behind it.
- Delivery is still not atomic for an instruction of several ICQ
  instructions: a long flow's first chunks wait in the ROB for the rest, and
  the ICQ retires nothing of an ICQ instruction until its `eoi` uop has
  arrived and everything has completed.

Today the C++ model stands in for the slow path: it cuts a flow into pieces
of at most 4 core uops and hands each as a queue entry, which decoder 0 or 1
takes like any other. Replacing that with the RTL sequencer (R2, R4) changes
nothing downstream.

How often it runs, from the model on three Linux checkpoints (15M cycles
each): 89–95% of PLA-record instructions are at most 2 field uops, more than
99.99% at most 4 (in core uops, with writeback stores as two: 77–87% at most
2, 98.3–99.5% at most 4). About 10% of delivered instructions are not PLA
records today (index forms, reshaped flows, long flows, millicode), and all
of those go to the slow path.

### Timing

The rule: every path into the accept and into the ROM address starts at a
flop, and decode is feed-forward.

- **The accept** sees the entries' `clen` (flops), `be_dq_free` (the core's
  count register) and the decode register's own count. Nothing from the
  expansion, `uisa_uop` or the core's same cycle.
- **The ROM address** is `r_rec[head].base + k`, from the registered head,
  with one mux for the hold.
- **Decode** (ROM output → `pla_sub` / `pla_resolve` → four
  `uisa_uop`s → pack → the core's `r_dq` write) ends at the decode queue's
  registers and loops back to nothing.

How we got here, for the record:

| Version | WNS | Why |
|---|---|---|
| R1 sequencer, C++ uops in slots | +0.39 ns | lane flops → `uisa_uop` → `w_wb` → ack1 → step → slot mux → lane flops |
| PLA ROM as the lane register | −3.12 ns, 41 levels | the same loop plus the ROM's clock-to-out, the expansion, and base + step into the ROM address |
| ROM read ahead six rows, ack picks from four expanded candidates | +1.26 ns | met, but a 6-position walk, three ROM copies, four expanders and an extra handover cycle to work around the ack |
| 4-uop decode, first cut | −8.56 ns, 60 levels | the return-stack depth (`csp`) chained through the four lanes' `uisa_uop`s in series |
| + `csp` from field ops (`csp_fdelta`) | −0.31 ns, 32 levels | ROM → `pla_lower_op` → lane mux → `uisa_uop` → pack → `r_dq` |
| + branch rename in the ROM (this design) | **+1.05 ns**, 30 levels | `r_di0` → lane mux → `uisa_uop` → pack → `r_dq`; no ack inside an instruction |

The `csp` chain lets the four lanes decode in parallel: each lane's depth
is the previous one's plus a delta computed from the field op (CALL +1
unless 4, RET −1 unless 0, not for an instruction fault). A Verilator
assert (`FE CSP`) checks it against `uisa_uop`.

**Area** (tiny config, the C++ handover replaced by a stub, so `r_uop` is
trimmed and the numbers are a lower bound): 79.1k LUTs on a 70.56k part
(112%), 30.9k FFs, 37 BRAM. `fe` 15.3k, of which `dec68k` 11.4k. R1
with the same stub was already 71.5k, so the part was full before this
design; the 4-uop decode adds about 7.6k.

**Validation** (the final binary's directed run predates the ROM rename;
the Linux smoke is cycle-identical after it): directed 128/128 (after the
`--crack` millicode uops were counted as two core uops), uisa ×3 and the
19 random campaigns clean, Linux 57M cycles clean at IPC 0.237586
(PLA slice 0.240218).

The lesson, as in Wong's pipeline: the accept must be decided from what is
known before decode (his length decode, our predecode `clen`), never from
decode's own output. The core's ack was cheap all along; what it waited on
(the core-uop count, from `uisa_uop`) was the problem.

- **Cost.** One cycle between accept and write: on the Linux checkpoint
  818.65M (3M cycles) IPC is 0.18338, 1.9% below R1's 0.18686. An 8-entry
  raw instruction queue gets back only 0.3% (0.18394). The decode queue
  grew from 4 to 8 entries (`LG_DQ_ENTRIES` 3) so that a whole instruction
  can be reserved a cycle ahead; with 4 entries IPC was 0.17372.

### The design we started from: Henry Wong's x86 soft core

Our front end is this design, retargeted to the 68k ISA and a narrower decode.

Source: H. Wong, *A Superscalar Out-of-Order x86 Soft Processor for FPGA*,
PhD thesis, University of Toronto, 2017. Fig 5.1 is the whole pipeline,
Fig 6.8 the decode stages with numbered flop lines 0–7, and Fig 7.6 the
renamer's input. The target is Stratix IV; decode reaches 247 MHz, the
align stage alone about 330 MHz, and the renamer 317 MHz against a
300 MHz target.

Where his flops are (Fig 6.8):

| Lines | Stage | Notes |
|---|---|---|
| 0→3 | length decode | 8 length decoders; a stage that collects lengths; a stage that computes the lengths of instruction *pairs* |
| 3→4 | align | 24-byte queue, picks two instructions per cycle. The one real timing loop ("the next dequeue cannot begin until the previous dequeue has completed"); the length-pair stage exists to leave one mux on it |
| 4→5 | decode/crack 1 | opcode ROMs (one per instruction, up to two uops each), output registered at line 5; operand decode runs alongside |
| 5→6 | decode/crack 2 | operand substitution (decode-time immediates and addressing modes muxed into uop fields). Line 6 holds up to four fully expanded uops: **the equivalent of our decode register's output, before the pack** |
| 6→7 | micro-op queue | 32 entries × 165 bits in four MLAB banks, up to 4 enqueues per cycle, bypass muxes for single-cycle latency. 2625 of the decoder's 5833 ALUTs |

- He states the decode stages are feed-forward "with no loops", so more
  pipeline stages could be added freely.
- **Backpressure:** rename stalls against the micro-op queue, not against
  decode, so decode never sees a same-cycle ack. The thesis doesn't say how
  the micro-op queue's stall is computed. It does state the general pattern
  for the 8-entry unpipelined-ops FIFO: the queue exists "to decouple the
  detection of structural hazards … from the assertion of the stall signal",
  and stall is "asserted if the FIFO is nearly full". That the micro-op
  queue works the same way is an inference. Our accept against
  `be_dq_free` borrows this pattern.
- **Microcode and string ops enter at rename stage 1, not through decode**
  (Fig 7.6): a mux chooses between "From Decode", "String-op ×2" and
  "μcode ×2", with a `Pause?` input. An instruction that needs microcode
  decodes to one uop flagged *pause-after*, and rename stalls until the
  microcode unit has produced the whole sequence. The queue never holds a
  partly sent microcode flow. His microcode was never built in hardware
  (about 500 ALMs, estimated), and instructions of more than four uops are a
  decoder corner case (0.08% of instructions).

What we take from it:

1. His length decode before the align queue is our predecode before the raw
   instruction queue: the accept knows each instruction's uop count without
   decoding it.
2. His decoders cover the common case in one pass (up to four uops) and hand
   the rest to microcode. Our decoders 0 and 1 do the same, and decoder 0
   starts the slow path for the rest.
3. His micro-op queue is our core decode queue, grown to 8 and written up to
   4 a cycle against a registered free count.
4. We inject the slow path's uops through the same write slots, not at
   rename: 3,418 opwords go to millicode here, against his rare x86 cases.

### Rules the RTL must keep (deadlock and correctness)

1. An ICQ instruction fits the ICQ window and the ROB: `FLOW_MAX + 1 ≤ ROB`
   (8 + 1 ≤ 16; `LG_ROB_ENTRIES` 4).
2. An ICQ instruction holds no more stores than LSU slots (6).
3. A serialized flow fits the decode queue (8 uops).
7. Every queue entry, and every slow-path piece, is at most 4 core uops, and
   is written whole.
4. Long-flow chunks keep the point-of-no-return rule (P1–P4, FE68K.md S5).
5. Guest fetch waits while a gsr writer is in the core unless the line's
   translation does not depend on S (W6).
6. An I-walk is granted only with the ROB and decode queue empty and the l1d
   drained (W6).

## Converting from C++ to RTL

### Principles

1. **Move the DPI boundary inward, one block per slice.** Each slice
   replaces one C++ block with RTL and leaves everything upstream in C++.
   The core never changes.
2. **Shadow every converted block.** Under `+define+FE_SHADOW` the C++ model
   keeps running with the same inputs (the core's acks, restarts and
   reports drive both), and its version of the converted block's outputs is
   compared with the RTL's every cycle; the first divergence stops the run
   with both values. The model already does this in small ways (predecode
   "agreed / mismatched", the PNR probe), and lock-step against q800sim stays
   on top.
3. **One source of truth for tables.** Generate the SystemVerilog tables
   from the uisa spec, as `tools/gen_sv.py` already does for `uisa_pkg.sv`:
   flow templates from `flows.yaml`, the millicode image and entry decode
   from the millicode build. No hand-copied tables.
4. **Exhaustive equivalence where the input space is small.** The PLA and
   flow-select logic take an opword (65,536 values) plus extension words; a
   Verilator testbench walks every opword with representative extension
   words and compares against `FLOW_UOPS` / `FLOW_KIND` / `FLOW_ILEN`.
5. **Every slice passes the full gate** before the next starts: uisa_tests ×
   3 modes, the 128 directed tests, the random campaigns, the Linux
   checkpoint, and an out-of-context synthesis to track LUTs against
   the budget.

### Order: from the core outward

| Slice | Becomes RTL | Stays C++ | Shadow compares |
|---|---|---|---|
| R1 | Uop sequencer: step pointer, two-lane read, acks, pair, rewind, restart drop (done; replaced by the 4-uop decode) | everything that decides the uops (the model hands over decoded instructions) | lanes, pair, every cycle |
| R3 | Raw instruction queue and 4-uop decode; PLA flow expansion from templates (done in simulation) | 68k decode supplies opword, extension words, pc and the predecode; the slow path is C++ pieces | every field uop written, against the model's next; exhaustive opword sweep offline |
| R2 | Slow path, millicode ROM: started by decoder 0; uPC loads, entry sequence, `gexit`, restart into a routine, `mc_rec` | 68k decode chooses the routine | each millicode uop |
| R4 | Slow path, long-flow ROM (MOVEM, long index / bitfield forms), and PLA flows over 4 core uops | | each chunk |
| R5 | 68k decode: length, flow select, EA and index expansion, decode-time exceptions, fault blocks | aligner and fetch | the decode result per instruction |
| R6 | Instruction buffer and aligner, 2-wide | fetch | the instruction stream |
| R7 | L1I, predecode, fill queue | ITLB, predictor | fetched blocks |
| R8 | ITLB, ITT match, walk port | predictor | translations, walk requests |
| R9 | Branch predictor and resteer | — | predictions; then `fe68k.cc` leaves the `ooo_core` build and stays as the reference for `fe68k_unit` and the shadow |

Why from the core outward:
- R1 put the backpressure and restart logic in hardware first; it is the
  part the core's correctness leans on. R3 then showed that backpressure
  belongs at instruction granularity, which replaced R1's sequencer.
- R2 and R4 are one slow-path sequencer with two ROMs behind it, started by
  decoder 0 and writing whole pieces by the fast path's accept rule.
- Each later slice keeps the interface it replaces, so the shadow compare
  is always on a well-defined stream.
- The fetch side (R7–R9) already has hardware-shaped interfaces (the L2 fill
  port, the walker port), so it can go in parallel with R3–R5 if two people
  work on it.

The opposite order (fetch first) would put the easy, standard blocks in
hardware first but leave the decode and flow logic, the riskiest part and the
largest unknown in LUTs, until last.

### Area tracking

After each slice, run the synthesis and record the front end's share
next to the back end's. The budget is the risk: the back end is 58.4k LUTs
today and the part has 70.5k. If R3–R5 show the decode logic will not fit,
the options are, in order: trim the back end (the 5.6k `free_fifo` instance
that is four times its siblings; exec glue at 14.3k), single-wide decode,
smaller BTB / ITLB, or a larger part.

## Open questions

- **The extra cycle.** The accept → write cycle costs 1.9% IPC. A bypass that
  writes a single fast-path instruction the cycle it is accepted would put
  the expansion back on a path into the core, so measure before trying.
- **`MC_ENTRY` and `FLOW_*` as logic.** Both are 64K-entry tables. The PLA
  map is 64K × 26 bits (about 40 BRAM36 as a ROM), simulation-only today.
  How compact are they as decode PLAs? A first experiment: synthesize the
  generated flow-select and template-select logic alone.
- **Is decoder 1 worth it?** IPC on the Linux checkpoint is about 0.24;
  measure with decoder 1 off.
- **Where index expansion happens.** In the slow path (long-flow ROM rows)
  or as wider PLA templates.
- **Predecode format.** What the aligner needs per byte or per word, and the
  L1I's extra bits.
- **Shadow-mode cost.** The model must be stepped with the RTL's write counts to stay
  in lock-step; confirm it has no hidden dependency on its own lane outputs.

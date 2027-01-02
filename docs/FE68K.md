# The 68k front end: a C++ model on the RTL back end

Status: milestone 1, slices S0-S6 done (2026-11-18); S7 (folded base updates) done; S8 (a second, simple integer ALU pipe) done.

The millicode switch latency is modelled (`fe68k.cc` `mc_start` / `mc_tick`, 2026-11-27). A ROM start waits until nothing older is ahead of it in the queue (the R2 sequencer is started by decoder 0), then `--mc-start` cycles (default 1). A taken branch, call, return or jump inside a routine waits `--mc-taken` cycles (default 1); `--mc-start -1` gives the old timing. Measured on three Linux checkpoints (15M cycles each), it costs 0.13–0.25% of 68k IPC at 1/1 and 0.8–1.4% at 3/2. The wait for older uops alone costs nothing measurable (ck833 at 0/0 retires the baseline's instruction count).

## Goal

Run 68k code on the out-of-order RTL back end (`core`), with the 68k front end
written first as a cycle-driven C++ model behind a DPI shim. The model's
interface to the RTL is the one a real RTL front end would have
("anatomically correct" signals), so the C++ can later be replaced block by
block.

The front end is Henry Wong's design (*A Superscalar Out-of-Order x86 Soft
Processor for FPGA*, PhD thesis, University of Toronto, 2017), retargeted to
the 68k ISA and a narrower decode, one instruction a cycle. FE68K_RTL.md
"Henry Wong's x86 soft core" describes his pipeline and what we take from it.

## What already exists

- **The back end** takes decoded uops: `core.sv`'s `fe_uop0/1` lanes with
  valid, pair and ack, and the `be_*` back-end-to-front-end signals: queue
  clear, active, hold, retired return-stack depth, gidx replay, external
  flush and exception request. `uop_t.eoi` marks an instruction's last uop.
  `fe_uisa.sv` is the uisa-mode front end behind that interface.
- **The 68k-to-uisa mapping** is generated from `~/code/uisa/spec/flows.yaml`
  into `build/uisa_flows.inc`. Each opword maps to a PLA flow, the MOVEM
  sequencer or a millicode entry. The flow uops (`uisa_fuop`) are op, rd, rs1
  and rs2, plus an immediate kind and an extension-word offset.
  `uisa_model::select_flow` picks the flow, including the second-level XSEL
  decode, and `uisa_model::Machine` runs one as a functional model.
- **Millicode** is a uisa image (`build/uisa_millicode.inc`) with an entry
  table (`MC_ENTRY`).
- **Reference CPU:** q800sim's 68040 interpreter (`cpu.cc`), reached through a
  `bus_t`. It is independent of the uisa flows, so it checks them too.

## Interface decisions

1. **The front end delivers decoded uisa fields, not instruction words.** PLA
   uops have full 32-bit immediates and can't be encoded. Each lane carries:
   - op, rd, rs1, rs2 and imm (32 bits);
   - pc, `npc` (fall-through) and `eoi`;
   - the prediction: taken and target.

   The RTL keeps the mapping from decoded fields to `uop_t` that
   `decode_uisa.sv` already does: `decode_uisa` is split into
   encoding-to-fields (the generated `uisa_decode`) and fields-to-uop.
   Attributes such as reads and writes, memory size, unit and cti come from a
   generated function of `op`, so one spec drives both sides.
2. **The pc and fall-through are explicit per uop.** A PLA uop's pc is its 68k
   instruction's address, and its `npc` is pc + the instruction's length. A
   millicode uop's pc is its millicode address, and its `npc` is pc + 4. The
   back end computes not-taken and return targets from `npc`, never from
   pc + 4.
3. **Guest-pc arithmetic is resolved at decode.** `gpcaddi rd, k` is lowered
   to a move of the constant (68k pc + k) into rd. `gpushr` is lowered to that
   constant plus a `st.32.pre.gd`. `gbcc`/`gbnz` become conditional branches to
   the constant target 68k pc + disp, and `gjr` becomes an indirect jump. None
   of them needs new back-end state.
4. **Millicode reads `gpc` as guest register 48** (`G_PC`), written at
   millicode entry. `gexit` resumes the 68k stream at that register.
5. **Redirects carry a mode.** A back-end restart (mispredict, trap, flush)
   tells the front end the pc and whether it's a 68k address or a millicode
   address, plus the return-stack depth (already exported).
6. **The checker steps at the 68k instruction's end** (S4: `insn_end`, not
   `eoi`; see the S4 status). `top.cc` steps q800sim's
   interpreter once per retired 68k instruction and compares d0-d7, a0-a7, the
   CCR and the pc. Millicode-internal registers aren't compared. Stores are
   compared through memory.

## Milestone 1 slices

| Slice | Content | Done when |
|---|---|---|
| S0 | `ooo_core --m68k`: `fe.sv` (DPI) replaces `l1i` + `fe_uisa`; the C++ front end fetches from `top.cc`'s memory; q800sim CPU linked as the checker; field-input decode path | a 68k NOP/MOVEQ loop retires and checks |
| S1 | Straight-line PLA flows (no guest control flow, no indexed modes, no millicode): MOVE, ALU, immediates, every non-indexed EA mode | random straight-line 68k streams check clean |
| S2 | Guest control flow (`gbcc`, `gbnz`, `gjr`, `gpushr`, `gpcaddi`); C++ branch predictor; restart with mode | random streams with branches, BSR/JSR/RTS |
| S3 | `PSEUDO_IDX` expansion (brief-format index modes); `FLOW_MAX` raised to 8 | indexed modes in random streams |
| S4 | Millicode entry and exit: millicode fetch and field decode in C++, `gexit`, rdg/wrg | every millicode instruction class in random streams |
| S5 | MOVEM and long flows (point-of-no-return rules) | MOVEM in random streams (done: below) |
| S6 | L1I with AMD-style predecode (length-if-start, incomplete, branch class, route per 16-bit parcel); exceptions and trap entry flows | trap tests; predecode invalidation under the 040 CPUSH/CINV contract (done: below) |

After milestone 1: the hardware table walker, then the Quadra 800 devices in
`top.cc` (reusing q800sim's models), then a Linux boot.

## Status: S0 and S1 (2026-11-17)

- **Field path.** `decode_uisa.sv` is now encoding-to-fields only (the
  generated `uisa_decode`); fields-to-uop is `uisa_uop.sv`.  The 68k front end
  builds its `uisa_dec_t` from the generated `uisa_attrs(op)` (uisa
  `tools/gen.py`) plus rd, rs1, rs2 and the 32-bit imm; `tie_violation` is
  computed from rd and rs1.  uisa's `tests/tb_decode.sv` checks, for every
  variant's vector, that `uisa_attrs(op)` plus the fields equals the decode.
  The address space is a function of the op for every variant.
- **npc.** `uop_t.npc` and the ROB's `npc`: serializing restarts, NF skips,
  `U_BR`'s not-taken target and link use it.  uisa mode sets pc + 4.  The
  memory pipe's displacement is now the whole 32-bit `{jmp_imm, imm}`: a 68k
  flow's immediates (abs.L, d16 + k) don't fit in 16 bits.
- **`ooo_core --m68k`** (a run-time mux in `core_l1d_l1i.sv`, `m68k_mode`):
  `fe.sv` feeds the core, and the l1i never sees a restart (it stays idle).
  Every signal crossing the DPI boundary is listed in `fe.sv`.  The C++
  model is `fe68k.cc`.  Its fetch port is fixed latency (`FETCH_LAT` = 4)
  through `top.cc`'s memory image, and it isn't coherent with stores (S6).
- **Checker.** `top.cc` steps q800sim's 68040 (`m68k_ref.hh`) once per
  retired 68k instruction and compares d0-d7, a0-a7, the CCR and the next pc.
  Memory is compared at the end.
- **End of a test.** The opword `BKPT #0` (0x4848) is delivered as a uisa
  `halt`.  An instruction outside the slice (`fe68k_scope.hh`) is delivered as
  an illegal uop, so the core stops at it ("M68K NOT IN SLICE").
- **Tests.** `m68k_tests/run_m68k.py` runs the directed programs
  (`directed.py`, hand-encoded with `m68kasm.py`) and random straight-line
  programs from `m68k_gen`.  The generator checks each candidate against
  q800sim and the uisa flow model.
- **Open problems found:**
  - 1416 opwords have a flow of 5 or 6 core uops, which is over FLOW_MAX 4.
    A writeback store is two core uops.  These include MOVE (An)+ / -(An) to
    (An)+ / -(An), CMPM, and ADDX / SUBX -(Ay),-(Ax).
  - d16(PC) needs `gpcaddi`, which is S2.  (Done in S2.)
  - EXG is unmapped in the flow tables.
  - The core requires natural alignment for guest data accesses, and a 68040
    doesn't.
  - The core's gsr starts at 0 (user state).  No S1 flow reads it.
  - UNLK A7's flow disagrees with q800sim.

## Status: S2 (2026-11-17)

Guest control flow runs on the core, predicted by a C++ branch predictor in
the front end.  No new back-end state; one new decode case (`gjr`, below).

### Lowering (`fe68k_scope.hh` `lower()`, shared with the generator)

`pc` is the 68k instruction's address and `b` the flow uop's resolved
immediate (`uisa_sem.inc`: the guest-pc ops use `GPC_INSN + b`).  Every
target below is in the form `exec.sv` computes: `U_BR`'s `pc + imm` (`jal`,
`bcc`, `b.ne`/`b.eq`), with the not-taken path the uop's `npc`.

| Flow uop | Field uops delivered (core uops) |
|---|---|
| `gpcaddi rd, b` | `addi rd, x0, pc+b` (1) |
| `gpushr a7, b` | `addi x31, x0, pc+b` ; `st.32.pre.gd x31, -4(a7)` (1 + 2) |
| `gbcc.t b` | `jal x0, b` (1) |
| `gbcc.<c> b` | `bcc.<c> b`: on the renamed NZVC (1) |
| `gbnz rs1, b` / `gbz` | `b.ne rs1, x0, b` / `b.eq` (1) |
| `gjr rs1, b` | `gjr rs1, b`: to `rs1 + b` (1) |
| `gjr x0, b` (JMP/JSR abs) | `jal x0, b - pc` (1) |
| `gpcaddi t, b1` ... `gjr t, b2` (JMP/JSR d16(PC)) | `jal x0, b1 + b2`; the `gpcaddi` goes when `t` is a flow temp nothing else reads (1) |

So BSR is `addi x31` + `st.32.pre.gd` + `jal` (4 core uops), JSR (An) /
d16(An) the same with `gjr`, JSR d16(PC) and JSR abs.L fold to the BSR
sequence (4), RTS is `ld.32.gd x27, 0(a7)` + `addi a7, a7, 4` + `gjr x27, 0`
(3), DBF is its flow with `b.ne` (4), and Bcc / BRA one uop.

- **x31 (flows.yaml t3) is the front end's** for `gpushr`'s return address.
  A pushing flow that names x31 is out of scope (none does).
- **`gjr` needed one decode case.**  `jalr` jumps to `(rs1 + imm) & ~3` (uisa
  code is 4-aligned); 68k code is 2-aligned.  `uisa_uop.sv` has a parameter
  `GUEST_JR`: in `fe.sv`'s instances (1), a `gjr` field uop is a `U_BR`
  (`BT_IND`) and `exec.sv` jumps to `rs1 + imm`.  The uisa encoding path
  keeps 0, so a `gjr` there is still illegal and uisa mode is unchanged.
- **Branch class.**  The lowered ops' `br_type` is `BT_UNCOND` (`jal`),
  `BT_COND` or `BT_IND` (`gjr`): the core cannot tell a call or a return.  It
  doesn't need to: the front end classifies each flow (a call pushes; a
  return is a `gjr` through a register loaded from (a7); otherwise uncond,
  cond or ind) and keeps the class in its own bpu table.  The core's
  `branch_type` crosses the DPI boundary but is unused.
- **Scope.**  Every flow is lowered before the FLOW_MAX count.  Still out:
  DBcc with cc other than F (6 core uops), JMP/JSR through an index (S3),
  RTR/RTD (millicode, S4), MOVE to CCR (millicode).

### Interface additions (`fe.sv`)

| Signal | Direction | Meaning |
|---|---|---|
| `branch_pc_valid`, `branch_pc`, `branch_target`, `took_branch`, `branch_type`, `branch_fault`, `branch_bpu_idx` | back end -> model | The core's retire-time branch report, as the l1i gets it in uisa mode (`core_l1d_l1i.sv` routes it to `fe`; the l1i sees none in m68k mode).  One branch a cycle; `branch_fault` = it mispredicted (a restart follows, in the same cycle or later). |
| per lane `bpu` (`LG_BPU_TBL_SZ` bits) | model -> back end | The model's bpu table index for a branch uop: it rides in `uop_t.bpu_idx` to `branch_bpu_idx`. |
| per lane `pred`, `ptgt` | model -> back end | Already there in S1, now driven: taken, and the target. |

### The predictor (`fe68k.cc`)

- **BTB**: 256 sets x 4 ways, indexed and tagged by the 16-byte line holding a
  taken branch's last byte.  An entry holds the branch's end (its npc, full
  address), last target and class.  Allocated by a taken branch at retire,
  LRU.  (2 ways thrashed: a 16-byte 68k line often holds several taken
  branches.)
- **PHT**: gshare, 4096 2-bit counters, index `(end >> 1) ^ ghr`, a 12-bit
  ghr of the BTB-predicted conditional branches.
- **RAS**: 8 entries, circular.
- **At fetch**: one block a cycle.  The BTB entries of the block's line that
  end after its start are taken in order: a cond by the PHT (the ghr
  shifts), a call pushes its end, a ret pops; the first predicted-taken ends
  the block and steers the next fetch.  Each block keeps the history (ghr,
  RAS) from before its predictions.
- **At decode**: the instruction ending where fetch predicted must be that
  branch, of that class, else the prediction is dropped (the block runs on
  to its line's end).  A direct branch's predicted target is checked.  A
  direct jump or call fetch did not predict taken, and any return, redirect
  fetch from decode (the return pops the RAS there).  Other branches without
  a fetch prediction go as not taken.
- **Training** is from the retire report only, through the bpu index: the
  entry (pc, npc, class, PHT index, whether the ghr shifted) is the front
  end's record of what it predicted.  A taken branch allocates or updates
  the BTB, a cond updates its counter, and a retired copy of the ghr and RAS
  follows the retired branches.
- **Restart**: flush the blocks and the uop queue, bump the fetch tag, and
  reload the speculative ghr and RAS from the retired copies.  This is
  repair-on-retire.  It is exact because a mispredict restarts at
  retirement, after every older branch has retired.  The retire report of
  the mispredicted branch comes in the same cycle as the restart, and the
  model takes it first.

### Re-delivery after a queue clear

The core never clears the decode queue without a restart.  A mispredict's
restart comes first, then `be_dq_clear` in RAT.  A serializing restart's
`be_dq_clear` comes one cycle before the restart.  Either way, the restart
flushes the model.  So the S1 "re-deliver a partly handed-over instruction"
path is unreachable from the core: 0 rewinds in every run.
`m68k_tests/fe68k_unit` drives the model alone and covers it: a clear with
no restart re-offers the instruction from its first uop, with identical
fields, exactly once.  A restart instead discards it.

### Tests

- **Directed** (`directed.py`):
  - `bcc_all`: 14 conditions x .B/.W x the 11 reachable NZVC values, plus BRA.
  - `dbf`: count, exit at -1, the high word kept, nested, a 201-iteration loop.
  - `bsr_rts`: nesting within the RAS.
  - `jsr_an`: (An), d16(An), abs.L, d16(PC), and a JMP (An) alternating between two targets.
  - `jmp_pc`: JMP d16(PC) back and forward, JMP abs.L, LEA/PEA d16(PC).
  - `rts_corrupt`: the return address replaced, or bumped by 2.
  - `recursion`: 20 deep through three routines, so the overflowed returns differ; expects exactly 36 returns mispredicted.
  - `ras_repair`: an xorshift-driven branch whose wrong path holds an RTS; expects 0 returns mispredicted.
  - `pcrel_data`: d16(PC) loads from a constant pool.
  - `patterns`: periodic branches and a SUBQ/BNE loop.
  - `not_in_slice` now uses MOVE #imm,CCR (millicode); BRA is in scope.
  - Directed tests may carry exact predictor counts (`run_m68k.py`).
- **Random**: `m68k_gen --cf` (`run_m68k.py --cf`) follows the program's execution on the reference and builds it construct by construct:
  - forward Bcc/BRA over blocks (both directions);
  - DBF and SUBQ/BNE loops (counter protected, later iterations replayed and re-checked);
  - calls to new subroutines by all six forms (BSR.B/.W, JSR (An)/d16(An)/abs.L/d16(PC)), sometimes in chains 9-12 deep;
  - calls to finished subroutines (replayed);
  - JMP over junk words (wrong-path decode material);
  - constant pools with d16(PC) loads.

  Inside subroutines, a7 and the return-address stack window are protected.  Rollback is by undo log.  The finished image is re-run on a fresh reference as a self-check.  The S1 mode is unchanged (byte-identical programs).

### Results

- **uisa mode unchanged**: 148/148 at `--crack 0`, 15 and 47, and every
  test's `total_cycle` is identical to the pre-S2 binary.
- **m68k, S1**: 64 seeds x 20000 straight-line plus directed, clean.  The S1
  generator still makes byte-identical programs.
- **m68k, S2**: 20 directed tests (with `fe68k_unit`) pass.  256 seeds x 20000
  control-flow programs are clean: 5.14M instructions, 2.02M branches.
- **`--xflush-every 97`**: clean on directed + 32 control-flow seeds, and on
  16 straight-line seeds.
- **Predictor, random control-flow campaign**: 79.0% right overall.

  | Class | Right |
  |---|---|
  | cond | 49.9% (the conditions are on random data, so this is the floor, not the predictor) |
  | uncond | 100% (direct: decode always knows) |
  | call | 81.0% (indirect JSR (An) / d16(An) to a subroutine called once: a BTB miss) |
  | ret | 88.8% (chains past the RAS, and returns behind a restart) |
  | ind | 49.0% (JMP (An), each mostly run once) |

- **Predictor, directed loops**:

  | Test | Right | Notes |
  |---|---|---|
  | `dbf` | 87.5% | |
  | `patterns` | 85.1% | 64 iterations, period-2 and period-4 branches, warm-up included |
  | `bsr_rts` | 93.3% | 0 of 40 returns mispredicted |
  | `ras_repair` | 84.1% | 112 of 200 conds on xorshift data, 0 of 252 returns |
  | `recursion` | | 36 of 60 returns mispredicted: exactly the overflowed ones |
  | `rts_corrupt` | | 8 of 8 returns mispredicted: all corrupted |

- **Mutants** (a scratch copy; the directed set plus 16 control-flow seeds x 5000):

  | Mutant | Caught by |
  |---|---|
  | not-taken npc + 2 on branch uops | `bcc_all`, `dbf`, `jsr_an`, `ras_repair`, `patterns`; 16/16 seeds |
  | RAS not repaired at a restart (ghr still is) | `recursion` (ret_mis 21, expected 36), `ras_repair` (ret_mis 54, expected 0).  Random seeds don't catch it: performance only. |
  | `gpcaddi` off by 2 | `jsr_an`, `jmp_pc`, `rts_corrupt`, `pcrel_data`; 16/16 seeds |
  | `gjr` masked to 4-byte alignment in exec | `bsr_rts`, `jsr_an`, `rts_corrupt`, `recursion`, `ras_repair`; 16/16 seeds |

### Open problems

- DBcc with cc other than F is 6 core uops: out until FLOW_MAX goes to 8 (S3).
- A BTB entry is allocated only at retire, so an indirect call or jump
  mispredicts at least once per site.  There is no indirect target predictor
  beyond the BTB's last target.
- Decode stops at an out-of-slice instruction or the end opword, even on a
  wrong path, until the restart.  That is correct, but `last_stop()` is the
  last one delivered.
- The fetch tag is 4 bits.  That's safe at fetch latency 4 with one bump a
  cycle.
- Design decisions: 1-3 held.  Decision 3 needed one addition: `gjr` cannot
  be `jalr` (alignment mask), so it has its own `U_BR` case, gated by
  `GUEST_JR`.  Decision 5 (redirect mode) is still S4.

## Status: S3 (2026-11-17)

`FLOW_MAX` is 8, and the front end expands `PSEUDO_IDX` (every indexed mode:
brief format and the 68020 full format) into core uops at decode.  Every PLA
flow is now in scope except SR-dependent selections and cas flows.

### FLOW_MAX = 8 (`machine.vh`, `core.sv`)

`machine.vh` defines `FLOW_MAX`; the Makefile still passes it to the C++.
The ICQ was already written in terms of `FLOW_MAX`: the window is
`ICQ_W = FLOW_MAX + 1` rotated entries, and FLOW LENGTH, the window checker
and `r_alloc_n` (8 bits) needed no change.  What did change:

- **`w_dq_head_whole` was only exact for flows of up to 3 uops.**  It was
  `eoi | !open | cnt > 2`: with 3 uops of an open 4-uop flow in the decode
  queue it said "whole".  It is now exact: the head instruction is whole when
  some uop in the queue has eoi set (only the youngest instruction can be
  open).  The two agree for flows of up to 3 uops, so uisa mode is unchanged.
- **A serialized flow must fit in the decode queue (4 entries).**
  `ALLOC_FOR_SERIALIZE` allocates the flow whole, and nothing is pushed
  outside ACTIVE, so a serialized flow of more than `2^LG_DQ_ENTRIES` uops
  could never start.  That limit is independent of `FLOW_MAX`.  A new checker
  stops on one (SERIALIZED FLOW LENGTH), and `machine.vh` documents the rule.
  No serialized flow is in the 68k slice (cas is out); uisa's are at most 3
  uops.  Raising the limit would mean pushing during `ALLOC_FOR_SERIALIZE`
  (changes uisa timing) or a deeper decode queue.
- The window must fit in the ROB (`FLOW_MAX + 1 <= ROB_ENTRIES`): an
  elaboration-time `$error`.  The 16-entry ROB holds two 8-uop flows.
  FORMAL's 4-entry ROB would need `+define+FLOW_MAX=3`.
- Everything else checked out for 5-8 uops: `w_rob_only_open_flow` (the open
  flow is within the window), the second retire slot (the next instruction
  ends at window bit `FLOW_MAX` at most, behind a one-uop head), the
  uncached-in-flow trap and `in_flow` / `flow_nf` (per-uop bits), and a
  non-serialized flow streaming through the 4-entry decode queue.

**uisa long flows (test-only).**  The new `top.cc` options `--crack-pre P` and
`--crack-post Q` go to `fe_uisa.sv` in `crack_mode[13:6]`.  An instruction
that decodes to one plain ALU uop or one guest load (not serializing, not a
branch) becomes a flow of P pads, its uop, then Q pads.  A pad is
`tmp = tmp + 0` on `UISA_CRACK_TMP`.  The flow is pushed one uop a cycle, the
instruction is acked with its last push, and the xflush replacement is held
off between pushes.  New tests (`uisa_tests/tests`, all pinned to crack 0):

| Test | What it covers |
|---|---|
| `long_flow5` / `6` / `7` / `8` | Flows of 5-8 uops under data-dependent branches (about 30% mispredict, so restarts land while a long flow is partly allocated); long flows back to back (two 8-uop flows fill the ROB); one-uop stores between long flows (the second retire slot's whole-next-flow rule at window bit 8); long guest loads of every size |
| `long_flow8_xflush` | The same with `--xflush-every 13`: 6618 flushes, never between a long flow's pushes |
| `long_flow_fault1` / `4` / `8` | A misaligned load as uop 1, 4 or 8 of an 8-uop flow: nothing of it commits, and the run stops at its pc |
| `long_flow_len9` | 4 + 1 + 4 = 9 uops: the FLOW LENGTH checker stops the run.  `run_tests.py` gained `; expect: assert <text>` for tests of a checker |

### Index expansion (`fe68k_scope.hh` `lower_idx`)

The decoder reads the index word, and a full-format word's bd / od words,
from the fetched bytes (`read_idx`, the same `Machine` that resolves the
immediates).  A full-format word lengthens the instruction:
`Machine::scan_full` is the length decoder.  `idx rd, rs1` is rd = rs1 +
index.  Xn is d0-d7 / a0-a7 and s the scale shift.

| Form | Core uops |
|---|---|
| (d8,An,Xn.L) | `add` / `shSadd rd, An, Xn` (1); d8 stays in the consumer's displacement |
| (d8,An,Xn.W) | `sext16 rd, Xn` ; `add` / `shSadd rd, An, rd` (2) |
| (d8,PC,Xn.L) | `[slli rd, Xn, s ;] addi rd, rd\|Xn, C` (1-2) |
| (d8,PC,Xn.W) | `sext16 rd, Xn ; [slli rd, rd, s ;] addi rd, rd, C` (2-3) |
| full, no indirection | as brief, plus bd (folded into C, or `addi rd, rd, bd` after a register base); IS: one `addi` |
| full, pre-indexed `([bd,base,Xn],od)` | base + index as above, then `ld.32.gd rd, bd(rd)`, then `addi rd, rd, od` if od is nonzero; IS: `ld.32.gd rd, bd(An)` or `C+bd(x0)` |
| full, post-indexed `([bd,base],Xn,od)` | `ld.32.gd rd, bd(An)` (or `C+bd(x0)`), `add` / `shSadd rd, rd, Xn` (a .W index goes through `sext16` into a free temp), the od `addi` |

For a PC base, C = pc + b is the flow's `gpcaddi` constant: the extension
word's address, plus d8 for brief.  The idx folds C in, and the `gpcaddi`
goes when nothing else reads its temp (the S2 `gjr` fold, extended).  A
suppressed base (BS) is C = 0.

**Temps.**  The expansion writes only the idx's own rd.  That register
belongs to the flow, and nothing reads it before the idx.  The register-base
forms need rd != rs1, and every flow has that (rd is x30 / x31, rs1 an An).
A post-indexed .W index needs a second register: the lowest of x27-x30 that
the flow does not name.  x31 is never used, because it is the front end's
temp in a pushing flow.  `scope()` rejects an idx with rd == rs1 on a
register base, an idx whose rd a later idx uses as its index, and a
post-indexed .W index with no free temp.  No flow hits any of these.
`lower()` also rejects a load after a store in one flow (core.sv FLOW
ORDER): a memory-indirect load is a new load in the middle of a flow.  No
in-scope flow hits that either.

**Coverage.**  Brief format: every form, An and PC base, in every flow.
Full format: every form is implemented.  Whether an instruction fits in 8
core uops depends on its words, and `scope()` checks each instance.
Opwords in slice with every index word set to one form:

| Index word | In slice | Over FLOW_MAX |
|---|---|---|
| brief, Xn.W*4 (the longest brief) | 46829 | 0 |
| full, (bd.L,An,Xn.W*4), no indirection | 46597 | 232 |
| full, pre-indexed, od.W | 46532 | 297 |
| full, post-indexed .W, od.W | 46581 | 248 |

The ones over are mostly MOVE with an indexed operand on both sides, and
memory-to-memory read-modify-writes.

### In-slice counts (S3, brief Xn.W*4 for indexed opwords)

47100 opwords have a PLA flow.  46829 are in the slice, 6893 of them
indexed (S2: 38336).

| Core uops | Opwords | Indexed |
|---|---|---|
| 1 | 15212 | 0 |
| 2 | 6235 | 0 |
| 3 | 10840 | 144 |
| 4 | 8626 | 2433 |
| 5 | 4201 | 3141 |
| 6 | 1418 | 878 |
| 7 | 257 | 257 |
| 8 | 40 | 40 |

The 1600 non-indexed opwords that are new have 5 or 6 core uops:

- MOVE (An)+ / -(An) to (An)+ / -(An)
- CMPM
- ADDX / SUBX -(Ay),-(Ax)
- DBcc with cc other than F
- bitfield memory forms (in scope for the field widths that fit)

With Xn.L*1 words, the indexed opwords top out at 7 core uops.

Still out:

| Reason | Opwords |
|---|---|
| millicode (S4) | 13742 |
| illegal | 3913 |
| unmapped (EXG among them) | 540 |
| MOVEM (sequencer, S5) | 240 |
| SR-dependent selection | 145 |
| cas (serialized; cas.8 / cas.16 not in the core) | 126 |

Some flows depend on their extension word.  Bitfield memory read-modify-writes are out when the field
ends in its third byte (16 < offset + width <= 24) or goes past the
longword: those are byte-wise flows of 9-12 uops.  BFFFO on memory is
millicode.

### Generator (`m68k_gen`) and directed tests

- **Index words are synthesized, not drawn** (`idx_maker`).  For each idx
  uop of a random instruction, with its base (An, or for PC the extension
  word's address):
  - brief: an index register, size and scale whose value lands within d8 of
    a 4-aligned readable address.  Index registers are as they are: An.W,
    small Dn, negative values.
  - full, one in four: BS / IS, bd null / .W / .L, no indirection or pre- /
    post-indexed with od.  bd and od are solved so the address and the
    pointer land.  The pointer is read from memory as it is.

  The instruction is then checked like any other, against q800sim and the
  flow model.  S1 mode gets An-indexed forms; --cf mode also gets PC forms
  (data regions and constant pools).
- **--cf constructs:**
  - JMP / JSR (d8,An,Xn): the An is set up.
  - JMP / JSR (d8,PC,Xn): a free Dn is set up as the index, as .W with junk
    in its high half or as .L.
  - DBcc with any condition, as well as DBF.
- **Long flows in the random streams:** the newly in-scope flows come from
  the random opwords.
- **Coverage per index form:** `index` lines in the stats files.
- **Program identity:** the S1 programs are no longer identical to S2's.
  The candidate list grew and indexed words are synthesized.
- **New directed tests:**

  | Test | What it covers |
  |---|---|
  | `idx_brief` | Every scale, .W (junk high half, negative) and .L, Dn and An index, d8 -128..124, as source, destination, RMW, LEA, PEA, both MOVE operands, and an a7 base |
  | `idx_pc` | (d8,PC,Xn) loads and LEA from pools, every scale |
  | `idx_full` | bd null / .W / .L, BS, IS, both suppressed; pre / post with od null / .W / .L through a pointer table; LEA / PEA of them; a 7-uop MOVE memory-indirect to memory-indirect; full format on PC |
  | `jtab` | JMP (d8,PC,Dn.W*4) into a BRA.W table; JSR (d8,An,Dn.L*8) and JSR (d8,PC,Dn.W*8) into a routine table; JMP ([bd,PC,Dn.W*4]) through an address table |
  | `long_flows` | MOVE (An)+ / -(An) combinations (same register, a7 bytes), CMPM, two-sided indexed MOVE, full-format MOVE (8 uops) |
  | `dbcc_all` | All 16 conditions under 8 NZVC values |
  | `bitfield_mem` | BFTST / BFEXTU / BFEXTS / BFCHG / BFCLR / BFSET / BFINS on (An), d16(An), (d8,An,Xn) and full format |
  | `xflags` | Now also ADDX / SUBX -(Ay),-(Ax) |

  `m68kasm.py` gained `idx` / `pcidx` / `fidx` / `fpcidx`, label forms and
  `Align`, and `run_m68k.py` takes directed test names.

### Results

- **uisa mode is unchanged.**
  - 157/157 at `--crack 0`, `--crack 15` and `--crack 47`: the 148 old tests plus 9 new `long_flow*`.
  - Every pre-existing test's `total_cycle` is identical to `ooo_core.pre_s3`, three ways (0 of 148 differ in each mode).
- **m68k, existing tests (all clean):**
  - Directed: 27 tests, including `fe68k_unit`.
  - S1 programs: the 64 images of the S1 / S2 generator (seeds 0-63, x 20000).
  - S2 `--cf` programs: 64 saved images at 20000 instructions.
- **m68k, new campaigns (clean):**
  - 256 seeds x 20000 straight-line.
  - 256 seeds x 20000 `--cf`.
  - 10.25M random instructions in all.
  - Indexed operands: 976k (d,An,Xn), 56k (d,PC,Xn) and 216k memory-indirect.
  - 1.49M synthesized index words.
  - 102 distinct index forms (brief and full, An and PC base); `index` lines in the stats.
  - Constructs include 37k JSR (d8,An,Xn), 26k JSR (d8,PC,Xn), 12k / 9k JMP of each, and 31k DBcc loops.
- **`--xflush-every 97`** is clean on:
  - the directed tests plus 32 `--cf` seeds;
  - 16 straight-line seeds, each x 20000.
- **A bug found during the campaign**, by a directed probe (fixed before the final runs).
  - The instruction: LEA ([bd,PC],An.L,od),An.  The post-indexed index register is the destination.
  - The cause: the expansion's load overwrote the index before it was added.
  - The fix: the index is copied to a free temp first.
  - `idx_full` now covers it.
- **Mutants** (in a scratch copy; each rebuild checked by the binary's md5).  The test set was the directed tests, 16 straight-line seeds x 5000, and 16 `--cf` seeds x 5000:

  | Mutant | Caught by |
  |---|---|
  | index scale read as `(w >> 9) & 1` (x4 / x8 became x1 / x2) | `idx_brief`, `idx_pc`, `idx_full`, `jtab`, `long_flows`, `bitfield_mem`; 16/16 + 16/16 seeds |
  | .W index zero-extended (`zext16` for `sext16`) | `idx_brief`, `idx_pc`, `idx_full`, `long_flows`; 16/16 + 16/16 |
  | full format: a register base's bd dropped | `idx_full`, `long_flows`, `bitfield_mem`; 16/16 + 16/16 |
  | length decoder ignores full-format bd / od words | `idx_full`, `jtab`, `long_flows`, `bitfield_mem`; 16/16 + 16/16 |
  | ICQ window still 5 wide (ICQ_W = 5, its checker as it was) | 8 directed (`xflags`, `dbcc_all`, the index and long-flow tests); 16/16 + 16/16 (the ICQ window checker); all 9 uisa `long_flow*` tests |

### Open problems

- A serialized flow is limited to the 4-entry decode queue, not to
  FLOW_MAX.  This doesn't matter until cas flows come into the slice.
- The memory-indirect pointer load is a guest load in the middle of a flow.
  Uncached, it takes the uncached-in-flow trap (millicode's job, S4).
- Full-format forms over 8 core uops are out of slice, decided per instance
  from the words.
- Bitfield memory read-modify-writes with a field ending in its third byte
  are out (9-12 uop byte-wise flows).
- Design decisions: 1-6 held.  The FLOW_MAX comment's "decode rule, not a
  sizing knob" is true for the ICQ.  It was not true for the decode queue's
  head-whole test, which silently assumed flows of at most 3 uops, and a
  serialized flow is bounded by the decode queue.

**Found in independent verification of S3:**
- **Generator:** the "pc outside the code" check wrapped near 0xffffffff (seed `--cf 11176` crashed `m68k_gen`). It is now overflow-safe.
- **Front end:** a wrong-path fetch can reach the top 16-byte line, because decode redirects on direct targets decoded from junk bytes. That line's block end wraps to 0 and broke `fe68k`'s 32-bit block compares (seed `--cf 11028` aborted). Fetch now never requests line 0xfffffff0, and stalls there until the restart. A correct-path pc there would hang the run.


## Status: S4 (2026-11-17)

Millicode runs on the core: the front end owns the millicode ROM, enters a
routine with an entry sequence, fetches and decodes its words to fields, and
leaves at `gexit`.  The core gained a per-uop mode bit and an
instruction-end bit; the front end gained the decode-side return-stack depth
and the rdg/wrg replay index (both RTL, in `fe.sv`, as in `fe_uisa.sv`).

### Entry and exit (`fe68k.cc` `enter_mc` / `decode_mc`, `fe68k_mc.hh`)

- **The flow choice.**  A K_MILLICODE flow (`select_flow`) whose routine is
  in the slice (below) enters millicode.  The front end has no SR, so an
  SR-dependent selection (MOVE to / from SR, MOVEC, MOVES: a PLA flow in
  supervisor state, the privilege-checking routine in user state) now runs
  the user-state flow, the routine, which reads `gsr` and is right in both
  states (`fe68k_scope.hh` `eff_flow`).  "SR-dependent flow selection" is
  gone from the out-of-slice list.
- **Entry sequence**: one ICQ flow of 5 `addi rd, x0, k` at the 68k
  instruction's pc (npc = pc + ilen, eoi on the last, no `insn_end`), as
  `Machine::run_millicode`:
  `x1` = opword, `x2` / `x3` = the 8 bytes after the opword (whatever the
  instruction's length), `x4` = pc + ilen (FLOW_ILEN: brief-format length;
  the routine corrects it for full-format words), `gpc` (x48) = pc.  `setup()`
  zeroes every other register and clears `u`; the core does not, so the
  routine scope check proves that no in-slice routine reads a register (or
  `u`) it has not written on that path (below).  The 8 bytes after the
  opword may run past a predicted-taken branch end; then that prediction is
  dropped (a "bogus" resteer) rather than delivering zeros: a correct-path
  result must not depend on a prediction.
- **Routine words**: one word a decode slot from the ROM (`MC_IMAGE`; the ROM
  is in the front end, two words a cycle, no fetch latency), decoded with
  `uisa.h decode` to op / rd / rs1 / rs2 / imm and delivered as-is: pc = the
  word's address, npc = pc + 4, eoi = 1 (each word its own ICQ instruction,
  restartable under the point-of-no-return rule, not atomic), `mc` = 1.
- **Exit**: `gexit` is delivered as `gjr x48, 0` (decision 4: the indirect
  jump to `gpc`; `uisa_uop` GUEST_JR), with `insn_end`, predicted taken to
  the instruction's fall-through.  The routines write `gpc` = x4 (or another
  target) before it; a different target is an ordinary mispredict that
  restarts in the 68k stream.  Decode goes back to the 68k stream at the
  predicted target; fetch kept going there while the routine was decoded.
- **Dynamic stops**: `gfault` / `gfaultr` (an exception, S6), `brk` (a form
  the routine does not handle) and anything `rtl_accepts` rejects are
  delivered as an illegal uop at the millicode pc.  On the correct path the
  core stops there: "M68K NOT IN SLICE ... in its millicode routine".  The
  stop report names the 68k instruction; registers and CCR are not compared
  at such a stop (the routine's writes ahead of an exception, e.g. DIVx.L's
  (An)+ and C cleared, are the 68040's too, but the reference has not run the
  instruction); memory is.

### The instruction end (`uop.vh` `insn_end`) and the checker

`eoi` stays the ICQ's instruction boundary; `insn_end` is the 68k
instruction's: a PLA flow's last uop, or a routine's `gexit`.  It rides in the
ROB (`rob.vh`, mrob) to new retire outputs (`retire_insn_end`,
`retire_two_insn_end`, `retire_mc`, `retire_two_mc`).  `top.cc`:

- a retired uop that is not millicode (a PLA flow's, an entry sequence's, the
  reset sequence) must have the reference's pc;
- a millicode uop may only retire inside an instruction (after its entry
  sequence);
- the reference steps when an `insn_end` uop retires, and d0-d7 / a0-a7, the
  CCR and now the SR system byte (`gsr`, r49, against SR & 0xff00) are
  compared after a cycle in which one did.  A cycle that ends an instruction
  never retires a guest write of the next: an entry sequence writes none, and
  a PLA flow's uops retire only with its last.
- the uisa ISS compare is now skipped in m68k mode (it never applied).
- per routine (keyed by its first retired millicode pc, its entry) the
  retired millicode instructions and uops: `M68K MC:` lines.

### Restart mode (decision 5)

- `uop_t.mc`: pc / npc are millicode addresses.  `core.sv` `restart_mc` =
  the restarting uop's `mc & !insn_end`, for every restart from a uop
  (mispredict: target; serializing: npc / target; cache op and xflush: pc /
  target).  `gexit` is the only millicode uop whose target is 68k, and it is
  the only millicode uop with `insn_end`, so one bit more is not needed.  An
  xflush uop keeps its lane's `mc` and never has `insn_end`.  HALT resume and
  trap entry restart with 0.  `core_l1d_l1i.sv` routes it to `fe`, which
  passes it to the model.
- The four null-page debug triggers in `core.sv` (WILD-RESTART, NULL-PC and
  the null indirect targets) ignore millicode (the ROM is at 0).
- **What the front end recovers.**  It keeps a record per millicode
  instruction it entered whose `gexit` has not retired (`mc_rec`: the 68k pc,
  the fall-through, the routine, x1-x4), popped by the `gexit`'s retire
  report (its bpu entry is class `exit`).  A restart into millicode belongs
  to the oldest record (every older instruction retired, every younger one
  is flushed): the younger records go, decode resumes in the routine at the
  restart pc, and 68k fetch restarts at that record's fall-through (where
  `gexit` will be predicted).  A restart to a 68k pc drops every record.
- **The restart handshake.**  `restart_valid` is a level the core holds
  until it sees the (registered) ack and for a cycle after.  Until S4 the
  model redirected on every such cycle, harmlessly: 68k fetch takes
  FETCH_LAT cycles, so nothing was delivered in between.  The ROM has no
  latency, so the queue took uops in the last held cycle and the repeated
  redirect delivered them twice (a duplicated `ret` underflowed the return
  stack).  The model now takes a held restart once.

### Return stack and rdg/wrg (`fe.sv`)

- `r_dec_csp`, exactly `fe_uisa`'s: the depth after every core uop the
  decode queue takes (call +1, ret -1 on the core uop's `br_type`), reloaded
  from `be_arch_csp` on every `be_dq_clear`; core lane 1 decodes with lane
  0's depth after it (`w_dec_csp1`).  Both `uisa_uop` instances take it.
- `r_gidx` / `r_gidx_pc` / `r_gidx_valid`, `fe_uisa`'s protocol: latched from
  `be_gidx_valid`; the replay is the first lane offered at that pc *with
  `mc`* (the spaces overlap; only millicode has rdg/wrg); the lane's ack
  clears it.  `be_dec_hold` holds decode while the U_GIDX is at the head.
- Overflow / underflow: the static check bounds every in-slice routine's
  depth (max 3) and requires depth 0 at every `gexit`, so neither is
  reachable on a correct path; a wrong-path one is a decode stop that is
  flushed.  A duplicated `ret` (the handshake bug above) did reach it.

### Millicode branch prediction

Same structures, mode-separated: conditional branches (`b.<cond>`, `b.u`,
`bcc.<c>`) on the PHT with the mode bit in the index (`mc_pht_idx`), with
their own history; `jal` / `call` direct (decode knows the target); `ret`
from a millicode RAS (`mspec`, repaired from the retired copy `mret` at
every restart, as the 68k RAS); `bx` through x1-x4 that the routine has not
written is resolved at decode (the dispatch tables on the opword: without
this every `move_sr` dispatch mispredicted in a mixed loop), other `bx` from
the BTB with mc-tagged entries (only millicode indirects allocate); `gexit`
to the fall-through.  Trained from the same retire report via the bpu index.
Counts go to the `M68K BP` line's `millicode:` part (the 68k counts before it
are unchanged).

### Reset state

The reference resets to SR 0x2700.  The front end's **reset sequence**: at
the first restart after reset it delivers `addi gsr, x0, 0x2700` at the entry
pc (npc = the entry; not an instruction end).  A `gsr` write serializes, so it
restarts at the entry and `core.sv`'s committed S bit (`r_gsr_s`) follows.
(`gsr` is an arch register, not a CSR, so the CSR preload does not reach it.)
The reference's CACR is now set to the core's (`--cacr`, 0x80008000):
`m68k_ref::set_cacr`, from `top.cc` and the generator.

### The L1I in m68k mode

The l1i stays IDLE in m68k mode, where it takes no flush, so a millicode
`cpush` / `cinv` of the I-cache waited forever (CACHE_FLUSH).  In m68k mode a
whole-L1I or per-line L1I flush now completes a cycle after its request
(`core_l1d_l1i.sv` `r_m68k_l1i_fl` / `_fline`, 0 in uisa mode): fe's
fetch port holds no lines (it is still not coherent: S6).

### Scope (`fe68k_mc.hh`)

A routine is in the slice when every word reachable from its entry (both
ways at branches, `bx` tables, `call` and its return, stopping at `ret`,
`gexit`, `gfault`, `brk`) is one `uisa_uop` takes (`rtl_accepts`, a C++
mirror of `uisa_uop.sv`'s cases), with no hidden-space access, no `jalr`
other than `ret`, bounded `bx` tables, a return stack within 4 and empty at
every `gexit`, a reachable `gexit`, and no read of a register outside the
entry convention (or of `u`) before a write on that path (paths split by
constants put in registers: `commit_an`'s `x26` guard).

| Routine (entry) | Opwords | Words | Scope | Notes / dynamic stops |
|---|---|---|---|---|
| move_sr (0) | 272 | 274 | in | MOVE to/from SR / CCR, MOVE USP; brk (M change, unhandled EA), gfault 8 (user state) |
| logic_sr (168) | 6 | 53 | in | ORI/ANDI/EORI to CCR / SR; brk 10 (M change) |
| movec (1dc) | 2 | 135 | in | gfault 4 (bad control register), 8 |
| mull (880) | 11 | 242 | in | only the forms the PLA XSEL does not take (An / invalid EAs): never generated |
| moves (96c) | 192 | 231 | in | gfault 8 |
| trap (b60), illegal (b9c), line_a (ba0) | 6807 | | out | always an exception (S6) |
| trapv (b70), trapcc (b84) | 49 | | in | not taken only (gfault 7) |
| rte (ba4) | 1 | 55 | in (static) | control flow: never generated |
| bfwrite (c28) | 120 | 307 | in | register offset / width, long fields |
| divl (e80) | 11 (+ DIVx.L 64-bit forms) | 300 | in | gfault 5 on a zero divisor |
| tas (fcc), cas (1018), cas2 (1110) | 129 | | out | locked sequence (ldl / stu) |
| cache (1208) | 256 | 78 | in | CPUSH / CINV; generator: no CINV of the data cache (the reference has no caches) |
| pflush (1334) | 32 | | out | `tlbflush` not in the core |
| ptest_insn (1384) | 16 | 15 | in | |
| bitfield (13b4) | 140 | 279 | in | BFTST/EXTU/EXTS/FFO forms not in the PLA XSEL |
| (none: native in the model, e.g. the FPU) | 5844 | | out | |

DIVU.W / DIVS.W are PLA flows (their zero-divide trap is the PLA's), and
DBcc / CMPM are PLA flows since S3.  The `mc_scope` report is built into the
front end (cached per routine).

### Generator (`m68k_gen`) and tests

- Millicode instructions in both modes: candidates by routine (a draw picks a
  routine, then an opword), one draw in 8; plus the DIVx.L forms that are
  millicode only with extension bit 10 (a 64-bit dividend).  CPUSH / CINV at
  most one per 100 kept instructions (`CACHE_GAP`): a page or whole-cache
  push walks the L1D and the L2, and drawn freely they were ~80% of a
  program's cycles.
- The model now runs `eff_flow` (the flow the front end runs), so every kept
  millicode instruction is checked against the 68040 through the routine.
- `machine_gate`: the SR after an instruction keeps S = 1, T = 0, M = 0 (the
  interrupt mask may change: nothing interrupts); no MOVEC to CACR, TC, the
  TTRs, URP or SRP; no CINV of the data cache.  Traps are rejected as before
  (the reference takes the exception).
- A millicode instruction may be longer than its brief-format length
  (full-format EA words) when the model's routine reaches the same next pc;
  its reads of its own extension words from program space are allowed, but
  no read (the reference's or the model's) past its final length: those
  bytes are the next instructions', not yet written.  (A first version
  allowed them: a (d16,PC) operand landing just past the instruction read
  generation-time filler, so the program ran differently when replayed.  The
  core was right; five seeds of the first campaign failed on it.)
- `--no-mc`: no millicode at all, no extra draws: the S3 programs.
- `run_m68k.py`: `--no-mc`; a summary of millicode generated / retired per
  routine (names from `$UISA_DIR/build/uisa_millicode.map`); predictor
  expectations may be `(">=", k)` and carry `_args`; the millicode counts of
  the `M68K BP` line are parsed; a seed whose generation failed is reported
  as a FAIL and no longer crashes the summary.
- **Directed** (new):

  | Test | What it covers |
  |---|---|
  | `mc_ccr_sr` | MOVE to/from CCR/SR (every source form, the EA helper), ORI/ANDI/EORI to CCR/SR, the reset SR |
  | `mc_movec` | MOVEC to/from SFC, DFC, USP, VBR, MSP, MMUSR, ISP (a7); reads of all; MOVE USP; rdg/wrg on every register |
  | `mc_divl` | DIVU.L / DIVS.L 64/32 (udiv64), signs, overflow, Dr = Dq, source forms |
  | `mc_bitfield` | bitfield ops with Do / Dw (bitfield, bfwrite), BFFFO on memory |
  | `mc_misc` | TRAPV / TRAPcc not taken (all forms), MOVES via SFC/DFC 5 and 1, CPUSH / CINV IC, PTEST |
  | `mc_full_ea` | full-format EAs (ea_full, `get_ext` from program space, x4 corrected): each `gexit` mispredicts (expects >= 8) |
  | `mc_mispredict` | data-dependent millicode branches in a loop (expects >= 20 millicode mispredicts and restarts into a routine); nested calls (MOVE to SR from memory: `call src_word` -> `ea_addr` -> `get_ext`) |
  | `mc_xflush` | the same with `--xflush-every 7` (flushes land inside routines: >= 20 restarts into a routine) |
  | `mc_div_zero` | DIVU.L by zero: the core stops at the routine's `gfault 5` ("not in slice") |
  | `not_in_slice` | now MOVEM (S5); MOVE #imm,CCR is in |

  `fe68k_unit` gained: the entry sequence's fields, the routine's first word
  with `mc`, a millicode restart held three cycles (taken once), `gexit`'s
  fields and prediction, the return to the 68k stream.

### Results

- **uisa mode is unchanged.**
  - 157/157 pass at `--crack 0`, `--crack 15` and `--crack 47`.
  - In each mode, every test's `total_cycle` matches `ooo_core.pre_s4` (156 of 156; `long_flow_len9` ends at its checker and has no cycle count in either).
- **m68k, existing tests (clean):**
  - The 27 earlier directed tests plus `fe68k_unit`.
  - The S1/S2/S3 programs, `--no-mc`: 64 straight-line seeds and 64 `--cf` seeds, each x 20000. That is 2.63M instructions.
- **m68k, S4 (clean):**
  - All 9 new directed tests.
  - 28 straight-line seeds x 20000: 588k instructions checked, 55,037 millicode instructions and 1.41M millicode uops retired.
  - 24 `--cf` seeds x 20000: 481k instructions, 15,153 millicode instructions, 396k millicode uops.
  - Retired per routine, straight-line campaign (instructions / uops):

    | Routine | Instructions | Uops |
    |---|---|---|
    | move_sr | 7339 | 204k |
    | logic_sr | 6778 | 158k |
    | movec | 648 | 14k |
    | moves | 5811 | 280k |
    | trapv | 9025 | 45k |
    | trapcc | 4879 | 49k |
    | bfwrite | 560 | 63k |
    | divl | 1288 | 315k |
    | cache | 4961 | 51k |
    | ptest_insn | 12549 | 157k |
    | bitfield | 1199 | 74k |

    In `--cf` mode, "generated" is larger than "retired" because rolled-back attempts are counted too.
- **The 256 x 20000 campaigns were not completed.** The machine sat at a load average of 100-130 from other processes (Mail, Spotlight, contacts indexing), and the simulations ran about 25 times slower than standalone: about 14 seeds an hour. 256 seeds in each mode would have taken about 37 hours. The campaign script runs the full set: `camp.sh`, in the S4 work area.
- **`--xflush-every 97`** is clean on:
  - the directed tests plus 8 `--cf` seeds x 20000;
  - 8 straight-line seeds x 20000 (15,788 millicode instructions).

  A test's own options now override `--args` (the `mc_xflush` test sets `--xflush-every` itself).
- **Mutants** (in a scratch copy, each rebuild checked by a changed `ooo_core` md5). The test set was the directed tests, 16 straight-line seeds x 3000 and 16 `--cf` seeds x 3000:

  | Mutant | Caught by |
  |---|---|
  | entry register x4 = pc + ilen + 2 | every millicode directed test, `fe68k_unit`; 16/16 + 16/16 seeds (DESYNC) |
  | the restart's mode ignored (model) | every millicode directed test, `fe68k_unit`; 16/16 + 16/16 |
  | `r_dec_csp` not reloaded at a queue clear (RTL) | 8 directed tests; 16/16 + 16/16 |
  | `restart_mc` = mc (gexit mispredicts restart in millicode) (RTL) | `mc_full_ea`; 14/16 + 7/16 seeds |
- **Millicode vs the 68040:** no disagreement in any campaign.  The only
  flow-versus-68040 disagreement the generator reports is UNLK A7 (PLA,
  known since S1).  No millicode change was needed; the uisa tree is
  untouched.

### Open problems

- The 256-seed campaigns in each mode (above).
- Millicode memory accesses need natural alignment on the core, where a
  68040 does not (as PLA flows: S1's open problem).  A bitfield memory
  operation whose field's longword is unaligned stops the core.
- `gexit` is predicted to the brief-format fall-through.  A full-format
  millicode instruction and any routine that branches (TRAPcc taken: S6)
  mispredict once.
- `bx` tables on a computed register (`cond_eval`, `ctl_read`) are predicted
  from the BTB's last target only.
- MULx.L's routine is reachable only from forms the 68040 does not accept,
  so it is never generated.
- The exception routines and RTE are left to S6.  TAS, CAS and CAS2 need the
  locked sequences, and PFLUSH needs `tlbflush`.
- Design decisions:
  - **Decision 6 (the checker steps at `eoi`) was wrong once millicode
    exists.** An ICQ instruction is not a 68k instruction, so `insn_end` was
    added.
  - **Decision 5 held,** but a held `restart_valid` must be taken once.
    Without the millicode ROM's zero latency that bug was invisible.
  - Decisions 1-4 held.

## Status: S5 (2026-11-18)

MOVEM runs on the core, and so does every other flow longer than FLOW_MAX
that can keep the point-of-no-return rule: full-format index forms over 8
core uops, byte-wise bitfield read-modify-writes, DIVU.L with a 32-bit
dividend through -(An).  The mechanism is entirely the front end's; the
core gained one simulation checker (FLOW STORES) and no logic.

### Long flows (`fe68k_scope.hh` `chunk_flow`, `fe68k.cc` `seqq`)

- **Chunks.**  A flow of more than FLOW_MAX core uops goes out as several
  ICQ instructions ("chunks"): each at most FLOW_MAX core uops and at most
  `FE68K_FLOW_STORES` (6) stores, all at the 68k instruction's pc and npc,
  `eoi` on each chunk's last uop, `insn_end` (and any prediction) on the
  last chunk's last uop.  This is the millicode precedent of S4: an ICQ
  instruction is not a 68k instruction.  Every chunk is an ordinary S3
  flow, so FLOW_MAX, the 9-entry ICQ window, `w_dq_head_whole`, the second
  retire slot and the serialized-flow limit all hold unchanged (no long flow
  serializes).
- **Rejected alternative: one ICQ instruction with `eoi` only at the end.**
  It would need an ICQ window and a ROB bigger than the longest MOVEM (17-36
  core uops), and the core could not retire it at all once it outgrew the
  ROB.  A sequencer state carried through the back end (resume a restart at
  chunk k) was rejected too: it would need a new back-end-to-front-end
  signal and state the S6 fault frame would have to save.  Instead every
  restart re-runs the instruction from its first uop, which is correct
  under the rule below.
- **The sequencer** is the model's `seqq`: the uops of a long flow not yet
  in the uop queue.  It refills the queue as the lanes drain it, and decode
  waits behind it.  A restart (redirect) drops it.  A queue clear with no
  restart re-offers the current chunk from its first uop (the S1 rewind
  path, now per chunk; `fe68k_unit` covers it).  Nothing new crosses the DPI
  boundary.
- **Restarts.**  Every restart that can land between two chunks is at the
  68k instruction's pc with `mc` = 0: an xflush replaces the next ICQ
  instruction (`fe.sv` `r_sof`) and restarts at its pc; a fault (S6, the
  table walker later) is taken by the ICQ at the macro pc.  A mispredict on
  an older branch flushes the whole long flow, retired or not, because a
  mispredict restarts at retirement.  So the front end always decodes the
  instruction again from its first uop.

### The point-of-no-return rule (`pnr_check`)

Checked statically for every chunked flow (an instance that breaks it is out
of the slice), and dynamically by `top.cc` (below):

| Rule | Statement | Why |
|---|---|---|
| P1 | No memory access in a chunk after the first chunk that writes guest state (d0-a7, gpc, gsr, the flags, a writeback store's base). | Every access that can fault is before the first guest write retires: uisa `doc/uisa.md` millicode rule 2, "faults before commits".  A chunk is atomic, so loads in the chunk that first writes guest state may write registers directly. |
| P2 | Guest state written in a chunk other than the last is state the flow does not read before writing (registers and flags alike). | A restart from the first uop then reads every register and flag it reads unchanged, and rewrites the rest. |
| P3 | A store in a chunk other than the last only in a flow with no load at all. | Such a store (MOVEM registers to memory) is a function of registers P2 keeps unchanged, so a restart rewrites the same bytes; and no load re-reads memory an earlier chunk changed (a memory-indirect pointer under the stored bytes). |
| P4 | The first chunk writes no guest state. | Written for S5, when the second retire slot could begin a new instruction only if it wrote nothing `top.cc` compares. Since the retire-width change ("Retirement width", at the end) `top.cc` compares after each slot that ends an instruction, before the other slot's writes land, so the compare no longer needs P4; it is kept, and P1–P3's restart argument is unchanged. |

The cut: the last chunk is the longest suffix that satisfies the rule, the
first ends before the first guest write, the rest are cut greedily.  One
repair: a guest register that a non-last chunk would read and then write
(an An update ahead of more work: DIVU.L -(An)) is renamed to a free x
register from its write on and copied back in the last chunk
(`rename_from`).

Why stores may precede the last chunk but register writes mostly may not:
a MOVEM of 16 registers to memory cannot keep 16 stores in one atomic chunk,
and a store cannot be renamed.  The 68040 has the same behaviour: q800sim's
MOVEM writes memory as it goes (a fault leaves the earlier stores done), but
buffers the loaded registers (`vals[]`) and writes them only after the last
read.  The front end matches both.

**`top.cc`'s PNR probe.**  After a cycle in which an ICQ instruction of a
long flow retires that is not its last (`fe68k::icq_count`), `top.cc`
copies the reference (still at the instruction: it steps at the end), gives
the copy the RTL's committed d0-d7 / a0-a7 and CCR, and steps both the copy
and an unmodified copy, each on a bus that keeps its writes apart.
Registers, CCR, pc and stores must agree: "M68K PNR FAIL" otherwise.  That
is the property itself (a restart from here gives the instruction's
result), checked at every chunk boundary, whether or not a restart comes.
`M68K LONG:` counts long instructions retired, those a restart landed in
(more ICQ instructions retired than the front end delivers the instruction
as), and probes.

**The LSU limit (FLOW STORES).**  A plain store holds an LSU slot
(`MEM_SCHED_ENTRIES`, 6) from issue until it retires and is written, and an
ICQ instruction retires whole.  A flow with 7 or more stores can never
retire: the core hung on the first 11-register MOVEM to memory (no PLA flow
has more than 3 stores, so S3 could not see it).  The cut keeps each chunk
to `FE68K_FLOW_STORES` = 6 stores, and a new `core.sv` checker (simulation
only, beside FLOW LENGTH) stops on a flow with more stores than LSU slots.

**Forward progress.**  A restart that comes more often than a long flow
takes to retire starves it: the `_movem_loop` program makes no progress at
`--xflush-every 17` and runs at 23.  Real restart sources do not recur like
that (a fault is fixed by its handler; interrupts are taken only at
instruction ends, uisa millicode rule 4).  The core's interrupt path is S6's
and must keep that rule for long flows as it must for millicode.

### MOVEM (`lower_movem`)

Semantics (M68000 PRM section 4, MOVEM, p. 4-128, and q800sim `ops.cc`
`movem()`, which agree; so does the uisa model's `run_movem`):

| Case | 68040 |
|---|---|
| order | mask bit i = D0..D7, A0..A7 at ascending addresses; for -(An) bit i = A7..A0, D7..D0, stored at An - size, An - 2 size, ... in that order, An left at the last |
| .W to registers | each word sign-extended into all 32 bits, data and address registers |
| -(An), An in the list | stores An's initial value minus the size (68020 and later; the 68000 / 010 store the initial value) |
| (An)+, An in the list | the memory value is read and ignored; An gets the incremented address |
| control mode, base (or index) in the list | loaded with the memory value; every address from the initial value |
| empty mask | nothing transferred, An unchanged; the EA (and a memory-indirect pointer) still evaluated |
| other modes | illegal (an exception: S6); 100 of the 240 sequencer opwords |

Lowering: an address setup (an indexed mode through `lower_idx` into x30; a
d16 / abs / d16(PC) EA as a constant displacement), one `ld.32.gd` /
`ld.16s.gd` / `st.32.gd` / `st.16.gd` per register (one core uop each, at a
constant displacement from the base), and the An update.

- **Registers to memory:** the stores in order, then -(An)'s update
  (`addi An, An, -n size`).  -(An) with An in the list stores x29 = An -
  size.  Chunks before the last store (P3).
- **Memory to registers**, n registers, R "readers" (the base An of (An),
  d16(An), (d8,An,Xn), and an indexed mode's index Xn), u = 1 for (An)+'s
  update:
  - n + R + u <= FLOW_MAX: the loads straight to their registers, a
    reader's through a temp moved after the last load, all in the last
    chunk (the setup may be a chunk of its own).
  - otherwise: every load to a temp (x1-x16: x registers are dead outside a
    routine, uisa millicode rule 3), then the moves, the readers' last, then
    the update.  No load follows the first chunk with a move (P1); the
    readers and An are written in the last chunk (P2).
  - (An)+ with An in the list: the load goes to a temp and is dropped.
- **Cost:** movem.l d2-d7/a2-a6,-(sp) is 12 core uops in 2 ICQ
  instructions; movem.l (sp)+,d2-d7/a2-a6 is 23 in 3 (11 loads, 11 moves,
  the update); 16 registers to registers is up to 36 in 5.  The moves are
  the price of P1: loading straight into the registers (the 68040's own
  order) would leave registers changed at a fault on a later load, where
  q800sim leaves none.

### Scope

Opwords in the slice (MOVEM with its mask 0xffff; every index word of an
indexed opword set to the form given, bd 0x100, od 0x10):

| Index / extension word | S4 | S5 | Long (several ICQ instructions) | Out for the rule |
|---|---|---|---|---|
| brief Xn.W*4 | 47879 | 48045 | 166 | 0 |
| full (bd.L,An,Xn.W*4), no indirection | 47663 | 48045 | 382 | 0 |
| full, pre-indexed, od.W | 47614 | 48029 | 415 | 16 (MOVEM to memory through a pointer: P3) |
| full, post-indexed .W, od.W | 47663 | 48020 | 357 | 16 (P3) + 9 (no free temp, as S3) |
| bitfield extension: offset 0, width 20 (byte-wise) | 47766 | 48045 | 279 | 0 |
| DIVx.L extension: signed, 32-bit (0x0814) | 47852 | 47992 | 140 | 53 (DIVS.L: below) |

- **MOVEM:** 140 legal opwords in; 100 illegal-mode opwords stay out (an
  exception, S6).
- **Still out:** DIVS.L with a 32-bit dividend (53 opwords).  `divs.32`
  reads the flags it writes (N and Z kept on overflow), so P2 wants it in
  the last chunk, and the signed flow puts it 9-12 uops from the end.
  MOVEM to memory through a memory-indirect EA when it needs more than one
  chunk (P3, decided per instance).  cas (serialized, locked) as before.

### Generator (`m68k_gen`)

- **`--s4`**: the S4 scope (`scope(..., s5 = false)`: no MOVEM, no long
  flow), no S5 draws, the S4 stack window: the S4 programs byte for byte.
  The regression baseline, as `--no-mc` was S3's.
- **MOVEM, made** (`movem_maker`), one random instruction in 12, both modes:
  direction, .W (1/4) / .L, a legal mode, a mask class (prologue-like lists
  and subsets of d2-d7/a2-a6, random 16-bit, all 16, a few, one, empty),
  the base An (and an indexed mode's index register) added to the list one
  time in three; the EA solved so the whole transfer lands aligned in the
  data (idx_maker for (d8,An,Xn), (d8,PC,Xn) and the full formats; a pool
  for d16(PC) in `--cf` mode).  Checked against q800sim and `run_movem` like
  any other instruction.
- **Prologue / epilogue** (`--cf`): one new subroutine in 3 opens with
  `movem.l <list>,-(sp)` and closes with `movem.l (sp)+,<list>` before its
  RTS (lists d2-d7/a2-a6, d2-d7/a2-a5, d3-d7/a2-a4, d2/a2, ...).  The
  protected stack window grows by 64 bytes a frame.
- **Long PLA flows** come from the random opwords (full-format words from
  idx_maker, bitfield extension words, DIVU.L).
- **Stats:** `movem <direction.size> <mode> <mask class> [base-in-list]` and
  `longflow <class> in <k> ICQ instructions` lines; `run_m68k.py` sums them
  and the logs' `M68K LONG` lines.

### Directed tests (new)

| Test | What it covers |
|---|---|
| `movem_forms` | Every form: to memory through (An), -(An), d16(An), (d8,An,Xn), full format, abs.W, abs.L; to registers through (An), (An)+, d16(An), (d8,An,Xn), full (pre-indexed, index-suppressed memory indirect), abs.W, abs.L, d16(PC), (d8,PC,Xn), full PC; .W and .L; masks all 16, prologue, one, empty, scattered |
| `movem_base` | The base in the list: -(An) .W / .L stores An - size, (An)+ ignores the load, (An) / d16(An) / (d8,An,Xn) / full load the base and the index; a0, a3, a7; one-chunk and several-chunk lists |
| `movem_wsext` | .W loads sign-extended into data and address registers; .W stores of address registers |
| `movem_rob` | 16-register MOVEMs back to back (several long flows in the ROB) |
| `movem_mispredict` | A loop whose xorshift branches mispredict around MOVEMs (both ways, base in the list), byte-wise bitfield RMWs and an indexed MOVEM: restarts land on partly allocated long flows (expects >= 60 mispredicts, >= 600 long flows) |
| `movem_xflush` | The same at `--xflush-every 23` (expects >= 100 restarts inside a long flow) |
| `movem_pnr` | The point-of-no-return cases in a loop at `--xflush-every 29`: long loads whose base / index is in the list, (An)+ with An in the list, a -(An) store of the base (expects >= 50 restarts inside, >= 1000 probes) |
| `movem_pnr_noflush` | The same without flushes: the probe alone (>= 400 probes; 0 restarts inside a long flow without `--args`) |
| `prologue` | `movem.l d2-d7/a2-a6,-(sp)` / `movem.l (sp)+,...` around JSR / BSR / RTS, nested 3 deep, from a loop (0 returns mispredicted) |
| `long_bitfield` | Byte-wise bitfield ops (field ending in its third byte) on (An), d16(An), (d8,An,Xn), full format |
| `long_idx` | Full-format MOVE / RMW over 8 uops (memory indirect both sides), DIVU.L -(An) (the rename) |
| `not_in_slice` | Now TAS (a locked sequence); MOVEM is in |

`fe68k_unit` gained a long flow: 16 stores in 3 ICQ instructions (eoi on
each, insn_end on the last, the instruction's pc on all, at most 6 stores
in each), a clear inside it re-offering the current chunk, and a restart
inside it dropping the rest.  `m68kasm.py` gained `movem_st` / `movem_ld`
(`reglist` strings), `movem_pc`, `movem_pcidx`, `movem_fpcidx`.

### Results

- **uisa mode is unchanged.**  157/157 pass at `--crack 0`, `--crack 15` and
  `--crack 47`, and in each mode every test's `total_cycle` matches
  `ooo_core.pre_s5` (156 of 156; `long_flow_len9` ends at its checker).  The
  only RTL change is the FLOW STORES checker (`ifdef VERILATOR`).
- **m68k, existing tests (clean):** the 35 earlier directed tests (`not_in_slice` now on TAS) and
  `fe68k_unit`; the S4 programs (`m68k_gen --s4`, checked byte-identical to
  the pre-S5 generator's for seeds 0-31 in both modes x 20000: 64 of 64),
  32 straight-line seeds (672k instructions checked) and 32 `--cf` seeds
  (642k), each x 20000.
- **m68k, S5 (clean):**
  - All 11 new directed tests (47 runs with `fe68k_unit`).
  - 64 straight-line seeds x 20000: 1.52M instructions checked; 153,681
    MOVEMs generated over 32 forms (load / store x .W / .L x mode, full
    formats apart), 54,791 with the base in the list, 7,773 empty masks;
    55,845 long flows retired (52,793 MOVEM; 1,789 indexed; 943 DIVU.L;
    132 bitfield; 188 other), 83,256 PNR probes.
  - 64 `--cf` seeds x 20000: 1.29M instructions; 45,189 MOVEMs generated
    (34 forms: d16(PC) too), 21,768 prologue / epilogue pairs; 29,986 long
    flows retired, 39,478 probes.
- **`--xflush-every 97` (clean):** 16 straight-line and 16 `--cf` seeds x
  20000 (380k + 320k instructions; 3,718 + 1,349 restarts landed inside a
  long flow after part of it retired), and every directed test but one:
  `movem_pnr_noflush` expected 0 restarts inside a long flow and the
  `--args` flushes made 49 (it now expects only its probes).
- **Mutants** (one scratch copy, `MUTANTS=... run_mut.sh` in the S5 work
  area; the unmutated copy builds `ooo_core` md5 42428a13, each mutant a
  different one; the test set: the directed tests, 16 straight-line and 16
  `--cf` seeds x 3000; the unmutated copy passes all of it):

  | Mutant | Caught by |
  |---|---|
  | PNR broken: a long load MOVEM moves its base / index in list order, with `pnr_check`'s P2 and the `rename_from` repair off (the repair alone undid a first version that kept it) | "M68K PNR FAIL" in `movem_pnr`, `movem_pnr_noflush`, `movem_forms`, `movem_base`; `long_idx` (DIVU.L -(An) out of the slice); 15/16 + 3/16 seeds |
  | .W loads zero-extended | `movem_forms`, `movem_base`, `movem_wsext`, `movem_rob`, `movem_pnr*`; 16/16 + 16/16 |
  | -(An) with An in the list stores An (the 68000's value) | `movem_base`, `movem_rob`, `movem_mispredict`, `movem_xflush`, `movem_pnr*`; 16/16 + 16/16 |
  | chunks of 7 stores | FLOW STORES in 9 directed tests and `fe68k_unit`; 16/16 + 16/16 |
  | no eoi inside a long flow | FLOW STORES / FLOW LENGTH in 11 directed tests and `fe68k_unit`; 16/16 + 16/16 |

- **Bugs found:**
  - **Core: a flow with more than 6 stores never retires** (above).  Not
    reachable before S5.  Fixed on the front end's side, guarded by a new
    checker.
  - **My own, during S5:** the first rename moved the renamed write's own
    read too (DIVU.L -(An) read its divisor from 0); the reset sequence was
    counted as a restart inside the first instruction.  Both fixed before
    the campaigns.
  - **q800sim:** none; its MOVEM agrees with the PRM in every case above,
    and the uisa flow model's `run_movem` agrees with it (no MOVEM
    disagreement in any campaign).  The flow-versus-68040 disagreements are
    the known UNLK A7, and a few `brk 5` from the millicode EA helper
    (MOVE to SR / bitfield forms it does not handle: not generated).

### Open problems

- DIVS.L with a 32-bit dividend (53 opwords) stays out: `divs.32` reads the
  flags it writes.  Either the op stops reading them (N / Z on overflow are
  undefined on a 68040) or the signed flow moves the divide to its end.
- MOVEM to memory through a memory-indirect EA, more than one chunk (P3):
  out per instance.  Computing the pointer into a temp at the start does
  not help (a restart re-reads it); it needs the stores probed first.
- Forward progress under restarts more frequent than a long flow
  (`--xflush-every` < ~20): S6's interrupt path must keep interrupts at
  instruction ends.
- The PNR probe sees the reference's memory, not the RTL's partial stores:
  P3 is what makes those safe, checked statically.
- A long MOVEM to registers costs a move per register (P1): 23 core uops for
  an 11-register epilogue against the 68040's 11 transfers.
- Design decisions: 1-6 held.  The S3 note that FLOW_MAX is "a decode rule,
  not a sizing knob" needs one more exception: a flow's stores are bounded
  by the LSU's slots (6), whatever FLOW_MAX is.

## Status: S6 (2026-11-18)

Exceptions, interrupts, RTE and the user state run on the core through the
uisa exception millicode, and the front end has an L1I with AMD-style
predecode under the 68040's CPUSH / CINV contract.  The core gained the
zero-divide assist and the interrupt mask comparison; everything else is
the front end's.

### A. Exceptions

**Entry.**  Three ways in, all ending in the uisa `exception` routine
(`exception.c`: x1 = vector, x2 = the pc to stack, x3 = the instruction's
address; formats 0 and 2), which runs to its gexit at the handler as part
of the 68k instruction that raised it (one record, one `insn_end`: the
reference steps once, as q800sim's `exec_one` runs the instruction and
takes its exception in one step):

| Source | Mechanism | Crosses the back end / front end boundary |
|---|---|---|
| `gfault k` / `gfaultr rs` in a routine (TRAP, TRAPV / TRAPcc taken, ILLEGAL, line A, privilege violations, DIVx.L by zero, RTE's format error) | decode lowers the word to one ICQ instruction at its millicode pc: `addi x1, x0, k` (`add x1, rs, x0`), `add x2, gpc, x0`, `addi x3, x0, <the 68k pc>`, `jal x0, <exception> - pc`; decode goes on in the exception routine | nothing: ordinary field uops (`fe68k.cc` `lower_gfault`) |
| a decode-time condition: an opword the flow tables call illegal, an unimplemented line-F opword (coprocessor id 0, 4-7), MOVEM with an illegal mode | decode delivers an entry sequence at the 68k pc (`addi` x1 = vector, x2 = x3 = gpc = pc; one ICQ instruction, not an instruction end) and enters the routine (`enter_exc`) | nothing |
| the PLA's own trap: a guest divide's zero divisor (DIVU.W / DIVS.W and the 32-bit DIVx.L flows) | the divide faults at the ROB head (`UISA_TT_GTRAP`); in m68k mode `core.sv` treats it as an *assist* (`w_m68k_assist`): nothing of the instruction commits, the core restarts at it (68k mode) and pulses `be_exc_req` with `be_exc_pc`.  The front end decodes that instruction once more as its millicode routine (`divw`, `divl`), which commits the 68040's side effects ((An)+ / -(An), C cleared) and raises vector 5 by gfault | `be_exc_req` / `be_exc_pc` (existing signals, now used in m68k mode); `core.sv` gains `m68k_mode` |

The uisa entry convention wants an empty millicode return stack.  The core's
return stack is renamed registers that only call / ret move, so a gfault
inside a call cannot enter: `mc_scope` records the depth every gfault is
reached at (`fault_depth`), and a gfault at depth > 0 stays a stop.  In the
slice that is one path: MOVEC with an unknown control register (`ctl_read`'s
`illegal`).

Exceptions are not restarts: a gfault is lowered at decode, a decode-time
condition is an entry at decode, so the front end's millicode record
(`mc_rec`) simply continues into the exception routine and a restart inside
it (a mispredict, an xflush, the routine's serializing `csrw` / gsr writes)
resumes it as any routine.  The assist *is* a restart, at a 68k pc, with no
record in flight and the return stack empty (the instruction's PLA flow
holds no call).

**Prediction.**  The exception routine's gexit goes to the handler: a
vector-target cache (`vtgt`, the last handler each vector's gexit went to,
trained at its retire report) predicts it, and fetch goes there at entry.
An exception return stack (`ers`, speculative and retired copies like the
RAS) holds the pc each exception stacks when decode knows it (a gfault's
`gpc`, known through the routine's constant writes: `mc_rec.x` now tracks
x0-x63 and gpc), and RTE's entry pops it to predict its gexit.  Prediction
only: the gexit checks.

**RTE.**  The uisa `rte` routine (formats 0, 2, 3, 4, 7; format 1 and
continued traces `brk`; anything else is a format error, vector 14) was in
the slice since S4; its gexit to the stacked pc is an ordinary mispredict
when the ERS is wrong, which restarts in 68k mode.  Tested: formats 0 and 2,
hand-built and the exceptions' own, and the format error.

**The frame's alignment (uisa change).**  A frame's PC sits at offset 2 and
the format 2 address at offset 8: with an even stack pointer one of them is
always at a longword-misaligned address, and the core requires natural
alignment.  `exception.c` now stores those longwords, and RTE loads the PC,
as two words (the 68040's stack pointer is only word-aligned in general).

### Supervisor / user state and the A7 bank

The millicode does the banking: `exc_enter` (USP saved, ISP loaded on entry
from user state), `set_sr` (RTE, MOVE / ANDI / EORI to SR: the switch both
ways), MOVE USP.  The front end runs the user-state flow of every
SR-dependent selection (S4), so the privileged instructions raise vector 8
from millicode in user state.  The checker compares a0-a7 (a7 the active
stack pointer: q800sim's `a[7]` is too), the SR system byte and CCR, and now
the inactive stack pointer -- USP in supervisor state, ISP in user state --
and the VBR, from the core's CSR writes (`exec.sv` `rtl_csr_wr`, a
Verilator-only checker hook) against `m68k_ref::ctl`.

### Interrupts

- **Source** (`top.cc --irq-every N --irq-level L`): once N 68k
  instructions have retired since the last acknowledge it raises a request
  at level L (`--irq-level 0`: levels 1-6 in turn) on the core's IPL pins
  (`m68k_ipl`), held until acknowledged.  Counted in instructions from the
  acknowledge: a source that interrupts faster than a handler and its RTE
  take starves any CPU (seen in the first version, which counted cycles).
- **Mask** (`core.sv`): `r_gsr_i`, the committed SR interrupt mask (as
  `r_gsr_s`; 7 at reset); `be_irq_level` = the pins' level if above it,
  else 0, and 0 while a gsr writer is in the ROB (`r_gsr_wr_pend`).  Every
  gsr write serializes, but the serializing uop restarts the front end
  before it retires; without the hold the front end decoded past the next
  boundary under the old mask (a bug the first campaign found: below).
- **Boundary rule** (the front end): a pending level is taken in
  `decode_one` *instead of* decoding the instruction at the decode pc, so
  only at a 68k instruction boundary: never inside a millicode routine
  (`in_mc`), between a long flow's ICQ instructions (`seqq`), or after a
  stop.  The entry sequence (x1 = level, x2 = 24 + level, autovectored,
  gpc = the pc, the pc it stacks) enters the uisa `interrupt` routine.
  Injection is in decode order, not a restart, so no in-flight long flow is
  ever cut short: forward progress needs no special rule.  One more case:
  after a restart to a 68k pc, the instruction there is decoded before any
  interrupt (`irq_hold`).  A restart can land inside a long flow after part
  of it retired (an xflush between its ICQ instructions, the assist on a
  chunked DIVU.L): S5's point-of-no-return rule makes re-running it from its
  first uop correct, but an interrupt taken first would expose the half-done
  instruction to the handler.
- **Acknowledge**: when the interrupt routine's gexit retires (its retire
  report) the front end pulses `irq_ack` with the level and the source drops
  its request.
- **Checker**: the gexit's tag carries the level (`fe68k::uop_irq`); at that
  instruction end `top.cc` presents the level on the reference's bus for one
  step (`m68k_ref::set_irq`), so q800sim takes the interrupt at the same
  boundary, and checks it did (S = 1, mask = level).  A core interrupt the
  reference would not take (masked) shows as a desync.

### B. The L1I and predecode (`fe68k.cc`)

- **Organisation**: 4 KB, 4-way, 16-byte lines (the 68040's), LRU,
  physically indexed.  A hit gives fetch the line the cycle it looks it up
  (decode sees it the next); a miss requests the line over the fixed-latency
  fetch port (FETCH_LAT 4, up to 4 in flight; a block whose line is already
  being filled waits for that fill).  Fills arrive in request order and
  install with their predecode; a fill requested before an invalidate is not
  installed (`inv_epoch`).
- **Predecode**, per 16-bit parcel, computed at fill from the line's bytes
  alone with decode's own functions (`select_flow`, `scope_at`,
  `decode_exc_vector`) on a line-limited memory:

  | Field | Meaning | Used by |
  |---|---|---|
  | `len` | the instruction's length if one starts here (decode's: the flow's ilen plus full-format index words; a millicode instruction's brief-format length) | decode: the second slot's start (below) |
  | `inc` | incomplete: the selection or the length read bytes outside the line, or the length runs past it | decode: an incomplete first instruction decodes alone; fetch: stops chaining instruction starts |
  | `cls` | branch class: none, Bcc, BRA, BSR, JMP, JSR, RTS, RTE, DBcc, trap (TRAP, ILLEGAL, line A, decode-time exceptions), TRAPcc (TRAPV / TRAPcc) | fetch: predictions on a BTB miss (below); decode: checked |
  | `route` | PLA (one ICQ instruction), long flow (MOVEM / chunked), millicode, out (out of the slice, or an exception decode raises) | decode: the second slot |

- **Decode's use** (`pd_check`): decode takes up to two 68k instructions a
  cycle.  The second starts where the first ends, which the hardware knows
  early only from the first's predecode: so the second slot is used only if
  the first's predecode is complete, agrees with the full decode (len,
  route, class) and its route is PLA (a long flow occupies decode with its
  sequencer; a millicode entry switches decode to the ROM; an exception or a
  stop leaves the stream).  Incomplete or any disagreement: the second
  instruction waits a cycle (a re-decode), never trusts the predecode.
- **Fetch's use** (`pd_scan`): on an L1I hit, from the first instruction
  start fetch knows (a redirect's or a predicted target's pc, or where the
  last chain ended) along complete lengths, the branches the line's bytes
  give a target for -- Bcc / DBcc (direction from the PHT), BRA, BSR (pushes
  the RAS) -- and RTS (the RAS's top) are predicted where the BTB has no
  entry.  Decode checks every fetch prediction as before (class and
  direct target), so a wrong one is dropped ("bogus") and fetch resteered.
- **The 68040's contract**: stores do not update the L1I.  The core's
  I-side cpush / cinv requests reach the L1I through `fe.sv`'s
  invalidate port (`ic_inv_req` with the scope and `flush_cl_addr`, latched;
  the ack completes the core's flush): line, page (exactly the page's lines;
  the uisa l1i flushes a page as the whole cache) and all.  An invalidate
  drops the lines with their predecode, drops fills in flight, drops the
  fetched blocks and holds fetch until the restart the cache op makes (it
  serializes): uops decoded from the old lines are younger than the cache
  op, so that restart flushes them.
- **Stale fetch.**  The checker does not tolerate unflushed SMC executing
  old code (uisa mode's `stale_ok`): q800sim executes from memory, so it
  would need the bytes the core decoded for every 68k instruction (any
  length, and the extension words millicode reads from program space) and
  a per-line record of stores since the fill.  The generator never writes
  code (data writes only to the data regions), so random programs cannot run
  unflushed SMC; the directed SMC tests always CPUSH / CINV first.

### The new boundary signals (`fe.sv`, documented there)

| Signal | Direction | Meaning |
|---|---|---|
| `be_exc_req`, `be_exc_pc` (existing) | back end -> front end | m68k mode: the zero-divide assist (the instruction at the pc trapped; the restart at it follows).  The model sees `be_exc_req` a cycle late (`r_exc_req`), when `be_exc_pc` has the pc |
| `be_irq_level[2:0]` | back end -> front end | the pending interrupt level above the committed SR mask, 0 if none |
| `irq_ack`, `irq_ack_level[2:0]` | front end -> interrupt source | the interrupt was taken (its routine retired) |
| `ic_inv_req`, `ic_inv_op[1:0]`, `ic_inv_addr` | back end -> L1I | a cpush / cinv of the I-cache: a request pulse with its scope (0 line, 1 page, 2 all) and address, latched in `fe.sv` (`r_inv_*`) and held to the model until the ack |
| `ic_inv_ack` | L1I -> back end | the invalidate is done; it completes the core's L1I flush (`core_l1d_l1i.sv`: the per-line completion for a line, the whole-L1I one for a page or all), replacing S4's one-cycle stub |
| `m68k_ipl[2:0]` (`core_l1d_l1i` / `core` input), `m68k_irq_ack*` (`core_l1d_l1i` outputs) | harness | the IPL pins and the acknowledge, for `top.cc`'s source |

`core.sv` gained `m68k_mode` (the assist, and the mask comparison), the
output `flush_l1i_scope`, the committed mask `r_gsr_i` and the gsr-writer
hold `r_gsr_wr_pend`; in uisa mode none of it moves (`m68k_mode` = 0).
`exec.sv` reports CSR writes to the checker (`rtl_csr_wr`, Verilator only).

### In and out of the slice

| | Scope | Why |
|---|---|---|
| TRAP #n | in (millicode `trap`, gfaultr) | |
| TRAPV / TRAPcc taken | in (gfault 7, format 2) | |
| zero divide, DIVU.W / DIVS.W and the 32-bit DIVU.L / DIVS.L forms | in (the assist: divw / divl) | DIVS.L with a 32-bit dividend stays out (S5: P2) |
| zero divide, DIVx.L 64-bit | in (divl's gfault 5) | |
| ILLEGAL, the opwords the tables call illegal | in (decode / illegal_insn) | except BTST Dn,#imm (0x013c \| Dn << 9): the tables call it illegal, the 68040 and q800sim run it (a uisa table bug: out, not an exception) |
| line A | in (line_a, gfault 10) | |
| line F, coprocessor id 0 and 4-7 | in (decode, vector 11, format 0, as q800sim) | |
| line F, the FPU: undefined forms (format 0), the operations a 68040 leaves to software (format 2), packed decimal (vector 55) | in since 2026-12-26 | "Status: the FPU's traps" |
| MOVEM, illegal modes | in (decode, vector 4) | |
| privilege violations | in (gfault 8 from every SR-dependent routine) | STOP: in since B5, as MOVE #imm,SR's routine; RESET: in, see "RESET" |
| MOVEC with an unknown control register | out (stop) | gfault inside a call: the return stack is not empty |
| RTE formats 0, 2, 3, 4, 7, format error | in | format 1 (throwaway) and continued traces: `brk` stops |
| CHK, CHK2 | out | neither a flow nor a routine (they run natively in the uisa model only) |
| trace (T1 / T0) | out | not built in millicode (`gexit` takes no trace); the generator never sets T |
| address error (odd pc, odd stack) | out | the core requires natural alignment; the generator keeps every pc and the interrupt stack pointer even |
| M = 1 (master stack) | out | `exc_enter` / `set_sr` `brk` on it |
| access faults (vector 2, format 7) | out | no table walker yet (TC.E is a stop), no bus errors in the test memory |
| interrupt level 7 (NMI, edge-triggered on a 68040) | out of the tests | the core masks it like the other levels (`be_irq_level` needs level > mask); the source's levels are 1-6 |
| spurious / non-autovectored interrupts | out | the source is autovectored (x2 = 24 + level) |

Opwords in the slice (zero extension words; MOVEM, which needs its words,
not counted): 47,905 in S5, 61,277 in S6 (+4,005 illegal and MOVEM at
decode, +2,560 line F at decode, +4,096 line A, +2,695 through illegal_insn,
+16 TRAP).

### Generator (`m68k_gen`)

- `--s5`: the S5 scope and none of the S6 machinery: the S5 programs byte
  for byte (checked against the pre-S6 generator for seeds 0-31 in both
  modes x 20000: 64 of 64 identical).
- **Exceptions in the programs** (both modes): a vector table at 0 (VBR
  stays 0; MOVEC to VBR is not kept) and handlers at 0xc000: h_skip
  (illegal, privilege, line A / F: steps the stacked pc past the opword --
  the generator puts the next instruction at pc + 2), h_fmt2 (zero divide,
  CHK, TRAPV / TRAPcc), h_trap (TRAP #0-#14), h_super (TRAP #15: sets S in
  the stacked SR), h_irq (the autovectors), h_rec (the rest).  Each counts in
  HCNT and copies its frame's words there (word moves), so the end-of-run
  memory compare checks every frame kind.  A kept instruction that takes an
  exception is one generator step with its handler: the uisa model runs it
  with the exception entry and must agree with q800sim at the handler
  (registers, SR, the frame's stores), then the reference steps through the
  handler to its RTE.  The opwords decode raises an exception for (~6,500)
  are drawn one in 40 (`EXC_BIAS`); the always-trapping routines through
  the millicode pool.
- **User state** (straight-line mode): now and then the program sets the USP
  (MOVE A6,USP) and clears S (ANDI #$DFFF,SR); 20-120 instructions later,
  TRAP #15 returns.  Privileged instructions drawn in user state take vector
  8.
- **Interrupt safety** (`--irq-every` may land anywhere): the program lowers
  the interrupt mask after its setup (and every 256 instructions), keeps the
  interrupt stack pointer (a7 in supervisor state, the ISP in user state)
  even and at least GUARD = 128 bytes into a data region at every boundary,
  handler steps included, and rejects any read of a byte an interrupt frame
  could have written since the program last wrote it (`g_pt` / `g_wt`).  The
  interrupt handler counts in ICNT, which programs never read.
- The frame's longwords at word offsets are the reference's 32-bit
  accesses: the bus notes word-aligned longword accesses and allows exactly
  the frame's (`check_mis`).

### Directed tests (new)

All but the L1I tests run under `exc_env` (`directed.py`): a vector table in
the code (VBR set by MOVEC), handlers that copy their frame into d2-d7
(word loads: compared at every step) and count in memory.

| Test | What it covers |
|---|---|
| `exc_trap` | TRAP #0-#12 (format 0), TRAPV and TRAPcc taken and not in every form (format 2), nested TRAP #14 -> #13 in a handler |
| `exc_zero_div` | the zero divide: DIVU.W / DIVS.W through Dn, #0, (An), (An)+, -(An), d16(An) (the assist: the update stands, C cleared), DIVU.L 32-bit (PLA, the assist) and 64-bit (millicode), three CCR values (expects >= 27 assists) |
| `exc_illegal` | ILLEGAL, 11 opwords the tables call illegal, line A (millicode), line F with coprocessor ids 0 and 4-7, MOVEM with an illegal mode (all with the faulting pc stacked) |
| `exc_user` | three user / supervisor round trips with distinct USP / ISP: user-stack pushes and pops, every privileged instruction kind in user state (privilege violations), TRAP from user state, TRAP #15 back, MOVE USP to read the user stack pointer, RTE into user state through a hand-built frame |
| `exc_rte` | RTE through hand-built format 0 / 2 frames (SR flags and mask restored), the exceptions' own frames, a format error (vector 14) |
| `exc_mispredict` | TRAP #13's handler runs an xorshift-branchy loop, and a data-dependent TRAP in the main loop (mispredicts while a handler is in flight) |
| `exc_xflush` | the same at `--xflush-every 31` |
| `irq_mask` | interrupts (level 3, `--irq-every 20`) under masks 7, 0, 3, 2, 7, 0: taken only where the mask allows (a taken masked one is a desync) |
| `irq_long` | `--irq-every 9`, levels 1-6, over 16-register MOVEMs, byte-wise bitfields, DIVU.L 64, bitfields with Dn offsets, MOVE to SR: interrupts between instructions only, every long flow completes |
| `irq_xflush` | the same with `--xflush-every 97` |
| `irq_movem` | S5's `_movem_loop` (xorshift branches around long MOVEMs, bitfields) at an interrupt every 5 instructions: every long flow completes, none is restarted after part of it retired |
| `irq_movem_xflush` | the same with `--xflush-every 23` (restarts inside long flows, then interrupts) |
| `smc` | a routine rewritten into three forms of different length and class (so the predecode changes), then CPUSH both caches or CPUSH D + CINV I by line, page and all; the new code runs (expects 0 predecode mismatches) |
| `line_cross` | instructions straddling 16-byte lines at every parcel offset (expects incomplete predecode, 0 mismatches) |
| `pd_incomplete` | full-format memory-indirect operands whose bd / od words reach the next line |
| `icache_thrash` | a loop over 4.6 KB of code (expects >= 600 evictions) |

`fe68k_unit` gained: gfaultr's lowering (fields, one ICQ instruction, the
jump to `exception`), an illegal opword's entry at decode, an interrupt
pending during a long flow entering after its last ICQ instruction only,
the zero-divide assist (a trap reported at a PLA divide, then the restart:
divw entered), and the L1I (a store to code not seen until CINV of its line).
`mc_div_zero` (S4's stop at DIVU.L by zero) is gone: that is an exception now.

### Results

- **uisa mode is unchanged.**  157/157 pass at `--crack 0`, `--crack 15`
  and `--crack 47`, and in each mode every test's `total_cycle` matches
  `ooo_core.pre_s6` (156 of 156; `long_flow_len9` ends at its checker), with
  the final binary.  `make test` in the uisa tree passes after the
  `exception.c` change.
- **m68k, existing tests:** all earlier directed tests and `fe68k_unit`
  (`mc_div_zero` replaced: a zero divide is an exception now); the S5
  programs (`m68k_gen --s5`, byte-identical to the pre-S6 generator's for
  seeds 0-31 in both modes x 20000: 64 of 64): 32 straight-line seeds
  (759,876 instructions checked) and 32 `--cf` seeds (641,262), each x
  20000, clean.
- **m68k, S6 directed:** 62 runs (61 directed tests and `fe68k_unit`), clean.
  `irq_movem` (S5's `_movem_loop`, interrupts every 5 instructions): 468
  interrupts taken, 674 long flows retired, none restarted after part of it
  retired.
- **m68k, S6 random (clean):**
  - 64 straight-line seeds x 20000: 1.28M random instructions, 2.40M checked
    (the handlers' instructions too); 132,758 exceptions generated --
    illegal 37,597, privilege 35,192, TRAP #n 19,630, line F 17,036, line A
    13,932, TRAPV / TRAPcc 8,292, zero divide 1,079; 42,441 of them raised
    at decode, 67,419 in user state -- 5,898 user-state segments,
    1,044 zero-divide assists retired; 45,898 long flows; L1I 6.01M hits /
    364,628 misses, 265,987 lines invalidated by CPUSH / CINV; predecode
    2.78M agreed, 464k incomplete, **0 mismatched**.
  - 64 `--cf` seeds x 20000: 1.28M instructions; 29,696 exceptions; 0
    predecode mismatches.
- **High interrupt rate** (`--irq-every 5`, levels 1-6 in turn, S6
  programs, clean): 32 straight-line seeds (1.63M instructions checked,
  141,952 interrupts taken and acknowledged) and 32 `--cf` seeds (862,195
  checked, 73,675 interrupts); no long flow restarted after part of it
  retired (interrupts never cut one).
- **`--xflush-every 97`:** clean on every directed test (62 runs; a test's own
  `--xflush-every` wins), 16 straight-line seeds (598,864 instructions
  checked, 371,972 restarts, 2,135 long flows restarted after part retired)
  and 16 `--cf` seeds (320,444; 109,184 restarts) x 20000, and 8 straight-line
  seeds x 20000 with `--irq-every 11` too (363,295 checked, 22,042
  interrupts, 291,337 restarts, 1,024 long flows restarted after part
  retired).  Before the `irq_hold` fix (below) all 8 of the last set failed.
- **Dhrystone** (`--maxcycle 400000000`, "M68K END: halt" both): 100 runs
  180,288 -> 177,800 cycles (-1.4%), 1100 runs 993,465 -> 983,949 (-1.0%).
  Before S6 every fetch block went through the 4-cycle port (36,364 line
  fetches in the 100-run image); now the L1I misses 191 times (cold misses:
  the program fits) and hits 35,627.  The predecode's fetch predictions
  (7,649: conditional branches and returns the BTB had no entry for) halve
  the decode redirects (146 -> 74) and cut mispredicts (553 -> 505).
  Against that, a 68k instruction decodes alone when its predecode is
  incomplete (3,184) or it is not a single-ICQ PLA flow (MOVEM, millicode):
  the second decode slot waits.  The fixed-latency port was rarely the
  bottleneck for this loop, so the net is about 1%.
- **Pipetrace:** `gen_html` on traces through `exc_trap` (traps, nested,
  RTE) and `irq_mask` (interrupts): every uop has its text (14,030 and
  16,864 uops, none without), the lowered gfaults (`add x1, x5, x0`, ...)
  and the interrupt entries (`addi x2, x0, 0x1b`, `addi gpc, ...`) among
  them.
- **Mutants** (one scratch copy; each build checked by a changed `ooo_core`
  md5 against the unmutated copy's; the generator stays the unmutated one;
  the test set: the directed tests and `fe68k_unit`, 16 straight-line, 16
  `--cf` and 16 `--irq-every 5` S6 seeds x 3000; the unmutated copy passes
  all of it):

  | Mutant | Caught by |
  |---|---|
  | exception frame: a lowered gfault's x3 (the format 2 address) = pc + 2 | `exc_trap`, `exc_zero_div`, `exc_rte` (the handlers' copy of the frame in d2 / d3: a register mismatch); 16/16 straight-line, 14/16 `--cf` and 16/16 interrupt seeds (the end-of-run memory compare: h_fmt2's frame record) |
  | USP / ISP switching: `exc_enter` does not save the user stack pointer (`csrw usp, a7` dropped: millicode, rebuilt into the front end's ROM) | `exc_user`; 16/16 straight-line and 16/16 interrupt seeds ("M68K MISMATCH: USP (the inactive stack pointer)": the new compare); 0/16 `--cf` seeds (no user state there).  (A first build of this mutant was invalid: `uisa_machine.o` did not depend on `uisa_millicode.inc`, so `select_flow`'s routine table went stale against the rebuilt ROM -- a Makefile dependency now) |
  | CPUSH / CINV does not invalidate predecode: an invalidated way of the same line keeps its predecode at the refill | `smc` (48 predecode mismatches, expected 0: each a re-decode -- the run itself stays correct, as designed); no random seed (they write no code) |
  | an interrupt can land inside an instruction: decode takes a pending interrupt inside a millicode routine | `irq_mask`, `irq_long`, `irq_xflush` (hangs and desyncs); every `--irq-every 5` seed that finished before the run was cut short (10 of 10) |

  A first version of the interrupt mutant (taken between a long flow's ICQ
  instructions, `seqq` non-empty) was nearly equivalent to the design:
  the sequencer refills the uop queue before decode runs, so the queue is
  full whenever `seqq` is non-empty and the entry cannot go in; it failed 1
  seed in 16 only, which turned out to be the real bug below, reproduced
  on the unmutated core.

### Bugs found

- **Core / front end, found by the S6 campaign** (`--irq-every 5`, one seed
  in 16): the core took a level 5 interrupt behind a MOVE to SR that raised
  the mask to 7.  A gsr write serializes, but the serializing uop restarts
  the front end *before* it retires, and the front end decodes on at once
  (the millicode ROM has no latency): it reached the next 68k boundary while
  the committed mask was still the old one.  Fixed in `core.sv`
  (`r_gsr_wr_pend`: no interrupt is offered while a gsr writer is in the
  ROB).  The S6 interrupt design leaned on "every gsr write serializes"
  being enough; it is not.
- **Mine, found by the `--xflush-every 97 --irq-every 11` campaign** (8
  seeds of 8): an xflush restart between a long MOVEM's ICQ instructions
  looks like an instruction boundary to the front end, and it took a
  pending interrupt there, with the MOVEM's earlier chunks (moves into some
  of its registers) already committed: the reference, at the MOVEM, saw
  different registers.  Fixed by `irq_hold` (above); S5's analysis of
  restarts between chunks did not have interrupts to consider.
- **Mine, during S6:** the assist cleared its flag before the routine's
  entry could go (a run shorter than 10 bytes): the instruction then decoded
  as its PLA flow again and trapped forever; `be_exc_pc` was read in the
  cycle of `be_exc_req`, before the core latched it (`fe.sv` now delays
  the request a cycle); the first interrupt source counted cycles, and a
  rate faster than a handler and its RTE starved the program (it counts
  instructions from the acknowledge now); the predecode check compared an
  odd (wrong-path) decode pc's truncated parcel (37 "mismatches" in the
  first `--cf` campaign; odd pcs now have no predecode); directed tests
  whose handlers clobbered the loop counters.
- **uisa millicode:** the exception frame's longwords at word offsets were
  32-bit accesses (misaligned on any even, 4-aligned stack: a format 0
  frame's PC is at +2): now pairs of word accesses, and RTE's PC load too.
- **uisa flow tables** (found by the generator's new check of the uisa model
  against q800sim *after* an exception, which before S6 was rejected
  unseen): many opwords the 68040 calls illegal have PLA flows or routines
  that execute them -- byte operations with an address-register source or
  destination (ADD.B / SUB.B / CMP.B An,Dn, ADDQ.B / SUBQ.B #,An), PEA -(An),
  DIVU.L / DIVS.L An (divl's `src_long` reads An) and more: ~95,000
  disagreements in the 64-seed straight-line campaign, every one excluded
  from the programs.  The core would run these where a 68040 takes vector
  4.  The other way, BTST Dn,#imm is called illegal (the 68040 runs it: out
  of the slice).  Some routines `brk` on 68040-illegal forms (MOVE to SR from
  An; #imm EAs of bitfields and DIVx.L) where the 68040 raises vector 4.
- **q800sim:** MOVE16 (Ax)+,(Ay)+ (0xf620-0xf627) takes a line-F exception:
  `lineF` dispatches MOVE16 only for `(op & 0xffe0) == 0xf600`, so the
  (Ax)+,(Ay)+ branch of `move16()` is unreachable.  (Coprocessor id 3: out
  of the slice, no effect here.)

### Open problems

- **Stale fetch.**  The checker cannot follow unflushed SMC (above); the
  generator does not write code.
- **The fetch port reads memory, not the L2.**  A code line dirty only in
  the L2 (stored, evicted from the L1D, never CPUSHed) would be fetched
  stale.  The 68040's sequence (CPUSH of the D-cache writes through to
  memory) is coherent; a real L1I would fill from the L2.
- **gfault inside a call** (MOVEC with an unknown control register) stays a
  stop: the core's return stack can only be emptied by `ret`.  A back-end
  "clear the return stack" (or millicode that returns first) would fix it.
- **The uisa flow tables accept 68040-illegal opwords** (above): the core
  runs them; the front end trusts the tables.
- Exceptions out of the slice: trace, address errors, M = 1, access faults
  (no table walker), CHK / CHK2 (no flow or routine), FPU / FPSP traps,
  spurious and vectored interrupts, NMI semantics.
- Interrupt latency is decode-to-retire plus the routine's serializing
  writes (the gsr writes, `csrw usp`): an interrupt costs ~3 restarts.  The
  `interrupt` routine's `exc_enter` and gsr writes each serialize.
- `be_irq_level` drops while any gsr writer is in the ROB, so an interrupt
  can be deferred past a boundary where the 68040 would take it; the
  reference follows the core, which is legal (the 68040 samples at its own
  boundaries) but not cycle-exact.
- Predecode route is checked but, like the class, only re-steers or ends a
  decode cycle: a wrong route never mis-executes, it only costs a cycle.
- Design decisions: 1-6 held.  Decision 5 (redirects carry a mode) needed
  nothing new: exceptions are decode-side lowerings or a 68k-mode restart
  (the assist).  The S5 note that interrupts "must keep the rule for long
  flows" holds by construction: an interrupt is injected in decode order,
  never by a restart.

## Retirement width (after S6, 2026-11-18)

**The limit.**  In m68k mode the core retired about one uop a cycle.  On
Dhrystone (100 runs, 139k active cycles) 87k cycles retired one uop and 30k
two.  The 16-entry ROB sat at 14-16 entries 85% of the time, so allocation ran
at the retire rate: the one-uop-a-cycle allocation in the pipetraces.  A 32-
or 64-entry ROB moved the cycle count by 0.4%.  The single retirements were
the pairing rule, not latency: 62k had a non-final head uop (an
instruction's non-final uop retired alone) and 19k had a non-final second
uop that was not a register-free store.  In all of them both uops were
complete.  The rule existed for the checker: `top.cc` compared once per
cycle, after both slots' writes, so a later instruction's partial write could
not share a cycle with an instruction end.

**The change.**
- `core.sv` `t_retire_two`, m68k mode only (uisa mode keeps the old rule, and
  its cycles are identical): any two complete uops pair.  The cases:
  - a non-final head with the rest of its instruction (whole and complete:
    `w_flow_wait`);
  - a final head with the next ICQ instruction's first uop, once that
    instruction is whole, complete and unfaulted (`w_icq_n_ok`).
- The ICQ assertion on a second-slot retirement applies only behind a final
  head.
- `flags_rrat_wr` also reports the NZVC / X / u versions after slot 0 alone.
- New Verilator-only hook `rtl_icq_open`: the cycle's last retired uop left
  its ICQ instruction open.
- `top.cc`:
  - The m68k checker reads each slot on its own (slot 1 can end an
    instruction with slot 0 not architectural).
  - It compares registers, CCR, gsr, the inactive SP and the VBR right after
    each slot that ends an instruction, before the other slot's register and
    flags writes land (`m68k_slot1_lands`).
  - The PNR probe waits while an ICQ instruction is part retired: one that
    has begun to retire is complete and unfaulted, so no restart lands inside
    it.
- `--xflush-every` stimulus: after 3 flushes complete with no instruction
  ending in between, the next waits for one to end.  A flush restarts a long
  flow from its first uop, and flushes on a fixed cycle period phase-locked
  with a MOVEM (`movem_xflush`: the same instruction restarted every 1310
  cycles forever).  The old timing escaped by luck.  Forward progress against
  external flushes is a property a real design must guarantee (open below).

**Results.**
- Dhrystone, checked: 100 runs 177,800 -> 168,722 cycles (-5.1%); 1100 runs
  983,949 -> 893,870 (-9.2%).
- Dual retirements doubled (30k -> 62.5k in the 100-run window).
- The next limit: a head whose instruction is not yet complete
  (`w_flow_wait`, 17k -> 40k cycles of no retirement).  That is the cost of
  committing a 68k instruction whole, not a checker artifact.
- Mutant (slot 1's NZVC rename dropped behind a non-final head): caught by 34
  of 62 directed tests and 16/16 straight-line and 16/16 `--cf` seeds, each a
  CCR mismatch at the instruction.

**Open.**
- **Forward progress under external flushes.**  The stimulus guarantees it,
  not the hardware.  A real snoop or flush source could still starve a long
  flow.
- **An L1D hang.**  Trying a front-end hold instead (no second flush until
  the restarted instruction is delivered through its `insn_end`) hung the
  L1D's page flush (`CACHE_FLUSH` waiting on the L1D complete) in `mc_xflush`.
  It was not chased.

## Status: S7, folded base updates (2026-11-18)

**Why.**  On Dhrystone the single integer ALU pipe was the limit: it
dispatched in 736,609 of 893,870 cycles (1100 runs), and 1 in 3 of its uops
was a base update right after a memory uop on the same base: the cracked
`addi rd, rs1, imm (wb)` of a uisa writeback store (`st.N.pre` / `.post`),
or the `addi An, An, k` the 68k load flows emit (`move.b (a2)+,d0` was
`ld.8u.gd x28, 0(a2)` ; `addi a2, a2, 1` ; `mov.8 d0, d0, x28`).  S7 folds
the update into the memory uop and computes it in the AGU.

### Design

- **The uop** (`uop.vh`) gains `bdst` / `bdst_valid` / `binc` (16 bits):
  the memory uop also writes `srcA + sext(binc)` to `bdst`, which is its
  base register (rs1).  It is a second destination with its own arch name,
  apart from the load's `dst`, and never the same register as `dst`.  The
  SPARC ldd's `dst2` (`ldst + 1` implied, parked load data, allocates and
  retires alone) is not reused.
- **Where folding happens.**
  - Writeback stores: `uisa_uop.sv` input `fold`.  The store is one uop,
    `bdst = rd (= rs1)`, `binc = imm`, with .post's access at rs1.  It is not
    cracked into store + addi.  A gsr base still cracks (it serializes).
  - 68k flows: the C++ front end (`fe68k_scope.hh` `fold_bwb`, after
    `chunk_flow`) folds `ld/st x, d(b) ; addi b, b, k` (post) and
    `addi b, b, k ; ld/st x, d(b)` (pre, giving `d + k(b)`) inside each ICQ
    instruction.  It sends the result as a field-lane attribute, not as a
    new ISA form.  The ISA is unchanged: `~/code/uisa` is not touched.
  - Conditions for the 68k fold: b is in 1..47; the access is plain (no
    writeback form, ld.c / st.c, cas or lock); a load's rd is not b; a pre
    store's data is not b; k fits 16 bits signed.
  - Why an attribute and not `ld.N.pre/post`: the fold is a
    decode-time pairing of two uops the flows already contain.  New ISA
    forms would change the spec, assembler, ISS, flow tables and millicode
    for no gain to uisa code, which has no load writeback forms.
- **Field interface** (`fe.sv`): per lane `FO_BWB = 15` (bit 16
  valid, [15:0] binc), passed to `uisa_uop`'s `bwb` / `binc`.  New port
  `no_fold` (crack_mode bit 15, `top.cc --no-fold 1`): writeback stores crack
  again.  The model also stops folding (`fe68k::set_fold`).
- **Allocation.**  A folded uop is a memory uop, so its `dst` comes from the
  MEM pool of its lane's parity, as before.  Its `bdst` comes from the ALU
  pool of the same parity (`core.sv n_prf_bentry` / `n_prf_bentry2`).
  - The uop's own lane never uses that pool, and the other lane uses only
    the other parity, so each pool still pops at most once a cycle.
  - A folded uop pairs with anything at rename.  The only new stall is that
    ALU pool being empty (`t_enough_iprfs` / `t_enough_next_iprfs`).
  - Rename gains two displaced-mapping reads (`w_rat_bold0/1`) and two RAT
    writes (slot 1's bdst after its dst; slot 2's last).  Slot 2's sources
    and displaced mappings bypass slot 1's bdst.
- **Register write** (`exec.sv w_bwb_*`).  The value is computed beside the
  address in the AGU stage (`r_mem_ready`, the cycle after the pick).  It is
  written there through a second write port on the ALU bank (`rf4r2w`
  `wr2`: the ALU bank becomes 2W, the MEM bank stays 1W).  It is a third
  wakeup and bypass source beside the ALU's (`t_iwb`) and the load's
  (`mem_rsp`).
  - Dependents picked in the AGU cycle run the next cycle, as behind an addi.
    So a pointer chain like strcpy's a2 keeps its one cycle a link and never
    waits for load data.
  - The base write does not take the load's write port.
  - It is not written on a store's commit pass (its srcA may be freed by
    then).
  - A re-issued access (LSU block, uncached at the head) writes the same
    value again.
- **Faults.**  The base goes to a fresh physical register.  A uop that
  faults never retires, so its bdst never enters the retire RAT and the
  recovery returns it to the free list.  The ICQ rules are unchanged.
- **Retire.**  Two more retire-RAT ports, in program order: head dst, head
  bdst, slot-2 dst (or ldd rd+1), slot-2 bdst.  Two more free ports
  (old_pbdst of each slot).
  - `free_fifo.sv` takes four pushes a cycle (storage banked by position
    mod 4, one write per bank) and commits up to 4.
  - Retire pairing is unchanged in both modes: a folded uop retires in
    either slot.  (Uisa mode's non-final second-slot store rule also asks
    for no bdst.)
- **Checker reporting.**  New `retire_breg_*` / `retire_breg_two_*`.
  - The value comes from a per-ROB debug copy `r_rob_bdata`, written from
    exec's `bwb_rob_*` report at the AGU.
  - `top.cc` lands slot 0's dst then bdst, compares if slot 0 ends a 68k
    instruction, then lands slot 1's dst then bdst
    (`m68k_slot1_lands`).  The uisa checker compares after the cycle.
- **Point of no return.**  Folding never crosses a chunk boundary.  Each
  chunk keeps the same set of accesses, guest writes and reads before
  writes, so P1-P4 hold for the folded flow exactly as `pnr_check` proved
  them for the unfolded one.  The FLOW_MAX and FLOW STORES counts only
  shrink.  `scope()` and `m68k_gen` see the unfolded flow, so the
  generated programs are unchanged.
- **One behaviour change.**  A 68k `move.x Dn,(An)+` / `-(An)` (a
  writeback store alone) is now one core uop: a one-uop instruction, not
  `in_flow`.  An uncached guest store there is an ordinary single access at
  the ROB head instead of the GFAULT_FLOW trap to millicode.
- **Pipetrace.**  A folded uop's text shows the update, e.g.
  `ld.8u.gd x28, (a2), 1` (post-index) or `st.32.pre.gd d0, -4(a7)!` (pre-index), as AArch64 writes them.
- **Gating.**
  - In m68k mode folding is on unless `--no-fold 1`.  With `--no-fold 1`,
    Dhrystone's cycles are identical to the pre-S7 binary.
  - In uisa mode it is off unless `--fold-uisa 1` (crack_mode bit 14, the
    decoders' `fold`).  The core logic is inert without a folded uop, so
    uisa mode is cycle-identical to the baseline.
  - With `--fold-uisa 1` and `--crack`, a folded store is never cracked, and the ISS (`uisa_iss.hh would_be_flow`) knows it is not a flow.
- **New simulation checks.**
  - `BWB CHECK`: a folded uop retires only after its base was written, and
    never folds into a load of its own base.
  - `[RF-BANK]` for the new port; `[FREEQ]` for pushes 2/3.
  - The `[RDAGREE]` / `[VALCHK]` reader checks know the base write.
  - `run_m68k.py` now fails a test on `[FREEQ]`, `[DBLALLOC]`, `[DBLFREE]`,
    `[RF-BANK]` or `BWB CHECK` (none occurs in any earlier log).
  - New `[MIX]` line: the per-cycle alloc / retire mix and the folded uops
    retired.

### Results

All results are from the final `ooo_core` (md5 6a22a4d9), except the mutants
(below).

- **Dhrystone** (checked, every instruction against the 68040; pre = the
  pre-S7 binary, md5 52030521…; S7 = this binary with folding on).
  - `--no-fold 1` gives exactly the pre-S7 cycles, uops and ALU cycles on
    both images.
  - `[MIX]` counts every clocked cycle of the run, including the end-of-run
    cache flush that `total_cycle` leaves out.  Its "before" is
    `--no-fold 1`.

  | | 1100 runs pre | 1100 runs S7 | 100 runs pre | 100 runs S7 |
  |---|---|---|---|---|
  | cycles (`total_cycle`) | 893,870 | 809,692 (-9.4%) | 168,722 | 160,546 (-4.8%) |
  | 68k IPC (534,904 / 88,863 insns) | 0.598 | 0.661 | 0.527 | 0.554 |
  | uops retired | 1,024,836 | 843,409 (-17.7%) | 152,772 | 131,347 (-14.0%) |
  | uops / 68k insn | 1.92 | 1.58 | 1.72 | 1.48 |
  | folded uops retired | 0 | 181,427 | 0 | 21,425 |
  | cycles the int queue dispatches | 736,609 | 553,872 (-24.8%) | 115,539 | 93,805 (-18.8%) |
  | cycles the mem queue dispatches | 313,129 | 315,381 | 42,115 | 42,366 |
  | `[MIX]` cycles allocating 0/1/2 | 321,279 / 259,128 / 397,229 | 334,670 / 243,353 / 315,435 | 152,190 / 42,095 / 58,203 | 156,580 / 38,324 / 49,408 |
  | `[MIX]` cycles retiring 0/1/2 | 400,605 / 129,226 / 447,805 | 395,178 / 153,151 / 345,129 | 163,499 / 25,206 / 63,783 | 164,072 / 29,133 / 51,107 |

  - Every uop removed is a folded base update: 181,427 fewer uops retired,
    181,427 folded uops retired.
  - The fold is post-only on Dhrystone: 191,874 post, 0 pre at decode.
  - The ALU pipe's busy cycles fell by a quarter, but cycles fell by 9.4%.
    The ROB was full in 148k cycles, and the mem pipe now dispatches in 39%
    of cycles and is blocked by a store in 156k.  The next limits are the
    single memory pipe and the head waiting for whole instructions, not the
    ALU.
- **Random and directed m68k** (seeds 70000-79999, x 20000 each; all
  clean, no `[FREEQ]` / `[DBLALLOC]` / `[RF-BANK]` / `[RDAGREE]` /
  `[VALCHK]` / `BWB CHECK` line in any log; "folded" = folded uops retired):

  | Campaign | Runs | 68k instructions checked | folded |
  |---|---|---|---|
  | directed (62, with `fe68k_unit`) + straight 71000-71063 | 126 | 2,389,461 (seeds) | 286,729 |
  | `--cf` 72000-72063 | 64 | 1,281,961 | 301,468 |
  | `--s5` 73000-73015 | 16 | 379,290 | 83,847 |
  | `--xflush-every 97` straight 74000-74015 | 16 | 595,843 | 71,228 |
  | `--xflush-every 97 --cf` 75000-75015 | 16 | 320,803 | 75,683 |
  | `--irq-every 5 --irq-level 0` straight 76000-76031 | 32 | 1,622,213 | 143,512 |
  | `--irq-every 5 --irq-level 0 --cf` 77000-77031 | 32 | 856,917 | 150,554 |
  | `--xflush-every 97 --irq-every 11 --irq-level 0` 78000-78015 | 16 | 729,221 | 71,742 |

  Decode folded both kinds in the random programs.  For example, the
  straight seeds 71000-71063 folded 3.5M post and 2.7M pre at decode,
  wrong paths and restarts included.
- **uisa mode.**
  - Default (fold off): 157/157 at `--crack 0`, 15 and 47.  Every
    `total_cycle` (156 per mode; `long_flow_len9` ends at its checker) is
    identical to `ooo_core.pre_s7`.
  - `--fold-uisa 1`: 157/157 at `--crack 0`, 15 and 47, with no debug-check
    line.  13 / 14 / 14 tests' cycles change (those with writeback stores).
  - `icq_flow_unc_wb` and `icq_flow_de_off` test the writeback store's
    uncached-in-a-flow trap.  They now pin `--fold-uisa` off: folded, the
    store is not a flow.
  - `~/code/uisa` is unchanged, so its `make test` was not rerun.
- **Mutants.**  They were built from the sources before the last two fixes
  above, which touch only `top.cc` / `uisa_iss.hh` options, not the RTL or
  the m68k path.  Each was built in its own scratch copy, with the same test
  set as the unmutated copy (md5 aa62269a), which passes all of it.  The
  test set: the 62 directed tests + 8 straight seeds, 8 `--cf` seeds and 8
  straight seeds at `--xflush-every 97`, all x 3000; plus Dhrystone 100.

  | Mutant | Caught by |
  |---|---|
  | base committed by a non-retiring head: the head's bdst enters the retire RAT once it is complete, faulting or still waiting for its flow | `[DBLALLOC]` in 1 directed test (`exc_zero_div`, a faulting instruction) and 8/8 + 8/8 + 8/8 seeds; Dhrystone (`[DBLALLOC]`) |
  | pre / post swapped: a folded `.post` store accesses at rs1 + imm | M68K MISMATCH in 2 directed tests (`ea_modes`, `long_flows`) and 8/8 + 8/8 + 8/8 seeds; Dhrystone (CCR) |
  | slot 2's base update dropped from the retire RAT | `[FREEQ]` double free in 11 directed tests and 8/8 + 8/8 + 8/8 seeds; Dhrystone MISMATCH (d0) |
  | dependents woken before the base is written (bdst never marked in flight) | M68K MISMATCH / memory compare in 11 directed tests and 8/8 + 8/8 + 8/8 seeds; Dhrystone (CCR) |
  | front end folds into a load of its own base (rd == b) | `BWB CHECK` in 4 directed tests (`idx_full`, `movem_forms`, `long_idx`, `pd_incomplete`) 0/8 straight, 0/8 `--cf` and 2/8 xflush seeds; Dhrystone passes.  Architecturally silent here: the affected registers are flow temps rewritten before use |

  A first version of the early-wakeup mutant (wakeup at the pick) did not
  build: Verilator found the combinational loop through the pick.
- **Bugs found.**  None in the existing RTL.  Two were mine, before the
  campaigns:
  - exec.sv's `[RDAGREE]` reader check did not recycle a bdst register, a
    false positive on the first Dhrystone run;
  - `--fold-uisa` / `--no-fold` were first boolean switches.
    `uisa_tests/run_tests.py --args` assumes every option takes a value, so
    `--args "--fold-uisa --crack 15"` paired them wrongly.  Both now take a
    value.
  - with fold on, the ISS still called a writeback store a flow
    (`would_be_flow`) and predicted the uncached-in-a-flow stop the RTL no
    longer takes.  `uisa_iss.hh` now has `fold`.

### Open problems

- **Hardware cost, not modelled for timing:** the ALU bank of the int PRF
  is now 2W; the rename RAT gains 2 read and 2 write ports; the retire RAT
  4 write ports; the free list 4 pushes; and there is a third wakeup /
  bypass tag on every scheduler entry.  A real design could arbitrate the
  base write into the ALU port (it is free in the cycles the ALU does not
  write), at the price of a stall path.
- **No fold across ICQ instructions.**  The `addi a1, a1, 1` of an
  `addq.l #1,a1` before `move.b (a1),d0` stays an ALU uop.  So do updates
  whose access is not adjacent, and millicode's `ld` + `addi` pairs (each
  is its own ICQ instruction).
- **The new limits on Dhrystone** are the single memory pipe and whole-
  instruction commit (`w_flow_wait`), not the ALU.
- `formal/formal_rf*.sv` instantiate `rf4r2w` without the new port, and
  were already without rdptr4.  They were not updated or run.
- The 68k `move.x Dn,(An)+` is now a one-uop instruction, so an uncached
  guest store there no longer takes the GFAULT_FLOW trap.  No test maps
  such a store uncached.

## Status: S8, a second simple ALU pipe (2026-11-18)

**Why.**  The one integer ALU pipe (exec.sv: a 4-of-8-entry matrix
scheduler, oldest ready first) had two or more ready entries in 48% of
Dhrystone-1100 cycles with `--no-fold 1` and 26% with S7 folding.  S8 adds
ALU1, a pipe for simple single-cycle ops, behind `ENABLE_ALU1` in machine.vh
(on; `+define+DISABLE_ALU1` or commenting the line turns it off).  The
question for the owner: is S7 folding still worth its cost once ALU1 exists?

### What ALU1 executes

From the uop mix at the pick (Dhrystone 1100, fold on), the *second-oldest*
ready entry in the cycles with two or more was: `addi` 40%, guest `mov.32`
(full32) 30%, guest `cmp.8` 11%, `add` 5%, guest `mov.8` merge 5%, `jal` 4%,
`gjr` 3%, `cmp.32` 1%, `lsl.32` (writes X) 1%; the rest under 1%.  ALU1 takes
(exec.sv `alu1_ok`, decided once, when a uop enters the scheduler, into a
per-entry bit `r_alu_sched_simple`):
- `U_ALU`: add addi sub and(i) or(i) xor(i) andn orn sll(i) srl(i) sra(i)
  slt(i) sltu(i) sext8/16 zext8/16 mrg8/16 lui.  Not the bitfield ops,
  clz/ctz/cpop, min/max, rotates, czero, shNadd or auipc.
- `U_GOP` in a guest form: add sub neg cmp and or eor not mov (8/16/32)
  and ext.w ext.l extb.l.
- and only uops that read no flag (NZVC, X, u), write no X or u, and use
  no Y/HILO, FCR, srcC or FP source, are not `oldest_first`, serializing or
  `must_restart`.  So: no branch, no fault, no multiply / divide / CSR /
  probe, no base flag op (rdccr wrccr sel s).

**Flags.**  ALU1 writes NZVC.  Without it ALU1 would get `addi`/`add` only
(45% of the candidates); `mov`/`cmp` with NZVC are the other 46%.  NZVC is a
16 x 4-bit flop file (`r_icc_prf`), so the second write port is cheap, and
the scheduler's NZVC wakeup grows by one 4-bit tag compare per entry.  ALU1
does not write X: the X writers in the mix (add/sub with flags, lsl) are 2%
of candidates, and X would cost a second X write port and wakeup tag.  ALU1
reads no flag: no flag read port, and a NZVC or X reader (branches, addx,
shifts) stays on ALU0.  The guest ops it takes are the generated
`uisa_gop_pkg` functions of those families alone, called with the flag
inputs at 0 (the families pass no input flag to NZVC or the result when the
variant reads none, which `flags_src_valid` says).

**Branches: no.**  `jal`/`gjr` are 7% of the candidates, and a branch needs
the mispredict / restart path on a completion port.  Not justified.

### The pick (exec.sv, after the age matrix)

- ALU0's pick is unchanged: the oldest ready entry
  (`w_alu_sched_oldest_ready`, one-hot, then its find-first).
- ALU1's candidates are the ready simple entries minus ALU0's one-hot
  pick: `t_alu1_cand = t_alu_entry_rdy & r_alu_sched_simple &
  ~w_alu_sched_oldest_ready`.  It takes the oldest of them through the same
  age matrix (`t_alu1_pick`), then its own 4-bit find-first.  ALU1's path is
  one AND-OR level deeper than ALU0's; ALU0's is untouched.
- Both picks leave the scheduler (`t_alu_sel_any`: valid, ready bits, age
  matrix).  The scheduler size is unchanged (`INT_SCHED_ENTRIES` 4,
  `LG_INT_SCHED_ENTRIES` 3, `LG_ROB_ENTRIES` 4).
- Tried and dropped (scratch build, not in the tree): ALU1 takes the oldest
  simple entry and ALU0 the oldest of the rest, which always finds two when
  two are possible.  Dhrystone 1100: 778,894 cycles vs 778,899 (fold) and
  873,988 vs 873,994 (no fold).  It moves ALU0's pick behind ALU1's, for
  nothing.

### Register file, wakeup, bypass

- **Reads:** two more read ports on `rf4r2w` (`rdptr5`/`rdptr6` ->
  `rd5`/`rd6`, both banks), addressed by ALU1's picked uop.
- **Write: shared with S7's port 2.**  The ALU bank's second write port
  (`wr2`) carries either the AGU's folded base update or ALU1's result.  The
  base update wins: when the LSU issues a folded uop this cycle
  (`w_bwb_next`, the LSU's one-hot oldest-ready vector AND its entries'
  `bdst_valid`, before its find-first), an ALU1 pick that writes a register
  is held: it stays in the scheduler and picks again.  A flag-only ALU1 uop
  (`cmp`) is never held.
- **The port-2 bus** (`w_p2_valid/dst/data`) replaces `w_bwb_*` in every
  consumer: the ALU and LSU scheduler wakeups, the alloc-time matches, the
  ALU0 / LSU / ALU1 operand forwards, the in-flight clear, `[VALCHK]`.  So
  ALU1 adds **no register-tag compare** in any scheduler entry.  The
  `bwb_rob_*` checker report still takes the base update alone.
- **Why share:** the conflict rate is low: 7,899 holds against 85,612 ALU1
  issues (Dhrystone 1100, fold; 8%), and none with `--no-fold 1`.  A hold costs at most a cycle of one uop: the bound
  is 7,899 cycles = 1.0% of 778,899.  The scheme-B experiment above had 6.5x
  the holds (51,003) and the same cycle count, so the real cost is far
  below the bound.  A third ALU-bank write port would have cost another
  write port on the RF and a fourth tag compare on every scheduler entry
  (ALU, LSU, alloc) and every operand forward.
- **Timing:** picked in T-1 (RF read, forward captures `r_fwd1_*` from
  ALU0's result, the load, port 2), executes in T (`r_start_alu1`,
  `alu1_uop`), writes port 2 and NZVC in T, completes in the ROB at T+1.  A
  dependent picks in T and runs in T+1 on either pipe: back to back.

### Interface changes

- `machine.vh`: `ENABLE_ALU1` (and `DISABLE_ALU1`).
- `rf4r2w.sv`: `rdptr5`, `rdptr6`, `rd5`, `rd6` (under `ENABLE_ALU1`).
- `exec.sv`: outputs `complete_bundle_3` / `complete_valid_3`: ALU1's
  completion (never faulted, no branch, `restart_pc` = npc, the result as
  data for the checker).
- `core.sv`: a third completion port: `r_rob_complete`, the ROB result
  fields (as port 1's), `r_rob_inflight`, the drain mask `t_clr_mask`,
  `t_any_complete`.  `exec.sv` clears `r_uq_wait` for ALU1's uop.
- Pipetrace: an ALU1 execution is event `T` (ALU0's is `S`).
- New `[ALU]` line at the end of a run: ALU0 / ALU1 / both issue cycles,
  ALU1's NZVC writes, ALU1 picks held for a base write, and cycles with >= 2
  ready entries (the one-ALU build prints ALU0's and the last).

### New simulation checks (all `$stop`)

- `[ALU1SEL]` both pipes take one entry; `[ALU1PORT]` the base update and
  ALU1 on port 2 in one cycle; `[ALU1ICC]` both write one NZVC version;
  `[ALU1CMPL]` (core.sv) an entry completes on port 3 and another port.
- `[ALU1CHK]` ALU1's result and NZVC against the full ALU: `uisa_alu`
  for `U_ALU`, the generated `uisa_gop_alu` for guest ops, with the flag
  inputs at 0 and at 1 (so the op does not depend on the flags ALU1 does
  not read), and no trap.
- `[VALCHK]` covers ALU1's srcA and srcB, `[RDAGREE]` ALU1's srcA (and
  that ALU0 and ALU1 agree when they read one register in one cycle);
  `[STALEEXEC]` covers ALU1.
- `run_m68k.py` fails a test on `[VALCHK]`, `[RDAGREE]` or any `[ALU1*]`.

### Results

Dhrystone, checked, every instruction against the 68040 (68k instructions:
534,904 for 1100 runs, 88,863 for 100).  Off = ENABLE_ALU1 off (identical to
the S7 binary ooo_core.pre_s8 on all four); on = this binary.  "Held" =
ALU1 picks held for a base update on the shared write port: the only
write-port conflict there is.

| 1100 runs | fold, ALU1 off | fold, ALU1 on | no-fold, ALU1 off | no-fold, ALU1 on |
|---|---|---|---|---|
| cycles (`total_cycle`) | 809,692 | 778,899 (-3.8%) | 893,870 | 873,994 (-2.2%) |
| 68k IPC | 0.661 | 0.687 | 0.598 | 0.612 |
| uops retired | 843,409 | 843,409 | 1,024,836 | 1,024,836 |
| ALU0 issue cycles | 545,574 | 461,269 | 729,408 | 629,755 |
| ALU1 issue cycles | - | 85,612 | - | 97,639 |
| ALU1 NZVC writes | - | 71,775 | - | 43,018 |
| port-2 conflicts (held) | - | 7,899 | - | 0 |
| cycles with >= 2 ready | 219,688 | 104,772 | 441,704 | 104,412 |

| 100 runs | fold, ALU1 off | fold, ALU1 on | no-fold, ALU1 off | no-fold, ALU1 on |
|---|---|---|---|---|
| cycles (`total_cycle`) | 160,546 | 155,755 (-3.0%) | 168,722 | 164,847 (-2.3%) |
| 68k IPC | 0.554 | 0.571 | 0.527 | 0.539 |
| uops retired | 131,347 | 131,347 | 152,772 | 152,772 |
| ALU0 issue cycles | 92,509 | 79,206 | 114,340 | 101,689 |
| ALU1 issue cycles | - | 13,609 | - | 12,635 |
| ALU1 NZVC writes | - | 10,775 | - | 6,018 |
| port-2 conflicts (held) | - | 899 | - | 0 |
| cycles with >= 2 ready | 47,658 | 16,767 | 56,672 | 13,406 |

**Is S7 folding still worth it?  Yes.**  With ALU1, folding takes 1100 runs
from 873,994 to 778,899 cycles (-10.9%; it was -9.4% without ALU1), and
100 runs -5.5% (was -4.9%).  ALU1 alone (no fold, 873,994) recovers less than
a quarter of what folding alone does (809,692).  Folding removes uops
(-17.7% retired), which also frees ROB, scheduler and retire slots; ALU1
only adds issue bandwidth, and after S7 the integer issue is no longer the
limit (S7: the single memory pipe and whole-instruction commit are).  The
two compose: ALU1 gains more with folding on (-3.8%) than off (-2.2%),
because folding moves the base updates off the ALU and leaves the
flag-writing `mov`/`cmp` that ALU1 takes.

### Hardware added (estimate; no synthesis was run)

- **Scheduler (4 usable entries):** one flop per entry (`simple`), the
  `alu1_ok` decode on the two uop-queue pop paths (op class, uisa op set,
  guest family/size, a dozen valid bits); the ALU1 pick: per entry a 4-bit
  AND-NOT-OR over the age-matrix row (as ALU0's), one 4-bit find-first, a
  4:1 mux of the uop fields ALU1 uses; the union `t_alu_sel_any` into valid,
  ready and matrix updates; one 4-bit NZVC tag compare per entry and per
  alloc path (uq, uq2).  No register-tag compare.  The hold: an AND-OR of
  the LSU's one-hot oldest-ready vector with 6 `bdst_valid` bits, into the
  ALU1 select (a path from the LSU's pick to the int scheduler's flop
  enables).
- **PRF:** two more read ports on both banks (a 5R -> 7R register file;
  on the FPGA's replicated LUT RAM about two more copies of each bank), and
  a 2:1 mux (9-bit tag + 32-bit data) in front of the shared write port 2.
- **Operand capture:** 6 tag compares (srcA/srcB x ALU0 result, load,
  port 2), two 32-bit forward-data registers and two 2:1 operand muxes.
- **ALU1 datapath:** a 32-bit adder/subtracter (add sub cmp neg slt),
  logic, a 32-bit barrel shifter (the uisa shifts), sign/zero extend and
  merge, lui; NZVC for 8/16/32-bit results; the guest form's merge /
  zero-fill mux.
- **Flags:** a second write port on the 16 x 4 NZVC file and its in-flight
  vector.
- **ROB:** a third completion port (complete bit, result, `restart_pc` and a
  few flags into the banked entry; one more decoded clear on
  `r_rob_inflight` and the uop-queue wait vector).

### Verification (final binary, ooo_core md5 e8f0a9f6)

- uisa (`run_tests.py -j 8`): 157/157 plain, `--crack 15`, `--crack 47`,
  no debug-check line.  With ENABLE_ALU1 off: every comparable
  `total_cycle` (156 per mode) identical to ooo_core.pre_s8 in all three
  modes, 157/157 each.  With ALU1 on, 38/39/39 tests change cycles; the
  suite's total falls 0.42% (ALU1 issued 47,579 uops in the plain run).
- m68k (seeds 90000-90963, x 20000): all clean; `run_m68k.py` now fails a test on any
  `[VALCHK]` / `[RDAGREE]` / `[ALU1*]` line as well as S7's checks.

  | Campaign | Runs | 68k instructions checked |
  |---|---|---|
  | directed (62, with `fe68k_unit`) + straight 90000-90063 | 126 | 2,466,902 |
  | `--cf` 90100-90163 | 64 | 1,282,578 |
  | `--s5` 90200-90215 | 16 | 379,600 |
  | `--xflush-every 97` straight 90300-90315 | 16 | 596,307 |
  | `--xflush-every 97 --cf` 90400-90415 | 16 | 320,602 |
  | `--irq-every 5 --irq-level 0` straight 90500-90531 | 32 | 1,621,232 |
  | `--irq-every 5 --irq-level 0 --cf` 90600-90631 | 32 | 855,343 |
  | `--xflush-every 97 --irq-every 11 --irq-level 0` 90700-90715 | 16 | 726,659 |
  | `--no-fold 1` straight 90800-90863 | 64 | 2,393,389 |
  | `--no-fold 1 --cf` 90900-90963 | 64 | 1,281,836 |
- Dhrystone 100 and 1100 run to M68K END with no mismatch in all four
  configurations, no debug-check line.

### Mutants

Each built in its own scratch copy (`s8alu/mkvar.sh`, `mutate.py`), run on
the 62 directed tests + 8 straight seeds, 8 `--cf` seeds and 8 straight
seeds at `--xflush-every 97` (all x 3000, seeds 99900-99928), and
Dhrystone 100.  Columns: directed tests failed (of 62), straight, `--cf`,
xflush seeds failed (of 8 each), Dhrystone.

| Mutant | Caught by |
|---|---|
| ALU1 writes V and C swapped (`a1_flags`) | `[ALU1CHK]` in 2 directed tests (`rts_corrupt`, `jtab`), 7/8 straight, 7/8 `--cf`, 4/8 xflush; Dhrystone.  With `[ALU1CHK]` off (`a1_flags_nochk`): M68K MISMATCH (CCR, after a `cmp`) in 0 directed, 7/8 straight, 4/8 `--cf`, 4/8 xflush, Dhrystone |
| scheduler entries not woken by ALU1's NZVC write (`a1_nowake_icc`) | "no retire" hang in 0 directed, 8/8 straight, 8/8 `--cf`, 7/8 xflush; Dhrystone (no retire) |
| ALU1's candidates include ALU0's pick: both pipes take one entry (`a1_same_entry`) | `[ALU1SEL]` in 61 directed, 8/8, 8/8, 8/8, Dhrystone.  With `[ALU1SEL]` off: `[ALU1ICC]` in the same tests, `[ALU1CMPL]` on Dhrystone |
| no hold for the base update: ALU1's write and wakeup lost on port 2 (`a1_port_drop`) | `[ALU1PORT]` in 9 directed, 8/8, 8/8, 8/8, Dhrystone |
| ALU1's operand capture misses port 2 (`a1_nofwd_p2`) | `[VALCHK]` in 10 directed, 8/8, 8/8, 8/8, Dhrystone |
| ALU1 takes X writers (`a1_takes_x`: X never written) | M68K MISMATCH (CCR X) in 5 directed, 8/8, 8/8, 8/8, Dhrystone |

### Bugs found

None in the existing RTL.  Mine: the first scheme-B build was a Verilator
UNOPTFLAT loop (the union of the two picks computed in the same block as
ALU1's pick), an experiment only.

### Open problems

- **Not modelled for timing.**  ALU1's pick is one matrix level deeper than
  ALU0's, and the hold adds a path from the LSU's oldest-ready vector into
  the int scheduler's flop enables.  If that path is a problem, the hold can
  be made conservative from registered state, or the LSU's folded issue
  held instead.
- ALU1 writes no X, so `add`/`sub`/`neg` with flags (2% of the candidates)
  and the shifts stay on ALU0.  Reading flags (branches, addx) would need a
  flag read port and, for branches, the restart path.
- The int scheduler's `r_wb_bitvec[1]` gate (a multiply / divide owns
  port 1 next cycle) also blocks an entry ALU1 could run.  Rare here.
- `r_prf_zero` (MIPS movn/movz, the FP queue's srcC) is not updated by
  port 2: S7's base update did not update it either.  uisa never reads it.
- After S8 the integer issue is far from the limit on Dhrystone (cycles
  with >= 2 ready entries fell from 26% to 13%); the memory pipe and
  whole-instruction commit are.


## Fault flows and the zero-divide assist (2026-11-19)

**Illegal encodings are flows.** The uisa decoder (`tools/m68kdec.py`) now
rejects every encoding the 68040 does not define, including an operation
with an addressing mode outside its category (10,027 opwords). Each of them
decodes as ILLEGAL and matches no other form. In `spec/flows.yaml`, ILLEGAL
(the `4AFC` instruction too), LINE-A and the unclaimed line-F opwords are
one-uop flows: `gfault 4`, `gfault 10` and `gfault 11`.
`decode_exc_vector` (`fe68k_scope.hh`) raises a flow that is a single
`gfault k` at decode, with the table's vector. Its older cases (K_ILLEGAL,
the BTST Dn,#imm exception, MOVEM's illegal modes) match nothing in current
tables. q800sim's line-4 fallback applied an `(An)+` / `-(An)` before
raising illegal; it now raises first, as a 68040 does.

**The assist waits for its restart.** The front end used to spend the
zero-divide assist on the next decode at the trapped pc. The trap reaches
the model a cycle after ARCH_FAULT, and the restart (WRITE_EPC) comes later
still. In a tight loop, fetch could decode the next iteration's copy of the
divide in between. That copy took the assist, the restart discarded it, and
the re-decode ran the PLA flow, which trapped again forever (`--cf` seed
60223). `assist_armed` (`fe68k.cc`) now applies the assist only to the
decode after the restart at `assist_pc`.

Verified on binary 07d336d0:
- uisa 157/157;
- directed + 64: 126/126;
- `--cf`: 128/128;
- `--s5`: 16/16;
- xflush: 16/16, and 32/32 with `--cf`;
- interrupts: 32/32, and 32/32 with `--cf`;
- xflush + interrupts: 16/16;
- `--no-fold 1 --cf`: 32/32;
- Dhrystone cycle-identical (155,755 / 778,899);
- 1,128 assists in the `--cf` runs.

## Milestone 2: a Linux boot on the RTL (plan, 2026-11-19)

The target is the Debian image that boots on q800sim, and on q800sim's
`--engine uisa` with 0 mismatches over 5.64B checked instructions
(`root=/dev/sda5 console=ttyS0`, `guest/scripts/login.script`).
`ooo_core --m68k` runs about 83k 68k instructions/s (Dhrystone: 120k
cycles/s), so a whole boot is 19-45 h. Bring-up therefore runs from
q800sim checkpoints taken late in boot: windows of 20-150M instructions
(minutes to an hour). The lockstep checker is the correctness argument; the
RTL takes interrupts at other boundaries than q800sim, so the two runs
diverge and cannot be compared at the end.

### The 68040 MMU (W slices)

The reference is q800sim's `mmu_translate` (cpu.cc): TTRs first (TT0 wins),
then TC.E, then the three-level tables (4K and 8K pages, indirect page
descriptors, accumulated WP, U on every level, M on the page for a write,
MMUSR with no T bit). Every fault restarts the instruction; memory already
written stays written.

| Slice | Content | Done when |
|---|---|---|
| W1 | Checker plumbing, no RTL: `m68k_ref::translate`, a walk-write path into sm1, TC/TTR/MMUSR/URP/SRP in the compare, DPIs to mirror walker U/M writes and check ATC fills | existing tests stay clean |
| W2 | exec.sv exports TC/URP/SRP/TTRs and an ATC flush pulse on their writes; decode_uisa.sv decodes `tlbflush` (serializing) | directed PFLUSH test with TC.E = 0; uisa_tests |
| W3 | `mmu040.sv`: the 68040 walker on `GNT_MMU` (the SRMMU is idle in m68k mode); l2.sv's `pte_set` learns descriptor kinds (never OR into an indirect pointer); probes of walked addresses move to the mem pipe | a uisa_test builds 4K/8K/indirect/WP/S tables and probes; MMUSR equals `mmu_translate`'s |
| W4 | A guest D-ATC (forked from tlb.sv, ~16 entries, {S, VA[31:12]}) in the l1d's port-2 slot; exec.sv raises a translate request instead of the `GFAULT_WALK` stop; CM from the entry; U/M set by the walker (M speculatively in the first cut, mirrored to the checker) | directed tests with remapped, 8K, indirect and TTR-overlapped pages; generator seeds under an identity-mapped TC.E prologue |
| W5 | The access-fault assist: an ATC/WP fault at the ROB head writes the fault CSRs (0x41-0x50) and enters `exception` with vector 2 (format 7) at the 68k pc, as the zero-divide assist does; the last non-millicode pc for faults inside routines | invalid, WP and S-only faults from PLA flows, MOVEM long flows, millicode; a handler that maps the page and RTEs |
| W6 | The I side: the C++ front end owns an ITLB (ITT match itself), walks through a fe port to the shared walker, fetches by PA (the C++ L1I re-tagged by PA); a fetch fault becomes one fault uop at the faulting instruction | code in remapped pages; faults on an opword and on an extension word across a page |

### The Quadra 800 board (B slices)

q800sim's `q800_t` uses the CPU only for its instruction count (the time
base) and pc, so `top.cc` hosts it as it hosted sun4m_t, behind an opaque
`m68k_board.{hh,cc}` built with Q8_FLAGS (q800sim's `esp_t`, `escc_t` and
`scsi_dev_t` collide with ss10sim's). Device reads are replayed to the
checker, device writes compared, as the sun4m board did.

| Slice | Content | Done when |
|---|---|---|
| B1 | `m68k_board` wrapper, Makefile objects and renames, stub `net_t`; `--q800 --kernel --initrd --append` (`load_linux` into the checker's memory, copied into the RTL's) | a bare-metal image reads the bootinfo records |
| B2 | The memory map in the memory port (RAM, VRAM to the image; the I/O window, DAFB, NuBus to the device path; the testdev at 0x50f00000 off in board mode); the reference's replay bus | bare-metal VIA reads under a DTT; an injected replay skip is caught |
| B3 | SCC to stdout; the console script (from q800sim main.cc) keyed on the reference's icnt | polled "hello"; a `send` echoed back |
| B4 | VIA timers and the interrupt glue drive `m68k_ipl`; the checker's interrupt checks relaxed for a level-sensitive source | a VIA1 T1 handler's tick count matches q800sim's |
| B5 | STOP in the core and the idle warp | `stop #0x2000` woken by a VIA tick |
| B6 | SCSI disks (ESP pseudo-DMA: plain loads and stores, no coherence) | a bare-metal READ(10) checksum matches q800sim's |
| B7 | SONIC DMA coherence (`rtl_dma_hook`, `rtl_dma_busy`) | Linux's macsonic probe; an injected skipped snoop is caught |
| B8 | `--q800-restore`: a q800sim checkpoint into the reference, the board and the RTL (preload DPIs for registers and CSRs) | 1M clean instructions from a post-MMU checkpoint |

Also needed before Linux runs far: bus errors (Linux's NuBus probe uses
`hwreg_present`), MOVE16 (the 040 `copy_page`), RESET, and the FPU. The
kernel saves FPU state on context switches and Debian's userland is
hard-float. Decided (2026-11-19): the FPU would be a harness assist (the
reference executing each FPU instruction for the core). **Replaced
(2026-11-20, FP1, below):** 68k FP runs on the core's own double-precision
FPU (`fpu.sv`, the shared divider), through uisa FP ops and millicode. The FP
registers hold doubles; 80-bit values are converted at the memory boundary;
every operation is q800sim's double arithmetic, bit for bit. Extended
precision and the transcendentals are millicode soft-float later (FP2). No
FPSP frames (q800sim takes no FP traps).

Order: W1-W5, B1-B4, B8 (the kernel from a post-MMU checkpoint), MA, FP1,
bus errors, B5, B6, W6, B7, then the checkpoint ladder to `debian login:`.

### Status: W1 and W2 (2026-11-19)

**W1, checker plumbing (no RTL change).**
- `m68k_ref::translate(fc, va, write, probe, mmusr, pa)` wraps q800sim's
  `mmu_translate` (`m68k_ref.cc` includes `cpu_int.hh`).
- `m68k_bus::walk_write` is forwarded from q800sim's `bus_t::walk_write`.
  The reference's U/M descriptor writes land in sm1, and `sparse_bus`
  counts them.
- The reference's MMU was never forced off; it only resets with TC = 0, like
  the core. The comments now say that it is live.
- `m68k_compare` also compares uisa CSRs 0x04-0x0b (TC, ITT0/1, DTT0/1,
  MMUSR, URP, SRP) with `ctl(4..11)` after every 68k instruction.
- DPIs for W3/W4, not called by the RTL yet:
  - `m68k_walk_set(pa, bits)` ORs a walker's U/M bits into sm1.
  - `m68k_atc_fill(va, fc_s, pa, attrs)` checks a fill against a reference
    probe. `attrs` uses the MMUSR's low-bit layout, and M is not compared. A
    mismatch prints a warning and is counted, as in `tlb_fill`.
- A new `M68K MMU:` line counts reference walk writes, mirrors, fills
  (checked and mismatched) and ATC flushes.
- A standalone check of `translate` passed. It built a 3-level 4K table,
  then a probe, a write walk (three walk writes, page U|M set) and an
  invalid VA each gave the expected result.

**W2.**
- exec.sv exports `g_mmu_regs` (TC, URP, SRP, ITT0/1, DTT0/1; machine.vh
  `g_mmu_regs_t`) through core.sv to `core_l1d_l1i` (`w_g_mmu_regs`).
- It also exports `atc_flush` (`atc_flush_t`: valid, how, fc = DFC, va).
  The pulse is registered, so it lands the cycle the written CSR holds its
  new value. It fires for a `tlbflush` and for any write of CSRs 0x04-0x08,
  0x0a or 0x0b (not MMUSR or CACR, as in q800sim's `movec`). Nothing
  consumes it yet.
- `w_csr_wr` is now limited to csrw / csrs / csrc.
- `decode_uisa.sv` is hand-written and decodes through `uisa_uop.sv` (also
  hand-written). Only `uisa_pkg.sv` is generated, and it already had
  `UISA_TLBFLUSH`. `tlbflush` now decodes in `uisa_uop.sv` as a
  serializing `U_CSR` that writes no CSR and no register.
- `rtl_accepts` (`fe68k_mc.hh`) and the ISS's `implemented()`
  (`uisa_iss.hh`) take `tlbflush`. The pflush routine (1350) is therefore
  in the slice, and the generator now draws PFLUSH, which changes the
  programs every seed generates.
- New directed test `mc_mmu`:
  - MOVEC to and from TC, ITT0/1, DTT0/1, URP and SRP, with write masks.
  - Every PFLUSH form under DFC 1 and 5.
  - PTEST through enabled TTRs, with MMUSR compared.
  - TC.E = 0 throughout. 190 instructions, 49 ATC flushes.
- New uisa test `tlbflush.s` covers every imm form and the MMU CSR writes.
- A mutant with the URP write mask at 0xffffff00 was caught by `mc_mmu`
  (`M68K MISMATCH: URP`).

Verified on binary 6b8d2420:
- uisa 158/158 plain, `--crack 15` and `--crack 47`.
- directed (63, with `fe68k_unit`) + straight 91000-91063: 127/127,
  2,252,824 instructions checked.
- `--cf` 91100-91227: 128/128, 2,563,116 instructions checked.
- `--s5`: 16/16.
- xflush: 16/16, and 32/32 with `--cf`.
- interrupts: 32/32, and 32/32 with `--cf`.
- xflush + interrupts: 16/16.
- `--no-fold 1 --cf`: 32/32.
- PFLUSH retired in the straight campaign: 26,555 instructions; 68,552 ATC
  flushes over all runs.
- Dhrystone 1100: 778,899 cycles, unchanged. The 100-run image is not in
  the tree, so it was not rerun.

For W3-W5:
- q800sim's walked MMUSR is `(pg & pmask) | (pg & 0x7e4) | 1`, which has
  no M bit (0x10), though its comment lists M. The RTL's probe must match
  this, because the checker compares MMUSR after every instruction.
- q800sim's PFLUSH flushes everything for every form. The RTL's page and
  non-global forms are finer, which is still safe.

### Status: W3 (2026-11-19)

**The walker (`mmu040.sv`, new).** q800sim's `mmu_translate` table search
for a VA no TTR matches with TC.E set (exec.sv's AGU still resolves the TTR
and TC.E = 0 cases).
- Root from SRP/URP by S, indexed by VA[31:25]; pointer by VA[24:18]; both
  valid if UDT[1] is set.
- Page index VA[17:12] in a table at `& ~0xff` (4K), or VA[17:13] at
  `& ~0x7f` (8K, TC.P).
- PDT 2 (indirect) costs one more read at `desc & ~3`, whose PDT must be 1
  or 3. The indirect descriptor's own W is ignored, as in q800sim.
- WP accumulates over the root, pointer and final page descriptors.
- MMUSR = `(pg & pmask) | (pg & 0x7e4) | 1`, exactly q800sim's: no M, no T,
  and the page's own W, not the accumulated WP. A fault on an invalid
  descriptor gives 0.
- The walker's memory cannot answer with a bus error, so B (0x800) never
  occurs.
- Outputs `rsp_fault` and `rsp_pa` too, for W4.
- One walk at a time. The walker shares the SRMMU's L2 port (`GNT_MMU`,
  source 2) through a mux in `core_l1d_l1i.sv`. A `$stop` fires if both
  walkers ever request at once.

**U / M (`l2.sv` pte_set).** The descriptor kind travels in-band, in bits
1:0 of the entry's bus word in the request's store data (descriptor bits
25:24, never a bit to set). pte_set strips it before ORing.
- 0: SRMMU (ET == 2). Unchanged.
- 1: 040 table descriptor. OR if UDT[1] is set.
- 2: 040 page descriptor, supervisor access. OR if PDT is 1 or 3 (never
  into an indirect pointer), and not when M is requested on a W page.
- 3: as 2, for a user access, and also not on an S page.

The page kinds' S / W gating is needed to match q800sim: it writes no page
U / M for an access that faults on S or WP. The walker asks for no page bits
when the table levels already write-protect a write. The response is the old
line.

Every bit the walker expects the L2 to have set is mirrored with
`m68k_walk_set`. The mirror now writes sm1 in uisa mode too (`g_walk_mem`).

**Walked probes in the mem pipe.**
- With TC.E set, `core.sv` allocates every U_PROBE to the LSU (`is_mem`,
  a mem-pool rd). TC is final at allocation because CSR writes serialize.
  With TC.E clear, probes stay in the ALU as before.
- exec.sv's AGU (`w_mp_*`) finds the TTR match itself.
  - A match is answered as a `MEM_MOV` of the MMUSR. It is held, so its
    response frees the LSU entry.
  - No match is a `gwalk` request (new `mem_req_t` fields `gwalk`,
    `gw_sup`, `gw_write`).
- l1d handles the walk like the SRMMU probe:
  - Speculative: BLK_UNCACHEABLE.
  - At the ROB head: a walk is started (shared `r_walk_busy` / tlb_busy),
    and the probe goes back with BLK_TLB.
  - The replay takes the MMUSR from a single-use result keyed by
    {VA[31:12], S, probe.w}.
- The walk request waits until every retired store has reached the L1D
  (`!lsu_sb.retired_pending`, MQ empty, port 1 idle). The L2 probes the
  L1D's copy of a line out before the walker reads it.
- A result from a walk that was outstanding across a restart is dropped.
- u (.us / .ua) is written from the mem response through a second u write
  port (`w_mwb_u*`: PRF write, ALU-scheduler wakeups, in-flight clear,
  checker DPI). The value is computed from the probe's LSU entry, which is
  still held then.
- `t_mem_kill` no longer applies to .ua probes.
- Probes never walk in the ALU now. `w_pr_walk`'s stop remains as a safety
  net.

**Checker.**
- `m68k_ref::walk` runs q800sim's `mmu_translate` on any bus with the given
  TC / URP / SRP and no TTRs.
- The uisa ISS computes walked probes with it (`uisa_iss::walk_probe`,
  defined in top.cc).
- New test-only option `--walk-um 1`. W3 has no non-probe walk, so this
  makes the U / M path testable: every walked probe sets U / M as an
  access's walk would.
  - In the RTL, through `mmu040.sv`'s `r_um`.
  - In the checker: the uisa ISS in uisa mode; in `--m68k` mode, a
    reference walk at `m68k_walk_done`.
  - The mirror then only counts, so the halt-time memory compare checks the
    L2's writes against q800sim's.
- The M68K MMU line now also counts walks. `[WALK040]` prints walker
  statistics.

**Tests.**
- uisa: `mmu_walk4k.s`, `mmu_walk8k.s`, `mmu_walk_dyn.s` (tables written
  through DTT0 and `.h` stores and probed at once) and `mmu_walk_um.s`
  (`--walk-um`, descriptors read back).
- `u_probe_walk.s` now expects the walk: an invalid root, MMUSR 0, u = 0.
  Before W3 it ended at the walk stop.
- m68k directed: `mc_mmu_walk` (PTESTR/W under DFC 1, 2, 5 and 6; 4K and
  8K pages; descriptors rewritten just before a PTEST; 172 walks) and
  `mc_mmu_walk_um` (the same under `--walk-um`, with descriptor read-back;
  35 U / M writes).

Verified on binary 5efa00ae:
- uisa 162/162 plain, `--crack 15` and `--crack 47`.
- directed (65, with `fe68k_unit`) + straight 92000-92063: 128 of 129
  pass, 2,289,998 instructions checked. The one failure was seed 92047,
  where `m68k_gen` itself crashed (SIGBUS in `run_handler`, an exception
  frame stacked outside memory), so no RTL run happened. The generator now
  rejects such an exception, and seed 92047 passes. Replacement seed 92064
  is clean too.
- `--cf` 92100-92227: 128/128, 2,563,894 instructions checked.
- `--s5` 92300-92315: 16/16.
- xflush 97: 16/16, and 32/32 with `--cf`.
- irq every 5, level 0: 32/32, and 32/32 with `--cf`.
- xflush 97 + irq 11: 16/16.
- `--no-fold 1 --cf` 92900-92931: 32/32.
- Dhrystone 1100: 778,899 cycles, unchanged.

Mutants, each caught:
- pte_set ORs into an indirect descriptor: `mmu_walk_um` (register
  mismatch on the read-back), and `mc_mmu_walk_um` (MMUSR mismatch: the
  OR redirects the pointer).
- The walker does not accumulate WP over the table levels: both `_um`
  tests (M set under a W pointer).
- The walk does not wait for retired stores: `mmu_walk_dyn` (a stale page
  descriptor). `mc_mmu_walk` does not catch this one.

For W4 / W5:
- Today a walk starts only at the ROB head, after a store drain. A D-ATC
  fill walk for speculative loads needs the drain rule (retired stores
  only) but not the ROB-head rule.
- U writes from speculative walks are allowed by the mirror. M should stay
  at the head (or be mirrored).
- The single-use probe result (`r_gprb_*`) is a stand-in. The spec says
  probes load the ATC; q800sim's do not, and the RTL's do not either.
- Under TC.E, every probe (TTR hits too) is now a mem-pipe round trip.
  This matters for probe-guarded millicode once the kernel runs with
  TC.E = 1.
- Because the MMUSR's W is the page's own, `probe.w` reports ok under a
  write-protecting pointer while the write itself faults. This is spec
  (and q800sim) behaviour. W5's access-fault assist must expect WP faults
  after a successful guard probe.
- No bus-error walks (MMUSR B, 0x800): needed if tables can ever sit
  outside RAM.

### Status: W4 (2026-11-19)

**The D-ATC (`atc040.sv`, new).** Forked from `tlb.sv`: 16 entries
(`N_GATC_ENTRIES`), fully associative, outputs registered (they line up
with the l1d's `r_req2`, as the dtlb's do), round-robin replacement.
- Tagged {S, VA[31:12]}. An entry maps one 4K granule: an 8K page fills
  one entry per 4K half that is accessed, each with the walker's PA for
  that half. So the ATC has no page-size logic, and VA bit 12 always
  comes from the VA (`mmu040.sv` `rsp_pa`).
- No FC bits beyond S. The tables depend only on S (SRP / URP); program
  space differs only in its TTRs, which exec.sv resolves first.
- Per entry: PA[31:12], CM, W (the WP accumulated over root, pointer and
  page) and M (the page's M after the walk).
- Every `atc_flush` pulse clears it (any PFLUSH form, or a TC / TTR /
  URP / SRP write), as q800sim flushes everything.
- Every fill is checked with `m68k_atc_fill` (W1). attrs are the walked
  MMUSR's low bits, i.e. the page's own W, as the reference's probe.

**exec.sv.** A guest access with TC.E set and no TTR match is no longer
`GFAULT_WALK`. It goes to the l1d with `gxlate` (new `mem_req_t` fields
`gxlate`, `gprog`, `g_in_flow`; `gw_sup` / `gw_write` carry its FC S bit
and is_store). `cached` carries CACR.DE alone; the l1d adds the entry's
CM and makes the `GFAULT_FLOW` check (an uncached page under a flow's
uop) on a hit.

**l1d.sv.**
- The ATC is looked up with the incoming request (`active` =
  `core_mem_req.gxlate`). On a hit, `w_mapped_addr` is the entry's PA and
  `w_req2_cm` its CM. Everything downstream (store buffer PAs,
  forwarding, the colour / VIPT handling, uncached ordering) is the
  SRMMU's mapped path, unchanged.
- A miss, or a store or cas hitting an entry with M = 0 (q800sim's
  access1 re-walks a write whose entry lacks `wok`), makes a fill walk:
  `mmu040.sv` with `req_probe = 0`, sharing `r_walk_busy` / `tlb_busy`
  with the probes and the SRMMU. The access goes back to the LSU
  (BLK_TLB) and hits on its replay.
- A store hitting an entry with W, or a faulted walk, answers with an
  mmu fault: FT_GUEST, level `GFAULT_WP` or `GFAULT_WALK` (invalid, or
  S-only from user). That only stops the core at the ROB head (the
  existing `UISA_TT_GACCESS` / `UISA_TT_GWALK` halts, "trap tt e6 / e7"),
  so a speculative fault never stops a run. 167 wrong-path walks faulted
  in the first 256-seed `--mmu` campaign; none reached the head.
- A fault is kept per LSU slot (`r_gfc_valid[lsu_idx]`, cleared on a
  restart or a flush) and answered to that slot's replay. This replaces
  the SRMMU's one-entry fault cache with its "only the ROB head walks while
  it holds a fault" rule. A non-first uop of a flow is never the head, so
  under that rule it deadlocked behind a wrong-path store's fault
  (`mmu_94000`, `mmucf_94000/1`, before the change).

**When a fill walk may start (decided: the drain rule, and older stores
for non-head accesses).**
- The W3 drain rule, always: every retired store has reached the L1D.
  The drain condition is now also `r_n_inflight == 0` and port 1 back in
  ACTIVE: a store that misses leaves the MQ when its fill goes out and
  writes the line only when the fill returns. No test shows the
  difference (the W3 condition passes everything); it is the safe reading
  and applies to the W3 probes too.
- The drain rule alone is not enough. An older store that has not retired
  may write a descriptor the walk reads (a never-used page remapped by a
  store and used at once, which the 68040 allows without a PFLUSH). So:
  - At the ROB head: walk.
  - A load with an older plain store still in the LSU waits for those
    stores (BLK_SB_CONFLICT on `t_sb_older`, as an uncached load does).
  - A store or cas in that case waits for the head (BLK_UNCACHEABLE).
  - A non-first uop of a flow (`flow_nf`) can wait for neither. It is
    never the head, and its own instruction's older stores commit with
    it. It walks once its instruction is the head one (new
    `core.sv` `head_insn_mask`: the ICQ window's h_in by ROB index; every
    other older store has retired then), and re-issues (BLK_TLB) until
    then.
  - Not covered: an older store of the same instruction to a descriptor
    the walk reads, and an older cas (not a plain store).
- `mc_mmu_xlate` found this hazard: an indexed load (a flow) of a page
  remapped one instruction earlier filled the old mapping.
- U is set by speculative walks, and M by speculative store walks. Both
  are mirrored with `m68k_walk_set`.

**Checker (top.cc).** The mirror keeps the checker's memory in step with
the RTL's. But it also means the reference never makes a U / M write of
its own (`ref_walk_writes` is 0 in every `--mmu` run: the RTL's walks set
the bits first). On its own that would let any U / M write the RTL makes
pass both the memory compare and descriptor read-backs. So
`m68k_walk_done` now checks each fill walk: q800sim's walk for the same
VA, S and write, on the memory before the walk (the mirrored bits taken
out), must make exactly the RTL's U / M writes. A difference prints `M68K
WALK U/M MISMATCH`. The M68K MMU line counts the checks, and
`run_m68k.py` sums the line (`atc_fills`, `atc_bad`, `um_checked`,
`um_bad`, ...).

**Tests.**
- `mc_mmu_xlate` / `mc_mmu_xlate8k` (directed, 4K / 8K pages; code
  fetched through ITT0). They cover:
  - Region 0x00 identity-mapped by a DBF loop, except 0x87000 -> 0x80000:
    read with DTT0 on (the TTR wins) and off. After DTT0 goes off, the
    stack, data and tables run translated.
  - Region 0x40 remapped (VA != PA).
  - An indirect descriptor.
  - A W page and a page under a W pointer, both read only.
  - An S-only page (a supervisor access).
  - Two VAs aliasing one PA.
  - A store-first page, and a store after a load (the M walk).
  - URP and SRP mapping 0x40000000 differently: MOVES under SFC / DFC 1
    against MOVE.L, both orders.
  - MOVEM.L / MOVEM.W and word stores straddling a page boundary into a
    differently mapped page.
  - A 24-page loop, twice (more than the ATC holds).
  - Descriptors rewritten and flushed by every PFLUSH form, then used at
    once.
  - Four never-used pages remapped by a store and used at once, without
    a PFLUSH. The load's address waits for a divide, so it issues as the
    head while the store drains.
  - Every descriptor read back (U / M).
  - 8K: the descriptor's bit 12 is set where the VA's is 0.
  - They make 1236 / 833 instructions and 112 / 105 fills, checked.
- `m68k_gen --mmu` / `run_m68k.py --mmu` (with `--cf` too; runs named
  `mmu_<seed>` / `mmucf_<seed>`):
  - Tables at 0xf0000 in the image map the 1 MB one to one: 4K pages for
    an even seed, 8K (TC.P) for an odd one.
  - Each page gets a random CM 00 / 01, U1 / U0 / G, M preset 1 in 4, and
    1 in 8 is reached through an indirect descriptor.
  - The prologue sets URP = SRP, ITT0 over region 0x00 (the I side stays
    untranslated until W6), then TC.
  - The generator's reference walks the tables (no violation) and writes
    U / M straight into its memory. The `--cf` replay check skips the
    table region.
  - The uisa model's probes take the reference's translation, so PTEST
    stays in the programs.
- Misaligned accesses that cross pages cannot happen on this core. It
  requires natural alignment, as the uisa ISS does, so no single access
  crosses a page. Crossing happens only between the accesses of one
  instruction (MOVEM, the frame's word pairs), which the directed tests
  and the generators cover.

Verified on binary 02333ac3 (seeds 94000+, one campaign at a time, -j 8):
- uisa 162/162 plain, `--crack 15` and `--crack 47`.
- directed (67, with `fe68k_unit`) + straight 94000-94063 x 20000:
  131/131, 2,336,991 instructions checked.
- `--cf` 94100-94227: 128/128, 644,672 instructions checked.
- `--s5` 94300-94315: 16/16.
- xflush 97: 16/16, and 32/32 with `--cf`.
- irq every 5, level 0: 32/32, and 32/32 with `--cf`.
- xflush 97 + irq 11: 16/16.
- `--no-fold 1 --cf` 94900-94931: 32/32.
- `--mmu` 95000-95255 x 5000 (128 4K, 128 8K): 256/256, 2,232,878
  instructions checked. 389,183 walks, 374,429 fills checked (0 bad),
  374,622 U / M walks checked (0 bad), 19,209 ATC flushes, 193 faulted
  (wrong-path) walks, none at the head.
- `--mmu --cf` 95300-95555 x 5000: 256/256, 1,289,755 instructions
  checked. 118,327 walks, 112,289 fills (0 bad), 112,629 U / M checks
  (0 bad), 347 faulted walks, none at the head.
- An earlier `--mmu` campaign (94000-94255, before the last two fixes)
  was also 256/256.
- Dhrystone 1100: 778,899 cycles, unchanged (TC.E = 0: no access is
  `gxlate`).

Mutants, each caught (and reverted):
- The ATC ignores S in the tag: `mc_mmu_xlate` / `8k` (MOVES (a2) under
  SFC 1 reads the SRP page: `M68K MISMATCH: d0`).
- The ATC is not flushed on PFLUSH (only on TC / TTR / URP / SRP writes):
  both (`d4`, the load after the remap and PFLUSH).
- An 8K page takes PA bit 12 from the descriptor, not the VA:
  `mc_mmu_xlate8k` (`M68K ATC FILL MISMATCH ... rtl pa 85000 | reference
  pa 84000`). The 4K test cannot see it.
- The fill walk does not wait for retired stores: both (`ATC FILL
  MISMATCH` on the remapped-before-use pages). This needed the
  remap-before-use part of the test: the PFLUSH part does not catch it,
  presumably because the serializing PFLUSH leaves no retired store
  undrained.
- W3's drain condition (no `r_n_inflight` / ACTIVE terms) is not caught
  by any test (above).

**Follow-up: `mmu_96243` (not an MMU bug).** A spot check on 02333ac3
(`--mmu` 96200-96263) failed one seed: `memory differs in 2 pages, first
at 837 : rtl 10 reference 20`.
- top.cc now lists the differing bytes of the first pages: 0x837 and
  0x8ea63. They are the low byte of an exception frame's vector-offset
  word, on the stack (0x8ea62) and in the handler's copy (HCNT 0x836):
  vector 4 (0x010) in the RTL, vector 8 (0x020) in the reference.
- The instruction is `0x46cd`, MOVE A5,SR, in user state.
  - The uisa flow tables call it illegal in both states (the decoder
    rejects the An mode), so the front end raises vector 4 at decode.
  - q800sim checks the privilege first (`need_super` before the EA check,
    also for MOVE from SR and the other privileged ops with an EA), so it
    raises 8 in user state.
  - Which is right for a 68040 is a uisa / q800sim question; neither tree
    is changed here.
- The generator never compared the reference's vector with the decode-time
  one it computes (`xvec`); it only checked where the handler returns. It
  now rejects a decode-time exception whose vector differs ("a decode-time
  exception with another vector"), in both modes. With that check,
  `mmu_96243` passes (its generator rejected 1 such attempt). Seeds that
  never drew such a case generate the same programs as before.
- It was rare: the program's only decode-time exception the generator
  recorded as vector 8 (176 others came from millicode), and no earlier
  campaign drew one. Nothing about it depends on the MMU.
- Rerun on binary 0d0f5048 (the generator check and the top.cc byte
  list; the RTL is unchanged from 02333ac3):
  - `--mmu` 96200-96263: 64/64.
  - `--mmu` 97000-97255: 256/256, 2,231,853 instructions checked, 389,389
    walks, 374,662 fills, 0 bad fills or U / M checks.
  - `--mmu --cf` 97300-97555: 256/256, 1,289,764 instructions checked,
    0 bad.
  - Directed (67) + straight 97600-97663 x 20000: 131/131.
  - `--cf` 97700-97763: 64/64.
  - The mutant is the check itself: without it seed 96243 fails as
    above.

Deviations from the plan:
- An entry maps a 4K granule, not a page: an 8K page takes two entries
  when both halves are used. The reference's ATC is 4K-granular too.
- M is set speculatively by store walks (mirrored, and checked against
  q800sim's walk), not at the ROB head. A wrong-path store can therefore
  leave M set on a page the program never writes. The checker's memory
  follows (the mirror), so this is only visible to software.
- The fill-walk rule (above) adds the older-store condition to the drain
  rule. The plan said the drain rule alone sufficed; it does not.
- The fault cache is per LSU slot, not the SRMMU's single entry with the
  ROB-head rule.
- Noncachable pages (CM 1x) are not tested. Every 68k load and store the
  PLA cracks is a flow (it sets the flags), and its uncached guest access
  traps (`GFAULT_FLOW`). `--m68k` has no assist for that trap: the run
  halts ("uncached access in a flow"), for the D-ATC's CM exactly as for
  a TTR's. Even `move.l Dn,(An)+` is a flow here.
- The uisa ISS has no data translation: an access with TC.E and no TTR
  match is still `STOP_GWALK` there. The uisa tests that expect that stop
  (`ttr_*`, `u_ldc_walk`) still pass, because their URP is 0 over zeroed
  memory: the RTL's fill walk faults (invalid root) and the access halts
  with the same `UISA_TT_GWALK`. A uisa test with valid tables and data
  accesses would need the ISS to translate (and to model an ATC, or to
  walk every access, which differs from the RTL only for software that
  does not flush).
- Probes still neither consult nor fill the ATC (as q800sim's).

For W5:
- The fault is already delivered to the ROB head: the l1d answers a
  faulting gxlate access with `mmu.fault`, FT_GUEST, level `GFAULT_WALK`
  (invalid, or S-only from user) or `GFAULT_WP` (a walk's accumulated WP,
  or an entry's W on a store / cas), data = the VA. Today that halts
  (core.sv ARCH_FAULT, tt e7 / e6). W5 turns it into the assist. Notes:
  - `mmu.at` is `w_at2`, whose S bit is `r_req2.asi[0]`: meaningless for
    a guest access. Use `gw_sup` / `gprog` for the SSW's FC (TM).
  - The size is in `r_req2.op`; RW is `!is_store` (a cas is a write).
  - The ATC bit is always set: no bus-error walks.
- The fault verdict comes from a walk that may have run speculatively. It
  is kept per LSU slot and dropped on any restart or flush, and the gating
  above makes the walk see the program's tables. The `flow_nf`
  same-instruction-store and older-cas holes apply to faults too.
- q800sim's 68040 keeps the memory an instruction wrote before its fault
  (it writes access by access; a page-crossing access is split into
  bytes, the second page's fault with SSW.MA). The core commits a flow's
  stores only when the whole instruction commits. So while a MOVEM to
  memory that faulted on its second page is in its handler, memory differs
  from the reference's until the restart rewrites it. That matters to a
  handler (or a checker compare at the fault) that reads it, and to a
  restart that does not rewrite the same bytes. W5 has to commit the
  stores before the faulting access (point-of-no-return territory), or
  make the checker agree.
- A fault inside a millicode routine (the frame's word pairs, MOVES,
  bitfields, CAS) must report the last non-millicode pc, as planned.
- Linux maps device memory through its tables noncachable (ioremap:
  CM 10). Every such access in a flow then takes `GFAULT_FLOW`, which
  `--m68k` cannot run yet. It needs the assist (or flows that do not trap)
  before B2's device path is reached through page tables rather than TTRs.
- ATC misses are frequent on random programs (16 entries, about 25 pages
  touched): about one walk per 6 checked instructions. Every miss with an
  older store in flight waits for it, and walks are one at a time on the
  shared `tlb_busy`. Linux's working set will need more entries, or a
  second walker port, if this shows up in the boot-window cycle counts.
- `ref_walk_writes` stays 0: the RTL's walks always set U / M before the
  reference walks. The per-walk U / M check (`um_checked`) is what
  verifies them.

### Status: W5 (2026-11-19)

**The access-fault assist (`core.sv` `w_m68k_afault`).** A guest access
fault at the ROB head in m68k mode no longer halts. The kinds are a fill
walk's verdict (invalid descriptor, S-only page from user state, WP over the
walk: `GFAULT_WALK` / `GFAULT_WP`) and a TTR's W on a store (exec.sv's
`GFAULT_WP`). `GFAULT_FLOW` (an uncached access in a flow) still halts.
- Nothing of the instruction commits except the stores before the faulting
  one (below). The core restarts at the 68k instruction and pulses
  `be_exc_req` with `be_exc_acc` = {millicode, access}. The front end then
  enters the uisa `exception` routine with vector 2 at that pc, as a
  decode-time exception (`enter_exc(2, 0)`: x1 = 2, x2 = x3 = gpc = the pc).
  It does this on the decode after the restart (`assist_acc`, armed as the
  zero-divide assist is).
- The assist stays pending until the next gexit retires, which is
  necessarily the exception routine's. A restart at the pc before then (an
  xflush that replaced the entry sequence) enters the routine again.
  Decoding the instruction instead would run it a second time, including
  the stores it made before the fault. `acc_fault` under `--xflush-every`
  found this: BFCHG toggled its first page's bytes twice.
- The frame's pc: a PLA flow's uops carry the 68k pc. A millicode uop's
  68k pc is that of the last retired non-millicode uop (`r_last_gpc`, the
  instruction's entry sequence). That pc is also the restart pc.
- The millicode return stack is emptied (`r_arch_csp` = 0). A routine can
  fault inside a call: ea.c `ea_full` loads a memory-indirect pointer at
  depth 1.
- Double fault: a fault whose millicode pc is in exception.c's exception
  and interrupt code (`exception` up to `trap`, by the new `be_exc_upc`)
  makes the front end stop ("double fault"). q800sim halts there. Only
  memory is compared at that stop, as at any stop inside a routine (the
  routine moved a7 before its frame store faulted).

**The fault CSRs (`exec.sv`, `g_fault_wr`).** They are written the cycle the
fault is taken, from the ROB head, as q800sim's `take_access_fault` builds
its frame:

| CSR | Value | q800sim frame slot |
|---|---|---|
| 0x41 fault_addr | the VA (ROB data) | FA, and WB3A (exception.c stores both from it) |
| 0x48 fault_ea | the VA | EA |
| 0x42 fault_status | SSW = TM (the access's FC) \| SIZE (B 01, W 10, L 00) \| RW (a read) \| ATC | SSW |
| 0x43 fault_pc | the 68k pc | (not in the frame: x2 carries it) |
| 0x49-0x50 | 0 | WB2S, WB2A, WB3S, WB3D, PD0-PD3 / WB1D: q800sim leaves them 0 |

- TM is the access's own function code. A new `mem_req_t` field `gfc`
  (exec.sv `w_g_fc`: 1 / 5, 2 / 6, or SFC / DFC for MOVES, whatever its
  value) becomes the fault's `mmu.at` for FT_GUEST in l1d.sv. This is not
  `r_req2.asi[0]`, which is meaningless for a guest access. The SSW's S bit
  is TM bit 2.
- SIZE comes from the ROB head's opcode; a cas is cas.32. RW is
  `!is_store` (a cas writes).
- Bitfields are the exception. q800sim's `bitfield()` reads and writes
  memory a byte at a time, so its SSW says SIZE byte for a fault in any
  bitfield instruction. The core's flows and the uisa `bitfield` routine
  read words and longwords: BFFFO / BFEXTU / BFTST on memory gave L or W.
  So for a bitfield opword on memory, the front end patches the stacked SSW
  (`mc_rec.fix_ssw`).
  - Before the exception routine's gexit, decode inserts four millicode
    uops at the gexit's pc, each its own ICQ instruction:
    `ld.16u.gd x5, 12(a7); andi x5, ~0x60; ori x5, 0x20; st.16.gd x5,
    12(a7)`. The load and store are built from the ROM's own words.
  - The patch is idempotent, so a restart into the routine sends it again.
  - fault_status itself keeps the core's SIZE; nothing reads it after the
    frame is built.
  - A first version patched fault_status with csrr / csrw ahead of the
    entry. Its serializing csrw made the entry depend on a restart, which
    an xflush could replace, so it was dropped.
  - FA needs no fixup: the field's longwords are aligned, so the first
    faulting byte is the faulting access's address.
  - No patch when the fault is on a memory-indirect EA's pointer: that is
    a long read in q800sim too.
    - In millicode, the front end knows this from the faulting uop's pc
      (`exc_upc` inside ea.c, `get_ext` up to `dbcc`). The
      `afault --irq` campaign found the case (BFFFO ([d8,A0,Xn],od) with its
      pointer's page invalid), and mutant `eaupc` checks it.
    - A PLA bitfield flow with a full-format memory-indirect EA cannot tell
      the two kinds of fault apart, so it is left unpatched (SIZE right
      for a pointer fault, wrong for a field fault). This is a known gap:
      the generator rejects such faults, and the front end would need the
      faulting uop's index in its flow to close it.
  - Found by the first `--afault` campaigns (binary 5a1d73e7): 21 of 576 seeds failed with
    `memory differs`, always one SSW byte in a stacked frame (e.g. rtl 45,
    reference 25). The frame is not read back at once, so the end-of-run
    memory compare caught it.
- ATC is always set: no walk ends in a bus error.
- MA is never set: no single access crosses a page on this core. q800sim
  sets MA for the second page of a misaligned access it splits, which the
  core never makes (it stops on misalignment).

Where q800sim's frame differs from a 68040's, the core matches q800sim:
- Every fault restarts the instruction: the stacked pc is the faulting
  instruction even for a store.
- A 68040 completes a faulting store through WB3 (WB3S valid, WB3D the
  data, the pc past the instruction); q800sim leaves WB3S / WB3D 0, so a
  handler finds no write-back to do.
- CM / CT / CU / CP / LK are never set.
- MMUSR is untouched by a fault: PTEST alone writes it.

**Partial stores (`core.sv` `t_disc_st_commit`).** q800sim writes access by
access and keeps the writes before a fault. The core matches this:
- Earlier ICQ instructions of a long flow, and earlier millicode words, have
  retired.
- Within the faulting ICQ instruction, the head discards the clean uops
  before the oldest faulting one (`w_flow_disc`). When that fault is a guest
  access fault (`r_rob_gaf`, per ROB entry; `w_icq_h_gaf`, the window's
  oldest faulting uop), the plain stores among them commit as they leave:
  `retired_rob_ptr_valid` is raised for them, so the LSU and the l1d drain
  them. Nothing else of them retires.
- A flow's store order is q800sim's. MOVEM goes register by register.
  Byte-wise bitfield read-modify-writes read every byte, then write
  ascending, as q800sim's `bitfield()` does.
- The checker sees the difference: a byte-wise BFSET across a page whose
  second page is write-protected. q800sim sets the first page's bytes and
  faults, so a core that dropped those stores shows the handler different
  memory (mutant `disc` below). A MOVEM's lost stores would be invisible
  unless the handler read them, because the restart rewrites the same bytes.
- BFCHG cannot work that way: the restart would toggle the first page's bytes
  back. It checks both pages before it stores anything. A field of more than
  one byte therefore runs uisa's `bfwrite`, with an immediate offset too, and
  only a one-byte field has a PLA flow. q800sim checks at the same point.
- `bfwrite` (also BFINS / BFCLR / BFSET with a register offset or width, or a
  5-byte field) probes the first and last byte's pages, and takes the fault by
  storing a byte back unchanged, before the flags or memory change. The
  directed test and the generator cover write faults in it.

**The verdict and the gating holes (`l1d.sv`).**
- A fault from a walk started before the safe point is provisional
  (`r_gfc_prov`). The safe point is the ROB head, or a non-first uop of the
  head instruction (`w_gx_safe2`). This covers a load with no older plain
  store, which may still have an older cas. A provisional fault is not
  answered: the access waits for the safe point (BLK_UNCACHEABLE; a flow's
  non-first uop re-issues), then walks again.
- So a fault taken at the head comes from a walk made with everything older
  retired and drained. This closes W4's older-cas hole for fault verdicts.
  It also means a wrong-path access never completes with a walk fault
  (`acc_wrongpath`: 24 faulted wrong-path walks, no fault taken).
- Still open: an older store of the same instruction to a descriptor that
  a later uop's walk reads, for fills and faults alike (W4's hole).
  W4's older-cas hole for fills (a stale successful translation) is also
  still open.
- A store or cas on an entry that does not allow the write as it stands
  (W, or M clear) now walks again, as q800sim's `access1` re-walks a write
  whose entry lacks `wok`. W4 answered an entry's W with a fault, which
  differs from q800sim when a page is made writable without a PFLUSH. So
  every WP fault is a walk's verdict.
- A walk outstanding across a pipeline restart (`r_gwalk_stale`) no longer
  fills the ATC. The checker does not hold its U / M writes against the
  reference's memory (new `stale` argument of `m68k_walk_done`, counted as
  `um_stale`): stores that retired after the restart may have changed the
  tables since the walker read them.
  - `acc_fault` found this. A wrong-path walk under a mispredicted RTE
    finished after the program had rewritten the page's descriptor and
    retired the store, but before its PFLUSHA. The result was `M68K WALK
    U/M MISMATCH` and `ATC FILL MISMATCH` (harmless here: the PFLUSHA
    flushed the stale entry).

**A halt that did not wait for its L2 write-back (`core.sv`, an older
bug).**
- The L2 also answers an L1I-only flush (a CINV / CPUSH of the I-cache)
  with `flush_complete`, though such a flush does not wait for it.
  `core.sv` latched that pulse in ACTIVE (`r_l2_flush_complete`). A later
  halt (FLUSH_FOR_HALT) then stopped two cycles after its L1D flush,
  before the L2's own write-back, and the end-of-run memory compare saw old
  memory: `afaultcf_99905`, "memory differs in 22 pages".
- Entering FLUSH_FOR_HALT, and a whole-L1D uisa cache op that chains an L2
  flush, now clear the latch.
- It is not specific to W5: any program whose last cache op before the end
  opword was an I-cache-only one could hit it.

**Front end / boundary.** `fe68k_tick` gains `exc_upc`. `exc_req` is now 1
(the zero-divide assist), 2 (an access fault) or 3 (an access fault in
millicode). `fe.sv` passes `be_exc_acc` / `be_exc_upc` (`core_l1d_l1i.sv`
wires them). The M68K BP line has a new part, "access faults: N entered, M in
millicode, K double, F bitfield SIZE fixups", which `run_m68k.py` sums
(`acc_faults`, `acc_faults_mc`, `acc_double`).

**Tests.**
- `acc_fault` / `acc_fault8k` (directed, 4K / 8K pages). Code, stack,
  vectors and tables are under ITT0 / DTT0; region 0x40 is translated. The
  handler `h_acc` (`acc_handler`) does the following:
  - records EA, format / vector | SSW and FA in d5-d7, which the checker
    compares;
  - adds the frame's 30 words into a memory sum, so every slot, the zero
    ones included, is compared;
  - rewrites each descriptor on a fix list with its good value;
  - PFLUSHA, then RTE.

  Each case breaks a descriptor and PFLUSHAs. The cases:
  - PLA loads and stores .B / .W / .L, (An)+ / -(An), on invalid and W
    pages;
  - read-modify-writes where the load faults or the store faults;
  - a W pointer, an invalid pointer, an invalid root;
  - MOVEM to memory faulting on its first page, on a later page in its
    first ICQ instruction, in its second ICQ instruction, .W on a W page,
    and -(An); MOVEM from memory on a later page, .L and .W;
  - MOVES under SFC / DFC 1, 2, 3, 5 and 6 (the TM field);
  - MOVE to CCR / SR from memory, and DIVU.L 64-bit;
  - six faults in a row on a memory-indirect pointer (depth 1), then its
    target;
  - a register-operand BFEXTU, and byte-wise immediate BFEXTU / BFSET /
    BFINS / BFCHG, on fields across two pages;
  - word / longword bitfield accesses (BFEXTU, BFTST, BFFFO, BFCLR): the
    SIZE fixup;
  - user state: an S-only page, a W page, an invalid page (TM 1);
  - a BFFFO whose memory-indirect pointer's page faults (not patched), then
    its field's page (patched).

  Each run makes 74 faults, 29 of them in millicode, with 11 SIZE patches
  (9026 / 9067 instructions checked). `acc_fault_xflush` is `acc_fault`
  under `--xflush-every 13`.
- `acc_wrongpath`: 72 cold BNE.S, always taken, each behind a divide; the
  fall-through is wrong-path material:
  - 48 have a MOVEM store to a DTT1 W region (its fault completes at
    address generation, and it is the ROB entry after the branch), then a
    load from an invalid page;
  - 24 have the load alone (24 faulted, provisional walks).

  72 mispredicts, and no fault may be taken.
- `acc_double`: TRAP #0 with a7 on an invalid page (expects the stop).
- `m68k_gen --afault` (`run_m68k.py --afault`, runs named `afault_<seed>` /
  `afaultcf_<seed>`). It is `--mmu` plus a page breaker and `h_acc`:
  - The breaker runs before one random instruction in 24 in straight mode,
    and before one item in 12 in `--cf` mode, in supervisor state only. It
    emits MOVE.L #d,(slot).L / PFLUSHA for the page some a0-a6 points into:
    invalid 1/2, W 1/4, S-only 1/4; an indirect slot is made invalid.
  - The vector 2 handler copies the page's good descriptor back from a
    shadow table at 0xf2000 (in the image), PFLUSHA, RTE. It records PC,
    format, EA, SSW and FA words in HCNT + 0x60.
  - The generator follows the reference through the fault, the handler and
    the retry (`afault_rounds`, up to three faults per instruction). The
    attempts' and handler's writes are kept apart (`gen_bus::pend0`, which
    the model reads too). Then the retry is checked against the flow model
    as usual.
  - Rejected: a fault outside the data regions; a PLA bitfield fault with a
    memory-indirect EA (above); a stack pointer not
    4-aligned at the fault (below).
  - The interrupt-stack window must be on pages that can take a frame
    (`stack_page_ok` in `irq_safe`). `data_addr` picks such pages, and the
    breaker never breaks the interrupt stack's pages.
  - The reference's U / M writes now go into a pending descriptor when the
    instruction or its handler run has one. Without that, a commit dropped
    them, and a `--cf` rollback restored a fixed, valid descriptor where
    the program had a broken one: the generator's replay check failed.
  - `--mmu` programs are unchanged byte for byte (no new draw when
    `--afault` is off).

Verified on binary 4dd6d601, m68k_gen c152bf8e. q800sim was rebuilt with
the coordinator's change: an invalid EA raises vector 4 before the
privilege check. Fresh seeds from 98000 up, one campaign at a time, -j 8:
- uisa: 162/162 plain, `--crack 15` and `--crack 47`.
- directed: 72/72 (71 programs and `fe68k_unit`, which now passes the new
  tick argument), 107,348 instructions checked.
- straight 98000-98063 x 20000: 64/64, 2,243,623 checked.
- `--cf` 98100-98227: 128/128, 644,696 checked.
- `--s5` 98300-98315: 16/16.
- xflush 97: 16/16, and 32/32 with `--cf`.
- irq every 5, level 0: 32/32, and 32/32 with `--cf`.
- xflush 97 + irq 11: 16/16.
- `--no-fold 1 --cf` 98900-98931: 32/32.
- `--mmu` 99000-99255 x 5000: 256/256, 2,237,981 checked. 370,199 fills, 0
  bad fills or U / M checks, 21,827 stale walks.
- `--mmu --cf` 99300-99555: 256/256, 1,289,875 checked, 0 bad.
- `--afault` 99600-99855 x 5000: 256/256, 2,915,448 checked.
  - 26,132 access faults taken, 1,016 of them in millicode.
  - 755,856 walks, 655,325 fills, 0 bad fills or U / M checks.
- `--afault --cf` 99900-100155: 256/256, 1,289,916 checked. 12,954 faults
  (537 millicode), 0 bad.
- `--afault` + irq every 5: 32/32, 494,402 checked, 3,298 faults, and
  interrupts.
- `--afault --cf` + xflush 97: 32/32, 3,020 faults.
- Dhrystone 1100: 778,899 cycles, unchanged.

Earlier runs of the same campaigns found these, all fixed above:
- binary 5a1d73e7: 21 of 576 `--afault` seeds failed on the bitfield SSW
  SIZE, and 1 on the halt / L2 latch;
- binary 8876af38: 1 xflush seed, where the fixup was lost to an xflush;
- binary d843f730: 1 irq seed, a patch on an EA-pointer fault.

Mutants, each caught and reverted:

| Mutant | Caught by |
|---|---|
| SSW R/W inverted | `acc_fault` / `8k`: `d6` (the recorded SSW) 0x425 vs 0x525 |
| FA (and EA) = VA - the access size (the last byte of the previous page for a later-page MOVEM fault) | both: `d5` 0x40000fff vs 0x40001000 |
| frame pc = the faulting uop's pc (the millicode pc) | both: `M68K DESYNC` (the restart at a millicode address) |
| a wrong-path fault taken: a mispredicted branch at the head whose next ROB entry has a guest fault enters ARCH_FAULT on it | `acc_wrongpath`: DESYNC at the first cold BNE |
| no partial-store commit (`t_disc_st_commit` = 0) | both: CCR after the byte-wise BFCHG / BFSET on a W page (since BFCHG checks first: `acc_fault` only, by BFSET) |
| the return stack not emptied on the assist | both: return-stack overflow stop in the sixth memory-indirect fault |
| fills from stale walks kept | `acc_fault`: `ATC FILL MISMATCH` |
| no bitfield SSW patch | `acc_fault` / `8k` / `_xflush`: `d6` 0x545 vs 0x525 |
| the assist cleared at entry (not at its gexit's retire) | `acc_fault_xflush`: CCR after BFCHG (toggled twice) |
| the SIZE patch also for an EA-pointer fault (`ea_upc` ignored) | both: `d6` 0x525 vs 0x505 |

Not caught (as expected): answering provisional faults at once (`prov`).
The head-only rule still keeps a wrong-path fault out of the handler; only
an older cas changing a descriptor would show it, and no test does that.

Deviations and notes:
- The format 7 frame needs a 4-aligned stack pointer. exception.c
  (`exc_fmt7`) stores the frame's longwords with `st.32.gd` at longword
  offsets, and the core requires natural alignment, so an access fault taken
  with a7 = 2 mod 4 stops the core (misaligned access). Formats 0 / 2 store
  their pc as words and have no such limit. Linux keeps its kernel stack
  4-aligned at exception entry, as far as we know; a user-state fault's
  frame goes on the kernel stack.
- No noncachable assist (CM 1x). An uncached access by any uop of a flow is
  `GFAULT_FLOW`, and the run halts ("uncached access in a flow"), for a TTR's
  CM as for the D-ATC's. Every 68k load and store the PLA cracks is a flow.
  q800sim's uisa mode has no such trap: device accesses simply happen. The
  uisa tree has no routine that re-runs a PLA opword with probe-guarded
  accesses (`insn` dispatches only the millicode opwords), so the assist
  would need either:
  - new millicode; or
  - a core mode that re-runs the trapped instruction serialized, alone in
    the ROB, with its uncached accesses issued at the ROB head. A later
    fault in the same instruction would re-read the device, as on a 68040
    and in q800sim.

  That is not small. It is needed before B2 reaches devices through page
  tables (Linux's ioremap: CM 10). Bare-metal B2 tests can use TTRs only if
  every device access is a one-uop instruction; nothing in the PLA is.
- Bus errors are still absent: no SSW with ATC = 0, and no MMUSR B. Linux's
  NuBus probe (`hwreg_present`) needs them.

For B1-B4 and B8:
- A checkpoint start needs no fault-CSR preload: they are written at each
  fault. `r_last_gpc` is set by the first retired 68k uop. Restore q800sim
  with its TLB flushed, matching the RTL's empty ATC. Otherwise a
  descriptor changed without a PFLUSH before the checkpoint would hit in
  the reference and walk in the RTL. Linux flushes, but the window starts
  wherever the checkpoint was taken.
- Linux's 040 access-error path (`access_error040`, from memory, not
  re-read for this slice) reads SSW (ATC, RW, TM, SIZE) and FA, then calls
  `do_page_fault`. With WB2S / WB3S 0 it does no
  write-back and returns through RTE, restarting the instruction, as in
  q800sim. Every field it reads comes from the frame built here.
- The kernel's bitops on 68020+ use BFSET / BFCLR / BFCHG with a register
  offset on memory (as I recall; to be checked), which is `bfwrite`.
- Every fault costs a second walk at the head (provisional verdicts and the
  re-walk of writes to W / M-clear entries). Faults are rare (page faults),
  so this should not show in boot windows; ATC misses will (W4's note).
- `um_stale` walks are not U / M checked. In the `--afault` campaigns they
  are about 7% of fill walks.

### Status: B0, uncached accesses inside flows (2026-11-20)

**Decision (user, 2026-11-20: "serialized re-run").** Until now an uncached
guest access by a uop of a multi-uop instruction (exec.sv / l1d.sv
`GFAULT_FLOW`, core.sv `UISA_TT_GFLOW`) halted the run. The uisa spec's
answer is a millicode re-run with probe-guarded accesses; the uisa tree has no
such routine for PLA opwords, and every 68k load or store the PLA cracks is a
flow (even `move.l Dn,(An)+`). Instead, in m68k mode, when a `GFAULT_FLOW`
reaches the ROB head the core flushes and re-runs that ICQ instruction
serialized: allocated whole and alone into an empty ROB (the
`ALLOC_FOR_SERIALIZE` / `WAIT_FOR_SERIALIZE_AND_RESTART` path that cas flows
use, `rob_one_insn`), where its uncached accesses are non-speculative and are
simply made. In uisa mode `GFAULT_FLOW` still halts (the uisa ISS's
`STOP_GFLOW`; the uisa tests expect it).

**The core (`core.sv`).**
- `w_m68k_gflow`: `GFAULT_FLOW` at the ROB head in ARCH_FAULT, m68k mode.
  Nothing of the ICQ instruction commits. `GFAULT_FLOW` is not `r_rob_gaf`, so
  W5's partial-store commit does not apply: the stores before it are
  discarded and the re-run makes them again. No front-end exception
  (`be_exc_req` stays 0). WRITE_EPC restarts at the faulting uop's own pc:
  the 68k pc for a PLA flow or a long flow (every chunk carries it), the
  millicode pc (restart_mc) for a routine's word. It sets `r_gflow_ser`.
- `r_gflow_ser` holds until a uop with `insn_end` retires (the 68k
  instruction is done). While it is set:
  - ACTIVE never allocates normally: every ICQ instruction at the decode
    queue's head goes through `ALLOC_FOR_SERIALIZE` into an empty ROB.
  - A 68k flow (up to FLOW_MAX = 8 uops) can be longer than the decode queue
    (4 entries), which a serialized flow had to fit in ("nothing pushed
    outside ACTIVE"). For a re-run ICQ instruction that does not serialize on
    its own, `ALLOC_FOR_SERIALIZE` starts without the whole instruction in the
    queue, and `be_dec_active` stays on in `ALLOC_FOR_SERIALIZE` so decode keeps
    handing uops over until the instruction's eoi. (`unc_fault` hung on the
    first MOVEM before this.)
  - `r_ser_own` records whether the instruction serializes on its own (a cas
    flow, a csrw). If not, its last uop does not restart the front end in
    `WAIT_FOR_SERIALIZE_AND_RESTART`: the state goes back to ACTIVE, which
    retires it (or takes its fault or mispredict) as usual. The decode queue
    already holds what follows: a long flow's next chunk, or the routine's next
    word, cannot be refetched from the middle of a 68k instruction.
  - `be_xflush_req` is held off: an xflush between two chunks would restart the
    long flow at its first chunk, whose device accesses the re-run has already
    made.
- `gflow_ser` (to exec.sv) is `r_gflow_ser` in `ALLOC_FOR_SERIALIZE` /
  `WAIT_FOR_SERIALIZE_AND_RESTART`, when the ROB holds nothing but the re-run
  instruction. Its uops make their uncached accesses: exec.sv raises no
  `GFAULT_FLOW` (`w_g_in_flow`), and clears `g_in_flow` (the l1d's D-ATC CM
  check, `w_gx_flow2`) and `flow_nf` (FLOW SPLIT) on their requests.
- Program order (`ser_order`, `ser_first_ptr`, to the l1d and to exec.sv's
  BLK_UNCACHEABLE release). In a re-run, `rob_one_insn` ("every uop of the one
  instruction is non-speculative") is narrowed to the oldest uop of the ROB
  not yet completed cleanly (complete, store data complete, no fault: the ICQ
  window's `done`). So an uncached access goes only after every older uop of
  its instruction has completed without a fault: device accesses in program
  order, and none past an access the 68040 would fault on first. (This also
  orders the re-run's walks and its other non-speculative ops; it is slower,
  and only re-runs pay for it.)
- Forward progress: the re-run cannot `GFAULT_FLOW` again (`gflow_ser`).
- Two new simulation-only items: `[STALL]` prints the decode queue's count,
  whether its head instruction is whole, and `r_gflow_ser`; a DPI
  (`m68k_gflow_rerun`) counts re-runs for the checker's line.

**What serialized means for each kind of instruction.**
- A PLA flow (one ICQ instruction): the re-run is that one instruction.
- A long flow (several ICQ instructions, S5): the re-run restarts at the 68k
  pc, so it runs from the first chunk (as every restart into a long flow
  does), each chunk alone in the ROB, until the last chunk's insn_end retires.
  Earlier chunks retire as they finish, with their accesses made. The
  point-of-no-return rules make the chunks restartable, as before. In the
  first attempt any chunk with an uncached access traps there, so the chunks
  before it made only cached accesses: running them again is harmless (P3:
  their stores are a function of registers P2 keeps unchanged).
- A millicode routine: the restart is at the faulting word's millicode pc
  (earlier words have retired). From there every word is serialized up to the
  routine's gexit, which carries insn_end. A mispredict inside the routine
  restarts as usual and the mode stays on. The current ROM makes no
  multi-uop guest access: frame stores, MOVES and the bitfield routines use
  one-uop `ld` / `st`, which wait for the ROB head and never trap. So a
  millicode re-run happens only under the new test-only `--crack 2` / `--crack
  4` in m68k mode (`fe.sv` `mc_crack`: millicode words' guest loads and
  stores become two uops; PLA uops are never cracked).
- A later fault in the same instruction (W5's access fault, after the uncached
  access in program order) restarts the whole 68k instruction and makes the
  device access again. q800sim does the same: `exec_one` restores the
  registers on `access_fault` but not the device; `take_access_fault` stacks
  the frame and the RTE re-executes the instruction, which reads the device
  again (cpu.cc). The checker stays aligned (`unc_fault`: 21 device reads, 18
  faults).

**Interrupts and xflushes during a re-run.** The front end never takes an
interrupt at a restart's pc before decoding the instruction there
(`fe68k.cc` `irq_hold`, S6), never inside a routine (`in_mc`), and never
between a long flow's chunks (`seqq`). So no interrupt lands between the
`GFAULT_FLOW` and its re-run, or inside the re-run. The xflush is held off
(above). `unc_irq` / `unc_irq_mc` (interrupts every 5 instructions) and
`unc_ttr_xflush` / `unc_fault_xflush` run clean. `unc_irqfault` was written
to put an interrupt there, with a handler that breaks the page the re-run
reads first. Over `--irq-every` 2-13 none ever landed at a re-run's restart.

**Checker (`top.cc`).**
- The side-effect test device (0x50f00000, uisa_iss.hh `testdev`) now also
  exists on the reference's bus in `--m68k` mode without a board
  (`g_ref_dev`, `sparse_bus::dev`). At the end of the run its state and the
  number of device reads and writes must equal the RTL's ("FAIL: the test
  device differs"). Before this change the reference read memory there.
- The PNR probe's copies (`capture_bus`) read a snapshot of the device, so a
  probe does not move it.
- A new `M68K UNCACHED:` line gives the re-runs (and how many restarted at a
  millicode pc) and the device's reads and writes on both sides.
  `run_m68k.py` sums it (`reruns`, `reruns_mc`, `dev_reads`, `dev_writes`,
  `ref_dev_reads`, `ref_dev_writes`).

**Tests.**
- Directed (`directed.py`, `unc_body`):
  - PLA stores and loads (.B / .W / .L, (An), (An)+, -(An), d16,
    (d8,An,Xn), abs.L) to noncachable RAM; read-modify-writes; memory to
    memory both ways; ADDX / SUBX / CMPM.
  - MOVEM .L long flows and .W, -(An).
  - Millicode: MOVES, MOVE to SR / CCR, DIVU.L, register-operand BFEXTU /
    BFINS, byte-wise BFCHG / BFEXTU.
  - Exceptions with the supervisor stack in noncachable memory: TRAP, TRAPV,
    the zero divide (DIVU.W and DIVU.L), PEA, JSR / RTS.
  - The test device inside flows: TICK through loads, TST, ADD, CMP and
    (d8,An,Xn); MOVEM.L of TICK / COUNT / FIFO (COUNT read after TICK in the
    same instruction) and 11 registers from the device (a long flow); CMPM of
    TICK against COUNT; DIVU.L by TICK; MOVES; device-to-RAM moves; the reset
    (a store to ID, in a flow and by MOVEM).

  The cases:
  - `unc_ttr`: through DTT1 (CM 10), TC.E = 0.
  - `unc_page` / `unc_page8k`: through CM 10 and CM 11 pages under TC.E, one of
    them mapping the device, plus MOVEMs that cross from a cachable page into
    a noncachable one (the first chunk cached, a later one uncached).
  - `unc_fault`: a device read followed by a faulting store in the same
    instruction (invalid and W pages), so the device is read again after the
    handler, as in q800sim; a faulting load before a device read (CMPM: no
    device read before the fault); a MOVEM from a noncachable page into a
    broken one.
  - `unc_wrongpath`: 48 cold BNEs behind divides, with device reads in flows,
    a one-uop MOVEA load, a MOVEM, MOVES and a device store on the wrong path.
    The device must see nothing.
  - `_xflush`, `unc_irq`, and `_mc` (`--crack 6`: millicode re-runs) variants.
  - `unc_irqfault` (above).
- `m68k_gen --unc` (implies `--mmu`; `run_m68k.py --unc`, runs named
  `uncmmu_<seed>`, `uncmmucf_<seed>`, `uncafault_<seed>`, ...): one page
  descriptor in four gets CM 10 / 11. Without `--unc` no draw is added, so the
  `--mmu` and `--afault` programs are unchanged. About one instruction in five
  is re-run: 28,089 re-runs over 140,556 checked instructions in a 16-seed
  trial.

**Verification.** Fresh seeds from 200000 up, one campaign at a time, -j 8. The
campaigns ran on the B0 binary (ooo_core 11ee7c70, m68k_gen 94b9e039), whose
RTL is the final one but for comments. The final binary (9bc75d20, with
B1 / B2) reran the directed set:
- uisa: 162/162 plain, `--crack 15` and `--crack 47`.
- directed (final binary): 87/87 (86 programs and `fe68k_unit`), 135,538
  instructions checked. That includes the 13 B0 tests and the 3 board tests.
- straight 200000-200063 x 20000: 64/64, 2,249,346 checked.
- `--cf` 200100-200227: 128/128, 653,146 checked.
- `--s5`: 16/16.
- xflush 97: 16/16, and 32/32 with `--cf`.
- irq every 5, level 0: 32/32, and 32/32 with `--cf`.
- xflush 97 + irq 11: 16/16.
- `--no-fold 1 --cf`: 32/32.
- `--mmu` 201000-201255 x 5000: 256/256, 2,238,498 checked, 0 bad fills or
  U / M checks.
- `--mmu --cf`: 256/256, 1,290,045 checked.
- `--afault` 201600-201855: 256/256, 2,918,997 checked, 26,388 access faults.
- `--afault --cf`: 256/256, 1,287,993 checked, 13,187 faults.
- `--afault` + irq 5: 32/32, 494,902 checked.
- `--afault --cf` + xflush 97: 32/32.
- New, with `--unc`:
  - `--unc` (4K / 8K pages) 202400-202655 x 5000: 256/256, 2,240,053 checked,
    447,870 re-runs.
  - `--unc --cf`: 256/256, 1,288,703 checked, 162,415 re-runs.
  - `--unc --afault`: 256/256, 2,909,449 checked, 562,154 re-runs, 26,113
    access faults.
  - `--unc --afault --cf`: 128/128, 643,851 checked, 93,558 re-runs.
  - `--unc` + irq 5: 32/32, 410,671 checked, 64,244 re-runs, 42,613
    interrupts.
  - `--unc --cf` + xflush 97: 32/32, 20,484 re-runs.
  - `--unc` + `--crack 6`: 32/32, 279,883 checked, 50,460 re-runs, 7,629 of
    them in millicode.
  - Every `--unc` campaign had 0 bad ATC fills and 0 bad U / M checks.
- Dhrystone 1100: 778,899 cycles, unchanged.

Directed B0 runs (instructions checked / re-runs / device reads):
- `unc_ttr`: 237 / 138 / 41.
- `unc_page`, `unc_page8k`: 487 / 284 / 82.
- `unc_fault`: 1849 / 27 / 21, with 18 access faults.
- `unc_irq`: 377 / 138.
- `_mc` variants: 20-40 re-runs in millicode.
- `unc_wrongpath`: 1 re-run (the final COUNT read), 1 device read, 0 writes.

Mutants (each reverted):

| Mutant | Result |
|---|---|
| the re-run not serialized: ACTIVE allocates normally, uncached flows not trapped while `r_gflow_ser` | caught by `unc_ttr`, `unc_page`, `unc_fault` and `unc_ttr_mc`: no retire. A non-first uop waits for the head, which its own instruction holds. |
| an uncached access made on the wrong path: the l1d lets an uncached guest load go before it is non-speculative (admission, port 2, the MQ head) | caught by `unc_wrongpath`: `M68K MISMATCH: d7` (COUNT 16 where q800sim has 0) |
| the re-run unordered: `ser_order` = 0, so every uop of the re-run counts as non-speculative | **not caught** (below) |

Why the order rule's mutant is not caught: uncached loads that are ready
together already go oldest first (the age matrix after the BLK_UNCACHEABLE
release, one INJECT_UNCACHE_LOAD at a time). The rule matters only when an
older access of the instruction faults in the re-run but did not in the
first attempt; otherwise that fault would have been taken instead of the
`GFAULT_FLOW`. That needs the translation to change between the two attempts:
a stale ATC entry evicted by the first attempt's own walks, or an interrupt
handler, which `irq_hold` keeps out. The rule is kept as cheap insurance and
is documented as untested.

Deviations from the plan:
- The re-run serializes every ICQ instruction until the 68k instruction's
  insn_end retires, not one instruction. For a long flow it must, because the
  restart is at the first chunk; for millicode it is the simple rule.
- Serialized re-runs are allowed to be longer than the decode queue
  (`be_dec_active` in `ALLOC_FOR_SERIALIZE`); a cas flow must still fit.
- Program order inside a re-run (`ser_order`) is an addition.
- `--crack 2 / 4` now also affects millicode in m68k mode (test-only,
  `fe.sv` `mc_crack`). The ROM has no multi-uop guest access, so
  millicode re-runs are otherwise unreachable.
- Known gap: the zero-divide assist reads a device operand twice (below).

### Status: B1, the `m68k_board` wrapper (2026-11-20)

- `m68k_board.{hh,cc}` (new) hosts q800sim's `q800_t` behind an opaque
  interface:
  - `load_linux`, `ram()` / `ram_size()`, `reset_pc()` / `reset_sp()`;
  - `is_device(pa)` and `read` / `write` (one access, size 1 / 2 / 4; false
    is a bus error);
  - `irq_level()` and `set_trace_unmapped()`.

  `m68k_board.cc` and q800sim's `q800.cc`, `via.cc`, `escc.cc`, `esp.cc`,
  `scsi.cc` and `sonic.cc` (`q8_*.o`) are built with `Q8_FLAGS`. Those now
  also rename `esp_t`, `escc_t`, `scsi_dev_t` and `scsi_req_t`, which collide
  with the sun4m board's copies of ss10sim's. A symbol check of the board
  objects against the tree's found only shared standard-library
  instantiations.
- `m68k_net_stub.cc`: `net_t` without libslirp. The board never enables the
  network, so SONIC frames are dropped, as in q800sim without `--net`.
- The board's clock is the reference CPU. `q800_t` reads `cpu->icnt` (and
  `cpu->pc` for its logs). `m68k_ref::q8_state()` (new, with `icnt()`) hands
  over the reference's q800sim `state_t`, which `m68k_board::set_cpu`
  installs. A device access the RTL makes is non-speculative: at the ROB
  head, or in a B0 re-run. Every older instruction has then retired and the
  reference has stepped it, so the board sees the access at q800sim's own
  instruction count. q800sim's `icnt` counts completed instructions and is
  read mid-instruction, the same way.
- `top.cc` options:
  - `--q800` (with `--m68k`, no `-f`), `--kernel`, `--initrd`, `--append`;
  - `--ram` (MB, default 128);
  - `--rtc`: fixed by default (0xd8000000), not the host clock, so runs repeat;
  - `--q800-buserr-log`.

  `load_linux` runs into the board's RAM, whose nonzero pages are copied into
  both images (sm0, the RTL's; sm1, the reference's). The core and the
  reference start at the reset PC (RAM 4) with every register 0. The reset SP
  (RAM 0) is 0 after a direct boot, as q800sim's `reset()` loads it; a nonzero
  one is refused. The plan said "into the checker's memory, copied into the
  RTL's"; it goes through the board's own RAM instead, which q800sim's
  `load_linux` writes, and is copied into both.
- `m68kasm.elf()` (new) writes a big-endian 68k ELF32 with one PT_LOAD at the
  entry. `run_m68k.py` runs a `directed.TESTS` entry marked `_q800` as
  `--q800 --kernel <test>.elf --initrd <file> --append ... --ram 128`.
- **`q8_bootinfo`** (the done-when). A bare-metal kernel walks the records
  that `load_linux` put past its end. It folds every record's tag, size and
  data words (not the RNG seed's) into a checksum and copies them to RAM. It
  also copies the command line, and reads the initrd's first and last
  longwords at RAMDISK's base and size. Then it compares the record count
  (17), the checksum and the initrd words with values that `directed.py`
  computes from q800sim's `load_linux` (`q8_bootinfo`). On a difference it
  executes TAS, which is out of the slice, so the run fails. Every register
  and memory byte is checked against the reference, which reads the same
  records from its image. Clean: 816 instructions. With another `--append` it
  stops at the TAS. With CACR 0 at reset (below), every one of its flows is
  re-run: 222 re-runs.

### Status: B2, the memory map (2026-11-20)

- The map (`m68k_board::is_device`):
  - RAM [0, 0x40000000) and VRAM [0xf9000000, 0xf9400000) are the memory
    images. Unpopulated RAM space is image memory too; q800sim reads it as 0
    and drops writes there.
  - Everything else goes to the board: the ROM and its alias (direct boot:
    40 bytes of 0, writes ignored), the I/O window 0x50000000-0x53ffffff with
    its mirrors, the machine ID, the DAFB registers, NuBus, and unmapped space
    (bus errors).
- The side-effect test device is off in board mode. 0x50f00000 is the I/O
  window's mirror (VIA1), and `q8_via` reads it as such.
- The RTL's side (`m68k_dev_access`, the memory port): one uncached access
  per request (a mask of 1, 2 or 4 bytes in one longword), made on the board.
  - A read is recorded (pa, size, value, bus error).
  - A write is compared with the reference's next one: "M68K DEVICE DESYNC"
    on a different address, size or value, or when the reference made none.
  - These are FAILs: a cached access (device space mapped cachable), a mask
    the board does not take, an atomic, and a bus error (the core has no bus
    errors yet).
- The reference's side (its `sparse_bus` with `board`):
  - A device read replays the RTL's next one, which must have the same
    address and size; else a DESYNC.
  - A device write is made on the board at once (the reference steps the
    instruction when the RTL retires it) and queued for the RTL's own write,
    which comes later from the store buffer.
  - At the end, reads the reference never replayed, or writes the RTL never
    made, are a FAIL.
- The PNR probe's copies peek at the recorded reads without consuming them.
- New line `M68K Q800: N device reads replayed, M device writes compared`.
  `run_m68k.py` sums it as `q8_reads` / `q8_writes`.
- **`q8_via`** (the done-when). DTT1 covers 0x50-0x5f, noncachable; DTT0
  covers 0xf9 (VRAM and the DAFB), noncachable. The test:
  - reads VIA1's DDRB, ORB, IER and IFR, and VIA2's DDRB;
  - writes IER and IFR, and VIA2's DDRB, then reads them back;
  - loads timer 1 (latch 0x0400) and reads its counter eight times as it runs.
    The values come from the board's clock, the reference's instruction count;
  - reads with MOVEM.W, TST and byte loads (every one a B0 re-run);
  - reads the I/O mirror at 0x50040000 and at 0x50f00000, the SCC's RR0 and
    the machine ID;
  - writes a DAFB register and reads it back, and writes VRAM (the image) and
    reads it back.

  Clean: 145 instructions, 33 device reads replayed, 6 writes compared, 50
  re-runs. `--q800` starts with CACR 0, so every flow is uncached here.
- **`q8_via_skip`** (the injected replay skip). `--replay-skip 5` drops the
  RTL's fifth device read from the replay. The checker stops with "M68K
  DEVICE DESYNC: the reference reads 1 bytes at pa 50001c00 but the RTL read
  nothing". `run_m68k.py`'s new expected end `desync` passes only if the run
  is caught.

**The real kernel, briefly (not a test).** `ooo_core --m68k --q800 --kernel
q800sim/guest/vmlinux --append "root=/dev/sda5 console=ttyS0"` ran 3M cycles
(357,834 instructions) with no mismatch or desync and stopped at the cycle
limit.
- The ELF's PT_LOAD covers RAM 0, so q800sim's reset loads a nonzero SP from
  there. The core now starts with it too: a7 is preloaded through the
  checkpoint seeding path (`have_checkpoint` / `loadprf`, `g_m68k_preload`;
  the rest at reset values), and the reference gets the same a7.
- The kernel's first device access (the early SCC console at 0x5000c020)
  came with the data cache on (ooo_core's default `--cacr 0x80008000`), which
  is a FAIL (a cached device access). `--q800` now resets the CACR to 0, as
  q800sim does, unless `--cacr` is given.
- With the caches off every load and store is uncached, so every flow is
  re-run: 89,487 re-runs in 357,834 instructions, IPC 0.12. Linux turns the
  caches on after head.S.

For B3 / B4 and B8:
- **Console (B3).**
  - The SCC is q800sim's `escc_t` inside the board. Its output (`on_tx`) is
    produced by device writes, and the reference makes those on the board
    when it steps the instruction. So output is ordered and timed by the
    reference's instruction count, as q800sim's console script expects.
  - `m68k_board` needs `on_tx` / `console_in` passthroughs (escc_t's types
    stay behind the interface).
  - The script's `expect` / `send` / `wait` should be keyed on
    `g_ref->icnt()`, sampled where q800sim samples it (every 1024
    instructions).
  - Console input reaches the RTL only through device reads (RR0 / data),
    which are replayed, so nothing else needs syncing.
- **Interrupts (B4).**
  - `m68k_board::irq_level()` is q800_t's. It has side effects: it runs
    `via.update`, `scc.poll` and `sonic.tick` at the board's time. Call it at
    one deterministic point, e.g. once per reference step or per RTL
    retirement, and drive `tb->m68k_ipl` from its value.
  - The reference must take the interrupt where the RTL did (its
    `bus_adapter.level` is top.cc's `set_irq`), not where the board raises
    it. A level-sensitive source may have dropped by the time the RTL
    acknowledges, so the checker's level check must be relaxed (the B4 plan).
  - VIA timer reads are already consistent: the board's clock is the
    reference's `icnt`, and every RTL device read happens with the reference
    at that instruction.
  - `idle` (STOP) belongs to B5.
- **Wider B0 effects for Linux.**
  - Every device access through a page (ioremap: CM 10), and every access
    through a noncachable TTR, from a PLA flow costs a `GFAULT_FLOW` restart
    plus a serialized re-run: two pipeline drains.
  - A VIA-heavy timer interrupt handler will show this. The cheap fix is a
    one-uop flow for the common forms (MOVE.B (An),Dn without flags is
    already MOVEA-like), or a per-pc uncached predictor that serializes on
    first decode. q800sim's `Q8_LDSTATS` uncached-by-PC study measures how
    predictable it is.
- **The zero-divide assist re-reads memory.** DIVU / DIVS by a divisor read
  from a device that reads 0 is a gap. The re-run reads the device; the
  divide traps (UISA_TT_GTRAP); the assist then re-runs the instruction
  through millicode (`divw` / `divl`), which reads the operand again. q800sim
  reads it once. RAM operands are unaffected.
- **Bus errors.**
  - A device access answered with a bus error is a FAIL for now (the core has
    no bus errors).
  - Linux's NuBus probe (`hwreg_present`) reads empty slots (0xfa000000 and
    up) on purpose, so bus errors have to come before the kernel gets far.
  - The replay already records the bus-error bit per read, and the
    reference's bus returns it.
- **The fake ROM.** Linux's reboot jumps to 0x40800000 (q800sim stops there:
  a guest reset). The front end fetches from the RTL's memory image, and there
  is no ROM in it.
- **B8 (a q800sim checkpoint).**
  - `q800_t::restore_checkpoint` fills the board: RAM, VRAM, the DAFB, the
    VIAs, the SCC, the ESP and the SONIC, plus the CPU through its `cpu`
    pointer. Restore with the board's stand-in CPU (`impl::idle_cpu`) and copy
    that `state_t` into the reference's, which needs an `m68k_ref` setter from
    q800sim state. Point the board at the reference (`set_cpu`) so `icnt`
    continues. `idle` comes from the checkpoint.
  - Copy RAM and VRAM into both images.
  - Seed the RTL's registers through `g_m68k_preload` (all of d0-d7 / a0-a7,
    the CCR and the gsr) and the uisa CSRs through `g_csr_preload`: VBR, SFC,
    DFC, CACR, TC, TTRs, URP, SRP, USP, ISP, MSP. MMUSR is not used by the
    hardware.
  - `restore_checkpoint` flushes q800sim's TLB, which matches the RTL's empty
    ATC (W5's note).
  - A checkpoint taken mid-STOP needs B5.

### Status: B3, the SCC console (2026-11-20)

- **Output.** The SCC is q800sim's `escc_t` inside the board. A byte written
  to channel A's data port with the transmitter on is printed on stdout by
  `escc_t::write` itself (as in q800sim) and handed to `on_tx`. The device
  write that makes it is the reference's (the reference makes its device
  writes on the board when it steps the instruction; B2), so the console
  text is ordered and timed by the reference's instruction count. The RTL's
  own write of the same byte comes later from the store buffer and is only
  compared.
- **`m68k_board` passthroughs** (escc_t's types stay behind the interface):
  `set_on_tx(fn)`, `console_in(keys)` (into `escc_t::console_in`) and
  `console_pending()`.
- **The console script** (`m68k_console.hh`, new: the testbench's copy of
  q800sim main.cc's). Same syntax: `expect TEXT`, `send TEXT`, `wait N`,
  `quit`, `on TEXT => KEYS`, `ondelay N`, `#` comments, `\r \n \t \e \xNN`
  escapes. `expect` matches the output with escape sequences and control
  characters folded to single spaces. Options: `--console-script F`;
  `--console-out F` (the raw channel A bytes, for tests). `quit` ends the run
  cleanly (`M68K CONSOLE: the script quit at instruction N`). Not carried
  over: q800sim's stdin input every 65536 instructions (nondeterministic).
- **One deterministic point** (`top.cc` `m68k_board_step`): after every
  reference step (the interrupt steps included) and once before the first.
  This is where q800sim's loop does the same work, before its next step:
  - the script's poll, when the reference's `icnt` is a multiple of 1024;
  - `q800_t::irq_level()`. It has side effects: `via.update`, `sonic.tick`,
    and `scc.poll`, which hands the receiver the next queued key when it is
    free. q800sim's `service_interrupt` calls it at the start of every step.
    B3 needs the call for input; B4 drives the IPL from its value.
- **Input reaches the RTL only through device reads** (RR0's Rx available,
  the data port), which the reference replays. Keys typed at instruction N
  are seen by every instruction after N on both sides.
- A new line for every board run, however it ended: `M68K Q800 RUN: N
  instructions checked in C cycles (IPC), reference at instruction I, R
  serialized re-runs, device reads / writes, interrupts taken`.

**Tests** (`directed.py`; `run_m68k.py`'s new `_console` regex is matched
against `--console-out`, and `_script` is the console script):
- `q8_hello`: the SCC set up (WR9 hard reset, WR4, WR3, WR5, WR14 with
  loopback off, WR1), then "hello, q800\r\n" printed by polling RR0's Tx
  empty. 98 instructions checked; the output matches.
- `q8_echo`: prints `ready> `, then echoes keys (polling RR0's Rx available,
  reading the data port) until a CR, storing each at 0x3000. The script is
  `expect ready>` / `send abc\r`. The expect matches at instruction 1024 and
  the send happens at 2048. Output `ready> abc\r\r\nok\r\n`; 2148
  instructions checked; 522 device reads replayed, 29 writes compared, 597
  re-runs. `getc` gives up after 4000 empty polls with TAS (out of the slice:
  a fast failure instead of a cycle limit).

**Mutants** (each reverted):

| Mutant | Result |
|---|---|
| `m68k_board_step` without `irq_level()` (the receiver is never fed) | caught by `q8_echo`: TAS after 4000 empty polls |
| `on_tx` not connected (the script never sees the prompt, never sends) | caught by `q8_hello` (empty console) and `q8_echo` |

**Regression:** the directed set (89 with `fe68k_unit`) and straight seeds
210000-210015 x 20000: 105/105.

### Status: B4, VIA timers and interrupts (2026-11-20)

- **The IPL pins** (`top.cc`). With `--q800`, `tb->m68k_ipl` is the board's
  interrupt glue: `q800_t::irq_level()` (A/UX table: VIA1 6, SCC 4, SONIC 3,
  VIA2 2; the classic table if VIA1 port B bit 6 is set). B3's
  `m68k_board_step` computes it after each reference step and holds it until
  the next step. That is the one deterministic call point: the board's time
  is the reference's instruction count, and q800sim calls it once at the
  start of each step. `--irq-every` is refused with `--q800`.
- **Where the interrupt is taken.** Unchanged from S6: the front end decides
  at a 68k boundary (`be_irq_level`: the pins above the committed SR mask).
  The reference takes it when the interrupt routine's gexit retires
  (`set_irq(level)` for that one step; it never takes one on its own). So the
  reference takes each interrupt exactly where the RTL did.
- **The relaxed checks, for a level-sensitive source.** Without a board, the
  acknowledge and the taken level must equal the one pending request. With
  the board, `m68k_ipl_seen` records every level presented on the pins since
  the last acknowledge. The level the core takes (at the gexit) and the
  level it acknowledges must be in that set; at the acknowledge the set
  restarts from the current level. The level may have dropped by then, when
  an older instruction's device access cleared the source after the front
  end decided. The core and the reference still take it. q800sim, which
  looks at every boundary with no pipeline between, would not. A new line
  counts these: `M68K Q800 IRQ: N interrupts taken, M with the board's level
  below theirs by then`.
- VIA reads stay consistent (B2): every RTL device read happens with the
  reference at that instruction. A device access that changes the level
  (the handler's T1C-L read) is followed by a reference step that recomputes
  it, before any younger instruction retires. So an RTE that lowers the mask
  never commits while a stale level is on the pins.

**Tests** (`run_m68k.py`'s new `_q800sim` runs the same ELF on
`~/code/q800sim/q800sim`, with the test's console script plus `expect DONE` /
`quit`, `--rtc 0xd8000000`. The groups of a regex must be the same in both
consoles; q800sim's output is in `out/<test>/q800sim.out`):
- `q8_via_t1`: VIA1 T1 free-running (ACR 0x40, latch 0x60: a period of 98
  VIA cycles, about 3,100 instructions), IER on, mask 0, a 100,000-instruction
  loop. The level 6 handler reads T1C-L (which clears the flag) and counts.
  - The count is printed: `T1 ticks=00000020` on ooo_core and on q800sim
    (32 = 32).
  - 100,364 instructions checked (100,332 reference instructions plus 32
    interrupt steps); 32 raised, taken and acknowledged; 0 taken after the
    level dropped; 0.55 instructions per cycle.
- `q8_scc_rx`: the SCC's receive interrupt (WR1 0x10; level 4). The program
  prints `ready> ` and waits with mask 0; the script types `xyz\r`. The
  handler reads the character (which drops the request), stores and echoes
  it, counts, resets the highest IUS (WR0 0x38) and flags the CR.
  - Output `ready> xyz\r\r\ngot 00000004`, the same on q800sim.
  - 4 interrupts taken; 2809 instructions checked; 784 re-runs.
- `q8_via_race` (the relaxation): T1 with a short latch while the loop itself
  reads T1C-L with a one-uop MOVEA word load and the mask at 0. The front end
  decides ahead of retirement, so all 48 interrupts were taken after an
  older read had dropped the level ("48 with the board's level below theirs
  by then"; the handler found no T1 flag in the IFR 48 times). The run is
  clean. With the check made strict (the taken level must be the board's
  current one) this test fails and `q8_via_t1` / `q8_scc_rx` still pass, so
  the relaxation is needed and no wider than that.

**Mutants** (each reverted):

| Mutant | Result |
|---|---|
| the reference takes the interrupt one instruction late (steps the interrupted instruction, then takes it) | caught by `q8_via_t1` (`M68K MISMATCH: d1`) and `q8_scc_rx` (`M68K DESYNC` after the RTE) |
| the level check strict (the core must take the board's current level) | caught by `q8_via_race` |

**Regression:** the directed set (92 with `fe68k_unit`) and straight seeds
210100-210115 x 20000: 108/108; `--irq-every 5 --irq-level 0` seeds
210200-210215: 16/16.

### Status: B8, `--q800-restore` (2026-11-20)

**The start from a checkpoint** (`ooo_core --m68k --q800-restore F
[--scsi-disk ID:FILE] [--ram MB]`; implies `--q800`; no `--kernel`):
- **The board** (`m68k_board::restore`): `q800_t::restore_checkpoint` with the
  board's stand-in CPU, which takes the checkpoint's CPU state. That fills
  RAM, VRAM, the DAFB, the VIAs, the SCC, the ESP, the SONIC and the idle
  time, and flushes q800sim's TLB, which matches the core's empty ATC.
  `--scsi-disk ID:FILE` attaches disks (`m68k_board::attach_scsi`). With a
  checkpoint, give it an APFS clone of q800sim's `F.scsiN`, since writes go
  straight to the image.
- **The reference** (`m68k_board::copy_cpu_to` → `m68k_ref::set_q8_state`,
  new): it takes every field q800sim checkpoints (`state_t::ckpt`'s field
  list, through an in-memory stream): registers, SR, control and MMU
  registers, FPU, stopped / halted, `icnt`, `last_ipl`. Its TLB is flushed.
  Then `set_cpu` makes the board's clock continue from the checkpoint's
  instruction count.
- **Memory:** RAM's and VRAM's nonzero pages go into both images (sm0, the
  RTL's; sm1, the reference's).
- **The core:**
  - d0-d7 / a0-a7 through the checkpoint seeding path (`g_m68k_preload`,
    rf4r2w `loadprf`).
  - The CCR: NZVC through `ckpt_sreg(3)` (exec.sv's reset icc version, as
    the SPARC checkpoints had), and X through a new `ckpt_sreg(6)` into
    exec.sv's reset X version (`r_x_prf[0]`, under `ifdef VERILATOR` and
    `have_checkpoint`, as the icc preload). top.cc's mirrors of both start
    from the same values.
  - The SR system byte: the front end's reset sequence writes gsr with it
    (`fe68k::set_reset_sr`, new; 0x2700 by default). The gsr write
    retirement then sets core.sv's `r_gsr_s` / `r_gsr_i` as any gsr write
    does. Arch register 49 is preloaded with the same value.
  - The control registers through `g_csr_preload` (uisa CSRs 0x00-0x0e: VBR
    SFC DFC CACR TC ITT0 ITT1 DTT0 DTT1 MMUSR URP SRP USP ISP MSP; the CACR
    keeps DE / IE, as the uisa CSR does).
  - The FPU state stays the reference's (the FPU is a future harness assist).
    (FP1: no longer: FP0-FP7, FPCR, FPSR, FPIAR and the FSAVE state are
    loaded into the core too; see FP1.)
- **Refused:** a checkpoint taken during STOP (B5). The 4.02M checkpoint
  below is not one.
- **A misaligned data access is an out-of-slice stop** (`M68K NOT IN SLICE: pc
  ... a misaligned data access`, exit 3) when the core stops on it at a 68k
  pc with the reference at the same pc. It used to be a FAIL. The core
  requires natural alignment (an S1 open problem).

**Directed test `q8_restore`** (`run_m68k.py`'s new `_restore N`: q800sim
runs the test's ELF with `--checkpoint-at N`, and ooo_core starts from that
checkpoint):
- The program sets up the MMU on (TC.E; ITT0 / DTT0 over RAM and DTT1 over
  the I/O window, so nothing is walked; URP / SRP), the USP, SFC / DFC, the
  VBR, the SCC, and VIA1 T1 with its interrupt on. The SR is 0x2010: mask 0,
  X set.
- A 4-instruction loop (EOR, ROL, EOR, DBF: none touches X) runs across
  q800sim's checkpoint at instruction 150,000. After it, ADDX reads X, and
  the T1 ticks and X are printed. They must equal q800sim's run of the ELF
  without a checkpoint: `T1 ticks=00000125 X=00000001` on both.
- 769,012 instructions checked from the checkpoint (SR 0x2018 there; CACR 0),
  of which 246 are interrupt steps; 0 taken after the level dropped. 282
  device reads replayed, 642 re-runs.

**Mutants** (each reverted):

| Mutant | Result |
|---|---|
| X not preloaded (`ckpt_sreg(6)` 0) | caught by `q8_restore`: `M68K MISMATCH: CCR ... rtl 0 reference 10` at the first RTE |
| the reference's instruction count restarts at 0 after the restore (the board's clock jumps back) | caught by `q8_restore`: `T1 ticks` 0xF5 where q800sim has 0x125 |

**The Debian kernel from a post-MMU checkpoint.**
- The checkpoint, made in scratch space with q800sim's own options:
  `q800sim --kernel guest/installed/vmlinux --initrd guest/installed/initrd.img
  --append "root=/dev/sda5 console=ttyS0" --scsi-disk 0:<cp -c of
  guest/installed/disk.img> --rtc 3623878656 --quiet-buserr --checkpoint-at
  4020000 --checkpoint-out ck -m 4020001`.
- At instruction 4,020,000: pc 0x5b91ae, SR 0x2704 (mask 7), TC 0x8000 (4K
  pages, on since before 2M), CACR 0x80008000 (both caches on), SRP 0x1000,
  ITT1 / DTT1 0xf807a040, VBR 0x56d0ec. Not stopped.
- `ooo_core --m68k --q800-restore ck.4020000 --scsi-disk 0:<cp -c of
  ck.4020000.scsi0>`:
  - **3,308,235 instructions clean**, from 4,020,000 to 7,328,235, in
    5,676,432 cycles.
  - IPC: **0.583** 68k instructions per cycle (including about 70k reset and
    seeding cycles); 45.6 s on the host (72.5k instructions/s).
  - **0 serialized re-runs**, 0 device accesses and 0 interrupts. This window
    is early memory setup with interrupts masked; the kernel's first device
    access is at 11.29M.
  - It stops at pc 0x5a6e2e (`tst.l $48(a3)`) on the first misaligned data
    access, as `M68K NOT IN SLICE`.
- **Why this checkpoint, and what stops the kernel.** Misaligned data
  accesses stop every other window, so the 1M-instruction goal can only be
  met here. Other checkpoints of the same boot:
  - 2M: 221,046 clean instructions;
  - 10M: 4,328;
  - 30M: 4 (`move.l (a1),d0` in a little-endian load helper);
  - 60M: 21 (`move.l (a1)+,(a3)+` in memcpy).

  Each stopped on a misaligned access.

  A scan of q800sim's interpreter from the same checkpoint over 3.0B
  instructions (through `/init`, the SCSI probe and systemd's start; a
  scratch tool linking the `q8_*.o` objects behind a bus wrapper with no
  host-page fast path) counts what the core cannot run yet:

  | Blocker | Count in 3.0B instructions | First at instruction | Slice |
  |---|---|---|---|
  | misaligned data access (word at an odd address, longword not 4-aligned) | 73.85M instructions (2.5%) | 7,328,235 | none planned (S1 open problem) |
  | FPU (line F, coprocessor 1: FSAVE / FRESTORE in the context switch, FMOVEM, ...) | 50,967 | 14,704,412 | the FPU assist |
  | bus error (NuBus probe of the empty slots: 24 instructions, 0xf9ffffff and up) | 24 | 17,446,248 | bus errors |
  | user-mode instructions (`/init` at 32.77 s guest time) | 1.40B | 818,662,166 | W6 (the I side's MMU) |
  | SONIC registers | 21 (+7 PROM) | 1,026,737,872 | B7 |
  | ESP registers / pseudo-DMA | 110,039 / 14.2M | 1,044,340,170 / 1,093,328,477 | B6 |
  | STOP | 114 (182 idle steps) | 1,092,800,422 | B5 |

  - Misaligned accesses come in about 20k per 1M instructions after 8M; the
    only other window of more than 300k instructions free of every blocker
    is 7,484,524-8,269,115 (784,591).
  - The hottest misaligned pcs are memcpy's `move.l (a1)+,(a3)+` (0x3b4b42-48,
    13M accesses), 0x219474 `move.l (a0),d0` and 0x20d79a / 0x20d79c (6.8M).
  - Interrupts start at 11.5M: the VIA1 timer at 100 Hz, 45,602 in the scan.
    The SCC is first touched at 11,390,355. At 7,333,192 a JSR reaches an
    illegal opword (0x7300 at 0xcb70) and takes vector 4 (S6 handles illegal
    opwords).
  - So the next blocker for the kernel is misaligned accesses, which the plan
    did not list. Then come the FPU assist (14.7M) and bus errors (17.4M), all
    long before STOP (B5) and SCSI (B6).

**Deviations from the plan:**
- The gsr goes through the front end's reset sequence, not `g_m68k_preload`
  alone. The sequence writes gsr anyway, and its retirement sets the core's
  committed S / mask.
- X needed a new RTL preload (exec.sv, simulation-only).
- A misaligned stop is reported as out of slice.
- The 1M window is the only one Linux offers without misaligned support: it
  ends before interrupts are enabled, so it exercises no device and no
  interrupt. `q8_restore` covers those across a restore.

### Regression after B3, B4 and B8 (2026-11-20)

Final binary: ooo_core c6bb0f4c (m68k_gen 94b9e039, unchanged). Fresh seeds
from 220000 up, one campaign at a time, -j 8:
- uisa: 162/162 plain, `--crack 15` and `--crack 47`.
- directed: 93/93 (fe68k_unit and the 6 new board tests included).
- straight 220000-220063 x 20000: 64/64, 2,251,664 checked.
- `--cf`: 128/128, 644,687 checked.
- `--s5`: 16/16.
- xflush 97: 16/16; with `--cf` 32/32.
- irq every 5, level 0: 32/32, 131,119 interrupts; with `--cf` 32/32.
- xflush 97 + irq 11: 16/16.
- `--no-fold 1 --cf`: 32/32.
- `--mmu` x 5000: 256/256, 2,238,572 checked; with `--cf` 256/256.
- `--afault`: 256/256, 26,434 access faults; with `--cf` 256/256.
- `--afault` + irq 5: 32/32; `--afault --cf` + xflush 97: 32/32.
- `--unc`: 256/256, 427,839 re-runs; with `--cf` 256/256.
- `--unc --afault`: 256/256, 587,168 re-runs; with `--cf` 128/128.
- `--unc` + irq 5: 32/32; `--unc --cf` + xflush 97: 32/32.
- `--unc` + `--crack 6`: 32/32, 10,356 millicode re-runs.
- 0 bad ATC fills and 0 bad U / M checks everywhere.
- Dhrystone 1100: 778,899 cycles, unchanged.

### Status: B5, STOP and the idle warp (2026-11-28)

STOP is not a NOP. `stop #imm` (q800sim `ops.cc`) is privileged (vector 8 in
user state, after its extension word is fetched), loads SR from the
immediate, and then executes nothing until an interrupt above the new mask;
that interrupt stacks the pc after the STOP. Linux's idle loop needs the SR
load: `stop #$2000` is what unmasks interrupts there. In lockstep the wait
matters too: q800sim retires nothing while stopped, and its board time
(`(icnt + idle) * ns_per_insn`) jumps to the next device event
(`idle_until_event`) instead of passing an instruction at a time.

**The core (the C++ front end only; no RTL change).** *Replaced the same
day by a wait in the core's state machine, `STOPPED`: see "B5 revised"
below. The front-end wait described here (`stop_dec`, `stop_ret`) lost a
STOP in the from-reset Linux boot.*
- Decode and predecode select STOP's flow as MOVE #imm,SR's (`0x4e72` ->
  `0x46fc`: millicode `to_sr`, the same 4-byte length, the extension word as
  x2). The routine does the privilege check and `set_sr`; its gsr write
  serializes and holds `be_irq_level` at 0 until it commits, as every SR
  writer's does. `priv_first` (a fetch fault on the extension word) keeps the
  real opword: STOP fetches first, as in q800sim.
- `stop_dec`: decoding the STOP routine's gexit sets it. While it is set,
  decode delivers nothing but an interrupt entry at dpc (the pc after the
  STOP), once `be_irq_level` (the pins above the committed mask) is non-zero.
  The ROB drains and nothing retires meanwhile.
- Restarts: every restart clears `stop_dec`; a restart into the STOP's
  routine decodes its gexit again and sets it. `stop_ret` / `stop_ret_pc`
  record that the newest gexit to retire was a STOP's. A 68k restart at that
  pc (an xflush; the reset sequence's restart for a checkpoint taken during
  STOP: `fe68k::set_reset_stopped`) waits again instead of decoding there,
  with no `irq_hold`. Any later gexit to retire (the interrupt's) clears
  `stop_ret`.

**The harness (`top.cc`).** q800sim's main loop while stopped:
`idle_until_event()`, then a step whose `service_interrupt` calls
`irq_level()` and takes a level above the mask. `m68k_board_after_step`
replaces `m68k_board_step` after a reference step. If the reference is
stopped, it warps (`m68k_board::idle_until_event`), presents the level
(`m68k_board_step`), and repeats until the level is above the mask (or 7),
at most 4096 times per cycle (`g_m68k_idle_wait` carries the rest over). The
level then stays on the pins with the board's time frozen until the core's
interrupt gexit retires, and the existing interrupt step takes it in the
reference (which clears `stopped`). The no-retire watchdog is off while the
reference is stopped. `--q800-restore` of a checkpoint taken during STOP no
longer refuses: the core starts stopped at the checkpoint's pc and the board
warps first (q800sim's next loop iteration). New counts: `M68K Q800 RUN`
ends `..., N stops (M idle warps)`; `M68K BP` has `stop: N decoded, N woken
by an interrupt, N re-armed by a restart, N decode cycles stopped`
(`run_m68k.py` keys `q8_stops`, `q8_warps`, `stops_dec`, `stop_wakes`,
`stop_rearms`).

**Tests** (directed, both against q800sim's console):
- `q8_stop`: VIA1 T1 free-running as in `q8_via_t1`, `stop #$2000` 40 times
  (the mask back to 7 after each wake); a STOP with the level already
  pending (the T1 flag polled at mask 7: q800sim still warps first); a STOP
  in user state (the privilege violation; the handler steps the stacked pc
  past it). It prints the tick count (41), the violation count (1), T1's
  counter and VIA1 T2's. T2 runs one-shot from $ffff across the STOPs, so it
  measures elapsed board time; T1's free-running counter repeats every
  period and cannot. 41 stops, 41 idle warps, 41 interrupts, all equal to
  q800sim's.
- `q8_stop_restore`: the same ELF from q800sim's checkpoint at instruction
  173, taken while stopped on the 21st STOP (STOPs at 33 + 7k; an interrupt
  is no instruction). 21 stops, 1 re-armed by the reset sequence's restart,
  the same console as q800sim's run without a checkpoint.

**Mutants** (each reverted):

| Mutant | Result |
|---|---|
| decode does not hold after the STOP (`stop_dec` never set) | both tests: `M68K MISMATCH: SR system byte` after the instruction past the STOP |
| a restart at the STOP's next pc does not re-arm | `q8_stop_restore` (the same mismatch) |
| a level already pending at the STOP taken without q800sim's first warp | both tests: T2 `F04E` against q800sim's `EFEC` |
| two warps per stopped step | not caught, and equivalent: the second warp finds no new event (the VIA's next event moves only at its update) and adds one instruction's time, which the next warp absorbs (it jumps to an absolute event time) |

**Regression:** the directed set, 141 of 141 (139 and the two above).

**Linux** (a q800sim
checkpoint at 1,092,790,000, from the 818.65M base, 10,422 instructions
before the first STOP), 200M cycles, lockstep:

| From | Checked | Reached | Cycles | IPC | Stop |
|---|---|---|---|---|---|
| 1,092.79M | 53,863,452 | 1,146,652,306 | 200,000,000 | 0.269 | the cycle limit, clean |

On the way: 114 STOPs, 182 idle warps, 114 woken by an interrupt, 488
interrupts, 188,847 device reads, 620,313 line crossers. q800sim's whole 3.0B
boot has 114 STOPs and 182 idle steps (the B8 blocker table), so every STOP of
the boot is in this window and the warp count equals q800sim's. The window
also passes the ESP's first pseudo-DMA access (1,093,328,477 in that table)
with no mismatch, as plain device reads. 1,079 s on the Mac mini.

### Status: B5 revised, STOPPED in the core (2026-11-28)

**The failure.** The from-reset Debian boot (lockstep from reset, not from a
checkpoint) stopped at instruction 1,093,618,869, 41 s into the guest's
boot: `M68K MISMATCH: a7 does not match : rtl 509f90 reference 509f8c after
29d8 : rts`. 0x29d4 is the kernel's idle loop (`arch_cpu_idle`: `stop
#$2000; rts`), its first STOP of the boot. The RTL ran the `rts` while the
reference was still stopped (its a7 one return address short): the front
end's `stop_dec` was cleared by a restart that did not re-arm it (FE stats:
1 STOP decoded, 0 woken by an interrupt, 0 re-armed). Re-arming depended on
the STOP's gexit retirement reaching the front end (`stop_ret`) before any
restart at its next pc did, an ordering between two separate messages from
the core. The checkpoint windows never lost it: a from-reset run takes its
interrupts where the RTL's own timing puts them.

**The design** (the MIPS predecessor's: the core's main state machine halts
and leaves on a wake event). The wait is the core's; the front end no longer
holds decode.
- A STOP still runs as MOVE #imm,SR (`move_sr`). Its gexit at the routine's
  own exit (any outside `exception` up to `trap`; not the gexit of the privilege
  violation it may raise, which runs in the same routine record) carries a
  new uop bit, `uop.vh m68k_stop`: `fe68k.cc fuop.stop` -> `FO_BWB` bit 23
  -> `fe_lane_t.stop` -> `fe_cslot_t.stop` -> `set_flow` -> the core's
  decode queue -> the ROB entry and its meta record. Decode goes on past
  the STOP (the `rts` here); that is wrong path.
- `core.sv` ACTIVE: a head with `m68k_stop` retires as a mispredict does
  (it retires alone, everything younger is squashed, DRAIN, RAT) but makes
  no restart: `r_m68k_stop_pend` sends RAT to the new state `STOPPED` (5)
  instead of ACTIVE, with the ROB, decode queue and RAT clean. The checker
  steps the reference's STOP at that retirement, as before.
- `STOPPED` allocates nothing. Its wake is `m68k_ipl > r_gsr_i` (the level
  above the committed mask, `be_irq_level`'s test: no gsr write is pending
  or allocated there); it restarts the front end at the pc after the STOP
  with `restart_irq`, a new core output (to the model as bit 1 of the DPI
  `restart_mc`), then RAT and ACTIVE.
- The front end's restart sets `irq_hold` (the instruction at a restart pc
  goes before an interrupt) except with `restart_irq`: the interrupt is
  entered first at decode, as every interrupt is (`enter_exc`), and stacks
  the pc after the STOP.
- A checkpoint taken during STOP: the reset sequence's gsr write carries
  `m68k_stop`, so the core goes to `STOPPED` when it retires, at its npc
  (`core.sv` takes a marked non-branch's npc).
- `M68K BP`'s STOP counts are now `stop: N decoded, N woken by an
  interrupt, N started stopped` (`run_m68k.py` keys `stops_dec`,
  `stop_wakes`, `stop_resets`). Decoded counts every decode, wrong path
  included.
- Test-only: `--stop-delay N` presents the level an idle warp found N
  cycles late (the reference stays stopped, the board's time frozen), so the
  core waits in `STOPPED` with no level above its mask before the wake.
  Without it the warp presents the level in the cycle the reference stops,
  and `STOPPED` lasts one cycle.
- `FE68K_TRACE_FROM=N` turns the front-end trace on at the model's Nth tick
  (a long run's failure without its whole trace); the trace's restart line
  shows `restart_irq` and the level.

**Tests.** New: `q8_stop_call`, Linux's idle loop (a `bsr` to `stop
#$2000; rts`, the mask at 7, 40 VIA1 T1 wakes; the stack pointer printed
against q800sim's); `q8_stop_slow` and `q8_stop_call_slow`, `q8_stop` and
`q8_stop_call` with `--stop-delay 30`. `q8_stop_restore` now expects 1
started stopped.

**Mutants** (each reverted):

| Mutant | Result |
|---|---|
| the wake's restart ignores `restart_irq` (`irq_hold` always) | all three STOP tests: the instruction after the STOP retires first |
| no STOP mark on the gexit | the same |
| the privilege violation's gexit marked too | `q8_stop`: no retire (the core waits after the violation, at the handler) |
| `STOPPED` wakes without a level above the mask | caught only by the `--stop-delay` tests (the gsr and a7 mismatches) |

**Regression:** directed 152 of 152; uisa 162 of 162; random `--cf
--misalign` seeds 0-23 clean. Linux, the 200M-cycle window from the 1,092,790,000 checkpoint (B5's) on
the new core: clean to the cycle limit, 53,863,452 instructions checked (the
same as B5's run), 114 STOPs, 182 idle warps, 114 woken by an interrupt,
1,234 s. The from-reset boot, the run that found this, is next.

### Status: the ROM as cacheable, read-only memory (2026-11-28)

Mac OS runs Toolbox code straight out of the Quadra's ROM (up to all of
early boot, a quarter of Finder time), and its VIA interrupt handlers are in
ROM. The harness treated ROM as device space (`m68k_board::is_device`
was everything at or above 0x40000000 but VRAM), so the first fetch from it
stopped the run: `FAIL: a cached read of the Quadra 800's device space`.
Every Mac OS window stopped within 31 instructions.

**The change (harness only).**
- `m68k_board::is_rom`: q800.cc's ROM (1 MiB at 0x40800000) and its alias
  (0x40000000). `is_device` is false there, so the core's fetches and loads
  are plain cacheable memory, filled from the RTL's image like RAM.
- The board's ROM image (a checkpoint's, which q800sim saves) goes into both
  memory images at both addresses, after the RAM and VRAM.
- The reference drops a store to ROM, as q800sim does, and the run stops
  there out of the slice: `a store to ROM at pa ...`, with CACR, TC, DTT0,
  DTT1 and the page's MMUSR and cache mode. The core caches such a store
  (below).
- `bytewise` no longer lists the ROM (it is no device access).
- Test-only `--q800-rom FILE`: an image (at most 1 MiB) as the board's ROM
  with the direct boot (no reset vectors from it, no ROM-boot device
  modes); `run_m68k.py`'s `_rom` key writes it.

**Tests.** `q8_rom`: the caches on; a checksum routine in ROM called at
0x40800000 and at the alias (fetched from ROM, its data read from ROM), a
longword read across a ROM line, and VIA1 T1's interrupt handled in ROM (the
vector jumps there, as Mac OS's VIA handler at 0x40809b60 is) until 3 ticks.
`q8_rom_store`: a store to ROM, expected out of the slice. Mutant: ROM as
device space again: `q8_rom` fails with the Mac OS windows' `cached read of
the Quadra 800's device space`. Directed and random 170 of 170, uisa 162 of
162.

**Mac OS windows** (an ooo_core built against the Mac OS q800sim tree, its
DAFB and ROM-boot device changes; checkpoints of the 7.5.3 CD boot), 40M
cycles each, no MISMATCH or DESYNC in any:

| Checkpoint | Phase | Checked | Stop |
|---|---|---|---|
| 50.3M | ROM, after the RAM test | 883,962 | the cycle limit |
| 70M | ROM, ADB init | 559,331 | a store to ROM (below) |
| 2.45B | ROM SCSI Manager, the CD driver's ID scan | 4,514,759 | the cycle limit |
| 2.75B | System start | 1,498,669 | `rtd #8`: no millicode routine |
| 3.0B | Finder | 5,956,717 | the same |

Before this, each stopped within 31 instructions.

**Open** (both closed 2026-11-29, below).
- The store to ROM at 70M (pc 0x4080d730, pa 0x408764e5) is to a copyback
  page (MMUSR CM 1, TC c000, no TT). A 68040 caches it: the line holds the
  store until it is written back, and the bus drops the write. q800sim,
  with no caches, drops it at once. The core does what a 68040 does, so
  following Mac OS past this needs the reference to keep the store until
  the core's write-back of that line, and the harness to drop the write.
- RTD has no millicode routine (a front-end and millicode gap, not a ROM
  one).

### Status: the 68040's cached ROM stores, RTD, a 64-bit debug tag (2026-11-29)

Closes the two Open items above, and the false positive that stopped the
from-reset Debian boot on 6012f86 in systemd.

**ROM stores on a copyback page (harness only).** On a copyback page with
the data cache on (CACR DE, MMUSR CM 1, from a TT register or the page) the
reference keeps a store to ROM in its memory (sm1), as the 68040 keeps it in
its cache; the core's store sits in its L1D the same way. When the core
writes a ROM line out (an L1D or L2 eviction, or a CPUSH: a MEM_SW to ROM at
the memory side) the write is dropped, as the bus drops it, and the
reference's 16 bytes of that line are reset to the ROM image (sm0's, which
never changed): the line has left the core's caches, so its next read is
the ROM's on both sides. A CINV of the line discards the core's copy and
the reference takes sm0's line (the existing rule), which is the ROM's
too. Any other ROM store (write-through, noncachable or the data cache off)
still stops the run out of the slice, now with that reason:
q800sim drops the store at once, and a write-through 68040 store updates a
cached line as well, so the two would part. The run's `M68K ROM:` line
counts stores kept and write-backs dropped.

Limit: the reference's copy is reset when the write-back reaches memory, not
when the core lost the line. A load that read the stored value from the
core's cache, then retires after that line's write-back, would read ROM in
the reference. The write-back follows an eviction or CPUSH, and the load
would have to be in flight across both, so this has not been seen.

**RTD as a PLA flow (uisa `spec/flows.yaml`).** `RTD #d16` is RTS that then
frees d16 bytes of arguments (callee pops: Pascal and the Mac Toolbox; x86's
`ret imm16`): `ld.32.gd T, 0(a7); addi a7, a7, 4; addi a7, a7, {imm.W@2};
gjr T, 0`. It moved off the millicode list (it had no routine) and
`tools/flows.py` binds its displacement like LINK.W's. The front end sees
the `gjr` through a value loaded from a7 as a return, so the RAS predicts
RTD like RTS. `make pla-gen` regenerated the PLA tables.

**The pipetrace tag is 64 bits.** The from-reset Debian boot on 6012f86
reached systemd ("Welcome to Debian GNU/Linux trixie/sid!", 2.05B
instructions in 9 h, no mismatch), then stopped in the 4-uop decode shadow
(fe.sv FE_SHADOW): a lane equal to the model's in every field but
`tag`, RTL 0, model 1. The model's tag counter wrapped at 2^32 uops and
skipped 0 (its "not tagged" value), while the RTL tags a record's later uops
`tag + step`, which wrapped to 0. The tag is a Verilator-only debug field,
so it is now 64 bits (fe_seq.vh `fe_lane_t` / `pla_rec_t`, fe68k.cc
`fuop.tag`, the high half as fe68k_out field FO_TAG_HI 24) and never wraps;
the uop's `raw_insn` (32 bits, which top.cc reads back at retire) is its low
half, and the model's lookups (`uop_text`, `uop_irq`, `uop_wb_text`) match
the low half.

**Tests.** `rtd`: a loop calls f8 with two longword arguments it frees with
`rtd #8` (and which first calls g, an RTS, so the RAS holds two), and f0,
an `rtd #0`; `ret_mis` 0, a7 back where it started. `q8_rom_cb`: DTT0
copyback over 0x40xxxxxx; line X stored, read back (the stored value),
CPUSHed, read (the ROM's); line Y stored, read back, CINVed, read (the
ROM's). Not run on q800sim, which drops the stores at once. Mutant: the
write-back not dropped: `q8_rom_cb` reads `pushed=12345678`, not the
ROM's word.

### Status: CPUSHP / CINVP over an 8 KB page (2026-11-29)

Mac OS runs with 8 KB pages (TC c000). At the 2.75B checkpoint it pushes a
page with `cpushp bc,(a1)` (0xf4f1) and the CPUSH memory check stopped the
run: line 0xb3000, 4 KB into the 8 KB page at 0xb2000, still held the old
data in the RTL's memory after the push (a watch run showed the reference's
store of 0x2004 there). The 68040's CINVP / CPUSHP page is TC.P's page, and
the checker already sized it so; the L1D's page walk (r9999's XPG_INV walk,
reused) was a fixed 4 KB (`LG_PG_SZ` 12), and so was the front end's L1I
page invalidate. Linux runs 4 KB pages, so it never showed.

**The fix.**
- core.sv: a uisa page op latches `flush_pg_8k` = `g_mmu_regs.tc[14]` with
  its address and holds it for the walk, like `flush_discard`; r9999's
  injected XPG ops clear it. core_l1d_l1i.sv wires it to the L1D.
- l1d.sv: `r_pg_off` has one more bit. The walk starts at the page's base
  with PA bit 12 cleared when `flush_pg_8k`, and ends after 512 lines
  instead of 256 (`w_pg_last`). Each line is handled as before (MEM_WB /
  MEM_INVL / MEM_PGDROP to the L2).
- fe68k.cc `l1i_invalidate`: a page is 8 KB when the model's TC.P is set.

**Test.** `cpush_pa_8k` (8 KB pages, the PA at another L1D colour) only
stored at +0x130, in the first 4 KB. Its CPUSHP and CINVP now also store a
line at +0x1130 and read it back around the cache. Mutant: the walk kept
at 4 KB fails `cpush_pa_8k` with `line af130 in the RTL's memory is not the
reference's`.

### Status: instruction fetch from cache-inhibited memory (2026-11-29)

With the 8 KB walk fixed, the 2.75B window ran on to `FAIL: a cached read
of the Quadra 800's device space (pa 800c1c70)`. Mac OS sets ITT1 =
0x807fc040: NuBus space 0x80-0xff, transparent, CM 10 (cache-inhibited).
After an `rts` at 0x800c1c68 the front end prefetched the lines after it
(0x800c1c70-0x800c1ca0, 0x800c21e0-f0). In ITT1 they are untranslated, so
they went out as cacheable L1I fills to empty NuBus space. The reference
never ran there: wrong-path prefetches. The defect was that instruction
fetch ignored the cache mode: every fill was cacheable (core_l1d_l1i.sv
forced `l1i_mem_req_cacheable` in m68k mode), though the L2 already reads
an uncached L1 request around itself (UNCACHE_LOAD, with `rsp_bad`).

**The rule**, as r9999 (55c6fe6) and superdupersparc (814572c) fixed their
L1Is: an uncached fill is used once. The L2 holds no uncached line, so it
cannot drop an L1I copy of one when a store comes; a kept line would run
stale.
- fe68k.cc: the first ITT that matches gives the cache mode (CM 1x
  inhibited), else the ITLB entry's, from the walk's MMUSR; TC.E clear and
  no ITT is cachable. An inhibited block (`fblock nc`) never looks in the
  L1I, shares only another uncached fill of its line, and is requested
  uncached (`FO_REQ_NC` 43). Its response fills the waiting uncached blocks
  with their bytes and predecode and is never installed. A bus error faults
  them (decode raises the fetch fault only if it reaches one).
- fe.sv: the fetch queue carries the bit (`ifill_req_nc`), and the
  L2's `rsp_bad` comes back to the model as bit 4 of the response's tag.
  core_l1d_l1i.sv: `l1i_mem_req_cacheable = !ifill_req_nc` in m68k mode.
- top.cc: an uncached 16-byte line read of device space is an instruction
  fetch (data accesses to the board are 1, 2 or 4 bytes). Fetch runs ahead
  of the program, and the board's reads have side effects and are replayed
  into the reference, so it never reaches the board: a bus error, as empty
  NuBus space answers (`M68K IFETCH:` counts them). Code run from a device's
  registers is not modelled (its fault would part the core from the
  reference). The FE line adds `uncached fetch: N lines, M bus errors`.
- A fetch bus error that decode reaches raises the access fault the way an
  MMU fetch fault does; the 68040's frame for a bus error differs (not yet
  seen: so far they are all wrong-path).

**Tests.**
- `q8_nc_smc`: ITT0 over region 0x00 with CM 10, so all code is fetched
  uncached (905 lines). A subroutine's `moveq` is patched through the data
  side twice, each time followed by `cpush dc` on its line (which leaves
  the L1I alone), and each call must run the patched code. Mutant: the
  uncached line kept in the L1I and hit: `d3 rtl 5 reference 9`, the
  stale-line bug the sibling repos fixed.
- `q8_nc_prefetch`: Mac OS's case. A routine at the last word of a
  translated page whose next page maps empty space (PA 0x60000000) with
  CM 10. Fetch runs past its `rts`: 4 uncached fetches, 4 bus errors, none
  decoded. Mutant: the cache mode ignored: `a cached read of the Quadra
  800's device space (pa 60000000)`.

### Status: B6, SCSI disks through the ESP's pseudo-DMA (2026-11-28)

**No core or harness change was needed.** The Quadra's ESP has no DMA
engine: data moves through its pseudo-DMA window (`0x50010100`, q800sim
`esp_t::pdma_read` / `pdma_write`, big-endian bytes, words or longwords), so
the driver's transfers are plain device loads and stores. B2's device path
already carries them: each access is made non-speculatively (at the ROB head,
or in B0's serialized re-run for a flow such as `move.l (pdma),(a0)+`), the
board serves it, and the reference replays the read or compares the write.
The board's disks come from `--scsi-disk` (B8). The work here was the
evidence.

**Tests** (directed, 143 of 143 with the rest; `run_m68k.py`'s new `_disk` key writes a disk image
fresh for each run, one for ooo_core and one for q800sim, since both write
to theirs; `scsi_disk()`: 128 blocks, byte i = 7i + 13(i >> 9)):
- `q8_scsi`: the ESP driven as q800sim's model takes it. Each command:
  IDENTIFY and the CDB into the FIFO, SELECT WITH ATN, the count, TRANSFER
  INFORMATION with DMA, 512 bytes through the PDMA window, INITIATOR COMMAND
  COMPLETE (status and message from the FIFO), MESSAGE ACCEPTED. The
  commands:
  - TEST UNIT READY: CHECK CONDITION (02), the target's power-on unit
    attention, which answers the first command after a reset;
  - READ(10) of block 3 with word reads;
  - WRITE(10) of a pattern to block 5 with word writes;
  - READ(10) of block 5 with Linux's longword `move.l (pdma),(a0)+`.
  The checksums (4227257C, E1D16EF7) are the disk's and the pattern's, the
  console equals q800sim's on its own disk copy, and the RTL's disk image
  holds the pattern in block 5 afterwards. 511 device reads, 430 writes.
- `q8_scsi_odd`: READ(10) by longword moves into an odd buffer, with CACR.DE
  set as Linux sets it. Every store is misaligned, and 32 of them cross a
  line. Since MA's in-line unaligned accesses the device read stays one
  aligned access and the store is the L1D's: 0 misaligned re-runs, 64 line
  crossers, the checksum q800sim's. This retires most of MA's open point that
  `mac_esp`'s PIO loops would stop on a misaligned buffer. What is left: a
  store that crosses a page, or one to an uncached buffer, still re-runs the
  instruction and would read the PDMA window twice (out of the slice). At
  reset (CACR.DE = 0) every data access is uncached, which is how the first
  version of this test found that rule.

**Linux.** B5's run from 1,092.79M passes the ESP's first pseudo-DMA access
(1,093,328,477) clean. The benchmark windows run with three disks attached.

### Status: B7, SONIC DMA coherence (2026-11-28)

**Before.** q800sim's SONIC reads and writes memory through `sonic.dma`,
which in q800sim is the CPU's RAM. Hosted in ooo_core, that was `q800_t`'s own
RAM: a third copy, which neither the RTL (sm0) nor the reference (sm1) uses.
The SONIC's descriptors, CAM and frames came from stale memory, and its
writes reached no one.

**Now (`top.cc`, `m68k_board::set_dma`).**
- **Reads** (descriptors, the CAM, the receive resource area, transmit
  frames) come from the reference's memory: architectural memory as of the
  instruction the reference last stepped, which is the memory q800sim's SONIC
  reads at that instruction count. This models a coherent bus.
- **Writes** (received frames and their FCS, receive and transmit status)
  land in the reference's memory at once, and in the RTL's image through the
  SPARC board's `rtl_dma_hook`. That queues 16-byte lines; each is snooped
  out of the RTL's caches (l2.sv `snoop_req`, WBINV) before its bytes are
  written, so a CPU-dirty part of a line is written back first and the DMA's
  bytes win.
- **Completion** (`sun4m_t::dma_busy`'s rule). While lines are queued, the
  RTL gets no device-read answer and no IPL. A device read is NACKed
  (`mem_rsp_retry`, the L2's MBus relinquish-and-retry); the L2 serves the
  snoops from IDLE and re-issues it. The first version stalled the answer
  instead, and deadlocked: the L2 takes a snoop only in IDLE, and it was
  waiting for the read. A driver that learns of the DMA from the device or an
  interrupt therefore reads the new bytes.
- **Not covered:** an RTL load that ran speculatively from a line still
  queued, past a held device read. The L1D squashes no load on an
  invalidate. Linux reads its SONIC descriptors uncached and CINVs receive
  buffers, both after the device read; the tests serialize (a MOVE to SR)
  before they read what was received.
- New line: `M68K Q800 DMA: N bytes read, N bytes written, N lines snooped,
  N still queued, N device reads retried`. Test-only options: `--dma-skip N`
  (the Nth line lands with no snoop) and `--dma-slow N` (each snoop is
  offered N cycles late).

**Tests** (directed, 147 of 147 with the rest). The SONIC runs in MAC
loopback, with no network: RCR LB0 and promiscuous, 32-bit descriptors as
Linux's macsonic sets them, one receive resource, two receive descriptors
and one transmit descriptor. TXP sends the frame; the receiver writes it back
into RAM.
- `q8_sonic`: a 60-byte frame, 12 lines snooped. The receive status (1203),
  the count (64), the cleared in-use word, the transmit status (81) and the
  checksum of the received bytes equal q800sim's.
- `q8_sonic_big`: 1514 bytes, 104 lines; the same checks.
- `q8_sonic_slow`: `q8_sonic_big` with `--dma-slow 40`, so the ISR poll's
  device read comes while lines are queued: 724 retries, then clean.
- `q8_sonic_skip`: the received buffer is read into the cache first, and
  `--dma-skip 1` drops the first line's snoop. Caught: `M68K MISMATCH` on the
  load of the stale received byte.

**Mutants** (reverted): the device-read hold removed. `q8_sonic_slow`
fails with `M68K MISMATCH: d3 ... rtl 0 reference 1203` (the received
status read stale). The other SONIC tests pass, since without the slowdown
the snoops finish before the poll's read gets out.

**Linux:** from q800sim's checkpoint at 1,026.7M through the macsonic probe
(its first register access at 1,026,737,872), 10,417,539 instructions clean
to 1,037,117,403. The probe makes no DMA (0 bytes): it reads registers and
the PROM. The CAM load and the receive resources come when eth0 is opened,
and this boot does not configure it. The DMA path is so far proven by the
directed tests only.

### Status: CPUSH / CINV of the D-cache by PA (2026-11-28)

The 64 KB L1D is indexed by VA: 4096 sets of 16 bytes, so bits 15:12 are a
colour that the PA does not determine. A 68040 CPUSH / CINV names a PA, and
the L1D's FLUSH_CL / FLUSH_PG look at the PA's own index. The L2 records each
L1D line's colour (`pidx`) and probes a copy at another colour for the
L1D's MEM_INVL, MEM_PGDROP and fills (`w_alias`).

**Which ops were affected.**

| Op | Before | Now |
|---|---|---|
| CINVL | MEM_INVL for the PA always: the L2 probes the other colour | unchanged |
| CINVP / CPUSHP | each line not a dirty hit at its index goes to the L2 as MEM_INVL / MEM_PGDROP | unchanged |
| CPUSHL | a dirty line at the PA's index was written back whatever its tag (an unrelated line); otherwise nothing went to the L2, so a dirty copy at another colour, or a dirty L2 copy, never reached DRAM | `l1d.sv` FLUSH_CL: a dirty tag hit is written back (MEM_WB) as before; anything else sends MEM_INVL for the PA, and the L2 probes the L1D copy out at its colour and writes what is dirty to DRAM before dropping the line |

**Why it was invisible.** Nothing in the run reads DRAM around the caches.
Uncached loads probe the L1D, the SONIC reads the reference's memory (B7),
and the halt flush pushes everything. Two checker changes make it visible:
- **After a CPUSH of the D-cache** (line or page, the PA in An), once it
  retires, top.cc compares the RTL's memory image (DRAM) with the
  reference's memory for every line it covered. A miss is `M68K CPUSH: ...
  not the reference's` (a run_m68k.py failure line). New counts: `M68K
  CINV: N dirty L1D lines discarded ...; N lines in memory checked after a
  CPUSH`.
- **CINV discards in m68k mode.** A dirty line CINV drops in the L1D
  (`l1d_discard`, at the PA's own colour) is lost, as on a 68040, but
  q800sim has no caches and keeps it. The uisa path made the reference take
  the RTL's memory for such a line; the m68k path never did, so a same-colour
  CINVL of a dirty line was a MISMATCH. It now applies them at the
  instruction's end, after the L2's MEM_INVL has put any dirty L2 copy in
  DRAM. (A copy CINV meets at another colour is probed out by the L2, which
  writes it back: no discard, and no difference from q800sim.)

**Tests.** New directed `cpush_pa` / `cpush_pa_8k`. Region 0x40 is
translated with VA page k mapped to PA page k + 5, so bits 15:12 (the
colour) differ. A longword is stored through each VA (copyback, dirty at
the VA's colour); then CPUSHL, CINVL, CPUSHP and CINVP of the D-cache, each
by the PA; then DTT1 maps region 0x00 noncachable and the PAs are read
around the L1D. 257 (4K pages) and 513 (8K) lines are checked after the
pushes.
- Before the fix: `M68K CPUSH: after the push at 10142, line a5130 in the
  RTL's memory is not the reference's`.
- The first version of the test used `ACC_PA + k * page`. With the 64 KB
  L1D that is the VA's own colour, since `ACC_PA` has 0 in bits 15:12. It
  found the CINV discard gap above instead. `smc_l2`'s "another colour"
  mapping has the same property, so it has not been testing another colour
  since the L1D grew to 64 KB.

**Also fixed here (a regression from MA, 3a361ab).** exec.sv's in-line rule
(fault only a page crosser) applied in uisa mode too, where the uisa ISS
stops at every misaligned access: 8 uisa tests failed (`misalign`,
`long_flow_fault*`, `wb_misalign_*`, `icq_uncached_fault`). exec.sv now takes
`m68k_mode`, and the rule applies only in m68k mode. The uisa tests: 162 of
162.

**Regression:** directed 149 of 149; `--misalign --cf` seeds 0-23 clean;
uisa tests 162 of 162.

**A checker false positive, fixed later the same day.** That regression
left out the default random programs (`run_m68k.py`'s `rand_0`-`rand_15`,
which run CPUSHA/L/P): all 16 then failed `M68K CPUSH`. The check decoded
the opword before the reference's step and checked memory whatever the step
did, but most of those CPUSHes run in the programs' user-state segments,
where both machines take the privilege violation and push nothing (`rand_0`:
`cpushp (a5)` at 105d2, 0xf475; a `move.b` to 8d14c four instructions
earlier was still, correctly, only in the RTL's cache; in the whole run the
core serialized one cache op). The check now runs only for a push the
reference executed: in supervisor state, its step ending at pc + 2. It
still checks 500-1,000 lines per random program. Then: the default random
set 16 of 16, directed 152 of 152, `--cf --misalign` seeds 0-23 clean, uisa
162 of 162. Its failure line now names
the opword, the length and the base, and prints both copies of the line.
Debug aids added on the way were removed.

### Status: MA, unaligned accesses in the L1D (2026-11-28)

**Decision (user, 2026-11-28).** Handle unaligned accesses the way rv64core
does, with line crossers in the L1D's state machine too:
- an access that stays in its 16-byte line is one access at any byte
  offset;
- one that crosses into the next line of the same page is made in two
  port-1 passes;
- only a page crosser (two translations) or an uncached unaligned access
  takes the flush and re-run.

benchmark showed the re-run on every misaligned access was the largest
user-code cost (up to 94 re-runs per 1K instructions in bench E, from m68k GCC's
2-byte alignment of ints and pointers in structures).

- **exec.sv.** A guest access's `bad_addr` is now a page crosser only
  (`w_bad16` / `w_bad32` / `w_bad64` with `w_pgend`: its line is the last
  of a 4K page). Hidden-space accesses (uisa mode, millicode temporaries)
  and CAS keep natural alignment.
- **In-line accesses (l1d.sv).** The line is already bytes in address
  order (byte k at 8k+7:8k), so:
  - loads shift the line right by the byte offset (`t_sh2`, `t_sh`) and
    byte-swap the low N bytes;
  - port 1's SB / SH / SW / SD write the store's bytes under its byte mask;
  - LD / SD's mask is `0xff << addr[3:0]`.
- **Line crossers (`xcross`: the access's mask runs past the line,
  `make_mask_hi`).**
  - Port 2 never fast-hits, forwards or direct-fills one: it goes to the MQ
    (a load with a cache-owned block, answered by port 1).
  - Port 1's first pass is the ordinary hit / miss / reload on its line.
    When it hits, a load keeps the line (`r_xlo`), and a store writes its
    first-line bytes (the low half of `t_st_place` / `t_st_mask32`).
  - The same request is then re-injected (`t_xre`: addr + 16, set + 1; no
    MQ pop that cycle) as the second pass (`r_xhalf`). That pass again hits
    or misses and reloads as usual. When it hits, a load answers from
    `{line, r_xlo} >> offset`, and a store writes the rest and frees its
    slot.
  - The fill bypass is off for crossers.
- **Ordering.**
  - The store buffer keeps a crosser's next-line mask (`r_sb_mask_hi`) and
    matches loads line by line; a crosser never forwards, so the load waits
    for the drain.
  - The MQ keeps a crosser store's next-line mask (`r_mq_mask_hi`) for port
    2's busy check of set + 1.
- **Uncached accesses.** An unaligned guest access the translation makes
  uncached (`w_unal2 && !cached`, port 2, once the ATC answer is in) faults
  with `bad_addr` and takes the MA re-run below, so a device still sees
  naturally aligned byte pieces.
- **Faults match q800sim.** An access within a page has one translation:
  FA is its address, MA clear, SIZE its own.
- **Counting and tests.**
  - `M68K MISALIGN` adds "N line crossers in two l1d passes" (DPI
    `l1d_xpass`; run_m68k.py `mis_xpass`).
  - `mis_cross` tests crossing stores followed by loads of either line's
    bytes, crossing loads over pending stores, cold lines, RMW, CMPM and
    MOVEM.
  - Two mutants are caught: a second-pass store that writes nothing, and a
    store-buffer match that ignores the next line.
  - The re-run predictors moved to `mis_xpass` where the test no longer
    re-runs (`mis_divl`, `mis_xflush`).
- **Timing (not checked on the FPGA).** The port-2 load path goes from a
  4:1 word select to a 16-position byte shift; port 1 has a 32-byte window
  shift and the store buffer three line compares per slot.

### Status: MA, misaligned data accesses (2026-11-20)

**Decision (user, 2026-11-20).** A misaligned guest data access faults when
it reaches the ROB head, the pipeline flushes, and the instruction re-runs
alone (B0's serialized re-run) with each access split into naturally aligned
pieces. No predictor: every misaligned access pays the drain. Instruction
fetch is unchanged (an odd pc is still an address error), and uisa mode is
unchanged (a misaligned access still halts there, as the uisa ISS's
`STOP_MISALIGN`).

**The core (`core.sv`).**
- `w_m68k_misal`: `mem_address_not_aligned` at the ROB head in m68k mode
  (exec.sv's `bad_addr`; the l1d made no access, no store-buffer data). It
  takes B0's path: nothing of the ICQ instruction commits, WRITE_EPC restarts
  at the faulting uop's own pc (the 68k pc of a PLA flow or long flow, the
  millicode pc of a routine's word: `r_exc_gflow`, `r_trap_upc`,
  `restart_mc`), and `r_gflow_ser` is set until the 68k instruction's
  `insn_end` retires. `w_take_trap` excludes it.
- A new port `be_exc_mis` (a pulse with the ARCH_FAULT, as `be_exc_req`;
  `be_exc_pc` is the restart pc, `be_exc_acc[1]` whether it is a millicode
  pc) tells the front end; `fe.sv` hands the model `exc_req` 4 (68k pc)
  or 5 (millicode pc). `core_l1d_l1i.sv` wires it.
- A new uop / ROB field `mis` (uop.vh): [3] a byte piece of a split access,
  [2] not the access's first byte, [1:0] the whole access's SSW SIZE. The
  front end sets it (lanes: `FO_BWB` bits 20:17; `fe.sv r_l_mis`, on both
  core uops of a `--crack`ed millicode piece). The access-fault assist's SSW
  takes SIZE from it and sets MA (0x800) for a piece other than the first
  (`w_afault_size`, `w_afault_ma`).
- **A latent B0 + W5 gap, fixed.** W5's partial-store commit (the stores
  before the oldest faulting uop of the faulting ICQ instruction commit when
  the fault is a guest access fault) lived only in ACTIVE's `w_flow_disc`.
  A serialized re-run takes its faults in WAIT_FOR_SERIALIZE_AND_RESTART,
  whose discard path dropped those stores. `t_disc_st_commit` is now raised
  there too. B0 never needed it (its tests' faulting re-runs had no store
  ahead of the fault); a split store does (mutant 1 below).
- A DPI `m68k_misal_rerun(pc, mc, va)` counts re-runs for the checker.

**The front end (`fe68k.cc`, `fe68k_scope.hh`).**
- `mis_pending` from `exc_req` 4 / 5 to the restart at that pc (and space);
  then `mis_mode`: decode splits every 2- and 4-byte access of the 68k
  instruction until it delivers the instruction's `insn_end` (a PLA flow's
  last uop, a routine's gexit). A restart into the same routine keeps it; a
  restart to a 68k pc ends it (an access fault's, an xflush's: the next
  misaligned access just re-runs again). For a millicode re-run decode
  restarts at the faulting word, so the words before it (retired) are not
  repeated and every word after it, to the gexit, is split.
- **Pieces are bytes** (`split_mis`, `mis_split_one`). Decode does not know
  the address, and a byte is naturally aligned at any address; the core
  needs nothing new (no piece-merging datapath, no store-buffer change). In
  ascending address order:
  - `ld.32 rd, d(b)` -> 4 x `ld.8u` + `slli` / `or` merges (10 uops); `ld.16s`
    starts with `ld.8s` (sign extension for free); the register is written
    by the last uop only.
  - `st.32 rd, d(b)` -> `srli` T0/T1/T2 first, then 4 x `st.8` (7 uops), so
    the stores can make a chunk of their own.
  - `st.N.pre` / `.post` (pushes, -(An) / (An)+ stores): the pieces at b + d /
    b, then `addi b, b, d` (the old b throughout); a displacement whose last
    byte does not fit 16 bits takes `addi TA, b, d` first.
  - `ld.c` / `st.c` (probe-guarded millicode) -> `ld.c.8u` / `st.c.8`.
  - Temporaries: the reserved specifiers 55-63 (uop.vh: 50-53 are the return
    stack, 54 the crack modes'), which no flow or routine names.
    `low_guest_write` now counts only 32-49 as guest state.
  - Locked accesses are not split (`mis_locked`: a misaligned CAS / CAS2 is
    out of the slice). They are out of the slice already (the front end
    delivers no cas flow; TAS is a byte).
- **Why bytes match q800sim exactly.** q800sim (cpu.cc `mem_read` /
  `mem_write`) makes an access that stays in one 4K page as one access (one
  translation: a fault there has FA = its address, MA clear, SIZE its own),
  and one that crosses a page byte by byte (`access1` per byte; a fault on
  byte i > 0 has FA = that byte's address and MA set, SIZE the whole
  access's). The core's pieces go in the same order and each makes its own
  ATC lookup, walk and fault, so the first piece to fault is q800sim's byte:
  for a non-crossing access that is piece 0 (FA = the address, MA clear);
  for a crossing one it is the first byte of the bad page (FA = the page
  start, MA set). A piece never crosses a line or a page.
- **Stores.** A store piece commits only when its ICQ instruction does, as
  any store. A fault on a later piece commits the pieces before it (W5's
  partial-store commit, and every earlier chunk of the split flow has
  retired): q800sim writes the bytes before its fault and keeps them. A
  read-modify-write then restarts (after the handler) by reading those new
  bytes back: q800sim's behaviour (a real 68040 would retry differently;
  matched, as W5 matched q800sim's quirks). A store-only split flow (MOVEM
  to memory, MOVE to memory) may retire store chunks before its last chunk,
  as S5's long flows already do: no interrupt or xflush lands between chunks,
  and a fault in a later chunk leaves them written, as q800sim does.
- **The point-of-no-return rule** (`mis_sink`, then `chunk_flow`). A split
  flow is usually longer than an ICQ instruction (FLOW_MAX 8), and P1 / P4
  want every access before the first guest write. `mis_sink` moves each uop
  that writes guest state ahead of the last access to just after it, keeping
  their order, when nothing it passes reads what it writes, writes what it
  reads or writes, or uses its flags:
  - a register a temporary it reads is overwritten by a later uop (WAR):
    that writer takes a fresh temporary instead (`rename_dst`);
  - a flag-setting op whose result the accesses need (ADD.L Dn,(An)'s sum):
    its `.nf` twin computes the value into a fresh temporary where it stood
    (a tied form, rd = rs1, copies its source there first), and the op moves
    past the last access, where it writes its register and the flags;
  - a guest register written ahead of an access that reads it (UNLK's a7):
    `rename_from` (S5's P2 repair: a free x register, copied back at the
    end).
  The flow computes the same thing, and a fault on a piece finds the guest
  state untouched (q800sim's `exec_one` restores it). `chunk_flow` then cuts
  it (and runs S5's own repairs); a split flow it cannot cut is a stop
  ("a misaligned access whose split flow ... breaks the point-of-no-return
  rule", counted) -- none in any campaign or in Linux.
- **Millicode.** A misaligned word (one uop) becomes 4-10 uops, one or two
  ICQ instructions at the word's pc through the sequencer queue. A restart
  inside them is at the word's pc, which runs again whole. Under `--crack
  2 / 4` (fe.sv `mc_crack` cracks millicode accesses into two core
  uops) they go four to an ICQ instruction (`fe68k::set_mc_crack`, from
  top.cc).
- **Bitfields.** W5's SSW patch for a bitfield opword (q800sim's `bitfield()`
  is byte-wise: SIZE byte) now also clears MA (`andi 0xfffff79f`): its byte
  accesses never set MA.

**Uncached and device accesses.**
- The re-run is serialized and B0's `ser_order` makes each piece wait for
  every older uop of its instruction to complete cleanly, so uncached pieces
  go out in program order, one at a time (`mis_unc`).
- A device sees the byte pieces. q800sim makes the misaligned access as one
  bus access, and its board composes a wider access from bytes for the
  byte-wide devices (q800.cc `io_read` / `io_write`: VIA1 / VIA2, the SCC, the
  ESP's registers, unmodelled I/O; the ROM, the SONIC's PROM). There the
  pieces do exactly what q800sim's access does. `m68k_board::bytewise(pa)`
  names those regions; the checker (top.cc) replays a reference read of N
  bytes from the RTL's N byte reads at ascending addresses, and compares the
  RTL's byte writes against the reference's one write split into bytes
  (`M68K MISALIGN: ... device accesses as byte pieces`). Every access of a
  re-run instruction is split, aligned ones too (decode does not know which
  is misaligned), so this also covers an aligned device access in an
  instruction with a misaligned one.
- Out of the slice (the checker stops: `M68K NOT IN SLICE`):
  - byte pieces in a region that does not compose from bytes: the SONIC's
    registers (byte writes ignored), the ESP's pseudo-DMA port (sized), the
    DAFB, the machine ID;
  - a device read ahead of a misaligned access in one instruction
    (`q8_mis_devfirst`): the first attempt is a B0 re-run that reads the
    device, then the misaligned access re-runs the instruction again, which
    reads it a second time (q800sim reads it once). Device writes go out
    after retirement, so never twice. The checker notices a device read
    still queued when the misaligned re-run starts.
  - the side-effect test device without a board: its registers are not byte
    composable (TICK counts reads); no test splits an access to it.

**Checker and tools (`top.cc`).** A new line `M68K MISALIGN: N misaligned
re-runs (M in millicode, L across a line, P across a page), I instructions
split, W millicode words split, B byte pieces, S stops, D device accesses as
byte pieces` (`run_m68k.py` sums it: `mis_reruns`, `mis_reruns_mc`, ...),
and the count in `M68K Q800 RUN`. `M68K_WATCH=<hex address>` prints the
reference's reads and writes over that address (pc, a4, a7). A run that
ends with device accesses left over lists them. `STOP_MISALIGN`'s
out-of-slice stop stays for uisa-style stops but no longer happens in m68k
mode.

**A Linux blocker on the way (`flags_repair`, fe68k_scope.hh).** With
misaligned accesses running, Linux stopped at 7,359,619 on DIVSL.L
<ea>,Dr:Dq (32-bit, Dr != Dq), a 12-uop PLA flow that was never in the slice
("flags read and then written before the last chunk (P2)": `divs.32` keeps
N Z V on a zero divisor or an overflow, so it reads the flags it writes, and
it sits in the first chunk). `chunk_flow` now tries, when the cut fails on
P2's flags, the same `.nf`-twin move as `mis_sink`: the twin computes the
quotient where the divide stood (it traps on a zero divisor as the divide
does, so the zero-divide assist is unchanged), the reads of its register
take the twin's, and the flag-setting divide moves to the flow's end. Only
flows that failed the rule change; the generator now draws DIVSL.L too
(`mis_divl` covers overflow and a zero divisor).

**The generator (`m68k_gen --misalign`, `run_m68k.py --misalign`, names
`mis<mode>_<seed>`: `misrand`, `miscf`, `mismmu`, `misafault`, `misunc...`).**
- The reference's and the flow model's misaligned accesses are no longer
  rejected (and the access-fault rule "the stack pointer 4-aligned at the
  fault" goes: the format 7 frame's longwords re-run split).
- `data_addr` (both generators) moves half of the address-register values to
  `mis_addr`: an offset 1-3, the last bytes of a 16-byte line, or the last
  bytes of a 4K page (accesses there cross into the next page, which
  `--afault` breaks now and then). Displacements may be odd. a7 stays even.
- Every instruction's scope is its split re-run's as well
  (`fe68k::scope_mis()`): its split flow must be deliverable whether or not
  its accesses turn out misaligned (the flow model's accesses and the
  reference's differ: q800sim's bitfields are byte-wise).
- Without `--misalign` no draw is added: every other mode's programs are
  unchanged by MA. (`flags_repair` widens the slice, so the S5-S6 pools now
  include DIVSL.L, and seeds draw differently from before MA.)
- About one checked instruction in 10 is re-run in a straight `--misalign`
  campaign (213,134 re-runs over 2,139,012), one in 7 in `--cf`; 6.6% of the
  straight campaign's re-runs cross a page.
- The `--cf` generator set `scope_mis` only after its own entry point, so its
  first `--misalign` campaigns drew two MOVEMs the split cannot deliver (a
  memory-indirect EA's pointer load before stores: P3, below); fixed, and the
  `--cf` campaigns rerun.

**Directed tests (`directed.py`).**
- `mis_basic`: word / longword loads and stores at offsets 1, 2, 3, 0xd,
  0xe, 0xf (across lines) through (An), (An)+, -(An), d16, (d8,An,Xn),
  abs.W / .L; memory to memory; read-modify-writes; CMPM; MOVEA. 189
  re-runs. `mis_xflush` is it under `--xflush-every 13`.
- `mis_fwd`: a misaligned read-modify-write across a page, then a load of
  the bytes it stored (store-to-load forwarding from byte pieces).
- `mis_fault` / `mis_fault8k` (acc_fault's environment; h_acc records EA,
  SSW, FA): loads and stores across pages, the second page invalid or W
  (MA, FA = the page start), the first page invalid (no MA); a misaligned
  fault inside a page; read-modify-writes across a W page and a load of what
  they stored after the restart (the partial commit); MOVEM .L / .W across a
  page from a misaligned base; MOVES under SFC / DFC 1 and 5, MOVE to CCR,
  DIVU.L across a page (millicode); a supervisor stack at 2 mod 4 (the
  faults' format 7 frames and a TRAP's frame split in the exception
  routine); user state on a W page (TM 1). 49 access faults, 136 re-runs (13
  in millicode, 91 across a page).
- `mis_mc`: millicode at odd and 2 mod 4 addresses -- MOVES, MOVE to / from
  SR and CCR, DIVx.L 64-bit and DIVx.W, register-operand bitfields and
  BFFFO, TRAP / TRAPV / a zero divide / RTE / BSR / RTS / PEA / LINK /
  UNLK / MOVEM on a 2 mod 4 stack; `mis_mc_crack` under `--crack 6`.
- `mis_divl`: DIVx.L / DIVxL.L with misaligned operands, overflow and a zero
  divisor.
- `mis_irq`: `mis_basic` and `mis_mc` under `--irq-every 5`: no interrupt
  lands inside a re-run (`irq_hold` at the restart pc, `seqq` between
  chunks).
- `mis_unc`: misaligned accesses to noncachable RAM (DTT1 CM 10).
- `mis_cas`: a misaligned CAS (out of the slice).
- `q8_mis` (board): misaligned word and longword reads of VIA1 / VIA2
  registers and the SCC, misaligned writes to VIA2, an aligned device write
  in an instruction whose read is misaligned (split too), VRAM across a
  line, RAM across a page; 8 device accesses as byte pieces.
  `q8_mis_devfirst`: the device-read-then-misaligned case (expects the
  out-of-slice stop).

**Mutants** (in an APFS-clone copy of the tree, each build checked by its
`ooo_core` md5; the misalign directed tests: `mis_basic`, `mis_fwd`,
`mis_fault`, `mis_fault8k`, `mis_mc`, `mis_mc_crack`, `mis_irq`,
`mis_xflush`, `mis_unc`, `q8_mis`, `mis_divl`; built before `flags_repair`,
which touches none of them):

| Mutant | Mechanism | Result |
|---|---|---|
| no partial-store commit in WAIT_FOR_SERIALIZE (the pre-MA state) | store pieces before the fault | caught: `mis_fault` / `8k`, CCR after an RMW across a W page restarts (it re-reads the bytes q800sim wrote) |
| SSW MA never set | fault frame | caught: `mis_fault` / `8k`, `d6` 0x70080545 vs 0x70080d45 |
| SSW SIZE from the piece (byte), not the access | fault frame | caught: `d6` 0x...d25 vs 0x...d45 |
| front end: MA on the last piece instead of every piece after the first | fault frame | caught: `d6` 0x...505 vs 0x...d05 |
| FA of a piece aligned down to its longword (the wrong piece's address) | fault frame | caught: `d5` 0x40001ffc vs 0x40001fff |
| `mis_sink` moves a uop past a reader of what it writes | split flow (PNR sink) | caught by 9 of 11 tests (registers, CCR, memory) |
| re-run restarts at the 68k instruction, not the faulting millicode word | re-run restart | caught by 6 (`mis_mc`, `mis_irq`, `mis_divl`, `mis_fault`: run-away / wrong pc / gsr) |
| `r_gflow_ser` not set by a misaligned access (re-run not serialized) | serialization | not caught, as expected: a split cached flow is correct unserialized, and an uncached piece then takes B0's GFAULT_FLOW and a serialized re-run (which re-splits on the next misaligned fault). Serialization is the chosen cost model, not needed for correctness |

The "store visible before commit" direction cannot be mutated observably
here: a flow's loads precede its stores (FLOW ORDER) and its stores go in
q800sim's order, so an early-visible piece is one q800sim also writes before
any later fault. The device ordering of pieces is covered by the replay
(`q8_mis`: a different order or address is a DESYNC).

**Regression** (final binary ooo_core 8033ddcd; m68k_gen 394fda16 for every
campaign but the three `--misalign --cf` reruns, d6099468 after the `--cf`
scope fix; fresh seeds 241000+; one campaign at a time, -j 8):

| Campaign | Result | Checked | Notes |
|---|---|---|---|
| uisa plain / `--crack 15` / `--crack 47` | 162/162 each | | |
| directed (incl. `fe68k_unit` and 18 new MA / q8 tests) | 106/106 | | |
| straight 241000-63 x 20000 | 64/64 | 2,255,159 | |
| `--cf` | 128/128 | 644,918 | |
| `--s5` | 16/16 | 94,608 | |
| xflush 97; with `--cf` | 16/16; 32/32 | | |
| irq 5; with `--cf` | 32/32; 32/32 | 376,557; 215,226 | |
| xflush 97 + irq 11 | 16/16 | | |
| `--no-fold 1 --cf` | 32/32 | | |
| `--mmu`; with `--cf` | 256/256; 256/256 | 2,241,183; 1,289,998 | |
| `--afault`; with `--cf` | 256/256; 256/256 | 2,919,450 | 26,203 access faults |
| `--afault` + irq 5; `--afault --cf` + xflush 97 | 32/32; 32/32 | | |
| `--unc`; with `--cf` | 256/256; 256/256 | 2,237,406 | 435,165 B0 re-runs |
| `--unc --afault`; with `--cf` | 256/256; 128/128 | 2,918,250 | |
| `--unc` + irq 5; `--unc --cf` + xflush 97 | 32/32; 32/32 | | |
| `--unc --crack 6` | 32/32 | | |
| `--misalign` | 256/256 | 2,139,012 | 213,134 MA re-runs (12,947 millicode, 14,083 across a page) |
| `--misalign --cf` (rerun) | 128/128 | 646,335 | 95,495 re-runs |
| `--misalign --mmu` | 128/128 | 1,069,562 | 106,720 |
| `--misalign --afault` | 256/256 | 2,876,401 | 270,802 re-runs, 28,811 access faults |
| `--misalign --afault --cf` (rerun) | 128/128 | 646,009 | 83,746 re-runs, 6,748 faults |
| `--misalign --unc` | 128/128 | 1,068,722 | 107,177 MA + 180,843 B0 re-runs |
| `--misalign --unc --afault` | 128/128 | 1,437,121 | 14,244 faults |
| `--misalign` + irq 5; `--misalign --afault` + irq 5 | 32/32; 32/32 | 375,231; 507,825 | |
| `--misalign --cf` + xflush 97 (rerun) | 32/32 | | 22,842 re-runs |
| `--misalign --unc --crack 6` | 32/32 | 266,450 | 1,634 millicode re-runs |
| Dhrystone 1100 | 778,899 cycles, unchanged | 534,904 | |

0 bad ATC fills and 0 bad U / M checks in every MMU campaign; 0 split stops.
The first `--misalign --cf` and `--misalign --cf` + xflush runs (before the
generator fix) had 127/128 and 31/32: the two MOVEMs above, stopped cleanly
as out of the slice.

**A bug found late.** A NaN that an FMOVEM.X load rounds to must be written
canonical (as `from_d` stores it), like every other register write: found
by the generator's
  model check (`flow vs 68040: fp [fmovem]`, 200 in the first `--fp`
  campaign after the FMOVEM.X change), which the checker's register compare
  cannot see (it compares q800sim's images, where every NaN is the same).

**Regression** (fresh seeds from 260000, one campaign at a time, -j 8). The
whole table ran on ooo_core 5d4bb663 / m68k_gen 87c4708b (after q800sim's
FMOVEM.X change). The final binaries (ooo_core 7f604645, m68k_gen fd676ba3)
differ only in the NaN canonicalization above, inside `fpd_gen` (the last
routine in the ROM: no other routine moved), so the FP rows, the directed
tests, uisa's `make test` and Dhrystone were run again on them (the "final"
column); the non-FP programs contain no coprocessor-1 opword.

| Campaign | Result | Checked | Notes |
|---|---|---|---|
| uisa plain / `--crack 15` / `--crack 47` | 162/162 each | | (`illegal_word` moved to major 49) |
| uisa repo `make test` | pass | | selftest, ucc, fx80, fpu, `test_fpd_num`, check_millicode, shadow, engine, tb_decode |
| directed (incl. `fe68k_unit`, 11 new FP tests) | 116/116 | | |
| straight 260000-63 x 20000 | 64/64 | 2,250,727 | |
| `--cf` | 128/128 | 646,241 | |
| `--s5` | 16/16 | 94,450 | |
| xflush 97; with `--cf` | 16/16; 32/32 | 565,623; 161,270 | |
| irq 5; with `--cf` | 32/32; 32/32 | 1,529,951; 215,778 | |
| xflush 97 + irq 11 | 16/16 | 685,664 | |
| `--no-fold 1 --cf` | 32/32 | 160,999 | |
| `--mmu`; with `--cf` | 256/256; 256/256 | 2,235,127; 1,297,758 | |
| `--afault`; with `--cf` | 256/256; 256/256 | 2,913,489; 1,288,959 | |
| `--afault` + irq 5; `--afault --cf` + xflush 97 | 32/32; 32/32 | 494,262; 160,651 | |
| `--unc`; with `--cf` | 256/256; 256/256 | 2,233,068; 1,298,173 | |
| `--unc --afault`; with `--cf` | 256/256; 128/128 | 2,920,848; 644,310 | |
| `--unc` + irq 5; `--unc --cf` + xflush 97 | 32/32; 32/32 | 413,300; 161,393 | |
| `--unc --crack 6` | 32/32 | 279,690 | |
| `--misalign`; `--cf`; `--mmu` | 256/256; 128/128; 128/128 | 2,142,020; 646,742; 1,071,584 | |
| `--misalign --afault`; with `--cf` | 256/256; 128/128 | 2,875,004; 644,694 | |
| `--misalign --unc`; `--unc --afault` | 128/128; 128/128 | 1,072,743; 1,432,959 | |
| `--misalign` + irq 5; `--misalign --afault` + irq 5 | 32/32; 32/32 | 380,302; 501,044 | |
| `--misalign --cf` + xflush 97; `--misalign --unc --crack 6` | 32/32; 32/32 | 161,651; 269,148 | |
| `--fp` (final) | 256/256 | 1,897,569 | 634,552 FPU instructions retired |
| `--fp --cf` (final) | 128/128 | 647,733 | 120,744 FPU |
| `--fp --mmu` (final) | 128/128 | 947,970 | 317,422 FPU |
| `--fp --afault`; with `--cf` (final) | 256/256; 128/128 | 2,538,145; 646,824 | 24,725 / 5,624 access faults |
| `--fp --unc` (final) | 128/128 | 951,531 | 135,426 B0 re-runs |
| `--fp --misalign` (final) | 256/256 | 1,809,899 | 330,043 MA re-runs, 671,547 FPU |
| `--fp --misalign --afault`; `--misalign --cf` (final) | 128/128; 128/128 | 1,253,285; 647,058 | 13,583 faults |
| `--fp` + irq 5; `--fp --cf` + irq 5 (final) | 32/32; 32/32 | 357,143; 235,880 | 40,137 / 24,776 interrupts |
| `--fp` + xflush 97; `--fp --cf` + xflush 97 (final) | 32/32; 32/32 | 238,569; 161,104 | |
| `--fp --unc --crack 6` (final) | 32/32 | 237,418 | 53,961 re-runs |
| directed, uisa `make test`, Dhrystone (final) | 116/116, pass, 778,899 | | |
| Dhrystone 1100 | 778,899 cycles, unchanged | 534,904 | |

0 bad ATC fills and 0 bad U / M checks in every MMU campaign. The only
flow-vs-68040 disagreements the generators drop are the old ones (CPUSH /
CINV opwords capstone cannot name, `unlk a7`, routines' `brk` forms).


**Linux** (the B8 checkpoints of the Debian boot, `--q800-restore`, disks
`cp -c` clones; logs in the scratch area's `ckpt/fp1b_*/log` and
`ckpt/fp1_*/log`):

| Checkpoint | Clean instructions | Reached | IPC | FPU instructions | MA / B0 re-runs | Stop |
|---|---|---|---|---|---|---|
| 2M | 15,446,287 | 17,446,263 | 0.429 | 146 | 103,510 / 5,476 | bus error, NuBus probe (pa f9ffffff) |
| 4.02M | 13,426,287 | 17,446,263 | 0.408 | 146 | 100,562 / 5,476 | the same |
| 10M | 7,446,287 | 17,446,263 | 0.356 | 146 | 89,832 / 5,476 | the same |
| 30M | 44,002,721 | 74,002,468 | 0.293 | 134 | 1,087,154 / 5,592 | none: the 150M-cycle cap |
| 60M | 43,912,274 | 103,912,098 | 0.293 | 42 | 1,305,776 / 1,858 | none: the 150M-cycle cap |

The 2M / 4.02M / 10M rows are the final binary (7f604645); the 30M / 60M
rows ran on 8748f594, before q800sim's FMOVEM.X change (their windows make
no FMOVEM.X load, and 8748f594 matched the final binary's results on the
three early windows). Every window now passes the FSAVE at 14.7M / 43.75M /
64.45M that stopped MA. The FPU instructions are the context switch's
FSAVE / FRESTORE of null frames (the kernel never touches the FPU before
user space; FMOVEM.X is never reached), so the FMOVEM.X gap -- moot now --
was never hit. Next stops: the NuBus probe's bus error (bus errors, the
next slice) from the early windows; from 30M and 60M, per the B8 scan,
user mode at 818.7M (W6), about 750M instructions on.

**The cost.** A misaligned access costs a drain and a serialized re-run.
`move.l (a1)+,(a3)+` in a 2000-iteration DBF loop: 53,388 cycles for the
whole run aligned, 190,437 with the source or both sides 2 mod 4, 190,937
odd (one re-run covers both sides): about 68 extra cycles a re-run.

**Linux** (the B8 checkpoints of the Debian boot, `--q800-restore`, the
final binary; disks are `cp -c` clones; logs in the scratch area's
`ckpt/mb*/log`):

| Checkpoint | Clean instructions | Reached | IPC | MA re-runs (per 1000) | B0 re-runs | Device reads / writes, interrupts | Stop |
|---|---|---|---|---|---|---|---|
| 2M | 12,704,440 | 14,704,427 | 0.500 | 62,097 (4.9) | 4,196 | 1,960 / 2,236, 13 | FSAVE (FPU) |
| 4.02M | 10,684,440 | 14,704,427 | 0.477 | 59,149 (5.5) | 4,196 | 1,960 / 2,236, 13 | FSAVE (FPU) |
| 10M | 4,704,440 | 14,704,427 | 0.452 | 48,419 (10.3) | 4,196 | 1,960 / 2,236, 13 | FSAVE (FPU) |
| 30M | 13,753,405 | 43,753,350 | 0.307 | 403,172 (29.3) | 495 | 440 / 55, 55 | FSAVE (FPU) |
| 60M | 4,448,071 | 64,448,053 | 0.286 | 144,940 (32.6) | 162 | 144 / 18, 18 | FSAVE (FPU) |

(Before `flags_repair` the 2M and 4.02M windows stopped at 7,359,619 on
DIVSL.L, above; 10M / 30M / 60M ran the same with both binaries.) Every
window now ends at the FPU (the kernel's FSAVE at pc 0x274c, a context
switch: the FPU assist is next); bus errors (17.4M) were not reached from
the early windows. At about 68 cycles a re-run, the misaligned re-runs are
roughly 60% of the cycles of the 30M and 60M windows (403,172 x 68 = 27M of
44.8M): an IPC near 0.75 without them. A predictor (decode the pc's next
instance split at once) is the obvious next step if this matters.

**Deviations and loose ends.**
- Pieces are bytes, not the widest naturally aligned pieces: decode does not
  know the address. 10 uops for a longword load, 7 for a store. The cost
  above is the drain, not the uops.
- Every access of an instruction re-run in the PLA flow is split, aligned
  ones too. In a routine only the faulting word's access is split
  (2026-12-24); the later ones go whole, and one that is misaligned too takes
  its own re-run. Until then an aligned store to a 32-bit device register,
  from a halfword-aligned uncached longword, went out as four byte writes
  (the NeXT ROM's DMA set-up). Test: `mis_unc_one` (4 device writes; 16
  before). Not covered: a cached page-crossing source copied to a device
  register, re-run in the PLA flow, may still split the store.
- A split MOVEM to memory through a memory-indirect EA (its pointer load
  before many byte stores) cannot be cut under P3 (a store before the last
  chunk in a flow that loads): out of the slice (the generator rejects it;
  none in Linux so far). P3 is stricter than q800sim needs here (q800sim
  also re-reads a pointer its own earlier writes may have changed), but the
  PNR probe holds the core to it.
- Device accesses: the byte-composable regions only (above). Linux's SONIC
  driver and the ESP's pseudo-DMA (B6 / B7) would stop if they ever made a
  misaligned access, or an aligned one in an instruction with a misaligned
  one (`mac_esp`'s PIO loops move between the PDMA port and a buffer that
  could be misaligned).
- A device read ahead of a misaligned access in one instruction: out of the
  slice (read twice).
- The test device without a board: not split-compatible; no test does it.
- `flags_repair` widens the slice (DIVSL.L and any flow failing P2 on its
  flags the same way); not misalignment, but the next Linux blocker after it.

### Status: FP1, 68k floating point on the core's FPU (2026-11-20)

*(Superseded by "Status: the 80-bit FPU", at the end: the registers are
extended, the common instructions run without millicode, and none of the units
named here remain.)*

**Decisions (user, 2026-11-20).** The harness assist of the Milestone 2
plan is replaced: 68k FP runs on the core's existing double-precision FPU
(`fpu.sv` and its units, the shared divider `uni_divider.sv` for FDIV /
FSQRT). The FP register file stays 64 bits and holds doubles; 80-bit values
are converted at the memory boundary only (FMOVE.X, FMOVEM.X), exactly as
q800sim's `to_d` / `from_d`. Every operation runs in double; single
precision (the FPCR's, or an FS* form) rounds the double result to single,
as q800sim does (double rounding). Extended precision and the
transcendentals are FP2 (millicode soft-float, with q800sim calling the same
C). q800sim takes no enabled FP traps; neither does the core. Not in the
slice (a clean `M68K NOT IN SLICE` stop, the front end's `brk`): the
transcendentals and FMOD / FREM, packed decimal, full-format index words in
an FP operand, and the forms q800sim answers with an F-line or illegal
exception after changing some state.

**Update (user, 2026-11-20, during FP1): extended precision is double
everywhere**, no floatx80 soft-float is planned. q800sim's `fmovem_data`
now rounds each FMOVEM.X load to a double (`from_d(to_d(x))` with the
host's rounding mode set from FPCR bits 5:4 around it, the FPSR untouched),
so no FP register ever holds more than a double. The brief's known gap (an
FMOVEM.X load of a value that is not a double, a NOT IN SLICE stop) is gone:
`fpd.c` rounds the same way (`ext_to_d_rm`), the stop (`brk 32`) is
unused, `fp_gap` became `fp_movem_round`, and `--fp` loads random memory
with FMOVEM.X (arbitrary extended values). Results before that change (the
Linux 30M / 60M windows and the mutant table's first fifteen rows) ran on
binaries built against the raw-copy q800sim (ooo_core 8748f594); their FPU
use never reached an FMOVEM.X load.

**The reference, precisely.** *(Superseded by the SoftFloat-3 / 68881
rework at the end of this section: q800sim now computes with SoftFloat and
the 68881's rules, and the quirks below are gone from q800sim, the millicode
and the RTL.)* q800sim's FPU (`fpu.cc`) holds 80-bit
registers but computes in host doubles on AArch64; what the core must match
is its compiled code (the checker's `q8_fpu.o` under LTO and q800sim's own
binary were checked: the same instructions):
- `to_d` rounds a 64-bit significand to 53 bits (`ucvtf`, the host mode),
  then `ldexp` rounds again below the normal range, both on the magnitude
  (the sign is applied after: toward -inf and +inf act on |x|). For FMOVE.X
  and an X operand it runs before `begin_op`, so to nearest; for FMOVEM.X
  under the FPCR's mode (q800sim's header says FMOVE.X uses it too; its code
  does not). Its flags are discarded. `from_d` is exact; a NaN becomes se
  0x7fff, m all ones (sign dropped), which `to_d` reads back as +qNaN.
- `round_prec`'s `(double)(float)r` is computed unconditionally and
  selected with `fcsel` (the compiler if-converted it): the single
  conversion's overflow / underflow / inexact / invalid flags land in the
  FPSR for every arithmetic op and FMOVECR, whatever the precision. (FMOVE.D
  of 0.1 sets INEX2; FMOVE.D of a double denormal sets UNFL and INEX2.)
- FADD and FMUL compute `src op dst` (commuted), FSUB / FDIV / FCMP / FSGLDIV
  `dst op src`, FSGLMUL `(float)src * (float)dst`: which NaN operand an
  AArch64 op returns (its sign is the FPSR's N) follows the operand order.
- An FS* / FD* opmode is masked with 0x3b: FSSQRT / FDSQRT (0x41 / 0x45)
  are FINT in q800sim. Matched.
- FSCALE converts its source with `fcvtzs w0, d0` (the `(int)trunc(src)`):
  inexact for a fraction, invalid out of the int range; then libm `scalbn`
  (one rounding, AArch64 underflow).
- FINT / FINTRZ are `frinti` / `frintz` (no inexact), FGETEXP / FGETMAN of
  an infinity a NaN with no invalid; FCMP of like-signed infinities is +-0
  with the subtraction's invalid flag; `fcond`'s BSUN on a signalling
  predicate; FSAVE writes 4 bytes (0 or 0x41000000) and FRESTORE reads 4
  (a null frame resets the FPU: FPCR / FPSR / FPIAR 0, registers NaN).
- Tininess before rounding (AArch64), underflow only when inexact; the
  default NaN 0x7ff8000000000000; NaN propagation: a signaling operand
  (first, then second), else the first quiet one.

**uisa: the FP extension** (`spec/uisa.yaml`, `doc/uisa.md`, `doc/intro.md`
*Floating point*). Major 48 (`FP`, R format, `fn` selects); 49-52 stay
reserved. FP registers are a namespace of their own, named by the register
fields an op lists in `fp:` (the decoder's new `fpregs`: bit 0 rd, 1 rs1, 2
rs2): `f0`-`f7` the guest's FP0-FP7 as doubles, `f8`-`f15` millicode
temporaries. The ops:

| op | fn | semantics |
|---|---|---|
| `fadd.d fsub.d fmul.d fdiv.d` | 0-3 | binary64, FPCR rounding mode, ORs its IEEE flags into `fflags` |
| `fsqrt.d` | 4 | |
| `fmul.s fdiv.s` | 5, 6 | binary32 in bits 31:0 (a single result writes bits 63:32 zero) |
| `fcvt.s.d fcvt.d.s` | 7, 8 | narrow (rounds, flags) / widen (exact, NV on an sNaN) |
| `fmov.d fneg.d fabs.d` | 9-11 | bit copies, no flags |
| `fsethi fsetlo` | 16, 17 | an x register into half of fd (the other half kept: fd is a source) |
| `fgethi fgetlo` | 18, 19 | half of fs into an x register |

IEEE 754 with denormals in full, tininess before rounding, the AArch64 NaN
rules above. New CSRs: `fpcr` (0x20; bits 5:4 are the FP ops' dynamic
rounding mode in the 68k's order), `fpsr` (0x21), `fpiar` (0x22), `fflags`
(0x23: NV DZ OF UF NX accrued by the FP ops; a read sees every older FP
op's), `fpused` (0x24: the FSAVE state). The model (`uisa_machine.cc`
`fpop`) computes the ops on the host with fenv and the NaN rules applied
explicitly; `uisa_m68k_state` carries the FPU when `fp_valid` says so (the
engine and the shadow leave coprocessor-1 opwords to the host otherwise:
q800sim's uisa mode and Previous's shadow are unchanged). `guest_write`
counts writes of FP0-FP7 and of the FP control CSRs (not `fflags`) for the
point-of-no-return bookkeeping. Generators: `gen.py` (`fpregs`, unit `fpu`,
the FP register table in the doc), `gen_intrinsics.py` (FP register
operands are constants printed as `fN`; FP ops are ordered side effects),
`check_millicode.py` (FP fields are not x registers). ucc compiles
`__fadd_d(10, 8, 9)` and friends.

**Millicode** (`millicode/fpd.c`, ucc; `millicode/fpd_num.h`, its integer
side). Entries `fpd_gen` (FPU-gen F200-F23F), `fpd_cc` (FScc / FDBcc /
FTRAPcc), `fpd_bcc` (FBcc), `fpd_save`, `fpd_restore` (`dispatch.yaml`).
Operands are loaded with the ordinary guest loads (so misaligned, uncached
and faulting operands take MA's, B0's and W5's paths unchanged) and moved
into FP temporaries with `fsethi` / `fsetlo`; FP registers by number at run
time are a `switch` (eight cases of constant-register ops). An arithmetic
instruction: the operand loads and conversions (`ext_to_d`, `s_to_d`,
`i32_to_d`: no flags), `csrw fflags, 0`, the op on the FP ops (FINT /
FINTRZ / FGETEXP / FGETMAN / FSCALE's integer parts in software, their
flags kept aside), `fcvt.s.d` always (the round_prec quirk) and `fcvt.d.s`
for single precision, `csrr fflags`; then the commit (after every access
that can fault): FPSR (quotient cleared, condition codes from the result
before canonicalization, exception byte, accrued byte ORed), FPIAR,
`fpused`, the register (a NaN canonical: 0x7ff8...), An, gpc. FMOVE out
converts in software (q800sim's `to_int`: saturation, INEX2, OPERR) or with
`fcvt.s.d` (single); FMOVEM.X stores `d_to_ext` images and loads into
f8-f15 first, rounded with the FPCR's mode (`ext_to_d_rm`), then copies.
`brk 30, 31, 33, 34` name the out-of-slice forms.
`tests/fpd/test_num.cc` (in uisa's `make test`) checks the integer side
against the host's arithmetic and q800sim's `to_d` (under every rounding
mode) / `from_d`, results and flags (100,000 cases; an AArch64 host).

**The core.**
- `uisa_uop.sv`: the FP ops. FP register n is FP arch register 2n (the FP
  rename's 64-bit pairs, as SPARC's doubles); arithmetic and converts go to
  the FP queue as `DP_ADD` ... `CVT_D_S` (`SP_MUL` / `SP_DIV` with the low
  halves selected), `fmov` / `fneg` / `fabs` to its single-cycle sign ops;
  `fsethi` / `fsetlo` are `MTC1` and `fgethi` / `fgetlo` `MFC1` in the mem
  pipe. A `csrr` of `fflags` serializes.
- `exec.sv`: the units' rounding mode is the FPCR's (`w_fpcr_rm`, the 68k
  order mapped); no flush to zero (`w_fsr_ns` 0: the SPARC FSR's NS and RD
  are gone with the SPARC decoder); `fflags` (CSR 0x23) ORs the retiring FP
  ops' flags (`core_fcsr_flags5`, the SPARC FSR's retire path); `MTC1` /
  `MFC1` are `MEM_MOV`s the l1d echoes (no access): `MTC1` writes the FP PRF
  merged with the kept half of the old pair (the FR=0 `lwc1` merge path),
  `MFC1` writes the integer PRF.
- The units (gradual underflow in full, no `unfinished_FPop` punt):
  `fpu_add.sv` (a denormal operand without its hidden bit at exponent 1;
  normalization stops at exponent 1, a result left with its leading bit
  clear packs as a denormal), `fpu_mul.sv` (denormal operands normalized in
  S1, a tiny product shifted right to exponent 1 with sticky in S3, rounded
  in place), `uni_divider.sv` (operands normalized; a tiny quotient
  denormalized in FP_NORM), `fpu_f2f.sv` (a denormal single widens to a
  normal double; a narrowing below the single range rounds to a denormal
  single); underflow is tiny-before-rounding and inexact; `fp_nan.vh`: the
  AArch64 NaN order and default NaNs.
- `fp_tests/tb_fpu.{sv,cc}` (`make fp-unit`): the four units against the
  host's double and single arithmetic, every rounding mode, results and
  flags, operands aimed at denormals, the limits, NaNs and infinities:
  400,000 operations, 0 failures.
- `Makefile`: `fp_nan.vh` is a Verilator dependency now (a change to it did
  not rebuild the core: found by the first RTL mutant).

**Front end** (`fe68k.cc`, `fe68k_mc.hh`): the FP ops are taken
(`rtl_accepts`); the routines' static scope ignores FP register fields;
its step limit is 5M (`fpd_gen`, 4,400 words of compiled C, needs about
1M: 0.7 s once); the `brk` stops name the FPU's reasons;
`fe68k::fp_entry` names the FPU routines for the checker.

**Checker** (`top.cc`, `m68k_ref`): after each instruction FP0-FP7 (the
core's doubles, from the FP PRF mirror and retire RAT, as q800sim's `from_d`
would store them) against q800sim's 80-bit registers, FPCR, FPSR, FPIAR, and
`fpused` against q800sim's `fpu_null`. `--q800-restore` loads the
checkpoint's FPU (the registers are doubles: anything else is a NOT IN
SLICE stop, unreachable now)
through `loadfpr` and the CSR preloads. `M68K FPU:` counts the FPU
instructions retired (and the `M68K Q800 RUN` line).

**Generator** (`m68k_gen --fp`, `run_m68k.py --fp`, names `fprand_<seed>`,
`fpcf_<seed>`, `fpmis_<seed>`, ...): one random instruction in two is an FPU
instruction made by `fp_maker`: every opmode the routine computes (FS* / FD*
forms included) from registers, Dn (L S W B), memory (every non-indexed
mode, abs.L into the data regions) and immediates (L S X W D B: special
doubles and singles, extended values that are and are not doubles); FMOVE
out in every format; FMOVECR; FMOVEM of the control registers (Dn, An,
memory, #imm); FMOVEM.X stores and loads (of random memory: arbitrary
extended values, rounded; or of the images an earlier FMOVEM.X stored);
FScc, FBcc / FDBcc to their fall-through, FTRAPcc; FSAVE /
FRESTORE; special values into registers; FPCR with every rounding mode and
precision. The model checks each instruction against q800sim as for every
other millicode instruction (`uisa_m68k_state`'s FPU, `fp_state`). Without
`--fp` no draw is added and the coprocessor-1 opwords stay out of the pools:
the other modes' programs are unchanged. Combinable with `--cf`, `--mmu`,
`--afault`, `--unc`, `--misalign` and the `--args` stimuli.

**Directed tests** (`directed.py`): `fp_basic` (every opmode on registers
and immediates in every rounding mode and precision, FS* / FD*, FMOVECR,
FPSR / FPCR / FPIAR moves), `fp_formats` (every source and destination
format, Dn / memory / immediates, to_int saturation, single over- and
underflow), `fp_movem` (FMOVEM.X both ways, static and dynamic lists, every
mode; FSAVE / FRESTORE of null and idle frames), `fp_cond` (FBcc / FScc /
FDBcc / FTRAPcc, all 32 predicates under positive, negative, zero, infinite
and NaN condition codes), `fp_denorm` (products, quotients, sums,
narrowings and FSCALE into the denormal range, every rounding mode),
`fp_fault` / `fp_fault8k` (access faults in the FPU routines: operand loads
from invalid pages, stores to W pages, accesses across into the broken page;
20 faults, all in millicode), `fp_movem_round` (FMOVEM.X loads of ties,
sticky bits, unnormals, values below and above the double range, signed
NaNs with payloads, pseudo-infinities, in every rounding mode), `q8_fp_restore` (the FPU across a q800sim checkpoint,
the console compared with q800sim's run).

**Mutants** (an APFS clone of both trees; millicode mutants in the uisa
clone's ROM, the generator unmutated so the programs are the baseline's; the
FP directed tests and `--fp` seeds 1-6, each build checked by its `ooo_core`
md5):

| Mutant | Mechanism | Result |
|---|---|---|
| `ext_to_d` truncates the significand instead of rounding | to_d at FMOVE.X / FMOVEM.X | caught: `fp_formats`, 5 of 6 seeds (`FP3`) |
| a NaN result not canonicalized (`d_canon` the identity) | the register's NaN | caught: `fp_basic`, `fp_formats`, 6 of 6 (FPSR N / OPERR of a later op) |
| FSMUL rounded once, in single (`fmul.s` of the narrowed operands) | single precision as double rounding | caught: `fp_basic`, 6 of 6 |
| the accrued byte replaced, not ORed | FPSR accrued | caught: every test and seed |
| FSAVE -(An) an 8-byte frame | FSAVE frame | caught: `fp_movem`, 5 of 6 (`a7`) |
| `fp_nan.vh` back to SPARC's operand order | NaN propagation (RTL) | caught: `fp_basic` (FPSR N) |
| `fpu_mul` never denormalizes a tiny product | gradual underflow (RTL) | caught: `fp_denorm`, 1 of 6 (written for it: `fp_basic` missed it) |
| the FPCR's RM / RP not swapped into the units' order | rounding mode (RTL) | caught: `fp_basic`, `fp_formats`, `fp_denorm`, `fp_fault`, 6 of 6 |
| `fflags` replaced by the last op's flags, not ORed | the flags accumulator (RTL) | caught: `fp_basic`, `fp_formats`, `fp_denorm`, 6 of 6 |
| a `csrr` of `fflags` not serializing | flag ordering (RTL) | caught: every test but `fp_movem`, 6 of 6 |
| `fpu_f2f` underflow on an exact tiny result | underflow = tiny and inexact (RTL) | caught: `fp_basic`, `fp_formats`, `fp_denorm`, 5 of 6 |
| `fsethi` / `fsetlo` keep the wrong half | integer -> FP moves (RTL) | caught: every test and seed |
| no FMOVEM.X gap check (the rounded double loaded; against the raw-copy q800sim) | the gap stop (since retired) | caught: `fp_gap` (`FP0` 3fff:8000000000000000 vs ...0001) |
| the FPU never marked used | FSAVE state (`fpused` / `fpu_null`) | caught: every test and seed |
| `--q800-restore` does not load the FP registers | restore | caught: `q8_fp_restore` (`FP0` at the first instruction) |
| FMOVEM.X loads round to nearest whatever the FPCR (after the q800sim change) | FMOVEM.X rounding | caught: `fp_movem_round`, 6 of 6 seeds |

**The cost.** An FPU instruction is a routine of about 170 uops (`fp_basic`:
773 FPU instructions, 131,336 millicode uops) with four or five
serializations (`csrw fflags`, `csrr fflags`, `csrw fpsr`, `csrw fpiar`, and
`fpused` once), about 350 cycles. Nothing is tuned: the kernel's FPU use
before user space is the context switch's FSAVE / FRESTORE of null frames.
The obvious steps, when user-space FP matters: FPSR's exception and accrued
bytes updated by hardware at retire (no flag CSR round trip), PLA flows for
the register-to-register forms, and FP registers named by the extension word
at decode instead of a `switch`.

**Deviations and loose ends.**
- The quirks matched are q800sim's compiled code's (above), not its
  source's: a q800sim built by another compiler could compute different
  FPSR bits (the unconditional `(float)r`) or NaN signs (the commuted FADD /
  FMUL). FP2's shared C code is the place to make them explicit (or fix
  them, a user decision).
- (FP2 was dropped 2026-12-26: these operations trap to the system's software,
  as on a 68040; "Status: the FPU's traps".)
- FMOD / FREM wait for FP2: q800sim computes `fmod` / `remainder` (exact)
  and the quotient byte from `trunc` / `nearbyint` of `dst / src` (whose
  flags count): the divider gives the division, but the exact remainder and
  libm's flags are software, as the transcendentals.
- ~~FSSQRT / FDSQRT compute FINT, as q800sim does (its 0x3b mask).~~ Fixed
  by the SoftFloat rework below; so are the compiler-dependent quirks above.
- The uisa-mode ISS (`uisa_iss.hh`, the uisa tests' checker) has no FP ops:
  the RTL takes them in uisa mode too, no uisa test uses them.
  `uisa_tests/tests/illegal_word.s` used major 48 as its unassigned word: now
  49.
- The FPU is uisa-only now: the SPARC FSR's RD, NS, TEM and the
  `unfinished_FPop` punt are gone from the units (the SPARC decoder left the
  core before FP1). `FP_FLUSH_TO_ZERO` in machine.vh still drives the SPARC
  ISS (`sparc_iss`), not the core.
- An F-line / illegal form with side effects, a full-format index word in
  an FP operand and packed decimal stop cleanly (NOT IN SLICE).

### Status: FP1 rework, SoftFloat-3 and the 68881's rules (2026-11-21)

*(The rules stand; the double-precision arithmetic, SoftFloat and `fpd_num.h`
are gone: "Status: the 80-bit FPU", at the end.)*

The reference no longer depends on the host's compiler or FPU. q800sim
(local branch `softfloat-68881`) computes with Berkeley SoftFloat-3, an
unmodified submodule (`softfloat/`, upstream 07ebd29), and applies the
68881's rules in its wrapper (`fpu.cc`). The millicode (`fpd.c`,
`fpd_num.h`), the uisa model, the RTL units, the checker, the generator and
the tests were all brought to the same rules. Extended precision is still
double everywhere: registers hold doubles, and an extended image is
converted with `to_d` / `from_d`.

**The rules (the 68881/68882 manual).**
- A NaN operand: the destination's NaN wins if it is one, otherwise the
  source's. It is quieted, with its sign and payload kept. A signalling NaN
  sets SNAN (not OPERR). Operations with a NaN operand are handled in
  software (q800sim's wrapper, the millicode) before any FP op or SoftFloat
  call. FSINCOS writes both registers. FCMP clears I.
- The default NaN (an invalid operation) is all ones: 0x7fffffffffffffff as
  a double, 0x7fffffff as a single (RTL `fp_nan.vh`, uisa model). Its
  extended image is `7fff:fffffffffffff800`, because a register is a double
  (see below).
- UNFL for every tiny result, exact or not, with tininess before rounding.
  AUNFL = UNFL & INEX2. The RTL units (`fpu_add`, `fpu_mul`,
  `uni_divider`, `fpu_f2f`) raise UF when the result is tiny, inexact or
  not. That includes `fpu_add`'s early result, so x + 0 of a subnormal sets
  UF.
- Single precision (an FS* form or FPCR precision single) rounds, and sets
  flags, only when the precision really is single. A NaN is never rounded
  to single. (The old `(double)(float)r` was computed unconditionally.)
- FSSQRT / FDSQRT compute a square root (the old 0x3b mask made them FINT).
- FCMP and FTST set only SNAN. FCMP never sets I, and its condition codes
  do not depend on the rounding precision. FINT sets INEX2. FGETEXP /
  FGETMAN of an infinity: OPERR and the default NaN.
- FSCALE chops its source to an integer (no flags; |src| >= 2^14 gives
  +-16384). An infinite source is OPERR. The result is one exact rounding
  (`d_round_pack` in the millicode; SoftFloat `f64_mul` steps in q800sim).
- FSGLMUL / FSGLDIV truncate their operands to 24 bits and round the result
  to 24 bits, with the double exponent range. Overflow gives the largest
  24-bit double.
- A NaN to an integer (FMOVE.B/W/L out) writes the top bits of the
  significand. A quiet NaN sets OPERR; a signalling NaN sets SNAN only.
- FMOVE.X and an X operand load to nearest. FMOVEM.X loads in the FPCR's
  mode, now sign-aware (the old magnitude-rounding quirk is gone).
- The transcendentals, FMOD / FREM and packed decimal stay host libm
  (unchanged; FP2). (2026-12-26: they trap; "Status: the FPU's traps".)

**Shared integer rounding.** `d_round_pack(neg, e, sig, sticky, nbits,
mode, &flags)` in `fpd_num.h` does every rounding that is not an FPU op:
FSGL, FSCALE's scalbn, and `ext_to_d` (an extended image to a double, in
any mode). It gives OF, UF (e < -1022, tiny before rounding) and NX.

**Verification.**
- `test_fpd_num` (uisa): the millicode's numeric helpers against SoftFloat
  (extF80 for the extended conversions, `roundingPrecision` 32 for FSGL).
  100,000 cases, 0 failures.
- `tb_fpu` (m68k `make fp-unit`): the four RTL units against SoftFloat in
  every mode, with the 68881 NaN and UF rules. 400,000 operations, 0
  failures.
- A new directed test, `fp_nan`: NaN operand order, payloads and signs,
  SNAN, NaN to integer, NaN stores, FCMP / FTST of NaNs, the default NaN.
  4,559 instructions checked.

Regression (seeds from 340000, one campaign at a time, -j 8):

| Campaign | Result | Checked |
|---|---|---|
| uisa plain / `--crack 15` / `--crack 47` | 162/162 each | |
| directed (with `fp_nan`) | 117/117 | |
| `--fp` | 128/128 | 950,026 |
| `--fp --cf` | 128/128 | 644,835 |
| `--fp --mmu` | 128/128 | 950,446 |
| `--fp --afault` | 128/128 | 1,270,714 |
| `--fp --unc --mmu` | 128/128 | 951,148 |
| `--fp --misalign` | 128/128 | 912,205 |
| `--fp` + irq | 64/64 | 714,056 |
| `--fp` + xflush 97 | 64/64 | 472,558 |
| `--fp --misalign --afault` | 64/64 | 629,767 |
| `--cf`; `--mmu --cf` | 64/64; 64/64 | 322,479; 322,448 |
| `--afault`; `--misalign` | 64/64; 64/64 | 730,541; 533,931 |

**Mutants** (`~/m68k_work/mutants_sf.py`, each in fresh APFS clones; the FP
directed tests, `--fp` seeds 1-6, and `tb_fpu` for the RTL ones). All 16
are caught:

| Mutant | Caught by | `--fp` 1-6 |
|---|---|---|
| RTL default NaN 0x7ff8... | tb_fpu, fp_nan, fp_basic, fp_formats, fp_movem_round | 6 |
| `fpu_mul` UF only when inexact | tb_fpu, fp_nan, fp_denorm | 0 |
| `fpu_f2f` UF only when inexact | tb_fpu, fp_nan, fp_basic, fp_formats, fp_denorm | 6 |
| `fpu_add` no UF for x + 0 | tb_fpu, fp_nan, fp_formats, fp_denorm | 2 |
| `fp_nan.vh` AArch64 order (sNaN first) | tb_fpu only | 0 |
| mc: two NaNs, the source wins | uisa `make test`, fp_nan, fp_basic | 0 |
| mc: a signalling NaN also sets OPERR | uisa, fp_nan, fp_basic, fp_formats | 0 |
| mc: single rounding's flags always (old quirk) | uisa, 8 directed tests | 0 |
| mc: FSSQRT / FDSQRT as FINT (old mask) | uisa, fp_nan, fp_basic | 0 |
| mc: `d_to_ext` canonical NaN (old `from_d`) | uisa, fp_nan, fp_formats, fp_movem, fp_movem_round | 0 |
| mc: FCMP keeps the subtraction's flags | uisa, fp_nan, fp_basic, fp_denorm | 0 |
| mc: FSGL operands rounded, not truncated | uisa, fp_nan, fp_basic, fp_denorm | 0 |
| mc: FINT without INEX2 | uisa, fp_nan, fp_basic, fp_denorm | 0 |
| mc: a NaN result rounded to single | uisa, fp_nan, fp_basic | 0 |
| mc: FMOVE.L of a NaN gives the largest integer | uisa, fp_nan, fp_formats | 0 |
| mc: FGETEXP of an infinity without OPERR | uisa, fp_nan, fp_basic | 0 |

Only `tb_fpu` sees the RTL NaN order: the millicode handles every NaN
operand before it issues an FP op, so the hardware's choice between two
NaNs is not visible architecturally on the 68k path (it still matters for
uisa code that uses the FP ops directly). The random `--fp` programs rarely
make NaNs, signalling operands or exact-tiny results, so the directed tests
and the unit benches catch these mutants and the random seeds do not; a
generator that biases its operands toward specials would close that gap.

**Linux.** The checkpoints were regenerated with the new q800sim
(`~/m68k_work/ckpt2`). The old ones differ only in the FP registers: the
kernel's FRESTORE of a null frame left every register at the old all-ones
NaN (`7fff:ffffffffffffffff`), which is not a double, so the new checker
cannot restore it. The new default NaN is `7fff:fffffffffffff800`. Memory
and all other state are identical, and the new q800sim boots Debian to the
login prompt. On the RTL (ooo_core 8dbbb78a), results are identical to
FP1's to the cycle:

| Checkpoint | Clean instructions | Reached | Cycles | IPC | Stop |
|---|---|---|---|---|---|
| 2M | 15,446,287 | 17,446,263 | 35,982,278 | 0.429 | bus error, NuBus probe (pa f9ffffff) |
| 4.02M | 13,426,287 | 17,446,263 | 32,939,123 | 0.408 | the same |
| 10M | 7,446,287 | 17,446,263 | 20,942,788 | 0.356 | the same |

**Decisions the rework made (open to review).**
- SoftFloat is unmodified; the 68881's NaN rules live in q800sim's wrapper
  and in the millicode, not in SoftFloat's `specialize` layer.
- The default NaN's extended image is `7fff:fffffffffffff800`, not all
  ones: a register is a double, so the low 11 significand bits cannot be
  held.
- A signalling NaN converted to an integer sets SNAN only, not OPERR (the
  manual is ambiguous here).
- No INEX2 on NaN conversions. The default NaN's sign is 0.
- Tininess is judged against the double range, not the extended one. (The
  same goes for single precision: the single range.)
- UNFL comes only from rounding operations. A move of a subnormal sets
  none, but x + 0 does.
- An extended NaN whose payload sits only below the top 52 bits gets
  fraction 1. It stays a NaN and keeps whether it is signalling.
- FMOVECR constants are doubles: no INEX2.
- Dhrystone was not run: the Mac mini has no `dhry.hex` and no m68k cross
  gcc. It runs no FPU instruction, so its cycle count should not change.

### Status: bus errors (2026-11-21)

**What q800sim does.** A device read or write that `q800_t::read` /
`write` refuses (an empty NuBus slot, an unmapped address) is
`access1`'s `fault(va, write, size, fc, atc = false, ma)`: the same format 7
frame as an ATC fault (`take_access_fault`), FA = EA = WB3A = the VA, the
SSW with TM = the FC, SIZE, RW, MA as for any access, and ATC clear. The
MMUSR is untouched. Linux's NuBus probe (`hwreg_present`, a byte read of pa
f9ffffff and each empty slot) takes it and resumes at its recovery label.

**The slice: device reads.** A device read the board answers with a bus
error becomes the W5 access-fault assist.
- `top.cc` `m68k_dev_access`: a read the board refuses is recorded with
  `ok = false` (the reference's replay already returned it, so q800sim takes
  its own bus error from the RTL's read) and answered with `mem_rsp_bad`, the
  memory port's existing bus-error bit (the sun4m / MC path), instead of the
  old FAIL stop. `M68K Q800:` and `M68K Q800 RUN` count them
  (`run_m68k.py` key `q8_buserrs`).
- `l1d.sv`: the bus-error response (`w_buserr_trap`) is taken for any guest
  access (`r_req.guest`) as well as under the SRMMU's rules: `bus_err`,
  no register write, data = the VA, `mmu.at` = the access's FC (the SSW's
  TM, as a guest fault's). The VA's page is kept in `mem_req_t.gva_hi`
  (rob.vh; set where the address becomes the PA, `t_remapped_req2`), since
  an uncached load waits in INJECT_UNCACHE_LOAD with the PA only. The
  SRMMU's fault record (`buserr_*`) is not made for a guest access.
- `core.sv`: `w_m68k_afault` also takes `is_bus_err` at the ROB head in m68k
  mode; the SSW's ATC bit is `!is_bus_err`; `r_rob_gaf` is set for a bus
  error, so the stores before it in the instruction commit (W5's partial
  commit; q800sim leaves them written). Everything else is W5's: the fault
  CSRs, the emptied return stack, `exception` with vector 2 at the
  instruction's pc (the last non-millicode pc for a routine's access).
- A device read is made only at the ROB head (B0: a flow's uncached access
  re-runs serialized), so the fault is always the head's.

**Not in the slice.**
- Device write bus errors: device writes go out after retirement (the store
  buffer drains them), where no precise fault is possible. Still the FAIL
  stop `a device write bus error`. Linux's probes are reads.
- A misaligned access to unmapped space: its re-run's byte pieces are a
  NOT IN SLICE stop already (`m68k_board::bytewise` is false there).
- A bus error in a table walk (a descriptor in device space): q800sim sets
  MMUSR.B on a PTEST and faults with ATC set; the walker reads RAM only.

**Test.** `q8_buserr` (board mode, `directed.py`): DTT0 over 0xf8-0xff
noncachable; PLA loads .B / .W / .L (the Linux probe's pa f9ffffff,
absolute, (An), d16(An)), TST, a read-modify-write ADD, MOVEM.L (a long
flow), MOVE to CCR (millicode), MOVES under SFC 1 and 5 (TM); then two loads
through a 4K page mapping VA 0x40000000 to pa 0xfa000000 (FA is the VA, not
the PA). The handler logs SSW, FA, EA, format / vector and the stacked pc,
and resumes at the probe's recovery label: 13 bus errors, the log compared
with q800sim's memory. Mutants: SSW.ATC set on a bus error (caught: memory
at 0x3000, SSW 0x0505 vs 0x0105); FA = the PA (caught: the CCR after the
handler's FA load).

**Regression** (seeds 310000-310127; the Mac mini, Verilator 5.052):
uisa_tests 162/162; directed 117/117; `--afault`, `--unc --afault`,
`--misalign --afault`, `--fp`, `--mmu --cf` 128/128 each.

**Linux** (4.02M checkpoint, 60M cycles): past the NuBus probe (17,446,263)
with 24 bus errors taken; 20,276,835 instructions checked, clean to
reference instruction 24,296,760, ending at the cycle limit (IPC 0.338,
224,409 misaligned re-runs, 512 FPU instructions; 306 s).

**Next stop after bus errors: DIVSL.L with the source as Dr.** From the 10M
checkpoint the run got through the NuBus probe's 24 bus errors to 25,026,319
(15,026,397 checked, IPC 0.291), then stopped out of the slice at pc 2282d8
on `4c40 1800`, DIVS.L D0,D0:D1: the 11-uop signed 32-bit flow whose source
is Dr. `flags_repair` moves the flag-setting `divs.32` to the flow's end, but
there it would read its divisor after `or {Dr}, ...` has written the remainder
there, so the repair gave up (P2). Now a source a later uop overwrites is
copied to a free x register where the divide stood, and the moved divide
reads the copy. New directed test `divl_reg`: register-source DIVx.L in every
Dr / Dq / source pairing, with overflow and a zero divisor. Its source-as-Dr
cases are signed, with divisors that leave a remainder of either sign, because
the first draft's values did not catch the mutant "the moved divide reads the
clobbered divisor": a zero remainder traps into the zero-divide assist, which
re-runs the instruction correctly, and the rest gave the same flags. Now it
does catch it (CCR mismatch). Directed 119/119; plain, `--cf`, `--misalign`,
`--afault`, `--mmu --cf` and `--fp` 64/64 each (seeds 360000-). Linux from
10M then ran clean to user mode:

| From | Checked | Reached | Cycles | IPC | Stop |
|---|---|---|---|---|---|
| 10M | 808,665,867 | 818,662,534 | 2,944,827,603 | 0.275 | the first user-mode instructions (`/init`, pc c00148c8): W6 |

On the way: 24 bus errors, 25,352,198 misaligned re-runs, 284,757 serialized
re-runs, 3,306 interrupts, 1,659 FPU instructions, 1,531,255 D-side table
walks (28,846 faulted). 17,706 s on the Mac mini. At the stop the reference
has taken an exception (SR 2000, a7 on the kernel stack 1307fc4) while the
RTL is still in user mode (a7 ef972ed0). The I side has no MMU until W6, so
the RTL's fetch of user code is untranslated. This is the W6 stop the B8 scan
predicted (user mode at 818,662,166).

### Status: W6, the I side's MMU (2026-11-21)

**The stop it fixes.** At 818,662,166 the kernel's `rte` (pc 264c) returns to
`/init`'s first instruction, c00148c8. q800sim's fetch faults there (the
page is not mapped yet: demand paging), and its next instruction is 24fc,
Linux's access-fault entry. The RTL, with no I-side translation, fetched
physical c00148c8, past RAM, read zeros and ran `ori.b #0,d0` (CCR Z: the
mismatch's CCR 4).

**The design.** It follows the plan's row and keeps the boundary a hardware
front end would have.
- *The ITLB* is in the C++ front end (`fe68k.cc`): 16 entries, fully
  associative, LRU, tagged {S, VA[31:12]}. An 8K page fills one entry per 4K
  half, as the D-ATC does. Every `atc_flush` pulse empties it (any PFLUSH, or
  a TC / TTR / URP / SRP write; q800sim flushes everything for every form).
- *The ITTs* are matched in the front end (q800sim's `tt_match`). With TC.E
  clear and no ITT match, fetch is untranslated.
- *What the front end sees* (new `fe.sv` ports): exec.sv's committed MMU
  CSRs (`g_mmu_regs`) and the `atc_flush` pulse; core.sv's committed S bit
  (`be_gsr_s`, which gives the fetch FC, 6 or 2); `be_gsr_busy` while a gsr
  writer is allocated or in the ROB; `be_iwalk_ok`.
- *S at fetch.* A gsr write serializes, but its uop restarts the front end
  before it retires, so the committed S is still the old one. Guest fetch
  therefore waits while a gsr writer is in the core, unless the line's
  translation does not depend on S (an ITT matches in both states, or TC.E
  is clear and none matches in either: `s_free`). A blanket hold changed
  `unc_irqfault`'s interrupt timing after RTE enough to livelock it: every
  interrupt re-broke the page before the CMPM could run. q800sim agreed at
  every step, so this was timing, not a bug. TC and the TTRs are already
  written when the serializing MOVEC restarts the front end, so they need no
  hold.
- *Walks* use the shared 68040 walker (`mmu040.sv`). core_l1d_l1i.sv
  arbitrates it between the l1d and the front end: one walk at a time, the
  response to its owner. The l1d's request waits while the I side owns the
  walker (`iwalk_busy`, which includes the grant cycle). An I walk is
  granted only when the walker and the l1d are idle, the core holds nothing
  older than the fetch (`be_iwalk_ok`: ROB and decode queue empty), and the
  l1d is drained (`gwalk_drained`, the D side's drain rule). So no unretired
  store can change a descriptor the walk reads. The front end asks only for
  the block decode is stalled on (`bytes_wait`, every earlier block filled,
  its own queues empty, not in millicode), so nothing older can be decoded
  while the walk runs. A restart or a flush while a walk is out drops its
  answer. `mmu040`'s new `req_insn` input only sets the checker hook's FC.
  The walk sets U as q800sim's fetch does, mirrored to the checker. Each
  fill is checked by `m68k_atc_fill` (FC 6 / 2) and each walk's U / M writes
  by `m68k_walk_done`.
- *The L1I* is tagged by PA, and the fetch port reads by PA. The predecode
  keeps only lengths and classes, and VA and PA share the page offset, so
  it is unaffected. CINV / CPUSH addresses were already physical.
- *Fetch faults.* A faulting walk records its page (dropped at a restart or
  a flush: the 68040 needs no PFLUSH to map a page that was invalid). Fetch
  then makes a faulted block there and fetches no further. Decode treats the
  faulted block as the end of the byte stream:
  - An instruction that fits before it decodes normally. RTS in a page's
    last word with the next page invalid does not fault, as in q800sim,
    which fetches lazily.
  - Otherwise decode delivers one fault uop at the instruction, with FA = the
    pc for the opword, or the faulted page's first word for an extension
    word. `fe.sv` makes it an II with mmu {fault, FT_GUEST, GFAULT_WALK,
    at = the FC} and the VA in {jmp_imm, imm} (`uisa_uop.sv` keeps it). The
    ROB's data takes the VA, so core.sv's W5 assist writes the fault CSRs
    unchanged, with SSW SIZE word for an II: SSW = FC | 0x40 | RW | ATC,
    q800sim's `fetch16` fault. The assist's restart walks again, faults
    again, and enters `exception` at the pc.
  - A millicode entry passes the 8 bytes after its opword (x2 / x3). At a
    faulted page those past the instruction are zeros (the next
    instruction's bytes, which q800sim never fetches). A missing
    `bytes_wait` on that path hung `--itlb` at every page crossing.
  - q800sim checks privilege before fetching the extension words of MOVEC,
    MOVES, MOVE to / from SR and FSAVE / FRESTORE (ANDI / ORI / EORI to SR
    and STOP fetch first). So in user state one of those cut off by a faulted
    page takes the privilege violation, raised at decode (vector 8, as a
    decode-time exception), not the fetch fault. S is the committed one,
    settled once the front end's queue is empty and no gsr writer is in the
    core. Found by `--itlb --afault` (6 seeds: `a7` off by 0x34, a format 7
    frame against q800sim's format 0).
  - An FP immediate on a faulted page: q800sim fetches it from the
    instruction stream (`fetch16`: SIZE word), but uisa `fpd.c` read it with
    longword program-space loads (SIZE long in the D side's frame). `fpd.c`
    now reads immediates (and FMOVEM's control-register immediates) as
    words, and a byte immediate as its whole word. PC-relative operands stay
    data loads. Found by `--itlb --fp --afault` (the frame's SSW byte: 02
    against 42).
  - An FPU instruction's routine reads words the flow's length does not
    count (FDBcc's displacement, FScc's EA words, FTRAPcc's operand, an
    immediate), from x2 / x3 or by program-space loads, all of which q800sim
    fetches. The fault-end check uses the instruction's own length
    (`fp_len`: cpGEN with its EA words and immediate, FScc / FDBcc /
    FTRAPcc, FBcc, FSAVE / FRESTORE), so those take the fetch fault instead
    of running on zeros. Found by `--itlb --fp --afault` (`fdbf`,
    `fst.b abs.L` at a page's end). Likewise a millicode instruction's
    full-format index word (its brief length's last word): its bd / od words
    count (`Machine::scan_full`). Found by `--itlb --unc --afault` (BFFFO with
    a full-format index at a page's end).
  - The assist's decode patches a memory bitfield's stacked SSW to SIZE byte
    (q800sim's bitfields access memory by bytes). Not for a fetch fault: if
    the run ends at a faulted page before the bitfield's end (with a
    full-format index word's words), it never ran. The assist's decode now
    waits for the bitfield's bytes or the run's end before deciding. Found by
    `--itlb --unc --afault` (an SSW byte 26 against 46).

**A bug the Linux run found (not W6).** JSR with a full-format EA pushed pc +
the brief length: `GPUSHR`'s lowered immediate lacked `Machine::full_extra`,
which the model adds. Linux's syscall dispatch, `jsr ([$3c32b4,d0.l*4])` at
25ee, returned to 25f2 instead of 25f6 (a DESYNC 38k instructions into user
mode). New directed test `jsr_full` (memory indirect with bd.L and an index,
with an od, (bd.L,An)); it fails on the old core with the same desync.

**Tests.**
- New directed tests:
  - `ifetch` / `ifetch8k` (4K / 8K pages). Code is copied at run time into
    remapped physical pages (VA page k -> PA page perm[k]; one alias), then
    pushed. The cases:
    - calls into every page, and an immediate crossing a page;
    - RTS in a page's last word with the next page invalid (no fault);
    - fetch faults on an opword (by a call, and by falling through), on an
      extension word, and through an invalid pointer and root;
    - user state on remapped code, and on an S page (TM 2);
    - `move.w sr,(d16,a0)` in a page's last word: in supervisor state the
      fetch fault, in user state the privilege violation first;
    - a store mapping an invalid page, then a call there at once (the
      store's data from a divide, so the walk must wait for it);
    - URP and SRP mapping one page to different code: supervisor, user, and
      an RTE straight into the user mapping;
    - BFEXTU with its extension word on an invalid page (SIZE word, no
      bitfield patch); FDBF with its displacement on an invalid page; BFEXTU
      with a full-format index word whose bd is on an invalid page;
    - a remap, PFLUSHA, call;
    - ITT0 off (region 0x00 through identity tables, handlers and vectors
      too), ITT0 user-only.

    Each has 13 fetch faults; every fill and walk is checked.
  - `jsr_full`, above.
- `m68k_gen --itlb` / `run_m68k.py --itlb`: ITT0 stays off, so all fetch
  (the program and the handlers) runs through the identity tables. With
  `--afault`, one page break in three is of the code page after the
  frontier's (invalid or S-only). The frontier's own page is never broken:
  fetches before the PFLUSHA could re-walk it where q800sim's TLB still hits.
  Execution reaches the broken page by an opword or by an extension word, and
  h_acc restores it from the frame's FA (not with `--cf`: its constructs
  run code out of emission order, so a broken page is reached at another
  point when the program replays). Because every instruction at that
  frontier faults, a stack 2 mod 4 cannot be avoided by another draw, so for
  fetch faults the generator accepts misaligned frame longwords and a
  misaligned handler (the core's MA re-run stores them). No page break is made at or just
  before a broken code page: its store and PFLUSHA are constructs, which
  cannot be drawn again, and would take the fetch fault.

**Regression** (final binaries: ooo_core 316e0188, m68k_gen b4a2fa4d; seeds
from 410000, one campaign at a time, -j 8):

| Campaign | Result | Checked | Fetch faults |
|---|---|---|---|
| uisa plain / `--crack 15` / `--crack 47` | 162/162 each | | |
| uisa repo `make test` (with the `fpd.c` change) | pass | | |
| directed (with `ifetch`, `ifetch8k`, `jsr_full`) | 122/122 | | |
| plain; `--cf` | 64/64; 64/64 | 558,911; 322,294 | |
| `--mmu`; with `--cf` | 64/64; 64/64 | 558,360; 322,255 | |
| `--afault`; with `--cf` | 64/64; 64/64 | 732,218; 322,045 | |
| `--unc`; `--misalign`; `--misalign --afault` | 64/64 each | 561,185; 532,531; 715,473 | |
| `--fp`; `--fp --afault` | 64/64; 64/64 | 468,141; 627,019 | |
| irq 5; xflush 97 | 32/32; 32/32 | 378,708; 278,002 | |
| `--itlb`; with `--cf` | 128/128; 64/64 | 1,115,579; 322,300 | |
| `--itlb --afault` | 256/256 | 2,296,831 | 108 |
| `--itlb --afault --cf` | 64/64 | 322,482 | (no code breaks) |
| `--itlb --unc --afault` | 128/128 | 1,141,221 | 46 |
| `--itlb --misalign --afault` | 64/64 | 555,585 | 32 |
| `--itlb --fp --afault` | 256/256 | 1,916,912 | 133 |
| `--itlb --afault` + irq 5; + xflush 97 | 64/64; 64/64 | 782,248; 572,670 | 28; 48 |

Earlier rounds of the same campaigns found the bugs above (privilege
order, FP immediates, FP lengths, the bitfield patch, full-format millicode
words, the generator's page-break guard); each was rerun on fresh seeds
after its fix. Dhrystone was not run (no image on the Mac mini); W6 changes
no timing with translation off except the L1I's tag (the same values).

**Mutants** (`~/m68k_work/mutants_w6.py`, each in a fresh APFS clone; the
directed tests `ifetch`, `ifetch8k`, `jsr_full`, `mc_mmu_xlate` and
`acc_fault`, and `--itlb --afault` seeds 1-8). All 13 are caught by the
directed tests. Several were not at first, and `ifetch` gained a case for
each (URP and SRP mapping a page to different code; an RTE into it; ITT0
user-only with an invalid identity page; a store mapping an invalid page
followed by a call there, with the store's data from a divide; a bitfield
and an FDBcc cut off by an invalid page). The random seeds catch few of them:
fetch faults are rare there.

| Mutant | Caught by |
|---|---|
| ITLB tag ignores S | ifetch, ifetch8k |
| no ITLB flush on `atc_flush` | ifetch, ifetch8k |
| extension-word fault FA = the pc | ifetch, ifetch8k; 2 of 8 seeds |
| fetch-fault SSW SIZE long | ifetch, ifetch8k; 2 of 8 seeds |
| ITT ignores its S field | ifetch, ifetch8k |
| no fetch hold for a gsr write | ifetch, ifetch8k |
| L1I tagged by VA | ifetch, ifetch8k |
| a fault for an instruction that just fits (`ilen >= rlen`) | ifetch, ifetch8k |
| JSR's return address without the full-format words | jsr_full |
| I walk without the empty-core / drain rule | ifetch, ifetch8k |
| no privilege check before the fetch fault | ifetch, ifetch8k |
| the bitfield SSW patch on a fetch fault | ifetch, ifetch8k |
| no FPU instruction length (`fp_len` 0) | ifetch, ifetch8k; seeds 391210, 391218 |

**Linux.** New q800sim checkpoints were taken near the stop
(`~/m68k_work/ckpt3`: 800M, 815M, 818.5M and 818.65M, restored from 60M in
12 s; the disk is unchanged since 60M, so a clone of the 60M image is the
disk).

| From | Checked | Reached | Cycles | IPC | Stop |
|---|---|---|---|---|---|
| 818.5M | 4,764,246 | 823,264,111 | 17,675,270 | 0.270 | out of the slice: `cas.l d0,d1,(a2)` at c044c652 (user space, cas.32.gd) |
| 2M (40M-cycle cap) | 16,178,969 | 18,178,918 | 40,000,000 | 0.404 | the cap (past the bus errors) |

From 818.5M: 2,874,398 block translations hit the ITLB, 10,487 walks (18
faulted), 9 fetch faults (user-space demand paging taken by Linux and
re-run), 123,052 ATC fills checked, 0 mismatched. User mode runs: `/init`
and the dynamic loader execute about 4.6M instructions past 818.66M before
the next blocker, a CAS that is out of the slice. From 2M (all kernel, TC.E
on, no ITT): 9.19M translations, 20,194 walks, 0 faults.

**Decisions and limits (open to review).**
- An ITLB miss costs a pipeline drain (`be_iwalk_ok`): simple and safe. A
  finer rule ("no unretired store") would cost less.
- The ITLB keeps no fault entries; a faulted page is walked again after
  each restart.
- 16 ITLB entries (the 68040 has 64, 4-way). CM is ignored for fetch: a
  noncachable code page is still cached in the L1I.
- Fetch translation holds only for S-dependent lines while a gsr write is
  pending.
- A decode-time exception whose selection read bytes past a faulted page
  takes the exception, not the fetch fault.
- An instruction whose data access q800sim would perform before fetching a
  later extension word on a faulted page takes the fetch fault in the RTL
  (fetch is done before decode), where q800sim may take the data fault.
  Not seen.

### Status: CAS, CAS2 and TAS (2026-11-22)

**The stop.** Linux from 818.5M stopped at 823,264,111 on `cas.l d0,d1,(a2)`
(glibc's atomics in user space, pc c044c652): out of the slice. Every form
was out: CAS.B / .W / .L's PLA flow holds a `cas.N` uop (the scope rejected
any cas: the core has only `cas.32`, and a cas flow must be allocated whole
and serialized, which the front end's lanes do not carry), and CAS2 and TAS
are millicode whose locked sequence (`ldl` / `stu` / `unlock`) the routine
scope rejected.

**What q800sim does** (ops.cc `cas`, `cas2`, TAS): a plain read, CMP's
flags, and the write if equal (else Dc takes the operand, its upper bits
kept for .B / .W). No lock and no LK bit; a fault on the read or the write
is the ordinary access-fault frame. CAS2 reads both operands, then writes
(Rn1) and (Rn2).

**The design.**
- *Locked accesses are plain accesses in the core* (`uisa_uop.sv` mem_op):
  `ldl.N` a zero-extending load, `stu.N` a store, `unlock` a NOP. The lock
  holds off other bus masters, and the core has none: SCSI is the CPU's
  pseudo-DMA, and SONIC DMA (B7) will have to respect it. `stu.c` stays
  undecoded (no routine uses it; `illegal_u_stu_c_32_gd` still passes).
- *CAS.B / .W / .L run as the `cas` millicode routine* (`fe68k_scope.hh`
  `eff_flow`: a PLA flow with a cas uop becomes the routine, with the same
  length). This avoids `cas.8` / `cas.16` in the core and a serialized-flow
  lane bit; CAS is rare.
- *Misaligned operands.* The MA re-run splits `ldl` / `stu` into byte
  pieces like any access (`mis_splittable`, `mis_byte_op`), as q800sim
  splits a page-crossing access. The old "misaligned locked access" stop is
  gone for millicode CAS / CAS2.
- *Uncached operands* (a noncachable page, the test device): the routine's
  accesses go through B0's millicode path as any uncached access.

**A deviation left for review: CAS2 with only (Rn2) write-protected.** uisa's
`cas2` routine first stores (Rn2)'s old value back, so a write fault on
either operand comes before any memory changes: uisa's faults-before-commits
rule, checked by its engine (`test_engine`: "cas2 (rn2) read-only"). q800sim
writes (Rn1), faults on (Rn2), and restarts the instruction, which reads the
new (Rn1) and so compares differently. (A 68040 completes the pending write
at RTE instead of restarting, which gives the routine's outcome.) Removing
the probe store matches q800sim but breaks the uisa rule and its test. It is
left as is: the directed test avoids the case, and the generator rejects a
CAS2 write fault. Linux does not use CAS2.

**Tests.**
- Directed:
  - `cas`: CAS.B / .W / .L succeeding and failing; every memory EA mode;
    flags from values setting N, V and C; Dc's upper bits; Dc = Du;
    CAS2.W / .L with both compares equal, either unequal, Rn a data and an
    address register, Dc1 = Dc2; TAS on 00 / 80 / 7f, a register and every
    mode.
  - `cas_unc`: the same cases on noncachable RAM.
  - `cas_fault` / `cas_fault8k` (17 access faults): CAS read faults; write
    faults on a W page when the compare succeeds (none when it fails); CAS2
    with its first page invalid, its second page invalid, its first page W;
    TAS read and write faults; user state on an S page.
  - `mis_cas` (was "not in slice"): CAS.L / .W and CAS2 at 2 mod 4 and odd
    addresses, and a CAS.L across a page.
- `m68k_gen`: one random instruction in 48 is a CAS or CAS2, made on memory
  an address register points at, half the time with Dc set to the operand
  first. 20,000 instructions now hold about 260 CAS, 50 CAS2 and 200 TAS
  (before: 13 CAS, no CAS2).

**Regression** (seeds from 430000, one campaign at a time, -j 8; the
generator's programs changed with the CAS draws):

| Campaign | Result | Checked |
|---|---|---|
| uisa plain / `--crack 15` / `--crack 47` | 162/162 each | |
| directed (with `cas`, `cas_unc`, `cas_fault`, `cas_fault8k`, `mis_cas`) | 126/126 | |
| plain; `--cf`; `--mmu` | 128/128; 64/64; 64/64 | 1,091,402; 322,112; 549,292 |
| `--afault`; with `--cf` | 128/128; 64/64 | 1,436,121; 322,442 |
| `--unc`; `--unc --afault` | 64/64; 64/64 | 549,632; 717,537 |
| `--misalign`; `--misalign --afault` | 128/128; 128/128 | 1,043,829; 1,408,183 |
| `--fp`; irq 5; xflush 97 | 64/64 each | 459,870; 744,638; 549,889 |
| `--itlb --afault`; `--itlb --misalign --afault`; `--itlb --unc --afault` | 128/128; 64/64; 64/64 | 1,125,896; 538,088; 563,908 |

`not_in_slice` used TAS as its out-of-slice instruction; it is MOVE16 now
(no routine). A first `--misalign --afault` sample found the CAS2
write-fault deviation twice (above), before the generator's rejection.

**Mutants** (`~/m68k_work/mutants_cas.py`: `cas`, `cas_fault`, `cas_unc`,
`mis_cas`, `acc_fault`, `mis_fault`, and `--afault` seeds 1-8). All 6 are
caught:

| Mutant | Caught by |
|---|---|
| `ldl.32` as a byte load | mis_cas, cas, cas_fault, cas_unc; 8 of 8 seeds |
| `ldl.16` sign-extended | cas, cas_fault, cas_unc; 8 of 8 seeds |
| `stu.16` as a byte store | cas, cas_fault, cas_unc; 8 of 8 seeds |
| `unlock` left illegal | mis_cas, cas, cas_fault, cas_unc; 8 of 8 seeds |
| CAS not routed to millicode | mis_cas, cas, cas_fault, cas_unc |
| misaligned locked accesses not split | mis_cas |

**Linux** from 818.65M (`~/m68k_work/ckpt3`, the 60M disk image):

| From | Checked | Reached | Cycles | IPC | Stop |
|---|---|---|---|---|---|
| 818.65M | 14,929,694 | 833,579,226 | 57,719,431 | 0.259 | MISMATCH: `moveq #$77,d0` at ef89b560 fetched as 0000 |

Past 823.26M through about 10M more user-space instructions (glibc's CAS
included), with 68 fetch faults, 46,309 instruction walks and 335,979 ATC
fills, all checked. The stop is not CAS. ef89b560 is a signal trampoline
(`moveq #119,d0`, sigreturn) the kernel wrote to the user stack and pushed
(CPUSHL by PA, which the front end's L1I takes: `I-cache invalidate op 0 at
005a7560`). The refetch reads physical 5a7560 through the fetch port, which
reads the RTL's DRAM image directly (top.cc `m68k_imem_word`), not through
the L2. The new code is most likely still dirty in the L2 (a line push goes
L1D -> L2), so the fetch reads the old bytes. The fetch port should fill
through the L2's L1I port, as uisa mode's l1i does: the L2 already takes a
line dirty in the L1D for an I-fill. That is the next slice. (A q800sim
checkpoint at 833.5M reproduces it 81k instructions in:
`~/m68k_work/ckpt3/ck833`.)

### Status: FETCH-L2, instruction fetch fills through the L2 (2026-11-22)

**The stop it fixes.** Linux from 818.65M stopped at 833,579,226: the core
fetched a signal trampoline (`moveq #119,d0`, written by the kernel to the
user stack at ef89b560, PA 5a7560) as the old stack bytes. From the 833.5M
checkpoint (`~/m68k_work/ckpt3/ck833`, 81k instructions before the stop):
the kernel's MOVES store put the line in the L1D (an L2 fill of 5a7560 from
DRAM), then its CPUSHL %bc by PA invalidated the front end's L1I line but
sent no MEM_WB. The L1D is 64 KB and virtually indexed: the store went to
the VA's set (ef89b560: 0xb56), the push looked at the PA's (5a7560:
0x756), found nothing dirty and wrote nothing back. The fetch port read the
RTL's DRAM image directly (top.cc m68k_imem_word), so it got the old bytes.
`t_smc` never caught it: it always pushes before running, with TC.E clear
(VA = PA, the same set), so the push writes the line through to DRAM; it
never runs code written without a push, nor pushes a line stored at another
colour.

**The design.**
- The front end's fills go through the L2's L1I port (core_l1d_l1i.sv: in
  m68k mode fe drives it; the uisa l1i is idle there). fe queues the
  model's line requests (16 entries) and sends them to the L2 one at a time,
  in order: a one-cycle request with the physical line address held until
  the answer, a whole-line cacheable MEM_LW. Each answer goes back to the
  model with its tag. The L2 makes the fill coherent: a line dirty in the
  L1D comes from the L1D (the L2 probes it at the colour it records), so
  code written through any VA is fetched correctly, pushed or not.
- The model limits its fills in flight to 8 of any stream (a redirected
  stream's fills stay until answered); without the limit the queue
  overflowed on Linux.
- The L1I is inclusive in the L2: the L2's L1I drops (before it replaces or
  writes around a line the L1I may hold: `l1i_blk_inv_*`) reach the model's
  L1I as well (`fe68k_l2_drop`: the line or its 128-byte block, no restart,
  no fetch hold). So an uncached store to code in the L1I drops it, as the
  L2 does for uisa mode's l1i.
- `m68k_imem_word` (the harness reading DRAM for the front end) is gone.

**Open (fixed 2026-11-28, "Status: CPUSH / CINV of the D-cache by PA",
below): CPUSH / CINV of the D-cache by PA in the VA-indexed L1D.** A line or
page push or invalidate looks at the PA's set; a line stored through a VA of
another colour is missed. Fetch is now coherent regardless (the fill probes
the L1D through the L2). (Only CPUSHL was in fact affected: CINVL and the
page ops already went to the L2 for every line they missed.)

**Tests.** New directed `smc_l2` / `smc_l2_8k`: fresh lines written and run
with no CPUSH; lines rewritten after running with CPUSH of both caches and
with CPUSH D + CINV I (line); lines in the L1I rewritten through a
noncachable DTT1 with no CINV (the L2's drop); TC.E set, code written
through a translated VA of another colour than its PA, pushed by PA and run
at the VA. It fails on the old fetch port (c27b203) at the first case. No DMA
path exists in the board yet (SCSI is CPU pseudo-DMA), so there is no DMA
case.

**Linux** from 833.5M: 12,749,069 instructions clean to 846,248,405 (the
60M-cycle cap; IPC 0.212), PRESCHK 0 tracking mismatches, 0 not-in-L2.
**Regression** (seeds from 440000, one campaign at a time, -j 8): uisa
162/162 plain, `--crack 15`, `--crack 47`; directed 128/128 (the old fetch
port, c27b203: 126/128, `smc_l2` / `smc_l2_8k`); plain 128/128 (1,090,646
checked), `--cf`, `--mmu`, `--mmu --cf`, `--unc`, `--unc --afault`,
`--misalign`, `--misalign --afault`, `--fp`, `--fp --afault`, irq 5, xflush
97, `--itlb`, `--itlb --unc --afault`, `--itlb --fp --afault`,
`--itlb --afault` + xflush 97 64/64 each; `--afault` and `--itlb --afault`
128/128 each. About 12.3M instructions checked, no failure.

**Cost** (no Dhrystone: no m68k compiler on the Mac mini). The directed tests:
27,209,308 cycles against 27,150,983 with the old fetch port (+0.2% over
120 tests); the most: `movem_forms` +24%, `movem_base` +18%, `icache_thrash`
+6% (long straight code: an L1I miss now pays the L2's latency, not a fixed
4 cycles). Linux from 818.65M for 57M cycles: 14,023,329 instructions
checked (IPC 0.246) against 14,718,171 (0.258), 4.7% fewer; PRESCHK 0 in
both.

**Mutants** (`~/m68k_work/mutants_fl2.py`: `smc_l2`, `smc_l2_8k`, `smc`,
`ifetch`, `cas_unc`, `line_cross`, `--itlb --afault` seeds 1-8):

| Mutant | Caught by |
|---|---|
| the L2's L1I drops not taken | smc_l2, smc_l2_8k |
| fill words not byte-swapped | all six tests; 8 of 8 seeds |
| no fill backpressure | not by these; Linux from 833.5M stops on the queue's overflow check |
| a drop of a block takes only its line | not caught: block drops come from R10000 block ops only, which 68k code never makes (equivalent here) |

**Linux, uncapped, from 833.5M** (FETCH-L2 e3828ad):

| From | Checked | Reached | Cycles | IPC | Stop |
|---|---|---|---|---|---|
| 833.5M | 259,165,405 | 1,092,660,836 | 1,182,519,108 | 0.219 | out of the slice: `stop #$2000` at 29d4 (the kernel's idle loop: B5) |

On the way: 1,102 interrupts, 13,607 device reads, 4,585,978 misaligned
re-runs, 8,764 FPU instructions, 1,783,389 instruction walks (1,650
faulted), 825 fetch faults (user demand paging); PRESCHK 0 tracking
mismatches, 0 not-in-L2. 6,306 s on the Mac mini. The next stop is B5: STOP
in the core and the idle warp.

### Status: MOVE16, the mov16 uop (2026-11-26)

**Before.** MOVE16 was out of the slice (no millicode routine, run natively
in the uisa model), and q800sim's `lineF` dispatched it only for
`(op & 0xffe0) == 0xf600`, so (Ax)+,(Ay)+ (f620-f627) took a line-F
exception and that branch of `move16()` was dead.

**q800sim** (branch `move16`): `lineF` takes f620-f627 too. The 68040 UM
(section 1, table note 7): "MOVE16 (ax)+,(ay)+ is functionally the same as
MOVE16 (ax),(ay)+ when ax = ay. The address register is only incremented
once, and the line is copied over itself", as `move16()` already did. A
fault is reported as a MOVE16 line transfer: SSW TT = 01, SIZE = line, RW
set on the read side and clear on the write side, FA = that side's effective
address (low bits included: the UM's "initial address for the access"; its
MOVE16 write bus error case warns that bits 1:0 may be set). The frame is
otherwise q800sim's restartable one (no write-backs, PD0-3 zero), as the RTL
stacks it.

**uisa.** `mov16 rs2, imm(rs1)` copies the line at rs1 + imm to rs2's line;
`mov16r rs2, imm(rs1)` copies rs2's line to rs1 + imm's (the CAS major's sz
3, a new MV format with a dir bit; mem_bytes 16, which widened uisa_dec_t's
mem_bytes to 5 bits). Every form is one of them, first in its flow, then
the postincrements:

| Form | Flow |
|---|---|
| (xxx).L,(Ay) / (xxx).L,(Ay)+ | `mov16 ay, abs(x0)` [+ `addi ay, ay, 16`] |
| (Ay),(xxx).L / (Ay)+,(xxx).L | `mov16r ay, abs(x0)` [+ `addi ay, ay, 16`] |
| (Ax)+,(Ay)+ (XSEL on the extension word, bit 15 set) | `mov16 ay, 0(ax); addi ax, ax, 16; addi ay, ay, 16` |
| (Ax)+,(Ax)+ (XSEL variant 1) | `mov16 ax, 0(ax); addi ax, ax, 16` |

The mov16 must be the flow's first uop: in m68k mode the non-speculative
point is the ROB head, and a flow retires whole, so a mov16 behind another
uop of its own instruction would wait forever (FLOW SPLIT). That is why
`mov16r` exists: `(Ay),(xxx).L` with `mov16` alone needs the address in a
temporary first. A fault anywhere restarts the instruction with nothing of
it committed, so the postincrements' order is not visible beyond that.

**The core.** One LSU entry and one ROB entry, two l1d passes:
- `uisa_uop.sv`: S_MOV16 / S_MOV16R, the source / destination register in
  srcA + imm and srcD (srcB would make the ROB wait for store data,
  `r_rob_sd_complete`); no destination.
- `exec.sv`: held and issued as cas is (the oldest LSU op, an atomic); at
  issue the entry goes out as the read pass (S_MOV16) or, once the l1d has
  answered that with a wakeup (`r_mem_sched_m16w`), the write pass
  (S_MOV16W), each at its own address (srcA + imm on the mem operand's side,
  srcD with no displacement on the other). The read pass translates as a load
  (SFC for .ga), the write pass as a store (DFC, write protection).
- `l1d.sv`: MEM_M16R / MEM_M16W are atomics: sent back until
  non-speculative, then queued with the queue empty. The read pass reads the
  source line into `r_m16_buf` (filling it on a miss) and answers with a
  wakeup (no ROB completion); the write pass writes the buffer over the
  destination line and completes. A destination miss fills the line first,
  like any store: it allocates, and the fill is wasted work (the 68040 does
  not allocate on MOVE16 and invalidates a write hit; the data is the same).
  The buffer needs no ownership: the mov16 is alone at the ROB head between
  its passes, and a restart re-runs the read pass.
- *Faults.* Either pass takes the ordinary guest faults (walk, write protect,
  a bus error), each answered for the one ROB entry; the destination is
  written only by a write pass that succeeds. The W5 assist stacks SSW TT =
  01, SIZE = line, RW from the pass (`mem_rsp_t.m16w`, kept per ROB entry in
  `r_rob_m16w`), FA = the pass's address.
- *Uncached.* An uncached pass is one line read (MEM_LW) or one whole-line
  write (MEM_SW) through the uncached path, the 68040's burst: RAM takes it.
  A device that cannot take a line (a 68040 bus answers with TBI and four
  longword accesses) is out of the slice: the board refuses the access
  (top.cc `m68k_dev_access`, "a device access the board does not take").
  Inside a flow an uncached pass is B0's GFAULT_FLOW and runs in the
  serialized re-run.
- *Coherence.* The write pass leaves a dirty L1D line like any store, so the
  L2's fill of an instruction fetch takes it from the L1D (FETCH-L2), and an
  uncached write pass is an uncached store (the L2 drops the L1I line).
- *The front end.* `fe68k_scope.hh`: a mov16 is not a cas (`is_mov16`:
  `cas_pla` would have run the `cas` routine for it) and is never misaligned.

**The fast-path map.** The absolute forms (f600-f61f) are PLA records (map
kind 1). (Ax)+,(Ay)+ (f620-f627) stays an XSEL flow handed by the C++ model
(kind 3, as CAS): Ay is in the extension word, and the RTL PLA substitutes
registers from the opword only -- the same gap as the brief index. A flow
that needs no Ay = Ax variant exists (`mov16; addi T, ax, 16; addi ay, ay,
16; add ax, T, x0`), so the one missing piece is an extension-word register
field in the PLA.

**A bug found on the way.** The fault side was first a flop in exec of the
last pass issued. After a faulting write pass answers, its LSU entry is free
and a younger MOVE16's read pass issues (speculatively; the l1d sends it
back), so the older one's frame said "read". 14 `--afault` seeds caught it
(the stacked SSW 056d against q800sim's 046d); the side now rides in the
answer (`m16w`). `move16_fault` has the case: write faults followed by
MOVE16s.

**Tests.**
- Directed (`directed.py`): `move16` (every form; 4 lines; the low bits
  set; (Ax)+,(Ax)+; source and destination in one line; adjacent lines,
  forward and backward; dirty source and destination lines; a cold
  source), `move16_exec` (code written by MOVE16 into fresh lines and run;
  then over lines already run, with CPUSH), `move16_fault` / `_8k` (read
  faults, write faults on W and invalid pages, every form and (Ax)+,(Ax)+,
  user state on S pages, write faults followed by MOVE16s: the SSW and FA
  compared with q800sim's), `move16_unc` (noncachable RAM both ways and to
  itself, low bits set), `move16_wrongpath` (48 MOVE16s on mispredicted
  paths). `not_in_slice` now uses CMP2.
- The generator (`m68k_gen`, both modes): one instruction in 40 a made
  MOVE16, every form, the addresses other address registers' values (so in
  the data regions), low bits and all.

**Results.** Gate (uisa x3, directed 134/134, the 19 random campaigns:
12,046,370 instructions checked, 0 failed). Linux from 818.65M for 57M
cycles: 13,622,380 instructions checked (0.239 per cycle; 0.2376 before),
clean -- and 0 MOVE16 passes: this Debian 6.6 kernel is built for every m68k
CPU, so `copy_page` is memcpy (the MOVE16 loop is only in 040/060-only
kernels; the kernel's text has no MOVE16 (Ax)+,(Ay)+). Linux exercises
nothing of MOVE16 here.

**Mutants** (`~/m68k_work/mut16`):

| Mutant | Caught by |
|---|---|
| the postincrement before the copy (`addi ax; mov16 ay, -16(ax)`) | every MOVE16 test (FLOW SPLIT); 8 of 8 `--cf` seeds |
| the low bits not ignored (a misaligned mov16) | `move16`, `move16_fault` / `_8k`, `move16_unc`; 8 of 8 `--cf` seeds |
| the fault side swapped | `move16_fault` / `_8k` (the SSW) |
| made speculatively (no wait for the ROB head) | `move16_wrongpath` |

### Status: A7 flows the z3 PLA proofs found (2026-11-26)

The z3 PLA proofs (m68k-formal-spec `pla/`, `EXAMPLES.md`) prove each PLA
flow against Boyer and Yu's MC68020 spec for every register, CCR and memory
value. A sweep of every opword where A7 is both an operand and moved by the
instruction (`gen_a7.py`: 35,511 instructions, A7 in either EA, A7 as the
index, LINK / UNLK / PEA / JSR / BSR / RTS) found two flow bugs, both in
uisa `spec/flows.yaml`, where q800sim agrees with the spec:

- **UNLK A7**: the flow loaded A7 from (A7) and then added 4, leaving the
  long + 4. The spec sets SP <- A7 + 4 first and then A7 <- (old A7): the
  load is the last write. Fix: `add a7, {A}, x0; addi a7, a7, 4;
  ld.32.gd {A}, -4(a7)` (right for every An).
- **JSR (A7) / JSR d16(A7)**: `gpushr` ran before `gjr a7, d`, so the target
  was 4 below the spec's (the EA comes from A7 before the push). Fix: an
  `a7base` template (tools/flows.py picks it when {base} is a7) computes the
  target into x27 first. The indexed forms already computed their address
  into a temp before the push; every other JSR keeps its 2-uop flow.

Everything else in the sweep proved or was not comparable: LINK A7 (pushes
the old A7, as the spec and q800sim), PEA (A7) / d16(A7), MOVE with A7 in
both EAs, A7 as an index. After the fix all 132 comparable JSR / UNLK
instances prove.

Why co-sim missed them: UNLK A7 loads A7 from a random long, which the
generator rejects (the stack pointer must stay in data); JSR (A7) needs code
at the stack address, and the generator keeps code and data apart. Neither
appears in compiled code (frames unlink with A6).

Tests: directed `a7_unlk`, `a7_jsr_ind`, `a7_jsr_d16` (each fails on the old
core: A7 off by 4 / a retire at the target - 4) and `a7_jsr_idx` (the
indexed forms, right before and after). The --cf generator builds the forms
on purpose: `a7_stack` (MOVE.L A7,-(A7) + UNLK A7; LINK A7,#0 + UNLK A7;
PEA (A7) / d16(A7) + ADDQ.L #4,A7) and `a7_jsr` (JSR (A7) / d16(A7) into a
routine in the code, the return address pushed into junk words before it:
a window both the bus and the model allow; in supervisor state under
interrupt mask 7, since A7 is then the interrupt stack). 32 --cf seeds built
667 JSR-via-A7 and 647 stack constructs, all clean.

Mutants (built in tree copies): `unlk_order` (the old UNLK flow) fails
`a7_unlk` and 16/16 --cf seeds; `jsr_push_first` (no a7base) fails
`a7_jsr_ind`, `a7_jsr_d16` and 16/16 --cf seeds.

## Milestone 3: the front end in RTL (plan, 2026-11-29)

The model's fetch, L1I, ITLB and predictors move to RTL bottom up. Each
stage keeps the model's interface above it, and passes every suite and the
Mac OS and Linux windows before the next. The predictor measurements below
(TAGE + RAS) are the performance baseline: a stage may cost a little IPC
where the model was idealised, never correctness.

| Stage | Moves to RTL | The model keeps |
|---|---|---|
| F1 | The L1I: tags, data, LRU, fill install, CPUSH / CINV invalidate, the L2's drops, uncached use-once | fetch blocks, predictions, predecode (from the bytes it is given) |
| F2 | ITLB, ITT match, cache mode, walk request | fetch blocks, predictions |
| F3 | BTB, TAGE, RAS, the bpu table and retire-time training (l1i.sv's mini-TAGE, the slot field widened for 8 parcels) | fetch blocks; it takes the predictions |
| F4 | The fetch pc, the block queue, restarts, decode's resteers, fetch hold | decode |
| F5 | Predecode and the length decoder (into the L1I), then alignment and PLA record formation | the slow path only: XSEL, MOVEM, millicode |

After F5 the C++ left is the slow decode path; an indirect-target
predictor (the A-line dispatcher's trap-number-dependent targets) comes
after, on the RTL.

### F1: the L1I in RTL

The model's L1I answered a lookup in the cycle it was made. The RTL's
(`l1i68k.sv`, in `fe.sv`) answers it the next cycle: fetch issues the
lookup for a block, and completes the block (its bytes, its predecode, the
predecode's predictions) when the answer comes. The next block's lookup goes
out in that same tick, so fetch still makes one block a cycle; only the
first block after a redirect is a cycle later. A miss requests the fill as
before, and the waiting blocks still take the fill's bytes from the
response. The L1I installs the line itself, unless it is uncached or an
invalidate came after it was requested. CPUSH / CINV of the I-cache and the
L2's drops reach the RTL arrays directly; the model keeps its epoch, its
blocks and its fetch hold.

### Status: F1, the L1I in RTL (2026-11-29)

`l1i68k.sv` holds the front end's L1I: 64 sets x 4 ways of 16-byte lines,
true LRU, physically tagged, as the model's was.
- A lookup answers combinationally from registered state; the model takes
  the answer at its next tick (`fe68k_l1i_rsp`). fetch_block is now
  fetch_issue (translate, look up) and fetch_complete (the block, its
  predecode -- computed by the model from the bytes it is given -- and the
  BTB / predecode predictions). Completing one block and issuing the next
  happen in one tick, so fetch still makes a block a cycle.
- Fills install from the fetch queue's head as their answers come, unless
  the line is uncached or an invalidate came after the request (the fetch
  queue's new `noinst` bit, set while the model's invalidate request is up:
  its `inv_epoch`). An invalidate or a drop of the line in the same cycle
  wins over the install.
- CPUSH / CINV of the I-cache (line, page by TC.P, all) clear lines on the
  registered request the model takes (`r_inv_*`); the L2's drops (a line or
  its 128-byte block) clear them directly.
- The evictions, the lines an invalidate cleared and the lines a drop
  cleared come back to the model's counters with each answer.
- The model's L1I arrays are gone. `fe68k_unit` answers lookups from a
  stand-in that holds the lines its fills brought.

Mutants: the L2's drops not reaching the arrays fail `smc_l2` and
`smc_l2_8k` (code the L1I keeps stale). CPUSH / CINV not reaching them is
not functionally visible here (the L2's drops keep the L1I coherent with
the core's stores); `smc` now also requires `l1i_inv_lines >= 18` (131
normally, 0 with the mutant).

Cost: the first block after a redirect is a cycle later. On the windows
(TAGE + RAS, 40M / 57M cycles): Linux 818.65M IPC 0.2815 -> 0.2809, Mac
2.75B 0.2111 -> 0.2035, Mac 3.0B 0.2560 -> 0.2552; the L1I's hits and
misses are the model's to within 1%. Mac 2.75B pays most: many decode
resteers of direct branches the BTB has not learned. F4, with the fetch
pc in RTL, looks up a cycle earlier and takes it back.

Found on the way: `fe68k_unit` fails when rebuilt from the committed tree
(02a5542) as well: its harness reads the model's field lanes, and most
instructions now go to the RTL as PLA records or sequencer flows. The
suite had been running a binary built before that. Open: rework the
harness to read the hand-off.

### Status: F2, instruction translation in RTL (2026-11-29)

`itlb68k.sv` translates the lookup's line in the same cycle the L1I looks it
up (the set index, PA[9:4], is in the page offset):
- ITT0 / ITT1, the first that matches for this S, give PA = VA and the
  cache mode; TC.E clear and none matching is untranslated and cachable;
- else 16 fully associative entries by {S, VA[31:12]}, true LRU, each with
  its page's PA and cache mode (MMUSR CM);
- else a miss. An ATC flush empties it.

The model sends the line's VA and the S it fetched in; the answer is the
translation's status, the PA, the cache mode and the L1I's answer for that
PA (none for a cache-inhibited line). It keeps the policy: the gsr hold
(checked before the lookup), when to ask for a walk, the faulted-page
record, and when a walk's answer is dropped (a restart or a flush while it
was out, a grant after the request went). A walk's answer it keeps goes to
the RTL as a fill (`FO_IF_*`, one tick); the lookup of that cycle sees it
already (a bypass).

Bug found by `ifetch` / `ifetch8k`, fixed: the lookup answered in the tick
a walk's answer came was issued before the fill, missed, and asked for a
second walk of the same page; that one ran after the program had moved on
and the checker's ATC fill check caught it reading tables the reference had
since changed (and it would have left a stale entry). A miss on the page
just filled now retries without a walk (77 walks in `ifetch`, from 127). An
ATC flush in the tick of a walk's answer cancels its fill.

F2's mutants: ATC flushes not reaching the RTL ITLB fail `ifetch` and
`ifetch8k` (the remapped page runs through its stale translation: `d0 rtl
3 reference 1`); the cache mode ignored fails `q8_nc_prefetch` (`a cached
read of the Quadra 800's device space`). Suites: directed and random
173/174 (the stale `fe68k_unit` above), control flow 32/32, `--mmu` 32/32,
`--itlb --afault` 48/48, `--itlb --unc --afault` 32/32, `--xflush-every 97`
32/32, uisa 162/162. Windows, IPC (F1 -> F2): Linux 0.2809 -> 0.2808, Mac
2.75B 0.2035 -> 0.2031, Mac 3.0B 0.2552 -> 0.2552; walks 52,414 -> 52,322
and 12,208 -> 11,347 (the duplicate walk gone).

### F3 / F4: the predecode question (measured 2026-11-29)

Fetch's predictions come from the BTB and, on a line the L1I gives, from
the predecode's candidates (`pd_scan`: direct branches and RTS the BTB has
not seen). Predecode is the model's until F5, so an RTL fetch unit before
then has the BTB alone, as r9999's / superdupersparc's `l1i.sv` does now
(one BTB bank per slot, its steering codes once predecode's).
`FE68K_NO_PD_PRED=1` makes the model fetch that way:

| Window | IPC, F2 | IPC, BTB only | Conditional mispredicts, F2 -> BTB only |
|---|---|---|---|
| Linux 818.65M | 0.2808 | 0.2786 (-0.8%) | 115,687 -> 137,333 |
| Mac 2.75B | 0.2031 | 0.2007 (-1.2%) | 38,207 -> 41,927 |
| Mac 3.0B | 0.2552 | 0.2552 | 705 -> 888 |

### F3 + F4: the fetch unit in RTL, BTB only (plan, 2026-11-29)

Decided: one RTL fetch unit, its predictions from the BTB alone (the
predecode's candidates return with F5). The model's predictors are
idealised in ways an RTL fetch unit is not, so the model changes to the
hardware's shape first, each change measured on the windows, and the RTL then
reproduces the model:

| Step | Where | What |
|---|---|---|
| F3a | model | BTB-only fetch (the default; `FE68K_PD_PRED=1` restores the predecode's candidates). The TAGE keyed by the line a branch ends in, one lookup a fetch block on the history at the block's start, a slot (the branch's last parcel, 0-7) in each tagged entry and 8 counters a line in the base (superdupersparc `l1i.sv`'s mini-TAGE, its 4 slots widened to 8; `FE68K_TAGE=end` keys by the end address as before). Millicode's branches, predicted at decode, get a predictor of their own (`FE68K_MC_SHARED=1` shares it) |
| F3b | model | The RAS repaired from a per-block checkpoint (the ghr, the top index, the valid count, the top entry), not a copy of the whole stack (`FE68K_RAS_FULL=1`: the copy) |
| F3c | RTL | `bp68k.sv`: the 68k BTB (256 sets x 4 ways, true LRU), the line-keyed TAGE, their retire-time training. The model's fetch looks them up with the L1I (the answer the next tick) and drives the training port; millicode's BTB entries (the jump tables) move to a table of the model's own |
| F4 | RTL | The fetch pc, the block queue with its checkpoints, the RAS, restarts and decode's resteers, the fetch hold; decode reads the head blocks |

### Status: F3a-F3c, the predictors in RTL (2026-11-29)

`bp68k.sv` (in `fe.sv`) holds the 68k BTB and the line-keyed TAGE and
answers the lookup in the cycle of the L1I's. The model's fetch takes its
answer: the hit ways (each one a branch of the line ending past the block's
start, its slot, class and target) and the 8 slots' directions. Retire
trains it over a one-a-cycle port. The model's own arrays stay as a shadow.
It checks every answer, whether or not fetch uses it (`BTB MISMATCH`, `TAGE
MISMATCH`), and applies each update in the tick the RTL's arrays have it,
two ticks after the port carries it. Every lookup also touches the LRU, as
the RTL does. Millicode's predictor and its jump-table BTB entries are the
model's own. The RTL's resettable state (valid bits, useful counters, LRU
ranks) is packed vectors, so a reset or the ageing is one write.

The windows, against the model's BTB-only fetch (`FE68K_NO_PD_PRED=1` on
F2):

| Window | IPC, F2 | IPC, F2 BTB only | IPC, F3c | F3c, RAS copied whole | Conditional mispredicts, BTB only -> F3c |
|---|---|---|---|---|---|
| Linux 818.65M | 0.2808 | 0.2786 | 0.2788 | 0.2788 | 137,333 -> 136,815 |
| Mac 2.75B | 0.2031 | 0.2007 | 0.1999 (-0.4%) | 0.1999 | 41,927 -> 44,526 |
| Mac 3.0B | 0.2552 | 0.2552 | 0.2552 | 0.2552 | 888 -> 894 |

The line-keyed TAGE costs 0.4% at Mac 2.75B and nothing elsewhere. The RAS
repaired from its checkpoint costs nothing measurable. No shadow check failed
in the three windows (about 28M lookups).

Suites on F3c: directed and random 173 of 174 (the one failure is
`fe68k_unit`, the harness failure that predates F3; the harness now takes
its predictor answers from the shadow, `fe68k_bp_self`), control-flow 32 of
32, MMU 32 of 32, the ITLB random modes 112 of 112, uisa 162 of 162.
Mutants, each against 5 directed tests and 12 control-flow seeds:
- `notouch`, the BTB lookup's LRU touch dropped: 13 of 17 fail, on `BTB
  MISMATCH`.
- `nobase`, the base counters never written: 16 of 17 fail, on `TAGE
  MISMATCH`.

Left for F4: the fetch pc, the block queue with its checkpoints (ghr, RAS
top, valid count, top entry), restarts, decode's resteers and the fetch
hold. After F4 the lookup can move a cycle earlier and the arrays can go to
block RAMs (the useful counters' ageing then becomes a sweep).

### F4: the fetch pc and the block queue (plan, 2026-11-29)

F4 moves the fetch pc, the block queue and the speculative and retired
histories into an RTL fetch unit, `fetch68k.sv`, around `bp68k`, `itlb68k`
and `l1i68k`. Decode stays C++ and drives the unit with commands; it reads
the head blocks (their bytes and predictions) through DPI. What decode
does to fetch today reduces to these commands:

| Command | From | The unit does |
|---|---|---|
| pop | decode, past an instruction | drop the head blocks decode is done with |
| resteer(bi, end, taken, target, op) | decode, a branch fetch predicted wrongly or not at all | keep block bi's predictions before end (and at end, when taken), drop the blocks after it, history = bi's checkpoint + those predictions + op (none, push npc for a direct call, pop for a return), fetch from target or the line's end |
| steer(target, op) | decode, an exception or interrupt entry, RTE's return | drop every block, history = the decode point's (the head block's checkpoint + its predictions up to dpc), op (a line-A trap: push dpc + 2), fetch from target |
| restart(pc, push) | the core | drop every block, history = the retired one (+ a line-A push not yet retired) |
| hold / release | an I-cache invalidate, then its restart | drop every block, stop fetching |
| fault page | the model's walk policy | a lookup on that page makes a faulted block |

The retired history (ghr, RAS) moves with it: the retire port carries the
direction shift, the call or return, and a gexit's line-A push.

Steps, as for F3:
- F4a (model): the block queue gets a fixed depth (`FE68K_FQ`, default 8),
  fetch stalling while it is full.
- F4b (RTL, shadow): `fetch68k.sv` runs beside the model's fetch, takes the
  same commands, and the model checks the unit's queue against its own
  every tick.
- F4c (RTL): the model's fetch goes, and decode reads the unit's queue.

### Status: F4a and F4b, the block queue's depth and the replica (2026-11-29)

F4a: the queue's depth hardly matters (`FE68K_FQ`), so the RTL gets 4
entries, the smallest:

| Window | 4 | 6 | 8 | unbounded |
|---|---|---|---|---|
| Linux 818.65M | 0.2793 | 0.2788 | 0.2788 | 0.2788 |
| Mac 2.75B | 0.2003 | 0.1998 | 0.2000 | 0.1999 |
| Mac 3.0B | 0.2552 | 0.2551 | 0.2551 | 0.2552 |

F4b: `fetch68k.sv` (in `fe.sv`) replays the model's fetch a cycle
behind it. The model's tick emits its fetch commands and the levels decode
owns as one packed vector (`fe68k_f4_cmds`), and keeps a snapshot of its
fetch state at the end of the tick. The unit applies the tick at the next
edge, in the model's order: the invalidate, the retired history op, the
restart, the fill response, decode's pop / resteer / steer / push commands,
then fetch. It uses the lookup answer and the fill response the model's tick
took, registered a cycle. After each step the unit sends its state
(`fe68k_f4_chk`, with the step number, so the order of the two always blocks
cannot matter), and the model compares it with that step's snapshot: the
control state, both histories, every block (bytes, predictions, checkpoint)
and every fill in flight (`F4 MISMATCH`). Resteer now takes "include the
prediction at the end" and a RAS op instead of a computed history, so both
sides compute it from the same command.

- Suites with the replica checked every cycle: directed and random 173 of
  174 (`fe68k_unit`, as before), control-flow 32 of 32, MMU 32 of 32, the
  ITLB random modes 112 of 112, uisa 162 of 162.
- The three windows ran their full length with no mismatch, about 137M
  cycles.
- Mutants, against 5 directed tests and 12 control-flow seeds:
  - `noflushout`, a resteer not resetting the outstanding count: 17 of 17
    fail.
  - `nohop`, a resteer ignoring decode's call push: 16 of 17 fail, on the
    RAS pointer.

### F4c: the fetch unit authoritative (2026-11-29)

Decode's commands reach the unit a cycle after decode makes them. The model
measured that first (`FE68K_F4C_ORDER=1`: fetch before decode in a tick,
decode not seeing the block made in it):

| Window | IPC, F4a (depth 4) | IPC, fetch before decode |
|---|---|---|
| Linux 818.65M | 0.2793 | 0.2793 |
| Mac 2.75B | 0.2003 | 0.2006 |
| Mac 3.0B | 0.2552 | 0.2552 |

`fetch68k.sv` now drives the lookups (`itlb68k`, `l1i68k`, `bp68k`) and the
fill requests itself, and the model no longer fetches. A cycle's step has two
stages:
- A: last tick's commands, then this cycle's fill response.
- B: fetch. The lookup issued last cycle completes its block with this
  cycle's answers, then the next lookup goes out.

Decode reads A's queue and speculative history before its tick
(`fe68k_f4_view`) into its `blocks` and `spec`. So it sees its own commands
applied, and not the block B makes at the same edge. Its edits to them in the
tick reach the unit as commands. The unit keeps its own retired history for
a restart. The model keeps its retired one for training (the TAGE's history
for a branch decode predicted, the jump-return table).

The walk policy stays the model's. The unit reports a translation miss for
the lookup it completed last cycle. A miss on a page whose walk answered in
the last few cycles, or whose walk faulted since the lookup, asks for no
walk: the lookup went out before the answer reached the ITLB. Without that
check `ifetch` walked a faulted page again, and the second walk's
used/modified writes disagreed with the reference.

A miss report can also be stale another way: decode's commands since the
lookup may have redirected fetch. With no check for that, the windows walked
pages off the path (Linux 64,167 walks, 1,547 faulted, against F4b's 51,997
and 152), so a miss now asks for a walk only while its line is still the
unit's fetch pc after stage A and decode redirected nothing in this tick.
The walk counts then match F4b exactly (Linux 51,935 / 152, Mac 2.75B
11,243).

Results, F4c:
- Suites: directed and random 173 of 174 (`fe68k_unit`: its harness has no
  fetch now, and failed before), control-flow 32 of 32, MMU 32 of 32, the
  ITLB random modes 112 of 112, uisa 162 of 162. The windows ran with no
  mismatch.
- IPC over the fixed-cycle windows: Linux 0.2784 (F4b 0.2793), Mac 3.0B
  0.2544 (0.2552). Mac 2.75B reads 0.1922 against 0.2003, but that window
  diverged: the same millicode work, 160K fewer 68k branches. Over the same
  6.32M instructions it takes 26.83M cycles against F4b's 26.68M (-0.55%).
- The cost is the extra cycle a restart takes to reach fetch: the restart
  is a command, applied at the edge after the model's tick. Taking the
  core's restart into the unit directly would recover it; a millicode
  restart's fetch pc and line-A push are decode's, so the model would export
  them as levels.

The model's fetch (`fetch_issue` / `fetch_translated` / `fetch_complete`,
the predecode's candidates, the fills, the fetch pc) is gone, and so is the
F4b replica check. `FE68K_PD_PRED` and `FE68K_FQ` went with them.

### Status: the restart's lookup in its cycle (2026-11-29)

`fetch68k.sv` takes the core's restart (`restart_valid` / `restart_pc` /
`restart_mc`) in the restart's cycle and sends the lookup at the restart pc
at that edge. A restart into millicode resumes 68k fetch at the oldest
millicode instruction's end, which the model publishes every tick (command
word 6). The restart itself is still the model's command, applied at the
next edge: it clears the queue and restores the retired history, including
a branch that retired in the restart's cycle. That edge completes the early
lookup only if its pc and tag are the ones the command left; otherwise the
lookup is dropped and fetch looks up again. The early lookup's TAGE history
is the retired history before that cycle's branch, so only the first block's
directions can differ.

| Window | IPC, F4b (the model's fetch) | F4c | F4c + early restart |
|---|---|---|---|
| Linux 818.65M | 0.2793 | 0.2784 | 0.2790 |
| Mac 2.75B | 0.2003 | 0.1922 (diverged) | 0.1998 |
| Mac 3.0B | 0.2552 | 0.2544 | 0.2552 |

Over the same 6.32M instructions from Mac 2.75B: 26.681M cycles with F4b,
26.828M with F4c, 26.700M with the early restart (-0.07%). The suites pass as
before (173 of 174, `fe68k_unit` as before; control-flow, MMU, the ITLB
random modes, uisa all clean), and the windows ran with no mismatch.

### Status: block RAMs for the L1I data, the BTB and the TAGE (2026-11-29)

The arrays read with the lookup going out (fetch68k's `nlk_*`, the next
cycle's lookup). A block RAM read at the edge before the lookup gives its
answer in the lookup's cycle, as the flops did.
- `l1i68k.sv`: the data is one `ram1r1w` a way, read with the next lookup's
  set (PA[9:4], from its VA). The tags, valid bits and LRU ranks stay flops:
  CPUSH / CINV of a page or of everything compares every line's tag in one
  cycle.
- `bp68k.sv`: a BTB set's 4 ways are one `ram2r1w` row; the base's lines and
  T1's and T2's entries are `ram2r1w`s too. Port 0 is the lookup's. Port 1 is
  training's, which now takes two stages: U0 reads, U1 computes and writes.
  So a retired branch reaches the arrays a cycle later, and the model's
  shadow applies it three ticks after the port carries it, not two. The
  valid bits, useful counters and LRU ranks stay flops.
- Every port has a bypass for a row written at the edge it read, so a write
  is seen by the next cycle's lookup and the next training, as with flops.
  The shadow checks every lookup exactly as before.

New directed test, `bp_sameline`: two data-dependent branches in one line,
back to back, which train the same TAGE rows from one lookup's history.

Results:
- Suites: directed and random 174 of 175 (`fe68k_unit` as before),
  control-flow 32 of 32, MMU 32 of 32, the ITLB random modes 112 of 112,
  uisa 162 of 162. No shadow or reference mismatch in the windows.
- IPC against the flops (881fb8d): Linux 0.27899 (0.27900), Mac 2.75B
  0.19976 (0.19979), Mac 3.0B 0.25520 (same); the fixed 6.32M instructions
  26,700,096 cycles against 26,700,145.
- Mutants, against 6 directed tests and 12 control-flow seeds:
  - `nol1ibyp`, the L1I data bypass removed: 12 of 18 fail on reference
    mismatches.
  - `nobtblbyp`, the BTB lookup bypass removed: 14 of 18 fail, on `BTB
    MISMATCH`.
- The training-port bypasses are not observable: no two training updates
  have come in consecutive cycles (3,080 updates in `bp_sameline`, none
  back to back), so the `not1ubyp` and `nobaseubyp` mutants pass. They stay
  for when the retire rate allows it.

### The indirect-target predictor: which history (measured 2026-11-29)

A tagged table of targets for indirect jumps and calls (JMP / JSR through
a register or memory, and an RTS the jump-return table calls a jump), with
1,024 entries, 12-bit tags and 2-bit confidence. It is keyed by the branch's
end and a history. Measured in the model at decode (`FE68K_ITP`): a
confident entry whose target differs from fetch's prediction resteers
decode, and retire trains it.

| Window | IPC, off | `ghr` (the block's direction history) | `path` (a hash of recent indirect targets) | `trap` (path + line-A opwords) |
|---|---|---|---|---|
| Linux 818.65M | 0.2790 | 0.2791 | 0.2790 | 0.2790 |
| Mac 2.75B | 0.1998 | 0.2010 | 0.1998 | 0.1998 |
| Mac 3.0B | 0.2552 | 0.2680 (+5.0%) | 0.2552 | 0.2566 |

With `ghr`, Mac 3.0B's call mispredicts (the Toolbox's indirect JSRs) go
from 60,950 to 734 and its indirect jumps (the dispatcher's RTS-as-jump)
from 61,927 to 1,913. The path histories almost never repeat (Linux 162 hits
in 113,773 lookups). The direction history is also superdupersparc's choice,
and it is the history the RTL already carries. The RTL predicts at fetch, in
`bp68k`, line-keyed with a slot field as the TAGE is.

### Status: the indirect-target predictor in RTL (2026-11-29)

`bp68k.sv` holds the indirect-target predictor next to the TAGE and the BTB:
- 1,024 entries in a `ram2r1w` row of {slot, 12-bit tag, target}; valid bits
  and 2-bit confidences in flops.
- Keyed by the line and the block's starting history (all 48 bits).
- Lookup gives the line's entry when it is confident. `fetch68k` gives its
  target to that slot's BTB way if the way is not a conditional branch or a
  return.
- Retire trains it over the existing port, with two new bits: indirect, and
  mispredicted by the front end. A hit gains confidence when right, loses it
  when wrong, and is replaced at 0. A miss allocates only for a mispredicted
  branch (an invalid or unconfident entry; else that entry loses confidence).
  It uses the two-stage training and the bypasses of the TAGE.
- The model's `itp_t` is its shadow (`ITP MISMATCH`). Decode only marks an
  indirect branch and the history of its block. The measurement at decode
  (`FE68K_ITP`) and the path-history code are gone.

Because the lookup is once a line on the block's starting history, a branch
in the indirect branch's own line is not in it. `itp_dispatch` (a new
directed test) puts the JSR in a line of its own behind a taken BRA. Its
handler choice repeats every 4 calls (h0 h1 h2 h2), from a counter: with
random choices the 48-bit history never repeats. It gets 53 call
mispredicts in 1,024 (the BTB alone 768). The test checker gains `("<=",
k)`.

| Window | IPC, block RAMs (1618227) | IPC, indirect predictor | Calls / indirect jumps mispredicted |
|---|---|---|---|
| Linux 818.65M | 0.27899 | 0.27905 | 11,932 / 8,108 -> 11,926 / 7,466 |
| Mac 2.75B | 0.19976 | 0.20061 (+0.4%) | 2,298 / 10,762 -> 2,055 / 9,183 |
| Mac 3.0B | 0.25520 | 0.26790 (+5.0%) | 60,950 / 61,927 -> 769 / 1,925 |

Over the same 6.32M instructions from Mac 2.75B: 26,665,709 cycles against
26,700,096.
- Suites: directed and random 175 of 176 (`fe68k_unit` as before),
  control-flow, MMU, the ITLB random modes, uisa all clean. No mismatch in
  the windows.
- Mutants:
  - `noitpuse`, fetch ignoring the predictor's target: `itp_dispatch` fails
    with 768 call mispredicts.
  - `noitpalloc`, an allocation never made valid: `ITP MISMATCH`.
- Open: a shorter history for the predictor, or a second table on a short
  one as the TAGE has, would serve data-dependent dispatch, which the 48-bit
  history cannot learn. Not measured.

### F5: predecode in RTL (plan, 2026-11-29)

Decided: predecode is computed at fill time and stored in the L1I with the
line (AMD style, as the model describes it). One length decoder runs over a
filled line's parcels as it installs. A per-line bit says the predecode is
ready, and a hit on a line still being predecoded gets none (decode takes
its full path).

The model's contract makes this tractable: every decision decode takes from
predecode is checked against the full decode, and a disagreement is a
re-decode. So the RTL's predecoder may mark anything it does not resolve as
incomplete, at a cycle's cost. Where it claims a length, the length must be
right.

The PLA map (`pla68k_map.hex`, 65,536 opwords) has each opword's kind
(illegal, PLA, sequencer, millicode, unmapped) and brief-format length.
Lengths are 2, 4, 6, 8 or 10 bytes. Within each top nibble there are 1 to
10 distinct (kind, length) pairs, depending on at most the low 12 bits (lines
5-D on 8 or 9). As logic it is small, where 8 copies of the 1.7 Mbit ROM
would not be.

| Step | What |
|---|---|
| F5a | `gen_ild68k.py` turns the map's kind and length into an SV function (`ild68k.vh`), with the branch class from the opword. `l1i68k` predecodes a filled line's 8 parcels into storage beside the data. The model checks every RTL parcel against `predecode_one`: agreement, lost coverage (RTL incomplete where the model is not), and a wrong claimed length (an abort). |
| F5b | Decode uses the RTL's predecode instead of `predecode_one`. |
| F5c | Fetch predictions from predecode (the direct branches and RTSes the BTB has not seen, about 1% IPC when it was the model's). |

Known gaps for F5a, marked incomplete: an indexed EA's full-format extension
words, FPU (line F) lengths, and an instruction that runs past the line.

### Status: F5a, the RTL's predecode, checked (2026-11-29)

- `ild68k_rom.sv`: a 65,536 x 12-bit ROM of each opword's predecode. The
  `gen_ild68k` tool builds `ild68k_map.hex` from the model's own
  `predecode_one`: each opword at a line's start, its extension words filled
  four ways (all brief format). 65,197 opwords give the same predecode for
  every filling. The other 339 depend on their extension words and are
  marked incomplete.
- `ild68k.vh` (`ild68k_pd`) adds what the ROM cannot know: an indexed EA
  whose extension word is full format, and an instruction past the line's
  end. The index word is the EA's last word, except a MOVE's source, whose
  words come first.
- `l1i68k.sv` predecodes each installed line, one parcel a cycle, through a
  queue of 4. It stores the 96 bits beside the data (a `ram1r1w` a way, read
  and bypassed with the data), with a ready bit a line.
- `fetch68k` carries a hit's predecode in its block (the block grows to 635
  bits; the new fields are at the top, so the old offsets stand).
- The model checks every parcel of every block against `predecode_one` (`PD
  MISMATCH`).

The first PLA-map version of the ROM marked illegal encodings as PLA
instructions: the map was made for the PLA, not for decode. The first index
rule read a MOVE's indexed source word at the end of the instruction; the
windows caught it (`MOVE.B (d8,A0,Xn),d16(A7)`), and `pd_move_full` now
tests it.

Results:
- Suites: directed and random 176 of 177 (`fe68k_unit` as before),
  control-flow, MMU, the ITLB random modes, uisa all clean.
- Windows: no parcel wrong in about 3 billion checks.
- IPC identical to a4b0927, since decode still uses the model's predecode.
- The RTL leaves 1.8% (Linux) to 3.6% (Mac) of parcels incomplete that the
  model resolves.

### Status: F5b, decode on the RTL's predecode; fills wait for retired stores (2026-11-29)

Decode now takes a block's predecode from the RTL. A block whose line hit
with its predecode ready gets the RTL's 8 parcels, still checked against
`predecode_one`. Any other block (its line came from a fill, or its
predecode was not ready) has every parcel incomplete, and decode takes its
full path. `FE68K_PD_MODEL=1` keeps the model's predecode, for the A/B.

F5b's slower decode on fresh lines exposed a race in the memory system,
which `smc_l2` and `smc_l2_8k` caught. They write code with stores and call
it with no CPUSH. A `JSR` mispredicts, and when it retires the core restarts
at the new code. The stores that wrote it have retired too, but can still be
draining into the L1D. The L1I misses, and the L2 takes the dirty line from
the L1D, here with only the first of three stores in it. The RTL then ran
`DC69 5E71` where the program had written `D280 4E75`. Before F5b the fill
always lost the race. Fix: `fe`'s fetch queue sends a fill to the L2
only when `l1d.sv`'s `gwalk_drained` holds, so every retired store has
reached the L1D. This is the walker's drain rule.

| Window | IPC, a4b0927 | F5b, model's predecode | F5b + drain gate, model's | F5b + drain gate, RTL's |
|---|---|---|---|---|
| Linux 818.65M | 0.27905 | 0.27905 | 0.27499 | 0.27487 |
| Mac 2.75B | 0.20061 | 0.20061 | 0.19633 | 0.19623 |
| Mac 3.0B | 0.26790 | 0.26790 | 0.26786 | 0.26786 |

- The RTL's predecode costs at most 0.05%.
- The drain gate costs 1.5% on Linux and 2.1% on Mac 2.75B: `gwalk_drained`
  also waits for the L1D's miss queue to be empty and every miss answered,
  not only for the retired stores. A narrower gate (only retired stores
  still in the LSU, and store misses still in flight) would keep the fix
  for less; it is the next step.
- Suites: directed and random 176 of 177 (`fe68k_unit` as before),
  control-flow, MMU, the ITLB random modes, uisa all clean.
- No mismatch in the windows. No parcel wrong.

### Status: the fill gate narrowed to retired stores (2026-11-29)

A plain store's LSU entry is freed only when the L1D has written it
(`exec.sv` `mem_st_done`, store misses included). So "no retired store
still in the LSU" (`lsu_sb.retired_pending` clear) is exactly "every retired
store is in the L1D". `core_l1d_l1i.sv` gives `fe` that, not
`gwalk_drained`, which also waited for every load miss.

| Window | IPC, no gate (unsafe) | `gwalk_drained` (4a64203) | retired stores only |
|---|---|---|---|
| Linux 818.65M | 0.27886 | 0.27487 | 0.27702 (-0.66%) |
| Mac 2.75B | 0.20070 | 0.19623 | 0.19814 (-1.3%) |
| Mac 3.0B | 0.26790 | 0.26786 | 0.26788 |

The rest of the cost comes from waiting for every retired store. A fill
cannot tell which store wrote its line: the LSU has virtual addresses, the
fill a physical line. Waiting only for stores to the fill's line would need
the L1D, which has each store's physical line once it is issued, to answer
"a retired store to this line is pending". Suites as before (176 of 177,
`fe68k_unit` as before; control-flow, MMU, the ITLB random modes, uisa
clean); `smc_l2` / `smc_l2_8k` pass; no mismatch in the windows.

### Change of direction: a byte queue and a general decoder (2026-11-30)

Measured with the RTL's predecode switched off (decode one 68k instruction a
cycle; 40M / 57M cycles):

| Window | IPC, predecode (9b6bf31) | IPC, one a cycle |
|---|---|---|
| Linux 818.65M | 0.277023 | 0.276752 (-0.10%) |
| Mac 2.75B | 0.198137 | 0.198132 |
| Mac 3.0B | 0.267884 | 0.267891 |

Decode is not the limit at this IPC (Linux: about 18M decode decisions in
57M cycles), so the second decode slot, the only thing predecode bought, is
worth nothing measurable.  Predecode cost 96 bits a 16-byte line (75% over
the L1I's data), a fill-time engine with a 64K-entry ROM, a block field of
97 bits and the line-crossing (`inc`) cases.  It is replaced by the
traditional arrangement: fetch blocks go into a byte queue, and one general
decoder decodes the instruction at its head from up to 22 bytes (the longest
68k instruction), whatever lines they came from.  Width, if a measurement
ever asks for it, comes later from short "fast" decoders at fixed byte
offsets behind the general one (2- and 4-byte instructions, the next
offset chosen from each one's own length), not from stored predecode.

### Status: G1, predecode removed (2026-11-30)

- `l1i68k` keeps only the bytes: the predecode engine, its queue, the
  per-way predecode RAM and the ready bits are gone.  `fetch68k`'s block
  drops `pd` / `pd_ok` (635 -> 538 bits).  `ild68k_rom.sv`, `ild68k.vh`,
  `ild68k_map.hex` and `gen_ild68k` stay in the tree, out of the RTL build,
  for G2's length decode.
- The model's decode takes one 68k instruction a cycle (millicode words
  still up to `DECODE_WIDTH`); `pd_check`, the blocks' predecode and the
  predecode counters are gone (`run_m68k.py`'s L1I line, and the
  `smc` / `line_cross` / `pd_incomplete` expectations, follow).
- IPC (fixed-cycle windows): Linux 0.276752, Mac 2.75B 0.198132, Mac 3.0B
  0.267891: the predecode-off numbers above.

### G2: the byte queue and the general decoder (plan, 2026-11-30)

The C++ model still finds each instruction (`decode_one`: its start, its
length, where it goes) and hands PLA records and flows to `dec68k`.  G2 moves
the finding into RTL in three steps, each checked against the model first:

| Step | What | Checked by |
|---|---|---|
| G2a | `gdec68k.sv`: the general decoder's length, route and class from a window of up to 22 bytes (the model sends the bytes it decoded from) | every 68k instruction decode takes, two ticks later (`fe68k_gd_rsp`) |
| G2b | the byte queue: the window comes from `fetch68k`'s blocks and the decode pc, not from the model | the window's bytes against the model's run |
| G2c | the RTL forms the PLA record (opword, extension words, pc, length) and advances the decode pc by the general decoder's length | `dec68k`'s records against the model's hand-over |

A long flow, a millicode entry or an out-of-slice stop stays the model's
until the long-flow and millicode ROMs are in RTL; the general decoder only
has to say which it is and how long it is.

### Status: G2a, the general decoder's length, route and class (2026-11-30)

- `gdec68k.sv`: the window (22 bytes, how many valid) registered with the
  length ROM's read; the answer the next cycle.  The ROM (`ild68k_rom`,
  now 13 bits) gains `ix` (bit 12): the opword has an indexed EA whose
  index word decode sizes (`gen_ild68k`: a full-format fill, 0x0120, makes
  it longer; a millicode routine sizes its own, so none there).  The
  decoder adds a full-format word's bd / od bytes (the source's, then a
  MOVE's destination's after it), and a reserved one (uisa
  `Machine::full_disp_bytes`: bd size 0, bit 3, I/IS 100, IS with I/IS
  1xx) is an out-of-slice stop.
- The model records, for the one 68k instruction decode takes a tick, the
  run's bytes and decode's length / route / class (`gd_note`, where
  `pd_check` was), sends them after the tick (`fe68k_gd_cmd`) and checks
  `gdec68k`'s answer two ticks later (`fe68k_gd_rsp`; `FE68K_GD_LAX=1`
  counts instead of aborting).  With a full-format index word a PLA flow and
  a long one are the expansion's choice (decode's `L.ends`), taken as one.
- Regression 176/177 (the long-standing `fe68k_unit`).  Windows (lax):

| Window | Checked | Not known | Wrong | Full-format index words |
|---|---|---|---|---|
| Linux 818.65M | 17,860,343 | 41,838 (0.23%) | 0 | 68,938 |
| Mac 2.75B | 12,506,474 | 54,528 (0.44%) | 0 | 16,439 |
| Mac 3.0B | 12,086,717 | 3 | 0 | 96,225 |

  IPC unchanged from G1 (nothing uses the answer yet).  "Not known" is the
  ROM's `inc`: the 339 opwords whose selection depends on their extension
  words (MULx.L / DIVx.L, MOVEM to registers, the bitfields, MOVE16) and
  windows too short for the instruction.  Their length is the opword's in
  most cases; their route needs a second-level decode of the first
  extension word before G2c can take them.

### Status: G2b, the aligner (2026-11-30)

- The byte queue is `fetch68k`'s block queue: `align68k.sv` takes the
  general decoder's window from it, as the model's `make_run` makes its
  run.  A block after the head starts at its line's start (a block ends at
  its line's end or a predicted-taken branch, and a taken one ends the run),
  so the window is the head's line and the next two joined (48 bytes),
  shifted by the decode pc's parcel (8 ways) and cut at the run's end (a
  taken end, an unfilled block; a faulted one marked).  An odd decode pc --
  only a wrong path has one, an address error -- has no window.
- The model gives the RTL its decode pc after each tick (`fe68k_gd_cmd`:
  valid while decode is in the 68k stream); the aligner reads stage A's
  queue (the view decode sees) and feeds `gdec68k` directly.  The next tick
  checks the window's bytes and count against decode's run, then the
  decoder's answer (`fe68k_gd_rsp`).  An instruction decode took at another
  pc that tick (after a restart or a millicode exit) is not checked.
- Windows (lax; the odd-pc fix came after, and real code has none):

| Window | Checked | Windows wrong | Decodes wrong | Not known | Not at the pc given |
|---|---|---|---|---|---|
| Linux 818.65M | 17,858,416 | 0 | 0 | 41,838 | 1,927 |
| Mac 2.75B | 12,495,670 | 0 | 0 | 54,179 | 10,804 |
| Mac 3.0B | 12,086,688 | 0 | 0 | 3 | 29 |

  IPC unchanged (nothing uses the answer yet).

### Status: G2c, the record former (2026-11-30)

- `rec68k.sv`, the stage after the general decoder: from the window (and
  the window's first three blocks, registered beside it), the decode pc and
  the decoder's length it forms a PLA record's body -- the opword (STOP as
  MOVE #imm,SR), the four extension words zero past the length, pc, npc --
  and what fetch predicted for a branch ending at npc: the block holding
  npc - 1 (the aligner's byte counts give first, second or third) and its
  prediction record ending at npc, and a direct branch's target (Bcc / BRA /
  BSR with an 8-, 16- or 32-bit displacement, DBcc, JMP / JSR abs.W, abs.L,
  d16(PC)).
- The model records its record body (where `pla_rec`), the lookup before
  decode's class check, and `dtgt` where the lowered flow is direct
  (`gd_now`), and checks `rec68k`'s with the general decoder's answer.
  Decode's use of the lookup -- the class check, a stale target's resteer,
  the branches decode predicts taken (a return's RAS top, the jump-return
  table) -- is still the model's.
- Regression 176/177 (the long-standing `fe68k_unit`).  Windows (lax), 0
  wrong in every check; IPC unchanged:

| Window | PLA records | Prediction lookups | Direct targets |
|---|---|---|---|
| Linux 818.65M | 16,402,598 | 17,690,553 | 3,024,357 |
| Mac 2.75B | 11,100,625 | 12,367,309 | 3,088,557 |
| Mac 3.0B | 10,564,655 | 11,605,079 | 2,387,869 |

What the model still does at decode, in the order it could move: whether an
instruction is a PLA record (the F6a probe, fold off), the extension-word
route for the 339 opwords the ROM cannot settle, decode's branch policy
(class check, resteers, RAS pops), and then the decode pc itself --
advancing by the decoder's length and handing `dec68k` the RTL's records,
the model keeping the long flows, millicode, exceptions and restarts.

### Fetch records (plan, 2026-11-30)

The unit of prediction from fetch to retire is the fetch record: one per
fetch block, given an index from an in-order table when fetch makes the
block.  Every uop decoded from the block carries the index to retire.
Before an instruction is allocated in the back end, everything its record
claims (a predicted branch ending inside it or at its end, its class, its
target, its direction; a branch it missed) is checked against the decoded
instruction; any disagreement flushes the front end, repairs the record and
resteers fetch (Intel's BAClear).  Retire trains from the record and frees
it.  Steps:

| Step | What |
|---|---|
| R1 | The table in `fetch68k`, the index on every uop to retire, freed by the core's retire report |
| R2 | Decode's verified branch view in the record; retire trains `bp68k` from the record (the model's per-branch `bpu` table goes, for 68k branches) |
| R3 | The verify stage in RTL (`rec68k` and the checks) drives the flush and resteer |

### Status: R1, the fetch-record table (2026-11-30)

- `fetch68k`: an in-order table of 16 (`NFR`), head and tail with a wrap
  bit; a block takes the tail's index when fetch makes it (`blk_t.frec`, at
  the block's top), and a lookup goes out only with an index free for its
  block.  Dropped blocks give theirs back: a resteer keeping blocks 0..k
  rewinds the tail past k's; a steer or an invalidate keeps only the head
  block's (instructions from it may be in flight).  A restart -- at the ROB's
  head, nothing younger survives -- empties the table by moving the head to
  the tail: the retire report of the uop that made the restart can arrive
  after it, so indices are not reused across a restart, and a report behind
  the head is stale (ignored) until the first retire inside the table.
- The index rides every uop: the model tags each uop with its instruction's
  block's index (a millicode routine's with its entering instruction's; -1,
  none, after a restart into millicode), in `FO_BPU` bits 11:6;
  `fe_lane_t` / `pla_rec_t` / `dec68k` / the core-row fill / `uop_t.frec` /
  the ROB carry it; `core.sv` reports the youngest retired uop's
  (`retire_frec`), which frees the records before it.  `uop_t` grew 6 bits,
  so the core-row ROM was regenerated (`gen_cf` only: the field rows and
  the map unchanged, byte for byte).
- Checks: a block's index is the one before it's + 1 (the model's view); a
  retired index outside the table is fatal (`fr_bad`).  Two xflush tests
  caught the restart ordering above before it was fixed.
- Regression 176/177 (the long-standing `fe68k_unit`).  Windows: IPC
  unchanged (Linux 0.276752, Mac 2.75B 0.198132, Mac 3.0B 0.267891); 0 bad
  retires; 16 records live at most, 6.3-6.5 on average; lookups held for a
  full table: Linux 4,470, Mac 2.75B 2,190, Mac 3.0B 347 (of 40-57M cycles).

### Status: R2, training from the fetch records (2026-11-30)

- A uop carries the record of the block holding its instruction's last
  byte (where its branch's prediction is), not its first: the freeing rules
  of R1 still hold (an instruction in flight ends at or before the head
  block).
- `trn68k.sv` holds the records' contents: what fetch gave (`fetch68k`'s
  `al_*`: the line and the history at the block's start, the one its
  predictions used), and decode's verified view of each branch it took,
  noted by its end's parcel (class -- after the jump-return table's
  reclassification --, the prediction decode went with, whether fetch
  predicted it and its direction, whether it is indirect).  The notes are the
  model's for now (`fe68k_note_cmd`), as is the verify stage that makes them
  (R3).
- The core's branch report carries the branch's end, record and millicode
  bit; `trn68k` makes `bp68k`'s training command from the record, as the
  model's `retire_branch` does (a conditional's TAGE update on the record's
  history, or the retired one if fetch did not predict it; the BTB on a
  taken branch; the indirect-target predictor on the record's history, with
  whether its prediction missed).
- R2a checked it against the model's command on every retired 68k branch;
  R2b trains `bp68k` from it.  The model's shadow tables still train from the
  model's command, so a difference would show as a BTB / TAGE / ITP
  mismatch: none.
- Regression 176/177 (the long-standing `fe68k_unit`).  Windows: every
  retired 68k branch checked, 0 wrong, none left to the model (Linux
  3,053,961, Mac 2.75B 2,414,658, Mac 3.0B 2,984,094); IPC identical
  (0.276752 / 0.198132 / 0.267891).
- Still the model's at retire: the retired history's updates (shift, push,
  pop: `f4_rh_set`), the jump-return table's training, millicode branches'
  and gexits' bookkeeping (exception returns, interrupt acknowledges), and
  the per-branch statistics -- so the `bpu` table stays, for those.

### Status: R3, the verify stage in RTL (2026-11-30)

- `rec68k.sv` gains decode's branch policy (BAClear), from the general
  decoder's route and class, the window's blocks and stage A's speculative
  history (registered beside them): the branch's class (Bcc / DBcc
  conditional; BRA unconditional; BSR / JSR call; JMP unconditional when
  direct, else indirect; RTS a return, or an indirect jump when the
  jump-return table says so); fetch's record checked against it (another
  class: dropped, and a taken end there undone); a predicted-taken direct
  branch to the wrong target sent to its displacement's; with no record, an
  unconditional, a direct call or a return predicted taken by decode (a
  return to the return stack's top at the branch: `fetch68k`'s `h_at`, now
  in `fe68k_blk.vh` with the block and history types); and the record's note
  for retire.
- The jump-return table moves to `trn68k.sv` (256 2-bit counters by a
  return's end): read by the verify stage, trained by a retired return on
  the retired return stack's top (`fetch68k`'s, exported).
- R3a checked every decision against the model's (class, direct, the final
  prediction, the resteer -- block, direction, target, history op --,
  whether fetch's record was dropped, the note).  R3b hands them over: a
  resteer decode makes on the branch path (flagged in its command) takes the
  verify stage's direction, target, history op and incl in `fetch68k` when
  it decided on the same end, and the record's note is the verify stage's
  when it answered for the pc decode took.  Decode still says when (the
  decode pc and the command stream's order are the model's until it moves).
- Regression 176/177 (the long-standing `fe68k_unit`).  Windows: IPC
  identical (0.276752 / 0.198132 / 0.267891); 41.7M decisions checked, 0
  wrong; every branch-path resteer the verify stage's (Linux 159,294, Mac
  2.75B 28,007, Mac 3.0B 33,380; none fell back); notes the verify stage's
  but for decode taking an instruction at another pc than the one given
  (Linux 1,328, Mac 2.75B 220, of 3.2-3.5M).

### Status: D1, the decode pc in RTL (2026-11-30)

- `fe.sv` gains the decode pc's register (`r_dpc`; `n_dpc` its next
  value, the pc the aligner and the general decoder take this cycle).  Each
  cycle it moves as the model's last tick moved its `dpc`, sent with the
  tick's command (`fe68k_gd_cmd`: held, a take, or a set with the model's
  pc):
  - a take -- decode took the one 68k instruction at the pc it was given,
    and that was the tick's one move of `dpc` -- goes to the verify stage's
    next pc: its prediction's target when it predicted the branch taken,
    else npc (`rec68k`'s);
  - a 68k restart goes to the core's restart pc (`restart_valid`'s first
    cycle, as the model's tick takes it);
  - the rest are the model's pc: a millicode restart (its instruction's
    npc), a steer to an exception handler or RTE's return, a millicode
    entry, a take the general decoder did not know (the extension-dependent
    opwords), and an "unclean" tick (decode took more than one instruction,
    or a take after another move).
- D1a checked `n_dpc` against the model's pc each cycle decode was in the
  68k stream (`fe68k_dp`, `FE68K_DP_LAX=1` counted); D1b drives the aligner
  and the record former's pc from it (the model's pc only checks it).
- The loop it closes -- the length ROM's answer, the verify stage's npc /
  target, the pc mux, the aligner's shift, the general decoder's window and
  ROM address -- is the front end's critical loop, one instruction a cycle
  (timing deferred).
- Still the model's: when decode takes an instruction (the uop queue's
  room, a run too short, a stop), the millicode routines' pc and exits, and
  exception / interrupt entry.
- Regression 176/177 (the long-standing `fe68k_unit`) at D1a and D1b, the
  check strict.  Windows (D1b): IPC identical (0.276752 / 0.198132 /
  0.267891); the decode pc checked 52.3M / 37.0M / 21.3M cycles, 0 wrong.
  Its source, Linux / Mac 2.75B / Mac 3.0B: the verify stage 17.69M /
  12.37M / 11.61M, the core's restart 161K / 349K / 9.7K, the model's 43K /
  53K / 29 (unknown takes 41K / 43K / 0, unclean 1.9K / 10.5K / 29), held
  the rest.

## Uncached instructions in millicode (design, 2026-12-01)

**The problem.** Today an instruction that touches uncached memory runs its
PLA flow until the access, takes `GFAULT_FLOW` (B0) with no access made,
flushes, and re-runs serialized. Two costs:
- **Correctness.** In the serialized re-run the device access happens, and a
  later access of the same instruction can still restart it, repeating the
  device read. The Mac OS SCSI driver hits this: `move.l (a1),(a2)+` reads
  the ESP's pseudo-DMA port, then stores into a buffer at 2 mod 4. When the
  store crosses a page (va 0xd3ffe, over 0xd4000), `exec.sv` gives it
  `bad_addr`, and the MA re-run reads the port again (the boot stops,
  "NOT IN SLICE"). The MA re-run also splits the port's aligned 4-byte read
  into byte reads.
- **Speed.** Every uncached instruction pays a flush and a serialized re-run.
  In the boot windows this is most of the time: 924K re-runs in 4.4M
  instructions at Mac 2.45B (IPC 0.110), 758K in 7.5M at 70M (0.187).

**Measured: uncached access is fixed per pc.** `M68K_RERUN_HIST` counts B0
re-runs and retirements by pc. In all six windows, every pc that took a B0
re-run took one on (essentially) every retirement:

| Window | PCs | B0 re-runs | Retirements at those pcs |
|---|---|---|---|
| Linux 818.65M | 67 | 1,182 | 1,182 |
| Mac 70M | 68 | 757,776 | 757,775 |
| Mac 2.45B | 51 | 924,265 | 924,272 |
| Mac 2.75B | 159 | 118,499 | 118,508 |
| Mac 3.0B | 35 | 4,928 | 4,928 |
| Mac 3.5B | 36 | 4,929 | 4,929 |

The instructions, by re-runs:
- byte register accesses (VIA, SCC, ESP): loads `move.b`, `and.b`, `tst.b`,
  `btst.b`; stores `move.b`; RMW `bclr.b`, `bset.b`, `eori.b`;
- long loads from the pseudo-DMA port (`move.l (a0),d5`);
- `move.l (a1),(a2)+`, the unrolled SCSI read loop;
- uncached VRAM loops (`and.l (a1),d3` / `move.l d3,(a1)+`);
- a few `move.b` mem,mem and `move16`.

### The mechanism

Three parts: a predictor in the front end, the B0 fault as its training
and its fallback, and millicode routines that make every access once.

**1. The front end's uncached predictor (`unc_pred`).** 64 entries,
direct-mapped by pc[6:1], tagged with pc[31:7], one valid bit each.
- Set when the core reports a B0 fault at a 68k pc (new: `exc_req` 6 with
  `exc_pc`; `core.sv` `w_m68k_gflow` joins `be_exc_req` with its own code).
- Read at decode: a hit on an opword that has an uncached routine
  (`UNC_ENTRY[opword] >= 0`, in the slice) decodes the instruction as that
  routine (`enter_mc`, as the zero-divide assist does). Otherwise the PLA
  flow, as today.
- No down-training in the first version: the data shows no pc that changes.
  A wrong prediction costs only speed (the routine is correct for cached
  memory too). The harness counts routine runs that made no uncached
  access, so a false-positive problem would show up.
- Model first (`fe68k.cc`), then RTL (a small module beside `trn68k.sv`,
  shadowed against the model as R1-R3 were).

**2. The B0 fault.** Unchanged in the core (no access made, flush, restart
at the 68k pc). The front end now also learns of it:
- trains `unc_pred` at that pc;
- if the opword has an uncached routine, arms the uncached assist (as
  `assist_armed`): the decode after the restart at that pc is the routine;
- otherwise today's serialized re-run of the PLA flow.

So the first execution of each pc pays one B0 fault, later executions none.

**3. The uncached routines (`millicode/uncached.c`).** Each millicode word
is its own ICQ instruction, and a one-uop `ld` / `st` waits for the ROB head
and never traps (B0's rule), so a routine's accesses each happen exactly
once, in order. The routine:
1. decodes the operands and computes every EA with `ea.c` `ea_addr`
   (saving the source's (An)+ / -(An) update for later; `commit_an`
   conventions);
2. probes every access, first and last byte (`probe.r.us` /
   `probe.w.ua`...), so `u` = all would succeed. A RMW destination is
   probed for write before its read;
3. if `u`: makes each access with `ld.c` / `st.c` (ordered after the probes
   by the `u` dependence). A spanning or misaligned access is split by the
   routine into naturally aligned pieces, low address first (as the 68040's
   bus does, and as q800sim's `crosses` does for page crossers). An aligned
   access stays whole, so the ESP port gets its one 4-byte read;
4. if not `u` (a real fault): makes the accesses in program order with
   plain `ld` / `st`, so the first faulting one takes W5's access fault,
   with its own size and direction for the frame. Earlier device accesses
   in that order have happened, and the RTE re-runs the instruction: this
   is q800sim's behaviour (`exec_one` restores registers, not the device,
   and the re-execution reads it again), which the checker replays;
5. sets the flags with the same uisa ops the PLA flows use, commits the
   (An)+ / -(An) updates and the destination register, and exits (gexit).

Routines, by what the measurement needs:
- `unc_move`: MOVE.B / .W / .L, any source and destination (Dn, An, #imm,
  memory; mem,mem). NZ set, VC cleared.
- `unc_read`: one memory operand read into a register or the flags only:
  AND / OR / ADD / SUB / CMP `<ea>,Dn`, TST, BTST, CMPI. A jump table on the
  opword selects the ALU op.
- `unc_rmw`: memory read-modify-write: BCLR / BSET / BCHG, ANDI / ORI / EORI
  / ADDI / SUBI `#,<ea>`, ADDQ / SUBQ, AND / OR / EOR / ADD / SUB `Dn,<ea>`.
- MOVE16 stays on the serialized re-run (one access, no repeat problem);
  so does every opword without a routine.

`UNC_ENTRY[opword]` comes from a new `uncached:` section of
`dispatch.yaml` (op names as `handlers:`), generated into the front end's
tables as `MC_ENTRY` is.

### What it fixes and what it leaves

- **Fixed:** the double device read for a page-crossing or misaligned
  access after a device read (the routine splits it, both pages probed
  first); the ESP port's byte-split read; and, for predicted pcs, the
  flush and serialized re-run.
- **Not changed:** cached misaligned page crossers on the fast path (the
  2.75B window's `movem.l` on a stack at 2 mod 4: 325 MA re-runs of 338
  executions) -- no device is involved; option B (the L1D translating the
  second page) is the fix if their cost matters. TAS / CAS2 locking (see
  the lock question below) is separate.
- **Interrupts:** millicode is not interruptible, so a routine is one
  instruction to interrupts, as the PLA flow was.

### Open questions

- RMW on a write-protected page: probe-for-write first faults before the
  read. Does q800sim read first, then fault on the write (and re-read on
  the RTE)? The routine must do what q800sim does; a directed test
  decides.
- Locked sequences (`ldl` / `stu`) are a plain load and store today, and
  SONIC DMA (B7) can land between them. Holding the L2's snoop ack while a
  lock flag is set (set at `ldl`'s retirement, cleared at `stu` / `unlock`'s)
  would close it. Not part of this work.

### Steps

| Step | What | Check |
|---|---|---|
| U1 | `core.sv`: B0 reported to the front end (`exc_req` 6); `fe68k.cc`: `unc_pred` trained, not yet used | regression; the model's table matches `M68K_RERUN_HIST`'s pcs |
| U2 | `uncached.c` `unc_move` and `dispatch.yaml` `uncached:`; the front end enters it on the armed B0 assist (fault path only) | `q8_mis_devfirst`, `q8_mis_devfirst8k`, new: a device read then a store across a true page boundary; a store into an invalid page after a device read (the frame, two reads as q800sim); Mac 2.75B past va 0xd3ffe |
| U3 | decode enters the routine on an `unc_pred` hit | IPC on Mac 70M / 2.45B / 2.75B; B0 re-runs fall to about one per pc |
| U4 | `unc_read`, `unc_rmw` | directed tests per op class (flags, (An)+, -(An), RMW on a WP page); the windows |
| U5 | `unc_pred` in RTL, shadowed against the model | the shadow strict; IPC unchanged |
| U6 | the Mac OS boot toward the Finder with `--fb-every` | frames |

### Status: U1 and U2 (2026-12-01)

**What changed from the design.**
- **No probes.** A millicode word is its own ICQ instruction, so an MA
  re-run restarts at the faulting word, after the earlier words (the
  device read) retired: the routine needs no probe-first ordering for a
  split. A real access fault (W5) re-runs the whole instruction and repeats
  the device read, which is what q800sim does. The routine is one-uop
  accesses in program order.
- **Routines only for two-access instructions.** The routine costs about
  170 cycles (each `rdg` / `wrg` serializes rename) against about 40 for
  B0's serialized re-run of the PLA flow. An instruction with one access
  cannot repeat one, so it keeps the serialized re-run. `unc_entry` is
  MOVE.B / .W / .L memory to memory (the SCSI loop's `move.l (a1),(a2)+`).
  With every MOVE through the routine Mac 2.45B ran at 0.026 IPC.
- **The routine is not serialized.** B0's restart at a 68k pc sets
  `r_gflow_ser`; when the first uop the front end delivers there is
  millicode (`r_gflow_68k`), `core.sv` drops it (`t_gflow_ser`).

**Changes.**
- `core.sv`, `core_l1d_l1i.sv`, `fe.sv`: `be_exc_unc` (B0 at a 68k pc),
  `exc_req` 6 to the model; `r_gflow_68k` / `t_gflow_ser`.
- `fe68k.cc`: `unc_pred` (64 entries, trained, not yet read), the armed
  uncached assist, `unc_entry`; `FE68K_NO_UNC` (A/B), `FE68K_UNC_LO` /
  `_HI` (a pc range, for bisecting).
- uisa `millicode/uncached.c` `unc_move`: `ea.c` for the EAs, the
  destination after an (An)+ / -(An) source on the same An (base, brief
  index, full-format index; `brk 7` only for a pre-indexed `[bd,Xi]` with
  the base suppressed and Xi the updated An).
- `top.cc`: a device write from a millicode word goes out before the
  reference steps the instruction: it waits (`g_m68k_rtl_writes`) and is
  matched as the reference writes. The MA double-read check skips a re-run
  at a millicode word. `M68K_RERUN_HIST`.
- Tests: `q8_unc_span` (new: a device read, then a store across a true 8K
  page boundary; (An)+ forms); `q8_mis_devfirst` now halts (was "not in
  slice"). Both fail on the pre-U2 binary.

**Results.**
- Regression 178/179 (`fe68k_unit`); `--unc` with `--mmu`, `--afault`,
  `--misalign`, `--cf` and all four: 120/120 (24 seeds each), and
  `--unc --misalign` 48/48. Found on the way: a full-format destination
  whose base is suppressed and whose index is the updated An
  (`misuncmmu_8`).
- Windows (IPC; before U2 in brackets): Linux 0.276752 (0.276752), Mac 70M
  0.1866 (0.1867), 2.45B 0.1101 (0.1101), 3.0B 0.2676 (0.2679), 2.75B
  0.0935 (0.115, which stopped at 39.6M cycles; now the full 40M, 62K
  routines).
- The predictor: 4,099 writes at Mac 2.75B for 159 pcs (64 entries
  thrash there). Sized at U3.

## The CPI breakdown, and CPUSHA stopping at the L2 (2026-12-01)

**The breakdown.** Every `--m68k` run writes `cpi.txt`, `cpi68k.txt` and
`cpimc.txt`; `m68k_tests/cpi_report.py RUN_DIR` prints IPC, UPC (every
retiring uop: `core_l1d_l1i.sv` `retire_uop_valid`), each cycle's category
(top.cc `CPI_NAME`: retire, the front end, restarts, serialization, the
head waiting on memory or execution, and the ICQ's atomic-commit gate split
by what the rest of the instruction waits for), split into the 68k side
and millicode, the millicode routines by label, and the costliest 68k
instructions with a routine's cycles charged to the instruction that
entered it.  The head status is a cycle ahead of the flopped retire
signals, so the harness classifies with the previous cycle's.

Linux 818.65M (IPC 0.277, UPC 0.547): retire 35.5%, the head on memory
21.1%, the gate behind a younger memory op 11.8% / a younger non-memory op
7.4%, restarts 10.8% (CPUSHP 9.7%), the front end 6.9%.  Mac 3.0B and 3.5B
are Mac OS's idle loop (the same instruction counts, re-runs and hot pcs
500M instructions apart; Mac OS never STOPs).  An early-commit experiment
(an instruction commits once its incomplete uops cannot fault) gave Linux
+0.2% and Mac boot +0.3-2.2% and was dropped: in-order retirement still
waits for the same latency.

**CPUSHA.** A whole-L1D push chained the core's L2 flush, and the L2 also
starts its own walk of every line whenever the L1D flushes (`l2.sv`
`WAIT_FOR_L1_FLUSH_DONE`): about 67K cycles a CPUSHA in the sim build, 26.5%
of Mac 2.75B.  `machine.vh` `CPUSH_TO_DRAM` (undefined by default; `make
CPUSH_TO_DRAM=1`): undefined, a CPUSHA stops at the L2 -- the core's
sequencer and the L2 (`flush_no_l2`) skip the walk.  The L2 is the
coherence point here (DMA snoops it, the L1I fills through it).  One
difference, noted in machine.vh: a dirty line of write-ignoring memory
(ROM on a copyback page) stays in the L2.  CPUSHL / CPUSHP still go to
DRAM: stopping them at the L2 gained Linux about 1% and broke `smc` and
`q8_rom_cb` (the ROM's dropped store).
- Regression 178/179 in both modes, the random `--unc`, `--mmu --cf`,
  `--afault --cf` programs 192/192.
- IPC: Mac 2.75B 0.0935 -> 0.1152 (+23%; CPUSHA 26.5% -> 2.5% of
  cycles), Mac 70M 0.1866 -> 0.1905, Linux 0.2768 -> 0.2774, Mac 2.45B
  and 3.0B unchanged.

### The D-ATC's size (2026-12-01)

On the benchmark train windows the L1D's own counters show a 33-43% hit rate,
but that is how they count: `cache_accesses` counts every port-2 pass, and a
plain store makes two (the address pass and the commit), neither a hit.
Sim-only `[P2STAT]` counters (l1d.sv, `final`) sort each pass by outcome:
loads hit 97-99%, real misses are about 0.3-1% of passes, and port 2 is busy
27-46% of cycles. The memory-side cost is the D-ATC instead. With 16
entries, bench A and bench H had a walk in flight (about 22 cycles: three
descriptor reads that hit in the L2) on 24% and 19% of cycles with nothing
retiring. 64 entries, the 68040's D-ATC size (still fully associative, a
flip-flop CAM: about 4x the 16-entry LUT cost), measures:

| benchmark | ATC fills 16 -> 64 | IPC 16 | IPC 64 |
|---|---|---|---|
| bench A | 153,744 -> 3,129 | 0.296 | 0.405 (+37%) |
| bench H | 126,976 -> 11,451 | 0.406 | 0.524 (+29%) |
| bench G | 44,454 -> 3,729 | 0.504 | 0.547 (+8.5%) |
| bench C | 34,745 -> 2,472 | 0.489 | 0.515 (+5.5%) |
| bench E / bench F / bench D / bench B | | | +0.7-1.8% |

(One train checkpoint per benchmark, 15M cycles each.)

### The second-level ATC (2026-12-01)

`mmu040.sv` now has a second-level ATC: sparc `mmu.sv`'s second-level TLB,
256 direct-mapped entries (`LG_L2ATC_ENTRIES`, 0 disables), behind both the
D-ATC and the front end's ITLB. A walk looks it up in LOOKUP, the cycle
after the request. A hit is taken only when the full walk would write no
U / M bit: the filling walk set every U, and a write hits only an entry with
M set and no write protect, so the checker's U / M comparison is unchanged
(bench A: 185,783 fill walks' U / M checked, 0 mismatched). Every ATC flush clears it.

| benchmark | D-ATC 16 | 16 + L2 | 64 | 64 + L2 |
|---|---|---|---|---|
| bench A | 0.296 | 0.349 | 0.405 | 0.406 |
| bench H | 0.406 | 0.462 | 0.524 | 0.533 |
| bench G | 0.504 | 0.531 | 0.547 | 0.557 |
| bench C | 0.489 | 0.513 | 0.515 | 0.526 |

Behind 16 entries it hits 99% of bench A's walks yet recovers only half the
64-entry gain: a D-ATC miss still waits at `w_gx_may_walk2` (l1d.sv) for
its older plain stores to drain before it may walk, and that wait is not
needed when the second level hits (it reads no descriptor).

**Lookup-only requests.** So a D-ATC miss now asks the walker for a
lookup-only answer first (l1d.sv `t_glook_start`, mmu040.sv `req_look`),
ahead of both waits (port 2's older-store hold and the drain rule). A hit
fills the D-ATC; a miss (`rsp_nohit`: nothing read or written, no checker
hook) is remembered by the access's LSU slot (`r_glm`), and its replay takes
the full walk as before. (A first version remembered the miss in one
register for all accesses: two accesses missing in turn cleared each other's
and looked up forever, a livelock in 60 of the random programs.)

| benchmark | 16 | 16 + L2 | 16 + L2, lookup first | 64 | 64 + L2, lookup first |
|---|---|---|---|---|---|
| bench A | 0.296 | 0.349 | 0.374 | 0.405 | 0.407 |
| bench H | 0.406 | 0.462 | 0.489 | 0.524 | 0.533 |
| bench G | 0.504 | 0.531 | 0.542 | 0.547 | 0.557 |
| bench C | 0.489 | 0.513 | 0.519 | 0.515 | 0.526 |

Behind 16 entries a D-ATC miss that hits the second level still costs about
four cycles with nothing retiring (back to the LSU with BLK_TLB, the
request, IDLE -> LOOKUP -> DONE, the fill, the re-issue); go misses the
16-entry D-ATC 214K times in 15M cycles.

The default stays 16 entries (`N_GATC_ENTRIES`, a knob: `make
N_GATC_ENTRIES=64`) with the 256-entry second level (`LG_L2ATC_ENTRIES`,
`make LG_L2ATC_ENTRIES=0` turns it and the lookup-only requests off).

## gate_exec: what the head waits for (2026-12-01)

`gate_exec` (the head is complete but a younger non-memory uop of its
instruction is not) is 8-14% of the benchmark train windows' cycles. Most of it
is two serial chains inside one 68k instruction:

| benchmark | gate_exec | MOVE.L mem,Dn | MOVE.B/W mem,Dn | DBF |
|---|---|---|---|---|
| bench A | 11.5% | 7.9% | 0.0% | 0.0% |
| bench B | 14.1% | ~13% (its hot loads do not disassemble in cpi68k.txt) | | 0.0% |
| bench C | 7.9% | 3.0% | 1.2% | 0.0% |
| bench D | 13.4% | 4.0% | 0.1% | 6.1% |
| bench E | 10.3% | 2.1% | 2.4% | 0.0% |
| bench F | 14.0% | 2.9% | 1.3% | 0.0% (MULS.L 4.0%) |
| bench G | 10.9% | 3.9% | 1.7% | 0.0% |
| bench H | 9.4% | 4.3% | 0.5% | 0.0% |

- **A load into Dn** is `ld.N.gd x28` then `mov.N Dn, x28` (the mov sets
  NZVC). The dependent mov issues the cycle after the load completes (90% of
  a go trace's) and completes a cycle later, so the instruction retires two cycles
  after its data returns. Now a load that writes NZVC itself: below.
- **DBF** (DBRA) was `subi.16.nf Dn, 1; addi T, Dn, 1; zext16 T, T; gbnz T`,
  four deep. It branches unless the old Dn.W was 0, so the flow now reads it
  before the decrement: `zext16 T, Dn; subi.16.nf Dn, 1; gbnz T` (uisa
  `spec/flows.yaml`), two deep and one uop shorter. bench D 0.5232 ->
  0.5401 IPC (+3.2%; its two hot DBRAs' gate_exec 904K -> 622K cycles), the
  other seven unchanged, 0 checker mismatches.

### ld.32.f: MOVE.L's flags from the load (2026-12-01)

uisa `ld.32.f` (major 39, freed by moving the BF ops to ALU fn 96-98; FP keeps 49-52): ld.32, and N = bit 31,
Z = (value == 0), V = C = 0, X kept, MOVE.L's flags. tools/flows.py's
peephole (`flag_load`) folds `ld.32 T, ...` ... `mov.32 R, T` into it
across flagless base ops: `MOVE.L <mem>,Dn` loads Dn directly (one uop for
(An), (d16,An), abs; the (An)+ update after it), and MOVE.L to memory and
TST.L keep T and drop the mov. NeXTSTEP boot mix: 1.62 -> 1.53 uops per
68k instruction.

- RTL: uisa_uop.sv decodes it as LW with `flags_dst_valid`. A load holds its
  LSU slot until its data returns (lsu_hold), so exec.sv reads the slot's
  icc_dst at the response (`w_mwb_icc*`, as the probe's `u`, `w_mwb_u*`) and
  writes NZVC from the load data with the PRF: a third `r_icc_prf` write
  port beside ALU0's and ALU1's, its wakeup in the ALU scheduler (allocation
  and entries), the in-flight clear and the checker's `flags_prf_wr`. A stale
  response carries no dst_valid (l1d.sv `w_rsp_stale`).
- MA (fe68k_scope.hh `mis_split_one`): a misaligned ld.32.f splits into the
  byte pieces and a plain `or`, then a flags-only `mov.32 x0, rd`, the
  flow's old shape, which `mis_sink` moves past the last access (a flag
  write ahead of a memory destination's store pieces breaks P1).
- An uncached `MOVE.L d16(An),Dn` is now one uop and runs at the head with no
  re-run (`unc_wrongpath` expects 0 re-runs).
- MOVE.B / .W keep the load and `mov.N` (theirs merge into Dn).

| benchmark | IPC, DBF | IPC, ld.32.f | gate_exec |
|---|---|---|---|
| bench A | 0.3738 | 0.4045 (+8.2%) | 11.5% -> 4.0% |
| bench B | 0.5034 | 0.5232 (+3.9%) | 14.1% -> 11.8% |
| bench C | 0.5188 | 0.5362 (+3.4%) | 7.9% -> 7.2% |
| bench D | 0.5401 | 0.5741 (+6.3%) | 11.8% -> 7.1% |
| bench E | 0.6337 | 0.6570 (+3.7%) | 10.3% -> 7.6% |
| bench F | 0.5425 | 0.5620 (+3.6%) | 14.0% -> 12.3% |
| bench G | 0.5416 | 0.5730 (+5.8%) | 10.9% -> 8.3% |
| bench H | 0.4890 | 0.5173 (+5.8%) | 9.4% -> 4.0% |

0 checker mismatches; regression 178/179, the random programs 168/168.

## H: the hand-over in RTL (plan, 2026-12-02)

`dec68k` already expands a PLA record from the PLA ROM, and `rec68k` already
forms the same record (opword, extension words, pc, npc, the prediction)
and checks it against the model's (G2c, R3).  What is still the model's is
*whether* the instruction at the decode pc is a PLA record and *when* decode
takes it: `decode_one` decides, puts it in its uop queue (`q`, 8 entries),
and `hand_over` passes it to the raw instruction queue as `r_hand_rec`
(`fe68k_hand` 17-20).  About 93% of 68k instructions are PLA records
(Linux: 16.4M of 17.7M decode decisions), so moving these two decisions
leaves the model with only the slow path: long flows, MOVEM, millicode, the
MA / uncached / zero-divide re-runs, exceptions, interrupts and restarts.

Each step is checked against the model first and then made authoritative,
as F4, G2 and R3 were.

| Step | What | Checked by |
|---|---|---|
| H1 | The PLA-record bit: the length ROM (`ild68k_rom`) gains a bit that is set when the opword's flow is a PLA record whatever its extension words are. That means no second-level select (`XSEL_INDEX`), kind K_PLA, one ICQ instruction, at most 4 core uops, and lowering is at most an opcode rename. It is ANDed with `!ix` and len <= 10 from the general decoder | the model's `pla_rec` on every take it makes (`gd_now.pla`), mismatches counted by opword |
| H2 | The RTL's take: the verify stage answered for the decode pc (`w_vf_ok`); the H1 bit; the window holds the whole instruction (`w_al_n >= len`) with no taken or fault end inside it; the raw queue has a free entry; decode is not held; and nothing is armed that the model owns (see below) | a per-cycle compare against the model's (took && pla_rec); disagreements counted by reason |
| H3 | Authoritative. On an RTL take, `rec68k`'s record (`frec` = the note's record, `tag` from the model, sim only) goes into `r_hand_rec`, and the decode pc moves from the RTL's take rather than `r_dp_ev`. The model still decodes the same instruction for its own state (blocks, dpc, the checker's uops) but does not queue it, and checks it was handed | the regression, the 8 benchmark windows and the Linux / Mac windows: IPC within noise, 0 checker mismatches |

"Armed, the model owns" in H2 means any of these:
- the model's uop queue or sequencer queue is not empty;
- decode is in millicode;
- a stop is pending;
- an access-fault, zero-divide, MA or uncached re-run is armed at a restart pc;
- an interrupt is pending at the boundary.

Of these, only the queue state is the model's.  The re-run arms come from the
core's `be_exc_req` / `be_exc_mis` / `be_exc_unc` and `irq_level`, which
`fe` already registers, so H2 keeps its own copies.

The one design decision is ordering.  An RTL-taken record must reach the
raw queue behind any model flow still in `q`.  The plan is the simple
rule: the RTL takes only when `q` and the sequencer queue are empty.  At one
68k instruction a cycle and two hand-overs a cycle, `q` should be empty at
nearly every PLA take.  H2 measures it: PLA takes the model made with `q`
non-empty, and cycles with an interrupt pending.  If the rule turns out to
cost IPC, the fallback is a placeholder in `q` that `hand_over` hands as
"the RTL's next record", from a small record FIFO in `fe`.  That keeps
order with no gate.

Later steps, not part of H:
- the 339 extension-dependent opwords (the general decoder's `known` = 0)
  stay the model's;
- the model's queue moves into RTL;
- the long-flow and millicode ROMs come after.

Timing: H3 puts the take decision on the decode pc loop (length ROM ->
verify -> `n_dpc` -> aligner -> decoder).  That loop is already deferred
(D1), and H adds an AND of the gates to it.

### Status: H1, the length ROM's pla bit (2026-12-02)

- `fe68k.cc`: decode's PLA-record test is factored out of `decode_one`:
  - `pla_uops` resolves the uops and their immediates;
  - `pla_cov` classifies what lowering did;
  - `pla_shape` is the static test (no second-level select, K_PLA, at most
    an opcode rename, one ICQ instruction, <= 10 bytes, <= 4 core uops).

  `decode_one`'s `pla_rec` is `pla_shape`, `--pla-hand` and not an MA
  re-run. `pla_probe_at` runs the same selection, index words, immediates
  and lowering on a line's bytes, and `fe68k_pla_probe` exports it.
- `gen_ild68k`: bit 13 of the length ROM, `pla`, is set when the route is
  PLA, there is no indexed EA, and `pla_shape` holds for all four extension
  fills. 35,980 opwords have it. Bits 12:0 are unchanged (checked entry by
  entry).
- `ild68k_rom` is 14 bits wide. `gdec68k`'s `out_pla` is `q[13]`, cleared
  for a reserved or full-format index word.
- The check (`fe68k_gd_rsp`, rec bit 182): wherever decode reaches the PLA
  test and the decoder's length agrees, the bit must equal `pla_shape`.
  - A set bit decode disagrees with is a MISMATCH (fatal unless
    FE68K_GD_LAX).
  - A clear bit on a PLA record is a miss (counted; the first 20 are
    printed).
  - A set bit off the PLA path (millicode, out of the slice, an exception)
    is counted.
- Regression 178/179 (the long-standing `fe68k_unit`); the random programs
  168/168.

| Window | checked | PLA records | missed | wrong | set off the path |
|---|---|---|---|---|---|
| bench A | 8,978,225 | 7,083,494 | 0 | 0 | 0 |
| bench B | 7,610,008 | 7,188,998 | 0 | 0 | 0 |
| bench C | 9,381,951 | 8,828,850 | 0 | 0 | 0 |
| bench D | 11,324,328 | 11,027,369 | 0 | 0 | 0 |
| bench E | 11,166,807 | 10,908,191 | 0 | 0 | 0 |
| bench F | 9,542,269 | 8,519,680 | 0 | 0 | 0 |
| bench G | 8,947,562 | 8,311,570 | 0 | 0 | 0 |
| bench H | 7,975,050 | 7,456,864 | 0 | 0 | 0 |
| Mac 2.75B | 7,598,603 | 7,101,017 | 0 | 0 | 0 |
| Mac 3.0B | 11,838,530 | 10,777,547 | 0 | 0 | 0 |

- The benchmark windows retire the same instruction counts as the ld.32.f binary:
  the bit is only checked.
- The Linux 818.65M window does not restore: `restore()` fails silently
  after the checkpoint read, on this binary and on Dec 1's alike, likely
  since b7e8d0f attached the disks before the restore.
- Mac windows: 2.75B 0.116572, 3.0B 0.273264, against Dec 1's binary (before
  DBF and ld.32.f) at 0.115172 / 0.267624. The 2.75B window has run at about
  0.115 since the SCSI fix of Nov 30 (it was 0.198 before), so the drop is
  not from H1.

### Status: H2, the RTL's take, compared with the model's (2026-12-02)

- **What the model sends.** Each tick, before its 68k decode, the model
  works out what it owns at the decode pc (`h2_own`, `H2_OWN_*`). It sends
  that with the tick's command (`fe68k_gd_cmd` bits [45:39]); `fe.sv`
  holds it in `r_h2_own`. The bits are:
  - a flow other than a PLA record not yet handed from its uop queue (in
    H3 PLA records do not enter that queue, so only another flow orders a
    take behind it);
  - a long flow in the sequencer queue;
  - millicode;
  - no decode (not running, a stop, or a fetch fault out);
  - an assist or uncached re-run armed at the pc;
  - an MA re-run;
  - an interrupt taken at this boundary.
- **The RTL's take** (`fe.sv` `w_h2_take`). All of these must hold:
  - the general decoder answered and knows the instruction;
  - the pla bit is set;
  - `r_h2_own` is 0;
  - the raw instruction queue has a free entry;
  - there is no restart or queue clear this cycle.

  It answers a cycle after the model's tick decoded the same pc (the
  model's tick is at the edge; the window and the ROM are registered there).
- **The comparison.** `fe68k_h2` compares the RTL's take with the model's
  last tick and counts each disagreement:
  - when only the RTL takes, by what the model's decode did;
  - when only the model takes, by the RTL's first reason.

Windows (15M cycles; per-cycle counts, so a stalled cycle counts each time):

| Window | both | RTL only: bytes | RTL only: uop queue room | model only: dropped by a restart | model only: queue | model only: no room |
|---|---|---|---|---|---|---|
| bench A | 5,505,495 | 254,059 | 984,364 | 108,983 | 626,127 | 842,605 |
| bench B | 5,304,288 | 57,805 | 1,949,512 | 2,153 | 256,688 | 1,625,513 |
| bench C | 7,652,278 | 350,980 | 950,956 | 60,181 | 240,930 | 875,132 |
| bench D | 9,420,689 | 15,510 | 1,604,593 | 200,365 | 31,290 | 1,374,638 |
| bench E | 9,301,471 | 44,556 | 1,365,349 | 68,145 | 118,059 | 1,419,877 |
| bench F | 6,491,771 | 51,054 | 722,925 | 69,735 | 674,720 | 1,283,020 |
| bench G | 6,786,787 | 171,602 | 1,432,614 | 16,785 | 252,604 | 1,255,056 |
| bench H | 5,910,134 | 284,025 | 1,229,340 | 8,470 | 344,017 | 1,193,900 |

What the classes are:

- **RTL only, bytes:** every one is the model's run under 4 bytes. The
  model waits for a second word before it selects a flow, even for a 2-byte
  instruction; the general decoder does not. The RTL is right.
- **RTL only, uop queue room:** the model's 8-entry uop queue is full of
  handed, unwritten uops. H3's limit is the raw queue's room instead.
- **Model only, dropped by a restart:** the model took the instruction in
  the tick before the restart reached the front end. That is a wrong path's
  take, which `dec68k` drops with the entries handed the cycle before.
  - All of them are in the restart's first cycle (bench D 3M cycles:
    39,989 first cycle, 31 queue clears, 0 second cycle).
  - No model take was missed for another pc.

  So the RTL is not behind after a restart: it takes the restart pc's
  first instruction in the same cycle as the model.
- **Model only, queue:** a millicode entry or a long flow's pieces not yet
  handed, ahead of the PLA record. This is the ordering gate's cost. It is
  about 0.3% (bench D) to 10% (bench F, bench A) of the model's PLA takes. Most of
  them saw room in the raw queue two cycles after the hand-over held them:
  the raw queue was full when the model handed.
- **Model only, no room:** the model's uop queue buffers PLA records ahead
  of a full raw queue (8 uops). H3 has no such buffer for them.

Whether "queue" and "no room" cost IPC only H3 can measure. If they do,
the fixes are:
- a deeper raw instruction queue (the buffer);
- the placeholder FIFO from the plan (the order).

Regression 178/179 (the long-standing `fe68k_unit`), the random programs
168/168. The benchmark and Mac windows retire the same instructions as without
the check.

| Mac window (40M cycles) | both | RTL only: bytes | RTL only: uop queue room | model only: dropped by a restart | model only: queue | model only: no room |
|---|---|---|---|---|---|---|
| 2.75B | 5,170,857 | 118,906 | 1,116,646 | 30,116 | 332,119 | 1,548,489 |
| 3.0B | 7,379,452 | 3,529 | 2,281,970 | 2,185 | 1,011,236 | 2,379,882 |

On the Mac windows a few of the restart class are queue clears (2.75B: 5,077
of 30,116), and "armed" (an assist or uncached re-run at the pc) is 19,236 /
4,777.  Mac 3.0B's queue class is larger (12% of the model's PLA takes): its
millicode entries are frequent (393K in the window).

### Status: H3, the hand-over in RTL (2026-12-02)

The RTL now takes PLA records itself. `fe.sv`'s `w_take` (H2's take,
authoritative) requires:
- the general decoder knows the instruction and the length ROM's pla bit
  is set;
- nothing at the pc is the model's (`r_h2_own`; its queue bit is again
  any entry not yet handed);
- the raw instruction queue has a free entry before this cycle's hand
  (`dec68k`'s new `occ_free`: `free_entries` already counts this cycle's
  hand, which the take drives), and the model hands nothing this cycle;
- there is no restart, queue clear, invalidate or steer this cycle
  (`fetch68k`'s new `cmd_flush`).

In the cycle it takes:
- **The record** (`w_dt_rec`) goes into `dec68k`'s hand port in place of
  the model's. It is built from:
  - `rec68k`'s body;
  - the verify stage's prediction (`ptgt` = npc when not taken);
  - `frec` = the record of the block holding its end;
  - the PLA map's base and len;
  - the model's next bpu index (for a branch) and next tag. The model
    sends these each tick (`FO_BPU_NEXT`, `FO_NEXT_TAG*`), read after its
    hand-over tagged that tick's uops.
- **`fetch68k`'s stage A**, after the model's commands, applies the
  verify stage's resteer of block `bi` at the instruction's end. Then it
  pops: the blocks through `bi` when the instruction is predicted taken,
  else the head blocks that end by it (op 5, the model's `pop_done`).
  These are the commands the model's decode made for it a tick later.
- **The decode pc** moves to its next pc (`t_dp_how` 5).
- **The record's note** goes to `trn68k` from the verify stage.

The model:
- **Leaves the instruction.** At a PLA record with nothing of its own
  at the pc, `decode_one` leaves it (`H2_WHY_LEAVE`) with nothing
  changed.
- **Follows the take.** When the RTL takes it, `fe68k_h3` (before
  `fe68k_dp`, `fe68k_gd_rsp` and the tick) decodes it against the blocks
  and history the leaving tick had (`blocks_prev`: `fetch68k` has
  popped them since). It sends no fetch commands, no decode-pc event and
  no note, and does not wait for the 4-byte minimum or for uop-queue room.
- **Records its uops as handed.** They go into q as handed and are
  tagged, so the acks, rewinds and FE_SHADOW's per-uop compare (every
  uop `dec68k` writes from an RTL record against the model's decode)
  work as before.
- **Checks the RTL's take:** the RTL's next pc, bpu index and tag must be
  the model's. Its decode is what `fe68k_gd_rsp`'s G2c / R3 checks and
  `fe68k_dp` compare against that cycle.
- **Watches for a lost take.** A watchdog aborts when a left record is
  not taken for 64 cycles in which the raw queue had room and no restart
  came. A full queue may hold it for as long as the core stalls: a
  CPUSHA's D-cache flush takes about 6,800 cycles in `rand_0`.

| Window | instructions (H2) | instructions (H3) | change | RTL takes |
|---|---|---|---|---|
| bench A | 6,067,036 | 6,075,919 | +0.15% | 6,346,967 |
| bench B | 7,848,355 | 7,849,026 | +0.01% | 7,030,953 |
| bench C | 8,043,154 | 8,056,992 | +0.17% | 8,429,147 |
| bench D | 8,611,258 | 8,612,182 | +0.01% | 10,745,259 |
| bench E | 9,855,024 | 9,858,122 | +0.03% | 10,744,862 |
| bench F | 8,430,709 | 8,427,685 | -0.04% | 7,475,698 |
| bench G | 8,595,162 | 8,610,996 | +0.18% | 8,229,580 |
| bench H | 7,759,338 | 7,787,172 | +0.36% | 7,292,291 |
| Mac 2.75B | 4,662,875 | 4,663,341 | +0.01% | 6,331,434 |
| Mac 3.0B | 10,930,544 | 10,921,436 | -0.08% | 9,330,660 |


(the benchmarks 15M cycles, Mac 40M; RTL takes count wrong-path ones too.)

- **H2's two worries cost nothing measurable:** the ordering gate, and
  the model's uop queue no longer buffering PLA records ahead of a full
  raw queue.
- **The small gains** are the model's 4-byte minimum, which the RTL does
  not have.
- **What the model still decodes:** long flows, millicode entries and
  routines, the MA, uncached and assist re-runs, exceptions and
  interrupts, the 339 extension-dependent opwords, and a PLA record behind
  any of them in its queue.
- **Checks:** every window ran with 0 mismatches and FE_SHADOW on.
- Regression 178/179 (the long-standing `fe68k_unit`), the random programs
  168/168. The first run had about 50 aborts from a 4,096-tick watchdog
  that counted the stall behind a CPUSHA; with the watchdog counting only
  cycles with room, the longest wait is 1.

## E: millicode entry in RTL (plan, 2026-12-02)

After H3, the model still decodes millicode instructions (Mac: 216K-393K
entries a window). Each is a 5-uop entry sequence, then the routine's words
from the ROM.

The design's end state (FE68K_RTL.md) is the slow-path sequencer that
owns the long-flow and millicode ROMs. Its first piece is the entry, done
as H3 did PLA records:

- **E1, the entry.**
  - `gen_ild68k` writes a second per-opword ROM, the routine's address
    (`mc68k_entry.hex`). It comes from the model's own selection (`eff_flow`:
    the CAS and SR-dependent choices included), and is valid only where the
    selection does not depend on the extension words and the routine is not
    RTE's (RTE's entry steers fetch to the exception return stack's
    prediction, which is the model's).
  - `fe` takes a millicode-route instruction when:
    - the decoder knows it, the entry is valid and nothing is the model's;
    - the window has the 10 bytes x2 / x3 need and no fault end;
    - two raw-queue entries are free and the model hands nothing;
    - there is no restart, clear or flush.
  - The RTL builds the entry itself:
    - x1 = opword, x2 / x3 = the 8 bytes after it, x4 = pc + length,
      gpc = pc;
    - as two pieces of 4 and 1 `addi`s through the existing lane-to-slot
      path, with consecutive tags and the head block's record;
    - it pops the blocks that end by its next pc, with no resteer;
    - the decode pc moves on.
  - The model leaves exactly those instructions and follows the take with
    `enter_mc` (its routine, recs, latency model). Its entry uops go into
    q as handed, so FE_SHADOW checks every one.
- **Later steps:**
  - the routine's word fetch from an RTL millicode ROM;
  - its sequencing and prediction (the uPC, fall-through, the model's
    predicted branches);
  - the long-flow ROM and MOVEM.

### Status: E1, millicode entry in RTL (2026-12-02)

- **The entry ROM.**
  - `gen_ild68k` writes `mc68k_entry.hex` (`fe68k.cc` `mce_rom`): [15]
    the RTL enters the opword's routine, [14:0] the routine.
  - An opword is valid when it meets every one of these: the predecode is
    the same for all four fills and routes it to millicode; the routine
    (`eff_flow`'s) is the same for each; and the routine is not RTE's.
  - 1,258 opwords are valid; the length ROM is unchanged.
  - `ild68k_rom.sv`'s `mce68k_rom` is read beside the length ROM
    (`gdec68k` `out_mce_v` / `out_mce`).
- **The take.** `fe.sv`'s `w_mtake` requires:
  - the millicode route and a valid entry;
  - nothing at the pc is the model's;
  - 10 window bytes and no fault end (registered: `r_al_fault_end`);
  - two free raw-queue entries and no hand from the model;
  - no restart, clear or flush.

  The entry is five `addi` lanes (`w_ml`) in two pieces (4 + 1). All
  hand-over lanes now go through `w_hl*` into the lane-to-slot path, the
  model's or the entry's. `fetch68k` pops the blocks ending by the next pc
  (`dt_rs` = 0: no resteer); the decode pc moves (`t_dp_how` 6).
- **The model.**
  - It leaves exactly those instructions (`mce_rom(opword) == f.mc_entry`,
    `rlen >= 10`, no fault end, own 0).
  - `fe68k_h3` (kind 2) follows with `enter_mc`: the routine, recs, the
    latency model and `mc_frec`. The routine's uops carry the entered
    instruction's record; the first build missed that and the FREC check
    caught it.
- **The watchdog** counts a cycle only when the take had its room: two
  entries for a millicode entry (terms bit 16).

| Window | millicode entries | the RTL's | instructions (H3 -> E1) |
|---|---|---|---|
| bench A | 2,132 | 1,518 | 6,075,919 -> 6,075,920 |
| bench B | 13,805 | 9,642 | 7,849,026 -> 7,849,029 |
| bench F | 12,545 | 2,963 | 8,427,685 -> 8,427,679 |
| Mac 2.75B | 217,032 | 101,144 | 4,663,341 -> 4,663,343 |
| Mac 3.0B | 361,306 | 327,033 | 10,921,436 -> 10,921,436 |

- Regression 178/179 (the long-standing `fe68k_unit`), the random programs
  168/168, every window 0 mismatches with FE_SHADOW on.
- The routines the model still enters are:
  - RTE's;
  - those with an indexed EA (the length ROM leaves them unknown);
  - extension-dependent selections;
  - entries behind a queued model entry.
- The routine's words are still the model's, decoded from its ROM. The
  next step is their fetch from an RTL millicode ROM.

### E2: the routine's words from an RTL millicode ROM (plan, 2026-12-02)

- `gen_ild68k` writes the millicode image (`fe68k_mc.hh` `MC_IMAGE`, 8,112
  words) as `mc68k_rom.hex`: 8,192 words, read by `fe.sv`.
- After each tick the model sends the routine pc its next tick decodes at
  (`FO_MPC_NEXT`; none outside a routine).
- `fe` reads the word there and the one after it at that edge: decode
  takes up to two millicode words a tick (`DECODE_WIDTH`). It hands them to
  the model before the next tick (`fe68k_mc_words`).
- `decode_mc` takes its word from the RTL's read when the address is one of
  the two, after checking it against its own image (a difference is fatal).
  Otherwise it falls back to its own read and counts it: a restart into a
  routine, a steer, or a taken branch inside the tick moves mpc after the
  read was made.
- The SSW patch's template words stay the model's reads.
- This puts the ROM and its read in RTL. The uPC, the pieces and the
  routine's prediction come after (E3).

### Status: E2, the millicode ROM in RTL (2026-12-02)

- `gen_ild68k` writes `mc68k_rom.hex` from `MC_IMAGE` (8,192 words; E3 adds
  bit 32).
- `fe` reads it at each edge, at the routine pc the model's tick left
  (`FO_MPC_NEXT`), two words, registered, for the next tick
  (`fe68k_mc_words`).
- `decode_mc` takes the RTL's word after checking it against the image.
- Every routine word in every run came from the RTL's read: no fallback.
  The model's switch latency (`mc_arm`) after a routine start, a taken
  branch or a restart into a routine means the next tick always decodes at
  the pc the last tick left. For example, Mac 2.75B: 18,888,239 words; Mac
  3.0B 15,802,564; bench F 1,367,723.
- IPC identical to E1; regression 178/179, the random programs 168/168, 0
  mismatches.

### E3: the routine's straight-line words in RTL (plan, 2026-12-02)

`decode_mc` handles three kinds of routine word:
- **Plain words:** one field uop at mpc, the routine going on at mpc + 4, and
  the known-register bookkeeping.
- **Control words:** conditionals (the millicode TAGE), `bx` (a
  known-register dispatch or the millicode BTB), `call` / `ret` (its return
  stack), `jal` (a bpu entry), `gexit` (the exit's prediction, the ERS, the
  SSW patch), `gfault`, `brk`, and the MA split.
- **The switch latency** (`mc_arm`) after a start or a taken branch.

E3 moves the plain words:

- **The plain bit.** `gen_ild68k` adds bit 32 to each `mc68k_rom.hex`
  word, set when the model's predicate (`mc_plain`) holds. The predicate
  is: decodes, the core takes it (`rtl_accepts`), and it is none of the
  control words above (no CTI, no `gexit`, `gfault`, `brk`, `jalr`). The
  RTL and the model then agree on which words are the RTL's.
- **What the model sends.** After each tick (after its hand-over), the
  routine's own bits (`own_mc`): a queue entry not yet handed, a sequencer
  entry, no decode, an MA re-run, the switch latency, not in a routine.
  E2's read already gives the words at the routine pc the tick left.
- **The RTL's take** (`fe` `w_e3_n`):
  - when: `own_mc` is 0, the read is valid, word 0 is plain and there is
    a free raw-queue entry with no hand from the model;
  - word 1 too when it is plain and a second entry is free;
  - each word is one lane: `uisa_decode`'s fields, pc = its routine pc,
    npc = pc + 4, eoi, mc; the record the model sends (`mc_frec`) and
    consecutive tags; one raw-queue entry per word, through the lane-to-slot
    path (`rdg` / `wrg` and cracked accesses as before).
- **The model:**
  - It leaves a plain word when its own bits were 0 at the tick's start (a
    leave is always safe: the RTL takes only at the pc the tick left, past
    anything the model decoded).
  - It follows the RTL's words with `decode_mc` (`fe68k_h3` kind 3: the
    known registers, q as handed, tags).
- **A watchdog** for a plain word left with room and nothing of the
  model's.
- **What stays the model's:** the control words and their prediction, until
  the millicode predictors move.

### Status: E3, the routine's plain words in RTL (2026-12-02)

- **The plain bit.** `mc68k_rom.hex` bit 32 is `fe68k.cc` `mc_plain`: 5,415
  of the 8,112 words.
- **The take.** `fe.sv`'s `w_e3_n` takes up to two plain words at the
  read's pc. Each is a lane (`w_el`: `uisa_decode`'s fields, mc, eoi, the
  model's `mc_frec`, consecutive tags), one raw-queue entry each.
  - It requires: nothing of the routine the model's (`r_e3_own`, after the
    model's hand-over), room, and no restart or clear.
  - The words share `dec68k`'s two hand ports with the model's entry that
    cycle, behind it (the model's is older).
- **The model** follows with `decode_mc` (`fe68k_h3` kinds 3 / 4). FE_SHADOW
  checks every word's uop.
- **When the model leaves a plain word** (all must hold):
  - nothing of the routine was its own at the tick's start;
  - the raw queue has room;
  - the next word is plain too.
- **What the first version cost, and why:**

  The first version left every plain word. That cost IPC: Mac 2.75B
  -2.2%, bench F -1.0%, Mac 3.0B -0.6%, `rand_0` +0.5% cycles. With the takes
  off (`FE68K_NO_E3`, debug) `rand_0` matched E2 exactly, so the takes
  were the cause. Two causes:
  - **A full raw queue.** When it was full, the model used to run ahead
    into its own queue, past the routine's branches and their switch
    latency. A word left to the RTL held that up (the left-and-not-taken
    counters: 14,621 "no room" in `rand_0`).
  - **A plain word before a control word.** The model decodes the pair in
    one tick. Left to the RTL, the plain word went alone and the control
    word waited for the model's next tick.

  Sharing the hand port alone did not help; the two leave rules fixed it
  (`rand_0`: 284,354 -> 282,841 cycles, E2 282,880).

| Window | routine words | the RTL's | instructions (E2 -> E3) |
|---|---|---|---|
| bench B | 331,536 | 42,412 | 7,849,029 -> 7,850,104 |
| bench F | 1,367,723 | 130,387 | 8,427,679 -> 8,427,637 |
| Mac 2.75B | 18,888,239 | 1,859,890 | 4,663,343 -> 4,663,341 |
| Mac 3.0B | 15,802,564 | 2,548,346 | 10,921,436 -> 10,921,645 |

- Regression 178/179 (the long-standing `fe68k_unit`), the random programs
  168/168, every window 0 mismatches with FE_SHADOW on.
- The rest of the routine words are the model's: the control words, and the
  plain words the leave rules keep with them. They move with the control
  words, whose prediction (the millicode TAGE, return stack, BTB and the
  known-register dispatch) is the next piece.

## Decode ROM area (2026-12-02)

The front end's decode tables, in bits:

| Table | entries x width | bits | about RAMB36 |
|---|---|---|---|
| PLA map (`pla68k_map`) | 64K x 26 | 1.70M | 47 |
| PLA core rows (`pla68k_crows`, synthesis) | 4K x 409 | 1.68M | 46 |
| length ROM (`ild68k_map`) | 64K x 14 | 0.92M | 26 |
| millicode entry ROM (`mc68k_entry`, E1) | 64K x 16 | 1.05M | 29 |
| millicode ROM (`mc68k_rom`, E2) | 8K x 33 | 0.27M | 8 |
| PLA field rows (`pla68k_rows`) | 4K x 61 | 0.25M | 7 |

About 160 RAMB36 of the ZU3EG's 216 (no UltraRAM), before the caches,
predictors and register files.

The three opword-indexed tables (56 bits x 64K, about 100 RAMB36) are the
redundant part:
- E1's entry ROM has 1,258 valid entries.
- The length ROM and the map are read together with the same opword.
- Most of their content does not depend on the register fields.

The order:
1. Fold the entry ROM into the map.
2. Merge the length ROM into it.
3. Compress the one table (two levels by the opword with its register
   fields masked, or logic).
4. Then decide whether the core rows stay (block RAM) or decode runs
   `uisa_uop` on the field rows (logic).

### Status: the millicode entry in the PLA map (2026-12-02)

- **Where the routine goes.** A millicode opword (map kind 3) has no
  template, so its clen, len and base are free. `pla_tests/gen_cf.cc` now
  writes the routine the RTL enters there: clen[3] set, the routine's word
  index (13 bits) in {len[0], base}. It comes from gen_ild68k's
  `mc68k_entry.hex`, now a generator intermediate, not an RTL ROM; `make
  pla-gen` depends on it.
- **The map.** It changes in exactly those 1,258 entries; every other PLA
  output (vh, rows, field map, core rows) is byte-identical.
- **The RTL side.**
  - `mce68k_rom` is gone. `gdec68k` reads the map (`pla68k_map`) with the
    length ROM, at the same edge, and gives the entry (`out_mce_v` /
    `out_mce`) and the whole word (`out_map`).
  - H3's record takes its base / len from that read, not from
    `fe`'s simulation copy (which stays, for the model's hand-over
    check).
- **The saving:** 64K x 16 bits, about 29 RAMB36.
- **Checks.**
  - Every benchmark and Mac window retires the same instruction count as E3,
    with the same millicode entries by the RTL (Mac 3.0B 327,036; 2.75B
    101,145), 0 mismatches.
  - Regression 178/179 (the long-standing `fe68k_unit`), the random
    programs 168/168.

### Status: the length ROM in the PLA map (2026-12-02)

- **The map's new field.** `pla_map_t` gains `ild` (14 bits, its top):
  the length ROM's word (pla, ix, len, inc, cls, route). `gen_pla68k.py`
  declares it.
- **Who fills it.** `pla_tests/gen_cf.cc` fills it from gen_ild68k's
  `ild68k_map.hex` (now a generator intermediate, as `mc68k_entry.hex` is;
  `make pla-gen` depends on both). The map is 40 bits wide.
  - Every entry is the old map's with the length word above it.
  - Every other PLA output is byte-identical.
  - The PLA unit test (all 65,536 opwords, the field map) passes.
- **The RTL side.** `gdec68k` reads only `pla68k_map`: the length, route,
  class, ix and pla bits from `ild`, the template and the millicode entry
  from the rest. `ild68k_rom` is out of the build.
- **The saving.** The general decoder's opword ROMs were three (64K x 26,
  64K x 14, 64K x 16 = 56 bits). They are now one, 64K x 40.
  - The fold saved the 16 bits (1.05M, about 29 RAMB36).
  - The merge saves no bits (26 + 14). It makes one table, one address
    decode and one read: the table the compression step works on.
- **Checks.**
  - Every benchmark and Mac window retires the same instruction count as before
    the merge.
  - The general decoder has 0 wrong in each (e.g. bench B 7,951,386
    checked, Mac 3.0B 12,257,127).
  - Regression 178/179 (the long-standing `fe68k_unit`), the random
    programs 168/168, the PLA unit test passes.

### Status: the opword table in two levels (2026-12-02)

The merged table (64K x 40) holds only 1,528 distinct words: 56 distinct
length words and 1,519 distinct values of the rest. Measured ways to cut it:

| Form | bits |
|---|---|
| the full table | 2.62M |
| a 64-entry block per op[15:6], identical blocks shared | 0.57M |
| an 8-entry block per op[15:3] | 0.39M |
| a register-field mask (mode != 7: no reg bits; MOVE's destination likewise) | 5,795 length conflicts: bits 2:0 / 11:9 are not always registers (MOVEQ data, Bcc displacements, TRAP vectors, shift counts) |

- The table is read on the decode pc's loop (the length, route and class),
  so it must stay one read a cycle.
- `cmap68k.sv` keeps it that way:
  - L1 (op[15:6] -> 1,024 x 41 bits) is an asynchronous LUT ROM read with
    the opword: the entry for all 64 opwords (254 blocks are uniform), or a
    pointer to the block in L2.
  - L2 ({pointer, op[5:0]} -> 40 bits, 205 distinct blocks) is a block RAM
    read at the edge the full table was read, so the answer comes in the
    same cycle.
- Sizes:
  - L1 41,984 bits (about 650 LUT6 as distributed ROM);
  - L2 524,800 bits used, 655,360 allocated (a 16K-deep RAM: about 18-20
    RAMB36);
  - against 64-80 RAMB36 for the full table.
- `gen_cmap68k.py` writes both levels from `pla68k_map.hex` (after gen_cf,
  in `make pla-gen`). It checks every opword's reconstruction before it
  writes.
- `gdec68k` reads `cmap68k`. In simulation, `fe` compares every answer
  with the full map (FE CMAP, `$stop`).
- Not tried yet:
  - an 8-entry block form with an asynchronous L1 of 8,192 entries (larger
    L1, smaller L2);
  - splitting the 14 length bits (56 values: a small code) from the rest,
    read a cycle later where the hand-over can take the latency.
- **Checks.**
  - Every benchmark and Mac window retires the same instruction count as the
    full table, with no FE CMAP difference and the general decoder 0 wrong.
  - Regression 178/179 (the long-standing `fe68k_unit`), the random
    programs 168/168.

### Status: the core-row ROM's constant columns (2026-12-02)

- **The copies.** The area table above counted the core-row ROM once.
  `dec68k` keeps three copies (rows0-2: six read ports, decoder 0's four
  rows and decoder 1's two), so it was 3 x 4K x 409 = 5.0M bits, about 137
  RAMB36: the largest decode table by far.
- **What varies.**
  - Of a row's 409 bits (synthesis; 537 in Verilator's layout), 246 are
    the same in every row the templates use (3,671).
  - The other 166 hold only 724 distinct rows, with 125 distinct columns.
- **The ROM.**
  - `gen_crows68k.py` (in `make pla-gen` after `gen_cmap68k.py`) writes
    the varying columns only: `pla68k_crows_v.hex` (Verilator) and
    `pla68k_crows_syn_v.hex` (synthesis).
  - It also writes `pla68k_crows_x.vh`: the constant row, the varying
    columns' positions and `crow_expand`, which puts each stored bit back
    in its place: wiring, no logic levels.
  - It checks every used row's reconstruction; `pla-gen` reproduces every
    file byte for byte.
- **`pla68k_crows`** stores 166 bits a row and expands at its output; its
  ports and timing are unchanged.
- **Size:** 4K x 166 = 0.68M bits a copy, 2.0M for the three (about 57
  RAMB36), from 5.0M (137).
- **Next for these rows:** a dictionary of the 724 distinct rows (1K x 166
  a copy, about 5 RAMB36). The PLA map would carry each template's row
  indexes in place of `base`, so the dictionary is read at the same point
  the ROM is now.
- **Checks.**
  - Every benchmark and Mac window retires the same instruction count as
    before, with no core-row (`FE CORE ROW`, every PLA lane against
    `uisa_uop`), FE_SHADOW or `dec68k` failure.
  - Regression 178/179 (the long-standing `fe68k_unit`), the random
    programs 168/168.

### Status: the core rows as a dictionary (2026-12-02)

- **Where the indexes come from.** Of the 3,671 used core rows, 724 are
  distinct. Making the ROM a dictionary needs each template's row indexes
  where `dec68k` reads its rows: from the queue entry, the cycle after it
  enters. Two places could supply them:
  - the PLA map, in place of `base` (4 x 10 bits). Rejected: every map bit
    costs 16K bits in the compressed table's L2 (40 bits, about 18
    RAMB36);
  - an index ROM read when the record enters the queue. Taken.
- **The generator.** `gen_crows68k.py` writes:
  - the dictionary (`pla68k_crows_v.hex` / `_syn_v.hex`: 1,024 x 166
    bits, 724 used; both images index it the same way);
  - the index ROM `pla68k_crix.hex`: at row address a, the indexes of rows
    a .. a+3, 4K x 40.

  It checks every used row's reconstruction through both.
- **`dec68k`.**
  - It reads `pla68k_crix` at the edge a record enters, by its base: two
    registered reads, the hand-over's two records.
  - It writes the read beside the entry at the next edge (`r_ridx`).
  - `ridx_of` takes the read itself for an entry read the cycle after it
    entered.
  - The six row reads (three dictionary copies) take their addresses
    from `ridx_of`, the head's and the held decode register's alike.
  - `pla68k_crows` is the dictionary: 10-bit addresses, 166 bits,
    expanded at its output.
- **Size.** Three dictionary copies of 1K x 166 (0.51M, about 15 RAMB36)
  and one index ROM of 4K x 40 (0.16M, about 5 RAMB36): about 20 RAMB36,
  from 57 (and 137 before the constant columns went).
- **Checks.**
  - Every benchmark and Mac window retires the same instruction count as
    before, with no core-row, FE CMAP, FE_SHADOW or `dec68k` failure.
  - Regression 178/179 (the long-standing `fe68k_unit`), the random
    programs 168/168. `pla-gen` reproduces every file byte for byte.
- **The decode tables now** (from about 300 RAMB36 at the start: the map,
  the length and entry ROMs, three core-row copies):

  | Table | about RAMB36 |
  |---|---|
  | the opword table (`cmap68k`, L2) | 18-20 |
  | the core-row dictionary (3 copies) | 15 |
  | the core-row index ROM | 5 |
  | the millicode ROM | 8 |
  | the PLA field rows (`pla68k_rows`, simulation-side) | 7 |

  plus about 650 LUT6 for the opword table's L1.

## M: millicode's control words in RTL (plan, 2026-12-02)

E3 moved a routine's plain words into RTL. The rest of a routine's words
are still the model's: the control words (`jal`, `call`, `ret`, the
conditional branches, `bx`, `gexit`, `gfault`) and the plain words the
leave rules keep with them. Each control word needs a prediction, which
the model makes in `decode_mc` from:

- **a direction predictor**, `g_mdirp`: a mini-TAGE of the 68k stream's
  geometry, keyed by the word's npc (XORed 0x2aaa), on millicode's own
  history (`mspec.ghr`);
- **a return stack**, `mspec`'s RAS (a call pushes npc, a ret pops);
- **a BTB**, `btb_mc`: a jump table's (`bx`) last target, when decode does
  not know its register;
- **the known registers** (`mc_rec` x / xk): a `bx` on a register whose
  value decode knows (the dispatch on the opword, x1) is resolved at
  decode;
- **the instruction's exit**: `gexit` to the record's npc, an exception's
  to the vector-target cache, RTE's to the exception return stack.

Measured (40M cycles, retired millicode branches, mispredicted / all):

| Window | cond | uncond | call | ret | ind | exit |
|---|---|---|---|---|---|---|
| Mac 2.75B | 1,242 / 2,260,602 | 0 / 778,915 | 0 / 1,042,940 | 0 / 1,042,939 | 115,394 / 301,940 | 2,661 / 190,232 |
| Mac 3.0B | 98 / 1,832,820 | 0 / 785,201 | 0 / 590,343 | 0 / 590,342 | 753 / 229,160 | 4 / 327,395 |

The steps, each checked against the model first, as before:

| Step | What | Checked by |
|---|---|---|
| M1 | The tables in RTL: a second `bp68k` (`mbp`, its TAGE keyed apart by a new parameter, KX = 0x2aaa) holds millicode's TAGE and BTB. It is looked up for the line of routine words decode reads next, on the model's history, and trained from the model's retire (`FO_MUP_*`, F3c's way before R2b) | every lookup's line (8 TAGE slots, 4 BTB ways) against `g_mdirp` / `btb_mc`, which now train at the RTL's latency and take the lookup's LRU touch, as `bp_check`; and the first control words of each tick against the RTL's answer |
| M2 | The RTL takes control words. E3's take extends to `jal`, `call`, `ret`, a conditional, and a `bx` on an unknown register: the first word, or the second behind a plain first; one control word a cycle, and the take ends at it. Its targets: the word's immediate, the model's RAS top (exported), `mbp`'s direction and BTB. The bpu index is the model's next (`r_bpu_next`) | the model follows (`fe68k_h3`), checks its own prediction equals the RTL's, and uses the RTL's |
| M3 | The known registers in RTL: a value file the entry lanes, the RTL's plain words and the model's hand-over write; a `bx` on a known register then is the RTL's too | the model's `xk` / `x` at each `bx` |
| M4 | Millicode's history in RTL: the speculative ghr and RAS, their retired copies, the restart's repair; training from the RTL's own record of each prediction (R2b's way) | the model's `mspec` / `mret` |

What stays the model's: `gexit` (it ends the 68k instruction and hands
decode back to the 68k stream), `gfault` lowering, the W5 SSW patch, the
MA splits, and stops.

**The lookup's timing.** The routine pc decode reads next is the model's,
known only after its tick at the edge, but the RAMs read at that edge need
the address before it. So the lookup out at the edge is for the pc the RTL
can make itself: past this cycle's E3 take (`r_mcw_a + 4n`), else the
read's (`r_mcw_a`), on the history the model's last tick left. At the
edge, `r_mlk_ok` records whether that was the pc and history the model's
tick left. When it was not (the model decoded a control word, or several
words, that cycle), the answer is a cycle stale: M2's take then waits a
cycle for a fresh lookup. Once the RTL sequences the routine itself, the pc
is its own and the lookup is on time.

### Status: M1, millicode's TAGE and BTB in RTL (2026-12-02)

- **`bp68k` gains a parameter, KX.** It is XORed into the TAGE's and the
  indirect predictor's line key, not the BTB's, so an instance can be keyed
  as the model's `dirp_t` keys millicode (`^ 0x2aaa`). The 68k instance
  keeps KX = 0 and is unchanged.
- **`fe` has a second instance, `mbp` (KX = 0x2aaa).** It holds
  millicode's TAGE and BTB; its indirect predictor is unused.
  - The lookup out at an edge is for the line of `w_mrd_pc` (past this
    cycle's E3 take, else the read's pc), on the model's history of its
    last tick (`FO_MGHR_*`, `r_mghr`). `r_mlk_ok` records whether that was
    the pc and history the tick left.
  - The training port is the model's retire of a millicode branch
    (`FO_MUP_*`): a conditional on the history its prediction used, a
    taken `bx` into the BTB.
- **The model** (`fe68k.cc`):
  - `g_mdirp` and `btb_mc` train through `mbp_q` at the RTL's latency
    (applied at the start of tick t + 3, as `bp_q`), not at retire.
  - `mbp_check` compares every RTL lookup's line (the 8 TAGE slots, the 4
    BTB ways) with them, then makes the lookup's LRU touch (decode's own
    `bx` lookup no longer touches).
  - The first control words of each tick (the first word, or the second
    behind a plain one) are compared with the RTL's answer when the
    lookup was on their line and history.
- **Results** (40M-cycle Mac windows, 15M-cycle benchmark windows):
  - Every window retires exactly the instructions it did before; the
    millicode mispredict counts are unchanged too, so training at the
    RTL's latency costs nothing measurable.
  - Lookups checked: Mac 2.75B 22.4M, Mac 3.0B 18.0M, the benchmarks 63K-1.6M; no
    mismatch.
  - The first control words on a lookup made on their line and history:
    Mac 2.75B 81% (1,863,523 of 2,311,011), Mac 3.0B 78%, bench F 85%, the
    other benchmark windows about 98%. The rest are the cycle after the model
    decoded several words: the lookup was for the pc before them.
  - Regression 178/179 (the long-standing `fe68k_unit`), the random
    programs 168/168.

### Status: M2, the RTL takes millicode control words (2026-12-02)

- **The ROM's control class.** `mc68k_rom.hex` is 36 bits a word (a
  natural block RAM width): bit 32 is E3's plain bit, bits 35:33 the
  control class `gen_ild68k` writes from the model's decode (`mc_ctl`: 1
  `jal`, 2 `call`, 3 `ret`, 4 a conditional, 5 `bx`, 0 anything else).
  Of the 8,192 words: 5,415 plain, 1,375 `jal`, 69 `call`, 95 `ret`,
  1,028 conditionals, 42 `bx`, 168 other.
- **The take (`fe.sv` `w_m2_*`, E3's take extended).** A word is the
  RTL's when it is plain, or a control word it predicts:
  - `jal` / `call`: the word's target;
  - `ret`: the RAS top;
  - a conditional: `mbp`'s direction for its slot;
  - a `bx` on a register decode does not know (`r_mxk`, the model's, until
    M3) and that the plain word before it does not write: `mbp`'s BTB
    target, else the fall-through.

  A conditional or `bx` needs the lookup to have been on its line and
  history. The second word is taken only behind a plain first, one control
  word a cycle, and the take ends at it. Its lanes carry the prediction
  and the model's next bpu index (`r_bpu_next`).
- **The lookup** is for the pc and history past this cycle's take,
  including the control word's target and direction. So consecutive RTL
  takes look up on time; only the first take after the model's own decode
  can find its lookup a cycle stale.
- **The model** leaves a control word the RTL predicts, as it leaves a
  plain one, and a plain word before one (`m2_ok`). It follows the take
  (`fe68k_h3` kinds 3 / 4) with its own decode, and checks:
  - the bpu index;
  - the next routine pc, which carries the prediction.

  A taken word's switch wait counts from the RTL's cycle (`g_mc_taken` -
  1), so the RTL's next take waits as the model's own decode would. The
  follow first applies the shadow tables' updates due by then
  (`mbp_drain`): it decodes before the tick does.
- **Results** (15M-cycle benchmark windows; instructions retired, against the
  dictionary build):

  | Window | Before | M2 | Change | RTL control words (jal / call / ret / cond / bx) |
  |---|---|---|---|---|
  | bench A | 6,075,925 | 6,076,397 | +0.01% | 2,289 / 750 / 1,092 / 678 / 10 |
  | bench B | 7,850,104 | 7,854,438 | +0.06% | 15,175 / 4,955 / 8,257 / 4,891 / 10 |
  | bench C | 8,056,972 | 8,057,663 | +0.01% | 3,441 / 1,144 / 1,699 / 1,251 / 12 |
  | bench D | 8,612,162 | 8,613,133 | +0.01% | 3,404 / 1,173 / 1,779 / 1,295 / 20 |
  | bench E | 9,858,150 | 9,859,639 | +0.02% | 3,639 / 1,226 / 1,833 / 1,138 / 14 |
  | bench F | 8,427,637 | 8,461,119 | +0.40% | 29,547 / 34,560 / 51,729 / 42,465 / 16 |
  | bench G | 8,610,996 | 8,611,383 | +0.00% | 2,899 / 946 / 1,411 / 878 / 10 |
  | bench H | 7,787,174 | 7,788,029 | +0.01% | 3,004 / 1,007 / 1,506 / 1,044 / 18 |

  The 40M-cycle Mac windows:

  | Window | Before | M2 | Change | RTL control words (jal / call / ret / cond / bx) | RTL plain words |
  |---|---|---|---|---|---|
  | Mac 2.75B | 4,663,341 | 4,688,925 | +0.55% | 650,395 / 616,735 / 390,475 / 381,714 / 385 | 4,772,013 (from 1,859,890) |
  | Mac 3.0B | 10,921,645 | 11,074,739 | +1.40% | 465,370 / 465,421 / 333,088 / 168,586 / 1 | 3,459,102 (from 2,548,346) |

  Every window ran with FE_SHADOW on and no check failure. Regression
  178/179 (the long-standing `fe68k_unit`), random programs 168/168.
  Where the gain comes from is not measured; the likely source is the RTL
  taking a plain word and the control word after it in one cycle, a pair
  E3's leave rule used to keep with the model.
- **Still exported by the model:** the known-register mask (`FO_MXK_*`,
  M3). M4 replaces the history exports.

### Status: M4, millicode's history in RTL (2026-12-02)

Done before M3; M3 is the last piece.

- **The history (`fe.sv` `r_mh` / `r_mhr`).** It reuses fetch68k's
  `hist_t` and its ops (`fe68k_blk.vh`).
  - The speculative history moves with each millicode control word as it
    reaches `dec68k`'s hand port, in hand-over order: first the model's
    handed lanes (`r_hand`, classed by `uisa_attrs(op).cti`), then the
    RTL's take.
  - A restart restores the retired history, with the cycle's retired
    branch.
  - The RTL takes with `t_mh_hand`, the history through this cycle's
    hand-over: the take needs nothing of the model's unhanded, and then
    that is the model's own history after its last tick.
- **The records (`r_mrec_*`, by bpu index).** Each control word's class,
  npc and the history before it, written as it is handed or taken.
  - A retired millicode branch's record moves `r_mhr` and trains `mbp`: a
    conditional on its history, a taken `bx` into the BTB.
  - This replaces the model's training command (`FO_MUP_*`), which now
    only checks it.
- **Freshness.** A lookup is fresh for a word when its line is the word's
  and its history is `t_mh_hand`'s; `r_mlk_ok` and the model's history
  export no longer steer anything.
- **Checks.**
  - With nothing of the model's unhanded, `t_mh_hand` (ghr, RAS top, tos,
    count) must equal the model's after its last tick (`FE M4`).
  - The RTL's training command must equal the model's, every cycle.
- **Results.** Every benchmark and Mac window retires exactly M2's instruction
  counts, with no check failure. Regression 178/179, random programs
  168/168.

### M3: the restart's known registers (measured 2026-12-02)

After a restart into a routine, the model's decode knows what the oldest
in-flight record knew (`mc_rec` x / xk). An RTL with one value file cannot
keep a copy per in-flight instruction. `FE68K_M3_RS` tries the two
alternatives (15M-cycle windows, instructions retired):

| Window | the oldest's (now) | none (forget) | the newest's (one file) |
|---|---|---|---|
| bench B | 7,854,438 | 7,854,187 | 7,854,414 |
| bench F | 8,461,119 | 8,460,723 | 8,461,096 |

One file kept across the restart costs about 25 instructions in 8M. Most
restarts into a routine have only one routine in flight (bench B 7,936 of
13,365; bench F 35,597 of 37,026), and then the two are the same. Decode
resolves most `bx` on a known register (bench B 5,351 known, 1,286 not;
bench F 10,409 / 8,331), so M3 is what moves most jump tables to the RTL.

### Status: M3, the known registers in RTL (2026-12-03)

The RTL keeps decode's known values itself (`fe.sv` `r_kf`, the model's
`kfile`): one file of 64 values and a known mask. Each lane moves it as it
reaches dec68k's hand port, in hand-over order: the model's handed lanes
(PLA records aside), then the RTL's own E1 entry or E3 take. A routine's
first uop (`mc_head`, hand field 23) clears it. An addi / andi / ori / xori /
slli / srli / lui or add of known operands (x0 is known 0) writes a known
value, and any other write an unknown one. A folded base update makes its
base unknown. A restart keeps the file (the "newest" semantics measured
above, at the hand port).

The model now keeps the same file at hand-over (`khand`), and decode's view
is that file moved on by the uops it has not handed yet (`kview`). The
per-record `x` / `xk` and the `FE68K_M3_RS` knob are gone. `FO_MXK_*` and
`FO_MXV` export the model's file after each tick. `FE M3` checks the RTL's
file after this cycle's hand-over against it every cycle (mask and a
weighted sum of the known values).

The RTL now takes a `bx` on a known register (M2's rule: not one the plain
word before it writes). Its target is the table entry,
`npc + (((x >> sh) & mask) << 2)`, and it needs no fresh lookup. A `bx` on an
unknown register still needs a fresh BTB lookup.

Instructions retired (15M-cycle benchmark windows, 40M-cycle Mac windows):

| Window | M4 | M3 | bx the RTL took on a known register, of decode's known |
|---|---|---|---|
| bench A | 6,076,397 | 6,076,401 | 1,016 / 1,101 |
| bench B | 7,854,438 | 7,854,434 | 5,127 / 5,353 |
| bench C | 8,057,663 | 8,057,661 | 1,477 / 1,586 |
| bench D | 8,613,133 | 8,613,131 | 1,377 / 1,543 |
| bench E | 9,859,639 | 9,859,644 | 1,481 / 1,604 |
| bench F | 8,461,119 | 8,461,116 | 2,001 / 10,404 |
| bench G | 8,611,383 | 8,611,387 | 1,225 / 1,308 |
| bench H | 7,788,029 | 7,788,029 | 1,293 / 1,437 |
| Mac 2.75B | 4,688,925 | 4,688,905 | 69,692 / 199,924 |
| Mac 3.0B | 11,074,739 | 11,074,564 | 165,643 / 232,200 |

M3 changes performance by at most a few instructions in a benchmark window and
by 0.002% on Mac 3.0B. Directed 178/179 (the long-standing `fe68k_unit`),
random 168/168, and every window ran with no check failure. The known
`bx` the RTL does not take (most of bench F's and Mac 2.75B's) are decoded by
the model. Why is not measured yet; likely reasons are that decode had run
ahead into its queue, or that the bx follows a word the model keeps.

## Milestone 4: the front end without the model, for synthesis (plan, 2026-12-03)

Goal: synthesize the whole design (`core_l1d_l1i`) in Vivado and read its
size, with a front end that is complete hardware. Today the front end
still takes decisions from the C++ model every cycle through DPI, so a
synthesis would size a front end with holes. The other modules' DPI
calls (`core.sv`, `exec.sv`, `l1d.sv`, `l2.sv`, `mmu040.sv`, ...) are logs,
checks and checkpoint loads, which go under `ifdef VERILATOR`.

What `fe.sv` still takes from the model (authoritative, not checks):

| From the model | What it decides |
|---|---|
| `FO_BPU_NEXT` | the branch-record index of the RTL's next take |
| `FO_RESTART_ACK`, `FO_IRQ_ACK*`, `FO_INV_ACK` | the acknowledges to the back end |
| `FO_IWALK_*`, `FO_IF_*` | the walk request (its policy) and the fetch-fault uop |
| `FO_MPC_NEXT`, `FO_OWN_MC`, `FO_MC_FREC` | the routine pc, and whether the RTL may take a routine word |
| `fe68k_gd_cmd` | the decode pc's events and the ownership bits (`r_h2_own`) |
| `fe68k_f4_cmds` | decode's fetch commands: pop, resteer, steer, push |
| `fe68k_note_cmd` | decode's branch notes for `trn68k` |
| `fe68k_hand` | every flow the RTL does not take itself |

The flows still the model's: long flows (MOVEM's sequencer, the chunked
flows), the 339 extension-dependent opwords, millicode's gexit, gfault /
gfaultr, the SSW patch and BRK, exception and interrupt entry, STOP, and
the MA / uncached / assist / access-fault / zero-divide re-runs. MOVEM has
no millicode routine, so "every non-PLA instruction through millicode" is
not available: the RTL needs a long-flow path.

Steps, each checked against the model and then made authoritative, as
before:

| Step | What moves to RTL |
|---|---|
| N1 | The bpu index (a counter over the control uops reaching the hand port), the acknowledges, the walk request, the fetch-fault uop |
| N2 | Millicode sequencing: the routine pc register, gexit (the 68k resume, its steer), gfault / gfaultr, exception and interrupt entry sequences |
| N3 | Decode's fetch commands and branch notes |
| N4 | The uop queue and the ownership gate |
| N5 | Long flows: a flow ROM from uisa's flow table, MOVEM's sequencer |
| N6 | The 339 extension-dependent opwords |
| N7 | The re-runs |
| N8 | Synthesis: DPI under `ifdef VERILATOR`, sv2v, Vivado (2025.1, xczu3eg out of context), utilization by module |

### Status: N1 and N2 (2026-12-03)

- **N1, the bpu index.** `fe.sv` `r_bpu_cnt` counts the control uops
  as they reach the hand port: a model lane with a control op, a model PLA
  record whose length-ROM class is a branch, then the RTL's take. The
  RTL's takes use it (no `FO_BPU_NEXT`). The model's indices of uops a
  restart drops before they are handed were never seen by the RTL, so a
  restart now returns the model's `bpu_next` to `bpu_hand`, the index past
  the last control uop handed. Checked per lane and against the model's
  next when it has nothing unhanded (`FE N1`).
- **N1, the acknowledges.** `restart_ack` is `n_rs_new` registered;
  `ic_inv_ack` pulses on the first cycle of an invalidate request
  (`r_inv_busy`). The model's are checks. The IRQ acknowledge moves with
  interrupt entry; the walk request and the fetch-fault uop with decode.
- **N2a, every routine word the RTL can take is the RTL's.** The model
  leaves every plain or control word whatever its own state (the RTL waits
  for the hand-over, room, a fresh lookup), except in an MA re-run.
- **N2b, gexit in RTL.** ROM class 6 (7: the common `exit` routine's). The
  RTL emits `gjr x0, gpc` predicted to `r_dpc` (where the 68k stream
  resumes), with `m68k_stop` when the routine is a STOP's. A record queue
  (`r_rq`, 16) holds each routine in flight's flags (STOP, SSW patch):
  pushed at the hand port (hand field 23 bits 2:1, or E1 from the raw
  opword), popped as a gexit retires, cut to the oldest on a restart into a
  routine. A routine with an SSW patch keeps its gexit with the model.
  Checked against the model's records (`FE N2b`, `FO_MREC`).
- **N2d, the order rule.** The model leaves a PLA record or an E1 entry
  whenever all it owns is its queue; the RTL takes once the queue drains.
- The H3 / E3 deadlock detectors now count consecutive ticks only (a loop
  re-entering the same pc after an RTL take reset nothing before, which a
  polling loop of uncached re-runs tripped once the RTL took the gexit).

Instructions retired, 15M-cycle benchmark windows (M3 -> N2d): bench A 6,076,401 ->
6,077,084; bench B 7,854,434 -> 7,855,433; bench C 8,057,661 -> 8,057,452;
bench D 8,613,131 -> 8,613,021; bench E 9,859,644 -> 9,859,654; bench F 8,461,116
-> 8,467,543 (+0.08%); bench G 8,611,387 -> 8,610,508; bench H 7,788,029 ->
7,788,325. Mac 3.0B (N2b) 11,074,564 -> 11,130,592 (+0.51%). Directed
178/179, random 168/168, no check failure. The RTL now takes 7.2M of
bench B's instructions; what the model still decodes there is about 20K
long flows and MOVEMs, 200 entries, and a few exceptions and interrupts.

### N5: the slow path in RTL (design, 2026-12-03)

What the model still lowers: K_PLA flows that are not PLA records (an
index word, brief or full; a pc-relative operand; a reshaped flow: a push,
a fold; more than 4 core uops or more than one ICQ instruction) and MOVEM.
On the benchmark windows that is 10-20% of instructions (bench A: 1.33M brief index,
416K full index, 132K reshaped of 8.83M; bench F 314K / 374K / 34K of
9.60M); long flows and MOVEM are about 0.3%.

A lowering ROM does not work. `gen_slow68k.cc` lowers every K_PLA
opword (`fe68k_scope.hh` `lower`) for each index-word shape on two random
draws and describes each lowered field by its source (an input uop's
register, an index word's register, a constant; an input immediate, the
pc, a displacement, plus a constant): 16,481 distinct templates of 89,435
rows, and 130,714 opword-shapes whose uop count changes with the index
word's values (a zero outer displacement, an index register equal to the
destination, the scale). The full-format words are most of it.

So the slow path is the model's lowering in RTL, `low68k.sv`, a few
pipeline stages off the fast path, checked against the model's lowering
of the same instruction and then handing the same pieces:
- **L0, inputs.** The instruction's PLA rows in field form (the row ROM
  `pla68k_rows.hex`, base / len from the map), its window (opword and up to
  20 bytes), pc, length, the verify stage's prediction.
- **L1, field uops.** `pla_sub`'s registers (G_XREG / G_XREG2), the index
  words' offsets past full-format words (`Machine::scan_full` / `adj`), the
  immediates (`pla_resolve` with `adj`, and IK_D8 / IK_PC8 on a full word),
  the index words with bd / od.
- **L2, lower.** The gpcaddi fold scan and its drops, the guest-pc ops
  (gpcaddi, gpushr, gbcc, gbz / gbnz, gjr and its two folds), `lower_idx`
  (brief: 1-2 uops; pc-relative base: up to 3; full: base, pre- and
  post-indexed with od and the temp), the branch class, the load-after-store
  check.
- **L3, chunk.** `fold_bwb`, `chunk_flow` (the P2 renames, `flags_repair`,
  `cut_chunks`, `pnr_check`), MA's split when armed.
- **L4, hand.** Pieces of at most 4 core uops within each ICQ instruction,
  through the hand port as E1's lanes, the bpu index and the prediction on
  the last uop, the decode pc's take.

Steps: N5a field uops and index words checked against the model's
(`us` / `imms` / `iw`); N5b lower checked (`L.u`, `L.cls`); N5c chunking
checked (`L.ends`); N5d authoritative for brief-index and reshaped flows;
N5e full-format; N5f MOVEM (`lower_movem`: the mask loop).

### Status: N5d / N5e, one-chunk slow flows in RTL (2026-12-03)

`low68k.sv` lowers, in RTL, every K_PLA flow that is not a PLA record and
is one ICQ instruction: an index word, brief or full (the full words'
scan and the moved extension-word offsets, `Machine::scan_full` / `adj`;
`lower_idx`'s base, pre- and post-indexed forms with od and the free
temp), a pc-relative operand, a push, the gjr folds, a writeback store; the
base-update fold when it is on (`--no-fold 0`). The result goes out as
`hand_over` would cut it, one or two pieces of at most 4 core uops, through
the hand port as lanes (`w_sl`); the rest of the take is H3's (decode pc,
verify stage, notes, bpu, fetch's take report). The model leaves such a
flow and follows the take (`fe68k_h3` kind 6); `FE_SHADOW` compares every
uop the RTL writes with the model's lowering.

Two things the RTL needed that it did not have:
- the field rows at the core-row addresses (`gen_frows68k.py`,
  `pla68k_frows.hex`, part of `make pla-gen`): the map the RTL reads
  indexes the core rows, the field rows had their own map;
- the ROM's renamed guest branches (`gen_pla68k.py`'s lowerer: gbcc.t is
  jal, gbz / gbnz b.eq / b.ne, gbcc.cc bcc.cc) taken as the guest
  branches they were.

The model's lowering stays for what is left: more than one ICQ instruction
(long flows, MOVEM), XSEL opwords, MA re-runs. RTL takes now (N5e, of the
68k instructions decoded): bench A 8.82M of 8.83M, bench F 9.23M of 9.60M.
Instructions retired, N5d-lite against N2d: bench A 6,077,084 -> 6,077,508,
bench B 7,855,433 -> 7,854,588, bench H 7,788,325 -> 7,795,711 (+0.09%),
bench G 8,610,508 -> 8,609,032; Mac 3.0B 11,129,335 -> 11,129,554. Directed
178/179, random 168/168, no check failure (N5d-lite; N5e's full runs:
below).

N5e / N5f results: directed 178/179, random 168/168, all 8 benchmark windows
clean, instructions retired unchanged from N5d-lite (bench A 6,077,636, bench B
7,854,647, bench F 8,467,978). The H3 deadlock detector now asks for two
raw-queue entries for a two-piece slow take (as for E1): one free entry for
64 cycles while the core stalls is not a deadlock. What the model still
decodes itself (15M cycles; `the model's own 68k decodes` in the stats):
one-chunk flows, all XSEL opwords (bench B 376K, bench F 353K, the others
2K-12K: MULx.L / DIVx.L, bitfields, MOVE16, CAS, MOVES, the SR moves);
long flows and MOVEM 4K-15K; millicode entries E1 does not take 65-204;
exceptions, interrupts, faults and stops 31-8,256. N6 (XSEL) is next.

### Status: N6, the XSEL opwords in RTL (2026-12-03)

`gen_xsel68k.py` (in `make pla-gen`) writes the second-level variants as
rows: 637 XSEL opwords, 2,252 variants, 389 templates of 1,786 rows (a
PLA row with a 32-bit constant, `xrow_t`; register selects 5 / 6 are
G_XREG / G_XREG2), a directory (`pla68k_xdir.hex`, index * 16 + variant ->
{len, base}) and an opword -> index ROM (`pla68k_xidx.hex`, 64K x 10:
foldable into the map later). Every variant's expansion is checked
against the uisa table. `low68k.sv` selects as uisa `select_flow` does for
the families whose selection does not depend on the SR -- bitfields (by the
bytes the field touches), MULx.L (bits 11:10), DIVx.L (bits 11:10, Dr = Dq),
MOVE16 (Ay = Ax) -- fills G_XREG / G_XREG2 from the extension word, and
resolves the bitfield immediate kinds (bfb, bfm1-4, bfr, bfi, and ik bit 6's
byte offset). The SR moves, MOVES and MOVEC select by the S bit and run
their user-state routine (`eff_flow`), CAS runs millicode: none is an RTL
XSEL take. The length ROM marks most XSEL opwords inc (not known from the
opword); `gdec68k` now reports that alone (`out_inc`), and `fe` takes
low68k's one-chunk variant as the decoder's answer (`w_gd_known2`, the PLA
route, no branch), which the model's general-decoder check compares as it
does the ROM's. The model leaves any XSEL variant that is a PLA flow of at
most 7 uops. The model's own one-chunk decodes, 15M cycles: bench F 353K ->
370, bench B 376K -> 47K (its remaining XSEL variants are over 7 uops: the
long-flow step).
- (N6c) The length ROM sizes no index word for an inc opword, so an XSEL
  variant with a full-format index word (BFEXTS (bd,An,Xn), length 8 not
  6) stays the model's until the decoder sizes it: `low68k` reports `xfull`
  and the claim needs none. Found by `bitfield_mem` / `long_bitfield`.

### N5g: long flows and MOVEM in RTL (design, 2026-12-03)

N6c's runs are clean (directed 178/179, random 168/168, the 8 the benchmarks and 2
Mac windows). What the model still decodes is now mostly flows of more than
one ICQ instruction -- MOVEM (Mac 3.0B 303,602 in 40M cycles), XSEL variants
over 7 uops (bench B 46,559), full-format index forms that chunk -- and
the exceptions decode raises (line A / F, illegal, privilege: Mac 3.0B's
99,650 "out of the slice"). N5g is the first.

- **Lowering.** `lower` for flows whose expansion is over 12 uops, and
  `lower_movem` (the mask's registers in transfer order, the loads / stores
  at constant offsets from the base, the temps and moves for the readers and
  (An)+'s An, the update) into a buffer of up to 40 uops.
- **Chunking.** `chunk_flow`: the P2 renames (`rename_from`: a free x1-x26
  and the copy back), `flags_repair` (the .nf twins), `cut_chunks` (the
  longest last chunk the point-of-no-return rules pass: `cut_at` /
  `pnr_check`). A search, so it runs on registers captured at the take, not
  on the decode path: a long flow costs the cycles its search takes.
- **Hand.** The pieces of each chunk (`hand_over`'s cut), two a cycle,
  from the buffer; decode holds until the last is handed. The model follows
  the take at once (its uops into q as handed) and holds its own decode
  while the RTL reports the long-flow unit busy.

### Status: N5g, MOVEM in RTL (2026-12-03)

`lf68k.sv` lowers a non-indexed MOVEM (`lower_movem`: the mask's registers
in transfer order, the loads / stores at constant offsets, the temps and
moves for the readers and (An)+'s An, the update, an empty mask's nop) into
a 40-uop buffer, cuts it as `chunk_flow` does for every non-indexed MOVEM
-- the cut at the longest last chunk, `cut_at(last_chunk_start)`: 424,000
random MOVEMs through the model's chunker, never a rename, a flags repair
or another cut -- and hands `hand_over`'s pieces, two a cycle when the raw
queue has room. Decode and every other take hold while it is busy; the
model follows the take at once (its uops into q as handed, `fe68k_h3` kind
7) and holds its own decode on `fe68k_lf_busy`. A restart drops the rest
of the flow; a queue clear without one (a rewind) keeps it. A MOVEM's uops
move neither side's known values (the model applies a flow at its follow,
the RTL as pieces go: a restart between them would split the two).

Results: directed 178/179, random 168/168, the 8 the benchmarks and 2 Mac windows
clean. The model's own long-flow decodes, 15M the benchmarks / 40M Mac cycles: Mac
3.0B 303,602 -> 0, Mac 2.75B 98,615 -> 1,300, bench B 14,803 -> 0, the
rest 0-18 (indexed MOVEM, chunked full-format flows). Instructions retired
fall by at most 0.02% (bench B 7,854,645 -> 7,853,368; Mac 3.0B 11,129,555
-> 11,128,674): the cycle before a MOVEM's first piece.

### Status: N7a, decode-raised exceptions in RTL (2026-12-03)

- `gen_ild68k` writes `pla68k_dvec.hex`: the vector decode raises for an
  opword (`decode_exc_vector`, the same for every extension word, else 0):
  10,027 illegal (4), 4,096 line A (10), 3,368 line F (11).
- `fe.sv` `w_xtake`: an instruction the decoder knows as route out,
  class trap, with a vector: its 4 entry lanes (x1 = vector, x2 = x3 = gpc =
  pc; `enter_exc`), a record (with its vector) in the record queue, and the
  steer to the handler the vector-target cache predicts (`r_vtgt`, 256
  entries, trained as a gexit with a vector retires; `fetch68k`'s new
  `rx_cmd` slots: the steer, then line A's RAS push). The decode pc moves to
  the handler (or stays). The model leaves such an instruction and follows
  (`fe68k_h3` kind 8): its steer adds no decode-pc event in a follow, and
  `enter_exc` skips its queue-room check in one (the queue holds handed
  uops the core has not taken).
- The routine records carry a vector: the model's entries hand it (field
  23 bits 11:3), a gfault's lowering changes the current one's (bit 12), E1
  has none; each gexit's bpu record takes its routine's, which trains the
  cache when it retires.
- A model fix: line A's RAS push was `dpc + 2` after the steer had moved
  dpc to the handler (once the handler was learned, the push was the
  handler + 2); it is the trap's pc + 2 now.

Mac 3.0B: the model's own decode-raised exceptions 99,648 -> 17;
instructions retired 11,128,674 -> 11,130,703 (+0.02%, the push fix).

### Status: N7b, the uncached re-run in RTL (2026-12-03)

The core's uncached report (`be_exc_unc`) arms a re-run at its pc
(`fe.sv` `r_unc_assist`, `r_unc_pc`); the restart there confirms it
(`r_unc_armed`); the decode pc leaving it consumes it -- the model's
`unc_assist` / `unc_armed`, in its tick's order (the restart, then the
report). At that pc a MOVE with memory source and destination (`unc_entry`,
from the opword's bits) runs the `unc_move` routine: E1's take with that
routine (`w_utake`; `w_mtake` is E1's or this), anything else its own
flow, and no other take fires there first. The model's own-bit for the
re-run (`H2_OWN_ARM`) now covers only the zero-divide assist; it leaves the
routine (with no full-format index word, 10 bytes in the window, no fault
end, as E1) and follows (`fe68k_h3` kind 9). Mac 2.75B: the model's own
"other" decodes 111,738 -> 3,016; instructions retired 4,689,862 ->
4,690,148.

### N8's checklist: what the model still drives (2026-12-03)

Every register `fe.sv` sets in its Verilator-only block (the DPI calls)
is what synthesis replaces with the LFSR stub today. The module instances
(fetch68k, the L1I, ITLB, predictors, align / gdec / rec / trn, dec68k,
low68k, lf68k) are already outside it. The registers, by kind:
- **RTL values registered there** (move out, no change): `r_sof`, `r_up_*`
  (trn68k's training), `r_ifq_*` / `r_rsp_*` (the fill queue), `r_mlk_*`
  (M1's lookup).
- **Checks only** (drop under synthesis): `r_bpu_next`, `r_mghr`,
  `r_mh_tosn`, `r_mras_top`, `r_mrec_chk`, `r_mxk` / `r_mxv`, `r_mlk_ok`.
- **Simulation only**: `r_next_tag` (pipetrace tags: a counter).
- **Still the model's decisions**:
  - the decode pc's events and the decoder's pc (`r_dp_ev`, `r_dp_mpc`,
    `r_gd_pc`, `r_gd_pc_v`): every decode the model still makes, and its
    restarts into routines (dpc = the record's npc);
  - the ownership bits (`r_h2_own`, `r_e3_own`): its queue, millicode, a
    stop, the assist, MA, a pending interrupt, the switch latency;
  - the routine pc (`r_mcw_*`'s address, `FO_MPC_NEXT`) and the routine's
    fetch record (`r_mc_frec`);
  - its fetch commands (`r_f4_cmd`): its own decodes' pops / resteers /
    steers / pushes, a restart's redirect, the retired history's ops, the
    invalidate;
  - its branch notes (`r_note`) for trn68k;
  - the flows it hands (`r_hand_*`): what it still decodes (MA re-runs,
    the zero-divide assist, interrupts, fetch faults, stops, out of the
    slice, indexed MOVEM, XSEL variants over 7 uops, chunked full-format
    flows, millicode entries E1 does not take, gfault, the SSW patch);
  - the fetch-fault uop (`r_if_*`), the walk request and its policy
    (`r_iwalk_*`), the interrupt acknowledge (`r_irq_*`).
N7a results: directed 178/179, random 168/168, the 8 the benchmarks and 2 Mac windows
clean; Mac 2.75B 4,690,040 instructions (N5g 4,689,862), Mac 3.0B
11,130,703 (11,128,674).

### N7c: a routine's gfault in RTL (2026-12-03)

`gen_ild68k` marks the gfault / gfaultr words the RTL may lower (ROM bit 36,
12 words: every routine scope that reaches the word reaches it with an empty
return stack, `lower_gfault`'s rule; it also writes `mc68k_sym.vh`, the
exception and interrupt routines' addresses). E3 takes such a word alone,
as a control word predicted to the exception routine: 4 lanes (x1 = the
vector, x2 = gpc, x3 = the record's 68k pc, jal; the jal takes a bpu
index), the current record's vector set (gfaultr: the known value, if
any), fetch steered to the handler the cache has. The record queue now
keeps each routine's 68k pc. The model leaves such a word and follows it
in E3's follow (4 uops).

### N7d: a restart into a routine, in RTL (2026-12-03)

Each routine record keeps its npc -- where its 68k stream resumes, after
any steer (`r_rq_npc`): the RTL's entries set it (E1 / the uncached entry:
the instruction's npc; a decode-raised exception: its handler), the model's
hand it on the routine's first uop (`fe68k_hand` 25, after its steer:
`mark_npc`), and a gfault's steer moves the current record's (the RTL's
own, or the model's on the gfault's first uop, field 23 bit 13). A restart
into a routine resumes the decode pc at the oldest record's npc after that
cycle's retire (`r_rs_npc`), checked against the model's event (`FE N7d`).
Mac 3.0B: 534,617 restarts into a routine, every one the RTL's and the
model's alike; instructions retired unchanged (11,132,122).
N7c results: directed 178/179, random 168/168, the 8 the benchmarks and 2 Mac windows
clean, instructions retired unchanged.

### N7e: the exception return stack and RTE in RTL (2026-12-03)

The routine records also keep their stack role (`r_rq_exc` / `r_rq_rte`)
and the pc an exception stacked (`r_rq_ers`: decode knew it -- the
instruction's pc for an exception decode raises or an interrupt, gpc's
known value for a gfault -- else 0): the model hands them on a routine's
first uop (`mark_npc`; field 23 bits 14 / 15, field 26) and on a gfault's;
the RTL sets its own. The speculative stack (`r_ers_s`, 8 deep, circular
as `ers_t`) moves in hand-over order: an exception routine's gexit reaching
the hand port pushes its record's value, RTE's entry pops. Each gexit's bpu
record keeps its push / pop, and the retired copy (`r_ers_r`) follows them
as they retire; a restart copies it back. RTE is the RTL's through E1's
take (the opword: it is not in the entry ROM because of its steer), steered
to the popped pc (`rx_cmd`), its record's npc that pc. The model leaves RTE
as it leaves E1's entries.

Mac 2.75B: the model's own RTE entries about 3,300 -> 25; instructions
retired unchanged (4,690,148). What E1 still leaves the model: the
bitfield routines (`bfwrite`, `bitfield`: an XSEL opword whose extension
word picks no PLA variant runs its default routine, which the entry ROM
cannot know), and an instruction whose window has under 10 bytes when the
run ends at a taken branch.

### N7f: the XSEL default routines in RTL (2026-12-03)

A bitfield, DIVx.L or MOVE16 whose extension word picks no XSEL variant
(a register offset or width, more than 4 bytes touched, a 64-bit dividend,
MOVE16's line-F form) runs its default flow, a millicode routine -- which
the entry ROM cannot know (the routine depends on the extension word).
`low68k.sv` reports it (`xdef`, from the same selection), `fe` takes it
as the decoder's answer (`w_gd_known2`, the millicode route) and E1 enters
it; the model's follow enters the routine (`MC_ENTRY`). With a full-format
index word at pc + 4 the length ROM's inc entry is short, so that one stays
the model's. (`rec68k`'s route input stays the decoder's own: an XSEL take
has class 0 either way, and low68k's answer would loop through rec68k's
opword.) Mac 2.75B: the model's own millicode entries 1,099 -> 0;
instructions retired unchanged.

### N7g: the model's routine records as handed (2026-12-03)

Found by `uncafault_8` (`FE N7d`): a gfault the model decoded steered its
record's npc to the handler, a restart dropped the gfault before it was
handed, and the model resumed the routine at the handler while the RTL --
which never saw the gfault -- resumed at the instruction's npc. The model's
records now follow the hand-over as the RTL's do: each has an id (`rid`),
the routine's first uop and a gfault's carry the fields they set (npc,
vector, stack role, stacked pc), `hand_one` copies them to the record's
handed fields, and a restart into the routine takes those back (the vector
and the stack role could diverge the same way). Two RTL fixes with it: a
restart's npc capture includes that cycle's hand-over (`t_rs_npc`), and a
gfault's npc update no longer sits behind its vector update in one
`else if` chain (a gfault sets both).

### N8a: the routine pc in RTL (2026-12-03)

The routine pc is the RTL's (`r_upc_v` / `r_upc`, fe.sv): an entry
the RTL takes (E1, the uncached move, a decode-raised exception, an
interrupt) sets it to its routine's address (the entry ROM's, or
`mc68k_sym.vh`: `MC_EP_EXC_A` / `IRQ_A` / `RTE_A` / `UNC_A`, and
`mc_xdef_entry` -- each XSEL opword's default routine, 637 of them, by
low68k's XSEL index), E3's words move it (the M2 prediction; gexit
leaves), a restart into a routine sets it to the core's micro-pc, a 68k
restart clears it. The ROM's read (`r_mcw_*`) is at it, and so are E3's
ownership bits 16 / 32 (the switch latency `r_uarm`, in a routine). The
routine's fetch record (`r_mc_frec`) is the entered instruction's. On a
tick the model decoded something itself (`FO_OWN_DEC`) the model's values
are taken; otherwise the two are compared at every edge (`FE N8a`).
The switch latency: a routine's start (or a restart into one) waits a
cycle; a taken word none (the read at that edge is the target's). The
model's head wait (`mc_gate`: the entry uop first in its queue) is gone
-- the same instructions retired with or without it (bench B 7,853,688 /
7,853,690 in 15M cycles); `FE68K_MC_GATE` brings it back.
bench B and bench A: 15M edges each, 0 differences.

### N8b: interrupts in RTL (2026-12-03)

A pending interrupt is the RTL's take (`w_itake`): the core's level as
the model's tick saw it (`r_irq_lvl`, registered), not held (`r_irq_hold`:
after a 68k restart the instruction there goes first, unless the core
woke from STOP for the interrupt; any 68k take clears it), at a 68k
boundary with the decode stage free (`r_h2_own` 0, room, nothing handed).
It goes before any instruction take. Its entry is N7a's shape: three
lanes (x1 = level, x2 = vector 24 + level, gpc = pc), the interrupt
routine, fetch steered to the handler the vector cache has. Its record
keeps the level (`r_rq_irq`); the gexit's bpu record copies it
(`r_mrec_irq`), and that gexit's retire is the acknowledge (`r_irq_ack`,
was `FO_IRQ_ACK`; the model's must agree). The model leaves the interrupt
(its `H2_OWN_IRQ` bit is gone) and follows the take (`fe68k_h3` kind 10);
`FE68K_NO_N8B` gives it back. Its routine records carry the level as a
hand field (23, bits 18:16) for the interrupts it still enters itself.

### N8c: the assists in RTL (2026-12-03)

The core's trap report arms an assist (`r_as`, its pc, whether an access
fault, in millicode, a double fault), the restart at its pc confirms it
(`r_as_armed`), and the decode there takes it before anything else
(`w_ashere` holds every other take there; an interrupt still goes before
a zero-divide's, as in the model's order):
- the zero-divide assist (`w_ztake`): E1's entry (five lanes) into `divw`
  for DIVU.W / DIVS.W, or the DIVx.L opword's routine (`mc_xdef_entry`); the
  decoder need not know the opword (a 64-bit dividend picks no variant),
  only its length;
- the access fault's (`w_atake`): N7a's exception entry with vector 2; its
  record's SSW-patch flag is the model's `bf_mem` verdict (a bitfield on
  memory, not a fault in `get_ext`'s EA read, not a full-format EA outside
  millicode, not cut by a fetch fault), and it waits for the bytes that
  verdict needs. The next gexit to retire ends it.
A double fault stays the model's stop. The model's `H2_OWN_ARM` bit is
gone (`FE68K_NO_N8C` brings both assists back to the model); it follows
the takes (`fe68k_h3` kinds 11 and 12). Directed, the six random batches
and both Mac windows clean.

### N8d: the fetch commands' header in RTL (2026-12-03)

`fe68k_f4_cmds`'s header is the RTL's (`r_f4h`); its command slots stay
the model's (empty unless it decoded something itself):
- the restart (its pc: the core's, or the oldest record's npc after this
  cycle's retire; a line-A routine's RAS push, `r_rq_ras`), running, the
  invalidate;
- the retired history's op: each 68k control uop's record (`r_rh_*`,
  written in hand-over order as N1's counter: the RTL's take -- a
  conditional shifts if fetch had its record (`w_vf_btb`), a call pushes
  its npc, a return pops); a line-A routine's gexit pushes its return
  address (`r_mrec_ras`). The model's own lanes and PLA records keep the
  model's op (a guest branch's op does not say call or jump);
- where a restart into a routine resumes fetch (the oldest record's npc),
  live from the record queue.

### N8e: the ITLB walk in RTL (2026-12-03)

The walk is the RTL's (`r_iw_*`, `r_ifl_*`, `r_if_*`): a translation miss
fetch68k reported for the line it is on asks for a walk when decode took
nothing that cycle at a 68k pc, with no restart, invalidate or flush, the
same S, no faulted walk of that page and no fill of it in the last four
cycles; the answer fills the ITLB or records the faulted page (fetch68k
makes the faulted block). The policy is the RTL's own, not the model's
(the model's waited for its decode to want bytes with every block filled,
a state of its own): the model's walk follows the RTL's request
(`fe68k_iw_rtl`; `FE68K_NO_N8E` gives the model its policy back), and the
fill and the faulted page are compared. (A first try waited for the view
to be empty: an instruction that straddles the missing page keeps its
first block there, and fetch never walked. A second walked whenever
decode took nothing; then "decode lacks the instruction's bytes" -- the
window empty or shorter than the decoder's length, which misses a take
that needs bytes past the instruction (a routine entry's 10; BFEXTS with
an indexed EA in a page's last six bytes hung). The rule: decode took
nothing and its window holds every byte fetch has (empty, or no taken or
fault end and under the 22-byte window). And the recent-fill
guard must use this cycle's age: with last cycle's, every page was walked
a second time right after its fill -- Mac 3.0B's ITLB missed 37K times in
3M cycles instead of 607, 13% fewer instructions in 40M cycles.)

### N8f: stops, the opword's fetch fault, the reset sequence in RTL (2026-12-03)

- An opword the length ROM puts out of the slice (route out, not a trap
  class), or the end opword (a halt), goes out as one system uop
  (`w_otake`: illegal / halt, npc its end); a routine's brk as an illegal
  uop at its routine pc (`w_btake`); a window that ends at a faulted page
  before a whole opword as the fault uop (`w_ftake`: illegal, the pc as the
  fault address, ifault, the S of the fetch). Decode then waits for the
  restart (`r_fstop`).
- The reset sequence -- the gsr write at the first restart, stopped if the
  checkpoint was taken in STOP -- is the RTL's (`r_rst_pend`, `w_rtake`; the
  value sampled at that restart from the model's checkpoint state, 0x2700
  in hardware).
- The model leaves each (its leave rules use the length ROM's view,
  `rtl_out`), follows them (`fe68k_h3` kinds 13-16), and its room checks no
  longer refuse a follow. `FE68K_NO_N8F` gives them back.
- Still the model's: a fetch fault at an extension word (the needed length
  includes an FPU instruction's operand words and a routine's full-format
  words; MOVEC / MOVES / SR moves check privilege first), the double fault,
  a routine word the core does not accept, an MA re-run's stop.

### N8g: short windows in RTL (2026-12-03)

- A routine entry (E1, the uncached move, the zero-divide assist) at a
  fault end takes the window as it is, with zeros past it (q800sim never
  fetches those bytes), when the window holds the decoder's whole length
  and no full-format word (`w_al10`).
- A window cut short by a predicted-taken end -- shorter than the length
  ROM's fixed length (`out_fixed`, new: the length whatever the extension
  words, valid with the window short of it), or under 10 bytes for a
  routine entry -- drops that prediction (`w_drop`): a resteer, not taken,
  at the window's end, of the block that ends it, as the model's decode
  did (`resteer(bi, end, false, ...)`). The model now waits instead
  (`FE68K_NO_N8G` gives both back).
- The model counts any fetch command it issues on a tick it decoded
  nothing (`f4 cmd <op> without a decode` in the stats line): those are
  RTL work still to move.

### N8h: the SSW patch in RTL (2026-12-03)

A routine record with the SSW-patch flag (an access-fault assist on a
bitfield on memory) gets the patch before its gexit: ld.16u.gd x5,
12(a7) / andi x5, ~0x860 / ori x5, 0x20 / st.16.gd x5, 12(a7), the
registers from the ROM's template words (`mc68k_sym.vh` `SSW_*`, from
gen_ild68k). It is now one ICQ instruction (a read-modify-write, as a 68k
ADD to memory), in the model too (`FE68K_NO_N8H`: four), so the RTL hands
it in one cycle as two entries (`w_ptake`); each record keeps whether its
patch is out (`r_rq_fixo`, cleared by a restart into the routine, as the
model's `fix_out`), and the gexit is then an ordinary M2 control word (the
RTL's `w_m2_ok` and the model's `m2_ok` both used to refuse a patched
routine's gexit). The model follows the patch (`fe68k_h3` kind 17).

### N8i: MA re-runs and long flows in RTL -- the long-flow engine (2026-12-03)

The last flows the model lowered itself -- an MA re-run (a misaligned
access's instruction run again with every access split into byte pieces),
a flow of more than one ICQ instruction (or more than two pieces) -- go to
`lfe68k.sv`, a sequential translation of `fe68k_scope.hh`'s `split_mis`,
`mis_sink` and `chunk_flow` over a 192-uop buffer, one entry a cycle per
scan (inserts and erases are passes of moves; the cycles do not matter,
the path is a few per million instructions):
- **split** (MA): each access into byte pieces (`mis_split_one`: the
  loads' shifts and ORs, a stored value's shifts, a writeback's update, a
  displacement out of 16 bits through `MIS_TA`); a locked access fails;
- **sink** (MA, `mis_sink`): a guest write ahead of the last access moved
  past it when nothing it passes conflicts (the WAR renames of temporaries
  to `x59`-`x63`), else its `.nf` twin, else (a 68k flow) `rename_from`;
- **chunk** (`chunk_flow`): one chunk if it fits; else up to four P2
  passes (`rename_from` a guest register read and then written before the
  last chunk), `cut_chunks` (the longest legal last chunk: `cut_at(s)` and
  `pnr_check` for s from `last_chunk_start`; per-register first read /
  first write tables make each check one pass), then `flags_repair` once
  (the twin, the copies of overwritten sources, the move) and the cut
  again; a flow the rule cannot cut fails;
- **hand**: pieces of at most 4 core uops within a chunk, two a cycle (the
  last uop takes the take's prediction and bpu index); a failure hands the
  stop the model's decode made (a system uop for a 68k flow, an illegal
  uop at the routine word).
The op tables it needs beside uisa_pkg's attributes (writeback form, byte
op, `.nf` twin, splittable / locked, tied) come from `gen_lfe68k.cc`
(`lfe68k_tab.vh`, from the model's own helpers).

Sources: an MA re-run's 68k flow (low68k's lowered list: its new `lok`,
the lowering good with no chunk or piece limit) or MOVEM (lf68k's list a
cycle after its take, `ma_rdy`); a routine word with a guest access in MA
mode, or the first word if locked (`w_wtake`); a flow low68k lowers that
is not one chunk of two pieces (`w_etake`, unsplit). The MA state is the
RTL's (`r_mis_*`: the report arms it, the restart starts it, the
instruction's take or the routine's gexit ends it; compared with the
model's). The model is told low68k's verdict for the decode pc each cycle
(`fe68k_lw_lok`) and leaves exactly those flows (before the split, so a
failing split is the RTL's too), following them (`fe68k_h3` kinds 18 and
19). An engine flow clears the known values on both sides and its uops
leave them (a restart can cut the hand-over; the model's follow saw the
whole flow). Folding stays off (`--no-fold 1`, the default); with it on the
model keeps these flows. `FE68K_NO_N8I` gives them back.

First run: every MA directed test (mis_basic, mis_cross, mis_mc,
mis_divl, mis_cas, mis_fault, mis_unc, q8_mis, ...), long_flows,
long_bitfield, long_idx, and the misaligned random batches clean, every
uop identical to the model's (the shadow check compares every field).
(`mismmucf_20`, an odd decode pc, fails the same way before this session's
work: a separate bug.)

### N8j: the synthesis view (2026-12-03)

With every flow the RTL's, synthesis has no stand-in: the model's former
outputs are driven from RTL state (no pieces of its own, no notes, no
decode-pc events; the ownership bits from the routine pc, the switch
latency, stopped / not yet running; the decode pc valid when running
outside a routine), the hand lanes' conversion to core slots (eight
`uisa_uop`s, which only simulation had) is synthesized, and the lane
builders and the hand mux moved out of a simulation-only region they sat
in. A lint of the tree with `VERILATOR` undefined (the view sv2v and
Vivado see) is clean of errors, multiple drivers and latches.

### N8k: the uncached routine with a full-format word, XSEL variants to 14 rows (2026-12-03)

- The uncached move's routine entry with a full-format index word: its
  x4, its record's npc, the decode pc and the fetch pop are the brief
  length's (`out_blen`, new in gdec68k), as the model's (`unc_entry`'s
  `enter_mc(..., f.ilen)`: the routine adds the full-format words itself).
  Mac 2.75B: 2,676 entries a window were the model's.
- low68k takes XSEL variants of up to 14 rows (was 8: 244 variants, DIVS.L
  Dn's 11-row one among them) and lowers up to 16 lanes; the one-chunk take
  still hands at most 8 (`ok`), and a longer lowering, or more than one ICQ
  instruction (`lmulti`, the long route), goes to the long-flow engine. The
  decoder's answer for an XSEL opword (`w_gd_known2`) is any good lowering.

### N8j: Vivado's input (2026-12-03)

sv2v converts each file with the packages in a few seconds -- except
low68k, which it does not finish (3 CPU-hours on the whole tree, 30
minutes on low68k alone); Vivado reads low68k as SystemVerilog instead.
Vivado also rejects a member or part-select of a function's result
(`uisa_attrs(op).cti`, `word_at(...)[15]`, `ridx_of(h0)[...]`; sv2v writes
the member as a part-select of the call): those go through variables
(`fe_seq.vh` `op_*` accessors), and its `$readmemh` takes no array of
structs (low68k's row ROMs are plain vectors, cast at the read).

### N8l: the double fault and the extension word's fetch fault in RTL (2026-12-03)

- The double fault (an access fault inside an exception or interrupt
  routine: `r_as_dbl`) hands the model's stop itself (`w_dtake`: illegal,
  a system uop, npc the pc).
- A fetch fault at an extension word (`w_fxtake`): the window ends at a
  faulted page short of what the instruction needs -- the decoder's length,
  an FPU instruction's operand words (`fp_len`, the model's), and an
  indexed EA's full-format words the length ROM does not size (a routine or
  XSEL opword: its length is the brief one, so the word at the brief
  length's end adds its displacements, the model's `mc_full` / `read_idx`)
  -- and it is not a decode exception: the fault uop at pc + the window's
  bytes. A privilege-first opword (MOVEC, MOVES, the SR moves, FSAVE /
  FRESTORE) in user state takes the privilege violation instead
  (`w_pxtake`, N7a's entry with vector 8) once nothing is ahead of it and
  no SR write is out. A routine entry at a fault end now needs that whole
  length too (an FPU instruction at a page's end was entered by E1 as well).
- The engine takes on low68k's verdict as the model saw it (`r_lw_lok`, the
  cycle before the model's tick, for the same pc): with the current
  cycle's, a window that grew made the RTL take what the model had just
  decoded itself.

### N8j: the first synthesis results and two fixes (2026-12-03)

- Vivado (2024.2 and 2025.1 alike) crashed in its RAM inference
  (`HARTHOptPrepRam::repReadAddrReg`) on fe; the other units alone
  synthesize. The suspect was the millicode ROM's two reads a cycle (the
  words at a and a + 1, one array): in hardware it is now two banks by word
  parity, each one synchronous read, the two words muxed after the bank
  registers (`w_mcw0` / `w_mcw1`; simulation keeps the one array).
- The long-flow engine alone came out at 57K LUTs and 17K flip-flops (81%
  of the xczu3eg) -- the buffer as flip-flops behind wide multiplexers, read
  at several data-dependent addresses a cycle, and the hand stage reading
  eight entries a cycle. Every state now reads one entry (one address mux,
  `t_ra`: the buffer is a RAM), the three that read two get a register or a
  cycle, and the hand fills one piece a uop a cycle. The MA and long-flow
  directed tests and the misaligned random batch pass unchanged.
- lf68k (MOVEM's one-cycle lowering, the 50-slot rank compaction) is 22K
  LUTs alone: the next candidate for a leaner (sequential) structure.

### N8j: the crash's cause, and fe's size (2026-12-03)

- Banking the millicode ROM did not end the crash. Bisected (fe's
  submodules as black boxes: it still crashed, so fe's own logic; then
  its table lookups one at a time): the 1024-entry attribute table
  (`uisa_attrs`, through `op_cti` and `k_apply`'s `op_writes_rd`) read at
  `r_hand[f][k].op` -- the model's pieces, a 2-D array that in synthesis is
  only ever held at zero. Vivado's RAM inference took that array as a
  memory feeding a ROM's address and crashed before folding it away. The
  pieces are now read through `w_hand`: `r_hand` in simulation, the
  constant zero in synthesis (no array of flops). Simulation is unchanged
  (the directed suite, three random batches and the 8 benchmark windows give the
  same results and instruction counts).
- fe's own logic (its submodules black boxes) is 478K LUTs and 22K
  flip-flops -- 6.8 times the xczu3eg's 70.5K LUTs. The known-register file
  (M3: `k_apply` over the 64 x 32 file, a chain of some 30 uops a cycle, two
  64-way reads and a 64-way write decode each) is about 99K of it (379K
  without it). Like low68k (73K) and lf68k (22K), it is a one-cycle,
  per-lane translation of the model's loop, with no area budget: the
  synthesis view is complete, the structures are not yet hardware-shaped.

### N8j: the whole design synthesized (2026-12-03)

Vivado 2025.1, xczu3eg-sbva484-1-e out of context, no clock constraint
(with one, timing optimization ran for hours on a total negative slack of
-293 us and was stopped), hierarchy rebuilt:

| | LUTs | flip-flops | RAMB36 | DSP |
|---|---|---|---|---|
| the device | 70,560 | 141,120 | 216 | 360 |
| the whole design | 699,159 (991%) | 105,779 (75%) | 207 + 3 RAMB18 (97%) | 20 |
| front end (fe and below) | 629,636 | 77,809 | 44 | 1 |
| back end (core: rename, exec, FPU, register files) | 49,429 | 21,034 | 0 | 19 |
| L1D, L1I, L2, MMU | 20,104 | 6,897 | 163 | 0 |

The front end is 90% of the design and nine times the device. Rebuilt
hierarchy moves logic across module boundaries (a 2r1w RAM bank shows 27K
LUTs; low68k has no line of its own), so the per-module split below the
front end is approximate; the decoder (dec68k, 345K) and the predictors (bp68k
63K, the millicode one 37K) absorb most of it. Measured apart: fe's own
logic 478K (the known-register file about 99K of it), low68k 73K, lf68k 22K,
lfe68k 16K. The back end, around 50K LUTs, is the size of the RISC cores'.

### N9: shrinking the front end -- where the LUTs are, and the plan (2026-12-04)

Where the 630K front-end LUTs are.  The rebuilt hierarchy's boxes say
little: gdec68k's ROM box holds fe's logic, bp68k's RAM boxes hold
bp68k's.  Grouped instead by the register each LUT cell feeds (the
checkpoint's cell names; LUT cells, before Vivado's pairing into the
reported LUTs, 721K in all):

| cone (the register it ends at) | LUT cells | what it is |
|---|---|---|
| dec68k's `r_uop` | 384K (53%) | the slow-path hand-over: about ten sources (low68k, lf68k, lfe68k, millicode, exception, interrupt, single-uop pieces) muxed onto 2 pieces x 4 lanes, eight `uisa_uop`s, the packer (a writeback store's two slots at a variable position), dec68k's queue written at a variable tail |
| lfe68k's `r_in` | 55K | low68k's whole lowered flow (up to 40 uops) latched in one cycle |
| `r_lw_lok` | 23K | low68k's lowering check |
| `r_kf` | 22K | the known-register file |
| bp68k, the millicode predictor | ~100K | their own logic beside their tables (`r_q`, `r_brank`, `r_t1u`/`r_t2u`, `r_spec`, ...) |

dec68k's own logic is about 12K LUTs (6.6K flip-flops, its 4 x 4 core
slots), as synthesized alone; the 345K under its name is the cone above.
Measured by removal (the whole design, untimed; the front end was 629.6K):
low68k's hand lanes cut, 642K (nothing: low68k's cost is the lowering and
its check, which stay); lf68k's and lfe68k's lanes cut, 484K (-146K);
every slow-path source cut but the single-uop piece, 311K (-319K).

The plan, biggest first.  Each step keeps the model's results (the
directed suite, the random batches, the 8 benchmark windows and Mac 3.0B / 2.75B,
counts compared), and is measured by an untimed run of the whole design.

1. The hand-over (up to -319K).  One slow-path piece a cycle into dec68k,
   at a fixed place: the sources' mux narrows to one piece of 4 lanes; a
   lane that becomes two core slots (a writeback store, a cracked
   access) takes the next lane's place instead of shifting the rest (the
   source holds the remainder a cycle), so there is no packer; dec68k's
   queue is a small RAM with one write port at the tail, not 16 flop slots
   each with its own write mux; four `uisa_uop`s, not eight.  Only the slow
   path slows: the PLA records keep their two-a-cycle path.  The cost to
   watch is millicode, whose pieces come two at a time today: count its
   cycles in the benchmark windows and Mac before and after.
2. low68k (r_in 55K, r_lw_lok 23K; 73K alone).  low68k writes its lowered
   flow into lfe68k's buffer a few uops a cycle through the buffer's one
   write port (from a template ROM, as the millicode ROM does), not 40 at
   once into a latch; its check becomes table reads.  low68k is the rare
   path (an out-of-slice opword or an MA re-run, a few per million
   instructions).
3. The predictors (~100K): find what in bp68k's per-block logic (4 ways x 4
   slots, the rank, the speculative-update queue) is per-lane copying, and
   whether the millicode predictor needs a whole second bp68k.
4. The known-register file (22K in place, 99K alone): sequence the
   30-uop chain.
5. dec68k itself (12K): after step 1, a slow-path entry can hold its
   field lanes (or a ROM address) instead of four core slots.

### N9 step 1: the hand slots at fixed places (2026-12-04)

Measured first, by variants of the hand port (the whole design, untimed;
the front end 629.6K LUTs): one piece a cycle instead of two, 491K; no
packer (every lane one slot), 432K; both, 432K -- with no packer the
second piece costs nothing, so dec68k keeps its two-entry write (and
millicode its two words a cycle).  The packer's selects made shallow
(the writeback-store test on the field op, not uisa_uop's eoi), 627K: the
depth was not the cost.  Lane k always in slot k, 323K: the cost was the
variable place -- slot n after the two-slot lanes before it -- which Vivado
could not see was k.

The design: a piece's lanes are at the core slots they fill.  Lane k fills
slot k, and a lane that is two core slots (a writeback store; a millicode
access under --crack) also slot k + 1, which the piece leaves free.  A
slot nothing fills is empty: fe_cslot_t's new v is clear and dec68k gives
it no lane (the core-queue push already skips lanes that are not valid, as
it does decoder 1's lanes 2..3 behind a short decoder 0).  A piece's span
(w_hl_span) is the lane places it uses; its lane count stays the field uops
(d_nfield, the model's pops).  Only three sources ever make a two-slot lane
(a probe over the base suite and five random batches): low68k's pieces
(66K, 52K of them with a lane behind), a millicode word (one lane), lfe68k
(17).  So:
- low68k's lanes are laid out at their slots in fe (w_ss: piece 0 in
  slots 0..3, piece 1 in 4..7, by low68k's own two-slot count, is_wb), the
  select on its narrow outputs, before uisa_uop; this also ends the second
  piece's shift by p1;
- lfe68k puts each uop at its piece's core count (r_pcl), not its lane
  count;
- a millicode pair under --crack puts its second word at slot 2.
Checks (Verilator): the lanes present are the field uops, and a two-slot
lane's second slot is free and inside the entry.

Results: the directed suite (178 of 179; fe68k_unit's failure is older),
all nine random batches clean, the 8 benchmark windows and Mac 3.0B / 2.75B the
same instructions in the same cycles as N8 (11,133,458 and 4,675,678, 0
wrong).  Synthesized (Vivado 2025.1, xczu3eg, untimed):

| | LUTs | flip-flops | RAMB36 |
|---|---|---|---|
| the whole design | 394,760 (was 699,159) | 104,188 | 208.5 |
| front end | 326,907 (was 629,636) | 76,260 | |
| dec68k's box | 41,420 (was 344,637) | 5,064 | |

The front end is now 4.6 times the device's 70.5K LUTs, the whole design
5.6 times.

### N9 step 3: the predictors on r9999's mechanisms (2026-12-05)

Where bp68k's LUTs went (n9a's checkpoint, every LUT grouped by the
register it drives): about 26K of the 63K in bp's box are fetch68k's
(r_q, r_spec, r_fpc, r_lk_start) and trn68k's r_ghr, put there by Vivado.
The predictor's own cost was not its tables -- those were RAMs already --
but the fields beside each entry kept as flops: the TAGE's valid bits and
useful counters, the base's line-valid bits, the BTB's valid bits and LRU
ranks, the indirect predictor's valid bits and confidence, about 14K bits
a copy.  Each is a flop array read through a 1K- or 2K-way mux at two
ports and written by a per-bit decode: 12.3K LUTs for the useful counters
alone, 6.7K / 8.2K for the ranks, and millicode's copy (mbp) the same
again.  They were flops for three things a RAM cannot do: reset in one
cycle, halve all 2,048 useful counters at once every 2^18 updates, and
rewrite a set's LRU ranks on every lookup hit.

r9999's mini-TAGE (l1i.sv) needs none of them, and step 3 takes its
choices:
- every field of an entry is in its row: a TAGE entry {v, slot, tag, ctr,
  u}, a BTB way {v, tag, slot, cls, target}, an indirect entry {v, ctr,
  slot, tag, target}; the base's counters are stored XORed with 01, so a
  row of zeros is weakly not taken;
- an all-zero RAM is the reset state (the FPGA's configured contents), and
  reset also sweeps zeros through every RAM, a row a cycle (r9999's
  INIT_PHT; 2^11 cycles for the base -- the m68k harness holds reset for
  2,048), for a reset after configuration;
- no periodic ageing: a failed allocation's decay is the only one (r9999
  has no other);
- a full BTB set replaces the round-robin way (r_brr, advanced by each
  replacement) instead of the LRU one, so a lookup writes nothing;
- one tagged table over the base (dsheffie: "a bimodal + one tagged table
  is probably great for the levels of perf this design will deliver"): T1
  on 16 bits of history stays, T2 (48 bits) is gone.
The model (fe68k.cc dirp_t, btb_write) makes the same choices, so the
shadow still checks every lookup's answer.  The training still re-reads
its rows at U0 (two read ports, the bypasses); the blind write from the
fetch-time copy (r9999's) is left for later -- it would carry the entries
through the fetch records.

Results: the directed suite (178 of 179, fe68k_unit's older failure), all
nine random batches clean, every benchmark and Mac window checked with 0
wrong.  Performance against step 1, instructions in the same cycles:

| window | step 1 | step 3 | | conditional right |
|---|---|---|---|---|
| bench A | 6,078,110 | 6,050,151 | -0.46% | 81.49% -> 81.09% |
| bench B | 7,888,197 | 7,883,747 | -0.06% | 99.60% -> 99.57% |
| bench C | 8,106,582 | 7,961,436 | -1.79% | 93.29% -> 92.16% |
| bench D | 8,617,707 | 8,540,511 | -0.90% | 90.38% -> 89.90% |
| bench E | 9,851,112 | 9,716,543 | -1.37% | 96.07% -> 95.51% |
| bench F | 8,472,839 | 8,456,554 | -0.19% | 90.93% -> 90.70% |
| bench G | 8,660,386 | 8,645,678 | -0.17% | 98.20% -> 97.96% |
| bench H | 7,813,670 | 7,777,981 | -0.46% | 98.57% -> 98.33% |
| Mac 3.0B | 11,133,458 | 11,067,864 | -0.59% | |
| Mac 2.75B | 4,675,678 | 4,666,037 | -0.21% | |

The benchmarks' geometric mean is 0.68% lower.  Synthesized (as step 1):

| | LUTs | flip-flops | RAMB36 |
|---|---|---|---|
| the whole design | 327,325 (was 394,760) | 75,571 (was 104,188) | 208.5 |
| front end | 260,218 (was 326,907) | 47,634 (was 76,260) | |
| bp's box | 28,305 (was 63,033) | 1,086 (was 15,819) | |
| mbp's box | 9,117 (was 36,029) | 891 (was 12,557) | |

bp's box still holds fetch68k's ~25K; mbp's 9.1K is its own (4.2K of it
distributed RAM).  The front end is 3.7 times the device, the whole design
4.6 times.

### N9 step 4: fetch68k without the serial chains (2026-12-05)

Where fetch68k's LUTs went (n9b's checkpoint, every LUT grouped by the
register it drives, wherever Vivado put it): about 42K, not the 14.8K in
its own box -- r_q 17.8K (rtgt 5.4K, the line w 4.9K, cghr 1.6K, the
addresses 3.8K), r_spec 9.9K (the RAS 5.6K, ghr 4.0K), r_fpc 9.7K (about
300 a bit).  The always_comb was the model's step-by-step semantics
unrolled: up to ten chained commands a cycle, each able to shift the whole
queue by a variable count (n_q[j] = n_q[j + k]), rewrite a whole 543-bit
block at a variable index and recompute the history; then stage B's 8 x 4
loop, 32 h_apply calls in a row, each able to write the RAS at a variable
tos.  Every queue bit was a mux chain ten deep.

The behavior was already cheap: a block ends at its first taken record (a
call or a return is always taken), and a resteer only cuts the records'
tail, so every record but a block's last is a not-taken conditional.  Step
4 restructures without changing anything the model sees:
- the queue is a ring (r_hd; logical block i is r_q[hd + i]): a pop moves
  the head, a resteer writes only the four fields it changes (nr, taken,
  target, fin), the line is written only by the push and the fill; view_q
  is rotated back to logical order, so align68k, rec68k, r_al_blk and the
  model's fe68k_f4_view are unchanged;
- stage B places each BTB way by the hits before it (slot, then way) and
  keeps it as a record when none of them is taken; the history is one ghr
  shift per conditional (the last's direction in bit 0) and the last
  record's RAS op, the same history as applying them in order;
- h_at (fe68k_blk.vh, also rec68k's) the same way: the checkpoint, one
  zero per applied conditional, the last applied record's direction or RAS
  op.
The model's six command slots stay: the FPGA view zeroes r_f4_cmd, but the
simulation still sends the model's commands when it does not follow the
RTL (an attempt to drop them failed 46 directed tests), and synthesis
prunes them.  One trap on the way: 2'(i - int'(n_hd)) is a signed 2-bit
value, and 3'() of it sign-extends logical slot 2 to 6, so a fill never
matched a block there; the ring index is an unsigned 2-bit temporary.

Results: cycle-identical to step 3.  The directed suite gives the same
178 of 179 (fe68k_unit's older failure) and every test's cycle count
unchanged; all nine random batches clean; all eight benchmark windows and both
Mac windows give step 3's instruction counts exactly, 0 wrong.
Synthesized:

| | LUTs | flip-flops |
|---|---|---|
| the whole design | 295,132 (was 327,325) | 75,229 (was 75,571) |
| front end | 225,945 (was 260,218) | 47,612 (was 47,634) |
| fetch68k, by driven register | about 14.3K (was 42.4K) | |

fetch68k by register now: r_q 7.6K (w 1.7K, filled 1.2K, rtgt 1.1K),
r_spec 3.4K (ghr 2.0K, RAS 1.4K), r_fpc 0.7K (was 9.7K).  The whole
design is 4.2 times the device, the front end 3.2 times.

### N9 step 2: the row walker, and low68k cut to 6 rows (2026-12-06)

The rule (P6's): decode produces at most about 4 uops a cycle; anything
longer is sequenced.  low68k lowered up to 14 rows into 70 slots, packed
them to 22, folded, and packed again to 16 lanes, all in one cycle, and
lfe68k latched 40 entries in one cycle -- for a path that is a few hundred
instructions a window.

**Measured first** (a sim-only histogram in fe.sv, `FE N9H`, of the
uops and PLA rows of each low68k take):

| Window | one-cycle takes | of them more than 4 uops | engine takes (not MA) | MA re-runs |
|---|---|---|---|---|
| Mac 3.0B | 839K | 187K (1.7% of instructions) | 0 | 13 |
| Mac 2.75B | 430K | 65K (1.4%) | 497 | 215 |
| bench B | 737K | 94K (47K of them XSEL variants of 7-8 rows) | 0 | 2 |
| bench A, bench C, bench D, bench E, bench F, bench G, bench H | -- | under 0.1% (bench A 0.2%) | 0-21 | 0-200 |

The one-cycle path's flows are 2-3 rows, at most 6 for a plain flow; the
long-flow engine's input is almost unused.

**The design:**
- `lw68k.sv` (new): low68k's lowering as a sequential machine.  It
  latches the instruction (opword, words, pc, rows) and reads one PLA row
  a cycle from its own copy of the row ROMs (registered: block RAM), then
  makes low68k's passes one row a cycle -- the row and scan_full's
  offsets, the immediates and index words, the fold sources, the drops of
  folded gpcaddi temps -- and expands each row's slots out one lane a
  cycle.  It holds the verdict (`lok`, `lmulti`) and up to 16 lanes for
  its pc until the next start or a restart.  Folding (S7) is off, as in
  the engine.  A 14-row flow is about 70 cycles.
- The walker starts on any instruction the engine may take (an MA
  re-run's, or a PLA / XSEL flow low68k does not hand in one cycle) once
  its bytes are in.  The engine (`w_etake`) takes only on the walker's
  verdict and lanes; lfe68k's input from low68k's lanes is gone.
- `low68k.sv`: NI 14 -> 6 rows, NO 22 -> 8, NL 16 -> 8 lanes; a flow of
  more rows (`t_fit`) is not ok / lok in one cycle.  Its xsel output now
  means any XSEL variant up to 14 rows, and it exports the variant's rows
  and registers (`xd`, `xreg`, `xreg2`) for the walker.  An XSEL variant
  low68k does not lower is known (`w_gd_known2`) once the walker's
  verdict is in.  The lowering's types and helpers moved to
  `low68k_fn.vh`, shared by both modules.
- The model: the one-cycle take also needs the flow's rows to fit
  (`LOW_NI`, 6); a PLA flow on the long route waits for the walker's
  verdict for its pc (`fe68k_lw_lok` now reports a pc other than the
  decode pc until it is in).

**Results** (0 wrong everywhere): directed 178/179 (the long-standing
`fe68k_unit`), the 9 random batches 24/24 each, the 8 benchmark windows and
Mac 3.0B / 2.75B.  The directed tests that stress long flows and MA
re-runs take longer (they wait for the walker).

| Window | n9c IPC | NI=6 | NI=8 |
|---|---|---|---|
| bench B | 0.525583 | 0.508213 (-3.3%) | 0.525573 |
| bench H | 0.518532 | 0.512017 (-1.3%) | 0.518532 |
| bench A, bench C, bench D, bench E, bench F, bench G | -- | -0.1% to -0.3% | within 0.03% |
| Mac 3.0B / 2.75B | 0.276697 / 0.116651 | 0.276689 / 0.116643 | the same |

NI=6's cost is bench B's 45K XSEL instructions of 7-8 rows a window
(MULx.L / DIVx.L variants that lower to at most 8 lanes), now the
walker's.

**Synthesis** (out of context; low68k and lw68k read natively
behind port-flattening wrappers -- sv2v finishes neither):

| | n9c | NI=6 (committed) | NI=8 |
|---|---|---|---|
| whole design LUTs | 295,132 | 262,468 | 271,387 |
| front end (fe) | 225,945 | 195,244 | 204,386 |
| lw68k | -- | 5,049 LUTs, 3,641 FFs, 6 RAMB36 | the same |
| block RAM | 208.5 / 216 | 214.5 / 216 | 214.5 / 216 |

NI=6 was chosen (LUTs and timing over bench B's 3.3%).  Block RAM is now
99.3%: the walker's row-ROM copies could share dec68k's, or the L2 (135
of the 214.5) could shrink.  Not done yet: the one-cycle take still
hands two pieces (up to 8 uops) a cycle; the 4-uop hand is next.

### The PLA-only bound (2026-12-06)

How much of the design is there for what is not a PLA record?  `fe.sv`
takes a synthesis-only define, `PLA_ONLY`: low68k, lw68k, lf68k and lfe68k
are not instantiated (their outputs tied to zero), every take but the PLA
record's (`w_h2_take`) is zero, and the millicode, MA, access-fault assist
and interrupt state (`r_mcw_v`, `r_mis_mode`, `r_as`, `r_irq_lvl`) is held
at zero, so Vivado prunes everything behind them -- millicode and its
predictor, the known registers, XSEL, MOVEM, long flows, MA re-runs, and
exceptions and interrupts too (an upper bound: a usable PLA-only machine
still needs a small exception path).  It is a synthesis view only, not
simulated (the PLA-only toolchain's bare-metal programs would be its
test); without the define the build is unchanged.

| | n9d (N9 step 2) | PLA_ONLY |
|---|---|---|
| whole design LUTs | 262,468 | 129,594 (-51%) |
| FFs | 79,268 | 51,832 |
| block RAM | 214.5 | 205.5 |
| front end (fe) | 195,244 | 60,114 |
| gdec68k | 47,745 | 6,621 |
| dec68k | 40,302 | 14,052 |
| lf68k / lfe68k + lw68k / millicode predictor | 29,889 / 15,035 / 6,579 | -- |
| fe's own logic (the known registers among it) | 10,883 | 835 |
| fetch68k / bp68k / l1i68k | 13.1K / 9.7K / 16.4K | 10.3K / 9.5K / 16.4K |

About 135K LUTs of the front end -- 70% of it -- serve the paths that are
not PLA records; the general decoder (gdec68k) is mostly theirs.  (Vivado's
hierarchy boxes, not an attribution by driven register; the totals hold.)

### The FPGA-fit experiment (2026-12-06)

PLA_ONLY synthesized with the hierarchy kept (`-flatten_hierarchy none`:
the boxes are then the modules' own, unlike the rebuilt runs above), 129,649
LUTs: the uisa core 49.7K (its own logic 18.9K, exec with the register file
29.3K), the 68k front end 61.7K (l1i68k 18.0K, fetch68k 14.3K, fe's own
12.3K, bp68k 8.7K, dec68k 3.2K, trn68k 2.4K, rec68k 1.3K, gdec68k 0.4K with
the opword ROM in 16.5 BRAM tiles), L1D 11.0K, L2 5.6K.  The general decoder
is small; the rebuilt runs' 6.6K under its name was other logic.

The caches, by machine.vh's size knobs alone (`LG_L1D_NUM_SETS=10`, 16 KB;
`LG_L2_NUM_SETS=13`, 128 KB): 109,617 LUTs and 103 BRAM tiles (from 205.5).
With block RAM free, Vivado moves the L1D tags, the L2's valid / dirty bits
and bp68k's tables out of LUT RAM on its own (forcing `ram_style` changed
nothing).  Their cost (benchmark windows, 15M cycles from cold caches):
-6.9% geomean IPC, from -1.1% (bench D) to -11.8% (bench A); the two Mac OS
windows -0.1%.  Not adopted.  l1i68k is the front end's largest block: its
tags, valid bits and ranks are 6.4K flip-flops, every line compared with an
invalidate or a drop in its cycle.

## W: one 68k instruction a cycle (plan, 2026-12-12)

The front end hands at most one piece (at most 4 core uops) a cycle into
dec68k, which has one decoder, and every path that is not a PLA record is
sequenced (FE68K.md's 4-uop rule: no lowering or latch wider than that in
a cycle).  The PLA path already hands one record a cycle; what is wider is
dec68k (a two-entry write, decoder 1) and the slow paths' hands (low68k's
two pieces, lf68k's and lfe68k's two, millicode's four words as two
pieces, its entry's 4 + 1 lanes).

- W0: the front end's RTL alone in simulation (below): what synthesis
  builds is what the tests run, checked against m68k_ref.  The C++ model
  is no longer kept in step, so the narrowing is RTL only.
- W1 on: dec68k's hand port and decoder to one; each slow source to one
  piece a cycle; MOVEM, the long flows and the MA re-runs through one
  sequencer of at most 4 uops a cycle in place of lf68k's and lfe68k's
  40-wide latches and low68k's one-cycle lowering.

### Status: W0, the front end's RTL alone (2026-12-12)

`make` now builds the synthesis view in Verilator (`FE_RTL_ONLY`; fe.sv
`FE_MODEL` marks the model's regions, `make FE_MODEL=1` the old lockstep
build): no `fe68k_tick`, no model pieces, fetch commands or decode-pc
events, the millicode ROM in its two banks.  Retirement is checked against
m68k_ref as before; what the model told the checker comes from the RTL:
- the stop: the core's (a halt uop is the end; a stop inside an
  instruction whose millicode uops have begun retiring is a stop in a
  routine, which compares memory only);
- an interrupt's entry: the RTL's acknowledge (`fe68k_w0_irq`, the gexit
  retiring that cycle and its level), where the model's uop record was;
- a checkpoint's SR and STOP state at reset (top.cc's, as before).
The test runner skips the model's statistics (`predictor:` expectations)
for such a build (its "M68K FE RTL-ONLY" line).

What only the model did, now RTL (the N8 list's remainder):
- indexed MOVEM, `(d8,An,Xn)` and `(d8,PC,Xn)`, brief and full format:
  lf68k's address setup, lower_idx's uops into x30 (at most 5), the index
  register a reader like An;
- an XSEL opword (MULL / DIVL, the bitfields, ...) with a full-format index
  word: gdec68k sizes its displacements (its one EA is in op[5:0] after the
  extension words; the length ROM never marks these ix), so low68k's
  variant or default routine takes it; a routine entered for one (E1's
  default routine, the uncached and zero-divide re-runs) gets the brief
  npc, as the routine sizes its own words.
Also: the synthesis view's fetch header was packed in 288 bits for 256
(harmless: leading zeros).

Results (the RTL-only build): the directed suite 178 of 179 (fe68k_unit's
failure is older), the nine random batches 216 of 216, and the 8 the benchmarks
windows and Mac 3.0B / 2.75B the same instructions in the same cycles as
n9d (11,067,550 and 4,665,722), none wrong: in these windows the model's
remaining decisions never changed what the RTL did.

### Status: W1, one piece a cycle into one decoder (2026-12-12)

- dec68k: one hand entry a cycle and one decoder (the head entry, up to 4
  core uops); decoder 1 and its PLA row ROM copy are gone, as is the
  dictionary read's second port.
- MOVEM (lf68k), the long-flow engine (lfe68k) and the routine words (E3)
  hand one piece a cycle.
- A take of two pieces -- a routine's entry (4 + 1 lanes), a patch's two
  word pairs, low68k's two -- hands its first and leaves the second in a
  one-entry carry (fe r_cy_*), which goes the next cycle; while it is
  full nothing takes (w_hn, where the model's hand stood).  A restart drops
  it with the raw queue.

Results: the directed suite 178 of 179 (fe68k_unit), the nine random
batches 216 of 216, the 8 benchmark windows none wrong at 0.0-0.3% less IPC than
W0 (bench H 0.5120 -> 0.5102, bench E 0.6463 -> 0.6459); Mac 3.0B none wrong at
1.5% less (11,067,550 -> 10,904,571 in 40M cycles: routine-heavy, the
carry's cycle), 2.75B 0.07% less (4,665,722 -> 4,662,487).

Still wider than the 4-uop rule: low68k lowers both pieces in one cycle
(up to 8 uops), the routine entry builds 5 lanes, and lf68k / lfe68k latch
a whole 40-uop flow.  Those are W2.

### W1's area, honestly (2026-12-12)

The whole design synthesized with the hierarchy kept (`-flatten_hierarchy
none`, out of context): 261,112 LUTs.  The front end 193.0K:
fe's own logic 61.2K (12.3K of it in PLA_ONLY: about 49K is the slow
paths' glue -- millicode, the known registers, the take muxes), low68k
27.9K, lf68k 27.4K, l1i68k 18.0K, fetch68k 15.6K, lfe68k 9.5K, bp68k 8.7K,
the millicode predictor 6.1K, lw68k 6.1K, dec68k 4.7K, trn68k 2.4K, rec68k
1.3K, gdec68k 0.4K (its ROM in block RAM).  The core 49.8K, L1D 11K, L2 5.6K.

### W2a: MOVEM as a sequencer (2026-12-12)

lf68k no longer builds MOVEM's flow as a list (56 slots packed into 40,
then chunked, then two pieces cut from it at a variable index: 27.4K
LUTs).  The flow is a run of segments -- the indexed modes' address
setup, the predecrement base copy, a load or store per mask bit, the two
groups of moves, the base update, the empty mask's nop -- and a cursor
walks it, up to 4 uops a cycle (the segment, its mask bits left, the uop
index).  The chunk ends come from the flow's shape, known at the take:
its length, the start of the last chunk (the longest suffix of at most 8
uops and 6 stores, by arithmetic: only M's uops are stores, and only to
memory) and the first guest write (a direct load's rank, else the first
move or base update), with the greedy chunks' counters carried in the
cursor.  An MA re-run's take writes the flow into the engine's input a
uop a cycle instead.  4,767 LUTs (2,678 FFs, mostly that MA buffer).

The old unit is kept for simulation as lf68k_ref.sv, and every uop the
sequencer hands or fills is checked against its list (op, registers,
immediate, chunk end) and the flow's length.  The directed suite 178 of
179 (fe68k_unit), the nine random batches 216 of 216, the 8 benchmark windows
the same cycles as W1, Mac 3.0B the same and 2.75B within 24 instructions
of 4.66M, none wrong and no check fired.

low68k is not narrowed: its area is the rows it reads in one cycle, not
its lanes (6 rows / 8 lanes 28.2K LUTs, 6 / 4 29.0K, 4 / 8 17.5K), and 4
rows costs bench B 21% (0.508 -> 0.399: its MULx.L / DIVx.L variants are
5-6 rows, about 320K takes a window, which then go to the walker and the
engine) and bench A 2%.  Smaller needs its rows read from a registered ROM
(as dec68k's are), a pipeline stage, not a cap.

### W2b: fe's own glue (2026-12-12)

fe's own 61.2K LUTs, by the signal each LUT drives (W1's checkpoint):
the known registers (r_kf) 19.4K, the core's write port (fe_push: each
lane's cs_fill, which the PLA path needs too) 11.2K, the hand lanes'
decoders (hu) 6.7K, the millicode records (r_mrec_*, r_rh_*) about 10K,
the routine queue (r_rq_*) 4K.  Done:
- The known registers: every take that hands lanes was a chain of
  k_apply (a 64:1 read and a write each) through the 64 x 32 file.  A 68k
  flow's lanes no longer move it (PLA records' never did: the file is for
  the routine decode is in, and every routine's entry clears it); the rare
  entries (a patch, the reset sequence, an interrupt's or an exception's
  routine) clear it; values are kept for x1-x31 and x48 only (millicode's
  bx registers are x1, x5, x20, x22, its compiled code's low registers).
- The carry holds the second piece's lanes, not its slots: they go
  through piece 0's decoders the next cycle, and piece 1's four decoders
  are gone.
- The bpu-indexed tables (r_mrec_*, r_rh_*, r_mrec_vec) had nine write
  ports, eight of them the model's hand lanes, never written without it:
  outside FE_MODEL they have the one, and are LUT RAM.

Whole design 261,112 -> 218,234 LUTs (with W2a; fe's own 61.2K ->
42.6K), 210.5 block RAM tiles.  The directed suite 178 of 179
(fe68k_unit), the nine random batches 216 of 216, the 8 benchmark windows and
Mac 3.0B / 2.75B the same instructions in the same cycles as W2a, none
wrong: no prediction these windows make used what was dropped.

Left in fe's own (42.6K): the known registers' word-group chain (a
millicode word's four lanes, 14K with the file), fe_push 12.7K, the
carry's lanes 2.9K, the routine queue.  The front end's largest blocks are
now low68k 27.9K (its six row reads), l1i68k 18.0K, fetch68k 15.6K,
lfe68k 9.7K.

### W2c: arrays out of flops (2026-12-13)

The W2b checkpoint's flops, grouped by array: several large arrays were
flops not for their reads but for how they were written -- each entry's
write decode, next-state mux and the read mux tree.  Done:
- l1i68k: the tags, valid bits and LRU of a whole-cache one-cycle
  invalidate (every line's tag compared in its cycle).  Each way's
  {valid, tag} is now a 64-entry LUT RAM with one write port, and one
  set-walker (as rv64core l1i_2way.sv's FLUSH_CACHE) clears lines one set
  a cycle: after reset all 64 sets (no hit meanwhile); a CPUSH / CINV of
  the line its one set, of a page or everything all 64 (inv_done: the
  ack); an L2 drop the line's set or its block's 8 (drop_done: the L2
  waits for it -- in m68k mode it was the idle uisa l1i's, which walks
  colours).  No install while it walks: fetch takes the fill's bytes from
  the fill.  The ranks stay flops.  18.0K -> 3.0K LUTs, 7.0K -> 1.2K flops.
- exec.sv's CSRs: all 256 were registers; only the 37 the spec defines
  are now (uisa_csr.vh UISA_CSR_IMPL, generated by uisa's tools/gen.py
  with the write masks and copied by `make uisa-gen`; the others read 0),
  as rv64core builds only its own.  8,192 -> 1,157 flops.
- trn68k: the records' lines, histories and per-slot notes, and the
  jump-return counters, shared a process with the slot-valid bits' reset,
  so Vivado kept them flops.  In their own reset-free processes they are
  LUT RAM (the counters start at 0 from an initial block).  2.4K -> 0.5K
  LUTs, 5.6K -> 128 flops.
- dec68k: the raw queue's uops were written through a per-entry next
  state.  They are four banks, one per slot (as exec.sv's banked issue
  queues): one write at the tail, one read at the decode register's
  entry, ram_style distributed (at 4 deep Vivado otherwise keeps
  registers).  4.4K -> 3.0K LUTs, 4.1K -> 53 flops.

Whole design 218,234 -> 195,993 LUTs, 72,708 -> 49,688 flops, 210.5 block
RAM tiles.  The directed suite 178 of 179 (fe68k_unit), the nine random
batches 216 of 216, the 8 benchmark windows none wrong, 0.1-0.5% more IPC than
W2b (the L1I's drops: the L2 waits less for drop_done); Mac not re-run.

Left of the same kind: fe's routine queue (r_rq_*, 2K flops: two or
three write ports to fold first).  Read in parallel, so flops by design
until the handoff changes: lf68k's r_ul and lfe68k's r_in (the 40-wide
MA handoff), r_kf, fetch68k's block queue.

### W2d: the integer RATs (2026-12-13)

Synthesis moves to the ZU7EV (xczu7ev-ffvc1156-1-e) for now: the design
asked the ZU3EG for about 287 RAMB36 of its 216 (Synth 8-5835), and Vivado
moved the overflow -- the L1D's tags, the L2's state bits, the predictors'
tables -- into LUT RAM.  On the ZU7EV every cache array is block RAM (the
L1D's data UltraRAM) with no attributes: whole design 176.0K LUTs, back end
about 55.6K (L1D 11.0K -> 6.1K, L2 5.6K -> 2.0K).

Against superdupersparc on the same settings (its core_l1d_l1i, the ZU7EV,
flatten none: core 42.1K, its own logic 15.5K) our core's own logic was
17.3K, the difference the integer RATs (4.9K against 2.8K: 64 x 8-bit
against 48 x 7-bit, two more read ports, two more write ports).  Done:
- A folded base update's displaced mapping is srcA's read (bdst is srcA's
  register; an illegal tie no longer carries a base update): two 64:1
  alloc-RAT read ports gone.
- A base update writes A0-A7 only (registers 40-47): the 68k folds always
  did; a uisa pre/post store to another register goes unfolded (uop_wb).
  Both RATs' base-update write ports decode 8 entries, not 64.
Core's own logic 17.3K -> 15.0K (the RATs 4.9K -> 2.9K), whole design
176.0K -> 173.9K.  Directed 178 of 179 (fe68k_unit), random 216 of 216,
the 8 benchmark windows none wrong, the same IPC.

### W2e: low68k's row ROMs in block RAM (2026-12-13)

low68k read its two row tables (rows 4096 x 54, xrows 4096 x 58) through
six consecutive combinational ports, so Vivado built them as LUTs: 17.1K
of low68k's 28.9K.  Six consecutive rows from base fall in eight banks by
address mod 8, one row per bank, so each bank needs one read port.
rowbanks68k.py (called by gen_frows68k.py and gen_xsel68k.py) writes
pla68k_frows_rom.sv and pla68k_xrows_rom.sv: eight registered case ROMs
(rom_style block, only the nonzero rows listed), each bank addressed by
the first row at or after base with its residue, and a rotate by the
registered base[2:0] into q[0..5].  The hex files stay for lw68k.

The read is now registered, so low68k gives rdy when the registered
addresses equal the current base and xrow index; fe takes a lowering,
a walker start and a known/route only with rdy.  A changed base costs one
cycle.  low68k 28.9K -> 10.1K LUTs (each ROM about 570 LUTs + 16 RAMB18),
whole design 173.9K -> 151.3K, block RAM 250 of 312.  Directed 178 of 179
(fe68k_unit), random 216 of 216, the 8 benchmark windows none wrong, IPC 0.04%
to 0.9% lower (bench A the most).

### W2f: two uops a cycle into the core (2026-12-13)

fe's own 43.1K LUTs (w2n, by the signal each drives): fe_push 11.9K,
the known registers (r_kf) 9.0K, the routine queue (r_rq_*) 4.9K, the hand
lanes' decoders 3.2K, the carry 2.1K.  fe_push was four cs_fill copies and
the pack of four lanes into four slots (slot 0 a 4:1 mux of 331-bit uops:
4.8K; slot 3 1.7K).  The core allocates two uops a cycle, so four written
only refill the queue faster; superdupersparc's front end and fe_uisa push
two.  Now:
- dec68k's decode register gives its entry two lanes a cycle: lanes 0..1,
  then (more than two core uops) lanes 2..3 the next cycle, the register
  and its PLA rows held between.  The accept still reserves room for the
  whole entry and takes the next entry only on the last half; an entry
  commits on its last half; an external flush op goes in only on a first
  half (a rewind returns to the entry).
- fe: two cs_fill copies, a two-lane return-stack depth chain, a 2:1
  pack into two slots.
- core.sv: fe_uop[2]; the decode queue banked two ways (tail / tail+1 and
  head / head+1 in different banks), not four.
Whole design 151.3K -> 139.7K LUTs (fe's own 39.6K -> 31.4K, the core's
own 15.1K -> 12.4K, dec68k 3.1K -> 2.4K).  Directed 178 of 179
(fe68k_unit), random 216 of 216, the 8 benchmark windows none wrong, IPC 0.05%
bench D) to 1.1% (bench H) lower; Mac 3.0B 0.30% and 2.75B 0.01% fewer
instructions in the same cycles, none wrong.

### W2g: the known registers' 32 live entries (2026-12-13)

The known registers kept all 64 x 32 bits although only x1-x31 and x48 are
ever known: W2b zeroed the others' writes, but Vivado cannot prove a
register reset to 0 and only written 0 stays 0, so all 2,112 bits stayed
(3,245 flip-flops with replication, about 97 LUTs a register).  The file
now holds 32 entries: x1-x31 at their own index, x48 at 0 (kf_live, kf_i;
x0 is the zero register).  Every read port is 32:1, not 64:1.  fe's own
31.4K -> 23.7K LUTs and 9,319 -> 8,252 flip-flops, whole design 139.7K ->
132.1K.  Directed 178 of 179 (fe68k_unit), random 216 of 216, the 8 the benchmarks
windows and Mac 3.0B / 2.75B the same instructions in the same cycles as
W2f, none wrong.

### W2h: a 4-entry routine queue and 10 known registers (2026-12-13)

Measured with counters on the 8 benchmark windows, Mac 3.0B / 2.75B and the
directed plus interrupt / fault random batches:
- the routine queue (r_rq_*, a record per routine entry, popped as its
  gexit retires) never held more than 3 of its 16 (3 for 1,119 cycles in the
  tests; the benchmarks and Mac never past 2);
- of the 32 known registers only ten are ever read by a consumer (bx's
  target, gfault's vector, the record's exception stack): x1, x3-x7, x11,
  x20, x22 and x48.  x8 is read by bx but never known.
The queue is now 4 entries (RQ_N, LG_RQ).  It had no full guard; now every
routine entry (E1, the uncached and zero-divide routines, the decode /
assist / privilege exceptions, the interrupt) and the drop wait while it is
full (w_rq_full), and Verilator stops on an overflow.  The known-register
file keeps those ten (KF_SET, kf_i maps each to a slot); a write to any
other register leaves nothing known.  The model check (M3) compares the
known mask within KF_SET, and the sum only when the model knows nothing
outside it.  fe's own 23.7K -> 18.0K LUTs, whole design 132.1K ->
126.5K, flip-flops 47.1K -> 44.7K.  Directed 178 of 179 (fe68k_unit), random
216 of 216, the 8 benchmark windows and Mac 3.0B / 2.75B the same instructions
in the same cycles as W2g: nothing a known value fed was lost.

### W3a: the long-flow engine's tables and input (2026-12-13)

Measured: the front end delivers 1.0 uops a cycle on the benchmarks and 0.82 on Mac
(the raw queue full a quarter of the cycles), and lf68k + lfe68k make 0.19%
(the benchmarks) and 0.98% (Mac) of the uops.  Inside lfe68k (9.6K LUTs) the area was
two tables and the input, not the machine:
- r_fr / r_fw, each register's first reader and writer (64 x 8 bits, three
  writes a cycle in S_CH_STAT): 5.4K LUTs.  Only x32-x49 are ever looked up
  (the rename pass's guest register, the cut's guest / PC / SR write or
  write-back base), so the tables keep those 18; Verilator stops on a
  lookup outside them.  (Writing them one field a cycle into LUT RAM instead
  cost bench B 4.5%: its stats pass is hot.)
- r_in, the 40-uop input latched at start (2.3K flip-flops) and fe's
  40-wide mux into it (3.6K LUTs), though the copy pass (S_SPLIT) reads it
  one uop a cycle.  The engine now reads its input in place (in_ra / in_u,
  while in_busy): lf68k's MA flow from its LUT RAM (ul_ra / ul_rd: r_ul was
  2.3K flip-flops behind a 40-entry output), the walker's lanes (no walk
  starts while in_busy), or the routine word latched in fe (r_es_w).
lfe68k 9.6K -> 5.1K LUTs, whole design 126.5K -> 121.2K, flip-flops 44.7K
-> 39.2K.  Directed 178 of 179 (fe68k_unit), random 216 of 216, the 8 the benchmarks
windows and Mac 3.0B / 2.75B the same instructions in the same cycles as
W2h.

## T: the two-path front end (plan, 2026-12-14)

At 0.5-1 uops a cycle the front end is sized for more than it delivers:
after W3a it is 71K of the 121K LUTs, and most of that is queuing and
engines the instruction mix barely uses (lf68k + lfe68k make 0.19% of
the benchmarks' uops, 0.98% of Mac's).  The target is two buffers, two decode paths
and one signal between the front end and the core.

```
 IC + BPU --> 22-byte window --> gdec68k --> detected instruction
                                                  |
                         +------------------------+----------------+
                         | PLA path                                | millicode path
                         v                                         v
                  decode PLA (<= 4 uops)              millicode ROMs + sequencer
                         |                                (sequencer FSM)
                         +------------------> mux <--------------+
                                               |
                                               v
                                    backend (be_dq)  -- credits --> back to the front
```

### The pieces

- **Window.**  fetch68k's 4-block queue (4 x 543 bits) and its view muxes
  (view_q / view_spec / view_qn, ~8.8K LUTs) become a 22-byte window (the
  longest 68k instruction) shifted in from the L1I, with enough fetch-ahead
  to cover the L1I's latency.  fetch68k + align68k are 17.5K LUTs today.
- **Detected instruction.**  gdec68k already decodes the window's head in
  one ROM lookup (391 LUTs + ~17.5 BRAM): length, route (PLA / long flow /
  millicode / stop), branch class, millicode entry, known.  The detected
  instruction is that answer with its bytes, pc and prediction.  It goes
  down exactly one of two paths.
- **PLA path.**  dec68k's PLA ROM and the hu[] uop builders: one detected
  instruction, at most 4 core uops (the 4-uop rule), all or nothing.
- **Millicode path.**  Everything that is not a PLA record: today's
  millicode routines, and (new) everything low68k, lf68k (MOVEM) and lfe68k
  (the long flows) lower now.  One sequencer runs one routine at a time,
  emitting uops into the mux; the next detected instruction waits while it
  runs, which keeps program order without the mux knowing anything.
- **Credits.**  The core returns a registered credit count as be_dq frees;
  the front end keeps the counter (less each push, plus each return).
  Nothing from the core's same cycle reaches the front end's accept.
  - PLA: an instruction goes only with credits >= its uop count; its credits
    are reserved up front, so a 3-4 uop instruction drains over two cycles
    (W2f: the core takes two a cycle) without stalling half way.  No PLA
    instruction is ever partly in the core.
  - Millicode: one credit per uop; the sequencer pauses on zero.  A routine
    has no bound on its length, so it cannot reserve up front, and need not.
  dec68k's accept already reads only flops (clen and be_dq_free less this
  cycle's writes); credits make that a returned count instead of a level.

### What goes away

| Today | Size | In T |
|---|---|---|
| fetch68k block queue + view | 4 x 543 bits, ~17.5K LUTs | 22-byte window |
| dec68k raw queue | 4 entries | gone: a PLA instruction issues from the window on credits |
| fe routine queue | 4 entries | gone: one routine at a time |
| low68k | 10.1K LUTs | gone: its instructions are millicode (for now) |
| lf68k `r_ul` and lanes | 40 uops, 4.4K LUTs | gone: MOVEM is millicode |
| lfe68k `r_w` and tables | 192 uops, 5.1K LUTs | gone: the long flows are millicode |
| lw68k `r_u` | 16 uops | the sequencer's output register (~2 uops) |
| be_dq | | stays: the one real queue, sized for the credit round trip |

The shape is rv64core's: fetch buffer, decode, allocation queue with a free
count.

### Steps

1. **Measure first** (done: T1 below).  low68k's instructions are compiled
   code's everyday forms, not rare ones; millicode for all of them would
   cost up to 30%.
2. **low68k -> PLA records, the rest -> millicode** (T1's list 1-4: brief
   index words, calls and jumps, XSEL, full-format without indirection;
   routines for what is left); gdec68k's pla bit grows to match; low68k
   removed.  Tests and the benchmarks / Mac IPC against W3a.
3. **MOVEM and the long flows -> millicode.**  lf68k and lfe68k removed (and
   fe's glue into them: the es mux, r_es_w, the walker's in_busy hold).
4. **Credits.**  The core's return count and the front end's counter in
   place of be_dq_free; dec68k's raw queue and the routine queue removed.
   Check the loss of dec68k's 4 entries does not expose L1I misses or
   redirects it hid (the same IPC runs).
5. **The window.**  fetch68k's block queue and view replaced by the 22-byte
   window feeding gdec68k directly.
Each step keeps directed / random clean and reports LUTs (whole, fe)
and IPC against the step before it.

### T1: what low68k takes, and what millicode would cost it (2026-12-14)

Measured (a sim-only block in fe.sv, since removed; binaries
ooo_core.t1b): every take's kind, the cycles from it to the next take
(occupancy), to its first uop pushed (latency), and its uops; and each
low68k take's opword.  The 8 benchmark windows (15M cycles) and Mac 3.0B /
2.75B (40M).

| window | low68k share of insns | first uop: low68k | first uop: millicode | bound |
|---|---|---|---|---|
| bench A | 21.0% | 0.78 | 3.28 | +29.6% |
| bench B | 8.7% | 1.05 | 3.88 | +12.5% |
| bench C | 5.8% | 0.84 | 3.25 | +8.7% |
| bench D | 2.8% | 0.93 | 3.36 | +4.8% |
| bench E | 2.3% | 1.12 | 3.46 | +3.9% |
| bench F | 11.3% | 0.80 | 3.38 | +18.1% |
| bench G | 7.1% | 0.99 | 3.30 | +9.8% |
| bench H | 6.5% | 0.87 | 3.50 | +8.8% |
| Mac 3.0B | 7.1% | 0.80 | 5.07 | +8.8% |
| Mac 2.75B | 6.0% | 1.24 | 4.18 | +3.1% |

"First uop" is cycles from the take to its first uop pushed; millicode's
is today's routine entries (E1).  "Bound" is low68k's takes times the
difference, over the window's cycles: the added cycles if none of it
overlapped (the raw queue is full about a quarter of the cycles, so some
would hide).  low68k's lowerings are short: 1-4 uops for 98% of the benchmarks'
takes (2: 28%, 3: 57%, 4: 10%); Mac's 87% (12% are 5-7).

What low68k takes is not rare forms but compiled code's everyday ones:
- the benchmarks (5.8M takes): an indexed EA (d8,An,Xn) 64% (`move.l (a0,d0.w),d0`,
  `movea.l`, `lea`, `add.l`, `tst.b`; bench A is 92% of these, a fifth of its
  full-format index words), calls 23% (`jsr abs.l` 10.7%, `jsr (An)` 9%,
  `jsr d16(pc)`), XSEL variants 13% (`mulu.l`, `bfextu`, `bfins`, `bftst`).
- Mac (1.25M takes): calls and jumps 73% (`jsr d16(pc)` 43%, `jmp abs.l`
  10%, `bsr` 10%, `jsr (a0,d0.w)` 6%), `dbcc` 7%, `cmpm.l` 3%, indexed
  moves / `lea` the rest.
None has a routine (no millicode entry).

So low68k -> millicode as planned would cost up to ~30% on bench A and 12-18%
on bench B / bench F.  Decision (2026-12-14): these fit the 4-uop rule, so
they become **PLA records**, and only the remainder goes to millicode.

Why they are not PLA records today: pla_shape (fe68k.cc) takes a flow
whose lowering is at most an opcode rename (pla_cov 0 / 1), not an XSEL
opword, one ICQ instruction, at most 10 bytes and 4 core uops.  low68k's
are the rest:
- pla_cov 4 / 5, an index word: lower_idx expands the flow's `idx` from the
  extension word (Xn, .W / .L, the scale; d8; a full-format word's bd / od,
  memory indirection);
- pla_cov 2 / 3, the guest-pc ops: gpushr becomes `addi x31, x0, pc + b ;
  st.32.pre.gd`, `gjr x0, b` the direct `jal x0, b - pc`, a gpcaddi + gjr the
  folded `jal` (the immediates are pc-relative, the uop count changes);
- XSEL, an opword whose extension word picks the flow (`mulu.l` / `divu.l`,
  the bitfields).

Split of low68k's takes by what would make them PLA records, and the
bound (as above) if only the rest went to millicode:

| window | brief idx / calls (<= 4 uops) | full-format idx | XSEL | > 4 uops | rest -> mc | rest + full -> mc |
|---|---|---|---|---|---|---|
| bench A | 77.2% | 21.5% | 0.6% | 0.7% | +0.4% | +6.7% |
| bench B | 45.2% | 6.9% | 47.9% | 0.0% | +6.0% | +6.9% |
| bench C | 67.3% | 31.8% | 0.9% | 0.0% | +0.1% | +2.8% |
| bench D | 63.3% | 34.0% | 2.7% | 0.0% | +0.1% | +1.8% |
| bench E | 99.3% | 0.0% | 0.6% | 0.0% | 0.0% | 0.0% |
| bench F | 31.7% | 35.2% | 33.1% | 0.0% | +6.0% | +12.4% |
| bench G | 99.6% | 0.0% | 0.4% | 0.0% | 0.0% | 0.0% |
| bench H | 97.7% | 1.7% | 0.6% | 0.0% | +0.1% | +0.2% |
| Mac 3.0B | 77.6% | 0.0% | 0.0% | 22.3% | +2.0% | +2.0% |
| Mac 2.75B | 74.6% | 4.7% | 5.2% | 15.4% | +0.6% | +0.8% |

("rest" is XSEL and > 4 uops.)  the benchmarks' XSEL takes are `mulu.l` 45%,
`bfextu` 31%, `bfins` 13%, `bftst` 9%.  Mac's over 4 uops: `jsr (a0,d0.w)`
and `move.l (a0,d0.w),d16(a7)` with a full-format word (51%), `dbne` /
`dbeq` (33%), `cmpm.l (a1)+,(a0)+` (13%).

So the PLA takes, in order of what they are worth:
1. **Brief index words.**  The row keeps the `idx` as a row kind the fill
   expands from the extension word: Xn into the register field (as
   G_XREG), the scale into the op (add / sh1add / sh2add / sh3add), a .W
   index a `sext16` row before it (a PC base: the constant `pc + b`).  The
   uop count depends on bit 11 (.W / .L): either the length ROM reports
   it, or a .L index takes a filler uop so clen is the opword's alone.
2. **Calls and jumps.**  The generator writes the lowered form into the
   rows (gpushr as its two uops, the folded `jal`), and the fill gains the
   pc-relative immediates (`pc + b`, `b - pc`).  `jsr abs.l` is 10.7% of
   the benchmarks' low68k takes, `jsr d16(pc)` 43% of Mac's.
3. **XSEL, as a second-level PLA lookup** (the opword and the extension
   word's selecting bits): bench B and bench F's +6% each.
4. **Full-format index words without memory indirection**: as brief, with
   bd added (an immediate the fill already resolves; gdec68k sizes the
   words).  bench A's +6.3%, bench F's +6.4%, bench C's +2.7%.  The memory-indirect
   ones (a load in the middle) stay millicode.
Millicode keeps: over 4 uops (`dbcc`, `cmpm.l`, memory-indirect full-format
words), and anything the PLA rows cannot express.  Bound after 1-4: Mac
+0.6-2.0%, the benchmarks ~0.

### T2a: brief index words as PLA records (2026-12-14)

(Replaced 2026-12-31: see "Status: one-uop indexes".)

An opword whose flow has an `idx` (an (d8,An,Xn) EA) is now a PLA record
when its index word is brief, its base a register (not the PC), and
nothing else of its flow is lowered beyond a rename:
- fe68k.cc `pla_idx_shape` (pla_probe_at, for pla_cov 4): walks the
  flow's uops against low68k's lowering (lower_idx: a .W index `sext16 rd,
  Xn ; shNadd rd, rs1, rd`, a .L one `shNadd rd, rs1, Xn`), the rest
  unchanged; at most 4 core uops counting an idx as two.  gen_ild68k's pla
  bit no longer excludes the indexed opwords (it probes brief words);
  gdec68k's out_pla is already clear for a full-format one, which stays
  low68k's.  PLA records 35,980 -> 38,660 opwords.
- gen_cf: an idx field row becomes two core rows (pla_crow_t xk 1 / 2),
  probed as `sext16 rd, rs1` and `add rd, rs1, rd`; the map's clen counts
  them.  Templates with idx rows are laid out after the others and share
  only a prefix of another such template (gen_frows68k's field row k at
  core base + k).  3,671 -> 3,915 core rows (of 4,096), 724 -> 736
  distinct; the row is 539 bits (411 in synthesis).
- pla_cfill (pla68k_cf.vh), from the index word at the row's ioff
  (pla_xword): xk 1 is `sext16 rd, Xn` (Xn in srcA), or for .L the whole
  `shNadd rd, rs1, Xn` (Xn in srcB); xk 2 is `shNadd rd, rs1, rd`, or for
  .L a nop.  dec68k skips that nop row (t_xskip / t_rk: the lanes past it
  read the next row, so the entry is clen - 1 lanes; the accept reserved
  clen), so a .L indexed load is 2 core uops in one decode cycle, as
  low68k's was.  (A first version kept clen fixed with a `.L` copy before
  the shNadd: bench A -3.9%, bench G -2.1% -- the extra dependent ALU op on the
  load's address.  The nop alone, still two decode cycles: bench A -0.6%,
  bench H -1.0%.)
- dec68k's field-lane check (pla_lane) builds the idx rows' real field
  uops, so the Verilator check that every PLA lane is uisa_uop's core uop
  covers them.

Directed 178 of 179 (fe68k_unit), random 216 of 216.  The benchmarks against W3a:
bench A 0.4002 -> 0.4031 (+0.7%), bench C +0.15%, bench G / bench H +0.1%, the rest
+0.0%.  Mac 3.0B / 2.75B the same IPC to six digits (their brief
register-base indexed instructions are few: Mac's low68k takes are calls,
PC-relative and full-format index words).  (ooo_core.t2c)

### T2b: calls and jumps as PLA records (2026-12-14)

The guest-pc ops' lowering (fe68k_scope.hh lower) is now done by the PLA's
core rows, so JSR / BSR / JMP in every mode of at most 4 core uops are PLA
records (PLA records 38,660 -> 39,270 opwords):
- fe68k.cc `pla_low_shape` (replacing T2a's pla_idx_shape, for pla_cov
  2-4) runs lower()'s fold / drop analysis and walks the flow against
  lowering: `gpcaddi rd, b` -> `addi rd, x0, pc + b`, or nothing when a gjr
  folds it and nothing else reads its temp; `gpushr` -> `addi x31, x0, pc +
  b ; st.32.pre.gd x31, -4(a7)`; a folding `gjr` (its own immediate 0) ->
  `jal x0, b1`; `gjr x0, b` -> `jal x0, b - pc`; idx as T2a.
- gen_cf makes the same transforms on each template's field rows (304
  templates), with pla_crow_t `ipc`: 1 the fill adds the pc to the
  immediate, 2 subtracts it.  An ipc row is probed with an imm.L from the
  extension words, so its immediate's routes are found whatever its own
  immediate; the core row keeps the real field row.  A dropped gpcaddi can
  leave fewer core rows than field rows: the template is padded with unread
  rows (gen_frows68k's field row k at core base + k).  3,945 core rows of
  4,096, 739 distinct, 541 bits (413 in synthesis).
- dec68k's field-lane check takes the row's last flag from its place (as
  pla_cfill's plast), not from counting field steps, which a gpushr's two
  rows and a dropped gpcaddi put out of step.

Directed 178 of 179 (fe68k_unit), random 216 of 216.  The benchmarks against T2a:
+0.0-0.04% (bench A 0.4032, bench C 0.5293, bench G 0.5745, bench H 0.5070).  Mac 3.0B
0.27155 -> 0.27188 (+0.12%), 2.75B 0.116562 -> 0.116565.  (ooo_core.t2d)
As expected: low68k lowered these in one cycle too, so T2's gain is not
IPC but what it lets go -- low68k now takes only full-format and PC-base
index words, XSEL, and flows over 4 uops (T1's list 3-4 and the rest).

### T3: XSEL variants as PLA records, a second-level lookup (2026-12-14)

(MULx.L was not taken until 2027-01-01: see "Status: MULx.L on the fast path".)

MULx.L, DIVx.L and the eight bitfield instructions are PLA records when
their extension word picks a variant of at most 4 core uops.  The variant,
the instruction's class and its EA fix the flow, up to the registers the
opword and the extension word name.  So a second PLA map is indexed by a key
made from the opword and the first extension word, read beside the opword
map:
- `pla68k_xkey.vh` pla_xkey: {cls, ea, xv}, 11 bits.  cls is a bitfield's
  type (opword 10:8), 8 MULx.L, 9 DIVx.L.  ea is the mode, or 7 + the
  register for mode 7.  xv is the variant, low68k's t_xv: a bitfield with
  an immediate offset and width by the bytes it touches, MULx.L ext 11:10,
  DIVx.L ext 11:10 plus Dr = Dq.
- gen_xpla68k.py (pla-gen, after gen_pla68k): for every key, the variants
  of its opwords as one template of field rows.  G_XREG / G_XREG2 (60 / 61)
  become register selects 5 / 6, checked against the table for every
  opword: 267 keys, 210 templates, 870 field rows.
- gen_cf probes them like the opwords' templates (cf_probe through
  pla_xsub).  It keeps a key when its core rows are at most 4 and no idx
  row writes its own base: 140 keys.  A PC-indexed EA (`idx t, t, Xn`)
  would lose the base to the .W sext16 row, which is T2a's exclusion; the
  first build missed this and a misaligned/faulting random seed caught it
  (`bfextu (d8,pc,a0.w)`'s fault-frame address).  The rest are DIVx.L with
  a remainder, MULx.L 64-bit, and bitfields on memory that store or touch 3
  bytes.  The templates go after the opwords' templates, anywhere a run of
  rows matches: 3,945 -> 4,183 core rows, 739 -> 806 distinct (the 10-bit
  dictionary holds 1,024).
- The core-row address is 13 bits on the decode side only (fe_seq.vh
  PLA_CROW_A: pla_rec_t base, pla68k_crix, now 8,192 x 40 bits).  An
  opword's template stays below 4096 (pla_map_t base, low68k's field rows
  at core addresses); an XSEL template may be above.  gen_cf writes
  pla68k_xmap.hex (2,048 x {v, clen, len, base[12:0]}).
- gdec68k reads the key map at the edge it reads the opword map (the key
  from the input window's opword and first extension word).  On a hit for
  an inc opword with brief words only, the instruction is known, a PLA
  record, route PLA, class 0, at the length ROM's length (out_xpla,
  out_xmap).  fe's take record (w_dt_map / w_dt_rec) takes its base,
  len and clen from the key map.  Nothing else changes: w_h2_take is the
  take, and low68k's own XSEL path sees out_pla and stands aside.
- The fill: pla_xsub (pla68k_cf.vh) resolves selects 5 / 6 from the first
  extension word (pla_cfill, dec68k's lane check, cf_probe).  pla_resolve
  (pla68k_imm.vh) gains the bitfield immediate kinds (bfb, bfm1-4, bfr,
  bfi) and ik bit 6's byte offset, low68k_fn.vh resolve_at's.

Directed 178 of 179 (fe68k_unit), random 216 of 216, plus 72 more
misaligned / faulting / cf seeds clean.  The benchmarks against T2b: bench F 0.55970 ->
0.56014 (+0.08%), the rest the same to five digits (bench B 0.50591).  Mac
the same to six digits.  (ooo_core.t3b)  As with T2, the IPC is low68k's
already: its XSEL variants took one cycle too.  Not measured: how many
XSEL instructions take the new path (the RTL-only runs print no take
counts).  low68k now takes full-format and PC-base index words, XSEL
variants over 4 core uops (or with a PC index), and flows over 4 uops.

### T4: full-format index words as PLA records (2026-12-14)

(Replaced 2026-12-31: see "Status: one-uop indexes".)

A full-format index word with a .L index, no memory indirection and the
index not suppressed (I/IS 000, IS 0) is a PLA record when it is the
instruction's one indexed EA and its last extension words:
- Each opword template with one idx row has a **full variant** at its core
  base + 4096 (gen_cf: 74 variants, every one of the 2,680 PLA opwords with
  one indexed EA; checked against gdec68k's condition).  It is the brief
  template with the idx's second row (a .L index's nop) replaced by xk 3,
  `addi rd, rd, bd` (pla68k_cf.vh), so it has the brief template's rows: the
  same clen, no new map, no table for gdec68k.  The opwords' templates are
  laid out first (below 4,096), the variants at their places, the XSEL
  templates in the free rows between: 7,966 core rows of 8,192, 865
  distinct.
- The rows do what lower_idx does (fe68k_scope.hh, unchanged; low68k's and
  lw68k's alike): a register base `shNadd rd, rs1, Xn ; addi rd, rd, bd`,
  the addi a nop when bd is 0; a suppressed base (BS, lower_idx's constant
  0) `slli rd, Xn, scale ; addi rd, rd, bd`, or `addi rd, Xn, bd` for scale
  1 (the slli row a nop).  dec68k skips the one nop row as T2a's
  (pla_xnop), so a full-format indexed load is the same 2-3 lanes as
  low68k's lowering.
- bd is read by the fill from the words after the index word (pla_xbd).
  pla_resolve's d8 kinds are 0 (and for (d8,PC,Xn) the word's offset) when
  the word is full-format, as Machine::imm's: a full word's low byte is no
  displacement.  The first build missed this (the load added the word's
  flag bits; the directed idx_full test caught it).
- gdec68k out_fpla: a PLA opword with the ix bit, exactly one indexed EA,
  its word full-format with a .L index and I/IS 000, IS 0, at the last brief
  word's place (nothing after its displacements moves: rec.w and the rows'
  ioffs stay the brief ones), the instruction at most 10 bytes.  fe's
  take record sets the base's bit 12.  fe68k.cc pla_low_shape accepts the
  same (H1).

Rejected on the way: a .W index's full variant would be 5 core uops for a
load (sext16, shNadd, addi, the load, flags), over the 4-uop rule, so .W
full words stay low68k's.  A first version made the lowering regular (a
suppressed base as x0 in the shNadd, the addi always) to need no skip; it
cost bench A -0.43% and bench C -0.21% with the PLA take off, the extra uops, so the
PLA follows lower_idx instead.

Measured (a sim-only counter, since removed): the full-format PLA takes in
15M cycles -- bench A 324K, bench F 372K, bench C 172K, bench D 101K, bench B 45K,
bench H 8K.  low68k's full-format takes left: bench A 86K (most have no PLA
opword, e.g. a PC base, or are over 10 bytes), bench C 1.8K (IS 1), the rest
under 0.5K.  Mac takes almost none: its full words are .W indexes (117K in
3.0B) or memory-indirect.

Directed 178 of 179 (fe68k_unit), random 216 of 216.  The benchmarks against T3: bench A
0.40319 -> 0.40362 (+0.11%), bench C 0.52926 -> 0.52966 (+0.08%), bench F
0.56014 -> 0.56038 (+0.04%), the rest the same to five digits.  Mac the
same to six digits.  (ooo_core.t4c; t4d is the same without the counter.)
low68k now takes PC-base index words, .W and memory-indirect full-format
words, XSEL variants over 4 core uops, and flows over 4 uops.

Synthesized (ZU7EV, out of context, flatten none), T2a-T4 together
against W3a: whole design 121,206 -> 121,724 LUTs (+0.4%), flip-flops
39,236 -> 39,208, block RAM 250 -> 256.5 tiles of 312 (RAMB36 224 -> 230,
RAMB18 52 -> 53).  dec68k 2,426 -> 3,337 LUTs (the field-lane selects and
the generalized skip) and 13 -> 18 RAMB36 (the core-row ROM at 8,192 rows);
gdec68k 391 -> 464; fe's own logic 16.5K -> 15.8K.  low68k is unchanged
at 10.1K: it takes fewer instructions but none of its logic is gone yet.
Same 36 critical warnings as W3a (the core's FP retire ports tied off).

### SMALL_CONFIG: the area-diet configuration (2026-12-15)

Until the work turns back to performance, area is measured on a small
configuration: `make SMALL_CONFIG=1` (Verilator), `sv2v -D=SMALL_CONFIG` and
`synth_design -verilog_define SMALL_CONFIG` (Vivado, for the files it reads
natively).  machine.vh's SMALL_CONFIG shrinks the caches: L1D 64 KB -> 4 KB
(256 sets, inside a page, so no colours), L2 512 KB -> 16 KB (1,024 lines,
direct-mapped), and the uisa core's own L1I (unused in m68k mode, but still
built) 2 x 32 KB -> 2 x 4 KB.  The 68k L1I (l1i68k, 4 KB) is unchanged.
Without the define the sizes are the performance configuration, and a size
passed on its own (LG_L1D_NUM_SETS etc.) still wins.

It is not TINY_CORE: TINY_CORE's 4 LSU slots are below the front end's flow
cut (fe68k_scope.hh FE68K_FLOW_STORES), and with it 52 directed tests and
every random one stop on core.sv's FLOW STORES check.  Front-end and core
area knobs can join SMALL_CONFIG later.

Synthesized (smz7, as T4): whole design 121,724 -> 120,114 LUTs, block RAM
256.5 -> 118.5 tiles (the L2 138 -> 5 RAMB36, the L1D's 4 UltraRAMs gone),
flip-flops 39,208 -> 39,081.  It fits the ZU3EG's 216 block RAM tiles; the
front end's 75 RAMB36 and 45 RAMB18 are now most of it.  The caches' LUTs
are their control, so the LUTs barely move: the front end is 69.6K of the
120.1K.  Directed 178 of 179 (fe68k_unit), random 216 of 216.  The benchmarks drops
with the caches (bench A 0.40362 -> 0.24791, bench C 0.52966 -> 0.36274, bench E 0.64170
-> 0.42986): compare SMALL_CONFIG runs with each other (ooo_core.t4sm).

### RTR as a PLA flow, and an overnight boot campaign (2026-12-19)

**The campaign** (main 29152dd, RTL-only, lockstep against m68k_ref, one
run at a time):

| Run | Checked | IPC | Reached | Stop |
|---|---|---|---|---|
| Debian from reset (5 h) | 1.07B | 0.446 | initramfs, `Starting systemd-udevd` | the time limit |
| Mac OS 2.75B (System start) | 18.66M | 0.069 | reference 2,768,662,595 | **RTR at 0x4abea: illegal instruction** |
| Mac OS 50.3M (ROM) | 100.7M+ | 0.155 | the ROM's SCSI Manager | the time limit |
| Mac OS 2.45B (SCSI scan) | 50.3M+ | 0.120 | the ROM's SCSI scan | the time limit |

No mismatch in any run.  The one stop was a coverage gap: RTR had neither
a PLA flow nor a millicode routine (it was still on uisa's millicode list,
which RTD left on 2026-11-29).

**RTR** (uisa `spec/flows.yaml`, next to RTD): `ld.16u.gd x28, 0(a7);
ld.32.gd T, 2(a7); addi a7, a7, 6; wrccr x28; gjr T, 0`.  CCR takes X N Z
V C from the stacked word's low byte, and the system byte is ignored, so
RTR is unprivileged.  Both loads come before a7 changes, so a fault in
either restarts cleanly.  The gjr's target is loaded from a7, so the RAS
predicts it like RTS.  Five uops: one template of 5 rows (62,004 PLA
opwords); `make pla-gen` regenerated the tables (on unchanged main, pla-gen
reproduces the committed tables byte for byte).

**Tests.** `rtr`: RTR with every CCR value (X included) and a system byte
of 0xa7 in the stacked word; the RAS holds two returns; `ret_mis` 0.
`jsr_full_bs`: JSR memory indirect with the base suppressed and no bd,
`([,d1.w*4])` (the Mac ROM's interrupt dispatch), with an od, and
post-indexed.  Mutant: the flow without `wrccr`: `rtr` fails, `CCR (X N Z
V C) does not match : rtl a reference 1f`.  Directed and random 179 of 180
(`fe68k_unit`, as before).  The Mac OS window from a q800sim checkpoint at
2,768,600,000 (about 62K instructions before the RTR) runs clean to its
30M-cycle limit, past it.

**A frozen binary is not self-contained.**  The Makefile compiles the
absolute paths of the build tree's ROM images into `ooo_core` (`PLA_MAP_HEX`
and the others, read by `$readmemh` at start-up), while some tables are
compiled in (`pla68k_frows_rom.sv`).  After `pla-gen` and a rebuild of the
tree, an older binary reads the new images against its old compiled
tables: run on the new images, the campaign's binary failed `jsr_full` and
stopped on a `jsr ([,d2.w*4])` in the Mac ROM, neither of them real.  To
re-run an old binary, rebuild its tree at its commit first.

### ABCD / SBCD / NBCD as PLA flows (2026-12-19)

The Mac OS window from 2.75B on the RTR binary stopped 28.3M instructions
in (reference 2,778,294,988) on `abcd.b d5,d5` at pc 0x879e20: the BCD
instructions were on uisa's millicode list with no routine.  uisa already
had the guest ops (`abcd` / `sbcd` / `nbcd`, fn 20-22, byte, X in, Z only
cleared); their semantics match the reference's `bcd_add` / `bcd_sub` on
every operand pair, X and Z (N from bit 7, V 0; checked exhaustively in
Python against q800sim's code).

**The flows** (uisa `spec/flows.yaml`): ABCD and SBCD on ADDX's `alu`
template, NBCD on NEGX's `unary`; off the millicode list.  `tools/flows.py`
gives ABCD / SBCD ADDX's operand rule (Ry the source, Rx the destination):
without it they fell to the `Dn,<ea>` rule of AND / OR and `ABCD
-(A1),-(A0)` became `abcd d0,-(a1)`.  306 opwords move from millicode to
the PLA (62,310 PLA opwords): ABCD 128, SBCD 128, NBCD 50.  The memory
forms are 6 uops (ADDX's shape: Ry's decrement and load, Rx's, the op,
the store; a7 steps by 2 for a byte).

**Tests.** `bcd`: 100 xorshift rounds of all three on registers with a
random X and Z (invalid digits included), an 8-byte BCD add and subtract
through `-(Ay),-(Ax)` with Z set first, the `-(A7)` forms, and NBCD on
Dn, (An), (An)+, -(An), d16(An), abs.L.  Mutant: ABCD's flow on `addx`:
`bcd` fails at the first `abcd.b d1, d0`.  Directed and random 181 of 182
(`fe68k_unit`, as before).  The Mac OS window from a q800sim checkpoint at
2,778,200,000 runs clean past the ABCD to its 60M-cycle limit (12.1M
instructions, reference 2,790,342,589).

### Timing: where to cut the front end (plan, 2026-12-20)

**Measured.** main 72a142c, the performance configuration, synthesized,
placed and routed out of context against a 10 ns clock on
xczu7ev-ffvc1156-2-e (the F2's VU47P is not
installed there; same UltraScale+ fabric and speed grade): 121.0K LUTs,
38.2K flip-flops, 254.5 block RAM tiles, 4 UltraRAMs.  The worst path is
38.5 ns (about 26 MHz), 138 logic levels.  The worst endpoint in each block:

| Block | Worst path | Through |
|---|---|---|
| front end, to the predictor's read address | 38.5 ns | the decode window loop, then fetch68k's next lookup |
| front end, to the next window (`r_al_win`) | 34.2 ns, 116 levels | the decode window loop alone |
| back end (`exec`) | 20.1 ns, 30 levels | `int_uop` -> integer PRF -> the memory scheduler's `r_mem_sched_blk_st` |
| D-cache | 16.3 ns, 21 levels | `r_req2` -> dirty / ATC -> `r_core_mem_rsp` |
| L2 | 14.0 ns, 18 levels | data RAM -> `r_wr_data` |

**The loop.**  The backward signals are few, and most of the take's
conditions are already registered credits (`w_occ_free`, `w_hn`,
`r_h2_own`, the busy and armed flags).  The 34 ns is one loop, one
instruction a cycle:

    r_al_win (+ the opword ROMs' registered answers)
      -> gdec68k: length, known, PLA, route (the XSEL key, full-format
         index words' displacements, the row walker's rdy / ok)     ~23 ns
      -> the take (w_h2_take / w_stake / ...)
      -> fetch68k stage A: the pop and the verify stage's resteer
      -> n_dpc (rec68k's end or predicted target)
      -> align68k over the popped queue -> w_al_win
      -> cmap68k's L1 LUT ROM -> the L2 block RAM's address        ~11 ns
    and, for the 38.5 ns path, on into fetch68k stage B's next lookup
    (nlk_start / nlk_ghr -> the BTB, PHT and indirect tables' read
    addresses), about 4 ns more.

The take is decided from decode's own output (known, PLA, route, length,
the walker's answer): the pattern "The 4-uop decode"'s timing lesson
(FE68K_RTL.md) says to avoid, now one stage earlier.

**Cut 1: fetch takes the pop a cycle late.**  fetch68k applies decode's
pop and resteer (`dt_*`) from flops, as it already does the verify
stage's (R3b `vf_*`).  The aligner no longer waits for the pop: it skips
the queue's blocks that end at or before the decode pc (one compare per
block, from the registered queue).  A block's slot comes back a cycle
later (4 blocks, 64 bytes ahead), and a decode resteer reaches fetch a
cycle later.  This takes fetch68k's lookup (about 4 ns) and the pop out of
the loop and leaves the predictor's addresses fed from fetch's own flops.

**Cut 2: a registered detected instruction.**  The ideal front end's
"detected instruction" (fe68k-ideal-fe: the window, then detect, then PLA
or millicode) becomes a register, or a 2-entry queue, between two stages:
- **Detect (the only loop):** window -> length -> next decode pc -> align
  -> the next window and the opword ROMs' addresses.  It advances on its
  own length and a registered credit (room in the detected queue), never
  on a take.  A predicted-taken branch's next pc is the block's own
  prediction (`blk_t` taken / target, from fetch), not rec68k's.
- **Classify and take (feed-forward):** known, PLA, route, the XSEL map,
  full-format variants, the verify stage (rec68k), and the takes into the
  PLA decode, the walker, the long-flow engine and millicode, all from the
  registered record.  Its corrections (a resteer, a wrong length guess)
  go back as registered restarts of detect, like R3b's.
- **Rare lengths leave the loop.**  The loop uses the length ROM's length
  with brief-format words only.  An opword the ROM marks as not fixed
  (XSEL with `inc`, an indexed EA's index word, full-format words) stops
  detect for a cycle or two while a sizer works from a registered copy of
  the window (gdec68k's full-format logic, moved).  N8's counts put these
  at a handful per window.
- The rare next-pc sources (millicode exits, exception and interrupt
  entries, the MA re-runs: `n_dpc`'s other arms) go through a register,
  costing a cycle each.

**Then the back end.**  With the front end cut, the back end's 20 ns path,
through the integer register file into the memory scheduler's
blocking-store bits, sets the clock.  It ends at the age-matrix logic
72a142c changed; it is the first back-end target.  Rough goal: 50 MHz or
better first, on the core's own clock (an MMCM on the F2), not the 250 MHz
`clk_main_a0`.

**Cost to measure, not assume.**  One more cycle between fetch and the core
on every mispredict and restart, a decode resteer a cycle later, and a
cycle or two on rare lengths.  Measure IPC on the the benchmarks and Linux / Mac OS
windows before and after each cut.

**Order.**  Cut 1, then Cut 2's detect / classify split, then the rare
lengths out of the loop.  After each: directed and random tests, the
checkpoint IPC, and the f2t run again, so each cut's timing gain and IPC
cost are known separately.

**The stage budget: no deeper than the D-TLB (dsheffie, 2026-12-20).**  The
D-ATC's worst paths in the same routed design (atc040, outputs
registered): into it, `exec`'s `mem_uq` -> the address add -> the CAM
compare -> `ppn` / `cm`, 15.7 ns and 19 logic levels; out of it, `ppn` ->
the tag compare -> `r_core_mem_rsp`, 15.7 ns and 21 levels.  So a front-end
stage gets about 20 logic levels (about 15.5 ns here).  Levels travel
better than nanoseconds: 85-87% of every path here is routing, from a
placement made against hopeless 38 ns paths, so all of these shrink once
the front end is cut.

The front end's segments, register to register, against it:

| Segment | Today | Against ~20 levels |
|---|---|---|
| fetch pc -> the predictor's read address | 8.2 ns, 15 levels | fits |
| the block queue -> the predictor's address | 15.1 ns, 48 levels | over; Cut 1 removes it |
| the window -> the row walker's flops | 8.1 ns, 17 | fits |
| the decode pc -> the next window | 9.4 ns, 14 | fits |
| the decode pc -> the opword ROM's address | 12.1 ns, 24 | at the budget |
| the block queue -> the opword ROM's address | 13.8 ns, 34 | over in levels |
| the window -> the decode pc (length, classify, take) | 27.7 ns, 93 | about 4.5 budgets |
| the ROM's answer -> the decode pc | 25.7 ns, 77 | about 4 budgets |

**What this means for the loop.**  The detect loop cannot be pipelined, so
it must fit one budget: the ROM's registered answer -> the length -> the
advance -> the align -> the next window and the next opword's ROM address.
The align and ROM-address half alone is 14-24 levels today, which leaves
the length part only a few levels: a mux of the length ROM's fixed length
(brief-format words) and nothing else.  So in the loop:
- the length is the ROM's, or the loop stops (`inc`, an index word,
  full-format words: the sizer, a cycle or two);
- the window advances by the length relative to itself (a shift by len,
  merging the queue's next bytes), not by a full 32-bit decode pc, and
  the pc's add is off the loop;
- cmap68k's L1 LUT ROM (1,024 x 41) sits on the ROM-address leg; if that
  leg stays over budget, read L1 for the next window's candidate opwords
  from the current window (11 even offsets, 11 small LUT ROMs), so the
  loop picks one with the length.  To measure first.

**The stages, at that budget** (estimates from the segment depths; to be
measured as each lands):

| Stage | Work | Depth |
|---|---|---|
| F1 | fetch pc -> ITLB, L1I, BTB, PHT, indirect table reads | 15 levels today |
| F2 | the lookup's answer -> the block into the queue | (fetch68k stage B) |
| D0 detect | the loop above; writes the detected instruction | must fit 20 |
| D1 classify | known, PLA, route, the XSEL map, full-format variants, rec68k's verify, from D0's registered record | about 1 budget |
| D2 take | the takes against the registered credits; the PLA row address, the walker's start, the long-flow and millicode entries | about 1 budget |
| D3 decode | dec68k: rows -> `uisa_uop` -> pack -> the core's `r_dq` (30 levels at the 4-uop decode's timing) | about 1.5: may need its own cut |

That is two stages more than today between the window and the core:
two more cycles on every mispredict and restart, to be measured on the
the benchmarks, Linux and Mac OS windows.

**D0 prototype: the loop fits (2026-12-20).**  `detect68k.sv` is the loop
alone: the registered window and the opword ROM's answer -> the ROM's
brief-format length (an index word with bit 8 set stops it; a sizer from a
registered copy of the window gives the length two cycles later) -> the
end, the block it ends in, a predicted-taken block's target -> three lines
of fetch68k's queue and an 8-way shift -> the next opword -> cmap68k's L1
LUT ROM -> L2's address.  It advances on a registered credit (`out_room`)
and reports the blocks behind the head to fetch from a flop (`pop`).
Synthesized, placed and routed alone (`detect68k_syn.sv`: its inputs from
flops), xczu7ev-ffvc1156-2-e, 5 ns clock:
1,772 LUTs, 1,227 flip-flops, 17.5 block RAM tiles (cmap68k's L2), worst
path 5.7 ns and 15-16 logic levels, cmap68k's L2 read -> the length ->
the next window -> L1 -> L2's address.  The D-TLB's paths are 19-21
levels, so the loop is inside the budget with room for what the
prototype leaves out: fault ends and odd pcs, the XSEL key map's read (or
classify's), and the full design's longer routes.

**D0 shadow (2026-12-20).**  Under Verilator, fe.sv runs detect68k
with `SHADOW=1`: each cycle, one step from this front end's state (the
window, its pc and bytes, gdec68k's ROM answer, the queue view it was
aligned from), checked at every take whose next decode pc is the take's
own: the length, the next pc, and the next window over the bytes both
have.  A next pc that differs where rec68k's verify overrode the blocks'
prediction (its direction, or a resteer to the decoded target) is counted,
not an error: detect follows the blocks, and classify corrects.

| Run | Takes checked | Sized slowly | Wrong (length / next pc / window) | Verify overrides |
|---|---|---|---|---|
| directed + random, 181 tests | 2,395,315 | 6,133 | 0 / 0 / 0 | 6,333 |
| random, 3 x 24 seeds (unc+afault+misalign+cf, mmu+cf, unc+misalign) | 1,830,461 | 25,046 | 0 / 0 / 0 | 163,386 |
| bench A | 8,724,663 | 410,433 (4.7%) | 0 / 0 / 0 | 25,898 |
| bench B | 7,664,646 | 45,875 | 0 / 0 / 0 | 7,295 |
| bench C | 9,351,093 | 174,752 (1.9%) | 0 / 0 / 0 | 39,512 |
| bench D | 10,828,398 | 101,087 | 0 / 0 / 0 | 2,970 |
| bench E | 10,917,625 | 67 | 0 / 0 / 0 | 4,072 |
| bench F | 9,451,453 | 372,096 (3.9%) | 0 / 0 / 0 | 8,185 |
| bench G | 8,982,848 | 10 | 0 / 0 / 0 | 7,060 |
| bench H | 7,832,304 | 8,368 | 0 / 0 / 0 | 21,825 |

(the benchmarks: one benchmark train window each, 15M cycles, ooo_core.d0sh; takes
include wrong-path ones.)  The regression is unchanged (181 of 182,
`fe68k_unit` as before) and the random campaigns pass.

(`detect68k` was the prototype only: ptr68k took its place in the front end
and its files are gone; they are in the history at `a5512c5`.)

**Not "rare" lengths.**  "Sized slowly" (an index word with bit 8 set: a
full-format word) is 4.7% of bench A's takes, 3.9% of bench F's and 1.9% of
bench C's, not the handful the N8 counts suggested: compiled code indexes
global arrays as `(bd.L, Xn)`.  At two cycles each that is worth
measuring.  A cheaper form to try in the loop: one full-format word at
the last brief word with no outer displacement, len = blen + BD SIZE
(w[5:4]), a mux and a small add, against the loop's 4 spare levels.

**The cuts made (2026-12-23).**  In order:
1. ptr68k's pointer loop (length -> align -> next pc) runs ahead of decode
   and its windows wait in a 4-entry queue; a take's next window is the
   queue's.  After a redirect, or when the queue is dry, the window is read
   from the registered decode pc.
2. Cut 1: fetch68k registers decode's update (the pop, the verify stage's
   resteer, the RTL's commands) and applies it in the next cycle.  Decode
   keeps its own ring slot (`t_dslot`) meanwhile.
3. low68k: the XSEL choice, the resolved flow and the outputs are each
   registered; its instruction is held at decode while it works.
4. lf68k (MOVEM): the address setup and the flow's shape are registered, a
   cycle before its first piece.
5. fetch68k's ring is 8 blocks, 128 bytes ahead (was 4 and 64): with 4,
   decode ran dry between a slot's release and its next block's window.

| Build (xczu7ev-2, 10 ns clock) | Worst path | Levels |
|---|---|---|
| before, placed and routed | 38.5 ns, 26 MHz | 138 |
| 1 to 4 less low68k's XSEL register, placed and routed | 17.6 ns, 57 MHz | 66 |
| 1 to 5, synthesis estimate only | 13.6 ns | 52 |

The routed build's worst path is the one low68k's XSEL register cuts; the
next in it are 16.9 ns.  IPC over the 8 benchmark windows (15M cycles each):
-0.9% geomean against the uncut front end; without the 8-block ring, -2.5%.

What is left, from the synthesis estimate: low68k's row ROM -> its
immediates (13.6 ns), the opword ROM -> dec (13.3), fetch's own stage ->
the predictor's and the L1I's read (12.9).

**Next: a fast predictor and an overriding one (dsheffie, 2026-12-22).**
A single-cycle table indexed by the fetch pc picks the next fetch pc; the
BTB / TAGE / indirect predictor takes several cycles and overrides it.
Shadowed beside today's predictor (direct-mapped, 12-bit tag, an entry for
each block that ends taken, 2M cycles a window), the table would have given
another next pc than the predictor for this share of blocks:

| Entries | bench A | bench B | bench C | bench D | bench E | bench F | bench G | bench H |
|---|---|---|---|---|---|---|---|---|
| 64 | 15% | 13% | 17% | 10% | 20% | 8% | 23% | 23% |
| 128 | 13% | 10% | 15% | 9% | 14% | 6% | 17% | 17% |
| 256 | 10% | 7% | 13% | 8% | 11% | 6% | 13% | 13% |
| 512 | 8% | 5% | 11% | 8% | 10% | 5% | 10% | 9% |
| 1024 | 7% | 4% | 9% | 8% | 10% | 5% | 9% | 7% |

**Built (2026-12-23): the second round.**
1. The fast predictor: 512 entries, in fetch68k (`r_ft`), read at the lookup
   out; it gives the next lookup's pc in the same cycle.  bp68k's answer
   overrides it a cycle after its lookup (one cycle lost when they differ).
   A lookup leaves before the block ahead of it is known, so bp68k is read
   and trained with the history at the start of the block before.
2. gdec68k runs ahead of the queue: ptr68k's windows carry its answer, and
   decode starts from registered ones.  A window read from the decode pc
   gets it a cycle later.  ptr68k's last owed window, the decode pc's, is
   now used when it comes first.  This takes a second copy of the opword
   and XSEL key ROMs (19 block RAM tiles).
3. low68k: the field uops registered (one more stage).  lf68k: its pieces
   registered (one more cycle to the first).

Placed and routed (xczu7ev-2, 10 ns clock, with the 8-block ring): 13.9 ns,
about 72 MHz, 42 levels; 136.7K LUTs, 43.9K flip-flops, 273.5 block RAM
tiles.  IPC over the 8 benchmark windows: -2.0% geomean against the uncut front
end (-1.2% with the predictor alone).  Worst paths left, routed: the window
-> dec (13.9), the window -> low68k's immediates (13.8), the fetch ring's
update (13.7), lf68k's cursor -> its piece (13.4), the millicode ROM -> dec
(13.3); the back end and the D-cache start at about 12.2.

**Built (2026-12-23): the third round, more stages.**
1. A hand register (fe.sv `r_hp_*`) between decode's take and the uisa_uop
   decoders and dec68k.  A take counts it as a queue entry (`w_occ_free`); a
   restart drops it, a queue clear does not.
2. fetch68k's stage B (the lookup's block) works beside stage A (decode's
   update), from the registers: a resteer, a steer, a RAS push or an
   invalidate drops the block and the lookup goes out again.  The restart's
   early lookup takes the restart's values, so it loses no cycle.
3. low68k: the full-format scan is registered, one more cycle for a flow
   with a full-format index word only; `xsel` and `xdef` come from registers.
4. lf68k: the register offsets are shifts (they were DSP products).

Placed and routed as before: WNS -0.079 ns at 10 ns (17 endpoints), and
+0.009 (none) after a post-route `phys_opt_design -directive
AggressiveExplore`: 100 MHz, with no margin, and the core alone (no SoC
around it).  136.0K LUTs, 44.8K flip-flops, 278.5 block RAM tiles.  IPC over
the 8 benchmark windows: -2.7% geomean against the uncut front end.  The nearest
paths, before that pass: decode's update -> the fetch history (10.06), lf68k's cursor ->
its piece (9.93), the millicode ROM -> low68k's `held` (9.91), low68k's
scan (9.80).

The back end was 12.2 ns in the second round's route; the same netlist with
the front end's internal paths excluded from timing gave 10.5, so most of
that excess was placement, not its logic.

The FE_MODEL build (the C++ model in lockstep) disagreed before these cuts
and does not follow them: its view of the queue is the same cycle's.

**Built (2026-12-23): the fourth round, margin.**
1. fetch68k: a slot's history sum and its pop-done flags are computed from
   the registers beside the pop (`t_sum`, `t_pf`, `t_pl`), not after it;
   the repair is part of `h_do`.
2. lf68k: the cursor's first segment is set in the shape cycle; the
   remaining lanes are cleared by `rem & (rem - 1)`.
3. fe.sv: a millicode `bx`'s target and a `gfault`'s vector and handler are
   computed in the word's first cycle and used in its second.
4. l1i68k: the LRU touch is applied a cycle later.
5. low68k: the slots' ranks come from a tree, and the full-format scan takes
   two registers (one more cycle, for a full-format index word only).
6. lfe68k, lw68k: the register tables and the immediate row read registers.

Placed and routed as before, straight from routing: WNS +0.147 ns at 10 ns,
no failing endpoint.  IPC over the 8 benchmark windows: -2.8% geomean against the
uncut front end (the third round: -2.7%).  With the XSIM fixes below: WNS
+0.265, hold +0.020, no failing endpoint.

### The four-state check (XSIM; `xsim/`)

`xsim/run.sh OUT` builds the core alone, from the synthesis netlist (sv2v,
with the two natively read modules), behind a small memory, in XSIM and in
Verilator; `OUT/one.sh IMG.hex` runs one program in both and compares the
retire streams cycle by cycle, and reports an X on an output, in a retired
register or in stored data.  `vcddiff.py` finds the first signal that
differs, `wrapidx.py` and `hiddendep.py` scan for two of the causes below.

Wrong on the FPGA too (Verilator reads the source, so it never saw them):
- `fe_push[t_n[0] - 1'b1].eoi` (fe.sv): sv2v flattens the array and does the
  index in 32 bits, so it does not wrap; after two uops the start-of-flow bit
  came from outside the vector.  The same in `h_push`'s return stack index
  (fe68k_blk.vh).  An index that relies on its wrap goes in a variable first.
- `split_step` (lfe68k.sv) left `tot` unassigned for the far address's ADDI,
  and "last step" compares with it: a don't-care to synthesis.

**Not written here: a sum or difference inside a cast that widens, or that is
widened after it.**  With 3-bit x and y (all tried, 2025.1):

|                                 | Verilator, Vivado | sv2v          | XSIM                |
|---------------------------------|-------------------|---------------|---------------------|
| `12'(3'(x - y))`, `a + 3'(x - y)` | wraps at 3 bits | does not wrap | `assign`: does not  |
| `12'(x + y)`, `int'(x + y)`     | does not wrap     | does not wrap | does not wrap       |

sv2v drops a cast to the width its operands already have, so the first row is
wrong on the FPGA and right in Verilator.  Write it out: zero- or
sign-extend the operands into temporaries (`t_x = {9'd0, x}`), then add or
subtract with both operands and the result at one width; a result that wraps
goes in a variable of that width before it is extended.  `widened.py` lists
both forms (from Verilator's tree); `run.sh` runs it.  The row ROMs' addresses
were the first row, but Vivado reads those natively.

Right on the FPGA, wrong or X in XSIM:
- bp68k's reset sweep counted from an X; it starts at row 0 now, and
  fetch68k's fast next-pc table is swept the same way.  **Reset must be held
  2^11 cycles** for the sweeps to cover their tables.
- The L1D's reset walk skipped the last set; the RTE return stack had no
  reset; physical register 0 relied on the RAM's power-up 0.
- `w_one_insn_ok` (l1d.sv) read signals that were not its arguments: an
  `assign` that calls it is not re-evaluated when they change.
- core.sv gave `t_uop` a default and then overwrote two bits (a probe with
  TC.E set) in the block that reads `t_alloc`, which comes from `t_uop`: an
  endless loop at one time in an event-driven simulator.  An `assign` now.
- XSIM 2025.1 miscompiles some `if(c) v = ...;` without begin / end, which
  sv2v makes: `run.sh` puts them back (kansas `f2/xsim_begin_end.py`).

### Later: a decoded-instruction cache (performance, after T)

Intrater and Spillinger, "Performance Evaluation of a Decoded Instruction
Cache for Variable Instruction-Length Computers" (ISCA 1992, NS32000): a
DINC sits between the single decoder and the rest of the pipeline, one
entry per instruction, tagged by its pc, holding the decoded instruction,
its next pc / branch target and (optionally) a folded branch condition.  A
hit skips fetch, the window and decode; a miss decodes through the one
decoder and fills.  Like a uop cache, but one instruction an entry and no
trace building.  For T it would cache the detected instruction (or the PLA
path's uops) by pc, taking the window and gdec68k off the hit path and
giving a taken branch its target with no decode bubble.  The paper's
guidance: index with the low pc bits shifted by about log2 of the mean
instruction length (68k: ~1, mean ~3-4 bytes), at least 8-way (empty and
colliding sets otherwise), and multi-instruction lines only within a basic
block (LDINC).  Folding a Bcc into the compare before it was their biggest
gain (~20% on their pipeline).

### N8: what is still the model's (2026-12-03)

Measured with the model's per-kind counts (its stats line: "the model's
own 68k decodes", "other decodes", "routine words the model decodes"):
- the 8 benchmark windows and Mac 3.0B: none but a handful of MA re-runs and
  out-of-slice opwords per window (Mac 3.0B: 6 + 6 in 40M cycles); Mac
  2.75B: 13 MA re-runs; no routine entries, routine words, long flows,
  interrupts, assists or stops;
- the random programs with misaligned accesses and control flow: MOVEM
  with an indexed EA (lf68k takes only the non-indexed modes), an MA re-run
  whose lowering low68k rejects (some read-modify-writes, RTS), a MOVE whose
  full-format index word puts it out of the slice (the length varies, so
  the stop rule's fixed-length test does not apply).
In hardware those are the remaining pieces of N8: indexed MOVEM (lf68k
with lower_idx's base), the MA re-run of every PLA record's lowering, and
the stop for a varying-length out-of-slice opword.

### RESET (2026-12-23)

`reset` (4e70) is privileged and changes nothing in the processor: a 68040
drives its RSTO pin for 512 bus clocks, for whatever the board hangs on it.

- **The routine**: `reset_insn` (the uisa tree's `millicode/system.c`). User
  state takes the privilege violation. Otherwise a `cpush` that names no cache
  waits for the older stores, `csrw` sets the new CSR `rsto` (0x25, bit 0), a
  loop of 512 chained decrements runs, and a second `csrw` clears it. Both `csrw`s serialize,
  so the pin never moves on a wrong path.
- **The pin**: `core_l1d_l1i.sv` `m68k_rsto`, active high, the CSR bit itself.
  It is high for 512 core cycles or more: the decrements
  take at least a cycle each, and the exact length is the pipeline's.
- **The test**: `q8_reset`, two in supervisor state and one in user state;
  `top.cc` measures the pin (the `M68K RSTO` line).

When a routine is added, `make uisa-gen`, the `gen_ild68k` tables *and*
`make pla-gen` must all run: the PLA's opword map holds the routines' entry
addresses (`gen_cf` folds `mc68k_entry.hex` into it).

### Status: the FPU's traps, as on a 68040 (2026-12-26)

The transcendentals, FMOD / FREM, FSINCOS and packed decimal are not
computed: as on a 68040 they trap, and the operating system's software
(Motorola's package, in Linux, the Mac's ROM and A/UX) does them. This
replaces the FP2 plan. FINT, FINTRZ, FSCALE, FGETEXP, FGETMAN and FMOVECR
stay native, though a 68040 traps those too: no program can tell but by the
time.

| | Vector | Frame | Stacked PC | FSAVE's frame |
|---|---|---|---|---|
| an operation the 68040 leaves to software | 11 | format 2, the operand's address (0: a register, an immediate) | the next instruction | $41, 52 bytes |
| packed decimal source, a native operation | 55 | format 0 | the next instruction | $41, 100 bytes |
| packed decimal destination | 55 | format 3, the destination's address | the next instruction | $41, 100 bytes |
| packed decimal source, one of those operations | 11 | format 2 | the next instruction | $41, 52 bytes |
| an undefined opmode or form | 11 | format 0 | the instruction | as before it |

- `fpd.c` keeps both operands and the command word in the FP temporaries
  f12-f15 and says so in `fpused` bits 3:1; FSAVE builds the frame from
  them. The next FP instruction clears them. FRESTORE of such a frame brings
  them back (a task switch between the trap and the handler's FSAVE), and of
  a 100-byte frame that software marked $FE computes the operation with the
  operand it converted. FRESTORE of any other version or size is a format
  error (vector 14).
- **FSIN, FCOS, FTAN and FSINCOS of |x| >= 32**: the operand in the frame is
  reduced modulo 2 pi first, with the 66-bit pi of Motorola's own package.
  The package's reduction of large operands (from 15 pi) counts on 64-bit
  significands in the FP registers; ours are doubles, and it lost all
  accuracy. A program cannot see the difference but in the results. Past
  about 1e20 they are only in range, as on the 68040.
- A 68040 holds a packed source's trap until the next FP instruction; here
  it is taken at once.
- FPSR's quotient byte now stands through native operations (they cleared
  it).
- Exceptions the FPCR enables (vectors 48-54) are still not taken.
- The front end needed no change: the routine raises vectors 128 + 11 and
  128 + 55, whose bit 7 tells `exception.c` to stack an address, and which
  predict no handler.
- `fpd_gen` now has FRESTORE in it and is 5,000 words of the ROM's 7,763 (of
  8,192). The scope analysis (`fe68k_mc.hh` `mc_scope_calc`) could no longer
  walk it: it now keeps only the constants a later branch tests. The results
  for the other 34 routines did not change.

Directed tests: `fp_unimp`, `fp_trig`, `fp_packed`, `fp_undef`, and the first
and third under interrupts (`_irq`). The random generator does not make these
instructions. The reference (q800sim) was checked apart from the core: every
operation through the package in a Linux kernel, against libm and an 80-bit
model; programs under Linux itself; Speedometer on the Mac's ROM.

### Status: the 80-bit FPU (2026-12-29)

The FPU computes in the 68881's extended format. Before, the registers held
doubles, and every FP instruction was a routine of about 170 uops. Now the
registers are 80 bits, the arithmetic is one uop, and the common instructions
have flows of their own.

**The format and the rules.** The FP register file holds {sign, 15-bit
exponent, 64-bit significand}. Exponent 0 has the bias of the others (16383),
unlike an x87's. The reference is q800sim's `fx80.hh` (integers only, one
rounding), which the uisa model shares. Where a rule is easy to get wrong:

- The FPCR's precision, and FS* / FD*, limit the exponent's range as well as
  the significand (single 0x3f81-0x407e, double 0x3c01-0x43fe). Precision 3 is
  double. FINT, FINTRZ, FGETMAN and FGETEXP ignore the precision.
- FSGLMUL and FSGLDIV cut their operands to 24 bits, and round to single in
  the extended range. FMOVECR rounds the significand only.
- UNFL is set when the result is tiny before rounding. OVFL sets INEX2 only
  when bits are lost.
- An infinity's integer bit is a don't care, and 0 when made here.
- The NaN rules are the FP1 rework's: the destination's NaN first, quieted,
  its sign and payload kept.

**The units.** `fpu80.sv` is one pipeline for add, multiply, the conversions,
compares, FINT, FSCALE and the rest. `fpu80_div.sv` divides and takes square
roots, and uses the pipeline's last stages to round. `fpu80_ld.sv` is the
single-cycle moves and conversions between the register files. The FP queue
issues in order. `int_divider.sv` keeps the integer half of `uni_divider.sv`,
which is gone with `fpu.sv` and its units.

**The FPSR.** Each FP uop carries its condition codes and exception bits to
retirement, in the ROB; exec.sv folds up to two retiring uops into FPSR (the
accrued byte included). There is no renamed FP condition register any more. The
same uops write FPIAR (the 68k instruction's address) and mark the FPU used, so
no flow writes those CSRs. A `csrr` of any of them serializes.

**Direct flows.** FPU-gen opwords F200-F23B are XSEL opwords: low68k picks the
flow from the command word's class and format, and the operation from its low
seven bits (`FP_OPMODE`, `pla68k_fpop.vh`; flows.yaml `fpu:`).

| Form | uops |
|---|---|
| register to register | 1 |
| Dn source | 2-3 |
| memory source, L or S | 3-4 |
| memory source, D | 4-5 |
| memory source, X | 6-7 |
| a store | 4-9 |
| an immediate source, L W B S | 3 |
| an immediate source, D | 4 |
| FBcc (FNOP) | 2 |

**Immediates.** An F23C instruction's length is its command word's: 8 bytes for
L and S, 6 for W and B, 12 for D. `ptr68k` and `gdec68k` look at that word, and
the flow reads the constant from the instruction. X and P stay in the routine,
which works out their length itself (the table says 8).

**FBcc.** `fcond cc, disp` puts the condition in the predicate u, and the
branch on it is millicode's `b.u`: predicted, renamed and recovered like any
other. `fcond` issues from the FP queue and reads a copy of the condition codes
that runs ahead of retirement (exec.sv `r_fpcc`).

- **This relies on the FP queue issuing in order.** There is one copy, not a
  renamed one. When `fcond` is at the queue's head every older FP op has issued
  and no younger one has, so it only waits until none that sets the codes is in
  flight. They finish out of order (a divide after younger ops), so only the
  last one issued writes the copy. Were FP to issue out of order, the codes
  would have to be renamed as NZVC is. A simulation check stops the run if
  `fcond` issues with such an op in flight.
- A restart reloads the copy from the retired FPSR; the core has drained.
- A signaling condition on a NaN sets BSUN and the accrued IOP at retirement.
  FBcc marks the FPU used and leaves FPIAR alone. One with an odd target is an
  address error, taken or not, and changes none of these, so `fcond` is given
  the displacement.
- `fcond`'s condition is the opword's low five bits, a select of the PLA row's
  rs1 field (`gen_pla68k.py` RS1_CC), so all of FBcc is 4 rows. The row ROM has
  4,002 of 4,096.

**FMOVEM.** `lx68k.sv` is a sequencer beside MOVEM's (`lf68k.sv`), on the same
hand port, one piece of at most 4 uops a cycle. It takes FMOVEM.X with a list in
the instruction and an address that is not indexed. Each register is one ICQ
instruction. A store is `fgetex`, `fgethi`, `fgetlo` and three stores. A load
goes to f8-f15 first, and `fmov.x` copies them to FP0-FP7 after the last one, so
an access fault leaves every register as it was. The base is written last. The
routine keeps the indexed modes, a list in Dn, an empty list, the control
registers and an MA re-run.

The unit has two more uses, both for flows too long for low68k's one step:

- FMOVE.X to memory, not indexed. It is 8 uops, and the base update in an ICQ
  instruction of its own.
- A flow the row walker lowered to one ICQ instruction, 4 uops a cycle. The
  long-flow engine copies a uop a cycle, and is now only for what it must cut
  or split.

The row walker itself (`lw68k.sv`) takes about 3 cycles a row instead of 6: the
fold scan runs beside the immediate pass, the drop pass is skipped when nothing
folds, and a row's last lane no longer costs an extra cycle.

`fcond` with condition 0 (never) reads no condition codes and does not wait for
them; FMOVEM ends with one, to mark the FPU used.

Cycles for one more instruction in a loop, simulated:

| | before | now |
|---|---|---|
| FMOVEM.X, save and restore 1 register | 473 | 23 |
| 2 registers | 576 | 36 |
| 8 registers | 971 | 145 |
| FMOVE.X store, (An), (d16,An), (xxx).L | 32 | 10 |
| FMOVE.X store, (An)+, -(An) | 83 | 10 |
| FMOVE.X load, (An)+, indexed | 29 | 11-12 |
| FMOVE.D store, (An)+, -(An), indexed | 29 | 5-6 |

**A lost prediction.** An opword like F210 is a routine's entry until its command
word says otherwise, and a routine needs 10 bytes of window. When a predicted
branch ended the window sooner (an FP instruction just before a `dbf`),
`w_drop` dropped the prediction to read past the branch, and the branch then
mispredicted every time, about 35 cycles. It now waits for the command word.

**FP flags of a re-run.** A misaligned access across a page re-runs its
instruction serialized, and all but its last uop retire in
WAIT_FOR_SERIALIZE_AND_RESTART. That state did not hand the FP flags to exec.sv,
so such an FP store lost its FPIAR and exception bits.

Still routines: FScc, FDBcc, FTRAPcc, FSAVE, FRESTORE, packed decimal,
X immediates, and what a 68040 leaves to software. FMOVECR has a flow when its
opword's effective address field is a Dn, as assemblers write it (F200).

Directed tests: `fp_formats` (every immediate format), `fp_cond` (all 32
conditions), `fp_bcc` (FBcc behind divides, behind a compare that passes one,
after FPSR writes, with mispredicts), `addr_error` (odd targets), and
`fp_movem_hw` (every FMOVEM.X mode and list size, misaligned and across pages,
and each short FP instruction in front of a `dbf`).

### Status: richer uops (2026-12-31)

Uops that do more of a 68k instruction at once, picked by matching the data path
against the formal spec. None needs a new register file port. FE is the lowering
(`fe68k_scope.hh`, and `pla_tests/gen_cf.cc` for the fast path's core rows: a
change must be made in both, or only the slow path gets it).

| Uop | 68k | Was | How |
|---|---|---|---|
| `ld.8.f`, `ld.16.f`, `ld.8u.f`, `ld.16u.f` | MOVE.B / .W and TST from memory | load, `mov.N` | flags from the response, as `ld.32.f`; the merging forms read the old register through srcC and the L1D merges |
| `st.8.f`, `st.16.f`, `st.32.f` | MOVE and CLR to memory | `mov.N`, store | flags from the store data |
| `ld.32`, `ld.16s` to An | MOVEA (An)+,An | load, `add` | flow table only |
| `gdb.<cc>` | DBcc | 4 to 6 | ALU0 branches on the old count and writes the new one |
| `gpushr` | BSR, JSR | `addi`, store | the store's data is its immediate, its address srcA + binc |
| load with a base update to another register | UNLK | `add`, `addi`, load | the update's register is bdst; its old mapping is read on srcB's RAT port |
| load with `idx` | loads from (d8,An,Xn), (bd,An,Xn) | `slli` or `sext16`, `add`, load | the index is srcC; a 3:2 row in front of the AGU's adder |

**Store flags.** The flag file's write port 2 is the load response's. A store's
flags wait in a 3-entry queue (`r_stf_*`, exec.sv) for a cycle no load uses it,
and store data stops being picked while the queue might be full. The store
completes when its flags are written, so a flush never leaves a live entry.

**Indexed loads that stay as they were:** a merging load (MOVE.B / MOVE.W
(d8,An,Xn),Dn), which needs srcC for its old register, and stores, read-modify-
writes, LEA, PEA, JMP and JSR.

**UNLK A7** only loads A7. Its flow is the template's `a7reg`, chosen by {A}
alone: JSR (d8,A7,Xn) has A7 in the same opword field (`a7_jsr_idx`).

**Shorter flows, no new uops:** RTD, MULU.L / MULS.L with a 64-bit product, and
DIVU.L / DIVS.L with a 32-bit quotient.

Cycles, against the shorter flows alone:

| | CoreMark | Dhrystone | SimCity, two windows |
|---|---|---|---|
| loads with flags | -2.83% | -4.27% | -1.69%, -0.58% |
| + stores with flags, pops into An | -3.74% | -4.27% | -2.62%, -1.05% |
| + `gdb`, `gpushr` | -3.63% | -4.57% | -3.03%, -2.60% |
| + UNLK | -3.63% | -4.57% | -3.16%, -2.64% |
| + indexed loads | -3.63% | -4.57% | -3.31%, -2.67% |

CoreMark lost 0.1% with `gdb` and `gpushr`; not explained.

Synthesized for a ZU7EV with a 256 KB L2: 163,044 LUTs (167,314 without), routed
at 110 MHz (111 without). The indexed AGU is not among the slowest paths. Not
yet built for F2, and the netlist has not been run against the source.

### Status: a smaller lf68k (2026-12-31)

The indexed MOVEMs' address setup names its constants with a small selector
(`isel`) instead of muxing a 32-bit value into each of its 6 slots; the values
are four registers, looked up when a uop is handed.

| LUTs | before | after |
|---|---|---|
| lf68k synthesized alone | 14,076 | 2,891 |
| whole design, synthesized (ZU7EV, 256 KB L2) | 163,044 | 153,621 |
| whole design, routed | 162,270 | 151,988 |

Routed at 109 MHz (110 before: within build-to-build variation).

The two units are proved equal: with the old one's constants related to the new
one's selectors, equal registers and inputs give equal outputs and equal
registers after the clock (yosys, then Yices). CoreMark, Dhrystone and two
SimCity windows take exactly the same cycles. The netlist has not been run
against the source.

### Status: a smaller fetch68k (2026-12-31)

One history correction a cycle instead of two (decode's resteer and the RTL
take's command share it), and one subtract per block for the comparisons
against its predictions' ends (`h_cmp`, fe68k_blk.vh).

| LUTs, ZU7EV, 256 KB L2 | before | after |
|---|---|---|
| fetch68k, routed in the design | 24,117 | 22,628 |
| whole design, synthesized | 153,621 | 151,342 |
| whole design, routed | 151,988 | 149,994 |

Routed at 112 MHz (109 before: within build-to-build variation). The benchmarks
take exactly the same cycles.

Proved equal to the old unit (yosys, then ABC's `cec`: equal registers and
inputs give equal outputs and next registers) as long as:

- a resteer from decode never comes with an RTL take's command (`r_rx_cmd`).
  The old unit needed this for `r_rx_cmd[0]`; `r_rx_cmd[1]` is new, and its
  take has `!w_take`. The simulation stops on either.
- no fetched line is the last 16 bytes of the address space. There the two may
  keep different predictions.
- the model's command slots are empty, as they are in hardware.

The netlist has not been run against the source.

### Status: one-uop indexes (2026-12-31)

An index is now one core uop in every form, and a PC-relative one is on the
fast path.  The sections above describe the two-row index (T2a), the
full-format variants (T4) and the PC base low68k kept; this replaces them.

- **Five ALU ops** (uisa.yaml): `add.w`, `sh1add.w`, `sh2add.w`, `sh3add.w`
  and `sub.w` sign-extend the low word of their second operand.  A .W index
  was `sext16 ; shNadd`, a .L one `shNadd`; both are now one shNadd.
  ADDA.W and SUBA.W lose their sext16 too.
- **The displacement is the consumer's own immediate.**  A PC base is not a
  register but a constant the front end knows, pc + d8.  The index is
  computed over x0 and the constant goes into the load or the jump that
  reads it (ipc 1), or into an `addi` when something else does.  So
  `jmp d8(pc,Xn)` is two uops and the table load before it one or two;
  both were low68k's.
- **A full-format word needs no template of its own.**  pla_resolve gives its
  bd where a brief word gives d8, and a suppressed base reads x0, so the
  brief template's rows serve (6,472 opwords), for a .W index as well.  The
  variants at core base + 4096, the nop rows and dec68k's skip are gone:
  3,441 core rows instead of a 13-bit address (3,515 with the next section's).
  gdec68k leaves to low68k: memory indirection, a suppressed index, a
  suppressed PC base, and a word with extension words after it.
- low68k, lw68k and lf68k lower to the same uops (lower_idx), at most 4 slots
  for a row instead of 5.  They keep the constant in an `addi`: what reaches
  them is rare.

How it was found: a pass that lists every uop with one register source whose
result has one reader, weighted by how often its instruction decodes, put
`sext16 -> shNadd` first and `gpcaddi -> shNadd` second.  A sketch search
given the real register ports (one address uop, then a load, an ALU uop, a
store or a jump, each with its own reads) finds the same flows.

Instructions decoded by low68k, and cycles for the same instructions:

| | low68k before | after | cycles |
|---|---|---|---|
| CoreMark (O2) | 0.37% | 0.01% | -0.53% |
| Mac window 1 (`switch`-heavy) | 5.06% | 0.03% | -4.4% |
| Mac window 2 | 1.05% | 0.26% | -0.07% |
| Mac window 3 | 1.71% | 0.59% | -3.3% |
| Linux FPU test | 4.42% | 4.40% | -0.03% |

Checked: 1,456 of the changed opwords with random brief words and 1,509 with
full-format ones, and 102 indexed MOVEMs, are proved against the MC68020
specification (as written, lowered, and folded), but 42 whose random words
the specification calls reserved.  Directed 194 of 195 (fe68k_unit), random
24, FP 48, FP with interrupts 36, uisa 161 of 162 (csr): the two failures are
older.

Area (ZU7EV), each block synthesized on its own: low68k 22,440 -> 20,879 LUTs,
lf68k 2,891 -> 2,334, dec68k 3,619 -> 3,304, with 17 RAMB36 in dec68k instead
of 22.  The whole design's count moves by 2-3K LUTs between builds of nearly
the same source, mostly in blocks that did not change, so it cannot show this.

### Status: MULx.L on the fast path (2027-01-01)

T3 above says MULx.L's 32-bit forms are PLA records.  They were built but never
taken: gdec68k's t_xpla asked for the length ROM's inc bit (the length depends
on the extension word), which MULx.L does not have, so low68k took every one.
The condition is gone, and two more changes:

- **An immediate is the multiplier's operand** (`mului`, `mulsi`; the RTL
  could already do it).  `mulu.l #imm,Dn` is one uop, `muls.w #imm,Dn` too;
  each had an `addi` first.
- **`tstd.32 rd, hi, lo`** copies hi to rd with the flags of the 64 bits.  The
  64-bit forms were `mulhu ; mul ; sltu ; or.32 ; add` and are `mulhu ; mul ;
  tstd`: 3 uops, 4 with an immediate or a load, so they are PLA records too
  (but (d16,PC), 5 uops, which stays low68k's).  176 XSEL keys.

In the Linux FPU test, whose integer code divides by constants, low68k's share
of the instructions goes from 4.40% to 0.37% and the cycles fall by 4.0%.  The
Mac windows and CoreMark have almost none (0.0%); Dhrystone -0.16%.

Checked: 350 instructions (every EA, 32- and 64-bit, signed and unsigned,
MULx.W #imm) proved against the MC68020 specification in each of the three
forms; a mulh made unsigned is caught.  With Dh = Dl the 64-bit result is
undefined there, and Dh keeps the high half, as in millicode.  The suites
pass as in the section above.

Area and clock: low68k 20,879 -> 20,403 LUTs, exec.sv 25,597 -> 25,246, each
on its own; the whole design routes at 115 MHz (112 before both changes; the
variation between builds is about 5%).  Not yet done, for this section and
the last: the netlist against the source in XSIM, and a run on the card.

### Status: MULx.L #imm with a 64-bit result in one uop (2027-01-01)

Compilers divide by a constant with `mulu.l #k,Dh:Dl`.  It was four uops
(`addi ; mulh ; mul ; tstd`) and is one multiply that writes two registers.
The uisa has no such instruction: like UNLK's load, it is a fold of the
lowered uops (fe68k_scope.hh fold_mul64, gen_cf.cc's core rows).

- **The high word is the uop's base update** (uop.vh `bdst`), so it needs no new
  rename or register file port.  Dh's old mapping is looked up on srcB's port,
  which a multiply by an immediate does not read.
- **Both words are written in the same cycle**, the high one through the
  address bank's write port.  The memory scheduler does not pick an access with a
  base update for that cycle (mul.sv `bdst_next`).
- **The flags are the 64-bit product's**: N and Z from all of it, V and C zero.
- With Dh = Dl the high word wins (cf_mul_dd), as before.
- The BASE bank now maps D0-A7, not only A0-A7.  One of its two free lists can
  run dry; rename then takes from the other a cycle later.

The Linux FPU test takes 1.9% fewer cycles.  CoreMark, Dhrystone and three Mac
windows are unchanged.

Checked: of 128 cases against the MC68020 specification (every Dh:Dl, signed and
unsigned), 102 are proved.  16 have Dh = Dl, which the specification leaves
undefined, and 10 signed ones with small constants time out; the same fold is
proved for a multiplier in a register.  A wrong high word is caught.  A new random
test (mul64i_1 to 3) mixes these multiplies with (An)+ and -(An) accesses; without
the scheduler's hold it stops in all three.  It also found the retire RAT
still indexing A0-A7 only, now fixed.  Directed 197 of 198, random 24, FP 48, FP
with interrupts 36, uisa 162 of 163; the two failures are older.

Area and clock (ZU7EV): exec.sv 25,246 -> 25,720 LUTs, dec68k 3,304 -> 3,369, each
on its own; the whole design routes at 114.5 MHz.  The eight board tests pass in XSIM
with no Xs, and so do six on the synthesized gates, with the same output as the source.

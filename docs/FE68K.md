# The 68k front end: a C++ model on the RTL back end

Status: milestone 1, slices S0-S6 done (2026-11-18); S7 (folded base updates) done.

## Goal

Run 68k code on the out-of-order RTL back end (`core`), with the 68k front end
written first as a cycle-driven C++ model behind a DPI shim. The model's
interface to the RTL is the one a real RTL front end would have
("anatomically correct" signals), so the C++ can later be replaced block by
block. Henry Wong's x86 thesis is used for data and pitfalls, not for
structure.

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
| S0 | `ooo_core --m68k`: `fe_cxx.sv` (DPI) replaces `l1i` + `fe_uisa`; the C++ front end fetches from `top.cc`'s memory; q800sim CPU linked as the checker; field-input decode path | a 68k NOP/MOVEQ loop retires and checks |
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
  `fe_cxx.sv` feeds the core, and the l1i never sees a restart (it stays idle).
  Every signal crossing the DPI boundary is listed in `fe_cxx.sv`.  The C++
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
  `GUEST_JR`: in `fe_cxx.sv`'s instances (1), a `gjr` field uop is a `U_BR`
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

### Interface additions (`fe_cxx.sv`)

| Signal | Direction | Meaning |
|---|---|---|
| `branch_pc_valid`, `branch_pc`, `branch_target`, `took_branch`, `branch_type`, `branch_fault`, `branch_bpu_idx` | back end -> model | The core's retire-time branch report, as the l1i gets it in uisa mode (`core_l1d_l1i.sv` routes it to `fe_cxx`; the l1i sees none in m68k mode).  One branch a cycle; `branch_fault` = it mispredicted (a restart follows, in the same cycle or later). |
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
and the rdg/wrg replay index (both RTL, in `fe_cxx.sv`, as in `fe_uisa.sv`).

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
  trap entry restart with 0.  `core_l1d_l1i.sv` routes it to `fe_cxx`, which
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

### Return stack and rdg/wrg (`fe_cxx.sv`)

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
(`core_l1d_l1i.sv` `r_m68k_l1i_fl` / `_fline`, 0 in uisa mode): fe_cxx's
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
  instruction (`fe_cxx.sv` `r_sof`) and restarts at its pc; a fault (S6, the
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
(`exception.s`: x1 = vector, x2 = the pc to stack, x3 = the instruction's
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
alignment.  `exception.s` now stores those longwords, and RTE loads the PC,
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
  I-side cpush / cinv requests reach the L1I through `fe_cxx.sv`'s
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

### The new boundary signals (`fe_cxx.sv`, documented there)

| Signal | Direction | Meaning |
|---|---|---|
| `be_exc_req`, `be_exc_pc` (existing) | back end -> front end | m68k mode: the zero-divide assist (the instruction at the pc trapped; the restart at it follows).  The model sees `be_exc_req` a cycle late (`r_exc_req`), when `be_exc_pc` has the pc |
| `be_irq_level[2:0]` | back end -> front end | the pending interrupt level above the committed SR mask, 0 if none |
| `irq_ack`, `irq_ack_level[2:0]` | front end -> interrupt source | the interrupt was taken (its routine retired) |
| `ic_inv_req`, `ic_inv_op[1:0]`, `ic_inv_addr` | back end -> L1I | a cpush / cinv of the I-cache: a request pulse with its scope (0 line, 1 page, 2 all) and address, latched in `fe_cxx.sv` (`r_inv_*`) and held to the model until the ack |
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
| line F, the FPU (1), cache / MMU (2), MOVE16 (3) opwords that trap | out | q800sim implements the whole FPU natively where a 68040 traps unimplemented operations to the FPSP (vector 11 with a format 4 frame, which `exception.s` does not build), and the core has no FPU |
| MOVEM, illegal modes | in (decode, vector 4) | |
| privilege violations | in (gfault 8 from every SR-dependent routine) | STOP and RESET have no routine: out |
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
  `exception.s` change.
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
  cycle of `be_exc_req`, before the core latched it (`fe_cxx.sv` now delays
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
- **Field interface** (`fe_cxx.sv`): per lane `FO_BWB = 15` (bit 16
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
  `ld.8u.gd x28, 0(a2)  ; a2 += 1` or `st.32.pre.gd d0, -4(a7)  ; a7 += -4`.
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

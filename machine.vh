`ifndef __machine_hdr__
`define __machine_hdr__

/* Retire-ring depth, log2 of TOTAL records (split across two banks).  MUST be
 * outside `ifdef VERILATOR -- core.sv uses it in the synthesized ring, so a
 * sim-only definition builds under Verilator and then fails sv2v with
 * "Undefined macro: LG_RTRACE_ENTRIES".
 * 8=256 (original), 14=16K (~57 BRAM36), 15=32K (~114 BRAM36, 93% of the part). */
`ifndef LG_RTRACE_ENTRIES
 /* 2048 entries.  Measured on three real captures: the whole evidence window (the
  * jalr that set ra, the epilogue reload, the faulting jr) spans ~20 retires, i.e.
  * 0.09% of the old 32K ring -- which cost ~125 BRAM tiles and forced 98.6% BRAM
  * occupancy.  Shallow-and-wide beats deep-and-narrow here. */
 `define LG_RTRACE_ENTRIES 11
`endif

// Debug trace infrastructure (ROB cycle stamps + HW trace buffer): sim-only.
// Synth/FPGA builds omit it -- the 256x384-bit trace RAM dominates build time.
`ifdef VERILATOR
 `define ENABLE_CYCLE_ACCOUNTING 1
`define ENABLE_TRACE_BUFFER 1
`endif

// On-silicon HW breakpoint/value-watchpoint in core.sv (freeze the pipe at an offending
// instruction; read GPRs/DRAM coherently over AXI).  OFF by default -- uncomment to
// re-enable the on-silicon watchpoint (see docs/methodology.md "Chasing a bug on silicon").
//`define ENABLE_DEBUG_WATCHPOINT 1  // OFF for verilator TLB-dump run
// Tiny 8-line L2 (congestion experiment; no real LUT win -- the FPU dominates).  OFF by default.
//`define TINY_DEBUG_L2 1

`define FPGA 1

//`define RESPECT_MAPPED 1

/* L1D request skid buffer: bypass the r_mem_q FIFO when it is empty and the L1D
 * can accept, driving the freshly-AGU'd request straight to the L1D the same
 * cycle (saves 1 cycle of load-to-use); falls back to enqueue ("skid") when the
 * L1D is busy.  Validated: load-to-use 3->2 cyc / +44% IPC on the dependent-load
 * microbench (tests/memlat), randgen 400/400 + FP co-sim 15/15 clean, henry synth
 * WNS +0.204 (worst path unchanged = ITLB CAM, not the bypass).  Comment out to
 * fall back to the plain enqueue-then-dequeue path. */

`define ENABLE_L1D_SKID 1

/* Pipeline performance knobs (PERF_TOPDOWN.md has the measurements).  All off by
 * default; area/timing cost not yet characterized.
 *   ENABLE_SCHED_BYPASS: when no ALU scheduler entry is ready, a ready uop-queue
 *     head issues directly instead of spending a cycle in the scheduler.
 *   ENABLE_UQ_DUAL_POP: move up to two uops/cycle from the uop queue into the
 *     ALU scheduler (allocation pushes two, the queue used to pop one). */
//`define ENABLE_SCHED_BYPASS 1

/* ENABLE_R10000: model an R10000 (IP28 / Indigo2) instead of the R4400 (Indy / IP22).
 * Implies the CPU's ISA and TLB: ENABLE_MIPS4 and a 64-entry JTLB (N_TLB_ENTRIES).
 * Address space: 44-bit virtual addresses (SEGBITS), so the 44-bit XContext layout
 * and a 31-bit TLB match; and TLB_PA_WIDTH 31, for IP28's 1 GB at
 * 0x20000000..0x5fffffff.  The IP28 IRIX kernel's K2 heap sets VA[43:40]
 * (0xc0000fc0...).  An R4400 must take an Address Error there, so this is a
 * CPU-model switch, not a free widening.  The C++ checker follows it (Makefile ->
 * -DENABLE_R10000). */
//`define ENABLE_R10000 1
/* keep the L1I coherent with core stores by making a line live in the L1I XOR the L1D
 * (the L2 drops it from the L1I before an L1D fill or uncached store, and probes it out
 * of the L1D before an L1I fill).  The SuperSPARC's I-cache is coherent with stores in
 * hardware and software relies on it: Linux's viking_flush_sig_insns is a no-op, and OBP
 * patches code with cached stores and runs it with no FLUSH.  Instructions already
 * fetched are not covered (FLUSH still refetches), nor is DMA. */
/* uisa models the 68040's contract for self-modifying code: stores do NOT reach the
 * L1I, the FTQ, the fetch queue or in-flight instructions; code changes become
 * visible only through cpush / cinv (decode_uisa.sv), which invalidate the L1I and
 * restart the front end.  So the coherent L1I is OFF by default (an L1D fill no
 * longer drops the line from the L1I, and a stale copy survives until a cpush/cinv
 * covering it -- or an ordinary replacement).  +define+ENABLE_COHERENT_L1I brings
 * back the SuperSPARC behaviour.  An L1I fill still probes a dirty L1D copy out
 * through the inclusive L2 (l2.sv w_ifill_pd), which a 68040 never does: see
 * decode_uisa.sv's cpush/cinv notes. */

/* FP_FLUSH_TO_ZERO: behave as if FSR.NS were always set -- a denormal operand reads as
 * a zero of its sign and a tiny result is a zero of its sign (UF, NX), so the FPU never
 * punts unfinished_FPop.  The punt traps with an empty FQ; Solaris's FP-exception path
 * needs the FPop in the FQ, finds none, and re-runs the same FPop forever (iropt's
 * SolveMatrix fdtos under -xprofile=collect).  Until there is a one-entry FQ with the
 * trap taken after the FPop, this trades IEEE gradual underflow for not livelocking.
 * Column-0 `define: the Makefile greps it into -DFP_FLUSH_TO_ZERO for the ISS. */
`define FP_FLUSH_TO_ZERO 1

/* ENABLE_MIPS4: the MIPS IV (R5000/R10000) instructions; on by itself for an R4400
 * with MIPS IV bolted on (the cmov silicon builds), and implied by ENABLE_R10000.
 *
 * - Conditional moves: int movn/movz (SPECIAL 0x0b/0x0a), movt/movf (SPECIAL 0x01),
 *   and movt/movf/movz/movn.fmt (COP1 0x11-0x13).  Each is "two data sources + one
 *   condition bit": the old destination is a renamed source (no extra RAT/PRF port).
 *   The GPR-rt conditions read a 1-bit zero flag per int physical register, written
 *   with every int PRF write (a third ALU-scheduler ready bit; the in-order FP queue
 *   checks rt's inflight bit); the FCC conditions reuse the renamed FCC that BC1x reads.
 * - COP1X indexed FP loads/stores lwxc1/ldxc1/swxc1/sdxc1 (index register in srcC,
 *   a 2:1 mux in front of the AGU's offset) and prefx (a NOP).
 * - madd/msub/nmadd/nmsub.fmt: NOT fused -- the R10000 rounds the product, so the
 *   fpu runs multiply, then re-injects for the add (third FP read port for fr).
 * - recip/rsqrt.fmt (COP1 0x15/0x16) on the iterative divider (uni_divider).
 *
 * Already present WITHOUT this knob: pref (a NOP) and the eight FCCs (c.cond.fmt
 * cc / bc1t/f cc).  The C++ checker follows it (Makefile -> -DENABLE_MIPS4). */
//`define ENABLE_MIPS4 1
`ifdef ENABLE_R10000
 `ifndef ENABLE_MIPS4
  `define ENABLE_MIPS4 1
 `endif
`endif
//`define ENABLE_UQ_DUAL_POP 1

/* Register the L1D -> core response instead of driving it combinationally.
 *
 * rv64core does this unconditionally (l1d.sv: BOTH arms of its `ifdef FOUR_CYCLE_L1D
 * use r_core_mem_rsp*), r9999 did not.  Two reasons to follow it:
 *   TIMING: core_mem_rsp is a wide combinational output of the L1D that feeds the
 *   PRF write port and the load-data forward, and closed inside its own noise floor.
 *   CORRECTNESS: those consumers must AGREE.  If the path is marginal they can latch
 *   inconsistent values -- the forward flag set while the data is stale -- which is
 *   the 2026-09-02 silicon symptom (a consumer read a value its producer never
 *   wrote), and the kind of thing Verilator, having no delays, can never reproduce.
 * Costs one cycle of load-use latency.  r_core_mem_rsp/_valid are already maintained
 * in l1d.sv -- this only changes which one drives the output. */
`ifndef DISABLE_REG_L1D_RSP
`define REG_L1D_RSP 1
`endif

`define LG_M_WIDTH 5

`define BIG_ENDIAN 1

/* SMALL_CONFIG: the area-diet configuration (2026-12-15), for synthesis and
 * area work while performance is not the goal.  Build it with `make
 * SMALL_CONFIG=1` (Verilator) or `sv2v -D=SMALL_CONFIG` (synthesis).  The
 * caches shrink: L1D 64 KB -> 4 KB (inside a page, no colours), L2 512 KB ->
 * 16 KB, the uisa L1I (unused in m68k mode) 2 x 32 KB -> 2 x 4 KB.  Not
 * TINY_CORE: its 4 LSU slots are below the 68k front end's flow cut
 * (fe68k_scope.hh FE68K_FLOW_STORES; core.sv stops on FLOW STORES).
 * Without it the sizes are the performance configuration. */
`ifdef SMALL_CONFIG
 `ifndef LG_L1D_NUM_SETS
  `define LG_L1D_NUM_SETS 8
 `endif
 `ifndef LG_L1I_NUM_SETS
  `define LG_L1I_NUM_SETS 8
 `endif
 `ifndef LG_L2_NUM_SETS
  `define LG_L2_NUM_SETS 10
 `endif
`endif

/* TINY_CORE: a deliberately small core (LSU 4, ALU scheduler 4, L1D 4KB, L1I 2x4KB,
 * L2 16KB; ROB stays 16) for fast synth/impl turnaround when core performance does not
 * matter -- SoC/device bring-up (e.g. Newport).  Sizes passed explicitly still win. */

/* ALU int matrix scheduler: 4 entries (LG=2), downsized from 8 (LG=3).  The O(N^2)
 * wakeup/select was on the critical path, so 8->4 is a WNS win (timing margin vs
 * metastability) at a small IPC cost -- kept per functional>IPC.  Bump to 3 for full IPC. */
`ifndef LG_INT_SCHED_ENTRIES
`ifdef TINY_CORE
 `define LG_INT_SCHED_ENTRIES 2
`else
 `define LG_INT_SCHED_ENTRIES 3
`endif
`endif
/* ENABLE_ALU1 (S8, docs/FE68K.md "Status: S8"): a second integer ALU pipe for
 * simple single-cycle ops only (exec.sv alu1_ok: the cheap uisa ALU ops and the
 * 68k guest ops mov/cmp/add/sub/neg/and/or/eor/not/ext with no flag input and no
 * X / u output).  It picks from the same scheduler (no size change): the oldest
 * ready entry it can execute that ALU0 (the oldest ready entry) did not take.
 * It writes the ALU bank through S7's second write port (rf4r2w wr2), shared
 * with the AGU's folded base update, which wins; ALU1's result rides that
 * port's wakeup / bypass tag, so the scheduler gains no register compare.  It
 * writes NZVC through a second icc write port (one more 4-bit wakeup compare
 * per entry) and completes on its own ROB port (complete_bundle_3).  With it
 * off (+define+DISABLE_ALU1 or comment the line) the core is cycle-identical
 * to the one-ALU core. */
/* FPGA fit (2026-11-23, FE68K.md "FPGA fit"): off by default.  ALU1's
 * result and S7's folded base update share the PRF ALU bank's second write
 * port, and a bank with two write ports synthesizes as flip-flops with wide
 * read muxes (rf4r2w at 256 entries: 18,100 LUTs, against about 1,000 with
 * one write port per bank).  +define+ENABLE_ALU1 brings ALU1 back. */
//`define ENABLE_ALU1 1
/* S7 base-update folding (uop.vh bdst, exec.sv w_bwb_*, rf4r2w wr2): off by
 * default for the same reason; +define+ENABLE_FOLD brings it back (with it
 * the front end folds unless --no-fold 1).  Without it the PRF has one write
 * port per bank and the front end never folds (fe_cxx.sv forces no_fold) */
//`define ENABLE_FOLD 1
/* the PRF ALU bank's second write port (rf4r2w wr2) exists only with one of
 * them: Vivado infers a RAM per module, before constants cross module
 * boundaries, so a port tied off in exec.sv still made rf4r2w flip-flops */
`ifdef ENABLE_FOLD
 `define RF_PORT2 1
`elsif ENABLE_ALU1
 `define RF_PORT2 1
`endif

/* usable ALU scheduler entries, at most 1 << LG_INT_SCHED_ENTRIES (e.g. 12 of 16);
 * the top entries are never allocated and synthesis prunes them, as for the LSU.
 * 4 of 8 (2026-11): OOC ZU3EG -843 LUTs and +0.29 ns WNS vs 6 (with LSU 6), for
 * no Dhrystone loss and -0.4% csmith IPC. */
`ifndef INT_SCHED_ENTRIES
 `define INT_SCHED_ENTRIES 4
`endif

//PHT: the PC-indexed bimodal under the mini-TAGE tagged tables
`ifdef FORMAL
 `define LG_PHT_SZ 2
`else
 `define LG_PHT_SZ 14
`endif

/* Mini-TAGE: the PHT is a PC-indexed bimodal (one entry per 16B fetch line, a 2b
 * counter per slot) plus two tagged tables (T1: 16b history, T2: 48b) of 2^LG_TAGE_SZ
 * per-fetch-line entries {valid, tag, slot, 3b ctr, 2b useful}, each indexed by line
 * pc ^ folded global history; the longest hit overrides the bimodal for the one slot
 * its entry was allocated to.  Single-cycle lookup; update at retire from fetch-time
 * metadata held in the front-end bpu table.  The folds in l1i.sv are written for
 * exactly these widths. */
`define GBL_HIST_LEN 48
`define LG_TAGE_SZ 10
`define TAGE_TAG_W 9

/* branch-predictor update state stays in the front end: each fetch block's PHT index
 * is written to a 2^LG_BPU_TBL_SZ-entry table in l1i, and only that table index rides
 * through decode/ROB to retire (rv64core 291b0cb).  64 entries >> the ~30 insns that
 * can be in flight (FQ 8 + DQ 4 + ROB 16 + stage regs), so a live entry never wraps. */
`define LG_BPU_TBL_SZ 6

//page size
`define LG_PG_SZ 12

/* The RF is banked (core.sv: ALU results allocate only from the low half,
 * loads only from the high half), and any one bank must be able to hold all 64
 * integer arch registers plus in-flight destinations (a 16-entry ROB: at most
 * 32), so 256 (two banks of 128) is the smallest power of two.  (512 dated
 * from SPARC register windows: 136 windowed arch registers per bank.  The
 * MIPS / RISC-V cores, 32 arch registers, use 64 per bank.) */
`ifndef LG_PRF_ENTRIES
 `define LG_PRF_ENTRIES 8
`endif

/* FP physical registers: their own size, not the integer PRF's.  SPARC
 * renames the 16 64-bit FP pairs (only the even arch indices, decode_sparc.sv
 * fidx), and allocation is banked by producer (fpu arith -> low half, memory ->
 * high half), so each half must hold all 16 arch pairs plus every in-flight FP
 * destination (at most one per ROB entry): (1 << LG_FP_PRF_ENTRIES) / 2 >=
 * 16 + ROB_ENTRIES.  Sizing it at the integer PRF's 512 cost ~20K LUTs (the
 * register file and its two 512-wide free-list searches). */
`ifndef LG_FP_PRF_ENTRIES
`define LG_FP_PRF_ENTRIES 6
`endif

/* uisa: 64 flat integer registers, its 6-bit specifiers (x0-x31, the guest
 * registers from 32, the rest reserved); no register windows.  The ALU half of
 * the PRF holds their reset mappings (core.sv reset_preg: p0-p63). */
`define N_INT_ARCH_REGS 64


/* the condition codes (uisa NZVC, once SPARC icc) have their own rename
 * (core.sv / exec.sv r_icc_prf): 16 versions of {N, Z, V, C}.  It used to ride in the integer PRF
 * beside each icc writer's value, which made a register ownable by both a GPR
 * mapping and the flags RAT (reference counts on every physical register). */
`define LG_ICC_PRF_ENTRIES 4

/* uisa: the 68k flags are two renamed resources (spec flags): NZVC is the icc
 * rename above, and X has its own, the same way (core.sv / exec.sv r_x_prf):
 * 16 versions of one bit.  An op that leaves X alone never waits for X. */
`define LG_X_PRF_ENTRIES 4

/* uisa: the millicode predicate u (spec flags: u) is a third renamed flag
 * resource, the same way again (core.sv / exec.sv r_u_prf): 8 versions of one
 * bit.  Probes .us/.ua write it, probe .ua, ld.c, st.c and b.u/b.nu read it.
 * Never guest-visible (not in the CCR); version 0 is the reset u, clear. */
`define LG_U_PRF_ENTRIES 3

//queue between decode and alloc
/* 8: the 68k decode (dec68k.sv) reserves a whole instruction, up to 4 core
 * uops, a cycle ahead of writing it */
`define LG_DQ_ENTRIES 3

//queue between fetch and decode
`define LG_FQ_ENTRIES 3

/* fetch target queue (l1i.sv): the decoupled front end's queue of predicted fetch
 * blocks, between the branch-prediction stage (which runs ahead) and the I-cache
 * fetch stage.  2^LG_FTQ_ENTRIES blocks.  Each block holds a bpu table entry from
 * prediction until retire, so FTQ + in-flight blocks must stay under
 * 2^LG_BPU_TBL_SZ (8 + ~30 << 64). */
`ifndef LG_FTQ_ENTRIES
`define LG_FTQ_ENTRIES 3
`endif

//rob size
`ifndef LG_ROB_ENTRIES
`ifdef FORMAL
 `define LG_ROB_ENTRIES 2
`else
 `define LG_ROB_ENTRIES 4
`endif
`endif

/* ROB_ENTRIES may be any EVEN count in (2^(LG-1), 2^LG] (even: two-wide
 * alloc/retire banks the ROB by ptr[0]); defaults to 2^LG_ROB_ENTRIES */
`ifndef ROB_ENTRIES
 `define ROB_ENTRIES (1<<`LG_ROB_ENTRIES)
`endif

/* FLOW_MAX: the most uops one instruction may decode into (uop.vh eoi,
 * decode_uisa.sv, the 68k front end's flows: docs/FE68K.md).  The instruction
 * completion queue is implicit in the ROB (core.sv ICQ): commit looks at a
 * window of FLOW_MAX + 1 ROB entries from the head, enough for the head
 * instruction and, when the head is a one-uop instruction (the only time the
 * second retire slot takes a flow's uop), the whole next one.  This is a
 * decode rule, not a sizing knob: a longer sequence must be millicode (a point
 * of no return; decode_uisa.sv).  core.sv stops a simulation that allocates a
 * longer flow (FLOW LENGTH).  Constraints (checked in core.sv):
 *   - FLOW_MAX + 1 <= ROB_ENTRIES (the window must fit in the ROB; FORMAL's
 *     4-entry ROB needs +define+FLOW_MAX=3);
 *   - a SERIALIZED flow (a cas flow: allocated whole into an empty ROB by
 *     ALLOC_FOR_SERIALIZE, with nothing pushed meanwhile) must fit in the
 *     decode queue: at most 2^LG_DQ_ENTRIES uops, whatever FLOW_MAX says.
 * uisa flows are at most 3 uops (the test-only CRACK_WB3) plus the test-only
 * pads (top.cc --crack-pre / --crack-post); 68k flows up to 8 (slice S3). */
`ifndef FLOW_MAX
 `define FLOW_MAX 8
`endif

`define LG_RET_STACK_ENTRIES 2

/* non-uop queue */
`define LG_UQ_ENTRIES 3
/* mem uop queue */
`define LG_MEM_UQ_ENTRIES 2
/* LSU (exec.sv): age-ordered pool fed by the in-order mem uop queue.  Simple
 * loads are held until answered, plain stores until retired and written; slots
 * also index the l1d-side store buffer */
`ifndef LG_MEM_SCHED_ENTRIES
`ifdef TINY_CORE
 `define LG_MEM_SCHED_ENTRIES 2
`else
 `define LG_MEM_SCHED_ENTRIES 3
`endif
`endif
/* usable LSU slots, at most 1 << LG_MEM_SCHED_ENTRIES.  A smaller count (e.g. 12
 * of 16) never allocates the top slots, so their valid bits are constant 0 and
 * synthesis prunes their state in exec and the l1d store buffer */
/* 6 of 8 (2026-11): with ALU 4, OOC -2.5K LUTs vs 8/8 at -3.3% Dhrystone and -1.0%
 * csmith IPC; 4 LSU slots cost Dhrystone 18.5% (store-buffer bound). */
`ifndef MEM_SCHED_ENTRIES
 `ifdef TINY_CORE
  `define MEM_SCHED_ENTRIES (1 << `LG_MEM_SCHED_ENTRIES)
 `else
  `define MEM_SCHED_ENTRIES 6
 `endif
`endif
/* mem data queue */
`define LG_MEM_DQ_ENTRIES 2
/* mem uop queue */
`define LG_MQ_ENTRIES 2

/* mem retry queue */
`define LG_MRQ_ENTRIES 3

`define MUL_LAT 3

/* FP unit: fixed-latency pipelined add/sub/mul/compare (mirrors mipscore fpu.sv).
 * FP completes on its own ROB port (complete_bundle_2), so no shared wb-bitvec. */
`define FPU_LAT 4
`define FP_MAX_LAT `FPU_LAT
/* renamed FP condition-code (FCR) register file */
`define LG_FCR_PRF_ENTRIES 2
/* FP issue queue (in-order, mirrors the int UQ) */
`define LG_FP_UQ_ENTRIES 3

/* nu_divider worst case = IDLE -> CLZ -> DIVIDE(M_WIDTH) -> PACK -> WAIT: one
 * cycle longer than the old fixed divider (the extra CLZ state), so the writeback
 * reservation is M_WIDTH+2 (== rv64core DIV64_LAT=66 for M_WIDTH=64).  Must be
 * >= the worst-case latency or the deadlock backstop under-reserves. */
`define DIV32_LAT (`M_WIDTH+2)

`define MAX_LAT (`DIV32_LAT)


// cacheline length (in bytes)
/* L1D_STATE_PROFILE: per-state cycle occupancy of the L1D FSM, dumped every
 * L1D_PROFILE_PERIOD cycles.  Off by default -- pure instrumentation. */
//`define L1D_STATE_PROFILE 1   /* uncomment to dump L1D FSM occupancy */
`ifndef L1D_PROFILE_PERIOD
 `define L1D_PROFILE_PERIOD 100000000
`endif

`define LG_L1D_CL_LEN 4
/* L1D_MULTI_MISS: how many second-miss engines fetch lines for queued loads while a
 * fill is out (each is its own arbiter source, 3.., so at most 5) */
`ifndef L1D_PF_ENGINES
 `define L1D_PF_ENGINES 3
`endif

//number of sets in direct mapped cache
/* GEOMETRY OVERRIDE: each size below is wrapped in `ifndef, so ANY of them can be set
 * straight from the build command line and wins over every branch here:
 *     SV2V_DEFINES="... LG_L2_NUM_SETS=8"      ./gen_mipscore.sh     (FPGA)
 *     make VFLAGS_EXTRA=+define+LG_L2_NUM_SETS=8                     (verilator)
 * A size is a NUMBER, so pass the number -- this replaces the per-size boolean knobs
 * (ENABLE_L1_4K, ENABLE_L2_4K, ...) that were accreting one `elsif per experiment,
 * and the chosen value is echoed into the build log so the artifact records what it
 * actually is.  The branches below remain the DEFAULTS when nothing is passed. */
`ifndef LG_L1D_NUM_SETS
`ifdef FORMAL
 `define LG_L1D_NUM_SETS 2
`elsif TINY_CORE
 `define LG_L1D_NUM_SETS 8    // 256 sets x 16B = 4KB (one page: no colours)
`else
 `define LG_L1D_NUM_SETS 12   // 4096 sets x 16B = 64KB (VA-indexed; the L2 tracks colours)
`endif
`endif
/* L1D set colour bits: the index bits above the page offset (2 at 16KB, 4 at 64KB);
 * the inclusive L2 records the colour each line lives at (pidx).  1 when the L1D
 * fits in a page (no colours; the bit is then always 0). */
`define L1D_N_COLOUR (((`LG_L1D_CL_LEN + `LG_L1D_NUM_SETS) > `LG_PG_SZ) ? (`LG_L1D_CL_LEN + `LG_L1D_NUM_SETS - `LG_PG_SZ) : 1)


/* L1I: 2 ways of LG_L1I_NUM_SETS sets (2 x 16KB = 32KB with the default 1024 sets).
 * 16KB per way keeps the index inside the VIPT alias bits the direct-mapped L1I already
 * had.  1-bit/set LRU. */
`ifndef LG_L1I_NUM_SETS
`ifdef FORMAL
 `define LG_L1I_NUM_SETS 2
`elsif TINY_CORE
 `define LG_L1I_NUM_SETS 8    // 2 x 4KB
`else
 `define LG_L1I_NUM_SETS 11   // 2 x 2048 sets x 16B = 2 x 32KB
`endif
`endif


// EXPERIMENT: shrink the L2 to 4 lines (LG_L2_NUM_SETS=2).  Keeps the correct
// write-back path but a 4-set direct-mapped L2 aliases constantly, so a
// speculatively-filled line is evicted almost immediately and can't survive as a
// stale reservoir to a later read (the R10000-class non-coherent-DMA bug).
// Comment out to restore the full 128KB L2.
//`define ENABLE_L2_TINY 1
// EXPERIMENT: fully bypass the L2 as a cache (see l2.sv) -- data ops go straight
// to DRAM, L2 holds nothing.  Comment out to restore the write-back L2.
//`define ENABLE_L2_NOCACHE 1   // off by default on main; enable for the L2-bypass (non-coherent-DMA) workaround

`ifndef LG_L2_NUM_SETS
`ifdef FORMAL
 `define LG_L2_NUM_SETS 2
`elsif TINY_CORE
 `define LG_L2_NUM_SETS 10       /* 1024 lines x 16B = 16KB */
`elsif ENABLE_L2_TINY
 `define LG_L2_NUM_SETS 2        /* 4 lines x 16B = 64B -- effectively no retention */
`else
 `ifdef TINY_DEBUG_L2
  `define LG_L2_NUM_SETS 3
 `elsif BIG_SIM_L2
  `define LG_L2_NUM_SETS 16     /* 65536 lines x 16B = 1MB (sim-only; too big for FPGA BRAM) */
 `else
  `define LG_L2_NUM_SETS 15      /* 32768 lines x 16B = 512KB */
 `endif
`endif
`endif

/* L2_WAYS: L2 associativity, any integer >= 1 (3 is fine: the way select is one-hot).
 * LG_L2_NUM_SETS is then the sets PER WAY, so the L2 holds
 * L2_WAYS * 2^LG_L2_NUM_SETS * 16 B (512KB 2-way = L2_WAYS=2 LG_L2_NUM_SETS=14).
 * 1 is the direct-mapped L2, cycle-identical to before ways existed.  Not with
 * L2_PIPE (l2.sv stops the elaboration). */
`ifndef L2_WAYS
 `define L2_WAYS 1
`endif
/* L2_REPL: the replacement policy when L2_WAYS > 1 (pass the number):
 *   0 NRU   1 bit/way/set; a hit or fill sets its bit, clearing the others once all
 *           are set; victim = first invalid way, else the first with its bit clear
 *   1 SRRIP 2-bit RRPV/way/set (Jaleel et al., ISCA 2010); hit -> 0, fill -> 2
 *   2 BRRIP as SRRIP, but a fill goes in at 3 except 1 in 32 at 2
 *   3 DRRIP set dueling: 32 SRRIP and 32 BRRIP leader sets steer a 10-bit PSEL
 *   4 RAND  first invalid way, else a pseudo-random way (free-running LFSR); no state */
`define L2_REPL_NRU   0
`define L2_REPL_SRRIP 1
`define L2_REPL_BRRIP 2
`define L2_REPL_DRRIP 3
`define L2_REPL_RAND  4
`ifndef L2_REPL
 `define L2_REPL `L2_REPL_NRU
`endif
/* L2_SEL_STAGE (off unless defined): spend one more L2 cycle per lookup so the
 * N-way tag compare and the way mux in front of the 128-bit data are in different
 * cycles (FPGA timing; l2.sv r_way / r_hit).  Costs at most a cycle per L2 access. */



`define M_WIDTH (1 << `LG_M_WIDTH)

/* SPARC V8: the integer datapath (registers, ALU, PC, virtual addresses) is
 * M_WIDTH = 32.  Two things stay 64 bits wide:
 *   FP_WIDTH   an FP physical register holds a double (the FPU is 64-bit);
 *   MEM_WIDTH  the L1D data path (lddf/stdf move 64 bits in one access) and the
 *              ROB's result field, which carries FP results to retirement. */
`define FP_WIDTH 64

/* the int scheduler's third source (srcC) and the LSU's index operand: SPARC
 * needs both (icc readers take the flags register in srcC; reg+reg addressing).
 * They were the MIPS IV movn/movz and COP1X paths. */
`define ENABLE_INT_SRCC 1
`define MEM_WIDTH 64

/* the ROB's data field.  Retire and the trap logic read only its low M_WIDTH
 * bits: trap types, wrpsr/wrtbr values, the fault VA, the
 * flush address.  The upper half (an ldd's high word, Y) and FP results (FP and
 * FCR state are renamed in their own PRFs) feed only the co-sim checker's retire
 * ports, so a synthesis build stores M_WIDTH and drops the FP completion write. */
`ifdef VERILATOR
 `define ROB_DATA_WIDTH `MEM_WIDTH
`else
 `define ROB_DATA_WIDTH `M_WIDTH
`endif

/* Physical address width: cache tags, the memory bus, the L2.  A memory
 * request's address field, which carries the VA and then the PA, is
 * REQ_ADDR_WIDTH. */
`define PA_WIDTH 36
`define REQ_ADDR_WIDTH ((`PA_WIDTH > `M_WIDTH) ? `PA_WIDTH : `M_WIDTH)

/* an SRMMU fault (L1D/L1I -> ROB -> the trap): the fault status register fields
 * the trap records (with the VA: a data fault's rides in the ROB entry's data, an
 * instruction fault's is its pc) */
typedef struct packed {
   logic       fault;
   logic [2:0] ft;
   logic [1:0] level;
   logic [2:0] at;   /* access type: {store, fetch, supervisor} */
} mmu_fault_t;

/* the 68040 MMU (FE68K.md "Milestone 2", W2): exec.sv's copies of the guest
 * MMU CSRs (uisa CSRs 0x04-0x08, 0x0a, 0x0b; the write masks of uisa_csr.vh
 * already applied), for the walker and the ATCs to come (W3, W4, W6) */
typedef struct packed {
   logic [31:0] tc;     /* E (15), P (14): 8K pages */
   logic [31:0] urp;
   logic [31:0] srp;
   logic [31:0] itt0;
   logic [31:0] itt1;
   logic [31:0] dtt0;
   logic [31:0] dtt1;
} g_mmu_regs_t;

/* an ATC flush: one cycle, the cycle after the tlbflush / CSR write executed
 * (so g_mmu_regs_t already holds a written CSR's new value).  how: the
 * tlbflush imm (bit 0 the page at va vs all, bit 1 non-global entries only,
 * bit 2 user entries only), 0 (all) for a write of TC, a TTR, URP or SRP;
 * fc the DFC at the tlbflush (PFLUSH (An)'s page is in DFC's space) */
typedef struct packed {
   logic        valid;
   logic [2:0]  how;
   logic [2:0]  fc;
   logic [31:0] va;
} atc_flush_t;

/* W5: the access-fault assist's write of the uisa fault CSRs (core.sv ->
 * exec.sv, the cycle the fault is taken at the ROB head): fault_addr (0x41)
 * and fault_ea (0x48) = addr, fault_status (0x42) = ssw, fault_pc (0x43) =
 * pc; the write-back and MOVE16 CSRs (0x49-0x50) are zeroed (q800sim's
 * format 7 frame leaves those slots 0) */
typedef struct packed {
   logic        valid;
   logic [31:0] addr;
   logic [15:0] ssw;
   logic [31:0] pc;
} g_fault_wr_t;

/* W4: the l1d's guest (68040) D-ATC entries (atc040.sv; q800sim's ATC has
 * 1024, which is fine: both flush on every PFLUSH and TC / URP / SRP write).
 * A flip-flop CAM, so 16 for the FPGA (2026-12-01, docs/FE68K.md "The D-ATC's
 * size" and "The second-level ATC"): behind the second-level ATC below, with
 * lookup-only requests, 16 gets 60-90% of 64's gain on the benchmark train
 * windows (bench A 0.374 vs 0.405 IPC, bench H 0.489 vs 0.524). The 68040 has 64:
 * make N_GATC_ENTRIES=64 (Makefile) or +define+N_GATC_ENTRIES=64 */
`ifndef N_GATC_ENTRIES
 `define N_GATC_ENTRIES 16
`endif
/* mmu040.sv's second-level ATC (sparc mmu.sv's second-level TLB): log2 of its
 * direct-mapped entries, behind the D-ATC and the front end's ITLB; a hit
 * answers a walk in LOOKUP without reading the tables. 0 disables it (and
 * l1d.sv's lookup-only requests); make LG_L2ATC_ENTRIES=N (Makefile) */
`ifndef LG_L2ATC_ENTRIES
 `define LG_L2ATC_ENTRIES 8
`endif
/* Per-structure block-RAM synthesis-attribute guards. Defined as the attribute =
 * force that array into block RAM (frees the LUT/FF fabric, which is the bottleneck
 * on Ultra96); define empty to let Vivado choose (FF/LUTRAM). These apply only to
 * plain INDEXED RAMs -- the associative ATC CAMs must stay FFs.
 *   RF_RAM_STYLE         -> the rf4r2w register-file banks (int/FP PRFs) */
/* rw_addr_collision: force Vivado to insert explicit read-during-write BYPASS
 * logic on the register-file banks.  Two reasons:
 *   1. ram_style="block" is NOT being honoured -- 4 read + 2 write ports exceed
 *      what a BRAM can do, so synthesis reports
 *        [Synth 8-6849] Infeasible attribute ram_style = "block" ... using LUTRAM
 *      and the banks are built from ~1678 LUTs of REPLICATED distributed RAM.
 *   2. The 2026-09-02 captures put the fault in a same-cycle read/write window on
 *      exactly these arrays, and today nothing but the operand mux covers that
 *      collision -- there is no RAM-level bypass.  AMD documents a bug class where
 *      synthesized hardware diverges from RTL simulation on RAM address collisions,
 *      with rw_addr_collision as the documented remedy (UG901 RAM_STYLE; see also
 *      beyond-circuits.com 2019/10 "RAM address conflicts and a Vivado synthesis
 *      bug").  That matches the shape of this bug: reproduces on silicon, will not
 *      reproduce in 1.24e9 Verilator cycles.
 * If the fault survives this, the whole RAM-collision class is eliminated rather
 * than merely suspected. */

`define RF_RAM_STYLE         (* ram_style = "block" *)

/* CP0 PRId (processor identification) values. imp field is bits [15:8];
 * the R4000 family shares imp=0x04 and is distinguished by the revision byte. */
`define PRID_R4000  32'h00000400   /* imp 0x04, rev 0x00 */
`define PRID_R4400  32'h00000440   /* imp 0x04, rev 0x40 */
`define PRID_R4600  32'h00002020   /* imp 0x20, rev 0x20 */
`define PRID_R10000 32'h00000900   /* imp 0x09, rev 0x00 */
/* IRIX /unix branches on PRId.IMP in `start`: imp 0x20 (R4600) takes the
 * Indy per-CPU init path; imp 0x04 (R4000/R4400) falls through to a different
 * cache/TLB-refill path that diverges before the KPTEBASE page-table backing
 * (MAME_QUESTIONS.md Q5). The old R4000/R4400 divergence turned out to be a
 * since-fixed TLB bug: R4400 now reaches the SCSI scan, and unlike R4600 (fixed
 * 32-byte L1 line) its Config DB bit lets IRIX manage 16-byte lines matching
 * r9999's LG_L1D_CL_LEN=4. Present R4400. */
/* Which MIPS cache-coherency attributes (xkphys VA[61:59], EntryLo C) cache.  The R4400
 * model caches only CCA 3 (cacheable noncoherent: what IRIX/Linux on an Indy use).  The
 * R10000's coherent CCAs 4 (exclusive) and 5 (exclusive-on-write) are cacheable too and,
 * with one CPU, behave as 3 -- and the IP28 kernel runs at xkphys CCA 5 (0xa8...): as
 * uncached it ran wholly uncached, half-aliased with its CCA 3 K2 mappings. */
`ifdef ENABLE_R10000
`define CCA_CACHED(c) (((c) == 3'd3) || ((c) == 3'd4) || ((c) == 3'd5))
`else
`define CCA_CACHED(c) ((c) == 3'd3)
`endif

/* RAM: the low 512 MB of physical space.  A hidden-space access is cached only
 * there (l1d.sv): anything else is accessed uncached, so it reaches the bus only
 * from the ROB head.  (The out-of-order core issues cached misses speculatively;
 * a wrong-path line fill from a device would have side effects.) */
`define RAM_PA(pa) ((pa) < `PA_WIDTH'(36'h20000000))

`ifdef ENABLE_R10000
/* IP28: an R10000 rev 2.5 (0x0925, as IRIS and indysim report; the IP28 kernel
 * panics in r1nk_perf_architecture on an R4400 PRId), its FPU (FIR imp 0x09), and
 * the R10000 Config layout: IC = DC = 32 KB [31:29]/[28:26], BE [15], SB = 128-byte
 * secondary lines [13], SS = 0 (512 KB) [18:16], K0 = 2.  SS must be at least the
 * L2's real size: the kernel's index-op sweep (l2.sv MEM_BLK_IDX) covers what
 * Config claims. */
`define PRID_VALUE  32'h00000925
`define FIR_VALUE   32'h00000900
`define CONFIG_VALUE 32'h6c00a002
`else
`define PRID_VALUE  `PRID_R4400
`define FIR_VALUE   32'h00000500   /* imp 0x05 (R4000 FPU), rev 0 */
`define CONFIG_VALUE 32'h0002e483  /* see exec.sv CP0 'd16 */
`endif

/* BTB (l1i.sv): the only thing that identifies a control transfer at fetch.  Four
 * banks, one per instruction slot of a 16B fetch line (pc[3:2]), each 2^LG_BTB_SZ
 * entries indexed by the line address pc[LG_BTB_SZ+3:4] and tagged with the next
 * BTB_TAG_W pc bits.  The default tag is the whole rest of the pc, so an entry
 * hits only on the pc it was trained on; a narrower tag trades false hits (on a
 * non-branch, caught by decode_uisa.sv) for storage. */
`define LG_BTB_SZ 7
`ifndef BTB_TAG_W
`define BTB_TAG_W (`M_WIDTH - 4 - `LG_BTB_SZ)
`endif
/* mini-ITTAGE: one tagged indirect-target table over the PC-indexed BTB (see l1i.sv) */
`define LG_ITT_SZ 8
`define ITT_TAG_W 9

/* control-transfer type: decoded (uop / ROB br_type), handed to the l1i at retire
 * (branch_type) and kept in each BTB entry */
typedef enum logic [2:0] {
   BT_NONE   = 3'd0,
   BT_COND   = 3'd1,   /* b.<cond>: the PHT predicts the direction */
   BT_UNCOND = 3'd2,   /* jal: always taken, direct */
   BT_CALL   = 3'd3,   /* call: pushes the return stack */
   BT_RET    = 3'd4,   /* ret: target from the return stack */
   BT_IND    = 3'd5,   /* jalr / bx: target from the ITT, else the BTB */
   BT_NOTBR  = 3'd7    /* not a control transfer, but fetch predicted it taken (a
			* BTB false hit): retire invalidates the entry */
} br_type_t;

/* Poison for a COLD/INVALID branch-target prediction (no longer produced by the
 * tagged BTB; the core's null-target debug checks still look for it).  MUST NOT be zero.
 *
 * The tagless BTB returns its "no entry" value straight into n_pc with no
 * validity check at the use site, so every cold indirect call speculatively
 * fetches it.  With that value = 0, a wild jump to 0 is AMBIGUOUS: it looks
 * identical to a genuine NULL function pointer in the program (which is what
 * the 2026-08-24 __split_vma oops looked like).  A distinct poison separates
 * the two in a crash dump: land here => the PREDICTOR produced it; land on 0
 * => it was real data.
 *
 * Kept in USER space and 4-byte aligned ON PURPOSE.  A kernel-space poison
 * would turn the routine cold-indirect speculative fetch from a TLB miss into
 * a privilege AdEL, changing the fault class in exactly the squash window
 * under investigation; an unaligned one may not fault cleanly at all (see the
 * Sail conformance gap on address-errors for out-of-range fetch). */
`define BTB_POISON_PC 32'hdeadcafc

typedef enum logic [5:0] {
   MEM_LB   = 6'd0,
   MEM_LBU  = 6'd1,
   MEM_LH   = 6'd2,
   MEM_LHU  = 6'd3,
   MEM_LW   = 6'd4,
   MEM_SB   = 6'd5,
   MEM_SH   = 6'd6,
   MEM_SW   = 6'd7,
   MEM_LDSTUB = 6'd8,  /* SPARC ldstub: old byte back, 0xff written (one l1d RMW) */
   MEM_SWAP = 6'd9,    /* SPARC swap: old word back, rd written (one l1d RMW) */
   MEM_CAS  = 6'd10,   /* SPARC casa: old word back; data {swap, compare}: the swap value
                        * written if the old word equals compare (one l1d RMW, cached only:
                        * never sent to the memory side) */
   MEM_LD   = 6'd14,
   MEM_SD   = 6'd15,
   MEM_INVL = 6'd24,   /* L2 line invalidate -- CACHE DMA-in drop; a dirty L2 line (or a dirty
                        * other-colour L1D copy found by the alias probe) is written back first */
   MEM_MOV  = 6'd25,   /* GPR<->FPR move: data carried in req.addr, echoed by L1D (no memory access) */
   MEM_WB   = 6'd26,   /* CACHE writeback-through: L2 hit -> flush line to DRAM + invalidate;
                        * L2 miss -> write the carried data straight to DRAM (so a CACHE
                        * D-writeback reaches memory instead of sitting dirty in L2) */
   MEM_CHWB    = 6'd27, /* CACHE D Hit-Writeback: mem-pipe (dtlb-translated) per-line op */
   MEM_CHWBINV = 6'd28, /* CACHE D Hit-Writeback-Invalidate (mem-pipe) */
   MEM_CHINV   = 6'd29, /* CACHE D Hit-Invalidate, no WB (DMA-in drop; mem-pipe) */
   MEM_SNOOP_INVL = 6'd30, /* DMA-coherence snoop: drop the L2 line, DISCARD even if dirty
                           * (a stale prior-owner dirty line must not clobber DMA data), and
                           * emit NO L1 response (the request came from the snoop FIFO, not an L1) */
   MEM_PGDROP = 6'd31, /* injected page drop (XPG_INV, after a DMA deposit): drop the L2 line
                        * WITHOUT writeback and ack the L1D; rsp_data[0] = the line was dirty
                        * (never expected: the pre-transfer XPG_WBINV cleaned the page) */
   /* R10000 secondary-cache ops (CA_BLK_*): one request for the 128-byte block at
    * PA & ~0x7f, sequenced by the L2.  L1 -> L2 only: the L2's memory-side opcode
    * stays 5 bits and never carries these. */
   MEM_BLK_WBINV = 6'd32,  /* Hit WB-Inv S (0x17) */
   MEM_BLK_INV   = 6'd33,  /* Hit Inv S (0x13): drop, no writeback */
   MEM_BLK_IDX   = 6'd34,  /* Index WB-Inv S (0x03): the sets the address indexes */
   /* the 68040's MOVE16 (uisa mov16, exec.sv S_MOV16): one LSU entry, two
    * passes.  MEM_M16R reads the source line into the l1d's line buffer
    * (r_m16_buf) and answers with a wakeup (no ROB completion); the LSU then
    * re-issues the entry as MEM_M16W, which writes the buffer over the whole
    * destination line and completes.  L1 only: the L2 sees MEM_LW / MEM_SW. */
   MEM_M16R      = 6'd35,
   MEM_M16W      = 6'd36
} mem_op_t;

/* Where the 68040's CPUSHA (uisa cpush, all lines) stops.  Undefined (the
 * default): at the L2, the coherence point -- DMA snoops it and the L1I fills
 * through it (probing the L1D for a dirty copy), so every reader of memory in
 * this system sees the pushed data there: the L1D's dirty lines go to the L2
 * (MEM_SW) and neither the core's flush sequencer nor the L2 itself walks the
 * L2 (core_l1d_l1i.sv, l2.sv flush_no_l2; the walk is O(L2 size): 64K lines
 * in the sim build, ~67K cycles a CPUSHA).  Defined: through to DRAM, for a
 * bus master that reads DRAM around the L2 (the whole-L2 flush follows).
 * One difference: a dirty line of write-ignoring memory (a store to ROM on a
 * copyback page, as Mac OS's ROM makes) stays in the L2, where the 68040's
 * push would have gone to the bus and been dropped -- as an L1D eviction's
 * already does.  CPUSHL / CPUSHP always go through to DRAM (MEM_WB /
 * MEM_INVL per line; top.cc checks DRAM after them) */
//`define CPUSH_TO_DRAM

/* What a MIPS CACHE instruction does to this core's caches.  The encodings
 * (insn[20:16]) differ by CPU -- decode_mips.sv maps them with one table per CPU
 * model (r4400_cache_act / r10k_cache_act, chosen by ENABLE_R10000) -- and
 * everything past decode sees only these actions.  CA_I_LINE_INV..CA_D_LINE_INV
 * are the serializing retire-time actions the ROB carries (kept in the low two
 * bits); CA_NOP and the CA_D_HIT_* become a NOP uop and the CHINV/CHWBINV/CHWB
 * mem uops in decode.  CA_BLK_* are the R10000 secondary-cache ops: a 128-byte L2
 * block, inclusive of the L1s. */
typedef enum logic [3:0] {
   CA_NONE            = 4'd0,  /* not a CACHE op */
   CA_I_LINE_INV      = 4'd1,  /* invalidate the L1I set the EA indexes (both ways) */
   CA_D_LINE_WB       = 4'd2,  /* flush_cl: write back the L1D line at the EA */
   CA_D_LINE_INV      = 4'd3,  /* flush_cl: drop the L1D line at the EA, no writeback */
   CA_NOP             = 4'd4,  /* no cache effect (barrier, tag/data diagnostics, CDX) */
   CA_D_HIT_INV       = 4'd5,  /* CHINV mem uop: translated, drop the line */
   CA_D_HIT_WBINV     = 4'd6,  /* CHWBINV mem uop */
   CA_D_HIT_WB        = 4'd7,  /* CHWB mem uop */
   CA_BLK_INDEX_WBINV = 4'd8,  /* R10000 Index WB-Inv S: the 128 B block at the index */
   CA_BLK_HIT_INV     = 4'd9,  /* R10000 Hit Inv S: the 128 B block, translated */
   CA_BLK_HIT_WBINV   = 4'd10, /* R10000 Hit WB-Inv S */
   CA_UISA            = 4'd11  /* uisa cpush / cinv: the action is the uop's ucache */
} cache_act_t;

/* uisa cpush / cinv (68040 CPUSH / CINV; decode_uisa.sv): which caches, over what,
 * and whether dirty L1D data is pushed (cpush) or discarded (cinv).  scope: 0 the
 * 16-byte line at the address, 1 its 4 KB page, 2 (and 3) the whole cache. */
typedef struct packed {
   logic       push;
   logic [1:0] scope;
   logic       icache;
   logic       dcache;
} ucache_t;

/* MIPS R10000 exception ordering 
* Cold Reset (highest priority)
* Soft Reset
* Nonmaskable Interrupt (NMI)‡
* Cache error –– Instruction cache*
* Cache error –– Data cache*
* Cache error –– Secondary cache*
* Cache error –– System interface*
* Address error –– Instruction fetch
* TLB refill –– Instruction fetch
* TLB invalid –– Instruction fetch
* Bus error –– Instruction fetch
* Integer overflow, 
* Trap, 
* System Call,
* Breakpoint, 
* Reserved Instruction, 
* Coprocessor Unusable
* Floating-Point Exception
* Address error –– Data access
* TLB refill –– Data access
* TLB invalid –– Data access
* TLB modified –– Data write
* Watch
* Bus error –– Data access
* Interrupt (lowest priority)
*/

typedef enum logic [4:0] {
 NO_ERROR = 5'd0,			   
 IC_ERROR = 5'd1,
 DC_ERROR = 5'd2,
 IA_ERROR = 5'd3, /* instruction address error */
 ITLB_REFILL_ERROR = 5'd4,
 ITLB_INVALID_ERROR = 5'd5,
 INSN_BUS_ERROR = 5'd6,
 INT_OVERFLOW = 5'd7,
 RESERVED_INSN = 5'd8,
 COPROC_UNUSABLE = 5'd9,
 FP_EXCEPTION = 5'd10,
 DA_ERROR = 5'd11, /* data address error */
 DTLB_REFILL_ERROR = 5'd12,
 DTLB_INVALID_ERROR = 5'd13,
 DTLB_MODIFIED_ERROR = 5'd14,
 DATA_BUS_ERROR	= 5'd15,
 BR_MISPREDICT = 5'd16			  
} exception_t;


function logic [31:0] bswap32(logic [31:0] in);
`ifdef BIG_ENDIAN
   return {in[7:0], in[15:8], in[23:16], in[31:24]};
`else
   return in;
`endif
endfunction

function logic [15:0] bswap16(logic [15:0] in);
`ifdef BIG_ENDIAN
   return {in[7:0], in[15:8]};
`else
   return in;
`endif
endfunction

function logic sext16(logic [15:0] in);
`ifdef BIG_ENDIAN
   return in[7];
`else
   return in[15];
`endif
endfunction

function logic [`M_WIDTH-1:0] sign_extend32(logic [31:0] in);
   logic [`M_WIDTH-1:0]	x;
   x = {   {(`M_WIDTH-32){in[31]}}, in};
   return x;
endfunction // is_mult

function logic [`M_WIDTH-1:0] zero_extend32(logic [31:0] in);
   logic [`M_WIDTH-1:0]	x;
   x = {   {(`M_WIDTH-32){1'b0}}, in};
   return x;
endfunction // is_mult

`endif
//`define GHOST_DEBUG 1  // TLB side-effect trace (spray bug diagnosis)
//`define CHOP_DEBUG 1  // l1d mem-pipe CACHE-op trace

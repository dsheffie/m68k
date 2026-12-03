`include "machine.vh"
`include "rob.vh"
`include "uop.vh"
`include "fe_seq.vh"
`include "pla68k_cf.vh"

/* fe_cxx: the 68k front end as a C++ model (fe68k.cc) behind DPI, with the
 * core-side interface of fe_uisa.sv (core.sv's fe_* / be_* port comment) and
 * the l1i's restart handshake.  docs/FE68K.md is the design.
 *
 * The C++ model is clocked once a cycle (fe68k_tick, at the clock edge) with
 * what a real front end would see that cycle, and its outputs are flops here
 * (r_*), so every signal crossing the DPI boundary is one a hardware front end
 * would drive or receive:
 *
 *   to the model (this cycle's values)
 *     ack0 / ack1           the decode queue took field lane 0 / 1 (below)
 *     dq_clear              the decode queue was cleared (be_dq_clear)
 *     dec_active / dec_hold be_dec_active / be_dec_hold
 *     restart_valid / _pc / _mc  a back-end redirect: the pc and whether it
 *                           is a millicode-ROM address (FE68K.md decision 5;
 *                           core.sv restart_mc, from the restarting uop's mc
 *                           and insn_end).  restart_valid is a level the core
 *                           holds past the ack: the model takes it once
 *     exc_req / exc_pc      S6: the back end trapped the 68k instruction at
 *                           exc_pc (core.sv w_m68k_assist: in m68k mode only
 *                           the PLA's own trap, a guest divide's zero divisor)
 *                           and restarts at it; the front end re-runs it through
 *                           its millicode routine (divw / divl), which raises the
 *                           zero-divide exception (the zero-divide assist).
 *                           be_exc_req a cycle late (r_exc_req), when be_exc_pc
 *                           (the core's r_trap_pc) holds the pc
 *                           W5: exc_req is 2 for the access-fault assist (a
 *                           guest access fault at the ROB head, be_exc_acc[0]):
 *                           the front end enters the `exception` routine with
 *                           vector 2 at exc_pc (the 68k instruction's pc); 3
 *                           when the faulting uop was millicode (be_exc_acc[1]:
 *                           a fault inside an exception or interrupt routine,
 *                           by exc_upc, the uop's millicode pc, is q800sim's
 *                           double fault, a stop)
 *     irq_level             S6: be_irq_level, the pending interrupt level above
 *                           the committed SR mask (core.sv: the IPL pins against
 *                           r_gsr_i), 0 if none: the front end takes it at the
 *                           next 68k instruction boundary it decodes
 *     I-cache invalidate    S6: the L1I's invalidate port: valid (r_inv_valid,
 *                           taken from the core's request pulse ic_inv_req and
 *                           held until the ack), op (0 line, 1 page, 2 all: the
 *                           cpush / cinv scope, core.sv flush_l1i_scope) and the
 *                           address (core.sv flush_cl_addr)
 *     ifetch rsp            valid, tag, line address and the 16 bytes
 *     retired branch        the core's retire-time branch report (core.sv
 *                           branch_*, the l1i's training port in uisa mode):
 *                           valid, pc, target (the next pc it went to), taken,
 *                           type (br_type_t, unused: the model keeps each
 *                           branch's class in its bpu table), fault (it was
 *                           mispredicted: a restart follows) and the bpu index
 *                           the model gave the branch uop
 *   from the model (next cycle's, registered here)
 *     two field lanes       valid, op (uisa_pkg uisa_op_t), rd, rs1, rs2,
 *                           imm (32 bits), pc, npc, eoi, prediction (taken,
 *                           target), bpu index (LG_BPU_TBL_SZ bits: rides to
 *                           the retired-branch report), mc (pc / npc are
 *                           millicode addresses) and insn_end (the 68k
 *                           instruction ends here: uop.vh), and pair (the
 *                           lanes are one ICQ instruction)
 *     restart_ack           the redirect is taken (a pulse, as the l1i's)
 *     ifetch req            valid, tag, 16-byte line address: an L1I fill
 *     irq_ack / _level      S6: the interrupt acknowledge (a pulse): the
 *                           interrupt routine the front end entered for that
 *                           level has retired (its gexit's retire report), so
 *                           the source drops its request (top.cc)
 *     ic_inv_ack            S6: the L1I has done the invalidate (a pulse; it
 *                           completes the core's flush request:
 *                           core_l1d_l1i.sv)
 *
 * The fetch port fills through the L2's L1I port (core_l1d_l1i.sv, as uisa
 * mode's l1i does; the l1i is idle in m68k mode): the model's line requests
 * queue here (ifq) and go to the L2 one at a time, in order (ifill_req: a
 * pulse, the physical line address held until the answer; a whole-line
 * MEM_LW, cacheable), and each answer goes back to the model with its tag.
 * The L2 makes the fill coherent: a line dirty in the L1D comes from the L1D
 * (the L2 probes it at the colour it records), one dirty in the L2 from the
 * L2.  (It read the RTL's DRAM image directly until FETCH-L2, FE68K.md: a
 * signal trampoline written to the user stack was fetched stale.)  S6: the
 * model's L1I (4 KB, 4-way, 16-byte lines, with predecode: fe68k.cc) is
 * filled through it, so only misses pay the latency.  The L1I is inclusive
 * in the L2: the L2's L1I drops (l2_drop: a line, or a 128-byte block, before
 * the L2 replaces or writes around one the L1I may hold) reach the model too.
 * It is not coherent with stores otherwise (the 68040's contract): CPUSH /
 * CINV of the I-cache reach it through the invalidate port.
 *
 * Fields -> uop is decode_uisa.sv's uisa_uop on uisa_attrs(op) (uisa_pkg, the
 * spec's attributes of op) plus the fields: one spec drives this path and the
 * encoding path.  Here it takes GUEST_JR: a gjr (68k JMP / JSR / RTS, lowered
 * by the model: fe68k_scope.hh) is the indirect jump to rs1 + imm, where the
 * uisa encoding path keeps it illegal.  A writeback store (st.N.pre / .post) is two core uops (the
 * store, then the base update): in field lane 0 it takes both core lanes as a
 * pair; in field lane 1 it waits for the next cycle (fe_uisa's dec1 rule).
 * S7: unless no_fold, a writeback store is ONE core uop with its base update
 * folded in (uop.vh bdst), and a lane's bwb attribute (FO_BWB: the model
 * folded a flow's `addi An, An, k` into the load or store beside it,
 * fe68k_scope.hh fold_bwb) gives a plain access the same base update.
 * The 68k instruction's eoi goes on its last core uop.  (S5: a long flow --
 * MOVEM, long index and bitfield forms -- arrives as several ICQ
 * instructions, each with its eoi, the last with insn_end; no new signal.)
 *
 * 4-uop decode (dec68k.sv): the raw instruction queue's decode register
 * gives up to four field lanes a cycle, all of them written: each becomes one
 * core uop, or two for a writeback store, packed into the core's four write
 * slots (fe_push, fe_n; the accept reserved the room).  The model learns how
 * many field uops were written (fe68k_tick ack0) at the edge.
 *
 * Millicode (S4) is decode-side state here, as in fe_uisa, not the model's:
 * the return-stack depth r_dec_csp that call / ret decode with (reloaded from
 * be_arch_csp at every queue clear) and the rdg / wrg replay index r_gidx
 * (be_gidx_valid / be_gidx / be_gidx_pc), matched to a millicode lane at
 * that pc.  S6: be_exc_req / be_exc_pc are the zero-divide assist's, the
 * rest of be_exc_* (the SPARC trap injection) unused. */
module fe_cxx(clk,
	      reset,
	      m68k_mode,
	      no_fold,
	      pla_only,
	      mc_crack,
	      /* front end -> back end (core) */
	      fe_push,
	      fe_n,
	      fe_exc_pending,
	      /* back end (core) -> front end */
	      be_dq_free,
	      be_dq_clear,
	      be_dec_active,
	      be_dec_hold,
	      be_arch_csp,
	      be_gidx_valid,
	      be_gidx,
	      be_gidx_pc,
	      be_xflush_req,
	      be_xflush_op,
	      be_exc_req,
	      be_exc_pc,
	      be_exc_acc,
	      be_exc_upc,
	      be_exc_mis,
	      be_exc_unc,
	      /* S6: interrupts, and the L1I's invalidate port */
	      be_irq_level,
	      irq_ack,
	      irq_ack_level,
	      ic_inv_req,
	      ic_inv_op,
	      ic_inv_addr,
	      ic_inv_ack,
	      /* W6: the I side's MMU */
	      g_mmu_regs,
	      atc_flush,
	      be_gsr_s,
	      be_gsr_busy,
	      be_iwalk_ok,
	      iwalk_req,
	      iwalk_va,
	      iwalk_sup,
	      iwalk_ack,
	      iwalk_rsp_valid,
	      iwalk_rsp_fault,
	      iwalk_rsp_mmusr,
	      iwalk_rsp_pa,
	      /* FETCH-L2: the L2's L1I port, and its L1I drops */
	      ifill_req_valid,
	      ifill_req_addr,
	      ifill_req_nc,
	      ifill_rsp_valid,
	      ifill_rsp_bad,
	      ifill_rsp_data,
	      ifill_drained,
	      l2_drop_req,
	      l2_drop_addr,
	      l2_drop_line,
	      /* the retired-branch report (the l1i's in uisa mode) */
	      branch_pc_valid,
	      branch_pc,
	      branch_target,
	      took_branch,
	      branch_type,
	      branch_fault,
	      branch_bpu_idx,
	      retire_frec,
	      branch_npc,
	      branch_frec,
	      branch_mc,
	      /* the restart handshake (the l1i's in uisa mode) */
	      restart_pc,
	      restart_mc,
	      restart_irq,
	      restart_valid,
	      restart_ack);
   import uisa_pkg::*;

   input logic clk;
   input logic reset;
   input logic m68k_mode;
   /* S7: base-update folding off (top.cc --no-fold, uop.vh CRACK_NOFOLD_M68K):
    * writeback stores cracked into store + addi again.  (The lanes' bwb is the
    * model's, which top.cc's --no-fold turns off too: fe68k::set_fold) */
   input logic no_fold;
   /* PLA-only mode: no slow path (dec68k.sv) */
   input logic pla_only;
   /* B0, test-only (top.cc --crack 2 / 4 with --m68k): crack millicode words'
    * guest loads / stores into two uops (uop.vh CRACK_LD / CRACK_ST), so a
    * routine's access through a noncachable page is a flow (GFAULT_FLOW, the
    * serialized re-run at a millicode pc).  The ROM has no multi-uop guest
    * access otherwise.  68k (PLA) uops are never cracked */
   input logic [5:0] mc_crack;

   /* the core's decode queue (core.sv): fe_push[0..fe_n-1] written, no ack */
   output uop_t	      fe_push[4];
   output logic [2:0] fe_n;
   output logic	      fe_exc_pending;

   input logic [`LG_DQ_ENTRIES:0] be_dq_free;
   input logic	      be_dq_clear;
   input logic	      be_dec_active;
   input logic	      be_dec_hold;
   input logic [2:0]  be_arch_csp;
   input logic	      be_gidx_valid;
   input logic [4:0]  be_gidx;
   input logic [`M_WIDTH-1:0] be_gidx_pc;
   input logic	      be_xflush_req;
   input opcode_t     be_xflush_op;
   input logic	      be_exc_req;
   input logic [`M_WIDTH-1:0] be_exc_pc;
   input logic [1:0]  be_exc_acc;   /* W5: [0] an access fault (enter vector 2), [1] in millicode */
   input logic [`M_WIDTH-1:0] be_exc_upc;   /* W5: the faulting uop's pc (its millicode address if [1]) */
   /* MA: a misaligned access's serialized re-run at be_exc_pc (a millicode pc
    * if be_exc_acc[1]): exc_req 4 (5 in millicode) to the model, which
    * splits the re-run's accesses into byte pieces */
   input logic 	      be_exc_mis;
   /* U1: B0's serialized re-run of the 68k instruction at be_exc_pc: exc_req
    * 6 to the model (its uncached predictor, and the uncached routine) */
   input logic 	      be_exc_unc;
   input logic [2:0]  be_irq_level;
   output logic	      irq_ack;
   output logic [2:0] irq_ack_level;
   input logic	      ic_inv_req;
   input logic [1:0]  ic_inv_op;
   input logic [31:0] ic_inv_addr;
   output logic	      ic_inv_ack;
   /* W6: the I side's MMU.  The front end's ITLB (fe68k.cc) matches the ITTs
    * itself and translates instruction fetch under TC.E (exec.sv's committed
    * MMU CSRs, g_mmu_regs; every atc_flush pulse empties it).  Fetch runs at
    * the committed S (be_gsr_s: function code 6 / 2) and waits while a gsr
    * writer is in the core (be_gsr_busy).  An ITLB miss asks the shared
    * 68040 walker (core_l1d_l1i.sv arbitrates it with the l1d): iwalk_req is
    * held (va, sup) until iwalk_ack; the response is one pulse.  The front
    * end asks only for the block decode waits on, with its own queues empty,
    * and the walk is granted only with be_iwalk_ok (nothing older in the
    * core) and the l1d drained, so no unretired store can change a table it
    * reads.  A faulting walk makes decode deliver one fault uop at the
    * instruction that needs the page: an II with mmu {fault, FT_GUEST,
    * GFAULT_WALK, at = the FC} and the faulting word's VA in imm (core.sv's
    * W5 access-fault assist) */
   output logic       ifill_req_valid;
   output logic [`PA_WIDTH-1:0] ifill_req_addr;
   /* the line is cache-inhibited (an ITT's or the page's CM 1x): the L2 reads
    * it uncached and keeps nothing; the model uses it once (fe68k.cc fill_rec nc) */
   output logic       ifill_req_nc;
   input logic 	      ifill_rsp_valid;
   /* every retired store has reached the L1D (core_l1d_l1i.sv: no retired
    * store still in the LSU, whose entry the l1d frees when it has written
    * it): a fill goes to the L2 only then, so its probe of the L1D sees what
    * the program has stored (code written without a CPUSH, then run:
    * smc_l2) */
   input logic 	      ifill_drained;
   input logic 	      ifill_rsp_bad;    /* an uncached fill answered with a bus error */
   input logic [127:0] ifill_rsp_data;
   input logic 	      l2_drop_req;
   input logic [`PA_WIDTH-1:0] l2_drop_addr;
   input logic 	      l2_drop_line;
   input g_mmu_regs_t g_mmu_regs;
   input atc_flush_t  atc_flush;
   input logic	      be_gsr_s;
   input logic	      be_gsr_busy;
   input logic	      be_iwalk_ok;
   output logic	      iwalk_req;
   output logic [31:0] iwalk_va;
   output logic	      iwalk_sup;
   input logic	      iwalk_ack;
   input logic	      iwalk_rsp_valid;
   input logic	      iwalk_rsp_fault;
   input logic [31:0] iwalk_rsp_mmusr;
   input logic [31:0] iwalk_rsp_pa;

   input logic	      branch_pc_valid;
   input logic [`M_WIDTH-1:0] branch_pc;
   input logic [`M_WIDTH-1:0] branch_target;
   input logic	      took_branch;
   input br_type_t    branch_type;
   input logic	      branch_fault;
   input logic [`LG_BPU_TBL_SZ-1:0] branch_bpu_idx;
   /* R1: the youngest retired uop's fetch record (core.sv retire_frec) */
   input logic [5:0] retire_frec;
   /* R2: the retired branch's end, fetch record and millicode bit */
   input logic [`M_WIDTH-1:0] branch_npc;
   input logic [5:0] branch_frec;
   input logic branch_mc;

   input logic [`M_WIDTH-1:0] restart_pc;
   input logic	      restart_mc;   /* restart_pc is a millicode-ROM address (decision 5) */
   input logic	      restart_irq;  /* B5: core.sv's wake from STOPPED: the interrupt first (to the model as restart_mc bit 1) */
   input logic	      restart_valid;
   output logic	      restart_ack;

`ifdef VERILATOR
   /* the model's clock: this cycle's inputs, then its outputs are read
    * (fe68k_out, the FO_* indices of fe68k.cc) */
   import "DPI-C" function void fe68k_tick(input int rst, input int ack0, input int ack1,
					   input int dq_clear, input int dec_active, input int dec_hold,
					   input int restart_valid, input int restart_pc, input int restart_mc,
					   input int exc_req, input int exc_pc, input int exc_upc, input int irq_level,
					   input int inv_valid, input int inv_op, input int inv_addr,
					   input int rsp_valid, input int rsp_tag, input int rsp_addr,
					   input int rsp_w0, input int rsp_w1, input int rsp_w2, input int rsp_w3,
					   input int br_valid, input int br_pc, input int br_target, input int br_took,
					   input int br_type, input int br_fault, input int br_bpu_idx);
   import "DPI-C" function int fe68k_out(input int idx);
   /* W6: this cycle's MMU inputs, before fe68k_tick */
   import "DPI-C" function void fe68k_mmu(input int tc, input int itt0, input int itt1, input int sup,
					  input int gsr_busy, input int walk_ok, input int flush,
					  input int ack, input int rsp_valid, input int rsp_fault,
					  input int rsp_mmusr, input int rsp_pa);
   /* FETCH-L2: an L1I drop from the L2 (a line, or its 128-byte block) */
   import "DPI-C" function void fe68k_l2_drop(input int addr, input int line);
   /* F1: the RTL L1I's answer to last tick's lookup, before fe68k_tick */
   import "DPI-C" function void fe68k_l1i_rsp(input int hit, input int w0, input int w1, input int w2, input int w3,
					     input int evict, input int inv_n, input int drop_n, input int tr, input int pa);
   /* F4b: the tick's fetch commands, for fetch68k (after fe68k_tick) */
   import "DPI-C" function void fe68k_f4_cmds(output bit [1023:0] v);
   /* F4c: fetch68k's view for decode, before fe68k_tick */
   import "DPI-C" function void fe68k_f4_view(input int qn, input bit [4*543-1:0] q, input bit [310:0] spec, input int lk,
					     input int lk_start, input int lk_ghr_lo, input int lk_ghr_hi, input int st,
					     input int st_line, input int st_sup, input int fpc);
   /* G2b: the decode pc for the next tick (after fe68k_tick), and
    * align68k's window and gdec68k's answer for last tick's (before it) */
   import "DPI-C" function void fe68k_gd_cmd(output bit [63:0] v);
   import "DPI-C" function void fe68k_h2(input int terms, input int pc);
   /* E2: the millicode ROM's read for the model's tick (v, address, two words) */
   import "DPI-C" function void fe68k_mc_words(input int v, input int a, input int w0, input int w1);
   /* H3: the RTL took the PLA record at pc (next: its next pc; bpu / tag:
    * the record's, br: it is a branch): the model follows it */
   import "DPI-C" function void fe68k_h3(input int pc, input int next, input int bpu, input int br, input int tag_lo,
					 input int tag_hi, input int kind);
   import "DPI-C" function void fe68k_gd_rsp(input int v, input int known, input int full, input int len,
					     input int route, input int cls, input int n, input bit [175:0] win,
					     input bit [191:0] rec, input bit [127:0] ver);
   /* R1: fetch68k's record table ({head, tail}), a lookup it held for a full
    * table, a retired index outside it (before fe68k_tick) */
   import "DPI-C" function void fe68k_fr(input int ht, input int stall, input int bad, input int ret);
   /* R2: decode's branch note for trn68k (after fe68k_tick), and trn68k's
    * training command for the check (after fe68k_tick, which made the
    * model's from the same report) */
   import "DPI-C" function void fe68k_note_cmd(output bit [63:0] v);
   /* D1: the RTL's decode pc and how it got it (before fe68k_tick) */
   import "DPI-C" function void fe68k_dp(input int pc, input int how);
   /* R3b: the verify stage's hand-over this cycle (before fe68k_tick) */
   import "DPI-C" function void fe68k_r3(input int rs_used, input int rs_fb, input int note_used, input int note_fb);
   import "DPI-C" function void fe68k_trn_chk(input int v, input int flags, input int cls, input int end_, input int target,
					     input int ghr_lo, input int ghr_hi);
   /* F3c: bp68k's answer to last tick's lookup, before fe68k_tick */
   import "DPI-C" function void fe68k_bp_rsp(input int hit, input int slot, input int cls, input int t0, input int t1,
					    input int t2, input int t3, input int dir, input int itp, input int itp_slot,
					    input int itp_tgt);
   /* R1: the uop sequencer's free slots (before fe68k_tick), and the flows
    * handed to it (after) */
   import "DPI-C" function void fe68k_seq_in(input int free_slots);
   import "DPI-C" function int fe68k_hand(input int f, input int k, input int field);
`endif

   /* the fetch queue: requests the model made, oldest first, the head's in
    * flight at the L2 when r_ifq_busy (more than FETCH_OUTSTANDING can be
    * queued: fills of a redirected stream stay until answered) */
   localparam IFQ = 16;
   /* fe68k_out indices: lane l's field k is 16 * l + k; then the rest */
   localparam FO_VALID = 0, FO_OP = 1, FO_RD = 2, FO_RS1 = 3, FO_RS2 = 4, FO_IMM = 5,
     FO_PC = 6, FO_NPC = 7, FO_EOI = 8, FO_PRED = 9, FO_PTGT = 10, FO_BPU = 11, FO_MC = 12, FO_END = 13, FO_TAG = 14,
     FO_BWB = 15, FO_TAG_HI = 24;
   localparam FO_PAIR = 32, FO_RESTART_ACK = 33, FO_REQ_VALID = 34, FO_REQ_TAG = 35, FO_REQ_ADDR = 36,
     FO_IRQ_ACK = 37, FO_IRQ_ACK_LEVEL = 38, FO_INV_ACK = 39, FO_IWALK_REQ = 40, FO_IWALK_VA = 41, FO_IWALK_SUP = 42,
     FO_REQ_NC = 43, FO_LK_VALID = 44, FO_LK_VA = 45, FO_LK_SUP = 46, FO_IF_VALID = 47, FO_IF_VA = 48,
     FO_IF_PA = 49, FO_LK_START = 50, FO_LK_GHR_LO = 51, FO_LK_GHR_HI = 52, FO_UP_CTL = 53, FO_UP_END = 54,
     FO_UP_GHR_LO = 55, FO_UP_GHR_HI = 56, FO_UP_TGT = 57, FO_NEXT_TAG = 58, FO_NEXT_TAG_HI = 59, FO_BPU_NEXT = 60,
     FO_MPC_NEXT = 61, FO_OWN_MC = 62, FO_MC_FREC = 63;

   /* the two field lanes: the uop sequencer's (uop_seq.sv, R1), fe_seq.vh's
    * fields.  bwb / binc: S7, the lane's base update (uop.vh bdst), a plain
    * load / store that also writes rs1 + sext(binc) to rs1 (FO_BWB: bit 16
    * valid, [15:0] binc); mis: MA, a byte piece of a split misaligned access
    * (uop.vh mis; FO_BWB bits 20:17); ifault / isup: W6, a fetch-fault uop
    * (FO_BWB bit 21) and its FC's S (bit 22); mc / iend: uop.vh mc and
    * insn_end; tag: the pipetrace tag (fe68k.cc fuop.tag), as the uop's
    * raw_insn, a Verilator-only debug word with no hardware counterpart,
    * which the core keeps per ROB entry and top.cc reads back at retire (the
    * checker reads raw_insn only in uisa mode) */
   /* the decode register's lanes (dec68k.sv): lane k's core slot w_s[k]
    * (pla68k_cf.vh), valid in w_lv[k], all written into the core's queue when
    * w_dwr */
   fe_cslot_t  w_s[4];
   logic       w_lv[4];
   logic       w_dwr;
   logic [2:0] w_dnfield;
   /* the decode output register: the queue entries the model handed this
    * cycle (fe68k_hand), written into the raw instruction queue at the next
    * edge, and its free entries (fe68k_seq_in) */
   logic [1:0] r_hand_n;
   logic [2:0] r_hand_len[2];
   logic [2:0] r_hand_clen[2];
   fe_lane_t   r_hand[2][4];
   /* what dec68k takes: a C++ piece as core slots and its core uop count
    * (Verilator: r_hand through uisa_uop, below; synthesis: the stub's) */
   fe_cslot_t  w_hslot[2][4];
   logic [2:0] w_hclen[2];
   logic [2:0] w_seq_free;
   /* PLA slice: a handed flow the sequencer expands from the PLA ROM (its
    * slot's uops stay zero): the record, base / len from the PLA map */
   logic       r_hand_pla[2];
   /* a front-end system piece (fe68k_hand 22: the reset sequence, a decode
    * stop): PLA-only mode lets it through */
   logic       r_hand_sys[2];
   pla_rec_t   r_hand_rec[2];
   logic 	r_iwalk_req, r_iwalk_sup;
   logic [31:0] r_iwalk_va;
   assign iwalk_req = r_iwalk_req;
   assign iwalk_va = r_iwalk_va;
   assign iwalk_sup = r_iwalk_sup;
   function automatic mmu_fault_t ifault_mmu(input logic sup);
      mmu_fault_t m;
      begin
	 m.fault = 1'b1;
	 m.ft = FT_GUEST;
	 m.level = GFAULT_WALK;
	 m.at = {sup, 2'b10};   /* the FC: 6 supervisor program, 2 user program */
	 ifault_mmu = m;
      end
   endfunction
   logic       r_restart_ack;
   logic       r_irq_ack;
   logic [2:0] r_irq_ack_level;
   /* the L1I's invalidate request register: taken from the core's request
    * pulse (ic_inv_req, op, address), held until the L1I acks */
   logic       r_inv_valid, r_inv_ack;
   /* be_exc_req a cycle later, when be_exc_pc (core.sv r_trap_pc, latched
    * with the trap) holds the trapped instruction's pc; the restart at it
    * comes later still (WRITE_EPC, then the drain) */
   logic       r_exc_req;
   logic       r_exc_mis;
   logic       r_exc_unc;
   logic [1:0] r_inv_op;
   logic [31:0] r_inv_addr;
   /* F1 / F2: the model's fetch lookup, by the line's VA and S (itlb68k
    * translates it and l1i68k looks it up in this cycle; the model takes the
    * answer at its next tick), and the ITLB fill the model kept from a walk */
   logic       r_if_valid;
   logic [31:0] r_if_va;
   logic [31:0] r_if_pa;
   /* F3c: the predictors' lookup (with r_lk_*: the block's start in the line
    * and the history at it) and their training port (a retired 68k branch:
    * the model's retire_branch) */
   logic [8:0] 	r_up_ctl;
   logic [31:0] r_up_end, r_up_tgt;
   logic [47:0] r_up_ghr;
   logic [3:0] 	w_bp_hit;
   logic [11:0] w_bp_slot, w_bp_cls;
   logic [127:0] w_bp_tgt;
   logic [7:0] 	 w_bp_dir;
   logic 	 w_itp_hit;
   logic [2:0] 	 w_itp_slot;
   logic [31:0]  w_itp_tgt;
   /* F4c: fetch68k -- the lookup and the fill request it drives, its view
    * for the model's decode, and the commands the model's last tick made */
   logic 	 r_f4_v;
   logic [1023:0] r_f4_cmd;
   /* G2b: the decode pc (fe68k_gd_cmd), the aligner's window from fetch68k's
    * blocks (stage A's view, the one decode sees), the general decoder's
    * answer, and the window it decoded (for the check) */
   logic 	 r_gd_pc_v;
   logic [31:0]  r_gd_pc;
   /* D1: the decode pc's register (r_dpc).  Each cycle it moves as the
    * model's last tick moved dpc (r_dp_ev, fe68k_gd_cmd: 0 held, 1 decode
    * took the instruction at r_dpc, 2 set to the model's pc r_dp_mpc): a
    * take's next pc is the verify stage's (its prediction's target, else
    * npc), a 68k restart's the core's restart pc.  D1b: n_dpc is the pc the
    * aligner and the general decoder take this cycle (r_gd_pc, the model's,
    * only checks it: fe68k_dp).  Its loop -- the length ROM's answer, the
    * verify stage's npc / target, this mux, the aligner's shift, the
    * decoder's window and ROM address -- is the front end's critical loop
    * (timing deferred) */
   logic [31:0]  r_dpc, n_dpc, r_dp_mpc, r_rs_pc;
   logic [1:0] 	 r_dp_ev;
   logic 	 r_rs_new, n_rs_new, r_rs_held, n_rs_held, r_rs_mc;
   logic [2:0] 	 t_dp_how;
   logic [175:0] w_al_win, r_al_win;
   logic [4:0] 	 w_al_n, r_al_n;
   logic 	 w_al_taken_end, w_al_fault_end;
   logic [5:0] 	 w_al_n0, w_al_n1, r_al_n0, r_al_n1;
   /* G2c: the record former's inputs (the decode stage's registers: the
    * pc, the window's first three blocks) and its record */
   logic [31:0]  r_gd_pc2;
   logic [3*543-1:0] r_al_blk;
   logic [15:0]  w_rc_op;
   logic [63:0]  w_rc_w;
   logic [31:0]  w_rc_npc, w_rc_rec_tgt, w_rc_dtgt;
   logic 	 w_rc_rec_v, w_rc_rec_tk, w_rc_dtgt_v;
   logic [2:0] 	 w_rc_rec_cls;
   /* R3: the verify stage's decision (rec68k), with stage A's history
    * registered beside the blocks */
   logic [310:0] r_al_spec;
   logic [2:0] 	 w_vf_cls;
   logic 	 w_vf_direct, w_vf_pred, w_vf_rs_v, w_vf_rs_tk, w_vf_rs_incl, w_vf_bogus;
   logic 	 w_vf_btb, w_vf_pht, w_vf_ind, w_vf_rts, w_jr_jump;
   logic [31:0]  w_vf_ptgt, w_vf_rs_tgt;
   logic [1:0] 	 w_vf_bi, w_vf_rs_hop;
   logic [4:0] 	 w_vf_frec;
   logic [2:0] 	 w_vf_slot;
   logic [31:0]  w_ret_top;
   logic 	 w_ret_top_v;
   /* R3b: the verify stage's decision is this cycle's when the general
    * decoder answered for the pc decode took (the model's chk, on its note
    * and resteer); its note then goes to the record */
   logic 	 w_vf_ok, w_vf_used, w_vf_fb, w_nt_rtl;
   logic [4:0] 	 w_nt_frec;
   logic [2:0] 	 w_nt_slot, w_nt_cls;
   logic 	 w_nt_ppred, w_nt_btb, w_nt_pht, w_nt_ind, w_nt_rts;
   logic [31:0]  w_nt_ptgt;
   logic 	 w_gd_v, w_gd_known, w_gd_full, w_gd_pla;
   /* H2 (FE68K.md "H"): the RTL's take of a PLA record at the decode pc
    * (r_gd_pc2), this cycle: the general decoder answered and knows it, the
    * length ROM's pla bit, nothing of it the model's (r_h2_own: fe68k.cc
    * H2_OWN_*, from its last tick, before its decode), room in the raw
    * instruction queue, no restart or queue clear.  H2 only compares it
    * with the model's (fe68k_h2) */
   logic [6:0] 	 r_h2_own;
   logic 	 w_h2_rs, w_h2_take;
   logic [23:0] w_h2_terms;
   /* H3: the take is authoritative (w_take = w_h2_take): its record
    * (w_dt_rec: rec68k's body, the verify stage's prediction, the model's
    * next bpu index and tag -- r_bpu_next / r_next_tag, its last tick's --
    * and the PLA map's base / len) goes to dec68k's hand port in place of
    * the model's (which hands nothing that cycle), fetch68k pops / resteers
    * for it in stage A (dt_*), and the decode pc moves to its next pc.  The
    * model follows it at this edge (fe68k_h3) */
   logic 	 w_take, w_f4_flush;
   logic [2:0] 	 w_occ_free;
   pla_rec_t 	 w_dt_rec;
   pla_map_t 	 w_dt_map;
   logic [`LG_BPU_TBL_SZ-1:0] r_bpu_next;
   logic [63:0]  r_next_tag;
   /* E1 (FE68K.md "E"): the RTL enters a millicode routine itself
    * (w_mtake): the entry ROM's routine (gdec68k out_mce_*), x1-x4 and gpc
    * as two pieces of 4 and 1 addi lanes (w_ml), through the same
    * lane-to-slot path as the model's pieces (w_hl*: the lanes handed this
    * cycle, the RTL's entry or the model's) */
   logic 	 w_mtake, w_gd_mce_v, r_al_fault_end;
   pla_map_t 	 w_gd_map;   /* the opword's PLA map entry, read with the length ROM (gdec68k) */
   logic [14:0]  w_gd_mce;
   fe_lane_t 	 w_ml[5];
   fe_lane_t 	 w_hl[2][4];
   logic [2:0] 	 w_hl_len[2];
   logic [2:0] 	 w_hl_clen[2];
   logic 	 w_hl_pla[2];
   logic [1:0] 	 w_hl_n;
   /* E2 (FE68K.md "E2"): the millicode ROM (mc68k_rom.hex, gen_ild68k: the
    * routines' 8,192 words) and its read: at each edge, the word at the
    * routine pc the model's next tick decodes at (FO_MPC_NEXT) and the next,
    * registered, for that tick (fe68k_mc_words).  The model's sequencer
    * stands in for the uPC until E3 */
`ifndef MC_ROM_HEX
`define MC_ROM_HEX "mc68k_rom.hex"
`endif
   logic [32:0]  mc_rom [0:8191];   /* (bit 32: E3's plain bit) */
   initial $readmemh(`MC_ROM_HEX, mc_rom);
   logic 	 r_mcw_v;
   logic [31:0]  r_mcw_a;
   logic [32:0]  r_mcw0, r_mcw1;
   /* E3 (FE68K.md "E3"): the RTL takes the plain routine words at the pc the
    * model's tick left (the read's): w_e3_n of them (0-2), each one lane
    * (w_el) and one raw-queue entry, when nothing of the routine is the
    * model's (r_e3_own: fe68k.cc h3_own_mc, after its hand-over) */
   logic [5:0] 	 r_e3_own;
   logic [5:0] 	 r_mc_frec;
   logic [1:0] 	 w_e3_n;
   fe_lane_t 	 w_el[2];
   uisa_dec_t 	 w_ed[2];
   logic [1:0] 	 w_dhand_n;
   logic [2:0] 	 w_dhand_len[2];
   logic [2:0] 	 w_dhand_clen[2];
   logic 	 w_dhand_pla[2];
   logic 	 w_dhand_sys[2];
   pla_rec_t 	 w_dhand_rec[2];
   logic [4:0] 	 w_gd_len;
   logic [1:0] 	 w_gd_route;
   logic [3:0] 	 w_gd_cls;
   logic 	 w_lk_valid, w_lk_sup;
   logic [31:0]  w_lk_va;
   logic [47:0]  w_lk_ghr;
   logic 	 w_nlk_valid;
   logic [31:0]  w_nlk_start;
   logic [47:0]  w_nlk_ghr;
   logic 	 w_req_valid, w_req_nc;
   logic [3:0] 	 w_req_tag;
   logic [31:0]  w_req_addr;
   logic [2:0] 	 w_f4_qn;
   logic [4*543-1:0] w_f4_q;
   logic [310:0] w_f4_spec;
   logic [31:0]  w_f4_fpc;
   logic [8:0] 	 w_f4_st;
   logic [31:0]  w_f4_st_line;
   logic 	 w_f4_st_sup;
   logic [127:0] w_lk_words;
   logic       w_tr_hit, w_tr_untranslated, w_tr_nc;
   logic [31:0] w_tr_pa;
   logic       w_lk_hit;
   logic [127:0] w_lk_data;
   logic       w_l1i_evict;
   logic [8:0] w_l1i_inv_n, w_l1i_drop_n;

   logic [3:0] r_ifq_tag[IFQ];
   logic       r_ifq_nc[IFQ];
   /* F1: an I-cache invalidate came after the request: its line is not
    * installed (the model's inv_epoch) */
   logic       r_ifq_noinst[IFQ];
   logic [31:0] r_ifq_addr[IFQ];
   logic [4:0] r_ifq_n;
   logic       r_ifq_busy, r_ifq_issue;
   /* the answer, to the model at its next tick */
   logic       r_rsp_valid;
   logic [3:0] r_rsp_tag;
   logic       r_rsp_bad;
   logic [31:0] r_rsp_addr;
   logic [31:0] r_rsp_w[4];
   /* the fetch queue's next state: an answer pops the head (it goes to the
    * model at the next tick), the model's new request goes on the tail, and
    * the head is offered to the L2 (a one-cycle pulse) when none is out */
   logic [3:0] n_ifq_tag[IFQ];
   logic       n_ifq_nc[IFQ];
   logic       n_ifq_noinst[IFQ];
   logic [31:0] n_ifq_addr[IFQ];
   logic [4:0] n_ifq_n;
   logic       n_ifq_busy, n_ifq_issue, t_ifq_pop, t_ifq_over;
   always_comb
     begin
	t_ifq_pop = m68k_mode & r_ifq_busy & ifill_rsp_valid;
	n_ifq_n = r_ifq_n;
	t_ifq_over = 1'b0;
	for(int i = 0; i < IFQ; i++)
	  begin
	     n_ifq_tag[i] = r_ifq_tag[i];
	     n_ifq_nc[i] = r_ifq_nc[i];
	     n_ifq_noinst[i] = r_ifq_noinst[i] | r_inv_valid;
	     n_ifq_addr[i] = r_ifq_addr[i];
	  end
	if(t_ifq_pop)
	  begin
	     for(int i = 0; i < IFQ - 1; i++)
	       begin
		  n_ifq_tag[i] = r_ifq_tag[i + 1];
		  n_ifq_nc[i] = r_ifq_nc[i + 1];
		  n_ifq_noinst[i] = r_ifq_noinst[i + 1] | r_inv_valid;
		  n_ifq_addr[i] = r_ifq_addr[i + 1];
	       end
	     n_ifq_n = r_ifq_n - 5'd1;
	  end
	if(m68k_mode & w_req_valid)
	  begin
	     if(n_ifq_n == 5'(IFQ))
	       begin
		  t_ifq_over = 1'b1;
	       end
	     else
	       begin
		  n_ifq_tag[n_ifq_n[3:0]] = w_req_tag;
		  n_ifq_nc[n_ifq_n[3:0]] = w_req_nc;
		  n_ifq_noinst[n_ifq_n[3:0]] = r_inv_valid;
		  n_ifq_addr[n_ifq_n[3:0]] = w_req_addr;
		  n_ifq_n = n_ifq_n + 5'd1;
	       end
	  end
	n_ifq_busy = (r_ifq_busy & !t_ifq_pop) | r_ifq_issue;
	n_ifq_issue = m68k_mode & !n_ifq_busy & (n_ifq_n != 5'd0) & ifill_drained;
     end
   assign ifill_req_valid = r_ifq_issue;
   assign ifill_req_addr = `PA_WIDTH'({r_ifq_addr[0][31:4], 4'd0});
   assign ifill_req_nc = r_ifq_nc[0];

   /* F1: the L1I (fills from the fetch queue's head as their answers come;
    * the invalidate as the model takes it, r_inv_*; the L2's drops) */
   /* F2: the translation, in the lookup's cycle */
   itlb68k itlb(.clk(clk), .reset(reset),
		.lk_valid(m68k_mode & w_lk_valid), .lk_va({w_lk_va[31:4], 4'd0}), .lk_sup(w_lk_sup),
		.tc(32'(g_mmu_regs.tc)), .itt0(32'(g_mmu_regs.itt0)), .itt1(32'(g_mmu_regs.itt1)),
		.tr_hit(w_tr_hit), .tr_untranslated(w_tr_untranslated), .tr_nc(w_tr_nc), .tr_pa(w_tr_pa),
		.fill_valid(m68k_mode & r_if_valid), .fill_va(r_if_va), .fill_sup(r_if_va[0]), .fill_nc(r_if_va[1]),
		.fill_pa(r_if_pa), .flush(m68k_mode & atc_flush.valid));
   l1i68k l1i(.clk(clk), .reset(reset),
	      .rd_valid(w_nlk_valid), .rd_set(w_nlk_start[9:4]),
	      .lk_valid(m68k_mode & w_lk_valid & w_tr_hit & !w_tr_nc), .lk_pa(w_tr_pa),
	      .lk_hit(w_lk_hit), .lk_data(w_lk_data),
	      .fill_valid(t_ifq_pop), .fill_install(!r_ifq_nc[0] & !r_ifq_noinst[0] & !r_inv_valid),
	      .fill_addr({r_ifq_addr[0][31:4], 4'd0}), .fill_data(ifill_rsp_data),
	      .inv_valid(m68k_mode & r_inv_valid), .inv_op(r_inv_op), .inv_addr(r_inv_addr),
	      .inv_8k(g_mmu_regs.tc[14]),
	      .drop_valid(m68k_mode & l2_drop_req), .drop_addr(32'(l2_drop_addr)), .drop_line(l2_drop_line),
	      .st_evict(w_l1i_evict), .st_inv_n(w_l1i_inv_n), .st_drop_n(w_l1i_drop_n));
   /* F3c: the BTB and the TAGE, looked up with the L1I */
   bp68k bp(.clk(clk), .reset(reset),
	    .rd_valid(m68k_mode & w_nlk_valid), .rd_line({w_nlk_start[31:4], 4'd0}), .rd_ghr(w_nlk_ghr),
	    .lk_valid(m68k_mode & w_lk_valid), .lk_line({w_lk_va[31:4], 4'd0}), .lk_start(w_lk_va[3:0]),
	    .lk_ghr(w_lk_ghr),
	    .lk_btb_hit(w_bp_hit), .lk_btb_slot(w_bp_slot), .lk_btb_cls(w_bp_cls), .lk_btb_tgt(w_bp_tgt),
	    .lk_dir(w_bp_dir),
	    .up_valid(m68k_mode & r_up_ctl[0]), .up_end(r_up_end), .up_cond(r_up_ctl[1]), .up_ghr(r_up_ghr),
	    .up_took(r_up_ctl[2]), .up_btb(r_up_ctl[3]), .up_cls(r_up_ctl[6:4]), .up_target(r_up_tgt),
	    .up_ind(r_up_ctl[7]), .up_mis(r_up_ctl[8]),
	    .lk_itp_hit(w_itp_hit), .lk_itp_slot(w_itp_slot), .lk_itp_tgt(w_itp_tgt));
   /* F4b: the fetch unit, replaying the model's fetch a cycle behind it */
   always_comb
     begin
	for(int k = 0; k < 4; k++)
	  begin
	     w_lk_words[32*k +: 32] = bswap32(w_lk_data[32*k +: 32]);
	  end
     end
   /* R1: the fetch-record table's state (fe68k_fr) */
   logic [9:0] 	 w_fr_ht;
   logic 	 w_fr_stall, w_fr_bad;
   /* R2: records given, decode's branch notes, the training from records */
   logic 	 w_al_v;
   logic [4:0] 	 w_al_frec;
   logic [31:0]  w_al_line;
   logic [47:0]  w_al_ghr, w_ret_ghr, w_tu_ghr;
   logic [63:0]  r_note;
   logic 	 w_tu_v, w_tu_cond, w_tu_took, w_tu_btb, w_tu_ind, w_tu_mis;
   logic [2:0] 	 w_tu_cls;
   logic [31:0]  w_tu_end, w_tu_target;
   trn68k trn(.clk(clk), .reset(reset | !m68k_mode), .al_v(w_al_v), .al_frec(w_al_frec), .al_line(w_al_line),
	      .al_ghr(w_al_ghr), .note_v(r_note[47] | (w_take && (w_vf_cls != 3'd0))), .note_frec(w_nt_frec), .note_slot(w_nt_slot),
	      .note_cls(w_nt_cls), .note_ppred(w_nt_ppred), .note_btb(w_nt_btb), .note_pht(w_nt_pht),
	      .note_ind(w_nt_ind), .note_rts(w_nt_rts), .note_ptgt(w_nt_ptgt),
	      .rep_v(m68k_mode & branch_pc_valid), .rep_npc(32'(branch_npc)), .rep_target(32'(branch_target)),
	      .rep_took(took_branch), .rep_frec(branch_frec), .rep_mc(branch_mc), .ret_ghr(w_ret_ghr),
	      .ret_top(w_ret_top), .ret_top_v(w_ret_top_v), .jr_idx(w_rc_npc), .jr_jump(w_jr_jump),
	      .up_v(w_tu_v), .up_cond(w_tu_cond), .up_took(w_tu_took), .up_btb(w_tu_btb), .up_ind(w_tu_ind),
	      .up_mis(w_tu_mis), .up_cls(w_tu_cls), .up_end(w_tu_end), .up_target(w_tu_target), .up_ghr(w_tu_ghr));
   /* G2a: the general decoder, a shadow of the model's decode (fe68k_gd_rsp) */
   align68k al(.qn(w_f4_qn), .q(w_f4_q), .pc_v(r_gd_pc_v), .pc(n_dpc), .win(w_al_win), .n(w_al_n),
	       .n0(w_al_n0), .n1(w_al_n1), .taken_end(w_al_taken_end), .fault_end(w_al_fault_end));
   always_ff@(posedge clk)
     begin
	r_al_win <= w_al_win;
	r_al_n <= w_al_n;
	r_al_n0 <= w_al_n0;
	r_al_n1 <= w_al_n1;
	r_al_fault_end <= w_al_fault_end;
	r_al_blk <= w_f4_q[3*543-1:0];
	r_al_spec <= w_f4_spec;
	r_gd_pc2 <= n_dpc;
     end
   always_comb
     begin
	w_vf_ok = w_gd_v && w_gd_known;
	/* (H3: an RTL take's note is the verify stage's: w_take, a branch) */
	w_nt_rtl = (w_take && (w_vf_cls != 3'd0)) ||
		   (r_note[49] && w_vf_ok && (w_vf_cls != 3'd0) && (w_vf_frec == r_note[36:32]) && (w_vf_slot == r_note[39:37]));
	w_nt_frec = w_nt_rtl ? w_vf_frec : r_note[36:32];
	w_nt_slot = w_nt_rtl ? w_vf_slot : r_note[39:37];
	w_nt_cls = w_nt_rtl ? w_vf_cls : r_note[42:40];
	w_nt_ppred = w_nt_rtl ? w_vf_pred : r_note[43];
	w_nt_btb = w_nt_rtl ? w_vf_btb : r_note[44];
	w_nt_pht = w_nt_rtl ? w_vf_pht : r_note[45];
	w_nt_ind = w_nt_rtl ? w_vf_ind : r_note[46];
	w_nt_rts = w_nt_rtl ? w_vf_rts : r_note[48];
	w_nt_ptgt = w_nt_rtl ? w_vf_ptgt : r_note[31:0];
     end
   always_comb
     begin
	w_h2_rs = n_rs_new || r_rs_new || be_dq_clear || w_f4_flush;
	/* (room: the raw queue's free entries before this cycle's hand, and
	 * the model handing nothing this cycle) */
	w_h2_take = m68k_mode && w_gd_v && w_gd_known && w_gd_pla && (r_h2_own == 7'd0) && (w_occ_free != 3'd0) &&
		    (r_hand_n == 2'd0) && !w_h2_rs;
	w_take = w_h2_take;
	/* E1: a millicode instruction whose routine the entry ROM has, with
	 * x2 / x3's 10 bytes and no fault end in the window, two raw-queue
	 * entries free */
	w_mtake = m68k_mode && w_gd_v && w_gd_known && (w_gd_route == 2'd2) && w_gd_mce_v && (r_h2_own == 7'd0) &&
		  (r_al_n >= 5'd10) && !r_al_fault_end && (w_occ_free >= 3'd2) && (r_hand_n == 2'd0) && !w_h2_rs;
	/* E3: the plain routine words at the read's pc */
	/* (they share dec68k's two hand ports with the model's entries this
	 * cycle, behind them: the model's are older -- the RTL takes at the pc
	 * the model's tick left) */
	w_e3_n = 2'd0;
	if(m68k_mode && r_mcw_v && (r_e3_own == 6'd0) && (r_hand_n != 2'd2) && !(n_rs_new || r_rs_new || be_dq_clear) &&
	   r_mcw0[32] && (w_occ_free > 3'(r_hand_n)))
	  begin
	     w_e3_n = (r_mcw1[32] && (r_hand_n == 2'd0) && (w_occ_free >= 3'd2)) ? 2'd2 : 2'd1;
	  end
	w_h2_terms = {n_rs_new || r_rs_new || be_dq_clear, r_mcw0[32], r_mcw_v, r_hand_n == 2'd2, w_occ_free <= 3'(r_hand_n),
		      r_e3_own != 6'd0,
		      m68k_mode && r_mcw_v && (r_e3_own == 6'd0) && (r_hand_n != 2'd2) && (w_occ_free > 3'(r_hand_n)) &&
		      !(n_rs_new || r_rs_new || be_dq_clear),
		      (w_occ_free >= 3'd2) && (r_hand_n == 2'd0), w_mtake, r_al_fault_end, r_al_n >= 5'd10, w_gd_mce_v, w_gd_route == 2'd2, r_rs_new, n_rs_new, be_dq_clear, r_h2_own != 7'd0, w_h2_rs, (w_occ_free != 3'd0) && (r_hand_n == 2'd0),
		      w_gd_v, w_gd_pla, w_gd_known, w_gd_v, w_h2_take};
     end
   /* D1: the decode pc */
   always_comb
     begin
	/* the core holds restart_valid until it sees the ack: one restart,
	 * taken once (as the model's tick) */
	n_rs_new = m68k_mode && restart_valid && !r_rs_held;
	n_rs_held = m68k_mode && restart_valid && (r_rs_held || n_rs_new);
	n_dpc = r_dpc;
	t_dp_how = 3'd0;
	if(r_rs_new && !r_rs_mc)
	  begin
	     n_dpc = r_rs_pc;
	     t_dp_how = 3'd4;
	  end
	else if(r_dp_ev == 2'd1)
	  begin
	     n_dpc = w_vf_ok ? (w_vf_pred ? w_vf_ptgt : w_rc_npc) : r_dp_mpc;
	     t_dp_how = w_vf_ok ? 3'd1 : 3'd2;
	  end
	else if(r_dp_ev == 2'd2)
	  begin
	     n_dpc = r_dp_mpc;
	     t_dp_how = 3'd3;
	  end
	else if(w_take)
	  begin
	     /* H3: the RTL took the PLA record at r_gd_pc2 */
	     n_dpc = w_vf_pred ? w_vf_ptgt : w_rc_npc;
	     t_dp_how = 3'd5;
	  end
	else if(w_mtake)
	  begin
	     /* E1: the RTL entered the routine of the instruction at r_gd_pc2 */
	     n_dpc = w_rc_npc;
	     t_dp_how = 3'd6;
	  end
     end
   always_ff@(posedge clk)
     begin
	r_dpc <= (reset | !m68k_mode) ? 32'd0 : n_dpc;
	r_rs_new <= !reset && n_rs_new;
	r_rs_held <= !reset && n_rs_held;
	r_rs_pc <= 32'(restart_pc);
	r_rs_mc <= restart_mc;
     end
   rec68k rc(.blk(r_al_blk), .spec(r_al_spec), .win(r_al_win), .n0(r_al_n0), .n1(r_al_n1), .pc(r_gd_pc2), .len(w_gd_len),
	     .route(w_gd_route), .pdcls(w_gd_cls), .jr_jump(w_jr_jump),
	     .op(w_rc_op), .w(w_rc_w), .npc(w_rc_npc), .rec_v(w_rc_rec_v), .rec_cls(w_rc_rec_cls),
	     .rec_tk(w_rc_rec_tk), .rec_tgt(w_rc_rec_tgt), .dtgt_v(w_rc_dtgt_v), .dtgt(w_rc_dtgt),
	     .cls(w_vf_cls), .direct(w_vf_direct), .pred(w_vf_pred), .ptgt(w_vf_ptgt), .bi(w_vf_bi), .rs_v(w_vf_rs_v),
	     .rs_tk(w_vf_rs_tk), .rs_tgt(w_vf_rs_tgt), .rs_incl(w_vf_rs_incl), .rs_hop(w_vf_rs_hop), .bogus(w_vf_bogus),
	     .note_frec(w_vf_frec), .note_slot(w_vf_slot), .note_btb(w_vf_btb), .note_pht(w_vf_pht), .note_ind(w_vf_ind),
	     .note_rts(w_vf_rts));
   gdec68k gd(.clk(clk), .reset(reset | !m68k_mode), .in_v(r_gd_pc_v), .in_b(w_al_win), .in_n(w_al_n),
	      .out_v(w_gd_v), .out_known(w_gd_known), .out_full(w_gd_full), .out_len(w_gd_len), .out_route(w_gd_route), .out_cls(w_gd_cls), .out_pla(w_gd_pla),
	      .out_map(w_gd_map), .out_mce_v(w_gd_mce_v), .out_mce(w_gd_mce));
   fetch68k f4(.clk(clk), .reset(reset), .cmd_v(m68k_mode & r_f4_v), .cmd(r_f4_cmd),
	       .core_rs_v(m68k_mode & restart_valid), .core_rs_pc(32'(restart_pc)), .core_rs_mc(restart_mc),
	       .a_tr({w_tr_nc, w_tr_untranslated, w_tr_hit}), .a_pa(w_tr_pa), .a_hit(w_lk_hit), .a_w(w_lk_words),
	       .a_bp_hit(w_bp_hit), .a_bp_slot(w_bp_slot), .a_bp_cls(w_bp_cls), .a_bp_tgt(w_bp_tgt), .a_bp_dir(w_bp_dir),
	       .a_itp_hit(w_itp_hit), .a_itp_slot(w_itp_slot), .a_itp_tgt(w_itp_tgt),
	       .f_v(m68k_mode & r_rsp_valid), .f_tag({r_rsp_bad, r_rsp_tag}), .f_w({r_rsp_w[3], r_rsp_w[2], r_rsp_w[1], r_rsp_w[0]}),
	       .m_gsr_busy(be_gsr_busy), .m_sup(be_gsr_s), .m_tc(32'(g_mmu_regs.tc)), .m_itt0(32'(g_mmu_regs.itt0)),
	       .m_itt1(32'(g_mmu_regs.itt1)),
	       .lk_valid(w_lk_valid), .lk_start(w_lk_va), .lk_sup(w_lk_sup), .lk_ghr(w_lk_ghr),
	       .nlk_valid(w_nlk_valid), .nlk_start(w_nlk_start), .nlk_ghr(w_nlk_ghr),
	       .req_valid(w_req_valid), .req_tag(w_req_tag), .req_addr(w_req_addr), .req_nc(w_req_nc),
	       .view_qn(w_f4_qn), .view_q(w_f4_q), .view_spec(w_f4_spec), .view_fpc(w_f4_fpc),
	       .ret_frec(m68k_mode ? retire_frec : 6'd0), .fr_ht(w_fr_ht), .fr_stall(w_fr_stall), .fr_bad(w_fr_bad),
	       .vf_ok(w_vf_ok), .vf_end(w_rc_npc), .vf_rs_v(w_vf_rs_v), .vf_rs_tk(w_vf_rs_tk), .vf_rs_tgt(w_vf_rs_tgt),
	       .vf_rs_incl(w_vf_rs_incl), .vf_rs_hop(w_vf_rs_hop), .vf_used(w_vf_used), .vf_fb(w_vf_fb),
	       .dt_v(w_take | w_mtake), .dt_end(w_rc_npc), .dt_pred(w_take & w_vf_pred), .dt_bi(w_vf_bi), .dt_rs(w_take),
	       .cmd_flush(w_f4_flush),
	       .al_v(w_al_v), .al_frec(w_al_frec), .al_line(w_al_line), .al_ghr(w_al_ghr), .ret_ghr(w_ret_ghr),
	       .ret_top(w_ret_top), .ret_top_v(w_ret_top_v),
	       .st(w_f4_st), .st_line(w_f4_st_line), .st_sup(w_f4_st_sup));
   function automatic logic [31:0] bswap32(input logic [31:0] x);
      bswap32 = {x[7:0], x[15:8], x[23:16], x[31:24]};
   endfunction

   /* the start of a 68k instruction: the next core uop is one's first (the
    * last one the queue took had eoi, or it was cleared) */
   logic       r_sof, n_sof;

   assign restart_ack = r_restart_ack;
   assign irq_ack = r_irq_ack;
   assign irq_ack_level = r_irq_ack_level;
   assign ic_inv_ack = r_inv_ack;
   always_ff@(posedge clk)
     begin
	r_exc_req <= !reset & m68k_mode & be_exc_req;
	r_exc_mis <= !reset & m68k_mode & be_exc_mis;
	r_exc_unc <= !reset & m68k_mode & be_exc_unc;
	if(reset | !m68k_mode)
	  begin
	     r_inv_valid <= 1'b0;
	     r_inv_op <= 2'd2;
	     r_inv_addr <= 32'd0;
	  end
	else if(ic_inv_req)
	  begin
	     r_inv_valid <= 1'b1;
	     r_inv_op <= ic_inv_op;
	     r_inv_addr <= ic_inv_addr;
	  end
	else if(r_inv_ack)
	  begin
	     r_inv_valid <= 1'b0;
	  end
     end
   assign fe_exc_pending = 1'b0;


   /* an external cache flush (core.sv ext_flush_req, test-only: top.cc
    * --xflush-every): as fe_uisa, the next instruction is replaced by the flush
    * op, at an instruction boundary only (r_sof): it goes in place of the
    * decode register (dec68k rewinds to it); it restarts at that
    * instruction's pc, so the model keeps the instruction (nothing written) */
   wire w_xflush0 = be_xflush_req & r_sof;
   wire w_dec_ok = m68k_mode & be_dec_active & !be_dec_hold;

   /* rdg/wrg (uisa_uop.sv) in millicode, as fe_uisa: the U_GIDX first pass
    * retires with the guest register index (be_gidx_valid; its pc is a
    * millicode address) and the core restarts at it (a serializing replay,
    * restart_mc set).  Decode holds while it is at the ROB head (be_dec_hold),
    * so the index is latched here before the replay is written; a millicode
    * lane at that pc takes it, and the write clears it.  Only millicode has
    * rdg/wrg, so the match includes the lane's mc (68k and millicode addresses
    * overlap). */
   logic r_gidx_valid;
   logic [4:0] r_gidx;
   logic [`M_WIDTH-1:0] r_gidx_pc;
   logic w_gidx[4];

   /* the millicode return stack depth at decode (uisa_uop.sv: call / ret name
    * the renamed arch registers 50 + csp), as fe_uisa's r_dec_csp: the depth
    * after every core uop written, reloaded from the retired depth
    * (be_arch_csp) whenever the queue is cleared (every restart / flush).
    * Lane k decodes with the depth after the lanes before it. */
   logic [2:0] r_dec_csp;

   /* the raw instruction queue and its decode register (dec68k.sv) */
   dec68k dec(.clk(clk), .reset(reset | !m68k_mode), .dq_clear(be_dq_clear), .restart_valid(restart_valid),
	      .dec_ok(w_dec_ok), .xflush(w_xflush0), .dq_free(be_dq_free), .pla_only(pla_only),
	      .hand_n(w_dhand_n), .hand_len(w_dhand_len), .hand_clen(w_dhand_clen), .hand_uop(w_hslot),
	      .hand_pla(w_dhand_pla), .hand_sys(w_dhand_sys), .hand_rec(w_dhand_rec), .free_entries(w_seq_free),
	      .occ_free(w_occ_free),
	      .d_wr(w_dwr), .d_slot(w_s), .d_lv(w_lv), .d_nfield(w_dnfield));

   /* lane k's depth: the lanes before it (uisa_uop's rule: a call pushes
    * unless the stack is full, a return pops unless it is empty), so the four
    * decode in parallel */
   logic [2:0] w_csp0, w_csp1, w_csp2, w_csp3;
   function automatic logic [2:0] csp_sdelta(input logic v, input fe_cslot_t s, input logic [2:0] csp);
      begin
	 csp_sdelta = 3'd0;
	 if(v && (s.pk == PK_CALL) && (csp != 3'd4))
	   csp_sdelta = 3'd1;
	 else if(v && (s.pk == PK_RET) && (csp != 3'd0))
	   csp_sdelta = 3'd7;
      end
   endfunction
   assign w_csp0 = r_dec_csp;
   assign w_csp1 = w_csp0 + csp_sdelta(w_lv[0], w_s[0], w_csp0);
   assign w_csp2 = w_csp1 + csp_sdelta(w_lv[1], w_s[1], w_csp1);
   assign w_csp3 = w_csp2 + csp_sdelta(w_lv[2], w_s[2], w_csp2);
   function automatic logic [2:0] csp_of(input int k);
      csp_of = (k == 0) ? w_csp0 : (k == 1) ? w_csp1 : (k == 2) ? w_csp2 : w_csp3;
   endfunction

   /* return-stack entry i is arch register 50 + i (uisa_uop.sv rstk_reg) */
   function automatic logic [`LG_PRF_ENTRIES-1:0] cs_rstk(input logic [1:0] i);
      cs_rstk = `LG_PRF_ENTRIES'(`UISA_RSTK_REG) + `LG_PRF_ENTRIES'(i);
   endfunction
   /* a slot's core uop with what decode knows filled in (pla68k_cf.vh pk):
    * the call / ret register from the lane's depth, an rdg / wrg replay
    * (uisa_uop.sv) when the guest register index is latched for it, with
    * uisa_uop's last rules (a gsr write and a BTB false hit serialize) */
   function automatic uop_t cs_fill(input fe_cslot_t s, input logic [2:0] csp, input logic gv,
				    input logic [4:0] gi);
      uop_t u;
      logic [`LG_PRF_ENTRIES-1:0] g;
      begin
	 u = s.u;
	 g = {{(`LG_PRF_ENTRIES-6){1'b0}}, 1'b1, gi};
	 case(s.pk)
	   PK_CALL:
	     if(csp == 3'd4)
	       u = cf_stop(s.u, UISA_CALL, `UISA_TT_RS_OVF);
	     else
	       u.dst = cs_rstk(csp[1:0]);
	   PK_RET:
	     if(csp == 3'd0)
	       u = cf_stop(s.u, UISA_RET, `UISA_TT_RS_UNF);
	     else
	       u.srcA = cs_rstk(csp[1:0] - 2'd1);
	   PK_GIDX:
	     if(gv)
	       begin
		  u.op = U_ALU;
		  u.uisa_op = UISA_ADDI;
		  u.imm = '0;
		  u.jmp_imm = '0;
		  u.is_int = 1'b1;
		  u.serializing_op = 1'b0;
		  u.br_type = BT_NONE;
		  u.srcA = s.rdg ? g : `LG_PRF_ENTRIES'(s.rs2);
		  u.srcA_valid = 1'b1;
		  u.dst = s.rdg ? `LG_PRF_ENTRIES'(s.rd) : g;
		  u.dst_valid = s.rdg ? s.wr_rd : 1'b1;
		  if(s.rdg && !s.wr_rd)
		    begin
		       u.op = NOP;
		       u.is_int = 1'b0;
		       u.srcA_valid = 1'b0;
		    end
		  if(u.dst_valid && (u.dst == `LG_PRF_ENTRIES'(`UISA_GSR_REG)))
		    u.serializing_op = 1'b1;
		  if(u.br_pred && !u.is_br && !u.serializing_op)
		    begin
		       u.serializing_op = 1'b1;
		       u.br_type = BT_NOTBR;
		    end
	       end
	   default:
	     begin
	     end
	 endcase
	 cs_fill = u;
      end
   endfunction
   /* R2: a uop with its fetch record (uisa_uop.sv knows none) */
   function automatic uop_t with_frec(input uop_t u, input logic [5:0] f);
      uop_t x;
      begin
	 x = u;
	 x.frec = f;
	 with_frec = x;
      end
   endfunction
   /* the external flush op in place of lane 0 (uisa_uop.sv xflush): it
    * restarts at the lane's pc */
   function automatic uop_t cs_flush(input uop_t l, input opcode_t op);
      uop_t x;
      begin
	 x = '0;
	 x.op = op;
	 x.uisa_op = l.uisa_op;
	 x.imm = l.imm;
	 x.jmp_imm = l.jmp_imm;
	 x.is_int = 1'b1;
	 x.serializing_op = 1'b1;
	 x.srcA_valid = 1'b1;
	 x.pc = l.pc;
	 x.npc = l.npc;
	 x.pred_target = l.pred_target;
	 x.br_pred = l.br_pred;
	 x.bpu_idx = l.bpu_idx;
	 x.frec = l.frec;
	 x.usp = l.usp;
	 x.cache_act = CA_NONE;
`ifdef VERILATOR
	 x.raw_insn = l.raw_insn;
`endif
	 cs_flush = x;
      end
   endfunction

   uop_t t_core[4];
   always_comb
     begin
	for(int k = 0; k < 4; k++)
	  begin
	     w_gidx[k] = r_gidx_valid & w_s[k].mc & (w_s[k].u.pc == r_gidx_pc);
	     t_core[k] = cs_fill(w_s[k], csp_of(k), w_gidx[k], r_gidx);
	  end
     end

`ifdef VERILATOR
   /* the checks: every lane's core uop is what uisa_uop makes of its field
    * uop, with this cycle's depth, guest register index and flush (the
    * field-form decode this replaces) */
   uop_t t_cu[4], t_cwb[4];
   generate
      for(genvar g = 0; g < 4; g++)
	begin : cu
	   uop_t u, wb, cc;
	   assign t_cu[g] = with_frec(u, w_s[g].fl.frec);
	   assign t_cwb[g] = with_frec(wb, w_s[g].fl.frec);
	   uisa_uop #(.GUEST_JR(1)) c (.xflush((g == 0) ? w_xflush0 : 1'b0), .xflush_op(be_xflush_op),
				       .iacc_exc(w_s[g].fl.ifault), .iacc_mmu(ifault_mmu(w_s[g].fl.isup)),
				       .gidx_valid(w_gidx[g]), .gidx(r_gidx),
				       .dec(fe_fields_dec(w_s[g].fl.op, w_s[g].fl.rd, w_s[g].fl.rs1, w_s[g].fl.rs2, w_s[g].fl.imm)),
				       .raw_insn(w_s[g].fl.tag[31:0]),
				       .pc(w_s[g].fl.pc), .npc(w_s[g].fl.npc), .pred(w_s[g].fl.pred), .pred_target(w_s[g].fl.ptgt),
				       .bpu_idx(w_s[g].fl.bpu), .fold(!no_fold), .bwb(w_s[g].fl.bwb), .binc(w_s[g].fl.binc),
				       .csp((g == 0) ? w_csp0 : (g == 1) ? w_csp1 : (g == 2) ? w_csp2 : w_csp3), .crack(w_s[g].fl.mc ? mc_crack : 6'd0),
`ifdef ENABLE_CYCLE_ACCOUNTING
				       .fetch_cycle(64'd0),
`endif
				       .uop(u), .uop_wb(wb), .uop_c(cc));
	end
   endgenerate
   function automatic uop_t cf_noflow(input uop_t u);
      uop_t x;
      begin
	 x = u;
	 x.eoi = 1'b0;
	 x.in_flow = 1'b0;
	 x.flow_nf = 1'b0;
	 x.mc = 1'b0;
	 x.insn_end = 1'b0;
	 x.m68k_stop = 1'b0;
	 x.mis = '0;
	 cf_noflow = x;
      end
   endfunction
   /* (the flush op: its informational uisa op and immediate aside) */
   function automatic uop_t cf_noinfo(input uop_t u);
      uop_t x;
      begin
	 x = cf_noflow(u);
	 x.uisa_op = UISA_ILLEGAL;
	 x.imm = '0;
	 x.jmp_imm = '0;
	 cf_noinfo = x;
      end
   endfunction
   always_ff@(negedge clk)
     begin
	if(m68k_mode && !reset && !no_fold && (((r_hand_n != 2'd0) && r_hand_pla[0]) || ((r_hand_n == 2'd2) && r_hand_pla[1])))
	  begin
	     $display("FE CORE ROW: the core-form PLA rows are built without base-update folding (--no-fold 1)");
	     $stop;
	  end
	if(m68k_mode && !reset && t_xf && (cf_noinfo(cs_flush(w_s[0].u, be_xflush_op)) != cf_noinfo(t_cu[0])))
	  begin
	     $display("FE CORE ROW: the flush op differs from uisa_uop's");
	     $display("  slot %x", cf_noinfo(cs_flush(w_s[0].u, be_xflush_op)));
	     $display("  uisa %x", cf_noinfo(t_cu[0]));
	     $stop;
	  end
	for(int k = 0; k < 4; k++)
	  begin
	     if(m68k_mode && !reset && w_dwr && !be_dq_clear && w_lv[k] && !w_s[k].pstop &&
		(cf_noflow(t_core[k]) != cf_noflow(w_s[k].part ? t_cwb[k] : t_cu[k])))
	       begin
		  $display("FE CORE ROW: lane %0d (pc %x op %0d part %b pk %0d csp %0d gidx %b) differs from uisa_uop's core uop",
			   k, w_s[k].fl.pc, w_s[k].fl.op, w_s[k].part, w_s[k].pk, csp_of(k), w_gidx[k]);
		  $display("  slot %x", cf_noflow(t_core[k]));
		  $display("  uisa %x", cf_noflow(w_s[k].part ? t_cwb[k] : t_cu[k]));
		  $stop;
	       end
	  end
     end

   /* a C++ piece as core slots: each field uop through uisa_uop as decode
    * used to (the stand-in for a slow-path ROM's core-form rows): one slot,
    * or two for a writeback store or a cracked millicode access.  What only
    * decode knows -- the return stack depth, the guest register index, the
    * flush -- it fills in (cs_fill); here a call / ret gets depth 1 */
   uop_t t_hu[2][4], t_hwb[2][4], t_hc[2][4];
   generate
      for(genvar g = 0; g < 8; g++)
	begin : hu
	   localparam int F = g / 4, K = g % 4;
	   uop_t u, wb, cc;
	   assign t_hu[F][K] = with_frec(u, w_hl[F][K].frec);
	   assign t_hwb[F][K] = with_frec(wb, w_hl[F][K].frec);
	   assign t_hc[F][K] = with_frec(cc, w_hl[F][K].frec);
	   uisa_uop #(.GUEST_JR(1)) c (.xflush(1'b0), .xflush_op(be_xflush_op),
				       .iacc_exc(w_hl[F][K].ifault), .iacc_mmu(ifault_mmu(w_hl[F][K].isup)),
				       .gidx_valid(1'b0), .gidx(5'd0),
				       .dec(fe_fields_dec(w_hl[F][K].op, w_hl[F][K].rd, w_hl[F][K].rs1, w_hl[F][K].rs2, w_hl[F][K].imm)),
				       .raw_insn(w_hl[F][K].tag[31:0]),
				       .pc(w_hl[F][K].pc), .npc(w_hl[F][K].npc), .pred(w_hl[F][K].pred),
				       .pred_target(w_hl[F][K].ptgt), .bpu_idx(w_hl[F][K].bpu), .fold(!no_fold),
				       .bwb(w_hl[F][K].bwb), .binc(w_hl[F][K].binc),
				       .csp(3'd1), .crack(w_hl[F][K].mc ? mc_crack : 6'd0),
`ifdef ENABLE_CYCLE_ACCOUNTING
				       .fetch_cycle(64'd0),
`endif
				       .uop(u), .uop_wb(wb), .uop_c(cc));
	end
   endgenerate
   always_comb
     begin
	fe_lane_t l;
	uisa_dec_t d;
	logic two;
	int n;
	l = '0;
	d = '0;
	two = 1'b0;
	n = 0;
	for(int f = 0; f < 2; f++)
	  begin
	     n = 0;
	     for(int k = 0; k < 4; k++)
	       w_hslot[f][k] = '0;
	     for(int k = 0; k < 4; k++)
	       begin
		  l = w_hl[f][k];
		  if((3'(k) < w_hl_len[f]) && !w_hl_pla[f] && (n < 4))
		    begin
		       d = fe_fields_dec(l.op, l.rd, l.rs1, l.rs2, l.imm);
		       two = !t_hu[f][k].eoi;
		       w_hslot[f][n].u = t_hu[f][k];
		       w_hslot[f][n].eoi = two ? 1'b0 : l.eoi;
		       w_hslot[f][n].iend = two ? 1'b0 : l.iend;
		       w_hslot[f][n].stop = two ? 1'b0 : l.stop;
		       w_hslot[f][n].mc = l.mc;
		       w_hslot[f][n].mis = l.mis;
		       w_hslot[f][n].pk = l.ifault ? PK_NONE :
					  (l.op == UISA_CALL) ? PK_CALL :
					  (l.op == UISA_RET) ? PK_RET :
					  ((l.op == UISA_RDG) || (l.op == UISA_WRG)) ? PK_GIDX : PK_NONE;
		       w_hslot[f][n].rdg = l.op == UISA_RDG;
		       w_hslot[f][n].rd = l.rd;
		       w_hslot[f][n].rs2 = l.rs2;
		       w_hslot[f][n].wr_rd = d.writes_rd & (l.rd != 6'd0);
		       w_hslot[f][n].fl = l;
		       w_hslot[f][n].fv = 1'b1;
		       w_hslot[f][n].part = 1'b0;
		       n = n + 1;
		       if(two && (n < 4))
			 begin
			    w_hslot[f][n].u = t_hwb[f][k];
			    w_hslot[f][n].eoi = l.eoi;
			    w_hslot[f][n].iend = l.iend;
			    w_hslot[f][n].stop = l.stop;
			    w_hslot[f][n].mc = l.mc;
			    w_hslot[f][n].mis = l.mis;
			    w_hslot[f][n].fl = l;
			    w_hslot[f][n].fv = 1'b0;
			    w_hslot[f][n].part = 1'b1;
			    n = n + 1;
			 end
		       else if(two)
			 n = 5;
		    end
	       end
	     w_hclen[f] = w_hl_pla[f] ? w_hl_clen[f] : 3'(n);
	  end
     end
   always_ff@(negedge clk)
     begin
	for(int f = 0; f < 2; f++)
	  begin
	     if(m68k_mode && !reset && (2'(f) < w_hl_n) && !w_hl_pla[f] &&
		((w_hclen[f] == 3'd0) || (w_hclen[f] > 3'd4) || (w_hclen[f] > w_hl_clen[f])))
	       begin
		  $display("FE SLOTS: piece %0d of %0d field uops is %0d core uops, the model's count %0d", f,
			   w_hl_len[f], w_hclen[f], w_hl_clen[f]);
		  $stop;
	       end
	     for(int k = 0; k < 4; k++)
	       begin
		  if(m68k_mode && !reset && (2'(f) < w_hl_n) && !w_hl_pla[f] && (3'(k) < w_hl_len[f]) &&
		     !t_hu[f][k].eoi && !t_hwb[f][k].eoi)
		    begin
		       $display("FE SLOTS: a three-uop crack (uop_c) in a handed piece");
		       $stop;
		    end
	       end
	  end
     end
`else
   /* synthesis: the stub's slots (below) */
   fe_cslot_t r_hslot[2][4];
   logic [127:0] r_lfsr;
   wire [575:0] w_rnd = {r_lfsr[63:0], {4{r_lfsr}}};
   always_comb
     begin
	for(int f = 0; f < 2; f++)
	  begin
	     w_hclen[f] = r_hand_clen[f];
	     for(int k = 0; k < 4; k++)
	       w_hslot[f][k] = r_hslot[f][k];
	  end
     end
`endif

   /* the flow bits (uop.vh in_flow, flow_nf) of a core uop: first = it begins
    * its ICQ instruction, last = it ends it (eoi).  No flow is serialized.
    * mc / iend: uop.vh mc and insn_end (the 68k instruction ends here) */
   function automatic uop_t set_flow(input uop_t u, input logic first, input logic last,
				     input logic mc, input logic iend, input logic stop);
      uop_t x;
      begin
	 x = u;
	 x.eoi = last;
	 x.in_flow = !(first & last);
	 x.flow_nf = !first;
	 x.mc = mc;
	 x.insn_end = iend;
	 x.m68k_stop = stop;
	 set_flow = x;
      end
   endfunction

   /* the core uops written: the valid lanes' in order, one each; or the flush
    * op alone in place of the group */
   logic t_xf, t_first;
   logic [2:0] t_n;
   always_comb
     begin
	for(int k = 0; k < 4; k++)
	  begin
	     fe_push[k] = t_core[0];
	  end
	t_n = 3'd0;
	t_first = r_sof;
	t_xf = w_dec_ok & w_lv[0] & w_xflush0 & !be_dq_clear & !restart_valid;
	if(t_xf)
	  begin
	     /* the flush op alone.  It restarts at its own pc, in its uop's space
	      * (mc), and never ends a 68k instruction */
	     fe_push[0] = set_flow(cs_flush(w_s[0].u, be_xflush_op), 1'b1, 1'b1, w_s[0].mc, 1'b0, 1'b0);
	     t_n = 3'd1;
	  end
	else if(w_dwr)
	  begin
	     for(int k = 0; k < 4; k++)
	       begin
		  if(w_lv[k])
		    begin
		       fe_push[t_n[1:0]] = set_flow(t_core[k], t_first, w_s[k].eoi, w_s[k].mc, w_s[k].iend, w_s[k].stop);
		       fe_push[t_n[1:0]].mis = w_s[k].mis;
		       t_n = t_n + 3'd1;
		       t_first = w_s[k].eoi;
		    end
	       end
	  end
	fe_n = t_n;
     end

   always_comb
     begin
	n_sof = r_sof;
	if(be_dq_clear)
	  begin
	     n_sof = 1'b1;
	  end
	else if(t_n != 3'd0)
	  begin
	     n_sof = fe_push[t_n[1:0] - 2'd1].eoi;
	  end
     end

   always_ff@(posedge clk)
     begin
	if(reset | !m68k_mode)
	  begin
	     r_gidx_valid <= 1'b0;
	  end
	else if(be_gidx_valid)
	  begin
	     r_gidx_valid <= 1'b1;
	     r_gidx <= be_gidx;
	     r_gidx_pc <= be_gidx_pc;
	  end
	else if(!be_dq_clear && ((w_dwr && ((w_lv[0] & w_gidx[0]) | (w_lv[1] & w_gidx[1]) | (w_lv[2] & w_gidx[2]) |
					      (w_lv[3] & w_gidx[3]))) || (t_xf & w_gidx[0])))
	  begin
	     r_gidx_valid <= 1'b0;
	  end
     end

   always_ff@(posedge clk)
     begin
	if(reset | !m68k_mode)
	  begin
	     r_dec_csp <= 3'd0;
	  end
	else if(be_dq_clear)
	  begin
	     r_dec_csp <= be_arch_csp;
	  end
	else if(w_dwr)
	  begin
	     r_dec_csp <= w_csp3 + csp_sdelta(w_lv[3], w_s[3], w_csp3);
	  end
     end

`ifdef VERILATOR
   /* R1: a lane from the model's fields: lane l it offers (fe68k_out) */
   function automatic fe_lane_t fo_lane(input int f0, input int f1, input int f2, input int f3,
					input int f4, input int f5, input int f6, input int f7,
					input int f8, input int f9, input int f10, input int f11,
					input int f12, input int f13, input int f14, input int f15,
					input int f16);
      fe_lane_t x;
      begin
	 x.valid = f0 != 0;
	 x.op = uisa_op_t'(f1);
	 x.rd = 6'(f2);
	 x.rs1 = 6'(f3);
	 x.rs2 = 6'(f4);
	 x.imm = f5;
	 x.pc = f6;
	 x.npc = f7;
	 x.eoi = f8 != 0;
	 x.pred = f9 != 0;
	 x.ptgt = f10;
	 x.bpu = `LG_BPU_TBL_SZ'(f11);
	 x.frec = 6'(f11 >> 6);
	 x.mc = f12 != 0;
	 x.iend = f13 != 0;
	 x.tag = {32'(f16), 32'(f14)};
	 x.bwb = ((f15 >> 16) & 1) != 0;
	 x.binc = 16'(f15);
	 x.mis = 4'(f15 >> 17);
	 x.ifault = ((f15 >> 21) & 1) != 0;
	 x.isup = ((f15 >> 22) & 1) != 0;
	 x.stop = ((f15 >> 23) & 1) != 0;
	 fo_lane = x;
      end
   endfunction
   /* the k-th uop of the f-th flow handed over this cycle */
   /* PLA slice: the PLA map (pla68k_map.hex), read at decode: the opword's
    * {kind, len, ilen, base} */
   pla_map_t pla_map_rom[65536];
   initial $readmemh(`PLA_MAP_HEX, pla_map_rom);

   /* the record of handed flow f, a PLA record (fe68k_hand 17-20): the
    * prediction is its last uop's */
   function automatic pla_rec_t hand_rec(input int f);
      pla_rec_t r;
      pla_map_t m;
      int last;
      begin
	 r.op = 16'(fe68k_hand(f, 0, 18));
	 m = pla_map_rom[r.op];
	 r.w = {32'(fe68k_hand(f, 0, 20)), 32'(fe68k_hand(f, 0, 19))};
	 r.pc = fe68k_hand(f, 0, FO_PC);
	 r.npc = fe68k_hand(f, 0, FO_NPC);
	 last = fe68k_hand(f, 0, 16) - 1;
	 r.pred = fe68k_hand(f, last, FO_PRED) != 0;
	 r.ptgt = fe68k_hand(f, last, FO_PTGT);
	 r.bpu = `LG_BPU_TBL_SZ'(fe68k_hand(f, last, FO_BPU));
	 r.frec = 6'(fe68k_hand(f, 0, FO_BPU) >> 6);
	 r.tag = {32'(fe68k_hand(f, 0, FO_TAG_HI)), 32'(fe68k_hand(f, 0, FO_TAG))};
	 r.base = m.base;
	 r.len = m.len;
	 if((fe68k_hand(f, 0, 17) != 0) && (4'(fe68k_hand(f, 0, 21)) != m.clen))
	   begin
	      $display("FE PLA: opword %04x handed as a PLA record of %0d core uops, the map's %0d", r.op,
		       fe68k_hand(f, 0, 21), m.clen);
	      $stop;
	   end
	 if((fe68k_hand(f, 0, 17) != 0) && (m.kind != 3'd1))
	   begin
	      $display("FE PLA: opword %04x handed as a PLA record, map kind %0d", r.op, m.kind);
	      $stop;
	   end
	 hand_rec = r;
      end
   endfunction

   /* E1: the entry's lanes (fe68k.cc enter_mc): addi x1 = opword, x2 / x3 =
    * the 8 bytes after it, x4 = pc + length, gpc = pc; the last ends the ICQ
    * instruction; tags consecutive from the model's next; the head block's
    * record.  w_hl*: the lanes handed this cycle -- the entry's two pieces
    * when the RTL enters (the model hands nothing then), else the model's */
   always_comb
     begin
	for(int k = 0; k < 5; k++)
	  begin
	     w_ml[k] = '0;
	     w_ml[k].valid = 1'b1;
	     w_ml[k].op = UISA_ADDI;
	     w_ml[k].rd = (k == 4) ? 6'd48 : 6'(k + 1);
	     w_ml[k].pc = r_gd_pc2;
	     w_ml[k].npc = w_rc_npc;
	     w_ml[k].ptgt = w_rc_npc;
	     w_ml[k].eoi = (k == 4);
	     w_ml[k].frec = {1'b1, r_al_blk[538 +: 5]};
	     w_ml[k].tag = r_next_tag + 64'(k);
	  end
	w_ml[0].imm = {16'd0, w_rc_op};
	w_ml[1].imm = r_al_win[159:128];
	w_ml[2].imm = r_al_win[127:96];
	w_ml[3].imm = w_rc_npc;
	w_ml[4].imm = r_gd_pc2;
	for(int k = 0; k < 2; k++)
	  begin
	     w_ed[k] = uisa_decode((k == 0) ? r_mcw0[31:0] : r_mcw1[31:0]);
	     w_el[k] = '0;
	     w_el[k].valid = 1'b1;
	     w_el[k].op = w_ed[k].op;
	     w_el[k].rd = w_ed[k].rd;
	     w_el[k].rs1 = w_ed[k].rs1;
	     w_el[k].rs2 = w_ed[k].rs2;
	     w_el[k].imm = w_ed[k].imm;
	     w_el[k].pc = r_mcw_a + 32'(4 * k);
	     w_el[k].npc = r_mcw_a + 32'(4 * k + 4);
	     w_el[k].ptgt = r_mcw_a + 32'(4 * k + 4);
	     w_el[k].eoi = 1'b1;
	     w_el[k].mc = 1'b1;
	     w_el[k].frec = r_mc_frec;
	     w_el[k].tag = r_next_tag + 64'(k);
	  end
	w_hl_n = w_mtake ? 2'd2 : r_hand_n + w_e3_n;
	for(int f = 0; f < 2; f++)
	  begin
	     w_hl_len[f] = r_hand_len[f];
	     w_hl_clen[f] = r_hand_clen[f];
	     w_hl_pla[f] = r_hand_pla[f];
	     for(int k = 0; k < 4; k++)
	       begin
		  w_hl[f][k] = r_hand[f][k];
	       end
	  end
	if(w_mtake)
	  begin
	     w_hl_len[0] = 3'd4;
	     w_hl_clen[0] = 3'd4;
	     w_hl_len[1] = 3'd1;
	     w_hl_clen[1] = 3'd1;
	     w_hl_pla[0] = 1'b0;
	     w_hl_pla[1] = 1'b0;
	     for(int k = 0; k < 4; k++)
	       begin
		  w_hl[0][k] = w_ml[k];
		  w_hl[1][k] = '0;
	       end
	     w_hl[1][0] = w_ml[4];
	  end
	if(w_e3_n != 2'd0)
	  begin
	     /* the RTL's words in the entries after the model's */
	     for(int f = 0; f < 2; f++)
	       begin
		  if(2'(f) >= r_hand_n)
		    begin
		       w_hl_len[f] = 3'd1;
		       w_hl_clen[f] = 3'd2;   /* (a writeback store or a cracked access: the slots count) */
		       w_hl_pla[f] = 1'b0;
		       for(int k = 0; k < 4; k++)
			 begin
			    w_hl[f][k] = '0;
			 end
		       w_hl[f][0] = w_el[f - int'(r_hand_n)];
		    end
	       end
	  end
     end

   /* H3: the RTL take's record, and dec68k's hand port: the take's record
    * in entry 0 when it takes (the model handed nothing: r_hand_n is 0),
    * else the model's */
   always_comb
     begin
	/* (gdec68k's read: the decoder's opword is rec68k's, STOP as MOVE #imm,SR) */
	w_dt_map = w_gd_map;
	w_dt_rec.op = w_rc_op;
	w_dt_rec.w = w_rc_w;
	w_dt_rec.pc = r_gd_pc2;
	w_dt_rec.npc = w_rc_npc;
	w_dt_rec.pred = w_vf_pred;
	w_dt_rec.ptgt = w_vf_pred ? w_vf_ptgt : w_rc_npc;
	w_dt_rec.bpu = (w_vf_cls != 3'd0) ? r_bpu_next : '0;
	w_dt_rec.frec = {1'b1, w_vf_frec};
	w_dt_rec.tag = r_next_tag;
	w_dt_rec.base = w_dt_map.base;
	w_dt_rec.len = w_dt_map.len;
	w_dhand_n = w_take ? 2'd1 : w_hl_n;
	for(int f = 0; f < 2; f++)
	  begin
	     w_dhand_len[f] = w_hl_len[f];
	     w_dhand_clen[f] = w_hclen[f];
	     w_dhand_pla[f] = w_hl_pla[f];
	     w_dhand_sys[f] = r_hand_sys[f];
	     w_dhand_rec[f] = r_hand_rec[f];
	  end
	if(w_take)
	  begin
	     w_dhand_len[0] = w_dt_map.len;
	     w_dhand_clen[0] = w_dt_map.clen[2:0];
	     w_dhand_pla[0] = 1'b1;
	     w_dhand_sys[0] = 1'b0;
	     w_dhand_rec[0] = w_dt_rec;
	  end
     end

   function automatic fe_lane_t hand_uop(input int f, input int k);
      hand_uop = fo_lane(fe68k_hand(f, k, 0), fe68k_hand(f, k, 1), fe68k_hand(f, k, 2), fe68k_hand(f, k, 3),
			 fe68k_hand(f, k, 4), fe68k_hand(f, k, 5), fe68k_hand(f, k, 6), fe68k_hand(f, k, 7),
			 fe68k_hand(f, k, 8), fe68k_hand(f, k, 9), fe68k_hand(f, k, 10), fe68k_hand(f, k, 11),
			 fe68k_hand(f, k, 12), fe68k_hand(f, k, 13), fe68k_hand(f, k, 14), fe68k_hand(f, k, 15),
			 fe68k_hand(f, k, FO_TAG_HI));
   endfunction
`ifdef FE_SHADOW
   /* 4-uop decode shadow (FE_SHADOW): every field uop written must be the
    * model's next one (fe68k_qf, before this cycle's fe68k_tick pops them) */
   import "DPI-C" function int fe68k_qf(input int l, input int field);
   function automatic fe_lane_t model_q(input int l);
      model_q = fo_lane(fe68k_qf(l, 0), fe68k_qf(l, 1), fe68k_qf(l, 2), fe68k_qf(l, 3),
			fe68k_qf(l, 4), fe68k_qf(l, 5), fe68k_qf(l, 6), fe68k_qf(l, 7),
			fe68k_qf(l, 8), fe68k_qf(l, 9), fe68k_qf(l, 10), fe68k_qf(l, 11),
			fe68k_qf(l, 12), fe68k_qf(l, 13), fe68k_qf(l, 14), fe68k_qf(l, 15),
			fe68k_qf(l, FO_TAG_HI));
   endfunction
   task automatic shadow_check();
      int l;
      fe_lane_t m;
      begin
	 l = 0;
	 for(int k = 0; k < 4; k++)
	   begin
	      if(w_dwr && w_lv[k] && w_s[k].fv)
		begin
		   m = model_q(l);
		   if(m != w_s[k].fl)
		     begin
			$display("FE_SHADOW: decode lane %0d differs from the model's uop %0d", k, l);
			$display("  dec   v %b op %0d rd %0d rs1 %0d rs2 %0d imm %x pc %x npc %x eoi %b mc %b end %b tag %0d",
				 w_s[k].fl.valid, w_s[k].fl.op, w_s[k].fl.rd, w_s[k].fl.rs1, w_s[k].fl.rs2, w_s[k].fl.imm,
				 w_s[k].fl.pc, w_s[k].fl.npc, w_s[k].fl.eoi, w_s[k].fl.mc, w_s[k].fl.iend, w_s[k].fl.tag);
			$display("  model v %b op %0d rd %0d rs1 %0d rs2 %0d imm %x pc %x npc %x eoi %b mc %b end %b tag %0d",
				 m.valid, m.op, m.rd, m.rs1, m.rs2, m.imm, m.pc, m.npc, m.eoi, m.mc, m.iend, m.tag);
			$stop;
		     end
		   l = l + 1;
		end
	   end
      end
   endtask
`endif
   /* debug: +fe68k_csp traces the decode-side return stack depth */
   always_ff@(posedge clk)
     begin
	if(m68k_mode && !reset && ($test$plusargs("fe68k_csp") != 0) &&
	   (be_dq_clear || (fe_n != 3'd0) || restart_valid))
	  begin
	     $display("[FE68K CSP] csp %d clear %b arch %d n %0d pc0 %x op0 %d bt0 %d pc1 %x op1 %d bt1 %d rst %b %x",
		      r_dec_csp, be_dq_clear, be_arch_csp, fe_n, fe_push[0].pc, fe_push[0].op, fe_push[0].br_type,
		      fe_push[1].pc, fe_push[1].op, fe_push[1].br_type, restart_valid, restart_pc);
	  end
     end
   always_ff@(posedge clk)
     begin
	r_sof <= reset ? 1'b1 : n_sof;
	if(m68k_mode)
	  begin
	     fe68k_mmu(int'(g_mmu_regs.tc), int'(g_mmu_regs.itt0), int'(g_mmu_regs.itt1), be_gsr_s ? 1 : 0,
		       be_gsr_busy ? 1 : 0, be_iwalk_ok ? 1 : 0, atc_flush.valid ? 1 : 0,
		       iwalk_ack ? 1 : 0, iwalk_rsp_valid ? 1 : 0, iwalk_rsp_fault ? 1 : 0,
		       int'(iwalk_rsp_mmusr), int'(iwalk_rsp_pa));
	     fe68k_seq_in(int'(w_seq_free));
	     fe68k_l1i_rsp(w_lk_hit ? 1 : 0, bswap32(w_lk_data[31:0]), bswap32(w_lk_data[63:32]),
			   bswap32(w_lk_data[95:64]), bswap32(w_lk_data[127:96]),
			   w_l1i_evict ? 1 : 0, int'(w_l1i_inv_n), int'(w_l1i_drop_n),
			   (w_tr_hit ? 1 : 0) | (w_tr_untranslated ? 2 : 0) | (w_tr_nc ? 4 : 0), int'(w_tr_pa));
	     fe68k_f4_view(int'(w_f4_qn), w_f4_q, w_f4_spec, w_lk_valid ? 1 : 0, int'(w_lk_va), int'(w_lk_ghr[31:0]),
			   int'(w_lk_ghr[47:32]), int'(w_f4_st), int'(w_f4_st_line), w_f4_st_sup ? 1 : 0, int'(w_f4_fpc));
	     fe68k_bp_rsp(int'(w_bp_hit), int'(w_bp_slot), int'(w_bp_cls), int'(w_bp_tgt[31:0]), int'(w_bp_tgt[63:32]),
			  int'(w_bp_tgt[95:64]), int'(w_bp_tgt[127:96]), int'(w_bp_dir), w_itp_hit ? 1 : 0,
			  int'(w_itp_slot), int'(w_itp_tgt));
`ifdef FE_SHADOW
	     if(!reset)
	       begin
		  shadow_check();
	       end
`endif
	     fe68k_r3(w_vf_used ? 1 : 0, w_vf_fb ? 1 : 0, (r_note[47] && w_nt_rtl) ? 1 : 0, (r_note[47] && !w_nt_rtl) ? 1 : 0);
	     fe68k_fr(int'(w_fr_ht), w_fr_stall ? 1 : 0, w_fr_bad ? 1 : 0, m68k_mode ? int'(retire_frec) : 0);
	     if(!reset && (w_e3_n != 2'd0))
	       begin
		  if(w_take || w_mtake || (r_dp_ev != 2'd0))
		    begin
		       $display("FE E3: plain routine words at %x in a cycle with a 68k take or decode-pc move", r_mcw_a);
		       $stop;
		    end
		  fe68k_h3(int'(r_mcw_a), int'(r_mcw_a + 32'(4 * int'(w_e3_n))), 0, 0, int'(r_next_tag[31:0]),
			   int'(r_next_tag[63:32]), 2 + int'(w_e3_n));
	       end
	     if(!reset && (w_take || w_mtake))
	       begin
		  if((r_dp_ev != 2'd0) || r_note[47])
		    begin
		       $display("FE H3: the RTL took %x in a cycle the model moved the decode pc (%0d) or sent a note (%b)",
				r_gd_pc2, r_dp_ev, r_note[47]);
		       $stop;
		    end
		  fe68k_h3(int'(r_gd_pc2), int'(n_dpc), w_take ? int'(w_dt_rec.bpu) : 0, (w_take && (w_vf_cls != 3'd0)) ? 1 : 0,
			   int'(r_next_tag[31:0]), int'(r_next_tag[63:32]), w_take ? 1 : 2);
	       end
	     fe68k_dp(int'(n_dpc), int'(t_dp_how));
	     fe68k_gd_rsp(w_gd_v ? 1 : 0, w_gd_known ? 1 : 0, w_gd_full ? 1 : 0, int'(w_gd_len), int'(w_gd_route), int'(w_gd_cls),
			  int'(r_al_n), r_al_win,
			  {9'd0, w_gd_pla, w_rc_op, w_rc_w, w_rc_npc, w_rc_rec_v, w_rc_rec_cls, w_rc_rec_tk, w_rc_rec_tgt,
			   w_rc_dtgt_v, w_rc_dtgt},
			  {39'd0, w_vf_cls, w_vf_direct, w_vf_pred, w_vf_ptgt, w_vf_bi, w_vf_rs_v, w_vf_rs_tk, w_vf_rs_tgt,
			   w_vf_rs_incl, w_vf_rs_hop, w_vf_bogus, w_vf_frec, w_vf_slot, w_vf_btb, w_vf_pht, w_vf_ind, w_vf_rts});
	     fe68k_h2(int'(w_h2_terms), int'(r_gd_pc2));
	     /* the two-level opword table (cmap68k) against the full one */
	     if(!reset && w_gd_v && (w_gd_map != pla_map_rom[w_rc_op]))
	       begin
		  $display("FE CMAP: opword %04x reads %x, the full map %x", w_rc_op, w_gd_map, pla_map_rom[w_rc_op]);
		  $stop;
	       end
	     fe68k_mc_words(r_mcw_v ? 1 : 0, int'(r_mcw_a), int'(r_mcw0[31:0]), int'(r_mcw1[31:0]));
	     fe68k_tick(reset ? 1 : 0, (w_dwr & !be_dq_clear) ? int'(w_dnfield) : 0, 0,
			be_dq_clear ? 1 : 0, be_dec_active ? 1 : 0, be_dec_hold ? 1 : 0,
			restart_valid ? 1 : 0, 32'(restart_pc), (restart_mc ? 1 : 0) | (restart_irq ? 2 : 0),
			r_exc_mis ? (be_exc_acc[1] ? 5 : 4) :
			r_exc_unc ? 6 :
			r_exc_req ? (be_exc_acc[0] ? (be_exc_acc[1] ? 3 : 2) : 1) : 0,
			32'(be_exc_pc), 32'(be_exc_upc), 32'(be_irq_level), r_inv_valid ? 1 : 0, 32'(r_inv_op), r_inv_addr,
			/* the response's tag, bit 4: its bus error (an uncached fill) */
			r_rsp_valid ? 1 : 0, 32'(r_rsp_tag) | (r_rsp_bad ? 32'd16 : 32'd0), r_rsp_addr,
			r_rsp_w[0], r_rsp_w[1], r_rsp_w[2], r_rsp_w[3],
			branch_pc_valid ? 1 : 0, 32'(branch_pc), 32'(branch_target), took_branch ? 1 : 0,
			32'(branch_type), branch_fault ? 1 : 0, 32'(branch_bpu_idx));
	     /* R1: the flows handed to the uop sequencer: the decode output
	      * register */
	     r_hand_n <= 2'(fe68k_hand(-1, 0, 0));
	     for(int f = 0; f < 2; f++)
	       begin
		  r_hand_len[f] <= 3'(fe68k_hand(f, 0, 16));
		  r_hand_pla[f] <= fe68k_hand(f, 0, 17) != 0;
		  r_hand_sys[f] <= fe68k_hand(f, 0, 22) != 0;
		  r_hand_rec[f] <= (fe68k_hand(f, 0, 17) != 0) ? hand_rec(f) : '0;
		  /* a PLA record's core uops are the map's (hand_rec checks the
		   * model's agree) */
		  r_hand_clen[f] <= 3'(fe68k_hand(f, 0, 21));
		  for(int k = 0; k < 4; k++)
		    begin
		       r_hand[f][k] <= (k < fe68k_hand(f, 0, 16) && fe68k_hand(f, 0, 17) == 0) ? hand_uop(f, k) : '0;
		    end
	       end
	     /* H3: the next bpu index and tag, after this tick's hand-over tagged its uops */
	     r_bpu_next <= `LG_BPU_TBL_SZ'(fe68k_out(FO_BPU_NEXT));
	     r_next_tag <= {32'(fe68k_out(FO_NEXT_TAG_HI)), 32'(fe68k_out(FO_NEXT_TAG))};
	     /* E2: the next tick's routine words */
	     begin
		int ma;
		ma = fe68k_out(FO_MPC_NEXT);
		r_mcw_v <= !reset && (ma != -1);
		r_mcw_a <= 32'(ma);
		r_mcw0 <= mc_rom[13'(ma >>> 2)];
		r_mcw1 <= mc_rom[13'((ma >>> 2) + 1)];
	     end
	     r_e3_own <= 6'(fe68k_out(FO_OWN_MC));
	     r_mc_frec <= 6'(fe68k_out(FO_MC_FREC));
	     r_iwalk_req <= fe68k_out(FO_IWALK_REQ) != 0;
	     r_iwalk_va <= fe68k_out(FO_IWALK_VA);
	     r_iwalk_sup <= fe68k_out(FO_IWALK_SUP) != 0;
	     r_restart_ack <= fe68k_out(FO_RESTART_ACK) != 0;
	     r_irq_ack <= fe68k_out(FO_IRQ_ACK) != 0;
	     r_irq_ack_level <= 3'(fe68k_out(FO_IRQ_ACK_LEVEL));
	     r_inv_ack <= fe68k_out(FO_INV_ACK) != 0;
	     r_if_valid <= fe68k_out(FO_IF_VALID) != 0;
	     r_if_va <= fe68k_out(FO_IF_VA);
	     r_if_pa <= fe68k_out(FO_IF_PA);
	     /* R2b: bp68k trains from the fetch records (trn68k), not the
	      * model's command (FO_UP_*: the model's shadow tables still train
	      * from it, so any difference shows as a BTB / TAGE / ITP mismatch) */
	     r_up_ctl <= w_tu_v ? {w_tu_mis, w_tu_ind, w_tu_cls, w_tu_btb, w_tu_took, w_tu_cond, 1'b1} : 9'd0;
	     r_up_end <= w_tu_end;
	     r_up_ghr <= w_tu_ghr;
	     r_up_tgt <= w_tu_target;
	     begin
		bit [1023:0] f4c;
		fe68k_f4_cmds(f4c);
		r_f4_cmd <= f4c;
	     end
	     r_f4_v <= !reset;
	     begin
		bit [63:0] gdc, nt;
		fe68k_trn_chk(w_tu_v ? 1 : 0, (w_tu_cond ? 1 : 0) | (w_tu_took ? 2 : 0) | (w_tu_btb ? 4 : 0) | (w_tu_ind ? 8 : 0) |
			      (w_tu_mis ? 16 : 0), int'(w_tu_cls), int'(w_tu_end), int'(w_tu_target), int'(w_tu_ghr[31:0]),
			      int'(w_tu_ghr[47:32]));
		fe68k_note_cmd(nt);
		r_note <= nt;
		fe68k_gd_cmd(gdc);
		r_gd_pc_v <= !reset && gdc[32];
		r_gd_pc <= gdc[31:0];
		r_dp_ev <= reset ? 2'd0 : gdc[34:33];
		r_dp_mpc <= gdc[31:0];
		r_h2_own <= reset ? 7'h08 : gdc[45:39];
	     end
	  end
	else
	  begin
	     r_hand_n <= 2'd0;
	     r_iwalk_req <= 1'b0;
	     r_iwalk_va <= 32'd0;
	     r_iwalk_sup <= 1'b0;
	     r_restart_ack <= 1'b0;
	     r_irq_ack <= 1'b0;
	     r_irq_ack_level <= 3'd0;
	     r_inv_ack <= 1'b0;
	     r_if_valid <= 1'b0;
	     r_if_va <= 32'd0;
	     r_if_pa <= 32'd0;
	     r_up_ctl <= 9'd0;
	     r_up_end <= 32'd0;
	     r_up_ghr <= 48'd0;
	     r_up_tgt <= 32'd0;
	     r_f4_v <= 1'b0;
	     r_gd_pc_v <= 1'b0;
	     r_dp_ev <= 2'd0;
	     r_h2_own <= 7'h08;
	     r_mcw_v <= 1'b0;
	     r_e3_own <= 6'h20;
	     r_note <= 64'd0;
	  end
	/* FETCH-L2: the L2's L1I drops reach the model's L1I */
	if(m68k_mode & !reset & l2_drop_req)
	  begin
	     fe68k_l2_drop(int'(l2_drop_addr), l2_drop_line ? 1 : 0);
	  end
	/* the fetch queue (always_comb below) */
	r_ifq_n <= reset ? 5'd0 : n_ifq_n;
	r_ifq_busy <= !reset & n_ifq_busy;
	r_ifq_issue <= !reset & n_ifq_issue;
	for(int i = 0; i < IFQ; i++)
	  begin
	     r_ifq_tag[i] <= n_ifq_tag[i];
	     r_ifq_nc[i] <= n_ifq_nc[i];
	     r_ifq_noinst[i] <= n_ifq_noinst[i];
	     r_ifq_addr[i] <= n_ifq_addr[i];
	  end
	r_rsp_valid <= !reset & t_ifq_pop;
	r_rsp_tag <= r_ifq_tag[0];
	r_rsp_bad <= ifill_rsp_bad;
	r_rsp_addr <= r_ifq_addr[0];
	for(int k = 0; k < 4; k++)
	  begin
	     r_rsp_w[k] <= bswap32(ifill_rsp_data[32 * k +: 32]);
	  end
`ifndef ENABLE_FOLD
	/* (the RTL has no folding: machine.vh ENABLE_FOLD; top.cc --no-fold 0 asks
	 * the model for it) */
	if(!reset && m68k_mode && ((w_lv[0] && w_s[0].fl.bwb) || (w_lv[1] && w_s[1].fl.bwb) ||
				   (w_lv[2] && w_s[2].fl.bwb) || (w_lv[3] && w_s[3].fl.bwb)))
	  begin
	     $display("FOLD: a folded uop, but this RTL has no base-update folding (+define+ENABLE_FOLD)");
	     $stop;
	  end
`endif
	if(!reset && t_ifq_over)
	  begin
	     $display("FETCH QUEUE: overflow (%0d requests)", IFQ);
	     $stop;
	  end
     end // always_ff@ (posedge clk)
`else
   /* Synthesis (no C++ model, FPGA sizing only, FE68K.md "FPGA fit"): an LFSR
    * stands in for the model's lane fields, so every path a front end can
    * drive into the core is kept; the RTL front end (decoder, ITLB, L1I) is
    * not here and is sized on its own */
   always_ff@(posedge clk)
     begin
	r_lfsr <= reset ? 128'h1 : {r_lfsr[126:0], r_lfsr[127] ^ r_lfsr[125] ^ r_lfsr[100] ^ r_lfsr[98]};
	/* (it stands in for the model's handed pieces and PLA records, so the
	 * raw instruction queue and decode are sized too) */
	r_hand_n <= r_lfsr[1:0];
	for(int f = 0; f < 2; f++)
	  begin
	     r_hand_len[f] <= 3'd1 + {1'b0, r_lfsr[4 * f + 2 +: 2]};
	     r_hand_clen[f] <= 3'd1 + {1'b0, r_lfsr[4 * f + 4 +: 2]};
	     r_hand_pla[f] <= r_lfsr[f + 70];
	     r_hand_sys[f] <= r_lfsr[f + 72];
	     r_hand_rec[f] <= pla_rec_t'({r_lfsr, r_lfsr} >> (f * 17));
	     /* a slow-path ROM's core slots (any bits) */
	     for(int k = 0; k < 4; k++)
	       begin
		  r_hslot[f][k] <= fe_cslot_t'(w_rnd[(8 * f + k) % 64 +: $bits(fe_cslot_t)]);
	       end
	  end
	r_restart_ack <= r_lfsr[60];
	r_irq_ack <= r_lfsr[61];
	r_irq_ack_level <= r_lfsr[62 +: 3];
	r_inv_ack <= r_lfsr[65];
	r_iwalk_req <= 1'b0;
	r_iwalk_va <= 32'd0;
	r_iwalk_sup <= 1'b0;
	r_ifq_n <= 5'd0;
	r_ifq_busy <= 1'b0;
	r_ifq_issue <= 1'b0;
	r_rsp_valid <= 1'b0;
     end
`endif

endmodule // fe_cxx

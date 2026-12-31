`include "machine.vh"
`include "rob.vh"
`include "uop.vh"
`include "fe_seq.vh"
`include "pla68k_cf.vh"
`include "gdec68k.vh"

/* FE_MODEL: the C++ model (fe68k.cc) drives its decisions through DPI.
 * Verilator only, and not with +define+FE_RTL_ONLY, which simulates the
 * synthesis view: the front end's RTL decides everything, the model is
 * never ticked (FE68K.md "W0") */
`ifdef VERILATOR
 `ifndef FE_RTL_ONLY
  `define FE_MODEL 1
 `endif
`endif

/* fe: the 68k front end as a C++ model (fe68k.cc) behind DPI, with the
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
 * holds an entry of up to four core uops and gives two lanes a cycle (W2f:
 * the core allocates two a cycle), its first half then its second: each
 * valid lane is one core uop, packed into the core's two write slots
 * (fe_push, fe_n; the accept reserved the room for the whole entry).  The
 * model learns how many field uops were written (fe68k_tick ack0) at the
 * edge of the entry's last half.
 *
 * Millicode (S4) is decode-side state here, as in fe_uisa, not the model's:
 * the return-stack depth r_dec_csp that call / ret decode with (reloaded from
 * be_arch_csp at every queue clear) and the rdg / wrg replay index r_gidx
 * (be_gidx_valid / be_gidx / be_gidx_pc), matched to a millicode lane at
 * that pc.  S6: be_exc_req / be_exc_pc are the zero-divide assist's, the
 * rest of be_exc_* unused. */
module fe(clk,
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
	      be_exc_trc,
	      be_exc_aerr,
	      be_exc_ipc,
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
	      l2_drop_done,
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
   output uop_t	      fe_push[2];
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
   /* a traced instruction retired: vector 9 at be_exc_pc (the next pc),
    * with be_exc_ipc its own pc */
   input logic 	      be_exc_trc;
   input logic 	      be_exc_aerr;   /* an address error: vector 3 at be_exc_pc, be_exc_ipc the address */
   input logic [31:0] be_exc_ipc;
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
   /* W2c: the L1I has walked the drop (a pulse; the L2 waits for it) */
   output logic 	      l2_drop_done;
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
   import "DPI-C" function void fe68k_l2_drop();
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
   /* M1: the millicode predictor's (mbp) answer to last cycle's lookup, before fe68k_tick */
   import "DPI-C" function void fe68k_mbp_rsp(input int v, input int ok, input int line, input int ghr_lo,
					     input int ghr_hi, input int hit, input int slot, input int cls, input int t0,
					     input int t1, input int t2, input int t3, input int dir);
   /* R1: the uop sequencer's free slots (before fe68k_tick), and the flows
    * handed to it (after) */
   import "DPI-C" function void fe68k_seq_in(input int free_slots);
   import "DPI-C" function int fe68k_hand(input int f, input int k, input int field);
   /* N5g: lf68k is busy after this cycle (the model holds its decode) */
   import "DPI-C" function void fe68k_lf_busy(input int busy);
   import "DPI-C" function void fe68k_iw_rtl(input int req, input int va, input int sup);
   import "DPI-C" function int fe68k_reset_info();
   import "DPI-C" function void fe68k_lw_lok(input int lok, input int pc);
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
     FO_MPC_NEXT = 61, FO_OWN_MC = 62, FO_MC_FREC = 63, FO_MGHR_LO = 64, FO_MGHR_HI = 65, FO_MUP_CTL = 66,
     FO_MUP_END = 67, FO_MUP_GHR_LO = 68, FO_MUP_GHR_HI = 69, FO_MUP_TGT = 70, FO_MRAS_TOP = 71, FO_MXK_LO = 72,
     FO_MXK_HI = 73, FO_MH_TOSN = 74, FO_MXV = 75, FO_MREC = 76, FO_OWN_DEC = 77;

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
   /* the decode register's half (dec68k.sv; W2f: two lanes a cycle): lane
    * k's core slot w_s[k] (pla68k_cf.vh), valid in w_lv[k], both written into
    * the core's queue when w_dwr; w_dhalf: the entry's lanes 2..3 */
   fe_cslot_t  w_s[2];
   logic       w_lv[2];
   logic       w_dwr, w_dhalf;
   logic [2:0] w_dnfield;
   /* the decode output register: the queue entries the model handed this
    * cycle (fe68k_hand), written into the raw instruction queue at the next
    * edge, and its free entries (fe68k_seq_in) */
   logic [1:0] r_hand_n;
   logic [2:0] r_hand_len[2];
   logic [2:0] r_hand_clen[2];
   logic       r_hand_mch[2];   /* M3: the flow begins a routine (its first uop's mc_head: fe68k_hand 23 bit 0) */
   logic [10:0] r_hand_mrf[2];  /* N2b: that routine's record {N7a: vector valid, vector; SSW patch, STOP} (bits 11:1) */
   logic       r_hand_setv[2];  /* N7a: the flow lowers a gfault: the current record's vector is the field's (bit 12) */
   logic       r_hand_setn[2];  /* N7d: and its npc (bit 13) */
   logic [31:0] r_hand_npc[2];  /* N7d: the record's npc (fe68k_hand 25) */
   logic       r_hand_rte[2], r_hand_exc[2];   /* N7e: RTE's record, an exception's (bits 14, 15) */
   logic [2:0] r_hand_irq[2];                  /* N8b: an interrupt routine's level (bits 18:16) */
   logic [31:0] r_hand_ers[2];  /* N7e: the pc its exception stacked (fe68k_hand 26) */
   logic [31:0] r_hand_ras[2];  /* N8d: a line-A routine's RAS push (fe68k_hand 27) */
   fe_lane_t   r_hand[2][4];
   /* (the pieces as read: r_hand in simulation; in synthesis there is no
    * model and they are empty -- constant, not a 2-D array of flops held at
    * zero: Vivado's RAM inference crashed on that array's attribute lookups,
    * HARTHOptPrepRam::repReadAddrReg, before it folded them away) */
   fe_lane_t   w_hand[2][4];
`ifdef FE_MODEL
   always_comb
     for(int f = 0; f < 2; f++)
       for(int k = 0; k < 4; k++)
	 w_hand[f][k] = r_hand[f][k];
`else
   always_comb
     for(int f = 0; f < 2; f++)
       for(int k = 0; k < 4; k++)
	 w_hand[f][k] = '0;
`endif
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
   /* N8e (FE68K.md "N8e"): the ITLB walk, the RTL's: a translation miss
    * fetch68k reported for the line it is on asks for a walk when decode has
    * nothing left to decode (the view empty, at a 68k pc) and no redirect,
    * fill or faulted walk of that page is in the way (r_iw_*: the request,
    * a walk out, its answer unwanted); the answer fills the ITLB (r_if_*)
    * or records the faulted page (r_ifl_*: fetch68k makes a faulted block
    * there).  The model's walk follows the request (fe68k_iw_rtl) */
   logic 	r_iw_busy, n_iw_busy, r_iw_drop, n_iw_drop, n_iw_req, n_iw_sup;
   logic [31:0] n_iw_va;
   logic 	r_ifl_v, n_ifl_v, r_ifl_s, n_ifl_s;
   logic [19:0] r_ifl_vpn, n_ifl_vpn;
   logic 	r_lf_v, n_lf_v, r_lf_sup, n_lf_sup;
   logic [19:0] r_lf_vpn, n_lf_vpn;
   logic [2:0] 	r_lf_age, n_lf_age;
   logic 	n_if_valid;
   logic [31:0] n_if_va, n_if_pa;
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
   /* N1: the acknowledges: a restart's on its first cycle (n_rs_new), the
    * invalidate port's when the L1I's walk of it is done (W2c: l1i68k inv_done) */
   logic       n_inv_ack, w_l1i_inv_done;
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
   logic [3*543-1:0] w_al_blk;
   logic [15:0]  w_rc_op;
   logic [63:0]  w_rc_w;
   logic [31:0]  w_rc_npc, w_rc_rec_tgt, w_rc_dtgt;
   logic 	 w_rc_rec_v, w_rc_rec_tk, w_rc_dtgt_v;
   logic [2:0] 	 w_rc_rec_cls;
   /* R3: the verify stage's decision (rec68k), with stage A's history
    * registered beside the blocks */
   logic [310:0] w_al_spec;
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
   logic 	 w_gd_v, w_gd_known, w_gd_full, w_gd_pla, w_gd_inc;
   /* N6b: the decoder's answer, or (an XSEL opword it does not know) low68k's
    * one-chunk variant: the PLA route, no branch */
   logic 	 w_gd_known2;
   logic [1:0] 	 w_gd_route2;
   logic [3:0] 	 w_gd_cls2;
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
   /* N5 (FE68K.md "N5"): the slow take -- a K_PLA flow that is not a PLA
    * record, lowered in RTL (low68k) to one piece of at most 4 core uops,
    * handed as lanes (w_ss) in place of a record; the rest of the take is
    * H3's (w_take includes it) */
   logic 	 w_stake, w_lw_ok, w_lw_direct, w_lw_two, w_lw_xsel, w_lw_xfull, w_lw_xdef;
   /* W2e: low68k's row reads are registered: its verdict (ok, lok, lmulti,
    * the lanes) is this decode pc's when rdy, a cycle after its rows settle */
   logic 	 w_lw_rdy;
   logic [9:0] 	 w_lw_xi;
   logic 	 w_lw_lmulti;
   /* N8i: low68k's verdict as the model saw it (fe68k_lw_lok, the cycle
    * before its tick), for the pc it was for: the engine takes only on it */
   logic 	 r_lw_lok;
   logic [31:0]  r_lw_lok_pc;
   logic [4:0] 	 w_lw_n;
   logic [3:0] 	 w_lw_p1;
   logic [2:0] 	 w_lw_cls;
   uisa_op_t 	 w_lw_op[8];
   logic [5:0] 	 w_lw_rd[8], w_lw_rs1[8], w_lw_rs2[8];
   logic [31:0]  w_lw_imm[8];
   logic 	 w_lw_bwb[8];
   logic [15:0]  w_lw_binc[8];
   logic [159:0] w_lw_w;
   logic [15:0]  w_lw_xd;
   logic [5:0] 	 w_lw_xreg, w_lw_xreg2;
   logic [11:0]  w_lw_xfop;
   /* N9 step 2: the row walker (lw68k): the long-flow engine's lowering, and
    * the verdict on a flow longer than low68k's 6 rows / 8 lanes */
   logic 	 w_wk_cand, w_wk_start, w_wk_busy, w_wk_done, w_wk_lok, w_wk_lmulti, w_wk_here;
   logic [31:0]  w_wk_pc;
   logic [4:0] 	 w_wk_n;
   lfe_u_t 	 w_wk_u[16];
   /* N9: its lanes at their slots: piece 0 in slots 0..3, piece 1 in 4..7,
    * a writeback store's second slot left free (low68k's cut counts it two:
    * is_wb); w_ss_c: each piece's slots */
   fe_lane_t 	 w_ss[8];
   logic [2:0] 	 w_ss_c[2];
   /* N5g (FE68K.md "N5g"): MOVEM's take, lowered and handed by lf68k over the
    * cycles its pieces take (decode holds; every other take waits) */
   logic 	 w_ltake, w_lf_busy, w_lf_busy_n;
   logic [1:0] 	 w_lf_np, w_lf_go;
   fe_lane_t 	 w_lf_lanes[2][4];
   /* MOVEM's unit (lf68k) and FMOVEM's (lx68k) share the hand port (w_lf_*):
    * one is busy at a time */
   logic 	 w_fmhere, w_fmxst, w_fmtake, w_wktake, w_lx_wbusy, w_mm_busy, w_mm_busy_n, w_lx_busy, w_lx_busy_n, w_lx_v;
   logic [1:0] 	 w_mm_np;
   fe_lane_t 	 w_mm_lanes[2][4], w_lx_lanes[4];
   logic [2:0] 	 w_mm_plen[2], w_lx_plen;
   logic [2:0] 	 w_lf_plen[2];
   logic [2:0] 	 w_occ_free;
   pla_rec_t 	 w_dt_rec;
   pla_map_t 	 w_dt_map;
   logic [`LG_BPU_TBL_SZ-1:0] r_bpu_next;
   /* N1 (FE68K.md "Milestone 4"): the bpu index, the RTL's own -- a counter
    * over the control uops as they reach dec68k's hand port, in hand-over
    * order: the model's lanes with a control op, its PLA records whose
    * length-ROM class is a branch, then the RTL's take (a control word, a
    * branch record).  The take's index is t_bpu_hand.  Each model lane's
    * index must be the counter's (t_bpu_bad) */
   logic [`LG_BPU_TBL_SZ-1:0] r_bpu_cnt, t_bpu_hand, t_bpu_take;
   /* (a model PLA record's branch class from the full opword map: simulation
    * only -- in hardware there are no model pieces) */
   logic 	 w_hpla_br[2];
`ifdef FE_MODEL
   always_comb
     begin
	for(int f = 0; f < 2; f++)
	  w_hpla_br[f] = pla_map_rom[r_hand_rec[f].op].ild[5:2] != 4'd0;
     end
`else
   assign w_hpla_br[0] = 1'b0;
   assign w_hpla_br[1] = 1'b0;
`endif
   logic 	 t_bpu_bad;
   logic [63:0]  r_next_tag;
   /* E1 (FE68K.md "E"): the RTL enters a millicode routine itself
    * (w_mtake): the entry ROM's routine (gdec68k out_mce_*), x1-x4 and gpc
    * as two pieces of 4 and 1 addi lanes (w_ml), through the same
    * lane-to-slot path as the model's pieces (w_hl*: the lanes handed this
    * cycle, the RTL's entry or the model's) */
   logic 	 w_mtake, w_gd_mce_v, r_al_fault_end;
   /* N7b (FE68K.md "N7b"): the uncached re-run (fe68k.cc U2): the core's
    * report arms it (r_unc_assist, r_unc_pc), the restart there confirms it
    * (r_unc_armed), the decode there consumes it -- a MOVE with a memory
    * source and destination runs the unc_move routine (w_utake, E1's take
    * with that routine), anything else its own flow.  w_mtake is E1's or
    * this */
   logic 	 w_e1take, w_utake, w_ucand, r_unc_assist, r_unc_armed, r_unc_at;
   logic [31:0]  r_unc_pc;
   pla_map_t 	 w_gd_map;   /* the opword's PLA map entry, read with the length ROM (gdec68k) */
   logic 	 w_gd_fpla;   /* T4: a full-format index word's PLA record (gdec68k): its template's full variant */
   logic 	 w_gd_xpla;   /* T3: an XSEL variant that is a PLA record, and its key map entry (gdec68k) */
   logic [20:0]  w_gd_xmap;
   logic [14:0]  w_gd_mce;
   fe_lane_t 	 w_ml[5];
   fe_lane_t 	 w_hl[2][4];
   logic [2:0] 	 w_hl_len[2];
   wire [4:0] 	 w_lw_n2 = w_lw_n - {1'b0, w_lw_p1};
   /* N9 (FE68K.md "N9"): the lane positions a piece spans: its lanes are at
    * the core slots they fill (lane k in slot k; a lane that is two core
    * slots -- a writeback store, a cracked access -- leaves slot k + 1 free
    * for its second), so a lane is present when it is valid and inside the
    * span.  The lane count (w_hl_len, the field uops) is the span but for
    * low68k's and lfe68k's pieces, whose lanes are laid out at their slots */
   logic [2:0] 	 w_hl_span[2];
   logic [2:0] 	 w_hl_clen[2];
   logic 	 w_hl_pla[2];
   logic 	 w_hl_sys[2];
   /* N8f (FE68K.md "N8f"): the stops and the opword's fetch fault, the
    * RTL's: an opword the length ROM puts out of the slice (or the end
    * opword: a halt) goes out as a system stop uop (w_otake), a routine's brk
    * as an illegal uop at its pc (w_btake), a window that ends at a faulted
    * page before an opword as the fault uop (w_ftake); decode then waits for
    * the restart (r_fstop).  The reset sequence (the gsr write, once, at the
    * first restart: r_rst_pend) is the RTL's too (w_rtake) */
   logic 	 w_otake, w_ftake, w_btake, w_rtake, r_fstop, r_need_rst, r_rst_pend;
   /* N8g (FE68K.md "N8g"): a routine entry's 10 bytes, or a fault end with
    * the whole instruction (w_al10); a window cut short by a predicted-taken
    * end drops that prediction (w_drop: a resteer, not taken, at the window's
    * end, of the block that ends it), as the model's decode did */
   logic 	 w_al10, w_drop, w_ecand, w_gd_fixed;
   /* N8k: the uncached routine's entry with a full-format index word: x4,
    * the record's npc and the decode pc are the brief length's (the routine
    * adds the full-format words itself: fe68k.cc unc_entry's enter_mc) */
   logic [4:0] 	 w_gd_blen;
   logic [31:0]  w_mnpc;
   /* N8h (FE68K.md "N8h"): the SSW patch ahead of a patched routine's
    * gexit (its record's flag, not yet done: r_rq_fixo) -- ld.16u / andi /
    * ori / st.16 of the stacked SSW's SIZE bits, one ICQ instruction in two
    * entries (w_ptake, w_pl) */
   logic 	 r_rq_fixo[RQ_N], t_rq_curfixo, t_ppend, w_ptake;
   fe_lane_t 	 w_pl[4];
   /* N8i (FE68K.md "N8i"): MA re-runs and long flows through the long-flow
    * engine (lfe68k).  The MA state (the model's mis_*): the core's report
    * arms it (r_mis_pend, its pc, in millicode), the restart there starts it
    * (r_mis_mode; r_mis_first: the next routine word is the faulting one),
    * the 68k instruction's take or the faulting word's ends it.  In MA mode
    * the instruction at the pc goes to the engine (w_etake: low68k's lowered
    * list; MOVEM: lf68k's, a cycle later, w_lf_rdy) to be split, as does a
    * routine word with a guest access (w_wtake); a flow of more than one
    * ICQ instruction (or more than two pieces) goes there too, unsplit */
`include "lfe68k_tab.vh"
   logic 	 r_mis_pend, n_mis_pend, r_mis_mc, n_mis_mc, r_mis_mode, n_mis_mode, r_mis_first, n_mis_first;
   logic [31:0]  r_mis_pc, n_mis_pc;
   logic 	 w_mahere, w_etake, w_wtake, w_wword0, w_wword1, w_lw_lok;
   logic 	 w_lfe_start, w_lfe_busy, w_lfe_busy_n, w_lfe_fail, w_lfe_sys;
   logic [1:0] 	 w_lfe_np, w_lfe_go;
   fe_lane_t 	 w_lfe_lanes[2][4];
   logic [2:0] 	 w_lfe_plen[2], w_lfe_pclen[2];
   logic 	 w_lf_rdy;
   logic [5:0] 	 w_lf_un;
   lfe_u_t 	 w_es_u0, r_es_w, w_lfe_in_u, w_lf_ul_rd;
   logic [1:0] 	 w_es_src, r_es_src;
   logic [5:0] 	 w_lfe_in_ra;
   logic 	 w_lfe_in_busy;
   logic [5:0] 	 w_es_n;
   logic 	 w_es_ma, w_es_pla, w_es_mc, w_es_pred;
   logic [31:0]  w_es_pc, w_es_npc, w_es_ptgt;
   logic [5:0] 	 w_es_frec;
   logic [63:0]  w_es_tag;
   logic [`LG_BPU_TBL_SZ-1:0] w_es_bpu;
   logic [31:0]  r_mm_pc, r_mm_npc;
   logic [5:0] 	 r_mm_frec;
   logic [63:0]  r_mm_tag;
   logic [1:0] 	 w_drop_k;
   logic [31:0]  r_rst_pc, w_rst_info;
   fe_lane_t 	 w_sp;
   logic [31:0]  r_rst_info;   /* (a checkpoint's SR and whether it starts stopped: B5 / B8; 0x2700 in hardware) */
   assign w_rst_info = r_rst_info;
   logic [1:0] 	 w_hl_n;
   /* E2 (FE68K.md "E2"): the millicode ROM (mc68k_rom.hex, gen_ild68k: the
    * routines' 8,192 words) and its read: at each edge, the word at the
    * routine pc the model's next tick decodes at (FO_MPC_NEXT) and the next,
    * registered, for that tick (fe68k_mc_words).  The model's sequencer
    * stands in for the uPC until E3 */
`ifndef MC_ROM_HEX
`define MC_ROM_HEX "mc68k_rom.hex"
`endif
   logic [36:0]  mc_rom [0:8191];   /* (bit 32: E3's plain bit; 35:33: M2's control class, fe68k.cc MCC_*; 36: N7c's gfault) */
   /* N7c (FE68K.md "N7c"): a gfault / gfaultr word the RTL lowers (ROM bit
    * 36: every scope reaches it with an empty return stack) -- taken alone,
    * as a control word to the exception routine: x1 = the vector, x2 = gpc,
    * x3 = the record's 68k pc, jal to the routine (fe68k.cc lower_gfault);
    * the record's vector is the fault's, and fetch steers to its handler */
`include "mc68k_sym.vh"
   logic 	 w_gtake, w_gvv, w_gsteer;
   logic [7:0] 	 w_gvec;
   logic [31:0]  w_gtgt;
   fe_lane_t 	 w_gl[4];
   logic [31:0]  r_rq_pc[RQ_N];   /* (each record's 68k pc: x3) */
   logic [31:0]  t_rq_curpc;
   /* N7d: each record's npc -- where its 68k stream resumes (the steer's
    * handler); a restart into a routine resumes the decode pc at the oldest's */
   logic [31:0]  r_rq_npc[RQ_N];
   logic [31:0]  r_rs_npc;
   /* N8d (FE68K.md "N8d"): the fetch commands' header, the RTL's: the
    * restart (r_f4_rs*: its pc, a line-A routine's RAS push), the retired
    * history's op (r_f4_rh*: a 68k branch's from its record r_rh_* -- a
    * conditional shifts, a call pushes its npc, a return pops -- or a
    * line-A gexit's RAS push), the invalidate, running; and where a restart
    * into a routine resumes (the oldest record's npc, live) */
   logic [31:0]  r_rq_ras[RQ_N], t_rq_curras, t_rs_ras;
   logic [31:0]  r_mrec_ras[1 << `LG_BPU_TBL_SZ];
   logic [1:0] 	 r_rh_op[1 << `LG_BPU_TBL_SZ];
   logic [31:0]  r_rh_val[1 << `LG_BPU_TBL_SZ];
   logic 	 r_rh_unk[1 << `LG_BPU_TBL_SZ];
   logic 	 t_rhw_v[11], t_rhw_unk[11];
   logic [`LG_BPU_TBL_SZ-1:0] t_rhw_i[11];
   logic [1:0] 	 t_rhw_op[11];
   logic [31:0]  t_rhw_val[11];
   logic 	 n_f4_rh, n_f4_rh_took, n_f4_rh_unk, n_f4_rs, n_f4_rs_push, r_running;
   logic [1:0] 	 n_f4_rh_op;
   logic [31:0]  n_f4_rh_val, n_f4_rs_pc, n_f4_rs_pv, w_mc_pc;
   logic [255:0] r_f4h;
   logic [1023:0] w_f4_cmd;
   /* N7e (FE68K.md "N7e"): the exception return stack -- an exception
    * routine's gexit pushes the pc it stacked (its record's), RTE's entry pops
    * it and steers there; the retired copy moves as those gexits retire and
    * restores it at a restart (fe68k.cc ers_spec / ers_ret, 8 deep) */
   logic 	 r_rq_exc[RQ_N], r_rq_rte[RQ_N];
   logic [31:0]  r_rq_ers[RQ_N];
   logic 	 t_rq_curexc, t_rq_currte;
   logic [31:0]  t_rq_curers;
   logic [31:0]  r_ers_s[8], r_ers_r[8];
   logic [2:0] 	 r_ers_st, r_ers_rt;
   logic [1:0] 	 r_mrec_ersop[1 << `LG_BPU_TBL_SZ];   /* 1 push, 2 pop */
   logic [31:0]  r_mrec_ersv[1 << `LG_BPU_TBL_SZ];
   logic 	 w_rte, w_rsteer;
   logic [31:0]  w_rtgt;
   logic [31:0]  n_ers_s[8], n_ers_r[8];
   logic [2:0] 	 n_ers_st, n_ers_rt;
   initial $readmemh(`MC_ROM_HEX, mc_rom);
   logic 	 r_mcw_v;
   logic [31:0]  r_mcw_a;
   logic [36:0]  r_mcw0, r_mcw1;
   /* N8j: the two words read (w_mcw*): in hardware the ROM is two banks by
    * word parity, each one synchronous read (the words at a and a + 1 are
    * one in each), muxed after the bank registers -- Vivado's RAM inference
    * crashed on the two reads of one array (HARTHOptPrepRam) */
   logic [36:0]  w_mcw0, w_mcw1;
`ifdef FE_MODEL
   assign w_mcw0 = r_mcw0;
   assign w_mcw1 = r_mcw1;
`else
   logic [36:0]  mc_rom_e [0:4095], mc_rom_o [0:4095];
`ifdef VERILATOR
   /* (W0, the RTL-only simulation: the banks from the one image) */
   initial
     begin
	$readmemh(`MC_ROM_HEX, mc_rom);   /* (again: whatever order the initial blocks run in) */
	for(int i = 0; i < 4096; i++)
	  begin
	     mc_rom_e[i] = mc_rom[2 * i];
	     mc_rom_o[i] = mc_rom[2 * i + 1];
	  end
     end
`else
   initial $readmemh("mc68k_rom_e.hex", mc_rom_e);
   initial $readmemh("mc68k_rom_o.hex", mc_rom_o);
`endif
   logic [36:0]  r_mce, r_mco;
   logic 	 r_msel;
   assign w_mcw0 = r_msel ? r_mco : r_mce;
   assign w_mcw1 = r_msel ? r_mce : r_mco;
`endif
   /* N8a (FE68K.md "N8a"): the routine pc, the RTL's own (r_upc_v / r_upc:
    * the pc the next cycle's read is at) and the switch latency (r_uarm: the
    * cycle E3 waits after a routine's start or a restart into one).
    * Checked against the model's (FO_MPC_NEXT, FO_OWN_MC bits 16 / 32) at
    * each edge the model decoded nothing itself; resynchronized when it did */
   logic 	 r_upc_v, n_upc_v;
   logic [31:0]  r_upc, n_upc, t_uent;
   logic [1:0] 	 r_uarm, n_uarm;
   logic [5:0] 	 n_mc_frec;   /* (the routine's fetch record: its instruction's, r_mc_frec) */
`ifdef VERILATOR
   int 		 n8a_bad = 0, n8a_ok = 0;
   final $display("FE N8a: the routine pc checked at %0d edges, %0d differ", n8a_ok, n8a_bad);
`endif
   /* E3 (FE68K.md "E3"): the RTL takes the plain routine words at the pc the
    * model's tick left (the read's): w_e3_n of them (0-2), each one lane
    * (w_el) and one raw-queue entry, when nothing of the routine is the
    * model's (r_e3_own: fe68k.cc h3_own_mc, after its hand-over) */
   logic [5:0] 	 r_e3_own;
   logic [5:0] 	 r_mc_frec;
   logic [1:0] 	 w_e3_n;
   /* M1 (FE68K.md "M"): millicode's branch predictor -- a TAGE and a BTB, a
    * bp68k of its own (mbp, its TAGE keyed apart as the model's g_mdirp:
    * KX) -- looked up for the line of routine words decode reads next.
    * That pc is the model's, known only after its tick, so the lookup
    * going out at this edge is for the pc the RTL can make before it: past
    * this cycle's E3 take, else the read's, on the model's history of its
    * last tick (r_mghr).  At the edge, r_mlk_ok says whether that was the
    * pc and history the model's tick left.  The training port is the
    * model's retire (r_mup_*, FO_MUP_*).  M1 only checks it (fe68k_mbp_rsp:
    * every lookup's line against the model's tables) */
   logic [47:0]  r_mghr;
   logic [6:0] 	 r_mup_ctl;
   logic [31:0]  r_mup_end, r_mup_tgt;
   logic [47:0]  r_mup_ghr;
   logic 	 r_mlk_v, r_mlk_ok;
   logic [31:0]  r_mlk_line;
   logic [47:0]  r_mlk_ghr;
   logic [31:0]  w_mrd_pc;
   logic [47:0]  w_mrd_ghr;
   /* M2: the control words the RTL takes (E3's take, extended): a jal,
    * call or ret, a conditional (mbp's direction) or a bx on a register the
    * RTL does not know (M3: r_kf) and no plain word before it writes (mbp's
    * BTB), the first word or the second behind a plain one, on a lookup
    * that was this pc's and history (r_mlk_ok, its line); M3: a bx on a
    * known register, its table entry.  One a cycle: the
    * take ends at it.  The ret's target is the model's RAS top (r_mras_top);
    * its bpu index the model's next (r_bpu_next) */
   logic [31:0]  r_mras_top;
   logic [7:0] 	 r_mh_tosn;
   logic [63:0]  r_mxk;
   logic [31:0]  r_mxv;
   logic [9:0] 	 r_mrec_chk;
   /* N2b (FE68K.md "Milestone 4"): the RTL takes a routine's gexit (ROM
    * class 6, 7: the common `exit` routine's) as a gjr x0, gpc predicted to
    * the decode pc (where the 68k stream resumes: r_dpc).  The record queue
    * holds the flags of each routine in flight (entered, its gexit not
    * retired; the model's recs): STOP's (its exit's gexit stops the core:
    * m68k_stop) and an SSW patch's (the patch and its gexit stay the
    * model's).  Pushed as an entry reaches the hand port (the model's flow
    * with mc_head, or E1), popped as a gexit retires; a restart into a
    * routine keeps the oldest, a 68k restart none.  The newest is the
    * routine decode is in */
   localparam RQ_N = 4;   /* (W2h: never more than 3 in use) */
   localparam LG_RQ = 2;
   logic [10:0] 	 r_rq[RQ_N];   /* {vector valid, vector[7:0], SSW patch, STOP} */
   logic [4:0] 	 r_rq_n, t_rq_n;
   logic [LG_RQ-1:0] r_rq_h;
   /* the newest record's row: of the registers, and through this cycle's
    * hand-over (the sums wrap at the queue's size) */
   wire [LG_RQ-1:0] w_rq_rlast = r_rq_h + r_rq_n[LG_RQ-1:0] - LG_RQ'(1);
   wire [LG_RQ-1:0] w_rq_last = r_rq_h + t_rq_n[LG_RQ-1:0] - LG_RQ'(1);
   logic 	 w_rq_full;
   logic [10:0] 	 t_rq_cur;
   /* the routine's instruction's uop.vh t0_trc, t0_br (T0 trace), by opword:
    * always: the jumps, and what synchronizes the 68040's pipeline */
   logic [1:0] 	 r_rq_t0[RQ_N], t_rq_curt0;
   logic 	 w_t0_trc, w_t0_br;
   always_comb
     begin
	w_t0_trc = ((w_rc_op & 16'hffc0) == 16'h46c0) ||   /* MOVE to SR */
		   (w_rc_op == 16'h007c) || (w_rc_op == 16'h027c) || (w_rc_op == 16'h0a7c) ||
		   ((w_rc_op & 16'hfff8) == 16'h4e60) || (w_rc_op == 16'h4e7b) ||   /* MOVE to USP, MOVEC to Rc */
		   (((w_rc_op & 16'hf9c0) == 16'h08c0) && (w_rc_op[10:9] != 2'd0)) ||   /* CAS, CAS2 */
		   (((w_rc_op & 16'hff00) == 16'h0e00) && (w_rc_op[7:6] != 2'd3)) ||   /* MOVES */
		   ((w_rc_op & 16'hff00) == 16'hf400) || ((w_rc_op & 16'hffe0) == 16'hf500) ||
		   ((w_rc_op & 16'hffd8) == 16'hf548) ||   /* CINV, CPUSH, PFLUSH, PTEST */
		   (w_rc_op == 16'h4e73) || (w_rc_op == 16'h4e74) || (w_rc_op == 16'h4e75) || (w_rc_op == 16'h4e77) ||
		   ((w_rc_op & 16'hff80) == 16'h4e80) || ((w_rc_op & 16'hfe00) == 16'h6000);   /* JSR, JMP, BRA, BSR */
	w_t0_br = (((w_rc_op & 16'hf000) == 16'h6000) && !w_t0_trc) || ((w_rc_op & 16'hf0f8) == 16'h50c8) ||
		  ((w_rc_op & 16'hff80) == 16'hf280) || ((w_rc_op & 16'hfff8) == 16'hf248);
     end
   logic 	 t_rq_sv;
   logic [LG_RQ-1:0] t_rq_svi;
   logic [8:0] 	 t_rq_svv;
   /* N7a (FE68K.md "N7a"): an exception decode raises, the RTL's own (w_xtake:
    * the vector ROM, pla68k_dvec.hex), and the vector-target cache it steers
    * by (r_vtgt: each vector's handler, from its routine's retired gexit) */
`ifndef PLA_DVEC_HEX
 `define PLA_DVEC_HEX "pla68k_dvec.hex"
`endif
   logic [7:0] 	 dvec_rom [0:65535];
   initial $readmemh(`PLA_DVEC_HEX, dvec_rom);
   logic 	 w_xtake, w_xsteer;
   /* N8b (FE68K.md "N8b"): an interrupt, the RTL's own take (fe68k.cc
    * enter_exc irq): pending (r_irq_lvl, the core's level as the model's tick
    * saw it; r_irq_hold: a 68k restart's instruction goes first) at a 68k
    * boundary, ahead of any instruction take.  Its entry: x1 = level, x2 =
    * vector 24 + level, gpc = pc, the interrupt routine; the record keeps
    * its level (r_rq_irq), its gexit's bpu record too (r_mrec_irq), and the
    * gexit's retire acknowledges it (r_irq_ack) */
   logic [2:0] 	 r_irq_lvl;
   logic 	 r_irq_hold, n_irq_hold, w_ipend, w_itake, w_isteer;
   logic [7:0] 	 w_ivec;
   logic [31:0]  w_itgt;
   fe_lane_t 	 w_il[3];
   logic [2:0] 	 r_rq_irq[RQ_N], t_rq_curirq;
   logic [2:0] 	 r_mrec_irq[1 << `LG_BPU_TBL_SZ];
   logic 	 n_irq_ack;
   logic [2:0] 	 n_irq_ack_level;
   logic [7:0] 	 w_xvec;
   /* N8c (FE68K.md "N8c"): the assists, the RTL's takes (fe68k.cc assist):
    * the core's trap report arms one (r_as, r_as_pc; r_as_acc an access
    * fault, r_as_mc in millicode, r_as_dbl a double fault -- the model's
    * stop), the restart at its pc confirms it (r_as_armed), and the decode
    * there takes it before anything else (w_ashere): the zero-divide's
    * routine (w_ztake: E1's entry, divw or the DIVx.L routine), or the
    * access fault's exception (w_atake: N7a's entry, vector 2; its record's
    * SSW patch flag for a bitfield on memory, t_bfmem).  An access fault's
    * assist ends when the next gexit retires */
   logic 	 r_as, n_as, r_as_armed, n_as_armed, r_as_acc, n_as_acc, r_as_mc, n_as_mc, r_as_dbl, n_as_dbl;
   logic 	 r_exc_aerr, r_as_aerr, n_as_aerr;   /* or an address error, vector 3 */
   logic 	 r_exc_trc, r_as_trc, n_as_trc;   /* the assist is a trace exception (as an access fault's, vector 9) */
   logic [31:0]  r_as_pc, n_as_pc, r_as_upc, n_as_upc;
   logic 	 w_ashere, w_ztake, w_atake, w_dxtake, t_bfmem, t_await, r_al_taken_end;
   logic 	 w_dtake;   /* N8l: a double fault: the stop (fe68k.cc decode_one's assist_double) */
   /* N8l: a fetch fault at an extension word (the window ends at a faulted
    * page short of what the instruction needs: the decoder's length, an FPU
    * instruction's operand words, fe68k.cc fp_len), w_fxtake; a
    * privilege-first opword in user state takes the privilege violation
    * instead (w_pxtake), once nothing is ahead of it and no SR write is out */
   logic 	 w_fxtake, w_pxtake, w_fxcand, w_privf;
   logic [5:0] 	 w_fxneed, w_mcx;
   logic [15:0]  w_mcw;
   /* (a routine instruction's full-format words: fe68k.cc decode_one's
    * mc_full, the index word at the brief length's end) */
   function automatic logic [5:0] ext_more6(input logic [15:0] w);
      ext_more6 = w[8] ? (((w[5:4] == 2'd2) ? 6'd2 : (w[5:4] == 2'd3) ? 6'd4 : 6'd0) +
			  ((w[1:0] == 2'd2) ? 6'd2 : (w[1:0] == 2'd3) ? 6'd4 : 6'd0)) : 6'd0;
   endfunction
   function automatic logic [5:0] fp_len(input logic [15:0] op, input logic [15:0] cmd);
      logic [2:0] ty, mo, rg, oc;
      logic [5:0] immsz, eaw;
      begin
	 ty = op[8:6]; mo = op[5:3]; rg = op[2:0]; oc = cmd[15:13];
	 immsz = 6'd0;
	 fp_len = 6'd0;
	 if(op[15:9] == 7'b1111001)
	   begin
	      if((ty == 3'd0) && ((oc == 3'd0) || (oc == 3'd2)) && cmd[14])
		begin
		   case(cmd[12:10])
		     3'd0, 3'd1: immsz = 6'd4;
		     3'd2, 3'd3, 3'd7: immsz = 6'd12;
		     3'd4, 3'd6: immsz = 6'd2;
		     default: immsz = 6'd8;
		   endcase
		end
	      else if((ty == 3'd0) && (oc == 3'd4))
		begin
		   immsz = 6'd4 * ({5'd0, cmd[12]} + {5'd0, cmd[11]} + {5'd0, cmd[10]});
		end
	      else if(ty == 3'd1)
		begin
		   immsz = 6'd2;
		end
	      eaw = ((mo == 3'd5) || (mo == 3'd6)) ? 6'd2 : (mo != 3'd7) ? 6'd0 :
		    ((rg == 3'd0) || (rg == 3'd2) || (rg == 3'd3)) ? 6'd2 : (rg == 3'd1) ? 6'd4 : (rg == 3'd4) ? immsz : 6'd0;
	      case(ty)
		3'd0: fp_len = (((oc == 3'd0) || (oc == 3'd2)) && cmd[14] && (oc == 3'd2) && (cmd[15:10] == 6'b010111)) ? 6'd4 :
			       (((oc == 3'd0) || (oc == 3'd2)) && !cmd[14]) ? 6'd4 : 6'd4 + eaw;
		3'd1: fp_len = (mo == 3'd1) ? 6'd6 : ((mo == 3'd7) && (rg >= 3'd2) && (rg <= 3'd4)) ?
					   ((rg == 3'd2) ? 6'd6 : (rg == 3'd3) ? 6'd8 : 6'd4) : 6'd4 + eaw;
		3'd2: fp_len = 6'd4;
		3'd3: fp_len = 6'd6;
		3'd4, 3'd5: fp_len = 6'd2 + eaw;
		default: fp_len = 6'd0;
	      endcase
	   end
      end
   endfunction
   logic [31:0]  w_xtgt;
   fe_lane_t 	 w_xl[4];
   logic [127:0] w_rx_cmd[2];
   logic [31:0]  r_vtgt[256];
   logic [255:0] r_vtgt_v;
   logic [8:0] 	 r_mrec_vec[1 << `LG_BPU_TBL_SZ];
   logic 	 t_rq_push[2];
   logic [LG_RQ-1:0] t_rq_wi[2], t_rq_wi2;
   logic [4:0] 	 n_rq_n;
   logic [LG_RQ-1:0] n_rq_h_pre;
   logic [31:0]  t_rs_npc;
   logic [LG_RQ-1:0] n_rq_h;
   logic 	 w_m2_gexit;
   logic [1:0] 	 w_m2_ok, w_m2_ctl, w_m2_pred, w_m2_cond;
   /* a bx's known-register target (M3), made in the word's first cycle at the
    * read and used in its second: the register file's read, the shift and
    * the add are not in the take's cycle (a cycle per bx taken).  A gfault's
    * vector and its handler (r_gf_*, N7c) the same way */
   logic 	 r_bx_v, r_bx_kx, r_bx_pred, t_bx_kx, w_bx_rdy;
   logic 	 r_gf_vv, r_gf_hit, r_gf_ne, t_gf_vv;
   logic [7:0] 	 r_gf_vec, t_gf_vec;
   logic [31:0]  r_gf_tgt;
   logic [31:0]  r_bx_a, r_bx_tgt, t_bx_tgt;
   logic [31:0]  w_m2_tgt[2];
   logic 	 w_m2_gctl, w_m2_gpred, w_m2_gcond;
   logic [31:0]  w_m2_gtgt;
   /* M4 (FE68K.md "M"): millicode's history in RTL -- the speculative one
    * (r_mh: ghr and RAS, the model's mspec) and the retired one (r_mhr,
    * mret), fetch68k's hist_t and its ops.  The speculative history moves
    * with each millicode control word as it reaches dec68k's hand port, in
    * hand-over order: the model's (its handed lanes, r_hand) and then the
    * RTL's take (behind them).  A restart restores the retired history with
    * the cycle's retired branch.  Each control word's record (r_mrec_*, by
    * its bpu index: its class, npc and the history before it) retires it
    * into r_mhr and trains mbp (its conditionals on that history, a taken
    * bx into the BTB) -- the model's FO_MUP_* only checks it.  The history
    * the RTL takes with is r_mh with this cycle's handed lanes (t_mh_hand):
    * the model's own after its last tick when it has nothing unhanded,
    * which the take requires (and which fe68k_mh checks) */
   localparam NR = 4, RAS = 8;
   localparam BC_NONE = 3'd0, BC_COND = 3'd1, BC_UNCOND = 3'd2, BC_CALL = 3'd3, BC_RET = 3'd4, BC_IND = 3'd5,
     BC_EXIT = 3'd6;
`include "fe68k_blk.vh"
   localparam MREC_N = 1 << `LG_BPU_TBL_SZ;
   /* W2b: the bpu-indexed tables' write ports.  Ports 0-7 (and the r_rh
    * table's 0-9) are the model's hand lanes, never written without it: a
    * table with one port is LUT RAM, nine are flip-flops and a mux */
`ifdef FE_MODEL
   localparam MRW0 = 0, RHW0 = 0;
`else
   localparam MRW0 = 8, RHW0 = 10;
`endif
   hist_t 	 r_mh, r_mhr, t_mh_hand, t_mh_take, t_mhr_n;
   /* W2g: values are kept for x1-x31 and x48 only, so the file holds those
    * 32: x1-x31 at their own index, x48 at 0 (x0 is the zero register, never
    * written; the other registers are never known).  Storing all 64 left
    * Vivado 31 registers it could not prove were always 0 (about 3K LUTs and
    * 1K flip-flops) */
   /* W2h: and of those, only ten are ever read by a consumer (bx's target,
    * gfault's vector, the record's exception stack): x1, x3-x7, x11, x20, x22
    * and x48.  The file keeps those ten (KF_N), slot by kf_i; a write to any
    * other register leaves nothing known */
   localparam KF_N = 10;
   localparam logic [63:0] KF_SET = (64'd1 << 1) | (64'd1 << 3) | (64'd1 << 4) | (64'd1 << 5) | (64'd1 << 6) |
				    (64'd1 << 7) | (64'd1 << 11) | (64'd1 << 20) | (64'd1 << 22) | (64'd1 << 48);
   typedef struct packed {
      logic [KF_N-1:0][31:0] x;
      logic [KF_N-1:0] 	 k;
   } kfile_t;
   function automatic logic kf_live(input logic [5:0] r);
      kf_live = KF_SET[r];
   endfunction
   function automatic logic [3:0] kf_i(input logic [5:0] r);
      case(r)
	6'd1: kf_i = 4'd1;
	6'd3: kf_i = 4'd2;
	6'd4: kf_i = 4'd3;
	6'd5: kf_i = 4'd4;
	6'd6: kf_i = 4'd5;
	6'd7: kf_i = 4'd6;
	6'd11: kf_i = 4'd7;
	6'd20: kf_i = 4'd8;
	6'd22: kf_i = 4'd9;
	default: kf_i = 4'd0;   /* (x48) */
      endcase
   endfunction
   /* register r is known in f, and its value (meaningful only when known) */
   function automatic logic kf_known(input kfile_t f, input logic [5:0] r);
      kf_known = kf_live(r) && f.k[kf_i(r)];
   endfunction
   function automatic logic [31:0] kf_val(input kfile_t f, input logic [5:0] r);
      kf_val = f.x[kf_i(r)];
   endfunction
   /* (the check's and the debug's: the known mask by register number) */
   function automatic logic [63:0] kf_mask(input kfile_t f);
      logic [63:0] m;
      begin
	 m = 64'd0;
	 for(int r = 0; r < 64; r++)
	   m[r] = kf_known(f, 6'(r));
	 kf_mask = m;
      end
   endfunction
   kfile_t 	 r_kf, t_kf_hand, t_kf_take;
   function automatic kfile_t k_apply(input kfile_t f0, input logic head, input uisa_op_t op, input logic [5:0] rd,
				      input logic [5:0] rs1, input logic [5:0] rs2, input logic [31:0] imm,
				      input logic bwb);
      kfile_t f;
      logic   k1, k2, kn;
      logic [31:0] v1, v2, v;
      begin
	 f = f0;
	 if(head)
	   begin
	      f.k = '0;
	   end
	 if(bwb && kf_live(rs1))
	   begin
	      f.k[kf_i(rs1)] = 1'b0;
	   end
	 k1 = (rs1 == 6'd0) || kf_known(f, rs1);
	 k2 = (rs2 == 6'd0) || kf_known(f, rs2);
	 v1 = (rs1 == 6'd0) ? 32'd0 : kf_val(f, rs1);
	 v2 = (rs2 == 6'd0) ? 32'd0 : kf_val(f, rs2);
	 kn = 1'b0;
	 v = 32'd0;
	 case(op)
	   UISA_ADDI: begin kn = k1; v = v1 + imm; end
	   UISA_ANDI: begin kn = k1; v = v1 & imm; end
	   UISA_ORI: begin kn = k1; v = v1 | imm; end
	   UISA_XORI: begin kn = k1; v = v1 ^ imm; end
	   UISA_SLLI: begin kn = k1; v = v1 << imm[4:0]; end
	   UISA_SRLI: begin kn = k1; v = v1 >> imm[4:0]; end
	   UISA_LUI: begin kn = 1'b1; v = imm; end
	   UISA_ADD: begin kn = k1 && k2; v = v1 + v2; end
	   default: ;
	 endcase
	 if(op_writes_rd(op) && kf_live(rd))
	   begin
	      /* W2b: values are kept for x1-x31 and x48 only (millicode's bx
	       * registers, the entry's and the stack role's): a write to another
	       * leaves it unknown, and nothing writes it known */
	      f.k[kf_i(rd)] = kn;
	      f.x[kf_i(rd)] = kn ? v : 32'd0;
	   end
	 k_apply = f;
      end
   endfunction
   /* (the check's: fe68k.cc kfile::sum) */
   function automatic logic [31:0] k_sum(input kfile_t f);
      logic [31:0] s;
      begin
	 s = 32'd0;
	 for(int r = 0; r < 64; r++)
	   begin
	      s = s + (kf_known(f, 6'(r)) ? kf_val(f, 6'(r)) * 32'(2 * r + 1) : 32'd0);
	   end
	 k_sum = s;
      end
   endfunction
   logic [2:0] 	 r_mrec_cls[MREC_N];
   logic [31:0]  r_mrec_npc[MREC_N];
   logic [47:0]  r_mrec_ghr[MREC_N];
   /* the records written this cycle: the 8 hand lanes', then the take's */
   logic [8:0] 	 t_mrw_v;
   logic [`LG_BPU_TBL_SZ-1:0] t_mrw_i[9];
   logic [2:0] 	 t_mrw_cls[9];
   logic [31:0]  t_mrw_npc[9];
   logic [47:0]  t_mrw_ghr[9];
   logic 	 t_mup_v, t_mup_cond, t_mup_btb;
   logic [2:0] 	 t_mrc;
   logic [3:0] 	 w_mbp_hit;
   logic [11:0]  w_mbp_slot, w_mbp_cls;
   logic [127:0] w_mbp_tgt;
   logic [7:0] 	 w_mbp_dir;
   logic 	 w_mitp_hit;
   logic [2:0] 	 w_mitp_slot;
   logic [31:0]  w_mitp_tgt;
   fe_lane_t 	 w_el[2];
   uisa_dec_t 	 w_ed[2];
   logic [1:0] 	 w_dhand_n;
   /* W1: dec68k's hand port takes one piece a cycle.  A take of two pieces
    * (a routine's entry, a patch, low68k's two) hands the first and leaves
    * the second in the carry, which goes the next cycle; while it is full
    * nothing takes (w_hn, as the model's hand did).  W2b: the carry holds
    * the second piece's lanes, which go through piece 0's decoders the next
    * cycle (there are no piece-1 decoders) */
   logic 	 r_cy_v, n_cy_v, r_cy_rh;
   logic [2:0] 	 r_cy_len, n_cy_len, r_cy_span, n_cy_span, r_cy_clen, n_cy_clen;
   logic 	 r_cy_sys, n_cy_sys;
   fe_lane_t 	 r_cy_l[4], n_cy_l[4];
   logic [1:0] 	 w_hl_n0;
   logic [1:0] 	 w_hn;
   logic [1:0] 	 w_pn;
   /* the hand register: the piece or record taken last cycle, before the
    * uisa_uop decoders and dec68k (which writes it this cycle).  A take counts
    * it as an entry (w_occ_free) */
   logic [1:0] 	 r_hp_n;   /* 0 or 1 */
   logic [2:0] 	 r_hp_len[1], r_hp_span[1], r_hp_clen[1];
   logic 	 r_hp_pla[1], r_hp_sys[1];
   pla_rec_t 	 r_hp_rec;
   fe_lane_t 	 r_hp_l[1][4];
   logic [2:0] 	 w_dec_occ;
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
   logic [2:0] 	 w_f4_qn, r_al_qn;   /* (r_al_qn: the window's blocks, as it was read) */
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
	      .drop_valid(m68k_mode & l2_drop_req), .drop_addr(32'(l2_drop_addr)), .drop_done(l2_drop_done), .inv_done(w_l1i_inv_done),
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
   /* E3: the read's two words, decoded (their own block: the take reads them) */
   always_comb
     begin
	for(int k = 0; k < 2; k++)
	  begin
	     w_ed[k] = uisa_decode((k == 0) ? w_mcw0[31:0] : w_mcw1[31:0]);
	  end
     end
   /* M2: each word's prediction (word k at r_mcw_a + 4k: its slot of the
    * looked-up line is the parcel its npc ends) */
   always_comb
     begin
	for(int k = 0; k < 2; k++)
	  begin
	     logic [36:0] w;
	     logic [31:0] pc, npc, bt;
	     logic [2:0]  sl, cls;
	     logic 	  bh, fresh;
	     w = (k == 0) ? w_mcw0 : w_mcw1;
	     pc = r_mcw_a + 32'(4 * k);
	     npc = pc + 32'd4;
	     cls = w[35:33];
	     sl = {pc[3:2], 1'b1};
	     fresh = r_mlk_v && (pc[31:4] == r_mlk_line[31:4]) && (r_mlk_ghr == t_mh_hand.ghr);
	     bh = 1'b0;
	     bt = npc;
	     for(int x = 0; x < 4; x++)
	       begin
		  if(w_mbp_hit[x] && (w_mbp_slot[3*x +: 3] == sl))
		    begin
		       bh = 1'b1;
		       bt = w_mbp_tgt[32*x +: 32];
		    end
	       end
	     w_m2_ctl[k] = !w[32] && (cls != 3'd0);
	     w_m2_cond[k] = (cls == 3'd4);
	     w_m2_pred[k] = 1'b0;
	     w_m2_tgt[k] = npc;
	     case(cls)
	       3'd1, 3'd2:
		 begin
		    w_m2_pred[k] = 1'b1;
		    w_m2_tgt[k] = pc + w_ed[k].imm;
		 end
	       3'd3:
		 begin
		    w_m2_pred[k] = 1'b1;
		    w_m2_tgt[k] = t_mh_hand.ras[t_mh_hand.tos];
		 end
	       3'd4:
		 begin
		    w_m2_pred[k] = w_mbp_dir[sl];
		    w_m2_tgt[k] = w_mbp_dir[sl] ? pc + w_ed[k].imm : npc;
		 end
	       3'd5:
		 begin
		    w_m2_pred[k] = r_bx_kx ? r_bx_pred : (bh && (bt != npc));
		    w_m2_tgt[k] = r_bx_kx ? r_bx_tgt : bt;
		 end
	       3'd6, 3'd7:
		 begin
		    w_m2_pred[k] = 1'b1;
		    w_m2_tgt[k] = r_dpc;
		 end
	       default: ;
	     endcase
	     if(((k == 0) ? w_mcw0[36] : w_mcw1[36]))
	       begin
		  w_m2_ctl[k] = 1'b1;
		  w_m2_pred[k] = 1'b1;
		  w_m2_tgt[k] = MC_EP_EXC_A;
	       end
	     w_m2_ok[k] = ((k == 0) && w_mcw0[36] && (t_rq_n != 5'd0) && w_bx_rdy) ||
			  w[32] || (cls == 3'd1) || (cls == 3'd2) || (cls == 3'd3) || ((cls == 3'd4) && fresh) ||
			  ((cls == 3'd5) && (k == 0) && w_bx_rdy && (fresh || r_bx_kx)) ||
			  ((cls[2:1] == 2'b11) && (t_rq_n != 5'd0) && !t_ppend);
	  end
     end
   /* M3: a bx on a known register: its table entry (exec.sv w_bx_target), for
    * the word's next cycle (W1: word 1 is never taken) */
   always_comb
     begin
	logic [31:0] xm;
	xm = (w_ed[0].imm[9:5] == 5'd0) ? 32'hffffffff : ~(32'hffffffff << w_ed[0].imm[9:5]);
	t_bx_kx = kf_known(t_kf_hand, w_ed[0].rs1);
	t_bx_tgt = ((kf_val(t_kf_hand, w_ed[0].rs1) >> w_ed[0].imm[4:0]) & xm) << 2;
	t_gf_vv = (w_ed[0].op == UISA_GFAULT) || t_bx_kx;
	t_gf_vec = (w_ed[0].op == UISA_GFAULT) ? w_ed[0].imm[7:0] : 8'(kf_val(t_kf_hand, w_ed[0].rs1));
     end
   assign w_bx_rdy = r_bx_v && (r_bx_a == r_mcw_a);
   always_ff@(posedge clk)
     begin
	r_bx_v <= !reset && r_mcw_v;
	r_bx_a <= r_mcw_a;
	r_bx_kx <= t_bx_kx;
	r_bx_tgt <= r_mcw_a + 32'd4 + t_bx_tgt;
	r_bx_pred <= t_bx_tgt != 32'd0;
	r_gf_vv <= t_gf_vv;
	r_gf_vec <= t_gf_vec;
	r_gf_hit <= t_gf_vv && r_vtgt_v[t_gf_vec];
	r_gf_tgt <= r_vtgt[t_gf_vec];
	r_gf_ne <= r_vtgt[t_gf_vec] != r_dpc;
     end
   /* the take's control word (its last word) */
   always_comb
     begin
	logic t_gi;
	t_gi = (w_e3_n == 2'd2);
	w_m2_gctl = (w_e3_n != 2'd0) && w_m2_ctl[t_gi];
	w_m2_gpred = w_m2_gctl && w_m2_pred[t_gi];
	w_m2_gcond = w_m2_gctl && w_m2_cond[t_gi];
	w_m2_gtgt = w_m2_tgt[t_gi];
	w_m2_gexit = w_m2_gctl && (((t_gi ? w_mcw1[35:33] : w_mcw0[35:33]) & 3'b110) == 3'b110);
	w_gtake = (w_e3_n == 2'd1) && w_mcw0[36];
     end
   /* M1: millicode's predictor (M2: its lookup is for the pc and history past
    * this cycle's take, its control word's included) */
   assign w_mrd_pc = w_m2_gpred ? w_m2_gtgt : r_mcw_a + 32'(4 * int'(w_e3_n));
   assign w_mrd_ghr = t_mh_take.ghr;
   /* M4: the history through this cycle's hand-over and take, the retired
    * one through its retired branch, the records */
   always_comb
     begin
	logic [3:0] cti;
	logic [2:0] c;
	t_mh_hand = r_mh;
	for(int i = 0; i < 8; i++)
	  begin
	     t_mrw_v[i] = 1'b0;
	     t_mrw_i[i] = '0;
	     t_mrw_cls[i] = BC_NONE;
	     t_mrw_npc[i] = 32'd0;
	     t_mrw_ghr[i] = 48'd0;
	  end
	for(int f = 0; f < 2; f++)
	  begin
	     for(int k = 0; k < 4; k++)
	       begin
		  cti = op_cti(w_hand[f][k].op);
		  c = (cti == 4'd1) ? BC_COND : (cti == 4'd2) ? BC_UNCOND : (cti == 4'd3) ? BC_IND :
		      (cti == 4'd4) ? BC_CALL : (cti == 4'd5) ? BC_RET : (cti == 4'd9) ? BC_EXIT : BC_NONE;
		  if((2'(f) < r_hand_n) && !r_hand_pla[f] && (3'(k) < r_hand_len[f]) && w_hand[f][k].mc &&
		     (c != BC_NONE))
		    begin
		       t_mrw_v[4*f + k] = 1'b1;
		       t_mrw_i[4*f + k] = w_hand[f][k].bpu;
		       t_mrw_cls[4*f + k] = c;
		       t_mrw_npc[4*f + k] = w_hand[f][k].npc;
		       t_mrw_ghr[4*f + k] = t_mh_hand.ghr;
		       t_mh_hand = h_apply(t_mh_hand, c, w_hand[f][k].pred, w_hand[f][k].npc);
		    end
	       end
	  end
	/* the retired branch (a millicode one): its record */
	t_mrc = r_mrec_cls[branch_bpu_idx];
	t_mhr_n = r_mhr;
	t_mup_v = 1'b0;
	t_mup_cond = 1'b0;
	t_mup_btb = 1'b0;
	if(m68k_mode && branch_pc_valid && branch_mc)
	  begin
	     t_mhr_n = h_apply(r_mhr, t_mrc, took_branch, r_mrec_npc[branch_bpu_idx]);
	     t_mup_cond = (t_mrc == BC_COND);
	     t_mup_btb = (t_mrc == BC_IND) && took_branch;
	     t_mup_v = t_mup_cond || t_mup_btb;
	  end
     end
   /* (the take's, its own block: the take reads t_mh_hand) */
   always_comb
     begin
	logic [2:0] c;
	c = BC_NONE;
	t_mh_take = t_mh_hand;
	t_mrw_v[8] = 1'b0;
	t_mrw_i[8] = '0;
	t_mrw_cls[8] = BC_NONE;
	t_mrw_npc[8] = 32'd0;
	t_mrw_ghr[8] = 48'd0;
	if(w_m2_gctl)
	  begin
	     c = BC_NONE;
	     case(((w_e3_n == 2'd2) ? w_mcw1[35:33] : w_mcw0[35:33]))
	       3'd1: c = BC_UNCOND;
	       3'd2: c = BC_CALL;
	       3'd3: c = BC_RET;
	       3'd4: c = BC_COND;
	       3'd5: c = BC_IND;
	       3'd6, 3'd7: c = BC_EXIT;
	       default: ;
	     endcase
	     c = w_gtake ? BC_UNCOND : c;
	     t_mrw_v[8] = 1'b1;
	     t_mrw_i[8] = t_bpu_hand;
	     t_mrw_cls[8] = c;
	     t_mrw_npc[8] = r_mcw_a + 32'(4 * int'(w_e3_n));
	     t_mrw_ghr[8] = t_mh_hand.ghr;
	     t_mh_take = h_apply(t_mh_hand, c, w_m2_gpred, r_mcw_a + 32'(4 * int'(w_e3_n)));
	  end
     end
   always_ff@(posedge clk)
     begin
	if(reset || !m68k_mode)
	  begin
	     r_mh <= '0;
	     r_mhr <= '0;
	  end
	else
	  begin
	     r_mh <= n_rs_new ? t_mhr_n : t_mh_take;
	     r_mhr <= t_mhr_n;
	  end
	for(int i = MRW0; i < 9; i++)
	  begin
	     if(t_mrw_v[i])
	       begin
		  r_mrec_cls[t_mrw_i[i]] <= t_mrw_cls[i];
		  r_mrec_npc[t_mrw_i[i]] <= t_mrw_npc[i];
		  r_mrec_ghr[t_mrw_i[i]] <= t_mrw_ghr[i];
	       end
	  end
	/* the training port: the retired branch's record (registered as the
	 * model's command was) */
	r_mup_ctl <= (reset || !t_mup_v) ? 7'd0 : {BC_IND & {3{t_mup_btb}}, t_mup_btb, took_branch, t_mup_cond, 1'b1};
	r_mup_end <= r_mrec_npc[branch_bpu_idx];
	r_mup_ghr <= r_mrec_ghr[branch_bpu_idx];
	r_mup_tgt <= 32'(branch_target);
     end
   /* M3 (FE68K.md "M3"): the registers whose value decode knows (fe68k.cc
    * kfile): one file, moved by each lane as it reaches dec68k's hand port --
    * the model's (r_hand, PLA records aside), then the RTL's own entry (E1)
    * or take (E3).  A routine's first uop clears it; an addi / andi / ori /
    * xori / slli / srli / lui or add of known operands writes a known value,
    * any other write an unknown one; a folded base update makes its base
    * unknown.  A restart keeps it.  The take reads it with this cycle's
    * handed lanes (t_kf_hand) */
   always_comb
     begin
	t_kf_hand = r_kf;
	for(int f = 0; f < 2; f++)
	  begin
	     for(int k = 0; k < 4; k++)
	       begin
		  if((2'(f) < r_hand_n) && !r_hand_pla[f] && (3'(k) < r_hand_len[f]))
		    begin
		       t_kf_hand = k_apply(t_kf_hand, (k == 0) && r_hand_mch[f], w_hand[f][k].op, w_hand[f][k].rd,
					   w_hand[f][k].rs1, w_hand[f][k].rs2, w_hand[f][k].imm, w_hand[f][k].bwb);
		    end
	       end
	  end
     end
   always_comb
     begin
	t_kf_take = t_kf_hand;
	if(w_mtake)
	  begin
	     for(int k = 0; k < 5; k++)
	       begin
		  t_kf_take = k_apply(t_kf_take, k == 0, w_ml[k].op, w_ml[k].rd, w_ml[k].rs1, w_ml[k].rs2, w_ml[k].imm,
				      1'b0);
	       end
	  end
	else if(w_lfe_start)
	  begin
	     /* N8i: a long-flow engine's flow clears the known values (its uops
	      * then leave them as they are: a restart may cut its hand-over, and
	      * the model's follow saw the whole flow); the model's the same */
	     t_kf_take = '0;
	  end
	else if(w_ptake || w_rtake || w_itake || w_xtake)
	  begin
	     /* W2b: the rare entries (a patch, the reset sequence, an interrupt's
	      * or an exception's routine) clear it: their routines' bx are
	      * predicted without it (each lane a take writes is a link in the
	      * file's update chain: 19.4K LUTs in W1) */
	     t_kf_take = '0;
	  end
	/* (W2b: a 68k flow's lanes (w_stake) leave it as it is, as a PLA
	 * record's do: the file is for the routine decode is in, and every
	 * routine's entry clears it first) */
	else if(w_stake)
	  begin
	  end
	else if(w_gtake)
	  begin
	     for(int k = 0; k < 4; k++)
	       begin
		  t_kf_take = k_apply(t_kf_take, 1'b0, w_gl[k].op, w_gl[k].rd, w_gl[k].rs1, w_gl[k].rs2, w_gl[k].imm, 1'b0);
	       end
	  end
	else
	  begin
	     /* (W1: one word a cycle) */
	     if(w_e3_n != 2'd0)
	       begin
		  t_kf_take = k_apply(t_kf_take, 1'b0, w_ed[0].op, w_ed[0].rd, w_ed[0].rs1, w_ed[0].rs2, w_ed[0].imm, 1'b0);
	       end
	  end
     end
   always_ff@(posedge clk)
     begin
	r_kf <= (reset || !m68k_mode) ? '0 : t_kf_take;
     end
   always_comb
     begin
	t_bpu_hand = r_bpu_cnt;
	t_bpu_bad = 1'b0;
	for(int f = 0; f < 2; f++)
	  begin
	     if(2'(f) < r_hand_n)
	       begin
		  if(r_hand_pla[f])
		    begin
		       if(w_hpla_br[f])
			 begin
			    t_bpu_bad = t_bpu_bad || (r_hand_rec[f].bpu != t_bpu_hand);
			    t_bpu_hand = t_bpu_hand + 1'b1;
			 end
		    end
		  else
		    begin
		       for(int k = 0; k < 4; k++)
			 begin
			    if((3'(k) < r_hand_len[f]) && (op_cti(w_hand[f][k].op) != 4'd0))
			      begin
				 t_bpu_bad = t_bpu_bad || (w_hand[f][k].bpu != t_bpu_hand);
				 t_bpu_hand = t_bpu_hand + 1'b1;
			      end
			 end
		    end
	       end
	  end
     end
   /* N8d: each 68k control uop's retired-history op, in hand-over order (as
    * N1's counter): the model's lanes (from the op), its PLA records (their
    * class is the model's: unknown here), then the RTL's take */
   always_comb
     begin
	logic [`LG_BPU_TBL_SZ-1:0] bi;
	logic [3:0] cti;
	bi = r_bpu_cnt;
	cti = 4'd0;
	for(int i = 0; i < 11; i++)
	  begin
	     t_rhw_v[i] = 1'b0;
	     t_rhw_unk[i] = 1'b0;
	     t_rhw_i[i] = '0;
	     t_rhw_op[i] = 2'd0;
	     t_rhw_val[i] = 32'd0;
	  end
	for(int f = 0; f < 2; f++)
	  begin
	     if(2'(f) < r_hand_n)
	       begin
		  if(r_hand_pla[f])
		    begin
		       if(w_hpla_br[f])
			 begin
			    t_rhw_v[4 * f] = 1'b1;
			    t_rhw_unk[4 * f] = 1'b1;
			    t_rhw_i[4 * f] = bi;
			    bi = bi + 1'b1;
			 end
		    end
		  else
		    begin
		       for(int k = 0; k < 4; k++)
			 begin
			    cti = op_cti(w_hand[f][k].op);
			    if((3'(k) < r_hand_len[f]) && (cti != 4'd0))
			      begin
				 t_rhw_v[4 * f + k] = 1'b1;
				 /* (the model's lanes: the op (a guest branch) does not say call or
				  * jump, nor whether fetch had its record: the model's op) */
				 t_rhw_unk[4 * f + k] = !w_hand[f][k].mc;
				 t_rhw_i[4 * f + k] = bi;
				 t_rhw_op[4 * f + k] = w_hand[f][k].mc ? 2'd0 : (cti == 4'd1) ? 2'd1 : (cti == 4'd4) ? 2'd2 :
						       (cti == 4'd5) ? 2'd3 : 2'd0;
				 t_rhw_val[4 * f + k] = w_hand[f][k].npc;
				 bi = bi + 1'b1;
			      end
			 end
		    end
	       end
	  end
	if(w_take && (w_vf_cls != 3'd0))
	  begin
	     t_rhw_v[10] = 1'b1;
	     t_rhw_i[10] = t_bpu_hand;
	     t_rhw_op[10] = (w_vf_cls == BC_COND) ? (w_vf_btb ? 2'd1 : 2'd0) : (w_vf_cls == BC_CALL) ? 2'd2 : (w_vf_cls == BC_RET) ? 2'd3 : 2'd0;
	     t_rhw_val[10] = w_rc_npc;
	  end
     end
   always_comb
     begin
	/* the header after this edge */
	n_f4_rh = 1'b0;
	n_f4_rh_unk = 1'b0;
	n_f4_rh_op = 2'd0;
	n_f4_rh_took = took_branch;
	n_f4_rh_val = 32'd0;
	if(branch_pc_valid && !branch_mc && (r_rh_op[branch_bpu_idx] != 2'd0 || r_rh_unk[branch_bpu_idx]))
	  begin
	     n_f4_rh = r_rh_op[branch_bpu_idx] != 2'd0;
	     n_f4_rh_unk = r_rh_unk[branch_bpu_idx];
	     n_f4_rh_op = r_rh_op[branch_bpu_idx];
	     n_f4_rh_val = r_rh_val[branch_bpu_idx];
	  end
	else if(branch_pc_valid && branch_mc && (r_mrec_cls[branch_bpu_idx] == BC_EXIT) && (r_mrec_ras[branch_bpu_idx] != 32'd0))
	  begin
	     n_f4_rh = 1'b1;
	     n_f4_rh_op = 2'd2;
	     n_f4_rh_val = r_mrec_ras[branch_bpu_idx];
	  end
	n_f4_rs = n_rs_new;
	n_f4_rs_pc = restart_mc ? t_rs_npc : 32'(restart_pc);
	n_f4_rs_push = n_rs_new && restart_mc && (n_rq_n != 5'd0) && (t_rs_ras != 32'd0);
	n_f4_rs_pv = n_f4_rs_push ? t_rs_ras : 32'd0;
	/* (the live value: the oldest record's npc, the model's recs.front()) */
	w_mc_pc = (r_rq_n != 5'd0) ? r_rq_npc[r_rq_h] : 32'd0;
	w_f4_cmd = {r_f4_cmd[1023:256], r_f4h[255:224], w_mc_pc, r_f4h[191:0]};
     end
   always_ff@(posedge clk)
     begin
	for(int i = RHW0; i < 11; i++)
	  begin
	     if(t_rhw_v[i])
	       begin
		  r_rh_op[t_rhw_i[i]] <= t_rhw_op[i];
		  r_rh_val[t_rhw_i[i]] <= t_rhw_val[i];
		  r_rh_unk[t_rhw_i[i]] <= t_rhw_unk[i];
	       end
	  end
	r_running <= !reset && m68k_mode && (r_running || n_rs_new);
	/* N8f */
	r_fstop <= !reset && m68k_mode && !n_rs_new && (r_fstop || w_otake || w_ftake || w_fxtake || w_btake || w_dtake || (w_lfe_fail && (w_lfe_go != 2'd0)));
	r_need_rst <= (reset || !m68k_mode) ? 1'b1 : (r_need_rst && !n_rs_new);
	r_rst_pend <= !reset && m68k_mode && ((r_need_rst && n_rs_new) || (r_rst_pend && !w_rtake));
	if(r_need_rst && n_rs_new)
	  begin
	     r_rst_pc <= 32'(restart_pc);
	  end
     end
   always_comb
     begin
	t_bpu_take = t_bpu_hand + `LG_BPU_TBL_SZ'(w_m2_gctl) + `LG_BPU_TBL_SZ'(w_take && (w_vf_cls != 3'd0));
     end
   always_ff@(posedge clk)
     begin
	r_bpu_cnt <= (reset || !m68k_mode) ? '0 : t_bpu_take;
     end
   /* N2b: the record queue through this cycle's hand-over (t_rq_n, the
    * newest's flags t_rq_cur); then (n_rq_*) E1's entry, the retired gexit,
    * a restart */
   always_comb
     begin
	t_rq_n = r_rq_n;
	t_rq_cur = (r_rq_n != 5'd0) ? r_rq[w_rq_rlast] : 11'd0;
	t_rq_curt0 = (r_rq_n != 5'd0) ? r_rq_t0[w_rq_rlast] : 2'd0;
	t_rq_curpc = (r_rq_n != 5'd0) ? r_rq_pc[w_rq_rlast] : 32'd0;
	t_rq_curexc = (r_rq_n != 5'd0) && r_rq_exc[w_rq_rlast];
	t_rq_currte = (r_rq_n != 5'd0) && r_rq_rte[w_rq_rlast];
	t_rq_curers = (r_rq_n != 5'd0) ? r_rq_ers[w_rq_rlast] : 32'd0;
	t_rq_curirq = (r_rq_n != 5'd0) ? r_rq_irq[w_rq_rlast] : 3'd0;
	t_rq_curras = (r_rq_n != 5'd0) ? r_rq_ras[w_rq_rlast] : 32'd0;
	t_rq_curfixo = (r_rq_n != 5'd0) && r_rq_fixo[w_rq_rlast];
	t_rq_sv = 1'b0;
	t_rq_svi = '0;
	t_rq_svv = 9'd0;
	for(int f = 0; f < 2; f++)
	  begin
	     t_rq_push[f] = (2'(f) < r_hand_n) && !r_hand_pla[f] && r_hand_mch[f];
	     t_rq_wi[f] = r_rq_h + t_rq_n[LG_RQ-1:0];
	     if(t_rq_push[f])
	       begin
		  t_rq_n = t_rq_n + 5'd1;
		  t_rq_cur = r_hand_mrf[f];
		  t_rq_curt0 = 2'd0;
		  t_rq_curpc = w_hand[f][0].pc;
		  t_rq_curexc = r_hand_exc[f];
		  t_rq_currte = r_hand_rte[f];
		  t_rq_curers = r_hand_ers[f];
		  t_rq_curirq = r_hand_irq[f];
		  t_rq_curras = r_hand_ras[f];
		  t_rq_curfixo = 1'b0;
	       end
	     if((2'(f) < r_hand_n) && !r_hand_pla[f] && r_hand_setv[f] && r_hand_exc[f])
	       begin
		  t_rq_curexc = 1'b1;
		  t_rq_curers = r_hand_ers[f];
	       end
	     /* (a gfault's lowering: the routine's vector is now its) */
	     if((2'(f) < r_hand_n) && !r_hand_pla[f] && r_hand_setv[f] && (t_rq_n != 5'd0))
	       begin
		  t_rq_sv = 1'b1;
		  t_rq_svi = r_rq_h + t_rq_n[LG_RQ-1:0] - LG_RQ'(1);
		  t_rq_svv = r_hand_mrf[f][10:2];
		  t_rq_cur[10:2] = r_hand_mrf[f][10:2];
	       end
	  end
     end
   /* N7e: the stack's next state, in hand-over order: the model's lanes (an
    * exception routine's gexit pushes, RTE's entry pops), then the RTL's take
    * (its gexit, RTE's E1 take); a restart takes the retired copy after this
    * cycle's retire */
   always_comb
     begin
	logic rpush, rpop;
	for(int i = 0; i < 8; i++)
	  begin
	     n_ers_s[i] = r_ers_s[i];
	     n_ers_r[i] = r_ers_r[i];
	  end
	n_ers_st = r_ers_st;
	n_ers_rt = r_ers_rt;
	for(int f = 0; f < 2; f++)
	  begin
	     if((2'(f) < r_hand_n) && !r_hand_pla[f] && r_hand_mch[f] && r_hand_rte[f])
	       begin
		  n_ers_st = n_ers_st - 3'd1;
	       end
	     for(int k = 0; k < 4; k++)
	       begin
		  if((2'(f) < r_hand_n) && !r_hand_pla[f] && (3'(k) < r_hand_len[f]) && w_hand[f][k].mc &&
		     (op_cti(w_hand[f][k].op) == 4'd9) && t_rq_curexc)
		    begin
		       n_ers_st = n_ers_st + 3'd1;
		       n_ers_s[n_ers_st] = t_rq_curers;
		    end
	       end
	  end
	if(w_m2_gexit && t_rq_curexc)
	  begin
	     n_ers_st = n_ers_st + 3'd1;
	     n_ers_s[n_ers_st] = t_rq_curers;
	  end
	if(w_mtake && w_rte)
	  begin
	     n_ers_st = n_ers_st - 3'd1;
	  end
	rpush = branch_pc_valid && branch_mc && (r_mrec_cls[branch_bpu_idx] == BC_EXIT) &&
		(r_mrec_ersop[branch_bpu_idx] == 2'd1);
	rpop = branch_pc_valid && branch_mc && (r_mrec_cls[branch_bpu_idx] == BC_EXIT) &&
	       (r_mrec_ersop[branch_bpu_idx] == 2'd2);
	if(rpush)
	  begin
	     n_ers_rt = r_ers_rt + 3'd1;
	     n_ers_r[n_ers_rt] = r_mrec_ersv[branch_bpu_idx];
	  end
	else if(rpop)
	  begin
	     n_ers_rt = r_ers_rt - 3'd1;
	  end
	if(n_rs_new)
	  begin
	     for(int i = 0; i < 8; i++)
	       begin
		  n_ers_s[i] = n_ers_r[i];
	       end
	     n_ers_st = n_ers_rt;
	  end
     end
   always_comb
     begin
	t_rq_wi2 = r_rq_h + t_rq_n[LG_RQ-1:0];
	n_rq_n = t_rq_n + 5'(w_mtake) + 5'(w_xtake) + 5'(w_itake);
	n_rq_h = r_rq_h;
	if(branch_pc_valid && branch_mc && (r_mrec_cls[branch_bpu_idx] == BC_EXIT) && (n_rq_n != 5'd0))
	  begin
	     n_rq_h = r_rq_h + LG_RQ'(1);
	     n_rq_n = n_rq_n - 5'd1;
	  end
	n_rq_h_pre = n_rq_h;
	t_rs_npc = r_rq_npc[n_rq_h];
	t_rs_ras = r_rq_ras[n_rq_h];
	for(int f = 0; f < 2; f++)
	  begin
	     if(t_rq_push[f] && (t_rq_wi[f] == n_rq_h))
	       begin
		  t_rs_npc = r_hand_npc[f];
		  t_rs_ras = r_hand_ras[f];
	       end
	     else if((2'(f) < r_hand_n) && !r_hand_pla[f] && r_hand_setn[f] && (t_rq_n != 5'd0) &&
		     (w_rq_last == n_rq_h))
	       begin
		  t_rs_npc = r_hand_npc[f];
	       end
	  end
	if(n_rs_new)
	  begin
	     n_rq_n = (restart_mc && (n_rq_n != 5'd0)) ? 5'd1 : 5'd0;
	  end
     end
   always_ff@(posedge clk)
     begin
	r_rq_n <= (reset || !m68k_mode) ? 5'd0 : n_rq_n;
`ifdef VERILATOR
	if(!reset && m68k_mode && (n_rq_n > 5'(RQ_N)))
	  begin
	     $display("FE W2h: the routine queue overflows (%0d of %0d)", n_rq_n, RQ_N);
	     $stop;
	  end
`endif
	r_rq_h <= (reset || !m68k_mode) ? '0 : n_rq_h;
	for(int f = 0; f < 2; f++)
	  begin
	     if(t_rq_push[f])
	       begin
		  r_rq[t_rq_wi[f]] <= r_hand_mrf[f];
		  r_rq_pc[t_rq_wi[f]] <= w_hand[f][0].pc;
	       end
	  end
	if(w_mtake || w_xtake || w_itake)
	  begin
	     r_rq_pc[t_rq_wi2] <= r_gd_pc2;
	     r_rq_npc[t_rq_wi2] <= w_itake ? w_itgt : w_xtake ? w_xtgt : w_rte ? w_rtgt : w_mnpc;
	     r_rq_exc[t_rq_wi2] <= w_xtake || w_itake;
	     r_rq_t0[t_rq_wi2] <= w_mtake ? {w_t0_trc, w_t0_br} : 2'd0;
	     r_rq_rte[t_rq_wi2] <= w_mtake && w_rte;
	     r_rq_ers[t_rq_wi2] <= r_gd_pc2;
	     r_rq_irq[t_rq_wi2] <= w_itake ? r_irq_lvl : 3'd0;
	     r_rq_ras[t_rq_wi2] <= (w_dxtake && (w_xvec == 8'd10)) ? r_gd_pc2 + 32'd2 : 32'd0;
	  end
	for(int f = 0; f < 2; f++)
	  begin
	     if(t_rq_push[f])
	       begin
		  r_rq_npc[t_rq_wi[f]] <= r_hand_npc[f];
		  r_rq_exc[t_rq_wi[f]] <= r_hand_exc[f];
		  r_rq_rte[t_rq_wi[f]] <= r_hand_rte[f];
		  r_rq_ers[t_rq_wi[f]] <= r_hand_ers[f];
		  r_rq_irq[t_rq_wi[f]] <= r_hand_irq[f];
		  r_rq_ras[t_rq_wi[f]] <= r_hand_ras[f];
	       end
	     else if((2'(f) < r_hand_n) && !r_hand_pla[f] && r_hand_setv[f] && r_hand_exc[f] && (t_rq_n != 5'd0))
	       begin
		  r_rq_exc[w_rq_last] <= 1'b1;
		  r_rq_ers[w_rq_last] <= r_hand_ers[f];
	       end
	     /* (a gfault sets the vector, the stack role and the npc together) */
	     if(!t_rq_push[f] && (2'(f) < r_hand_n) && !r_hand_pla[f] && r_hand_setn[f] && (t_rq_n != 5'd0))
	       begin
		  r_rq_npc[w_rq_last] <= r_hand_npc[f];
	       end
	  end
	if(w_gtake && (t_rq_n != 5'd0))
	  begin
	     r_rq_npc[w_rq_last] <= w_gtgt;
	     r_rq_exc[w_rq_last] <= 1'b1;
	     r_rq_ers[w_rq_last] <= kf_known(t_kf_hand, 6'd48) ? kf_val(t_kf_hand, 6'd48) : 32'd0;
	  end
	/* N7e: a gexit's bpu record has its routine's stack role */
	for(int i = MRW0; i < 9; i++)
	  begin
	     if(t_mrw_v[i] && (t_mrw_cls[i] == BC_EXIT))
	       begin
		  r_mrec_ersop[t_mrw_i[i]] <= t_rq_curexc ? 2'd1 : t_rq_currte ? 2'd2 : 2'd0;
		  r_mrec_ersv[t_mrw_i[i]] <= t_rq_curers;
		  r_mrec_irq[t_mrw_i[i]] <= t_rq_curirq;
		  r_mrec_ras[t_mrw_i[i]] <= t_rq_curras;
	       end
	  end
	/* (the stacks) */
	r_ers_st <= (reset || !m68k_mode) ? 3'd0 : n_ers_st;
	r_ers_rt <= (reset || !m68k_mode) ? 3'd0 : n_ers_rt;
	for(int i = 0; i < 8; i++)
	  begin
	     /* an RTE before any exception reads the stack's top: a miss, not an X */
	     r_ers_s[i] <= reset ? 32'd0 : n_ers_s[i];
	     r_ers_r[i] <= reset ? 32'd0 : n_ers_r[i];
	  end
	/* (a restart into a routine: the oldest record after this cycle's retire,
	 * with this cycle's hand-over) */
	r_rs_npc <= t_rs_npc;
	if(w_gtake && (t_rq_n != 5'd0))
	  begin
	     r_rq[w_rq_last][10:2] <= {w_gvv, w_gvec};
	  end
	if(t_rq_sv)
	  begin
	     r_rq[t_rq_svi][10:2] <= t_rq_svv;
	  end
	if(w_mtake)
	  begin
	     r_rq[t_rq_wi2] <= {9'd0, 1'b0, r_al_win[175:160] == 16'h4e72};   /* (the raw opword: the decoder's is STOP's MOVE to SR) */
	  end
	if(w_xtake)
	  begin
	     r_rq[t_rq_wi2] <= {1'b1, w_xvec, w_atake && t_bfmem && !r_as_trc && !r_as_aerr, 1'b0};
	  end
	if(w_itake)
	  begin
	     r_rq[t_rq_wi2] <= {1'b1, w_ivec, 2'b00};
	  end
	/* N8h: the patch is out (a restart into the routine redoes it) */
	for(int f = 0; f < 2; f++)
	  begin
	     if(t_rq_push[f])
	       begin
		  r_rq_fixo[t_rq_wi[f]] <= 1'b0;
	       end
	  end
	if(w_mtake || w_xtake || w_itake)
	  begin
	     r_rq_fixo[t_rq_wi2] <= 1'b0;
	  end
	if(w_ptake)
	  begin
	     r_rq_fixo[w_rq_last] <= 1'b1;
	  end
	if(n_rs_new && restart_mc)
	  begin
	     r_rq_fixo[n_rq_h_pre] <= 1'b0;
	  end
	/* N7a: a gexit's record has its routine's vector; one retiring trains
	 * the vector's handler (fe68k.cc retire_branch's vtgt) */
	for(int i = MRW0; i < 9; i++)
	  begin
	     if(t_mrw_v[i] && (t_mrw_cls[i] == BC_EXIT))
	       begin
		  r_mrec_vec[t_mrw_i[i]] <= t_rq_cur[10:2];
	       end
	  end
	if(reset || !m68k_mode)
	  begin
	     r_vtgt_v <= '0;
	  end
	else if(branch_pc_valid && branch_mc && (r_mrec_cls[branch_bpu_idx] == BC_EXIT) && r_mrec_vec[branch_bpu_idx][8])
	  begin
	     r_vtgt[r_mrec_vec[branch_bpu_idx][7:0]] <= 32'(branch_target);
	     r_vtgt_v[r_mrec_vec[branch_bpu_idx][7:0]] <= 1'b1;
	  end
     end
   bp68k #(.KX(28'h2aaa)) mbp
     (.clk(clk), .reset(reset),
      .rd_valid(m68k_mode & r_mcw_v), .rd_line({w_mrd_pc[31:4], 4'd0}), .rd_ghr(w_mrd_ghr),
      .lk_valid(m68k_mode & r_mlk_v), .lk_line(r_mlk_line), .lk_start(4'd0), .lk_ghr(r_mlk_ghr),
      .lk_btb_hit(w_mbp_hit), .lk_btb_slot(w_mbp_slot), .lk_btb_cls(w_mbp_cls), .lk_btb_tgt(w_mbp_tgt),
      .lk_dir(w_mbp_dir),
      .up_valid(m68k_mode & r_mup_ctl[0]), .up_end(r_mup_end), .up_cond(r_mup_ctl[1]), .up_ghr(r_mup_ghr),
      .up_took(r_mup_ctl[2]), .up_btb(r_mup_ctl[3]), .up_cls(r_mup_ctl[6:4]), .up_target(r_mup_tgt),
      .up_ind(1'b0), .up_mis(1'b0),
      .lk_itp_hit(w_mitp_hit), .lk_itp_slot(w_mitp_slot), .lk_itp_tgt(w_mitp_tgt));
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
   /* the decode window (FE68K.md "Timing: where to cut the front end"): the
    * instruction at the decode pc, registered (r_al_*).  The next one after
    * a take is ptr68k's, read ahead (r_wq), so no pc, length or alignment is
    * in the take's loop.  Otherwise it is read again from the registered
    * decode pc: the first after a redirect, one ptr68k is late with, and
    * one held, whose later bytes may have come.
    *   t_chg    the decode pc went elsewhere, or a block in the queue
    *            changed: no window next cycle, and ptr68k starts again then;
    *            by decode's own update (t_chg_dt), which fetch applies a
    *            cycle later (Cut 1), a cycle later too (r_chg_dt)
    *   t_dslot  the ring's slot of the decode pc: past the blocks the last
    *            take ended.  Fetch's head gets there a cycle later
    *   r_owe    ptr68k's coming windows that are not wanted, the last one
    *            the decode pc's: that one is taken if it comes first, else
    *            the window is read from the decode pc instead
    * Each window comes with gdec68k's answer for it: the queue's from
    * ptr68k, the decode pc's (r_dw) a cycle after its read. */
   typedef struct packed {
      logic [31:0]  pc;
      logic [175:0] win;
      logic [4:0]   n;
      logic [5:0]   n0;
      logic [5:0]   n1;
      logic 	    taken_end;
      logic 	    fault_end;
      logic [2:0]   slot;
      logic [2:0]   qn;
      gd_t 	    gd;
   } win_t;
   win_t           r_wq[3:0], n_wq[3:0], w_pw, w_hw, w_dw, r_dw, t_dw, t_al, t_nw;
   gd_t 	   w_dw_gd, r_al_gd;
   logic 	   r_dw_v, t_own;
   logic [2:0] 	   r_wq_n, n_wq_n;
   logic [3:0] 	   r_owe, n_owe;
   logic 	   r_chg, r_chg_dt, t_chg_dt, r_ds_chk;
   logic [2:0] 	   r_ds_slot, t_dslot, r_al_slot, t_didx;
   logic [3:0] 	   t_dqa;
   logic 	   t_chg, t_adv, t_held, t_pw_v, t_hw_v, w_pt_v, w_pt_lag, w_pt_rs, w_pt_jp, w_pt_jp_ok;
   logic [2:0] 	   w_rg_hd;
   logic [1:0] 	   w_pt_why;
   logic [3:0] 	   w_rg_qn;
   logic [8*543-1:0] w_rg_q;
   logic [4*543-1:0] t_rg_q;
   logic [310:0]   w_rg_spec;
   ptr68k pt(.clk(clk), .reset(reset | !m68k_mode), .hd(w_rg_hd), .qn(w_rg_qn), .q(w_rg_q),
	     .rs_v(w_pt_rs), .jp_v(w_pt_jp), .jp_ok(w_pt_jp_ok), .rs_slot(t_dslot), .rs_par(r_dpc[3:1]), .out_room(({2'd0, w_pt_v} + r_wq_n) < 3'd4),
	     .out_v(w_pt_v), .out_why(w_pt_why), .out_pc(w_pw.pc), .out_len(), .out_win(w_pw.win), .out_rsvd(), .out_gd(w_pw.gd),
	     .out_slot(w_pw.slot), .out_qn(w_pw.qn), .out_n(w_pw.n), .out_n0(w_pw.n0), .out_n1(w_pw.n1), .out_taken_end(w_pw.taken_end),
	     .out_fault_end(w_pw.fault_end), .lag(w_pt_lag));
   align68k al(.qn(w_dw.qn), .q(t_rg_q), .pc_v(1'b1), .pc(r_dpc), .win(w_dw.win), .n(w_dw.n),
	       .n0(w_dw.n0), .n1(w_dw.n1), .taken_end(w_dw.taken_end), .fault_end(w_dw.fault_end));
   gdec68k gd(.clk(clk), .reset(reset | !m68k_mode), .in_v(1'b1), .in_b(w_dw.win), .in_n(w_dw.n), .out(w_dw_gd));
   assign w_dw.gd = '0;   /* (w_dw_gd, a cycle later) */
   assign w_dw.pc = r_dpc;
   assign w_dw.slot = t_dslot;
   assign t_dqa = (w_rg_qn > {1'b0, t_didx}) ? (w_rg_qn - {1'b0, t_didx}) : 4'd0;
   assign w_dw.qn = (t_dqa > 4'd4) ? 3'd4 : t_dqa[2:0];
   assign t_dslot = r_chg ? w_rg_hd : (r_ds_slot + {1'b0, r_ds_chk && (w_rg_q[543 * r_ds_slot + 442 +: 32] <= r_dpc)});
   assign t_didx = t_dslot - w_rg_hd;
   assign w_pt_rs = r_chg || w_pt_lag;
   /* ptr68k is behind the decode pc's instruction: past it in one jump */
   assign w_pt_jp = r_owe > (4'd1 + {3'd0, w_pt_v});
   always_comb
     begin
	logic [2:0] s;
	for(int i = 0; i < 4; i++)
	  begin
	     s = t_dslot + 3'(i);   /* (wraps) */
	     t_rg_q[543 * i +: 543] = w_rg_q[543 * s +: 543];
	  end
	t_adv = (t_dp_how == 3'd5);
	t_chg_dt = w_drop || (t_dp_how == 3'd6) || (t_dp_how == 3'd7) || (t_adv && w_vf_rs_v);
	t_chg = !m68k_mode || w_f4_flush || t_chg_dt || ((t_dp_how != 3'd0) && !t_adv);
	/* ptr68k's window, this cycle's or the queue's oldest */
	t_pw_v = w_pt_v && (r_owe == 4'd0) && !w_pt_rs;
	t_hw_v = ((r_wq_n != 3'd0) || t_pw_v) && !w_pt_rs;
	w_hw = (r_wq_n != 3'd0) ? r_wq[0] : w_pw;
	/* the next cycle's window */
	t_dw = r_dw;
	t_dw.gd = w_dw_gd;
	t_al = '{pc: r_gd_pc2, win: r_al_win, n: r_al_n, n0: r_al_n0, n1: r_al_n1, taken_end: r_al_taken_end,
		 fault_end: r_al_fault_end, slot: r_al_slot, qn: r_al_qn, gd: r_al_gd};
	/* (ptr68k's last owed window is the decode pc's) */
	t_own = w_pt_v && (r_owe == 4'd1) && !w_pt_rs && !t_adv && (r_al_qn == 3'd0);
	t_nw = t_adv ? w_hw : t_own ? w_pw : r_dw_v ? t_dw : t_al;
	if(t_chg || r_chg_dt || !r_gd_pc_v || (t_adv && !t_hw_v))
	  begin
	     t_nw.qn = 3'd0;
	     t_nw.n = 5'd0;
	     t_nw.n0 = 6'd0;
	     t_nw.n1 = 6'd0;
	     t_nw.taken_end = 1'b0;
	     t_nw.fault_end = 1'b0;
	     t_nw.gd.v = 1'b0;
	  end
	/* the window stays, with no more bytes than it has */
	t_held = !t_adv && !t_chg && !r_chg_dt && r_gd_pc_v && (t_nw.n == r_al_n);
	n_owe = w_pt_rs ? 4'd1 : w_pt_jp ? {3'd0, !w_pt_jp_ok} : (r_owe - ((w_pt_v && (r_owe != 4'd0)) ? 4'd1 : 4'd0));
	if(t_adv && !t_hw_v)
	  begin
	     n_owe = n_owe + 4'd1;
	  end
	/* the queue: this cycle's window in, the oldest out with a take */
	n_wq_n = w_pt_rs ? 3'd0 : (r_wq_n + {2'd0, t_pw_v} - {2'd0, t_adv && t_hw_v});
	for(int i = 0; i < 4; i++)
	  begin
	     n_wq[i] = (3'(i) < r_wq_n) ? r_wq[i] : w_pw;
	  end
	if(t_adv)
	  begin
	     for(int i = 0; i < 3; i++)
	       begin
		  n_wq[i] = (3'(i + 1) < r_wq_n) ? r_wq[i + 1] : w_pw;
	       end
	  end
     end
   assign w_al_win = t_nw.win;
   assign w_al_n = t_nw.n;
   assign w_al_n0 = t_nw.n0;
   assign w_al_n1 = t_nw.n1;
   assign w_al_taken_end = t_nw.taken_end;
   assign w_al_fault_end = t_nw.fault_end;
   /* the window's blocks, by its slot */
   always_comb
     begin
	logic [2:0] s;
	for(int i = 0; i < 3; i++)
	  begin
	     s = r_al_slot + 3'(i);   /* (wraps) */
	     w_al_blk[543 * i +: 543] = w_rg_q[543 * s +: 543];
	  end
     end
   assign w_al_spec = w_rg_spec;
   always_ff@(posedge clk)
     begin
	r_chg <= reset || (t_chg && !(t_chg_dt && !w_f4_flush && m68k_mode)) || r_chg_dt;
	r_chg_dt <= !reset && t_chg_dt && !w_f4_flush;
	r_ds_slot <= t_adv ? (r_al_slot + w_vf_bi + {1'b0, w_vf_pred}) : t_dslot;
	r_ds_chk <= !reset && t_adv && !w_vf_pred;
	r_al_slot <= t_nw.slot;
	r_owe <= reset ? 4'd0 : n_owe;
	r_wq_n <= reset ? 3'd0 : n_wq_n;
	r_wq <= n_wq;
	r_al_win <= w_al_win;
	r_al_gd <= reset ? '0 : t_nw.gd;
	r_dw <= w_dw;
	r_dw_v <= !reset && !t_adv && !t_chg && !r_chg_dt && r_gd_pc_v;
	r_al_n <= w_al_n;
	r_al_n0 <= w_al_n0;
	r_al_n1 <= w_al_n1;
	r_al_fault_end <= w_al_fault_end;
	r_al_taken_end <= w_al_taken_end;
	r_al_qn <= t_nw.qn;
	r_gd_pc2 <= n_dpc;
     end
   always_comb
     begin
	w_vf_ok = w_gd_v && w_gd_known2;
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
	w_h2_rs = n_rs_new || r_rs_new || be_dq_clear || w_f4_flush || r_fstop || r_rst_pend || w_lfe_busy;
	/* (room: the raw queue's free entries before this cycle's hand, and
	 * the model handing nothing this cycle) */
	/* N7b: the uncached re-run's instruction, a MOVE <mem>,<mem> (fe68k.cc
	 * unc_entry): its routine, not its flow */
	w_ucand = m68k_mode && r_unc_armed && (r_gd_pc2 == r_unc_pc) && (w_rc_op[15:14] == 2'b00) &&
		  (w_rc_op[13:12] != 2'b00) && (w_rc_op[8:6] != 3'd1) && !((w_rc_op[8:6] == 3'd7) && (w_rc_op[11:9] > 3'd1)) &&
		  !((w_rc_op[5:3] == 3'd7) && (w_rc_op[2:0] > 3'd4)) && !((w_rc_op[5:3] == 3'd1) && (w_rc_op[13:12] == 2'd1)) &&
		  (w_rc_op[8:6] != 3'd0) && (w_rc_op[5:3] >= 3'd2) && !((w_rc_op[5:3] == 3'd7) && (w_rc_op[2:0] == 3'd4));
	/* N8b: a pending interrupt goes before the instruction at the decode pc */
	w_ashere = m68k_mode && r_as && r_as_armed && (r_gd_pc2 == r_as_pc);
	/* N8i: an MA re-run's 68k instruction at its pc */
	w_mahere = m68k_mode && r_mis_mode && !r_mis_mc && (r_gd_pc2 == r_mis_pc);
	w_ipend = m68k_mode && (r_irq_lvl != 3'd0) && !r_irq_hold;
	/* W2h: a routine entry waits while the routine queue is full */
	w_rq_full = (t_rq_n >= 5'(RQ_N));
	w_itake = w_ipend && !w_rq_full && !(w_ashere && r_as_acc) && !w_lfe_busy && (r_h2_own == 7'd0) && (w_occ_free != 3'd0) && (w_hn == 2'd0) && !w_h2_rs && !w_lf_busy;
`ifdef PLA_ONLY
	w_itake = 1'b0;
`endif
	/* N8f: the stops and the fetch fault */
	w_otake = m68k_mode && w_gd_v && w_gd_known && !w_gd_inc && !w_gd_full && (w_gd_route == 2'd3) && (w_gd_cls != 4'd9) && (r_al_n >= w_gd_len) &&
		  (r_h2_own == 7'd0) && (w_occ_free != 3'd0) && (w_hn == 2'd0) && !w_h2_rs && !w_lf_busy && !w_ipend &&
		  !w_ashere && !r_fstop && !r_rst_pend;
`ifdef PLA_ONLY
	w_otake = 1'b0;
`endif
	w_ftake = m68k_mode && (r_al_qn != 3'd0) && r_al_fault_end && (r_al_n < 5'd2) && (r_h2_own == 7'd0) &&
		  (w_occ_free != 3'd0) && (w_hn == 2'd0) && !w_h2_rs && !w_lf_busy && !w_ipend && !w_ashere && !r_fstop &&
		  !r_rst_pend;
`ifdef PLA_ONLY
	w_ftake = 1'b0;
`endif
	/* N8l: an extension word's fetch fault */
	w_fxneed = 6'(w_gd_len);
	w_mcw = r_al_win[8'd175 - 8'd8 * (8'(w_gd_blen) - 8'd2) -: 16];
	/* (an indexed EA's word the length ROM did not size -- a routine
	 * instruction's, an XSEL opword's: its length is the brief one -- adds
	 * its full-format words, as the model's ilen does; not MOVE's two EAs) */
	w_mcx = (!((w_rc_op[15:14] == 2'b00) && (w_rc_op[13:12] != 2'b00)) && (w_gd_len == w_gd_blen) &&
		 (w_gd_blen >= 5'd4) && (w_gd_blen <= r_al_n) &&
		 ((w_rc_op[5:3] == 3'd6) || (w_rc_op[5:0] == 6'b111011))) ? ext_more6(w_mcw) : 6'd0;
	if({1'b0, w_gd_blen} + w_mcx > w_fxneed)
	  w_fxneed = {1'b0, w_gd_blen} + w_mcx;
	if(fp_len(w_rc_op, (r_al_n >= 5'd4) ? r_al_win[159:144] : 16'd0) > w_fxneed)
	  w_fxneed = fp_len(w_rc_op, (r_al_n >= 5'd4) ? r_al_win[159:144] : 16'd0);
	w_privf = ((w_rc_op & 16'hfffe) == 16'h4e7a) || (((w_rc_op & 16'hff00) == 16'h0e00) && (w_rc_op[7:6] != 2'd3)) ||
		  ((w_rc_op & 16'hffc0) == 16'h40c0) || ((w_rc_op & 16'hffc0) == 16'h46c0) || ((w_rc_op & 16'hff80) == 16'hf300);
	w_fxcand = m68k_mode && (r_al_qn != 3'd0) && r_al_fault_end && (r_al_n >= 5'd2) && w_gd_v && (w_fxneed > {1'b0, r_al_n}) &&
		   (dvec_rom[w_rc_op] == 8'd0) && (r_h2_own == 7'd0) && (w_occ_free != 3'd0) && (w_hn == 2'd0) &&
		   !w_h2_rs && !w_lf_busy && !w_ipend && !w_ashere && !r_fstop && !r_rst_pend &&
		   !(w_privf && ((w_occ_free != 3'd4) || be_gsr_busy || w_rq_full));
	w_pxtake = w_fxcand && w_privf && !be_gsr_s;
`ifdef PLA_ONLY
	w_pxtake = 1'b0;
`endif
	w_fxtake = w_fxcand && !w_pxtake;
`ifdef PLA_ONLY
	w_fxtake = 1'b0;
`endif
	w_btake = m68k_mode && r_mcw_v && (r_e3_own == 6'd0) && (w_hn == 2'd0) && (w_occ_free != 3'd0) && !w_lfe_busy &&
		  !(n_rs_new || r_rs_new || be_dq_clear) && !w_lf_busy && (w_ed[0].op == UISA_BRK) && !r_fstop && !r_rst_pend;
`ifdef PLA_ONLY
	w_btake = 1'b0;
`endif
	w_rtake = m68k_mode && r_rst_pend && (w_occ_free != 3'd0) && (w_hn == 2'd0) && !n_rs_new;
`ifdef PLA_ONLY
	w_rtake = 1'b0;
`endif
	/* (at a fault end, the whole of what the instruction needs: an FPU
	 * instruction's operand words too, else it is N8l's fetch fault) */
	w_al10 = (r_al_n >= 5'd10) || (r_al_fault_end && !w_gd_full && ({1'b0, r_al_n} >= w_fxneed));
	w_h2_take = m68k_mode && w_gd_v && w_gd_known && w_gd_pla && (r_h2_own == 7'd0) && (w_occ_free != 3'd0) &&
		    (w_hn == 2'd0) && !w_h2_rs && !w_lf_busy && !w_ucand && !w_ipend && !w_ashere && !w_mahere && !w_lfe_busy;
	w_stake = m68k_mode && w_gd_v && w_gd_known2 && !w_gd_pla && (w_gd_route2 == 2'd0) && ((w_gd_map.kind == 3'd1) || w_lw_xsel) &&
		  w_lw_rdy && w_lw_ok && (r_al_n >= w_gd_len) && (r_h2_own == 7'd0) && (w_occ_free >= (w_lw_two ? 3'd2 : 3'd1)) &&
		  (w_hn == 2'd0) && !w_h2_rs && !w_h2_take && !w_lf_busy && !w_ucand && !w_ipend && !w_ashere && !w_mahere &&
		  !w_lfe_busy;
`ifdef PLA_ONLY
	w_stake = 1'b0;
`endif
	/* N5g: a MOVEM, not indexed (lf68k), on the long route */
	w_ltake = m68k_mode && w_gd_v && w_gd_known && (w_gd_route == 2'd1) && ((w_rc_op & 16'hfb80) == 16'h4880) &&
		  /* (W0: the indexed modes too, (d8,An,Xn) and (d8,PC,Xn): lf68k's address setup) */
		  (w_rc_op[10] ? ((w_rc_op[5:3] == 3'd2) || (w_rc_op[5:3] == 3'd3) || (w_rc_op[5:3] == 3'd5) ||
				  (w_rc_op[5:3] == 3'd6) || ((w_rc_op[5:3] == 3'd7) && (w_rc_op[2:0] <= 3'd3))) :
		   ((w_rc_op[5:3] == 3'd2) || (w_rc_op[5:3] == 3'd4) || (w_rc_op[5:3] == 3'd5) ||
		    (w_rc_op[5:3] == 3'd6) || ((w_rc_op[5:3] == 3'd7) && (w_rc_op[2:0] <= 3'd1)))) &&
		  (r_al_n >= w_gd_len) && (r_h2_own == 7'd0) && (w_hn == 2'd0) && !w_h2_rs && !w_lf_busy &&
		  !w_h2_take && !w_stake && !w_ipend && !w_ashere && !w_lfe_busy;
`ifdef PLA_ONLY
	w_ltake = 1'b0;
`endif
	/* FMOVEM.X with its list in the instruction, not indexed, and FMOVE.X
	 * to memory (lx68k); an MA re-run goes as every other form does */
	w_fmxst = (w_lw_w[15:10] == 6'b011010);
	w_fmhere = w_gd_v && w_gd_inc && ((w_rc_op & 16'hffc0) == 16'hf200) && !w_mahere &&
		   (((w_lw_w[15:14] == 2'b11) && !w_lw_w[11] && (w_lw_w[7:0] != 8'd0)) || w_fmxst) &&
		   ((w_rc_op[5:3] == 3'd2) || (w_rc_op[5:3] == 3'd5) || (w_rc_op[5:3] == (w_lw_w[13] ? 3'd4 : 3'd3)) ||
		    (w_fmxst && (w_rc_op[5:3] == 3'd3)) ||
		    ((w_rc_op[5:3] == 3'd7) && (w_rc_op[2:0] <= (w_lw_w[13] ? 3'd1 : 3'd2))));
	w_fmtake = m68k_mode && w_fmhere && (r_al_n >= w_gd_len) && (r_h2_own == 7'd0) && (w_hn == 2'd0) && !w_h2_rs && !w_lf_busy &&
		   !w_ipend && !w_ashere && !w_lfe_busy;
`ifdef PLA_ONLY
	w_fmhere = 1'b0;
	w_fmtake = 1'b0;
`endif
	/* N8i: the engine's 68k take: an MA re-run's flow, or a flow low68k
	 * lowers that is more than one ICQ instruction (or more than two
	 * pieces) */
	w_etake = m68k_mode && w_gd_v && w_gd_known2 && ((w_gd_route2 == 2'd0) || (w_gd_route2 == 2'd1)) &&
		  ((w_gd_map.kind == 3'd1) || w_lw_xsel) && w_wk_here && w_wk_lok && r_lw_lok && (r_lw_lok_pc == r_gd_pc2) &&
		  (r_al_n >= w_gd_len) && (w_mahere || (!w_gd_pla && w_lw_rdy && !w_lw_ok && !w_ltake)) && (r_h2_own == 7'd0) && (w_hn == 2'd0) && !w_h2_rs &&
		  !w_lf_busy && !w_lfe_busy && !w_ipend && !w_ashere && !w_ucand && !w_h2_take && !w_stake && !w_fmhere &&
		  !((w_rc_op & 16'hfb80) == 16'h4880);
`ifdef PLA_ONLY
	w_etake = 1'b0;
`endif
	/* a walked flow of one ICQ instruction, not to be split: lx68k hands it
	 * as it is */
	w_wktake = w_etake && !w_mahere && !w_wk_lmulti && (w_vf_cls == 3'd0);
	w_take = w_h2_take || w_stake || w_ltake || w_etake || w_fmtake;
	/* N7a: an exception decode raises (route out, class trap, the vector
	 * ROM's vector), steered to its handler when the cache has it */
	w_dxtake = m68k_mode && !w_rq_full && w_gd_v && w_gd_known && (w_gd_route == 2'd3) && (w_gd_cls == 4'd9) && (dvec_rom[w_rc_op] != 8'd0) &&
		   (r_h2_own == 7'd0) && (w_occ_free != 3'd0) && (w_hn == 2'd0) && !w_h2_rs && !w_lf_busy && !w_take && !w_ipend &&
		   !w_ashere && !w_lfe_busy;
`ifdef PLA_ONLY
	w_dxtake = 1'b0;
`endif
	/* N8c: the access fault's assist (its bytes: the SSW patch's verdict) */
	w_atake = w_ashere && !w_rq_full && r_as_acc && !r_as_dbl && (!t_await || r_as_trc || r_as_aerr) && (r_h2_own == 7'd0) && (w_occ_free != 3'd0) &&
		  (w_hn == 2'd0) && !w_h2_rs && !w_lf_busy;
`ifdef PLA_ONLY
	w_atake = 1'b0;
`endif
	w_xtake = w_dxtake || w_atake || w_pxtake;
`ifdef PLA_ONLY
	w_xtake = 1'b0;
`endif
	w_dtake = w_ashere && r_as_acc && r_as_dbl && (r_h2_own == 7'd0) && (w_occ_free != 3'd0) && (w_hn == 2'd0) &&
		  !w_h2_rs && !w_lf_busy;
`ifdef PLA_ONLY
	w_dtake = 1'b0;
`endif
	w_xvec = w_atake ? (r_as_trc ? 8'd9 : r_as_aerr ? 8'd3 : 8'd2) : w_pxtake ? 8'd8 : dvec_rom[w_rc_op];
	w_xtgt = r_vtgt_v[w_xvec] ? r_vtgt[w_xvec] : r_gd_pc2;
	w_xsteer = (w_xtgt != r_gd_pc2);
	/* E1: a millicode instruction whose routine the entry ROM has, with
	 * x2 / x3's 10 bytes and no fault end in the window, two raw-queue
	 * entries free */
	/* N7e: RTE (not in the entry ROM: its steer) through E1's take */
	w_rte = (w_rc_op == 16'h4e73);
	w_e1take = m68k_mode && !w_rq_full && w_gd_v && w_gd_known2 && (w_gd_route2 == 2'd2) &&
		   (w_gd_mce_v || w_rte || (w_gd_inc && w_lw_xdef)) && (r_h2_own == 7'd0) &&
		   w_al10 && (w_occ_free >= 3'd2) && (w_hn == 2'd0) && !w_h2_rs && !w_lf_busy &&
		   !w_ipend && !w_ashere && !w_lfe_busy && !w_fmhere;
`ifdef PLA_ONLY
	w_e1take = 1'b0;
`endif
	w_utake = w_ucand && !w_rq_full && w_gd_v && w_gd_known && (w_gd_route == 2'd0) && (r_h2_own == 7'd0) &&
		  w_al10 && (w_occ_free >= 3'd2) && (w_hn == 2'd0) && !w_h2_rs && !w_lf_busy &&
		  !w_ipend && !w_ashere && !w_lfe_busy;
`ifdef PLA_ONLY
	w_utake = 1'b0;
`endif
	/* N8c: the zero-divide's assist: a divide's routine */
	w_ztake = w_ashere && !w_rq_full && !r_as_acc && (((w_rc_op & 16'hf0c0) == 16'h80c0) || ((w_rc_op & 16'hffc0) == 16'h4c40)) &&
		  w_gd_v && (r_h2_own == 7'd0) && w_al10 &&   /* (W0: a full-format EA too: the routine sizes it, w_mnpc) */
		  (w_occ_free >= 3'd2) && (w_hn == 2'd0) && !w_h2_rs && !w_lf_busy && !w_ipend;
`ifdef PLA_ONLY
	w_ztake = 1'b0;
`endif
	w_mtake = w_e1take || w_utake || w_ztake;
`ifdef PLA_ONLY
	w_mtake = 1'b0;
`endif
	/* (a routine sizes its own full-format words: its npc is the brief one --
	 * W0: an inc opword's default routine too, whose length gdec68k now sizes) */
	w_mnpc = (w_gd_full && (w_utake || w_ztake || (w_e1take && w_gd_inc))) ? r_gd_pc2 + {27'd0, w_gd_blen} : w_rc_npc;
	/* N8g: the drop (no take this cycle) */
	w_ecand = ((w_gd_route2 == 2'd2) && !w_fmhere && (w_gd_mce_v || w_rte || (w_gd_inc && w_lw_xdef))) || w_ucand ||
		  (w_ashere && !r_as_acc);
	/* (the length ROM's fixed length; a routine entry the ROM says, RTE, the
	 * uncached move, the zero-divide assist need 10 bytes.  An inc opword's
	 * next word selects a flow or the routine: w_ecand, once low68k says) */
	w_drop = m68k_mode && w_gd_v && r_al_taken_end && !r_al_fault_end &&
		 ((w_gd_fixed && (r_al_n < w_gd_len)) ||
		  ((((w_gd_route == 2'd2) && !w_gd_inc && (w_gd_mce_v || w_rte)) || w_ucand || (w_ashere && !r_as_acc) || w_ecand) &&
		   (r_al_n < 5'd10))) && (r_h2_own == 7'd0) && (w_hn == 2'd0) &&
		 !w_h2_rs && !w_lf_busy && !w_ipend && !(w_ashere && r_as_acc) && !w_take && !w_mtake && !w_xtake && !w_rq_full;
	w_drop_k = ({1'b0, r_al_n} <= r_al_n0) ? 2'd0 : ({1'b0, r_al_n} <= r_al_n0 + r_al_n1) ? 2'd1 : 2'd2;
	/* E3: the plain routine words at the read's pc */
	/* (they share dec68k's two hand ports with the model's entries this
	 * cycle, behind them: the model's are older -- the RTL takes at the pc
	 * the model's tick left) */
	/* M2: a word the RTL takes (w_m2_ok, below): plain or a control word
	 * it predicts; a second only behind a plain first */
	w_e3_n = 2'd0;
	/* N8i: a routine word with a guest access in MA mode (or the first one
	 * locked) goes to the engine */
	w_wword0 = r_mis_mode && (lfe_split(w_ed[0].op) || (lfe_locked(w_ed[0].op) && r_mis_first));
	w_wword1 = r_mis_mode && lfe_split(w_ed[1].op);
	w_wtake = m68k_mode && r_mcw_v && (r_e3_own == 6'd0) && (w_hn == 2'd0) && !(n_rs_new || r_rs_new || be_dq_clear) &&
		  !w_lf_busy && !w_lfe_busy && !r_fstop && !r_rst_pend && w_wword0;
`ifdef PLA_ONLY
	w_wtake = 1'b0;
`endif
	/* N8h: a patched routine's gexit: the patch first */
	t_ppend = (t_rq_n != 5'd0) && t_rq_cur[1] && !t_rq_curfixo;
	w_ptake = m68k_mode && r_mcw_v && (r_e3_own == 6'd0) && (w_hn == 2'd0) && !(n_rs_new || r_rs_new || be_dq_clear) &&
		  !w_lfe_busy &&
		  !w_lf_busy && !r_fstop && !r_rst_pend && (w_mcw0[35:34] == 2'b11) && t_ppend && (w_occ_free >= 3'd2);
`ifdef PLA_ONLY
	w_ptake = 1'b0;
`endif
	if(m68k_mode && r_mcw_v && (r_e3_own == 6'd0) && (w_hn == 2'd0) && !(n_rs_new || r_rs_new || be_dq_clear) && !w_lf_busy &&
	   !r_fstop && !r_rst_pend && !(t_ppend && (w_mcw0[35:34] == 2'b11)) && !w_wword0 && !w_lfe_busy &&
	   w_m2_ok[0] && (w_occ_free != 3'd0))
	  begin
	     /* (W1: one word a cycle) */
	     w_e3_n = 2'd1;
	  end
`ifdef PLA_ONLY
	w_e3_n = 2'd0;
`endif
	w_h2_terms = {n_rs_new || r_rs_new || be_dq_clear, w_mcw0[32], r_mcw_v, r_hand_n == 2'd2, w_occ_free <= 3'(r_hand_n),
		      r_e3_own != 6'd0,
		      m68k_mode && r_mcw_v && (r_e3_own == 6'd0) && (r_hand_n != 2'd2) && (w_occ_free > 3'(r_hand_n)) &&
		      !(n_rs_new || r_rs_new || be_dq_clear),
		      (w_occ_free >= 3'd2) && (r_hand_n == 2'd0), w_mtake, r_al_fault_end, r_al_n >= 5'd10, w_gd_mce_v, w_gd_route == 2'd2, r_rs_new, n_rs_new, be_dq_clear, r_h2_own != 7'd0, w_h2_rs, (w_occ_free != 3'd0) && (r_hand_n == 2'd0),
		      w_gd_v, w_gd_pla, w_gd_known, w_gd_v, w_h2_take};
     end
   /* N8b: the interrupt's acknowledge: its routine's gexit retires; the
    * hold: a 68k restart's instruction goes before an interrupt (unless the
    * core woke from STOP for it), until a 68k instruction is taken */
   always_comb
     begin
	n_irq_ack = branch_pc_valid && branch_mc && (r_mrec_cls[branch_bpu_idx] == BC_EXIT) &&
		    (r_mrec_irq[branch_bpu_idx] != 3'd0);
	n_irq_ack_level = n_irq_ack ? r_mrec_irq[branch_bpu_idx] : 3'd0;
	n_irq_hold = r_irq_hold;
	if(n_rs_new)
	  begin
	     n_irq_hold = restart_mc ? r_irq_hold : !restart_irq;
	  end
	else if(w_take || w_mtake || w_xtake || w_otake || w_ftake || w_fxtake || w_dtake)
	  begin
	     n_irq_hold = 1'b0;
	  end
     end
   always_ff@(posedge clk)
     begin
`ifdef PLA_ONLY
	r_irq_lvl <= 3'd0;
`else
	r_irq_lvl <= (reset || !m68k_mode) ? 3'd0 : be_irq_level;
`endif
	r_as_pc <= n_as_pc;
	r_as_acc <= n_as_acc;
	r_as_trc <= n_as_trc;
	r_as_aerr <= n_as_aerr;
	r_as_mc <= n_as_mc;
	r_as_dbl <= n_as_dbl;
	r_as_upc <= n_as_upc;
     end
   /* N8e: the walk, in the model's order: the answer, the grant, a flush,
    * the restart, then this cycle's request */
   always_comb
     begin
	n_iw_req = r_iwalk_req;
	n_iw_va = r_iwalk_va;
	n_iw_sup = r_iwalk_sup;
	n_iw_busy = r_iw_busy;
	n_iw_drop = r_iw_drop;
	n_ifl_v = r_ifl_v;
	n_ifl_s = r_ifl_s;
	n_ifl_vpn = r_ifl_vpn;
	n_lf_v = r_lf_v;
	n_lf_sup = r_lf_sup;
	n_lf_vpn = r_lf_vpn;
	n_lf_age = (r_lf_age != 3'd7) ? r_lf_age + 3'd1 : r_lf_age;
	n_if_valid = 1'b0;
	n_if_va = 32'd0;
	n_if_pa = 32'd0;
	if(iwalk_rsp_valid)
	  begin
	     n_iw_busy = 1'b0;
	     if(!r_iw_drop)
	       begin
		  if(iwalk_rsp_fault)
		    begin
		       n_ifl_v = 1'b1;
		       n_ifl_s = r_iwalk_sup;
		       n_ifl_vpn = r_iwalk_va[31:12];
		    end
		  else
		    begin
		       n_if_valid = 1'b1;
		       n_if_va = {r_iwalk_va[31:12], 10'd0, iwalk_rsp_mmusr[6], r_iwalk_sup};
		       n_if_pa = {iwalk_rsp_pa[31:12], 12'd0};
		       n_lf_v = 1'b1;
		       n_lf_sup = r_iwalk_sup;
		       n_lf_vpn = r_iwalk_va[31:12];
		       n_lf_age = 3'd0;
		    end
	       end
	     n_iw_drop = 1'b0;
	  end
	if(iwalk_ack)
	  begin
	     n_iw_drop = n_iw_drop || !r_iwalk_req;
	     n_iw_req = 1'b0;
	     n_iw_busy = 1'b1;
	  end
	if(atc_flush.valid)
	  begin
	     n_ifl_v = 1'b0;
	     n_if_valid = 1'b0;
	     n_iw_req = 1'b0;
	     n_iw_drop = n_iw_drop || n_iw_busy;
	  end
	if(n_rs_new)
	  begin
	     n_iw_req = 1'b0;
	     n_iw_drop = n_iw_drop || n_iw_busy;
	     n_ifl_v = 1'b0;
	  end
	/* (the request: the line fetch is on, decode starved at a 68k pc) */
	if(m68k_mode && w_f4_st[7] && ((w_f4_fpc & ~32'd15) == w_f4_st_line) && !n_rs_new && !n_inv_ack && !w_f4_flush &&
	   !n_iw_req && !n_iw_busy && (w_f4_st_sup == be_gsr_s) && r_running && !r_upc_v && ((r_h2_own & 7'd8) == 7'd0) &&
	   !(w_take || w_mtake || w_xtake || w_itake) && ((r_al_qn == 3'd0) || (!r_al_taken_end && !r_al_fault_end && (r_al_n < 5'd22))) && !(n_ifl_v && (n_ifl_s == w_f4_st_sup) && (n_ifl_vpn == w_f4_st_line[31:12])) &&
	   !(n_lf_v && (n_lf_sup == w_f4_st_sup) && (n_lf_vpn == w_f4_st_line[31:12]) && (n_lf_age <= 3'd4)))
	  begin
	     n_iw_req = 1'b1;
	     n_iw_va = {w_f4_st_line[31:12], 12'd0};
	     n_iw_sup = be_gsr_s;
	  end
     end
   always_ff@(posedge clk)
     begin
`ifndef N8E_MODEL
	r_iwalk_req <= !reset && m68k_mode && n_iw_req;
	r_iwalk_va <= n_iw_va;
	r_iwalk_sup <= n_iw_sup;
`endif
	r_iw_busy <= !reset && m68k_mode && n_iw_busy;
	r_iw_drop <= !reset && m68k_mode && n_iw_drop;
	r_ifl_v <= !reset && m68k_mode && n_ifl_v;
	r_ifl_s <= n_ifl_s;
	r_ifl_vpn <= n_ifl_vpn;
	r_lf_v <= !reset && m68k_mode && n_lf_v;
	r_lf_sup <= n_lf_sup;
	r_lf_vpn <= n_lf_vpn;
	r_lf_age <= n_lf_age;
`ifndef N8E_MODEL
	r_if_valid <= !reset && m68k_mode && n_if_valid;
	r_if_va <= n_if_va;
	r_if_pa <= n_if_pa;
`endif
     end
   /* N8c: the assist's state, in the model's tick order: this cycle's take,
    * the core's report, the retire, the restart */
   always_comb
     begin
	logic [15:0] aop, x4;
	logic [2:0] eam, ear;
	logic [5:0] blen;
	logic full_ea, ea_upc, bf, iflt;
	n_as = r_as;
	n_as_pc = r_as_pc;
	n_as_armed = r_as_armed;
	n_as_acc = r_as_acc;
	n_as_trc = r_as_trc;
	n_as_aerr = r_as_aerr;
	n_as_mc = r_as_mc;
	n_as_dbl = r_as_dbl;
	n_as_upc = r_as_upc;
	if(w_ztake || w_dtake)
	  begin
	     n_as = 1'b0;
	  end
	if(w_atake)
	  begin
	     n_as_armed = 1'b0;
	  end
	if(r_exc_req && !r_exc_mis && !r_exc_unc)
	  begin
	     n_as = 1'b1;
	     n_as_pc = 32'(be_exc_pc);
	     n_as_armed = 1'b0;
	     n_as_acc = be_exc_acc[0] | r_exc_trc | r_exc_aerr;
	     n_as_trc = r_exc_trc;
	     n_as_aerr = r_exc_aerr;
	     n_as_mc = be_exc_acc[0] && be_exc_acc[1];
	     n_as_upc = 32'(be_exc_upc);
	     n_as_dbl = be_exc_acc[0] && be_exc_acc[1] && (32'(be_exc_upc) >= MC_EP_EXC_A) && (32'(be_exc_upc) < MC_SYM_TRAP_A);
	  end
	if(branch_pc_valid && branch_mc && (r_mrec_cls[branch_bpu_idx] == BC_EXIT) && n_as && n_as_acc)
	  begin
	     n_as = 1'b0;
	  end
	if(n_rs_new && n_as && !restart_mc && (32'(restart_pc) == n_as_pc))
	  begin
	     n_as_armed = 1'b1;
	  end
	/* the SSW patch's verdict (fe68k.cc decode_one's bf_mem) and the bytes it waits for */
	aop = (r_al_n >= 5'd2) ? r_al_win[175:160] : 16'd0;
	x4 = r_al_win[143:128];
	eam = aop[5:3];
	ear = aop[2:0];
	ea_upc = r_as_mc && (r_as_upc >= MC_SYM_GET_EXT_A) && (r_as_upc < MC_SYM_DBCC_A);
	full_ea = ((eam == 3'd6) || ((eam == 3'd7) && (ear == 3'd3))) && (r_al_n >= 5'd6) && x4[8] && (x4[2:0] != 3'd0);
	blen = 6'd4 + (((eam == 3'd5) || (eam == 3'd6)) ? 6'd2 : (eam == 3'd7) ? ((ear == 3'd1) ? 6'd4 : (ear <= 3'd3) ? 6'd2 : 6'd0) : 6'd0);
	if(((eam == 3'd6) || ((eam == 3'd7) && (ear == 3'd3))) && (r_al_n >= 5'd6) && x4[8])
	  begin
	     blen = blen + ((x4[5:4] == 2'd2) ? 6'd2 : (x4[5:4] == 2'd3) ? 6'd4 : 6'd0) +
		    ((x4[1:0] == 2'd2) ? 6'd2 : (x4[1:0] == 2'd3) ? 6'd4 : 6'd0);
	  end
	bf = ((aop & 16'hf8c0) == 16'he8c0) && (eam != 3'd0);
	iflt = r_al_fault_end && ({1'b0, r_al_n} < blen);
	t_bfmem = bf && !ea_upc && !(full_ea && !r_as_mc) && !iflt;
	t_await = (r_al_qn == 3'd0) ||
		  (!r_al_fault_end && ((r_al_n < 5'd2) || ((r_al_n < 5'd6) && !r_al_taken_end))) ||
		  (bf && ({1'b0, r_al_n} < blen) && !r_al_fault_end && !r_al_taken_end);
     end
   /* N8i: the MA state, in the model's order: this cycle's take, the
    * core's report, the restart */
   always_comb
     begin
	n_mis_pend = r_mis_pend;
	n_mis_pc = r_mis_pc;
	n_mis_mc = r_mis_mc;
	n_mis_mode = r_mis_mode;
	n_mis_first = r_mis_first;
	if((w_etake || w_ltake) && w_mahere)
	  begin
	     n_mis_mode = 1'b0;
	     n_mis_first = 1'b0;
	  end
	if((w_e3_n != 2'd0) && !w_gtake)
	  begin
	     n_mis_first = 1'b0;
	     if(w_m2_gexit)
	       begin
		  n_mis_mode = 1'b0;
	       end
	  end
	/* the faulting word only: the routine's later accesses go whole (a
	 * device register keeps its access size), and one that is misaligned
	 * too takes its own re-run */
	if(w_wtake)
	  begin
	     n_mis_mode = 1'b0;
	     n_mis_first = 1'b0;
	  end
	if(r_exc_mis)
	  begin
	     n_mis_pend = 1'b1;
	     n_mis_pc = 32'(be_exc_pc);
	     n_mis_mc = be_exc_acc[1];
	  end
	if(n_rs_new)
	  begin
	     if(n_mis_pend)
	       begin
		  n_mis_mode = (32'(restart_pc) == n_mis_pc) && (restart_mc == n_mis_mc);
		  n_mis_first = n_mis_mode;
		  n_mis_pend = 1'b0;
	       end
	     else if(!restart_mc)
	       begin
		  n_mis_mode = 1'b0;
	       end
	  end
     end
   always_ff@(posedge clk)
     begin
	r_mis_pc <= n_mis_pc;
	r_mis_mc <= n_mis_mc;
     end
   /* N8a: the routine pc's next value */
   always_comb
     begin
	t_uent = w_itake ? MC_EP_IRQ_A : w_xtake ? MC_EP_EXC_A : w_utake ? MC_EP_UNC_A :
		 (w_ztake && ((w_rc_op & 16'hf0c0) == 16'h80c0)) ? MC_EP_DIVW_A : w_ztake ? mc_xdef_entry({2'd0, w_lw_xi - 10'd1}) :
		 w_rte ? MC_EP_RTE_A :
		 w_gd_mce_v ? {17'd0, w_gd_mce} : mc_xdef_entry({2'd0, w_lw_xi - 10'd1});
	n_upc_v = r_upc_v;
	n_upc = r_upc;
	n_uarm = (r_uarm != 2'd0) ? r_uarm - 2'd1 : 2'd0;
	n_mc_frec = r_mc_frec;
	if(n_rs_new)
	  begin
	     /* a restart: into a routine at the core's micro-pc, else out */
	     n_upc_v = restart_mc;
	     n_upc = restart_mc ? restart_pc[31:0] : r_upc;
	     n_uarm = restart_mc ? 2'd1 : 2'd0;
	     n_mc_frec = restart_mc ? 6'd0 : r_mc_frec;
	  end
	else if(w_mtake || w_xtake || w_itake)
	  begin
	     n_upc_v = 1'b1;
	     n_upc = t_uent;
	     n_uarm = 2'd1;
	     n_mc_frec = w_itake ? w_il[0].frec : {1'b1, w_al_blk[538 +: 5]};
	  end
	else if(w_wtake)
	  begin
	     /* N8i: a split routine word: the next word */
	     n_upc = r_mcw_a + 32'd4;
	     n_uarm = 2'd0;
	  end
	else if(w_e3_n != 2'd0)
	  begin
	     n_upc_v = !w_m2_gexit;
	     n_upc = w_mrd_pc;
	     /* (a taken word costs no cycle: the read at this edge is the target's) */
	     n_uarm = 2'd0;
	  end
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
	else if(r_rs_new && r_rs_mc)
	  begin
	     /* N7d: a restart into a routine: its record's npc */
	     n_dpc = r_rs_npc;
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
	     /* E1: the RTL entered the routine of the instruction at r_gd_pc2 (RTE: steered to its return) */
	     n_dpc = (w_e1take && w_rte) ? w_rtgt : w_mnpc;
	     t_dp_how = 3'd6;
	  end
	else if(w_xtake)
	  begin
	     /* N7a: the exception's routine; the 68k stream resumes at its handler */
	     n_dpc = w_xtgt;
	     t_dp_how = 3'd7;
	  end
	else if(w_itake)
	  begin
	     /* N8b: the interrupt's routine; the 68k stream resumes at its handler */
	     n_dpc = w_itgt;
	     t_dp_how = 3'd7;
	  end
	else if(w_gsteer)
	  begin
	     /* N7c: a routine's gfault: the 68k stream resumes at the handler */
	     n_dpc = w_gtgt;
	     t_dp_how = 3'd7;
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
`ifdef VERILATOR
   /* the read-ahead window is the decode pc's instruction, in the decode
    * pc's block, and fetch's head gets to that block; how the windows came */
   logic 	 r_ck_v, r_ck_hw, r_ck_hd;
   longint 	 wn_hw = 0, wn_dw = 0, wn_rs = 0, wn_lag = 0, wn_wait = 0;
   longint 	 wn_why[4] = '{0, 0, 0, 0};
   always_ff@(posedge clk)
     begin
	r_ck_v <= !reset && ((t_adv && t_hw_v) || t_own) && !t_chg && !r_chg_dt && r_gd_pc_v;
	if(!reset && r_ck_v && ((r_gd_pc2 != r_dpc) || (r_al_slot != t_dslot)))
	  begin
	     $display("FE WINDOW FAIL: read ahead for pc %08x slot %0d, the decode pc is %08x slot %0d", r_gd_pc2, r_al_slot, r_dpc, t_dslot);
	     $finish;
	  end
	/* (two cycles with no update of decode's: fetch has applied the last) */
	r_ck_hd <= !reset && !t_adv && !t_chg && !r_chg_dt && r_gd_pc_v && (r_al_qn != 3'd0);
	if(!reset && r_ck_hd && !r_ds_chk && r_gd_pc_v && (r_al_qn != 3'd0) && (t_dslot != w_rg_hd))
	  begin
	     $display("FE WINDOW FAIL: decode pc %08x is in slot %0d, fetch's head is %0d", r_dpc, t_dslot, w_rg_hd);
	     $finish;
	  end
	r_ck_hw <= t_adv ? t_hw_v : ((r_ck_hw || t_own) && !t_chg);
	wn_hw <= wn_hw + ((t_adv && r_ck_hw) ? 1 : 0);
	wn_dw <= wn_dw + ((t_adv && !r_ck_hw) ? 1 : 0);
	wn_rs <= wn_rs + ((r_chg && !t_chg) ? 1 : 0);
	wn_lag <= wn_lag + ((!r_chg && w_pt_rs) ? 1 : 0);
	wn_wait <= wn_wait + ((t_adv && !t_hw_v && !t_chg) ? 1 : 0);
	if(w_pt_v && !w_pt_rs)
	  begin
	     wn_why[w_pt_why] <= wn_why[w_pt_why] + 1;
	  end
     end
   final
     $display("FE WINDOW: takes %0d read ahead, %0d from the decode pc; %0d redirects, %0d catch-up restarts, %0d takes with nothing read ahead; stops: %0d cut, %0d fault, %0d odd",
	      wn_hw, wn_dw, wn_rs, wn_lag, wn_wait, wn_why[1], wn_why[2], wn_why[3]);
`endif
   rec68k rc(.blk(w_al_blk), .spec(w_al_spec), .win(r_al_win), .n0(r_al_n0), .n1(r_al_n1), .pc(r_gd_pc2), .len(w_gd_len),
	     .route(w_gd_known ? w_gd_route : 2'd0), .pdcls(w_gd_cls2),   /* (an XSEL take: class 0, so its route does not matter here) */ .jr_jump(w_jr_jump),
	     .op(w_rc_op), .w(w_rc_w), .npc(w_rc_npc), .rec_v(w_rc_rec_v), .rec_cls(w_rc_rec_cls),
	     .rec_tk(w_rc_rec_tk), .rec_tgt(w_rc_rec_tgt), .dtgt_v(w_rc_dtgt_v), .dtgt(w_rc_dtgt),
	     .cls(w_vf_cls), .direct(w_vf_direct), .pred(w_vf_pred), .ptgt(w_vf_ptgt), .bi(w_vf_bi), .rs_v(w_vf_rs_v),
	     .rs_tk(w_vf_rs_tk), .rs_tgt(w_vf_rs_tgt), .rs_incl(w_vf_rs_incl), .rs_hop(w_vf_rs_hop), .bogus(w_vf_bogus),
	     .note_frec(w_vf_frec), .note_slot(w_vf_slot), .note_btb(w_vf_btb), .note_pht(w_vf_pht), .note_ind(w_vf_ind),
	     .note_rts(w_vf_rts));
   /* (the window's words at pc + 2 .. pc + 21, low first) */
   always_comb
     begin
	for(int i = 0; i < 10; i++)
	  begin
	     w_lw_w[16 * i +: 16] = r_al_win[159 - 16 * i -: 16];
	  end
	w_lw_two = ({1'b0, w_lw_p1} != w_lw_n);
	/* (N8k: an XSEL variant low68k lowers at all: a long one goes to the
	 * long-flow engine, on the long route) */
	/* (N9 step 2: an XSEL variant low68k does not lower in one cycle is
	 * known once the row walker's verdict is in) */
	w_wk_here = w_wk_done && (w_wk_pc == r_gd_pc2);
	/* (W0: a full-format index word too: gdec68k sizes an inc opword's) */
	w_gd_known2 = w_gd_known || (w_gd_inc && ((w_lw_xsel && ((w_lw_rdy && w_lw_lok) || (w_wk_here && w_wk_lok))) || w_lw_xdef));
	w_gd_route2 = w_gd_known ? w_gd_route : w_lw_xdef ? 2'd2 :
		      (w_lw_xsel && ((w_lw_rdy && w_lw_lok) ? w_lw_lmulti : (w_wk_here && w_wk_lmulti))) ? 2'd1 : 2'd0;
	/* the walker lowers an instruction the engine may take: an MA re-run's,
	 * or a flow low68k does not hand in one cycle, once its words are in */
	w_wk_cand = m68k_mode && w_gd_v && !w_fmhere && ((w_gd_map.kind == 3'd1) || w_lw_xsel) && (w_mahere || (!w_gd_pla && w_lw_rdy && !w_lw_ok)) &&
		    (r_al_n >= w_gd_len) && !((w_rc_op & 16'hfb80) == 16'h4880);
	w_wk_start = w_wk_cand && !w_lfe_in_busy && !w_lx_wbusy && !((w_wk_busy || w_wk_done) && (w_wk_pc == r_gd_pc2));
	w_gd_cls2 = w_gd_known ? w_gd_cls : 4'd0;
     end
`ifndef PLA_ONLY
   /* (the field rows' second bank: a flow with fewer core rows than field rows,
    * gen_frows68k.py) */
   wire [PLA_ROW_A:0] w_gd_rbase = {{1'b0, w_gd_map.len} > w_gd_map.clen, w_gd_map.base};
   /* (S7: the PLA's core rows have the base updates folded; low68k's few flows
    * keep them as uops: its fold was the longest path) */
   low68k lw(.clk(clk), .held(t_held), .rdy(w_lw_rdy), .op(w_rc_op), .w(w_lw_w), .pc(r_gd_pc2), .base(w_gd_rbase), .len(w_gd_map.len), .no_fold(1'b1), .ok(w_lw_ok), .lok(w_lw_lok), .lmulti(w_lw_lmulti), .xsel(w_lw_xsel), .xfull(w_lw_xfull), .xdef(w_lw_xdef), .xi(w_lw_xi),
	      .xd(w_lw_xd), .xreg(w_lw_xreg), .xreg2(w_lw_xreg2), .xfop(w_lw_xfop),
	      .n(w_lw_n), .p1(w_lw_p1), .u_op(w_lw_op), .u_rd(w_lw_rd), .u_rs1(w_lw_rs1), .u_rs2(w_lw_rs2), .u_imm(w_lw_imm),
	      .u_bwb(w_lw_bwb), .u_binc(w_lw_binc), .cls(w_lw_cls), .direct(w_lw_direct));
   lw68k wk(.clk(clk), .reset(reset || !m68k_mode), .flush(n_rs_new), .start(w_wk_start), .s_op(w_rc_op), .s_w(w_lw_w),
	    .s_pc(r_gd_pc2), .s_base(w_gd_rbase), .s_len(w_gd_map.len), .s_xsel(w_lw_xsel), .s_xd(w_lw_xd),
	    .s_xreg(w_lw_xreg), .s_xreg2(w_lw_xreg2), .s_xfop(w_lw_xfop), .busy(w_wk_busy), .done(w_wk_done), .d_pc(w_wk_pc), .lok(w_wk_lok),
	    .lmulti(w_wk_lmulti), .n(w_wk_n), .u(w_wk_u));
`else
   /* PLA_ONLY (synthesis experiment): no slow path -- low68k and the row
    * walker are gone; only PLA records decode */
   always_comb
     begin
	w_lw_rdy = 1'b1; w_lw_ok = 1'b0; w_lw_lok = 1'b0; w_lw_lmulti = 1'b0; w_lw_xsel = 1'b0; w_lw_xfull = 1'b0; w_lw_xdef = 1'b0;
	w_lw_xi = 10'd0; w_lw_xd = 16'd0; w_lw_xreg = 6'd0; w_lw_xreg2 = 6'd0; w_lw_xfop = 12'd0; w_lw_n = 5'd0; w_lw_p1 = 4'd0;
	w_lw_cls = 3'd0; w_lw_direct = 1'b0;
	for(int i = 0; i < 8; i++)
	  begin
	     w_lw_op[i] = UISA_ILLEGAL; w_lw_rd[i] = 6'd0; w_lw_rs1[i] = 6'd0; w_lw_rs2[i] = 6'd0; w_lw_imm[i] = 32'd0;
	     w_lw_bwb[i] = 1'b0; w_lw_binc[i] = 16'd0;
	  end
	w_wk_busy = 1'b0; w_wk_done = 1'b0; w_wk_pc = 32'd0; w_wk_lok = 1'b0; w_wk_lmulti = 1'b0; w_wk_n = 5'd0;
	for(int i = 0; i < 16; i++)
	  begin
	     w_wk_u[i] = '0;
	  end
     end
`endif
   /* N5g: MOVEM's unit; its pieces go when the model hands nothing, as many
    * as the raw queue has room for (two at most) */
   /* (W1: one piece a cycle) */
   assign w_lf_go = (!w_lf_busy || (w_hn != 2'd0) || w_h2_rs) ? 2'd0 :
		    ((w_lf_np != 2'd0) && (w_occ_free >= 3'd1)) ? 2'd1 : 2'd0;
`ifndef PLA_ONLY
   lf68k lf(.clk(clk), .reset(reset || !m68k_mode), .flush(n_rs_new), .take(w_ltake), .ma(w_mahere), .op(w_rc_op),
	    .mask(w_lw_w[15:0]), .e16(w_lw_w[31:16]), .e32({w_lw_w[31:16], w_lw_w[47:32]}), .w(w_lw_w), .pc(r_gd_pc2), .npc(w_rc_npc),
	    .frec({1'b1, w_vf_frec}), .tag(r_next_tag), .go(w_mm_busy ? w_lf_go : 2'd0), .busy(w_mm_busy), .busy_n(w_mm_busy_n),
	    .n_pieces(w_mm_np), .lanes(w_mm_lanes), .plen(w_mm_plen), .ma_rdy(w_lf_rdy), .ul_ra(w_lfe_in_ra), .ul_rd(w_lf_ul_rd), .un(w_lf_un));
   lx68k lx(.clk(clk), .reset(reset || !m68k_mode), .flush(n_rs_new), .take(w_fmtake || w_wktake), .take_wk(w_wktake),
	    .wk_u(w_wk_u), .wk_n(w_wk_n), .wk_busy(w_lx_wbusy), .op(w_rc_op), .cmd(w_lw_w[15:0]),
	    .e16(w_lw_w[31:16]), .e32({w_lw_w[31:16], w_lw_w[47:32]}), .pc(r_gd_pc2), .npc(w_rc_npc), .frec({1'b1, w_vf_frec}),
	    .tag(r_next_tag), .go(w_lx_busy && (w_lf_go != 2'd0)), .busy(w_lx_busy), .busy_n(w_lx_busy_n), .v(w_lx_v),
	    .lanes(w_lx_lanes), .plen(w_lx_plen));
   assign w_lf_busy = w_mm_busy || w_lx_busy;
   assign w_lf_busy_n = w_mm_busy_n || w_lx_busy_n;
   assign w_lf_np = w_lx_busy ? {1'b0, w_lx_v} : w_mm_np;
   always_comb
     begin
	w_lf_lanes = w_mm_lanes;
	w_lf_plen = w_mm_plen;
	if(w_lx_busy)
	  begin
	     w_lf_lanes[0] = w_lx_lanes;
	     w_lf_plen[0] = w_lx_plen;
	  end
     end
   /* N8i: the long-flow engine; its pieces go as lf68k's (two at most) */
`else
   /* PLA_ONLY: no MOVEM unit */
   always_comb
     begin
	w_lf_busy = 1'b0; w_lf_busy_n = 1'b0; w_lf_np = 2'd0; w_lf_rdy = 1'b0; w_lf_un = 6'd0;
	for(int i = 0; i < 2; i++)
	  begin
	     w_lf_plen[i] = 3'd0;
	     for(int j = 0; j < 4; j++)
	       begin
		  w_lf_lanes[i][j] = '0;
	       end
	  end
	w_lf_ul_rd = '0;
     end
`endif
`ifndef PLA_ONLY
   lfe68k lfe(.clk(clk), .reset(reset || !m68k_mode), .flush(n_rs_new), .start(w_lfe_start), .s_ma(w_es_ma), .s_pla(w_es_pla),
	      .s_mc(w_es_mc), .s_n(w_es_n), .in_ra(w_lfe_in_ra), .in_u(w_lfe_in_u), .in_busy(w_lfe_in_busy), .s_pc(w_es_pc), .s_npc(w_es_npc), .s_frec(w_es_frec), .s_tag(w_es_tag),
	      .s_pred(w_es_pred), .s_ptgt(w_es_ptgt), .s_bpu(w_es_bpu), .mc_crack(mc_crack), .go(w_lfe_go), .busy(w_lfe_busy),
	      .busy_n(w_lfe_busy_n), .fail(w_lfe_fail), .sys(w_lfe_sys), .n_pieces(w_lfe_np), .lanes(w_lfe_lanes), .plen(w_lfe_plen),
	      .pclen(w_lfe_pclen));
`else
   /* PLA_ONLY: no long-flow engine */
   always_comb
     begin
	w_lfe_busy = 1'b0; w_lfe_busy_n = 1'b0; w_lfe_fail = 1'b0; w_lfe_sys = 1'b0; w_lfe_np = 2'd0;
	w_lfe_in_ra = 6'd0; w_lfe_in_busy = 1'b0;
	for(int i = 0; i < 2; i++)
	  begin
	     w_lfe_plen[i] = 3'd0;
	     w_lfe_pclen[i] = 3'd0;
	     for(int j = 0; j < 4; j++)
	       begin
		  w_lfe_lanes[i][j] = '0;
	       end
	  end
     end
`endif
   /* (W1: one piece a cycle) */
   assign w_lfe_go = (!w_lfe_busy || (w_hn != 2'd0) || (n_rs_new || r_rs_new || be_dq_clear || w_f4_flush)) ? 2'd0 :
		     ((w_lfe_np != 2'd0) && (w_occ_free >= 3'd1)) ? 2'd1 : 2'd0;
   /* the engine's input: lf68k's MOVEM, low68k's flow, or the routine word */
   always_comb
     begin
	w_lfe_start = w_lf_rdy || (w_etake && !w_wktake) || w_wtake;
	w_es_u0 = '0;
	w_es_src = 2'd2;
	w_es_n = 6'd0;
	w_es_ma = 1'b1;
	w_es_pla = 1'b1;
	w_es_mc = 1'b0;
	w_es_pc = r_gd_pc2;
	w_es_npc = w_rc_npc;
	w_es_frec = {1'b1, w_vf_frec};
	w_es_tag = r_next_tag;
	w_es_pred = 1'b0;
	w_es_ptgt = w_rc_npc;
	w_es_bpu = '0;
	if(w_lf_rdy)
	  begin
	     w_es_src = 2'd0;
	     w_es_n = w_lf_un;
	     w_es_pc = r_mm_pc;
	     w_es_npc = r_mm_npc;
	     w_es_ptgt = r_mm_npc;
	     w_es_frec = r_mm_frec;
	     w_es_tag = r_mm_tag;
	  end
	else if(w_etake)
	  begin
	     w_es_src = 2'd1;
	     w_es_n = {1'd0, w_wk_n};
	     w_es_ma = w_mahere;
	     w_es_pred = w_vf_pred;
	     w_es_ptgt = w_vf_pred ? w_vf_ptgt : w_rc_npc;
	     w_es_bpu = (w_vf_cls != 3'd0) ? t_bpu_hand : '0;
	  end
	else
	  begin
	     w_es_u0.op = w_ed[0].op;
	     w_es_u0.rd = w_ed[0].rd;
	     w_es_u0.rs1 = w_ed[0].rs1;
	     w_es_u0.rs2 = w_ed[0].rs2;
	     w_es_u0.imm = w_ed[0].imm;
	     w_es_n = 6'd1;
	     w_es_pla = 1'b0;
	     w_es_mc = 1'b1;
	     w_es_pc = r_mcw_a;
	     w_es_npc = r_mcw_a + 32'd4;
	     w_es_ptgt = r_mcw_a + 32'd4;
	     w_es_frec = r_mc_frec;
	  end
     end
   /* W3a: the engine reads its input in place during its copy pass: lf68k's
    * MA flow (its LUT RAM), the walker's lanes (held: no walk starts then),
    * or the routine word (latched here) */
   always_comb
     begin
	w_lfe_in_u = (r_es_src == 2'd0) ? w_lf_ul_rd : (r_es_src == 2'd1) ? w_wk_u[w_lfe_in_ra[3:0]] : r_es_w;
     end
   always_ff@(posedge clk)
     begin
	if(w_lfe_start)
	  begin
	     r_es_src <= w_es_src;
	     r_es_w <= w_es_u0;
	  end
     end
   always_ff@(posedge clk)
     begin
	r_lw_lok <= !reset && m68k_mode && w_wk_here && w_wk_lok;
	r_lw_lok_pc <= r_gd_pc2;
	if(w_ltake)
	  begin
	     r_mm_pc <= r_gd_pc2;
	     r_mm_npc <= w_rc_npc;
	     r_mm_frec <= {1'b1, w_vf_frec};
	     r_mm_tag <= r_next_tag;
	  end
     end
   /* N5: the slow take's lanes: the 68k instruction's pc / npc, its last
    * the prediction, the bpu index and the instruction's end.  N9: at their
    * slots -- lane i's slot is the core uops before it in its piece (piece 1
    * from slot 4); the selects are on low68k's narrow outputs */
   always_comb
     begin
	logic [2:0] c;
	logic [2:0] sel[8];
	logic has[8];
	logic [3:0] pos;
	c = 3'd0;
	pos = 4'd0;
	w_ss_c[0] = 3'd0;
	w_ss_c[1] = 3'd0;
	for(int s = 0; s < 8; s++)
	  begin
	     sel[s] = 3'd0;
	     has[s] = 1'b0;
	  end
	for(int i = 0; i < 8; i++)
	  begin
	     if(5'(i) < w_lw_n)
	       begin
		  if(4'(i) == w_lw_p1)
		    c = 3'd0;
		  pos = ((4'(i) >= w_lw_p1) ? 4'd4 : 4'd0) + {1'b0, c};
		  for(int s = 0; s < 8; s++)
		    if(pos == 4'(s))
		      begin
			 sel[s] = 3'(i);
			 has[s] = 1'b1;
		      end
		  c = c + (((w_lw_op[i] >= UISA_ST_8_PRE_H) && (w_lw_op[i] <= UISA_ST_32_POST_GA)) ? 3'd2 : 3'd1);
		  if(4'(i) >= w_lw_p1)
		    w_ss_c[1] = c;
		  else
		    w_ss_c[0] = c;
	       end
	  end
	for(int s = 0; s < 8; s++)
	  begin
	     logic last;
	     last = (5'(sel[s]) + 5'd1 == w_lw_n);
	     w_ss[s] = '0;
	     if(has[s])
	       begin
		  w_ss[s].valid = 1'b1;
		  w_ss[s].op = w_lw_op[sel[s]];
		  w_ss[s].rd = w_lw_rd[sel[s]];
		  w_ss[s].rs1 = w_lw_rs1[sel[s]];
		  w_ss[s].rs2 = w_lw_rs2[sel[s]];
		  w_ss[s].imm = w_lw_imm[sel[s]];
		  w_ss[s].pc = r_gd_pc2;
		  w_ss[s].npc = w_rc_npc;
		  w_ss[s].eoi = last;
		  w_ss[s].iend = last;
		  w_ss[s].pred = last && w_vf_pred;
		  w_ss[s].ptgt = (last && w_vf_pred) ? w_vf_ptgt : w_rc_npc;
		  w_ss[s].bpu = (last && (w_vf_cls != 3'd0)) ? t_bpu_hand : '0;
		  w_ss[s].frec = {1'b1, w_vf_frec};
		  w_ss[s].tag = r_next_tag + 64'(sel[s]);
		  w_ss[s].bwb = w_lw_bwb[sel[s]];
		  w_ss[s].binc = w_lw_binc[sel[s]];
	       end
	  end
     end
   /* the window's decode, registered with it */
   assign w_gd_v = r_al_gd.v;
   assign w_gd_known = r_al_gd.known;
   assign w_gd_full = r_al_gd.full;
   assign w_gd_len = r_al_gd.len;
   assign w_gd_route = r_al_gd.route;
   assign w_gd_cls = r_al_gd.cls;
   assign w_gd_pla = r_al_gd.pla;
   assign w_gd_inc = r_al_gd.inc;
   assign w_gd_fixed = r_al_gd.fixed;
   assign w_gd_blen = r_al_gd.blen;
   assign w_gd_map = r_al_gd.map;
   assign w_gd_mce_v = r_al_gd.mce_v;
   assign w_gd_mce = r_al_gd.mce;
   assign w_gd_xpla = r_al_gd.xpla;
   assign w_gd_xmap = r_al_gd.xmap;
   assign w_gd_fpla = r_al_gd.fpla;
   fetch68k f4(.clk(clk), .reset(reset), .cmd_v(m68k_mode & r_f4_v), .cmd(w_f4_cmd),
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
	       .ring_q(w_rg_q), .ring_hd(w_rg_hd), .ring_qn(w_rg_qn), .ring_spec(w_rg_spec),
	       .ret_frec(m68k_mode ? retire_frec : 6'd0), .fr_ht(w_fr_ht), .fr_stall(w_fr_stall), .fr_bad(w_fr_bad),
	       .vf_ok(w_vf_ok), .vf_end(w_rc_npc), .vf_rs_v(w_vf_rs_v), .vf_rs_tk(w_vf_rs_tk), .vf_rs_tgt(w_vf_rs_tgt),
	       .vf_rs_incl(w_vf_rs_incl), .vf_rs_hop(w_vf_rs_hop), .vf_used(w_vf_used), .vf_fb(w_vf_fb),
	       .dt_v(w_take | w_mtake), .dt_end(w_mtake ? w_mnpc : w_rc_npc), .dt_pred(w_take & w_vf_pred), .dt_bi(w_vf_bi), .dt_rs(w_take),
	       .rx_cmd(w_rx_cmd),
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

   assign n_inv_ack = m68k_mode && r_inv_valid && w_l1i_inv_done;
   /* N7b: the uncached re-run's arming (fe68k.cc unc_assist / unc_armed: a
    * restart, then the core's report, in the model's tick order), consumed
    * when the decode pc leaves it (r_unc_at: it was there last cycle) */
   always_ff@(posedge clk)
     begin
	r_unc_at <= !reset && r_unc_armed && !r_exc_unc && !n_rs_new && (r_dpc == r_unc_pc);
	if(reset || !m68k_mode)
	  begin
	     r_unc_assist <= 1'b0;
	     r_unc_armed <= 1'b0;
	     r_unc_pc <= 32'd0;
	  end
	else if(r_exc_unc)
	  begin
	     r_unc_assist <= 1'b1;
	     r_unc_armed <= 1'b0;
	     r_unc_pc <= 32'(be_exc_pc);
	  end
	else if(n_rs_new && r_unc_assist)
	  begin
	     r_unc_armed <= !restart_mc && (32'(restart_pc) == r_unc_pc);
	     r_unc_assist <= !restart_mc && (32'(restart_pc) == r_unc_pc);
	  end
	else if(r_unc_armed && r_unc_at && (r_dpc != r_unc_pc))
	  begin
	     r_unc_armed <= 1'b0;
	     r_unc_assist <= 1'b0;
	  end
     end
   always_ff@(posedge clk)
     begin
	r_restart_ack <= !reset && n_rs_new;
	r_inv_ack <= !reset && n_inv_ack;
     end
   assign restart_ack = r_restart_ack;
   assign irq_ack = r_irq_ack;
   assign irq_ack_level = r_irq_ack_level;
   assign ic_inv_ack = r_inv_ack;
   always_ff@(posedge clk)
     begin
	r_exc_req <= !reset & m68k_mode & be_exc_req;
	r_exc_mis <= !reset & m68k_mode & be_exc_mis;
	r_exc_unc <= !reset & m68k_mode & be_exc_unc;
	r_exc_trc <= !reset & m68k_mode & be_exc_trc;
	r_exc_aerr <= !reset & m68k_mode & be_exc_aerr;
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
   /* (W2f: and on an entry's first half: a rewind goes back to the entry) */
   wire w_xflush0 = be_xflush_req & r_sof & !w_dhalf;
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
   logic w_gidx[2];

   /* the millicode return stack depth at decode (uisa_uop.sv: call / ret name
    * the renamed arch registers 50 + csp), as fe_uisa's r_dec_csp: the depth
    * after every core uop written, reloaded from the retired depth
    * (be_arch_csp) whenever the queue is cleared (every restart / flush).
    * Lane k decodes with the depth after the lanes before it. */
   logic [2:0] r_dec_csp;

   /* the raw instruction queue and its decode register (dec68k.sv) */
   dec68k dec(.clk(clk), .reset(reset | !m68k_mode), .dq_clear(be_dq_clear), .restart_valid(restart_valid),
	      .dec_ok(w_dec_ok), .xflush(w_xflush0), .dq_free(be_dq_free), .pla_only(pla_only),
	      .hand_v(r_hp_n != 2'd0), .hand_len(r_hp_len[0]), .hand_clen(w_hclen[0]), .hand_uop(w_hslot[0]),
	      .hand_pla(r_hp_pla[0]), .hand_sys(r_hp_sys[0]), .hand_rec(r_hp_rec), .free_entries(w_seq_free),
	      .occ_free(w_dec_occ),
	      .d_wr(w_dwr), .d_half(w_dhalf), .d_slot(w_s), .d_lv(w_lv), .d_nfield(w_dnfield));

   assign w_occ_free = w_dec_occ - {1'b0, r_hp_n};

   /* lane k's depth: the lanes before it (uisa_uop's rule: a call pushes
    * unless the stack is full, a return pops unless it is empty), so the four
    * decode in parallel */
   logic [2:0] w_csp0, w_csp1;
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
   function automatic logic [2:0] csp_of(input int k);
      csp_of = (k == 0) ? w_csp0 : w_csp1;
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

   uop_t t_core[2];
   always_comb
     begin
	for(int k = 0; k < 2; k++)
	  begin
	     w_gidx[k] = r_gidx_valid & w_s[k].mc & (w_s[k].u.pc == r_gidx_pc);
	     t_core[k] = cs_fill(w_s[k], csp_of(k), w_gidx[k], r_gidx);
	  end
     end

`ifdef VERILATOR
   /* the checks: every lane's core uop is what uisa_uop makes of its field
    * uop, with this cycle's depth, guest register index and flush (the
    * field-form decode this replaces) */
   uop_t t_cu[2], t_cwb[2];
   generate
      for(genvar g = 0; g < 2; g++)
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
				       .bpu_idx(w_s[g].fl.bpu), .fold(!no_fold), .bwb(w_s[g].fl.bwb), .binc(w_s[g].fl.binc), .ix(w_s[g].fl.ix),
				       .csp((g == 0) ? w_csp0 : w_csp1), .crack(w_s[g].fl.mc ? mc_crack : 6'd0),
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
	 x.t0_trc = 1'b0;
	 x.t0_br = 1'b0;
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
`ifdef ENABLE_FOLD
	if(m68k_mode && !reset && no_fold && (((r_hand_n != 2'd0) && r_hand_pla[0]) || ((r_hand_n == 2'd2) && r_hand_pla[1])))
	  begin
	     $display("FE CORE ROW: the core-form PLA rows are built with base-update folding (no --no-fold 1)");
	     $stop;
	  end
`endif
	if(m68k_mode && !reset && t_xf && (cf_noinfo(cs_flush(w_s[0].u, be_xflush_op)) != cf_noinfo(t_cu[0])))
	  begin
	     $display("FE CORE ROW: the flush op differs from uisa_uop's");
	     $display("  slot %x", cf_noinfo(cs_flush(w_s[0].u, be_xflush_op)));
	     $display("  uisa %x", cf_noinfo(t_cu[0]));
	     $stop;
	  end
	for(int k = 0; k < 2; k++)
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

   always_ff@(negedge clk)
     begin
	for(int f = 0; f < 1; f++)   /* (W2b: piece 1 is checked as the carry's piece 0) */
	  begin
	     if(m68k_mode && !reset && (2'(f) < r_hp_n) && !r_hp_pla[f] &&
		((w_hclen[f] == 3'd0) || (w_hclen[f] > 3'd4) || (w_hclen[f] > r_hp_clen[f])))
	       begin
		  $display("FE SLOTS: piece %0d of %0d field uops is %0d core uops, the model's count %0d", f,
			   r_hp_len[f], w_hclen[f], r_hp_clen[f]);
		  $stop;
	       end
	     /* N9: the fixed slots -- the lanes present are the field uops, and
	      * a two-slot lane's second slot is inside the piece and free */
	     begin
		int np;
		np = 0;
		for(int k = 0; k < 4; k++)
		  if((3'(k) < r_hp_span[f]) && r_hp_l[f][k].valid)
		    np = np + 1;
		if(m68k_mode && !reset && (2'(f) < r_hp_n) && !r_hp_pla[f] && (np != int'(r_hp_len[f])))
		  begin
		     $display("FE SLOTS: piece %0d has %0d lanes present in a span of %0d, %0d field uops", f, np,
			      r_hp_span[f], r_hp_len[f]);
		     $stop;
		  end
	     end
	     for(int k = 0; k < 4; k++)
	       begin
		  if(m68k_mode && !reset && (2'(f) < r_hp_n) && !r_hp_pla[f] && (3'(k) < r_hp_span[f]) && r_hp_l[f][k].valid &&
		     !t_hu[f][k].eoi && !t_hwb[f][k].eoi)
		    begin
		       $display("FE SLOTS: a three-uop crack (uop_c) in a handed piece");
		       $stop;
		    end
		  if(m68k_mode && !reset && (2'(f) < r_hp_n) && !r_hp_pla[f] && (3'(k) < r_hp_span[f]) && r_hp_l[f][k].valid &&
		     !t_hu[f][k].eoi && ((k == 3) || ((3'(k + 1) < r_hp_span[f]) && r_hp_l[f][(k < 3) ? k + 1 : 3].valid)))
		    begin
		       $display("FE SLOTS: piece %0d lane %0d (op %0d) is two core slots and slot %0d is not free (span %0d)",
				f, k, r_hp_l[f][k].op, k + 1, r_hp_span[f]);
		       $stop;
		    end
	       end
	  end
     end
`endif
   /* N8 (FE68K.md "N8j"): the hand lanes as core slots -- every lane is the
    * RTL's now (no stub): synthesized */
   /* a C++ piece as core slots: each field uop through uisa_uop as decode
    * used to (the stand-in for a slow-path ROM's core-form rows): one slot,
    * or two for a writeback store or a cracked millicode access.  What only
    * decode knows -- the return stack depth, the guest register index, the
    * flush -- it fills in (cs_fill); here a call / ret gets depth 1 */
   uop_t t_hu[1][4], t_hwb[1][4], t_hc[1][4];
   generate
      for(genvar g = 0; g < 4; g++)   /* (W2b: piece 0 only) */
	begin : hu
	   localparam int F = g / 4, K = g % 4;
	   uop_t u, wb, cc;
	   assign t_hu[F][K] = with_frec(u, r_hp_l[F][K].frec);
	   assign t_hwb[F][K] = with_frec(wb, r_hp_l[F][K].frec);
	   assign t_hc[F][K] = with_frec(cc, r_hp_l[F][K].frec);
	   uisa_uop #(.GUEST_JR(1)) c (.xflush(1'b0), .xflush_op(be_xflush_op),
				       .iacc_exc(r_hp_l[F][K].ifault), .iacc_mmu(ifault_mmu(r_hp_l[F][K].isup)),
				       .gidx_valid(1'b0), .gidx(5'd0),
				       .dec(fe_fields_dec(r_hp_l[F][K].op, r_hp_l[F][K].rd, r_hp_l[F][K].rs1, r_hp_l[F][K].rs2, r_hp_l[F][K].imm)),
				       .raw_insn(r_hp_l[F][K].tag[31:0]),
				       .pc(r_hp_l[F][K].pc), .npc(r_hp_l[F][K].npc), .pred(r_hp_l[F][K].pred),
				       .pred_target(r_hp_l[F][K].ptgt), .bpu_idx(r_hp_l[F][K].bpu), .fold(!no_fold),
				       .bwb(r_hp_l[F][K].bwb), .binc(r_hp_l[F][K].binc), .ix(r_hp_l[F][K].ix),
				       .csp(3'd1), .crack(r_hp_l[F][K].mc ? mc_crack : 6'd0),
`ifdef ENABLE_CYCLE_ACCOUNTING
				       .fetch_cycle(64'd0),
`endif
				       .uop(u), .uop_wb(wb), .uop_c(cc));
	end
   endgenerate
   /* N9: the slots at fixed places -- lane k fills slot k, and a lane that
    * is two core slots also slot k + 1, which its piece leaves free (the
    * sources lay their lanes out so: w_hl_span).  A slot no lane fills stays
    * empty (v clear; dec68k gives it no lane).  The core slots, clen, are
    * through the last filled one.  (A packer that moved the later lanes
    * along -- slot n after the two-slot lanes before it -- was 300K LUTs of
    * the front end: Vivado could not see n was k.) */
   always_comb
     begin
	fe_lane_t l;
	uisa_dec_t d;
	logic two;
	logic [2:0] cl;
	l = '0;
	d = '0;
	two = 1'b0;
	cl = 3'd0;
	for(int k = 0; k < 4; k++)
	  w_hslot[1][k] = '0;
	w_hclen[1] = 3'd0;
	for(int f = 0; f < 1; f++)
	  begin
	     cl = 3'd0;
	     for(int k = 0; k < 4; k++)
	       w_hslot[f][k] = '0;
	     for(int k = 0; k < 4; k++)
	       begin
		  l = r_hp_l[f][k];
		  if((3'(k) < r_hp_span[f]) && l.valid && !r_hp_pla[f])
		    begin
		       d = fe_fields_dec(l.op, l.rd, l.rs1, l.rs2, l.imm);
		       two = !t_hu[f][k].eoi;
		       w_hslot[f][k].u = t_hu[f][k];
		       w_hslot[f][k].v = 1'b1;
		       w_hslot[f][k].eoi = two ? 1'b0 : l.eoi;
		       w_hslot[f][k].iend = two ? 1'b0 : l.iend;
		       w_hslot[f][k].stop = two ? 1'b0 : l.stop;
		       w_hslot[f][k].t0_trc = two ? 1'b0 : l.t0_trc;
		       w_hslot[f][k].t0_br = two ? 1'b0 : l.t0_br;
		       w_hslot[f][k].mc = l.mc;
		       w_hslot[f][k].mis = l.mis;
		       w_hslot[f][k].pk = l.ifault ? PK_NONE :
					  (l.op == UISA_CALL) ? PK_CALL :
					  (l.op == UISA_RET) ? PK_RET :
					  ((l.op == UISA_RDG) || (l.op == UISA_WRG)) ? PK_GIDX : PK_NONE;
		       w_hslot[f][k].rdg = l.op == UISA_RDG;
		       w_hslot[f][k].rd = l.rd;
		       w_hslot[f][k].rs2 = l.rs2;
		       w_hslot[f][k].wr_rd = d.writes_rd & (l.rd != 6'd0);
`ifdef VERILATOR
		       w_hslot[f][k].fl = l;
		       w_hslot[f][k].fv = 1'b1;
		       w_hslot[f][k].part = 1'b0;
`endif
		       cl = 3'(k + 1);
		       if(two && (k < 3))
			 begin
			    w_hslot[f][(k < 3) ? k + 1 : 3].u = t_hwb[f][k];
			    w_hslot[f][(k < 3) ? k + 1 : 3].v = 1'b1;
			    w_hslot[f][(k < 3) ? k + 1 : 3].eoi = l.eoi;
			    w_hslot[f][(k < 3) ? k + 1 : 3].iend = l.iend;
			    w_hslot[f][(k < 3) ? k + 1 : 3].stop = l.stop;
			    w_hslot[f][(k < 3) ? k + 1 : 3].t0_trc = l.t0_trc;
			    w_hslot[f][(k < 3) ? k + 1 : 3].t0_br = l.t0_br;
			    w_hslot[f][(k < 3) ? k + 1 : 3].mc = l.mc;
			    w_hslot[f][(k < 3) ? k + 1 : 3].mis = l.mis;
`ifdef VERILATOR
			    w_hslot[f][(k < 3) ? k + 1 : 3].fl = l;
			    w_hslot[f][(k < 3) ? k + 1 : 3].fv = 1'b0;
			    w_hslot[f][(k < 3) ? k + 1 : 3].part = 1'b1;
`endif
			    cl = 3'(k + 2);
			 end
		    end
	       end
	     w_hclen[f] = r_hp_pla[f] ? r_hp_clen[f] : cl;
	  end
     end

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
	for(int k = 0; k < 2; k++)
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
	     for(int k = 0; k < 2; k++)
	       begin
		  if(w_lv[k])
		    begin
		       fe_push[t_n[0]] = set_flow(t_core[k], t_first, w_s[k].eoi, w_s[k].mc, w_s[k].iend, w_s[k].stop);
		       fe_push[t_n[0]].mis = w_s[k].mis;
		       fe_push[t_n[0]].t0_trc = w_s[k].t0_trc;
		       fe_push[t_n[0]].t0_br = w_s[k].t0_br;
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
	     /* no arithmetic in the index: sv2v flattens fe_push and does it in 32
	      * bits, so a 1-bit t_n[0] - 1'b1 does not wrap to 1 */
	     n_sof = (t_n == 3'd2) ? fe_push[1].eoi : fe_push[0].eoi;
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
	else if(!be_dq_clear && ((w_dwr && ((w_lv[0] & w_gidx[0]) | (w_lv[1] & w_gidx[1]))) || (t_xf & w_gidx[0])))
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
	     r_dec_csp <= w_csp1 + csp_sdelta(w_lv[1], w_s[1], w_csp1);
	  end
     end

   /* N8: the RTL's own registers (they sat in the model's block): the
    * start-of-flow bit, trn68k's training of bp68k, M1's lookup, the fetch
    * queue and its fill response */
   always_ff@(posedge clk)
     begin
	r_sof <= reset ? 1'b1 : n_sof;
	r_up_ctl <= (!reset && m68k_mode && w_tu_v) ? {w_tu_mis, w_tu_ind, w_tu_cls, w_tu_btb, w_tu_took, w_tu_cond, 1'b1} :
		    9'd0;
	r_up_end <= w_tu_end;
	r_up_ghr <= w_tu_ghr;
	r_up_tgt <= w_tu_target;
	r_mlk_v <= !reset && m68k_mode && r_mcw_v;
	r_mlk_line <= {w_mrd_pc[31:4], 4'd0};
	r_mlk_ghr <= w_mrd_ghr;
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
     end
   /* (the lanes the RTL's takes hand, and the hand port's mux: hardware) */
   always_comb
     begin
	for(int k = 0; k < 5; k++)
	  begin
	     w_ml[k] = '0;
	     w_ml[k].valid = 1'b1;
	     w_ml[k].op = UISA_ADDI;
	     w_ml[k].rd = (k == 4) ? 6'd48 : 6'(k + 1);
	     w_ml[k].pc = r_gd_pc2;
	     w_ml[k].npc = w_mnpc;
	     w_ml[k].ptgt = w_mnpc;
	     w_ml[k].eoi = (k == 4);
	     w_ml[k].frec = {1'b1, w_al_blk[538 +: 5]};
	     w_ml[k].tag = r_next_tag + 64'(k);
	  end
	w_ml[0].imm = {16'd0, w_rc_op};
	/* (N8g: bytes past a fault end are zeros, as q800sim never fetches them) */
	w_ml[1].imm = {(r_al_n >= 5'd4) ? r_al_win[159:144] : 16'd0, (r_al_n >= 5'd6) ? r_al_win[143:128] : 16'd0};
	w_ml[2].imm = {(r_al_n >= 5'd8) ? r_al_win[127:112] : 16'd0, (r_al_n >= 5'd10) ? r_al_win[111:96] : 16'd0};
	w_ml[3].imm = w_mnpc;
	w_ml[4].imm = r_gd_pc2;
	/* N7a: an exception's entry: x1 = vector, x2 = x3 = gpc = pc (fe68k.cc enter_exc) */
	for(int k = 0; k < 4; k++)
	  begin
	     w_xl[k] = '0;
	     w_xl[k].valid = 1'b1;
	     w_xl[k].op = UISA_ADDI;
	     w_xl[k].rd = (k == 3) ? 6'd48 : 6'(k + 1);
	     w_xl[k].imm = (k == 0) ? {24'd0, w_xvec} : ((k == 2) && w_atake && (r_as_trc || r_as_aerr)) ? be_exc_ipc : r_gd_pc2;
	     w_xl[k].pc = r_gd_pc2;
	     w_xl[k].npc = r_gd_pc2;
	     w_xl[k].ptgt = r_gd_pc2;
	     w_xl[k].eoi = (k == 3);
	     w_xl[k].frec = {1'b1, w_al_blk[538 +: 5]};
	     w_xl[k].tag = r_next_tag + 64'(k);
	  end
	/* N8h: the SSW patch's lanes (fe68k.cc decode_mc) */
	for(int k = 0; k < 4; k++)
	  begin
	     w_pl[k] = '0;
	     w_pl[k].valid = 1'b1;
	     w_pl[k].mc = 1'b1;
	     w_pl[k].pc = r_mcw_a;
	     w_pl[k].npc = r_mcw_a;
	     w_pl[k].ptgt = r_mcw_a;
	     w_pl[k].frec = r_mc_frec;
	     w_pl[k].tag = r_next_tag + 64'(k);
	     w_pl[k].rd = 6'd5;
	     w_pl[k].rs1 = 6'd5;
	  end
	w_pl[0].op = UISA_LD_16U_GD;
	w_pl[0].rs1 = SSW_A7;
	w_pl[0].imm = 32'd12;
	w_pl[1].op = UISA_ANDI;
	w_pl[1].imm = 32'hfffff79f;
	w_pl[2].op = UISA_ORI;
	w_pl[2].imm = 32'h20;
	w_pl[3].op = UISA_ST_16_GD;
	w_pl[3].rd = SSW_ST_RD;
	w_pl[3].rs1 = SSW_A7;
	w_pl[3].rs2 = SSW_ST_RS2;
	w_pl[3].imm = 32'd12;
	w_pl[3].eoi = 1'b1;
	/* N8f: the stop / fault / reset lane */
	w_sp = '0;
	w_sp.valid = 1'b1;
	w_sp.eoi = 1'b1;
	w_sp.tag = r_next_tag;
	w_sp.op = UISA_ILLEGAL;
	w_sp.pc = r_gd_pc2;
	w_sp.npc = r_gd_pc2;
	w_sp.ptgt = r_gd_pc2;
	w_sp.frec = (r_al_qn != 3'd0) ? {1'b1, w_al_blk[538 +: 5]} : 6'd0;
	if(w_rtake)
	  begin
	     w_sp.op = UISA_ADDI;
	     w_sp.rd = 6'd49;
	     w_sp.imm = {16'd0, w_rst_info[15:0]};
	     w_sp.pc = r_rst_pc;
	     w_sp.npc = r_rst_pc;
	     w_sp.ptgt = r_rst_pc;
	     w_sp.stop = w_rst_info[16];
	     w_sp.frec = 6'd0;
	  end
	else if(w_btake)
	  begin
	     w_sp.mc = 1'b1;
	     w_sp.pc = r_mcw_a;
	     w_sp.npc = r_mcw_a + 32'd4;
	     w_sp.ptgt = r_mcw_a + 32'd4;
	     w_sp.frec = r_mc_frec;
	  end
	else if(w_ftake || w_fxtake)
	  begin
	     w_sp.imm = w_fxtake ? r_gd_pc2 + 32'(r_al_n) : r_gd_pc2;
	     w_sp.iend = 1'b1;
	     w_sp.ifault = 1'b1;
	     w_sp.isup = be_gsr_s;
	  end
	else if(w_dtake)
	  begin
	     /* (illegal at the pc, npc the pc: a system uop) */
	  end
	else if(w_otake)
	  begin
	     w_sp.op = (w_rc_op == 16'h4848) ? UISA_HALT : UISA_ILLEGAL;
	     w_sp.npc = (w_rc_op == 16'h4848) ? r_gd_pc2 + 32'd2 : w_rc_npc;
	     w_sp.ptgt = w_sp.npc;
	  end
	/* N8b: an interrupt's entry: x1 = level, x2 = vector, gpc = pc */
	w_ivec = 8'd24 + {5'd0, r_irq_lvl};
	w_itgt = r_vtgt_v[w_ivec] ? r_vtgt[w_ivec] : r_gd_pc2;
	w_isteer = (w_itgt != r_gd_pc2);
	for(int k = 0; k < 3; k++)
	  begin
	     w_il[k] = '0;
	     w_il[k].valid = 1'b1;
	     w_il[k].op = UISA_ADDI;
	     w_il[k].rd = (k == 2) ? 6'd48 : 6'(k + 1);
	     w_il[k].imm = (k == 0) ? {29'd0, r_irq_lvl} : (k == 1) ? {24'd0, w_ivec} : r_gd_pc2;
	     w_il[k].pc = r_gd_pc2;
	     w_il[k].npc = r_gd_pc2;
	     w_il[k].ptgt = r_gd_pc2;
	     w_il[k].eoi = (k == 2);
	     /* (the record of the block at the decode pc, if any) */
	     w_il[k].frec = (r_al_qn != 3'd0) ? {1'b1, w_al_blk[538 +: 5]} : 6'd0;
	     w_il[k].tag = r_next_tag + 64'(k);
	  end
	/* (its fetch commands: the steer, then line A's RAS push) */
	/* N7c: the gfault's vector, its handler, its lanes */
	w_gvv = r_gf_vv;
	w_gvec = r_gf_vec;
	w_gtgt = r_gf_hit ? r_gf_tgt : r_dpc;
	w_gsteer = w_gtake && r_gf_hit && r_gf_ne;
	for(int k = 0; k < 4; k++)
	  begin
	     w_gl[k] = '0;
	     w_gl[k].valid = 1'b1;
	     w_gl[k].pc = r_mcw_a;
	     w_gl[k].npc = r_mcw_a + 32'd4;
	     w_gl[k].ptgt = r_mcw_a + 32'd4;
	     w_gl[k].mc = 1'b1;
	     w_gl[k].frec = r_mc_frec;
	     w_gl[k].tag = r_next_tag + 64'(k);
	  end
	w_gl[0].op = (w_ed[0].op == UISA_GFAULT) ? UISA_ADDI : UISA_ADD;
	w_gl[0].rd = 6'd1;
	w_gl[0].rs1 = (w_ed[0].op == UISA_GFAULT) ? 6'd0 : w_ed[0].rs1;
	w_gl[0].imm = (w_ed[0].op == UISA_GFAULT) ? {24'd0, w_ed[0].imm[7:0]} : 32'd0;
	w_gl[1].op = UISA_ADD;
	w_gl[1].rd = 6'd2;
	w_gl[1].rs1 = 6'd48;
	w_gl[2].op = UISA_ADDI;
	w_gl[2].rd = 6'd3;
	w_gl[2].imm = t_rq_curpc;
	w_gl[3].op = UISA_JAL;
	w_gl[3].imm = MC_EP_EXC_A - r_mcw_a;
	w_gl[3].pred = 1'b1;
	w_gl[3].ptgt = MC_EP_EXC_A;
	w_gl[3].eoi = 1'b1;
	w_gl[3].bpu = t_bpu_hand;
	/* N7e: RTE's return: the stack's top */
	w_rtgt = r_ers_s[r_ers_st];
	w_rsteer = w_e1take && w_rte && (w_rtgt != w_rc_npc);
	w_rx_cmd[0] = (w_xtake && w_xsteer) ? {r_gd_pc2, w_xtgt, 32'd0, 28'd0, 4'd3} :
		      (w_itake && w_isteer) ? {r_gd_pc2, w_itgt, 32'd0, 28'd0, 4'd3} :
		      w_rsteer ? {w_rc_npc, w_rtgt, 32'd0, 28'd0, 4'd3} :
		      w_gsteer ? {r_dpc, w_gtgt, 32'd0, 28'd0, 4'd3} :
		      w_drop ? {32'd0, 32'd0, r_gd_pc2 + 32'(r_al_n), 26'd0, w_drop_k, 4'd2} : 128'd0;
	w_rx_cmd[1] = (w_dxtake && (w_xvec == 8'd10)) ? {r_gd_pc2 + 32'd2, 32'd0, 32'd0, 28'd0, 4'd4} : 128'd0;
	for(int k = 0; k < 2; k++)
	  begin
	     w_el[k] = '0;
	     w_el[k].valid = 1'b1;
	     w_el[k].op = w_ed[k].op;
	     w_el[k].rd = w_ed[k].rd;
	     w_el[k].rs1 = w_ed[k].rs1;
	     w_el[k].rs2 = w_ed[k].rs2;
	     w_el[k].imm = w_ed[k].imm;
	     w_el[k].pc = r_mcw_a + 32'(4 * k);
	     w_el[k].npc = r_mcw_a + 32'(4 * k + 4);
	     w_el[k].ptgt = (w_m2_ctl[k] && w_m2_pred[k]) ? w_m2_tgt[k] : r_mcw_a + 32'(4 * k + 4);
	     w_el[k].pred = w_m2_ctl[k] && w_m2_pred[k];
	     w_el[k].bpu = w_m2_ctl[k] ? t_bpu_hand : '0;
	     w_el[k].eoi = 1'b1;
	     w_el[k].mc = 1'b1;
	     w_el[k].frec = r_mc_frec;
	     w_el[k].tag = r_next_tag + 64'(k);
	     /* N2b: a gexit: gjr x0, gpc, the 68k instruction's end */
	     if((k == 0 ? w_mcw0[35:34] : w_mcw1[35:34]) == 2'b11)
	       begin
		  w_el[k].op = UISA_GJR;
		  w_el[k].rd = 6'd0;
		  w_el[k].rs1 = 6'd48;
		  w_el[k].rs2 = 6'd0;
		  w_el[k].imm = 32'd0;
		  w_el[k].iend = 1'b1;
		  w_el[k].stop = (k == 0 ? w_mcw0[33] : w_mcw1[33]) && t_rq_cur[0];
		  w_el[k].t0_trc = t_rq_curt0[1];
		  w_el[k].t0_br = t_rq_curt0[0];
	       end
	  end
	w_hl_n = w_mtake ? 2'd2 : r_hand_n + w_e3_n;
	for(int f = 0; f < 2; f++)
	  begin
	     w_hl_len[f] = r_hand_len[f];
	     w_hl_span[f] = r_hand_len[f];
	     w_hl_clen[f] = r_hand_clen[f];
	     w_hl_pla[f] = r_hand_pla[f];
	     w_hl_sys[f] = r_hand_sys[f] && (2'(f) < r_hand_n);
	     for(int k = 0; k < 4; k++)
	       begin
		  w_hl[f][k] = w_hand[f][k];
	       end
	  end
	if(w_mtake)
	  begin
	     w_hl_len[0] = 3'd4;
	     w_hl_span[0] = 3'd4;
	     w_hl_clen[0] = 3'd4;
	     w_hl_len[1] = 3'd1;
	     w_hl_span[1] = 3'd1;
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
	if(w_xtake)
	  begin
	     w_hl_n = 2'd1;
	     w_hl_len[0] = 3'd4;
	     w_hl_span[0] = 3'd4;
	     w_hl_clen[0] = 3'd4;
	     w_hl_pla[0] = 1'b0;
	     for(int k = 0; k < 4; k++)
	       begin
		  w_hl[0][k] = w_xl[k];
	       end
	  end
	if(w_lfe_go != 2'd0)
	  begin
	     w_hl_n = w_lfe_go;
	     for(int f = 0; f < 2; f++)
	       begin
		  w_hl_len[f] = w_lfe_plen[f];
		  w_hl_span[f] = w_lfe_pclen[f];   /* (N9: its lanes are at their slots) */
		  w_hl_clen[f] = w_lfe_pclen[f];
		  w_hl_pla[f] = 1'b0;
		  w_hl_sys[f] = (f == 0) && w_lfe_sys;
		  for(int k = 0; k < 4; k++)
		    begin
		       w_hl[f][k] = (2'(f) < w_lfe_go) ? w_lfe_lanes[f][k] : '0;
		    end
	       end
	  end
	if(w_ptake)
	  begin
	     w_hl_n = 2'd2;
	     for(int f = 0; f < 2; f++)
	       begin
		  w_hl_len[f] = 3'd2;
		  w_hl_span[f] = (mc_crack != 6'd0) ? 3'd4 : 3'd2;
		  w_hl_clen[f] = (mc_crack != 6'd0) ? 3'd4 : 3'd2;
		  w_hl_pla[f] = 1'b0;
		  w_hl_sys[f] = 1'b0;
		  for(int k = 0; k < 4; k++)
		    begin
		       /* (N9: cracked, a word may be two slots: the second word at slot 2) */
		       w_hl[f][k] = (k == 0) ? w_pl[2 * f] : (k == ((mc_crack != 6'd0) ? 2 : 1)) ? w_pl[2 * f + 1] : '0;
		    end
	       end
	  end
	if(w_otake || w_ftake || w_fxtake || w_btake || w_rtake || w_dtake)
	  begin
	     w_hl_n = 2'd1;
	     w_hl_len[0] = 3'd1;
	     w_hl_span[0] = 3'd1;
	     w_hl_clen[0] = 3'd1;
	     w_hl_pla[0] = 1'b0;
	     w_hl_sys[0] = w_otake || w_rtake || w_dtake;
	     for(int k = 0; k < 4; k++)
	       begin
		  w_hl[0][k] = (k == 0) ? w_sp : '0;
	       end
	  end
	if(w_itake)
	  begin
	     w_hl_n = 2'd1;
	     w_hl_len[0] = 3'd3;
	     w_hl_span[0] = 3'd3;
	     w_hl_clen[0] = 3'd3;
	     w_hl_pla[0] = 1'b0;
	     for(int k = 0; k < 4; k++)
	       begin
		  w_hl[0][k] = (k < 3) ? w_il[k] : '0;
	       end
	  end
	if(w_lf_go != 2'd0)
	  begin
	     w_hl_n = w_lf_go;
	     for(int f = 0; f < 2; f++)
	       begin
		  w_hl_len[f] = w_lf_plen[f];
		  w_hl_span[f] = w_lf_plen[f];
		  w_hl_clen[f] = 3'd4;
		  w_hl_pla[f] = 1'b0;
		  for(int k = 0; k < 4; k++)
		    begin
		       w_hl[f][k] = (2'(f) < w_lf_go) ? w_lf_lanes[f][k] : '0;
		    end
	       end
	  end
	if(w_stake)
	  begin
	     /* one piece, or two: hand_over's cut (p1 lanes, then the rest) */
	     w_hl_n = w_lw_two ? 2'd2 : 2'd1;
	     w_hl_len[0] = 3'(w_lw_p1);
	     w_hl_len[1] = w_lw_n2[2:0];
	     w_hl_span[0] = w_ss_c[0];   /* (N9: low68k's lanes at their slots, w_ss) */
	     w_hl_span[1] = w_ss_c[1];
	     w_hl_clen[0] = 3'd4;   /* (the slots count) */
	     w_hl_clen[1] = 3'd4;
	     w_hl_pla[0] = 1'b0;
	     w_hl_pla[1] = 1'b0;
	     for(int k = 0; k < 4; k++)
	       begin
		  w_hl[0][k] = w_ss[k];
		  w_hl[1][k] = w_ss[4 + k];
	       end
	  end
	if(w_e3_n != 2'd0)
	  begin
	     /* the RTL's words in the entries after the model's */
	     for(int f = 0; f < 2; f++)
	       begin
		  if(2'(f) >= r_hand_n)
		    begin
		       w_hl_len[f] = 3'd1;
		       w_hl_span[f] = 3'd1;
		       w_hl_clen[f] = 3'd2;   /* (a writeback store or a cracked access: the slots count) */
		       w_hl_pla[f] = 1'b0;
		       for(int k = 0; k < 4; k++)
			 begin
			    w_hl[f][k] = '0;
			 end
		       w_hl[f][0] = w_el[f - int'(r_hand_n)];
		       if(w_gtake)
			 begin
			    w_hl_len[f] = 3'd4;
			    w_hl_span[f] = 3'd4;
			    w_hl_clen[f] = 3'd4;
			    for(int k = 0; k < 4; k++)
			      begin
				 w_hl[f][k] = w_gl[k];
			      end
			 end
		    end
	       end
	  end
	/* W2b: the carry's piece (nothing takes while it is full: w_hn) */
	w_hl_n0 = w_hl_n;
	if(r_cy_v)
	  begin
	     w_hl_n = 2'd1;
	     w_hl_len[0] = r_cy_len;
	     w_hl_span[0] = r_cy_span;
	     w_hl_clen[0] = r_cy_clen;
	     w_hl_pla[0] = 1'b0;
	     w_hl_sys[0] = r_cy_sys;
	     for(int k = 0; k < 4; k++)
	       begin
		  w_hl[0][k] = r_cy_l[k];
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
	/* (T3: an XSEL variant's template, from the key map: its base may be
	 * past the opword map's 12 bits) */
	if(w_gd_xpla)
	  begin
	     w_dt_map.kind = 3'd1;
	     w_dt_map.clen = w_gd_xmap[19:16];
	     w_dt_map.len = w_gd_xmap[15:13];
	  end
	w_dt_rec.op = w_rc_op;
	w_dt_rec.w = w_rc_w;
	w_dt_rec.pc = r_gd_pc2;
	w_dt_rec.npc = w_rc_npc;
	w_dt_rec.pred = w_vf_pred;
	w_dt_rec.ptgt = w_vf_pred ? w_vf_ptgt : w_rc_npc;
	w_dt_rec.bpu = (w_vf_cls != 3'd0) ? t_bpu_hand : '0;
	w_dt_rec.frec = {1'b1, w_vf_frec};
	w_dt_rec.tag = r_next_tag;
	w_dt_rec.base = w_gd_xpla ? w_gd_xmap[12:0] : {w_gd_fpla, w_dt_map.base};
	w_dt_rec.len = w_dt_map.len;
	w_dhand_n = w_h2_take ? 2'd1 : w_hl_n;
	for(int f = 0; f < 2; f++)
	  begin
	     w_dhand_len[f] = w_hl_len[f];
	     w_dhand_clen[f] = w_hl_clen[f];
	     w_dhand_pla[f] = w_hl_pla[f];
	     w_dhand_sys[f] = w_hl_sys[f];
	     w_dhand_rec[f] = r_hand_rec[f];
	  end
	if(w_h2_take)
	  begin
	     w_dhand_len[0] = w_dt_map.len;
	     w_dhand_clen[0] = w_dt_map.clen[2:0];
	     w_dhand_pla[0] = 1'b1;
	     w_dhand_sys[0] = 1'b0;
	     w_dhand_rec[0] = w_dt_rec;
	  end
     end

   /* W1: the carry (above) */
   assign w_hn = r_hand_n + {1'b0, r_cy_v};
   always_comb
     begin
	/* (the carry's piece is piece 0 of the hand lanes: it waits for room) */
	w_pn = (w_dhand_n == 2'd2) ? 2'd1 : (r_cy_v && (w_occ_free == 3'd0)) ? 2'd0 : w_dhand_n;
	n_cy_v = r_cy_v && (w_occ_free == 3'd0);
	n_cy_len = r_cy_len;
	n_cy_span = r_cy_span;
	n_cy_clen = r_cy_clen;
	n_cy_sys = r_cy_sys;
	for(int k = 0; k < 4; k++)
	  n_cy_l[k] = r_cy_l[k];
	if(!r_cy_v && (w_dhand_n == 2'd2))
	  begin
	     n_cy_v = 1'b1;
	     n_cy_len = w_hl_len[1];
	     n_cy_span = w_hl_span[1];
	     n_cy_clen = w_hl_clen[1];
	     n_cy_sys = w_hl_sys[1];
	     for(int k = 0; k < 4; k++)
	       n_cy_l[k] = w_hl[1][k];
	  end
	/* (a restart drops the raw queue and this cycle's hand: dec68k's t_restart) */
	if(restart_valid && !r_cy_rh)
	  n_cy_v = 1'b0;
     end
   always_ff@(posedge clk)
     begin
	r_cy_v <= reset || !m68k_mode ? 1'b0 : n_cy_v;
	r_cy_rh <= restart_valid;
	r_cy_len <= n_cy_len;
	r_cy_span <= n_cy_span;
	r_cy_clen <= n_cy_clen;
	r_cy_sys <= n_cy_sys;
	for(int k = 0; k < 4; k++)
	  r_cy_l[k] <= n_cy_l[k];
	/* the hand register (a restart drops it with the raw queue, as the carry) */
	r_hp_n <= (reset || !m68k_mode || (restart_valid && !r_cy_rh)) ? 2'd0 : w_pn;
	r_hp_len[0] <= w_dhand_len[0];
	r_hp_span[0] <= w_hl_span[0];
	r_hp_clen[0] <= w_dhand_clen[0];
	r_hp_pla[0] <= w_dhand_pla[0];
	r_hp_sys[0] <= w_dhand_sys[0];
	r_hp_rec <= w_dhand_rec[0];
	for(int k = 0; k < 4; k++)
	  begin
	     r_hp_l[0][k] <= w_hl[0][k];
	  end
     end
`ifdef VERILATOR
   always_ff@(posedge clk)
     begin
	if(!reset && m68k_mode && r_cy_v && ((w_hl_n0 != 2'd0) || w_h2_take))
	  begin
	     $display("W1 CARRY: a take (%0d pieces) while the carry is full", w_hl_n0);
	     $stop;
	  end
     end
`endif

`ifdef FE_MODEL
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
	 x.ix = 4'(f15 >> 24);
	 x.ifault = ((f15 >> 21) & 1) != 0;
	 x.isup = ((f15 >> 22) & 1) != 0;
	 x.stop = ((f15 >> 23) & 1) != 0;
	 x.t0_trc = 1'b0;
	 x.t0_br = 1'b0;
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
	 r.base = {1'b0, m.base};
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
	 for(int k = 0; k < 2; k++)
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
`ifdef VERILATOR
   /* N9 step 2 (measurement): the uops (low68k's lanes) and the PLA rows
    * of each low68k take, the one-cycle (w_stake) and the engine's
    * (w_etake, not an MA re-run) -- how much a 4-uop cap moves */
   int 		 n9h_s_n[32], n9h_s_r[32], n9h_e_n[32], n9h_e_r[32];
   int 		 n9h_h2 = 0, n9h_lt = 0, n9h_ma = 0, n9h_cyc = 0;
   initial for(int i = 0; i < 32; i++) begin n9h_s_n[i] = 0; n9h_s_r[i] = 0; n9h_e_n[i] = 0; n9h_e_r[i] = 0; end
   always_ff@(posedge clk)
     begin
	if(m68k_mode && !reset)
	  begin
	     n9h_cyc = n9h_cyc + 1;
	     if(w_h2_take) n9h_h2 = n9h_h2 + 1;
	     if(w_ltake) n9h_lt = n9h_lt + 1;
	     if(w_stake)
	       begin
		  n9h_s_n[w_lw_n] = n9h_s_n[w_lw_n] + 1;
		  n9h_s_r[5'(w_gd_map.len)] = n9h_s_r[5'(w_gd_map.len)] + 1;
	       end
	     if(w_etake && w_mahere) n9h_ma = n9h_ma + 1;
	     if(w_etake && !w_mahere)
	       begin
		  n9h_e_n[w_lw_n] = n9h_e_n[w_lw_n] + 1;
		  n9h_e_r[5'(w_gd_map.len)] = n9h_e_r[5'(w_gd_map.len)] + 1;
	       end
	  end
     end
   final
     begin
	$display("FE N9H: cycles %0d h2_take %0d ltake %0d etake_ma %0d", n9h_cyc, n9h_h2, n9h_lt, n9h_ma);
	for(int i = 0; i < 32; i++)
	  if((n9h_s_n[i] | n9h_s_r[i] | n9h_e_n[i] | n9h_e_r[i]) != 0)
	    $display("FE N9H: %0d stake_uops %0d stake_rows %0d etake_uops %0d etake_rows %0d", i, n9h_s_n[i], n9h_s_r[i], n9h_e_n[i], n9h_e_r[i]);
     end
`endif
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
	if(m68k_mode)
	  begin
`ifndef N8E_MODEL
	     fe68k_iw_rtl(r_iwalk_req ? 1 : 0, int'(r_iwalk_va), r_iwalk_sup ? 1 : 0);
`endif
	     fe68k_mmu(int'(g_mmu_regs.tc), int'(g_mmu_regs.itt0), int'(g_mmu_regs.itt1), be_gsr_s ? 1 : 0,
		       be_gsr_busy ? 1 : 0, be_iwalk_ok ? 1 : 0, atc_flush.valid ? 1 : 0,
		       iwalk_ack ? 1 : 0, iwalk_rsp_valid ? 1 : 0, iwalk_rsp_fault ? 1 : 0,
		       int'(iwalk_rsp_mmusr), int'(iwalk_rsp_pa));
	     fe68k_seq_in(int'(w_seq_free));
	     fe68k_lf_busy((w_lf_busy_n || w_lfe_busy_n) ? 1 : 0);
	     /* (N9 step 2: the walker's verdict; until it is in, a pc not the
	      * decode pc's -- the model waits) */
	     fe68k_lw_lok((w_wk_here && w_wk_lok) ? 1 : 0, w_wk_here ? int'(r_gd_pc2) : int'(~r_gd_pc2));
	     fe68k_l1i_rsp(w_lk_hit ? 1 : 0, bswap32(w_lk_data[31:0]), bswap32(w_lk_data[63:32]),
			   bswap32(w_lk_data[95:64]), bswap32(w_lk_data[127:96]),
			   w_l1i_evict ? 1 : 0, int'(w_l1i_inv_n), int'(w_l1i_drop_n),
			   (w_tr_hit ? 1 : 0) | (w_tr_untranslated ? 2 : 0) | (w_tr_nc ? 4 : 0), int'(w_tr_pa));
	     fe68k_f4_view(int'(w_f4_qn), w_f4_q, w_f4_spec, w_lk_valid ? 1 : 0, int'(w_lk_va), int'(w_lk_ghr[31:0]),
			   int'(w_lk_ghr[47:32]), int'(w_f4_st), int'(w_f4_st_line), w_f4_st_sup ? 1 : 0, int'(w_f4_fpc));
	     fe68k_bp_rsp(int'(w_bp_hit), int'(w_bp_slot), int'(w_bp_cls), int'(w_bp_tgt[31:0]), int'(w_bp_tgt[63:32]),
			  int'(w_bp_tgt[95:64]), int'(w_bp_tgt[127:96]), int'(w_bp_dir), w_itp_hit ? 1 : 0,
			  int'(w_itp_slot), int'(w_itp_tgt));
	     fe68k_mbp_rsp(r_mlk_v ? 1 : 0, r_mlk_ok ? 1 : 0, int'(r_mlk_line), int'(r_mlk_ghr[31:0]), int'(r_mlk_ghr[47:32]),
			   int'(w_mbp_hit), int'(w_mbp_slot), int'(w_mbp_cls), int'(w_mbp_tgt[31:0]), int'(w_mbp_tgt[63:32]),
			   int'(w_mbp_tgt[95:64]), int'(w_mbp_tgt[127:96]), int'(w_mbp_dir));
`ifdef FE_SHADOW
	     if(!reset)
	       begin
		  shadow_check();
	       end
`endif
	     fe68k_r3(w_vf_used ? 1 : 0, w_vf_fb ? 1 : 0, (r_note[47] && w_nt_rtl) ? 1 : 0, (r_note[47] && !w_nt_rtl) ? 1 : 0);
	     fe68k_fr(int'(w_fr_ht), w_fr_stall ? 1 : 0, w_fr_bad ? 1 : 0, m68k_mode ? int'(retire_frec) : 0);
	     /* M4: with nothing of the model's unhanded, the RTL's history after
	      * this cycle's hand-over is the model's after its last tick */
	     if(!reset && !r_e3_own[0] && r_f4_v &&
		((t_mh_hand.ghr != r_mghr) || (t_mh_hand.ras[t_mh_hand.tos] != r_mras_top) ||
		 (t_mh_hand.n != r_mh_tosn[7:4]) || (t_mh_hand.tos != r_mh_tosn[2:0])))
	       begin
		  $display("FE M4: millicode's history is ghr %x top %x tos %0d n %0d, the model's ghr %x top %x tos %0d n %0d",
			   t_mh_hand.ghr, t_mh_hand.ras[t_mh_hand.tos], t_mh_hand.tos, t_mh_hand.n, r_mghr, r_mras_top,
			   r_mh_tosn[2:0], r_mh_tosn[7:4]);
		  $stop;
	       end
	     /* N1: each handed control uop's bpu index is the counter's, and the
	      * counter after the hand-over is the model's next when it has
	      * nothing unhanded */
	     if(!reset && r_f4_v && (t_bpu_bad || ((r_e3_own[1:0] == 2'd0) && (t_bpu_hand != r_bpu_next))))
	       begin
		  $display("FE N1: the bpu counter is %0d (a lane's index differs: %0d), the model's next %0d",
			   t_bpu_hand, t_bpu_bad, r_bpu_next);
		  $stop;
	       end
	     /* N7d: a restart into a routine resumes at the model's dpc too */
	     if(!reset && r_rs_new && r_rs_mc && (r_dp_ev == 2'd2) && (r_dp_mpc != r_rs_npc))
	       begin
		  $display("FE N7d: a restart into a routine resumes at %x, the model's %x", r_rs_npc, r_dp_mpc);
		  $display("  queue h %0d n %0d: npc %x %x %x %x pc %x %x %x %x", r_rq_h, r_rq_n, r_rq_npc[r_rq_h],
			   r_rq_npc[LG_RQ'(r_rq_h + 1)], r_rq_npc[LG_RQ'(r_rq_h + 2)], r_rq_npc[LG_RQ'(r_rq_h + 3)], r_rq_pc[r_rq_h],
			   r_rq_pc[LG_RQ'(r_rq_h + 1)], r_rq_pc[LG_RQ'(r_rq_h + 2)], r_rq_pc[LG_RQ'(r_rq_h + 3)]);
		  $stop;
	       end
	     /* N2b: the record queue through this cycle's hand-over is the
	      * model's records after its last tick */
	     if(!reset && r_f4_v && (r_e3_own[1:0] == 2'd0) &&
		((t_rq_n != r_mrec_chk[4:0]) || (r_mrec_chk[7:5] != 3'd0) ||
		 ((t_rq_n != 5'd0) && (t_rq_cur[1:0] != r_mrec_chk[9:8]))))
	       begin
		  $display("FE N2b: the record queue holds %0d (newest %b), the model's %0d (%b)", t_rq_n, t_rq_cur[1:0],
			   r_mrec_chk[7:0], r_mrec_chk[9:8]);
		  $stop;
	       end
	     /* M3: the known values through this cycle's hand-over are the
	      * model's after its last tick */
	     if(!reset && r_f4_v && !w_lfe_busy && !w_lf_busy && ($test$plusargs("no_m3") == 0) && ((kf_mask(t_kf_hand) != (r_mxk & KF_SET)) || (((r_mxk & ~KF_SET) == 64'd0) && (k_sum(t_kf_hand) != r_mxv))))
	       begin
		  $display("FE M3: the known registers are %x (sum %x), the model's %x (sum %x)", kf_mask(t_kf_hand),
			   k_sum(t_kf_hand), r_mxk, r_mxv);
		  $stop;
	       end
	     if(!reset && (w_e3_n != 2'd0))
	       begin
		  if(w_take || w_mtake || (r_dp_ev != 2'd0))
		    begin
		       $display("FE E3: plain routine words at %x in a cycle with a 68k take or decode-pc move", r_mcw_a);
		       $stop;
		    end
		  fe68k_h3(int'(r_mcw_a), w_m2_gexit ? -1 : int'(w_mrd_pc), w_m2_gctl ? int'(t_bpu_hand) : 0, w_m2_gctl ? 1 : 0,
			   int'(r_next_tag[31:0]),
			   int'(r_next_tag[63:32]), 2 + int'(w_e3_n));
	       end
	     if(!reset && w_fmtake && (w_h2_take || w_stake || w_ltake || w_etake || w_mtake || w_xtake || w_itake))
	       begin
		  $display("FE LX: two takes of %x: h2 %b s %b l %b e %b m %b x %b i %b", r_gd_pc2, w_h2_take, w_stake, w_ltake, w_etake,
			   w_mtake, w_xtake, w_itake);
		  $stop;
	       end
	     if(!reset && (w_btake || w_rtake || w_ptake || w_wtake))
	       begin
		  fe68k_h3((w_ptake || w_wtake) ? int'(r_mcw_a) : int'(w_sp.pc), 0, 0, 0, int'(r_next_tag[31:0]), int'(r_next_tag[63:32]),
			   w_wtake ? 19 : w_ptake ? 17 : w_rtake ? 16 : 15);
	       end
	     if(!reset && (w_take || w_mtake || w_xtake || w_itake || w_otake || w_ftake || w_fxtake || w_dtake))
	       begin
		  if((r_dp_ev != 2'd0) || r_note[47])
		    begin
		       $display("FE H3: the RTL took %x in a cycle the model moved the decode pc (%0d) or sent a note (%b): take %b%b%b%b m %b x %b i %b e %b",
				r_gd_pc2, r_dp_ev, r_note[47], w_h2_take, w_stake, w_ltake, w_etake, w_mtake, w_xtake, w_itake, w_etake);
		       $stop;
		    end
		  fe68k_h3(int'(r_gd_pc2), int'(n_dpc), w_take ? int'(w_dt_rec.bpu) : 0, (w_take && (w_vf_cls != 3'd0)) ? 1 : 0,
			   int'(r_next_tag[31:0]), int'(r_next_tag[63:32]), w_fxtake ? 14 : w_dtake ? 20 : (w_etake || (w_ltake && w_mahere)) ? 18 : w_otake ? 13 : w_ftake ? 14 : w_atake ? 12 : w_ztake ? 11 : w_itake ? 10 : w_xtake ? 8 : w_ltake ? 7 : w_stake ? 6 : w_take ? 1 :
			   w_utake ? 9 : 2);
		  if(w_stake && ((w_lw_cls != 3'd0) != (w_vf_cls != 3'd0)))
		    begin
		       $display("FE N5: the slow take at %x lowers to class %0d, the verify stage's %0d (opword %x, %0d rows at %0d, %0d lanes %0d %0d %0d %0d)",
				r_gd_pc2, w_lw_cls, w_vf_cls, w_rc_op, w_gd_map.len, w_gd_map.base, w_lw_n, w_lw_op[0], w_lw_op[1],
				w_lw_op[2], w_lw_op[3]);
		       $stop;
		    end
	       end
	     fe68k_dp(int'(n_dpc), int'(t_dp_how));
	     fe68k_gd_rsp(w_gd_v ? 1 : 0, w_gd_known2 ? 1 : 0, w_gd_full ? 1 : 0, int'(w_gd_len), int'(w_gd_route2), int'(w_gd_cls2),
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
	     fe68k_mc_words(r_mcw_v ? 1 : 0, int'(r_mcw_a), int'(w_mcw0[31:0]), int'(w_mcw1[31:0]));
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
		  r_hand_mch[f] <= (fe68k_hand(f, 0, 23) & 1) != 0;
		  r_hand_mrf[f] <= 11'(fe68k_hand(f, 0, 23) >> 1);
		  r_hand_setv[f] <= ((fe68k_hand(f, 0, 23) >> 12) & 1) != 0;
		  r_hand_setn[f] <= ((fe68k_hand(f, 0, 23) >> 13) & 1) != 0;
		  r_hand_npc[f] <= 32'(fe68k_hand(f, 0, 25));
		  r_hand_rte[f] <= ((fe68k_hand(f, 0, 23) >> 14) & 1) != 0;
		  r_hand_exc[f] <= ((fe68k_hand(f, 0, 23) >> 15) & 1) != 0;
		  r_hand_irq[f] <= 3'(fe68k_hand(f, 0, 23) >> 16);
		  r_hand_ers[f] <= 32'(fe68k_hand(f, 0, 26));
		  r_hand_ras[f] <= 32'(fe68k_hand(f, 0, 27));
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
		int ma, ra;
		logic ok, arm, sync;
		ma = fe68k_out(FO_MPC_NEXT);
		/* N8a: the RTL's routine pc against the model's, when the model
		 * decoded nothing itself this tick and owns nothing of the routine */
		arm = (fe68k_out(FO_OWN_MC) & 16) != 0;
		ok = (n_upc_v == (ma != -1)) && (!n_upc_v || ((n_upc == 32'(ma)) && ((n_uarm != 2'd0) == arm) &&
							       (n_mc_frec == 6'(fe68k_out(FO_MC_FREC)))));
		sync = reset || ((fe68k_out(FO_OWN_DEC) & 1) != 0) || ((fe68k_out(FO_OWN_MC) & 15) != 0) ||
		       ((r_e3_own & 6'd15) != 6'd0) || !ok;
		/* (the read's address: the RTL's, the model's only after a tick it decoded in) */
		ra = sync ? ma : n_upc_v ? int'(n_upc) : -1;
		r_e3_own <= sync ? 6'(fe68k_out(FO_OWN_MC)) : {!n_upc_v, n_uarm != 2'd0, 4'(fe68k_out(FO_OWN_MC))};
		if(sync)
		  begin
		     if(!reset && ((fe68k_out(FO_OWN_DEC) & 1) == 0) && ((fe68k_out(FO_OWN_MC) & 15) == 0) && ((r_e3_own & 6'd15) == 6'd0))
		       begin
			  n8a_bad = n8a_bad + 1;
			  begin
			       $display("FE N8a: the routine pc is %b %x arm %0d, the model's %x arm %b (rs %b mtake %b xtake %b e3 %0d gexit %b pred %b tgt %x a %x own %x)",
					n_upc_v, n_upc, n_uarm, ma, arm, n_rs_new, w_mtake, w_xtake, w_e3_n, w_m2_gexit, w_m2_gpred,
					w_m2_gtgt, r_mcw_a, r_e3_own);
			       $display("  frec %x, the model's %x (view blocks %0d, window %0d)", n_mc_frec, fe68k_out(FO_MC_FREC),
					r_al_qn, r_al_n);
			       $stop;
			  end
		       end
		     r_upc_v <= !reset && (ma != -1);
		     r_upc <= 32'(ma);
		     r_uarm <= 2'(fe68k_out(FO_OWN_DEC) >> 1);
		     r_mc_frec <= 6'(fe68k_out(FO_MC_FREC));
		  end
		else
		  begin
		     n8a_ok = n8a_ok + 1;
		     r_upc_v <= n_upc_v;
		     r_upc <= n_upc;
		     r_uarm <= n_uarm;
		     r_mc_frec <= n_mc_frec;
		  end
		r_mcw_v <= !reset && (ra != -1);
		r_mcw_a <= 32'(ra);
		r_mcw0 <= mc_rom[13'(ra >>> 2)];
		r_mcw1 <= mc_rom[13'((ra >>> 2) + 1)];
		/* M1: the lookup out at this edge, and whether it was this pc's */
		begin
		   logic [47:0] mg;
		   mg = {16'(fe68k_out(FO_MGHR_HI)), 32'(fe68k_out(FO_MGHR_LO))};
		   r_mlk_ok <= (ra != -1) && (32'(ra) >> 4 == w_mrd_pc >> 4) && (mg == w_mrd_ghr);
		   r_mghr <= mg;
		   r_mras_top <= 32'(fe68k_out(FO_MRAS_TOP));
		   r_mh_tosn <= 8'(fe68k_out(FO_MH_TOSN));
		   r_mxk <= {32'(fe68k_out(FO_MXK_HI)), 32'(fe68k_out(FO_MXK_LO))};
		   r_mxv <= 32'(fe68k_out(FO_MXV));
		   r_mrec_chk <= 10'(fe68k_out(FO_MREC));
		end
	     end
	     /* M4: the RTL's training command (r_mup_*, from its records) must
	      * be the model's (its retire of the same branch this tick) */
	     begin
		logic [6:0] mc;
		mc = 7'(fe68k_out(FO_MUP_CTL));
		if(!reset && ((mc != ((t_mup_v) ? {BC_IND & {3{t_mup_btb}}, t_mup_btb, took_branch, t_mup_cond, 1'b1} : 7'd0)) ||
			      (mc[1] && ({16'(fe68k_out(FO_MUP_GHR_HI)), 32'(fe68k_out(FO_MUP_GHR_LO))} !=
					 r_mrec_ghr[branch_bpu_idx])) ||
			      (mc[0] && (32'(fe68k_out(FO_MUP_END)) != r_mrec_npc[branch_bpu_idx]))))
		  begin
		     $display("FE M4: the millicode training at bpu %0d is %b end %x ghr %x, the model's %b end %x ghr %x",
			      branch_bpu_idx, t_mup_v ? {BC_IND & {3{t_mup_btb}}, t_mup_btb, took_branch, t_mup_cond, 1'b1} : 7'd0,
			      r_mrec_npc[branch_bpu_idx], r_mrec_ghr[branch_bpu_idx], mc, 32'(fe68k_out(FO_MUP_END)),
			      {16'(fe68k_out(FO_MUP_GHR_HI)), 32'(fe68k_out(FO_MUP_GHR_LO))});
		     $stop;
		  end
	     end
	     /* N1: the acknowledges are the RTL's (the model's must agree) */
	     if(!reset && m68k_mode && (((fe68k_out(FO_RESTART_ACK) != 0) != n_rs_new) ||
					((fe68k_out(FO_INV_ACK) != 0) != n_inv_ack)))
	       begin
		  $display("FE N1: restart ack %0d inv ack %0d, the model's %0d %0d", n_rs_new, n_inv_ack,
			   fe68k_out(FO_RESTART_ACK), fe68k_out(FO_INV_ACK));
		  $stop;
	       end
	     /* N8b: the acknowledge is the RTL's (the model's must agree); the
	      * hold, the model's after a tick it decoded in */
	     if(!reset && (((fe68k_out(FO_IRQ_ACK) != 0) != n_irq_ack) ||
			   (n_irq_ack && (3'(fe68k_out(FO_IRQ_ACK_LEVEL)) != n_irq_ack_level))))
	       begin
		  $display("FE N8b: the interrupt acknowledge is %b level %0d, the model's %0d level %0d", n_irq_ack,
			   n_irq_ack_level, fe68k_out(FO_IRQ_ACK), fe68k_out(FO_IRQ_ACK_LEVEL));
		  $stop;
	       end
`ifdef N8E_MODEL
	     /* (A/B: the model's walk) */
	     r_iwalk_req <= fe68k_out(FO_IWALK_REQ) != 0;
	     r_iwalk_va <= fe68k_out(FO_IWALK_VA);
	     r_iwalk_sup <= fe68k_out(FO_IWALK_SUP) != 0;
	     r_if_valid <= fe68k_out(FO_IF_VALID) != 0;
	     r_if_va <= fe68k_out(FO_IF_VA);
	     r_if_pa <= fe68k_out(FO_IF_PA);
`endif
	     r_irq_ack <= !reset && n_irq_ack;
	     r_irq_ack_level <= n_irq_ack_level;
	     if(!reset && ((fe68k_out(FO_OWN_DEC) & 1) == 0) && (((fe68k_out(FO_OWN_DEC) & 16) != 0) != n_irq_hold))
	       begin
		  $display("FE N8b: the interrupt hold is %b, the model's %b", n_irq_hold, (fe68k_out(FO_OWN_DEC) & 16) != 0);
		  $stop;
	       end
	     r_irq_hold <= !reset && ((fe68k_out(FO_OWN_DEC) & 16) != 0);
	     if(!reset && w_ashere && !r_as_acc && !w_ztake && ($test$plusargs("n8c_dbg") != 0))
	       begin
		  $display("N8C DBG pc %x op %x v %b k2 %b full %b own %x aln %0d fe %b occ %0d hn %0d rs %b lf %b ip %b",
			   r_gd_pc2, w_rc_op, w_gd_v, w_gd_known2, w_gd_full, r_h2_own, r_al_n, r_al_fault_end, w_occ_free,
			   r_hand_n, w_h2_rs, w_lf_busy, w_ipend);
	       end
	     if(!reset && (iwalk_ack || iwalk_rsp_valid || r_if_valid) && ($test$plusargs("n8e_walk") != 0))
	       begin
		  $display("N8E WALK cyc ack %b rsp %b flt %b va %x sup %b drop %b fill %b %x", iwalk_ack, iwalk_rsp_valid, iwalk_rsp_fault,
			   r_iwalk_va, r_iwalk_sup, r_iw_drop, r_if_valid, r_if_va);
	       end
	     if(!reset && (n_rs_new || w_ptake) && ($test$plusargs("n8h_dbg") != 0))
	       begin
		  $display("N8H RS rs %b mc %b pc %x h %0d n %0d hpre %0d rqn %0d ptake %b fixo %b%b%b%b", n_rs_new, restart_mc, restart_pc,
			   r_rq_h, r_rq_n, n_rq_h_pre, n_rq_n, w_ptake, r_rq_fixo[0], r_rq_fixo[1], r_rq_fixo[2], r_rq_fixo[3]);
	       end
	     if(!reset && (w_lfe_start || (w_lfe_go != 2'd0) || (n_rs_new && w_lfe_busy)) && ($test$plusargs("n8i_dbg") != 0))
	       begin
		  $display("N8I DBG start %b (lf %b e %b w %b ma %b n %0d pc %x) go %0d np %0d fail %b flush %b kf %x",
			   w_lfe_start, w_lf_rdy, w_etake, w_wtake, w_es_ma, w_es_n, w_es_pc, w_lfe_go, w_lfe_np, w_lfe_fail,
			   n_rs_new && w_lfe_busy, kf_mask(t_kf_take));
	       end
	     if(!reset && r_mcw_v && (w_mcw0[35:34] == 2'b11) && ($test$plusargs("n8h_dbg") != 0))
	       begin
		  $display("N8H DBG a %x own %x hn %0d occ %0d rqn %0d cur %b fixo %b ppend %b ptake %b e3 %0d fstop %b",
			   r_mcw_a, r_e3_own, r_hand_n, w_occ_free, t_rq_n, t_rq_cur, t_rq_curfixo, t_ppend, w_ptake, w_e3_n, r_fstop);
	       end
	     if(!reset && r_al_fault_end && ($test$plusargs("n8l_dbg") != 0))
	       begin
		  $display("N8L DBG pc %x op %x gdv %b len %0d blen %0d mcx %0d fp %0d need %0d aln %0d r2 %0d inc %b xdef %b dvec %0d own %x occ %0d hn %0d rs %b cand %b",
			   r_gd_pc2, w_rc_op, w_gd_v, w_gd_len, w_gd_blen, w_mcx, fp_len(w_rc_op, r_al_win[159:144]), w_fxneed, r_al_n,
			   w_gd_route2, w_gd_inc, w_lw_xdef, dvec_rom[w_rc_op], r_h2_own, w_occ_free, r_hand_n, w_h2_rs, w_fxcand);
	       end
	     if(!reset && r_al_taken_end && !(w_take || w_mtake || w_xtake || w_itake) && ($test$plusargs("n8g_dbg") != 0))
	       begin
		  $display("N8G DBG pc %x op %x gdv %b k2 %b full %b len %0d aln %0d ec %b own %x hn %0d rs %b lf %b ip %b drop %b k %0d",
			   r_gd_pc2, w_rc_op, w_gd_v, w_gd_known2, w_gd_full, w_gd_len, r_al_n, w_ecand, r_h2_own, r_hand_n, w_h2_rs,
			   w_lf_busy, w_ipend, w_drop, w_drop_k);
	       end
	     if(!reset && w_f4_st[7] && ($test$plusargs("n8e_dbg") != 0))
	       begin
		  $display("N8E DBG line %x fpc %x sup %b/%b rs %b inv %b fl %b req %b busy %b run %b upc %b own %x qn %0d ifl %b %x lf %b %x age %0d gdv %b len %0d aln %0d ec %b tk %b%b%b%b pc %x op %x",
			   w_f4_st_line, w_f4_fpc, w_f4_st_sup, be_gsr_s, n_rs_new, n_inv_ack, w_f4_flush, r_iwalk_req, r_iw_busy,
			   r_running, r_upc_v, r_h2_own, w_f4_qn, r_ifl_v, r_ifl_vpn, r_lf_v, r_lf_vpn, r_lf_age, w_gd_v, w_gd_len, r_al_n,
			   w_ecand, w_take, w_mtake, w_xtake, w_itake, r_gd_pc2, w_rc_op);
	       end
	     if(r_need_rst && n_rs_new)
	       begin
		  r_rst_info <= 32'(fe68k_reset_info());
	       end
	     /* N8c: the assist's state is the RTL's (the model's after a tick it decoded in) */
	     if(!reset && ((fe68k_out(FO_OWN_DEC) & 1) == 0) &&
		((((fe68k_out(FO_OWN_DEC) & 32) != 0) != n_as) || (n_as && (((fe68k_out(FO_OWN_DEC) & 64) != 0) != n_as_armed))))
	       begin
		  $display("FE N8c: the assist is %b armed %b at %x, the model's %b armed %b", n_as, n_as_armed, n_as_pc,
			   (fe68k_out(FO_OWN_DEC) & 32) != 0, (fe68k_out(FO_OWN_DEC) & 64) != 0);
		  $stop;
	       end
	     /* N8i: the MA state is the RTL's (the model's after a tick it decoded in) */
	     if(!reset && ((fe68k_out(FO_OWN_DEC) & 1) == 0) &&
		((((fe68k_out(FO_OWN_DEC) & 128) != 0) != n_mis_mode) || (((fe68k_out(FO_OWN_DEC) & 256) != 0) != n_mis_pend) ||
		 (n_mis_mode && (((fe68k_out(FO_OWN_DEC) & 512) != 0) != n_mis_first))))
	       begin
		  $display("FE N8i: the MA state is mode %b pending %b first %b, the model's %0d", n_mis_mode, n_mis_pend, n_mis_first,
			   (fe68k_out(FO_OWN_DEC) >> 7) & 7);
		  $stop;
	       end
	     r_mis_mode <= !reset && (((fe68k_out(FO_OWN_DEC) & 1) != 0) ? ((fe68k_out(FO_OWN_DEC) & 128) != 0) : n_mis_mode);
	     r_mis_pend <= !reset && (((fe68k_out(FO_OWN_DEC) & 1) != 0) ? ((fe68k_out(FO_OWN_DEC) & 256) != 0) : n_mis_pend);
	     r_mis_first <= !reset && (((fe68k_out(FO_OWN_DEC) & 1) != 0) ? ((fe68k_out(FO_OWN_DEC) & 512) != 0) : n_mis_first);
	     r_as <= !reset && (((fe68k_out(FO_OWN_DEC) & 1) != 0) ? ((fe68k_out(FO_OWN_DEC) & 32) != 0) : n_as);
	     r_as_armed <= !reset && (((fe68k_out(FO_OWN_DEC) & 1) != 0) ? ((fe68k_out(FO_OWN_DEC) & 64) != 0) : n_as_armed);
	     /* R2b: bp68k trains from the fetch records (trn68k), not the
	      * model's command (FO_UP_*: the model's shadow tables still train
	      * from it, so any difference shows as a BTB / TAGE / ITP mismatch) */
	     begin
		bit [1023:0] f4c;
		logic [255:0] h;
		fe68k_f4_cmds(f4c);
		/* N8d: the header is the RTL's (the walk fault and stopped still the
		 * model's; a model PLA record's history op too) */
		h = '0;
		h[1] = n_inv_ack;
		h[2] = n_f4_rs;
		h[3] = n_f4_rs_push;
		h[4] = r_running || n_rs_new;
		h[5] = f4c[5];
		h[7:6] = {n_ifl_s, n_ifl_v};
		h[8] = n_f4_rh_unk ? f4c[8] : n_f4_rh;
		h[9] = n_f4_rh_unk ? f4c[9] : (n_f4_rh && (n_f4_rh_op == 2'd1) && n_f4_rh_took);
		h[11:10] = n_f4_rh_unk ? f4c[11:10] : n_f4_rh ? n_f4_rh_op : 2'd0;
		h[95:64] = n_f4_rs ? n_f4_rs_pc : 32'd0;
		h[127:96] = n_f4_rs_pv;
		h[159:128] = {12'd0, n_ifl_vpn};
		h[191:160] = n_f4_rh_unk ? f4c[191:160] : (n_f4_rh && (n_f4_rh_op == 2'd2)) ? n_f4_rh_val : 32'd0;
		if(!reset && ((fe68k_out(FO_IF_VALID) != 0) != n_if_valid || (n_if_valid && ((32'(fe68k_out(FO_IF_VA)) != n_if_va) ||
											  (32'(fe68k_out(FO_IF_PA)) != n_if_pa)))))
		  begin
		     $display("FE N8e: the ITLB fill is %b %x %x, the model's %0d %x %x", n_if_valid, n_if_va, n_if_pa,
			      fe68k_out(FO_IF_VALID), fe68k_out(FO_IF_VA), fe68k_out(FO_IF_PA));
		     $stop;
		  end
		if(!reset && ((h[11:1] != f4c[11:1]) || (h[6] && (h[159:128] != f4c[159:128])) || (h[2] && (h[95:64] != f4c[95:64])) || (h[3] && (h[127:96] != f4c[127:96])) ||
			      (h[8] && (h[11:10] == 2'd2) && (h[191:160] != f4c[191:160]))))
		  begin
		     $display("FE N8d: the fetch header is flags %x rs %x pv %x rh %x, the model's %x %x %x %x (rh unk %b bpu %0d mc %b)",
			      h[11:0], h[95:64], h[127:96], h[191:160], f4c[11:0], f4c[95:64], f4c[127:96], f4c[191:160],
			      n_f4_rh_unk, branch_bpu_idx, branch_mc);
		     $stop;
		  end
		/* (where a restart into a routine resumes: the model's, checked at its use) */
		if(!reset && r_f4_v && n_rs_new && restart_mc && (r_f4_cmd[223:192] != w_mc_pc))
		  begin
		     $display("FE N8d: a restart into a routine resumes fetch at %x, the model's %x", w_mc_pc, r_f4_cmd[223:192]);
		     $stop;
		  end
		r_f4_cmd <= f4c;
		r_f4h <= h;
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
	     r_irq_ack <= 1'b0;
	     r_irq_hold <= 1'b0;
	     r_as <= 1'b0;
	     r_as_armed <= 1'b0;
	     r_mis_mode <= 1'b0;
	     r_mis_pend <= 1'b0;
	     r_mis_first <= 1'b0;
	     r_irq_ack_level <= 3'd0;
	     r_f4_v <= 1'b0;
	     r_gd_pc_v <= 1'b0;
	     r_dp_ev <= 2'd0;
	     r_h2_own <= 7'h08;
	     r_mcw_v <= 1'b0;
	     r_mlk_ok <= 1'b0;
	     r_e3_own <= 6'h20;
	     r_note <= 64'd0;
	  end
	/* FETCH-L2: the L2's L1I drops reach the model's L1I */
	if(m68k_mode & !reset & l2_drop_req)
	  begin
	     fe68k_l2_drop();
	  end
`ifndef ENABLE_FOLD
	/* (the RTL has no folding: machine.vh ENABLE_FOLD; top.cc --no-fold 0 asks
	 * the model for it) */
	if(!reset && m68k_mode && ((w_lv[0] && w_s[0].fl.bwb) || (w_lv[1] && w_s[1].fl.bwb)))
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
   /* Synthesis (no C++ model; FE68K.md "N8j"): the front end is the RTL's.
    * The model's former outputs: no pieces of its own (r_hand_*), no fetch
    * commands or notes of its own, no decode-pc events; the ownership bits
    * from the RTL's state (in a routine, the switch latency, stopped or not
    * yet running); the decode pc valid when running outside a routine */
   always_ff@(posedge clk)
     begin
	r_hand_n <= 2'd0;
	for(int f = 0; f < 2; f++)
	  begin
	     r_hand_len[f] <= 3'd0;
	     r_hand_clen[f] <= 3'd0;
	     r_hand_pla[f] <= 1'b0;
	     r_hand_sys[f] <= 1'b0;
	     r_hand_mch[f] <= 1'b0;
	     r_hand_mrf[f] <= '0;
	     r_hand_setv[f] <= 1'b0;
	     r_hand_setn[f] <= 1'b0;
	     r_hand_npc[f] <= 32'd0;
	     r_hand_rte[f] <= 1'b0;
	     r_hand_exc[f] <= 1'b0;
	     r_hand_irq[f] <= 3'd0;
	     r_hand_ers[f] <= 32'd0;
	     r_hand_ras[f] <= 32'd0;
	     r_hand_rec[f] <= '0;
	  end
	r_bpu_next <= '0;
	r_next_tag <= 64'd0;   /* (pipetrace tags: simulation's) */
	r_note <= 64'd0;
	r_dp_ev <= 2'd0;
	r_dp_mpc <= 32'd0;
	r_gd_pc_v <= !reset && m68k_mode && (r_running || n_rs_new) && !n_upc_v;
	r_gd_pc <= n_dpc;
	r_h2_own <= {3'd0, !(r_running || n_rs_new) || r_fstop, m68k_mode && n_upc_v, 2'd0};
	r_irq_ack <= !reset && m68k_mode && n_irq_ack;
	r_irq_ack_level <= n_irq_ack_level;
	r_irq_hold <= !reset && m68k_mode && n_irq_hold;
`ifdef PLA_ONLY
	r_as <= 1'b0;
`else
	r_as <= !reset && m68k_mode && n_as;
`endif
	r_as_armed <= !reset && m68k_mode && n_as_armed;
`ifdef PLA_ONLY
	r_mis_mode <= 1'b0;
`else
	r_mis_mode <= !reset && m68k_mode && n_mis_mode;
`endif
	r_mis_pend <= !reset && m68k_mode && n_mis_pend;
	r_mis_first <= !reset && m68k_mode && n_mis_first;
`ifdef VERILATOR
	/* (W0: a checkpoint restore's SR and STOP state, which top.cc sets;
	 * the hardware's reset is 2700) */
	r_rst_info <= 32'(fe68k_reset_info());
`else
	r_rst_info <= 32'h2700;
`endif
	/* N8d: the fetch commands: the RTL's header, no model commands */
	r_f4_v <= !reset;
	r_f4_cmd <= '0;
	r_f4h <= {32'd0, 32'd0, (n_f4_rh && (n_f4_rh_op == 2'd2)) ? n_f4_rh_val : 32'd0, 12'd0, n_ifl_vpn, n_f4_rs_pv, n_f4_rs ? n_f4_rs_pc : 32'd0, 32'd0,
		  20'd0, n_f4_rh ? n_f4_rh_op : 2'd0, n_f4_rh && (n_f4_rh_op == 2'd1) && n_f4_rh_took, n_f4_rh, n_ifl_s, n_ifl_v, 1'b0,
		  r_running || n_rs_new, n_f4_rs_push, n_f4_rs, n_inv_ack, 1'b0};
	r_upc_v <= !reset && m68k_mode && n_upc_v;
	r_upc <= n_upc;
	r_uarm <= n_uarm;
	r_mc_frec <= n_mc_frec;
	/* N8a: the routine's read at the RTL's routine pc */
`ifdef PLA_ONLY
	r_mcw_v <= 1'b0;
`else
	r_mcw_v <= !reset && m68k_mode && n_upc_v;
`endif
	r_mcw_a <= n_upc;
	r_mce <= mc_rom_e[12'(n_upc[14:3]) + {11'd0, n_upc[2]}];
	r_mco <= mc_rom_o[n_upc[14:3]];
	r_msel <= n_upc[2];
	r_e3_own <= {!(m68k_mode && n_upc_v), n_uarm != 2'd0, 1'b0, !(r_running || n_rs_new) || r_fstop, 2'd0};
     end
`endif

`ifdef VERILATOR
`ifndef FE_MODEL
   /* W0: the interrupt acknowledge, to the checker (top.cc): the gexit of an
    * interrupt routine retiring this cycle (the branch port and the retire
    * outputs are registered at the same edge), so the reference takes the
    * interrupt at that boundary.  (With the model, its uop record says so:
    * fe68k::uop_irq) */
   import "DPI-C" function void fe68k_w0_irq(input int ack, input int level, input int pc);
   always_comb
     fe68k_w0_irq(n_irq_ack ? 1 : 0, int'(n_irq_ack_level), int'(branch_pc[31:0]));
`endif
`endif
`ifdef VERILATOR
`ifndef FE_MODEL
   /* W0: the RTL-only view's decode trace (+w0_dbg): the decode pc, the
    * general decoder's answer and every take, each cycle a window is up */
   always_ff@(posedge clk)
     begin
	if(m68k_mode && !reset && ($test$plusargs("w0_dbg") != 0) && (w_gd_v || r_mcw_v || (r_h2_own != 7'd0)))
	  begin
	     $display("[W0] %0d pc %x v %b op %x known %b route %0d pla %b len %0d al_n %0d own %x mcw %b upc %x | h2 %b s %b l %b e %b m %b p %b w %b e1 %b u %b x %b i %b o %b f %b d %b a %b dx %b | lfb %b lfeb %b ip %b as %b mah %b hn %0d free %0d",
		      $time, r_gd_pc2, w_gd_v, w_rc_op, w_gd_known, w_gd_route, w_gd_pla, w_gd_len, r_al_n, r_h2_own, r_mcw_v, r_upc,
		      w_h2_take, w_stake, w_ltake, w_etake, w_mtake, w_ptake, w_wtake, w_e1take, w_utake, w_xtake, w_itake,
		      w_otake, w_ftake, w_dtake, w_atake, w_dxtake, w_lf_busy, w_lfe_busy, w_ipend, w_ashere, w_mahere,
		      w_dhand_n, w_seq_free);
	     $display("[W0x] xsel %b xfull %b xdef %b lok %b ok %b inc %b known2 %b route2 %0d | wk cand %b start %b busy %b done %b here %b lok %b pc %x n %0d",
		      w_lw_xsel, w_lw_xfull, w_lw_xdef, w_lw_lok, w_lw_ok, w_gd_inc, w_gd_known2, w_gd_route2,
		      w_wk_cand, w_wk_start, w_wk_busy, w_wk_done, w_wk_here, w_wk_lok, w_wk_pc, w_wk_n);
	  end
     end
`endif
`endif
endmodule // fe

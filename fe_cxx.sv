`include "machine.vh"
`include "rob.vh"
`include "uop.vh"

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
 * Lane protocol to the core as fe_uisa's: lane 1 only with lane 0; the core's
 * dq_ack0 / dq_ack1 are this cycle's.  The model learns which field lanes
 * were taken (ack0 / ack1) at the edge.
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
	      mc_crack,
	      /* front end -> back end (core) */
	      fe_uop0,
	      fe_uop0_valid,
	      fe_uop1,
	      fe_uop1_valid,
	      fe_uop_pair,
	      fe_exc_pending,
	      /* back end (core) -> front end */
	      be_dq_ack0,
	      be_dq_ack1,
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
	      be_exc_nf,
	      be_exc_pc,
	      be_exc_acc,
	      be_exc_upc,
	      be_exc_mis,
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
	      ifill_rsp_valid,
	      ifill_rsp_data,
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
	      /* the restart handshake (the l1i's in uisa mode) */
	      restart_pc,
	      restart_mc,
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
   /* B0, test-only (top.cc --crack 2 / 4 with --m68k): crack millicode words'
    * guest loads / stores into two uops (uop.vh CRACK_LD / CRACK_ST), so a
    * routine's access through a noncachable page is a flow (GFAULT_FLOW, the
    * serialized re-run at a millicode pc).  The ROM has no multi-uop guest
    * access otherwise.  68k (PLA) uops are never cracked */
   input logic [5:0] mc_crack;

   output uop_t	      fe_uop0;
   output logic	      fe_uop0_valid;
   output uop_t	      fe_uop1;
   output logic	      fe_uop1_valid;
   output logic	      fe_uop_pair;
   output logic	      fe_exc_pending;

   input logic	      be_dq_ack0;
   input logic	      be_dq_ack1;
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
   input logic	      be_exc_nf;
   input logic [`M_WIDTH-1:0] be_exc_pc;
   input logic [1:0]  be_exc_acc;   /* W5: [0] an access fault (enter vector 2), [1] in millicode */
   input logic [`M_WIDTH-1:0] be_exc_upc;   /* W5: the faulting uop's pc (its millicode address if [1]) */
   /* MA: a misaligned access's serialized re-run at be_exc_pc (a millicode pc
    * if be_exc_acc[1]): exc_req 4 (5 in millicode) to the model, which
    * splits the re-run's accesses into byte pieces */
   input logic 	      be_exc_mis;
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
   input logic 	      ifill_rsp_valid;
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

   input logic [`M_WIDTH-1:0] restart_pc;
   input logic	      restart_mc;   /* restart_pc is a millicode-ROM address (decision 5) */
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
`endif

   /* the fetch queue: requests the model made, oldest first, the head's in
    * flight at the L2 when r_ifq_busy (more than FETCH_OUTSTANDING can be
    * queued: fills of a redirected stream stay until answered) */
   localparam IFQ = 16;
   /* fe68k_out indices: lane l's field k is 16 * l + k; then the rest */
   localparam FO_VALID = 0, FO_OP = 1, FO_RD = 2, FO_RS1 = 3, FO_RS2 = 4, FO_IMM = 5,
     FO_PC = 6, FO_NPC = 7, FO_EOI = 8, FO_PRED = 9, FO_PTGT = 10, FO_BPU = 11, FO_MC = 12, FO_END = 13, FO_TAG = 14,
     FO_BWB = 15;
   localparam FO_PAIR = 32, FO_RESTART_ACK = 33, FO_REQ_VALID = 34, FO_REQ_TAG = 35, FO_REQ_ADDR = 36,
     FO_IRQ_ACK = 37, FO_IRQ_ACK_LEVEL = 38, FO_INV_ACK = 39, FO_IWALK_REQ = 40, FO_IWALK_VA = 41, FO_IWALK_SUP = 42;

   /* the model's registered outputs: two field lanes */
   logic       r_l_valid[2];
   uisa_op_t   r_l_op[2];
   logic [5:0] r_l_rd[2], r_l_rs1[2], r_l_rs2[2];
   logic [31:0] r_l_imm[2], r_l_pc[2], r_l_npc[2], r_l_ptgt[2];
   logic       r_l_eoi[2], r_l_pred[2];
   logic       r_l_mc[2], r_l_end[2];   /* uop.vh mc, insn_end */
   /* S7: the lane's base update (uop.vh bdst): a plain load / store that also
    * writes rs1 + sext(binc) to rs1 (FO_BWB: bit 16 valid, [15:0] binc) */
   logic       r_l_bwb[2];
   logic [15:0] r_l_binc[2];
   /* MA: a byte piece of a split misaligned access (uop.vh mis; FO_BWB bits
    * 20:17) */
   logic [3:0] 	r_l_mis[2];
   /* W6: the lane is a fetch-fault uop (FO_BWB bit 21), its FC's S (bit 22) */
   logic 	r_l_ifault[2];
   logic 	r_l_isup[2];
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
   /* the pipetrace tag (fe68k.cc fuop.tag), as the uop's raw_insn: a
    * Verilator-only debug word with no hardware counterpart, which the core
    * keeps per ROB entry and top.cc reads back at retire to print the uop
    * (the checker reads raw_insn only in uisa mode) */
   logic [31:0] r_l_tag[2];
   logic [`LG_BPU_TBL_SZ-1:0] r_l_bpu[2];
   logic       r_pair;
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
   logic [1:0] r_inv_op;
   logic [31:0] r_inv_addr;
   logic       r_req_valid;
   logic [3:0] r_req_tag;
   logic [31:0] r_req_addr;

   logic [3:0] r_ifq_tag[IFQ];
   logic [31:0] r_ifq_addr[IFQ];
   logic [4:0] r_ifq_n;
   logic       r_ifq_busy, r_ifq_issue;
   /* the answer, to the model at its next tick */
   logic       r_rsp_valid;
   logic [3:0] r_rsp_tag;
   logic [31:0] r_rsp_addr;
   logic [31:0] r_rsp_w[4];
   /* the fetch queue's next state: an answer pops the head (it goes to the
    * model at the next tick), the model's new request goes on the tail, and
    * the head is offered to the L2 (a one-cycle pulse) when none is out */
   logic [3:0] n_ifq_tag[IFQ];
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
	     n_ifq_addr[i] = r_ifq_addr[i];
	  end
	if(t_ifq_pop)
	  begin
	     for(int i = 0; i < IFQ - 1; i++)
	       begin
		  n_ifq_tag[i] = r_ifq_tag[i + 1];
		  n_ifq_addr[i] = r_ifq_addr[i + 1];
	       end
	     n_ifq_n = r_ifq_n - 5'd1;
	  end
	if(m68k_mode & r_req_valid)
	  begin
	     if(n_ifq_n == 5'(IFQ))
	       begin
		  t_ifq_over = 1'b1;
	       end
	     else
	       begin
		  n_ifq_tag[n_ifq_n[3:0]] = r_req_tag;
		  n_ifq_addr[n_ifq_n[3:0]] = r_req_addr;
		  n_ifq_n = n_ifq_n + 5'd1;
	       end
	  end
	n_ifq_busy = (r_ifq_busy & !t_ifq_pop) | r_ifq_issue;
	n_ifq_issue = m68k_mode & !n_ifq_busy & (n_ifq_n != 5'd0);
     end
   assign ifill_req_valid = r_ifq_issue;
   assign ifill_req_addr = `PA_WIDTH'({r_ifq_addr[0][31:4], 4'd0});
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

   /* a uop from decoded fields: the op's attributes (uisa_attrs) and the fields */
   function automatic uisa_dec_t fields_dec(input uisa_op_t op, input logic [5:0] rd,
					    input logic [5:0] rs1, input logic [5:0] rs2,
					    input logic [31:0] imm);
      uisa_dec_t d;
      begin
	 d = uisa_attrs(op);
	 d.rd = rd;
	 d.rs1 = rs1;
	 d.rs2 = rs2;
	 d.imm = imm;
	 d.tie_violation = d.tied & (rs1 != rd);
	 fields_dec = d;
      end
   endfunction

   uisa_dec_t t_dec0, t_dec1;
   always_comb
     begin
	t_dec0 = fields_dec(r_l_op[0], r_l_rd[0], r_l_rs1[0], r_l_rs2[0], r_l_imm[0]);
	t_dec1 = fields_dec(r_l_op[1], r_l_rd[1], r_l_rs1[1], r_l_rs2[1], r_l_imm[1]);
     end

   /* an external cache flush (core.sv ext_flush_req, test-only: top.cc
    * --xflush-every): as fe_uisa, the next instruction is replaced by the flush
    * op, at an instruction boundary only (r_sof); it restarts at that
    * instruction's pc, so the model keeps the instruction (no ack) */
   wire w_xflush0 = be_xflush_req & r_sof;

   /* rdg/wrg (uisa_uop.sv) in millicode, as fe_uisa: the U_GIDX first pass
    * retires with the guest register index (be_gidx_valid; its pc is a
    * millicode address) and the core restarts at it (a serializing replay,
    * restart_mc set).  Decode holds while it is at the ROB head (be_dec_hold),
    * so the index is latched here before the replay is offered; the first
    * millicode uop offered at that pc takes it, and the lane's ack clears it.
    * Only millicode has rdg/wrg, so the match includes the lane's mc (68k and
    * millicode addresses overlap). */
   logic r_gidx_valid;
   logic [4:0] r_gidx;
   logic [`M_WIDTH-1:0] r_gidx_pc;
   wire w_gidx_0 = r_gidx_valid & r_l_mc[0] & (r_l_pc[0] == r_gidx_pc);
   wire w_gidx_1 = r_gidx_valid & r_l_mc[1] & (r_l_pc[1] == r_gidx_pc);

   /* the millicode return stack depth at decode (uisa_uop.sv: call / ret name
    * the renamed arch registers 50 + csp), as fe_uisa's r_dec_csp: the depth
    * after every core uop the decode queue takes, reloaded from the retired
    * depth (be_arch_csp) whenever the queue is cleared (every restart / flush).
    * Core lane 1 decodes with lane 0's depth after it. */
   logic [2:0] r_dec_csp;
   function automatic logic [2:0] csp_delta(input opcode_t op, input br_type_t bt);
      begin
	 csp_delta = ((op == U_BR) && (bt == BT_CALL)) ? 3'd1 :
		     ((op == U_BR) && (bt == BT_RET)) ? 3'd7 : 3'd0;
      end
   endfunction

   uop_t t_c0_uop, t_c0_wb, t_c0_c, t_c1_uop, t_c1_wb, t_c1_c;
   wire [2:0] w_dec_csp1 = r_dec_csp + csp_delta(t_c0_uop.op, t_c0_uop.br_type);
   uisa_uop #(.GUEST_JR(1)) c0 (.xflush(w_xflush0), .xflush_op(be_xflush_op), .iacc_exc(r_l_ifault[0]), .iacc_mmu(ifault_mmu(r_l_isup[0])),
		.gidx_valid(w_gidx_0), .gidx(r_gidx), .dec(t_dec0), .raw_insn(r_l_tag[0]),
		.pc(r_l_pc[0]), .npc(r_l_npc[0]), .pred(r_l_pred[0]), .pred_target(r_l_ptgt[0]),
		.bpu_idx(r_l_bpu[0]), .fold(!no_fold), .bwb(r_l_bwb[0]), .binc(r_l_binc[0]), .csp(r_dec_csp), .crack(r_l_mc[0] ? mc_crack : 6'd0),
`ifdef ENABLE_CYCLE_ACCOUNTING
		.fetch_cycle(64'd0),
`endif
		.uop(t_c0_uop), .uop_wb(t_c0_wb), .uop_c(t_c0_c));
   uisa_uop #(.GUEST_JR(1)) c1 (.xflush(1'b0), .xflush_op(be_xflush_op), .iacc_exc(r_l_ifault[1]), .iacc_mmu(ifault_mmu(r_l_isup[1])),
		.gidx_valid(w_gidx_1), .gidx(r_gidx), .dec(t_dec1), .raw_insn(r_l_tag[1]),
		.pc(r_l_pc[1]), .npc(r_l_npc[1]), .pred(r_l_pred[1]), .pred_target(r_l_ptgt[1]),
		.bpu_idx(r_l_bpu[1]), .fold(!no_fold), .bwb(r_l_bwb[1]), .binc(r_l_binc[1]), .csp(w_dec_csp1), .crack(r_l_mc[1] ? mc_crack : 6'd0),
`ifdef ENABLE_CYCLE_ACCOUNTING
		.fetch_cycle(64'd0),
`endif
		.uop(t_c1_uop), .uop_wb(t_c1_wb), .uop_c(t_c1_c));

   /* a writeback store: two core uops (uisa_uop leaves the first's eoi clear) */
   wire w_wb0 = !t_c0_uop.eoi;
   wire w_wb1 = !t_c1_uop.eoi;
   wire w_dec_ok = m68k_mode & be_dec_active & !be_dec_hold;
   /* which field lanes the core lanes carry this cycle */
   logic t_lane1_offered;

   /* the flow bits (uop.vh in_flow, flow_nf) of a core uop: first = it begins
    * its ICQ instruction, last = it ends it (eoi).  No flow is serialized.
    * mc / iend: uop.vh mc and insn_end (the 68k instruction ends here) */
   function automatic uop_t set_flow(input uop_t u, input logic first, input logic last,
				     input logic mc, input logic iend);
      uop_t x;
      begin
	 x = u;
	 x.eoi = last;
	 x.in_flow = !(first & last);
	 x.flow_nf = !first;
	 x.mc = mc;
	 x.insn_end = iend;
	 set_flow = x;
      end
   endfunction

   always_comb
     begin
	fe_uop0 = t_c0_uop;
	fe_uop1 = t_c1_uop;
	fe_uop0_valid = 1'b0;
	fe_uop1_valid = 1'b0;
	fe_uop_pair = 1'b0;
	t_lane1_offered = 1'b0;
	if(w_dec_ok && r_l_valid[0])
	  begin
	     fe_uop0_valid = 1'b1;
	     if(w_xflush0)
	       begin
		  /* the flush op alone (uisa_uop: eoi set).  It restarts at its own
		   * pc, in its uop's space (mc), and never ends a 68k instruction */
		  fe_uop0 = set_flow(t_c0_uop, 1'b1, 1'b1, r_l_mc[0], 1'b0);
		  fe_uop0.mis = 4'd0;
	       end
	     else if(w_wb0)
	       begin
		  /* the store, then the base update (the 68k instruction's eoi) */
		  fe_uop0 = set_flow(t_c0_uop, r_sof, 1'b0, r_l_mc[0], 1'b0);
		  fe_uop1 = set_flow(t_c0_wb, 1'b0, r_l_eoi[0], r_l_mc[0], r_l_end[0]);
		  /* (MA: a cracked piece -- --crack's millicode split -- carries
		   * its mis on both core uops; only the access can fault) */
		  fe_uop0.mis = r_l_mis[0];
		  fe_uop1.mis = r_l_mis[0];
		  fe_uop1_valid = 1'b1;
		  fe_uop_pair = 1'b1;
	       end
	     else
	       begin
		  fe_uop0 = set_flow(t_c0_uop, r_sof, r_l_eoi[0], r_l_mc[0], r_l_end[0]);
		  fe_uop1 = set_flow(t_c1_uop, r_l_eoi[0], r_l_eoi[1], r_l_mc[1], r_l_end[1]);
		  fe_uop0.mis = r_l_mis[0];
		  fe_uop1.mis = r_l_mis[1];
		  t_lane1_offered = r_l_valid[1] & !w_wb1;
		  fe_uop1_valid = t_lane1_offered;
		  fe_uop_pair = t_lane1_offered & r_pair;
	       end
	  end
     end

   /* the field lanes the queue took */
   wire w_ack0 = fe_uop0_valid & be_dq_ack0 & !be_dq_clear & !w_xflush0;
   wire w_ack1 = t_lane1_offered & be_dq_ack1 & !be_dq_clear;

   always_comb
     begin
	n_sof = r_sof;
	if(be_dq_clear)
	  begin
	     n_sof = 1'b1;
	  end
	else if(fe_uop1_valid & be_dq_ack1)
	  begin
	     n_sof = fe_uop1.eoi;
	  end
	else if(fe_uop0_valid & be_dq_ack0)
	  begin
	     n_sof = fe_uop0.eoi;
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
	else if((w_ack0 & w_gidx_0) | (w_ack1 & w_gidx_1))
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
	else if(fe_uop1_valid & be_dq_ack1)
	  begin
	     r_dec_csp <= r_dec_csp + csp_delta(fe_uop0.op, fe_uop0.br_type) + csp_delta(fe_uop1.op, fe_uop1.br_type);
	  end
	else if(fe_uop0_valid & be_dq_ack0)
	  begin
	     r_dec_csp <= r_dec_csp + csp_delta(fe_uop0.op, fe_uop0.br_type);
	  end
     end

`ifdef VERILATOR
   /* debug: +fe68k_csp traces the decode-side return stack depth */
   always_ff@(posedge clk)
     begin
	if(m68k_mode && !reset && ($test$plusargs("fe68k_csp") != 0) &&
	   (be_dq_clear || (fe_uop0_valid & be_dq_ack0) || restart_valid))
	  begin
	     $display("[FE68K CSP] csp %d clear %b arch %d ack0 %b pc0 %x op0 %d bt0 %d ack1 %b pc1 %x op1 %d bt1 %d rst %b %x",
		      r_dec_csp, be_dq_clear, be_arch_csp, fe_uop0_valid & be_dq_ack0, fe_uop0.pc, fe_uop0.op, fe_uop0.br_type,
		      fe_uop1_valid & be_dq_ack1, fe_uop1.pc, fe_uop1.op, fe_uop1.br_type, restart_valid, restart_pc);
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
	     fe68k_tick(reset ? 1 : 0, w_ack0 ? 1 : 0, w_ack1 ? 1 : 0,
			be_dq_clear ? 1 : 0, be_dec_active ? 1 : 0, be_dec_hold ? 1 : 0,
			restart_valid ? 1 : 0, 32'(restart_pc), restart_mc ? 1 : 0,
			r_exc_mis ? (be_exc_acc[1] ? 5 : 4) :
			r_exc_req ? (be_exc_acc[0] ? (be_exc_acc[1] ? 3 : 2) : 1) : 0,
			32'(be_exc_pc), 32'(be_exc_upc), 32'(be_irq_level), r_inv_valid ? 1 : 0, 32'(r_inv_op), r_inv_addr,
			r_rsp_valid ? 1 : 0, 32'(r_rsp_tag), r_rsp_addr,
			r_rsp_w[0], r_rsp_w[1], r_rsp_w[2], r_rsp_w[3],
			branch_pc_valid ? 1 : 0, 32'(branch_pc), 32'(branch_target), took_branch ? 1 : 0,
			32'(branch_type), branch_fault ? 1 : 0, 32'(branch_bpu_idx));
	     for(int l = 0; l < 2; l++)
	       begin
		  r_l_valid[l] <= fe68k_out(16 * l + FO_VALID) != 0;
		  r_l_op[l] <= uisa_op_t'(fe68k_out(16 * l + FO_OP));
		  r_l_rd[l] <= 6'(fe68k_out(16 * l + FO_RD));
		  r_l_rs1[l] <= 6'(fe68k_out(16 * l + FO_RS1));
		  r_l_rs2[l] <= 6'(fe68k_out(16 * l + FO_RS2));
		  r_l_imm[l] <= fe68k_out(16 * l + FO_IMM);
		  r_l_pc[l] <= fe68k_out(16 * l + FO_PC);
		  r_l_npc[l] <= fe68k_out(16 * l + FO_NPC);
		  r_l_eoi[l] <= fe68k_out(16 * l + FO_EOI) != 0;
		  r_l_pred[l] <= fe68k_out(16 * l + FO_PRED) != 0;
		  r_l_ptgt[l] <= fe68k_out(16 * l + FO_PTGT);
		  r_l_bpu[l] <= `LG_BPU_TBL_SZ'(fe68k_out(16 * l + FO_BPU));
		  r_l_mc[l] <= fe68k_out(16 * l + FO_MC) != 0;
		  r_l_end[l] <= fe68k_out(16 * l + FO_END) != 0;
		  r_l_tag[l] <= fe68k_out(16 * l + FO_TAG);
		  r_l_bwb[l] <= ((fe68k_out(16 * l + FO_BWB) >> 16) & 1) != 0;
		  r_l_binc[l] <= 16'(fe68k_out(16 * l + FO_BWB));
		  r_l_mis[l] <= 4'(fe68k_out(16 * l + FO_BWB) >> 17);
		  r_l_ifault[l] <= ((fe68k_out(16 * l + FO_BWB) >> 21) & 1) != 0;
		  r_l_isup[l] <= ((fe68k_out(16 * l + FO_BWB) >> 22) & 1) != 0;
	       end
	     r_iwalk_req <= fe68k_out(FO_IWALK_REQ) != 0;
	     r_iwalk_va <= fe68k_out(FO_IWALK_VA);
	     r_iwalk_sup <= fe68k_out(FO_IWALK_SUP) != 0;
	     r_pair <= fe68k_out(FO_PAIR) != 0;
	     r_restart_ack <= fe68k_out(FO_RESTART_ACK) != 0;
	     r_irq_ack <= fe68k_out(FO_IRQ_ACK) != 0;
	     r_irq_ack_level <= 3'(fe68k_out(FO_IRQ_ACK_LEVEL));
	     r_inv_ack <= fe68k_out(FO_INV_ACK) != 0;
	     r_req_valid <= fe68k_out(FO_REQ_VALID) != 0;
	     r_req_tag <= 4'(fe68k_out(FO_REQ_TAG));
	     r_req_addr <= fe68k_out(FO_REQ_ADDR);
	  end
	else
	  begin
	     for(int l = 0; l < 2; l++)
	       begin
		  r_l_valid[l] <= 1'b0;
		  r_l_op[l] <= UISA_ILLEGAL;
		  r_l_rd[l] <= 6'd0;
		  r_l_rs1[l] <= 6'd0;
		  r_l_rs2[l] <= 6'd0;
		  r_l_imm[l] <= 32'd0;
		  r_l_pc[l] <= 32'd0;
		  r_l_npc[l] <= 32'd0;
		  r_l_eoi[l] <= 1'b1;
		  r_l_pred[l] <= 1'b0;
		  r_l_ptgt[l] <= 32'd0;
		  r_l_bpu[l] <= '0;
		  r_l_mc[l] <= 1'b0;
		  r_l_end[l] <= 1'b0;
		  r_l_tag[l] <= 32'd0;
		  r_l_bwb[l] <= 1'b0;
		  r_l_binc[l] <= 16'd0;
		  r_l_mis[l] <= 4'd0;
		  r_l_ifault[l] <= 1'b0;
		  r_l_isup[l] <= 1'b0;
	       end
	     r_iwalk_req <= 1'b0;
	     r_iwalk_va <= 32'd0;
	     r_iwalk_sup <= 1'b0;
	     r_pair <= 1'b0;
	     r_restart_ack <= 1'b0;
	     r_irq_ack <= 1'b0;
	     r_irq_ack_level <= 3'd0;
	     r_inv_ack <= 1'b0;
	     r_req_valid <= 1'b0;
	     r_req_tag <= 4'd0;
	     r_req_addr <= 32'd0;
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
	     r_ifq_addr[i] <= n_ifq_addr[i];
	  end
	r_rsp_valid <= !reset & t_ifq_pop;
	r_rsp_tag <= r_ifq_tag[0];
	r_rsp_addr <= r_ifq_addr[0];
	for(int k = 0; k < 4; k++)
	  begin
	     r_rsp_w[k] <= bswap32(ifill_rsp_data[32 * k +: 32]);
	  end
`ifndef ENABLE_FOLD
	/* (the RTL has no folding: machine.vh ENABLE_FOLD; top.cc --no-fold 0 asks
	 * the model for it) */
	if(!reset && m68k_mode && ((r_l_valid[0] && r_l_bwb[0]) || (r_l_valid[1] && r_l_bwb[1])))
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
   logic [127:0] r_lfsr;
   always_ff@(posedge clk)
     begin
	r_lfsr <= reset ? 128'h1 : {r_lfsr[126:0], r_lfsr[127] ^ r_lfsr[125] ^ r_lfsr[100] ^ r_lfsr[98]};
	for(int l = 0; l < 2; l++)
	  begin
	     r_l_valid[l] <= r_lfsr[l];
	     r_l_op[l] <= uisa_op_t'(r_lfsr[64 * l + 2 +: $bits(uisa_op_t)]);
	     r_l_rd[l] <= r_lfsr[64 * l + 12 +: 6];
	     r_l_rs1[l] <= r_lfsr[64 * l + 18 +: 6];
	     r_l_rs2[l] <= r_lfsr[64 * l + 24 +: 6];
	     r_l_imm[l] <= r_lfsr[64 * l + 30 +: 32];
	     r_l_pc[l] <= r_lfsr[64 * l + 32 +: 32];
	     r_l_npc[l] <= r_lfsr[64 * l + 31 +: 32];
	     r_l_eoi[l] <= r_lfsr[64 * l + 40];
	     r_l_pred[l] <= r_lfsr[64 * l + 41];
	     r_l_ptgt[l] <= r_lfsr[64 * l + 1 +: 32];
	     r_l_bpu[l] <= r_lfsr[64 * l + 42 +: `LG_BPU_TBL_SZ];
	     r_l_mc[l] <= r_lfsr[64 * l + 50];
	     r_l_end[l] <= r_lfsr[64 * l + 51];
	     r_l_tag[l] <= 32'd0;
	     r_l_bwb[l] <= r_lfsr[64 * l + 52];
	     r_l_binc[l] <= r_lfsr[64 * l + 44 +: 16];
	     r_l_mis[l] <= r_lfsr[64 * l + 53 +: 4];
	     r_l_ifault[l] <= r_lfsr[64 * l + 57];
	     r_l_isup[l] <= r_lfsr[64 * l + 58];
	  end
	r_pair <= r_lfsr[59];
	r_restart_ack <= r_lfsr[60];
	r_irq_ack <= r_lfsr[61];
	r_irq_ack_level <= r_lfsr[62 +: 3];
	r_inv_ack <= r_lfsr[65];
	r_req_valid <= 1'b0;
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

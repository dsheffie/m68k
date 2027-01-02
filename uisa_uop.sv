`include "machine.vh"
`include "rob.vh"
`include "uop.vh"

/* uisa_uop: decoded fields -> the core's uops (uop.vh U_* conventions): one
 * uop, or two for a writeback store.  Its input is a uisa_pkg::uisa_dec_t, the
 * fields and the op's attributes: from the generated uisa_decode of an
 * encoding (decode_uisa.sv, the uisa front end), or from the generated
 * uisa_attrs(op) and the fields a front end delivers without an encoding
 * (fe.sv, the 68k front end).  uisa_pkg.sv is a copy of the uisa tree's
 * build/; `make uisa-gen' refreshes it.
 *
 * Register specifiers are 6 bits and index the 64 integer arch registers
 * directly (x0-x31, then the guest registers from 32; machine.vh
 * N_INT_ARCH_REGS).  x0 reads as zero (the pinned p0) and is never written.
 *
 * Scope: the base ops, the plain loads and stores, the writeback stores,
 * cas.32, the guest ops with the 68k flags, the cache ops cpush / cinv
 * (serializing cache maintenance, the 68040's CPUSH / CINV), and the
 * millicode predicate u's ops: the probes (U_PROBE, every um form), ld.c.N /
 * st.c.N and b.u / b.nu, and tlbflush (W2: a serializing U_CSR that pulses
 * exec.sv's atc_flush).  u is the third renamed flag resource (u_src_valid
 * / u_dst_valid, as X).  Everything else (guest branches, locked sequences
 * -- ldl.N, stu.N and stu.c.N --, cas.8 / cas.16, the other system ops past
 * the CSRs) decodes as an illegal
 * instruction, which halts the run (UISA_TT_ILLEGAL); so does a two-address
 * guest op whose rs1 is not its rd (tie_violation).  gexit and halt end the run
 * the same way, with their own codes.
 *
 * Guest ops: the ALU families are U_GOP (exec.sv computes them with the
 * generated uisa_gop_pkg, from spec/uisa.yaml's semantics), the multiply and
 * divide families U_MUL / U_DIV; uop.gfn / gsz / gform say which.  rs1 is
 * srcA (the old rd of a merge or tied form), operand 2 is rs2 or the
 * immediate.  The flags are two renamed resources: NZVC on the icc rename
 * (flags_src_valid / flags_dst_valid) and X on its own (x_src_valid /
 * x_dst_valid).  Every flag-writing variant writes all of NZVC; X only the
 * families that list it.  The flags a variant reads come from the generated
 * uisa_gop_reads_nzvc / uisa_gop_reads_x, which derive them from the
 * semantics: the decoder's reads_nzvc / reads_x leave out the .nf variants'
 * reads (addx.nf still adds X) and the divides' (an overflow keeps N and Z).
 * The base flag ops are U_GOP too (rdccr wrccr sel.<c> s.<c>); bcc.<c> is a
 * U_BR that reads NZVC.
 *
 * Branch prediction: the l1i's BTB names the control transfers at fetch and
 * the fetched instruction carries its prediction (pred, pred_target); a uop's
 * predicted next pc is pred_target when predicted taken, else pc + 4, and exec
 * checks a jal / jalr / bx / b.<cond> against it (a mispredict restarts at
 * retirement).  Each transfer's type (br_type) goes back to the BTB at retire.
 * An instruction that is not a transfer but was predicted taken (a BTB false
 * hit) is made serializing so it restarts at pc + 4, and BT_NOTBR clears the
 * entry.
 *
 * The 4-deep millicode return stack is renamed: its entries are the reserved
 * arch registers 50..53 (UISA_RSTK_REG), entry i in 50 + i, and the stack depth
 * is tracked at decode (csp, core.sv r_dec_csp; reloaded from the retired depth
 * whenever the decode queue is cleared).  call is a jal that links into 50 + csp,
 * ret a jalr through 50 + csp - 1; neither serializes, and a wrong ret target
 * (fetch's return stack) is an ordinary mispredict.  A call at depth 4 / a ret
 * at depth 0 is a decode stop (UISA_TT_RS_OVF / UISA_TT_RS_UNF), as the ISS's.
 *
 * rdg/wrg name a guest register at run time.  The first time one decodes it
 * becomes U_GIDX, which only computes the index; the core replays the
 * instruction with the index known (gidx_valid, core.sv r_gidx), and it then
 * decodes as a move from or to that register, renamed like any other.
 *
 * Writeback stores (st.N.pre / st.N.post rs2, imm(rs1); rd is tied to rs1) are
 * cracked into a two-uop flow (uop.vh eoi): uop, the store (address
 * rs1 + imm for .pre, rs1 for .post; data rs2), with eoi clear, then
 * uop_wb, rd = rs1 + imm (an addi).  Both read the old rs1 (the store writes no
 * register, so renaming them in order is enough), and rd == rs2 stores the old
 * base.  The store goes first: if it faults nothing architectural has changed.
 * core.sv pushes the pair into the decode queue together from dec0 (a cracked
 * instruction in dec1 waits a cycle to move to dec0), so it is contiguous and
 * whole in the queue; the add is the instruction's architectural retirement.
 * uop_wb is meaningful only when uop.eoi is clear.
 * S7 (fold, docs/FE68K.md): with fold set (the 68k front end's default) a
 * writeback store is not cracked: it is ONE uop, the store with a base update
 * (uop.vh bdst = rd, binc = imm; .post accesses at rs1), written at address
 * generation.  A plain load or store the 68k front end marks (bwb / binc) gets
 * the same base update on its rs1.
 *
 * Test-only cracking (crack, top.cc --crack; uop.vh CRACK_*): more flows, so
 * that a fault can arrive on a uop that is not its instruction's first, after
 * the instruction's earlier uops completed (core.sv ICQ: the instruction then
 * commits nothing).  The temporary is the reserved specifier UISA_CRACK_TMP,
 * which no program names.  Each flow computes exactly the instruction's
 * architectural result, so the ISS (one step per instruction) still matches:
 *   CRACK_WB3: a writeback store in three uops -- tmp = rs1 + imm; the store
 *              (address tmp for .pre, rs1 for .post; data rs2, still the old
 *              value when rs2 == rs1); rd = tmp.  A misaligned store faults on
 *              uop 2, after uop 1's write.
 *   CRACK_LD:  a load (rd != x0) in two.  A guest load: rd = rs1 + imm;
 *              rd = load (rd + 0) -- a fault on the load follows a write to rd
 *              itself, which must not commit; uncached, it traps (uop.vh
 *              in_flow).  A hidden-space load, which may be uncached but never
 *              traps, goes first: rd = load (rs1 + imm); rd = rd + 0 (only a
 *              flow's first uop may wait for the non-speculative point).
 *   CRACK_ST:  a plain store in two -- tmp = rs1 + imm; store (tmp + 0).
 *   CRACK_ALU: a base ALU op (rd != x0) in two -- tmp = op; rd = tmp + 0.
 *   CRACK_CASRD: cas.32 in three -- tmp = rs1 + imm; tmp = ld.32 (tmp), in the
 *              cas's space; the cas.  NOT exact (an extra read): only for the
 *              ICQ side-effect replay test (icq_dev_replay.s).  Serialized.
 *   CRACK_CASEA: cas.32 as the PLA's cas flow -- tmp = rs1 + imm; [tmp = tmp
 *              + 0 when imm[2] is clear;] the cas at tmp.  Serialized.
 * A flow with a cas (the always non-speculative op) is serialized whole: its
 * first uop carries serializing_op and core.sv allocates the entire flow into
 * an empty ROB (uop.vh eoi).  A guest-space access by any uop of a flow
 * that translates uncached traps without an access (uop.vh in_flow).
  * A cracked instruction's last uop (uop_wb, or uop_c for three) takes a BTB
 * false hit's serialization; uop_wb.eoi clear says uop_c follows.
 * The conditional accesses ld.c.N / st.c.N are never cracked (whatever crack
 * says): each stays one uop whose u decides at issue whether it accesses
 * memory at all.  So one is never a flow, and an uncached one (the test
 * device, a noncachable TTR region) is an ordinary single-uop access -- the
 * millicode's guarded access -- that never takes the uncached-in-flow trap.
 * The probes and b.u / b.nu are ALU ops, which CRACK_ALU (U_ALU only) skips.
 *
 * Flow length is a decode rule: no instruction decodes into more than
 * `FLOW_MAX uops (machine.vh; today's longest is CRACK_WB3's three).  The
 * core's commit (core.sv ICQ, implicit in the ROB) finds an instruction's
 * uops only within FLOW_MAX ROB entries of the head, and core.sv stops a
 * simulation that allocates a longer flow (FLOW LENGTH).  A longer sequence
 * must be millicode instead, under the point-of-no-return rule: its pieces
 * retire as separate instructions, so it does everything that can fault
 * before its point of no return and changes architectural state only after
 * it (a fault before that point restarts the whole sequence). */
module uisa_uop #(
   /* the 68k field path (fe.sv): gjr is the guest indirect jump, to
    * rs1 + imm (68k code is 2-aligned, so not jalr's (rs1 + imm) & ~3).  The
    * uisa encoding path leaves it 0: a gjr there is illegal, as all guest
    * control flow (its target is a guest pc only the 68k front end has). */
   parameter GUEST_JR = 0)
		  (
		   xflush,
		   xflush_op,
		   iacc_exc,
		   iacc_mmu,
		   gidx_valid,
		   gidx,
		   dec,
		   raw_insn,
		   pc,
		   npc,
		   pred,
		   pred_target,
		   bpu_idx,
		   csp,
		   crack,
		   fold,
		   bwb,
		   ix,
		   binc,
`ifdef ENABLE_CYCLE_ACCOUNTING
		   fetch_cycle,
`endif
		   uop,
		   uop_wb,
		   uop_c);
   import uisa_pkg::*;
   /* an external cache flush (core.sv ext_flush_req): the instruction is
    * replaced by the flush op, which restarts at its pc */
   input logic			xflush;
   input opcode_t		xflush_op;
   input logic			iacc_exc;   /* fault on fetch */
   input			mmu_fault_t iacc_mmu;
   /* this instruction is an rdg/wrg replay: the guest register index */
   input logic			gidx_valid;
   input logic [4:0]		gidx;
   /* the decoded fields and the op's attributes (uisa_pkg uisa_dec_t): from
    * uisa_decode (an encoding, decode_uisa.sv), or from uisa_attrs and
    * fields a front end delivers (fe.sv) */
   input			uisa_dec_t dec;
   input logic [31:0]		raw_insn;   /* the fetched word (0: none), for the co-sim checker */
   input logic [`M_WIDTH-1:0]	pc;
   input logic [`M_WIDTH-1:0]	npc;           /* the fall-through: the next instruction's pc */
   input logic			pred;          /* fetch predicted it taken ... */
   input logic [`M_WIDTH-1:0]	pred_target;   /* ... to here */
   input logic [`LG_BPU_TBL_SZ-1:0] bpu_idx;
   input logic [2:0]		csp;           /* return stack depth before this insn */
   input logic [5:0]		crack;         /* test-only cracking modes (uop.vh CRACK_*) */
   /* S7 base-update folding (uop.vh bdst).  fold: a writeback store
    * (st.N.pre / .post) is ONE uop, the store with bdst = rd (= rs1) and
    * binc = imm (.post: address rs1, imm 0), instead of the store + addi
    * pair.  bwb / binc: a plain load or store from the 68k front end
    * (fe.sv, a field-lane attribute) also updates its base: bdst = rs1,
    * binc.  The front end never sets bwb on a load whose rd is its rs1. */
   input logic			fold;
   input logic			bwb;
   input logic [3:0]		ix;	/* {valid, .L, scale}: a load indexed by rs2 (uop.vh idx) */
   input logic [15:0]		binc;
`ifdef ENABLE_CYCLE_ACCOUNTING
   input logic [63:0]		fetch_cycle;
`endif
   output			uop_t uop;
   output			uop_t uop_wb;   /* a writeback store's second uop (uop.eoi clear) */
   output			uop_t uop_c;    /* a three-uop flow's third (uop_wb.eoi clear) */

   /* the instruction's decode, before the test-only cracking */
   uop_t t_u, t_wb;


   import uisa_gop_pkg::*;

   generate
      if((1 << `LG_PRF_ENTRIES) < `N_INT_ARCH_REGS)
	begin
	   $error("decode_uisa: LG_PRF_ENTRIES too small for the arch registers");
	end
      if(`N_INT_ARCH_REGS != 64)
	begin
	   $error("decode_uisa: uisa has 64 integer arch registers");
	end
      if(`M_WIDTH != 32)
	begin
	   $error("decode_uisa: uisa is a 32-bit machine");
	end
   endgenerate

   function automatic logic [`LG_PRF_ENTRIES-1:0] ridx(input logic [5:0] r);
      begin
	 ridx = {{(`LG_PRF_ENTRIES-6){1'b0}}, r};
      end
   endfunction // ridx

   /* return-stack entry i is arch register 50 + i */
   function automatic logic [`LG_PRF_ENTRIES-1:0] rstk_reg(input logic [1:0] i);
      begin
	 rstk_reg = `LG_PRF_ENTRIES'(`UISA_RSTK_REG) + {{(`LG_PRF_ENTRIES-2){1'b0}}, i};
      end
   endfunction // rstk_reg

   /* FP1: FP register n (uisa fp_regs f0-f15) is FP arch register 2n, the
    * even index the FP rename's 64-bit pairs use */
   function automatic logic [`LG_PRF_ENTRIES-1:0] fp_reg(input logic [5:0] r);
      begin
	 fp_reg = {{(`LG_PRF_ENTRIES-5){1'b0}}, r[3:0], 1'b0};
      end
   endfunction // fp_reg

   /* the guest register file starts at arch register 32 (d0) */
   function automatic logic [`LG_PRF_ENTRIES-1:0] gidx_reg(input logic [4:0] i);
      begin
	 gidx_reg = {{(`LG_PRF_ENTRIES-6){1'b0}}, 1'b1, i};
      end
   endfunction // gidx_reg

   uisa_dec_t t_dec;
   always_comb
     begin
	t_dec = dec;
     end

   /* the base ALU ops in uisa_alu (top.cc's ISS, uisa_iss.hh implemented(), lists them too) */
   function automatic logic m1_alu(input uisa_op_t o);
      begin
	 case(o)
	   UISA_ADD, UISA_SUB, UISA_AND, UISA_OR, UISA_XOR, UISA_ANDN, UISA_ORN,
	   UISA_SLL, UISA_SRL, UISA_SRA, UISA_ROL, UISA_ROR, UISA_SLT, UISA_SLTU,
	   UISA_MIN, UISA_MAX, UISA_MINU, UISA_MAXU,
	   UISA_CLZ, UISA_CTZ, UISA_CPOP, UISA_REV8, UISA_SEXT8, UISA_SEXT16,
	   UISA_ZEXT8, UISA_ZEXT16, UISA_CZEQZ, UISA_CZNEZ, UISA_MRG8, UISA_MRG16,
	   UISA_SH1ADD, UISA_SH2ADD, UISA_SH3ADD, UISA_BFMASK,
	   UISA_ADD_W, UISA_SUB_W, UISA_SH1ADD_W, UISA_SH2ADD_W, UISA_SH3ADD_W,
	   UISA_ADDI, UISA_ANDI, UISA_ORI, UISA_XORI, UISA_SLTI, UISA_SLTIU,
	   UISA_SLLI, UISA_SRLI, UISA_SRAI, UISA_RORI, UISA_LUI, UISA_AUIPC,
	   UISA_BFEXTU, UISA_BFEXTS, UISA_BFFFO, UISA_BFEXTUI, UISA_BFEXTSI, UISA_BFINSI:
	     m1_alu = 1'b1;
	   default:
	     m1_alu = 1'b0;
	 endcase // case (o)
      end
   endfunction // m1_alu

   function automatic opcode_t mem_op(input uisa_op_t o);
      begin
	 case(o)
	   UISA_LD_8U_H, UISA_LD_8U_GD, UISA_LD_8U_GP, UISA_LD_8U_GA: mem_op = LBU;
	   UISA_LD_8S_H, UISA_LD_8S_GD, UISA_LD_8S_GP, UISA_LD_8S_GA: mem_op = LB;
	   UISA_LD_16U_H, UISA_LD_16U_GD, UISA_LD_16U_GP, UISA_LD_16U_GA: mem_op = LHU;
	   UISA_LD_16S_H, UISA_LD_16S_GD, UISA_LD_16S_GP, UISA_LD_16S_GA: mem_op = LH;
	   UISA_LD_32_H, UISA_LD_32_GD, UISA_LD_32_GP, UISA_LD_32_GA: mem_op = LW;
	   /* the loads that also update their base (ld_post, below) */
	   UISA_LD_8U_POST_H, UISA_LD_8U_POST_GD, UISA_LD_8U_POST_GP, UISA_LD_8U_POST_GA: mem_op = LBU;
	   UISA_LD_8S_POST_H, UISA_LD_8S_POST_GD, UISA_LD_8S_POST_GP, UISA_LD_8S_POST_GA: mem_op = LB;
	   UISA_LD_16U_POST_H, UISA_LD_16U_POST_GD, UISA_LD_16U_POST_GP, UISA_LD_16U_POST_GA: mem_op = LHU;
	   UISA_LD_16S_POST_H, UISA_LD_16S_POST_GD, UISA_LD_16S_POST_GP, UISA_LD_16S_POST_GA: mem_op = LH;
	   UISA_LD_32_POST_H, UISA_LD_32_POST_GD, UISA_LD_32_POST_GP, UISA_LD_32_POST_GA: mem_op = LW;
	   /* the loads that also write NZVC (exec.sv w_mwb_icc*) */
	   UISA_LD_8_F_H, UISA_LD_8_F_GD, UISA_LD_8_F_GP, UISA_LD_8_F_GA,
	   UISA_LD_8U_F_H, UISA_LD_8U_F_GD, UISA_LD_8U_F_GP, UISA_LD_8U_F_GA: mem_op = LBU;
	   UISA_LD_16_F_H, UISA_LD_16_F_GD, UISA_LD_16_F_GP, UISA_LD_16_F_GA,
	   UISA_LD_16U_F_H, UISA_LD_16U_F_GD, UISA_LD_16U_F_GP, UISA_LD_16U_F_GA: mem_op = LHU;
	   UISA_LD_32_F_H, UISA_LD_32_F_GD, UISA_LD_32_F_GP, UISA_LD_32_F_GA: mem_op = LW;
	   /* CAS: the locked sequence (TAS, CAS, CAS2 millicode): ldl.N is the
	    * plain load, stu.N the plain store, unlock a NOP (below).  The lock
	    * holds off other bus masters, and the core has none (SCSI is the
	    * CPU's pseudo-DMA; SONIC DMA, B7, will have to respect it);
	    * q800sim's CAS / CAS2 / TAS are a plain read and write too */
	   UISA_LDL_8_H, UISA_LDL_8_GD, UISA_LDL_8_GP, UISA_LDL_8_GA: mem_op = LBU;
	   UISA_LDL_16_H, UISA_LDL_16_GD, UISA_LDL_16_GP, UISA_LDL_16_GA: mem_op = LHU;
	   UISA_LDL_32_H, UISA_LDL_32_GD, UISA_LDL_32_GP, UISA_LDL_32_GA: mem_op = LW;
	   UISA_STU_8_H, UISA_STU_8_GD, UISA_STU_8_GP, UISA_STU_8_GA: mem_op = SB;
	   UISA_STU_16_H, UISA_STU_16_GD, UISA_STU_16_GP, UISA_STU_16_GA: mem_op = SH;
	   UISA_STU_32_H, UISA_STU_32_GD, UISA_STU_32_GP, UISA_STU_32_GA: mem_op = SW;
	   UISA_ST_8_H, UISA_ST_8_GD, UISA_ST_8_GP, UISA_ST_8_GA: mem_op = SB;
	   UISA_ST_16_H, UISA_ST_16_GD, UISA_ST_16_GP, UISA_ST_16_GA: mem_op = SH;
	   UISA_ST_32_H, UISA_ST_32_GD, UISA_ST_32_GP, UISA_ST_32_GA: mem_op = SW;
	   /* the stores that also write NZVC (exec.sv r_stf_*) */
	   UISA_ST_8_F_H, UISA_ST_8_F_GD, UISA_ST_8_F_GP, UISA_ST_8_F_GA: mem_op = SB;
	   UISA_ST_16_F_H, UISA_ST_16_F_GD, UISA_ST_16_F_GP, UISA_ST_16_F_GA: mem_op = SH;
	   UISA_GPUSHR: mem_op = SW;
	   UISA_ST_32_F_H, UISA_ST_32_F_GD, UISA_ST_32_F_GP, UISA_ST_32_F_GA: mem_op = SW;
	   default: mem_op = II;
	 endcase // case (o)
      end
   endfunction // mem_op

   /* ld.N.post: rd = [rs1], rs1 = rs1 + imm */
   function automatic logic ld_post(input uisa_op_t o);
      begin
	 case(o)
	   UISA_LD_8U_POST_H, UISA_LD_8U_POST_GD, UISA_LD_8U_POST_GP, UISA_LD_8U_POST_GA,
	   UISA_LD_8S_POST_H, UISA_LD_8S_POST_GD, UISA_LD_8S_POST_GP, UISA_LD_8S_POST_GA,
	   UISA_LD_16U_POST_H, UISA_LD_16U_POST_GD, UISA_LD_16U_POST_GP, UISA_LD_16U_POST_GA,
	   UISA_LD_16S_POST_H, UISA_LD_16S_POST_GD, UISA_LD_16S_POST_GP, UISA_LD_16S_POST_GA,
	   UISA_LD_32_POST_H, UISA_LD_32_POST_GD, UISA_LD_32_POST_GP, UISA_LD_32_POST_GA: ld_post = 1'b1;
	   default: ld_post = 1'b0;
	 endcase // case (o)
      end
   endfunction // ld_post

   /* the writeback stores: the store's size (SB / SH / SW, else II), and
    * whether its address is rs1 + imm (.pre) or rs1 (.post) */
   function automatic opcode_t wb_op(input uisa_op_t o);
      begin
	 case(o)
	   UISA_ST_8_PRE_H, UISA_ST_8_PRE_GD, UISA_ST_8_PRE_GP, UISA_ST_8_PRE_GA,
	   UISA_ST_8_POST_H, UISA_ST_8_POST_GD, UISA_ST_8_POST_GP, UISA_ST_8_POST_GA: wb_op = SB;
	   UISA_ST_16_PRE_H, UISA_ST_16_PRE_GD, UISA_ST_16_PRE_GP, UISA_ST_16_PRE_GA,
	   UISA_ST_16_POST_H, UISA_ST_16_POST_GD, UISA_ST_16_POST_GP, UISA_ST_16_POST_GA: wb_op = SH;
	   UISA_ST_32_PRE_H, UISA_ST_32_PRE_GD, UISA_ST_32_PRE_GP, UISA_ST_32_PRE_GA,
	   UISA_ST_32_POST_H, UISA_ST_32_POST_GD, UISA_ST_32_POST_GP, UISA_ST_32_POST_GA: wb_op = SW;
	   default: wb_op = II;
	 endcase // case (o)
      end
   endfunction // wb_op

   function automatic logic wb_pre(input uisa_op_t o);
      begin
	 case(o)
	   UISA_ST_8_PRE_H, UISA_ST_8_PRE_GD, UISA_ST_8_PRE_GP, UISA_ST_8_PRE_GA,
	   UISA_ST_16_PRE_H, UISA_ST_16_PRE_GD, UISA_ST_16_PRE_GP, UISA_ST_16_PRE_GA,
	   UISA_ST_32_PRE_H, UISA_ST_32_PRE_GD, UISA_ST_32_PRE_GP, UISA_ST_32_PRE_GA: wb_pre = 1'b1;
	   default: wb_pre = 1'b0;
	 endcase // case (o)
      end
   endfunction // wb_pre

   /* probe.w (any um form, any space): the probe's ok needs W clear */
   function automatic logic probe_w(input uisa_op_t o);
      begin
	 case(o)
	   UISA_PROBE_W_H, UISA_PROBE_W_GD, UISA_PROBE_W_GP, UISA_PROBE_W_GA,
	   UISA_PROBE_W_US_H, UISA_PROBE_W_US_GD, UISA_PROBE_W_US_GP, UISA_PROBE_W_US_GA,
	   UISA_PROBE_W_UA_H, UISA_PROBE_W_UA_GD, UISA_PROBE_W_UA_GP, UISA_PROBE_W_UA_GA:
	     probe_w = 1'b1;
	   default:
	     probe_w = 1'b0;
	 endcase // case (o)
      end
   endfunction // probe_w

   /* ld.c.N / st.c.N (reads u, not stu.c): the LSU op of the same size */
   function automatic opcode_t cmem_op(input uisa_dec_t d);
      begin
	 if(d.is_load)
	   cmem_op = (d.mem_bytes == 5'd1) ? (d.load_signed ? LB : LBU) :
		     (d.mem_bytes == 5'd2) ? (d.load_signed ? LH : LHU) : LW;
	 else
	   cmem_op = (d.mem_bytes == 5'd1) ? SB : (d.mem_bytes == 5'd2) ? SH : SW;
      end
   endfunction // cmem_op

   wire [`LG_PRF_ENTRIES-1:0]	w_rs1 = ridx(t_dec.rs1);
   wire [`LG_PRF_ENTRIES-1:0]	w_rs2 = ridx(t_dec.rs2);
   wire [`LG_PRF_ENTRIES-1:0]	w_rd = ridx(t_dec.rd);
   wire				w_wr_rd = t_dec.writes_rd & (t_dec.rd != 6'd0);

   always_comb
     begin
	t_u = '0;
	t_u.eoi = 1'b1;
	t_u.op = II;
	t_u.uisa_op = t_dec.op;
`ifdef VERILATOR
	t_u.raw_insn = raw_insn;
	t_u.clear_id = 'd0;
`endif
`ifdef ENABLE_EXC_RING
	t_u.insn = raw_insn;
`endif
	t_u.imm = t_dec.imm[15:0];
	t_u.jmp_imm = t_dec.imm[31:16];
	t_u.pc = pc;
	t_u.pred_target = pred ? pred_target : npc;
	t_u.npc = npc;
	t_u.br_pred = pred;
	t_u.bpu_idx = bpu_idx;
	/* the uisa address space of a memory op (0 for anything else): hidden
	 * space is PA = VA; a guest space is
	 * translated by the 68040 TTRs in the exec mem pipe (exec.sv w_g_*) */
	t_u.usp = t_dec.space;
	t_u.cache_act = CA_NONE;
`ifdef ENABLE_CYCLE_ACCOUNTING
	t_u.fetch_cycle = fetch_cycle;
`endif
	if(xflush)
	  begin
	     t_u.op = xflush_op;
	     t_u.is_int = 1'b1;
	     t_u.serializing_op = 1'b1;
	     t_u.srcA = 'd0;
	     t_u.srcA_valid = 1'b1;
	  end
	else if(iacc_exc)
	  begin
	     /* (W6: a 68k fetch fault, FT_GUEST from fe.sv, keeps the
	      * lane's imm in {jmp_imm, imm}: the faulting word's VA, core.sv's
	      * fault address) */
	     if(iacc_mmu.ft != FT_GUEST)
	       begin
		  t_u.imm = {8'd0, `UISA_TT_IACCESS};
	       end
	     t_u.mmu = iacc_mmu;
	  end
	else if(!t_dec.valid)
	  begin
	     t_u.imm = {8'd0, `UISA_TT_ILLEGAL};
	  end
	else if(t_dec.gform != 3'd0)
	  begin
	     /* a guest op: U_GOP, or the multiplier / divider (decoder unit 1 / 2) */
	     t_u.op = (t_dec.unit == 3'd1) ? U_MUL : (t_dec.unit == 3'd2) ? U_DIV : U_GOP;
	     t_u.is_int = 1'b1;
	     t_u.gfn = t_dec.gfn;
	     t_u.gsz = t_dec.gsize;
	     t_u.gform = t_dec.gform;
	     t_u.srcA = w_rs1;
	     t_u.srcA_valid = t_dec.reads_rs1;
	     t_u.srcB = w_rs2;
	     t_u.srcB_valid = t_dec.reads_rs2;
	     t_u.dst = w_rd;
	     t_u.dst_valid = w_wr_rd;
	     /* every flag-writing guest variant writes NZVC: writes_nzvc is flags_on */
	     t_u.flags_dst_valid = t_dec.writes_nzvc;
	     t_u.x_dst_valid = t_dec.writes_x;
	     t_u.flags_src_valid = uisa_gop_reads_nzvc(t_dec.gfn, t_dec.gsize, t_dec.writes_nzvc);
	     t_u.x_src_valid = uisa_gop_reads_x(t_dec.gfn, t_dec.gsize, t_dec.writes_nzvc);
	     /* MULx.L #imm,Dh:Dl in one uop (fe68k_scope.hh fold_mul64): a
	      * multiply by an immediate that also writes the product's high
	      * word, to the register rs2 names (srcB, not read, looks up its
	      * old mapping, as UNLK's), and takes its flags from all 64 bits */
	     if(bwb && (t_dec.unit == 3'd1))
	       begin
		  t_u.srcB = w_rs2;
		  t_u.bdst = w_rs2;
		  t_u.bdst_valid = 1'b1;
	       end
	     if(t_dec.tie_violation)
	       begin
		  t_u.op = II;
		  t_u.imm = {8'd0, `UISA_TT_ILLEGAL};
	       end
	  end
	else if((GUEST_JR != 0) && (t_dec.op == UISA_GJR))
	  begin
	     t_u.op = U_BR;
	     t_u.is_int = 1'b1;
	     t_u.is_br = 1'b1;
	     t_u.br_type = BT_IND;
	     t_u.srcA = w_rs1;
	     t_u.srcA_valid = 1'b1;
	  end
	else if(t_dec.unit == 3'd6)
	  begin
	     /* The FP ops (spec FP section, uisa_pkg unit 6).  An FP register
	      * specifier (t_dec.fpregs: bit 0 rd, 1 rs1, 2 rs2) n names FP arch
	      * register 2n.  What only FP registers go into goes to the FP
	      * queue (is_fp), the op's fn in imm.  The moves from and to
	      * integer registers, and the exact conversions of what a load
	      * brought there, go through the mem pipe (exec.sv MEM_MOV, no
	      * memory access): FSET, its sources in srcA and srcC (fsetlo's old
	      * value in srcB), jmp_imm[1:0] the format (fpu80_ld.sv),
	      * jmp_imm[2] fsetlo; FGET, jmp_imm[1:0] which word of srcB. */
	     t_u.imm = 'd0;
	     t_u.jmp_imm = 'd0;
	     t_u.srcA = fp_reg(t_dec.rs1);
	     t_u.srcB = fp_reg(t_dec.rs2);
	     t_u.dst = fp_reg(t_dec.rd);
	     case(t_dec.op)
	       UISA_FSETHI, UISA_FCVT_X_D, UISA_FSETLO, UISA_FCVT_X_L, UISA_FCVT_X_S:
		 begin
		    t_u.op = FSET;
		    t_u.is_mem = 1'b1;
		    t_u.srcA = w_rs1;
		    t_u.srcA_valid = 1'b1;
		    t_u.srcC = w_rs2;
		    t_u.srcC_valid = t_dec.reads_rs2;
		    t_u.srcB = fp_reg(t_dec.rd);
		    t_u.fp_srcB_valid = (t_dec.op == UISA_FSETLO);
		    t_u.fp_dst_valid = 1'b1;
		    t_u.jmp_imm[1:0] = (t_dec.op == UISA_FCVT_X_L) ? 2'd1 :
				       (t_dec.op == UISA_FCVT_X_S) ? 2'd2 :
				       (t_dec.op == UISA_FCVT_X_D) ? 2'd3 : 2'd0;
		    t_u.jmp_imm[2] = (t_dec.op == UISA_FSETLO);
		 end
	       UISA_FGETEX, UISA_FGETHI, UISA_FGETLO:
		 begin
		    t_u.op = FGET;
		    t_u.is_mem = 1'b1;
		    t_u.srcB = fp_reg(t_dec.rs1);
		    t_u.fp_srcB_valid = 1'b1;
		    t_u.dst = w_rd;
		    t_u.dst_valid = w_wr_rd;
		    t_u.jmp_imm[1:0] = (t_dec.op == UISA_FGETEX) ? 2'd2 : (t_dec.op == UISA_FGETHI) ? 2'd1 : 2'd0;
		    if(!w_wr_rd)
		      begin
			 t_u.op = NOP;
			 t_u.is_mem = 1'b0;
			 t_u.fp_srcB_valid = 1'b0;
		      end
		 end
	       default:
		 begin
		    t_u.is_fp = 1'b1;
		    t_u.imm[6:0] = t_dec.ffn;
		    t_u.fp_srcA_valid = t_dec.reads_rs1;
		    t_u.fp_srcB_valid = t_dec.reads_rs2;
		    t_u.fp_dst_valid = t_dec.writes_rd;
		    t_u.op = FP_PIPE;
		    case(t_dec.op)
		      UISA_FDIV_R, UISA_FDIV_S, UISA_FDIV_D, UISA_FSGLDIV,
		      UISA_FSQRT_R, UISA_FSQRT_S, UISA_FSQRT_D:
			begin
			   t_u.op = FP_DIVSQ;
			end
		      UISA_FMOV_X:
			begin
			   t_u.op = FP_MOV;
			end
		      UISA_FEXC:
			begin
			   t_u.op = FP_EXC;
			end
		      default:
			begin
			   if(t_dec.writes_u)
			     begin
				t_u.op = FP_COND;
				/* (the condition is a number, in a source field that
				 * is not valid, so rename leaves it) */
				t_u.srcA = w_rs1;
				t_u.imm = t_dec.imm[15:0];
				t_u.u_dst_valid = 1'b1;
			     end
			end
		    endcase // case (t_dec.op)
		 end
	     endcase // case (t_dec.op)
	  end
	else if(m1_alu(t_dec.op))
	  begin
	     t_u.op = U_ALU;
	     t_u.is_int = 1'b1;
	     t_u.srcA = w_rs1;
	     t_u.srcA_valid = t_dec.reads_rs1;
	     /* the second register is rs2, or bfinsi's old rd */
	     t_u.srcB = t_dec.reads_rd ? w_rd : w_rs2;
	     t_u.srcB_valid = t_dec.reads_rs2 | t_dec.reads_rd;
	     t_u.dst = w_rd;
	     t_u.dst_valid = w_wr_rd;
	     if(!w_wr_rd)
	       begin
		  /* rd = x0: no effect */
		  t_u.op = NOP;
		  t_u.is_int = 1'b0;
		  t_u.srcA_valid = 1'b0;
		  t_u.srcB_valid = 1'b0;
	       end
	  end
	else
	  begin
	     case(t_dec.op)
	       UISA_MUL, UISA_MULH, UISA_MULHU,
	       UISA_DIV, UISA_DIVU, UISA_REM, UISA_REMU:
		 begin
		    t_u.op = (t_dec.unit == 3'd1) ? U_MUL : U_DIV;
		    t_u.is_int = 1'b1;
		    t_u.srcA = w_rs1;
		    t_u.srcA_valid = 1'b1;
		    t_u.srcB = w_rs2;
		    t_u.srcB_valid = 1'b1;
		    t_u.dst = w_rd;
		    t_u.dst_valid = w_wr_rd;
		    if(!w_wr_rd)
		      begin
			 t_u.op = NOP;
			 t_u.is_int = 1'b0;
			 t_u.srcA_valid = 1'b0;
			 t_u.srcB_valid = 1'b0;
		      end
		 end
	       UISA_RDCCR, UISA_WRCCR,
	       UISA_SEL_T, UISA_SEL_F, UISA_SEL_HI, UISA_SEL_LS, UISA_SEL_CC, UISA_SEL_CS,
	       UISA_SEL_NE, UISA_SEL_EQ, UISA_SEL_VC, UISA_SEL_VS, UISA_SEL_PL, UISA_SEL_MI,
	       UISA_SEL_GE, UISA_SEL_LT, UISA_SEL_GT, UISA_SEL_LE,
	       UISA_S_T, UISA_S_F, UISA_S_HI, UISA_S_LS, UISA_S_CC, UISA_S_CS,
	       UISA_S_NE, UISA_S_EQ, UISA_S_VC, UISA_S_VS, UISA_S_PL, UISA_S_MI,
	       UISA_S_GE, UISA_S_LT, UISA_S_GT, UISA_S_LE:
		 begin
		    /* the base flag ops: rdccr reads NZVC and X, wrccr writes both,
		     * sel / s read NZVC (the condition in t_u.cond) */
		    t_u.op = U_GOP;
		    t_u.is_int = 1'b1;
		    t_u.cond = t_dec.cond;
		    t_u.srcA = w_rs1;
		    t_u.srcA_valid = t_dec.reads_rs1;
		    t_u.srcB = w_rs2;
		    t_u.srcB_valid = t_dec.reads_rs2;
		    t_u.dst = w_rd;
		    t_u.dst_valid = w_wr_rd;
		    t_u.flags_src_valid = t_dec.reads_nzvc;
		    t_u.x_src_valid = t_dec.reads_x;
		    t_u.flags_dst_valid = t_dec.writes_nzvc;
		    t_u.x_dst_valid = t_dec.writes_x;
		    if(!w_wr_rd && (t_dec.op != UISA_WRCCR))
		      begin
			 /* rd = x0: no effect */
			 t_u.op = NOP;
			 t_u.is_int = 1'b0;
			 t_u.srcA_valid = 1'b0;
			 t_u.srcB_valid = 1'b0;
			 t_u.flags_src_valid = 1'b0;
			 t_u.x_src_valid = 1'b0;
		      end
		 end
	       UISA_BCC_T, UISA_BCC_F, UISA_BCC_HI, UISA_BCC_LS, UISA_BCC_CC, UISA_BCC_CS,
	       UISA_BCC_NE, UISA_BCC_EQ, UISA_BCC_VC, UISA_BCC_VS, UISA_BCC_PL, UISA_BCC_MI,
	       UISA_BCC_GE, UISA_BCC_LT, UISA_BCC_GT, UISA_BCC_LE:
		 begin
		    /* branch on a guest condition of the renamed NZVC */
		    t_u.op = U_BR;
		    t_u.is_int = 1'b1;
		    t_u.is_br = 1'b1;
		    t_u.br_type = BT_COND;
		    t_u.cond = t_dec.cond;
		    t_u.flags_src_valid = 1'b1;
		 end
	       UISA_GDB_T, UISA_GDB_F, UISA_GDB_HI, UISA_GDB_LS, UISA_GDB_CC, UISA_GDB_CS,
	       UISA_GDB_NE, UISA_GDB_EQ, UISA_GDB_VC, UISA_GDB_VS, UISA_GDB_PL, UISA_GDB_MI,
	       UISA_GDB_GE, UISA_GDB_LT, UISA_GDB_GT, UISA_GDB_LE:
		 begin
		    /* 68k DBcc: count Dn.W down and branch, one uop (exec.sv
		     * w_u_db); DBF (cond F) waits for no flags */
		    t_u.op = U_BR;
		    t_u.is_int = 1'b1;
		    t_u.is_br = 1'b1;
		    t_u.br_type = BT_COND;
		    t_u.cond = t_dec.cond;
		    t_u.flags_src_valid = (t_dec.op != UISA_GDB_F);
		    t_u.srcA = w_rd;
		    t_u.srcA_valid = 1'b1;
		    t_u.dst = w_rd;
		    t_u.dst_valid = w_wr_rd;
		 end
	       UISA_B_U, UISA_B_NU:
		 begin
		    /* branch on the millicode predicate u (cond 6 b.u, 7 b.nu),
		     * a conditional branch predicted and recovered like b.<cond> */
		    t_u.op = U_BR;
		    t_u.is_int = 1'b1;
		    t_u.is_br = 1'b1;
		    t_u.br_type = BT_COND;
		    t_u.cond = t_dec.cond;
		    t_u.u_src_valid = 1'b1;
		 end
	       UISA_JAL, UISA_JALR, UISA_BX,
	       UISA_B_EQ, UISA_B_NE, UISA_B_LT, UISA_B_GE, UISA_B_LTU, UISA_B_GEU:
		 begin
		    t_u.op = U_BR;
		    t_u.is_int = 1'b1;
		    t_u.is_br = 1'b1;
		    /* x1 is the link register: jal x1 and jalr x1 are calls, jalr x0, x1 a
		     * return.  A guess for the l1i's return stack, no more */
		    t_u.br_type = (t_dec.op == UISA_JAL) ? ((t_dec.rd == 6'd1) ? BT_CALL : BT_UNCOND) :
				  ((t_dec.op == UISA_JALR) && (t_dec.rd == 6'd1)) ? BT_ICALL :
				  ((t_dec.op == UISA_JALR) && (t_dec.rd == 6'd0) && (t_dec.rs1 == 6'd1)) ? BT_RET :
				  ((t_dec.op == UISA_JALR) || (t_dec.op == UISA_BX)) ? BT_IND : BT_COND;
		    t_u.cond = t_dec.cond;
		    /* b.<cond> compares rs1 with rs2 (decoded into rs1/rs2) */
		    t_u.srcA = w_rs1;
		    t_u.srcA_valid = t_dec.reads_rs1;
		    t_u.srcB = w_rs2;
		    t_u.srcB_valid = t_dec.reads_rs2;
		    t_u.dst = w_rd;
		    t_u.dst_valid = w_wr_rd;
		 end
	       UISA_CALL:
		 begin
		    /* jal linking pc + 4 into the return-stack register 50 + csp */
		    if(csp == 3'd4)
		      begin
			 t_u.imm = {8'd0, `UISA_TT_RS_OVF};
		      end
		    else
		      begin
			 t_u.op = U_BR;
			 t_u.uisa_op = UISA_JAL;
			 t_u.is_int = 1'b1;
			 t_u.is_br = 1'b1;
			 t_u.br_type = BT_CALL;
			 t_u.dst = rstk_reg(csp[1:0]);
			 t_u.dst_valid = 1'b1;
		      end
		 end
	       UISA_RET:
		 begin
		    /* jalr through the return-stack register 50 + csp - 1 */
		    if(csp == 3'd0)
		      begin
			 t_u.imm = {8'd0, `UISA_TT_RS_UNF};
		      end
		    else
		      begin
			 t_u.op = U_BR;
			 t_u.uisa_op = UISA_JALR;
			 t_u.imm = 'd0;
			 t_u.jmp_imm = 'd0;
			 t_u.is_int = 1'b1;
			 t_u.is_br = 1'b1;
			 t_u.br_type = BT_RET;
			 t_u.srcA = rstk_reg(csp[1:0] - 2'd1);
			 t_u.srcA_valid = 1'b1;
		      end
		 end
	       UISA_RDG, UISA_WRG:
		 begin
		    t_u.is_int = 1'b1;
		    if(gidx_valid)
		      begin
			 /* the replay: rdg rd = g[i] / wrg g[i] = rs2, as rd = src + 0 */
			 t_u.op = U_ALU;
			 t_u.uisa_op = UISA_ADDI;
			 t_u.imm = 'd0;
			 t_u.jmp_imm = 'd0;
			 t_u.srcA = (t_dec.op == UISA_RDG) ? gidx_reg(gidx) : w_rs2;
			 t_u.srcA_valid = 1'b1;
			 t_u.dst = (t_dec.op == UISA_RDG) ? w_rd : gidx_reg(gidx);
			 t_u.dst_valid = (t_dec.op == UISA_RDG) ? w_wr_rd : 1'b1;
			 if((t_dec.op == UISA_RDG) && !w_wr_rd)
			   begin
			      t_u.op = NOP;
			      t_u.is_int = 1'b0;
			      t_u.srcA_valid = 1'b0;
			   end
		      end
		    else
		      begin
			 t_u.op = U_GIDX;
			 t_u.serializing_op = 1'b1;
			 t_u.srcA = w_rs1;
			 t_u.srcA_valid = 1'b1;
		      end
		 end
	       UISA_CSRR, UISA_CSRW, UISA_CSRS, UISA_CSRC:
		 begin
		    /* the CSR number is the immediate */
		    t_u.op = U_CSR;
		    t_u.is_int = 1'b1;
		    t_u.srcA = w_rs1;
		    t_u.srcA_valid = t_dec.reads_rs1;
		    t_u.dst = w_rd;
		    t_u.dst_valid = w_wr_rd;
		    /* a read of what the FP ops write as they retire (CSRs 0x21 to
		     * 0x24: FPSR, FPIAR, fflags, fpused) serializes too, so every older FP op has retired and updated them
		     * (exec.sv's CSR file) */
		    t_u.serializing_op = (t_dec.op != UISA_CSRR) || ((t_dec.imm[7:0] >= 8'h21) && (t_dec.imm[7:0] <= 8'h24));
		    if((t_dec.op == UISA_CSRR) && !w_wr_rd)
		      begin
			 t_u.op = NOP;
			 t_u.is_int = 1'b0;
		      end
		 end
	       UISA_TLBFLUSH:
		 begin
		    /* W2: the guest ATC flush (68040 PFLUSH / PFLUSHN / PFLUSHAN /
		     * PFLUSHA: millicode/mmu.s pflush).  A U_CSR that writes no CSR
		     * and no register: serializing like csrw, so it executes alone and
		     * non-speculatively, where exec.sv pulses atc_flush with rs1 (the
		     * page) and imm[2:0] (bit 0 page vs all, bit 1 non-global only,
		     * bit 2 user only).  Nothing holds translations yet (no ATC until
		     * W4): the pulse has no consumer. */
		    t_u.op = U_CSR;
		    t_u.is_int = 1'b1;
		    t_u.srcA = w_rs1;
		    t_u.srcA_valid = 1'b1;
		    t_u.dst_valid = 1'b0;
		    t_u.serializing_op = 1'b1;
		 end
	       UISA_CAS_32_H, UISA_CAS_32_GD, UISA_CAS_32_GP, UISA_CAS_32_GA:
		 begin
		    /* cas (the l1d's atomic word compare-and-swap, made
		     * non-speculative there): address rs1 + imm in srcA / imm, the
		     * swap value rd in srcB, the compare value rs2 in srcD
		     * (store-buffer data {rd, rs2}); rd gets the old word.  cas.8 /
		     * cas.16 would need a sub-word compare in the l1d: illegal. */
		    t_u.op = S_CASA;
		    t_u.is_mem = 1'b1;
		    t_u.is_store = 1'b1;
		    t_u.srcA = w_rs1;
		    t_u.srcA_valid = 1'b1;
		    t_u.srcB = w_rd;
		    t_u.srcB_valid = 1'b1;
		    t_u.srcD = w_rs2;
		    t_u.srcD_valid = 1'b1;
		    t_u.dst = w_rd;
		    t_u.dst_valid = w_wr_rd;
		 end
	       UISA_MOV16_H, UISA_MOV16_GD, UISA_MOV16_GP, UISA_MOV16_GA,
	       UISA_MOV16R_H, UISA_MOV16R_GD, UISA_MOV16R_GP, UISA_MOV16R_GA:
		 begin
		    /* MOVE16's line copy: the source line at rs1 + imm (srcA /
		     * imm), the destination line at rs2 (srcD, read as the write
		     * pass's address: srcB would make the ROB wait for store data,
		     * core.sv r_rob_sd_complete); no register is written.  Like
		     * cas, it is held in the LSU and made non-speculatively by the
		     * l1d, at the ROB head (exec.sv).  mov16r: the same operands, the
		     * copy the other way */
		    t_u.op = ((t_dec.op == UISA_MOV16R_H) | (t_dec.op == UISA_MOV16R_GD) |
			      (t_dec.op == UISA_MOV16R_GP) | (t_dec.op == UISA_MOV16R_GA)) ? S_MOV16R : S_MOV16;
		    t_u.is_mem = 1'b1;
		    t_u.is_store = 1'b0;
		    t_u.srcA = w_rs1;
		    t_u.srcA_valid = 1'b1;
		    t_u.srcB_valid = 1'b0;
		    t_u.srcD = w_rs2;
		    t_u.srcD_valid = 1'b1;
		    t_u.dst_valid = 1'b0;
		 end
	       UISA_UNLOCK:
		 begin
		    /* CAS: the end of a locked sequence without a store (a failed
		     * compare): nothing to release (mem_op's ldl / stu) */
		    t_u.op = NOP;
		 end
	       UISA_FENCE:
		 begin
		    /* one core, no translation yet: nothing to order */
		    t_u.op = NOP;
		 end
	       UISA_CPUSH, UISA_CINV:
		 begin
		    /* 68040 CPUSH / CINV: the address is rs1 (S_FLUSH computes rs1 + 0
		     * into the ROB), imm[1:0] the caches (bit 0 data, bit 1 instruction),
		     * imm[3:2] the scope (line, page, all; 3 is all too).  A serializing
		     * cache op: at the ROB head, after every older store is in the L1D,
		     * core.sv runs it (cpush: write back the dirty L1D lines in scope
		     * and invalidate them; cinv: invalidate, DISCARDING dirty data; the
		     * L1I lines in scope are invalidated by either) and restarts at
		     * pc + 4, so the FTQ, fetch queue and anything younger are refetched.
		     * Nothing else makes stores visible to fetch (machine.vh
		     * ENABLE_COHERENT_L1I is off).  "line" is the core's 16-byte line,
		     * the 68040's.  Page and all invalidate the whole L1I (a superset);
		     * the L1D walks the page's 256 lines, or the whole L1D.  imm[1:0] = 0
		     * touches no cache but still serializes.
		     * Within the 68040's rules but not its exact copyback behaviour (the
		     * inclusive L2, l2.sv): an L1I fill takes a line that is still dirty in
		     * the L1D from the L1D (w_ifill_pd), so cinv of the I-cache alone, with
		     * no push, already fetches the new code, where a copyback-mode 68040
		     * fetches memory's old bytes (a write-through one the new); and a dirty
		     * line reaching the L2 (a cpush of the D-cache, or an eviction) drops
		     * the line from the L1I, which is inclusive in the L2 -- an I-cache
		     * line lost early, as a replacement may.  Software that follows the
		     * 68040 rules cannot tell. */
		    t_u.op = S_FLUSH;
		    t_u.is_int = 1'b1;
		    t_u.imm = 'd0;
		    t_u.jmp_imm = 'd0;
		    t_u.srcA = w_rs1;
		    t_u.srcA_valid = 1'b1;
		    t_u.serializing_op = 1'b1;
		    t_u.is_cache = 1'b1;
		    t_u.cache_act = CA_UISA;
		    t_u.ucache.push = (t_dec.op == UISA_CPUSH);
		    t_u.ucache.scope = t_dec.imm[3:2];
		    t_u.ucache.icache = t_dec.imm[1];
		    t_u.ucache.dcache = t_dec.imm[0];
		 end
	       UISA_GEXIT:
		 begin
		    t_u.imm = {8'd0, `UISA_TT_GEXIT};
		 end
	       UISA_HALT:
		 begin
		    t_u.imm = {8'd0, `UISA_TT_HALT};
		 end
	       default:
			 begin
			    if(wb_op(t_dec.op) != II)
			      begin
				 /* a writeback store's first uop: the store (data rs2, not
				  * rd); uop_wb follows with rd = rs1 + imm.  A tie violation
				  * (rd != rs1, which the assembler never encodes) is illegal,
				  * as for the tied guest ops. */
				 t_u.op = wb_op(t_dec.op);
				 t_u.is_mem = 1'b1;
				 t_u.is_store = 1'b1;
				 t_u.srcA = w_rs1;
				 t_u.srcA_valid = 1'b1;
				 t_u.srcB = w_rs2;
				 t_u.srcB_valid = 1'b1;
				 t_u.eoi = 1'b0;
				 if(!wb_pre(t_dec.op))
				   begin
				      t_u.imm = 'd0;
				      t_u.jmp_imm = 'd0;
				   end
				 /* S7: folded, one uop -- the store and its base
				  * update (rd = rs1 + imm, the old rs1: bdst).  Not
				  * a gsr base (it serializes: t_wb) */
				 /* (D0-A7 only, registers 32-47: core.sv's RATs write
				  * a base update into those; another register's
				  * writeback store goes unfolded, with uop_wb) */
				 if(fold && w_wr_rd && (w_rd != `LG_PRF_ENTRIES'(`UISA_GSR_REG)) &&
				    (w_rd[5:4] == 2'b10))
				   begin
				      t_u.eoi = 1'b1;
				      t_u.bdst = w_rd;
				      t_u.bdst_valid = 1'b1;
				      t_u.binc = t_dec.imm[15:0];
				   end
				 if(t_dec.tie_violation)
				   begin
				      t_u.op = II;
				      t_u.imm = {8'd0, `UISA_TT_ILLEGAL};
				      /* (no base update: core.sv takes bdst's mapping
				       * from srcA's read) */
				      t_u.bdst_valid = 1'b0;
				   end
			      end
			    else if(t_dec.is_probe)
			      begin
				 /* probe.r / probe.w, every um form (um 3 does not
				  * decode) and space: U_PROBE in the ALU (exec.sv
				  * w_pr_*), rd = the MMUSR; .us writes u, .ua reads and
				  * writes it.  Kept with rd = x0.  With TC.E set core.sv
				  * moves it to the LSU (is_mem: a walk, W3) */
				 t_u.op = U_PROBE;
				 t_u.is_int = 1'b1;
				 t_u.cond = {3'd0, probe_w(t_dec.op)};
				 t_u.srcA = w_rs1;
				 t_u.srcA_valid = 1'b1;
				 t_u.dst = w_rd;
				 t_u.dst_valid = w_wr_rd;
				 t_u.u_src_valid = t_dec.reads_u;
				 t_u.u_dst_valid = t_dec.writes_u;
			      end
			    else if(t_dec.reads_u && (t_dec.is_load || t_dec.is_store) && !t_dec.lock_end)
			      begin
				 /* ld.c.N / st.c.N: a plain load / store that also reads
				  * u; with u false it makes no access (exec.sv
				  * t_mem_kill: rd = 0, no store).  Never cracked (below).
				  * stu.c (lock_end) stays illegal: no locked sequences */
				 t_u.op = cmem_op(t_dec);
				 t_u.is_mem = 1'b1;
				 t_u.is_store = t_dec.is_store;
				 t_u.srcA = w_rs1;
				 t_u.srcA_valid = 1'b1;
				 t_u.srcB = w_rd;
				 t_u.srcB_valid = t_dec.is_store;
				 t_u.dst = w_rd;
				 t_u.dst_valid = t_dec.is_load & (t_dec.rd != 6'd0);
				 t_u.u_src_valid = 1'b1;
			      end
			    else if(mem_op(t_dec.op) != II)
			      begin
			 /* the LSU's layout: base in srcA, the displacement in imm (a
			  * 12-bit one, so imm[15:0] holds it sign-extended), store data
			  * (rd) in srcB.  The address space rides in usp (above).  A load
			  * to x0 still makes its access. */
			 t_u.op = mem_op(t_dec.op);
			 t_u.is_mem = 1'b1;
			 t_u.is_store = t_dec.is_store;
			 t_u.srcA = w_rs1;
			 t_u.srcA_valid = 1'b1;
			 t_u.srcB = w_rd;
			 /* ld.8.f / ld.16.f: the old rd, whose upper bits stay, is
			  * renamed as srcB (core.sv then moves it to srcC, the LSU's
			  * operand port that only indexed accesses use) */
			 t_u.srcB_valid = t_dec.is_store | t_dec.reads_rd;
			 t_u.ld_mrg = t_dec.is_load & t_dec.reads_rd;
			 t_u.dst = w_rd;
			 t_u.dst_valid = t_dec.is_load & (t_dec.rd != 6'd0);
			 /* ld.N.f: the load also writes NZVC, from its data at the
			  * response (exec.sv w_mwb_icc*); it needs a register result.
			  * st.N.f: from the store data (exec.sv r_stf_*) */
			 t_u.flags_dst_valid = t_dec.writes_nzvc & (t_dec.is_store | (t_dec.rd != 6'd0));
			 if(ix[3])
			   begin
			      t_u.srcB = w_rs2;
			      t_u.srcB_valid = 1'b1;
			      t_u.idx = 1'b1;
			      t_u.idx_l = ix[2];
			      t_u.idx_sh = ix[1:0];
			   end
			 /* S7: the 68k front end's folded base update ((An)+ and
			  * -(An): rs1 is A0-A7, registers 40-47, as core.sv's RATs
			  * assume) */
			 if(bwb && (t_dec.rs1 != 6'd0))
			   begin
			      /* (UNLK: a load's rs2, when it has one, names the
			       * register updated; srcB, not read, looks up its old
			       * mapping, core.sv w_rat_bold0) */
			      t_u.bdst = (t_dec.is_load && (t_dec.rs2 != 6'd0)) ? w_rs2 : w_rs1;
			      t_u.bdst_valid = 1'b1;
			      t_u.binc = binc;
			      if(t_dec.is_load && (t_dec.rs2 != 6'd0))
				begin
				   t_u.srcB = w_rs2;
				end
			   end
			 /* ld.N.post: one uop, the load at rs1 and the base's update
			  * (D0-A7, as core.sv's RATs assume, and not rd) */
			 if(ld_post(t_dec.op))
			   begin
			      t_u.imm = 'd0;
			      t_u.jmp_imm = 'd0;
			      t_u.bdst = w_rs1;
			      t_u.bdst_valid = 1'b1;
			      t_u.binc = t_dec.imm[15:0];
			      if((t_dec.rs1[5:4] != 2'b10) || (t_dec.rs1 == t_dec.rd))
				begin
				   t_u.op = II;
				   t_u.imm = {8'd0, `UISA_TT_ILLEGAL};
				end
			   end
			 /* gpushr (a 68k call): the store's data is the immediate, the
			  * return address; its address, and the base's update, rs1 - 4 */
			 if(t_dec.op == UISA_GPUSHR)
			   begin
			      t_u.srcB_valid = 1'b0;
			      t_u.st_const = 1'b1;
			      t_u.usp = 2'd1;
			      t_u.bdst = w_rs1;
			      t_u.bdst_valid = 1'b1;
			      t_u.binc = 16'hfffc;
			   end
		      end
		    else
		      begin
			 t_u.imm = {8'd0, `UISA_TT_ILLEGAL};
		      end
		 end
	     endcase // case (t_dec.op)
	  end // else: !if(m1_alu(t_dec.op))
	/* a decode stop's imm is just its code (W6: but a 68k fetch fault's is
	 * the faulting word's VA) */
	if((t_u.op == II) && !(iacc_exc && (iacc_mmu.ft == FT_GUEST)))
	  begin
	     t_u.imm = {8'd0, t_u.imm[7:0]};
	     t_u.jmp_imm = 'd0;
	     t_u.srcA_valid = 1'b0;
	     t_u.srcB_valid = 1'b0;
	     t_u.dst_valid = 1'b0;
	     t_u.srcD_valid = 1'b0;
	     t_u.flags_src_valid = 1'b0;
	     t_u.flags_dst_valid = 1'b0;
	     t_u.x_src_valid = 1'b0;
	     t_u.x_dst_valid = 1'b0;
		     t_u.u_src_valid = 1'b0;
		     t_u.u_dst_valid = 1'b0;
			t_u.is_int = 1'b0;
		t_u.serializing_op = 1'b0;
		t_u.eoi = 1'b1;   /* a stop is one t_u */
		t_u.is_mem = 1'b0;
		t_u.is_store = 1'b0;
		t_u.bdst_valid = 1'b0;
	     end
	/* a write to the guest SR (gsr, arch register 49: an rdg/wrg replay of
	 * g[17], or any op naming rd = 49) serializes, so core.sv's committed copy
	 * of its S bit (r_gsr_s) is the privilege of every guest access in flight:
	 * nothing younger is allocated until the write retires, and every older
	 * write has retired.  The flows keep it on their last uop (the crack modes
	 * below; t_wb) */
	if(t_u.dst_valid && (t_u.dst == `LG_PRF_ENTRIES'(`UISA_GSR_REG)))
	  begin
	     t_u.serializing_op = 1'b1;
	  end
	/* a BTB false hit: fetch went to pred_target after an instruction that does
	 * not branch.  Serialize it (the restart is at pc + 4; core.sv) and tell the
	 * BTB.  An op that already serializes restarts on its own; a stop stops. */
	if(pred && !t_u.is_br && !t_u.serializing_op && (t_u.op != II) && t_u.eoi)
	  begin
	     t_u.serializing_op = 1'b1;
	     t_u.br_type = BT_NOTBR;
	  end
     end // always_comb

   /* a writeback store's second uop: rd = rs1 + imm (the old rs1: the store
    * ahead of it writes no register), the instruction's last uop.  It takes a
    * BTB false hit's serialization, which restarts at pc + 4 after the whole
    * instruction (the store is never serializing, so the pair is never split). */
   always_comb
     begin
	t_wb = '0;
	t_wb.eoi = 1'b1;
	t_wb.op = U_ALU;
	t_wb.uisa_op = UISA_ADDI;
`ifdef VERILATOR
	t_wb.raw_insn = raw_insn;
	t_wb.clear_id = 'd0;
`endif
`ifdef ENABLE_EXC_RING
	t_wb.insn = raw_insn;
`endif
	t_wb.imm = t_dec.imm[15:0];
	t_wb.jmp_imm = t_dec.imm[31:16];
	t_wb.pc = pc;
	t_wb.pred_target = pred ? pred_target : npc;
	t_wb.npc = npc;
	t_wb.br_pred = pred;
	t_wb.bpu_idx = bpu_idx;
	t_wb.cache_act = CA_NONE;
`ifdef ENABLE_CYCLE_ACCOUNTING
	t_wb.fetch_cycle = fetch_cycle;
`endif
	t_wb.is_int = 1'b1;
	t_wb.srcA = w_rs1;
	t_wb.srcA_valid = 1'b1;
	t_wb.dst = w_rd;
	t_wb.dst_valid = w_wr_rd;
	if(!w_wr_rd)
	  begin
	     /* rs1 = rd = x0: no effect */
	     t_wb.op = NOP;
	     t_wb.is_int = 1'b0;
	     t_wb.srcA_valid = 1'b0;
	  end
	if(pred)
	  begin
	     t_wb.serializing_op = 1'b1;
	     t_wb.br_type = BT_NOTBR;
	  end
	/* rd = gsr (the guest SR): serializing, as t_u's */
	if(t_wb.dst_valid && (t_wb.dst == `LG_PRF_ENTRIES'(`UISA_GSR_REG)))
	  begin
	     t_wb.serializing_op = 1'b1;
	  end
     end // always_comb

   /* the test-only cracking (crack; the top of the file).  t_a / t_m are an addi
    * and a move on t_wb's template (pc, prediction, the raw word) */
   wire [`LG_PRF_ENTRIES-1:0] w_tmp = `LG_PRF_ENTRIES'(`UISA_CRACK_TMP);
   /* a conditional access (ld.c / st.c: u_src_valid) is never cracked: it stays
    * one uop whose u decides, at issue, whether it accesses memory at all */
   wire w_crack_ld = ((t_u.op == LB) | (t_u.op == LBU) | (t_u.op == LH) | (t_u.op == LHU) | (t_u.op == LW)) &
		     !t_u.u_src_valid & !t_u.bdst_valid;
   /* (a folded writeback store, S7, is never cracked: --fold-uisa with --crack
    * keeps it one uop) */
   wire w_crack_st = ((t_u.op == SB) | (t_u.op == SH) | (t_u.op == SW)) & !t_u.u_src_valid & !t_u.bdst_valid;
   always_comb
     begin
	uop_t t_a, t_m;
	t_a = t_wb;
	t_a.op = U_ALU;
	t_a.uisa_op = UISA_ADDI;
	t_a.is_int = 1'b1;
	t_a.srcA = w_rs1;
	t_a.srcA_valid = 1'b1;
	t_a.dst = w_tmp;
	t_a.dst_valid = 1'b1;
	t_a.serializing_op = 1'b0;
	t_a.br_type = BT_NONE;
	t_a.eoi = 1'b0;
	t_m = t_a;
	t_m.srcA = w_tmp;
	t_m.imm = 'd0;
	t_m.jmp_imm = 'd0;
	t_m.eoi = 1'b1;

	uop = t_u;
	uop_wb = t_wb;
	uop_c = '0;
	uop_c.eoi = 1'b1;
	if(crack[`CRACK_WB3] && !t_u.eoi)
	  begin
	     /* tmp = rs1 + imm; the store; rd = tmp (t_wb: its serialization, or
	      * a NOP for rd = x0) */
	     uop = t_a;
	     uop_wb = t_u;
	     if(wb_pre(t_dec.op))
	       begin
		  uop_wb.srcA = w_tmp;
		  uop_wb.imm = 'd0;
		  uop_wb.jmp_imm = 'd0;
	       end
	     uop_c = t_wb;
	     uop_c.srcA = w_tmp;
	     uop_c.imm = 'd0;
	     uop_c.jmp_imm = 'd0;
	  end
	else if(crack[`CRACK_LD] && w_crack_ld && t_u.dst_valid && t_u.eoi && (t_u.usp != 2'd0))
	  begin
	     /* a guest load: rd = rs1 + imm; rd = load (rd).  Uncached, it traps
	      * (uop.vh in_flow) */
	     uop = t_a;
	     uop.dst = t_u.dst;
	     uop_wb = t_u;
	     uop_wb.srcA = t_u.dst;
	     uop_wb.imm = 'd0;
	     uop_wb.jmp_imm = 'd0;
	  end
	else if(crack[`CRACK_LD] && w_crack_ld && t_u.dst_valid && t_u.eoi)
	  begin
	     /* a hidden-space load, which may be uncached and never traps, so it
	      * goes first (uop.vh eoi: only a flow's first uop may wait for
	      * the non-speculative point): rd = load; rd = rd + 0 */
	     uop = t_u;
	     uop.serializing_op = 1'b0;
	     uop.br_type = BT_NONE;
	     uop.eoi = 1'b0;
	     uop_wb = t_m;
	     uop_wb.srcA = t_u.dst;
	     uop_wb.dst = t_u.dst;
	     uop_wb.serializing_op = t_u.serializing_op;
	     uop_wb.br_type = t_u.br_type;
	  end
	else if(crack[`CRACK_ST] && w_crack_st && t_u.eoi)
	  begin
	     /* tmp = rs1 + imm; store (tmp) */
	     uop = t_a;
	     uop_wb = t_u;
	     uop_wb.srcA = w_tmp;
	     uop_wb.imm = 'd0;
	     uop_wb.jmp_imm = 'd0;
	  end
	else if(crack[`CRACK_CASRD] && (t_u.op == S_CASA))
	  begin
	     /* tmp = rs1 + imm; tmp = ld.32.sp (tmp); the cas.  The read stands in
	      * for an RMW flow's read ahead of a uop that can fault (here the cas,
	      * on a TTR W region).  Uncached, the read is a guest access in a flow
	      * and traps without reaching the bus (uop.vh in_flow); cached, the
	      * flow is serialized for its cas.  The read is extra (the cas reads
	      * again), so this mode is not exact: it exists for
	      * uisa_tests/tests/icq_dev_replay.s, never in --crack 15. */
	     uop = t_a;
	     uop.serializing_op = 1'b1;   /* a serialized flow (the cas) */
	     uop_wb = t_u;
	     uop_wb.op = LW;
	     uop_wb.uisa_op = UISA_LD_32_H;
	     uop_wb.is_store = 1'b0;
	     uop_wb.srcA = w_tmp;
	     uop_wb.srcA_valid = 1'b1;
	     uop_wb.srcB_valid = 1'b0;
	     uop_wb.srcD_valid = 1'b0;
	     uop_wb.dst = w_tmp;
	     uop_wb.dst_valid = 1'b1;
	     uop_wb.imm = 'd0;
	     uop_wb.jmp_imm = 'd0;
	     uop_wb.serializing_op = 1'b0;
	     uop_wb.br_type = BT_NONE;
	     uop_wb.eoi = 1'b0;
	     uop_c = t_u;
	  end
	else if(crack[`CRACK_CASEA] && (t_u.op == S_CASA))
	  begin
	     /* the PLA's cas flow (add x28, Du; [sext16; sh2add;] cas.N x28, Dc,
	      * d(base)): tmp = rs1 + imm; [tmp = tmp + 0, imm[2] clear;] the cas at
	      * tmp + 0.  Exact.  A serialized flow (its cas): decode marks the
	      * first uop, core.sv allocates the whole flow alone */
	     uop = t_a;
	     uop.serializing_op = 1'b1;
	     if(t_u.imm[2])
	       begin
		  uop_wb = t_u;
		  uop_wb.srcA = w_tmp;
		  uop_wb.imm = 'd0;
		  uop_wb.jmp_imm = 'd0;
	       end
	     else
	       begin
		  uop_wb = t_m;
		  uop_wb.dst = w_tmp;
		  uop_wb.eoi = 1'b0;
		  uop_c = t_u;
		  uop_c.srcA = w_tmp;
		  uop_c.imm = 'd0;
		  uop_c.jmp_imm = 'd0;
	       end
	  end
	else if(crack[`CRACK_ALU] && (t_u.op == U_ALU) && t_u.dst_valid && t_u.eoi)
	  begin
	     /* tmp = op; rd = tmp */
	     uop = t_u;
	     uop.dst = w_tmp;
	     uop.serializing_op = 1'b0;
	     uop.br_type = BT_NONE;
	     uop.eoi = 1'b0;
	     uop_wb = t_m;
	     uop_wb.dst = t_u.dst;
	     uop_wb.serializing_op = t_u.serializing_op;
	     uop_wb.br_type = t_u.br_type;
	  end
	/* uop.vh in_flow / flow_nf: every uop of a multi-uop instruction, and its
	 * later uops unless the flow is serialized (its first uop serializes) */
	uop.in_flow = !uop.eoi;
	uop.flow_nf = 1'b0;
	uop_wb.in_flow = 1'b1;
	uop_wb.flow_nf = !uop.serializing_op;
	uop_c.in_flow = 1'b1;
	uop_c.flow_nf = !uop.serializing_op;
     end // always_comb

endmodule // uisa_uop

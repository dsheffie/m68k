`include "machine.vh"
`include "rob.vh"
`include "uop.vh"

/* uisa decode: one instruction -> one uop, or two for a writeback store.  The encoding is decoded by the
 * generated uisa_pkg::uisa_decode (uisa_pkg.sv, copied from the uisa tree's
 * build/; `make uisa-gen' refreshes it); this module only maps the decoded
 * fields onto the core's uop (uop.vh U_* conventions).
 *
 * Register specifiers are 6 bits and index the 64 integer arch registers
 * directly (x0-x31, then the guest registers from 32; machine.vh
 * N_INT_ARCH_REGS).  x0 reads as zero (the pinned p0) and is never written.
 *
 * Scope: the base ops, the plain loads and stores, the writeback stores,
 * cas.32, the guest ops with the 68k flags, and the cache ops cpush / cinv
 * (serializing cache maintenance, the 68040's CPUSH / CINV).  Everything else
 * (guest branches, locked sequences, cas.8 / cas.16, probes, the other system
 * ops past the CSRs) decodes as an illegal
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
 * cracked into a two-uop flow (uop.vh flow_cont): uop, the store (address
 * rs1 + imm for .pre, rs1 for .post; data rs2), with flow_cont set, then
 * uop_wb, rd = rs1 + imm (an addi).  Both read the old rs1 (the store writes no
 * register, so renaming them in order is enough), and rd == rs2 stores the old
 * base.  The store goes first: if it faults nothing architectural has changed.
 * core.sv pushes the pair into the decode queue together from dec0 (a cracked
 * instruction in dec1 waits a cycle to move to dec0), so it is contiguous and
 * whole in the queue; the add is the instruction's architectural retirement.
 * uop_wb is meaningful only when uop.flow_cont is set. */
module decode_uisa(
		   xflush,
		   xflush_op,
		   iacc_exc,
		   iacc_mmu,
		   gidx_valid,
		   gidx,
		   insn,
		   pc,
		   pred,
		   pred_target,
		   bpu_idx,
		   csp,
`ifdef ENABLE_CYCLE_ACCOUNTING
		   fetch_cycle,
`endif
		   uop,
		   uop_wb);
   /* an external cache flush (core.sv ext_flush_req): the instruction is
    * replaced by the flush op, which restarts at its pc */
   input logic			xflush;
   input opcode_t		xflush_op;
   input logic			iacc_exc;   /* fault on fetch */
   input			mmu_fault_t iacc_mmu;
   /* this instruction is an rdg/wrg replay: the guest register index */
   input logic			gidx_valid;
   input logic [4:0]		gidx;
   input logic [31:0]		insn;
   input logic [`M_WIDTH-1:0]	pc;
   input logic			pred;          /* fetch predicted it taken ... */
   input logic [`M_WIDTH-1:0]	pred_target;   /* ... to here */
   input logic [`LG_BPU_TBL_SZ-1:0] bpu_idx;
   input logic [2:0]		csp;           /* return stack depth before this insn */
`ifdef ENABLE_CYCLE_ACCOUNTING
   input logic [63:0]		fetch_cycle;
`endif
   output			uop_t uop;
   output			uop_t uop_wb;   /* a writeback store's second uop (uop.flow_cont) */


   import uisa_pkg::*;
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

   /* the guest register file starts at arch register 32 (d0) */
   function automatic logic [`LG_PRF_ENTRIES-1:0] gidx_reg(input logic [4:0] i);
      begin
	 gidx_reg = {{(`LG_PRF_ENTRIES-6){1'b0}}, 1'b1, i};
      end
   endfunction // gidx_reg

   uisa_dec_t t_dec;
   always_comb
     begin
	t_dec = uisa_decode(insn);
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
	   UISA_ST_8_H, UISA_ST_8_GD, UISA_ST_8_GP, UISA_ST_8_GA: mem_op = SB;
	   UISA_ST_16_H, UISA_ST_16_GD, UISA_ST_16_GP, UISA_ST_16_GA: mem_op = SH;
	   UISA_ST_32_H, UISA_ST_32_GD, UISA_ST_32_GP, UISA_ST_32_GA: mem_op = SW;
	   default: mem_op = II;
	 endcase // case (o)
      end
   endfunction // mem_op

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

   wire [`LG_PRF_ENTRIES-1:0]	w_rs1 = ridx(t_dec.rs1);
   wire [`LG_PRF_ENTRIES-1:0]	w_rs2 = ridx(t_dec.rs2);
   wire [`LG_PRF_ENTRIES-1:0]	w_rd = ridx(t_dec.rd);
   wire				w_wr_rd = t_dec.writes_rd & (t_dec.rd != 6'd0);

   always_comb
     begin
	uop = '0;
	uop.op = II;
	uop.uisa_op = t_dec.op;
`ifdef VERILATOR
	uop.raw_insn = insn;
	uop.clear_id = 'd0;
`endif
`ifdef ENABLE_EXC_RING
	uop.insn = insn;
`endif
	uop.imm = t_dec.imm[15:0];
	uop.jmp_imm = t_dec.imm[31:16];
	uop.pc = pc;
	uop.pred_target = pred ? pred_target : (pc + 'd4);
	uop.br_pred = pred;
	uop.bpu_idx = bpu_idx;
	uop.asi = 8'h0b;   /* supervisor data: identity-mapped with the MMU off */
	uop.cache_act = CA_NONE;
`ifdef ENABLE_CYCLE_ACCOUNTING
	uop.fetch_cycle = fetch_cycle;
`endif
	if(xflush)
	  begin
	     uop.op = xflush_op;
	     uop.is_int = 1'b1;
	     uop.serializing_op = 1'b1;
	     uop.srcA = 'd0;
	     uop.srcA_valid = 1'b1;
	  end
	else if(iacc_exc)
	  begin
	     uop.imm = {8'd0, `UISA_TT_IACCESS};
	     uop.mmu = iacc_mmu;
	  end
	else if(!t_dec.valid)
	  begin
	     uop.imm = {8'd0, `UISA_TT_ILLEGAL};
	  end
	else if(t_dec.gform != 3'd0)
	  begin
	     /* a guest op: U_GOP, or the multiplier / divider (decoder unit 1 / 2) */
	     uop.op = (t_dec.unit == 3'd1) ? U_MUL : (t_dec.unit == 3'd2) ? U_DIV : U_GOP;
	     uop.is_int = 1'b1;
	     uop.gfn = t_dec.gfn;
	     uop.gsz = t_dec.gsize;
	     uop.gform = t_dec.gform;
	     uop.srcA = w_rs1;
	     uop.srcA_valid = t_dec.reads_rs1;
	     uop.srcB = w_rs2;
	     uop.srcB_valid = t_dec.reads_rs2;
	     uop.dst = w_rd;
	     uop.dst_valid = w_wr_rd;
	     /* every flag-writing guest variant writes NZVC: writes_nzvc is flags_on */
	     uop.flags_dst_valid = t_dec.writes_nzvc;
	     uop.x_dst_valid = t_dec.writes_x;
	     uop.flags_src_valid = uisa_gop_reads_nzvc(t_dec.gfn, t_dec.gsize, t_dec.writes_nzvc);
	     uop.x_src_valid = uisa_gop_reads_x(t_dec.gfn, t_dec.gsize, t_dec.writes_nzvc);
	     if(t_dec.tie_violation)
	       begin
		  uop.op = II;
		  uop.imm = {8'd0, `UISA_TT_ILLEGAL};
	       end
	  end
	else if(m1_alu(t_dec.op))
	  begin
	     uop.op = U_ALU;
	     uop.is_int = 1'b1;
	     uop.srcA = w_rs1;
	     uop.srcA_valid = t_dec.reads_rs1;
	     /* the second register is rs2, or bfinsi's old rd */
	     uop.srcB = t_dec.reads_rd ? w_rd : w_rs2;
	     uop.srcB_valid = t_dec.reads_rs2 | t_dec.reads_rd;
	     uop.dst = w_rd;
	     uop.dst_valid = w_wr_rd;
	     if(!w_wr_rd)
	       begin
		  /* rd = x0: no effect */
		  uop.op = NOP;
		  uop.is_int = 1'b0;
		  uop.srcA_valid = 1'b0;
		  uop.srcB_valid = 1'b0;
	       end
	  end
	else
	  begin
	     case(t_dec.op)
	       UISA_MUL, UISA_MULH, UISA_MULHU,
	       UISA_DIV, UISA_DIVU, UISA_REM, UISA_REMU:
		 begin
		    uop.op = (t_dec.unit == 3'd1) ? U_MUL : U_DIV;
		    uop.is_int = 1'b1;
		    uop.srcA = w_rs1;
		    uop.srcA_valid = 1'b1;
		    uop.srcB = w_rs2;
		    uop.srcB_valid = 1'b1;
		    uop.dst = w_rd;
		    uop.dst_valid = w_wr_rd;
		    if(!w_wr_rd)
		      begin
			 uop.op = NOP;
			 uop.is_int = 1'b0;
			 uop.srcA_valid = 1'b0;
			 uop.srcB_valid = 1'b0;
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
		     * sel / s read NZVC (the condition in uop.cond) */
		    uop.op = U_GOP;
		    uop.is_int = 1'b1;
		    uop.cond = t_dec.cond;
		    uop.srcA = w_rs1;
		    uop.srcA_valid = t_dec.reads_rs1;
		    uop.srcB = w_rs2;
		    uop.srcB_valid = t_dec.reads_rs2;
		    uop.dst = w_rd;
		    uop.dst_valid = w_wr_rd;
		    uop.flags_src_valid = t_dec.reads_nzvc;
		    uop.x_src_valid = t_dec.reads_x;
		    uop.flags_dst_valid = t_dec.writes_nzvc;
		    uop.x_dst_valid = t_dec.writes_x;
		    if(!w_wr_rd && (t_dec.op != UISA_WRCCR))
		      begin
			 /* rd = x0: no effect */
			 uop.op = NOP;
			 uop.is_int = 1'b0;
			 uop.srcA_valid = 1'b0;
			 uop.srcB_valid = 1'b0;
			 uop.flags_src_valid = 1'b0;
			 uop.x_src_valid = 1'b0;
		      end
		 end
	       UISA_BCC_T, UISA_BCC_F, UISA_BCC_HI, UISA_BCC_LS, UISA_BCC_CC, UISA_BCC_CS,
	       UISA_BCC_NE, UISA_BCC_EQ, UISA_BCC_VC, UISA_BCC_VS, UISA_BCC_PL, UISA_BCC_MI,
	       UISA_BCC_GE, UISA_BCC_LT, UISA_BCC_GT, UISA_BCC_LE:
		 begin
		    /* branch on a guest condition of the renamed NZVC */
		    uop.op = U_BR;
		    uop.is_int = 1'b1;
		    uop.is_br = 1'b1;
		    uop.br_type = BT_COND;
		    uop.cond = t_dec.cond;
		    uop.flags_src_valid = 1'b1;
		 end
	       UISA_JAL, UISA_JALR, UISA_BX,
	       UISA_B_EQ, UISA_B_NE, UISA_B_LT, UISA_B_GE, UISA_B_LTU, UISA_B_GEU:
		 begin
		    uop.op = U_BR;
		    uop.is_int = 1'b1;
		    uop.is_br = 1'b1;
		    uop.br_type = (t_dec.op == UISA_JAL) ? BT_UNCOND :
				  ((t_dec.op == UISA_JALR) || (t_dec.op == UISA_BX)) ? BT_IND : BT_COND;
		    uop.cond = t_dec.cond;
		    /* b.<cond> compares rs1 with rs2 (decoded into rs1/rs2) */
		    uop.srcA = w_rs1;
		    uop.srcA_valid = t_dec.reads_rs1;
		    uop.srcB = w_rs2;
		    uop.srcB_valid = t_dec.reads_rs2;
		    uop.dst = w_rd;
		    uop.dst_valid = w_wr_rd;
		 end
	       UISA_CALL:
		 begin
		    /* jal linking pc + 4 into the return-stack register 50 + csp */
		    if(csp == 3'd4)
		      begin
			 uop.imm = {8'd0, `UISA_TT_RS_OVF};
		      end
		    else
		      begin
			 uop.op = U_BR;
			 uop.uisa_op = UISA_JAL;
			 uop.is_int = 1'b1;
			 uop.is_br = 1'b1;
			 uop.br_type = BT_CALL;
			 uop.dst = rstk_reg(csp[1:0]);
			 uop.dst_valid = 1'b1;
		      end
		 end
	       UISA_RET:
		 begin
		    /* jalr through the return-stack register 50 + csp - 1 */
		    if(csp == 3'd0)
		      begin
			 uop.imm = {8'd0, `UISA_TT_RS_UNF};
		      end
		    else
		      begin
			 uop.op = U_BR;
			 uop.uisa_op = UISA_JALR;
			 uop.imm = 'd0;
			 uop.jmp_imm = 'd0;
			 uop.is_int = 1'b1;
			 uop.is_br = 1'b1;
			 uop.br_type = BT_RET;
			 uop.srcA = rstk_reg(csp[1:0] - 2'd1);
			 uop.srcA_valid = 1'b1;
		      end
		 end
	       UISA_RDG, UISA_WRG:
		 begin
		    uop.is_int = 1'b1;
		    if(gidx_valid)
		      begin
			 /* the replay: rdg rd = g[i] / wrg g[i] = rs2, as rd = src + 0 */
			 uop.op = U_ALU;
			 uop.uisa_op = UISA_ADDI;
			 uop.imm = 'd0;
			 uop.jmp_imm = 'd0;
			 uop.srcA = (t_dec.op == UISA_RDG) ? gidx_reg(gidx) : w_rs2;
			 uop.srcA_valid = 1'b1;
			 uop.dst = (t_dec.op == UISA_RDG) ? w_rd : gidx_reg(gidx);
			 uop.dst_valid = (t_dec.op == UISA_RDG) ? w_wr_rd : 1'b1;
			 if((t_dec.op == UISA_RDG) && !w_wr_rd)
			   begin
			      uop.op = NOP;
			      uop.is_int = 1'b0;
			      uop.srcA_valid = 1'b0;
			   end
		      end
		    else
		      begin
			 uop.op = U_GIDX;
			 uop.serializing_op = 1'b1;
			 uop.srcA = w_rs1;
			 uop.srcA_valid = 1'b1;
		      end
		 end
	       UISA_CSRR, UISA_CSRW, UISA_CSRS, UISA_CSRC:
		 begin
		    /* the CSR number is the immediate */
		    uop.op = U_CSR;
		    uop.is_int = 1'b1;
		    uop.srcA = w_rs1;
		    uop.srcA_valid = t_dec.reads_rs1;
		    uop.dst = w_rd;
		    uop.dst_valid = w_wr_rd;
		    uop.serializing_op = (t_dec.op != UISA_CSRR);
		    if((t_dec.op == UISA_CSRR) && !w_wr_rd)
		      begin
			 uop.op = NOP;
			 uop.is_int = 1'b0;
		      end
		 end
	       UISA_CAS_32_H, UISA_CAS_32_GD, UISA_CAS_32_GP, UISA_CAS_32_GA:
		 begin
		    /* SPARC casa's uop (the l1d's atomic word compare-and-swap, made
		     * non-speculative there): address rs1 + imm in srcA / imm, the
		     * swap value rd in srcB, the compare value rs2 in srcD
		     * (store-buffer data {rd, rs2}); rd gets the old word.  cas.8 /
		     * cas.16 would need a sub-word compare in the l1d: illegal. */
		    uop.op = S_CASA;
		    uop.is_mem = 1'b1;
		    uop.is_store = 1'b1;
		    uop.srcA = w_rs1;
		    uop.srcA_valid = 1'b1;
		    uop.srcB = w_rd;
		    uop.srcB_valid = 1'b1;
		    uop.srcD = w_rs2;
		    uop.srcD_valid = 1'b1;
		    uop.dst = w_rd;
		    uop.dst_valid = w_wr_rd;
		 end
	       UISA_FENCE:
		 begin
		    /* one core, no translation yet: nothing to order */
		    uop.op = NOP;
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
		    uop.op = S_FLUSH;
		    uop.is_int = 1'b1;
		    uop.imm = 'd0;
		    uop.jmp_imm = 'd0;
		    uop.srcA = w_rs1;
		    uop.srcA_valid = 1'b1;
		    uop.serializing_op = 1'b1;
		    uop.is_cache = 1'b1;
		    uop.cache_act = CA_UISA;
		    uop.ucache.push = (t_dec.op == UISA_CPUSH);
		    uop.ucache.scope = t_dec.imm[3:2];
		    uop.ucache.icache = t_dec.imm[1];
		    uop.ucache.dcache = t_dec.imm[0];
		 end
	       UISA_GEXIT:
		 begin
		    uop.imm = {8'd0, `UISA_TT_GEXIT};
		 end
	       UISA_HALT:
		 begin
		    uop.imm = {8'd0, `UISA_TT_HALT};
		 end
	       default:
			 begin
			    if(wb_op(t_dec.op) != II)
			      begin
				 /* a writeback store's first uop: the store (data rs2, not
				  * rd); uop_wb follows with rd = rs1 + imm.  A tie violation
				  * (rd != rs1, which the assembler never encodes) is illegal,
				  * as for the tied guest ops. */
				 uop.op = wb_op(t_dec.op);
				 uop.is_mem = 1'b1;
				 uop.is_store = 1'b1;
				 uop.srcA = w_rs1;
				 uop.srcA_valid = 1'b1;
				 uop.srcB = w_rs2;
				 uop.srcB_valid = 1'b1;
				 uop.flow_cont = 1'b1;
				 if(!wb_pre(t_dec.op))
				   begin
				      uop.imm = 'd0;
				      uop.jmp_imm = 'd0;
				   end
				 if(t_dec.tie_violation)
				   begin
				      uop.op = II;
				      uop.imm = {8'd0, `UISA_TT_ILLEGAL};
				   end
			      end
			    else if(mem_op(t_dec.op) != II)
		      begin
			 /* the LSU's layout: base in srcA, the displacement in imm (a
			  * 12-bit one, so imm[15:0] holds it sign-extended), store data
			  * (rd) in srcB.  Every address space is the one flat memory
			  * (no translation yet).  A load to x0 still makes its access. */
			 uop.op = mem_op(t_dec.op);
			 uop.is_mem = 1'b1;
			 uop.is_store = t_dec.is_store;
			 uop.srcA = w_rs1;
			 uop.srcA_valid = 1'b1;
			 uop.srcB = w_rd;
			 uop.srcB_valid = t_dec.is_store;
			 uop.dst = w_rd;
			 uop.dst_valid = t_dec.is_load & (t_dec.rd != 6'd0);
		      end
		    else
		      begin
			 uop.imm = {8'd0, `UISA_TT_ILLEGAL};
		      end
		 end
	     endcase // case (t_dec.op)
	  end // else: !if(m1_alu(t_dec.op))
	/* a decode stop's imm is just its code */
	if(uop.op == II)
	  begin
	     uop.imm = {8'd0, uop.imm[7:0]};
	     uop.jmp_imm = 'd0;
	     uop.srcA_valid = 1'b0;
	     uop.srcB_valid = 1'b0;
	     uop.dst_valid = 1'b0;
	     uop.srcD_valid = 1'b0;
	     uop.flags_src_valid = 1'b0;
	     uop.flags_dst_valid = 1'b0;
	     uop.x_src_valid = 1'b0;
	     uop.x_dst_valid = 1'b0;
		uop.is_int = 1'b0;
		uop.serializing_op = 1'b0;
		uop.flow_cont = 1'b0;   /* a stop is one uop */
		uop.is_mem = 1'b0;
		uop.is_store = 1'b0;
	     end
	/* a BTB false hit: fetch went to pred_target after an instruction that does
	 * not branch.  Serialize it (the restart is at pc + 4; core.sv) and tell the
	 * BTB.  An op that already serializes restarts on its own; a stop stops. */
	if(pred && !uop.is_br && !uop.serializing_op && (uop.op != II) && !uop.flow_cont)
	  begin
	     uop.serializing_op = 1'b1;
	     uop.br_type = BT_NOTBR;
	  end
     end // always_comb

   /* a writeback store's second uop: rd = rs1 + imm (the old rs1: the store
    * ahead of it writes no register), the instruction's last uop.  It takes a
    * BTB false hit's serialization, which restarts at pc + 4 after the whole
    * instruction (the store is never serializing, so the pair is never split). */
   always_comb
     begin
	uop_wb = '0;
	uop_wb.op = U_ALU;
	uop_wb.uisa_op = UISA_ADDI;
`ifdef VERILATOR
	uop_wb.raw_insn = insn;
	uop_wb.clear_id = 'd0;
`endif
`ifdef ENABLE_EXC_RING
	uop_wb.insn = insn;
`endif
	uop_wb.imm = t_dec.imm[15:0];
	uop_wb.jmp_imm = t_dec.imm[31:16];
	uop_wb.pc = pc;
	uop_wb.pred_target = pred ? pred_target : (pc + 'd4);
	uop_wb.br_pred = pred;
	uop_wb.bpu_idx = bpu_idx;
	uop_wb.asi = 8'h0b;
	uop_wb.cache_act = CA_NONE;
`ifdef ENABLE_CYCLE_ACCOUNTING
	uop_wb.fetch_cycle = fetch_cycle;
`endif
	uop_wb.is_int = 1'b1;
	uop_wb.srcA = w_rs1;
	uop_wb.srcA_valid = 1'b1;
	uop_wb.dst = w_rd;
	uop_wb.dst_valid = w_wr_rd;
	if(!w_wr_rd)
	  begin
	     /* rs1 = rd = x0: no effect */
	     uop_wb.op = NOP;
	     uop_wb.is_int = 1'b0;
	     uop_wb.srcA_valid = 1'b0;
	  end
	if(pred)
	  begin
	     uop_wb.serializing_op = 1'b1;
	     uop_wb.br_type = BT_NOTBR;
	  end
     end // always_comb


endmodule // decode_uisa

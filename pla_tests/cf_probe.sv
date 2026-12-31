`include "machine.vh"
`include "rob.vh"
`include "uop.vh"
`include "fe_seq.vh"
`include "pla68k_imm.vh"
`include "pla68k_cf.vh"

/* cf_probe: one field row of the PLA for one instruction, through the path
 * the field-form decode took (pla_sub, pla_resolve, fe_fields_dec,
 * uisa_uop as fe.sv instantiates it): the core uops, for
 * gen_cf.cc's core-row build.  Part 0 is uisa_uop's uop, part 1 its uop_wb
 * (a writeback store's base update: eoi0 clear).  t* are cf_strip(keep) of
 * each, p* the same with a BTB false hit's serialization (cf_pser); the
 * register / immediate / instruction fields come out on their own. */
module cf_probe(input logic [PLA_ROW_W-1:0] row,
		input logic [15:0] op,
		input logic [63:0] w,
		input logic [31:0] pc,
		input logic [31:0] npc,
		input logic [31:0] ptgt,
		input logic pred,
		input logic [`LG_BPU_TBL_SZ-1:0] bpu,
		input logic [8:0] keep,
		/* S7: the row is an access with its base's addi folded in, whose
		 * immediate it holds: 1 post (address rs1), 2 pre (rs1 + it) */
		input logic [1:0] fmode,
		output logic fold_en,   /* this build folds (machine.vh ENABLE_FOLD) */
		output logic [$bits(uop_t)-1:0] t0, output logic [$bits(uop_t)-1:0] t1,
		output logic [$bits(uop_t)-1:0] p0, output logic [$bits(uop_t)-1:0] p1,
		/* the fields cf_strip always zeroes, as all ones */
		output logic [$bits(uop_t)-1:0] marker,
		output logic [31:0] ubits, output logic [7:0] lgprf,
		output logic [6*`LG_PRF_ENTRIES-1:0] regs0, output logic [6*`LG_PRF_ENTRIES-1:0] regs1,
		output logic [47:0] imms0, output logic [47:0] imms1,
		output logic [95:0] ins0, output logic [95:0] ins1,
		output logic br_pred0, output logic br_pred1,
		output logic [`LG_BPU_TBL_SZ-1:0] bpu0, output logic [`LG_BPU_TBL_SZ-1:0] bpu1,
		output logic eoi0,
		output logic [5:0] s_rd, output logic [5:0] s_rs1, output logic [5:0] s_rs2,
		output logic [31:0] s_imm, output logic [9:0] s_op);
   pla_row_t r;
   pla_uop_t s;
   logic [31:0] imm;
   uisa_pkg::uisa_dec_t d;
   uop_t u, wb, cc, m;
   always_comb
     begin
	r = pla_row_t'(row);
	s = pla_xsub(r, op, w[15:0]);
	imm = pla_resolve(s.ik, s.ioff, s.imm, op, w);
	d = fe_fields_dec(uisa_pkg::uisa_op_t'(s.op), s.rd, s.rs1, s.rs2, (fmode == 2'd1) ? 32'd0 : imm);
     end
`ifdef ENABLE_FOLD
   assign fold_en = 1'b1;
`else
   assign fold_en = 1'b0;
`endif
   uisa_uop #(.GUEST_JR(1)) c (.xflush(1'b0), .xflush_op(II), .iacc_exc(1'b0), .iacc_mmu('0),
			       .gidx_valid(1'b0), .gidx(5'd0), .dec(d), .raw_insn(32'd0),
			       .pc(pc), .npc(npc), .pred(pred), .pred_target(ptgt),
			       .bpu_idx(bpu), .fold(fold_en), .bwb(fmode != 2'd0), .binc(imm[15:0]), .ix(4'd0),
			       .csp(3'd1), .crack(6'd0),
`ifdef ENABLE_CYCLE_ACCOUNTING
			       .fetch_cycle(64'd0),
`endif
			       .uop(u), .uop_wb(wb), .uop_c(cc));
   always_comb
     begin
	t0 = cf_strip(u, keep);
	t1 = cf_strip(wb, keep);
	p0 = cf_pser(cf_strip(u, keep));
	p1 = cf_pser(cf_strip(wb, keep));
	/* the simulation-only fields (synthesis's uop_t has none of them) */
	m = '0;
`ifdef VERILATOR
	m.raw_insn = '1;
	m.clear_id = '1;
`endif
`ifdef ENABLE_CYCLE_ACCOUNTING
	m.fetch_cycle = '1;
`endif
	marker = m;
	ubits = $bits(uop_t);
	lgprf = `LG_PRF_ENTRIES;
	regs0 = {u.srcA, u.srcB, u.srcC, u.srcD, u.dst, u.bdst};
	regs1 = {wb.srcA, wb.srcB, wb.srcC, wb.srcD, wb.dst, wb.bdst};
	imms0 = {u.imm, u.jmp_imm, u.binc};
	imms1 = {wb.imm, wb.jmp_imm, wb.binc};
	ins0 = {u.pc, u.npc, u.pred_target};
	ins1 = {wb.pc, wb.npc, wb.pred_target};
	br_pred0 = u.br_pred;
	br_pred1 = wb.br_pred;
	bpu0 = u.bpu_idx;
	bpu1 = wb.bpu_idx;
	eoi0 = u.eoi;
	s_rd = s.rd;
	s_rs1 = s.rs1;
	s_rs2 = s.rs2;
	s_imm = imm;
	s_op = s.op;
     end
endmodule

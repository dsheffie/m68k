`include "machine.vh"
`include "rob.vh"
`include "uop.vh"

/* decode_uisa: an instruction word -> its uops.  encoding -> fields and
 * attributes is the generated uisa_pkg::uisa_decode; fields -> uop is uisa_uop
 * (uisa_uop.sv), which a front end that delivers decoded fields (fe.sv) uses
 * directly.  A uisa instruction is 4 bytes: its fall-through is pc + 4. */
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
		   crack,
		   fold,
`ifdef ENABLE_CYCLE_ACCOUNTING
		   fetch_cycle,
`endif
		   uop,
		   uop_wb,
		   uop_c);
   import uisa_pkg::*;
   input logic			xflush;
   input opcode_t		xflush_op;
   input logic			iacc_exc;
   input			mmu_fault_t iacc_mmu;
   input logic			gidx_valid;
   input logic [4:0]		gidx;
   input logic [31:0]		insn;
   input logic [`M_WIDTH-1:0]	pc;
   input logic			pred;
   input logic [`M_WIDTH-1:0]	pred_target;
   input logic [`LG_BPU_TBL_SZ-1:0] bpu_idx;
   input logic [2:0]		csp;
   input logic [5:0]		crack;
   input logic			fold;   /* S7: writeback stores as one uop (uisa_uop.sv) */
`ifdef ENABLE_CYCLE_ACCOUNTING
   input logic [63:0]		fetch_cycle;
`endif
   output			uop_t uop;
   output			uop_t uop_wb;
   output			uop_t uop_c;

   uisa_dec_t t_dec;
   always_comb
     begin
	t_dec = uisa_decode(insn);
	/* the guest uops of the 68k front end's that the core runs as they are
	 * (uisa_uop.sv): illegal in a native program, as every guest branch is */
	if((t_dec.op == UISA_GPUSHR) | ((t_dec.op >= UISA_GDB_T) & (t_dec.op <= UISA_GDB_LE)))
	  begin
	     t_dec.op = UISA_ILLEGAL;
	  end
     end

   uisa_uop u (
	       .xflush(xflush),
	       .xflush_op(xflush_op),
	       .iacc_exc(iacc_exc),
	       .iacc_mmu(iacc_mmu),
	       .gidx_valid(gidx_valid),
	       .gidx(gidx),
	       .dec(t_dec),
	       .raw_insn(insn),
	       .pc(pc),
	       .npc(pc + 'd4),
	       .pred(pred),
	       .pred_target(pred_target),
	       .bpu_idx(bpu_idx),
	       .csp(csp),
	       .crack(crack),
	       .fold(fold),
	       .bwb(1'b0),
	       .binc(16'd0),
	       .ix(4'd0),
`ifdef ENABLE_CYCLE_ACCOUNTING
	       .fetch_cycle(fetch_cycle),
`endif
	       .uop(uop),
	       .uop_wb(uop_wb),
	       .uop_c(uop_c));

endmodule // decode_uisa

`include "machine.vh"
`include "rob.vh"
`include "uop.vh"

/* fe_uisa: the uisa-mode decode front end.  It sits between the l1i (fetched
 * instruction words, insn_fetch_t) and the core's decode queue (core.sv
 * r_dq), and turns up to two fetched instructions a cycle into up to two
 * uops a cycle.  Everything decode-time lives here:
 *
 *   - the two decoders (decode_uisa dec0 / dec1) and the test-only uop
 *     cracking they apply (crack_mode, uop.vh CRACK_*)
 *   - flow sequencing: a two-uop instruction (uop_wb) is offered as a pair; a
 *     three-uop one (uop_wb.eoi clear, uop_c) as a pair and then its last uop
 *     alone (r_crack_step)
 *   - the decode-side millicode return stack depth (r_dec_csp)
 *   - the rdg/wrg guest register index of a replayed instruction (r_gidx)
 *   - the replacement of the next instruction by an external cache flush op
 *     (xflush) and the fetch-fault (iacc) decode
 *   - the injection of a trap's TRAP_L1/TRAP_L2 pair, or an NF skip's stand-in
 *     NOP, ahead of the handler (r_trap_inj)
 *   - the instruction-side acks to the l1i (insn_ack / insn_ack_two)
 *
 * A front end that delivers uop_t directly (a C++ one through DPI) presents
 * the same fe_* / be_* interface to the core.
 *
 * Lane protocol (to core.sv): lane 0 (uop0) and lane 1 (uop1) are offered
 * with uop0_valid / uop1_valid; lane 1 is offered only with lane 0.
 * uop_pair says the two lanes are one flow: the decode queue takes both or
 * neither.  The core answers in the same cycle with dq_ack0 / dq_ack1 (the
 * queue has room and takes the lane; dq_ack1 implies dq_ack0).  dq_clear (the
 * queue is cleared: a restart / flush) overrides the acks: nothing is written,
 * and this module's speculative decode state (r_crack_step, r_dec_csp) resets.
 */
module fe_uisa(clk,
	       reset,
	       crack_mode,
	       /* l1i -> front end */
	       insn,
	       insn_valid,
	       insn_ack,
	       insn_two,
	       insn_valid_two,
	       insn_ack_two,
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
	       be_exc_pc);
   import uisa_pkg::*;

   input logic clk;
   input logic reset;
   /* test-only uop cracking: [5:0] decode_uisa.sv's (uop.vh CRACK_*), [13:6]
    * the long-flow pads (below; uop.vh CRACK_PRE_LO / CRACK_POST_LO) */
   input logic [15:0] crack_mode;   /* [14]: S7 fold (uop.vh CRACK_FOLD_UISA) */

   input insn_fetch_t insn;
   input logic	      insn_valid;
   output logic	      insn_ack;
   input insn_fetch_t insn_two;
   input logic	      insn_valid_two;
   output logic	      insn_ack_two;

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

   uop_t t_dec_uop, t_dec_uop2;
   /* a two-uop instruction (decode_uisa.sv: a writeback store, uop.eoi clear)
    * is offered from dec0 as a pair, filling both decode-queue slots; one in
    * dec1 waits for the next cycle, when it is in dec0.  The flow is then
    * always whole and contiguous in the queue: a clear drops all of it, and an
    * interrupt (a decode-time replacement of the instruction) never splits it. */
   uop_t t_dec_wb_uop, t_dec_wb_uop2;
   wire w_crack0 = !t_dec_uop.eoi;
   wire w_crack1 = !t_dec_uop2.eoi;
   /* a three-uop instruction (decode_uisa.sv test-only crack: uop_wb.eoi clear,
    * uop_c last) takes two pushes from dec0: the first two uops (r_crack_step
    * set, the instruction not acked), then uop_c alone with the ack.  Nothing
    * is pushed between them and the xflush replacement is held off (dec0
    * .xflush), so the flow stays whole and contiguous; a queue clear drops the
    * partial flow and the step (the instruction is refetched). */
   uop_t t_dec_c_uop, t_dec_c_uop2;
   wire w_crack3 = w_crack0 & !t_dec_wb_uop.eoi;
   logic r_crack_step, n_crack_step;

   /* test-only long flows (crack_mode[13:6], top.cc --crack-pre / --crack-post;
    * FLOW_MAX, machine.vh): an instruction dec0 decodes into one plain ALU uop
    * (U_ALU with a destination) or one guest load (uisa space gd / gp / ga), not
    * serializing and not a branch, is offered as a flow of PRE pads, its uop,
    * then POST pads, one uop a cycle in lane 0 (r_long_step counts the pushes;
    * the instruction is acked with the last).  A pad is tmp = tmp + 0
    * (UISA_CRACK_TMP, not compared by the co-sim), so the flow computes the
    * instruction's result and nothing else; the uop's own eoi moves to the last
    * pad.  As for the three-uop flows, nothing is pushed between the pushes and
    * the xflush replacement is held off; a queue clear drops the partial flow
    * and the step. */
   wire [3:0] w_long_pre = crack_mode[`CRACK_PRE_LO +: 4];
   wire [3:0] w_long_post = crack_mode[`CRACK_POST_LO +: 4];
   wire [4:0] w_long_last = {1'b0, w_long_pre} + {1'b0, w_long_post};   /* the last push's step */
   wire w_long_ld = t_dec_uop.is_mem & !t_dec_uop.is_store & (t_dec_uop.usp != 2'd0) & !t_dec_uop.u_src_valid;
   wire w_long0 = (w_long_last != 5'd0) & t_dec_uop.eoi & !t_dec_uop.serializing_op &
		  !t_dec_uop.is_br & !t_dec_uop.oldest_first & t_dec_uop.dst_valid &
		  ((t_dec_uop.op == U_ALU) | w_long_ld);
   logic [3:0] r_long_step, n_long_step;
   uop_t t_long_uop;
   always_comb
     begin
	uop_t t_pad;
	/* the pad: on the instruction's addi template (uop_wb: its pc, npc and
	 * prediction fields) */
	t_pad = t_dec_wb_uop;
	t_pad.op = U_ALU;
	t_pad.uisa_op = UISA_ADDI;
	t_pad.is_int = 1'b1;
	t_pad.is_mem = 1'b0;
	t_pad.is_store = 1'b0;
	t_pad.srcA = `LG_PRF_ENTRIES'(`UISA_CRACK_TMP);
	t_pad.srcA_valid = 1'b1;
	t_pad.srcB_valid = 1'b0;
	t_pad.dst = `LG_PRF_ENTRIES'(`UISA_CRACK_TMP);
	t_pad.dst_valid = 1'b1;
	t_pad.imm = 'd0;
	t_pad.jmp_imm = 'd0;
	t_pad.serializing_op = 1'b0;
	t_pad.br_type = BT_NONE;
	t_pad.in_flow = 1'b1;
	t_pad.flow_nf = (r_long_step != 4'd0);
	t_pad.eoi = ({1'b0, r_long_step} == w_long_last);
	t_long_uop = t_pad;
	if(r_long_step == w_long_pre)
	  begin
	     t_long_uop = t_dec_uop;
	     t_long_uop.eoi = (w_long_post == 4'd0);
	     t_long_uop.in_flow = 1'b1;
	     t_long_uop.flow_nf = (r_long_step != 4'd0);
	  end
     end

   /* trap / NF-skip injection (core.sv w_take_trap / w_nf_skip, at its
    * ARCH_FAULT): the next uops into the (then empty) decode queue are the
    * trap's TRAP_L1/TRAP_L2 pair, or an NF skip's NOP stand-in */
   logic r_trap_inj, n_trap_inj;
   logic r_nf_inj, n_nf_inj;
   assign fe_exc_pending = r_trap_inj;

   wire w_dec_ok = be_dec_active && !be_dec_hold && !r_trap_inj;

   /* TRAP_L1 / TRAP_L2: "sethi" the trapped pc / pc + 4 into %l1 / %l2 (r17 / r18),
    * in place (no register windows), pushed into the empty decode queue ahead of
    * the handler */
   function automatic uop_t trap_uop(input opcode_t op, input logic [`LG_PRF_ENTRIES-1:0] dst,
				     input logic [`M_WIDTH-1:0] v, input logic [`M_WIDTH-1:0] pc);
      uop_t u;
      begin
	 u = '0;
	 u.op = op;
	 u.dst = dst;
	 u.dst_valid = 1'b1;
	 u.is_int = 1'b1;
	 u.imm = v[15:0];
	 u.jmp_imm = v[31:16];
	 u.pc = pc;
	 u.npc = pc + 'd4;
	 u.eoi = (op != TRAP_L1);   /* TRAP_L2 ends the trap's flow */
	 trap_uop = u;
      end
   endfunction // trap_uop
   wire uop_t w_trap_uop1 = trap_uop(TRAP_L1, `LG_PRF_ENTRIES'(17), be_exc_pc, be_exc_pc);
   wire uop_t w_trap_uop2 = trap_uop(TRAP_L2, `LG_PRF_ENTRIES'(18), be_exc_pc + 'd4, be_exc_pc);
   /* an NF skip's stand-in for the skipped instruction: a NOP at its pc, which
    * retires in its place (so the checker steps it) with no architectural effect */
   function automatic uop_t nf_uop(input logic [`M_WIDTH-1:0] pc);
      uop_t u;
      begin
	 u = '0;
	 u.op = NOP;
	 u.eoi = 1'b1;
	 u.pc = pc;
	 u.npc = pc + 'd4;
	 nf_uop = u;
      end
   endfunction // nf_uop
   wire uop_t w_nf_uop = nf_uop(be_exc_pc);
   /* the injection goes in the first cycle decode runs (the queue is empty
    * then: it was cleared by the trap's restart) */
   wire w_trap_push = r_trap_inj & be_dec_active & !be_dq_clear;

   always_comb
     begin
	n_trap_inj = r_trap_inj & !w_trap_push;
	n_nf_inj = r_nf_inj & !w_trap_push;
	if(be_exc_req & be_exc_nf)
	  begin
	     n_trap_inj = 1'b1;
	     n_nf_inj = 1'b1;
	  end
	else if(be_exc_req)
	  begin
	     n_trap_inj = 1'b1;
	  end
     end
   always_ff@(posedge clk)
     begin
	r_trap_inj <= reset ? 1'b0 : n_trap_inj;
	r_nf_inj <= reset ? 1'b0 : n_nf_inj;
     end

   /* rdg/wrg (decode_uisa.sv): the U_GIDX first pass retires with the guest
    * register index (be_gidx_valid) and the instruction then replays (it
    * serialized, so the restart refetches it next).  Decode holds while it is
    * at the ROB head (be_dec_hold), so the replay decodes after the index is
    * latched here; the first decode of that pc takes it. */
   logic r_gidx_valid;
   logic [4:0] r_gidx;
   logic [`M_WIDTH-1:0] r_gidx_pc;
   wire w_gidx_0 = r_gidx_valid & (insn.pc == r_gidx_pc);
   wire w_gidx_1 = r_gidx_valid & (insn_two.pc == r_gidx_pc);
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_gidx_valid <= 1'b0;
	  end
	else if(be_gidx_valid)
	  begin
	     r_gidx_valid <= 1'b1;
	     r_gidx <= be_gidx;
	     r_gidx_pc <= be_gidx_pc;
	  end
	else if((insn_ack & w_gidx_0) | (insn_ack_two & w_gidx_1))
	  begin
	     r_gidx_valid <= 1'b0;
	  end
     end // always_ff@ (posedge clk)

   /* the millicode return stack depth (decode_uisa.sv: its entries are the
    * renamed arch registers 50..53).  r_dec_csp is the depth after every uop
    * the decode queue takes; the core keeps the retired depth (be_arch_csp,
    * this cycle's).  A clear of the decode queue (every restart / flush)
    * reloads the decode depth from the retired one; the registers themselves
    * recover through the RAT copy.  dec1 decodes with dec0's depth after it
    * (both are taken, or only dec0). */
   logic [2:0] r_dec_csp;
   function automatic logic [2:0] csp_delta(input opcode_t op, input br_type_t bt);
      begin
	 csp_delta = ((op == U_BR) && (bt == BT_CALL)) ? 3'd1 :
		     ((op == U_BR) && (bt == BT_RET)) ? 3'd7 : 3'd0;
      end
   endfunction
   wire [2:0] w_dec_csp1 = r_dec_csp + csp_delta(t_dec_uop.op, t_dec_uop.br_type);
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_dec_csp <= 3'd0;
	  end
	else if(be_dq_clear)
	  begin
	     r_dec_csp <= be_arch_csp;
	  end
	else if(be_dq_ack1)
	  begin
	     r_dec_csp <= w_dec_csp1 + csp_delta(fe_uop1.op, fe_uop1.br_type);
	  end
	else if(be_dq_ack0)
	  begin
	     r_dec_csp <= r_dec_csp + csp_delta(fe_uop0.op, fe_uop0.br_type);
	  end
     end // always_ff@ (posedge clk)

   decode_uisa dec0 (
		     /* not between the pushes of a three-uop flow (r_crack_step):
		      * the flow's last uop must come from the same decode */
		     .xflush(be_xflush_req & !r_crack_step & (r_long_step == 4'd0)),
		     .xflush_op(be_xflush_op),
		     .iacc_exc(insn.tlb_miss | insn.bad_va),
		     .iacc_mmu(insn.mmu),
		     .gidx_valid(w_gidx_0),
		     .gidx(r_gidx),
		     .insn(insn.data),
		     .pc(insn.pc),
		     .pred(insn.pred),
		     .pred_target(insn.pred_target),
		     .bpu_idx(insn.bpu_idx),
		     .csp(r_dec_csp),
		     .crack(crack_mode[5:0]),
		     .fold(crack_mode[`CRACK_FOLD_UISA]),
`ifdef ENABLE_CYCLE_ACCOUNTING
		     .fetch_cycle(insn.fetch_cycle),
`endif
		     .uop(t_dec_uop),
		     .uop_wb(t_dec_wb_uop),
		     .uop_c(t_dec_c_uop));

   decode_uisa dec1 (
		     .xflush(be_xflush_req),
		     .xflush_op(be_xflush_op),
		     .iacc_exc(insn_two.tlb_miss | insn_two.bad_va),
		     .iacc_mmu(insn_two.mmu),
		     .gidx_valid(w_gidx_1),
		     .gidx(r_gidx),
		     .insn(insn_two.data),
		     .pc(insn_two.pc),
		     .pred(insn_two.pred),
		     .pred_target(insn_two.pred_target),
		     .bpu_idx(insn_two.bpu_idx),
		     .csp(w_dec_csp1),
		     .crack(crack_mode[5:0]),
		     .fold(crack_mode[`CRACK_FOLD_UISA]),
`ifdef ENABLE_CYCLE_ACCOUNTING
		     .fetch_cycle(insn_two.fetch_cycle),
`endif
		     .uop(t_dec_uop2),
		     .uop_wb(t_dec_wb_uop2),   /* unused: dec1 never pushes a flow */
		     .uop_c(t_dec_c_uop2));

   /* what the lanes carry this cycle (none of it depends on the decode
    * queue's occupancy: the core's acks do) */
   typedef enum logic [2:0] {
      LANE_NONE,
      LANE_TRAP,        /* the trap pair / NF-skip NOP */
      LANE_CRACK_LAST,  /* a three-uop instruction's last uop (insn_ack) */
      LANE_CRACK_FIRST, /* a three-uop instruction's first two uops (no insn_ack) */
      LANE_FLOW2,       /* a two-uop instruction: both lanes (insn_ack, not insn_ack_two) */
      LANE_LONG,        /* a test-only long flow's uop (insn_ack with the last) */
      LANE_INSNS        /* one or two single-uop instructions */
   } lane_t;
   lane_t t_lane;

   always_comb
     begin
	t_lane = LANE_NONE;
	fe_uop0 = t_dec_uop;
	fe_uop1 = t_dec_uop2;
	fe_uop0_valid = 1'b0;
	fe_uop1_valid = 1'b0;
	fe_uop_pair = 1'b0;
	if(r_trap_inj & be_dec_active)
	  begin
	     t_lane = LANE_TRAP;
	     fe_uop0_valid = 1'b1;
	     if(r_nf_inj)
	       begin
		  fe_uop0 = w_nf_uop;
	       end
	     else
	       begin
		  fe_uop0 = w_trap_uop1;
		  fe_uop1 = w_trap_uop2;
		  fe_uop1_valid = 1'b1;
		  fe_uop_pair = 1'b1;
	       end
	  end
	else if(insn_valid && w_long0 && !r_crack_step && w_dec_ok)
	  begin
	     t_lane = LANE_LONG;
	     fe_uop0 = t_long_uop;
	     fe_uop0_valid = 1'b1;
	  end
	else if(insn_valid && r_crack_step && w_dec_ok)
	  begin
	     t_lane = LANE_CRACK_LAST;
	     fe_uop0 = t_dec_c_uop;
	     fe_uop0_valid = 1'b1;
	  end
	else if(insn_valid && w_crack3 && !r_crack_step && w_dec_ok)
	  begin
	     t_lane = LANE_CRACK_FIRST;
	     fe_uop1 = t_dec_wb_uop;
	     fe_uop0_valid = 1'b1;
	     fe_uop1_valid = 1'b1;
	     fe_uop_pair = 1'b1;
	  end
	else if(insn_valid && w_crack0 && !w_crack3 && !r_crack_step && !be_dec_hold)
	  begin
	     t_lane = LANE_FLOW2;
	     fe_uop1 = t_dec_wb_uop;
	     fe_uop0_valid = 1'b1;
	     fe_uop1_valid = 1'b1;
	     fe_uop_pair = 1'b1;
	  end
	else if(insn_valid && !w_crack0 && !be_dec_hold)
	  begin
	     t_lane = LANE_INSNS;
	     fe_uop0_valid = 1'b1;
	     fe_uop1_valid = insn_valid_two && !w_crack1;
	  end
     end // always_comb

   /* the l1i's instructions: taken whole (a flow's last uop is in the
    * queue), and only while decode runs (be_dec_active, no hold, no
    * injection pending).  Not gated by be_dq_clear: an instruction the
    * cleared queue drops is refetched by the restart. */
   assign insn_ack = be_dq_ack0 && w_dec_ok && (t_lane != LANE_CRACK_FIRST) &&
		     !((t_lane == LANE_LONG) && ({1'b0, r_long_step} != w_long_last));
   assign insn_ack_two = be_dq_ack1 && w_dec_ok && (t_lane == LANE_INSNS);

   always_comb
     begin
	n_crack_step = r_crack_step;
	if(be_dq_clear)
	  begin
	     n_crack_step = 1'b0;
	  end
	else if(be_dq_ack0 && (t_lane == LANE_CRACK_LAST))
	  begin
	     n_crack_step = 1'b0;
	  end
	else if(be_dq_ack0 && (t_lane == LANE_CRACK_FIRST))
	  begin
	     n_crack_step = 1'b1;
	  end
     end
   always_ff@(posedge clk)
     begin
	r_crack_step <= reset ? 1'b0 : n_crack_step;
     end

   always_comb
     begin
	n_long_step = r_long_step;
	if(be_dq_clear)
	  begin
	     n_long_step = 4'd0;
	  end
	else if(be_dq_ack0 && (t_lane == LANE_LONG))
	  begin
	     n_long_step = ({1'b0, r_long_step} == w_long_last) ? 4'd0 : (r_long_step + 4'd1);
	  end
     end
   always_ff@(posedge clk)
     begin
	r_long_step <= reset ? 4'd0 : n_long_step;
     end

`ifdef VERILATOR
   /* the interface invariants this module relies on */
   always_ff@(negedge clk)
     begin
	if(!reset)
	  begin
	     /* the trap injection goes into the empty queue: it is always taken */
	     if(w_trap_push && !(be_dq_ack0 && (r_nf_inj || be_dq_ack1)))
	       begin
		  $display("[FE] trap injection not taken by the decode queue");
		  $finish;
	       end
	     /* one exception at a time: the core cannot fault again before the
	      * injection is in (the ROB is empty until it is) */
	     if(be_exc_req && r_trap_inj)
	       begin
		  $display("[FE] exception request with an injection pending");
		  $finish;
	       end
	     /* a long flow's later pushes are of the same instruction */
	     if((r_long_step != 4'd0) && insn_valid && be_dec_active && !w_long0)
	       begin
		  $display("[FE] long-flow step without its instruction");
		  $finish;
	       end
	     /* a three-uop instruction's second push is of the same instruction */
	     if(r_crack_step && insn_valid && be_dec_active && !w_crack3)
	       begin
		  $display("[FE] crack step without its three-uop instruction");
		  $finish;
	       end
	  end
     end
`endif

endmodule // fe_uisa

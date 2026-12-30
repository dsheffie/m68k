`include "machine.vh"
`include "fe_seq.vh"
`include "pla68k_imm.vh"

/* uop_seq: the 68k front end's uop sequencer (docs/FE68K_RTL.md "The uop
 * sequencer and backpressure", slice R1).
 *
 * A step pointer, not a uop FIFO: (r_head, r_step) names the next field uop
 * to offer, the step-th uop of the flow in slot r_head.  A flow is one ICQ
 * instruction: a PLA flow, one millicode word (or its entry sequence), one
 * long-flow chunk; its last uop has eoi.  Each cycle two lanes are offered
 * from the pointer -- lane 1 is the next uop of the same flow, or the first
 * of the next flow -- and the acks advance it by 0, 1 or 2.
 *
 *   rewind   be_dq_clear without a restart: the queue dropped the open
 *            flow's first uops, so the step goes back to 0 (the flow stays in
 *            its slot until its eoi uop is taken)
 *   restart  a new restart_valid (the level is held past the ack, so it is
 *            taken once: fe68k.cc restart_held) drops every flow, and the
 *            flows handed over the cycle before (the model cleared its queue)
 *
 * R1: the flow slots stand in for the flow sources.  The C++ model (fe68k.cc)
 * still decodes, and hands over up to two whole flows a cycle (hand_*: fe
 * registers them, the decode output register), no more than free_slots; R2-R4
 * replace the slots with the millicode ROM, the PLA templates and the
 * long-flow ROM behind this same pointer.  free_slots counts what this
 * cycle's writes (hand_n) will take, so it needs no ack from this cycle.
 *
 * PLA slice: a flow handed as a PLA record (hand_pla: fe_seq.vh pla_rec_t)
 * has no uops in its slot; its uops are the PLA ROM's rows (pla68k_rows.sv)
 * at the record's base + step, their registers and immediate filled in from
 * the opword and extension words (pla_sub, pla_resolve) and their opcodes
 * lowered (pla_lower_op).
 *
 * Timing (FE68K_RTL.md "Uop sequencer timing"): the lanes and pair are
 * flops; the core's acks only choose them.  The ROM reads ahead: each cycle
 * the walk names the six positions from the registered pointer (W: the
 * pointer, or the rewound one) and reads their rows (three dual-port
 * copies).  The next cycle the pointer is W + r_a (r_a: the acks' advance,
 * 0..2), so its positions +0..+3 are walk positions r_a..r_a+3: those four
 * are expanded (the candidates), and the acks pick the next lanes from
 * them, candidates adv and adv+1.  The cost is a cycle: a flow handed this
 * cycle is walked next cycle and offered the one after (fe68k.cc vis), and
 * a rewind's lanes are idle for a cycle. */
module uop_seq(clk, reset, ack0, ack1, dq_clear, restart_valid,
	       hand_n, hand_len, hand_uop, hand_pla, hand_rec, free_slots, lane, pair);
   localparam LG_NS = 2;
   localparam NS = 1 << LG_NS;
   localparam FM = `FLOW_MAX;
   input logic clk;
   input logic reset;
   /* field lane 0 / 1 taken this cycle (ack1 only with ack0) */
   input logic ack0;
   input logic ack1;
   input logic dq_clear;
   input logic restart_valid;
   /* the flows written this cycle: hand_n of them, oldest first */
   input logic [1:0] hand_n;
   input logic [3:0] hand_len[2];
   input fe_lane_t hand_uop[2][FM];
   input logic hand_pla[2];
   input pla_rec_t hand_rec[2];
   output logic [LG_NS:0] free_slots;
   output fe_lane_t lane[2];
   output logic pair;

   fe_lane_t r_slot[NS][FM], n_slot[NS][FM];
   logic [3:0] r_len[NS], n_len[NS];
   logic r_pla[NS], n_pla[NS];
   pla_rec_t r_rec[NS], n_rec[NS];
   logic [LG_NS:0] r_head, n_head, r_tail, n_tail;
   logic [2:0] r_step, n_step;
   logic r_held, n_held;
   fe_lane_t r_lane[2], n_lane[2];
   logic r_pair, n_pair;
   /* the read-ahead walk: position k's slot and step from W, whether it
    * holds a uop (registered with the ROM's reads), and r_a, the pointer's
    * advance past W */
   localparam NW = 6;
   logic [LG_NS:0] t_wh[NW];
   logic [2:0] t_ws[NW];
   logic t_wv[NW];
   logic [PLA_ROW_A-1:0] t_ra[NW];
   logic r_wv[NW], n_wv[NW];
   logic [LG_NS-1:0] r_wslot[NW], n_wslot[NW];
   logic [2:0] r_wstep[NW], n_wstep[NW];
   logic [1:0] r_a, n_a;
   pla_row_t w_row[NW];
   /* the candidates: the pointer's positions +0..+3, expanded */
   fe_lane_t t_cand[4];
   logic [2:0] t_ck;
   logic [1:0] t_adv;
   logic t_rew;

   logic t_restart;
   logic [LG_NS:0] t_h1, t_h2;
   logic [2:0] t_s1, t_s2;

   assign lane = r_lane;
   assign pair = r_pair;

   generate
      for(genvar g = 0; g < NW / 2; g++)
	begin : ra
	   pla68k_rows rows(.clk(clk), .en(1'b1), .a0(t_ra[2 * g]), .a1(t_ra[2 * g + 1]),
			    .q0(w_row[2 * g]), .q1(w_row[2 * g + 1]));
	end
   endgenerate

   /* lowering's renames (fe68k_scope.hh lower): the guest branches */
   function automatic uisa_pkg::uisa_op_t pla_lower_op(input logic [9:0] op);
      begin
	 if(op == 10'(uisa_pkg::UISA_GBCC_T))
	   pla_lower_op = uisa_pkg::UISA_JAL;
	 else if(op == 10'(uisa_pkg::UISA_GB_U))
	   pla_lower_op = uisa_pkg::UISA_B_U;
	 else if(op == 10'(uisa_pkg::UISA_GBZ))
	   pla_lower_op = uisa_pkg::UISA_B_EQ;
	 else if(op == 10'(uisa_pkg::UISA_GBNZ))
	   pla_lower_op = uisa_pkg::UISA_B_NE;
	 else if(op > 10'(uisa_pkg::UISA_GBCC_T) && op <= 10'(uisa_pkg::UISA_GBCC_LE))
	   pla_lower_op = uisa_pkg::uisa_op_t'(op - 10'(uisa_pkg::UISA_GBCC_T) + 10'(uisa_pkg::UISA_BCC_T));
	 else
	   pla_lower_op = uisa_pkg::uisa_op_t'(op);
      end
   endfunction

   /* the step-th uop of a PLA record, from its row */
   function automatic fe_lane_t pla_lane(input pla_row_t row, input pla_rec_t rec, input logic [2:0] step);
      fe_lane_t l;
      pla_uop_t u;
      logic last;
      begin
	 u = pla_sub(row, rec.op);
	 last = (step + 3'd1) == rec.len;
	 l = '0;
	 l.valid = 1'b1;
	 l.op = pla_lower_op(u.op);
	 l.rd = u.rd;
	 l.rs1 = u.rs1;
	 l.rs2 = u.rs2;
	 l.imm = pla_resolve(u.ik, u.ioff[2:0], u.imm, rec.op, rec.w);
	 l.pc = rec.pc;
	 l.npc = rec.npc;
	 l.eoi = last;
	 l.iend = last;
	 l.pred = last & rec.pred;
	 l.ptgt = last ? rec.ptgt : rec.npc;
	 l.bpu = last ? rec.bpu : '0;
	 l.tag = rec.tag + {61'd0, step};
	 pla_lane = l;
      end
   endfunction
   assign free_slots = (LG_NS+1)'(NS) - (r_tail - r_head) - (LG_NS+1)'(hand_n);

   function automatic fe_lane_t idle_lane();
      fe_lane_t l;
      begin
	 l = '0;
	 l.eoi = 1'b1;
	 idle_lane = l;
      end
   endfunction

   /* the position after (h, s) in a flow of len uops */
   function automatic logic [LG_NS+3:0] adv(input logic [LG_NS:0] h, input logic [2:0] s, input logic [3:0] len);
      begin
	 adv = ((4'd1 + {1'b0, s}) == len) ? {h + 1'b1, 3'd0} : {h, s + 3'd1};
      end
   endfunction

   always_comb
     begin
	for(int i = 0; i < NS; i++)
	  begin
	     n_len[i] = r_len[i];
	     n_pla[i] = r_pla[i];
	     n_rec[i] = r_rec[i];
	     for(int k = 0; k < FM; k++)
	       begin
		  n_slot[i][k] = r_slot[i][k];
	       end
	  end
	n_held = restart_valid;
	t_restart = restart_valid & !r_held;
	/* the acks move the pointer past the lanes taken */
	{t_h1, t_s1} = adv(r_head, r_step, r_len[r_head[LG_NS-1:0]]);
	{t_h2, t_s2} = adv(t_h1, t_s1, r_len[t_h1[LG_NS-1:0]]);
	n_head = ack1 ? t_h2 : ack0 ? t_h1 : r_head;
	n_step = ack1 ? t_s2 : ack0 ? t_s1 : r_step;
	n_tail = r_tail;
	if(dq_clear)
	  begin
	     n_step = 3'd0;
	  end
	if(t_restart)
	  begin
	     n_head = '0;
	     n_tail = '0;
	     n_step = 3'd0;
	  end
	else
	  begin
	     for(int i = 0; i < 2; i++)
	       begin
		  if(2'(i) < hand_n)
		    begin
		       n_len[n_tail[LG_NS-1:0]] = hand_len[i];
		       n_pla[n_tail[LG_NS-1:0]] = hand_pla[i];
		       n_rec[n_tail[LG_NS-1:0]] = hand_rec[i];
		       for(int k = 0; k < FM; k++)
			 begin
			    n_slot[n_tail[LG_NS-1:0]][k] = hand_uop[i][k];
			 end
		       n_tail = n_tail + 1'b1;
		    end
	       end
	  end
	/* the candidates: the pointer's positions +0..+3, walk positions
	 * r_a.. of last cycle's walk (its rows are the ROMs' output registers) */
	for(int j = 0; j < 4; j++)
	  begin
	     t_ck = 3'(r_a) + 3'(j);
	     t_cand[j] = idle_lane();
	     if(r_wv[t_ck])
	       begin
		  t_cand[j] = r_pla[r_wslot[t_ck]] ? pla_lane(w_row[t_ck], r_rec[r_wslot[t_ck]], r_wstep[t_ck]) :
			      r_slot[r_wslot[t_ck]][r_wstep[t_ck]];
	       end
	  end
	/* the next cycle's lanes: the acks pick them; a rewind's (the rewound
	 * positions are behind the candidates) and a restart's are idle */
	t_adv = ack1 ? 2'd2 : ack0 ? 2'd1 : 2'd0;
	t_rew = dq_clear & (r_step != 3'd0);
	n_lane[0] = t_cand[t_adv];
	n_lane[1] = t_cand[t_adv + 2'd1];
	n_pair = n_lane[1].valid & !n_lane[0].eoi;
	if(t_restart | t_rew)
	  begin
	     n_lane[0] = idle_lane();
	     n_lane[1] = idle_lane();
	     n_pair = 1'b0;
	  end
	/* the walk: six positions from W, the registered pointer (rewound: its
	 * flow's first uop), through the slots as this cycle's hands leave them;
	 * the acks do not reach it (they only set r_a) */
	t_wh[0] = t_restart ? '0 : r_head;
	t_ws[0] = (t_restart | dq_clear) ? 3'd0 : r_step;
	t_wv[0] = t_wh[0] != n_tail;
	for(int k = 1; k < NW; k++)
	  begin
	     {t_wh[k], t_ws[k]} = adv(t_wh[k - 1], t_ws[k - 1], n_len[t_wh[k - 1][LG_NS-1:0]]);
	     t_wv[k] = t_wv[k - 1] & (t_wh[k] != n_tail);
	  end
	for(int k = 0; k < NW; k++)
	  begin
	     n_wv[k] = t_wv[k];
	     n_wslot[k] = t_wh[k][LG_NS-1:0];
	     n_wstep[k] = t_ws[k];
	     t_ra[k] = PLA_ROW_A'(n_rec[t_wh[k][LG_NS-1:0]].base) + PLA_ROW_A'(t_ws[k]);
	  end
	n_a = (t_restart | dq_clear) ? 2'd0 : t_adv;
     end

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_head <= '0;
	     r_tail <= '0;
	     r_step <= 3'd0;
	     r_held <= 1'b0;
	     r_lane[0] <= idle_lane();
	     r_lane[1] <= idle_lane();
	     r_pair <= 1'b0;
	     r_a <= 2'd0;
	     for(int k = 0; k < NW; k++)
	       begin
		  r_wv[k] <= 1'b0;
	       end
	  end
	else
	  begin
	     r_head <= n_head;
	     r_tail <= n_tail;
	     r_step <= n_step;
	     r_held <= n_held;
	     r_lane[0] <= n_lane[0];
	     r_lane[1] <= n_lane[1];
	     r_pair <= n_pair;
	     r_a <= n_a;
	     for(int k = 0; k < NW; k++)
	       begin
		  r_wv[k] <= n_wv[k];
	       end
	  end
	for(int k = 0; k < NW; k++)
	  begin
	     r_wslot[k] <= n_wslot[k];
	     r_wstep[k] <= n_wstep[k];
	  end
	for(int i = 0; i < NS; i++)
	  begin
	     r_len[i] <= n_len[i];
	     r_pla[i] <= n_pla[i];
	     r_rec[i] <= n_rec[i];
	     for(int k = 0; k < FM; k++)
	       begin
		  r_slot[i][k] <= n_slot[i][k];
	       end
	  end
     end

`ifdef VERILATOR
   always_ff@(posedge clk)
     begin
	if(!reset && ((n_tail - n_head) > (LG_NS+1)'(NS)))
	  begin
	     $display("UOP_SEQ: %0d flows in %0d slots", n_tail - n_head, NS);
	     $stop;
	  end
	for(int i = 0; i < 2; i++)
	  begin
	     if(!reset && !t_restart && (2'(i) < hand_n) && hand_pla[i] && ({1'b0, hand_rec[i].len} != hand_len[i]))
	       begin
		  $display("UOP_SEQ: a PLA record of %0d uops (map) handed as %0d", hand_rec[i].len, hand_len[i]);
		  $stop;
	       end
	  end
	if(!reset && ((ack0 && !lane[0].valid) || (ack1 && (!ack0 || !lane[1].valid))))
	  begin
	     $display("UOP_SEQ: an ack with no uop offered (ack0 %b ack1 %b)", ack0, ack1);
	     $stop;
	  end
     end
`endif

endmodule // uop_seq

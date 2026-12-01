/* G2c / R3 (FE68K.md "G2", "fetch records"): the 68k front end's record
 * former and verify stage, the stage after the general decoder.  From the
 * window the decoder took (registered beside it, with the window's first
 * three blocks and stage A's speculative history), its decode pc, and the
 * decoder's length, route and class:
 *
 * G2c, the record: what the model hands dec68k for a PLA record (pla_rec_t's
 * body: the opword, STOP as MOVE #imm,SR; the four extension words, zero
 * past the length; pc; npc = pc + length), what fetch predicted for a branch
 * ending at npc (the block holding npc - 1 -- the window's first, second or
 * third, by the aligner's byte counts -- and its prediction record ending at
 * npc: rec_*), and a direct branch's target (dtgt: Bcc / BRA / BSR with an
 * 8-, 16- or 32-bit displacement, DBcc, JMP / JSR abs.W, abs.L or d16(PC)).
 *
 * R3, the verify stage (decode's branch policy, the model's decode_one; a
 * PLA or long flow's, the 68k stream's only branches):
 *   cls     the branch's class (BC_*): Bcc / DBcc a conditional, BRA an
 *           unconditional, BSR / JSR a call, JMP an unconditional when
 *           direct else an indirect, RTS a return -- or an indirect when the
 *           jump-return table (trn68k.sv, jr_*) has learned it is one
 *   check   fetch's record must be of that class: if not (a stale or aliased
 *           BTB entry) it is dropped, and a taken end there is undone (the
 *           block runs to its line's end: rs_* not taken)
 *   pred    the record's prediction; a predicted-taken direct branch to the
 *           wrong target goes to dtgt (rs_* taken, incl); with no record, an
 *           unconditional, a direct call or a return is predicted taken by
 *           decode (rs_* taken: dtgt, or the return stack's top at the
 *           branch, fetch68k's h_at; hop: the call's push, the return's pop)
 *   note    the record's view of the branch for retire (trn68k.sv): its
 *           record and end's parcel, class, prediction, whether fetch
 *           predicted it and its direction, indirect, a return
 * The blocks are fetch68k's blk_t (fe68k_blk.vh). */
module rec68k #(parameter BLK_W = 543) (input logic [3*BLK_W-1:0] blk,
				       input logic [310:0] spec,   /* stage A's speculative history (hist_t) */
				       input logic [175:0] win,    /* big-endian: the opword in [175:160] */
				       input logic [5:0]   n0,     /* the window's bytes from its first block */
				       input logic [5:0]   n1,     /* ... and its second */
				       input logic [31:0]  pc,
				       input logic [4:0]   len,
				       input logic [1:0]   route,  /* the decoder's (PDR_*) */
				       input logic [3:0]   pdcls,  /* the decoder's class (PD_*) */
				       input logic 	   jr_jump, /* the jump-return table: the RTS at npc is a jump */
				       output logic [15:0] op,
				       output logic [63:0] w,      /* extension word i in [16i +: 16] */
				       output logic [31:0] npc,
				       output logic 	   rec_v,
				       output logic [2:0]  rec_cls,
				       output logic 	   rec_tk,
				       output logic [31:0] rec_tgt,
				       output logic 	   dtgt_v,
				       output logic [31:0] dtgt,
				       /* R3 */
				       output logic [2:0]  cls,
				       output logic 	   direct,
				       output logic 	   pred,
				       output logic [31:0] ptgt,
				       output logic [1:0]  bi,      /* the block holding npc - 1 */
				       output logic 	   rs_v,    /* a resteer of block bi at npc */
				       output logic 	   rs_tk,
				       output logic [31:0] rs_tgt,
				       output logic 	   rs_incl,
				       output logic [1:0]  rs_hop,
				       output logic 	   bogus,   /* fetch's record was not this branch's */
				       output logic [4:0]  note_frec,
				       output logic [2:0]  note_slot,
				       output logic 	   note_btb,
				       output logic 	   note_pht,
				       output logic 	   note_ind,
				       output logic 	   note_rts);

   localparam NR = 4, RAS = 8;
   localparam BC_NONE = 3'd0, BC_COND = 3'd1, BC_UNCOND = 3'd2, BC_CALL = 3'd3, BC_RET = 3'd4, BC_IND = 3'd5;
   localparam PD_BCC = 4'd1, PD_BRA = 4'd2, PD_BSR = 4'd3, PD_JMP = 4'd4, PD_JSR = 4'd5, PD_RTS = 4'd6,
	      PD_DBCC = 4'd8;
   localparam PDR_PLA = 2'd0, PDR_LONG = 2'd1;

   `include "fe68k_blk.vh"

   blk_t 	     t_b;
   hist_t 	     t_h;
   logic [15:0]      t_w[5];
   logic [5:0] 	     t_e;
   logic [31:0]      t_end, t_d;
   logic [2:0] 	     t_c0;
   logic 	     t_have, t_flow;

   always_comb
     begin
	op = win[175:160];
	op = (op == 16'h4e72) ? 16'h46fc : op;   /* STOP runs as MOVE #imm,SR (fe68k.cc stop_as_move_sr) */
	for(int i = 0; i < 5; i++)
	  begin
	     t_w[i] = win[159 - 16 * i -: 16];
	  end
	for(int i = 0; i < 4; i++)
	  begin
	     w[16 * i +: 16] = (5'(2 + 2 * i) < len) ? t_w[i] : 16'd0;
	  end
	npc = pc + {27'd0, len};
	/* the block holding npc - 1, and its record ending at npc */
	t_e = {1'b0, len};
	bi = (t_e <= n0) ? 2'd0 : (t_e <= n0 + n1) ? 2'd1 : 2'd2;
	t_b = blk[BLK_W * bi +: BLK_W];
	rec_v = 1'b0;
	rec_cls = 3'd0;
	rec_tk = 1'b0;
	rec_tgt = 32'd0;
	note_slot = 3'(((npc - 32'd2) - t_b.line) >> 1);
	for(int r = 0; r < NR; r++)
	  begin
	     t_end = r_end(t_b, r);
	     if((3'(r) < t_b.nr) && (t_end == npc))
	       begin
		  rec_v = 1'b1;
		  rec_cls = t_b.rcls[r];
		  rec_tk = t_b.rtk[r];
		  rec_tgt = t_b.rtgt[r];
	       end
	  end
	/* a direct branch's target */
	t_d = 32'd0;
	dtgt_v = 1'b0;
	if(op[15:12] == 4'h6)
	  begin
	     dtgt_v = 1'b1;
	     t_d = (op[7:0] == 8'h00) ? {{16{t_w[0][15]}}, t_w[0]} : (op[7:0] == 8'hff) ? {t_w[0], t_w[1]} :
		   {{24{op[7]}}, op[7:0]};
	     t_d = t_d + 32'd2;
	  end
	else if((op & 16'hf0f8) == 16'h50c8)
	  begin
	     dtgt_v = 1'b1;
	     t_d = {{16{t_w[0][15]}}, t_w[0]} + 32'd2;
	  end
	else if(((op & 16'hff80) == 16'h4e80) && (op[5:3] == 3'd7) && (op[2:0] <= 3'd2))
	  begin
	     dtgt_v = 1'b1;
	     t_d = (op[2:0] == 3'd0) ? ({{16{t_w[0][15]}}, t_w[0]} - pc) : (op[2:0] == 3'd1) ? ({t_w[0], t_w[1]} - pc) :
		   ({{16{t_w[0][15]}}, t_w[0]} + 32'd2);
	  end
	dtgt = pc + t_d;

	/* ---- R3: the class, then decode's policy ---- */
	t_flow = (route == PDR_PLA) || (route == PDR_LONG);
	case(pdcls)
	  PD_BCC, PD_DBCC: t_c0 = BC_COND;
	  PD_BRA: t_c0 = BC_UNCOND;
	  PD_BSR, PD_JSR: t_c0 = BC_CALL;
	  PD_JMP: t_c0 = dtgt_v ? BC_UNCOND : BC_IND;
	  PD_RTS: t_c0 = BC_RET;
	  default: t_c0 = BC_NONE;
	endcase
	t_c0 = t_flow ? t_c0 : BC_NONE;
	direct = (t_c0 == BC_COND) || (t_c0 == BC_UNCOND) || ((t_c0 == BC_CALL) && dtgt_v);
	direct = direct && ((pdcls != PD_JSR && pdcls != PD_JMP) || dtgt_v);
	note_rts = (t_c0 == BC_RET);
	cls = (note_rts && jr_jump) ? BC_IND : t_c0;
	/* fetch's record must be this branch's */
	bogus = rec_v && (rec_cls != cls);
	t_have = rec_v && !bogus;
	rs_v = 1'b0;
	rs_tk = 1'b0;
	rs_tgt = 32'd0;
	rs_incl = 1'b0;
	rs_hop = 2'd0;
	if(bogus && t_b.taken && (t_b.fin == npc))
	  begin
	     rs_v = 1'b1;
	  end
	pred = 1'b0;
	ptgt = npc;
	note_btb = 1'b0;
	note_pht = 1'b0;
	t_h = h_at(hist_t'(spec), t_b, npc, 1'b0);
	if((cls != BC_NONE) && t_have)
	  begin
	     pred = rec_tk;
	     ptgt = rec_tk ? rec_tgt : npc;
	     note_btb = 1'b1;
	     note_pht = (rec_cls == BC_COND);
	     if(pred && direct && (ptgt != dtgt))
	       begin
		  ptgt = dtgt;
		  rs_v = 1'b1;
		  rs_tk = 1'b1;
		  rs_tgt = dtgt;
		  rs_incl = 1'b1;
	       end
	  end
	else if((cls == BC_UNCOND) || ((cls == BC_CALL) && direct) || (cls == BC_RET))
	  begin
	     pred = 1'b1;
	     ptgt = (cls == BC_RET) ? t_h.ras[t_h.tos] : dtgt;
	     rs_v = 1'b1;
	     rs_tk = 1'b1;
	     rs_tgt = ptgt;
	     rs_hop = (cls == BC_RET) ? 2'd2 : (cls == BC_CALL) ? 2'd1 : 2'd0;
	  end
	note_ind = (cls == BC_IND) || (((cls == BC_CALL) || (cls == BC_UNCOND)) && !direct);
	note_frec = t_b.frec;
     end
endmodule

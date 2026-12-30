/* The 68k front end's length -> align -> next pc loop (FE68K.md "Timing:
 * where to cut the front end"), as a pointer loop: the lengths are made
 * before the loop, so the loop is one 32:1 pick.
 *
 *   L1     a line's eight parcels, each sized as if an instruction began
 *          there (len68k: the brief-format length, from the opword alone;
 *          an FPU immediate's by its command word's format too, gdec68k's
 *          rule: with that word not there, the instruction is over the end);
 *          every parcel's full-format extra, as if it were an index word
 *   L2     each parcel's length with its index words, and its successor:
 *          the slot and parcel of the instruction after it -> the table
 *   align  the loop: the table at the pointer -> the next pointer
 *   W      beside the loop: the window, the pc and the opword ROM's read,
 *          from the pointer
 *
 * The queue is fetch68k's ring by its physical slots (q, the head hd, qn
 * blocks), so nothing moves inside the loop.  A slot is sized when its line
 * is there, and again when the line after it (or the one after that) is: an
 * instruction that crosses waits for its bytes (r_cov: what a slot has been
 * sized with).  An entry, once there, does not change.
 *
 * What cannot become an instruction is reported, not waited for (out_why),
 * and the loop then stops until a restart:
 *   WHY_CUT    a predicted-taken block ends inside it: a wrong prediction
 *   WHY_FAULT  it runs into a page that faulted
 *   WHY_ODD    its address is odd
 *
 * A restart (rs_v) loads the pointer, and drops every sized slot: whatever
 * changes a block in the queue (a resteer) restarts the loop too.  A jump
 * (jp_v) keeps the sized slots: decode is ahead of the pointer, and the
 * pointer goes to the instruction after decode's (rs_slot, rs_par: decode's
 * own place, which hd follows a cycle later), or to
 * decode's own when that is not sized yet (!jp_ok).
 *
 * Fetch gives a slot to a new block when decode is done with the old one (hd
 * moves on), which can be after the pointer has left it, or before: decode
 * goes on without this loop after a restart, until the loop catches up.  A
 * slot is sized for its new block only when both have happened:
 *   r_dead   the pointer has left it, decode has not: the loop, a full ring
 *            ahead, must not read the old block's entries
 *   r_gone   decode has left it, the pointer has not: its entries are the
 *            old block's, still good for the loop (its instructions' windows
 *            are not, and are not wanted)
 * When the loop cannot go on from a gone slot, or it is a whole ring behind
 * decode (lag), it needs a restart. */
`include "gdec68k.vh"

module ptr68k #(parameter BLK_W = 543) (input logic clk,
	      input logic 	       reset,
	      input logic [2:0]        hd,
	      input logic [3:0]        qn,
	      input logic [8*BLK_W-1:0] q,
	      input logic 	       rs_v,
	      input logic 	       jp_v,
	      output logic 	       jp_ok,
	      input logic [2:0]        rs_slot,
	      input logic [2:0]        rs_par,
	      input logic 	       out_room,
	      output logic 	       out_v,
	      output logic [1:0]       out_why,
	      output logic [31:0]      out_pc,
	      output logic [4:0]       out_len,    /* bytes */
	      output logic [175:0]     out_win,
	      output logic 	       out_rsvd,   /* a reserved index word: an exception */
	      output 		       gd_t out_gd,         /* gdec68k's answer for the window */
	      output logic [2:0]       out_slot,   /* the slot it starts in */
	      output logic [2:0]       out_qn,     /* the blocks there from it on */
	      /* the window's bytes, as align68k's */
	      output logic [4:0]       out_n,
	      output logic [5:0]       out_n0,
	      output logic [5:0]       out_n1,
	      output logic 	       out_taken_end,
	      output logic 	       out_fault_end,
	      output logic 	       lag);

   localparam WHY_NONE = 2'd0, WHY_CUT = 2'd1, WHY_FAULT = 2'd2, WHY_ODD = 2'd3;
   /* blk_t's fields, from its LSB */
   localparam O_LINE = 506, O_START = 474, O_FIN = 442, O_TARGET = 410, O_TAKEN = 377,
     O_FAULT = 375, O_FILLED = 374, O_W = 246;

   /* an index word's extra parcels (its base and outer displacements) */
   function automatic logic [2:0] ext_more(input logic [15:0] w);
      logic [1:0] bd, od;
      begin
	 bd = (w[5:4] == 2'd2) ? 2'd1 : (w[5:4] == 2'd3) ? 2'd2 : 2'd0;
	 od = (w[1:0] == 2'd2) ? 2'd1 : (w[1:0] == 2'd3) ? 2'd2 : 2'd0;
	 ext_more = w[8] ? ({1'b0, bd} + {1'b0, od}) : 3'd0;
      end
   endfunction
   function automatic logic ext_rsvd(input logic [15:0] w);
      ext_rsvd = w[8] && ((w[5:4] == 2'd0) || w[3] || (w[2:0] == 3'b100) || (w[6] && w[2]));
   endfunction

   typedef struct packed {
      logic 	   v;
      logic [1:0]  why;
      logic [2:0]  ns;      /* the next instruction's slot ... */
      logic [2:0]  np;      /* ... and parcel */
      logic [3:0]  len;     /* parcels */
      logic 	   rsvd;
   } ent_t;

   /* ---- the ring, as seen this cycle ---- */
   logic [31:0]  t_line[8];
   logic [127:0] t_w[8];                       /* big-endian */
   logic [3:0] 	 t_fo[8];                      /* the block's end, in parcels: 1..8 */
   logic [2:0] 	 t_tp[8];                      /* its target's parcel */
   logic [7:0] 	 t_tk, t_fl, t_ft, t_odd, t_cont;
   logic [3:0] 	 t_idx[8];                     /* the slot's place from the head */
   logic [BLK_W-1:0] t_b[8];
   /* slots, and distances around the ring (3 bits: they wrap) */
   logic [2:0] t_from_hd[8], t_at_hd[8], t_from_p[8], t_aq_s[4], t_p_adv, t_rs_d;
   always_comb
     begin
	logic [2:0] d;
	for(int s = 0; s < 8; s++)
	  begin
	     t_b[s] = q[BLK_W * s +: BLK_W];
	     d = 3'(s) - hd;
	     t_idx[s] = {1'b0, d};
	     t_line[s] = t_b[s][O_LINE + 31:O_LINE];
	     t_w[s] = {t_b[s][O_W + 31:O_W], t_b[s][O_W + 63:O_W + 32], t_b[s][O_W + 95:O_W + 64], t_b[s][O_W + 127:O_W + 96]};
	     t_fo[s] = {t_b[s][O_FIN + 3:O_FIN + 1] == 3'd0, t_b[s][O_FIN + 3:O_FIN + 1]};
	     t_tp[s] = t_b[s][O_TARGET + 3:O_TARGET + 1];
	     t_tk[s] = t_b[s][O_TAKEN];
	     t_fl[s] = t_b[s][O_FILLED] && (t_idx[s] < qn);
	     t_ft[s] = t_b[s][O_FAULT] && !t_b[s][O_FILLED] && (t_idx[s] < qn);
	     t_odd[s] = t_b[s][O_START] && (t_idx[s] < qn);
	     t_cont[s] = !t_tk[s] && t_fo[s][3];
	  end
     end

   /* ---- which slot to size: the oldest that has more than it was sized with ---- */
   logic [2:0] 	 r_p_slot;
   logic [7:0] 	 r_dead, n_dead, r_gone, n_gone, r_left, t_left, t_popped, t_free;
   logic [2:0] 	 r_hd, t_npop;
   logic 	 r_hd_v;
   logic [2:0] 	 r_cov[8], n_cov[8], t_cov[8];   /* {ends at a fault or odd, lines + 1} */
   logic [7:0] 	 t_want;
   logic 	 t_l1_v;
   logic [2:0] 	 t_l1_slot;
   always_comb
     begin
	/* the slots decode left at the last edge */
	t_npop = r_hd_v ? (hd - r_hd) : 3'd0;
	for(int s = 0; s < 8; s++)
	  begin
	     t_from_hd[s] = 3'(s) - r_hd;
	     t_popped[s] = t_from_hd[s] < t_npop;
	  end
     end
   always_comb
     begin
	for(int s = 0; s < 8; s++)
	  begin
	     automatic logic [2:0] s1, s2;
	     automatic logic c0, c1, c2, i1, i2;
	     s1 = 3'(s) + 3'd1;
	     s2 = 3'(s) + 3'd2;
	     i1 = t_idx[s] < 4'd7;    /* (the next slot is not the ring's head) */
	     i2 = t_idx[s] < 4'd6;
	     c0 = t_fl[s] && !t_odd[s];
	     c1 = c0 && t_cont[s] && i1 && t_fl[s1];
	     c2 = c1 && t_cont[s1] && i2 && t_fl[s2];
	     t_cov[s][1:0] = c2 ? 2'd3 : c1 ? 2'd2 : c0 ? 2'd1 : 2'd0;
	     t_cov[s][2] = t_odd[s] || t_ft[s] || (c0 && t_cont[s] && i1 && t_ft[s1]) || (c1 && t_cont[s1] && i2 && t_ft[s2]);
	     t_want[s] = !r_dead[s] && !r_gone[s] && !t_popped[s] && (t_cov[s] != 3'd0) && (t_cov[s] != r_cov[s]);
	  end
	t_l1_slot = hd;
	for(int k = 7; k >= 0; k--)
	  begin
	     t_at_hd[k] = hd + 3'(k);
	     if(t_want[t_at_hd[k]])
	       begin
		  t_l1_slot = t_at_hd[k];
	       end
	  end
	t_l1_v = (t_want != 8'd0) && !rs_v;
     end

   /* ---- L1 ---- */
   logic [127:0] t_l1_w, t_l1_nw;
   logic [2:0] 	 t_l1_s1, t_l1_s2;
   logic [15:0]  t_op[8], t_x[16], t_cmd[8];
   logic [2:0] 	 w_l[8], t_l[8];
   logic [7:0] 	 w_ix, w_b6;
   logic [4:0] 	 t_l1_lim;
   logic [2:0] 	 t_l1_last;
   always_comb
     begin
	t_l1_s1 = t_l1_slot + 2'd1;
	t_l1_s2 = t_l1_slot + 2'd2;
	t_l1_w = t_w[t_l1_slot];
	t_l1_nw = t_w[t_l1_s1];
	for(int i = 0; i < 8; i++)
	  begin
	     t_op[i] = t_l1_w[127 - 16 * i -: 16];
	     t_x[i] = t_l1_w[127 - 16 * i -: 16];
	     t_x[i + 8] = t_l1_nw[127 - 16 * i -: 16];
	  end
	/* the bytes there: up to lim parcels from the line's start, the last in block last */
	case(t_cov[t_l1_slot][1:0])
	  2'd3:
	    begin
	       t_l1_last = t_l1_s2;
	       t_l1_lim = 5'd16 + {1'b0, t_fo[t_l1_s2]};
	    end
	  2'd2:
	    begin
	       t_l1_last = t_l1_s1;
	       t_l1_lim = 5'd8 + {1'b0, t_fo[t_l1_s1]};
	    end
	  2'd1:
	    begin
	       t_l1_last = t_l1_slot;
	       t_l1_lim = {1'b0, t_fo[t_l1_slot]};
	    end
	  default:
	    begin
	       t_l1_last = t_l1_slot;
	       t_l1_lim = 5'd0;
	    end
	endcase
     end
   generate
      for(genvar g = 0; g < 8; g = g + 1)
	begin : szr
	   len68k l(.op(t_op[g]), .len(w_l[g]), .ix(w_ix[g]), .b6(w_b6[g]));
	end
   endgenerate

   /* (beside the block above: the sizer's lengths come from its t_op) */
   always_comb
     begin
	for(int i = 0; i < 8; i++)
	  begin
	     t_cmd[i] = t_x[i + 1];
	     t_l[i] = ((t_op[i] != 16'hf23c) || (t_cmd[i][15:13] != 3'd2)) ? w_l[i] :
		      (t_cmd[i][12:10] == 3'd5) ? 3'd6 :
		      ((t_cmd[i][12:10] == 3'd4) || (t_cmd[i][12:10] == 3'd6)) ? 3'd3 : w_l[i];
	  end
     end // always_comb

   logic 	 r1_v, r1_tk;
   logic [2:0] 	 r1_slot, r1_last;
   logic [1:0] 	 r1_why;   /* r1_why: why nothing follows lim */
   logic [4:0] 	 r1_lim;
   logic [2:0] 	 r1_tp;
   logic [2:0] 	 r1_l[8], r1_m[16];
   logic [15:0]  r1_r;
   logic [7:0] 	 r1_mv, r1_sx, r1_dx;
   always_ff@(posedge clk)
     begin
	r1_v <= !reset && t_l1_v;
	r1_slot <= t_l1_slot;
	r1_lim <= t_l1_lim;
	r1_last <= t_l1_last;
	r1_tk <= t_tk[t_l1_last] && (t_cov[t_l1_slot][1:0] != 2'd0);
	r1_tp <= t_tp[t_l1_last];
	r1_why <= t_odd[t_l1_slot] ? WHY_ODD : t_cov[t_l1_slot][2] ? WHY_FAULT : t_tk[t_l1_last] ? WHY_CUT : WHY_NONE;
	for(int i = 0; i < 16; i++)
	  begin
	     r1_m[i] <= ext_more(t_x[i]);
	     r1_r[i] <= ext_rsvd(t_x[i]);
	  end
	for(int i = 0; i < 8; i++)
	  begin
	     r1_l[i] <= t_l[i];
	     r1_mv[i] <= (t_op[i][15:14] == 2'b00) && (t_op[i][13:12] != 2'b00);
	     /* the source's and the destination's index words, gdec68k's rule */
	     r1_sx[i] <= (w_ix[i] || (w_b6[i] && (w_l[i] >= 3'd3))) && ((t_op[i][5:3] == 3'd6) || (t_op[i][5:0] == 6'b111011));
	     r1_dx[i] <= w_ix[i] && (t_op[i][15:14] == 2'b00) && (t_op[i][13:12] != 2'b00) &&
			 ((t_op[i][8:6] == 3'd6) || ({t_op[i][8:6], t_op[i][11:9]} == 6'b111011));
	  end
     end // always_ff

   /* ---- L2: each parcel's length and successor ---- */
   ent_t t_n[8];
   always_comb
     begin
	for(int i = 0; i < 8; i++)
	  begin
	     automatic logic [3:0] si, di;
	     automatic logic [2:0] sm, dm;
	     automatic logic [3:0] ln, lb;
	     automatic logic [4:0] e;
	     automatic logic sr, dr, over;
	     lb = {1'b0, r1_l[i]};
	     si = 4'(i) + (r1_mv[i] ? 4'd1 : (lb - 4'd1));
	     sm = r1_sx[i] ? r1_m[si] : 3'd0;
	     sr = r1_sx[i] && r1_r[si];
	     di = 4'(i) + lb - 4'd1 + {1'b0, sm};    /* (at most 7 + 2 + 4) */
	     dm = r1_dx[i] ? r1_m[di] : 3'd0;
	     dr = r1_dx[i] && r1_r[di];
	     ln = lb + {1'b0, sm} + {1'b0, dm};
	     /* reserved, or longer than any instruction: the brief length, an exception */
	     t_n[i].rsvd = sr || dr || (ln > 4'd11);
	     t_n[i].len = t_n[i].rsvd ? lb : ln;
	     e = 5'(i) + {1'b0, t_n[i].len};
	     /* it ends, or has the index word that sizes it, past the bytes there */
	     over = (e > r1_lim) || (r1_dx[i] && !sr && ({1'b0, di} >= r1_lim));
	     t_n[i].why = over ? r1_why : WHY_NONE;
	     t_n[i].v = !over || (r1_why != WHY_NONE);
	     t_n[i].ns = (r1_tk && (e == r1_lim)) ? (r1_last + 2'd1) : (r1_slot + e[4:3]);
	     t_n[i].np = (r1_tk && (e == r1_lim)) ? r1_tp : e[2:0];
	  end
     end // always_comb

   /* ---- align: the loop ---- */
   ent_t 	 r_t[8][8];
   ent_t 	 t_s, t_j;
   logic 	 r_run;
   logic [2:0] 	 r_p_par, n_p_par;
   logic [2:0] 	 n_p_slot;
   logic 	 t_adv;
   assign t_s = r_t[r_p_slot][r_p_par];
   assign t_adv = r_run && t_s.v && out_room && !jp_v;
   assign t_j = r_t[rs_slot][rs_par];
   assign jp_ok = t_j.v && (t_j.why == WHY_NONE);
   assign lag = r_run && ((r_gone[r_p_slot] && !t_s.v) || r_gone[rs_slot] || t_popped[rs_slot] || ((r_gone & t_popped) != 8'd0));
   always_comb
     begin
	n_p_slot = jp_v ? (jp_ok ? t_j.ns : rs_slot) : t_adv ? t_s.ns : r_p_slot;
	n_p_par = jp_v ? (jp_ok ? t_j.np : rs_par) : t_adv ? t_s.np : r_p_par;
	t_p_adv = n_p_slot - r_p_slot;
	t_rs_d = rs_slot - hd;
	for(int s = 0; s < 8; s++)
	  begin
	     t_from_p[s] = 3'(s) - r_p_slot;
	     t_left[s] = t_from_p[s] < t_p_adv;
	     t_free[s] = (r_dead[s] || t_left[s]) && (r_gone[s] || t_popped[s]);
	     n_dead[s] = !reset && (rs_v ? (t_idx[s] < {1'b0, t_rs_d}) : ((r_dead[s] || t_left[s]) && !t_free[s]));
	     n_cov[s] = (reset || rs_v || t_free[s]) ? 3'd0 : (t_l1_v && (t_l1_slot == 3'(s))) ? t_cov[s] : r_cov[s];
	     n_gone[s] = !reset && !rs_v && (r_gone[s] || t_popped[s]) && !t_free[s];
	  end
     end
   always_ff@(posedge clk)
     begin
	r_run <= !reset && (rs_v || (r_run && !(t_adv && (t_s.why != WHY_NONE))));
	r_p_slot <= rs_v ? rs_slot : n_p_slot;
	r_p_par <= rs_v ? rs_par : n_p_par;
	r_dead <= n_dead;
	r_gone <= n_gone;
	r_left <= (reset || rs_v) ? 8'd0 : t_left;
	r_hd <= hd;
	r_hd_v <= !reset;
	for(int s = 0; s < 8; s++)
	  begin
	     r_cov[s] <= n_cov[s];
	     for(int i = 0; i < 8; i++)
	       begin
		  if(reset || rs_v || r_dead[s] || r_left[s])
		    begin
		       r_t[s][i].v <= 1'b0;
		    end
		  else if(r1_v && (r1_slot == 3'(s)))
		    begin
		       r_t[s][i] <= t_n[i];
		    end
	       end
	  end
     end // always_ff

   /* ---- W: the window, the pc, the decoder's ROMs ---- */
   logic [4*BLK_W-1:0] t_aq;
   logic [31:0]  t_apc;
   logic [2:0] 	 t_aqn;
   logic [3:0] 	 t_aqa;
   logic [175:0] w_win;
   logic [4:0] 	 w_n;
   logic [5:0] 	 w_n0, w_n1;
   logic 	 w_te, w_fe;
   always_comb
     begin
	/* the ring from the instruction's block on */
	for(int i = 0; i < 4; i++)
	  begin
	     t_aq_s[i] = r_p_slot + 3'(i);
	     t_aq[BLK_W * i +: BLK_W] = t_b[t_aq_s[i]];
	  end
	t_aqa = (qn > t_idx[r_p_slot]) ? (qn - t_idx[r_p_slot]) : 4'd0;
	t_aqn = (t_aqa > 4'd4) ? 3'd4 : t_aqa[2:0];
	t_apc = {t_line[r_p_slot][31:4], r_p_par, t_odd[r_p_slot]};
     end
   align68k #(.BLK_W(BLK_W)) al(.qn(t_aqn), .q(t_aq), .pc_v(1'b1), .pc(t_apc), .win(w_win), .n(w_n), .n0(w_n0), .n1(w_n1),
				.taken_end(w_te), .fault_end(w_fe));
   gdec68k gd(.clk(clk), .reset(reset), .in_v(1'b1), .in_b(w_win), .in_n(w_n), .out(out_gd));
   always_ff@(posedge clk)
     begin
	out_v <= !reset && !rs_v && t_adv;
	out_why <= t_s.why;
	out_pc <= t_apc;
	out_slot <= r_p_slot;
	out_qn <= t_aqn;
	out_len <= {t_s.len, 1'b0};
	out_rsvd <= t_s.rsvd;
	out_win <= w_win;
	out_n <= w_n;
	out_n0 <= w_n0;
	out_n1 <= w_n1;
	out_taken_end <= w_te;
	out_fault_end <= w_fe;
     end

`ifdef VERILATOR
   /* what the loop rests on: a pointer never reads a slot it has left */
   always_ff@(posedge clk)
     begin
	if(!reset && !rs_v && t_adv && (r_dead[r_p_slot] || r_left[r_p_slot]))
	  begin
	     $display("ptr68k: read of slot %0d, left and not given back", r_p_slot);
	     $finish;
	  end
     end
`endif
endmodule

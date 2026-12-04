/* F3c (FE68K.md "F3 + F4"): the 68k front end's branch predictors in RTL --
 * the BTB and the line-keyed mini-TAGE of the C++ model (fe68k.cc btb,
 * dirp_t), which keeps its copies as a shadow that checks every answer.
 *
 * The lookup (lk_*, fetch68k's, with the L1I's) is for a fetch block: the
 * line at lk_line from byte lk_start, on the history at the block's start
 * (lk_ghr).  Its answer:
 *   - the BTB set's ways that hold a branch of this line ending past the
 *     start (lk_btb_hit; slot = the branch's last parcel, so its end is
 *     line + 2 * slot + 2), with their class and target; the hit ways are
 *     touched in way order (the model's lru clock: the last the most recent);
 *   - the direction of each of the line's 8 slots (lk_dir): the longest
 *     tagged table whose entry for this line names that slot, else the base's
 *     counter for it (superdupersparc l1i.sv's per-line mini-TAGE, 8 slots).
 * The training port (up_*: a retired branch, one a cycle, the model's
 * retire_branch) updates the TAGE for a conditional branch (up_cond, on the
 * history its prediction used) and writes the BTB for a taken one (up_btb:
 * its entry, else an invalid way, else the LRU one), after the lookup's
 * touch when both are in one set.
 *
 * Block RAMs (ram2r1w): a BTB set's 4 ways are one row; the base's line of 8
 * counters, T1's and T2's entries (slot, tag, counter) are rows of theirs.
 * Port 0 is read at the edge before the lookup, with fetch68k's next lookup
 * (rd_*); port 1 with the training branch (the training's stage U0), whose
 * update is computed and written in the next cycle (U1).  A row written at
 * the edge a port read it reaches the reader through that port's bypass, so
 * a write is seen by the lookup of the next cycle and by the next training,
 * as with flops.  The valid bits, useful counters and LRU ranks stay flops
 * (packed vectors: a reset, or the ageing, is one write).
 *
 * The indirect-target predictor (fe68k.cc itp_t): 2^10 entries, keyed as the
 * TAGE's tables by the line and the block's history (all 48 bits), each a
 * slot, a 12-bit tag, a target and a 2-bit confidence.  The lookup gives the
 * line's entry when it is confident (lk_itp_*: fetch68k gives its target to
 * an indirect branch's BTB way at that slot); the training port's indirect
 * branches (up_ind, with whether the front end mispredicted it, up_mis)
 * train it.
 *
 * Geometry (fe68k.cc): BTB 256 sets x 4 ways by the end's line; base 2^11
 * lines x 8 2-bit counters; T1 / T2 2^10 entries on 16 / 48 bits of history,
 * 9-bit tags, 3-bit signed counters (taken when >= 0), 2-bit useful
 * counters halved every 2^18 updates. */
module bp68k #(parameter logic [27:0] KX = 28'd0)
  (input logic clk,
	     input logic 	  reset,
	     /* the lookup going out at this edge: the RAMs' port 0 reads */
	     input logic 	  rd_valid,
	     input logic [31:0]   rd_line,
	     input logic [47:0]   rd_ghr,
	     input logic 	  lk_valid,
	     input logic [31:0]   lk_line,
	     input logic [3:0] 	  lk_start,
	     input logic [47:0]   lk_ghr,
	     output logic [3:0]   lk_btb_hit,
	     output logic [11:0]  lk_btb_slot,
	     output logic [11:0]  lk_btb_cls,
	     output logic [127:0] lk_btb_tgt,
	     output logic [7:0]   lk_dir,
	     output logic 	  lk_itp_hit,
	     output logic [2:0]   lk_itp_slot,
	     output logic [31:0]  lk_itp_tgt,
	     input logic 	  up_valid,
	     input logic [31:0]   up_end,
	     input logic 	  up_cond,
	     input logic [47:0]   up_ghr,
	     input logic 	  up_took,
	     input logic 	  up_btb,
	     input logic [2:0] 	  up_cls,
	     input logic [31:0]   up_target,
	     input logic 	  up_ind,
	     input logic 	  up_mis);

   localparam BSETS = 256, BWAYS = 4, LG_BSETS = 8;
   localparam BTAG_W = 28 - LG_BSETS;
   localparam LG_BASE_L = 11, LG_T = 10, TAG_W = 9;
   localparam T_W = 1 + 3 + TAG_W + 3 + 2;   /* {v, slot, tag, ctr, u} */
   localparam TR_W = T_W - 3;                /* a tagged row: {slot, tag, ctr} */
   localparam BE_W = BTAG_W + 3 + 3 + 32;    /* a BTB way: {tag, slot, cls, target} */
   localparam BR_W = BWAYS * BE_W;
   localparam LG_I = 10, ITAG_W = 12;
   localparam IR_W = 3 + ITAG_W + 32;        /* an indirect entry: {slot, tag, target} */

   /* ---- the flops ---- */
   logic [BSETS*BWAYS-1:0] r_bv;
   logic [2*BSETS*BWAYS-1:0] r_brank;   /* per way 2 bits: 0 most recent, 3 the victim */
   logic [(1 << LG_BASE_L)-1:0] r_basev;   /* a line's counters written (else weakly not taken) */
   logic [(1 << LG_T)-1:0] r_t1v, r_t2v;
   logic [2*(1 << LG_T)-1:0] r_t1u, r_t2u;
   localparam [2*(1 << LG_T)-1:0] U_LO = {(1 << LG_T){2'b01}};
   logic [17:0] 	  r_updates;
   logic [(1 << LG_I)-1:0] r_iv;
   logic [2*(1 << LG_I)-1:0] r_ictr;

   /* the model's fold (dirp_t::fold): the len-bit history xored in w-bit chunks */
   function automatic logic [31:0] fold(input logic [47:0] h, input int len, input int w);
      logic [47:0] x;
      logic [31:0] f;
      begin
	 x = (len >= 48) ? h : (h & ((48'd1 << len) - 48'd1));
	 f = 32'd0;
	 for(int k = 0; k < 48; k++)
	   begin
	      if(((k % w) == 0) && (k < len))
		begin
		   f = f ^ 32'(x >> k);
		end
	   end
	 fold = f & ((32'd1 << w) - 32'd1);
      end
   endfunction
   /* the tagged tables' index and tag for line key kk (VA[31:4]) */
   function automatic logic [LG_T-1:0] tidx(input logic [27:0] kk, input logic [47:0] h, input int len);
      tidx = LG_T'((32'(kk) ^ (32'(kk) >> LG_T) ^ fold(h, len, LG_T)));
   endfunction
   function automatic logic [TAG_W-1:0] ttag(input logic [27:0] kk, input logic [47:0] h, input int len);
      ttag = TAG_W'((32'(kk) ^ fold(h, len, TAG_W) ^ (fold(h, len, TAG_W - 1) << 1)));
   endfunction
   /* the indirect predictor's index and tag (fe68k.cc itp_t) */
   function automatic logic [LG_I-1:0] iidx(input logic [27:0] kk, input logic [47:0] h);
      iidx = LG_I'((32'(kk) ^ (32'(kk) >> LG_I) ^ fold(h, 48, LG_I)));
   endfunction
   function automatic logic [ITAG_W-1:0] itag(input logic [27:0] kk, input logic [47:0] h);
      itag = ITAG_W'((32'(kk) ^ (32'(kk) >> 7) ^ (fold(h, 48, ITAG_W - 1) << 1)));
   endfunction

   /* a tagged entry's fields */
   function automatic logic e_v(input logic [T_W-1:0] e);
      e_v = e[T_W-1];
   endfunction
   function automatic logic [2:0] e_slot(input logic [T_W-1:0] e);
      e_slot = e[T_W-2 -: 3];
   endfunction
   function automatic logic [TAG_W-1:0] e_tag(input logic [T_W-1:0] e);
      e_tag = e[T_W-5 -: TAG_W];
   endfunction
   function automatic logic [2:0] e_ctr(input logic [T_W-1:0] e);
      e_ctr = e[4:2];
   endfunction
   /* its counter says taken (>= 0) */
   function automatic logic e_tk(input logic [T_W-1:0] e);
      e_tk = !e[4];
   endfunction
   function automatic logic [1:0] e_u(input logic [T_W-1:0] e);
      e_u = e[1:0];
   endfunction
   function automatic logic [T_W-1:0] mk_e(input logic [2:0] sl, input logic [TAG_W-1:0] tg, input logic [2:0] c,
					   input logic [1:0] u);
      mk_e = {1'b1, sl, tg, c, u};
   endfunction

   function automatic logic [2:0] ctr_upd(input logic [2:0] c, input logic t);
      ctr_upd = t ? ((c == 3'd3) ? c : c + 3'd1) : ((c == 3'd4) ? c : c - 3'd1);
   endfunction
   function automatic logic [1:0] u_upd(input logic [1:0] u, input logic up);
      u_upd = up ? ((u == 2'd3) ? u : u + 2'd1) : ((u == 2'd0) ? u : u - 2'd1);
   endfunction
   /* a BTB way's fields in a row */
   function automatic logic [BTAG_W-1:0] b_tag(input logic [BR_W-1:0] r, input int w);
      b_tag = r[BE_W*w + 38 +: BTAG_W];
   endfunction
   function automatic logic [2:0] b_slot(input logic [BR_W-1:0] r, input int w);
      b_slot = r[BE_W*w + 35 +: 3];
   endfunction
   function automatic logic [2:0] b_cls(input logic [BR_W-1:0] r, input int w);
      b_cls = r[BE_W*w + 32 +: 3];
   endfunction
   function automatic logic [31:0] b_tgt(input logic [BR_W-1:0] r, input int w);
      b_tgt = r[BE_W*w +: 32];
   endfunction

   /* ---- the RAMs: port 0 the lookup's, port 1 the training's ---- */
   wire [27:0] 		  w_rd_kk = rd_line[31:4];
   wire [27:0] 		  w_lk_kk = lk_line[31:4];
   wire [LG_BSETS-1:0] 	  w_lk_set = w_lk_kk[LG_BSETS-1:0];
   wire [31:0] 		  w_u0_last = up_end - 32'd1;
   wire [27:0] 		  w_u0_kk = w_u0_last[31:4];
   /* the TAGE's and the indirect predictor's key: the line's, XORed with KX (an
    * instance of its own keyed apart, as the model's dirp_t key: millicode's
    * 0x2aaa); the BTB's set and tag are the line's own */
   wire [27:0] 		  w_rd_tk = w_rd_kk ^ KX;
   wire [27:0] 		  w_lk_tk = w_lk_kk ^ KX;
   wire [27:0] 		  w_u0_tk = w_u0_kk ^ KX;
   logic [LG_T-1:0] 	  t_rd_i1, t_rd_i2, t_u0_i1, t_u0_i2;
   logic [LG_I-1:0] 	  t_rd_ii, t_u0_ii;
   always_comb
     begin
	t_rd_ii = iidx(w_rd_tk, rd_ghr);
	t_u0_ii = iidx(w_u0_tk, up_ghr);
	t_rd_i1 = tidx(w_rd_tk, rd_ghr, 16);
	t_rd_i2 = tidx(w_rd_tk, rd_ghr, 48);
	t_u0_i1 = tidx(w_u0_tk, up_ghr, 16);
	t_u0_i2 = tidx(w_u0_tk, up_ghr, 48);
     end

   /* stage U1: the training branch of last cycle */
   logic 		  r_u1_v, r_u1_cond, r_u1_took, r_u1_btb;
   logic [2:0] 		  r_u1_cls;
   logic [31:0] 	  r_u1_target;
   logic [27:0] 	  r_u1_kk;
   wire [27:0] 		  r_u1_tk = r_u1_kk ^ KX;
   logic [2:0] 		  r_u1_sl;
   logic [LG_T-1:0] 	  r_u1_i1, r_u1_i2;
   logic [TAG_W-1:0] 	  r_u1_g1, r_u1_g2;
   logic 		  r_u1_ind, r_u1_mis;
   logic [LG_I-1:0] 	  r_u1_ii;
   logic [ITAG_W-1:0] 	  r_u1_ig;
   wire [LG_BSETS-1:0] 	  w_u1_set = r_u1_kk[LG_BSETS-1:0];

   /* the writes (stage U1) */
   logic 		  t_bwr, t_basewr, t_t1wr, t_t2wr;
   logic [BR_W-1:0] 	  t_bwr_row;
   logic [15:0] 	  t_base_wr;
   logic [TR_W-1:0] 	  t_t1wr_row, t_t2wr_row;
   logic 		  t_iwr, t_iwr_v;
   logic [IR_W-1:0] 	  t_iwr_row;
   logic [1:0] 		  t_iwr_ctr;
   logic 		  t_ictr_wr;

   logic [BR_W-1:0] 	  w_b0, w_b1;
   logic [15:0] 	  w_base0, w_base1;
   logic [TR_W-1:0] 	  w_t10, w_t11, w_t20, w_t21;
   logic [IR_W-1:0] 	  w_i0, w_i1;
   ram2r1w #(.WIDTH(IR_W), .LG_DEPTH(LG_I)) itp_ram
     (.clk(clk), .rd_addr0(t_rd_ii), .rd_addr1(t_u0_ii),
      .wr_addr(r_u1_ii), .wr_data(t_iwr_row), .wr_en(t_iwr), .rd_data0(w_i0), .rd_data1(w_i1));
   ram2r1w #(.WIDTH(BR_W), .LG_DEPTH(LG_BSETS)) btb_ram
     (.clk(clk), .rd_addr0(w_rd_kk[LG_BSETS-1:0]), .rd_addr1(w_u0_kk[LG_BSETS-1:0]),
      .wr_addr(w_u1_set), .wr_data(t_bwr_row), .wr_en(t_bwr), .rd_data0(w_b0), .rd_data1(w_b1));
   ram2r1w #(.WIDTH(16), .LG_DEPTH(LG_BASE_L)) base_ram
     (.clk(clk), .rd_addr0(w_rd_tk[LG_BASE_L-1:0]), .rd_addr1(w_u0_tk[LG_BASE_L-1:0]),
      .wr_addr(r_u1_tk[LG_BASE_L-1:0]), .wr_data(t_base_wr), .wr_en(t_basewr), .rd_data0(w_base0), .rd_data1(w_base1));
   ram2r1w #(.WIDTH(TR_W), .LG_DEPTH(LG_T)) t1_ram
     (.clk(clk), .rd_addr0(t_rd_i1), .rd_addr1(t_u0_i1),
      .wr_addr(r_u1_i1), .wr_data(t_t1wr_row), .wr_en(t_t1wr), .rd_data0(w_t10), .rd_data1(w_t11));
   ram2r1w #(.WIDTH(TR_W), .LG_DEPTH(LG_T)) t2_ram
     (.clk(clk), .rd_addr0(t_rd_i2), .rd_addr1(t_u0_i2),
      .wr_addr(r_u1_i2), .wr_data(t_t2wr_row), .wr_en(t_t2wr), .rd_data0(w_t20), .rd_data1(w_t21));

   /* the bypasses: a row written at the edge a port read it */
   logic 		  r_lb_b, r_lb_base, r_lb_t1, r_lb_t2, r_ub_b, r_ub_base, r_ub_t1, r_ub_t2;
   logic [BR_W-1:0] 	  r_by_b;
   logic [15:0] 	  r_by_base;
   logic [TR_W-1:0] 	  r_by_t1, r_by_t2;
   logic 		  r_lb_i, r_ub_i;
   logic [IR_W-1:0] 	  r_by_i;
   always_ff@(posedge clk)
     begin
	r_lb_b <= t_bwr && (w_u1_set == w_rd_kk[LG_BSETS-1:0]);
	r_lb_base <= t_basewr && (r_u1_tk[LG_BASE_L-1:0] == w_rd_tk[LG_BASE_L-1:0]);
	r_lb_t1 <= t_t1wr && (r_u1_i1 == t_rd_i1);
	r_lb_t2 <= t_t2wr && (r_u1_i2 == t_rd_i2);
	r_ub_b <= t_bwr && (w_u1_set == w_u0_kk[LG_BSETS-1:0]);
	r_ub_base <= t_basewr && (r_u1_tk[LG_BASE_L-1:0] == w_u0_tk[LG_BASE_L-1:0]);
	r_ub_t1 <= t_t1wr && (r_u1_i1 == t_u0_i1);
	r_ub_t2 <= t_t2wr && (r_u1_i2 == t_u0_i2);
	r_by_b <= t_bwr_row;
	r_by_base <= t_base_wr;
	r_by_t1 <= t_t1wr_row;
	r_by_t2 <= t_t2wr_row;
	r_lb_i <= t_iwr && (r_u1_ii == t_rd_ii);
	r_ub_i <= t_iwr && (r_u1_ii == t_u0_ii);
	r_by_i <= t_iwr_row;
     end
   wire [BR_W-1:0] 	  w_lk_row = r_lb_b ? r_by_b : w_b0;
   wire [15:0] 		  w_lk_brow = r_lb_base ? r_by_base : w_base0;
   wire [TR_W-1:0] 	  w_lk_t1 = r_lb_t1 ? r_by_t1 : w_t10;
   wire [TR_W-1:0] 	  w_lk_t2 = r_lb_t2 ? r_by_t2 : w_t20;
   wire [BR_W-1:0] 	  w_u1_row = r_ub_b ? r_by_b : w_b1;
   wire [15:0] 		  w_u1_brow = r_ub_base ? r_by_base : w_base1;
   wire [TR_W-1:0] 	  w_u1_t1 = r_ub_t1 ? r_by_t1 : w_t11;
   wire [TR_W-1:0] 	  w_u1_t2 = r_ub_t2 ? r_by_t2 : w_t21;
   wire [IR_W-1:0] 	  w_lk_i = r_lb_i ? r_by_i : w_i0;
   wire [IR_W-1:0] 	  w_u1_i = r_ub_i ? r_by_i : w_i1;

   /* the indirect predictor's lookup: the line's entry, if confident */
   logic [LG_I-1:0] 	  t_lk_ii;
   always_comb
     begin
	t_lk_ii = iidx(w_lk_tk, lk_ghr);
	lk_itp_hit = lk_valid && r_iv[t_lk_ii] && (w_lk_i[32 +: ITAG_W] == itag(w_lk_tk, lk_ghr)) &&
		     (r_ictr[2*t_lk_ii +: 2] != 2'd0);
	lk_itp_slot = w_lk_i[32 + ITAG_W +: 3];
	lk_itp_tgt = w_lk_i[31:0];
     end

   /* its training (stage U1): a hit gains confidence when right, loses it
    * when wrong, and is replaced at 0; a miss allocates only for a
    * mispredicted branch -- an invalid or unconfident entry, else that
    * entry loses confidence */
   logic 		  t_ihit;
   logic [1:0] 		  t_ic;
   always_comb
     begin
	t_ic = r_ictr[2*r_u1_ii +: 2];
	t_ihit = r_iv[r_u1_ii] && (w_u1_i[32 +: ITAG_W] == r_u1_ig) && (w_u1_i[32 + ITAG_W +: 3] == r_u1_sl);
	t_iwr = 1'b0;
	t_ictr_wr = 1'b0;
	t_iwr_v = r_iv[r_u1_ii];
	t_iwr_row = w_u1_i;
	t_iwr_ctr = t_ic;
	if(r_u1_v && r_u1_ind)
	  begin
	     if(t_ihit)
	       begin
		  t_ictr_wr = 1'b1;
		  if(w_u1_i[31:0] == r_u1_target)
		    begin
		       t_iwr_ctr = (t_ic == 2'd3) ? t_ic : t_ic + 2'd1;
		    end
		  else if(t_ic != 2'd0)
		    begin
		       t_iwr_ctr = t_ic - 2'd1;
		    end
		  else
		    begin
		       t_iwr = 1'b1;
		       t_iwr_row = {r_u1_sl, r_u1_ig, r_u1_target};
		       t_iwr_ctr = 2'd1;
		    end
	       end
	     else if(r_u1_mis)
	       begin
		  t_ictr_wr = 1'b1;
		  if(!r_iv[r_u1_ii] || (t_ic == 2'd0))
		    begin
		       t_iwr = 1'b1;
		       t_iwr_v = 1'b1;
		       t_iwr_row = {r_u1_sl, r_u1_ig, r_u1_target};
		       t_iwr_ctr = 2'd1;
		    end
		  else
		    begin
		       t_iwr_ctr = t_ic - 2'd1;
		    end
	       end
	  end
     end
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_iv <= '0;
	     r_ictr <= '0;
	  end
	else if(t_ictr_wr)
	  begin
	     r_iv[r_u1_ii] <= t_iwr_v;
	     r_ictr[2*r_u1_ii +: 2] <= t_iwr_ctr;
	  end
     end

   /* ---- the lookup ---- */
   logic [LG_T-1:0] 	  t_lk_i1, t_lk_i2;
   logic [T_W-1:0] 	  t_lk_e1, t_lk_e2;
   logic 		  t_lk_h1, t_lk_h2;
   logic [15:0] 	  t_lk_base;
   logic [1:0] 		  t_lk_rank[BWAYS];

   always_comb
     begin
	t_lk_i1 = tidx(w_lk_tk, lk_ghr, 16);
	t_lk_i2 = tidx(w_lk_tk, lk_ghr, 48);
	t_lk_e1 = {r_t1v[t_lk_i1], w_lk_t1, r_t1u[2*t_lk_i1 +: 2]};
	t_lk_e2 = {r_t2v[t_lk_i2], w_lk_t2, r_t2u[2*t_lk_i2 +: 2]};
	t_lk_h1 = e_v(t_lk_e1) && (e_tag(t_lk_e1) == ttag(w_lk_tk, lk_ghr, 16));
	t_lk_h2 = e_v(t_lk_e2) && (e_tag(t_lk_e2) == ttag(w_lk_tk, lk_ghr, 48));
	t_lk_base = r_basev[w_lk_tk[LG_BASE_L-1:0]] ? w_lk_brow : 16'h5555;
	for(int s = 0; s < 8; s++)
	  begin
	     if(t_lk_h2 && (e_slot(t_lk_e2) == 3'(s)))
	       begin
		  lk_dir[s] = e_tk(t_lk_e2);
	       end
	     else if(t_lk_h1 && (e_slot(t_lk_e1) == 3'(s)))
	       begin
		  lk_dir[s] = e_tk(t_lk_e1);
	       end
	     else
	       begin
		  lk_dir[s] = t_lk_base[2*s+1];
	       end
	  end
	/* the BTB's ways, and their touch in way order */
	for(int w = 0; w < BWAYS; w++)
	  begin
	     t_lk_rank[w] = r_brank[2*{w_lk_set, 2'(w)} +: 2];
	  end
	for(int w = 0; w < BWAYS; w++)
	  begin
	     lk_btb_hit[w] = lk_valid && r_bv[{w_lk_set, 2'(w)}] && (b_tag(w_lk_row, w) == w_lk_kk[27:LG_BSETS]) &&
			     (b_slot(w_lk_row, w) >= lk_start[3:1]);
	     lk_btb_slot[3*w +: 3] = b_slot(w_lk_row, w);
	     lk_btb_cls[3*w +: 3] = b_cls(w_lk_row, w);
	     lk_btb_tgt[32*w +: 32] = b_tgt(w_lk_row, w);
	  end
	for(int w = 0; w < BWAYS; w++)
	  begin
	     if(lk_btb_hit[w])
	       begin
		  for(int x = 0; x < BWAYS; x++)
		    begin
		       if(t_lk_rank[x] < t_lk_rank[w])
			 begin
			    t_lk_rank[x] = t_lk_rank[x] + 2'd1;
			 end
		    end
		  t_lk_rank[w] = 2'd0;
	       end
	  end
     end

   /* ---- the training, stage U1 ---- */
   logic [T_W-1:0] 	  t_up_e1, t_up_e2;
   logic 		  t_up_h1, t_up_h2;
   logic [15:0] 	  t_up_base;
   logic [1:0] 		  t_bctr;
   logic 		  t_alt, t_pred, t_have_p;
   logic 		  t_p2;   /* the provider is T2 (else T1, when t_have_p) */
   logic 		  t_wr1, t_wr2, t_wr_base;
   logic [T_W-1:0] 	  t_wr1_e, t_wr2_e;
   logic 		  t_age;
   logic [2:0] 		  t_c;
   logic [1:0] 		  t_u;
   logic [1:0] 		  t_up_rank[BWAYS];
   logic 		  t_bhave;
   logic [1:0] 		  t_bway, t_brank_old;

   always_comb
     begin
	t_up_e1 = {r_t1v[r_u1_i1], w_u1_t1, r_t1u[2*r_u1_i1 +: 2]};
	t_up_e2 = {r_t2v[r_u1_i2], w_u1_t2, r_t2u[2*r_u1_i2 +: 2]};
	t_up_h1 = e_v(t_up_e1) && (e_tag(t_up_e1) == r_u1_g1) && (e_slot(t_up_e1) == r_u1_sl);
	t_up_h2 = e_v(t_up_e2) && (e_tag(t_up_e2) == r_u1_g2) && (e_slot(t_up_e2) == r_u1_sl);
	t_up_base = r_basev[r_u1_tk[LG_BASE_L-1:0]] ? w_u1_brow : 16'h5555;
	t_bctr = t_up_base[2*r_u1_sl +: 2];
	/* the provider (the longest hit) and the alternate under it */
	t_have_p = t_up_h1 || t_up_h2;
	t_p2 = t_up_h2;
	t_alt = t_bctr[1];
	if(t_up_h2 && t_up_h1)
	  begin
	     t_alt = e_tk(t_up_e1);
	  end
	t_pred = t_up_h2 ? e_tk(t_up_e2) : t_up_h1 ? e_tk(t_up_e1) : t_alt;
	t_wr1 = 1'b0;
	t_wr2 = 1'b0;
	t_wr_base = 1'b0;
	t_wr1_e = t_up_e1;
	t_wr2_e = t_up_e2;
	t_base_wr = t_up_base;
	if(t_have_p)
	  begin
	     if(t_p2)
	       begin
		  t_c = ctr_upd(e_ctr(t_up_e2), r_u1_took);
		  t_u = (t_pred != t_alt) ? u_upd(e_u(t_up_e2), t_pred == r_u1_took) : e_u(t_up_e2);
		  t_wr2 = 1'b1;
		  t_wr2_e = mk_e(r_u1_sl, r_u1_g2, t_c, t_u);
	       end
	     else
	       begin
		  t_c = ctr_upd(e_ctr(t_up_e1), r_u1_took);
		  t_u = (t_pred != t_alt) ? u_upd(e_u(t_up_e1), t_pred == r_u1_took) : e_u(t_up_e1);
		  t_wr1 = 1'b1;
		  t_wr1_e = mk_e(r_u1_sl, r_u1_g1, t_c, t_u);
	       end
	  end
	else
	  begin
	     t_c = 3'd0;
	     t_u = 2'd0;
	     t_wr_base = 1'b1;
	     t_base_wr[2*r_u1_sl +: 2] = r_u1_took ? ((t_bctr == 2'd3) ? t_bctr : t_bctr + 2'd1) :
					 ((t_bctr == 2'd0) ? t_bctr : t_bctr - 2'd1);
	  end
	/* a misprediction allocates in a longer table: the first invalid or
	 * not useful, else every longer table's entry decays */
	if((t_pred != r_u1_took) && !t_p2)
	  begin
	     if(!t_have_p && (!e_v(t_up_e1) || (e_u(t_up_e1) == 2'd0)))
	       begin
		  t_wr1 = 1'b1;
		  t_wr1_e = mk_e(r_u1_sl, r_u1_g1, r_u1_took ? 3'd0 : 3'd7, 2'd0);
	       end
	     else if(!e_v(t_up_e2) || (e_u(t_up_e2) == 2'd0))
	       begin
		  t_wr2 = 1'b1;
		  t_wr2_e = mk_e(r_u1_sl, r_u1_g2, r_u1_took ? 3'd0 : 3'd7, 2'd0);
	       end
	     else
	       begin
		  if(!t_have_p)
		    begin
		       t_wr1 = 1'b1;
		       t_wr1_e = {t_up_e1[T_W-1:2], u_upd(e_u(t_up_e1), 1'b0)};
		    end
		  t_wr2 = 1'b1;
		  t_wr2_e = {t_up_e2[T_W-1:2], u_upd(e_u(t_up_e2), 1'b0)};
	       end
	  end
	t_age = r_u1_v && r_u1_cond && ((r_updates + 18'd1) == 18'd0);
	t_t1wr = r_u1_v && r_u1_cond && t_wr1;
	t_t2wr = r_u1_v && r_u1_cond && t_wr2;
	t_basewr = r_u1_v && r_u1_cond && t_wr_base;
	t_t1wr_row = t_wr1_e[T_W-2:2];
	t_t2wr_row = t_wr2_e[T_W-2:2];

	/* the BTB: the branch's entry, else an invalid way, else the LRU one,
	 * from the ranks after this cycle's lookup touch */
	for(int w = 0; w < BWAYS; w++)
	  begin
	     t_up_rank[w] = (lk_valid && (w_lk_set == w_u1_set)) ? t_lk_rank[w] : r_brank[2*{w_u1_set, 2'(w)} +: 2];
	  end
	t_bhave = 1'b0;
	t_bway = 2'd0;
	for(int w = 0; w < BWAYS; w++)
	  begin
	     if(r_bv[{w_u1_set, 2'(w)}] && (b_tag(w_u1_row, w) == r_u1_kk[27:LG_BSETS]) && (b_slot(w_u1_row, w) == r_u1_sl))
	       begin
		  t_bhave = 1'b1;
		  t_bway = 2'(w);
	       end
	  end
	if(!t_bhave)
	  begin
	     for(int w = BWAYS - 1; w >= 0; w--)
	       begin
		  if(t_up_rank[w] == 2'd3)
		    begin
		       t_bway = 2'(w);
		    end
	       end
	     for(int w = BWAYS - 1; w >= 0; w--)
	       begin
		  if(!r_bv[{w_u1_set, 2'(w)}])
		    begin
		       t_bway = 2'(w);
		    end
	       end
	  end
	t_brank_old = t_up_rank[t_bway];
	for(int x = 0; x < BWAYS; x++)
	  begin
	     if(t_up_rank[x] < t_brank_old)
	       begin
		  t_up_rank[x] = t_up_rank[x] + 2'd1;
	       end
	  end
	t_up_rank[t_bway] = 2'd0;
	t_bwr = r_u1_v && r_u1_btb;
	t_bwr_row = w_u1_row;
	t_bwr_row[BE_W*t_bway +: BE_W] = {r_u1_kk[27:LG_BSETS], r_u1_sl, r_u1_cls, r_u1_target};
     end

   /* the training's stages, the updates count (the useful counters age every 2^18) */
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_u1_v <= 1'b0;
	     r_updates <= '0;
	  end
	else
	  begin
	     r_u1_v <= up_valid;
	     if(t_age || (r_u1_v && r_u1_cond))
	       begin
		  r_updates <= r_updates + 18'd1;
	       end
	  end
	r_u1_cond <= up_cond;
	r_u1_took <= up_took;
	r_u1_btb <= up_btb;
	r_u1_cls <= up_cls;
	r_u1_target <= up_target;
	r_u1_kk <= w_u0_kk;
	r_u1_sl <= w_u0_last[3:1];
	r_u1_i1 <= t_u0_i1;
	r_u1_i2 <= t_u0_i2;
	r_u1_g1 <= ttag(w_u0_tk, up_ghr, 16);
	r_u1_g2 <= ttag(w_u0_tk, up_ghr, 48);
	r_u1_ind <= up_ind;
	r_u1_mis <= up_mis;
	r_u1_ii <= t_u0_ii;
	r_u1_ig <= itag(w_u0_tk, up_ghr);
     end

   /* the TAGE's flops: the ageing (every entry's u halved, the update's
    * written entry included: the model ages after the update) */
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_basev <= '0;
	     r_t1v <= '0;
	     r_t2v <= '0;
	     r_t1u <= '0;
	     r_t2u <= '0;
	  end
	else
	  begin
	     if(t_age)
	       begin
		  r_t1u <= (r_t1u >> 1) & U_LO;
		  r_t2u <= (r_t2u >> 1) & U_LO;
	       end
	     if(t_t1wr)
	       begin
		  r_t1v[r_u1_i1] <= e_v(t_wr1_e);
		  r_t1u[2*r_u1_i1 +: 2] <= t_age ? {1'b0, t_wr1_e[1]} : t_wr1_e[1:0];
	       end
	     if(t_t2wr)
	       begin
		  r_t2v[r_u1_i2] <= e_v(t_wr2_e);
		  r_t2u[2*r_u1_i2 +: 2] <= t_age ? {1'b0, t_wr2_e[1]} : t_wr2_e[1:0];
	       end
	     if(t_basewr)
	       begin
		  r_basev[r_u1_tk[LG_BASE_L-1:0]] <= 1'b1;
	       end
	  end
     end

   /* the BTB's flops: the lookup's touch, then the training's entry */
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_bv <= '0;
	     r_brank <= {BSETS{2'd3, 2'd2, 2'd1, 2'd0}};
	  end
	else
	  begin
	     if(lk_valid)
	       begin
		  r_brank[8*w_lk_set +: 8] <= {t_lk_rank[3], t_lk_rank[2], t_lk_rank[1], t_lk_rank[0]};
	       end
	     if(t_bwr)
	       begin
		  r_brank[8*w_u1_set +: 8] <= {t_up_rank[3], t_up_rank[2], t_up_rank[1], t_up_rank[0]};
		  r_bv[{w_u1_set, t_bway}] <= 1'b1;
	       end
	  end
     end

endmodule

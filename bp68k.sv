/* F3c (FE68K.md "F3 + F4"): the 68k front end's branch predictors in RTL --
 * the BTB and the line-keyed mini-TAGE of the C++ model (fe68k.cc btb,
 * dirp_t), which keeps its copies as a shadow that checks every answer.
 *
 * The lookup (lk_*, from the model's registered outputs, with the L1I's)
 * is for a fetch block: the line at lk_line from byte lk_start, on the
 * history at the block's start (lk_ghr).  Its answer is combinational from
 * this cycle's state:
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
 * Geometry (fe68k.cc): BTB 256 sets x 4 ways by the end's line; base 2^11
 * lines x 8 2-bit counters; T1 / T2 2^10 entries on 16 / 48 bits of history,
 * 9-bit tags, 3-bit signed counters (taken when >= 0), 2-bit useful
 * counters halved every 2^18 updates.  The arrays are flops: block RAMs come
 * when the fetch pc is RTL (F4) and the lookup can be a cycle earlier. */
module bp68k(input logic clk,
	     input logic 	  reset,
	     input logic 	  lk_valid,
	     input logic [31:0]   lk_line,
	     input logic [3:0] 	  lk_start,
	     input logic [47:0]   lk_ghr,
	     output logic [3:0]   lk_btb_hit,
	     output logic [11:0]  lk_btb_slot,
	     output logic [11:0]  lk_btb_cls,
	     output logic [127:0] lk_btb_tgt,
	     output logic [7:0]   lk_dir,
	     input logic 	  up_valid,
	     input logic [31:0]   up_end,
	     input logic 	  up_cond,
	     input logic [47:0]   up_ghr,
	     input logic 	  up_took,
	     input logic 	  up_btb,
	     input logic [2:0] 	  up_cls,
	     input logic [31:0]   up_target);

   localparam BSETS = 256, BWAYS = 4, LG_BSETS = 8;
   localparam BTAG_W = 28 - LG_BSETS;
   localparam LG_BASE_L = 11, LG_T = 10, TAG_W = 9;
   localparam T_W = 1 + 3 + TAG_W + 3 + 2;   /* {v, slot, tag, ctr, u} */

   /* ---- the BTB ---- */
   /* (the fields with a reset value are packed vectors -- the valid bits,
    * the useful counters, the LRU ranks -- so a reset or the ageing is one
    * write; the rest are read only under a valid bit) */
   logic [BSETS*BWAYS-1:0] r_bv;
   logic [BTAG_W-1:0] 	  r_btag[BSETS*BWAYS];
   logic [2:0] 		  r_bslot[BSETS*BWAYS];
   logic [2:0] 		  r_bcls[BSETS*BWAYS];
   logic [31:0] 	  r_btgt[BSETS*BWAYS];
   logic [2*BSETS*BWAYS-1:0] r_brank;   /* per way 2 bits: 0 most recent, 3 the victim */

   /* ---- the TAGE ---- */
   logic [15:0] 	  r_base[1 << LG_BASE_L];
   logic [(1 << LG_BASE_L)-1:0] r_basev;   /* a line's counters written (else weakly not taken) */
   logic [T_W-4:0] 	  r_t1[1 << LG_T];   /* {slot, tag, ctr} */
   logic [T_W-4:0] 	  r_t2[1 << LG_T];
   logic [(1 << LG_T)-1:0] r_t1v, r_t2v;
   logic [2*(1 << LG_T)-1:0] r_t1u, r_t2u;
   /* every 2-bit useful counter halved */
   localparam [2*(1 << LG_T)-1:0] U_LO = {(1 << LG_T){2'b01}};
   logic [17:0] 	  r_updates;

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

   /* ---- the lookup ---- */
   wire [27:0] 		  w_lk_kk = lk_line[31:4];
   wire [LG_BSETS-1:0] 	  w_lk_set = w_lk_kk[LG_BSETS-1:0];
   logic [LG_T-1:0] 	  t_lk_i1, t_lk_i2;
   logic [T_W-1:0] 	  t_lk_e1, t_lk_e2;
   logic 		  t_lk_h1, t_lk_h2;
   logic [15:0] 	  t_lk_base;
   logic [1:0] 		  t_lk_rank[BWAYS];

   always_comb
     begin
	t_lk_i1 = tidx(w_lk_kk, lk_ghr, 16);
	t_lk_i2 = tidx(w_lk_kk, lk_ghr, 48);
	t_lk_e1 = {r_t1v[t_lk_i1], r_t1[t_lk_i1], r_t1u[2*t_lk_i1 +: 2]};
	t_lk_e2 = {r_t2v[t_lk_i2], r_t2[t_lk_i2], r_t2u[2*t_lk_i2 +: 2]};
	t_lk_h1 = e_v(t_lk_e1) && (e_tag(t_lk_e1) == ttag(w_lk_kk, lk_ghr, 16));
	t_lk_h2 = e_v(t_lk_e2) && (e_tag(t_lk_e2) == ttag(w_lk_kk, lk_ghr, 48));
	t_lk_base = r_basev[w_lk_kk[LG_BASE_L-1:0]] ? r_base[w_lk_kk[LG_BASE_L-1:0]] : 16'h5555;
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
	     lk_btb_hit[w] = lk_valid && r_bv[{w_lk_set, 2'(w)}] && (r_btag[{w_lk_set, 2'(w)}] == w_lk_kk[27:LG_BSETS]) &&
			     (r_bslot[{w_lk_set, 2'(w)}] >= lk_start[3:1]);
	     lk_btb_slot[3*w +: 3] = r_bslot[{w_lk_set, 2'(w)}];
	     lk_btb_cls[3*w +: 3] = r_bcls[{w_lk_set, 2'(w)}];
	     lk_btb_tgt[32*w +: 32] = r_btgt[{w_lk_set, 2'(w)}];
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

   /* ---- the training ---- */
   wire [31:0] 		  w_up_last = up_end - 32'd1;
   wire [27:0] 		  w_up_kk = w_up_last[31:4];
   wire [2:0] 		  w_up_sl = w_up_last[3:1];
   wire [LG_BSETS-1:0] 	  w_up_set = w_up_kk[LG_BSETS-1:0];
   logic [LG_T-1:0] 	  t_up_i1, t_up_i2;
   logic [TAG_W-1:0] 	  t_up_g1, t_up_g2;
   logic [T_W-1:0] 	  t_up_e1, t_up_e2;
   logic 		  t_up_h1, t_up_h2;
   logic [15:0] 	  t_up_base, t_base_wr;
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

   /* a 3-bit signed counter and a 2-bit counter, saturating */
   function automatic logic [2:0] ctr_upd(input logic [2:0] c, input logic t);
      ctr_upd = t ? ((c == 3'd3) ? c : c + 3'd1) : ((c == 3'd4) ? c : c - 3'd1);
   endfunction
   function automatic logic [1:0] u_upd(input logic [1:0] u, input logic up);
      u_upd = up ? ((u == 2'd3) ? u : u + 2'd1) : ((u == 2'd0) ? u : u - 2'd1);
   endfunction

   always_comb
     begin
	t_up_i1 = tidx(w_up_kk, up_ghr, 16);
	t_up_i2 = tidx(w_up_kk, up_ghr, 48);
	t_up_g1 = ttag(w_up_kk, up_ghr, 16);
	t_up_g2 = ttag(w_up_kk, up_ghr, 48);
	t_up_e1 = {r_t1v[t_up_i1], r_t1[t_up_i1], r_t1u[2*t_up_i1 +: 2]};
	t_up_e2 = {r_t2v[t_up_i2], r_t2[t_up_i2], r_t2u[2*t_up_i2 +: 2]};
	t_up_h1 = e_v(t_up_e1) && (e_tag(t_up_e1) == t_up_g1) && (e_slot(t_up_e1) == w_up_sl);
	t_up_h2 = e_v(t_up_e2) && (e_tag(t_up_e2) == t_up_g2) && (e_slot(t_up_e2) == w_up_sl);
	t_up_base = r_basev[w_up_kk[LG_BASE_L-1:0]] ? r_base[w_up_kk[LG_BASE_L-1:0]] : 16'h5555;
	t_bctr = t_up_base[2*w_up_sl +: 2];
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
		  t_c = ctr_upd(e_ctr(t_up_e2), up_took);
		  t_u = (t_pred != t_alt) ? u_upd(e_u(t_up_e2), t_pred == up_took) : e_u(t_up_e2);
		  t_wr2 = 1'b1;
		  t_wr2_e = mk_e(w_up_sl, t_up_g2, t_c, t_u);
	       end
	     else
	       begin
		  t_c = ctr_upd(e_ctr(t_up_e1), up_took);
		  t_u = (t_pred != t_alt) ? u_upd(e_u(t_up_e1), t_pred == up_took) : e_u(t_up_e1);
		  t_wr1 = 1'b1;
		  t_wr1_e = mk_e(w_up_sl, t_up_g1, t_c, t_u);
	       end
	  end
	else
	  begin
	     t_c = 3'd0;
	     t_u = 2'd0;
	     t_wr_base = 1'b1;
	     t_base_wr[2*w_up_sl +: 2] = up_took ? ((t_bctr == 2'd3) ? t_bctr : t_bctr + 2'd1) :
					 ((t_bctr == 2'd0) ? t_bctr : t_bctr - 2'd1);
	  end
	/* a misprediction allocates in a longer table: the first invalid or
	 * not useful, else every longer table's entry decays */
	if((t_pred != up_took) && !t_p2)
	  begin
	     if(!t_have_p && (!e_v(t_up_e1) || (e_u(t_up_e1) == 2'd0)))
	       begin
		  t_wr1 = 1'b1;
		  t_wr1_e = mk_e(w_up_sl, t_up_g1, up_took ? 3'd0 : 3'd7, 2'd0);
	       end
	     else if(!e_v(t_up_e2) || (e_u(t_up_e2) == 2'd0))
	       begin
		  t_wr2 = 1'b1;
		  t_wr2_e = mk_e(w_up_sl, t_up_g2, up_took ? 3'd0 : 3'd7, 2'd0);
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
	t_age = up_valid && up_cond && ((r_updates + 18'd1) == 18'd0);

	/* the BTB: the branch's entry, else an invalid way, else the LRU one,
	 * from the ranks after this cycle's lookup touch */
	for(int w = 0; w < BWAYS; w++)
	  begin
	     t_up_rank[w] = (lk_valid && (w_lk_set == w_up_set)) ? t_lk_rank[w] : r_brank[2*{w_up_set, 2'(w)} +: 2];
	  end
	t_bhave = 1'b0;
	t_bway = 2'd0;
	for(int w = 0; w < BWAYS; w++)
	  begin
	     if(r_bv[{w_up_set, 2'(w)}] && (r_btag[{w_up_set, 2'(w)}] == w_up_kk[27:LG_BSETS]) &&
		(r_bslot[{w_up_set, 2'(w)}] == w_up_sl))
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
		  if(!r_bv[{w_up_set, 2'(w)}])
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
     end

   /* the updates count: the useful counters age every 2^18 */
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_updates <= '0;
	  end
	else if(up_valid && up_cond)
	  begin
	     r_updates <= r_updates + 18'd1;
	  end
     end

   /* the TAGE's writes: the ageing (every entry's u halved, the update's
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
	     if(up_valid && up_cond && t_wr1)
	       begin
		  r_t1v[t_up_i1] <= e_v(t_wr1_e);
		  r_t1u[2*t_up_i1 +: 2] <= t_age ? {1'b0, t_wr1_e[1]} : t_wr1_e[1:0];
	       end
	     if(up_valid && up_cond && t_wr2)
	       begin
		  r_t2v[t_up_i2] <= e_v(t_wr2_e);
		  r_t2u[2*t_up_i2 +: 2] <= t_age ? {1'b0, t_wr2_e[1]} : t_wr2_e[1:0];
	       end
	     if(up_valid && up_cond && t_wr_base)
	       begin
		  r_basev[w_up_kk[LG_BASE_L-1:0]] <= 1'b1;
	       end
	  end
     end
   always_ff@(posedge clk)
     begin
	if(up_valid && up_cond && t_wr1)
	  begin
	     r_t1[t_up_i1] <= t_wr1_e[T_W-2:2];
	  end
	if(up_valid && up_cond && t_wr2)
	  begin
	     r_t2[t_up_i2] <= t_wr2_e[T_W-2:2];
	  end
	if(up_valid && up_cond && t_wr_base)
	  begin
	     r_base[w_up_kk[LG_BASE_L-1:0]] <= t_base_wr;
	  end
     end

   /* the BTB's writes: the lookup's touch, then the training's entry */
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
	     if(up_valid && up_btb)
	       begin
		  r_brank[8*w_up_set +: 8] <= {t_up_rank[3], t_up_rank[2], t_up_rank[1], t_up_rank[0]};
		  r_bv[{w_up_set, t_bway}] <= 1'b1;
	       end
	  end
     end
   always_ff@(posedge clk)
     begin
	if(up_valid && up_btb)
	  begin
	     r_btag[{w_up_set, t_bway}] <= w_up_kk[27:LG_BSETS];
	     r_bslot[{w_up_set, t_bway}] <= w_up_sl;
	     r_bcls[{w_up_set, t_bway}] <= up_cls;
	     r_btgt[{w_up_set, t_bway}] <= up_target;
	  end
     end

endmodule

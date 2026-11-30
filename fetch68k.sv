/* F4c (FE68K.md "F4"): the 68k front end's fetch unit in RTL -- the fetch
 * pc, the block queue with each block's history checkpoint, the fill
 * tracking, the speculative history -- driving the lookups (itlb68k,
 * l1i68k, bp68k) and the fill requests.  Decode is the C++ model's
 * (fe68k.cc): it reads the queue (view_*, through fe_cxx.sv's
 * fe68k_f4_view, before its tick) and drives the unit with commands (cmd,
 * fe68k_f4_cmds after its tick, registered): the invalidate, the retired
 * branch's history op, the restart, the levels decode owns (running,
 * stopped, the faulted page), and decode's pop / resteer / steer / push in
 * the order decode made them.
 *
 * A cycle's step has two stages.  A: last tick's commands, then this
 * cycle's fill response -- the view decode reads at this edge is A's (its
 * commands applied, the block fetch makes at this edge not yet there).  B:
 * fetch -- the lookup issued last cycle completes its block with this
 * cycle's answers (the ITLB's, the L1I's, bp68k's), then the next lookup
 * goes out.  F4b checked the same logic as a replica of the model's fetch,
 * a cycle behind it.
 *
 * Geometry (fe68k.cc): 4 blocks, each a 16-byte line's bytes [start, end),
 * up to 4 predictions (the BTB's ways); 8 fills tracked, 4 of the current
 * fetch tag in flight; 64 bytes fetched ahead; an 8-entry RAS. */
module fetch68k #(parameter BLK_W = 635) (input logic clk,
		input logic 	     reset,
		input logic 	     cmd_v,
		input logic [1023:0] cmd,
		/* the core's restart, in its cycle (held until acked: the first
		 * cycle is the new one) */
		input logic 	     core_rs_v,
		input logic [31:0]   core_rs_pc,
		input logic 	     core_rs_mc,
		/* the answer to the lookup out (lk_*) */
		input logic [2:0]    a_tr,
		input logic [31:0]   a_pa,
		input logic 	     a_hit,
		input logic [127:0]  a_w,
		input logic [95:0]   a_pd,
		input logic 	     a_pd_ok,
		input logic [3:0]    a_bp_hit,
		input logic [11:0]   a_bp_slot,
		input logic [11:0]   a_bp_cls,
		input logic [127:0]  a_bp_tgt,
		input logic [7:0]    a_bp_dir,
		/* the indirect predictor's entry for the line: its slot's
		 * indirect branch takes its target */
		input logic 	     a_itp_hit,
		input logic [2:0]    a_itp_slot,
		input logic [31:0]   a_itp_tgt,
		/* the fill response */
		input logic 	     f_v,
		input logic [4:0]    f_tag,
		input logic [127:0]  f_w,
		/* the MMU */
		input logic 	     m_gsr_busy,
		input logic 	     m_sup,
		input logic [31:0]   m_tc,
		input logic [31:0]   m_itt0,
		input logic [31:0]   m_itt1,
		/* the lookup (to itlb68k, l1i68k, bp68k) */
		output logic 	     lk_valid,
		output logic [31:0]  lk_start,
		output logic 	     lk_sup,
		output logic [47:0]  lk_ghr,
		/* the lookup going out at this edge (the arrays' block RAMs read
		 * with it: their answer is there with lk_*) */
		output logic 	     nlk_valid,
		output logic [31:0]  nlk_start,
		output logic [47:0]  nlk_ghr,
		/* the fill request (to fe_cxx.sv's fetch queue) */
		output logic 	     req_valid,
		output logic [3:0]   req_tag,
		output logic [31:0]  req_addr,
		output logic 	     req_nc,
		/* decode's view: stage A's queue and history */
		output logic [2:0]   view_qn,
		output logic [4*BLK_W-1:0] view_q,
		output logic [310:0] view_spec,
		output logic [31:0]  view_fpc,
		/* last cycle's fetch, for the model's statistics and its ITLB walk
		 * policy: {translation miss, a faulted block, untranslated, ITLB
		 * hit, a fill requested, an L1I miss, an L1I hit, an uncached fill
		 * requested}, bit 8 a lookup held for a gsr write, and the missed
		 * line, its S */
		output logic [8:0]   st,
		output logic [31:0]  st_line,
		output logic 	     st_sup);

   localparam NQ = 4, NR = 4, NF = 8, RAS = 8;
   localparam FETCH_AHEAD = 64, FETCH_OUTSTANDING = 4;
   localparam BC_COND = 3'd1, BC_CALL = 3'd3, BC_RET = 3'd4;

   typedef struct packed {
      logic [47:0] ghr;
      logic [2:0]  tos;
      logic [3:0]  n;
      logic [RAS-1:0][31:0] ras;
   } hist_t;

   typedef struct packed {
      logic [95:0] pd;       /* F5a: the line's predecode (l1i68k), 12 bits a parcel ... */
      logic 	   pd_ok;    /* ... when its line hit with it ready */
      logic [31:0] line;
      logic [31:0] start;
      logic [31:0] fin;      /* the model's end */
      logic [31:0] target;
      logic [31:0] pa;
      logic 	   taken;
      logic 	   nc;
      logic 	   fault;
      logic 	   filled;
      logic [127:0] w;       /* the line, as the model's words: word k = bytes 4k..4k+3, big-endian */
      logic [2:0]   nr;
      logic [NR-1:0][2:0] rslot;
      logic [NR-1:0][2:0] rcls;
      logic [NR-1:0] rtk;
      logic [NR-1:0][31:0] rtgt;
      /* the history checkpoint before its predictions */
      logic [47:0]  cghr;
      logic [2:0]   ctos;
      logic [3:0]   cn;
      logic [31:0]  ctop;
   } blk_t;

   typedef struct packed {
      logic [31:0] line;
      logic [31:0] tag;
      logic [31:0] epoch;
      logic 	   nc;
   } fill_t;

   /* ---- the state ---- */
   logic [31:0]  r_fpc, n_fpc;
   logic [31:0]  r_tag, n_tag;
   logic [31:0]  r_epoch, n_epoch;
   logic 	 r_hold, n_hold;
   logic [2:0] 	 r_out, n_out;
   logic [2:0] 	 r_qn, n_qn;
   blk_t 	 r_q[NQ], n_q[NQ];
   logic [3:0] 	 r_fn, n_fn;
   fill_t 	 r_f[NF], n_f[NF];
   hist_t 	 r_spec, n_spec;
   hist_t 	 r_ret, n_ret;   /* the retired history (a restart's) */
   /* the lookup out: answered this cycle */
   logic 	 r_lk, n_lk;
   logic [31:0]  r_lk_start, n_lk_start;
   logic [31:0]  r_lk_tag, n_lk_tag;
   logic 	 r_lk_sup, n_lk_sup;
   logic [47:0]  r_lk_ghr, n_lk_ghr;
   logic 	 r_req, n_req;
   logic [31:0]  r_req_addr, n_req_addr;
   logic 	 r_req_nc, n_req_nc;
   logic [3:0] 	 r_req_tag, n_req_tag;
   logic [8:0] 	 r_st, n_st;
   logic [31:0]  r_st_line, n_st_line;
   logic 	 r_st_sup, n_st_sup;
   /* the core's restart is held: its first cycle has gone */
   logic 	 r_rs_held, n_rs_held;
   logic 	 t_new_rs;
   logic [31:0]  t_rs_pc;
   /* stage A's result */
   logic [2:0] 	 t_a_qn;
   blk_t 	 t_a_q[NQ];
   hist_t 	 t_a_spec;
   logic [31:0]  t_a_fpc;

   /* ---- the history ops (fe68k.cc hist_t) ---- */
   function automatic hist_t h_shift(input hist_t h, input logic t);
      h_shift = h;
      h_shift.ghr = {h.ghr[46:0], t};
   endfunction
   function automatic hist_t h_push(input hist_t h, input logic [31:0] v);
      h_push = h;
      h_push.tos = h.tos + 3'd1;
      h_push.ras[h.tos + 3'd1] = v;
      h_push.n = (h.n == 4'd8) ? h.n : h.n + 4'd1;
   endfunction
   function automatic hist_t h_pop(input hist_t h);
      h_pop = h;
      h_pop.tos = h.tos - 3'd1;
      h_pop.n = (h.n == 4'd0) ? h.n : h.n - 4'd1;
   endfunction
   /* a block's prediction applied (fe68k.cc apply) */
   function automatic hist_t h_apply(input hist_t h, input logic [2:0] cls, input logic tk, input logic [31:0] e);
      h_apply = (cls == BC_COND) ? h_shift(h, tk) : (cls == BC_CALL) ? h_push(h, e) : (cls == BC_RET) ? h_pop(h) : h;
   endfunction
   /* a block's checkpoint over the history fetch has now (fe68k.cc ras_repair) */
   function automatic hist_t h_repair(input hist_t cur, input blk_t b);
      h_repair = cur;
      h_repair.ghr = b.cghr;
      h_repair.tos = b.ctos;
      h_repair.n = b.cn;
      h_repair.ras[b.ctos] = b.ctop;
   endfunction
   function automatic logic [31:0] r_end(input blk_t b, input int i);
      r_end = b.line + {28'd0, b.rslot[i], 1'b0} + 32'd2;
   endfunction
   /* the history after block b's predictions ending before e (with incl, at e too) */
   function automatic hist_t h_at(input hist_t cur, input blk_t b, input logic [31:0] e, input logic incl);
      hist_t h;
      begin
	 h = h_repair(cur, b);
	 for(int i = 0; i < NR; i++)
	   begin
	      if((3'(i) < b.nr) && ((r_end(b, i) < e) || (incl && (r_end(b, i) == e))))
		begin
		   h = h_apply(h, b.rcls[i], b.rtk[i], r_end(b, i));
		end
	   end
	 h_at = h;
      end
   endfunction

   /* the ITT match (itlb68k.sv tt_match) and S-independence (fe68k.cc s_free) */
   function automatic logic tt_match(input logic [31:0] tt, input logic [31:0] va, input logic sup);
      tt_match = tt[15] && (((va[31:24] ^ tt[31:24]) & ~tt[23:16]) == 8'd0) && !((tt[14:13] == 2'd0) && sup) &&
		 !((tt[14:13] == 2'd1) && !sup);
   endfunction
   function automatic logic s_free(input logic [31:0] va, input logic [31:0] tc, input logic [31:0] t0,
				   input logic [31:0] t1);
      logic m0, m1;
      begin
	 m0 = tt_match(t0, va, 1'b0) || tt_match(t1, va, 1'b0);
	 m1 = tt_match(t0, va, 1'b1) || tt_match(t1, va, 1'b1);
	 s_free = (m0 && m1) || (!m0 && !m1 && !tc[15]);
      end
   endfunction

   /* ---- the command vector (fe68k.cc f4_pack) ---- */
   wire [31:0] 	 w_flags = cmd[31:0];
   wire [31:0] 	 w_rs_pc = cmd[95:64];
   wire [31:0] 	 w_rs_pv = cmd[127:96];
   wire [31:0] 	 w_ifl_vpn = cmd[159:128];
   wire [31:0] 	 w_rh_val = cmd[191:160];
   /* where a restart into millicode resumes 68k fetch (0: none in flight) */
   wire [31:0] 	 w_mc_pc = cmd[223:192];
   wire 	 w_inv = w_flags[1];
   wire 	 w_rs = w_flags[2];
   wire 	 w_rs_push = w_flags[3];
   wire 	 w_running = w_flags[4];
   wire 	 w_stopped = w_flags[5];
   wire 	 w_ifl_v = w_flags[6];
   wire 	 w_ifl_s = w_flags[7];
   wire 	 w_rh_v = w_flags[8];
   wire 	 w_rh_took = w_flags[9];
   wire [1:0] 	 w_rh_op = w_flags[11:10];   /* 1 shift, 2 push, 3 pop */


   hist_t 	 t_h;
   blk_t 	 t_b;
   logic [31:0]  t_ahead;
   logic 	 t_can, t_done, t_pending, t_hit, t_stop;
   logic [127:0] t_c;
   logic [3:0] 	 t_op;
   logic [2:0] 	 t_k;
   logic [31:0]  t_e, t_tg, t_v;

   always_comb
     begin
	n_fpc = r_fpc;
	n_tag = r_tag;
	n_epoch = r_epoch;
	n_hold = r_hold;
	n_out = r_out;
	n_qn = r_qn;
	n_fn = r_fn;
	n_spec = r_spec;
	n_ret = r_ret;
	n_lk = 1'b0;
	n_lk_start = r_lk_start;
	n_lk_tag = r_lk_tag;
	n_lk_sup = r_lk_sup;
	n_lk_ghr = r_lk_ghr;
	n_req = 1'b0;
	n_req_addr = r_req_addr;
	n_req_nc = r_req_nc;
	n_req_tag = r_req_tag;
	n_st = 9'd0;
	n_st_line = r_st_line;
	n_st_sup = r_st_sup;
	n_rs_held = r_rs_held;
	t_new_rs = 1'b0;
	t_rs_pc = 32'd0;
	for(int i = 0; i < NQ; i++)
	  begin
	     n_q[i] = r_q[i];
	  end
	for(int i = 0; i < NF; i++)
	  begin
	     n_f[i] = r_f[i];
	  end
	t_h = r_spec;
	t_b = '0;
	t_ahead = 32'd0;
	t_can = 1'b0;
	t_done = 1'b0;
	t_pending = 1'b0;
	t_hit = 1'b0;
	t_stop = 1'b0;
	t_c = '0;
	t_op = 4'd0;
	t_k = 3'd0;
	t_e = 32'd0;
	t_tg = 32'd0;
	t_v = 32'd0;

	/* ---- stage A: last tick's commands ---- */
	if(cmd_v)
	  begin
	     /* the invalidate */
	     if(w_inv)
	       begin
		  n_epoch = n_epoch + 32'd1;
		  n_qn = 3'd0;
		  n_hold = 1'b1;
	       end
	     /* the retired branch's history */
	     if(w_rh_v)
	       begin
		  case(w_rh_op)
		    2'd1: n_ret = h_shift(n_ret, w_rh_took);
		    2'd2: n_ret = h_push(n_ret, w_rh_val);
		    2'd3: n_ret = h_pop(n_ret);
		    default: ;
		  endcase
	       end
	     /* the restart */
	     if(w_rs)
	       begin
		  n_qn = 3'd0;
		  n_spec = n_ret;
		  if(w_rs_push)
		    begin
		       n_spec = h_push(n_spec, w_rs_pv);
		    end
		  n_hold = 1'b0;
		  n_tag = n_tag + 32'd1;
		  n_out = 3'd0;
		  n_fpc = w_rs_pc;
	       end
	     /* decode's commands, in order */
	     for(int c = 0; c < 6; c++)
	       begin
		  t_c = cmd[256 + 128 * c +: 128];
		  t_op = t_c[3:0];
		  t_k = t_c[6:4];
		  t_e = t_c[63:32];
		  t_tg = t_c[95:64];
		  t_v = t_c[127:96];
		  if(t_op == 4'd1)
		    begin
		       /* pop: the head blocks decode is done with */
		       for(int j = 0; j < NQ; j++)
			 begin
			    if(3'(j) + t_k < 3'(NQ))
			      begin
				 n_q[j] = n_q[j + int'(t_k)];
			      end
			 end
		       n_qn = n_qn - t_k;
		    end
		  else if(t_op == 4'd2)
		    begin
		       /* resteer: block k ends at e taken to tg (taken), or runs
			* to its line's end; the blocks after it go; history = its
			* checkpoint + its predictions before e (with incl, at e)
			* + the op (1 push e, 2 pop) */
		       t_b = n_q[2'(t_k)];
		       t_h = h_at(n_spec, t_b, t_e, t_c[9]);
		       if(t_c[11:10] == 2'd1)
			 begin
			    t_h = h_push(t_h, t_e);
			 end
		       else if(t_c[11:10] == 2'd2)
			 begin
			    t_h = h_pop(t_h);
			 end
		       for(int i = NR - 1; i >= 0; i--)
			 begin
			    if((3'(i) < t_b.nr) && !((r_end(t_b, i) < t_e) || (t_c[8] && (r_end(t_b, i) == t_e))))
			      begin
				 t_b.nr = 3'(i);
			      end
			 end
		       t_b.taken = t_c[8];
		       t_b.target = t_tg;
		       t_b.fin = t_c[8] ? t_e : t_b.line + 32'd16;
		       n_q[2'(t_k)] = t_b;
		       n_qn = t_k + 3'd1;
		       n_spec = t_h;
		       n_tag = n_tag + 32'd1;
		       n_out = 3'd0;
		       n_fpc = t_c[8] ? t_tg : t_b.line + 32'd16;
		    end
		  else if(t_op == 4'd3)
		    begin
		       /* steer: every block goes, history = the decode point's (v: dpc) */
		       if(n_qn != 3'd0)
			 begin
			    n_spec = h_at(n_spec, n_q[0], t_v, 1'b1);
			 end
		       n_qn = 3'd0;
		       n_tag = n_tag + 32'd1;
		       n_out = 3'd0;
		       n_fpc = t_tg;
		    end
		  else if(t_op == 4'd4)
		    begin
		       n_spec = h_push(n_spec, t_v);
		    end
	       end
	  end
	/* ---- stage A: the fill response (in request order) ---- */
	if(f_v)
	  begin
	     if((n_f[0].tag == n_tag) && (f_tag[3:0] == n_tag[3:0]))
	       begin
		  n_out = n_out - 3'd1;
	       end
	     if(n_f[0].epoch == n_epoch)
	       begin
		  for(int i = 0; i < NQ; i++)
		    begin
		       if((3'(i) < n_qn) && !n_q[i].filled && !n_q[i].fault && (n_q[i].nc == n_f[0].nc) &&
			  (n_q[i].pa == n_f[0].line))
			 begin
			    if(n_f[0].nc && f_tag[4])
			      begin
				 n_q[i].fault = 1'b1;
			      end
			    else
			      begin
				 n_q[i].w = f_w;
				 n_q[i].filled = 1'b1;
			      end
			 end
		    end
	       end
	     for(int i = 0; i < NF - 1; i++)
	       begin
		  n_f[i] = n_f[i + 1];
	       end
	     n_f[NF - 1] = '0;
	     n_fn = n_fn - 4'd1;
	  end
	t_a_qn = n_qn;
	for(int i = 0; i < NQ; i++)
	  begin
	     t_a_q[i] = n_q[i];
	  end
	t_a_spec = n_spec;
	t_a_fpc = n_fpc;

	/* ---- stage B: fetch -- the last lookup's block, then the next lookup ---- */
	if(cmd_v && w_running)
	  begin
	     for(int i = 0; i < NQ; i++)
	       begin
		  if(3'(i) < n_qn)
		    begin
		       t_ahead = t_ahead + (n_q[i].fin - n_q[i].start);
		    end
	       end
	     t_can = !w_stopped && !n_hold && (n_fpc[31:4] != 28'hfffffff) &&
		     ((n_qn == 3'd0) || !n_q[2'(n_qn - 3'd1)].fault);
	     if(r_lk && t_can && (r_lk_tag == n_tag) && (r_lk_start == n_fpc))
	       begin
		  t_b = '0;
		  t_b.line = {r_lk_start[31:4], 4'd0};
		  t_b.start = r_lk_start;
		  t_b.fin = t_b.line + 32'd16;
		  t_b.cghr = n_spec.ghr;
		  t_b.ctos = n_spec.tos;
		  t_b.cn = n_spec.n;
		  t_b.ctop = n_spec.ras[n_spec.tos];
		  if(!a_tr[0])
		    begin
		       if(w_ifl_v && (w_ifl_s == r_lk_sup) && (w_ifl_vpn[19:0] == t_b.line[31:12]))
			 begin
			    /* a faulted block on the faulted page */
			    t_b.fault = 1'b1;
			    n_q[2'(n_qn)] = t_b;
			    n_qn = n_qn + 3'd1;
			    n_fpc = t_b.line + 32'd16;
			    t_done = 1'b1;
			    n_st[6] = 1'b1;
			 end
		       else
			 begin
			    /* a translation miss: the model's walk policy decides */
			    n_st[7] = 1'b1;
			    n_st_line = t_b.line;
			    n_st_sup = r_lk_sup;
			 end
		    end
		  else
		    begin
		       n_st[5] = a_tr[1];
		       n_st[4] = !a_tr[1];
		       t_b.pa = {a_pa[31:4], 4'd0};
		       t_b.nc = a_tr[2];
		       t_hit = a_hit && !t_b.nc;
		       t_pending = 1'b0;
		       for(int i = 0; i < NF; i++)
			 begin
			    if((4'(i) < n_fn) && (n_f[i].line == t_b.pa) && (n_f[i].epoch == n_epoch) &&
			       (n_f[i].nc == t_b.nc))
			      begin
				 t_pending = 1'b1;
			      end
			 end
		       if(t_hit || t_pending || ((n_out < 3'(FETCH_OUTSTANDING)) && (n_fn < 4'(NF))))
			 begin
			    if(t_hit)
			      begin
				 t_b.w = a_w;
				 t_b.filled = 1'b1;
				 t_b.pd = a_pd;
				 t_b.pd_ok = a_pd_ok;
				 n_st[1] = 1'b1;
			      end
			    else
			      begin
				 n_st[2] = 1'b1;
			      end
			    /* the BTB's ways in end order, each applied to the
			     * history; the first taken ends the block */
			    t_stop = 1'b0;
			    for(int s = 0; s < 8; s++)
			      begin
				 for(int w = 0; w < 4; w++)
				   begin
				      if(!t_stop && a_bp_hit[w] && (a_bp_slot[3*w +: 3] == 3'(s)))
					begin
					   t_b.rslot[2'(t_b.nr)] = 3'(s);
					   t_b.rcls[2'(t_b.nr)] = a_bp_cls[3*w +: 3];
					   t_b.rtk[2'(t_b.nr)] = (a_bp_cls[3*w +: 3] == BC_COND) ? a_bp_dir[s] : 1'b1;
					   t_b.rtgt[2'(t_b.nr)] = (a_bp_cls[3*w +: 3] == BC_RET) ? n_spec.ras[n_spec.tos] :
								  (a_itp_hit && (a_itp_slot == 3'(s)) &&
								   (a_bp_cls[3*w +: 3] != BC_COND)) ? a_itp_tgt :
								  a_bp_tgt[32*w +: 32];
					   n_spec = h_apply(n_spec, a_bp_cls[3*w +: 3], t_b.rtk[2'(t_b.nr)],
							    t_b.line + {28'd0, 3'(s), 1'b0} + 32'd2);
					   if(t_b.rtk[2'(t_b.nr)])
					     begin
						t_b.fin = t_b.line + {28'd0, 3'(s), 1'b0} + 32'd2;
						t_b.taken = 1'b1;
						t_b.target = t_b.rtgt[2'(t_b.nr)];
						t_stop = 1'b1;
					     end
					   t_b.nr = t_b.nr + 3'd1;
					end
				   end
			      end
			    n_fpc = t_b.taken ? t_b.target : t_b.line + 32'd16;
			    if(!t_hit && !t_pending)
			      begin
				 n_req = 1'b1;
				 n_req_addr = t_b.pa;
				 n_req_nc = t_b.nc;
				 n_req_tag = n_tag[3:0];
				 n_st[3] = 1'b1;
				 n_st[0] = t_b.nc;
				 n_f[3'(n_fn)] = '{line: t_b.pa, tag: n_tag, epoch: n_epoch, nc: t_b.nc};
				 n_fn = n_fn + 4'd1;
				 n_out = n_out + 3'd1;
			      end
			    n_q[2'(n_qn)] = t_b;
			    n_qn = n_qn + 3'd1;
			    t_done = 1'b1;
			 end
		    end
		  if(t_done)
		    begin
		       t_ahead = t_ahead + (t_b.fin - t_b.start);
		    end
	       end
	     /* the next lookup (the gsr hold: S may change, and the line's
	      * translation depends on it) */
	     t_can = !w_stopped && !n_hold && (n_fpc[31:4] != 28'hfffffff) &&
		     ((n_qn == 3'd0) || !n_q[2'(n_qn - 3'd1)].fault);
	     n_st[8] = t_can && (t_ahead < 32'(FETCH_AHEAD)) && (n_qn < 3'(NQ)) &&
		       m_gsr_busy && !s_free({n_fpc[31:4], 4'd0}, m_tc, m_itt0, m_itt1);
	     if(t_can && (t_ahead < 32'(FETCH_AHEAD)) && (n_qn < 3'(NQ)) &&
		!(m_gsr_busy && !s_free({n_fpc[31:4], 4'd0}, m_tc, m_itt0, m_itt1)))
	       begin
		  n_lk = 1'b1;
		  n_lk_start = n_fpc;
		  n_lk_tag = n_tag;
		  n_lk_sup = m_sup;
		  n_lk_ghr = n_spec.ghr;
	       end
	  end
	/* ---- the core's restart, in its cycle: its lookup goes out now.  The
	 * restart itself is the model's command (it clears the queue, restores
	 * the retired history with this cycle's retired branch, sets the
	 * fetch pc) at the next edge; that edge completes this lookup only if
	 * its pc and tag are the ones the command left (else it is dropped and
	 * fetch looks up again).  The lookup's TAGE history is the retired one
	 * before this cycle's branch: only the first block's directions can
	 * differ ---- */
	t_new_rs = core_rs_v && !r_rs_held;
	n_rs_held = core_rs_v && (r_rs_held || t_new_rs);
	if(t_new_rs)
	  begin
	     t_rs_pc = core_rs_mc ? w_mc_pc : core_rs_pc;
	     n_lk = 1'b0;
	     if(!(core_rs_mc && (w_mc_pc == 32'd0)) && (t_rs_pc[31:4] != 28'hfffffff) &&
		!(m_gsr_busy && !s_free({t_rs_pc[31:4], 4'd0}, m_tc, m_itt0, m_itt1)))
	       begin
		  n_lk = 1'b1;
		  n_lk_start = t_rs_pc;
		  n_lk_tag = n_tag + 32'd1;
		  n_lk_sup = m_sup;
		  n_lk_ghr = n_ret.ghr;
	       end
	  end
     end

   assign lk_valid = r_lk;
   assign lk_start = r_lk_start;
   assign lk_sup = r_lk_sup;
   assign lk_ghr = r_lk_ghr;
   assign nlk_valid = n_lk;
   assign nlk_start = n_lk_start;
   assign nlk_ghr = n_lk_ghr;
   assign req_valid = r_req;
   assign req_tag = r_req_tag;
   assign req_addr = r_req_addr;
   assign req_nc = r_req_nc;
   assign st = r_st;
   assign st_line = r_st_line;
   assign st_sup = r_st_sup;
   assign view_qn = t_a_qn;
   assign view_spec = t_a_spec;
   assign view_fpc = t_a_fpc;
   always_comb
     begin
	for(int i = 0; i < NQ; i++)
	  begin
	     view_q[BLK_W*i +: BLK_W] = t_a_q[i];
	  end
     end

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_fpc <= '0;
	     r_tag <= '0;
	     r_epoch <= '0;
	     r_hold <= 1'b0;
	     r_out <= '0;
	     r_qn <= '0;
	     r_fn <= '0;
	     r_spec <= '0;
	     r_ret <= '0;
	     r_lk <= 1'b0;
	     r_lk_start <= '0;
	     r_lk_tag <= '0;
	     r_lk_sup <= 1'b0;
	     r_lk_ghr <= '0;
	     r_req <= 1'b0;
	     r_req_addr <= '0;
	     r_req_nc <= 1'b0;
	     r_req_tag <= '0;
	     r_st <= '0;
	     r_st_line <= '0;
	     r_st_sup <= 1'b0;
	     r_rs_held <= 1'b0;
	     for(int i = 0; i < NQ; i++)
	       begin
		  r_q[i] <= '0;
	       end
	     for(int i = 0; i < NF; i++)
	       begin
		  r_f[i] <= '0;
	       end
	  end
	else
	  begin
	     r_fpc <= n_fpc;
	     r_tag <= n_tag;
	     r_epoch <= n_epoch;
	     r_hold <= n_hold;
	     r_out <= n_out;
	     r_qn <= n_qn;
	     r_fn <= n_fn;
	     r_spec <= n_spec;
	     r_ret <= n_ret;
	     r_lk <= n_lk;
	     r_lk_start <= n_lk_start;
	     r_lk_tag <= n_lk_tag;
	     r_lk_sup <= n_lk_sup;
	     r_lk_ghr <= n_lk_ghr;
	     r_req <= n_req;
	     r_req_addr <= n_req_addr;
	     r_req_nc <= n_req_nc;
	     r_req_tag <= n_req_tag;
	     r_st <= n_st;
	     r_st_line <= n_st_line;
	     r_st_sup <= n_st_sup;
	     r_rs_held <= n_rs_held;
	     for(int i = 0; i < NQ; i++)
	       begin
		  r_q[i] <= n_q[i];
	       end
	     for(int i = 0; i < NF; i++)
	       begin
		  r_f[i] <= n_f[i];
	       end
	  end
     end

endmodule

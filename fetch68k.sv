/* F4c (FE68K.md "F4"): the 68k front end's fetch unit in RTL -- the fetch
 * pc, the block queue with each block's history checkpoint, the fill
 * tracking, the speculative history -- driving the lookups (itlb68k,
 * l1i68k, bp68k) and the fill requests.  Decode is the C++ model's
 * (fe68k.cc): it reads the queue (view_*, through fe.sv's
 * fe68k_f4_view, before its tick) and drives the unit with commands (cmd,
 * fe68k_f4_cmds after its tick, registered): the invalidate, the retired
 * branch's history op, the restart, the levels decode owns (running,
 * stopped, the faulted page), and decode's pop / resteer / steer / push in
 * the order decode made them.
 *
 * A cycle has two stages, side by side.  A: last tick's commands, then this
 * cycle's fill response -- the view decode reads at this edge is A's (its
 * commands applied, the block fetch makes at this edge not yet there).  B:
 * fetch -- the lookup issued last cycle completes its block with this
 * cycle's answers (the ITLB's, the L1I's, bp68k's), then the next lookup
 * goes out.  B works from the registers, not from A's result: a command
 * that moves the fetch pc or the history (t_kill) drops B's block, and the
 * lookup goes out again.  A pop does not (the ring's tail does not move with
 * it), and the restart's own early lookup completes from the restart's
 * values (t_bs, t_bfpc).
 *
 * The next lookup goes out before this one's answer (FE68K.md "a fast
 * predictor and an overriding one"): a small table indexed by the lookup's
 * pc (r_ft: the blocks that ended taken, their targets) gives the next pc in
 * one cycle.  bp68k's answer overrides it: stage B makes the block and the
 * fetch pc (r_fpc) from it, and a lookup that is not at r_fpc is dropped and
 * goes out again from there, a cycle lost.  So a lookup leaves before the
 * history of the block ahead of it is known: bp68k is read with the history
 * at that block's start (r_pghr), and trained with the one it was read with.
 *
 * Geometry: 8 blocks (fe68k.cc: 4), each a 16-byte line's bytes [start, end),
 * up to 4 predictions (the BTB's ways); 8 fills tracked, 4 of the current
 * fetch tag in flight; an 8-entry RAS.
 *
 * R1 (FE68K.md "fetch records"): each block is a fetch record, its index
 * (frec, with a wrap bit) given from an in-order table of NFR when fetch
 * makes it; every uop decoded from it carries the index to retire (uop.vh
 * frec), and the core's report of the youngest retired one (ret_frec) frees
 * the records before it.  A lookup goes out only with a record free for its
 * block.  Dropped blocks give theirs back: decode's resteer keeps blocks
 * 0..k (the tail goes to k's + 1); a steer or an invalidate drops every
 * block but keeps the head block's record (its instructions may be in
 * flight); the restart (at the ROB's head: nothing younger survives) empties
 * the table by moving the head to the tail, so the blocks after it take new
 * indices -- the retire report of the uop that made the restart can come
 * after the restart, and must not name a reused index.  A retired index
 * outside [head, tail) is an error (fr_bad: a record freed under an
 * instruction in flight, or never given), but for one behind the head
 * between a restart and the first retire inside the table (stale). */
module fetch68k #(parameter BLK_W = 543) (input logic clk,
		input logic 	     reset,
		input logic 	     cmd_v,
		/* R1: the core's retire report: the youngest retired uop's fetch record */
		input logic [5:0]    ret_frec,
		/* R3b: the verify stage's resteer (rec68k.sv) for the instruction
		 * decode took last tick, valid with vf_ok, at its end vf_end */
		input logic 	     vf_ok,
		input logic [31:0]   vf_end,
		input logic 	     vf_rs_v,
		input logic 	     vf_rs_tk,
		input logic [31:0]   vf_rs_tgt,
		input logic 	     vf_rs_incl,
		input logic [1:0]    vf_rs_hop,
		input logic [1023:0] cmd,
		/* H3 (FE68K.md "H"): the RTL's take of a PLA record this cycle
		 * (fe.sv w_take), registered here and applied in the next
		 * cycle's stage A, before that cycle's commands (they are
		 * younger; Cut 1, FE68K.md "Timing"): the verify
		 * stage's resteer of block dt_bi at the instruction's end dt_end
		 * (dt_rs_*), then the pop -- the blocks through dt_bi when it is
		 * predicted taken, else the head blocks that end by dt_end */
		input logic 	     dt_v,
		input logic [31:0]   dt_end,
		input logic 	     dt_pred,
		input logic [1:0]    dt_bi,
		input logic 	     dt_rs,   /* (E1: a millicode entry has no resteer) */
		/* N7a: the RTL's own commands after the take's (an exception
		 * entry's steer to its handler, line A's RAS push) */
		input logic [127:0]  rx_cmd[2],
		/* H3: this cycle's commands drop or redirect the queue (an
		 * invalidate, the restart, a steer): no take may apply here */
		output logic 	     cmd_flush,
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
		/* the fill request (to fe.sv's fetch queue) */
		output logic 	     req_valid,
		output logic [3:0]   req_tag,
		output logic [31:0]  req_addr,
		output logic 	     req_nc,
		/* decode's view: stage A's queue and history */
		output logic [2:0]   view_qn,
		output logic [4*BLK_W-1:0] view_q,
		output logic [310:0] view_spec,
		output logic [31:0]  view_fpc,
		/* the queue and history as registered: the ring by its
		 * physical slots, its head, its blocks (the front end's
		 * windows are read from these, not from stage A's) */
		output logic [8*BLK_W-1:0] ring_q,
		output logic [2:0]   ring_hd,
		output logic [3:0]   ring_qn,
		output logic [310:0] ring_spec,
		/* last cycle's fetch, for the model's statistics and its ITLB walk
		 * policy: {translation miss, a faulted block, untranslated, ITLB
		 * hit, a fill requested, an L1I miss, an L1I hit, an uncached fill
		 * requested}, bit 8 a lookup held for a gsr write, and the missed
		 * line, its S */
		/* R1: the fetch-record table ({head, tail}, wrap bits included),
		 * a lookup held for a full table, and a retired index outside it */
		output logic [9:0]   fr_ht,
		output logic 	     fr_stall,
		output logic 	     fr_bad,
		/* R3b: a branch-path resteer that took the verify stage's, or fell back to decode's */
		output logic 	     vf_used,
		output logic 	     vf_fb,
		/* R2: a record given this cycle (its index, line and starting
		 * history: trn68k.sv), and the retired history (the TAGE's for a
		 * conditional fetch did not predict) */
		output logic 	     al_v,
		output logic [4:0]   al_frec,
		output logic [31:0]  al_line,
		output logic [47:0]  al_ghr,
		output logic [47:0]  ret_ghr,
		output logic [31:0]  ret_top,
		output logic 	     ret_top_v,
		output logic [8:0]   st,
		output logic [31:0]  st_line,
		output logic 	     st_sup);

   localparam NQ = 8, NR = 4, NF = 8, RAS = 8, NFR = 16;
   localparam FETCH_OUTSTANDING = 4;
   localparam LG_FT = 9, FTAG_W = 12;
   localparam BC_COND = 3'd1, BC_CALL = 3'd3, BC_RET = 3'd4;

   `include "fe68k_blk.vh"

   typedef struct packed {
      logic [31:0] line;
      logic [31:0] tag;
      logic [31:0] epoch;
      logic 	   nc;
   } fill_t;

   /* ---- the state ---- */
   logic [31:0]  r_fpc, n_fpc;
   /* R1: the fetch-record table: head (oldest live) and tail (next given), wrap bits included */
   logic [4:0] 	 r_fr_head, n_fr_head, r_fr_tail, n_fr_tail;
   logic [4:0] 	 t_fr_d;
   logic 	 t_fr_bad, t_fr_stall;
   logic 	 t_al_v;
   logic 	 t_rtk, t_rincl, t_vf_used, t_vf_fb;
   logic [1:0] 	 t_rhop;
   logic [31:0]  t_rtg;
   logic [4:0] 	 t_al_frec;
   logic [31:0]  t_al_line;
   logic [47:0]  t_al_ghr;
   logic 	 r_fr_stale, n_fr_stale;   /* a restart's late retire reports may come */
   logic [31:0]  r_tag, n_tag;
   logic [31:0]  r_epoch, n_epoch;
   logic 	 r_hold, n_hold;
   logic [2:0] 	 r_out, n_out;
   logic [3:0] 	 r_qn, n_qn;
   /* N9 step 4: the queue is a ring -- logical block i is r_q[r_hd + i]; a
    * pop moves the head, no block moves */
   logic [2:0] 	 r_hd, n_hd;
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
   /* Cut 1: decode's update of the last cycle */
   logic 	 r_dt_v, r_dt_pred, r_dt_rs, r_vf_ok, r_vf_rs_tk, r_vf_rs_incl;
   logic [31:0]  r_dt_end, r_vf_end, r_vf_rs_tgt;
   logic [1:0] 	 r_dt_bi, r_vf_rs_hop;
   logic [127:0] r_rx_cmd[2];
   always_ff@(posedge clk)
     begin
	r_dt_v <= !reset && dt_v;
	r_dt_end <= dt_end;
	r_dt_pred <= dt_pred;
	r_dt_bi <= dt_bi;
	r_dt_rs <= dt_rs && vf_rs_v;
	r_vf_ok <= vf_ok && vf_rs_v;
	r_vf_end <= vf_end;
	r_vf_rs_tk <= vf_rs_tk;
	r_vf_rs_tgt <= vf_rs_tgt;
	r_vf_rs_incl <= vf_rs_incl;
	r_vf_rs_hop <= vf_rs_hop;
	r_rx_cmd[0] <= reset ? 128'd0 : rx_cmd[0];
	r_rx_cmd[1] <= reset ? 128'd0 : rx_cmd[1];
     end
   /* the fast next-pc table, read at the lookup out */
   typedef struct packed {
      logic 		 v;
      logic [FTAG_W-1:0] tag;
      logic [31:0] 	 target;
   } ft_t;
   ft_t 	 r_ft[(1<<LG_FT)-1:0];
   ft_t 	 t_ft, n_fw, r_fw;
   logic [LG_FT-1:0] w_ft_ix, r_fw_ix;
   logic 	 r_reset;   /* reset a cycle ago: the sweep starts at row 0 */
   logic [FTAG_W-1:0] w_ft_tag;
   logic 	 n_fw_v, r_fw_v, t_ft_hit, t_chain, t_room, t_gsr, t_go;
   logic [31:0]  t_ia;
   /* the lookup out is the core's restart's: its fetch pc comes this cycle */
   logic 	 r_lk_rs, n_lk_rs;
   /* the history at the start of the block before r_fpc's */
   logic [47:0]  r_pghr, n_pghr;
   assign t_ft = r_ft[w_ft_ix];
   assign t_ft_hit = t_ft.v && (t_ft.tag == w_ft_tag);
   assign w_ft_ix = r_lk_start[LG_FT:1] ^ {4'd0, r_lk_start[15:11]};
   assign w_ft_tag = r_lk_start[17:6] ^ {r_lk_start[23:18], r_lk_start[29:24]};
   always_ff@(posedge clk)
     begin
	/* reset sweeps zeros through the table, a row a cycle, as bp68k's does */
	r_fw_v <= reset || n_fw_v;
	r_fw <= reset ? '0 : n_fw;
	r_reset <= reset;
	if(!reset)
	  begin
	     r_fw_ix <= w_ft_ix;
	  end
	else if(r_reset)
	  begin
	     r_fw_ix <= r_fw_ix + 1'b1;
	  end
	else
	  begin
	     r_fw_ix <= '0;
	  end
	if(r_fw_v)
	  begin
	     r_ft[r_fw_ix] <= r_fw;
	  end
     end
   /* stage A's result */
   logic [3:0] 	 t_a_qn;
   logic [2:0] 	 t_a_hd;
   logic [2:0] 	 t_p, t_rel;
   logic [2:0] 	 t_js, t_is, t_slot_m1;   /* slots (3 bits: they wrap) */
   blk_t 	 t_a_q[NQ];
   hist_t 	 t_a_spec;
   logic [31:0]  t_a_fpc;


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
   hcmp_t 	 t_cmp;
   logic 	 t_can, t_done, t_pending, t_hit, t_stop;
   /* stage B's start: a command that drops its block, the ring's tail, the
    * history and fetch pc (the registers', or the restart's) */
   logic 	 t_kill;
   logic [2:0] 	 t_slot;
   hist_t 	 t_rsh, t_bs;
   logic [31:0]  t_bfpc;
   logic [127:0] t_c;
   logic [3:0] 	 t_op;
   logic [2:0] 	 t_k;
   logic [31:0]  t_e, t_tg, t_v;
   /* stage B's ways (N9 step 4) */
   logic [3:0] 	 t_wtk, t_wrec;
   logic [1:0] 	 t_wrank[4];
   logic [31:0]  t_wtgt[4];
   logic [2:0] 	 t_ncond, t_lcls;
   logic 	 t_ltk;
   logic [31:0]  t_lend;
   /* what the pop and the RTL take's steer (r_rx_cmd[0]) need of each ring
    * slot, from the registers, before the pop says which slot is the head:
    * the block is done by the pop's end (t_pf; t_pl: it would be, run to its
    * line's end), its history at the steer's point (t_sum) */
   logic [NQ-1:0] t_pf, t_pl;
   hsum_t 	 t_sum[NQ], t_hs;
   logic 	 t_hs_v, t_si;
   logic [1:0] 	 t_hop;
   logic [31:0]  t_se, t_hop_v;

   always_comb
     begin
	n_fpc = r_fpc;
	n_tag = r_tag;
	n_epoch = r_epoch;
	n_hold = r_hold;
	n_out = r_out;
	n_qn = r_qn;
	n_hd = r_hd;
	n_fn = r_fn;
	n_spec = r_spec;
	n_fr_head = r_fr_head;
	n_fr_tail = r_fr_tail;
	n_fr_stale = r_fr_stale;
	n_ret = r_ret;
	n_pghr = r_pghr;
	n_lk_rs = 1'b0;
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
	/* one history correction a cycle: decode's resteer (c is 6) or the RTL
	 * take's steer or cut (c is 8), never both.  Each picks its block's
	 * sum (t_hs); the history takes it once, after the commands, and then
	 * at most one push or pop (t_hop) */
	t_se = (r_dt_v && r_dt_rs) ? r_dt_end : (r_rx_cmd[0][3:0] == 4'd3) ? r_rx_cmd[0][127:96] : r_rx_cmd[0][63:32];
	t_si = (r_dt_v && r_dt_rs) ? r_vf_rs_incl : (r_rx_cmd[0][3:0] == 4'd3);
	t_hs = '0;
	t_hs_v = 1'b0;
	t_hop = 2'd0;
	t_hop_v = 32'd0;
	for(int i = 0; i < NQ; i++)
	  begin
	     t_pl[i] = (r_q[i].line + 32'd16) <= r_dt_end;
	     t_pf[i] = r_q[i].filled && !r_q[i].taken && (r_q[i].fin <= r_dt_end);
	     t_sum[i] = h_sum(r_q[i], t_se, t_si);
	  end
	t_b = '0;
	t_cmp = '0;
	t_kill = f_v && f_tag[4] && r_f[0].nc;   /* (an uncached fill's fault stops fetch) */
	t_slot = r_hd + r_qn[2:0];
	t_slot_m1 = t_slot - 3'd1;
	t_rsh = r_spec;
	t_bs = r_spec;
	t_bfpc = r_fpc;
	t_can = 1'b0;
	t_done = 1'b0;
	t_pending = 1'b0;
	t_hit = 1'b0;
	t_stop = 1'b0;
	t_p = 3'd0;
	t_rel = 3'd0;
	t_wtk = 4'd0;
	t_wrec = 4'd0;
	t_ncond = 3'd0;
	t_lcls = 3'd0;
	t_ltk = 1'b0;
	t_lend = 32'd0;
	for(int w = 0; w < 4; w++)
	  begin
	     t_wrank[w] = 2'd0;
	     t_wtgt[w] = 32'd0;
	  end
	t_c = '0;
	t_op = 4'd0;
	t_k = 3'd0;
	t_e = 32'd0;
	t_tg = 32'd0;
	t_v = 32'd0;

	/* ---- R1: the retire report frees the records before the retired one ---- */
	t_fr_bad = 1'b0;
	t_fr_stall = 1'b0;
	t_al_v = 1'b0;
	t_vf_used = 1'b0;
	t_vf_fb = 1'b0;
	t_rtk = 1'b0;
	t_rincl = 1'b0;
	t_rhop = 2'd0;
	t_rtg = 32'd0;
	t_al_frec = '0;
	t_al_line = '0;
	t_al_ghr = '0;
	t_fr_d = ret_frec[4:0] - n_fr_head;
	if(ret_frec[5])
	  begin
	     if(t_fr_d < (n_fr_tail - n_fr_head))
	       begin
		  n_fr_head = ret_frec[4:0];
		  n_fr_stale = 1'b0;
	       end
	     else if(!(n_fr_stale && t_fr_d[4]))
	       begin
		  t_fr_bad = 1'b1;
	       end
	  end
	/* ---- stage A: last tick's commands ---- */
	if(cmd_v)
	  begin
	     /* decode's commands, in order, last cycle's (Cut 1); then (H3) the RTL take's resteer
	      * and pop (op 5: the head blocks that end by e, the model's
	      * pop_done) */
	     for(int c = 0; c < 10; c++)
	       begin
		  if(c >= 8)
		    begin
		       t_c = r_rx_cmd[c - 8];
		    end
		  else if(c < 6)
		    begin
		       t_c = cmd[256 + 128 * c +: 128];
		    end
		  else if(c == 6)
		    begin
		       t_c = '0;
		       if(r_dt_v && r_dt_rs)
			 begin
			    t_c[3:0] = 4'd2;
			    t_c[6:4] = {1'b0, r_dt_bi};
			    t_c[8] = r_vf_rs_tk;
			    t_c[9] = r_vf_rs_incl;
			    t_c[11:10] = r_vf_rs_hop;
			    t_c[63:32] = r_dt_end;
			    t_c[95:64] = r_vf_rs_tgt;
			 end
		    end
		  else
		    begin
		       t_c = '0;
		       if(r_dt_v)
			 begin
			    t_c[3:0] = r_dt_pred ? 4'd1 : 4'd5;
			    t_c[6:4] = {1'b0, r_dt_bi} + 3'd1;
			    t_c[63:32] = r_dt_end;
			 end
		    end
		  t_op = t_c[3:0];
		  t_k = t_c[6:4];
		  t_e = t_c[63:32];
		  t_tg = t_c[95:64];
		  t_v = t_c[127:96];
		  if((t_op == 4'd2) || (t_op == 4'd3) || (t_op == 4'd4))
		    begin
		       t_kill = 1'b1;
		    end
		  if(t_op == 4'd1)
		    begin
		       /* pop: the head blocks decode is done with */
		       n_hd = n_hd + t_k;
		       n_qn = n_qn - t_k;
		    end
		  else if(t_op == 4'd2)
		    begin
		       /* resteer: block k ends at e taken to tg (taken), or runs
			* to its line's end; the blocks after it go; history = its
			* checkpoint + its predictions before e (with incl, at e)
			* + the op (1 push e, 2 pop) */
		       /* R3b: decode's resteer from the branch path (bit 12) takes
			* the verify stage's direction, target, history op and
			* incl (rec68k.sv, this cycle), when it decided on the same
			* end */
		       t_rtk = t_c[8];
		       t_rincl = t_c[9];
		       t_rhop = t_c[11:10];
		       t_rtg = t_tg;
		       if(t_c[12])
			 begin
			    if(r_vf_ok && (r_vf_end == t_e))
			      begin
				 t_rtk = r_vf_rs_tk;
				 t_rincl = r_vf_rs_incl;
				 t_rhop = r_vf_rs_hop;
				 t_rtg = r_vf_rs_tgt;
				 t_vf_used = 1'b1;
			      end
			    else
			      begin
				 t_vf_fb = 1'b1;
			      end
			 end
		       t_p = n_hd + t_k;
		       t_b = n_q[t_p];
		       if(c >= 6)
			 begin
			    t_hs = t_sum[t_p];
			    t_hs_v = 1'b1;
			    t_hop = t_rhop;
			    t_hop_v = t_e;
			 end
		       t_h = (c >= 6) ? n_spec : h_at(n_spec, t_b, t_e, t_rincl);
		       if((c < 6) && (t_rhop == 2'd1))
			 begin
			    t_h = h_push(t_h, t_e);
			 end
		       else if((c < 6) && (t_rhop == 2'd2))
			 begin
			    t_h = h_pop(t_h);
			 end
		       t_cmp = h_cmp(t_b, t_e);
		       for(int i = NR - 1; i >= 0; i--)
			 begin
			    if((3'(i) < t_b.nr) && !(t_cmp.lt[i] || (t_rtk && t_cmp.eq[i])))
			      begin
				 t_b.nr = 3'(i);
			      end
			 end
		       t_b.taken = t_rtk;
		       t_b.target = t_rtg;
		       t_b.fin = t_rtk ? t_e : t_b.line + 32'd16;
		       /* (only the fields a resteer changes) */
		       n_q[t_p].nr = t_b.nr;
		       n_q[t_p].taken = t_b.taken;
		       n_q[t_p].target = t_b.target;
		       n_q[t_p].fin = t_b.fin;
		       t_pf[t_p] = t_b.filled && !t_rtk && t_pl[t_p];
		       n_qn = t_k + 3'd1;
		       n_fr_tail = t_b.frec + 5'd1;
		       n_spec = t_h;
		       n_pghr = n_spec.ghr;
		       n_tag = n_tag + 32'd1;
		       n_out = 3'd0;
		       n_fpc = t_rtk ? t_rtg : t_b.line + 32'd16;
		    end
		  else if(t_op == 4'd3)
		    begin
		       /* steer: every block goes, history = the decode point's (v: dpc) */
		       if(n_qn != 4'd0)
			 begin
			    if(c >= 6)
			      begin
				 t_hs = t_sum[n_hd];
				 t_hs_v = 1'b1;
			      end
			    else
			      begin
				 n_spec = h_at(n_spec, n_q[n_hd], t_v, 1'b1);
			      end
			    n_fr_tail = n_q[n_hd].frec + 5'd1;
			 end
		       n_qn = 4'd0;
		       n_tag = n_tag + 32'd1;
		       n_out = 3'd0;
		       n_fpc = t_tg;
		       n_pghr = n_spec.ghr;
		    end
		  else if(t_op == 4'd4)
		    begin
		       if(c >= 6)
			 begin
			    t_hop = 2'd1;
			    t_hop_v = t_v;
			 end
		       else
			 begin
			    n_spec = h_push(n_spec, t_v);
			 end
		    end
		  else if(t_op == 4'd5)
		    begin
		       /* H3: pop the head blocks filled, not ending taken, and
			* ending by e (fe68k.cc pop_done; c is 7: t_pf) */
		       t_k = 3'd0;
		       for(int j = 0; j < 4; j++)
			 begin
			    t_js = n_hd + 3'(j);
			    if((3'(j) == t_k) && ({1'b0, t_k} < n_qn) && t_pf[t_js])
			      begin
				 t_k = t_k + 3'd1;
			      end
			 end
		       n_hd = n_hd + t_k;
		       n_qn = n_qn - t_k;
		    end
	       end
	     n_spec = t_hs_v ? h_do(n_spec, t_hs) : n_spec;
	     n_spec = (t_hop == 2'd1) ? h_push(n_spec, t_hop_v) : (t_hop == 2'd2) ? h_pop(n_spec) : n_spec;
	     if(t_hs_v)
	       begin
		  n_pghr = n_spec.ghr;
	       end
	     /* the invalidate */
	     if(w_inv)
	       begin
		  n_epoch = n_epoch + 32'd1;
		  if(n_qn != 4'd0)
		    begin
		       n_fr_tail = n_q[n_hd].frec + 5'd1;
		    end
		  n_qn = 4'd0;
		  n_hold = 1'b1;
		  t_kill = 1'b1;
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
		  /* (the ring and the records empty at their registered tails,
		   * where stage B's block goes, whatever this cycle's commands did) */
		  n_fr_tail = r_fr_tail;
		  n_fr_head = r_fr_tail;
		  n_fr_stale = 1'b1;
		  n_hd = t_slot;
		  n_qn = 4'd0;
		  t_rsh = n_ret;
		  if(w_rs_push)
		    begin
		       t_rsh = h_push(t_rsh, w_rs_pv);
		    end
		  n_spec = t_rsh;
		  n_hold = 1'b0;
		  n_tag = n_tag + 32'd1;
		  n_out = 3'd0;
		  n_fpc = w_rs_pc;
		  n_pghr = n_spec.ghr;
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
		       /* (physical slot i: logical i - hd, unsigned) */
		       /* (the registered ring: a block popped or dropped this
			* cycle may fill, it is written whole when it is next used) */
		       t_rel = 3'(unsigned'(i)) - r_hd;
		       if(({1'b0, t_rel} < r_qn) && !r_q[i].filled && !r_q[i].fault && (r_q[i].nc == r_f[0].nc) &&
			  (r_q[i].pa == r_f[0].line))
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
	t_a_hd = n_hd;
	for(int i = 0; i < NQ; i++)
	  begin
	     t_is = n_hd + 3'(i);
	     t_a_q[i] = n_q[t_is];
	  end
	t_a_spec = n_spec;
	t_a_fpc = n_fpc;

	/* ---- stage B: fetch -- the last lookup's block, then the next lookup ---- */
	if(cmd_v && w_running)
	  begin
	     t_bs = w_rs ? t_rsh : r_spec;
	     t_bfpc = w_rs ? w_rs_pc : r_fpc;
	     t_can = !w_stopped && (t_bfpc[31:4] != 28'hfffffff) &&
		     (w_rs ? r_lk_rs : (!r_hold && !t_kill && (r_lk_tag == r_tag) &&
					((r_qn == 4'd0) || !r_q[t_slot_m1].fault)));
	     if(r_lk && t_can && (r_lk_start == t_bfpc))
	       begin
		  t_b = '0;
		  t_b.line = {r_lk_start[31:4], 4'd0};
		  t_b.start = r_lk_start;
		  t_b.fin = t_b.line + 32'd16;
		  t_b.cghr = t_bs.ghr;
		  t_b.ctos = t_bs.tos;
		  t_b.cn = t_bs.n;
		  t_b.ctop = t_bs.ras[t_bs.tos];
		  if(!a_tr[0])
		    begin
		       if(w_ifl_v && (w_ifl_s == r_lk_sup) && (w_ifl_vpn[19:0] == t_b.line[31:12]))
			 begin
			    /* a faulted block on the faulted page */
			    t_b.fault = 1'b1;
			    t_b.frec = r_fr_tail;
			    t_al_v = 1'b1;
			    t_al_frec = r_fr_tail;
			    t_al_line = t_b.line;
			    t_al_ghr = r_lk_ghr;
			    n_fr_tail = r_fr_tail + 5'd1;
			    n_q[t_slot] = t_b;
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
			    /* (not the one answered this cycle) */
			    if((4'(i) < r_fn) && !(f_v && (i == 0)) && (r_f[i].line == t_b.pa) && (r_f[i].epoch == n_epoch) &&
			       (r_f[i].nc == t_b.nc))
			      begin
				 t_pending = 1'b1;
			      end
			 end
		       if(t_hit || t_pending || ((w_rs || (r_out < 3'(FETCH_OUTSTANDING))) && (r_fn < 4'(NF))))
			 begin
			    if(t_hit)
			      begin
				 t_b.w = a_w;
				 t_b.filled = 1'b1;
				 n_st[1] = 1'b1;
			      end
			    else
			      begin
				 n_st[2] = 1'b1;
			      end
			    /* the BTB's ways in end order (slot, then way): the
			     * first taken ends the block.  N9 step 4: each way's
			     * place is the hits before it, and it is a record when
			     * none of them is taken -- so every record but the
			     * last is a not-taken conditional, and the history is
			     * one shift per conditional and the last's RAS op (the
			     * same as applying them in order, without the chain) */
			    for(int w = 0; w < 4; w++)
			      begin
				 t_wtk[w] = (a_bp_cls[3*w +: 3] == BC_COND) ? a_bp_dir[a_bp_slot[3*w +: 3]] : 1'b1;
				 t_wtgt[w] = (a_bp_cls[3*w +: 3] == BC_RET) ? t_bs.ras[t_bs.tos] :
					     (a_itp_hit && (a_itp_slot == a_bp_slot[3*w +: 3]) &&
					      (a_bp_cls[3*w +: 3] != BC_COND)) ? a_itp_tgt :
					     a_bp_tgt[32*w +: 32];
			      end
			    for(int w = 0; w < 4; w++)
			      begin
				 t_wrec[w] = a_bp_hit[w];
				 t_wrank[w] = 2'd0;
				 for(int v = 0; v < 4; v++)
				   begin
				      if(a_bp_hit[v] && ((a_bp_slot[3*v +: 3] < a_bp_slot[3*w +: 3]) ||
							 ((a_bp_slot[3*v +: 3] == a_bp_slot[3*w +: 3]) && (v < w))))
					begin
					   t_wrank[w] = t_wrank[w] + 2'd1;
					   if(t_wtk[v])
					     begin
						t_wrec[w] = 1'b0;
					     end
					end
				   end
			      end
			    t_ncond = 3'd0;
			    t_lcls = 3'd0;
			    t_ltk = 1'b0;
			    t_lend = 32'd0;
			    for(int w = 0; w < 4; w++)
			      begin
				 if(t_wrec[w])
				   begin
				      t_b.rslot[t_wrank[w]] = a_bp_slot[3*w +: 3];
				      t_b.rcls[t_wrank[w]] = a_bp_cls[3*w +: 3];
				      t_b.rtk[t_wrank[w]] = t_wtk[w];
				      t_b.rtgt[t_wrank[w]] = t_wtgt[w];
				      t_b.nr = t_b.nr + 3'd1;
				      if(a_bp_cls[3*w +: 3] == BC_COND)
					begin
					   t_ncond = t_ncond + 3'd1;
					end
				      if(t_wtk[w])
					begin
					   /* the taken record: the block's last */
					   t_b.fin = t_b.line + {28'd0, a_bp_slot[3*w +: 3], 1'b0} + 32'd2;
					   t_b.taken = 1'b1;
					   t_b.target = t_wtgt[w];
					   t_lcls = a_bp_cls[3*w +: 3];
					   t_lend = t_b.fin;
					   t_ltk = (a_bp_cls[3*w +: 3] == BC_COND);
					end
				   end
			      end
			    n_spec = t_bs;
			    n_spec.ghr = (t_bs.ghr << t_ncond) | {47'd0, t_ltk};
			    if(t_lcls == BC_CALL)
			      begin
				 n_spec = h_push(n_spec, t_lend);
			      end
			    else if(t_lcls == BC_RET)
			      begin
				 n_spec = h_pop(n_spec);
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
			    t_b.frec = r_fr_tail;
			    t_al_v = 1'b1;
			    t_al_frec = r_fr_tail;
			    t_al_line = t_b.line;
			    t_al_ghr = r_lk_ghr;
			    n_fr_tail = r_fr_tail + 5'd1;
			    n_q[t_slot] = t_b;
			    n_qn = n_qn + 3'd1;
			    t_done = 1'b1;
			 end
		    end
		  if(t_done)
		    begin
		       n_pghr = t_b.cghr;
		    end
	       end
	  end
	/* a block that ended taken goes in the table; one that did not takes
	 * its entry out */
	n_fw_v = t_done && (t_b.taken || t_ft_hit);
	n_fw = '{v: t_b.taken, tag: w_ft_tag, target: t_b.target};

	/* ---- the next lookup, from flops: after the one out when that is at
	 * the fetch pc (or is a restart's), else at the fetch pc.  The one out
	 * may take a block and a record (the gsr hold: S may change, and the
	 * line's translation depends on it) ---- */
	t_chain = r_lk && (r_lk_rs || ((r_lk_start == r_fpc) && (r_lk_tag == r_tag)));
	t_ia = !t_chain ? r_fpc : t_ft_hit ? t_ft.target : {r_lk_start[31:4] + 28'd1, 4'd0};
	t_room = (r_qn + {3'd0, r_lk}) < 4'(NQ);
	t_gsr = m_gsr_busy && (t_chain || !s_free({r_fpc[31:4], 4'd0}, m_tc, m_itt0, m_itt1));
	t_go = cmd_v && w_running && !w_stopped && (r_lk_rs || (!r_hold && t_room)) && (t_ia[31:4] != 28'hfffffff);
	t_fr_stall = t_go && !r_lk_rs && (((r_fr_tail - r_fr_head) + {4'd0, r_lk}) >= 5'(NFR));
	n_st[8] = t_go && t_gsr;
	if(t_go && !t_fr_stall && !t_gsr)
	  begin
	     n_lk = 1'b1;
	     n_lk_start = t_ia;
	     n_lk_tag = t_chain ? r_lk_tag : r_tag;
	     n_lk_sup = m_sup;
	     n_lk_ghr = !t_chain ? r_pghr : r_lk_rs ? r_lk_ghr : r_spec.ghr;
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
		  n_lk_rs = 1'b1;
		  n_lk_start = t_rs_pc;
		  n_lk_tag = n_tag + 32'd1;
		  n_lk_sup = m_sup;
		  n_lk_ghr = n_ret.ghr;
	       end
	  end
     end

`ifdef VERILATOR
   /* t_sum reads the ring before decode's own commands: a resteer cuts a
    * block's records, so none comes with the RTL take's steer or cut, whose
    * direction is not taken */
   always_ff@(posedge clk)
     begin
	if(!reset && cmd_v && (((r_rx_cmd[0][3:0] == 4'd2) && (r_rx_cmd[0][12:8] != 5'd0)) ||
			       (((r_rx_cmd[0][3:0] != 4'd0) || (r_rx_cmd[1][3:0] != 4'd0)) && r_dt_v && r_dt_rs)))
	  begin
	     $display("FETCH68K: a resteer with the RTL take's command");
	     $stop;
	  end
     end
   longint r_ft_blk = 0, r_ft_ovr = 0;
   always_ff@(posedge clk)
     begin
	r_ft_blk <= r_ft_blk + (t_done ? 1 : 0);
	r_ft_ovr <= r_ft_ovr + ((t_done && t_chain && (n_fpc != t_ia)) ? 1 : 0);
     end
   final
     begin
	$display("FE FAST: %0d blocks, the fast table overridden after %0d", r_ft_blk, r_ft_ovr);
     end
`endif
   assign lk_valid = r_lk;
   assign lk_start = r_lk_start;
   assign ring_q = {r_q[7], r_q[6], r_q[5], r_q[4], r_q[3], r_q[2], r_q[1], r_q[0]};
   assign ring_hd = r_hd;
   assign ring_qn = r_qn;
   assign ring_spec = r_spec;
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
   assign view_qn = (t_a_qn > 4'd4) ? 3'd4 : t_a_qn[2:0];
   always_comb
     begin
	cmd_flush = cmd_v && (w_inv || w_rs);
	for(int c = 0; c < 6; c++)
	  begin
	     cmd_flush = cmd_flush || (cmd_v && (cmd[256 + 128 * c +: 4] == 4'd3));
	  end
     end
   assign fr_ht = {r_fr_head, r_fr_tail};
   assign fr_stall = t_fr_stall;
   assign fr_bad = t_fr_bad;
   assign al_v = t_al_v;
   assign vf_used = t_vf_used;
   assign vf_fb = t_vf_fb;
   assign al_frec = t_al_frec;
   assign al_line = t_al_line;
   assign al_ghr = t_al_ghr;
   assign ret_ghr = n_ret.ghr;
   assign ret_top = n_ret.ras[n_ret.tos];
   assign ret_top_v = n_ret.n != 4'd0;
   assign view_spec = t_a_spec;
   assign view_fpc = t_a_fpc;
   always_comb
     begin
	for(int i = 0; i < 4; i++)
	  begin
	     view_q[BLK_W*i +: BLK_W] = t_a_q[i];
	  end
     end

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_fpc <= '0;
	     r_fr_head <= '0;
	     r_fr_tail <= '0;
	     r_fr_stale <= 1'b0;
	     r_tag <= '0;
	     r_epoch <= '0;
	     r_hold <= 1'b0;
	     r_out <= '0;
	     r_qn <= '0;
	     r_hd <= '0;
	     r_fn <= '0;
	     r_spec <= '0;
	     r_ret <= '0;
	     r_lk <= 1'b0;
	     r_lk_rs <= 1'b0;
	     r_pghr <= '0;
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
	     r_fr_head <= n_fr_head;
	     r_fr_tail <= n_fr_tail;
	     r_fr_stale <= n_fr_stale;
	     r_tag <= n_tag;
	     r_epoch <= n_epoch;
	     r_hold <= n_hold;
	     r_out <= n_out;
	     r_qn <= n_qn;
	     r_hd <= n_hd;
	     r_fn <= n_fn;
	     r_spec <= n_spec;
	     r_ret <= n_ret;
	     r_lk <= n_lk;
	     r_lk_rs <= n_lk_rs;
	     r_pghr <= n_pghr;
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

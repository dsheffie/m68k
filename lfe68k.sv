`include "machine.vh"
`include "rob.vh"
`include "uop.vh"
`include "fe_seq.vh"

/* lfe68k: N8i (docs/FE68K.md "N8i") -- the long-flow engine: the model's
 * fe68k_scope.hh split_mis / mis_sink / chunk_flow (rename_from, cut_chunks,
 * pnr_check, flags_repair) as a sequential machine over a uop buffer, for
 * the flows the fast paths do not take: an MA re-run's split flow (a 68k
 * flow, or one routine word: ma), and a flow of more than one ICQ
 * instruction.  Then its pieces go to the hand port, two a cycle, as
 * lf68k's (fe68k.cc hand_over: at most 4 core uops each, inside a chunk).
 *
 * start latches the input list (s_u, s_n), whether to split it (s_ma) and
 * how (s_pla: a 68k flow, mis_sink's PLA renames; else a routine word), and
 * the lanes' metadata.  The machine is a translation of the C++: each loop
 * is a scan over the buffer, one entry a cycle (the buffer has one write
 * port; an insert or an erase is a pass of moves).  The rare path's cycles
 * do not matter: an MA re-run is a few per million instructions.
 *
 * fail: the split flow cannot run (a misaligned locked access; a flow the
 * point-of-no-return rule cannot cut): the caller stops there, as the
 * model's decode does.  Folding (S7): the engine's flows keep their base
 * updates' addis, a uop each. */
module lfe68k(clk, reset, flush, start, s_ma, s_pla, s_mc, s_n, in_ra, in_u, in_busy, s_pc, s_npc, s_frec, s_tag, s_pred, s_ptgt, s_bpu,
	      mc_crack, go, busy, busy_n, fail, sys, n_pieces, lanes, plen, pclen);
   input logic clk;
   input logic reset;
   input logic flush;
   input logic start;
   input logic s_ma, s_pla, s_mc;
   input logic [5:0] s_n;
   /* W3a: the input list is read in place, one uop a cycle at in_ra, while
    * in_busy (the copy pass): the caller holds it until then */
   output logic [5:0] in_ra;
   input lfe_u_t in_u;
   output logic in_busy;
   input logic [31:0] s_pc, s_npc;
   input logic [5:0] s_frec;
   input logic [63:0] s_tag;
   input logic s_pred;
   input logic [31:0] s_ptgt;
   input logic [`LG_BPU_TBL_SZ-1:0] s_bpu;
   input logic [5:0] mc_crack;
   input logic [1:0] go;
   output logic busy;
   output logic busy_n;
   output logic fail;
   output logic sys;                     /* (fail: the stop is a system uop: a 68k flow's) */
   output logic [1:0] n_pieces;
   output fe_lane_t lanes[2][4];
   output logic [2:0] plen[2];
   output logic [2:0] pclen[2];

   import uisa_pkg::*;
`include "lfe68k_tab.vh"
   localparam NW = 192, NIN = 40;
   localparam int FMAX = `FLOW_MAX;
   localparam int FSTO = 6;
   localparam logic [5:0] G_D = 6'd32, G_PC = 6'd48, G_SR = 6'd49;
   localparam logic [5:0] MIS_TA = 6'd55, MIS_T0 = 6'd56, MIS_T1 = 6'd57, MIS_T2 = 6'd58;

   typedef enum logic [5:0] {
      S_IDLE, S_SPLIT, S_SK_LA, S_SK_I, S_SK_SCAN, S_SK_MOVE, S_SK_DOK, S_SK_NF, S_SK_NF2, S_SK_TIED,
      S_CH_STAT, S_C_ONE, S_LCS, S_C_P2I0, S_CH_P2I, S_CH_P2J, S_C_P2L, S_C_CUT0, S_C_CUT1, S_CH_CUTS, S_CH_CUT,
      S_C_CUTD, S_C_NEXT, S_CH_PNR, S_CH_FINAL, S_CH_FR, S_CH_FRCP, S_CH_FRT, S_CH_FRW, S_CH_FRMV,
      S_FREE, S_REN, S_RENDST, S_INS, S_DEL, S_HAND, S_FAIL, S_C_GO, S_REN_E, S_CH_FR0
   } st_t;

   /* the state */
   st_t r_st, n_st, r_ret, n_ret, r_ret2, n_ret2;
   logic [5:0] r_in_n;
   logic r_ma, r_pla, r_mc;
   logic [31:0] r_pc, r_npc, r_ptgt;
   logic [5:0] r_frec;
   logic [63:0] r_tag;
   logic r_pred;
   logic [`LG_BPU_TBL_SZ-1:0] r_bpu;
   lfe_u_t r_w[NW];
   logic [7:0] r_n, n_n;              /* the buffer's uops */
   logic [NW-1:0] r_end, n_end;       /* the chunk ends */
   logic n_we;
   logic [7:0] n_wa;
   lfe_u_t n_wd;
   /* loop registers (the C++'s locals) */
   logic [7:0] r_i, n_i, r_j, n_j, r_k, n_k, r_la, n_la, r_s, n_s, r_s0, n_s0, r_blk, n_blk, r_end2, n_end2;
   logic [5:0] r_blkrd, n_blkrd;
   /* the hand: one piece at a time, a uop a cycle (r_pl: its lanes) */
   fe_lane_t r_pl[4], n_pl[4];
   logic [2:0] r_pn, n_pn, r_pcl, n_pcl;
   logic r_prdy, n_prdy;
   logic [5:0] r_sub, n_sub;          /* the split's step in one input uop */
   logic [2:0] r_tries, n_tries, r_next, n_next, r_pass, n_pass;
   logic r_flag, n_flag, r_flag2, n_flag2, r_fail, n_fail;
   lfe_u_t r_m, n_m, r_mm, n_mm;      /* the uop being moved (m) and its moved form (mm) */
   logic [5:0] r_war, n_war, r_t, n_t, r_r, n_r, r_free, n_free;
   logic [26:0] r_used, n_used;       /* free_x's scan: x1-x26 named */
   logic [5:0] r_cp[3], n_cp[3];      /* flags_repair's copied sources and their copies */
   logic [5:0] r_cpx[3], n_cpx[3];
   logic [1:0] r_ncp, n_ncp, r_cpi, n_cpi;
   /* the scans' results */
   logic [7:0] r_core, n_core, r_nst, n_nst, r_g0, n_g0, r_frn, n_frn, r_frx, n_frx;
   logic r_anyld, n_anyld;
   /* W3a: each register's first reader / writer, kept for x32-x49 only (the
    * guest registers, PC, SR): the only registers the cut and rename passes
    * look up (fr_rd / fw_rd; Verilator stops on any other) */
   localparam int FRN = 18;
   logic t_frbad;
   logic [7:0] r_fr[FRN], n_fr[FRN], r_fw[FRN], n_fw[FRN];
   function automatic logic fr_in(input logic [5:0] x);
      fr_in = (x >= 6'd32) && (x < 6'd50);
   endfunction
   function automatic logic [4:0] fr_i(input logic [5:0] x);
      logic [5:0] t;
      t = x - 6'd32;
      fr_i = t[4:0];
   endfunction
   function automatic logic [7:0] fr_rd(input logic [5:0] x);
      fr_rd = fr_in(x) ? r_fr[fr_i(x)] : 8'hff;
   endfunction
   function automatic logic [7:0] fw_rd(input logic [5:0] x);
      fw_rd = fr_in(x) ? r_fw[fr_i(x)] : 8'hff;
   endfunction
   logic [2:0] r_why, n_why;          /* pnr_check: 0 ok, 1 P1, 2 P3, 3 P4, 4 P2 flags, 5 P2 reg */
   logic [7:0] r_fw_c, n_fw_c, r_c, n_c, r_cur, n_cur, r_cst, n_cst;
   logic r_first, n_first;
   logic [7:0] r_ins_at, n_ins_at, r_del_at, n_del_at;
   lfe_u_t r_ins_u, n_ins_u;
   /* the hand */
   logic [7:0] r_h, n_h;
   wire [7:0] w_k_p1 = r_k + 8'd1;
   wire [7:0] w_k_m1 = r_k - 8'd1;
   wire [7:0] w_j_m1 = r_j - 8'd1;
   wire [7:0] w_n_m1 = r_n - 8'd1;
   wire [7:0] w_s_p1 = r_s + 8'd1;
   wire [7:0] w_s_m1 = r_s - 8'd1;
   wire [7:0] w_h_p1 = r_h + 8'd1;

   /* ---- per-uop helpers (fe68k_scope.hh) ---- */
   function automatic uisa_dec_t at(input lfe_u_t u);
      at = uisa_attrs(u.op);
   endfunction
   function automatic logic reads_r(input lfe_u_t u, input logic [5:0] r);
      uisa_dec_t a;
      a = uisa_attrs(u.op);
      reads_r = (a.reads_rs1 && (u.rs1 == r)) || (a.reads_rs2 && (u.rs2 == r)) || (a.reads_rd && (u.rd == r)) ||
		((lfe_wb(u.op) != 2'd0) && ((u.rs1 == r) || (u.rs2 == r)));
   endfunction
   function automatic logic writes_r(input lfe_u_t u, input logic [5:0] r);
      uisa_dec_t a;
      a = uisa_attrs(u.op);
      writes_r = (r != 6'd0) && ((a.writes_rd && (u.rd == r)) || ((lfe_wb(u.op) != 2'd0) && (u.rs1 == r)));
   endfunction
   function automatic logic flags_w(input lfe_u_t u);
      flags_w = op_writes_nzvc(u.op) || op_writes_x(u.op);
   endfunction
   function automatic logic guest_w(input lfe_u_t u);
      uisa_dec_t a;
      a = uisa_attrs(u.op);
      guest_w = (a.writes_rd && (u.rd >= G_D) && (u.rd <= G_SR)) || a.writes_nzvc || a.writes_x || (lfe_wb(u.op) != 2'd0);
   endfunction
   function automatic logic is_acc(input lfe_u_t u);
      is_acc = op_is_load(u.op) || op_is_store(u.op);
   endfunction
   function automatic logic flags_dep(input lfe_u_t m, input lfe_u_t v);
      uisa_dec_t x, y;
      x = uisa_attrs(m.op);
      y = uisa_attrs(v.op);
      flags_dep = (x.writes_nzvc && (y.reads_nzvc || y.writes_nzvc)) || (y.writes_nzvc && x.reads_nzvc) ||
		  (x.writes_x && (y.reads_x || y.writes_x)) || (y.writes_x && x.reads_x) ||
		  (x.writes_u && (y.reads_u || y.writes_u)) || (y.writes_u && x.reads_u);
   endfunction
   function automatic logic names(input lfe_u_t u, input logic [5:0] r);
      names = (u.rd == r) || (u.rs1 == r) || (u.rs2 == r);
   endfunction
   /* mis_sink's scan: m and v conflict on a register (the lowest such r, and
    * whether it is a WAR on a temporary v can take another register for) */
   function automatic logic [7:0] sink_conf(input lfe_u_t m, input lfe_u_t v, input logic pla);
      logic [5:0] cand[6];
      logic [5:0] best;
      logic hit, war;
      uisa_dec_t ov;
      ov = uisa_attrs(v.op);
      cand[0] = m.rd; cand[1] = m.rs1; cand[2] = m.rs2; cand[3] = v.rd; cand[4] = v.rs1; cand[5] = v.rs2;
      best = 6'd63;
      hit = 1'b0;
      war = 1'b0;
      for(int c = 0; c < 6; c++)
	begin
	   logic mw, mr, vw, vr;
	   mw = writes_r(m, cand[c]);
	   mr = reads_r(m, cand[c]);
	   vw = writes_r(v, cand[c]);
	   vr = reads_r(v, cand[c]);
	   if((cand[c] != 6'd0) && ((mw && (vr || vw)) || (mr && vw)) && (!hit || (cand[c] < best)))
	     begin
		hit = 1'b1;
		best = cand[c];
		war = pla && mr && vw && !mw && (cand[c] >= 6'd1) && (cand[c] < G_D) && !ov.reads_rd &&
		      (lfe_wb(v.op) == 2'd0) && (v.rd == cand[c]);
	     end
	end
      sink_conf = {hit, war, best};
   endfunction

   /* ---- the split's step k of input uop u (fe68k_scope.hh mis_split_one):
    * the output uop, and whether it is the last ---- */
   function automatic logic [64:0] split_acc(input lfe_u_t u, input logic [5:0] k);
      uisa_dec_t o;
      logic [4:0] n;
      logic [1:0] wbf;
      logic [3:0] sz;
      logic signed [31:0] d, upd;
      logic ta, nz;
      logic [5:0] b, data, kk, tot;
      logic [5:0] n6, nm1, n2m1, n3m3, sh;   /* n, n - 1, 2n - 1, 3(n - 1), n - 1 - kk */
      logic [31:0] i32;
      lfe_u_t p;
      o = uisa_attrs(u.op);
      n = o.mem_bytes;
      n6 = {1'b0, n};
      nm1 = n6 - 6'd1;
      n2m1 = {n, 1'b0} - 6'd1;
      n3m3 = {nm1[4:0], 1'b0} + nm1;
      i32 = 32'd0;
      sz = (n == 5'd2) ? 4'd2 : 4'd0;
      wbf = lfe_wb(u.op);
      d = $signed(u.imm);
      upd = (wbf != 2'd0) ? d : 32'sd0;
      d = (wbf == 2'd2) ? 32'sd0 : d;
      ta = (d < -32'sd32768) || (d + $signed({27'd0, n}) - 32'sd1 > 32'sd32767);
      b = ta ? MIS_TA : u.rs1;
      d = ta ? 32'sd0 : d;
      nz = o.writes_nzvc;
      data = (wbf != 2'd0) ? u.rs2 : u.rd;
      p = '0;
      tot = 6'd0;   /* the far address's ADDI is never the last step */
      kk = k - (ta ? 6'd1 : 6'd0);
      sh = nm1 - kk;
      if(ta && (k == 6'd0))
	begin
	   p.op = UISA_ADDI; p.rd = MIS_TA; p.rs1 = u.rs1; p.imm = (wbf == 2'd2) ? 32'd0 : u.imm;
	end
      else if(o.is_load)
	begin
	   if(kk == 6'd0)
	     begin
		p.op = uisa_op_t'(o.load_signed ? lfe_byte_s(u.op) : lfe_byte_u(u.op)); p.rd = MIS_T0; p.rs1 = b;
		p.imm = 32'(d); p.mis = 4'd8 | sz;
	     end
	   else if(kk <= n3m3)
	     begin
		logic [5:0] q, i;
		q = (kk - 6'd1) % 6'd3;
		i = (kk - 6'd1) / 6'd3 + 6'd1;
		i32 = {26'd0, i};
		if(q == 6'd0)
		  begin
		     p.op = uisa_op_t'(lfe_byte_u(u.op)); p.rd = MIS_T1; p.rs1 = b; p.imm = d + i32;
		     p.mis = 4'd8 | 4'd4 | sz;
		  end
		else if(q == 6'd1)
		  begin
		     p.op = UISA_SLLI; p.rd = MIS_T0; p.rs1 = MIS_T0; p.imm = 32'd8;
		  end
		else
		  begin
		     p.op = UISA_OR; p.rd = ((i == nm1) && !o.reads_rd) ? u.rd : MIS_T0; p.rs1 = MIS_T0; p.rs2 = MIS_T1;
		  end
	     end
	   else if(o.reads_rd)
	     begin
		p.op = UISA_MOV_16; p.rd = u.rd; p.rs1 = u.rd; p.rs2 = MIS_T0;   /* ld.16.f */
	     end
	   else
	     begin
		p.op = (n == 5'd2) ? UISA_MOV_16Z : UISA_MOV_32; p.rs2 = u.rd;
	     end
	   tot = (ta ? 6'd1 : 6'd0) + 6'd1 + n3m3 + (nz ? 6'd1 : 6'd0);
	end
      else
	begin
	   if(kk < nm1)
	     begin
		p.op = UISA_SRLI; p.rd = MIS_T0 + kk; p.rs1 = data; p.imm = {23'd0, sh, 3'd0};
	     end
	   else if(kk < n2m1)
	     begin
		logic [5:0] i;
		i = kk - nm1;
		i32 = {26'd0, i};
		p.op = uisa_op_t'(lfe_byte_u(u.op)); p.rd = (i < nm1) ? MIS_T0 + i : data; p.rs1 = b;
		p.imm = d + i32; p.mis = 4'd8 | ((i != 6'd0) ? 4'd4 : 4'd0) | sz;
	     end
	   else if(nz)
	     begin
		p.op = (n == 5'd2) ? UISA_MOV_16Z : UISA_MOV_32; p.rs2 = u.rd;   /* st.N.f */
	     end
	   else
	     begin
		p.op = UISA_ADDI; p.rd = u.rs1; p.rs1 = u.rs1; p.imm = 32'(upd);
	     end
	   tot = (ta ? 6'd1 : 6'd0) + n2m1 + (((wbf != 2'd0) || nz) ? 6'd1 : 6'd0);
	end
      split_acc = {(k + 6'd1 == tot), p};
   endfunction
   /* (a push: its constant to the front end's temporary, then a writeback store) */
   function automatic logic [64:0] split_step(input lfe_u_t u, input logic [5:0] k);
      logic push;
      logic [5:0] ka;
      logic [64:0] s;
      lfe_u_t v, c;
      push = (u.op == UISA_GPUSHR);
      ka = push ? (k - 6'd1) : k;
      v = u;
      if(push)
	begin
	   v.op = UISA_ST_32_PRE_GD;
	   v.rs2 = 6'd31;
	   v.imm = 32'hfffffffc;
	end
      c = '0;
      c.op = UISA_ADDI;
      c.rd = 6'd31;
      c.imm = u.imm;
      s = split_acc(v, ka);
      split_step = (push && (k == 6'd0)) ? {1'b0, c} : s;
   endfunction

   /* the reads of an entry at the loop indices */
   /* the buffer's one read port: each state reads one entry (its address
    * from registers), so the buffer is a RAM (LUT RAM), not flip-flops
    * behind wide multiplexers */
   lfe_u_t w_rd, w_i, w_j, w_k, w_k1, w_last;
   logic [7:0] t_ra;
   always_comb
     begin
	case(r_st)
	  S_SK_I, S_CH_P2I, S_CH_FR: t_ra = r_i;
	  S_SK_SCAN, S_SK_DOK, S_SK_NF, S_REN, S_CH_FRCP, S_CH_FRW: t_ra = r_j;
	  S_SK_MOVE, S_DEL: t_ra = w_k_p1;
	  S_INS: t_ra = w_k_m1;
	  S_LCS: t_ra = w_j_m1;
	  S_REN_E, S_CH_FR0: t_ra = w_n_m1;
	  S_HAND: t_ra = r_h;
	  default: t_ra = r_k;
	endcase
     end
   assign w_rd = r_w[t_ra];
   assign in_ra = r_i[5:0];
   assign in_busy = (r_st == S_SPLIT);
   assign w_i = w_rd;
   assign w_j = w_rd;
   assign w_k = w_rd;
   assign w_k1 = w_rd;
   assign w_last = w_rd;

   /* ---- the machine ---- */
   always_comb
     begin
	logic [64:0] ss;
	logic [7:0] sc;
	uisa_dec_t om, ov;
	lfe_u_t v, tw;
	logic [5:0] fx, ta, tb, rr;
	logic [5:0] wr[2];
	logic [5:0] fld[3];
	logic reg_w, dup, last, bad;
	logic [7:0] fend, cur, cst;
	logic [2:0] cu;
	fe_lane_t l;
	n_st = r_st; n_ret = r_ret; n_ret2 = r_ret2;
	n_n = r_n; n_end = r_end;
	n_we = 1'b0; n_wa = 8'd0; n_wd = '0;
	n_i = r_i; n_j = r_j; n_k = r_k; n_la = r_la; n_s = r_s; n_s0 = r_s0; n_blk = r_blk; n_end2 = r_end2;
	n_sub = r_sub; n_tries = r_tries; n_next = r_next; n_pass = r_pass;
	n_flag = r_flag; n_flag2 = r_flag2; n_fail = r_fail;
	n_blkrd = r_blkrd;
	for(int q = 0; q < 4; q++) n_pl[q] = r_pl[q];
	n_pn = r_pn; n_pcl = r_pcl; n_prdy = r_prdy;
	n_m = r_m; n_mm = r_mm; n_war = r_war; n_t = r_t; n_r = r_r; n_free = r_free; n_used = r_used;
	for(int c = 0; c < 3; c++)
	  begin
	     n_cp[c] = r_cp[c];
	     n_cpx[c] = r_cpx[c];
	  end
	n_ncp = r_ncp; n_cpi = r_cpi;
	n_core = r_core; n_nst = r_nst; n_g0 = r_g0; n_frn = r_frn; n_frx = r_frx; n_anyld = r_anyld;
	for(int r = 0; r < FRN; r++)
	  begin
	     n_fr[r] = r_fr[r];
	     n_fw[r] = r_fw[r];
	  end
	n_why = r_why; n_fw_c = r_fw_c; n_c = r_c; n_cur = r_cur; n_cst = r_cst; n_first = r_first;
	n_ins_at = r_ins_at; n_del_at = r_del_at; n_ins_u = r_ins_u;
	n_h = r_h;
	ss = '0; sc = '0; om = '0; ov = '0; v = '0; tw = '0; fx = 6'd0; ta = 6'd0; tb = 6'd0; rr = 6'd0;
	t_frbad = 1'b0;
	wr[0] = 6'd0; wr[1] = 6'd0; fld[0] = 6'd0; fld[1] = 6'd0; fld[2] = 6'd0;
	reg_w = 1'b0; dup = 1'b0; last = 1'b0; bad = 1'b0; fend = 8'd0; cur = 8'd0; cst = 8'd0; cu = 3'd0; l = '0;
	case(r_st)
	  S_IDLE: ;
	  /* ---- split_mis: each input uop, its pieces one a cycle ---- */
	  S_SPLIT:
	    begin
	       if(r_i >= {2'd0, r_in_n})
		 begin
		    n_st = r_ma ? S_SK_LA : S_C_GO;
		 end
	       else if(r_ma && lfe_locked(in_u.op))
		 begin
		    n_st = S_FAIL;
		 end
	       else if(r_ma && lfe_split(in_u.op))
		 begin
		    ss = split_step(in_u, r_sub);
		    n_we = 1'b1; n_wa = r_n; n_wd = ss[63:0];
		    n_n = r_n + 8'd1;
		    n_sub = ss[64] ? 6'd0 : r_sub + 6'd1;
		    n_i = ss[64] ? r_i + 8'd1 : r_i;
		    n_fail = (r_n == 8'(NW - 1));
		    n_st = (r_n == 8'(NW - 1)) ? S_FAIL : S_SPLIT;
		 end
	       else
		 begin
		    n_we = 1'b1; n_wa = r_n; n_wd = in_u;
		    n_n = r_n + 8'd1;
		    n_i = r_i + 8'd1;
		 end
	    end
	  /* ---- mis_sink: la, then i from la - 1 down ---- */
	  S_SK_LA:
	    begin
	       /* (k scans for the last access) */
	       if(r_k == r_n)
		 begin
		    n_i = r_la;   /* (r_la: the last access, or 0xff none) */
		    n_next = 3'd0;
		    n_st = (r_la == 8'hff || r_la == 8'd0) ? S_C_GO : S_SK_I;
		    n_i = r_la - 8'd1;
		 end
	       else
		 begin
		    n_la = is_acc(w_k) ? r_k : r_la;
		    n_k = r_k + 8'd1;
		 end
	    end
	  S_SK_I:
	    begin
	       om = at(w_i);
	       if(is_acc(w_i) || !guest_w(w_i) || (om.cti != 4'd0) || om.serialize)
		 begin
		    n_i = r_i - 8'd1;
		    n_st = (r_i == 8'd0) ? S_C_GO : S_SK_I;
		 end
	       else
		 begin
		    n_m = w_i;
		    n_tries = 3'd0;
		    n_j = r_i + 8'd1;
		    n_blk = 8'hff;
		    n_war = 6'd63;
		    n_flag = 1'b0;   /* (war valid) */
		    n_st = S_SK_SCAN;
		 end
	    end
	  S_SK_SCAN:
	    begin
	       /* j from i + 1 to la: the first that blocks the move */
	       if(r_j > r_la)
		 begin
		    if(r_blk == 8'hff)
		      begin
			 /* sink: m from i to la */
			 n_k = r_i;
			 n_st = S_SK_MOVE;
		      end
		    else if(r_flag && (r_next < 3'd5))
		      begin
			 /* rename_dst(block, pool[next++]) and try again */
			 n_k = r_blk;
			 n_del_at = r_blk;   /* (rename_dst's uop) */
			 n_r = r_blkrd;
			 n_flag2 = 1'b1;
			 n_t = 6'd59 + {3'd0, r_next};
			 n_next = r_next + 3'd1;
			 n_ret = S_SK_SCAN;
			 n_st = S_RENDST;
			 n_tries = r_tries + 3'd1;
			 n_j = r_i + 8'd1;
			 n_blk = 8'hff;
			 n_flag = 1'b0;
			 if(r_tries == 3'd3)
			   begin
			      n_ret = S_SK_DOK;
			   end
		      end
		    else
		      begin
			 n_j = r_i + 8'd1;
			 n_flag2 = 1'b1;   /* (dok) */
			 n_st = S_SK_DOK;
		      end
		 end
	       else
		 begin
		    sc = sink_conf(r_m, w_j, r_pla);
		    if(sc[7])
		      begin
			 n_blk = r_j;
			 n_blkrd = w_j.rd;
			 n_flag = sc[6];
			 n_war = sc[5:0];
			 n_j = r_la + 8'd1;
		      end
		    else if(flags_dep(r_m, w_j))
		      begin
			 n_blk = r_j;
			 n_blkrd = w_j.rd;
			 n_flag = 1'b0;
			 n_j = r_la + 8'd1;
		      end
		    else
		      begin
			 n_j = r_j + 8'd1;
		      end
		 end
	    end
	  S_SK_MOVE:
	    begin
	       /* W[k] = W[k + 1] for k in i .. la - 1, then W[la] = m; la-- */
	       if(r_k == r_la)
		 begin
		    n_we = 1'b1; n_wa = r_la; n_wd = r_m;
		    n_la = r_la - 8'd1;
		    n_i = r_i - 8'd1;
		    n_st = (r_i == 8'd0) ? S_C_GO : S_SK_I;
		 end
	       else
		 begin
		    n_we = 1'b1; n_wa = r_k; n_wd = w_rd;
		    n_k = r_k + 8'd1;
		 end
	    end
	  S_SK_DOK:
	    begin
	       /* not sunk: the .nf twin, if every uop it passes allows it */
	       om = at(r_m);
	       if(!((om.writes_nzvc || om.writes_x) && om.writes_rd && !om.reads_rd && (r_m.rd != 6'd0) &&
		    (r_m.rd <= G_SR) && (r_next < 3'd5) && (lfe_nf(r_m.op) != 10'd0)))
		 begin
		    n_st = S_SK_TIED;   /* (the rename_from case) */
		    n_flag2 = 1'b0;
		 end
	       else if(r_j > r_la)
		 begin
		    if(r_flag2)
		      begin
			 n_t = 6'd59 + {3'd0, r_next};
			 n_next = r_next + 3'd1;
			 n_j = r_i + 8'd1;
			 n_st = S_SK_NF;
		      end
		    else
		      begin
			 n_st = S_SK_TIED;
		      end
		 end
	       else
		 begin
		    bad = flags_dep(r_m, w_j) ||
			  (writes_r(w_j, w_j.rd) && (reads_r(r_m, w_j.rd) || (w_j.rd == r_m.rd))) ||
			  (writes_r(w_j, w_j.rs1) && (reads_r(r_m, w_j.rs1) || (w_j.rs1 == r_m.rd)));
		    n_flag2 = r_flag2 && !bad;
		    n_j = r_j + 8'd1;
		 end
	    end
	  S_SK_NF:
	    begin
	       /* the later reads of t (m.rd) up to la take T */
	       if(r_j > r_la)
		 begin
		    tw = r_m;
		    tw.op = uisa_op_t'(lfe_nf(r_m.op));
		    tw.rd = r_t;
		    if(lfe_tied(r_m.op))
		      begin
			 tw.rs1 = r_t;
		      end
		    n_we = 1'b1; n_wa = r_i; n_wd = tw;
		    /* insert m at la + 1 */
		    n_ins_at = r_la + 8'd1;
		    n_ins_u = r_m;
		    n_k = r_n;
		    n_ret = lfe_tied(r_m.op) ? S_SK_NF2 : S_SK_I;
		    n_st = S_INS;
		    if(!lfe_tied(r_m.op))
		      begin
			 n_i = r_i - 8'd1;
			 n_ret = (r_i == 8'd0) ? S_C_GO : S_SK_I;
		      end
		 end
	       else
		 begin
		    v = w_j;
		    ov = at(w_j);
		    if(ov.reads_rs1 && (v.rs1 == r_m.rd)) v.rs1 = r_t;
		    if(ov.reads_rs2 && (v.rs2 == r_m.rd)) v.rs2 = r_t;
		    if(ov.reads_rd && (v.rd == r_m.rd)) v.rd = r_t;
		    if((lfe_wb(w_j.op) != 2'd0) && (v.rs2 == r_m.rd)) v.rs2 = r_t;
		    n_we = 1'b1; n_wa = r_j; n_wd = v;
		    n_j = r_j + 8'd1;
		 end
	    end
	  S_SK_NF2:
	    begin
	       /* a tied form: add T, m.rs1 inserted at i (la moves up one) */
	       n_ins_at = r_i;
	       n_ins_u = '0;
	       n_ins_u.op = UISA_ADD;
	       n_ins_u.rd = r_t;
	       n_ins_u.rs1 = r_m.rs1;
	       n_k = r_n;
	       n_la = r_la + 8'd1;
	       n_i = r_i - 8'd1;
	       n_ret = (r_i == 8'd0) ? S_C_GO : S_SK_I;
	       n_st = S_INS;
	    end
	  S_SK_TIED:
	    begin
	       /* rename_from for a PLA flow's guest register written ahead of an access */
	       om = at(r_m);
	       if(r_pla && om.writes_rd && !(om.writes_nzvc || om.writes_x) && (lfe_wb(r_m.op) == 2'd0) &&
		  (r_m.rd >= G_D) && (r_m.rd < G_PC))
		 begin
		    n_r = r_m.rd;
		    n_k = 8'd0;
		    n_used = '0;
		    n_ret2 = S_SK_I;
		    n_st = S_FREE;
		    n_flag = 1'b1;   /* (S_FREE then S_REN from i) */
		 end
	       else
		 begin
		    n_i = r_i - 8'd1;
		    n_st = (r_i == 8'd0) ? S_C_GO : S_SK_I;
		 end
	    end
	  /* ---- free_x: the lowest of x1-x26 no uop names ---- */
	  S_FREE:
	    begin
	       if(r_k == r_n)
		 begin
		    n_free = 6'd0;
		    for(int c = 26; c >= 1; c--)
		      begin
			 if(!r_used[c])
			   begin
			      n_free = 6'(c);
			   end
		      end
		    if(n_free == 6'd0)
		      begin
			 /* (rename_from: false) */
			 n_flag = 1'b0;
			 n_st = r_ret2;
			 if(r_ret2 == S_SK_I)
			   begin
			      n_i = r_i - 8'd1;
			      n_st = (r_i == 8'd0) ? S_C_GO : S_SK_I;
			   end
		      end
		    else
		      begin
			 n_t = n_free;
			 n_j = r_i;
			 n_st = S_REN;
		      end
		 end
	       else
		 begin
		    for(int c = 1; c <= 26; c++)
		      begin
			 n_used[c] = r_used[c] || names(w_k, 6'(c));
		      end
		    n_k = r_k + 8'd1;
		 end
	    end
	  /* ---- rename_from(i, r -> t): W[i].rd = t, the later uops' fields,
	   * then add r, t before a final branch ---- */
	  S_REN:
	    begin
	       if(r_j == r_n)
		 begin
		    n_st = S_REN_E;
		 end
	       else
		 begin
		    v = w_j;
		    ov = at(w_j);
		    if(r_j == r_i)
		      begin
			 v.rd = r_t;
		      end
		    else
		      begin
			 if(ov.reads_rs1 && (v.rs1 == r_r)) v.rs1 = r_t;
			 if(ov.reads_rs2 && (v.rs2 == r_r)) v.rs2 = r_t;
			 if((ov.reads_rd || ov.writes_rd) && (v.rd == r_r)) v.rd = r_t;
		      end
		    n_we = 1'b1; n_wa = r_j; n_wd = v;
		    n_j = r_j + 8'd1;
		 end
	    end
	  S_REN_E:
	    begin
	       /* (the add goes before a final branch) */
	       n_ins_at = (op_cti(w_last.op) != 4'd0) ? r_n - 8'd1 : r_n;
	       n_ins_u = '0;
	       n_ins_u.op = UISA_ADD;
	       n_ins_u.rd = r_r;
	       n_ins_u.rs1 = r_t;
	       n_k = r_n;
	       n_ret = r_ret2;
	       n_st = S_INS;
	       if(r_ret2 == S_SK_I)
		 begin
		    n_i = r_i - 8'd1;
		    n_ret = (r_i == 8'd0) ? S_C_GO : S_SK_I;
		 end
	    end
	  /* ---- rename_dst(k, r -> t): W[k].rd = t, the later reads up to the
	   * next write's own reads ---- */
	  S_RENDST:
	    begin
	       if(r_k == r_del_at)
		 begin
		    v = w_k;
		    v.rd = r_t;
		    n_we = 1'b1; n_wa = r_k; n_wd = v;
		    n_k = r_k + 8'd1;
		 end
	       else if(r_k >= r_n)
		 begin
		    n_st = r_ret;
		 end
	       else
		 begin
		    v = w_k;
		    ov = at(w_k);
		    if(ov.reads_rs1 && (v.rs1 == r_r)) v.rs1 = r_t;
		    if(ov.reads_rs2 && (v.rs2 == r_r)) v.rs2 = r_t;
		    if((lfe_wb(w_k.op) != 2'd0) && (v.rs2 == r_r)) v.rs2 = r_t;
		    n_we = 1'b1; n_wa = r_k; n_wd = v;
		    n_k = r_k + 8'd1;
		    if(ov.reads_rd && (w_k.rd == r_r))
		      begin
			 v.rd = r_t;
			 n_wd = v;
		      end
		    else if(writes_r(w_k, r_r))
		      begin
			 n_st = r_ret;
		      end
		 end
	    end
	  /* ---- insert ins_u at ins_at: shift up from the end ---- */
	  S_INS:
	    begin
	       if(r_k == r_ins_at)
		 begin
		    n_we = 1'b1; n_wa = r_ins_at; n_wd = r_ins_u;
		    n_n = r_n + 8'd1;
		    n_st = (r_n == 8'(NW - 1)) ? S_FAIL : r_ret;
		 end
	       else
		 begin
		    n_we = 1'b1; n_wa = r_k; n_wd = w_k1;
		    n_k = r_k - 8'd1;
		 end
	    end
	  /* ---- erase at del_at: shift down ---- */
	  S_DEL:
	    begin
	       if(w_k_p1 >= r_n)
		 begin
		    n_n = r_n - 8'd1;
		    n_st = r_ret;
		 end
	       else
		 begin
		    n_we = 1'b1; n_wa = r_k; n_wd = w_rd;
		    n_k = r_k + 8'd1;
		 end
	    end
	  S_C_GO:
	    begin
	       n_k = 8'd0;
	       n_ret = S_C_ONE;
	       n_st = S_CH_STAT;
	    end
	  /* ---- chunk_flow ----
	   * C_GO: the stats (k scans); C_ONE: one chunk, else the P2 passes:
	   * stats, last_chunk_start, the scan for a register read and then
	   * written (rename_from), up to four passes; then cut_chunks: stats,
	   * last_chunk_start, cut_at(s) and pnr_check for s from s0, else the
	   * final cut_at(s0) and its why; then flags_repair once, and cut_chunks
	   * again */
	  S_CH_STAT:
	    begin
	       if(r_k == 8'd0)
		 begin
		    n_core = 8'd0; n_nst = 8'd0; n_anyld = 1'b0; n_g0 = r_n; n_frn = 8'hff; n_frx = 8'hff;
		    for(int r = 0; r < FRN; r++)
		      begin
			 n_fr[r] = 8'hff;
			 n_fw[r] = 8'hff;
		      end
		 end
	       if(r_k >= r_n)
		 begin
		    n_st = r_ret;
		 end
	       else
		 begin
		    ov = at(w_k);
		    n_core = n_core + {6'd0, lfe_core(w_k.op)};
		    n_nst = n_nst + (ov.is_store ? 8'd1 : 8'd0);
		    n_anyld = n_anyld || (ov.is_load && !ov.is_store);
		    if(guest_w(w_k) && (n_g0 == r_n))
		      begin
			 n_g0 = r_k;
		      end
		    if(ov.reads_nzvc && (n_frn == 8'hff)) n_frn = r_k;
		    if(ov.reads_x && (n_frx == 8'hff)) n_frx = r_k;
		    fld[0] = w_k.rd; fld[1] = w_k.rs1; fld[2] = w_k.rs2;
		    /* (the registered tables, all empty at the first uop: a register
		     * named twice is written the same r_k twice) */
		    for(int q = 0; q < 3; q++)
		      begin
			 if(fr_in(fld[q]) && reads_r(w_k, fld[q]) && ((r_k == 8'd0) || (r_fr[fr_i(fld[q])] == 8'hff))) n_fr[fr_i(fld[q])] = r_k;
			 if(fr_in(fld[q]) && writes_r(w_k, fld[q]) && ((r_k == 8'd0) || (r_fw[fr_i(fld[q])] == 8'hff))) n_fw[fr_i(fld[q])] = r_k;
		      end
		    n_k = r_k + 8'd1;
		    if(w_k_p1 >= r_n)
		      begin
			 n_st = r_ret;
		      end
		 end
	    end
	  S_C_ONE:
	    begin
	       if((r_core <= 8'(FMAX)) && (r_nst <= 8'(FSTO)))
		 begin
		    n_end = '0;
		    n_end[w_n_m1] = 1'b1;
		    n_h = 8'd0;
		    n_st = S_HAND;
		 end
	       else
		 begin
		    n_pass = 3'd0;
		    n_j = r_n; n_cur = 8'd0; n_cst = 8'd0;
		    n_ret = S_C_P2I0;
		    n_st = S_LCS;
		 end
	    end
	  /* last_chunk_start: j down from n */
	  S_LCS:
	    begin
	       if((r_j > 8'd0) && ({6'd0, lfe_core(w_rd.op)} + r_cur <= 8'(FMAX)) &&
		  ((op_is_store(w_rd.op) ? 8'd1 : 8'd0) + r_cst <= 8'(FSTO)))
		 begin
		    n_cur = r_cur + {6'd0, lfe_core(w_rd.op)};
		    n_cst = r_cst + (op_is_store(w_rd.op) ? 8'd1 : 8'd0);
		    n_j = r_j - 8'd1;
		 end
	       else
		 begin
		    n_s0 = r_j;
		    n_st = r_ret;
		 end
	    end
	  S_C_P2I0:
	    begin
	       n_i = 8'd0;
	       n_st = S_CH_P2I;
	    end
	  S_CH_P2I:
	    begin
	       if(r_i >= r_s0)
		 begin
		    /* no register to rename this pass: cut */
		    n_k = 8'd0;
		    n_ret = S_C_CUT0;
		    n_st = S_CH_STAT;
		 end
	       else if(op_writes_rd(w_i.op) && (w_i.rd >= G_D) && (w_i.rd < G_PC) && (lfe_wb(w_i.op) == 2'd0) &&
		       (fr_rd(w_i.rd) <= r_i) && !(fw_rd(w_i.rd) < fr_rd(w_i.rd)))
		 begin
		    n_r = w_i.rd;
		    n_k = 8'd0;
		    n_used = '0;
		    n_ret2 = S_CH_P2J;
		    n_flag = 1'b1;
		    n_st = S_FREE;
		 end
	       else
		 begin
		    n_i = r_i + 8'd1;
		 end
	    end
	  S_CH_P2J:
	    begin
	       /* renamed: the next pass (fresh stats, its last_chunk_start); not
		* renamed, or four passes: cut */
	       n_k = 8'd0;
	       if(r_flag && (r_pass < 3'd3))
		 begin
		    n_pass = r_pass + 3'd1;
		    n_ret = S_C_P2L;
		 end
	       else
		 begin
		    n_ret = S_C_CUT0;
		 end
	       n_st = S_CH_STAT;
	    end
	  S_C_P2L:
	    begin
	       n_j = r_n; n_cur = 8'd0; n_cst = 8'd0;
	       n_ret = S_C_P2I0;
	       n_st = S_LCS;
	    end
	  /* cut_chunks: (fresh stats) last_chunk_start, then s from s0 */
	  S_C_CUT0:
	    begin
	       if((r_core <= 8'(FMAX)) && (r_nst <= 8'(FSTO)))
		 begin
		    n_end = '0;
		    n_end[w_n_m1] = 1'b1;
		    n_why = 3'd3;   /* (one chunk after the cut: chunk_flow's P4) */
		    n_st = S_CH_FINAL;
		 end
	       else
		 begin
		    n_j = r_n; n_cur = 8'd0; n_cst = 8'd0;
		    n_ret = S_C_CUT1;
		    n_st = S_LCS;
		 end
	    end
	  S_C_CUT1:
	    begin
	       n_s = r_s0;
	       n_flag2 = 1'b0;   /* (the search; set: the final cut_at(s0)) */
	       n_st = S_CH_CUTS;
	    end
	  /* cut_at(s): the end bits (k scans) */
	  S_CH_CUTS:
	    begin
	       n_end = '0;
	       n_k = 8'd0;
	       n_cur = 8'd0;
	       n_cst = 8'd0;
	       n_first = 1'b1;
	       n_flag = 1'b1;   /* (cut_at's result) */
	       n_st = S_CH_CUT;
	    end
	  S_CH_CUT:
	    begin
	       if(!r_flag || (r_k >= r_s))
		 begin
		    if(r_flag)
		      begin
			 if(r_s > 8'd0)
			   begin
			      n_end[w_s_m1] = 1'b1;
			   end
			 n_end[w_n_m1] = 1'b1;
		      end
		    n_k = 8'd0;
		    n_c = 8'd0;
		    n_fw_c = 8'hff;
		    n_why = 3'd0;
		    n_st = S_C_CUTD;
		 end
	       else
		 begin
		    cur = r_cur;
		    cst = r_cst;
		    if(r_first && (r_k == r_g0) && (r_k == 8'd0))
		      begin
			 n_flag = 1'b0;   /* (false: a guest write in the first uop) */
		      end
		    else
		      begin
			 if(r_first && (r_k == r_g0))
			   begin
			      n_end[w_k_m1] = 1'b1;
			      n_first = 1'b0;
			      cur = 8'd0;
			      cst = 8'd0;
			   end
			 if((cur + {6'd0, lfe_core(w_k.op)} > 8'(FMAX)) || (cst + (op_is_store(w_k.op) ? 8'd1 : 8'd0) > 8'(FSTO)))
			   begin
			      n_end[w_k_m1] = 1'b1;
			      n_first = 1'b0;
			      cur = 8'd0;
			      cst = 8'd0;
			   end
			 n_cur = cur + {6'd0, lfe_core(w_k.op)};
			 n_cst = cst + (op_is_store(w_k.op) ? 8'd1 : 8'd0);
			 n_k = r_k + 8'd1;
		      end
		 end
	    end
	  S_C_CUTD:
	    begin
	       /* after cut_at(s): the search tries pnr_check when the cut exists;
		* the final cut is one chunk when it does not */
	       if(r_flag2)
		 begin
		    if(!r_flag)
		      begin
			 n_end = '0;
			 n_end[w_n_m1] = 1'b1;
			 n_why = 3'd3;
			 n_st = S_CH_FINAL;
		      end
		    else
		      begin
			 n_st = S_CH_PNR;
		      end
		 end
	       else if(r_flag)
		 begin
		    n_st = S_CH_PNR;
		 end
	       else
		 begin
		    n_st = S_C_NEXT;
		 end
	    end
	  S_C_NEXT:
	    begin
	       if(w_s_p1 < r_n)
		 begin
		    n_s = r_s + 8'd1;
		    n_st = S_CH_CUTS;
		 end
	       else
		 begin
		    /* none passed: the final cut_at(s0) */
		    n_s = r_s0;
		    n_flag2 = 1'b1;
		    n_st = S_CH_CUTS;
		 end
	    end
	  /* pnr_check (k scans, c the chunk; the last chunk starts at s) */
	  S_CH_PNR:
	    begin
	       if((r_k >= r_n) || (r_why != 3'd0))
		 begin
		    if(r_flag2 || (r_why == 3'd0))
		      begin
			 n_st = S_CH_FINAL;
		      end
		    else
		      begin
			 n_st = S_C_NEXT;
		      end
		 end
	       else
		 begin
		    ov = at(w_k);
		    last = (r_k >= r_s);
		    if((ov.is_load || ov.is_store) && (r_fw_c != 8'hff) && (r_c > r_fw_c))
		      n_why = 3'd1;
		    else if(!last && ov.is_store && r_anyld)
		      n_why = 3'd2;
		    else if((r_c == 8'd0) && guest_w(w_k))
		      n_why = 3'd3;
		    else if(!last && flags_w(w_k) && ((ov.writes_nzvc && (r_frn <= r_k)) || (ov.writes_x && (r_frx <= r_k))))
		      n_why = 3'd4;
		    else if(!last && ((ov.writes_rd && (w_k.rd >= G_D) && (w_k.rd <= G_SR)) || (lfe_wb(w_k.op) != 2'd0)))
		      begin
			 rr = (lfe_wb(w_k.op) != 2'd0) ? w_k.rs1 : w_k.rd;
			 t_frbad = !fr_in(rr);
			 if((fr_rd(rr) <= r_k) && !(fw_rd(rr) < fr_rd(rr)))
			   n_why = 3'd5;
		      end
		    if((r_fw_c == 8'hff) && guest_w(w_k))
		      begin
			 n_fw_c = r_c;
		      end
		    if(r_end[r_k])
		      begin
			 n_c = r_c + 8'd1;
		      end
		    n_k = r_k + 8'd1;
		 end
	    end
	  S_CH_FINAL:
	    begin
	       if(r_why == 3'd0)
		 begin
		    n_h = 8'd0;
		    n_st = S_HAND;
		 end
	       else if((r_why == 3'd4) && !r_mm[0])
		 begin
		    /* flags_repair, once (its end first: before a final branch) */
		    n_mm = '0;
		    n_mm[0] = 1'b1;
		    n_i = 8'd0;
		    n_st = S_CH_FR0;
		 end
	       else
		 begin
		    n_st = S_FAIL;
		 end
	    end
	  /* ---- flags_repair ---- */
	  S_CH_FR0:
	    begin
	       n_end2 = (op_cti(w_last.op) != 4'd0) ? r_n - 8'd1 : r_n;
	       n_st = S_CH_FR;
	    end
	  S_CH_FR:
	    begin
	       fend = r_end2;
	       om = at(w_i);
	       if(r_i >= fend)
		 begin
		    n_st = S_FAIL;   /* (no such op) */
		 end
	       else if(!(om.writes_nzvc || om.writes_x) || om.is_load || om.is_store || (om.cti != 4'd0) || om.serialize ||
		       !((om.writes_nzvc && (r_frn <= r_i)) || (om.writes_x && (r_frx <= r_i))))
		 begin
		    n_i = r_i + 8'd1;
		 end
	       else if(om.writes_rd && (w_i.rd != 6'd0) && (om.reads_rd || (lfe_nf(w_i.op) == 10'd0)))
		 begin
		    n_st = S_FAIL;
		 end
	       else
		 begin
		    n_m = w_i;
		    n_ncp = 2'd0;
		    n_j = r_i + 8'd1;
		    n_st = S_CH_FRCP;
		 end
	    end
	  S_CH_FRCP:
	    begin
	       /* j from i + 1 to end: what the op's move passes */
	       om = at(r_m);
	       if(r_j >= r_end2)
		 begin
		    n_cpi = 2'd0;
		    n_k = 8'd0;
		    n_used = '0;
		    n_st = S_CH_FRT;
		 end
	       else
		 begin
		    ov = at(w_j);
		    reg_w = om.writes_rd && (r_m.rd != 6'd0);
		    if(reg_w && writes_r(w_j, r_m.rd))
		      n_st = S_FAIL;
		    else if((om.writes_nzvc && (ov.reads_nzvc || ov.writes_nzvc)) || (om.writes_x && (ov.reads_x || ov.writes_x)))
		      n_st = S_FAIL;
		    else
		      begin
			 /* a source this uop overwrites is copied first (r ascending) */
			 ta = writes_r(w_j, w_j.rd) ? w_j.rd : 6'd0;
			 tb = writes_r(w_j, w_j.rs1) ? w_j.rs1 : 6'd0;
			 wr[0] = ((ta != 6'd0) && ((tb == 6'd0) || (ta <= tb))) ? ta : tb;
			 wr[1] = ((ta != 6'd0) && ((tb == 6'd0) || (ta <= tb))) ? tb : ta;
			 for(int q = 0; q < 2; q++)
			   begin
			      dup = 1'b0;
			      for(int c = 0; c < 3; c++)
				begin
				   dup = dup || ((2'(c) < n_ncp) && (n_cp[c] == wr[q]));
				end
			      if((wr[q] != 6'd0) && reads_r(r_m, wr[q]) && !dup && (n_ncp != 2'd3))
				begin
				   n_cp[n_ncp] = wr[q];
				   n_ncp = n_ncp + 2'd1;
				end
			   end
			 n_j = r_j + 8'd1;
		      end
		 end
	    end
	  S_CH_FRT:
	    begin
	       /* free_x for each copy, then (reg) the twin's: the used set and the
		* copies' registers (still in the flow when the twin's is chosen) */
	       if(r_k < r_n)
		 begin
		    for(int c = 1; c <= 26; c++)
		      begin
			 n_used[c] = r_used[c] || names(w_k, 6'(c));
		      end
		    n_k = r_k + 8'd1;
		 end
	       else
		 begin
		    fx = 6'd0;
		    for(int c = 26; c >= 1; c--)
		      begin
			 if(!r_used[c])
			   fx = 6'(c);
		      end
		    if(r_cpi < r_ncp)
		      begin
			 if(fx == 6'd0)
			   n_st = S_FAIL;
			 else
			   begin
			      n_cpx[r_cpi] = fx;
			      n_used[5'(fx)] = 1'b1;
			      n_cpi = r_cpi + 2'd1;
			   end
		      end
		    else
		      begin
			 om = at(r_m);
			 if(om.writes_rd && (r_m.rd != 6'd0))
			   begin
			      if(fx == 6'd0)
				n_st = S_FAIL;
			      else
				begin
				   n_t = fx;
				   n_j = r_i + 8'd1;
				   n_st = S_CH_FRW;
				end
			   end
			 else
			   begin
			      n_t = 6'd0;
			      n_st = S_CH_FRMV;
			   end
		      end
		 end
	    end
	  S_CH_FRW:
	    begin
	       /* (reg) the later reads of m.rd up to end take t; then the twin at
		* i and mm at end */
	       if(r_j >= r_end2)
		 begin
		    tw = r_m;
		    tw.op = uisa_op_t'(lfe_nf(r_m.op));
		    tw.rd = r_t;
		    if(lfe_tied(r_m.op))
		      tw.rs1 = r_t;
		    n_we = 1'b1; n_wa = r_i; n_wd = tw;
		    n_ins_at = r_end2;
		    n_ins_u = r_m;
		    for(int c = 0; c < 3; c++)
		      begin
			 if(2'(c) < r_ncp)
			   begin
			      if(op_reads_rs1(r_m.op) && (r_m.rs1 == r_cp[c])) n_ins_u.rs1 = r_cpx[c];
			      if(op_reads_rs2(r_m.op) && (r_m.rs2 == r_cp[c])) n_ins_u.rs2 = r_cpx[c];
			   end
		      end
		    n_k = r_n;
		    n_ret = S_CH_FRMV;
		    n_st = S_INS;
		 end
	       else
		 begin
		    v = w_j;
		    ov = at(w_j);
		    if(ov.reads_rs1 && (v.rs1 == r_m.rd)) v.rs1 = r_t;
		    if(ov.reads_rs2 && (v.rs2 == r_m.rd)) v.rs2 = r_t;
		    if(ov.reads_rd && (v.rd == r_m.rd)) v.rd = r_t;
		    if((lfe_wb(w_j.op) != 2'd0) && (v.rs2 == r_m.rd)) v.rs2 = r_t;
		    n_we = 1'b1; n_wa = r_j; n_wd = v;
		    n_j = r_j + 8'd1;
		 end
	    end
	  S_CH_FRMV:
	    begin
	       /* (no reg) erase m at i and insert mm at end - 1; (reg, tied) the
		* add at i; then the copies at i; then cut_chunks again */
	       om = at(r_m);
	       if(!(om.writes_rd && (r_m.rd != 6'd0)) && !r_mm[1])
		 begin
		    n_mm[1] = 1'b1;
		    n_k = r_i;
		    n_ret = S_CH_FRMV;
		    n_st = S_DEL;
		 end
	       else if(!(om.writes_rd && (r_m.rd != 6'd0)) && !r_mm[2])
		 begin
		    n_mm[2] = 1'b1;
		    n_ins_at = r_end2 - 8'd1;
		    n_ins_u = r_m;
		    for(int c = 0; c < 3; c++)
		      begin
			 if(2'(c) < r_ncp)
			   begin
			      if(om.reads_rs1 && (r_m.rs1 == r_cp[c])) n_ins_u.rs1 = r_cpx[c];
			      if(om.reads_rs2 && (r_m.rs2 == r_cp[c])) n_ins_u.rs2 = r_cpx[c];
			   end
		      end
		    n_k = r_n;
		    n_ret = S_CH_FRMV;
		    n_st = S_INS;
		 end
	       else if(om.writes_rd && (r_m.rd != 6'd0) && lfe_tied(r_m.op) && !r_mm[3])
		 begin
		    n_mm[3] = 1'b1;
		    n_ins_at = r_i;
		    n_ins_u = '0;
		    n_ins_u.op = UISA_ADD;
		    n_ins_u.rd = r_t;
		    n_ins_u.rs1 = r_m.rs1;
		    n_k = r_n;
		    n_ret = S_CH_FRMV;
		    n_st = S_INS;
		 end
	       else if(r_ncp != 2'd0)
		 begin
		    /* the copies at i: the last first, so they end up in order */
		    n_ncp = r_ncp - 2'd1;
		    n_ins_at = r_i;
		    n_ins_u = '0;
		    n_ins_u.op = UISA_ADD;
		    n_ins_u.rd = r_cpx[r_ncp - 2'd1];
		    n_ins_u.rs1 = r_cp[r_ncp - 2'd1];
		    n_k = r_n;
		    n_ret = S_CH_FRMV;
		    n_st = S_INS;
		 end
	       else
		 begin
		    n_k = 8'd0;
		    n_ret = S_C_CUT0;
		    n_st = S_CH_STAT;
		 end
	    end
	  /* ---- the pieces ---- */
	  S_HAND:
	    begin
	       /* fill a piece a uop a cycle: whole uops, at most 4 core uops,
		* a chunk's end closes it (fe68k.cc hand_over); the port takes a
		* ready piece (go) */
	       if(r_prdy)
		 begin
		    if(go != 2'd0)
		      begin
			 n_prdy = 1'b0;
			 n_pn = 3'd0;
			 n_pcl = 3'd0;
			 for(int q = 0; q < 4; q++) n_pl[q] = '0;
			 if(r_h >= r_n)
			   begin
			      n_st = S_IDLE;
			   end
		      end
		 end
	       else if(r_h >= r_n)
		 begin
		    n_prdy = (r_pn != 3'd0);
		    if(r_pn == 3'd0)
		      n_st = S_IDLE;
		 end
	       else
		 begin
		    cu = ((r_mc && (mc_crack != 6'd0)) || (lfe_core(w_rd.op) == 2'd2)) ? 3'd2 : 3'd1;
		    if(r_pcl + cu > 3'd4)
		      begin
			 n_prdy = 1'b1;   /* (it does not fit: the piece closes before it) */
		      end
		    else
		      begin
			 l = '0;
			 l.valid = 1'b1;
			 l.op = w_rd.op;
			 l.rd = w_rd.rd;
			 l.rs1 = w_rd.rs1;
			 l.rs2 = w_rd.rs2;
			 l.imm = w_rd.imm;
			 l.mis = w_rd.mis;
			 l.pc = r_pc;
			 l.npc = r_npc;
			 l.ptgt = r_npc;
			 l.mc = r_mc;
			 l.eoi = r_end[r_h];
			 l.iend = !r_mc && (r_h == w_n_m1);
			 l.frec = r_frec;
			 l.tag = r_tag + 64'(r_h);
			 if((r_h == w_n_m1) && (op_cti(w_rd.op) != 4'd0))
			   begin
			      l.pred = r_pred;
			      l.ptgt = r_ptgt;
			      l.bpu = r_bpu;
			   end
			 /* (N9: at its slot -- the core uops before it -- so a two-slot
			  * uop's second slot is free: fe.sv's fixed slots) */
			 n_pl[r_pcl[1:0]] = l;
			 n_pn = r_pn + 3'd1;
			 n_pcl = r_pcl + cu;
			 n_h = r_h + 8'd1;
			 n_prdy = r_end[r_h] || (r_pn == 3'd3) || (w_h_p1 >= r_n);
		      end
		 end
	    end
	  S_FAIL:
	    begin
	       /* (the caller takes fail and stops; one cycle) */
	       if(go != 2'd0)
		 n_st = S_IDLE;
	    end
	  default: n_st = S_IDLE;
	endcase
	if(start)
	  begin
	     n_st = S_SPLIT;
	     n_n = 8'd0;
	     n_i = 8'd0;
	     n_sub = 6'd0;
	     n_k = 8'd0;
	     n_la = 8'hff;
	     n_pass = 3'd0;
	     n_flag = 1'b0;
	     n_flag2 = 1'b0;
	     n_fail = 1'b0;
	     n_mm = '0;
	     n_end2 = 8'd0;
	     n_ret = S_C_ONE;
	     n_prdy = 1'b0;
	     n_pn = 3'd0;
	     n_pcl = 3'd0;
	     for(int q = 0; q < 4; q++) n_pl[q] = '0;
	  end
	if(flush)
	  begin
	     n_st = S_IDLE;
	  end
     end


   /* ---- the piece out: the ready one (one a cycle) ---- */
   always_comb
     begin
	n_pieces = 2'd0;
	for(int f = 0; f < 2; f++)
	  begin
	     plen[f] = 3'd0;
	     pclen[f] = 3'd0;
	     for(int j = 0; j < 4; j++)
	       begin
		  lanes[f][j] = '0;
	       end
	  end
	if((r_st == S_HAND) && r_prdy)
	  begin
	     for(int j = 0; j < 4; j++)
	       begin
		  lanes[0][j] = r_pl[j];
	       end
	     plen[0] = r_pn;
	     pclen[0] = r_pcl;
	     n_pieces = 2'd1;
	  end
	/* fail: the stop (fe68k.cc deliver_stop / deliver_mc_stop: an illegal
	 * uop at the instruction, or at the routine word) */
	if(r_st == S_FAIL)
	  begin
	     lanes[0][0] = '0;
	     lanes[0][0].valid = 1'b1;
	     lanes[0][0].op = UISA_ILLEGAL;
	     lanes[0][0].pc = r_pc;
	     lanes[0][0].npc = r_npc;
	     lanes[0][0].ptgt = r_npc;
	     lanes[0][0].eoi = 1'b1;
	     lanes[0][0].mc = r_mc;
	     lanes[0][0].frec = r_frec;
	     lanes[0][0].tag = r_tag;
	     plen[0] = 3'd1;
	     pclen[0] = (r_mc && (mc_crack != 6'd0)) ? 3'd2 : 3'd1;
	     n_pieces = 2'd1;
	  end
     end
   assign sys = (r_st == S_FAIL) && !r_mc;
   assign busy = (r_st != S_IDLE);
   assign busy_n = !flush && (start || ((r_st != S_IDLE) && (n_st != S_IDLE)));
   assign fail = (r_st == S_FAIL);

   always_ff@(posedge clk)
     begin
	r_st <= (reset || flush) ? S_IDLE : n_st;
	r_ret <= n_ret; r_ret2 <= n_ret2;
	r_n <= n_n; r_end <= n_end;
	if(n_we)
	  begin
	     r_w[n_wa] <= n_wd;
	  end
	r_i <= n_i; r_j <= n_j; r_k <= n_k; r_la <= n_la; r_s <= n_s; r_s0 <= n_s0; r_blk <= n_blk; r_end2 <= n_end2;
	r_sub <= n_sub; r_tries <= n_tries; r_next <= n_next; r_pass <= n_pass;
	r_flag <= n_flag; r_flag2 <= n_flag2; r_fail <= n_fail;
	r_blkrd <= n_blkrd;
	for(int q = 0; q < 4; q++) r_pl[q] <= n_pl[q];
	r_pn <= n_pn; r_pcl <= n_pcl; r_prdy <= n_prdy;
	r_m <= n_m; r_mm <= n_mm; r_war <= n_war; r_t <= n_t; r_r <= n_r; r_free <= n_free; r_used <= n_used;
	for(int c = 0; c < 3; c++)
	  begin
	     r_cp[c] <= n_cp[c];
	     r_cpx[c] <= n_cpx[c];
	  end
	r_ncp <= n_ncp; r_cpi <= n_cpi;
	r_core <= n_core; r_nst <= n_nst; r_g0 <= n_g0; r_frn <= n_frn; r_frx <= n_frx; r_anyld <= n_anyld;
	for(int r = 0; r < FRN; r++)
	  begin
	     r_fr[r] <= n_fr[r];
	     r_fw[r] <= n_fw[r];
	  end
`ifdef VERILATOR
	if(!reset && t_frbad)
	  begin
	     $display("lfe68k W3a: a first reader / writer looked up outside x32-x49");
	     $stop;
	  end
`endif
	r_why <= n_why; r_fw_c <= n_fw_c; r_c <= n_c; r_cur <= n_cur; r_cst <= n_cst; r_first <= n_first;
	r_ins_at <= n_ins_at; r_del_at <= n_del_at; r_ins_u <= n_ins_u;
	r_h <= n_h;
	if(start)
	  begin
	     r_in_n <= s_n;
	     r_ma <= s_ma;
	     r_pla <= s_pla;
	     r_mc <= s_mc;
	     r_pc <= s_pc;
	     r_npc <= s_npc;
	     r_frec <= s_frec;
	     r_tag <= s_tag;
	     r_pred <= s_pred;
	     r_ptgt <= s_ptgt;
	     r_bpu <= s_bpu;
	  end
     end
endmodule

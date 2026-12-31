`include "machine.vh"
`include "rob.vh"
`include "uop.vh"
`include "fe_seq.vh"
`include "pla68k_imm.vh"
`include "pla68k_cf.vh"
`include "pla68k_crows_x.vh"

/* dec68k: the 68k front end's raw instruction queue and 4-uop decode
 * (docs/FE68K_RTL.md "4-uop decode").
 *
 * The queue holds raw 68k instructions, oldest first: a PLA record (its
 * opword, extension words, pc, prediction; base, len and clen predecoded
 * from the PLA map), or -- until the long-flow and millicode ROMs replace
 * them -- a piece of a C++ flow: at most four core slots (pla68k_cf.vh
 * fe_cslot_t) from the model's field uops, whole, the flow's last piece
 * ending at its eoi uop.  Every entry is at most 4 core uops (clen; a
 * writeback store is two), and decode gives each its own lane.
 *
 * Decode is all or nothing per entry, one decoder (W1: one 68k piece a
 * cycle; the hand port takes one entry a cycle too): the head entry, up to
 * 4 core uops.  The accept looks only at flops: the entry's predecoded clen
 * and the core's free count (be_dq_free, less what the decode register
 * writes this cycle).  The PLA ROM is read for the head entry every cycle
 * from the registered head (two copies for its four rows), so its output
 * register lines up with the decode register: the next cycle the taken
 * entry is expanded into lanes 0..1, and (more than two core uops) the cycle
 * after into lanes 2..3, the decode register and its rows held between (W2f:
 * the core allocates two a cycle); fe packs each half into the core's
 * queue.  The ROM's rows are core form (pla68k_cf.vh): a PLA lane is one core
 * uop, its row's template with the instruction's registers, immediate, pc and
 * prediction filled in (pla_cfill), so a PLA entry has clen lanes, as does a
 * C++ piece (its stored slots).  Nothing
 * from decode or the core's same cycle reaches the accept or the ROM address.
 *
 *   commit   an entry leaves the queue when the instruction it ends has been
 *            written (r_ihead: the open instruction's first entry), so
 *   rewind   be_dq_clear without a restart goes back to r_ihead (the queue
 *            dropped the open instruction's first uops), as does a flush op
 *            written in place of the decode register (xflush: the model keeps
 *            the instruction, which restarts there)
 *   restart  a new restart_valid (held past its ack: r_held) drops every
 *            entry, the decode register and the entries handed the cycle
 *            before (the model cleared its queue) */
module dec68k(clk, reset, dq_clear, restart_valid, dec_ok, xflush, dq_free, pla_only,
	      hand_v, hand_len, hand_clen, hand_uop, hand_pla, hand_sys, hand_rec, free_entries, occ_free,
	      d_wr, d_half, d_slot, d_lv, d_nfield);
   localparam LG_NQ = 2;
   localparam NQ = 1 << LG_NQ;
   input logic clk;
   input logic reset;
   input logic dq_clear;
   input logic restart_valid;
   /* decode may write the core's queue (fe w_dec_ok) */
   input logic dec_ok;
   /* an external flush op goes in place of the decode register (fe w_xflush0) */
   input logic xflush;
   input logic [`LG_DQ_ENTRIES:0] dq_free;
   /* PLA-only mode: there is no slow path.  An entry that is not a PLA record
    * decodes as one stop (uop.vh UISA_TT_PLAONLY) at its first uop's pc,
    * which ends the run if it reaches the ROB head -- a wrong-path one is
    * flushed like any other uop. */
   input logic pla_only;
   /* the entry written this cycle (W1: one at most) */
   input logic hand_v;
   input logic [2:0] hand_len;    /* field uops */
   input logic [2:0] hand_clen;   /* core uops */
   input fe_cslot_t hand_uop[4];  /* a slow-path piece's core slots */
   input logic hand_pla;
   input logic hand_sys;          /* a front-end system piece: the reset sequence or a decode stop (PLA-only mode lets it through) */
   input pla_rec_t hand_rec;
   output logic [LG_NQ:0] free_entries;
   /* H3: the free entries before this cycle's hand (fe.sv's take gates on it: free_entries depends on the take) */
   output logic [LG_NQ:0] occ_free;
   /* the decode register's half: written into the core's queue this cycle */
   output logic d_wr;
   output logic d_half;          /* lanes 2..3 (W2f: an external flush waits for the first half) */
   output fe_cslot_t d_slot[2];  /* lane 2*d_half + j's core slot (u's flow bits are the packer's) */
   output logic d_lv[2];
   output logic [2:0] d_nfield;      /* field uops written, on the entry's last half (the model's pops) */
   wire [2:0] w_hand_last = hand_clen - 3'd1;

   /* the queue */
   /* W2c: the entries' bodies are LUT RAM, written at the tail, read at the
    * decode register's entry (no per-entry next state); the uops are four
    * banks, one per slot (below: as exec.sv's banked queues) */
   pla_rec_t r_rec[NQ];
   logic r_pla[NQ], n_pla[NQ];
   logic r_sys[NQ], n_sys[NQ];
   logic [2:0] r_flen[NQ], n_flen[NQ];
   logic [2:0] r_clen[NQ], n_clen[NQ];
   logic r_eoi[NQ], n_eoi[NQ];       /* the entry ends its instruction */
   fe_cslot_t w_uop[4];   /* the decode register's entry's slots, from the banks */
   logic [LG_NQ:0] r_head, n_head, r_tail, n_tail, r_ihead, n_ihead;
   logic r_held, n_held;
   /* the decode register: the entries taken last cycle (their rows are the
    * ROMs' output registers) */
   logic r_dv0, n_dv0;
   logic [LG_NQ:0] r_di0, n_di0;
   /* W2f: the half the decode register writes next, and whether this one is
    * its entry's last (an entry of at most two core uops is one half) */
   logic r_dh, n_dh, t_last;
   /* T2 (FE68K.md "T"): a .L index's second row (xk 2) is no uop: the
    * decode register's entry skips it (t_xskip, at row t_xp), so its lanes
    * are its clen less that, rows past t_xp one on (the accept reserved the
    * clen).  T4: a full word's nop row too (pla68k_cf.vh pla_xnop) */
   logic t_xskip;
   logic [1:0] t_xp;
   logic [2:0] t_neff;
   logic [1:0] t_rk[4];
   assign d_half = r_dh;
   assign t_last = r_dh | (t_neff <= 3'd2);

   logic t_restart, t_rew, t_room_ok, t_take0;
   logic [LG_NQ:0] t_di1;
   logic [3:0] t_room, t_dcnt;
   logic [CROW_DA-1:0] t_ra[4];
   /* the core rows' dictionary indexes (pla68k_crix): read at the edge a
    * record enters the queue, by its base (w_ix, a registered read), and
    * written beside the entry at the next edge (r_ridx); an entry read the
    * cycle after it entered takes the read's (ridx_of) */
   logic [4*CROW_DA-1:0] w_ix, w_ix_unused;
   logic [4*CROW_DA-1:0] r_ridx[NQ];
   logic [4*CROW_DA-1:0] t_rx0;
   logic 		 r_ixv;
   logic [LG_NQ-1:0] 	 r_ixs;
   function automatic logic [4*CROW_DA-1:0] ridx_of(input logic [LG_NQ-1:0] e);
      ridx_of = (r_ixv && (r_ixs == e)) ? w_ix : r_ridx[e];
   endfunction
   pla_crow_t w_row[4];
   always_comb
     begin
	logic [LG_NQ-1:0] e;
	logic [15:0] x;
	e = r_di0[LG_NQ-1:0];
	t_xskip = 1'b0;
	t_xp = 2'd0;
	for(int r = 3; r >= 0; r--)
	  begin
	     x = pla_xword(w_row[r].f.ioff, r_rec[e].op, r_rec[e].w);
	     if(r_pla[e] && (3'(r) < r_clen[e]) && pla_xnop(w_row[r].xk, x, pla_xbd(w_row[r].f.ioff, r_rec[e].op, r_rec[e].w, x)))
	       begin
		  t_xskip = 1'b1;
		  t_xp = 2'(r);
	       end
	  end
	t_neff = r_clen[e] - {2'd0, t_xskip};
	/* the row of lane k */
	for(int k = 0; k < 4; k++)
	  t_rk[k] = (t_xskip && (2'(k) >= t_xp)) ? 2'(k + 1) : 2'(k);
     end

   assign free_entries = (LG_NQ+1)'(NQ) - (r_tail - r_ihead) - (LG_NQ+1)'(hand_v);
   assign occ_free = (LG_NQ+1)'(NQ) - (r_tail - r_ihead);

   pla68k_crix crix(.clk(clk), .a0(hand_rec.base), .a1('0), .q0(w_ix), .q1(w_ix_unused));
   /* the decoder's four rows (two copies of the two-port ROM) */
   pla68k_crows rows0(.clk(clk), .en(1'b1), .a0(t_ra[0]), .a1(t_ra[1]), .q0(w_row[0]), .q1(w_row[1]));
   pla68k_crows rows1(.clk(clk), .en(1'b1), .a0(t_ra[2]), .a1(t_ra[3]), .q0(w_row[2]), .q1(w_row[3]));

   /* the step-th uop of a PLA record, from its row */
   function automatic fe_lane_t pla_lane(input pla_row_t row, input logic [2:0] xk, input logic [1:0] ipc,
					 input logic bwb, input logic post,
					 input pla_rec_t rec, input logic [2:0] step, input logic plast);
      fe_lane_t l;
      pla_uop_t u;
      logic last;
      logic [15:0] x;
      begin
	 u = pla_xsub(row, rec.op, rec.w[15:0]);   /* (T3: an XSEL variant's selects 5 / 6) */
	 /* T2: an idx row's field uop (pla68k_cf.vh xk) */
	 x = pla_xword(u.ioff[2:0], rec.op, rec.w);
	 if((xk == 3'd1) || (xk == 3'd2)) u.op = 10'(pla_xop(xk, x));
	 if((xk == 3'd1) && !x[11]) begin u.rs1 = pla_xreg(x); u.rs2 = 6'd0; end
	 if((xk == 3'd1) && x[11]) u.rs2 = pla_xreg(x);
	 if((xk == 3'd2) && x[11]) begin u.rd = 6'd0; u.rs1 = 6'd0; u.rs2 = 6'd0; end
	 /* (T4: a suppressed base: slli rd, Xn, scale; addi rd, Xn, bd for scale 1) */
	 if((xk == 3'd1) && pla_xbs(x)) begin u.rs1 = pla_xreg(x); u.rs2 = 6'd0; end
	 if((xk == 3'd3) && pla_xbs(x) && (x[10:9] == 2'd0)) u.rs1 = pla_xreg(x);
	 /* (T2: the row's place, as pla_cfill's plast -- a dropped
	  * gpcaddi puts the field steps out of step) */
	 last = plast;
	 l = '0;
	 l.valid = 1'b1;
	 l.op = uisa_pkg::uisa_op_t'(u.op);   /* (the ROM holds the lowered op: gen_pla68k.py lowerer) */
	 l.rd = u.rd;
	 l.rs1 = u.rs1;
	 l.rs2 = u.rs2;
	 l.imm = pla_resolve(u.ik, u.ioff[2:0], u.imm, rec.op, rec.w);
	 if((xk == 3'd3) || (xk == 3'd5)) l.imm = pla_xbd(u.ioff[2:0], rec.op, rec.w, x);   /* (T4: addi rd, rd, bd) */
	 if(xk >= 3'd4)
	   begin
	      l.rs2 = pla_xreg(x);
	      l.ix = {1'b1, x[11:9]};
	      if((xk == 3'd5) && pla_xbs(x))
		begin
		   l.rs1 = 6'd0;
		end
	   end
	 if((xk == 3'd1) && pla_xbs(x)) l.imm = {30'd0, x[10:9]};
	 if(ipc == 2'd1) l.imm = l.imm + rec.pc;
	 if(ipc == 2'd2) l.imm = l.imm - rec.pc;
	 /* (S7: a folded row holds its base update's immediate; a post one's
	  * access is at rs1) */
	 l.bwb = bwb;
	 l.binc = bwb ? l.imm[15:0] : 16'd0;
	 if(post) l.imm = 32'd0;
	 l.pc = rec.pc;
	 l.npc = rec.npc;
	 l.eoi = last;
	 l.iend = last;
	 l.pred = last & rec.pred;
	 l.ptgt = last ? rec.ptgt : rec.npc;
	 l.bpu = last ? rec.bpu : '0;
	 l.frec = rec.frec;
	 l.tag = rec.tag + {61'd0, step};
	 pla_lane = l;
      end
   endfunction

   /* the decode register's lanes: the entry's n lanes, two a cycle (W2f: the
    * core allocates two a cycle, as superdupersparc's and fe_uisa's pushes):
    * half r_dh's lanes 2*r_dh and 2*r_dh + 1, from rows 0..3.  An entry of
    * more than two core uops takes two cycles and holds the decode register
    * between them.  A PLA entry's lanes are its core rows: the last field
    * uop's (plast) are the last row, and the one before it when the last is
    * a writeback store's second half; t_fs[k] is row k's field uop (the
    * pipetrace tag) */
   always_comb
     begin
	logic [LG_NQ-1:0] e;
	logic [2:0] n, fs, t_nm1;
	logic [2:0] t_fs[4];
	logic [1:0] k;
	logic lwb2, dv, wb2, cend;
	e = r_di0[LG_NQ-1:0];
	dv = r_dv0;
	n = t_neff;
	d_nfield = (r_dv0 && t_last) ? r_flen[e] : 3'd0;
	lwb2 = 1'b0;
	wb2 = 1'b0;
	cend = 1'b0;
	fs = 3'd0;
	t_nm1 = n - 3'd1;
	lwb2 = w_row[t_rk[t_nm1[1:0]]].wb2;
	for(int r = 0; r < 4; r++)
	  begin
	     /* (a writeback store's second row, and an idx's second and
	      * third (T2: xk 2, T4: xk 3), are the field uop of the row before) */
	     if(w_row[r].wb2 || (w_row[r].xk == 3'd2) || (w_row[r].xk == 3'd3))
	       fs = fs - 3'd1;
	     t_fs[r] = fs;
	     fs = fs + 3'd1;
	  end
	for(int j = 0; j < 2; j++)
	  begin
	     d_slot[j] = '0;
	     d_lv[j] = 1'b0;
	     k = {r_dh, 1'(j)};
	     if(dv && ({1'b0, k} < n))
	       begin
		  d_lv[j] = 1'b1;
		  if(pla_only && !r_pla[e] && !r_sys[e])
		    begin
		       if((j == 0) && !r_dh)
			 begin
			    d_slot[j] = w_uop[0];
			    d_slot[j].u = cf_stop(w_uop[0].u, w_uop[0].u.uisa_op, `UISA_TT_PLAONLY);
			    d_slot[j].eoi = 1'b1;
			    d_slot[j].iend = 1'b1;
			    d_slot[j].pk = PK_NONE;
`ifdef VERILATOR
			    d_slot[j].part = 1'b0;
			    d_slot[j].pstop = 1'b1;
`endif
			 end
		       else
			 d_lv[j] = 1'b0;
		    end
		  else if(r_pla[e])
		    begin
		       wb2 = w_row[t_rk[k]].wb2;
		       cend = {1'b0, k} == (n - 3'd1);
		       d_slot[j].u = pla_cfill(w_row[t_rk[k]], r_rec[e], cend | (({1'b0, k} == (n - 3'd2)) & lwb2), t_fs[t_rk[k]]);
		       d_slot[j].eoi = cend;
		       d_slot[j].iend = cend;
`ifdef VERILATOR
		       d_slot[j].fl = pla_lane(w_row[t_rk[k]].f, w_row[t_rk[k]].xk, w_row[t_rk[k]].ipc,
				      cf_bwb(w_row[t_rk[k]]), cf_post(w_row[t_rk[k]]), r_rec[e], t_fs[t_rk[k]],
				      cend | (({1'b0, k} == (n - 3'd2)) & lwb2));
		       d_slot[j].fv = !wb2;
		       d_slot[j].part = wb2;
`endif
		    end
		  else
		    begin
		       /* (N9: a slow-path piece's lanes are at fixed slots: an
			* empty one is no lane) */
		       d_slot[j] = w_uop[k];
		       d_lv[j] = w_uop[k].v;
		    end
	       end
	  end
     end

   always_comb
     begin
	logic [LG_NQ-1:0] h0, w0;
	for(int i = 0; i < NQ; i++)
	  begin
	     n_pla[i] = r_pla[i];
	     n_sys[i] = r_sys[i];
	     n_flen[i] = r_flen[i];
	     n_clen[i] = r_clen[i];
	     n_eoi[i] = r_eoi[i];
	  end
	n_held = restart_valid;
	t_restart = restart_valid & !r_held;
	/* the decode register: written unless decode is held, cleared, or a
	 * flush op goes in its place */
	d_wr = r_dv0 & dec_ok & !dq_clear & !t_restart & !xflush;
	t_rew = dq_clear | (r_dv0 & dec_ok & xflush);
	w0 = r_di0[LG_NQ-1:0];
	/* (this half's core uops: lanes 2*r_dh .. of clen) */
	t_dcnt = !d_wr ? 4'd0 : r_dh ? {1'b0, t_neff - 3'd2} : (t_neff > 3'd2) ? 4'd2 : {1'b0, t_neff};
	/* commit: past the written entry, on its last half, when it ends its
	 * instruction */
	n_ihead = r_ihead;
	t_di1 = r_di0 + 1'b1;
	if(d_wr && t_last && r_eoi[w0])
	  begin
	     n_ihead = t_di1;
	  end
	/* the next half: the second after a first that is not the last, else
	 * the first (a rewind or a restart starts the entry again) */
	n_dh = r_dh;
	if(t_rew || t_restart)
	  n_dh = 1'b0;
	else if(d_wr)
	  n_dh = !t_last;
	/* the accept: the head entry's clen against the room */
	h0 = r_head[LG_NQ-1:0];
	t_room = 4'(dq_free) - t_dcnt;
	/* (the room the accept saw covers both halves: nothing else writes the
	 * core's queue, so the next entry is accepted only on the last half) */
	t_room_ok = (!r_dv0 | (d_wr & t_last)) & dec_ok & !t_rew & !t_restart;
	t_take0 = t_room_ok & (r_head != r_tail) & ({1'b0, r_clen[h0]} <= t_room);
	n_dv0 = t_take0;
	n_di0 = r_head;
	n_head = r_head + (LG_NQ+1)'(t_take0);
	if(r_dv0 && !(d_wr && t_last) && !t_rew)
	  begin
	     /* held, or its first half written: the decode register stays */
	     n_dv0 = r_dv0;
	     n_di0 = r_di0;
	  end
	if(t_rew)
	  begin
	     n_head = n_ihead;
	  end
	/* the ROM reads for the head entry, from flops: its rows' dictionary
	 * indexes */
	/* (through a variable: Vivado takes no part-select of a function's result) */
	t_rx0 = ridx_of(h0);
	if(r_dv0 && !(d_wr && t_last) && !t_rew)
	  begin
	     /* held, or between its halves: read the decode register's rows again */
	     t_rx0 = ridx_of(w0);
	  end
	for(int k = 0; k < 4; k++)
	  begin
	     t_ra[k] = t_rx0[CROW_DA * k +: CROW_DA];
	  end
	n_tail = r_tail;
	if(t_restart)
	  begin
	     n_head = '0;
	     n_tail = '0;
	     n_ihead = '0;
	     n_dv0 = 1'b0;
	  end
	else if(hand_v)
	  begin
	     n_pla[r_tail[LG_NQ-1:0]] = hand_pla;
	     n_sys[r_tail[LG_NQ-1:0]] = hand_sys;
	     n_flen[r_tail[LG_NQ-1:0]] = hand_len;
	     n_clen[r_tail[LG_NQ-1:0]] = hand_clen;
	     n_eoi[r_tail[LG_NQ-1:0]] = hand_pla | hand_uop[w_hand_last[1:0]].eoi;
	     n_tail = r_tail + 1'b1;
	  end
     end

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_head <= '0;
	     r_tail <= '0;
	     r_ihead <= '0;
	     r_held <= 1'b0;
	     r_dv0 <= 1'b0;
	     r_dh <= 1'b0;
	  end
	else
	  begin
	     r_head <= n_head;
	     r_tail <= n_tail;
	     r_ihead <= n_ihead;
	     r_held <= n_held;
	     r_dv0 <= n_dv0;
	     r_dh <= n_dh;
	  end
	r_di0 <= n_di0;
	for(int i = 0; i < NQ; i++)
	  begin
	     r_pla[i] <= n_pla[i];
	     r_sys[i] <= n_sys[i];
	     r_flen[i] <= n_flen[i];
	     r_clen[i] <= n_clen[i];
	     r_eoi[i] <= n_eoi[i];
	  end
     end

   /* the bodies' write port: the hand's entry at the tail */
   always_ff@(posedge clk)
     begin
	if(hand_v && !t_restart)
	  begin
	     r_rec[r_tail[LG_NQ-1:0]] <= hand_rec;
	  end
     end
   /* the uop banks: bank k holds slot k of every entry -- one write (the
    * tail), one read (the decode register's entry) */
   generate
      for(genvar k = 0; k < 4; k++)
	begin : g_ubank
	   (* ram_style = "distributed" *) fe_cslot_t r_bank[NQ];
	   always_ff@(posedge clk)
	     begin
		if(hand_v && !t_restart)
		  begin
		     r_bank[r_tail[LG_NQ-1:0]] <= hand_uop[k];
		  end
	     end
	   assign w_uop[k] = r_bank[r_di0[LG_NQ-1:0]];
	end
   endgenerate

   /* the dictionary indexes: the record entering at this edge (slot r_tail,
    * none on a restart) is read now; the read goes beside its entry at the
    * next edge */
   always_ff@(posedge clk)
     begin
	r_ixv <= !reset && !t_restart && hand_v && hand_pla;
	r_ixs <= r_tail[LG_NQ-1:0];
	if(r_ixv)
	  begin
	     r_ridx[r_ixs] <= w_ix;
	  end
     end

`ifdef VERILATOR
   always_ff@(posedge clk)
     begin
	if(!reset && ((n_tail - n_ihead) > (LG_NQ+1)'(NQ)))
	  begin
	     $display("DEC68K: %0d entries in a %0d-entry queue", n_tail - n_ihead, NQ);
	     $stop;
	  end
	if(!reset && !t_restart && hand_v &&
	   ((hand_clen == 3'd0) || (hand_clen > 3'd4) || (hand_len == 3'd0) ||
	    (!hand_pla && (hand_len > 3'd4)) ||   /* (a folded base update's row is no core uop) */
	    (hand_pla && ({1'b0, hand_rec.len} != {1'b0, hand_len}))))
	  begin
	     $display("DEC68K: entry of %0d field / %0d core uops (pla %b, map len %0d)", hand_len, hand_clen,
		      hand_pla, hand_rec.len);
	     $stop;
	  end
     end
`endif

endmodule // dec68k

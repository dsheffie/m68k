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
 * Decode is all or nothing per entry, two decoders:
 *   decoder 0  the head entry, up to 4 core uops
 *   decoder 1  the next entry, up to 2 core uops, only when decoder 0's is
 *              1 or 2 and the core's queue has room for both
 * The accept looks only at flops: the entries' predecoded clen and the
 * core's free count (be_dq_free, less what the decode register writes this
 * cycle).  The PLA ROM is read for the head two entries every cycle from the
 * registered head (two copies for decoder 0's four rows, one for decoder 1's
 * two), so its output register lines up with the decode register: the next
 * cycle the taken entries are expanded into lanes -- decoder 0's in lanes
 * 0..3, decoder 1's in lanes 2..3 -- and fe_cxx packs them into the core's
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
	      hand_n, hand_len, hand_clen, hand_uop, hand_pla, hand_sys, hand_rec, free_entries, occ_free,
	      d_wr, d_slot, d_lv, d_nfield);
   localparam LG_NQ = 2;
   localparam NQ = 1 << LG_NQ;
   input logic clk;
   input logic reset;
   input logic dq_clear;
   input logic restart_valid;
   /* decode may write the core's queue (fe_cxx w_dec_ok) */
   input logic dec_ok;
   /* an external flush op goes in place of the decode register (fe_cxx w_xflush0) */
   input logic xflush;
   input logic [`LG_DQ_ENTRIES:0] dq_free;
   /* PLA-only mode: there is no slow path.  An entry that is not a PLA record
    * decodes as one stop (uop.vh UISA_TT_PLAONLY) at its first uop's pc,
    * which ends the run if it reaches the ROB head -- a wrong-path one is
    * flushed like any other uop.  Decoder 1 takes nothing behind one. */
   input logic pla_only;
   /* the entries written this cycle: hand_n of them, oldest first */
   input logic [1:0] hand_n;
   input logic [2:0] hand_len[2];    /* field uops */
   input logic [2:0] hand_clen[2];   /* core uops */
   input fe_cslot_t hand_uop[2][4];  /* a C++ piece's core slots */
   input logic hand_pla[2];
   input logic hand_sys[2];          /* a front-end system piece: the reset sequence or a decode stop (PLA-only mode lets it through) */
   input pla_rec_t hand_rec[2];
   output logic [LG_NQ:0] free_entries;
   /* H3: the free entries before this cycle's hand (fe_cxx.sv's take gates on it: free_entries depends on the take) */
   output logic [LG_NQ:0] occ_free;
   /* the decode register's group: written into the core's queue this cycle */
   output logic d_wr;
   output fe_cslot_t d_slot[4];  /* lane k's core slot (u's flow bits are the packer's) */
   output logic d_lv[4];
   output logic [2:0] d_nfield;      /* field uops written (the model's pops) */

   /* the queue */
   pla_rec_t r_rec[NQ], n_rec[NQ];
   logic r_pla[NQ], n_pla[NQ];
   logic r_sys[NQ], n_sys[NQ];
   logic [2:0] r_flen[NQ], n_flen[NQ];
   logic [2:0] r_clen[NQ], n_clen[NQ];
   logic r_eoi[NQ], n_eoi[NQ];       /* the entry ends its instruction */
   fe_cslot_t r_uop[NQ][4], n_uop[NQ][4];
   logic [LG_NQ:0] r_head, n_head, r_tail, n_tail, r_ihead, n_ihead;
   logic r_held, n_held;
   /* the decode register: the entries taken last cycle (their rows are the
    * ROMs' output registers) */
   logic r_dv0, n_dv0, r_dv1, n_dv1;
   logic [LG_NQ:0] r_di0, n_di0;

   logic t_restart, t_rew, t_room_ok, t_take0, t_take1;
   logic [LG_NQ:0] t_h1, t_di1;
   logic [3:0] t_room, t_dcnt;
   logic [CROW_DA-1:0] t_ra[6];
   /* the core rows' dictionary indexes (pla68k_crix): read at the edge a
    * record enters the queue, by its base (w_ix, a registered read), and
    * written beside the entry at the next edge (r_ridx); an entry read the
    * cycle after it entered takes the read's (ridx_of) */
   logic [4*CROW_DA-1:0] w_ix[2];
   logic [4*CROW_DA-1:0] r_ridx[NQ];
   logic [4*CROW_DA-1:0] t_rx0, t_rx1;
   logic 		 r_ixv[2];
   logic [LG_NQ-1:0] 	 r_ixs[2];
   function automatic logic [4*CROW_DA-1:0] ridx_of(input logic [LG_NQ-1:0] e);
      ridx_of = r_ridx[e];
      for(int i = 0; i < 2; i++)
	begin
	   if(r_ixv[i] && (r_ixs[i] == e))
	     ridx_of = w_ix[i];
	end
   endfunction
   pla_crow_t w_row[6];

   assign free_entries = (LG_NQ+1)'(NQ) - (r_tail - r_ihead) - (LG_NQ+1)'(hand_n);
   assign occ_free = (LG_NQ+1)'(NQ) - (r_tail - r_ihead);

   pla68k_crix crix(.clk(clk), .a0(hand_rec[0].base), .a1(hand_rec[1].base), .q0(w_ix[0]), .q1(w_ix[1]));
   /* decoder 0's rows (two copies), decoder 1's (one) */
   pla68k_crows rows0(.clk(clk), .en(1'b1), .a0(t_ra[0]), .a1(t_ra[1]), .q0(w_row[0]), .q1(w_row[1]));
   pla68k_crows rows1(.clk(clk), .en(1'b1), .a0(t_ra[2]), .a1(t_ra[3]), .q0(w_row[2]), .q1(w_row[3]));
   pla68k_crows rows2(.clk(clk), .en(1'b1), .a0(t_ra[4]), .a1(t_ra[5]), .q0(w_row[4]), .q1(w_row[5]));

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
	 l.op = uisa_pkg::uisa_op_t'(u.op);   /* (the ROM holds the lowered op: gen_pla68k.py lowerer) */
	 l.rd = u.rd;
	 l.rs1 = u.rs1;
	 l.rs2 = u.rs2;
	 l.imm = pla_resolve(u.ik, u.ioff, u.imm, rec.op, rec.w);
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

   /* the decode register's lanes: an entry's n lanes, decoder 0's from lane 0
    * and rows 0..3, decoder 1's from lane 2 and rows 4..5.  A PLA entry's
    * lanes are its core rows: the last field uop's (plast) are the last row,
    * and the one before it when the last is a writeback store's second half;
    * fstep is the field uop of a row (the pipetrace tag) */
   always_comb
     begin
	logic [LG_NQ-1:0] e;
	logic [2:0] n, fstep;
	logic lwb2, dv, wb2, cend;
	int lo, nl, r0;
	e = '0;
	n = 3'd0;
	fstep = 3'd0;
	lwb2 = 1'b0;
	dv = 1'b0;
	wb2 = 1'b0;
	cend = 1'b0;
	lo = 0;
	nl = 0;
	r0 = 0;
	d_nfield = 3'd0;
	for(int k = 0; k < 4; k++)
	  begin
	     d_slot[k] = '0;
	     d_lv[k] = 1'b0;
	  end
	for(int d = 0; d < 2; d++)
	  begin
	     e = r_di0[LG_NQ-1:0] + LG_NQ'(d);
	     dv = (d == 0) ? r_dv0 : r_dv1;
	     lo = (d == 0) ? 0 : 2;
	     nl = (d == 0) ? 4 : 2;
	     r0 = (d == 0) ? 0 : 4;
	     n = r_clen[e];
	     lwb2 = 1'b0;
	     for(int k = 0; k < 4; k++)
	       begin
		  if((k < nl) && (3'(k) == (n - 3'd1)))
		    lwb2 = w_row[r0 + k].wb2;
	       end
	     fstep = 3'd0;
	     for(int k = 0; k < 4; k++)
	       begin
		  if(dv && (k < nl) && (3'(k) < n))
		    begin
		       d_lv[lo + k] = 1'b1;
		       if(pla_only && !r_pla[e] && !r_sys[e])
			 begin
			    if(k == 0)
			      begin
				 d_slot[lo] = r_uop[e][0];
				 d_slot[lo].u = cf_stop(r_uop[e][0].u, r_uop[e][0].u.uisa_op, `UISA_TT_PLAONLY);
				 d_slot[lo].eoi = 1'b1;
				 d_slot[lo].iend = 1'b1;
				 d_slot[lo].pk = PK_NONE;
`ifdef VERILATOR
				 d_slot[lo].part = 1'b0;
				 d_slot[lo].pstop = 1'b1;
`endif
			      end
			    else
			      d_lv[lo + k] = 1'b0;
			 end
		       else if(r_pla[e])
			 begin
			    wb2 = w_row[r0 + k].wb2;
			    if(wb2)
			      fstep = fstep - 3'd1;
			    cend = 3'(k) == (n - 3'd1);
			    d_slot[lo + k].u = pla_cfill(w_row[r0 + k], r_rec[e],
							 cend | ((3'(k) == (n - 3'd2)) & lwb2), fstep);
			    d_slot[lo + k].eoi = cend;
			    d_slot[lo + k].iend = cend;
`ifdef VERILATOR
			    d_slot[lo + k].fl = pla_lane(w_row[r0 + k].f, r_rec[e], fstep);
			    d_slot[lo + k].fv = !wb2;
			    d_slot[lo + k].part = wb2;
`endif
			 end
		       else
			 begin
			    /* (N9: a slow-path piece's lanes are at fixed slots: an
			     * empty one is no lane) */
			    d_slot[lo + k] = r_uop[e][k];
			    d_lv[lo + k] = r_uop[e][k].v;
			 end
		    end
		  fstep = fstep + 3'd1;
	       end
	  end
	d_nfield = (r_dv0 ? r_flen[r_di0[LG_NQ-1:0]] : 3'd0) + (r_dv1 ? r_flen[r_di0[LG_NQ-1:0] + 1'b1] : 3'd0);
     end

   always_comb
     begin
	logic [LG_NQ-1:0] h0, h1, w0, w1;
	for(int i = 0; i < NQ; i++)
	  begin
	     n_rec[i] = r_rec[i];
	     n_pla[i] = r_pla[i];
	     n_sys[i] = r_sys[i];
	     n_flen[i] = r_flen[i];
	     n_clen[i] = r_clen[i];
	     n_eoi[i] = r_eoi[i];
	     for(int k = 0; k < 4; k++)
	       begin
		  n_uop[i][k] = r_uop[i][k];
	       end
	  end
	n_held = restart_valid;
	t_restart = restart_valid & !r_held;
	/* the decode register: written unless decode is held, cleared, or a
	 * flush op goes in its place */
	d_wr = (r_dv0 | r_dv1) & dec_ok & !dq_clear & !t_restart & !xflush;
	t_rew = dq_clear | ((r_dv0 | r_dv1) & dec_ok & xflush);
	w0 = r_di0[LG_NQ-1:0];
	w1 = w0 + 1'b1;
	t_dcnt = d_wr ? ({1'b0, r_dv0 ? r_clen[w0] : 3'd0} + {1'b0, r_dv1 ? r_clen[w1] : 3'd0}) : 4'd0;
	/* commit: past the last written entry that ends its instruction */
	n_ihead = r_ihead;
	t_di1 = r_di0 + 1'b1;
	if(d_wr && r_dv1 && r_eoi[w1])
	  begin
	     n_ihead = t_di1 + 1'b1;
	  end
	else if(d_wr && r_dv0 && r_eoi[w0])
	  begin
	     n_ihead = t_di1;
	  end
	/* the accept: the head two entries' clen against the room */
	h0 = r_head[LG_NQ-1:0];
	h1 = h0 + 1'b1;
	t_h1 = r_head + 1'b1;
	t_room = 4'(dq_free) - t_dcnt;
	t_room_ok = (!(r_dv0 | r_dv1) | d_wr) & dec_ok & !t_rew & !t_restart;
	t_take0 = t_room_ok & (r_head != r_tail) & ({1'b0, r_clen[h0]} <= t_room);
	t_take1 = t_take0 & (t_h1 != r_tail) & (r_clen[h0] <= 3'd2) & (r_clen[h1] <= 3'd2) &
		  !(pla_only & !r_pla[h0] & !r_sys[h0]) &
		  (({1'b0, r_clen[h0]} + {1'b0, r_clen[h1]}) <= t_room);
	n_dv0 = t_take0;
	n_dv1 = t_take1;
	n_di0 = r_head;
	n_head = r_head + (LG_NQ+1)'(t_take0) + (LG_NQ+1)'(t_take1);
	if((r_dv0 | r_dv1) && !d_wr && !t_rew)
	  begin
	     /* held: the decode register stays */
	     n_dv0 = r_dv0;
	     n_dv1 = r_dv1;
	     n_di0 = r_di0;
	  end
	if(t_rew)
	  begin
	     n_head = n_ihead;
	  end
	/* the ROM reads for the head two entries, from flops: their rows'
	 * dictionary indexes */
	/* (through variables: Vivado takes no part-select of a function's result) */
	t_rx0 = ridx_of(h0);
	t_rx1 = ridx_of(h1);
	if((r_dv0 | r_dv1) && !d_wr && !t_rew)
	  begin
	     /* held: read the decode register's rows again */
	     t_rx0 = ridx_of(w0);
	     t_rx1 = ridx_of(w1);
	  end
	for(int k = 0; k < 4; k++)
	  begin
	     t_ra[k] = t_rx0[CROW_DA * k +: CROW_DA];
	  end
	t_ra[4] = t_rx1[0 +: CROW_DA];
	t_ra[5] = t_rx1[CROW_DA +: CROW_DA];
	n_tail = r_tail;
	if(t_restart)
	  begin
	     n_head = '0;
	     n_tail = '0;
	     n_ihead = '0;
	     n_dv0 = 1'b0;
	     n_dv1 = 1'b0;
	  end
	else
	  begin
	     for(int i = 0; i < 2; i++)
	       begin
		  if(2'(i) < hand_n)
		    begin
		       n_rec[n_tail[LG_NQ-1:0]] = hand_rec[i];
		       n_pla[n_tail[LG_NQ-1:0]] = hand_pla[i];
		       n_sys[n_tail[LG_NQ-1:0]] = hand_sys[i];
		       n_flen[n_tail[LG_NQ-1:0]] = hand_len[i];
		       n_clen[n_tail[LG_NQ-1:0]] = hand_clen[i];
		       n_eoi[n_tail[LG_NQ-1:0]] = hand_pla[i] | hand_uop[i][2'(hand_clen[i] - 3'd1)].eoi;
		       for(int k = 0; k < 4; k++)
			 begin
			    n_uop[n_tail[LG_NQ-1:0]][k] = hand_uop[i][k];
			 end
		       n_tail = n_tail + 1'b1;
		    end
	       end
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
	     r_dv1 <= 1'b0;
	  end
	else
	  begin
	     r_head <= n_head;
	     r_tail <= n_tail;
	     r_ihead <= n_ihead;
	     r_held <= n_held;
	     r_dv0 <= n_dv0;
	     r_dv1 <= n_dv1;
	  end
	r_di0 <= n_di0;
	for(int i = 0; i < NQ; i++)
	  begin
	     r_rec[i] <= n_rec[i];
	     r_pla[i] <= n_pla[i];
	     r_sys[i] <= n_sys[i];
	     r_flen[i] <= n_flen[i];
	     r_clen[i] <= n_clen[i];
	     r_eoi[i] <= n_eoi[i];
	     for(int k = 0; k < 4; k++)
	       begin
		  r_uop[i][k] <= n_uop[i][k];
	       end
	  end
     end

   /* the dictionary indexes: the records entering at this edge (slots r_tail
    * + i, none on a restart) are read now; the read goes beside its entry at
    * the next edge */
   logic [LG_NQ:0] t_wslot[2];
   always_comb
     begin
	for(int i = 0; i < 2; i++)
	  begin
	     t_wslot[i] = r_tail + (LG_NQ+1)'(i);
	  end
     end
   always_ff@(posedge clk)
     begin
	for(int i = 0; i < 2; i++)
	  begin
	     r_ixv[i] <= !reset && !t_restart && (2'(i) < hand_n) && hand_pla[i];
	     r_ixs[i] <= t_wslot[i][LG_NQ-1:0];
	     if(r_ixv[i])
	       begin
		  r_ridx[r_ixs[i]] <= w_ix[i];
	       end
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
	for(int i = 0; i < 2; i++)
	  begin
	     if(!reset && !t_restart && (2'(i) < hand_n) &&
		((hand_clen[i] == 3'd0) || (hand_clen[i] > 3'd4) || (hand_len[i] == 3'd0) || (hand_len[i] > 3'd4) ||
		 (hand_pla[i] && ({1'b0, hand_rec[i].len} != {1'b0, hand_len[i]}))))
	       begin
		  $display("DEC68K: entry of %0d field / %0d core uops (pla %b, map len %0d)", hand_len[i], hand_clen[i],
			   hand_pla[i], hand_rec[i].len);
		  $stop;
	       end
	  end
     end
`endif

endmodule // dec68k

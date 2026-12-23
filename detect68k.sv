/* D0 (FE68K.md "Timing: where to cut the front end"): the front end's
 * detect loop alone -- one instruction a cycle from fetch68k's block queue,
 * with nothing in the loop but what the next window needs:
 *
 *   the window and the opword ROM's answer (both registered)
 *     -> the length (the ROM's brief-format length; anything else stops)
 *     -> the end, the block it ends in, a predicted-taken block's target
 *     -> the next window (three lines of the queue, an 8-way shift)
 *     -> the next opword's ROM address (cmap68k's L1 LUT ROM, L2's address)
 *
 * The loop advances on its own length and a registered credit (out_room),
 * never on a take: the take is the next stages' (classify, take), from the
 * registered record this writes (out_*).
 *
 * Lengths the ROM does not give -- an indexed EA whose index word is
 * full-format (its base and outer displacements), or a reserved one --
 * stop the loop: a sizer sizes the instruction from a registered copy of
 * the window (gdec68k's rules) and the loop goes on with that length two
 * cycles later.  An opword whose flow its extension words select (inc) has
 * a length like any other: its route is the classify stage's business.
 *
 * The queue (q, qn) is fetch68k's, head first.  This keeps the head block
 * of the decode pc (r_hb) inside it, and reports the blocks it has left
 * behind (pop, registered): fetch drops them a cycle later, and the next
 * cycle's queue is shifted by them, so r_hb counts down by them.  A
 * restart or steer (rs_v) loads the decode pc with the head block 0.
 *
 * This is the timing prototype: synthesized alone (detect68k_syn.sv) to
 * check the loop fits the stage budget, the D-TLB's ~20 logic levels. */
`include "pla68k.vh"

module detect68k #(parameter BLK_W = 543, parameter SHADOW = 0) (input logic clk,
		 input logic 		  reset,
		 input logic [2:0] 	  qn,
		 input logic [4*BLK_W-1:0] q,
		 input logic 		  rs_v,
		 input logic [31:0] 	  rs_pc,
		 input logic 		  out_room,
		 output logic 		  out_v,
		 output logic [31:0] 	  out_pc,
		 output logic [4:0] 	  out_len,
		 output logic [175:0] 	  out_win,
		 output logic 		  out_slow,
		 output logic 		  out_rsvd,
		 output pla_map_t 	  out_map,
		 output logic [1:0] 	  out_hb,
		 output logic [1:0] 	  pop,
		 /* SHADOW (fe_cxx.sv, Verilator): one step from the real front
		  * end's state -- its window, decode pc, bytes and ROM answer,
		  * with its head block first in q -- and what the step made */
		 input logic [31:0] 	  sh_pc,
		 input logic [175:0] 	  sh_win,
		 input logic [4:0] 	  sh_n,
		 input 			  pla_map_t sh_map,
		 output logic [4:0] 	  dbg_len,
		 output logic 		  dbg_fast,
		 output logic 		  dbg_rsvd,
		 output logic 		  dbg_etk,
		 output logic [31:0] 	  dbg_npc,
		 output logic [175:0] 	  dbg_win,
		 output logic [4:0] 	  dbg_n);

   /* blk_t's fields, from its LSB */
   localparam O_LINE = 506, O_START = 474, O_FIN = 442, O_TARGET = 410, O_TAKEN = 377,
     O_FILLED = 374, O_W = 246;

   function automatic logic [7:0] blk_byte(input logic [BLK_W-1:0] b, input int i);
      blk_byte = b[O_W + 32 * (i / 4) + 24 - 8 * (i % 4) +: 8];
   endfunction
   function automatic logic [15:0] word_at(input logic [175:0] b, input logic [5:0] off);
      word_at = (off > 6'd20) ? 16'd0 : b[175 - 8 * off -: 16];
   endfunction
   function automatic logic [3:0] ext_more(input logic [15:0] w);
      logic [3:0] bd, od;
      begin
	 bd = (w[5:4] == 2'd2) ? 4'd2 : (w[5:4] == 2'd3) ? 4'd4 : 4'd0;
	 od = (w[1:0] == 2'd2) ? 4'd2 : (w[1:0] == 2'd3) ? 4'd4 : 4'd0;
	 ext_more = w[8] ? (bd + od) : 4'd0;
      end
   endfunction
   function automatic logic ext_rsvd(input logic [15:0] w);
      ext_rsvd = w[8] && ((w[5:4] == 2'd0) || w[3] || (w[2:0] == 3'b100) || (w[6] && w[2]));
   endfunction

   /* ---- the queue, as seen this cycle ---- */
   logic [BLK_W-1:0] t_b[4];
   logic [4:0] 	     t_fo[4];     /* each block's end, as an offset in its line (1..16) */
   logic 	     t_tk[4], t_fl[4];
   logic [31:0]      t_tgt[4];
   logic [127:0]     t_ln[4];     /* each block's line, big-endian */
   always_comb
     begin
	for(int i = 0; i < 4; i++)
	  begin
	     t_b[i] = q[BLK_W * i +: BLK_W];
	     t_fo[i] = 5'(t_b[i][O_FIN +: 32] - t_b[i][O_LINE +: 32]);
	     t_tk[i] = t_b[i][O_TAKEN];
	     t_fl[i] = t_b[i][O_FILLED] && (3'(i) < qn);
	     t_tgt[i] = t_b[i][O_TARGET +: 32];
	     for(int j = 0; j < 16; j++)
	       t_ln[i][127 - 8 * j -: 8] = blk_byte(t_b[i], j);
	  end
     end

   /* ---- the state ---- */
   logic 	r_v;
   logic [31:0] r_pc;
   logic [1:0] 	r_hb;         /* the decode pc's block, in this cycle's queue */
   logic [175:0] r_win;
   logic [4:0] 	r_n;          /* the window's bytes */
   logic 	r_stop, r_slen_v; /* the sizer: stopped last cycle; its length is in r_slen */
   logic [4:0] 	r_slen;
   logic 	r_srsvd;
   pla_map_t 	w_map;

   /* the opword ROM: read at the edge with the next window's opword, its
    * answer (w_map) lined up with r_win */
   logic [15:0] n_op;
   logic 	n_rd;
   cmap68k mrom(.clk(clk), .en(n_rd), .op(n_op), .q(w_map));

   /* the step's state: the loop's own, or (SHADOW) the real front end's */
   logic [31:0] t_cpc;
   logic [175:0] t_cwin;
   logic [4:0] 	t_cn;
   logic [1:0] 	t_chb;
   pla_map_t 	t_cmap;
   logic 	t_cslen_v;
   always_comb
     begin
	t_cpc = (SHADOW != 0) ? sh_pc : r_pc;
	t_cwin = (SHADOW != 0) ? sh_win : r_win;
	t_cn = (SHADOW != 0) ? sh_n : r_n;
	t_chb = (SHADOW != 0) ? 2'd0 : r_hb;
	t_cmap = (SHADOW != 0) ? sh_map : w_map;
	t_cslen_v = (SHADOW != 0) ? 1'b0 : r_slen_v;
     end

   /* ---- the length (the loop's only use of the instruction) ---- */
   logic [13:0] t_ild;
   logic [5:0] 	t_blen;
   logic 	t_mv, t_sx, t_dx, t_fast, t_adv, t_need_size;
   logic [15:0] t_sw, t_dw;
   logic [4:0] 	t_len;
   always_comb
     begin
	t_ild = t_cmap.ild;
	t_blen = {1'b0, t_ild[11:7]};
	t_mv = (t_cwin[175:174] == 2'b00) && (t_cwin[173:172] != 2'b00);
	t_sx = (t_ild[12] || (t_ild[6] && (t_blen >= 6'd6))) && ((t_cwin[165:163] == 3'd6) || (t_cwin[165:160] == 6'b111011));
	t_dx = t_ild[12] && t_mv && ((t_cwin[168:166] == 3'd6) || ({t_cwin[168:166], t_cwin[171:169]} == 6'b111011));
	/* brief index words leave the length the ROM's: only bit 8 matters here */
	t_sw = word_at(t_cwin, t_mv ? 6'd2 : (t_blen - 6'd2));
	t_dw = word_at(t_cwin, t_blen - 6'd2);
	t_need_size = (t_sx && t_sw[8]) || (t_dx && t_dw[8]);
	t_fast = (t_blen != 6'd0) && !t_need_size;
	if(SHADOW != 0)
	  begin
	     t_len = t_fast ? t_blen[4:0] : (s_rsvd ? s_blen[4:0] : s_len[4:0]);
	     t_adv = 1'b1;
	  end
	else
	  begin
	     t_len = t_cslen_v ? r_slen : t_blen[4:0];
	     t_adv = r_v && out_room && (t_cslen_v || (t_fast && !r_stop)) && (t_cn >= t_len);
	  end
     end

   /* ---- the sizer: off the loop, from the registered window ---- */
   logic [5:0] 	s_blen, s_soff, s_doff, s_len;
   logic [3:0] 	s_smore, s_dmore;
   logic [15:0] s_sw, s_dw;
   logic 	s_mv, s_sx, s_dx, s_rsvd, s_ok;
   logic [4:0] 	r_sn;         /* the registered window's bytes */
   logic [175:0] r_swin, t_swin;
   logic [13:0] r_sild, t_sild;
   always_comb
     begin
	/* (SHADOW: from the window this cycle) */
	t_swin = (SHADOW != 0) ? t_cwin : r_swin;
	t_sild = (SHADOW != 0) ? t_cmap.ild : r_sild;
	s_blen = {1'b0, t_sild[11:7]};
	s_mv = (t_swin[175:174] == 2'b00) && (t_swin[173:172] != 2'b00);
	s_sx = (t_sild[12] || (t_sild[6] && (s_blen >= 6'd6))) && ((t_swin[165:163] == 3'd6) || (t_swin[165:160] == 6'b111011));
	s_dx = t_sild[12] && s_mv && ((t_swin[168:166] == 3'd6) || ({t_swin[168:166], t_swin[171:169]} == 6'b111011));
	s_soff = s_mv ? 6'd2 : (s_blen - 6'd2);
	s_sw = word_at(t_swin, s_soff);
	s_smore = s_sx ? ext_more(s_sw) : 4'd0;
	s_doff = s_blen - 6'd2 + {2'd0, s_smore};
	s_dw = word_at(t_swin, s_doff);
	s_dmore = s_dx ? ext_more(s_dw) : 4'd0;
	s_len = s_blen + {2'd0, s_smore} + {2'd0, s_dmore};
	s_rsvd = (s_sx && ext_rsvd(s_sw)) || (s_dx && ext_rsvd(s_dw)) || (s_len > 6'd22);
	/* every word it read, and the instruction, are in the window */
	s_ok = ((s_doff + 6'd2) <= {1'b0, r_sn}) && (s_rsvd || (s_len <= {1'b0, r_sn}));
     end

   /* ---- the end: which block, a predicted-taken one's target ---- */
   logic [5:0] 	t_eoff;       /* the end, as an offset from the head block's line */
   logic [1:0] 	t_ej;         /* the block (from r_hb) the instruction ends in */
   logic [1:0] 	t_eb;
   logic 	t_etk;
   logic [31:0] n_pc;
   logic [2:0] 	n_hb;         /* (4: the block after the queue's four) */
   always_comb
     begin
	t_eoff = {2'd0, t_cpc[3:0]} + {1'b0, t_len};
	t_ej = 2'((t_eoff - 6'd1) >> 4);
	t_eb = t_chb + t_ej;
	/* ends at a predicted-taken block's end: the next is the next block, at its start */
	t_etk = t_tk[t_eb] && ((t_eoff - {t_ej, 4'd0}) == {1'b0, t_fo[t_eb]});
	n_pc = t_cpc;
	n_hb = {1'b0, t_chb};
	if(rs_v && (SHADOW == 0))
	  begin
	     n_pc = rs_pc;
	     n_hb = 3'd0;
	  end
	else if(t_adv)
	  begin
	     n_pc = t_etk ? t_tgt[t_eb] : (t_cpc + {27'd0, t_len});
	     n_hb = t_etk ? ({1'b0, t_eb} + 3'd1) : ({1'b0, t_chb} + 3'(t_eoff >> 4));
	  end
     end

   /* ---- the next window: three lines from the new head, an 8-way shift ---- */
   logic [383:0] t_cat, t_sh;
   logic [175:0] n_win;
   logic [5:0] 	t_n0, t_n1, t_n2, t_nn;
   logic [4:0] 	n_n;
   logic 	t_ok0, t_ok1, t_ok2;
   logic [2:0] 	t_h1, t_h2;
   logic 	t_f0, t_f1, t_f2;   /* the three are in the queue, and filled */
   always_comb
     begin
	t_h1 = n_hb + 3'd1;
	t_h2 = n_hb + 3'd2;
	t_f0 = !n_hb[2] && t_fl[n_hb[1:0]];
	t_f1 = !t_h1[2] && t_fl[t_h1[1:0]];
	t_f2 = !t_h2[2] && t_fl[t_h2[1:0]];
	t_cat = {t_ln[n_hb[1:0]], t_ln[t_h1[1:0]], t_ln[t_h2[1:0]]};
	t_sh = t_cat << (16 * n_pc[3:1]);
	n_win = t_sh[383 -: 176];
	/* (a restart's cycle still shows the old queue: no window) */
	t_ok0 = !n_pc[0] && t_f0 && !(rs_v && (SHADOW == 0));
	t_ok1 = t_ok0 && !t_tk[n_hb[1:0]] && (t_fo[n_hb[1:0]] == 5'd16) && t_f1;
	t_ok2 = t_ok1 && !t_tk[t_h1[1:0]] && (t_fo[t_h1[1:0]] == 5'd16) && t_f2;
	t_n0 = {1'b0, t_fo[n_hb[1:0]]} - {2'd0, n_pc[3:0]};
	t_n1 = {1'b0, t_fo[t_h1[1:0]]};
	t_n2 = {1'b0, t_fo[t_h2[1:0]]};
	t_nn = (t_ok0 ? t_n0 : 6'd0) + (t_ok1 ? t_n1 : 6'd0) + (t_ok2 ? t_n2 : 6'd0);
	n_n = (t_nn > 6'd22) ? 5'd22 : t_nn[4:0];
	n_op = n_win[175:160];
	n_op = (n_op == 16'h4e72) ? 16'h46fc : n_op;   /* STOP runs as MOVE #imm,SR */
	n_rd = 1'b1;
     end

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_v <= 1'b0;
	     r_pc <= 32'd0;
	     r_hb <= 2'd0;
	     r_n <= 5'd0;
	     r_stop <= 1'b0;
	     r_slen_v <= 1'b0;
	  end
	else
	  begin
	     /* fetch drops the blocks before the head (pop) at this edge:
	      * the next cycle's queue is shifted by them */
	     r_v <= rs_v || r_v;
	     r_pc <= n_pc;
	     r_hb <= rs_v ? 2'd0 : 2'(n_hb - {1'b0, r_hb});
	     r_win <= n_win;
	     r_n <= n_n;
	     /* stop: start the sizer on this window; go two cycles later */
	     r_stop <= !rs_v && !t_adv && r_v && !t_fast && !r_stop && !r_slen_v && (t_blen != 6'd0);
	     r_slen_v <= !rs_v && !t_adv && r_stop && s_ok;
	  end
	r_swin <= r_win;
	r_sn <= r_n;
	r_sild <= t_ild;
	r_slen <= s_rsvd ? s_blen[4:0] : s_len[4:0];   /* (reserved: classify makes it an exception) */
	r_srsvd <= s_rsvd;
     end

   /* the detected instruction, to the classify stage */
   always_ff@(posedge clk)
     begin
	out_v <= !reset && t_adv && !rs_v;
	out_pc <= r_pc;
	out_len <= t_len;
	out_win <= r_win;
	out_slow <= r_slen_v;
	out_rsvd <= r_slen_v && r_srsvd;
	out_map <= w_map;
	out_hb <= r_hb;
     end
   /* the blocks before the head: fetch drops them at this edge (a flop,
    * so fetch's step does not wait on the loop) */
   assign pop = rs_v ? 2'd0 : r_hb;

   assign dbg_len = t_len;
   assign dbg_fast = t_fast;
   assign dbg_rsvd = !t_fast && s_rsvd;
   assign dbg_etk = t_etk;
   assign dbg_npc = n_pc;
   assign dbg_win = n_win;
   assign dbg_n = n_n;

endmodule

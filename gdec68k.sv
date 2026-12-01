/* G2a (FE68K.md "G2"): the 68k front end's general decoder, its length,
 * route and branch class.  It decodes the instruction at the head of a byte
 * window of up to 22 bytes (the longest 68k instruction), whatever lines the
 * bytes came from: no predecode, nothing stored with the L1I.
 *
 * The length ROM (ild68k_rom, gen_ild68k from the model's predecode) gives
 * each opword's length with brief-format extension words, its route
 * (fe68k.cc PDR_*: 0 PLA, 1 long flow, 2 millicode, 3 out of the slice or an
 * exception) and class (PD_*), or "not known from the opword" (inc: the
 * opwords whose selection depends on their extension words), and whether it
 * has an indexed EA (mode 6, or 7 / 3) whose index word decode sizes (ix: a
 * millicode instruction's routine sizes its own).  This adds such an index
 * word's full-format words: a full-format word (bit 8) adds its base
 * displacement (BD SIZE, bits 5:4) and its outer displacement (I/IS, bits
 * 1:0); a reserved one is an out-of-slice stop.  An EA's words follow every
 * other extension word, so the index word is the last brief word -- a MOVE's
 * source's follows the opword (its source's words come first), and its
 * destination's comes after the source's, full-format words included.
 * Whether a full-format word makes a PLA flow a long one is the flow
 * expansion's business (out_full: the shadow check takes them as one).
 *
 * Timing: the window is registered and the ROM read at the same edge; the
 * answer (out_*) is combinational from those flops the next cycle.
 *
 *   out_known  the length, route and class are this decoder's: clear for an
 *              opword the ROM does not know, a reserved full-format word, or
 *              a window too short for the extension words or the length */
module gdec68k(input logic clk,
	       input logic 	   reset,
	       input logic 	   in_v,
	       input logic [175:0] in_b,    /* big-endian: the opword in [175:160] */
	       input logic [4:0]   in_n,    /* the window's valid bytes */
	       output logic 	   out_v,
	       output logic 	   out_known,
	       output logic 	   out_full,
	       output logic [4:0]  out_len,
	       output logic [1:0]  out_route,
	       output logic [3:0]  out_cls);

   logic 		   r_v;
   logic [175:0] 	   r_b;
   logic [4:0] 		   r_n;
   logic [12:0] 	   w_q;
   logic [15:0] 	   t_rop;

   always_comb
     begin
	t_rop = in_b[175:160];
	t_rop = (t_rop == 16'h4e72) ? 16'h46fc : t_rop;   /* STOP runs as MOVE #imm,SR (fe68k.cc stop_as_move_sr) */
     end
   ild68k_rom rom(.clk(clk), .en(in_v), .op(t_rop), .q(w_q));

   always_ff@(posedge clk)
     begin
	r_v <= !reset && in_v && (in_n != 5'd0);
	r_b <= in_b;
	r_n <= in_n;
     end

   /* the window's 16-bit word at byte offset off (0 past its end) */
   function automatic logic [15:0] word_at(input logic [175:0] b, input logic [5:0] off);
      word_at = (off > 6'd20) ? 16'd0 : b[175 - 8 * off -: 16];
   endfunction
   /* a full-format extension word's added bytes (base and outer
    * displacements), and whether it is reserved */
   function automatic logic [3:0] ext_more(input logic [15:0] w);
      logic [3:0] bd, od;
      begin
	 bd = (w[5:4] == 2'd2) ? 4'd2 : (w[5:4] == 2'd3) ? 4'd4 : 4'd0;
	 od = (w[1:0] == 2'd2) ? 4'd2 : (w[1:0] == 2'd3) ? 4'd4 : 4'd0;
	 ext_more = w[8] ? (bd + od) : 4'd0;
      end
   endfunction
   function automatic logic ext_rsvd(input logic [15:0] w);
      ext_rsvd = w[8] && ((w[5:4] == 2'd0) || w[3] || (w[2:0] == 3'b100) || (w[6] && w[2]));   /* (uisa Machine::full_disp_bytes) */
   endfunction

   logic [15:0] t_op, t_sw, t_dw;
   logic 	t_sx, t_dx, t_mv, t_inc, t_short, t_rsvd;
   logic [5:0] 	t_soff, t_doff, t_blen, t_len;
   logic [3:0] 	t_smore, t_dmore;

   always_comb
     begin
	t_op = r_b[175:160];
	t_op = (t_op == 16'h4e72) ? 16'h46fc : t_op;
	t_blen = {1'b0, w_q[11:7]};
	t_inc = w_q[6];
	t_mv = (t_op[15:14] == 2'b00) && (t_op[13:12] != 2'b00);
	t_sx = w_q[12] && ((t_op[5:3] == 3'd6) || (t_op[5:0] == 6'b111011));
	t_dx = w_q[12] && t_mv && ((t_op[8:6] == 3'd6) || ({t_op[8:6], t_op[11:9]} == 6'b111011));
	/* the source's index word, then the destination's */
	t_soff = t_mv ? 6'd2 : (t_blen - 6'd2);
	t_sw = word_at(r_b, t_soff);
	t_smore = t_sx ? ext_more(t_sw) : 4'd0;
	t_doff = t_blen - 6'd2 + {2'd0, t_smore};
	t_dw = word_at(r_b, t_doff);
	t_dmore = t_dx ? ext_more(t_dw) : 4'd0;
	t_len = t_blen + {2'd0, t_smore} + {2'd0, t_dmore};
	/* the bytes it needs: each index word, and the whole instruction */
	t_short = (t_sx && ({1'b0, r_n} < t_soff + 6'd2)) || (t_dx && ({1'b0, r_n} < t_doff + 6'd2)) ||
		  ({1'b0, r_n} < t_len);
	t_rsvd = (t_sx && ext_rsvd(t_sw)) || (t_dx && ext_rsvd(t_dw));
	out_known = !t_inc && (t_blen != 6'd0) && !t_short && (t_len <= 6'd22);
	out_full = (t_sx && t_sw[8]) || (t_dx && t_dw[8]);
	out_len = t_len[4:0];
	out_cls = t_rsvd ? 4'd0 : w_q[5:2];
	out_route = t_rsvd ? 2'd3 : w_q[1:0];
     end
   assign out_v = r_v;

endmodule

/* G2a (FE68K.md "G2"): the 68k front end's general decoder, its length,
 * route and branch class.  It decodes the instruction at the head of a byte
 * window of up to 22 bytes (the longest 68k instruction), whatever lines the
 * bytes came from: no predecode, nothing stored with the L1I.
 *
 * The length ROM (gen_ild68k from the model's predecode; since the merge, the
 * PLA map's ild field: one opword-indexed table, two levels, cmap68k) gives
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
 * expansion's business (out.full: the shadow check takes them as one).
 *
 * Timing: the window is registered and the ROM read at the same edge; the
 * answer (out) is combinational from those flops the next cycle.
 *
 *   out.pla    H1: the ROM's pla bit -- the instruction is a PLA record
 *              (fe68k.cc pla_shape, for every extension word gen_ild68k
 *              probes; an indexed EA's never is), when out.known
 *   out.xpla   T3 (FE68K.md "T"): an XSEL opword whose variant is a PLA
 *              record: its key (pla68k_xkey.vh, from the opword and the
 *              first extension word) has an entry in the XSEL key map
 *              (pla68k_xmap.hex, gen_cf: out.xmap {v, clen[19:16],
 *              len[15:13], base[12:0] (bit 12 0)}, read with the length ROM).  It is
 *              then known, a PLA record of route PLA and class 0, its
 *              length the ROM's (the variant leaves it as it is)
 *   t_fpla     T4: a PLA opword whose one indexed EA has a full-format word
 *              without memory indirection or a suppressed index (or a PC base
 *              suppressed), its last extension words (nothing after its
 *              displacement moves), at most 10 bytes: its record is the
 *              brief word's (pla68k_imm.vh: its d8 is the bd), so out.pla
 *   out.inc    N6b: not known only because the opword's flow depends on its
 *              extension words, the length otherwise settled: an XSEL
 *              opword low68k may resolve
 *   out.fixed  N8g: the length ROM gives the opword's length (inc or not:
 *              the word that selects an inc opword's flow leaves it as it
 *              is), even with the window short of it
 *              (an FPU immediate's length is by its format, in the command
 *              word: F23C's .D is 12 bytes, .W and .B 6, and 6 until the
 *              command word is here; .X and .P are a routine's)
 *   out.blen   N8k: the brief length (without full-format words'
 *              displacements)
 *   out.map    the opword's PLA map entry (pla68k_map.hex), read with the
 *              length ROM: a PLA record's template (H3), and (E1) a
 *              millicode opword whose routine the RTL enters itself
 *              (out.mce_v: kind 3, clen[3]) and the routine's byte address
 *              (out.mce: the word index in {len[0], base})
 *   out.known  the length, route and class are this decoder's: clear for an
 *              opword the ROM does not know, a reserved full-format word, or
 *              a window too short for the extension words or the length */
`include "gdec68k.vh"
`include "pla68k_xkey.vh"
`ifndef PLA_XMAP_HEX
 `define PLA_XMAP_HEX "pla68k_xmap.hex"
`endif

module gdec68k(input logic clk,
	       input logic 	   reset,
	       input logic 	   in_v,
	       input logic [175:0] in_b,    /* big-endian: the opword in [175:160] */
	       input logic [4:0]   in_n,    /* the window's valid bytes */
	       output 		   gd_t out);

   logic 		   r_v;
   logic [175:0] 	   r_b;
   logic [4:0] 		   r_n;
   logic [13:0] 	   w_q;
   logic [15:0] 	   t_rop;

   always_comb
     begin
	t_rop = in_b[175:160];
	t_rop = (t_rop == 16'h4e72) ? 16'h46fc : t_rop;   /* STOP runs as MOVE #imm,SR (fe68k.cc stop_as_move_sr) */
     end
   /* the opword's PLA map entry: its ild field is the length ROM's word
    * (gen_cf merges ild68k_map.hex in: one opword ROM) */
   pla_map_t 		   w_map;
   cmap68k mrom(.clk(clk), .en(in_v), .op(t_rop), .q(w_map));
   assign w_q = w_map.ild;

   /* T3: the XSEL key map, read at the same edge by the opword and the
    * window's first extension word */
   (* rom_style = "block" *) logic [20:0] xmap [0:2047];
   initial $readmemh(`PLA_XMAP_HEX, xmap);
   logic [11:0] t_xk;
   logic [20:0] r_xq;
   logic 	r_xkv;
   assign t_xk = pla_xkey(t_rop, in_b[159:144]);
   always_ff@(posedge clk)
     begin
	if(in_v)
	  begin
	     r_xq <= xmap[t_xk[10:0]];
	     r_xkv <= t_xk[11];
	  end
     end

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

   logic [15:0] t_op, t_sw, t_dw, t_cmd;
   logic 	t_fpimm;
   logic 	t_sx, t_dx, t_mv, t_inc, t_short, t_rsvd, t_full, t_xpla, t_fpla;
   logic [2:0] 	t_fm;
   logic [15:0] t_fw;
   logic [5:0] 	t_soff, t_doff, t_blen, t_len;
   logic [3:0] 	t_smore, t_dmore;

   always_comb
     begin
	t_op = r_b[175:160];
	out.map = w_map;
	out.mce_v = (w_map.kind == 3'd3) && w_map.clen[3];
	out.mce = {w_map.len[0], w_map.base, 2'b00};
	out.xmap = r_xq;
	out.v = r_v;
	t_op = (t_op == 16'h4e72) ? 16'h46fc : t_op;
	t_cmd = r_b[159:144];
	t_fpimm = (t_op == 16'hf23c) && ((r_n < 5'd4) || (t_cmd[15:13] == 3'd2));
	t_blen = (t_fpimm && ((r_n < 5'd4) || (t_cmd[12:10] == 3'd4) || (t_cmd[12:10] == 3'd6))) ? 6'd6 :
		 (t_fpimm && (t_cmd[12:10] == 3'd5)) ? 6'd12 : {1'b0, w_q[11:7]};
	t_inc = w_q[6];
	t_mv = (t_op[15:14] == 2'b00) && (t_op[13:12] != 2'b00);
	/* (W0: an opword whose flow its extension words select, inc -- MULL /
	 * DIVL, the bitfields, CHK2 / CMP2, MOVES, the FPU's -- has its one EA
	 * in op[5:0] after them, so an indexed one's index word is its last
	 * brief word too: the length ROM never marks them ix) */
	t_sx = (w_q[12] || (w_q[6] && (t_blen >= 6'd6))) && ((t_op[5:3] == 3'd6) || (t_op[5:0] == 6'b111011));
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
	t_full = (t_sx && t_sw[8]) || (t_dx && t_dw[8]);
	/* (T3: an XSEL variant that is a PLA record, brief words only) */
	t_xpla = r_xkv && r_xq[20] && (t_blen != 6'd0) && !t_short && (t_len <= 6'd22) && !t_rsvd && !t_full;
	out.xpla = t_xpla;
	/* (T4: a full-format word as a PLA record) */
	t_fw = t_sx ? t_sw : t_dw;
	t_fm = t_sx ? t_op[5:3] : t_op[8:6];
	t_fpla = w_q[13] && w_q[12] && !t_inc && (t_sx != t_dx) && t_fw[8] && !(t_fw[7] && (t_fm == 3'd7)) && !t_fw[6] && (t_fw[2:0] == 3'd0) &&
		 !t_rsvd && ((t_sx ? t_soff : t_doff) == t_blen - 6'd2) && (t_len <= 6'd10);
	out.known = (!t_inc && (t_blen != 6'd0) && !t_short && (t_len <= 6'd22)) || t_xpla;
	out.fixed = (t_blen != 6'd0) && (t_len <= 6'd22);
	out.blen = t_blen[4:0];
	out.full = t_full;
	out.len = t_len[4:0];
	out.cls = (t_rsvd || t_xpla) ? 4'd0 : w_q[5:2];
	out.route = t_rsvd ? 2'd3 : t_xpla ? 2'd0 : w_q[1:0];
	out.pla = (w_q[13] && !t_rsvd && !t_full) || t_xpla || t_fpla;
	out.inc = t_inc && (t_blen != 6'd0) && !t_short && (t_len <= 6'd22) && !t_rsvd && !t_xpla;
     end

endmodule

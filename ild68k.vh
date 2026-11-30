/* F5a (FE68K.md "F5"): the 68k instruction length decoder.  Its ROM
 * (ild68k_map.hex: gen_ild68k from the model's own predecode, each opword at
 * a line's start with brief-format extension words) gives each opword's
 * predecode; ild68k_pd adds what depends on the line's bytes.  The parcel's
 * predecode (fe68k.cc pd_t):
 *   len    the length in bytes, if inc is clear
 *   inc    not resolved here: the instruction runs past the line, an
 *          indexed EA's extension word is full format (or past the line),
 *          a millicode instruction has an indexed EA, the opword is unmapped
 *   cls    the branch class (fe68k.cc PD_*), from the opword
 *   route  where decode sends it (PDR_*: 0 PLA, 1 long flow, 2 millicode,
 *          3 out of the slice or an exception)
 * The model's predecode_one is the reference: decode checks every decision
 * it takes from predecode against the full decode, so a parcel this marks
 * incomplete only costs decode a cycle; a length it claims must be right
 * (the model checks every parcel, FE68K.md F5a). */
`ifndef __ild68k_vh__
`define __ild68k_vh__


/* the predecode of the instruction at parcel k of line b (b[127:120] the
 * line's first byte), its (STOP-as-MOVE-to-SR) opword's ROM entry q: the
 * ROM's, with what it cannot know -- an indexed EA's full-format extension
 * word, an instruction past the line's end -- made incomplete */
function automatic logic [11:0] ild68k_pd(input logic [127:0] b, input logic [2:0] k, input logic [11:0] q);
   logic [15:0] op, w;
   logic [4:0]  len;
   logic 	inc, sx, dx, mv;
   logic [4:0]  off;   /* a byte offset in the line */
   begin
      op = b[127 - 16 * k -: 16];
      op = (op == 16'h4e72) ? 16'h46fc : op;   /* STOP runs as MOVE #imm,SR (fe68k.cc stop_as_move_sr) */
      len = q[11:7];
      inc = q[6];
      /* an indexed EA (mode 6, or 7 / 3): its brief extension word is the
       * EA's last word, and the EA's words follow every other extension word
       * (a MOVE's destination's follow its source's); bit 8 set is the full
       * format, whose length the ROM does not have */
      sx = (op[5:3] == 3'd6) || (op[5:0] == 6'b111011);
      mv = (op[15:14] == 2'b00) && (op[13:12] != 2'b00);
      dx = mv && ((op[8:6] == 3'd6) || ({op[8:6], op[11:9]} == 6'b111011));
      /* the source's index word: a MOVE's follows the opword (its source's
       * words come first), any other's is the last word */
      if(sx)
	begin
	   off = mv ? ({1'b0, k, 1'b0} + 5'd2) : ({1'b0, k, 1'b0} + len - 5'd2);
	   if(off > 5'd14)
	     begin
		inc = 1'b1;
	     end
	   else
	     begin
		w = b[127 - 8 * off -: 16];
		inc = inc | w[8];
	     end
	end
      /* a MOVE's destination's: the last word */
      if(dx)
	begin
	   off = {1'b0, k, 1'b0} + len - 5'd2;
	   if(off > 5'd14)
	     begin
		inc = 1'b1;
	     end
	   else
	     begin
		w = b[127 - 8 * off -: 16];
		inc = inc | w[8];
	     end
	end
      if(({1'b0, k, 1'b0} + len > 5'd16) || (len == 5'd0))
	begin
	   inc = 1'b1;
	end
      ild68k_pd = {len, inc, q[5:0]};
   end
endfunction
`endif

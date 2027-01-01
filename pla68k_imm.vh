`ifndef __pla68k_imm_vh__
`define __pla68k_imm_vh__

/* The immediate of a PLA uop from the instruction's extension words: the
 * C++ model's Machine::imm (the uisa tree's model/uisa_machine.cc), for an
 * instruction whose extension words are where the brief format puts them (a
 * full-format index word only as its last ones, T4: nothing after it moves;
 * its d8 kinds are then its base displacement: the index's row adds none).
 *
 *   ik    the immediate kind (gen_model.py IK): bits 5:0 the kind, bit 7
 *         negates, bit 6 adds the bitfield byte offset (T3: an XSEL
 *         variant's rows only; gen_pla68k.py checks the opwords' have none)
 *   ioff  the extension word's offset from the instruction address
 *   c     the row's constant (pla_uop_t imm), added to any run-time value
 *   w     the instruction's words at offsets 2, 4, 6, 8: w[15:0] at 2
 *
 * One 16-bit word is picked by ioff, and the word after it for the 32-bit
 * kinds; then a sign or zero extension, the kind's add (2 for a branch, ioff
 * for PC-relative), the negate and the constant. */
function automatic logic [31:0] pla_resolve(input logic [7:0] ik, input logic [2:0] ioff, input logic [31:0] c,
					    input logic [15:0] op, input logic [63:0] w);
   logic [79:0] words;
   logic [15:0] h, l;
   logic [2:0] hi, li;
   logic [31:0] s16, s8, l32, v, xbd;
   logic [95:0] xwords;
   logic [2:0] mi;
   logic [15:0] m;
   begin
      words = {w, op};
      xwords = {16'd0, words};
      hi = {1'b0, ioff[2:1]};
      li = hi + 3'd1;
      h = words[16 * hi +: 16];
      l = words[16 * li +: 16];
      s16 = {{16{h[15]}}, h};
      s8 = {{24{h[7]}}, h[7:0]};
      l32 = {h, l};
      /* (T4: a full word's base displacement: BD SIZE, its bits 5:4) */
      mi = hi + 3'd2;
      m = xwords[16 * mi +: 16];
      xbd = (h[5:4] == 2'd3) ? {l, m} : (h[5:4] == 2'd2) ? {{16{l[15]}}, l} : 32'd0;
      case(ik[5:0])
	6'd1, 6'd3, 6'd6: v = s16;                 /* d16, abs.W, imm.W */
	6'd2: v = h[8] ? xbd : s8;                 /* d8 */
	6'd4, 6'd7: v = l32;                       /* abs.L, imm.L */
	6'd5: v = {24'd0, h[7:0]};                 /* imm.B */
	6'd8: v = s16 + 32'd2;                     /* br.W: from the pc */
	6'd9: v = l32 + 32'd2;                     /* br.L */
	6'd10: v = s16 + {29'd0, ioff};            /* (d16,PC): from the pc */
	6'd11: v = (h[8] ? xbd : s8) + {29'd0, ioff};   /* (d8,PC,Xn) */
	/* T3: the bitfield kinds, an XSEL variant's (low68k_fn.vh resolve_at;
	 * BF_PACK(off, wid) = off | wid << 5) */
	6'd12: v = {30'd0, h[10:9]};                                             /* bfb */
	6'd13, 6'd14, 6'd15, 6'd16:                                              /* bfm1-4 */
	  v = {22'd0, h[4:0], 5'(6'd32 - {ik[2:0] - 3'd4, 3'd0} + {3'd0, h[8:6]})};
	6'd17: v = {22'd0, h[4:0], h[10:6]};                                    /* bfr */
	6'd18: v = {22'd0, h[4:0], 5'(6'd32 - ((h[4:0] == 5'd0) ? 6'd32 : {1'b0, h[4:0]}))};   /* bfi */
	default: v = 32'd0;
      endcase
      if(ik[7])
	begin
	   v = 32'd0 - v;
	end
      v = (ik[5:0] == 6'd0) ? c : v + c;
      /* (T3: a bitfield's byte offset, ik bit 6, from the first extension
       * word: low68k.sv's) */
      if(ik[6] && (ik[5:0] != 6'd0))
	v = v + {30'd0, w[10:9]};
      pla_resolve = v;
   end
endfunction

`endif

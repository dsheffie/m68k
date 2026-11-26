`ifndef __pla68k_imm_vh__
`define __pla68k_imm_vh__

/* The immediate of a PLA uop from the instruction's extension words: the
 * C++ model's Machine::imm (the uisa tree's model/uisa_machine.cc), for a
 * brief-format instruction (no full-format index word: those stay with the
 * C++ model, as their extension words move).
 *
 *   ik    the immediate kind (gen_model.py IK): bits 5:0 the kind, bit 7
 *         negates (bit 6, the bitfield byte offset, is in no PLA row:
 *         gen_pla68k.py checks)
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
   logic [31:0] s16, s8, l32, v;
   begin
      words = {w, op};
      hi = {1'b0, ioff[2:1]};
      li = hi + 3'd1;
      h = words[16 * hi +: 16];
      l = words[16 * li +: 16];
      s16 = {{16{h[15]}}, h};
      s8 = {{24{h[7]}}, h[7:0]};
      l32 = {h, l};
      case(ik[5:0])
	6'd1, 6'd3, 6'd6: v = s16;                 /* d16, abs.W, imm.W */
	6'd2: v = s8;                              /* d8 */
	6'd4, 6'd7: v = l32;                       /* abs.L, imm.L */
	6'd5: v = {24'd0, h[7:0]};                 /* imm.B */
	6'd8: v = s16 + 32'd2;                     /* br.W: from the pc */
	6'd9: v = l32 + 32'd2;                     /* br.L */
	6'd10: v = s16 + {29'd0, ioff};            /* (d16,PC): from the pc */
	6'd11: v = s8 + {29'd0, ioff};             /* (d8,PC,Xn) */
	default: v = 32'd0;
      endcase
      if(ik[7])
	begin
	   v = 32'd0 - v;
	end
      pla_resolve = (ik[5:0] == 6'd0) ? c : v + c;
   end
endfunction

`endif

`ifndef __pla68k_xkey_vh__
`define __pla68k_xkey_vh__

/* T3: the XSEL key of an opword and its first extension word -- {valid,
 * cls[3:0], ea[3:0], xv[2:0]} (gen_xpla68k.py xce): cls a bitfield's type
 * (opword bits 10:8), 8 MULx.L, 9 DIVx.L; ea the mode, or 7 + the register
 * for mode 7; xv the variant (low68k.sv t_xv: a bitfield with an immediate
 * offset and width by the bytes it touches, MULx.L bits 11:10, DIVx.L bits
 * 11:10 and Dr = Dq) */
function automatic logic [11:0] pla_xkey(input logic [15:0] op, input logic [15:0] e);
   logic [3:0] cls, ea;
   logic [2:0] xv;
   logic ok;
   logic [4:0] bo, bw;
   logic [5:0] bn;
   begin
      bo = e[10:6];
      bw = e[4:0];
      bn = (6'({3'd0, bo[2:0]}) + ((bw == 5'd0) ? 6'd32 : 6'(bw)) + 6'd7) >> 3;
      cls = 4'd0;
      xv = 3'd0;
      ok = 1'b0;
      if((op[15:11] == 5'b11101) && (op[7:6] == 2'b11) && !e[11] && !e[5])
	begin
	   cls = {1'b0, op[10:8]};
	   if(op[5:3] == 3'd0)
	     begin
		xv = ((bo == 5'd0) && (bw == 5'd0)) ? 3'd4 : 3'd0;
		ok = 1'b1;
	     end
	   else
	     begin
		xv = ((bw == 5'd0) && (bo[2:0] == 3'd0)) ? 3'd4 : 3'(bn - 6'd1);
		ok = ((bw == 5'd0) && (bo[2:0] == 3'd0)) || (bn <= 6'd4);
	     end
	end
      else if((op & 16'hffc0) == 16'h4c00)
	begin
	   cls = 4'd8;
	   xv = {1'b0, e[11:10]};
	   ok = 1'b1;
	end
      else if((op & 16'hffc0) == 16'h4c40)
	begin
	   cls = 4'd9;
	   xv = {e[14:12] == e[2:0], e[11:10]};
	   ok = 1'b1;
	end
      ea = (op[5:3] != 3'd7) ? {1'b0, op[5:3]} : (4'd7 + {1'b0, op[2:0]});
      ok = ok && !((op[5:3] == 3'd7) && (op[2:0] > 3'd4));
      pla_xkey = {ok, cls, ea, xv};
   end
endfunction

`endif

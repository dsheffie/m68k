/* The uisa single-cycle integer ops (U_ALU, uop.vh): one result from the
 * operation, rs1, operand 2 (rs2 or the immediate), the immediate on its own
 * and the pc.  The semantics are spec/uisa.yaml's (uisa_sem.inc in the ISS);
 * the 68k bitfield ops follow uisa.h's BF_* helpers: a field descriptor packs
 * the offset (counted from the MSB, wrapping) in [4:0] and the width in [9:5]
 * (0 means 32). */
module uisa_alu(op, a, b, imm, pc, y);
   import uisa_pkg::*;
   input uisa_op_t op;
   input logic [31:0] a;    /* rs1 */
   input logic [31:0] b;    /* operand 2: rs2, the immediate, or bfinsi's old rd */
   input logic [31:0] imm;  /* the immediate */
   input logic [31:0] pc;
   output logic [31:0] y;

   function automatic logic [31:0] rol32(input logic [31:0] x, input logic [4:0] k);
      logic [63:0] t;
      begin
	 t = {x, x} << k;
	 rol32 = t[63:32];
      end
   endfunction // rol32

   function automatic logic [31:0] ror32(input logic [31:0] x, input logic [4:0] k);
      logic [63:0] t;
      begin
	 t = {x, x} >> k;
	 ror32 = t[31:0];
      end
   endfunction // ror32

   function automatic logic [5:0] clz32(input logic [31:0] x);
      logic [5:0] n;
      logic 	  done;
      begin
	 n = 6'd32;
	 done = 1'b0;
	 for(integer i = 31; i >= 0; i = i - 1)
	   begin
	      if(!done && x[i])
		begin
		   n = 6'(31 - i);
		   done = 1'b1;
		end
	   end
	 clz32 = n;
      end
   endfunction // clz32

   function automatic logic [5:0] ctz32(input logic [31:0] x);
      logic [5:0] n;
      logic 	  done;
      begin
	 n = 6'd32;
	 done = 1'b0;
	 for(integer i = 0; i < 32; i = i + 1)
	   begin
	      if(!done && x[i])
		begin
		   n = 6'(i);
		   done = 1'b1;
		end
	   end
	 ctz32 = n;
      end
   endfunction // ctz32

   function automatic logic [5:0] cpop32(input logic [31:0] x);
      logic [5:0] n;
      begin
	 n = 6'd0;
	 for(integer i = 0; i < 32; i = i + 1)
	   begin
	      n = n + {5'd0, x[i]};
	   end
	 cpop32 = n;
      end
   endfunction // cpop32

   /* the field descriptor: offset, and width 1..32 */
   wire [4:0] w_bf_off = (op == UISA_BFEXTU || op == UISA_BFEXTS || op == UISA_BFFFO || op == UISA_BFMASK) ?
			 b[4:0] : imm[4:0];
   wire [4:0] w_bf_w5 = (op == UISA_BFEXTU || op == UISA_BFEXTS || op == UISA_BFFFO || op == UISA_BFMASK) ?
			b[9:5] : imm[9:5];
   wire [5:0] w_bf_wid = (w_bf_w5 == 5'd0) ? 6'd32 : {1'b0, w_bf_w5};
   /* the field's mask at the top of the word: width w ones from bit 31 */
   wire [31:0] w_bf_top = 32'hffffffff << (6'd32 - w_bf_wid);
   /* the field rotated to the top, then extracted */
   wire [31:0] w_bf_rot = rol32(a, w_bf_off);
   wire [31:0] w_bf_extu = (w_bf_wid == 6'd32) ? w_bf_rot : (w_bf_rot >> (6'd32 - w_bf_wid));
   wire [31:0] w_bf_exts = (w_bf_wid == 6'd32) ? w_bf_rot : 32'($signed(w_bf_rot) >>> (6'd32 - w_bf_wid));
   wire [31:0] w_bf_mask = ror32(w_bf_top, w_bf_off);
   /* bfinsi: rs1's low w bits into the field of the old rd (operand 2) */
   wire [31:0] w_bf_field = (w_bf_wid == 6'd32) ? a : ((a << (6'd32 - w_bf_wid)) & w_bf_top);
   wire [31:0] w_bf_ins = (b & ~w_bf_mask) | ror32(w_bf_field, w_bf_off);
   /* bfffo: the offset of the field's first set bit, or offset + width */
   wire [5:0]  w_bf_clz = clz32(w_bf_extu);
   wire [31:0] w_bf_ffo = (w_bf_extu == 32'd0) ? (32'(w_bf_off) + 32'(w_bf_wid)) :
		(32'(w_bf_off) + 32'(w_bf_clz) - (32'd32 - 32'(w_bf_wid)));

   /* the .w forms' second operand: its low word, sign-extended */
   wire [31:0] w_bw = {{16{b[15]}}, b[15:0]};

   always_comb
     begin
	case(op)
	  UISA_ADD, UISA_ADDI: y = a + b;
	  UISA_SUB: y = a - b;
	  UISA_AND, UISA_ANDI: y = a & b;
	  UISA_OR, UISA_ORI: y = a | b;
	  UISA_XOR, UISA_XORI: y = a ^ b;
	  UISA_ANDN: y = a & ~b;
	  UISA_ORN: y = a | ~b;
	  UISA_SLL, UISA_SLLI: y = a << b[4:0];
	  UISA_SRL, UISA_SRLI: y = a >> b[4:0];
	  UISA_SRA, UISA_SRAI: y = 32'($signed(a) >>> b[4:0]);
	  UISA_ROL: y = rol32(a, b[4:0]);
	  UISA_ROR, UISA_RORI: y = ror32(a, b[4:0]);
	  UISA_SLT, UISA_SLTI: y = {31'd0, $signed(a) < $signed(b)};
	  UISA_SLTU, UISA_SLTIU: y = {31'd0, a < b};
	  UISA_MIN: y = ($signed(a) < $signed(b)) ? a : b;
	  UISA_MAX: y = ($signed(a) > $signed(b)) ? a : b;
	  UISA_MINU: y = (a < b) ? a : b;
	  UISA_MAXU: y = (a > b) ? a : b;
	  UISA_CLZ: y = 32'(clz32(a));
	  UISA_CTZ: y = 32'(ctz32(a));
	  UISA_CPOP: y = 32'(cpop32(a));
	  UISA_REV8: y = {a[7:0], a[15:8], a[23:16], a[31:24]};
	  UISA_SEXT8: y = {{24{a[7]}}, a[7:0]};
	  UISA_SEXT16: y = {{16{a[15]}}, a[15:0]};
	  UISA_ZEXT8: y = {24'd0, a[7:0]};
	  UISA_ZEXT16: y = {16'd0, a[15:0]};
	  UISA_CZEQZ: y = (b == 32'd0) ? 32'd0 : a;
	  UISA_CZNEZ: y = (b != 32'd0) ? 32'd0 : a;
	  UISA_MRG8: y = {a[31:8], b[7:0]};
	  UISA_MRG16: y = {a[31:16], b[15:0]};
	  UISA_SH1ADD: y = a + (b << 1);
	  UISA_SH2ADD: y = a + (b << 2);
	  UISA_SH3ADD: y = a + (b << 3);
	  UISA_ADD_W: y = a + w_bw;
	  UISA_SUB_W: y = a - w_bw;
	  UISA_SH1ADD_W: y = a + (w_bw << 1);
	  UISA_SH2ADD_W: y = a + (w_bw << 2);
	  UISA_SH3ADD_W: y = a + (w_bw << 3);
	  UISA_BFMASK: y = w_bf_mask;
	  UISA_BFEXTU, UISA_BFEXTUI: y = w_bf_extu;
	  UISA_BFEXTS, UISA_BFEXTSI: y = w_bf_exts;
	  UISA_BFFFO: y = w_bf_ffo;
	  UISA_BFINSI: y = w_bf_ins;
	  UISA_LUI: y = imm << 12;
	  UISA_AUIPC: y = pc + (imm << 12);
	  default: y = 32'd0;
	endcase // case (op)
     end // always_comb

endmodule // uisa_alu

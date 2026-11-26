`include "pla68k.vh"
`include "pla68k_imm.vh"

/* tb_pla68k: the generated PLA (pla68k_map, pla68k_rows, pla_sub) for
 * tb_pla68k.cc's exhaustive check against the C++ model's flow table.  Two
 * registered stages, as a front end would use them: the map read, then the
 * two lanes' row reads at base + step and base + step + 1. */
module tb_pla68k(input logic clk,
		 input logic [15:0] op,
		 input logic [2:0]  step,
		 input logic [63:0] w,      /* the words at offsets 2, 4, 6, 8 */
		 output logic [2:0] kind, output logic [2:0] len, output logic [3:0] ilen,
		 output logic idx0, output logic [9:0] op0, output logic [5:0] rd0, output logic [5:0] rs1_0,
		 output logic [5:0] rs2_0, output logic [7:0] ik0, output logic [2:0] ioff0, output logic [31:0] imm0,
		 output logic idx1, output logic [9:0] op1, output logic [5:0] rd1, output logic [5:0] rs1_1,
		 output logic [5:0] rs2_1, output logic [7:0] ik1, output logic [2:0] ioff1, output logic [31:0] imm1,
		 output logic [31:0] res0, output logic [31:0] res1);
   pla_map_t w_m;
   pla_row_t w_r0, w_r1;
   logic [15:0] r_op1, r_op2;
   logic [2:0] r_step1;
   logic [63:0] r_w1, r_w2;
   pla_map_t r_m2;
   pla68k_map map(.clk(clk), .en(1'b1), .op(op), .q(w_m));
   pla68k_rows rows(.clk(clk), .en(1'b1), .a0(w_m.base + PLA_ROW_A'(r_step1)), .a1(w_m.base + PLA_ROW_A'(r_step1) + 1'b1),
		    .q0(w_r0), .q1(w_r1));
   always_ff@(posedge clk)
     begin
	r_op1 <= op;
	r_step1 <= step;
	r_op2 <= r_op1;
	r_w1 <= w;
	r_w2 <= r_w1;
	r_m2 <= w_m;
     end
   pla_uop_t u0, u1;
   always_comb
     begin
	u0 = pla_sub(w_r0, r_op2);
	u1 = pla_sub(w_r1, r_op2);
     end
   assign kind = r_m2.kind;
   assign len = r_m2.len;
   assign ilen = r_m2.ilen;
   assign {idx0, op0, rd0, rs1_0, rs2_0, ik0, ioff0, imm0} = u0;
   assign {idx1, op1, rd1, rs1_1, rs2_1, ik1, ioff1, imm1} = u1;
   /* the immediates resolved from the extension words (pla68k_imm.vh) */
   assign res0 = pla_resolve(u0.ik, u0.ioff, u0.imm, r_op2, r_w2);
   assign res1 = pla_resolve(u1.ik, u1.ioff, u1.imm, r_op2, r_w2);
endmodule

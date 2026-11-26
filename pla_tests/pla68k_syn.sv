`include "pla68k.vh"
`include "pla68k_imm.vh"

/* pla68k_syn: the generated PLA alone, for an out-of-context synthesis
 * (docs/FE68K_RTL.md "Area tracking"): the opword register, the map read,
 * the two lanes' row reads at base + step / base + step + 1, the
 * substitution, the immediates resolved from the extension words
 * (pla68k_imm.vh), and the two lanes' uops registered. */
module pla68k_syn #(parameter MAP_STYLE = "block", parameter ROW_STYLE = "block")
  (input logic clk, input logic [15:0] op, input logic [2:0] step, input logic en, input logic [63:0] w,
   output pla_map_t m, output pla_uop_t u0, output pla_uop_t u1);
   pla_map_t w_m;
   pla_row_t w_r0, w_r1;
   logic [15:0] r_op, r_op1, r_op2;
   logic [2:0] r_step, r_step1;
   pla_map_t r_m2, r_m3;
   pla_uop_t r_u0, r_u1;
   pla_uop_t t_u0, t_u1;
   logic [63:0] r_w, r_w1, r_w2;
   always_comb
     begin
	t_u0 = pla_sub(w_r0, r_op2);
	t_u1 = pla_sub(w_r1, r_op2);
	t_u0.imm = pla_resolve(t_u0.ik, t_u0.ioff, t_u0.imm, r_op2, r_w2);
	t_u1.imm = pla_resolve(t_u1.ik, t_u1.ioff, t_u1.imm, r_op2, r_w2);
     end
   pla68k_map #(.ROM_STYLE(MAP_STYLE)) map(.clk(clk), .en(en), .op(r_op), .q(w_m));
   pla68k_rows #(.ROM_STYLE(ROW_STYLE)) rows(.clk(clk), .en(en), .a0(w_m.base + PLA_ROW_A'(r_step1)),
					      .a1(w_m.base + PLA_ROW_A'(r_step1) + 1'b1), .q0(w_r0), .q1(w_r1));
   always_ff@(posedge clk)
     begin
	r_op <= op;
	r_step <= step;
	r_op1 <= r_op;
	r_step1 <= r_step;
	r_op2 <= r_op1;
	r_m2 <= w_m;
	r_m3 <= r_m2;
	r_w <= w;
	r_w1 <= r_w;
	r_w2 <= r_w1;
	r_u0 <= t_u0;
	r_u1 <= t_u1;
     end
   assign m = r_m3;
   assign u0 = r_u0;
   assign u1 = r_u1;
endmodule

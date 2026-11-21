// FP1 unit test: the FP datapath units the uisa FP ops use (fpu_add,
// fpu_mul, fpu_f2f, uni_divider's FP side), driven op by op from
// tb_fpu.cc, which checks results and IEEE flags against the host's double
// arithmetic (an AArch64 host: q800sim's).
`include "uop.vh"
module tb_fpu(input logic clk,
	      input logic reset,
	      input logic [3:0] op,       // 0 add 1 sub 2 mul 3 div 4 sqrt 5 cvt.s.d 6 cvt.d.s
	      input logic fmt,            // 1 double, 0 single
	      input logic [1:0] rm,       // the units' encoding: 0 RN 1 RZ 2 RP 3 RM
	      input logic start,
	      input logic [63:0] a,
	      input logic [63:0] b,
	      output logic [63:0] y_add, output logic [4:0] f_add,
	      output logic [63:0] y_mul, output logic [4:0] f_mul,
	      output logic [63:0] y_cvt, output logic [4:0] f_cvt,
	      output logic [63:0] y_div, output logic [4:0] f_div,
	      output logic div_done, output logic div_ready);
   wire d_add, d_mul, d_cvt, d_div;
   fpu_add sadd(.clk(clk), .sub(op == 4'd1), .a(a), .b(b), .en(1'b1), .rm(rm), .ns(1'b0), .fmt(fmt),
		.y(y_add), .denorm(d_add), .fflags(f_add));
   fpu_mul smul(.clk(clk), .a(a), .b(b), .en(1'b1), .rm(rm), .ns(1'b0), .fmt(fmt),
		.y(y_mul), .denorm(d_mul), .fflags(f_mul));
   fpu_f2f f2f(.in(a), .to_double(op == 4'd6), .rm(rm), .ns(1'b0), .out(y_cvt), .denorm(d_cvt), .fflags(f_cvt));
   opcode_t dop;
   always_comb dop = (op == 4'd4) ? (fmt ? DP_SQRT : SP_SQRT) : (fmt ? DP_DIV : SP_DIV);
   wire [127:0] w_y;
   wire [`LG_ROB_ENTRIES-1:0] w_rob, w_frob;
   wire [`LG_HILO_PRF_ENTRIES-1:0] w_hilo;
   wire [`LG_PRF_ENTRIES-1:0] w_fdst;
   wire w_ready, w_complete;
   uni_divider div(.clk(clk), .reset(reset), .flush(1'b0), .wb_slot_used(1'b0),
		   .srcA('0), .srcB('0), .is_32b(1'b0), .rob_ptr_in('0), .hilo_prf_ptr_in('0),
		   .is_signed_div(1'b0), .start_div(1'b0), .y(w_y), .rob_ptr_out(w_rob),
		   .hilo_prf_ptr_out(w_hilo), .ready(w_ready), .complete(w_complete),
		   .fp_opcode(dop), .fp_start(start & ((op == 4'd3) | (op == 4'd4))),
		   .fp_src_a(a), .fp_src_b(b), .fp_rm(rm), .fp_ns(1'b0),
		   .fp_rob_ptr_in('0), .fp_dst_ptr_in('0), .fp_wb_slot_used(1'b0),
		   .fp_ready(div_ready), .fp_complete(div_done), .fp_y(y_div), .fp_fflags(f_div),
		   .fp_denorm(d_div), .fp_rob_ptr_out(w_frob), .fp_dst_ptr_out(w_fdst));
endmodule

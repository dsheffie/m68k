/* Unit test of the generated guest-op semantics (uisa_gop.sv, tools/gen_sv.py in
 * the uisa tree) against uisa.h's gop_eval: tb_gop.cc drives the inputs. */
module tb_gop(input logic [5:0] fn,
	      input logic [1:0]  sz,
	      input logic [31:0] a,
	      input logic [31:0] b,
	      input logic [4:0]  fl,       /* {X, N, Z, V, C} */
	      input logic [3:0]  cond,
	      input logic 	 flags_on,
	      output logic [31:0] r,
	      output logic [31:0] t,
	      output logic [4:0]  flo,
	      output logic 	  rd_nzvc,
	      output logic 	  rd_x,
	      output logic 	  gcond);
   import uisa_gop_pkg::*;
   uisa_gop_out_t o;
   always_comb
     begin
	o = uisa_gop_eval(fn, sz, a, b, fl[4], fl[3], fl[2], fl[1], fl[0]);
	r = o.r;
	t = o.T;
	flo = {o.X, o.N, o.Z, o.V, o.C};
	rd_nzvc = uisa_gop_reads_nzvc(fn, sz, flags_on);
	rd_x = uisa_gop_reads_x(fn, sz, flags_on);
	gcond = uisa_guest_cond(cond, fl[3], fl[2], fl[1], fl[0]);
     end
endmodule

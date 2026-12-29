/* fpu80_div with fpu80's rounder */
module tb_div80(input logic clk, input logic reset, input logic flush, input logic start, input logic [6:0] fn,
		input logic [79:0] a, input logic [79:0] b, input logic [1:0] rm, input logic [1:0] prec,
		output logic ready, output logic valid, output logic [79:0] y, output logic [3:0] cc, output logic [5:0] exc);
   logic done, as_is, sign;
   logic signed [17:0] e;
   logic [67:0] sig;
   logic [1:0] kind, p, r, m;
   logic [5:0] x;
   logic [2:0] r_v;
   fpu80_div d(.clk(clk), .reset(reset), .flush(flush), .start(start), .fn(fn), .a(a), .b(b), .rm(rm), .prec(prec), .ack(done),
	       .ready(ready), .done(done), .dv_as_is(as_is), .dv_sign(sign), .dv_exp(e), .dv_sig(sig), .dv_kind(kind),
	       .dv_exc(x), .dv_prec(p), .dv_range(r), .dv_rm(m));
   fpu80 f(.clk(clk), .fn(7'd0), .a('0), .b('0), .rm(2'd0), .prec(2'd0), .dv_valid(done), .dv_as_is(as_is),
	   .dv_sign(sign), .dv_exp(e), .dv_sig(sig), .dv_kind(kind), .dv_exc(x), .dv_prec(p), .dv_range(r), .dv_rm(m),
	   .y(y), .cc(cc), .exc(exc));
   always_ff @(posedge clk)
     begin
	r_v <= reset ? 3'd0 : {r_v[1:0], done};
     end
   assign valid = r_v[2];
endmodule // tb_div80

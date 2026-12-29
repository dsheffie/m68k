/* The FPU's divide and square root, two result bits a cycle on one restoring
 * recurrence. It gives fpu80.sv's rounder a result of 68 bits, the last one
 * sticky; that is where the precision and the exponent's range are applied.
 *
 *	lhs = {remainder, the next bit (divide) or two (root) of the operand}
 *	rhs = divisor (divide), {root so far, 01} (root)
 *	bit = lhs >= rhs;  remainder = bit ? lhs - rhs : lhs
 *
 * One op at a time: start while ready; done holds, with the dv_* outputs, until
 * ack. flush: the op is squashed; it is done at once, with a result nobody
 * reads (its ROB entry still has to complete). */
module fpu80_div(clk,
		 reset,
		 flush,
		 start,
		 fn,
		 a,
		 b,
		 rm,
		 prec,
		 ack,
		 ready,
		 done,
		 dv_as_is,
		 dv_sign,
		 dv_exp,
		 dv_sig,
		 dv_kind,
		 dv_exc,
		 dv_prec,
		 dv_range,
		 dv_rm
		 );
   input logic clk;
   input logic reset;
   input logic flush;
   input logic start;
   input logic [6:0] fn;	/* fdiv.r/.s/.d, fsqrt.r/.s/.d, fsgldiv */
   input logic [79:0] a;
   input logic [79:0] b;
   input logic [1:0]  rm;
   input logic [1:0]  prec;
   input logic 	      ack;
   output logic       ready;
   output logic       done;
   output logic       dv_as_is;
   output logic       dv_sign;
   output logic signed [17:0] dv_exp;
   output logic [67:0] dv_sig;
   output logic [1:0]  dv_kind;
   output logic [5:0]  dv_exc;
   output logic [1:0]  dv_prec;
   output logic [1:0]  dv_range;
   output logic [1:0]  dv_rm;

   localparam [6:0] FN_FSGLDIV = 7'd37;
   localparam [1:0] K_NUM = 2'd0, K_ZERO = 2'd1, K_INF = 2'd2, K_NAN = 2'd3;
   localparam signed [17:0] BIAS = 18'sd16383;
   localparam [5:0] LAST = 6'd33;	/* 34 cycles, 68 bits */

   typedef enum logic [1:0] {IDLE, SETUP, RUN, FINISH} state_t;
   state_t r_state, n_state;
   logic [5:0] r_cnt, n_cnt;

   /* the operands normalized */
   wire [6:0] w_lza, w_lzb;
   count_leading_zeros #(.LG_N(6)) lza(.in(a[63:0]), .y(w_lza));
   count_leading_zeros #(.LG_N(6)) lzb(.in(b[63:0]), .y(w_lzb));
   wire w_sqrt = (fn[6:2] == 5'd4);
   wire w_sgl = (fn == FN_FSGLDIV);
   wire w_a_ones = (a[78:64] == 15'h7fff);
   wire w_b_ones = (b[78:64] == 15'h7fff);
   wire w_a_nan = w_a_ones & (a[62:0] != 63'd0);
   wire w_b_nan = w_b_ones & (b[62:0] != 63'd0) & ~w_sqrt;
   wire [63:0] w_na = a[63:0] << (w_a_ones ? 6'd0 : w_lza[5:0]);
   wire [63:0] w_nb = b[63:0] << (w_b_ones ? 6'd0 : w_lzb[5:0]);
   wire signed [17:0] w_xa = {3'd0, a[78:64]};
   wire signed [17:0] w_xb = {3'd0, b[78:64]};
   wire signed [17:0] w_za = {11'd0, w_lza};
   wire signed [17:0] w_zb = {11'd0, w_lzb};
   wire [1:0] w_user_prec = (prec == 2'd3) ? 2'd2 : prec;

   logic r_sqrt, r_sa, r_sb;
   logic r_a_zero, r_a_inf, r_a_nan, r_b_zero, r_b_inf, r_b_nan, r_snan;
   logic signed [17:0] r_ea, r_eb;
   logic [63:0] r_ma, r_mb;
   logic [1:0] r_prec, r_range, r_rm;
   always_ff @(posedge clk)
     begin
	if(start)
	  begin
	     r_sqrt <= w_sqrt;
	     r_sa <= a[79];
	     r_sb <= b[79];
	     r_ea <= w_xa - w_za;
	     r_eb <= w_xb - w_zb;
	     /* FSGLDIV: the operands to 24 bits (a NaN as it is) */
	     r_ma <= {w_na[63:40], ((w_sgl & ~w_a_ones) ? 40'd0 : w_na[39:0])};
	     r_mb <= {w_nb[63:40], ((w_sgl & ~w_b_ones) ? 40'd0 : w_nb[39:0])};
	     r_a_zero <= ~w_a_ones & (a[63:0] == 64'd0);
	     r_a_inf <= w_a_ones & (a[62:0] == 63'd0);
	     r_a_nan <= w_a_nan;
	     r_b_zero <= ~w_b_ones & (b[63:0] == 64'd0) & ~w_sqrt;
	     r_b_inf <= w_b_ones & (b[62:0] == 63'd0) & ~w_sqrt;
	     r_b_nan <= w_b_nan;
	     r_snan <= (w_a_nan & ~a[62]) | (w_b_nan & ~b[62]);
	     r_prec <= w_sgl ? 2'd1 : (fn[1:0] == 2'd0) ? w_user_prec : fn[1:0];
	     r_range <= w_sgl ? 2'd0 : (fn[1:0] == 2'd0) ? w_user_prec : fn[1:0];
	     r_rm <= rm;
	  end // if (start)
     end // always_ff

   /* the results that need no division */
   logic t_sp, t_ss;
   logic [1:0] t_sk;
   logic [63:0] t_sm;
   logic [5:0] t_sx;
   always_comb
     begin
	t_sp = 1'b1;
	t_ss = r_sqrt ? r_sa : (r_sa ^ r_sb);
	t_sk = K_NAN;
	t_sm = ~64'd0;
	t_sx = 6'd0;
	if(r_a_nan | r_b_nan)
	  begin
	     t_ss = r_a_nan ? r_sa : r_sb;
	     t_sm = r_a_nan ? {r_ma[63], 1'b1, r_ma[61:0]} : {r_mb[63], 1'b1, r_mb[61:0]};
	     t_sx[5] = r_snan;
	  end
	else if((r_sqrt & r_sa & ~r_a_zero) | (r_a_inf & r_b_inf) | (r_a_zero & r_b_zero))
	  begin
	     t_ss = 1'b0;
	     t_sx[4] = 1'b1;
	  end
	else if(r_a_inf | r_b_zero)
	  begin
	     t_sk = K_INF;
	     t_sm = 64'd0;
	     t_sx[1] = ~r_a_inf;
	  end
	else if(r_a_zero | r_b_inf)
	  begin
	     t_sk = K_ZERO;
	     t_sm = 64'd0;
	  end
	else
	  begin
	     t_sp = 1'b0;
	     t_sk = K_NUM;
	  end
     end // always_comb

   /* the exponents: a / b's, less one when a < b (the first bit says so); a
    * root's is half, the odd one in the operand */
   wire signed [17:0] w_ediv = r_ea - r_eb + BIAS;
   wire signed [17:0] w_k = r_ea - BIAS;
   wire signed [17:0] w_khalf = {w_k[17], w_k[17:1]};
   wire signed [17:0] w_eroot = w_khalf + BIAS;

   /* two steps of the recurrence */
   logic [69:0] r_rem;
   logic [63:0] r_src;
   logic [67:0] r_q;
   wire [69:0] w_lhs0 = r_sqrt ? {r_rem[67:0], r_src[63:62]} : {r_rem[68:0], r_src[63]};
   wire [69:0] w_rhs0 = r_sqrt ? {r_q[67:0], 2'b01} : {6'd0, r_mb};
   wire [70:0] w_dif0 = {1'b0, w_lhs0} - {1'b0, w_rhs0};
   wire w_bit0 = ~w_dif0[70];
   wire [69:0] w_rem0 = w_bit0 ? w_dif0[69:0] : w_lhs0;
   wire [69:0] w_lhs1 = r_sqrt ? {w_rem0[67:0], r_src[61:60]} : {w_rem0[68:0], r_src[62]};
   wire [69:0] w_rhs1 = r_sqrt ? {r_q[66:0], w_bit0, 2'b01} : {6'd0, r_mb};
   wire [70:0] w_dif1 = {1'b0, w_lhs1} - {1'b0, w_rhs1};
   wire w_bit1 = ~w_dif1[70];

   logic r_as_is, r_s;
   logic [1:0] r_kind;
   logic [5:0] r_exc;
   logic signed [17:0] r_e;
   always_ff @(posedge clk)
     begin
	if(r_state == SETUP)
	  begin
	     r_as_is <= t_sp;
	     r_s <= t_ss;
	     r_kind <= t_sk;
	     r_exc <= t_sx;
	     r_e <= t_sp ? ((t_sk == K_ZERO) ? 18'd0 : 18'h07fff) : r_sqrt ? w_eroot : w_ediv;
	     r_q <= t_sp ? {t_sm, 4'd0} : 68'd0;
	     /* the root's first pair is 01 or, doubled, 1x */
	     r_rem <= r_sqrt ? 70'd0 : {7'd0, r_ma[63:1]};
	     r_src <= r_sqrt ? (w_k[0] ? r_ma : {1'b0, r_ma[63:1]}) : {r_ma[0], 63'd0};
	  end
	else if(r_state == RUN)
	  begin
	     r_q <= {r_q[65:0], w_bit0, w_bit1};
	     r_rem <= w_bit1 ? w_dif1[69:0] : w_lhs1;
	     /* (an even root's last bit, shifted out by SETUP, comes 33 steps in) */
	     r_src <= r_sqrt ? {r_src[59:0], ((r_cnt == 6'd0) & ~w_k[0] & r_ma[0]), 3'd0} : {r_src[61:0], 2'd0};
	  end
     end // always_ff

   always_comb
     begin
	n_state = r_state;
	n_cnt = r_cnt;
	case(r_state)
	  IDLE:
	    begin
	       if(start)
		 begin
		    n_state = SETUP;
		 end
	    end
	  SETUP:
	    begin
	       n_cnt = 6'd0;
	       n_state = t_sp ? FINISH : RUN;
	    end
	  RUN:
	    begin
	       n_cnt = r_cnt + 6'd1;
	       if(r_cnt == LAST)
		 begin
		    n_state = FINISH;
		 end
	    end
	  default:
	    begin
	       if(ack)
		 begin
		    n_state = IDLE;
		 end
	    end
	endcase // case (r_state)
	if(flush & (start | (r_state == SETUP) | (r_state == RUN)))
	  begin
	     n_state = FINISH;
	  end
     end // always_comb
   always_ff @(posedge clk)
     begin
	r_state <= reset ? IDLE : n_state;
	r_cnt <= reset ? 6'd0 : n_cnt;
     end // always_ff

   wire w_rest = (r_rem != 70'd0);
   assign ready = (r_state == IDLE);
   assign done = (r_state == FINISH);
   assign dv_as_is = r_as_is;
   assign dv_sign = r_s;
   assign dv_kind = r_kind;
   assign dv_exc = r_exc;
   assign dv_prec = r_prec;
   assign dv_range = r_range;
   assign dv_rm = r_rm;
   assign dv_exp = (r_as_is | r_q[67]) ? r_e : (r_e - 18'sd1);
   assign dv_sig = r_as_is ? r_q : r_q[67] ? {r_q[67:1], r_q[0] | w_rest} : {r_q[66:0], w_rest};
endmodule // fpu80_div

/* The FPU's pipeline: every FP op of the uisa spec that computes, but for the
 * divides and square roots (their iterative unit gives its unrounded result to
 * this rounder, dv_*). 80-bit registers, the 68040's rounding, NaN rules,
 * condition codes and exceptions; model: uisa's fx80.hh and fpop().
 *
 *   S1  the operands normalized (a denormal's or unnormal's too)
 *   S2  special operands; the adder's alignment; the multiply
 *   S3  the adder, or the product; the leading one to the top: one format for
 *	 every op from here on, {sign, exponent, 68 bits, the last one sticky}
 *   S4  where to round, as a mask over the normalized significand, and the
 *	 increment. A tiny result keeps fewer bits, and an integer (FINT,
 *	 FMOVE.L FPn,<ea>) as many as its integer part has, so neither is shifted
 *   S5  overflow; one right shift for what is not normalized in its
 *	 destination (a denormal, an integer); the packing
 *
 * fn is the uisa op's fn field. A result comes out FPU_LAT (5) cycles after its
 * start. */
module fpu80(clk,
	     fn,
	     a,
	     b,
	     rm,
	     prec,
	     dv_valid,
	     dv_as_is,
	     dv_sign,
	     dv_exp,
	     dv_sig,
	     dv_kind,
	     dv_exc,
	     dv_prec,
	     dv_range,
	     dv_rm,
	     y,
	     cc,
	     exc
	     );
   input logic clk;
   input logic [6:0] fn;
   input logic [79:0] a;	/* {sign, exponent, significand} */
   input logic [79:0] b;
   input logic [1:0]  rm;	/* the FPCR's: 0 nearest, 1 zero, 2 minus, 3 plus */
   input logic [1:0]  prec;	/* 0 extended, 1 single, 2 double (and 3) */
   /* the iterative unit's result, in the cycle of S3: its owner keeps the
    * pipeline's slot empty */
   input logic 	      dv_valid;
   input logic 	      dv_as_is;	/* not rounded: dv_sig[67:4] is the significand */
   input logic 	      dv_sign;
   input logic signed [17:0] dv_exp;
   input logic [67:0] dv_sig;	/* its top bit set */
   input logic [1:0]  dv_kind;
   input logic [5:0]  dv_exc;
   input logic [1:0]  dv_prec;
   input logic [1:0]  dv_range;
   input logic [1:0]  dv_rm;

   output logic [79:0] y;	/* fcvt.l/.w/.b/.s.x: the 32 bits in [63:32]; fcvt.d.x: the 64 in [63:0] */
   output logic [3:0]  cc;	/* {N, Z, I, NAN}: FPSR bits 27:24 */
   output logic [5:0]  exc;	/* {SNAN, OPERR, OVFL, UNFL, DZ, INEX2}: FPSR bits 14:9 */

   localparam [6:0] FN_FADD = 7'd0, FN_FSUB = 7'd4, FN_FMUL = 7'd8,
     FN_FROUND = 7'd20, FN_FNEG = 7'd24, FN_FABS = 7'd28,
     FN_FSCALE = 7'd32, FN_FSGLMUL = 7'd36, FN_FINT = 7'd38, FN_FINTRZ = 7'd39,
     FN_FGETEXP = 7'd40, FN_FGETMAN = 7'd41, FN_FCMP = 7'd42, FN_FTST = 7'd43,
     FN_FMOVECR = 7'd44,
     FN_CVT_L_X = 7'd60, FN_CVT_W_X = 7'd61, FN_CVT_B_X = 7'd62, FN_CVT_S_X = 7'd63,
     FN_CVT_D_X = 7'd64, FN_CVT_X_X = 7'd65;
   localparam [1:0] P_X = 2'd0, P_S = 2'd1, P_D = 2'd2;
   localparam [1:0] RN = 2'd0, RZ = 2'd1, RMI = 2'd2, RPI = 2'd3;
   localparam [1:0] K_NUM = 2'd0, K_ZERO = 2'd1, K_INF = 2'd2, K_NAN = 2'd3;
   localparam signed [17:0] BIAS = 18'sd16383;

   /* what an op needs of the later stages */
   typedef struct packed {
      logic 	  is_add;	/* the adder's result (fcmp: compared, not written) */
      logic 	  is_mul;
      logic 	  is_cmp;
      logic 	  is_int;	/* rounded to an integral value */
      logic [1:0] prec;		/* the significand's precision */
      logic [1:0] range;	/* the exponent's */
      logic [1:0] rm;
      logic [2:0] out;		/* the destination's format */
   } ctl_t;
   localparam [2:0] O_X = 3'd0, O_L = 3'd1, O_W = 3'd2, O_B = 3'd3, O_S = 3'd4, O_D = 3'd5;

   /* ---------------------------- S1 ---------------------------- */
   wire [6:0] w_base = (fn < 7'd32) ? {fn[6:2], 2'b00} : fn;
   wire [1:0] w_user_prec = (prec == 2'd3) ? P_D : prec;
   ctl_t t_ctl;
   logic t_two;			/* two FP operands */
   logic t_none;		/* fmovecr: no FP operand, the ROM's offset in a[6:0] */
   always_comb
     begin
	t_ctl = '0;
	t_ctl.rm = (fn == FN_FINTRZ) ? RZ : rm;
	t_ctl.is_add = (w_base == FN_FADD) | (w_base == FN_FSUB) | (fn == FN_FCMP);
	t_ctl.is_mul = (w_base == FN_FMUL) | (fn == FN_FSGLMUL);
	t_ctl.is_cmp = (fn == FN_FCMP);
	t_ctl.is_int = (fn == FN_FINT) | (fn == FN_FINTRZ) |
		       (fn == FN_CVT_L_X) | (fn == FN_CVT_W_X) | (fn == FN_CVT_B_X);
	if((fn < 7'd32) & (fn[1:0] != 2'd0))
	  begin
	     t_ctl.prec = fn[1:0];
	     t_ctl.range = fn[1:0];
	  end
	else if((fn < 7'd32) | (fn == FN_FSCALE))
	  begin
	     t_ctl.prec = w_user_prec;
	     t_ctl.range = w_user_prec;
	  end
	else if(fn == FN_FMOVECR)
	  begin
	     t_ctl.prec = w_user_prec;
	  end
	else if(fn == FN_FSGLMUL)
	  begin
	     t_ctl.prec = P_S;
	  end
	else if(fn == FN_CVT_S_X)
	  begin
	     t_ctl.prec = P_S;
	     t_ctl.range = P_S;
	  end
	else if(fn == FN_CVT_D_X)
	  begin
	     t_ctl.prec = P_D;
	     t_ctl.range = P_D;
	  end
	t_ctl.out = (fn == FN_CVT_L_X) ? O_L :
		    (fn == FN_CVT_W_X) ? O_W :
		    (fn == FN_CVT_B_X) ? O_B :
		    (fn == FN_CVT_S_X) ? O_S :
		    (fn == FN_CVT_D_X) ? O_D : O_X;
	t_two = t_ctl.is_add | t_ctl.is_mul | (fn == FN_FSCALE);
	t_none = (fn == FN_FMOVECR);
     end // always_comb

   wire [6:0] w_lza, w_lzb;
   count_leading_zeros #(.LG_N(6)) lza(.in(a[63:0]), .y(w_lza));
   count_leading_zeros #(.LG_N(6)) lzb(.in(b[63:0]), .y(w_lzb));
   wire w_a_ones = (a[78:64] == 15'h7fff);
   wire w_b_ones = (b[78:64] == 15'h7fff);
   wire w_a_zero = ~w_a_ones & (a[63:0] == 64'd0);
   wire w_b_zero = ~w_b_ones & (b[63:0] == 64'd0);
   wire w_a_frac = (a[62:0] != 63'd0);
   wire w_b_frac = (b[62:0] != 63'd0);
   wire w_a_nan = w_a_ones & w_a_frac;
   wire w_b_nan = w_b_ones & w_b_frac;
   /* zeros, infinities and NaNs stay as they are */
   wire [5:0] w_sha = (w_a_ones | w_a_zero) ? 6'd0 : w_lza[5:0];
   wire [5:0] w_shb = (w_b_ones | w_b_zero) ? 6'd0 : w_lzb[5:0];
   wire signed [17:0] w_xa = {3'd0, a[78:64]};
   wire signed [17:0] w_xb = {3'd0, b[78:64]};
   wire signed [17:0] w_sha18 = {12'd0, w_sha};
   wire signed [17:0] w_shb18 = {12'd0, w_shb};
   wire [63:0] w_na = a[63:0] << w_sha;
   wire [63:0] w_nb = b[63:0] << w_shb;
   wire w_sgl = (fn == FN_FSGLMUL);

   ctl_t r1_ctl;
   logic [6:0] r1_fn;
   logic r1_sa, r1_sb;
   logic signed [17:0] r1_ea, r1_eb;
   logic [63:0] r1_ma, r1_mb;		/* the adder's and the multiplier's: truncated for FSGLMUL */
   logic r1_a_zero, r1_a_inf, r1_a_nan, r1_b_zero, r1_b_inf, r1_b_nan, r1_a_snan, r1_b_snan;
   logic [6:0] r1_off;
   always_ff @(posedge clk)
     begin
	r1_ctl <= t_ctl;
	r1_fn <= w_base;
	/* (a NaN keeps its sign) */
	r1_sa <= w_a_nan ? a[79] : (w_base == FN_FNEG) ? ~a[79] : (w_base == FN_FABS) ? 1'b0 : a[79];
	r1_sb <= w_b_nan ? b[79] : ((w_base == FN_FSUB) | (fn == FN_FCMP)) ? ~b[79] : b[79];
	r1_ea <= w_xa - w_sha18;
	r1_eb <= w_xb - w_shb18;
	r1_ma <= {w_na[63:40], ((w_sgl & ~w_a_ones) ? 40'd0 : w_na[39:0])};
	r1_mb <= {w_nb[63:40], ((w_sgl & ~w_b_ones) ? 40'd0 : w_nb[39:0])};
	r1_a_zero <= w_a_zero & ~t_none;
	r1_a_inf <= w_a_ones & ~w_a_frac & ~t_none;
	r1_a_nan <= w_a_nan & ~t_none;
	r1_a_snan <= w_a_nan & ~a[62] & ~t_none;
	r1_b_zero <= w_b_zero & t_two;
	r1_b_inf <= w_b_ones & ~w_b_frac & t_two;
	r1_b_nan <= w_b_nan & t_two;
	r1_b_snan <= w_b_nan & ~b[62] & t_two;
	r1_off <= a[6:0];
     end // always_ff

   /* ---------------------------- S2 ---------------------------- */
   /* the adder: the larger magnitude first; a zero is the smaller whatever its
    * exponent field says */
   wire w_ea_lt = (r1_ea < r1_eb);
   wire w_ea_eq = (r1_ea == r1_eb);
   wire w_swap = r1_a_zero | (~r1_b_zero & (w_ea_lt | (w_ea_eq & (r1_ma < r1_mb))));
   wire signed [17:0] w_dab = r1_ea - r1_eb;
   wire signed [17:0] w_dba = r1_eb - r1_ea;
   wire signed [17:0] w_d = w_swap ? w_dba : w_dab;	/* (not negative, but for a zero) */
   wire [63:0] w_big = w_swap ? r1_mb : r1_ma;
   wire [63:0] w_small = w_swap ? r1_ma : r1_mb;
   wire w_far = (w_d[16:7] != 10'd0);
   wire [66:0] w_small_in = {w_small, 3'd0};
   wire [66:0] w_small_sh = w_small_in >> w_d[6:0];
   wire [66:0] w_small_lost = w_small_in & ~({67{1'b1}} << w_d[6:0]);
   wire w_small_nz = (w_small != 64'd0);
   wire [66:0] w_aligned = w_far ? {66'd0, w_small_nz} : {w_small_sh[66:1], w_small_sh[0] | (w_small_lost != 67'd0)};

   /* FSCALE: the source chopped to an integer; 2^14 and up is always too much */
   wire signed [17:0] w_eb_un = r1_eb - BIAS;
   wire [3:0] w_scale_sh = 4'd13 - w_eb_un[3:0];
   wire [13:0] w_scale_int = r1_mb[63:50] >> w_scale_sh;
   wire signed [17:0] w_scale_mag = (w_eb_un[17] | r1_b_zero) ? 18'd0 :
	(w_eb_un[16:0] >= 17'd14) ? 18'd65536 : {4'd0, w_scale_int};
   wire signed [17:0] w_scale_up = r1_ea + w_scale_mag;
   wire signed [17:0] w_scale_down = r1_ea - w_scale_mag;

   /* FMOVECR's constants (Motorola's package) as truncated, and what rounding
    * to nearest and up add */
   logic [14:0] t_ce;
   logic [63:0] t_cm;
   logic t_crn, t_crp, t_cinex, t_cval;
   always_comb
     begin
	t_ce = 15'd0;
	t_cm = 64'd0;
	t_crn = 1'b0;
	t_crp = 1'b0;
	t_cinex = 1'b0;
	t_cval = 1'b1;
	case(r1_off)
	  7'h00: {t_ce, t_cm, t_crn, t_crp, t_cinex} = {15'h4000, 64'hc90fdaa22168c234, 3'b111};
	  7'h0b: {t_ce, t_cm, t_crn, t_crp, t_cinex} = {15'h3ffd, 64'h9a209a84fbcff798, 3'b011};
	  7'h0c: {t_ce, t_cm, t_crn, t_crp, t_cinex} = {15'h4000, 64'hadf85458a2bb4a9a, 3'b011};
	  7'h0d: {t_ce, t_cm, t_crn, t_crp, t_cinex} = {15'h3fff, 64'hb8aa3b295c17f0bb, 3'b111};
	  7'h0e: {t_ce, t_cm, t_crn, t_crp, t_cinex} = {15'h3ffd, 64'hde5bd8a937287195, 3'b000};
	  7'h30: {t_ce, t_cm, t_crn, t_crp, t_cinex} = {15'h3ffe, 64'hb17217f7d1cf79ab, 3'b111};
	  7'h31: {t_ce, t_cm, t_crn, t_crp, t_cinex} = {15'h4000, 64'h935d8dddaaa8ac16, 3'b111};
	  7'h32: {t_ce, t_cm, t_crn, t_crp, t_cinex} = {15'h3fff, 64'h8000000000000000, 3'b000};
	  7'h33: {t_ce, t_cm, t_crn, t_crp, t_cinex} = {15'h4002, 64'ha000000000000000, 3'b000};
	  7'h34: {t_ce, t_cm, t_crn, t_crp, t_cinex} = {15'h4005, 64'hc800000000000000, 3'b000};
	  7'h35: {t_ce, t_cm, t_crn, t_crp, t_cinex} = {15'h400c, 64'h9c40000000000000, 3'b000};
	  7'h36: {t_ce, t_cm, t_crn, t_crp, t_cinex} = {15'h4019, 64'hbebc200000000000, 3'b000};
	  7'h37: {t_ce, t_cm, t_crn, t_crp, t_cinex} = {15'h4034, 64'h8e1bc9bf04000000, 3'b000};
	  7'h38: {t_ce, t_cm, t_crn, t_crp, t_cinex} = {15'h4069, 64'h9dc5ada82b70b59d, 3'b111};
	  7'h39: {t_ce, t_cm, t_crn, t_crp, t_cinex} = {15'h40d3, 64'hc2781f49ffcfa6d5, 3'b011};
	  7'h3a: {t_ce, t_cm, t_crn, t_crp, t_cinex} = {15'h41a8, 64'h93ba47c980e98cdf, 3'b111};
	  7'h3b: {t_ce, t_cm, t_crn, t_crp, t_cinex} = {15'h4351, 64'haa7eebfb9df9de8d, 3'b111};
	  7'h3c: {t_ce, t_cm, t_crn, t_crp, t_cinex} = {15'h46a3, 64'he319a0aea60e91c6, 3'b111};
	  7'h3d: {t_ce, t_cm, t_crn, t_crp, t_cinex} = {15'h4d48, 64'hc976758681750c17, 3'b011};
	  7'h3e: {t_ce, t_cm, t_crn, t_crp, t_cinex} = {15'h5a92, 64'h9e8b3b5dc53d5de5, 3'b011};
	  7'h3f: {t_ce, t_cm, t_crn, t_crp, t_cinex} = {15'h7525, 64'hc46052028a20979a, 3'b111};
	  default: t_cval = 1'b0;
	endcase // case (r1_off)
     end // always_comb
   wire w_cadd = (r1_ctl.rm == RN) ? t_crn : (r1_ctl.rm == RPI) & t_crp;
   wire [63:0] w_cm = t_cm + {63'd0, w_cadd};

   /* the exponent field as FGETEXP's integer */
   wire signed [17:0] w_ea_un = r1_ea - BIAS;
   wire signed [17:0] w_ea_neg = BIAS - r1_ea;

   /* the result, when it is not the adder's or the multiplier's: a number to
    * normalize and round, or one that passes as it is */
   logic t2_as_is, t2_s;
   logic [1:0] t2_kind;
   logic signed [17:0] t2_e;
   logic [63:0] t2_m;
   logic [5:0] t2_exc;
   wire w_same = (r1_sa == r1_sb);
   always_comb
     begin
	t2_as_is = 1'b0;
	t2_s = r1_sa;
	t2_kind = K_NUM;
	t2_e = r1_ea;
	t2_m = r1_ma;
	t2_exc = 6'd0;
	if(r1_a_nan | r1_b_nan)
	  begin
	     t2_as_is = 1'b1;
	     t2_kind = K_NAN;
	     t2_exc[5] = r1_a_snan | r1_b_snan;
	     t2_e = 18'h07fff;
	     if(r1_a_nan)
	       begin
		  t2_m = {r1_ma[63], 1'b1, r1_ma[61:0]};
	       end
	     else
	       begin
		  t2_s = r1_sb;
		  t2_m = {r1_mb[63], 1'b1, r1_mb[61:0]};
	       end
	  end
	else if(r1_ctl.is_add)
	  begin
	     if(r1_a_inf & r1_b_inf & ~w_same)
	       begin		/* a difference of infinities; equal ones for FCMP */
		  t2_as_is = 1'b1;
		  t2_kind = r1_ctl.is_cmp ? K_ZERO : K_NAN;
		  t2_s = r1_ctl.is_cmp & r1_sa;
		  t2_e = 18'h07fff;
		  t2_m = ~64'd0;
		  t2_exc[4] = ~r1_ctl.is_cmp;
	       end
	     else if(r1_a_inf | r1_b_inf)
	       begin
		  t2_as_is = 1'b1;
		  t2_kind = K_INF;
		  t2_s = r1_a_inf ? r1_sa : r1_sb;
		  t2_e = 18'h07fff;
		  t2_m = 64'd0;
	       end
	     else if(r1_a_zero & r1_b_zero)
	       begin
		  t2_as_is = 1'b1;
		  t2_kind = K_ZERO;
		  t2_s = (w_same | r1_ctl.is_cmp) ? r1_sa : (r1_ctl.rm == RMI);
		  t2_e = 18'd0;
		  t2_m = 64'd0;
	       end
	     else
	       begin
		  t2_s = w_swap ? r1_sb : r1_sa;
		  t2_e = (w_swap ? r1_eb : r1_ea) + 18'sd1;
	       end
	  end // if (r1_ctl.is_add)
	else if(r1_ctl.is_mul)
	  begin
	     t2_s = r1_sa ^ r1_sb;
	     t2_e = r1_ea + r1_eb - BIAS + 18'sd1;
	     if((r1_a_inf & r1_b_zero) | (r1_a_zero & r1_b_inf))
	       begin
		  t2_as_is = 1'b1;
		  t2_kind = K_NAN;
		  t2_s = 1'b0;
		  t2_e = 18'h07fff;
		  t2_m = ~64'd0;
		  t2_exc[4] = 1'b1;
	       end
	     else if(r1_a_inf | r1_b_inf)
	       begin
		  t2_as_is = 1'b1;
		  t2_kind = K_INF;
		  t2_e = 18'h07fff;
		  t2_m = 64'd0;
	       end
	     else if(r1_a_zero | r1_b_zero)
	       begin
		  t2_as_is = 1'b1;
		  t2_kind = K_ZERO;
		  t2_e = 18'd0;
		  t2_m = 64'd0;
	       end
	  end // if (r1_ctl.is_mul)
	else
	  begin
	     case(r1_fn)
	       FN_FSCALE:
		 begin
		    if(r1_b_inf)
		      begin
			 t2_as_is = 1'b1;
			 t2_kind = K_NAN;
			 t2_s = 1'b0;
			 t2_e = 18'h07fff;
			 t2_m = ~64'd0;
			 t2_exc[4] = 1'b1;
		      end
		    else if(r1_a_inf | r1_a_zero)
		      begin
			 t2_as_is = 1'b1;
			 t2_kind = r1_a_inf ? K_INF : K_ZERO;
		      end
		    else
		      begin
			 t2_e = r1_sb ? w_scale_down : w_scale_up;
		      end
		 end
	       FN_FGETEXP, FN_FGETMAN:
		 begin
		    if(r1_a_inf)
		      begin
			 t2_as_is = 1'b1;
			 t2_kind = K_NAN;
			 t2_s = 1'b0;
			 t2_e = 18'h07fff;
			 t2_m = ~64'd0;
			 t2_exc[4] = 1'b1;
		      end
		    else if(r1_a_zero)
		      begin
			 t2_as_is = 1'b1;
			 t2_kind = K_ZERO;
			 t2_e = 18'd0;
			 t2_m = 64'd0;
		      end
		    else if(r1_fn == FN_FGETMAN)
		      begin
			 t2_e = BIAS;
		      end
		    else
		      begin
			 t2_s = w_ea_un[17];
			 t2_e = BIAS + 18'sd63;
			 t2_m = {46'd0, (w_ea_un[17] ? w_ea_neg : w_ea_un)};
			 if(w_ea_un == 18'd0)
			   begin
			      t2_as_is = 1'b1;
			      t2_kind = K_ZERO;
			      t2_e = 18'd0;
			   end
		      end
		 end
	       FN_FMOVECR:
		 begin
		    t2_s = 1'b0;
		    t2_e = {3'd0, t_ce};
		    t2_m = w_cm;
		    t2_exc[0] = t_cinex;
		    t2_as_is = ~t_cval;
		    t2_kind = t_cval ? K_NUM : K_ZERO;
		 end
	       default:
		 begin		/* FMOVE, FNEG, FABS, FINT, FTST, the stores */
		    if(r1_a_inf)
		      begin
			 t2_as_is = 1'b1;
			 t2_kind = K_INF;
		      end
		    else if(r1_a_zero)
		      begin
			 t2_as_is = 1'b1;
			 t2_kind = K_ZERO;
			 t2_e = 18'd0;
		      end
		 end
	     endcase // case (r1_fn)
	  end // else: !if(r1_ctl.is_mul)
     end // always_comb

   ctl_t r2_ctl;
   logic r2_as_is, r2_s, r2_minus;
   logic [1:0] r2_kind;
   logic signed [17:0] r2_e;
   logic [63:0] r2_m;
   logic [66:0] r2_aligned;
   logic [5:0] r2_exc;
   logic [127:0] r2_prod;
   always_ff @(posedge clk)
     begin
	r2_ctl <= r1_ctl;
	/* FTST only looks */
	r2_as_is <= t2_as_is | (r1_fn == FN_FTST);
	r2_s <= t2_s;
	r2_minus <= ~w_same;
	r2_kind <= t2_kind;
	r2_e <= t2_e;
	r2_m <= (r1_ctl.is_add & ~t2_as_is) ? w_big : t2_m;
	r2_exc <= t2_exc;
	r2_aligned <= w_aligned;
	r2_prod <= r1_ma * r1_mb;
     end // always_ff

   /* ---------------------------- S3 ---------------------------- */
   wire w3_add = r2_ctl.is_add & ~r2_as_is;
   wire [67:0] w_x = {1'b0, r2_m, 3'd0};
   wire [67:0] w_y = {1'b0, r2_aligned};
   wire [67:0] w_sum = r2_minus ? (w_x - w_y) : (w_x + w_y);
   wire w3_mul = r2_ctl.is_mul & ~r2_as_is;
   wire [67:0] w_v3 = w3_mul ? {r2_prod[127:61], (r2_prod[60:0] != 61'd0)} : w3_add ? w_sum : {r2_m, 4'd0};
   wire [7:0] w_lz3;
   count_leading_zeros #(.LG_N(7)) lz3(.in({w_v3, 60'd0}), .y(w_lz3));
   wire w3_zero = w3_add & (w_sum == 68'd0);
   wire [6:0] w_sh3 = r2_as_is ? 7'd0 : w_lz3[6:0];
   wire signed [17:0] w_sh3_18 = {11'd0, w_sh3};

   ctl_t r3_ctl;
   logic r3_as_is, r3_s;
   logic [1:0] r3_kind;
   logic signed [17:0] r3_e;
   logic [67:0] r3_v;
   logic [5:0] r3_exc;
   always_ff @(posedge clk)
     begin
	if(dv_valid)
	  begin
	     r3_ctl <= '0;
	     r3_ctl.prec <= dv_prec;
	     r3_ctl.range <= dv_range;
	     r3_ctl.rm <= dv_rm;
	     r3_as_is <= dv_as_is;
	     r3_s <= dv_sign;
	     r3_kind <= dv_kind;
	     r3_e <= dv_exp;
	     r3_v <= dv_sig;
	     r3_exc <= dv_exc;
	  end
	else
	  begin
	     r3_ctl <= r2_ctl;
	     r3_as_is <= r2_as_is | w3_zero;
	     r3_s <= w3_zero ? ((r2_ctl.rm == RMI) & ~r2_ctl.is_cmp) : r2_s;
	     r3_kind <= w3_zero ? K_ZERO : r2_kind;
	     r3_e <= w3_zero ? 18'd0 : (r2_e - w_sh3_18);
	     r3_v <= w_v3 << w_sh3;
	     r3_exc <= r2_exc;
	  end // else: !if(dv_valid)
     end // always_ff

   /* ---------------------------- S4 ---------------------------- */
   wire signed [17:0] w_emin = (r3_ctl.range == P_S) ? 18'sh03f81 : (r3_ctl.range == P_D) ? 18'sh03c01 : 18'sd0;
   wire [6:0] w_bits = (r3_ctl.prec == P_S) ? 7'd24 : (r3_ctl.prec == P_D) ? 7'd53 : 7'd64;
   wire signed [17:0] w_under = w_emin - r3_e;			/* > 0: tiny */
   wire w_tiny = ~r3_ctl.is_int & ~w_under[17] & (w_under != 18'd0);
   wire signed [17:0] w_bits18 = {11'd0, w_bits};
   wire signed [17:0] w_p_tiny = w_bits18 - w_under;
   wire signed [17:0] w_p_int = r3_e - 18'sd16382;		/* the integer part's bits */
   wire w_p_big = ~w_p_int[17] & (w_p_int[16:6] != 11'd0);	/* 64 and up: an integer already */
   wire signed [17:0] w_p = r3_ctl.is_int ? (w_p_big ? 18'sd64 : w_p_int) : w_tiny ? w_p_tiny : w_bits18;
   wire w_p_none = w_p[17] | (w_p == 18'd0);			/* no bit is kept */
   wire [6:0] w_p7 = w_p_none ? 7'd0 : w_p[6:0];
   wire [67:0] w_keep = ~({68{1'b1}} >> w_p7);			/* the top p bits */
   wire [67:0] w_gbit = ~w_keep & {1'b1, w_keep[67:1]};		/* the next one */
   wire w_guard = ~w_p[17] & ((r3_v & w_gbit) != 68'd0);
   wire w_stick = ((r3_v & ~w_keep & ~w_gbit) != 68'd0) | w_p[17];
   wire [67:0] w_lsb = w_keep & ~{w_keep[66:0], 1'b0};
   wire w_odd = ((r3_v & w_lsb) != 68'd0);
   wire w_lost = w_guard | w_stick;
   wire w_up = (r3_ctl.rm == RN) ? (w_guard & (w_stick | w_odd)) :
	(r3_ctl.rm == RMI) ? (r3_s & w_lost) :
	(r3_ctl.rm == RPI) ? (~r3_s & w_lost) : 1'b0;

   ctl_t t4_ctl;
   logic t4_as_is, t4_s, t4_up, t4_none;
   logic [1:0] t4_kind;
   logic signed [17:0] t4_e;
   logic [63:0] t4_m, t4_lsb;
   logic [5:0] t4_exc;
   always_comb
     begin
	t4_ctl = r3_ctl;
	t4_as_is = r3_as_is;
	t4_s = r3_s;
	t4_kind = r3_kind;
	t4_exc = r3_exc;
	t4_up = w_up & ~r3_as_is;
	t4_none = w_p_none & ~r3_as_is;
	t4_m = r3_as_is ? r3_v[67:4] : (r3_v[67:4] & w_keep[67:4]);
	t4_lsb = w_lsb[67:4];
	/* no bit kept: 0, or one unit of the last place, as a carry out */
	t4_e = (w_p_none & ~r3_as_is) ? (r3_e - w_p) : r3_e;
	if(~r3_as_is)
	  begin
	     t4_exc[2] = w_tiny;
	     t4_exc[0] = r3_exc[0] | w_lost;
	  end
     end // always_comb

   wire [64:0] w_inc = {1'b0, t4_m} + {1'b0, (t4_up ? t4_lsb : 64'd0)};
   wire w_carry = w_inc[64] | (t4_none & t4_up);
   wire w4_none = t4_none & ~t4_up;
   wire signed [17:0] w_emax = (t4_ctl.range == P_S) ? 18'sh0407e : (t4_ctl.range == P_D) ? 18'sh043fe : 18'sh07ffe;

   ctl_t r4_ctl;
   logic r4_as_is, r4_s;
   logic [1:0] r4_kind;
   logic signed [17:0] r4_e, r4_emax;
   logic [63:0] r4_m;
   logic [5:0] r4_exc;
   always_ff @(posedge clk)
     begin
	r4_ctl <= t4_ctl;
	r4_as_is <= t4_as_is | w4_none;
	r4_s <= t4_s;
	r4_kind <= w4_none ? K_ZERO : t4_kind;
	r4_exc <= t4_exc;
	r4_emax <= w_emax;
	r4_e <= w4_none ? 18'd0 : w_carry ? (t4_e + 18'sd1) : t4_e;
	r4_m <= {w_inc[63] | w_carry, w_inc[62:0]};
     end // always_ff

   /* ---------------------------- S5 ---------------------------- */
   wire w_ovf = ~r4_as_is & ~r4_ctl.is_int & (r4_e > r4_emax);
   wire w_ovf_inf = (r4_ctl.rm == RN) | ((r4_ctl.rm == RMI) & r4_s) | ((r4_ctl.rm == RPI) & ~r4_s);
   wire [63:0] w_maxm = (r4_ctl.range == P_S) ? {{24{1'b1}}, 40'd0} : (r4_ctl.range == P_D) ? {{53{1'b1}}, 11'd0} : {64{1'b1}};
   wire [63:0] w_m5 = w_ovf ? (w_ovf_inf ? 64'd0 : w_maxm) : r4_m;
   wire signed [17:0] w_e5 = w_ovf ? (w_ovf_inf ? 18'sh07fff : r4_emax) : r4_e;
   wire [1:0] w_kind5 = (w_ovf & w_ovf_inf) ? K_INF : r4_kind;

   /* the right shift, 64 or more clears */
   wire w_to_int = (r4_ctl.out == O_L) | (r4_ctl.out == O_W) | (r4_ctl.out == O_B);
   wire signed [17:0] w_den_at = (r4_ctl.out == O_S) ? 18'sh03f81 : (r4_ctl.out == O_D) ? 18'sh03c01 : 18'sd0;
   wire signed [17:0] w_den = w_den_at - r4_e;
   wire signed [17:0] w_int_sh = 18'sd16446 - r4_e;		/* 63 - the exponent */
   wire signed [17:0] w_sh5 = w_to_int ? w_int_sh : w_den;
   wire w_sh5_neg = w_sh5[17];
   wire w_sh5_all = ~w_sh5[17] & (w_sh5[16:6] != 11'd0);
   wire [63:0] w_shm = w_sh5_all ? 64'd0 : (w_m5 >> ((w_sh5_neg | r4_as_is) ? 6'd0 : w_sh5[5:0]));
   wire w_is_den = ~r4_as_is & ~w_sh5_neg & (w_sh5 != 18'd0);

   /* integers: too large, or the magnitude with its sign */
   wire [31:0] w_imax = (r4_ctl.out == O_L) ? 32'h7fffffff : (r4_ctl.out == O_W) ? 32'h00007fff : 32'h0000007f;
   wire [32:0] w_ilimit = {1'b0, w_imax} + {32'd0, r4_s};
   wire w_int_big = (r4_kind == K_INF) | (~r4_as_is & ((w_int_sh < 18'sd31) | (w_shm[32:0] > w_ilimit)));
   wire [31:0] w_int_mag = (r4_kind == K_ZERO) ? 32'd0 : w_shm[31:0];
   wire [31:0] w_int_y = w_int_big ? (r4_s ? ~w_imax : w_imax) : r4_s ? (32'd0 - w_int_mag) : w_int_mag;
   wire [31:0] w_int_nan = (r4_ctl.out == O_L) ? r4_m[63:32] :
	(r4_ctl.out == O_W) ? {{16{r4_m[63]}}, r4_m[63:48]} : {{24{r4_m[63]}}, r4_m[63:56]};

   /* single and double */
   wire w_ones5 = (w_kind5 == K_INF) | (w_kind5 == K_NAN);
   wire w_zexp5 = w_is_den | (w_kind5 == K_ZERO);
   wire signed [17:0] w_se = w_e5 - 18'sd16256;
   wire signed [17:0] w_de = w_e5 - 18'sd15360;
   wire [7:0] w_sexp5 = w_ones5 ? 8'hff : w_zexp5 ? 8'd0 : w_se[7:0];
   wire [10:0] w_dexp5 = w_ones5 ? 11'h7ff : w_zexp5 ? 11'd0 : w_de[10:0];
   wire [63:0] w_fm = (w_is_den & ~w_ovf) ? w_shm : (w_kind5 == K_ZERO) ? 64'd0 : w_m5;
   wire [31:0] w_y32 = (r4_ctl.out == O_S) ? {r4_s, w_sexp5, w_fm[62:40]} : (r4_kind == K_NAN) ? w_int_nan : w_int_y;

   always_ff @(posedge clk)
     begin
	if(w_to_int | (r4_ctl.out == O_S))
	  begin
	     y <= {16'd0, w_y32, 32'd0};
	  end
	else if(r4_ctl.out == O_D)
	  begin
	     y <= {16'd0, r4_s, w_dexp5, w_fm[62:11]};
	  end
	else if(r4_as_is | w_ovf | ~w_is_den)
	  begin
	     y <= {r4_s, w_e5[14:0], w_m5};
	  end
	else
	  begin
	     y <= {r4_s, 15'd0, w_shm};
	  end
	cc <= {r4_s, (w_kind5 == K_ZERO), (w_kind5 == K_INF) & ~r4_ctl.is_cmp, (w_kind5 == K_NAN)};
	exc <= {r4_exc[5], r4_exc[4], w_ovf, r4_exc[2:0]};
	if(w_to_int)
	  begin
	     /* the saturated and the quiet NaN: OPERR alone */
	     exc <= {r4_exc[5], w_int_big | ((r4_kind == K_NAN) & ~r4_exc[5]), 3'd0, r4_exc[0] & ~w_int_big};
	  end
	if(r4_ctl.is_cmp)
	  begin
	     exc <= {r4_exc[5], 5'd0};
	  end
     end // always_ff
endmodule // fpu80

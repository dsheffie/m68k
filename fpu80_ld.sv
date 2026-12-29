/* An FP register's value from what the memory pipe carries for it (exec.sv),
 * all of it exact (uisa's fcvt.x.l/.s/.d, and fsethi/fsetlo as they are):
 *
 *	F_RAW	d
 *	F_L	the integer d[63:32]
 *	F_S	the single d[63:32]
 *	F_D	the double d[63:0]
 *
 * A number comes out normalized, a NaN with its payload, an infinity with a
 * zero significand. */
module fpu80_ld(fmt, d, y);
   input logic [1:0]  fmt;
   input logic [79:0] d;
   output logic [79:0] y;

   localparam [1:0] F_RAW = 2'd0, F_L = 2'd1, F_S = 2'd2;

   wire w_s = d[63];
   wire [31:0] w_mag = w_s ? (32'd0 - d[63:32]) : d[63:32];
   /* the significand's integer bit is the exponent field's "not zero" */
   wire w_ones = (fmt == F_S) ? (d[62:55] == 8'hff) : (d[62:52] == 11'h7ff);
   wire w_norm = (fmt == F_S) ? (d[62:55] != 8'd0) : (d[62:52] != 11'd0);
   wire [62:0] w_frac = (fmt == F_S) ? {d[54:32], 40'd0} : {d[51:0], 11'd0};
   wire [63:0] w_m = (fmt == F_L) ? {w_mag, 32'd0} : {w_norm, w_frac};
   /* the exponent of the significand's top bit: a denormal's is that of 1 */
   wire [14:0] w_sexp = {7'd0, d[62:55]} + 15'd16256;
   wire [14:0] w_dexp = {4'd0, d[62:52]} + 15'd15360;
   wire [14:0] w_denorm = {14'd0, ~w_norm};
   wire [14:0] w_field = (fmt == F_S) ? w_sexp : w_dexp;
   wire [14:0] w_e = (fmt == F_L) ? 15'd16414 : (w_field + w_denorm);

   wire [6:0] w_lz;
   count_leading_zeros #(.LG_N(6)) lz(.in(w_m), .y(w_lz));
   wire [14:0] w_lz15 = {9'd0, w_lz[5:0]};
   wire w_special = (fmt != F_L) & w_ones;
   wire w_zero = ~w_special & (w_m == 64'd0);
   wire [14:0] w_ye = w_special ? 15'h7fff : w_zero ? 15'd0 : (w_e - w_lz15);
   /* a NaN's integer bit is set, an infinity's is not */
   wire [63:0] w_ym = w_special ? {(w_frac != 63'd0), w_frac} : (w_m << w_lz[5:0]);

   assign y = (fmt == F_RAW) ? d : {w_s, w_ye, w_ym};
endmodule // fpu80_ld

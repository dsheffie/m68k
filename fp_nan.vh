`ifndef __fp_nan_hdr__
`define __fp_nan_hdr__

/* NaN semantics: the uisa FP ops' rules, the 68881's (docs/FE68K.md FP1,
 * q800sim's SoftFloat-3 FPU): a NaN is SIGNALING when its quiet bit (the
 * fraction MSB) is CLEAR.  An op with a NaN operand returns rs1's (a) NaN if
 * it is one, else rs2's (b), quieted (sign and payload kept); a signalling
 * operand raises invalid.  An invalid op on non-NaN operands returns the
 * default NaN, all ones: 0x7fffffffffffffff / 0x7fffffff.  fmt: 0 = single
 * (low 32 bits), 1 = double.  (The millicode handles NaN operands in
 * software before any FP op, as q800sim does before SoftFloat, so the units'
 * choice matters only to uisa programs.) */

localparam [63:0] FP_DNAN_D = 64'h7fffffffffffffff;
localparam [63:0] FP_DNAN_S = 64'h000000007fffffff;

function automatic logic fp_is_nan(input logic [63:0] x, input logic fmt);
   begin
      fp_is_nan = fmt ? ((&x[62:52]) & (|x[51:0])) : ((&x[30:23]) & (|x[22:0]));
   end
endfunction // fp_is_nan

function automatic logic fp_is_snan(input logic [63:0] x, input logic fmt);
   begin
      fp_is_snan = fp_is_nan(x, fmt) & !(fmt ? x[51] : x[22]);
   end
endfunction // fp_is_snan

function automatic logic [63:0] fp_quiet(input logic [63:0] x, input logic fmt);
   begin
      fp_quiet = fmt ? (x | 64'h0008000000000000) : {32'd0, x[31:0] | 32'h00400000};
   end
endfunction // fp_quiet

/* the result of an op with a NaN operand (either a or b is a NaN): a's
 * (rs1, the 68881's destination) if it is one, else b's, quieted */
function automatic logic [63:0] fp_nan_result(input logic [63:0] a, input logic [63:0] b, input logic fmt);
   begin
      fp_nan_result = fp_is_nan(a, fmt) ? fp_quiet(a, fmt) : fp_quiet(b, fmt);
   end
endfunction // fp_nan_result

`endif

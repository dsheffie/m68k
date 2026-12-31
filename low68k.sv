`include "machine.vh"
`include "rob.vh"
`include "uop.vh"
`include "fe_seq.vh"
`include "pla68k_imm.vh"

/* low68k: N5 (docs/FE68K.md "Milestone 4", "N5: the slow path in RTL") --
 * the C++ model's lowering of a K_PLA flow that is not a PLA record
 * (fe68k_scope.hh lower, fold_bwb), in RTL, for the instruction at the
 * decode pc: its PLA rows (the field-form row ROM, pla68k_rows.hex) through
 * pla_sub and pla_resolve, the gpcaddi fold scan and its drops, the
 * guest-pc ops (gpcaddi, gpushr, gbcc, gbz / gbnz, gjr and its folds), a
 * brief index word's expansion (lower_idx), the base-update fold (fold_bwb)
 * and the load-after-store check.
 *
 * N5d / N5e: ok when the flow is one ICQ instruction (chunk_flow cuts
 * nothing: at most FLOW_MAX core uops and 6 stores) handed as one or two
 * pieces of at most 4 core uops (fe68k.cc hand_over's greedy cut: p1
 * lanes, then the rest); index words brief or full (Machine::scan_full /
 * adj: a full word's displacements move the later extension words).
 * Anything else stays the model's.  Its answer is three cycles after the rows'
 * (the row reads are 7 ports here, the fast path's ROM copies are 3
 * dual-port). */
module low68k(clk, op, w, pc, base, len, no_fold, ok, lok, lmulti, xsel, xfull, xdef, xi, xd, xreg, xreg2, xfop, n, p1, u_op, u_rd, u_rs1, u_rs2, u_imm, u_bwb, u_binc, cls, direct, held, rdy);
   input logic clk;
   input logic [15:0] op;
   input logic [159:0] w;                /* the words at pc + 2 .. pc + 21: w[15:0] at pc + 2 */
   input logic [31:0] pc;
   input logic [PLA_ROW_A:0] base;       /* {bank, the map's base}: gen_frows68k.py */
   input logic [2:0] len;
   input logic no_fold;                  /* no base-update fold (S7): fe.sv ties it on */
   output logic ok;
   output logic lok;                     /* N8i: the lowering itself is good (at most 16 lanes): the long-flow engine's input */
   output logic lmulti;                  /* N8k: more than one ICQ instruction (chunk_flow cuts it: the long route) */
   output logic xsel;                    /* N6: an XSEL variant (the map's kind is millicode) */
   output logic xfull;                   /* a full-format index word (the length ROM's inc entries do not size them) */
   output logic xdef;                    /* N7f: an XSEL opword whose extension word picks no variant: its default routine */
   output logic [9:0] xi;                /* N8: its XSEL index + 1 (0: not an XSEL opword; mc68k_sym.vh mc_xdef_entry) */
   output logic [15:0] xd;               /* N9 step 2: the XSEL variant's {len, base} (lw68k's rows) */
   output logic [5:0] xreg, xreg2;       /* (and the extension word's registers) */
   output logic [11:0] xfop;             /* an FPU variant's op: {valid, one operand, op} (low68k_fn.vh fpop_sub) */
   output logic [4:0] n;                 /* field uops (lanes), 1-8 (N9 step 2: longer lowerings are lw68k's) */
   output logic [3:0] p1;                /* the first piece's lanes (n: one piece) */
   output uisa_pkg::uisa_op_t u_op[8];
   output logic [5:0] u_rd[8], u_rs1[8], u_rs2[8];
   output logic [31:0] u_imm[8];
   output logic u_bwb[8];
   output logic [15:0] u_binc[8];
   output logic [2:0] cls;               /* fe68k.cc BC_* of the last uop */
   output logic direct;
   /* W2e: the row reads are registered (block ROM), a cycle after the input
    * settles; the lowering takes three more, the field uops (r_f_*), the resolved flow (r_iv .. r_iw)
    * and its outputs (ok, lok, lmulti, n, p1, u_*, cls, direct) registered
    * (FE68K.md "Timing": the take does not wait on the lowering's logic).  They are this input's
    * when rdy.  A flow with a full-format index word takes two more (its scan
    * is registered, a word a cycle: r_scan1, r_scan).  xsel and xdef are the instruction's from its
    * second cycle, clear in its first (the take does not wait on the variant's
    * choice); xi .. xreg2 are not registered */
   input logic held;                     /* the next cycle's instruction is this one, with the same words */
   output logic rdy;

   import uisa_pkg::*;
`include "low68k_fn.vh"
   localparam BC_NONE = 3'd0, BC_COND = 3'd1, BC_UNCOND = 3'd2, BC_CALL = 3'd3, BC_RET = 3'd4, BC_IND = 3'd5;
   /* N9 step 2: one cycle lowers at most 6 rows to at most 8 lanes (the
    * one-chunk take's); a longer flow, or an XSEL variant of 7-14 rows, is
    * lw68k's (the row walker), for the long-flow engine */
   localparam NI = 6, NO = 8;
   localparam logic [5:0] TMP = 6'd31, A7 = 6'd47;

   /* the field rows at the core-row addresses (gen_frows68k.py: base is the
    * map's, which indexes the core rows) */
`ifndef PLA_FROWS_HEX
 `define PLA_FROWS_HEX "pla68k_frows.hex"
`endif
   /* N6: the second-level (XSEL) variants (gen_xsel68k.py): opword -> index
    * + 1, index * 16 + variant -> {len, base}, the rows (a 32-bit constant) */
`ifndef PLA_XIDX_HEX
 `define PLA_XIDX_HEX "pla68k_xidx.hex"
`endif
`ifndef PLA_XDIR_HEX
 `define PLA_XDIR_HEX "pla68k_xdir.hex"
`endif
`ifndef PLA_XROWS_HEX
 `define PLA_XROWS_HEX "pla68k_xrows.hex"
`endif
   logic [9:0] xidx [0:65535];
   logic [15:0] xdir [0:(1 << 14) - 1];
   initial $readmemh(`PLA_XIDX_HEX, xidx);
   initial $readmemh(`PLA_XDIR_HEX, xdir);
   /* W2e: an instruction's six field rows (at base) or XSEL rows (at its
    * variant's base), a cycle later, from banked block ROM (generated:
    * pla68k_frows_rom.sv, pla68k_xrows_rom.sv) */
   logic [$bits(pla_row_t)-1:0] w_rrow[6];
   logic [$bits(xrow_t)-1:0] w_xrow[6];
   logic [PLA_ROW_A:0] r_rbase;
   logic [PLA_ROW_A-1:0] r_xbase;
   logic [15:0] t_xd;
   pla68k_frows_rom #(.W($bits(pla_row_t))) rrom(.clk(clk), .a(base), .q(w_rrow));
   pla68k_xrows_rom #(.W($bits(xrow_t))) xrom(.clk(clk), .a(t_xd[PLA_ROW_A-1:0]), .q(w_xrow));
   always_ff@(posedge clk)
     begin
	r_rbase <= base;
	r_xbase <= t_xd[PLA_ROW_A-1:0];
     end
   wire w_rows = (r_rbase == base) && (r_xbase == t_xd[PLA_ROW_A-1:0]);

   function automatic logic fold_mem_ok(input uisa_op_t o, input logic bwb);
      uisa_dec_t a;
      a = uisa_attrs(o);
      fold_mem_ok = (a.is_load != a.is_store) && !is_wb(o) && !a.reads_u && !a.writes_u && !bwb && !a.lock_begin &&
		    !a.lock_end && !a.is_probe && (a.cti == 4'd0) && (o != UISA_GPUSHR);
   endfunction
   function automatic logic fold_reg_ok(input logic [5:0] r);
      fold_reg_ok = (r >= 6'd1) && (r <= 6'd47);
   endfunction
   function automatic logic fold_imm_ok(input logic [31:0] v);
      fold_imm_ok = ($signed(v) >= -32768) && ($signed(v) <= 32767);
   endfunction

   localparam NS = 5 * NI;   /* an input uop lowers to at most 5 (a pre-indexed full word with od) */
   localparam NL = 8;        /* lanes out (the one-chunk take's) */


   /* the input flow: field uops, immediates, index words */
   pla_uop_t t_pu[NI];
   logic t_iv[NI], t_idx[NI];
   uisa_op_t t_op[NI];
   logic [5:0] t_rd[NI], t_rs1[NI], t_rs2[NI], t_x[NI];
   logic [31:0] t_imm[NI];
   logic [15:0] t_iw[NI];
   logic t_ifull[NI];
   logic [31:0] t_bd[NI], t_od[NI];
   logic [175:0] t_words;
   logic t_push, t_full;
   /* the scan's result, registered, and what the immediates use of it */
   logic [4:0] r_so[2], w_fo[2];
   logic [4:0] r_sb[2], w_fb[2];
   logic [1:0] r_sn, w_fn;
   logic [5:0] r_sextra, w_fextra;
   logic r_sresv, r_scan, r_scan1, t_any;
   /* the scan's first full word (t_any: there is one) and, a cycle later, its second */
   logic [2:0] t_k0, r_k0;
   logic [4:0] t_o0, t_o1, r_o0, r_b0;
   int t_b0, t_b1;
   logic t_two, r_any, r_rv0;
   /* N6: the XSEL selection (uisa select_flow): the variant, its rows, the
    * extension word's registers */
   logic [9:0] t_xi;
   logic [3:0] t_xv;
   logic t_xv_ok, t_xsel, t_fit;
   logic [15:0] t_e;   /* (t_xd: above, with the row banks) */
   logic [5:0] t_xreg, t_xreg2;
   logic [11:0] t_xfop;
   logic [10:0] t_fpm;
   uisa_dec_t t_fpa;
   logic [3:0] t_len;
   /* lower's scan: fold_src (-1: none), from_sp, drop */
   int t_fold[NI];
   logic t_fsp[NI];
   logic t_drop[NI];
   logic t_bad0;
   /* the expansion: three slots per input uop, then packed (t_l, t_n) */
   lslot_t t_s[NS];
   logic [4:0] t_rank[NS];
   lslot_t t_l[NO];
   int t_n;
   logic t_bad1;
   logic [2:0] t_cls;
   logic t_direct;
   /* fold_bwb (t_f, slot-aligned), then packed (t_o) */
   lslot_t t_f[NO];
   int t_frank[NO];
   lslot_t t_o[NL];
   int t_nf, t_core, t_core0, t_nst;
   logic t_bad2, t_ok, t_lok, t_lmulti;
   logic [3:0] t_p1;

   always_comb
     begin
	logic [4:0] bo, bw;
	logic [5:0] bn, t_bnm1;
	t_e = w[15:0];
	t_xi = xidx[op];
	xi = t_xi;
	t_xv = 4'd0;
	t_xv_ok = 1'b0;
	t_xreg = 6'd0;
	t_xreg2 = 6'd0;
	t_fpm = fp_opmode(t_e[6:0]);
	t_fpa = uisa_attrs(uisa_op_t'(t_fpm[9:0]));
	t_xfop = 12'd0;
	bo = t_e[10:6];
	bw = t_e[4:0];
	bn = (6'({3'd0, bo[2:0]}) + ((bw == 5'd0) ? 6'd32 : 6'(bw)) + 6'd7) >> 3;
	t_bnm1 = bn - 6'd1;
	if((op[15:11] == 5'b11101) && (op[7:6] == 2'b11) && !t_e[11] && !t_e[5])
	  begin
	     /* a bitfield, immediate offset and width: by the bytes it touches */
	     if(op[5:3] == 3'd0)
	       begin
		  t_xv = ((bo == 5'd0) && (bw == 5'd0)) ? 4'd4 : 4'd0;
		  t_xv_ok = 1'b1;
	       end
	     else
	       begin
		  t_xv = ((bw == 5'd0) && (bo[2:0] == 3'd0)) ? 4'd4 : t_bnm1[3:0];
		  t_xv_ok = ((bw == 5'd0) && (bo[2:0] == 3'd0)) || (bn <= 6'd4);
	       end
	     t_xreg = 6'd32 + {3'd0, t_e[14:12]};
	  end
	else if((op & 16'hffc0) == 16'h4c00)
	  begin
	     /* MULU.L / MULS.L: by bits 11:10 */
	     t_xv = {2'd0, t_e[11:10]};
	     t_xv_ok = 1'b1;
	     t_xreg = 6'd32 + {3'd0, t_e[14:12]};
	     t_xreg2 = 6'd32 + {3'd0, t_e[2:0]};
	  end
	else if((op & 16'hffc0) == 16'h4c40)
	  begin
	     /* DIVU.L / DIVS.L: bits 11:10, plus 4 when Dr = Dq */
	     t_xv = {1'b0, t_e[14:12] == t_e[2:0], t_e[11:10]};
	     t_xv_ok = 1'b1;
	     t_xreg = 6'd32 + {3'd0, t_e[14:12]};
	     t_xreg2 = 6'd32 + {3'd0, t_e[2:0]};
	  end
	else if(((op & 16'hfff8) == 16'hf620) && t_e[15])
	  begin
	     /* MOVE16 (Ax)+,(Ay)+: 1 when Ay = Ax */
	     t_xv = {3'd0, t_e[14:12] == op[2:0]};
	     t_xv_ok = 1'b1;
	     t_xreg = 6'd40 + {3'd0, t_e[14:12]};
	  end
	else if((op & 16'hffc0) == 16'hf200)
	  begin
	     /* the FPU: by the command word's class and format (uisa flows.yaml
	      * fpu): 7 a register source, 8 + the format a memory or Dn one, 15
	      * FMOVECR, the format a store's */
	     t_xv = (t_e[15:13] == 3'd0) ? 4'd7 : {t_e[15:13] == 3'd2, t_e[12:10]};
	     t_xv_ok = (t_e[15:13] == 3'd3) ? (t_e[12:10] != 3'd7) :
		       (t_e[15:10] == 6'b010111) || (((t_e[15:13] == 3'd0) || (t_e[15:13] == 3'd2)) && t_fpm[10]);
	     t_xreg = {3'd0, t_e[9:7]};
	     t_xreg2 = {3'd0, t_e[12:10]};
	     t_xfop = {(t_e[15:13] != 3'd3) && (t_e[15:10] != 6'b010111), !t_fpa.fpregs[2], t_fpm[9:0]};
	  end
	t_xd = (t_xi != 10'd0) ? xdir[14'({t_xi - 10'd1, 4'd0}) + 14'(t_xv)] : 16'd0;
	t_xsel = (t_xi != 10'd0) && t_xv_ok && (t_xd[15:12] != 4'd0) && (t_xd[15:12] <= 4'd14);
	t_len = t_xsel ? t_xd[15:12] : {1'b0, len};
	t_fit = (t_len <= 4'(NI));
	xd = t_xd;
	xreg = t_xreg;
	xreg2 = t_xreg2;
	xfop = t_xfop;
     end
   /* registered beside the row reads: the XSEL variant's choice (this
    * instruction's when r_same) */
   logic r_x_sel, r_x_fit, r_same, r_x_def, t_xdef;
   logic [3:0] r_x_len;
   logic [5:0] r_x_reg, r_x_reg2;
   logic [11:0] r_x_fop;
   always_ff@(posedge clk)
     begin
	r_same <= held;
	r_x_sel <= t_xsel;
	r_x_def <= t_xdef;
	r_x_fit <= t_fit;
	r_x_len <= t_len;
	r_x_reg <= t_xreg;
	r_x_reg2 <= t_xreg2;
	r_x_fop <= t_xfop;
     end
   /* the field uops: the full-format scan (Machine::scan_full, in flow
    * order), then each uop's immediate and index word at its adjusted offset */
   always_comb
     begin
	xrow_t xr;
	xr = '0;
	t_push = 1'b0;
	for(int k = 0; k < NI; k++)
	  begin
	     t_pu[k] = '0;
	     xr = xrow_t'(w_xrow[k]);
	     if(r_x_sel)
	       begin
		  t_pu[k].idx = xr.idx;
		  t_pu[k].op = xr.op;
		  t_pu[k].rd = xreg_of(xr.rd_sel, xr.rd_c, op, r_x_reg, r_x_reg2);
		  t_pu[k].rs1 = xreg_of(xr.rs1_sel, xr.rs1_c, op, r_x_reg, r_x_reg2);
		  t_pu[k].rs2 = xreg_of(xr.rs2_sel, xr.rs2_c, op, r_x_reg, r_x_reg2);
		  t_pu[k].ik = xr.ik;
		  t_pu[k].ioff = xr.ioff;
		  t_pu[k].imm = (xr.imm_sel == 4'd0) ? xr.imm_c : pla_imm(xr.imm_sel, 8'd0, op);
		  t_pu[k] = fpop_sub(t_pu[k], r_x_fop);
	       end
	     else
	       begin
		  t_pu[k] = pla_sub(pla_row_t'(w_rrow[k]), op);
	       end
	     t_iv[k] = 4'(k) < r_x_len;
	     t_idx[k] = t_iv[k] && t_pu[k].idx;
	     t_op[k] = t_iv[k] ? uisa_op_t'(t_pu[k].op) : UISA_ILLEGAL;
	     t_rd[k] = t_pu[k].rd;
	     t_rs1[k] = t_pu[k].rs1;
	     t_rs2[k] = t_pu[k].rs2;
	     t_push = t_push || (t_iv[k] && !t_idx[k] && (t_op[k] == UISA_GPUSHR));
	  end
     end
   /* registered: the field uops (their instruction stays: held) */
   pla_uop_t r_f_pu[NI];
   logic r_f_iv[NI], r_f_idx[NI], r_f_v, r_f_push;
   uisa_op_t r_f_op[NI];
   always_ff@(posedge clk)
     begin
	r_f_v <= w_rows && r_same && held;
	r_f_push <= t_push;
	for(int k = 0; k < NI; k++)
	  begin
	     r_f_pu[k] <= t_pu[k];
	     r_f_iv[k] <= t_iv[k];
	     r_f_idx[k] <= t_idx[k];
	     r_f_op[k] <= t_op[k];
	  end
     end
   /* scan_full: the first full word sits at its own offset; the words after
    * it move by its displacements' bytes, and there are at most two */
   always_comb
     begin
	logic [15:0] x;
	x = 16'd0;
	t_words = {w, op};
	t_any = 1'b0;
	t_k0 = 3'd0;
	t_o0 = 5'd0;
	t_b0 = 0;
	for(int k = NI - 1; k >= 0; k--)
	  begin
	     x = word_at(5'(r_f_pu[k].ioff), t_words);
	     if(r_f_idx[k] && x[8])
	       begin
		  t_any = 1'b1;
		  t_k0 = 3'(k);
		  t_o0 = 5'(r_f_pu[k].ioff);
		  t_b0 = disp_bytes(x);
	       end
	  end
     end
   always_comb
     begin
	logic [15:0] x;
	x = 16'd0;
	t_two = 1'b0;
	t_o1 = 5'd0;
	t_b1 = 0;
	for(int k = NI - 1; k >= 0; k--)
	  begin
	     x = word_at(5'(r_f_pu[k].ioff) + ((5'(r_f_pu[k].ioff) > r_o0) ? r_b0 : 5'd0), t_words);
	     if(r_any && (3'(k) > r_k0) && r_f_idx[k] && x[8])
	       begin
		  t_two = 1'b1;
		  t_o1 = 5'(r_f_pu[k].ioff);
		  t_b1 = disp_bytes(x);
	       end
	  end
     end
   /* (without a full word the scan finds nothing, and there is no wait) */
   always_ff@(posedge clk)
     begin
	r_scan1 <= r_f_v && held;
	r_any <= t_any;
	r_k0 <= t_k0;
	r_o0 <= t_o0;
	r_b0 <= (t_b0 < 0) ? 5'd0 : 5'(t_b0);
	r_rv0 <= t_any && (t_b0 < 0);
	r_scan <= r_scan1 && r_f_v && held;
	r_so[0] <= r_o0;
	r_so[1] <= t_o1;
	r_sb[0] <= r_b0;
	r_sb[1] <= (t_b1 < 0) ? 5'd0 : 5'(t_b1);
	r_sn <= {t_two, r_any && !t_two};
	r_sextra <= {1'b0, r_b0} + ((t_b1 < 0) ? 6'd0 : 6'(t_b1));
	r_sresv <= r_rv0 || (t_two && (t_b1 < 0));
     end
   assign w_fo[0] = r_so[0];
   assign w_fo[1] = r_so[1];
   assign w_fb[0] = r_sb[0];
   assign w_fb[1] = r_sb[1];
   assign w_fn = r_scan ? r_sn : 2'd0;
   assign w_fextra = r_scan ? r_sextra : 6'd0;
   assign t_full = r_scan && r_sresv;
   always_comb
     begin
	logic [4:0] a, pp;
	logic [15:0] t_wa;
	t_wa = 16'd0;
	a = 5'd0;
	pp = 5'd0;
	/* the immediates and index words (Machine::imm, read_idx) */
	for(int k = 0; k < NI; k++)
	  begin
	     a = 5'(r_f_pu[k].ioff) + ((w_fn > 2'd0) && (5'(r_f_pu[k].ioff) > w_fo[0]) ? w_fb[0] : 5'd0) +
		 ((w_fn > 2'd1) && (5'(r_f_pu[k].ioff) > w_fo[1]) ? w_fb[1] : 5'd0);
	     t_ifull[k] = ((w_fn > 2'd0) && (5'(r_f_pu[k].ioff) == w_fo[0])) || ((w_fn > 2'd1) && (5'(r_f_pu[k].ioff) == w_fo[1]));
	     t_iw[k] = word_at(a, t_words);
	     t_x[k] = r_f_pu[k].idx ? (6'd32 + {2'd0, t_iw[k][15], t_iw[k][14:12]}) : 6'd63;
	     t_ifull[k] = t_ifull[k] && r_f_pu[k].idx;
	     /* bd / od after a full word */
	     pp = a + 5'd2;
	     t_bd[k] = 32'd0;
	     t_od[k] = 32'd0;
	     if(t_iw[k][5:4] == 2'd2)
	       begin
		  t_wa = word_at(pp, t_words);
		  t_bd[k] = {{16{t_wa[15]}}, t_wa};
		  pp = pp + 5'd2;
	       end
	     else if(t_iw[k][5:4] == 2'd3)
	       begin
		  t_bd[k] = {word_at(pp, t_words), word_at(pp + 5'd2, t_words)};
		  pp = pp + 5'd4;
	       end
	     if(t_iw[k][2:0] != 3'd0)
	       begin
		  if(t_iw[k][1:0] == 2'd2)
		    begin
		       t_wa = word_at(pp, t_words);
		       t_od[k] = {{16{t_wa[15]}}, t_wa};
		    end
		  else if(t_iw[k][1:0] == 2'd3)
		    begin
		       t_od[k] = {word_at(pp, t_words), word_at(pp + 5'd2, t_words)};
		    end
	       end
	     if(!t_ifull[k])
	       begin
		  t_bd[k] = 32'd0;
		  t_od[k] = 32'd0;
	       end
	     /* (a full word's IK_D8 is in its EA: 0; IK_PC8 the word's offset) */
	     if(r_f_pu[k].idx)
	       begin
		  t_imm[k] = 32'd0;
	       end
	     else if(((r_f_pu[k].ik[5:0] == 6'd2) || (r_f_pu[k].ik[5:0] == 6'd11)) &&
		     (((w_fn > 2'd0) && (5'(r_f_pu[k].ioff) == w_fo[0])) || ((w_fn > 2'd1) && (5'(r_f_pu[k].ioff) == w_fo[1]))))
	       begin
		  t_imm[k] = ((r_f_pu[k].ik[5:0] == 6'd11) ? {27'd0, a} : 32'd0) + r_f_pu[k].imm;
	       end
	     else
	       begin
		  t_imm[k] = resolve_at(r_f_pu[k].ik, a, r_f_pu[k].imm, t_words);
	       end
	     if(!r_f_pu[k].idx && (r_f_op[k] == UISA_GPUSHR))
	       begin
		  t_imm[k] = t_imm[k] + {26'd0, w_fextra};
	       end
	     /* (a bitfield's byte offset: Machine::imm, ik bit 6, not on a constant) */
	     if(!r_f_pu[k].idx && r_f_pu[k].ik[6] && (r_f_pu[k].ik[5:0] != 6'd0))
	       begin
		  t_imm[k] = t_imm[k] + {30'd0, w[10:9]};
	       end
	  end
     end
   /* registered: the resolved input flow (its instruction stays: held) */
   logic r_iv[NI], r_idx[NI], r_ifull[NI];
   uisa_op_t r_op[NI];
   logic [5:0] r_rd[NI], r_rs1[NI], r_rs2[NI], r_x[NI];
   logic [31:0] r_imm[NI], r_bd[NI], r_od[NI];
   logic [15:0] r_iw[NI];
   logic r_push, r_full, r_fit, r_flow;
   logic [3:0] r_len;
   always_ff@(posedge clk)
     begin
	r_flow <= r_f_v && held && (!t_any || r_scan);
	r_push <= r_f_push;
	r_full <= t_full;
	r_fit <= r_x_fit;
	r_len <= r_x_len;
	for(int k = 0; k < NI; k++)
	  begin
	     r_iv[k] <= r_f_iv[k];
	     r_idx[k] <= r_f_idx[k];
	     r_ifull[k] <= t_ifull[k];
	     r_op[k] <= r_f_op[k];
	     r_rd[k] <= r_f_pu[k].rd;
	     r_rs1[k] <= r_f_pu[k].rs1;
	     r_rs2[k] <= r_f_pu[k].rs2;
	     r_x[k] <= t_x[k];
	     r_imm[k] <= t_imm[k];
	     r_bd[k] <= t_bd[k];
	     r_od[k] <= t_od[k];
	     r_iw[k] <= t_iw[k];
	  end
     end
   /* the uops' attributes, each in a variable first: Vivado 2025.1 builds the
    * wrong logic for a field selected from a call (uisa_attrs(x).cti), without
    * a warning.  low68k and lw68k reach it as SystemVerilog, not through sv2v */
   uisa_dec_t t_at[NI];
   always_comb
     begin
	for(int k = 0; k < NI; k++)
	  begin
	     t_at[k] = uisa_attrs(r_op[k]);
	  end
     end
   /* the scan: a gjr or idx through a register a gpcaddi of this flow set
    * (fold_src), a gjr through a register an ld from a7 loaded (from_sp);
    * the out-of-scope cases lower reports */
   always_comb
     begin
	t_bad0 = 1'b0;
	for(int k = 0; k < NI; k++)
	  begin
	     t_fold[k] = -1;
	     t_fsp[k] = 1'b0;
	     for(int j = 0; j < NI; j++)
	       begin
		  if((j < k) && r_iv[k] && (r_idx[j] ? (r_rd[j] == r_rs1[k]) :
					    (t_at[j].writes_rd && (r_rd[j] == r_rs1[k]) && (r_rd[j] != 6'd0))))
		    begin
		       t_fold[k] = (!r_idx[j] && (r_op[j] == UISA_GPCADDI)) ? j : -1;
		       t_fsp[k] = !r_idx[j] && t_at[j].is_load && !t_at[j].is_store &&
				  (r_rs1[j] == A7);
		    end
	       end
	     if(!(r_idx[k] || (r_op[k] == UISA_GJR)))
	       begin
		  t_fold[k] = -1;
	       end
	     if(r_iv[k] && r_push && ((r_rd[k] == TMP) || (r_rs1[k] == TMP) || (r_rs2[k] == TMP)))
	       begin
		  t_bad0 = 1'b1;
	       end
	     if(r_iv[k] && !r_idx[k] && (t_at[k].cti != 4'd0) && (4'(k) != r_len - 4'd1))
	       begin
		  t_bad0 = 1'b1;   /* a branch that is not the last uop */
	       end
	  end
     end
   /* a folded gpcaddi of a temp nothing else reads is dropped */
   always_comb
     begin
	logic seen, stop;
	logic [5:0] tr;
	seen = 1'b0;
	stop = 1'b0;
	tr = 6'd0;
	for(int j = 0; j < NI; j++)
	  begin
	     t_drop[j] = 1'b0;
	     for(int k = 0; k < NI; k++)
	       begin
		  seen = 1'b0;
		  stop = 1'b0;
		  tr = r_rd[j];
		  if(r_iv[k] && (t_fold[k] == j) && is_temp(tr))
		    begin
		       for(int i = 0; i < NI; i++)
			 begin
			    if((i > j) && r_iv[i] && !seen && !stop)
			      begin
				 if(i == k)
				   begin
				      stop = f_writes(r_idx[i], r_op[i], r_rd[i], tr);
				   end
				 else
				   begin
				      seen = f_reads(r_idx[i], r_op[i], r_rd[i], r_rs1[i], r_rs2[i], r_x[i], tr);
				      stop = f_writes(r_idx[i], r_op[i], r_rd[i], tr);
				   end
			      end
			 end
		       t_drop[j] = !seen;
		    end
	       end
	  end
     end
   /* each input uop's lowering in its five slots */
   always_comb
     begin
	logic konst, lng;
	logic [1:0] sh;
	logic [5:0] src;
	logic [31:0] c, b;
	uisa_op_t sa;
	logic fbs, fis, tused;
	logic [2:0] fiis;
	logic [31:0] cadd;
	logic [5:0] ftmp;
	fbs = 1'b0;
	fis = 1'b0;
	tused = 1'b0;
	fiis = 3'd0;
	cadd = 32'd0;
	ftmp = 6'd0;
	t_bad1 = 1'b0;
	t_cls = BC_NONE;
	t_direct = 1'b0;
	konst = 1'b0;
	lng = 1'b0;
	sh = 2'd0;
	src = 6'd0;
	c = 32'd0;
	b = 32'd0;
	sa = UISA_ADD;
	for(int k = 0; k < NI; k++)
	  begin
	     for(int m = 0; m < 5; m++)
	       begin
		  t_s[5 * k + m] = '0;
	       end
	     b = r_imm[k];
	     konst = (t_fold[k] >= 0);
	     c = konst ? pc + r_imm[t_fold[k]] : 32'd0;
	     lng = r_iw[k][11];
	     sh = r_iw[k][10:9];
	     sa = (sh == 2'd0) ? UISA_ADD : (sh == 2'd1) ? UISA_SH1ADD : (sh == 2'd2) ? UISA_SH2ADD : UISA_SH3ADD;
	     src = lng ? r_x[k] : r_rd[k];
	     if(r_iv[k] && !t_drop[k])
	       begin
		  if(r_idx[k])
		    begin
		       /* lower_idx: rd = (C | rs1) + Xn * scale, or a full word's forms */
		       for(int i = 0; i < NI; i++)
			 begin
			    if((i > k) && r_idx[i] && (r_x[i] == r_rd[k]))
			      begin
				 t_bad1 = 1'b1;
			      end
			 end
		       fbs = r_ifull[k] && r_iw[k][7];
		       fis = r_ifull[k] && r_iw[k][6];
		       fiis = r_ifull[k] ? r_iw[k][2:0] : 3'd0;
		       if(fbs)
			 begin
			    konst = 1'b1;
			    c = 32'd0;
			 end
		       if(!konst && (r_rd[k] == r_rs1[k]))
			 begin
			    t_bad1 = 1'b1;
			 end
		       cadd = (r_ifull[k] && (fiis == 3'd0)) ? r_bd[k] : 32'd0;
		       if(!r_ifull[k] || (!fis && (fiis < 3'd4)))
			 begin
			    /* base_plus_x(cadd), then (pre-indexed) the load */
			    if(konst)
			      begin
				 t_s[5 * k] = '{v: !lng, op: UISA_SEXT16, rd: r_rd[k], rs1: r_x[k], rs2: 6'd0, imm: 32'd0,
						bwb: 1'b0, binc: 16'd0};
				 t_s[5 * k + 1] = '{v: sh != 2'd0, op: UISA_SLLI, rd: r_rd[k], rs1: src, rs2: 6'd0,
						    imm: {30'd0, sh}, bwb: 1'b0, binc: 16'd0};
				 t_s[5 * k + 2] = '{v: 1'b1, op: UISA_ADDI, rd: r_rd[k], rs1: (sh != 2'd0) ? r_rd[k] : src,
						    rs2: 6'd0, imm: c + cadd, bwb: 1'b0, binc: 16'd0};
			      end
			    else
			      begin
				 t_s[5 * k] = '{v: !lng, op: UISA_SEXT16, rd: r_rd[k], rs1: r_x[k], rs2: 6'd0, imm: 32'd0,
						bwb: 1'b0, binc: 16'd0};
				 t_s[5 * k + 1] = '{v: 1'b1, op: sa, rd: r_rd[k], rs1: r_rs1[k], rs2: src, imm: 32'd0,
						    bwb: 1'b0, binc: 16'd0};
				 t_s[5 * k + 2] = '{v: cadd != 32'd0, op: UISA_ADDI, rd: r_rd[k], rs1: r_rd[k], rs2: 6'd0,
						    imm: cadd, bwb: 1'b0, binc: 16'd0};
			      end
			    t_s[5 * k + 3] = '{v: r_ifull[k] && (fiis != 3'd0), op: UISA_LD_32_GD, rd: r_rd[k], rs1: r_rd[k],
					       rs2: 6'd0, imm: r_bd[k], bwb: 1'b0, binc: 16'd0};
			 end
		       else if(fis)
			 begin
			    /* index suppressed: addi (no indirection) or ld */
			    t_s[5 * k] = '{v: 1'b1, op: (fiis == 3'd0) ? UISA_ADDI : UISA_LD_32_GD, rd: r_rd[k],
					   rs1: konst ? 6'd0 : r_rs1[k], rs2: 6'd0, imm: konst ? c + r_bd[k] : r_bd[k],
					   bwb: 1'b0, binc: 16'd0};
			 end
		       else
			 begin
			    /* post-indexed: [base + bd] + index; an index that is rd, or
			     * a word one, goes through a free temp (x27-x30) */
			    ftmp = 6'd0;
			    for(int r = 30; r >= 27; r--)
			      begin
				 tused = (6'(r) == r_rd[k]);
				 for(int i = 0; i < NI; i++)
				   begin
				      tused = tused || (r_iv[i] && ((r_rd[i] == 6'(r)) || (r_rs1[i] == 6'(r)) ||
								 (r_rs2[i] == 6'(r))));
				   end
				 if(!tused)
				   begin
				      ftmp = 6'(r);
				   end
			      end
			    if((!lng || (r_x[k] == r_rd[k])) && (ftmp == 6'd0))
			      begin
				 t_bad1 = 1'b1;   /* no free temp */
			      end
			    t_s[5 * k] = '{v: r_x[k] == r_rd[k], op: lng ? UISA_ADDI : UISA_SEXT16, rd: ftmp, rs1: r_x[k],
					   rs2: 6'd0, imm: 32'd0, bwb: 1'b0, binc: 16'd0};
			    t_s[5 * k + 1] = '{v: 1'b1, op: UISA_LD_32_GD, rd: r_rd[k], rs1: konst ? 6'd0 : r_rs1[k], rs2: 6'd0,
					       imm: konst ? c + r_bd[k] : r_bd[k], bwb: 1'b0, binc: 16'd0};
			    t_s[5 * k + 2] = '{v: !lng && (r_x[k] != r_rd[k]), op: UISA_SEXT16, rd: ftmp, rs1: r_x[k],
					       rs2: 6'd0, imm: 32'd0, bwb: 1'b0, binc: 16'd0};
			    t_s[5 * k + 3] = '{v: 1'b1, op: sa, rd: r_rd[k], rs1: r_rd[k],
					       rs2: (lng && (r_x[k] != r_rd[k])) ? r_x[k] : ftmp, imm: 32'd0, bwb: 1'b0,
					       binc: 16'd0};
			 end
		       t_s[5 * k + 4] = '{v: r_od[k] != 32'd0, op: UISA_ADDI, rd: r_rd[k], rs1: r_rd[k], rs2: 6'd0,
					  imm: r_od[k], bwb: 1'b0, binc: 16'd0};
		    end
		  else if(r_op[k] == UISA_GPCADDI)
		    begin
		       t_s[5 * k] = '{v: 1'b1, op: UISA_ADDI, rd: r_rd[k], rs1: 6'd0, rs2: 6'd0, imm: pc + b, bwb: 1'b0,
				      binc: 16'd0};
		    end
		  else if(r_op[k] == UISA_GPUSHR)
		    begin
		       t_bad1 = t_bad1 || (r_rd[k] != r_rs1[k]);
		       t_s[5 * k] = '{v: 1'b1, op: UISA_GPUSHR, rd: r_rs1[k], rs1: r_rs1[k], rs2: 6'd0, imm: pc + b, bwb: 1'b0,
				      binc: 16'd0};
		    end
		  /* (gen_pla68k.py's lowerer renamed the guest branches in the ROM:
		   * gbcc.t is jal, gbz / gbnz b.eq / b.ne, gb.u b.u, gbcc.<c> bcc.<c>) */
		  else if((r_op[k] == UISA_GBCC_T) || (r_op[k] == UISA_JAL))
		    begin
		       t_s[5 * k] = '{v: 1'b1, op: UISA_JAL, rd: 6'd0, rs1: 6'd0, rs2: 6'd0, imm: b, bwb: 1'b0, binc: 16'd0};
		       t_cls = BC_UNCOND;
		       t_direct = 1'b1;
		    end
		  else if((r_op[k] == UISA_GBZ) || (r_op[k] == UISA_GBNZ) || (r_op[k] == UISA_B_EQ) || (r_op[k] == UISA_B_NE))
		    begin
		       t_s[5 * k] = '{v: 1'b1, op: ((r_op[k] == UISA_GBNZ) || (r_op[k] == UISA_B_NE)) ? UISA_B_NE : UISA_B_EQ, rd: 6'd0, rs1: r_rs1[k],
				      rs2: 6'd0, imm: b, bwb: 1'b0, binc: 16'd0};
		       t_cls = BC_COND;
		       t_direct = 1'b1;
		    end
		  else if(r_op[k] == UISA_GJR)
		    begin
		       if(konst)
			 begin
			    t_s[5 * k] = '{v: 1'b1, op: UISA_JAL, rd: 6'd0, rs1: 6'd0, rs2: 6'd0, imm: r_imm[t_fold[k]] + b,
					   bwb: 1'b0, binc: 16'd0};
			    t_cls = BC_UNCOND;
			    t_direct = 1'b1;
			 end
		       else if(r_rs1[k] == 6'd0)
			 begin
			    t_s[5 * k] = '{v: 1'b1, op: UISA_JAL, rd: 6'd0, rs1: 6'd0, rs2: 6'd0, imm: b - pc, bwb: 1'b0,
					   binc: 16'd0};
			    t_cls = BC_UNCOND;
			    t_direct = 1'b1;
			 end
		       else
			 begin
			    t_s[5 * k] = '{v: 1'b1, op: UISA_GJR, rd: 6'd0, rs1: r_rs1[k], rs2: 6'd0, imm: b, bwb: 1'b0,
					   binc: 16'd0};
			    t_cls = t_fsp[k] ? BC_RET : BC_IND;
			    t_direct = 1'b0;
			 end
		    end
		  else if((r_op[k] == UISA_B_U) || ((r_op[k] >= UISA_GBCC_T) && (r_op[k] <= UISA_GBCC_LE)) ||
			  ((r_op[k] > UISA_BCC_T) && (r_op[k] <= uisa_op_t'(UISA_BCC_T + (UISA_GBCC_LE - UISA_GBCC_T)))))
		    begin
		       t_s[5 * k] = '{v: 1'b1, op: (r_op[k] >= UISA_GBCC_T) ? uisa_op_t'(UISA_BCC_T + (r_op[k] - UISA_GBCC_T)) :
				      r_op[k], rd: 6'd0, rs1: 6'd0,
				      rs2: 6'd0, imm: b, bwb: 1'b0, binc: 16'd0};
		       t_cls = BC_COND;
		       t_direct = 1'b1;
		    end
		  else if((r_op[k] >= UISA_GDB_T) && (r_op[k] <= UISA_GDB_LE))
		    begin
		       t_s[5 * k] = '{v: 1'b1, op: r_op[k], rd: r_rd[k], rs1: 6'd0, rs2: 6'd0, imm: b, bwb: 1'b0,
				      binc: 16'd0};
		       t_cls = BC_COND;
		       t_direct = 1'b1;
		    end
		  else if(t_at[k].cti != 4'd0)
		    begin
		       t_bad1 = 1'b1;   /* a uisa control transfer in a flow */
		    end
		  else
		    begin
		       t_s[5 * k] = '{v: 1'b1, op: r_op[k], rd: r_rd[k], rs1: r_rs1[k], rs2: r_rs2[k], imm: b, bwb: 1'b0,
				      binc: 16'd0};
		    end
	       end
	  end
	if(r_push)
	  begin
	     t_bad1 = t_bad1 || !((t_cls == BC_UNCOND) || (t_cls == BC_IND));
	     t_cls = BC_CALL;
	  end
     end
   uisa_dec_t t_lat[NO];
   always_comb
     begin
	for(int i = 0; i < NO; i++)
	  begin
	     t_lat[i] = uisa_attrs(t_l[i].op);
	  end
     end
   /* packed: slot s goes to its rank among the valid slots */
   always_comb
     begin
	logic [4:0] c[NI], b[NI];
	logic [4:0] c01, c23, c45, c05;
	/* each uop's slots, then the uops' starts (a tree, not a sum along the slots) */
	for(int k = 0; k < NI; k++)
	  begin
	     c[k] = 5'd0;
	     for(int m = 0; m < 5; m++)
	       begin
		  c[k] = c[k] + {4'd0, t_s[5 * k + m].v};
	       end
	  end
	c01 = c[0] + c[1];
	c23 = c[2] + c[3];
	c45 = c[4] + c[5];
	b[0] = 5'd0;
	b[1] = c[0];
	b[2] = c01;
	b[3] = c01 + c[2];
	b[4] = c01 + c23;
	b[5] = b[4] + c[4];
	c05 = b[4] + c45;
	t_n = int'(c05);
	for(int k = 0; k < NI; k++)
	  begin
	     for(int m = 0; m < 5; m++)
	       begin
		  t_rank[5 * k + m] = b[k];
		  for(int q = 0; q < m; q++)
		    begin
		       t_rank[5 * k + m] = t_rank[5 * k + m] + {4'd0, t_s[5 * k + q].v};
		    end
	       end
	  end
	for(int i = 0; i < NO; i++)
	  begin
	     t_l[i] = '0;
	     for(int s = 0; s < NS; s++)
	       begin
		  if(t_s[s].v && (t_rank[s] == 5'(i)))
		    begin
		       t_l[i] = t_s[s];
		    end
	       end
	  end
     end
   /* fold_bwb, inside the one ICQ instruction: a load / store and its
    * base's addi after it (post) or before it (pre) become the access with
    * bwb / binc */
   always_comb
     begin
	logic skip;
	skip = 1'b0;
	for(int i = 0; i < NO; i++)
	  begin
	     t_f[i] = '0;
	     if(t_l[i].v && !skip)
	       begin
		  if(!no_fold && (i + 1 < NO) && t_l[i + 1].v && fold_mem_ok(t_l[i].op, 1'b0) && fold_reg_ok(t_l[i].rs1) &&
		     !(t_lat[i].is_load && (t_l[i].rd == t_l[i].rs1)) && (t_l[i + 1].op == UISA_ADDI) &&
		     (t_l[i + 1].rd == t_l[i].rs1) && (t_l[i + 1].rs1 == t_l[i].rs1) && fold_imm_ok(t_l[i + 1].imm))
		    begin
		       t_f[i] = t_l[i];
		       t_f[i].bwb = 1'b1;
		       t_f[i].binc = t_l[i + 1].imm[15:0];
		       skip = 1'b1;
		    end
		  else if(!no_fold && (i + 1 < NO) && t_l[i + 1].v && fold_mem_ok(t_l[i + 1].op, 1'b0) && fold_reg_ok(t_l[i + 1].rs1) &&
			  (t_l[i].op == UISA_ADDI) && (t_l[i].rd == t_l[i + 1].rs1) && (t_l[i].rs1 == t_l[i + 1].rs1) &&
			  fold_imm_ok(t_l[i].imm) && (t_l[i + 1].rd != t_l[i + 1].rs1))
		    begin
		       t_f[i] = t_l[i + 1];
		       t_f[i].imm = t_l[i + 1].imm + t_l[i].imm;
		       t_f[i].bwb = 1'b1;
		       t_f[i].binc = t_l[i].imm[15:0];
		       skip = 1'b1;
		    end
		  else
		    begin
		       t_f[i] = t_l[i];
		    end
	       end
	     else
	       begin
		  skip = 1'b0;
	       end
	  end
     end
   /* packed again; the counts, the load-after-store check (before the fold) */
   always_comb
     begin
	int r;
	logic stored;
	r = 0;
	stored = 1'b0;
	t_bad2 = 1'b0;
	t_core = 0;
	t_core0 = 0;
	t_nst = 0;
	for(int i = 0; i < NO; i++)
	  begin
	     t_frank[i] = r;
	     r = r + (t_f[i].v ? 1 : 0);
	     if(t_f[i].v)
	       begin
		  t_core = t_core + (is_wb(t_f[i].op) ? 2 : 1);
	       end
	     if(t_l[i].v)
	       begin
		  t_bad2 = t_bad2 || (t_lat[i].is_load && !t_lat[i].is_store && stored);
		  stored = stored || t_lat[i].is_store;
		  t_core0 = t_core0 + (is_wb(t_l[i].op) ? 2 : 1);
		  t_nst = t_nst + (t_lat[i].is_store ? 1 : 0);
	       end
	  end
	t_nf = r;
	for(int i = 0; i < NL; i++)
	  begin
	     t_o[i] = '0;
	     for(int j = 0; j < NO; j++)
	       begin
		  if(t_f[j].v && (t_frank[j] == i))
		    begin
		       t_o[i] = t_f[j];
		    end
	       end
	  end
	/* the pieces: hand_over's greedy cut at 4 core uops (p1 lanes, the
	 * rest a second piece of at most 4) */
	begin
	   int c1, c2, k1;
	   logic open1;
	   c1 = 0;
	   c2 = 0;
	   k1 = 0;
	   open1 = 1'b1;
	   for(int i = 0; i < NL; i++)
	     begin
		if(i < t_nf)
		  begin
		     if(open1 && (c1 + (is_wb(t_o[i].op) ? 2 : 1) <= 4))
		       begin
			  c1 = c1 + (is_wb(t_o[i].op) ? 2 : 1);
			  k1 = i + 1;
		       end
		     else
		       begin
			  open1 = 1'b0;
			  c2 = c2 + (is_wb(t_o[i].op) ? 2 : 1);
		       end
		  end
	     end
	   t_p1 = 4'(k1);
	   /* (one ICQ instruction: chunk_flow cuts a flow of more than FLOW_MAX
	    * core uops or 6 stores, counted before the fold) */
	   xsel = r_same && r_x_sel;
	   xdef = r_same && r_x_def;
	   xfull = t_any;
	   /* N7f: a bitfield, DIVx.L, MOVE16 or FPU opword that select_flow leaves on its
	    * default flow (millicode) */
	   t_xdef = (t_xi != 10'd0) && (((op[15:11] == 5'b11101) && (op[7:6] == 2'b11)) || ((op & 16'hffc0) == 16'h4c40) ||
				    ((op & 16'hfff8) == 16'hf620) || ((op & 16'hffc0) == 16'hf200)) &&
		  !(t_xv_ok && (t_xd[15:12] != 4'd0));   /* (W0: a full-format index word too: gdec68k sizes it) */
	   t_ok = r_fit && (r_len != 4'd0) && !t_bad0 && !t_bad1 && !t_bad2 && !r_full && (t_nf >= 1) && (t_nf <= 8) && (c2 <= 4) &&
		(t_core0 <= 8) && (t_nst <= 6) && (t_n <= NO);
	   t_lmulti = (t_core0 > 8) || (t_nst > 6);
	   t_lok = r_fit && (r_len != 4'd0) && !t_bad0 && !t_bad1 && !t_bad2 && !r_full && (t_nf >= 1) && (t_nf <= NL) && (t_n <= NO);
	end
     end
   logic r_rdy, r_ok, r_lok, r_lmulti, r_direct;
   logic [4:0] r_n;
   logic [3:0] r_p1;
   logic [2:0] r_cls;
   uisa_op_t r_u_op[NL];
   logic [5:0] r_u_rd[NL], r_u_rs1[NL], r_u_rs2[NL];
   logic [31:0] r_u_imm[NL];
   logic r_u_bwb[NL];
   logic [15:0] r_u_binc[NL];
   always_ff@(posedge clk)
     begin
	r_rdy <= r_flow && held;
	r_ok <= t_ok;
	r_lok <= t_lok;
	r_lmulti <= t_lmulti;
	r_n <= 5'(t_nf);
	r_p1 <= t_p1;
	r_cls <= t_cls;
	r_direct <= t_direct;
	for(int i = 0; i < NL; i++)
	  begin
	     r_u_op[i] <= t_o[i].op;
	     r_u_rd[i] <= t_o[i].rd;
	     r_u_rs1[i] <= t_o[i].rs1;
	     r_u_rs2[i] <= t_o[i].rs2;
	     r_u_imm[i] <= t_o[i].imm;
	     r_u_bwb[i] <= t_o[i].bwb;
	     r_u_binc[i] <= t_o[i].binc;
	  end
     end
   assign rdy = r_rdy;
   assign ok = r_ok;
   assign lok = r_lok;
   assign lmulti = r_lmulti;
   assign n = r_n;
   assign p1 = r_p1;
   assign cls = r_cls;
   assign direct = r_direct;
   assign u_op = r_u_op;
   assign u_rd = r_u_rd;
   assign u_rs1 = r_u_rs1;
   assign u_rs2 = r_u_rs2;
   assign u_imm = r_u_imm;
   assign u_bwb = r_u_bwb;
   assign u_binc = r_u_binc;
endmodule

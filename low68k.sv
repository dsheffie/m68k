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
 * Anything else stays the model's.  Combinational (one cycle, as the
 * model's decode; timing deferred: the row reads are 7 ports here, the
 * fast path's ROM copies are 3 dual-port). */
module low68k(op, w, pc, base, len, no_fold, ok, lok, lmulti, xsel, xfull, xdef, xi, n, p1, u_op, u_rd, u_rs1, u_rs2, u_imm, u_bwb, u_binc, cls, direct);
   input logic [15:0] op;
   input logic [159:0] w;                /* the words at pc + 2 .. pc + 21: w[15:0] at pc + 2 */
   input logic [31:0] pc;
   input logic [PLA_ROW_A-1:0] base;
   input logic [2:0] len;
   input logic no_fold;                  /* S7 off (top.cc --no-fold, the default): no base-update fold */
   output logic ok;
   output logic lok;                     /* N8i: the lowering itself is good (at most 16 lanes): the long-flow engine's input */
   output logic lmulti;                  /* N8k: more than one ICQ instruction (chunk_flow cuts it: the long route) */
   output logic xsel;                    /* N6: an XSEL variant (the map's kind is millicode) */
   output logic xfull;                   /* a full-format index word (the length ROM's inc entries do not size them) */
   output logic xdef;                    /* N7f: an XSEL opword whose extension word picks no variant: its default routine */
   output logic [9:0] xi;                /* N8: its XSEL index + 1 (0: not an XSEL opword; mc68k_sym.vh mc_xdef_entry) */
   output logic [4:0] n;                 /* field uops (lanes), 1-16 (N8k: more than 8 only for the long-flow engine) */
   output logic [3:0] p1;                /* the first piece's lanes (n: one piece) */
   output uisa_pkg::uisa_op_t u_op[16];
   output logic [5:0] u_rd[16], u_rs1[16], u_rs2[16];
   output logic [31:0] u_imm[16];
   output logic u_bwb[16];
   output logic [15:0] u_binc[16];
   output logic [2:0] cls;               /* fe68k.cc BC_* of the last uop */
   output logic direct;

   import uisa_pkg::*;
   localparam BC_NONE = 3'd0, BC_COND = 3'd1, BC_UNCOND = 3'd2, BC_CALL = 3'd3, BC_RET = 3'd4, BC_IND = 3'd5;
   localparam NI = 14, NO = 22;   /* (N8k: XSEL variants of up to 14 rows) */
   localparam logic [5:0] TMP = 6'd31, A7 = 6'd47;

   /* the field rows at the core-row addresses (gen_frows68k.py: base is the
    * map's, which indexes the core rows) */
`ifndef PLA_FROWS_HEX
 `define PLA_FROWS_HEX "pla68k_frows.hex"
`endif
   logic [$bits(pla_row_t)-1:0] rows [0:(1 << PLA_ROW_A) - 1];   /* (plain vectors, as xrows) */
   initial $readmemh(`PLA_FROWS_HEX, rows);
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
   typedef struct packed {
      logic       idx;
      logic [9:0] op;
      logic [7:0] ik;
      logic [2:0] ioff;
      logic [2:0] rd_sel;
      logic [5:0] rd_c;
      logic [2:0] rs1_sel;
      logic [5:0] rs1_c;
      logic [2:0] rs2_sel;
      logic [5:0] rs2_c;
      logic [3:0] imm_sel;
      logic [31:0] imm_c;
   } xrow_t;
   logic [9:0] xidx [0:65535];
   logic [15:0] xdir [0:(1 << 14) - 1];
   logic [$bits(xrow_t)-1:0] xrows [0:(1 << PLA_ROW_A) - 1];   /* (plain vectors: Vivado's $readmemh takes no struct) */
   initial $readmemh(`PLA_XIDX_HEX, xidx);
   initial $readmemh(`PLA_XDIR_HEX, xdir);
   initial $readmemh(`PLA_XROWS_HEX, xrows);

   /* a writeback store (st.N.pre / .post: two core uops, fe68k_scope.hh core_uops) */
   function automatic logic is_wb(input uisa_op_t o);
      is_wb = (o >= UISA_ST_8_PRE_H) && (o <= UISA_ST_32_POST_GA);
   endfunction
   function automatic logic f_reads(input logic idx, input uisa_op_t o, input logic [5:0] rd, input logic [5:0] rs1,
				    input logic [5:0] rs2, input logic [5:0] x, input logic [5:0] r);
      uisa_dec_t a;
      a = uisa_attrs(o);
      f_reads = idx ? ((rs1 == r) || (x == r)) :
		((a.reads_rs1 && (rs1 == r)) || (a.reads_rs2 && (rs2 == r)) || (a.reads_rd && (rd == r)) ||
		 (is_wb(o) && (rs2 == r)));
   endfunction
   function automatic logic f_writes(input logic idx, input uisa_op_t o, input logic [5:0] rd, input logic [5:0] r);
      f_writes = idx ? (rd == r) : (uisa_attrs(o).writes_rd && (rd == r) && (r != 6'd0));
   endfunction
   function automatic logic is_temp(input logic [5:0] r);
      is_temp = (r >= 6'd27) && (r <= 6'd31);
   endfunction
   function automatic logic fold_mem_ok(input uisa_op_t o, input logic bwb);
      uisa_dec_t a;
      a = uisa_attrs(o);
      fold_mem_ok = (a.is_load != a.is_store) && !is_wb(o) && !a.reads_u && !a.writes_u && !bwb && !a.lock_begin &&
		    !a.lock_end && !a.is_probe && (a.cti == 4'd0);
   endfunction
   function automatic logic fold_reg_ok(input logic [5:0] r);
      fold_reg_ok = (r >= 6'd1) && (r <= 6'd47);
   endfunction
   function automatic logic fold_imm_ok(input logic [31:0] v);
      fold_imm_ok = ($signed(v) >= -32768) && ($signed(v) <= 32767);
   endfunction

   /* a lowered uop in a slot (valid, the fields, the base-update fold) */
   typedef struct packed {
      logic v;
      uisa_op_t op;
      logic [5:0] rd, rs1, rs2;
      logic [31:0] imm;
      logic bwb;
      logic [15:0] binc;
   } lslot_t;
   localparam NS = 5 * NI;   /* an input uop lowers to at most 5 (a pre-indexed full word with od) */
   localparam NL = 16;       /* lanes out (the one-chunk take uses 8: ok) */

   /* Machine::imm at the adjusted offset a (bytes from pc; the 11 words
    * from the opword: W[16 i +: 16] at pc + 2 i): pla_resolve's kinds, the
    * pc-relative ones from a */
   function automatic logic [31:0] resolve_at(input logic [7:0] ik, input logic [4:0] a, input logic [31:0] c,
					      input logic [175:0] W);
      logic [15:0] h, l;
      logic [31:0] s16, s8, l32, v;
      begin
	 h = (a[4:1] <= 4'd10) ? W[16 * a[4:1] +: 16] : 16'd0;
	 l = (a[4:1] + 4'd1 <= 4'd10) ? W[16 * (a[4:1] + 4'd1) +: 16] : 16'd0;
	 s16 = {{16{h[15]}}, h};
	 s8 = {{24{h[7]}}, h[7:0]};
	 l32 = {h, l};
	 case(ik[5:0])
	   6'd1, 6'd3, 6'd6: v = s16;
	   6'd2: v = s8;
	   6'd4, 6'd7: v = l32;
	   6'd5: v = {24'd0, h[7:0]};
	   6'd8: v = s16 + 32'd2;
	   6'd9: v = l32 + 32'd2;
	   6'd10: v = s16 + {27'd0, a};
	   6'd11: v = s8 + {27'd0, a};
	   /* the bitfield kinds (Machine::imm_at; BF_PACK(off, wid) = off | wid << 5) */
	   6'd12: v = {30'd0, h[10:9]};                                             /* bfb */
	   6'd13, 6'd14, 6'd15, 6'd16:                                              /* bfm1-4 */
	     v = {22'd0, h[4:0], 5'(6'd32 - {ik[2:0] - 3'd4, 3'd0} + {3'd0, h[8:6]})};
	   6'd17: v = {22'd0, h[4:0], h[10:6]};                                    /* bfr */
	   6'd18: v = {22'd0, h[4:0], 5'(6'd32 - ((h[4:0] == 5'd0) ? 6'd32 : {1'b0, h[4:0]}))};   /* bfi */
	   default: v = 32'd0;
	 endcase
	 if(ik[7])
	   begin
	      v = 32'd0 - v;
	   end
	 resolve_at = (ik[5:0] == 6'd0) ? c : v + c;
      end
   endfunction
   function automatic logic [15:0] word_at(input logic [4:0] a, input logic [175:0] W);
      word_at = (a[4:1] <= 4'd10) ? W[16 * a[4:1] +: 16] : 16'd0;
   endfunction
   /* Machine::full_disp_bytes: -1 a reserved word */
   function automatic int disp_bytes(input logic [15:0] x);
      int b;
      b = (x[5:4] == 2'd0) ? -1 : (x[5:4] == 2'd1) ? 0 : (x[5:4] == 2'd2) ? 2 : 4;
      if((b < 0) || x[3] || (x[2:0] == 3'd4) || (x[6] && (x[2:0] > 3'd3)))
	begin
	   disp_bytes = -1;
	end
      else
	begin
	   disp_bytes = b + ((x[1:0] == 2'd2) ? 2 : (x[1:0] == 2'd3) ? 4 : 0);
	end
   endfunction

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
   logic [4:0] t_fo[2];
   int t_fb[2], t_fn, t_fextra;
   logic t_push, t_full, t_resv;
   /* N6: the XSEL selection (uisa select_flow): the variant, its rows, the
    * extension word's registers */
   logic [9:0] t_xi;
   logic [3:0] t_xv;
   logic t_xv_ok, t_xsel;
   logic [15:0] t_xd, t_e;
   logic [5:0] t_xreg, t_xreg2;
   logic [3:0] t_len;
   /* lower's scan: fold_src (-1: none), from_sp, drop */
   int t_fold[NI];
   logic t_fsp[NI];
   logic t_drop[NI];
   logic t_bad0;
   /* the expansion: three slots per input uop, then packed (t_l, t_n) */
   lslot_t t_s[NS];
   int t_rank[NS];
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
   logic t_bad2;

   always_comb
     begin
	logic [4:0] bo, bw;
	logic [5:0] bn;
	t_e = w[15:0];
	t_xi = xidx[op];
	xi = t_xi;
	t_xv = 4'd0;
	t_xv_ok = 1'b0;
	t_xreg = 6'd0;
	t_xreg2 = 6'd0;
	bo = t_e[10:6];
	bw = t_e[4:0];
	bn = (6'({3'd0, bo[2:0]}) + ((bw == 5'd0) ? 6'd32 : 6'(bw)) + 6'd7) >> 3;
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
		  t_xv = ((bw == 5'd0) && (bo[2:0] == 3'd0)) ? 4'd4 : 4'(bn - 6'd1);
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
	t_xd = (t_xi != 10'd0) ? xdir[14'({t_xi - 10'd1, 4'd0}) + 14'(t_xv)] : 16'd0;
	t_xsel = (t_xi != 10'd0) && t_xv_ok && (t_xd[15:12] != 4'd0) && (t_xd[15:12] <= 4'(NI));
	t_len = t_xsel ? t_xd[15:12] : {1'b0, len};
     end
   /* an XSEL row as pla_sub's uop: sel 5 / 6 the extension word's registers */
   function automatic logic [5:0] xreg_of(input logic [2:0] sel, input logic [5:0] c, input logic [15:0] o,
					  input logic [5:0] x1, input logic [5:0] x2);
      xreg_of = (sel == 3'd5) ? x1 : (sel == 3'd6) ? x2 : pla_reg(sel, c, o);
   endfunction
   /* the field uops: the full-format scan (Machine::scan_full, in flow
    * order), then each uop's immediate and index word at its adjusted offset */
   always_comb
     begin
	logic [4:0] a, pp;
	logic [15:0] x, t_wa;
	int nb;
	xrow_t xr;
	xr = '0;
	t_wa = 16'd0;
	a = 5'd0;
	pp = 5'd0;
	x = 16'd0;
	nb = 0;
	for(int i = 0; i < 10; i++)
	  begin
	     t_words[16 * (i + 1) +: 16] = w[16 * i +: 16];
	  end
	t_words[15:0] = op;
	t_push = 1'b0;
	t_full = 1'b0;
	t_resv = 1'b0;
	t_fn = 0;
	t_fextra = 0;
	t_fo[0] = 5'd0;
	t_fo[1] = 5'd0;
	t_fb[0] = 0;
	t_fb[1] = 0;
	for(int k = 0; k < NI; k++)
	  begin
	     t_pu[k] = '0;
	     xr = xrow_t'(xrows[PLA_ROW_A'(t_xd[11:0] + 12'(k))]);
	     if(t_xsel)
	       begin
		  t_pu[k].idx = xr.idx;
		  t_pu[k].op = xr.op;
		  t_pu[k].rd = xreg_of(xr.rd_sel, xr.rd_c, op, t_xreg, t_xreg2);
		  t_pu[k].rs1 = xreg_of(xr.rs1_sel, xr.rs1_c, op, t_xreg, t_xreg2);
		  t_pu[k].rs2 = xreg_of(xr.rs2_sel, xr.rs2_c, op, t_xreg, t_xreg2);
		  t_pu[k].ik = xr.ik;
		  t_pu[k].ioff = xr.ioff;
		  t_pu[k].imm = (xr.imm_sel == 4'd0) ? xr.imm_c : pla_imm(xr.imm_sel, 8'd0, op);
	       end
	     else
	       begin
		  t_pu[k] = pla_sub(pla_row_t'(rows[PLA_ROW_A'(base + PLA_ROW_A'(k))]), op);
	       end
	     t_iv[k] = 4'(k) < t_len;
	     t_idx[k] = t_iv[k] && t_pu[k].idx;
	     t_op[k] = t_iv[k] ? uisa_op_t'(t_pu[k].op) : UISA_ILLEGAL;
	     t_rd[k] = t_pu[k].rd;
	     t_rs1[k] = t_pu[k].rs1;
	     t_rs2[k] = t_pu[k].rs2;
	     t_push = t_push || (t_iv[k] && !t_idx[k] && (t_op[k] == UISA_GPUSHR));
	  end
	/* scan_full */
	for(int k = 0; k < NI; k++)
	  begin
	     a = 5'(t_pu[k].ioff) + ((t_fn > 0) && (5'(t_pu[k].ioff) > t_fo[0]) ? 5'(t_fb[0]) : 5'd0) +
		 ((t_fn > 1) && (5'(t_pu[k].ioff) > t_fo[1]) ? 5'(t_fb[1]) : 5'd0);
	     x = word_at(a, t_words);
	     nb = disp_bytes(x);
	     if(t_idx[k] && (t_fn < 2) && x[8])
	       begin
		  t_resv = t_resv || (nb < 0);
		  if(t_fn == 0)
		    begin
		       t_fo[0] = 5'(t_pu[k].ioff);
		       t_fb[0] = (nb < 0) ? 0 : nb;
		    end
		  else
		    begin
		       t_fo[1] = 5'(t_pu[k].ioff);
		       t_fb[1] = (nb < 0) ? 0 : nb;
		    end
		  t_fn = t_fn + 1;
		  t_fextra = t_fextra + ((nb < 0) ? 0 : nb);
	       end
	  end
	/* the immediates and index words (Machine::imm, read_idx) */
	for(int k = 0; k < NI; k++)
	  begin
	     a = 5'(t_pu[k].ioff) + ((t_fn > 0) && (5'(t_pu[k].ioff) > t_fo[0]) ? 5'(t_fb[0]) : 5'd0) +
		 ((t_fn > 1) && (5'(t_pu[k].ioff) > t_fo[1]) ? 5'(t_fb[1]) : 5'd0);
	     t_ifull[k] = ((t_fn > 0) && (5'(t_pu[k].ioff) == t_fo[0])) || ((t_fn > 1) && (5'(t_pu[k].ioff) == t_fo[1]));
	     t_iw[k] = word_at(a, t_words);
	     t_x[k] = t_pu[k].idx ? (6'd32 + {2'd0, t_iw[k][15], t_iw[k][14:12]}) : 6'd63;
	     t_ifull[k] = t_ifull[k] && t_pu[k].idx;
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
	     if(t_pu[k].idx)
	       begin
		  t_imm[k] = 32'd0;
	       end
	     else if(((t_pu[k].ik[5:0] == 6'd2) || (t_pu[k].ik[5:0] == 6'd11)) &&
		     (((t_fn > 0) && (5'(t_pu[k].ioff) == t_fo[0])) || ((t_fn > 1) && (5'(t_pu[k].ioff) == t_fo[1]))))
	       begin
		  t_imm[k] = ((t_pu[k].ik[5:0] == 6'd11) ? {27'd0, a} : 32'd0) + t_pu[k].imm;
	       end
	     else
	       begin
		  t_imm[k] = resolve_at(t_pu[k].ik, a, t_pu[k].imm, t_words);
	       end
	     if(!t_pu[k].idx && (t_op[k] == UISA_GPUSHR))
	       begin
		  t_imm[k] = t_imm[k] + 32'(t_fextra);
	       end
	     /* (a bitfield's byte offset: Machine::imm, ik bit 6, not on a constant) */
	     if(!t_pu[k].idx && t_pu[k].ik[6] && (t_pu[k].ik[5:0] != 6'd0))
	       begin
		  t_imm[k] = t_imm[k] + {30'd0, w[10:9]};
	       end
	  end
	t_full = t_resv;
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
		  if((j < k) && t_iv[k] && (t_idx[j] ? (t_rd[j] == t_rs1[k]) :
					    (uisa_attrs(t_op[j]).writes_rd && (t_rd[j] == t_rs1[k]) && (t_rd[j] != 6'd0))))
		    begin
		       t_fold[k] = (!t_idx[j] && (t_op[j] == UISA_GPCADDI)) ? j : -1;
		       t_fsp[k] = !t_idx[j] && uisa_attrs(t_op[j]).is_load && !uisa_attrs(t_op[j]).is_store &&
				  (t_rs1[j] == A7);
		    end
	       end
	     if(!(t_idx[k] || (t_op[k] == UISA_GJR)))
	       begin
		  t_fold[k] = -1;
	       end
	     if(t_iv[k] && t_push && ((t_rd[k] == TMP) || (t_rs1[k] == TMP) || (t_rs2[k] == TMP)))
	       begin
		  t_bad0 = 1'b1;
	       end
	     if(t_iv[k] && !t_idx[k] && (uisa_attrs(t_op[k]).cti != 4'd0) && (4'(k) != t_len - 4'd1))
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
		  tr = t_rd[j];
		  if(t_iv[k] && (t_fold[k] == j) && is_temp(tr))
		    begin
		       for(int i = 0; i < NI; i++)
			 begin
			    if((i > j) && t_iv[i] && !seen && !stop)
			      begin
				 if(i == k)
				   begin
				      stop = f_writes(t_idx[i], t_op[i], t_rd[i], tr);
				   end
				 else
				   begin
				      seen = f_reads(t_idx[i], t_op[i], t_rd[i], t_rs1[i], t_rs2[i], t_x[i], tr);
				      stop = f_writes(t_idx[i], t_op[i], t_rd[i], tr);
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
	     b = t_imm[k];
	     konst = (t_fold[k] >= 0);
	     c = konst ? pc + t_imm[t_fold[k]] : 32'd0;
	     lng = t_iw[k][11];
	     sh = t_iw[k][10:9];
	     sa = (sh == 2'd0) ? UISA_ADD : (sh == 2'd1) ? UISA_SH1ADD : (sh == 2'd2) ? UISA_SH2ADD : UISA_SH3ADD;
	     src = lng ? t_x[k] : t_rd[k];
	     if(t_iv[k] && !t_drop[k])
	       begin
		  if(t_idx[k])
		    begin
		       /* lower_idx: rd = (C | rs1) + Xn * scale, or a full word's forms */
		       for(int i = 0; i < NI; i++)
			 begin
			    if((i > k) && t_idx[i] && (t_x[i] == t_rd[k]))
			      begin
				 t_bad1 = 1'b1;
			      end
			 end
		       fbs = t_ifull[k] && t_iw[k][7];
		       fis = t_ifull[k] && t_iw[k][6];
		       fiis = t_ifull[k] ? t_iw[k][2:0] : 3'd0;
		       if(fbs)
			 begin
			    konst = 1'b1;
			    c = 32'd0;
			 end
		       if(!konst && (t_rd[k] == t_rs1[k]))
			 begin
			    t_bad1 = 1'b1;
			 end
		       cadd = (t_ifull[k] && (fiis == 3'd0)) ? t_bd[k] : 32'd0;
		       if(!t_ifull[k] || (!fis && (fiis < 3'd4)))
			 begin
			    /* base_plus_x(cadd), then (pre-indexed) the load */
			    if(konst)
			      begin
				 t_s[5 * k] = '{v: !lng, op: UISA_SEXT16, rd: t_rd[k], rs1: t_x[k], rs2: 6'd0, imm: 32'd0,
						bwb: 1'b0, binc: 16'd0};
				 t_s[5 * k + 1] = '{v: sh != 2'd0, op: UISA_SLLI, rd: t_rd[k], rs1: src, rs2: 6'd0,
						    imm: {30'd0, sh}, bwb: 1'b0, binc: 16'd0};
				 t_s[5 * k + 2] = '{v: 1'b1, op: UISA_ADDI, rd: t_rd[k], rs1: (sh != 2'd0) ? t_rd[k] : src,
						    rs2: 6'd0, imm: c + cadd, bwb: 1'b0, binc: 16'd0};
			      end
			    else
			      begin
				 t_s[5 * k] = '{v: !lng, op: UISA_SEXT16, rd: t_rd[k], rs1: t_x[k], rs2: 6'd0, imm: 32'd0,
						bwb: 1'b0, binc: 16'd0};
				 t_s[5 * k + 1] = '{v: 1'b1, op: sa, rd: t_rd[k], rs1: t_rs1[k], rs2: src, imm: 32'd0,
						    bwb: 1'b0, binc: 16'd0};
				 t_s[5 * k + 2] = '{v: cadd != 32'd0, op: UISA_ADDI, rd: t_rd[k], rs1: t_rd[k], rs2: 6'd0,
						    imm: cadd, bwb: 1'b0, binc: 16'd0};
			      end
			    t_s[5 * k + 3] = '{v: t_ifull[k] && (fiis != 3'd0), op: UISA_LD_32_GD, rd: t_rd[k], rs1: t_rd[k],
					       rs2: 6'd0, imm: t_bd[k], bwb: 1'b0, binc: 16'd0};
			 end
		       else if(fis)
			 begin
			    /* index suppressed: addi (no indirection) or ld */
			    t_s[5 * k] = '{v: 1'b1, op: (fiis == 3'd0) ? UISA_ADDI : UISA_LD_32_GD, rd: t_rd[k],
					   rs1: konst ? 6'd0 : t_rs1[k], rs2: 6'd0, imm: konst ? c + t_bd[k] : t_bd[k],
					   bwb: 1'b0, binc: 16'd0};
			 end
		       else
			 begin
			    /* post-indexed: [base + bd] + index; an index that is rd, or
			     * a word one, goes through a free temp (x27-x30) */
			    ftmp = 6'd0;
			    for(int r = 30; r >= 27; r--)
			      begin
				 tused = (6'(r) == t_rd[k]);
				 for(int i = 0; i < NI; i++)
				   begin
				      tused = tused || (t_iv[i] && ((t_rd[i] == 6'(r)) || (t_rs1[i] == 6'(r)) ||
								 (t_rs2[i] == 6'(r))));
				   end
				 if(!tused)
				   begin
				      ftmp = 6'(r);
				   end
			      end
			    if((!lng || (t_x[k] == t_rd[k])) && (ftmp == 6'd0))
			      begin
				 t_bad1 = 1'b1;   /* no free temp */
			      end
			    t_s[5 * k] = '{v: t_x[k] == t_rd[k], op: lng ? UISA_ADDI : UISA_SEXT16, rd: ftmp, rs1: t_x[k],
					   rs2: 6'd0, imm: 32'd0, bwb: 1'b0, binc: 16'd0};
			    t_s[5 * k + 1] = '{v: 1'b1, op: UISA_LD_32_GD, rd: t_rd[k], rs1: konst ? 6'd0 : t_rs1[k], rs2: 6'd0,
					       imm: konst ? c + t_bd[k] : t_bd[k], bwb: 1'b0, binc: 16'd0};
			    t_s[5 * k + 2] = '{v: !lng && (t_x[k] != t_rd[k]), op: UISA_SEXT16, rd: ftmp, rs1: t_x[k],
					       rs2: 6'd0, imm: 32'd0, bwb: 1'b0, binc: 16'd0};
			    t_s[5 * k + 3] = '{v: 1'b1, op: sa, rd: t_rd[k], rs1: t_rd[k],
					       rs2: (lng && (t_x[k] != t_rd[k])) ? t_x[k] : ftmp, imm: 32'd0, bwb: 1'b0,
					       binc: 16'd0};
			 end
		       t_s[5 * k + 4] = '{v: t_od[k] != 32'd0, op: UISA_ADDI, rd: t_rd[k], rs1: t_rd[k], rs2: 6'd0,
					  imm: t_od[k], bwb: 1'b0, binc: 16'd0};
		    end
		  else if(t_op[k] == UISA_GPCADDI)
		    begin
		       t_s[5 * k] = '{v: 1'b1, op: UISA_ADDI, rd: t_rd[k], rs1: 6'd0, rs2: 6'd0, imm: pc + b, bwb: 1'b0,
				      binc: 16'd0};
		    end
		  else if(t_op[k] == UISA_GPUSHR)
		    begin
		       t_bad1 = t_bad1 || (t_rd[k] != t_rs1[k]);
		       t_s[5 * k] = '{v: 1'b1, op: UISA_ADDI, rd: TMP, rs1: 6'd0, rs2: 6'd0, imm: pc + b, bwb: 1'b0,
				      binc: 16'd0};
		       t_s[5 * k + 1] = '{v: 1'b1, op: UISA_ST_32_PRE_GD, rd: t_rs1[k], rs1: t_rs1[k], rs2: TMP,
					  imm: 32'hfffffffc, bwb: 1'b0, binc: 16'd0};
		    end
		  /* (gen_pla68k.py's lowerer renamed the guest branches in the ROM:
		   * gbcc.t is jal, gbz / gbnz b.eq / b.ne, gbcc.<c> bcc.<c>) */
		  else if((t_op[k] == UISA_GBCC_T) || (t_op[k] == UISA_JAL))
		    begin
		       t_s[5 * k] = '{v: 1'b1, op: UISA_JAL, rd: 6'd0, rs1: 6'd0, rs2: 6'd0, imm: b, bwb: 1'b0, binc: 16'd0};
		       t_cls = BC_UNCOND;
		       t_direct = 1'b1;
		    end
		  else if((t_op[k] == UISA_GBZ) || (t_op[k] == UISA_GBNZ) || (t_op[k] == UISA_B_EQ) || (t_op[k] == UISA_B_NE))
		    begin
		       t_s[5 * k] = '{v: 1'b1, op: ((t_op[k] == UISA_GBNZ) || (t_op[k] == UISA_B_NE)) ? UISA_B_NE : UISA_B_EQ, rd: 6'd0, rs1: t_rs1[k],
				      rs2: 6'd0, imm: b, bwb: 1'b0, binc: 16'd0};
		       t_cls = BC_COND;
		       t_direct = 1'b1;
		    end
		  else if(t_op[k] == UISA_GJR)
		    begin
		       if(konst)
			 begin
			    t_s[5 * k] = '{v: 1'b1, op: UISA_JAL, rd: 6'd0, rs1: 6'd0, rs2: 6'd0, imm: t_imm[t_fold[k]] + b,
					   bwb: 1'b0, binc: 16'd0};
			    t_cls = BC_UNCOND;
			    t_direct = 1'b1;
			 end
		       else if(t_rs1[k] == 6'd0)
			 begin
			    t_s[5 * k] = '{v: 1'b1, op: UISA_JAL, rd: 6'd0, rs1: 6'd0, rs2: 6'd0, imm: b - pc, bwb: 1'b0,
					   binc: 16'd0};
			    t_cls = BC_UNCOND;
			    t_direct = 1'b1;
			 end
		       else
			 begin
			    t_s[5 * k] = '{v: 1'b1, op: UISA_GJR, rd: 6'd0, rs1: t_rs1[k], rs2: 6'd0, imm: b, bwb: 1'b0,
					   binc: 16'd0};
			    t_cls = t_fsp[k] ? BC_RET : BC_IND;
			    t_direct = 1'b0;
			 end
		    end
		  else if(((t_op[k] >= UISA_GBCC_T) && (t_op[k] <= UISA_GBCC_LE)) ||
			  ((t_op[k] > UISA_BCC_T) && (t_op[k] <= uisa_op_t'(UISA_BCC_T + (UISA_GBCC_LE - UISA_GBCC_T)))))
		    begin
		       t_s[5 * k] = '{v: 1'b1, op: (t_op[k] >= UISA_GBCC_T) ? uisa_op_t'(UISA_BCC_T + (t_op[k] - UISA_GBCC_T)) :
				      t_op[k], rd: 6'd0, rs1: 6'd0,
				      rs2: 6'd0, imm: b, bwb: 1'b0, binc: 16'd0};
		       t_cls = BC_COND;
		       t_direct = 1'b1;
		    end
		  else if(uisa_attrs(t_op[k]).cti != 4'd0)
		    begin
		       t_bad1 = 1'b1;   /* a uisa control transfer in a flow */
		    end
		  else
		    begin
		       t_s[5 * k] = '{v: 1'b1, op: t_op[k], rd: t_rd[k], rs1: t_rs1[k], rs2: t_rs2[k], imm: b, bwb: 1'b0,
				      binc: 16'd0};
		    end
	       end
	  end
	if(t_push)
	  begin
	     t_bad1 = t_bad1 || !((t_cls == BC_UNCOND) || (t_cls == BC_IND));
	     t_cls = BC_CALL;
	  end
     end
   /* packed: slot s goes to its rank among the valid slots */
   always_comb
     begin
	int r;
	r = 0;
	for(int s = 0; s < NS; s++)
	  begin
	     t_rank[s] = r;
	     r = r + (t_s[s].v ? 1 : 0);
	  end
	t_n = r;
	for(int i = 0; i < NO; i++)
	  begin
	     t_l[i] = '0;
	     for(int s = 0; s < NS; s++)
	       begin
		  if(t_s[s].v && (t_rank[s] == i))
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
		     !(uisa_attrs(t_l[i].op).is_load && (t_l[i].rd == t_l[i].rs1)) && (t_l[i + 1].op == UISA_ADDI) &&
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
		  t_bad2 = t_bad2 || (uisa_attrs(t_l[i].op).is_load && !uisa_attrs(t_l[i].op).is_store && stored);
		  stored = stored || uisa_attrs(t_l[i].op).is_store;
		  t_core0 = t_core0 + (is_wb(t_l[i].op) ? 2 : 1);
		  t_nst = t_nst + (uisa_attrs(t_l[i].op).is_store ? 1 : 0);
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
	     u_op[i] = t_o[i].op;
	     u_rd[i] = t_o[i].rd;
	     u_rs1[i] = t_o[i].rs1;
	     u_rs2[i] = t_o[i].rs2;
	     u_imm[i] = t_o[i].imm;
	     u_bwb[i] = t_o[i].bwb;
	     u_binc[i] = t_o[i].binc;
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
	   p1 = 4'(k1);
	   /* (one ICQ instruction: chunk_flow cuts a flow of more than FLOW_MAX
	    * core uops or 6 stores, counted before the fold) */
	   xsel = t_xsel;
	   xfull = (t_fn != 0);
	   /* N7f: a bitfield, DIVx.L or MOVE16 that select_flow leaves on its
	    * default flow (millicode), and no full-format index word at pc + 4
	    * (its EA's, which the length ROM does not size for these opwords) */
	   xdef = (t_xi != 10'd0) && (((op[15:11] == 5'b11101) && (op[7:6] == 2'b11)) || ((op & 16'hffc0) == 16'h4c40) ||
				    ((op & 16'hfff8) == 16'hf620)) &&
		  !(t_xv_ok && (t_xd[15:12] != 4'd0)) &&
		  !(((op[5:3] == 3'd6) || (op[5:0] == 6'b111011)) && w[24] && ((op & 16'hfff8) != 16'hf620));
	   ok = (t_len != 4'd0) && !t_bad0 && !t_bad1 && !t_bad2 && !t_full && (t_nf >= 1) && (t_nf <= 8) && (c2 <= 4) &&
		(t_core0 <= 8) && (t_nst <= 6) && (t_n <= NO);
	   lmulti = (t_core0 > 8) || (t_nst > 6);
	   lok = (t_len != 4'd0) && !t_bad0 && !t_bad1 && !t_bad2 && !t_full && (t_nf >= 1) && (t_nf <= NL) && (t_n <= NO);
	end
	n = 5'(t_nf);
	cls = t_cls;
	direct = t_direct;
     end
endmodule

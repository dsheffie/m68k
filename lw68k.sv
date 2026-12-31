`include "machine.vh"
`include "rob.vh"
`include "uop.vh"
`include "fe_seq.vh"
`include "pla68k_imm.vh"

/* lw68k: N9 step 2 (docs/FE68K.md "N9 step 2") -- the row walker: low68k's
 * lowering (fe68k_scope.hh lower) as a sequential machine, for the flows
 * the one-cycle low68k does not take (more than 6 rows or 8 lanes, an XSEL
 * variant of 7-14 rows) and for every long-flow engine input (a flow of
 * more than one ICQ instruction, an MA re-run).  It reads one PLA row a
 * cycle from its own copy of the row ROMs (registered: block RAM), then
 * makes low68k's passes over the rows one row a cycle:
 *   RD    the row (pla_sub, or the XSEL row), scan_full's offsets, gpushr;
 *   IMM   the immediate and index word at the row's adjusted offset, and
 *         the fold source (a gpcaddi this flow set) and from_sp;
 *   DROP  a folded gpcaddi of a temp nothing else reads (only when one is);
 *   EXP   the row's slots (lower_idx's forms), one lane a cycle out.
 * Then done holds the verdict (lok, lmulti) and the lanes for d_pc until
 * the next start or a flush.  Its flows keep their base updates' addis (no S7
 * fold), as the long-flow engine's do.
 *
 * About 3 cycles a row. */
module lw68k(clk, reset, flush, start, s_op, s_w, s_pc, s_base, s_len, s_xsel, s_xd, s_xreg, s_xreg2, s_xfop,
	     busy, done, d_pc, lok, lmulti, n, u);
   input logic clk;
   input logic reset;
   input logic flush;
   input logic start;                    /* lower the instruction at s_pc (drops any lowering) */
   input logic [15:0] s_op;
   input logic [159:0] s_w;              /* the words at pc + 2 .. pc + 21 (low68k's w) */
   input logic [31:0] s_pc;
   input logic [PLA_ROW_A:0] s_base;     /* {bank, the map's base}: gen_frows68k.py */
   input logic [2:0] s_len;
   input logic s_xsel;                   /* an XSEL variant (low68k xsel): its rows are s_xd's */
   input logic [15:0] s_xd;
   input logic [5:0] s_xreg, s_xreg2;
   input logic [11:0] s_xfop;
   output logic busy;
   output logic done;                    /* the verdict and lanes are d_pc's */
   output logic [31:0] d_pc;
   output logic lok;                     /* low68k's lok: the lowering is good, at most 16 lanes */
   output logic lmulti;                  /* more than one ICQ instruction (chunk_flow cuts it) */
   output logic [4:0] n;
   output lfe_u_t u[16];

   import uisa_pkg::*;
`include "low68k_fn.vh"
   localparam NI = 14, NL = 16;
   localparam BC_NONE = 3'd0, BC_COND = 3'd1, BC_UNCOND = 3'd2, BC_CALL = 3'd3, BC_RET = 3'd4, BC_IND = 3'd5;
   localparam logic [5:0] TMP = 6'd31, A7 = 6'd47;

`ifndef PLA_FROWS_HEX
 `define PLA_FROWS_HEX "pla68k_frows.hex"
`endif
`ifndef PLA_XROWS_HEX
 `define PLA_XROWS_HEX "pla68k_xrows.hex"
`endif
   logic [$bits(pla_row_t)-1:0] rows [0:(2 << PLA_ROW_A) - 1];
   logic [$bits(xrow_t)-1:0] xrows [0:(1 << PLA_ROW_A) - 1];
   initial $readmemh(`PLA_FROWS_HEX, rows);
   initial $readmemh(`PLA_XROWS_HEX, xrows);

   typedef enum logic [2:0] {S_IDLE, S_RD, S_IMM, S_DROP, S_EXP, S_DONE} st_t;

   st_t r_st, n_st;
   logic [3:0] r_k, n_k;                 /* the row */
   logic [2:0] r_m, n_m;                 /* the row's next slot (EXP) */
   /* the instruction */
   logic [15:0] r_op, n_op;
   logic [159:0] r_w, n_w;
   logic [31:0] r_pc, n_pc;
   logic [PLA_ROW_A:0] r_base, n_base;
   logic [3:0] r_len, n_len;
   logic r_xsel, n_xsel;
   logic [5:0] r_xreg, n_xreg, r_xreg2, n_xreg2;
   logic [11:0] r_xfop, n_xfop;
   /* the row ROMs' read (registered) */
   logic [PLA_ROW_A:0] t_ra;
   logic [$bits(pla_row_t)-1:0] r_prow;
   logic [$bits(xrow_t)-1:0] r_pxrow;
   /* the rows */
   pla_uop_t r_pu[NI], n_pu[NI];
   pla_uop_t r_pk;                       /* r_pu[r_k], for S_IMM */
   logic [15:0] r_iw[NI], n_iw[NI];
   logic [5:0] r_x[NI], n_x[NI];
   logic r_ifull[NI], n_ifull[NI];
   logic [31:0] r_bd[NI], n_bd[NI], r_od[NI], n_od[NI], r_imm[NI], n_imm[NI];
   logic r_fv[NI], n_fv[NI];             /* (fold_src >= 0) */
   logic [3:0] r_fj[NI], n_fj[NI];       /* (fold_src) */
   logic r_fsp[NI], n_fsp[NI];
   logic r_drop[NI], n_drop[NI];
   logic r_fany, n_fany;                 /* a row folds one (else no DROP pass) */
   /* scan_full */
   logic [1:0] r_fn, n_fn;
   logic [4:0] r_fo[2], n_fo[2], r_fb[2], n_fb[2];
   logic [5:0] r_fextra, n_fextra;
   logic r_resv, n_resv, r_push, n_push;
   /* the verdict */
   logic r_bad, n_bad, r_stored, n_stored;
   logic [2:0] r_cls, n_cls;
   logic [4:0] r_n, n_n;                 /* the lanes (saturating: more than 16 is not lok) */
   logic [5:0] r_core, n_core, r_nst, n_nst;
   lfe_u_t r_u[NL], n_u[NL];
   logic r_lok, n_lok, r_lmulti, n_lmulti;

   logic [175:0] t_words;
   pla_uop_t t_pu;
   xrow_t t_xr;
   lslot_t t_s[5];
   logic t_sbad;
   logic [2:0] t_scls;
   logic [2:0] t_nm;
   logic t_nmv, t_more;

   assign busy = (r_st != S_IDLE) && (r_st != S_DONE);
   assign done = (r_st == S_DONE);
   assign d_pc = r_pc;
   assign lok = r_lok;
   assign lmulti = r_lmulti;
   assign n = r_n;
   always_comb
     begin
	for(int i = 0; i < NL; i++)
	  begin
	     u[i] = r_u[i];
	  end
     end

   function automatic logic [4:0] adj_off(input logic [3:0] ioff, input logic [1:0] fn, input logic [4:0] fo0,
					  input logic [4:0] fb0, input logic [4:0] fo1, input logic [4:0] fb1);
      adj_off = 5'(ioff) + (((fn > 2'd0) && (5'(ioff) > fo0)) ? fb0 : 5'd0) + (((fn > 2'd1) && (5'(ioff) > fo1)) ? fb1 : 5'd0);
   endfunction
   function automatic logic r_valid(input int i, input logic [3:0] len);
      r_valid = (4'(i) < len);
   endfunction

   /* the slots of row k (low68k's expansion, for one row) */
   always_comb
     begin
	logic konst, lng, fbs, fis, tused;
	logic [1:0] sh;
	logic [5:0] src, ftmp;
	logic [31:0] c, b, cadd;
	logic [2:0] fiis;
	uisa_op_t sa, opk;
	uisa_dec_t opat;
	pla_uop_t pk;
	int k;
	k = int'(r_k);
	pk = r_pu[k];
	opk = uisa_op_t'(pk.op);
	opat = uisa_attrs(opk);
	for(int m = 0; m < 5; m++)
	  begin
	     t_s[m] = '0;
	  end
	t_sbad = 1'b0;
	t_scls = r_cls;
	b = r_imm[k];
	konst = r_fv[k];
	c = konst ? r_pc + r_imm[r_fj[k]] : 32'd0;
	lng = r_iw[k][11];
	sh = r_iw[k][10:9];
	sa = (sh == 2'd0) ? UISA_ADD : (sh == 2'd1) ? UISA_SH1ADD : (sh == 2'd2) ? UISA_SH2ADD : UISA_SH3ADD;
	src = lng ? r_x[k] : pk.rd;
	fbs = 1'b0;
	fis = 1'b0;
	fiis = 3'd0;
	cadd = 32'd0;
	ftmp = 6'd0;
	tused = 1'b0;
	if(r_valid(k, r_len) && !r_drop[k])
	  begin
	     if(pk.idx)
	       begin
		  for(int i = 0; i < NI; i++)
		    begin
		       if((i > k) && r_valid(i, r_len) && r_pu[i].idx && (r_x[i] == pk.rd))
			 begin
			    t_sbad = 1'b1;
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
		  if(!konst && (pk.rd == pk.rs1))
		    begin
		       t_sbad = 1'b1;
		    end
		  cadd = (r_ifull[k] && (fiis == 3'd0)) ? r_bd[k] : 32'd0;
		  if(!r_ifull[k] || (!fis && (fiis < 3'd4)))
		    begin
		       if(konst)
			 begin
			    t_s[0] = '{v: !lng, op: UISA_SEXT16, rd: pk.rd, rs1: r_x[k], rs2: 6'd0, imm: 32'd0, bwb: 1'b0, binc: 16'd0};
			    t_s[1] = '{v: sh != 2'd0, op: UISA_SLLI, rd: pk.rd, rs1: src, rs2: 6'd0, imm: {30'd0, sh}, bwb: 1'b0,
				       binc: 16'd0};
			    t_s[2] = '{v: 1'b1, op: UISA_ADDI, rd: pk.rd, rs1: (sh != 2'd0) ? pk.rd : src, rs2: 6'd0, imm: c + cadd,
				       bwb: 1'b0, binc: 16'd0};
			 end
		       else
			 begin
			    t_s[0] = '{v: !lng, op: UISA_SEXT16, rd: pk.rd, rs1: r_x[k], rs2: 6'd0, imm: 32'd0, bwb: 1'b0, binc: 16'd0};
			    t_s[1] = '{v: 1'b1, op: sa, rd: pk.rd, rs1: pk.rs1, rs2: src, imm: 32'd0, bwb: 1'b0, binc: 16'd0};
			    t_s[2] = '{v: cadd != 32'd0, op: UISA_ADDI, rd: pk.rd, rs1: pk.rd, rs2: 6'd0, imm: cadd, bwb: 1'b0,
				       binc: 16'd0};
			 end
		       t_s[3] = '{v: r_ifull[k] && (fiis != 3'd0), op: UISA_LD_32_GD, rd: pk.rd, rs1: pk.rd, rs2: 6'd0,
				  imm: r_bd[k], bwb: 1'b0, binc: 16'd0};
		    end
		  else if(fis)
		    begin
		       t_s[0] = '{v: 1'b1, op: (fiis == 3'd0) ? UISA_ADDI : UISA_LD_32_GD, rd: pk.rd, rs1: konst ? 6'd0 : pk.rs1,
				  rs2: 6'd0, imm: konst ? c + r_bd[k] : r_bd[k], bwb: 1'b0, binc: 16'd0};
		    end
		  else
		    begin
		       for(int r = 30; r >= 27; r--)
			 begin
			    tused = (6'(r) == pk.rd);
			    for(int i = 0; i < NI; i++)
			      begin
				 tused = tused || (r_valid(i, r_len) && ((r_pu[i].rd == 6'(r)) || (r_pu[i].rs1 == 6'(r)) ||
									  (r_pu[i].rs2 == 6'(r))));
			      end
			    if(!tused)
			      begin
				 ftmp = 6'(r);
			      end
			 end
		       if((!lng || (r_x[k] == pk.rd)) && (ftmp == 6'd0))
			 begin
			    t_sbad = 1'b1;
			 end
		       t_s[0] = '{v: r_x[k] == pk.rd, op: lng ? UISA_ADDI : UISA_SEXT16, rd: ftmp, rs1: r_x[k], rs2: 6'd0,
				  imm: 32'd0, bwb: 1'b0, binc: 16'd0};
		       t_s[1] = '{v: 1'b1, op: UISA_LD_32_GD, rd: pk.rd, rs1: konst ? 6'd0 : pk.rs1, rs2: 6'd0,
				  imm: konst ? c + r_bd[k] : r_bd[k], bwb: 1'b0, binc: 16'd0};
		       t_s[2] = '{v: !lng && (r_x[k] != pk.rd), op: UISA_SEXT16, rd: ftmp, rs1: r_x[k], rs2: 6'd0, imm: 32'd0,
				  bwb: 1'b0, binc: 16'd0};
		       t_s[3] = '{v: 1'b1, op: sa, rd: pk.rd, rs1: pk.rd, rs2: (lng && (r_x[k] != pk.rd)) ? r_x[k] : ftmp,
				  imm: 32'd0, bwb: 1'b0, binc: 16'd0};
		    end
		  t_s[4] = '{v: r_od[k] != 32'd0, op: UISA_ADDI, rd: pk.rd, rs1: pk.rd, rs2: 6'd0, imm: r_od[k], bwb: 1'b0,
			     binc: 16'd0};
	       end
	     else if(opk == UISA_GPCADDI)
	       begin
		  t_s[0] = '{v: 1'b1, op: UISA_ADDI, rd: pk.rd, rs1: 6'd0, rs2: 6'd0, imm: r_pc + b, bwb: 1'b0, binc: 16'd0};
	       end
	     else if(opk == UISA_GPUSHR)
	       begin
		  t_sbad = (pk.rd != pk.rs1);
		  t_s[0] = '{v: 1'b1, op: UISA_GPUSHR, rd: pk.rs1, rs1: pk.rs1, rs2: 6'd0, imm: r_pc + b, bwb: 1'b0,
			     binc: 16'd0};
	       end
	     else if((opk == UISA_GBCC_T) || (opk == UISA_JAL))
	       begin
		  t_s[0] = '{v: 1'b1, op: UISA_JAL, rd: 6'd0, rs1: 6'd0, rs2: 6'd0, imm: b, bwb: 1'b0, binc: 16'd0};
		  t_scls = BC_UNCOND;
	       end
	     else if((opk == UISA_GBZ) || (opk == UISA_GBNZ) || (opk == UISA_B_EQ) || (opk == UISA_B_NE))
	       begin
		  t_s[0] = '{v: 1'b1, op: ((opk == UISA_GBNZ) || (opk == UISA_B_NE)) ? UISA_B_NE : UISA_B_EQ, rd: 6'd0, rs1: pk.rs1,
			     rs2: 6'd0, imm: b, bwb: 1'b0, binc: 16'd0};
		  t_scls = BC_COND;
	       end
	     else if(opk == UISA_GJR)
	       begin
		  if(konst)
		    begin
		       t_s[0] = '{v: 1'b1, op: UISA_JAL, rd: 6'd0, rs1: 6'd0, rs2: 6'd0, imm: r_imm[r_fj[k]] + b, bwb: 1'b0,
				  binc: 16'd0};
		       t_scls = BC_UNCOND;
		    end
		  else if(pk.rs1 == 6'd0)
		    begin
		       t_s[0] = '{v: 1'b1, op: UISA_JAL, rd: 6'd0, rs1: 6'd0, rs2: 6'd0, imm: b - r_pc, bwb: 1'b0, binc: 16'd0};
		       t_scls = BC_UNCOND;
		    end
		  else
		    begin
		       t_s[0] = '{v: 1'b1, op: UISA_GJR, rd: 6'd0, rs1: pk.rs1, rs2: 6'd0, imm: b, bwb: 1'b0, binc: 16'd0};
		       t_scls = r_fsp[k] ? BC_RET : BC_IND;
		    end
	       end
	     else if((opk == UISA_B_U) || ((opk >= UISA_GBCC_T) && (opk <= UISA_GBCC_LE)) ||
		     ((opk > UISA_BCC_T) && (opk <= uisa_op_t'(UISA_BCC_T + (UISA_GBCC_LE - UISA_GBCC_T)))))
	       begin
		  t_s[0] = '{v: 1'b1, op: (opk >= UISA_GBCC_T) ? uisa_op_t'(UISA_BCC_T + (opk - UISA_GBCC_T)) : opk, rd: 6'd0,
			     rs1: 6'd0, rs2: 6'd0, imm: b, bwb: 1'b0, binc: 16'd0};
		  t_scls = BC_COND;
	       end
	     else if((opk >= UISA_GDB_T) && (opk <= UISA_GDB_LE))
	       begin
		  t_s[0] = '{v: 1'b1, op: opk, rd: pk.rd, rs1: 6'd0, rs2: 6'd0, imm: b, bwb: 1'b0, binc: 16'd0};
		  t_scls = BC_COND;
	       end
	     else if(opat.cti != 4'd0)
	       begin
		  t_sbad = 1'b1;
	       end
	     else
	       begin
		  t_s[0] = '{v: 1'b1, op: opk, rd: pk.rd, rs1: pk.rs1, rs2: pk.rs2, imm: b, bwb: 1'b0, binc: 16'd0};
	       end
	  end
	/* the row's next valid slot at or after r_m */
	t_nmv = 1'b0;
	t_nm = 3'd0;
	t_more = 1'b0;
	for(int m = 4; m >= 0; m--)
	  begin
	     if((3'(m) >= r_m) && t_s[m].v)
	       begin
		  t_more = t_nmv;   /* (one after it, already seen) */
		  t_nmv = 1'b1;
		  t_nm = 3'(m);
	       end
	  end
     end

   /* (the rows' attributes: in a variable first, low68k.sv t_at) */
   uisa_dec_t t_at[NI];
   always_comb
     begin
	for(int i = 0; i < NI; i++)
	  begin
	     t_at[i] = uisa_attrs(uisa_op_t'(r_pu[i].op));
	  end
     end
   always_comb
     begin
	logic [4:0] a, pp;
	logic [15:0] x, wa;
	logic [3:0] klast;
	logic kv, seen, stop;
	logic [5:0] tr;
	int nb, k;
	lslot_t sl;
	uisa_dec_t at;
	n_st = r_st;
	n_k = r_k;
	n_m = r_m;
	n_op = r_op;
	n_w = r_w;
	n_pc = r_pc;
	n_base = r_base;
	n_len = r_len;
	n_xsel = r_xsel;
	n_xreg = r_xreg;
	n_xreg2 = r_xreg2;
	n_xfop = r_xfop;
	n_pu = r_pu;
	n_iw = r_iw;
	n_x = r_x;
	n_ifull = r_ifull;
	n_bd = r_bd;
	n_od = r_od;
	n_imm = r_imm;
	n_fv = r_fv;
	n_fj = r_fj;
	n_fsp = r_fsp;
	n_drop = r_drop;
	n_fany = r_fany;
	n_fn = r_fn;
	n_fo = r_fo;
	n_fb = r_fb;
	n_fextra = r_fextra;
	n_resv = r_resv;
	n_push = r_push;
	n_bad = r_bad;
	n_stored = r_stored;
	n_cls = r_cls;
	n_n = r_n;
	n_core = r_core;
	n_nst = r_nst;
	n_u = r_u;
	n_lok = r_lok;
	n_lmulti = r_lmulti;
	t_words = {r_w, r_op};
	k = int'(r_k);
	a = 5'd0;
	pp = 5'd0;
	x = 16'd0;
	wa = 16'd0;
	nb = 0;
	klast = 4'd0;
	kv = 1'b0;
	seen = 1'b0;
	stop = 1'b0;
	tr = 6'd0;
	sl = '0;
	at = uisa_attrs(UISA_ADD);
	/* the row a row-ROM read brings (RD) */
	t_xr = xrow_t'(r_pxrow);
	if(r_xsel)
	  begin
	     t_pu = '0;
	     t_pu.idx = t_xr.idx;
	     t_pu.op = t_xr.op;
	     t_pu.rd = xreg_of(t_xr.rd_sel, t_xr.rd_c, r_op, r_xreg, r_xreg2);
	     t_pu.rs1 = xreg_of(t_xr.rs1_sel, t_xr.rs1_c, r_op, r_xreg, r_xreg2);
	     t_pu.rs2 = xreg_of(t_xr.rs2_sel, t_xr.rs2_c, r_op, r_xreg, r_xreg2);
	     t_pu.ik = t_xr.ik;
	     t_pu.ioff = t_xr.ioff;
	     t_pu.imm = (t_xr.imm_sel == 4'd0) ? t_xr.imm_c : pla_imm(t_xr.imm_sel, 8'd0, r_op);
	     t_pu = fpop_sub(t_pu, r_xfop);
	  end
	else
	  begin
	     t_pu = pla_sub(pla_row_t'(r_prow), r_op);
	  end
	/* the read address: the next row */
	t_ra = r_base + (PLA_ROW_A+1)'(r_k) + (PLA_ROW_A+1)'(1);
	case(r_st)
	  S_RD:
	    begin
	       n_pu[k] = t_pu;
	       n_push = r_push || (!t_pu.idx && (uisa_op_t'(t_pu.op) == UISA_GPUSHR));
	       a = adj_off(t_pu.ioff, r_fn, r_fo[0], r_fb[0], r_fo[1], r_fb[1]);
	       x = word_at(a, t_words);
	       nb = disp_bytes(x);
	       if(t_pu.idx && (r_fn < 2'd2) && x[8])
		 begin
		    n_resv = r_resv || (nb < 0);
		    n_fo[r_fn[0]] = 5'(t_pu.ioff);
		    n_fb[r_fn[0]] = (nb < 0) ? 5'd0 : 5'(nb);
		    n_fn = r_fn + 2'd1;
		    n_fextra = r_fextra + ((nb < 0) ? 6'd0 : 6'(nb));
		 end
	       n_k = r_k + 4'd1;
	       if(r_k + 4'd1 == r_len)
		 begin
		    n_k = 4'd0;
		    n_st = S_IMM;
		 end
	    end
	  S_IMM:
	    begin
	       a = adj_off(r_pk.ioff, r_fn, r_fo[0], r_fb[0], r_fo[1], r_fb[1]);
	       n_ifull[k] = r_pk.idx && (((r_fn > 2'd0) && (5'(r_pk.ioff) == r_fo[0])) ||
					   ((r_fn > 2'd1) && (5'(r_pk.ioff) == r_fo[1])));
	       n_iw[k] = word_at(a, t_words);
	       n_x[k] = r_pk.idx ? (6'd32 + {2'd0, n_iw[k][15], n_iw[k][14:12]}) : 6'd63;
	       pp = a + 5'd2;
	       n_bd[k] = 32'd0;
	       n_od[k] = 32'd0;
	       if(n_iw[k][5:4] == 2'd2)
		 begin
		    wa = word_at(pp, t_words);
		    n_bd[k] = {{16{wa[15]}}, wa};
		    pp = pp + 5'd2;
		 end
	       else if(n_iw[k][5:4] == 2'd3)
		 begin
		    n_bd[k] = {word_at(pp, t_words), word_at(pp + 5'd2, t_words)};
		    pp = pp + 5'd4;
		 end
	       if(n_iw[k][2:0] != 3'd0)
		 begin
		    if(n_iw[k][1:0] == 2'd2)
		      begin
			 wa = word_at(pp, t_words);
			 n_od[k] = {{16{wa[15]}}, wa};
		      end
		    else if(n_iw[k][1:0] == 2'd3)
		      begin
			 n_od[k] = {word_at(pp, t_words), word_at(pp + 5'd2, t_words)};
		      end
		 end
	       if(!n_ifull[k])
		 begin
		    n_bd[k] = 32'd0;
		    n_od[k] = 32'd0;
		 end
	       if(r_pk.idx)
		 begin
		    n_imm[k] = 32'd0;
		 end
	       else if(((r_pk.ik[5:0] == 6'd2) || (r_pk.ik[5:0] == 6'd11)) &&
		       (((r_fn > 2'd0) && (5'(r_pk.ioff) == r_fo[0])) || ((r_fn > 2'd1) && (5'(r_pk.ioff) == r_fo[1]))))
		 begin
		    n_imm[k] = ((r_pk.ik[5:0] == 6'd11) ? {27'd0, a} : 32'd0) + r_pk.imm;
		 end
	       else
		 begin
		    n_imm[k] = resolve_at(r_pk.ik, a, r_pk.imm, t_words);
		 end
	       if(!r_pk.idx && (uisa_op_t'(r_pk.op) == UISA_GPUSHR))
		 begin
		    n_imm[k] = n_imm[k] + 32'(r_fextra);
		 end
	       if(!r_pk.idx && r_pk.ik[6] && (r_pk.ik[5:0] != 6'd0))
		 begin
		    n_imm[k] = n_imm[k] + {30'd0, r_w[10:9]};
		 end
	       /* SCAN, beside it: the rows (RD) are all in */
	       n_fv[k] = 1'b0;
	       n_fj[k] = 4'd0;
	       n_fsp[k] = 1'b0;
	       for(int j = 0; j < NI; j++)
		 begin
		    if((j < k) && (r_pu[j].idx ? (r_pu[j].rd == r_pu[k].rs1) :
				   (t_at[j].writes_rd && (r_pu[j].rd == r_pu[k].rs1) &&
				    (r_pu[j].rd != 6'd0))))
		      begin
			 n_fv[k] = !r_pu[j].idx && (uisa_op_t'(r_pu[j].op) == UISA_GPCADDI);
			 n_fj[k] = 4'(j);
			 n_fsp[k] = !r_pu[j].idx && t_at[j].is_load &&
				    !t_at[j].is_store && (r_pu[j].rs1 == A7);
		      end
		 end
	       if(!(r_pu[k].idx || (uisa_op_t'(r_pu[k].op) == UISA_GJR)))
		 begin
		    n_fv[k] = 1'b0;
		 end
	       if(r_push && ((r_pu[k].rd == TMP) || (r_pu[k].rs1 == TMP) || (r_pu[k].rs2 == TMP)))
		 begin
		    n_bad = 1'b1;
		 end
	       if(!r_pu[k].idx && (t_at[k].cti != 4'd0) && (r_k != r_len - 4'd1))
		 begin
		    n_bad = 1'b1;   /* a branch that is not the last uop */
		 end
	       n_fany = r_fany || n_fv[k];
	       n_k = r_k + 4'd1;
	       if(r_k + 4'd1 == r_len)
		 begin
		    n_k = 4'd0;
		    n_st = n_fany ? S_DROP : S_EXP;
		 end
	    end
	  S_DROP:
	    begin
	       /* j = r_k: the last row k folding it (low68k's loop: the last k wins) */
	       tr = r_pu[k].rd;
	       for(int q = 0; q < NI; q++)
		 begin
		    if(r_valid(q, r_len) && r_fv[q] && (r_fj[q] == r_k) && is_temp(tr))
		      begin
			 klast = 4'(q);
			 kv = 1'b1;
		      end
		 end
	       for(int i = 0; i < NI; i++)
		 begin
		    if((i > k) && r_valid(i, r_len) && !seen && !stop)
		      begin
			 if(4'(i) == klast)
			   begin
			      stop = f_writes(r_pu[i].idx, uisa_op_t'(r_pu[i].op), r_pu[i].rd, tr);
			   end
			 else
			   begin
			      seen = f_reads(r_pu[i].idx, uisa_op_t'(r_pu[i].op), r_pu[i].rd, r_pu[i].rs1, r_pu[i].rs2, r_x[i], tr);
			      stop = f_writes(r_pu[i].idx, uisa_op_t'(r_pu[i].op), r_pu[i].rd, tr);
			   end
		      end
		 end
	       n_drop[k] = kv && !seen;
	       n_k = r_k + 4'd1;
	       if(r_k + 4'd1 == r_len)
		 begin
		    n_k = 4'd0;
		    n_m = 3'd0;
		    n_st = S_EXP;
		 end
	    end
	  S_EXP:
	    begin
	       n_bad = r_bad || t_sbad;
	       n_cls = t_scls;
	       if(t_nmv)
		 begin
		    sl = t_s[t_nm];
		    at = uisa_attrs(sl.op);
		    if(r_n < 5'(NL))
		      begin
			 n_u[r_n[3:0]] = '{op: sl.op, rd: sl.rd, rs1: sl.rs1, rs2: sl.rs2, imm: sl.imm, mis: 4'd0};
		      end
		    n_n = (r_n == 5'd31) ? r_n : r_n + 5'd1;
		    n_bad = r_bad || t_sbad || (at.is_load && !at.is_store && r_stored);
		    n_stored = r_stored || at.is_store;
		    n_core = r_core + (is_wb(sl.op) ? 6'd2 : 6'd1);
		    n_nst = r_nst + (at.is_store ? 6'd1 : 6'd0);
		    n_m = t_nm + 3'd1;
		 end
	       if(!t_more)
		 begin
		    n_m = 3'd0;
		    n_k = r_k + 4'd1;
		    if(r_k + 4'd1 == r_len)
		      begin
			 n_k = 4'd0;
			 n_st = S_DONE;
		      end
		 end
	       if(n_st == S_DONE)
		 begin
		    /* (a gpushr's call: its jump is the flow's last uop) */
		    if(r_push)
		      begin
			 n_bad = n_bad || !((n_cls == BC_UNCOND) || (n_cls == BC_IND));
			 n_cls = BC_CALL;
		      end
		    n_lok = !r_resv && !n_bad && (n_n >= 5'd1) && (n_n <= 5'(NL));
		    n_lmulti = (n_core > 6'd8) || (n_nst > 6'd6);
		 end
	    end
	  default:
	    begin
	    end
	endcase
	if(start)
	  begin
	     n_op = s_op;
	     n_w = s_w;
	     n_pc = s_pc;
	     n_base = s_xsel ? {1'b0, s_xd[PLA_ROW_A-1:0]} : s_base;
	     n_len = s_xsel ? s_xd[15:12] : {1'b0, s_len};
	     n_xsel = s_xsel;
	     n_xreg = s_xreg;
	     n_xreg2 = s_xreg2;
	     n_xfop = s_xfop;
	     t_ra = s_xsel ? {1'b0, s_xd[PLA_ROW_A-1:0]} : s_base;
	     n_k = 4'd0;
	     n_m = 3'd0;
	     n_fn = 2'd0;
	     n_fo[0] = 5'd0;
	     n_fo[1] = 5'd0;
	     n_fb[0] = 5'd0;
	     n_fb[1] = 5'd0;
	     n_fextra = 6'd0;
	     n_resv = 1'b0;
	     n_push = 1'b0;
	     n_fany = 1'b0;
	     for(int i = 0; i < NI; i++)
	       begin
		  n_drop[i] = 1'b0;
	       end
	     n_bad = 1'b0;
	     n_stored = 1'b0;
	     n_cls = BC_NONE;
	     n_n = 5'd0;
	     n_core = 6'd0;
	     n_nst = 6'd0;
	     n_lok = 1'b0;
	     n_lmulti = 1'b0;
	     n_st = (n_len == 4'd0) ? S_DONE : S_RD;
	  end
	if(flush)
	  begin
	     n_st = S_IDLE;
	  end
     end

   always_ff@(posedge clk)
     begin
	r_prow <= rows[t_ra];
	r_pxrow <= xrows[t_ra[PLA_ROW_A-1:0]];
     end

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_st <= S_IDLE;
	  end
	else
	  begin
	     r_st <= n_st;
	  end
	r_k <= n_k;
	r_m <= n_m;
	r_op <= n_op;
	r_w <= n_w;
	r_pc <= n_pc;
	r_base <= n_base;
	r_len <= n_len;
	r_xsel <= n_xsel;
	r_xreg <= n_xreg;
	r_xreg2 <= n_xreg2;
	r_xfop <= n_xfop;
	r_pu <= n_pu;
	r_iw <= n_iw;
	r_x <= n_x;
	r_ifull <= n_ifull;
	r_bd <= n_bd;
	r_od <= n_od;
	r_imm <= n_imm;
	r_pk <= n_pu[n_k];
	r_fv <= n_fv;
	r_fj <= n_fj;
	r_fsp <= n_fsp;
	r_drop <= n_drop;
	r_fany <= n_fany;
	r_fn <= n_fn;
	r_fo <= n_fo;
	r_fb <= n_fb;
	r_fextra <= n_fextra;
	r_resv <= n_resv;
	r_push <= n_push;
	r_bad <= n_bad;
	r_stored <= n_stored;
	r_cls <= n_cls;
	r_n <= n_n;
	r_core <= n_core;
	r_nst <= n_nst;
	r_u <= n_u;
	r_lok <= n_lok;
	r_lmulti <= n_lmulti;
     end
`ifdef VERILATOR
   always_ff@(posedge clk)
     begin
	if(!reset && (r_st == S_IMM) && (r_pk != r_pu[r_k]))
	  begin
	     $display("lw68k: r_pk is not row %0d", r_k);
	     $stop;
	  end
     end
`endif
endmodule

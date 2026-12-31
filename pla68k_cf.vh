`ifndef __pla68k_cf_vh__
`define __pla68k_cf_vh__

/* Core-form PLA rows (docs/FE68K_RTL.md "Core-form rows").  A row of the
 * core-row ROM (pla68k_crows.sv) is one CORE uop of a PLA template: what
 * uisa_uop.sv makes of the template's field uop, computed when the ROM is
 * built (pla_tests/gen_cf.cc runs uisa_uop over every row and every opword of
 * its class), so decode only fills in what the instruction supplies.  A
 * writeback store's field uop is two rows (the store, then wb2: its base
 * update).  Templates are laid end to end, overlapping where they share rows,
 * and the PLA map's base is the template's first core row.
 *
 *   f      the field row (pla68k.vh pla_row_t): the register and immediate
 *          substitution (pla_sub, pla_resolve), and the field uop for the
 *          Verilator checks
 *   t      the core uop with the instruction's parts zeroed (cf_strip)
 *   r_*    a register field of t from the instruction: 1 rd, 2 rs1, 3 rs2
 *          (0: t's own, a constant)
 *   i_*    imm / jmp_imm / binc from the resolved immediate (imm[15:0],
 *          imm[31:16], imm[15:0])
 *   pser   a BTB false hit (the prediction on a non-branch) serializes it:
 *          serializing_op and br_type BT_NOTBR, as uisa_uop's
 *   wb2    the second uop of a writeback store
 *   xk     T2 (FE68K.md "T"): half of a brief index word's expansion, from
 *          the word at the row's ioff (pla_xword), shNadd the scale's add /
 *          sh1add / sh2add / sh3add.  A .W index: 1 sext16 rd, Xn (Xn in
 *          srcA), 2 shNadd rd, rs1, rd.  A .L index (lower_idx's one uop):
 *          1 shNadd rd, rs1, Xn (Xn in srcB), 2 a nop (add x0, x0, x0).
 *          gen_cf probes them as sext16 rd, rs1 and add rd, rs1, rd.
 *          T4: a full-format word with a .L index (no memory indirection,
 *          index not suppressed) is a template's full variant, at its base
 *          + 4096, with 3 in place of 2, as lower_idx lowers it
 *          (fe68k_scope.hh): a register base, 1 shNadd rd, rs1, Xn and 3
 *          addi rd, rd, bd (bd from the words after the index word), a nop
 *          when bd is 0; a suppressed base (BS, lower_idx's constant 0), 1
 *          slli rd, Xn, scale, a nop when the scale is 1, and 3 addi rd,
 *          rd, bd -- addi rd, Xn, bd when the scale is 1.  dec68k skips the
 *          nop row (pla_xnop): one at most
 *          An idx whose temp only the load after it reads is no row: the
 *          load is indexed (uop.vh idx), 4 for a brief word, 5 for a full
 *          one (bd its displacement, no base when BS)
 *   ipc    T2: the immediate is pc-relative lowering's (fe68k_scope.hh
 *          lower): 1 the pc added (gpcaddi, and the data a gpushr stores),
 *          2 the pc subtracted (gjr x0, b's jal x0, b - pc) */
typedef struct packed {
   pla_row_t   f;
   logic       wb2;
   logic       pser;
   logic [1:0] r_srcA;
   logic [1:0] r_srcB;
   logic [1:0] r_srcC;
   logic [1:0] r_srcD;
   logic [1:0] r_dst;
   logic [1:0] r_bdst;
   logic       i_imm;
   logic       i_jmp;
   logic       i_binc;
   logic [2:0] xk;
   logic [1:0] ipc;
   uop_t       t;
} pla_crow_t;

/* T2: an idx row's index word (the extension word at its ioff, as
 * pla_resolve reads one), its index register (d0-a7: x32-x47) and the
 * uisa ops of its two rows */
function automatic logic [15:0] pla_xword(input logic [2:0] ioff, input logic [15:0] op, input logic [63:0] w);
   logic [79:0] words;
   begin
      words = {w, op};
      pla_xword = words[16 * {1'b0, ioff[2:1]} +: 16];
   end
endfunction
/* T4: a full-format index word's base displacement, from the words after
 * it (BD SIZE, bits 5:4: 2 a word, 3 a long, else none) */
function automatic logic [31:0] pla_xbd(input logic [2:0] ioff, input logic [15:0] op, input logic [63:0] w,
				       input logic [15:0] x);
   logic [95:0] words;
   logic [2:0] hi, li;
   logic [15:0] h, l;
   begin
      words = {16'd0, w, op};
      hi = {1'b0, ioff[2:1]} + 3'd1;
      li = hi + 3'd1;
      h = words[16 * hi +: 16];
      l = words[16 * li +: 16];
      pla_xbd = (x[5:4] == 2'd3) ? {h, l} : (x[5:4] == 2'd2) ? {{16{h[15]}}, h} : 32'd0;
   end
endfunction
/* T4: a full word's suppressed base (BS) */
function automatic logic pla_xbs(input logic [15:0] x);
   pla_xbs = x[8] && x[7];
endfunction
/* T2 / T4: an idx row that is no uop (dec68k skips it): a brief .L index's
 * 2; a full word's 1 for a suppressed base and scale 1, its 3 for a register
 * base and bd 0 (bd: pla_xbd) */
function automatic logic pla_xnop(input logic [2:0] xk, input logic [15:0] x, input logic [31:0] bd);
   pla_xnop = ((xk == 3'd2) && x[11]) || ((xk == 3'd1) && pla_xbs(x) && (x[10:9] == 2'd0)) ||
	      ((xk == 3'd3) && !pla_xbs(x) && (bd == 32'd0));
endfunction
function automatic logic [5:0] pla_xreg(input logic [15:0] x);
   pla_xreg = 6'd32 + {2'd0, x[15], x[14:12]};
endfunction
function automatic uisa_pkg::uisa_op_t pla_xop(input logic [2:0] xk, input logic [15:0] x);
   uisa_pkg::uisa_op_t sa;
   begin
      case(x[10:9])
	2'd0: sa = uisa_pkg::UISA_ADD;
	2'd1: sa = uisa_pkg::UISA_SH1ADD;
	2'd2: sa = uisa_pkg::UISA_SH2ADD;
	default: sa = uisa_pkg::UISA_SH3ADD;
      endcase
      if((xk == 3'd1) && pla_xbs(x))
	pla_xop = uisa_pkg::UISA_SLLI;   /* (T4) */
      else if(xk == 3'd1)
	pla_xop = x[11] ? sa : uisa_pkg::UISA_SEXT16;
      else
	pla_xop = x[11] ? uisa_pkg::UISA_ADD : sa;
   end
endfunction

/* T3 (FE68K.md "T"): an XSEL variant as a PLA record.  Its field rows
 * (gen_xpla68k.py) name the extension word's registers with two more
 * selects: 5 its bits 14:12, 6 its bits 2:0, as Dn (G_XREG / G_XREG2) */
function automatic pla_uop_t pla_xsub(input pla_row_t r, input logic [15:0] op, input logic [15:0] e);
   pla_uop_t u;
   begin
      u = pla_sub(r, op);
      if(r.rd_sel == 3'd5) u.rd = 6'd32 + {3'd0, e[14:12]};
      if(r.rd_sel == 3'd6) u.rd = 6'd32 + {3'd0, e[2:0]};
      if(r.rs1_sel == 3'd5) u.rs1 = 6'd32 + {3'd0, e[14:12]};
      if(r.rs1_sel == 3'd6) u.rs1 = 6'd32 + {3'd0, e[2:0]};
      if(r.rs2_sel == 3'd5) u.rs2 = 6'd32 + {3'd0, e[14:12]};
      if(r.rs2_sel == 3'd6) u.rs2 = 6'd32 + {3'd0, e[2:0]};
      pla_xsub = u;
   end
endfunction

/* A core slot: one core uop of a raw-queue entry, as decode writes it into
 * the core's queue (docs/FE68K_RTL.md "Core-form rows").  Every entry is core
 * slots: a PLA entry's are filled from its core rows at decode (pla_cfill); a
 * slow-path piece's (today the C++ model's, which fe.sv runs through
 * uisa_uop as it hands them over -- the long-flow and millicode ROMs it
 * stands in for would hold them core form) are stored.  What only decode
 * knows is filled in there (fe.sv cs_fill), by pk:
 *   1 call   the return-stack register 50 + csp, or the overflow stop
 *   2 ret    50 + csp - 1, or the underflow stop
 *   3 rdg / wrg (rdg set)  the replay with the guest register index, when
 *            it is latched for this uop (gidx): rd / rs2 / wr_rd are its
 *            operands
 * u's flow bits are the packer's (set_flow): eoi / iend / stop / mc / mis here.
 * v: a slow-path piece's slot holds a uop (N9: its lanes are at fixed slots,
 * so one may be empty); a PLA entry's lanes are its clen rows.
 * Verilator only: fl is the field uop the slot came from (part 1: uisa_uop's
 * uop_wb of it), fv its first slot -- for the model's shadow and the check
 * that every slot is uisa_uop's core uop. */
typedef struct packed {
   uop_t       u;
   logic       eoi;
   logic       iend;
   logic       stop;   /* B5: uop.vh m68k_stop (a C++ piece's: fe68k.cc fuop.stop) */
   logic       t0_trc;   /* uop.vh t0_trc, t0_br (a routine's gexit) */
   logic       t0_br;
   logic       mc;
   logic [3:0] mis;
   logic [1:0] pk;
   logic       rdg;
   logic [5:0] rd;
   logic [5:0] rs2;
   logic       wr_rd;
   logic       v;      /* N9: a C++ piece's slot is filled (its pieces may leave a slot empty) */
`ifdef VERILATOR
   fe_lane_t   fl;
   logic       fv;
   logic       part;
   logic       pstop;   /* a PLA-only stop in place of the entry (dec68k.sv) */
`endif
} fe_cslot_t;

localparam logic [1:0] PK_NONE = 2'd0, PK_CALL = 2'd1, PK_RET = 2'd2, PK_GIDX = 2'd3;

/* S7: a core row that is a plain access with its base's addi folded in
 * (gen_cf: the row's immediate is the addi's; uop.vh bdst), and one whose
 * access is at the base itself (post).  For dec68k's check: a writeback
 * store's bdst is its own field uop's */
function automatic logic cf_bwb(input pla_crow_t c);
   cf_bwb = c.t.bdst_valid && !((c.f.op >= 10'(uisa_pkg::UISA_ST_8_PRE_H)) && (c.f.op <= 10'(uisa_pkg::UISA_ST_32_POST_GA)));
endfunction
function automatic logic cf_post(input pla_crow_t c);
   cf_post = cf_bwb(c) && !c.i_imm && (c.t.imm == '0);
endfunction

/* a decode stop (uisa_uop.sv): op II with the stop code tt, nothing read
 * or written; a call at depth 4 / a ret at depth 0 (fe.sv), and PLA-only
 * mode's stop (dec68k.sv) */
function automatic uop_t cf_stop(input uop_t u, input uisa_pkg::uisa_op_t op, input logic [7:0] tt);
   uop_t x;
   begin
      x = u;
      x.op = II;
      x.uisa_op = op;
      x.imm = {8'd0, tt};
      x.jmp_imm = '0;
      x.srcA = '0;
      x.dst = '0;
      x.srcA_valid = 1'b0;
      x.srcB_valid = 1'b0;
      x.dst_valid = 1'b0;
      x.srcD_valid = 1'b0;
      x.flags_src_valid = 1'b0;
      x.flags_dst_valid = 1'b0;
      x.x_src_valid = 1'b0;
      x.x_dst_valid = 1'b0;
      x.u_src_valid = 1'b0;
      x.u_dst_valid = 1'b0;
      x.is_int = 1'b0;
      x.is_br = 1'b0;
      x.br_type = BT_NONE;
      x.serializing_op = 1'b0;
      x.is_mem = 1'b0;
      x.is_store = 1'b0;
      x.bdst_valid = 1'b0;
      cf_stop = x;
   end
endfunction

/* keep: the register / immediate fields that stay (bit 0 srcA .. 5 bdst,
 * 6 imm, 7 jmp_imm, 8 binc); the instruction's pc, prediction and flow bits
 * never do */
function automatic uop_t cf_strip(input uop_t u, input logic [8:0] keep);
   uop_t x;
   begin
      x = u;
      x.pc = '0;
      x.npc = '0;
      x.pred_target = '0;
      x.br_pred = 1'b0;
      x.bpu_idx = '0;
      x.frec = '0;
      x.rob_ptr = '0;
      x.eoi = 1'b0;
      x.in_flow = 1'b0;
      x.flow_nf = 1'b0;
      x.mc = 1'b0;
      x.insn_end = 1'b0;
      x.mis = '0;
`ifdef VERILATOR
      x.raw_insn = '0;
      x.clear_id = '0;
`endif
`ifdef ENABLE_CYCLE_ACCOUNTING
      x.fetch_cycle = '0;
`endif
      if(!keep[0]) x.srcA = '0;
      if(!keep[1]) x.srcB = '0;
      if(!keep[2]) x.srcC = '0;
      if(!keep[3]) x.srcD = '0;
      if(!keep[4]) x.dst = '0;
      if(!keep[5]) x.bdst = '0;
      if(!keep[6]) x.imm = '0;
      if(!keep[7]) x.jmp_imm = '0;
      if(!keep[8]) x.binc = '0;
      cf_strip = x;
   end
endfunction

/* a BTB false hit's serialization (uisa_uop.sv) */
function automatic uop_t cf_pser(input uop_t u);
   uop_t x;
   begin
      x = u;
      x.serializing_op = 1'b1;
      x.br_type = BT_NOTBR;
      cf_pser = x;
   end
endfunction

function automatic logic [`LG_PRF_ENTRIES-1:0] cf_reg(input logic [1:0] r, input logic [`LG_PRF_ENTRIES-1:0] c,
						      input pla_uop_t s);
   begin
      case(r)
	2'd1: cf_reg = `LG_PRF_ENTRIES'(s.rd);
	2'd2: cf_reg = `LG_PRF_ENTRIES'(s.rs1);
	2'd3: cf_reg = `LG_PRF_ENTRIES'(s.rs2);
	default: cf_reg = c;
      endcase
   end
endfunction

/* the core uop of a core row for an instruction (its record): plast, the row
 * belongs to the instruction's last field uop (it takes the prediction);
 * fstep, that field uop's step (the pipetrace tag).  The flow bits (eoi,
 * in_flow, ...) are the packer's (fe.sv set_flow). */
function automatic uop_t pla_cfill(input pla_crow_t c, input pla_rec_t rec, input logic plast,
				   input logic [2:0] fstep);
   pla_uop_t s;
   logic [31:0] imm;
   logic pred;
   logic [15:0] x;
   uop_t u;
   begin
      s = pla_xsub(c.f, rec.op, rec.w[15:0]);   /* (T3: an XSEL variant's selects 5 / 6) */
      imm = pla_resolve(s.ik, s.ioff[2:0], s.imm, rec.op, rec.w);
      if(c.ipc == 2'd1) imm = imm + rec.pc;
      if(c.ipc == 2'd2) imm = imm - rec.pc;
      x = pla_xword(s.ioff[2:0], rec.op, rec.w);
      if((c.xk == 3'd3) || (c.xk == 3'd5)) imm = pla_xbd(s.ioff[2:0], rec.op, rec.w, x);
      pred = plast & rec.pred;
      u = c.t;
      u.srcA = cf_reg(c.r_srcA, c.t.srcA, s);
      u.srcB = cf_reg(c.r_srcB, c.t.srcB, s);
      u.srcC = cf_reg(c.r_srcC, c.t.srcC, s);
      u.srcD = cf_reg(c.r_srcD, c.t.srcD, s);
      u.dst = cf_reg(c.r_dst, c.t.dst, s);
      u.bdst = cf_reg(c.r_bdst, c.t.bdst, s);
      if(c.i_imm) u.imm = imm[15:0];
      if(c.i_jmp) u.jmp_imm = imm[31:16];
      if(c.i_binc) u.binc = imm[15:0];
      if((c.xk == 3'd1) || (c.xk == 3'd2))
	begin
	   u.uisa_op = pla_xop(c.xk, x);
	   if((c.xk == 3'd1) && !x[11])
	     u.srcA = `LG_PRF_ENTRIES'(pla_xreg(x));
	   if((c.xk == 3'd1) && x[11])
	     begin
		u.srcB = `LG_PRF_ENTRIES'(pla_xreg(x));
		u.srcB_valid = 1'b1;
	     end
	   if((c.xk == 3'd1) && pla_xbs(x))
	     begin
		/* (T4: slli rd, Xn, scale) */
		u.srcA = `LG_PRF_ENTRIES'(pla_xreg(x));
		u.srcB = '0;
		u.srcB_valid = 1'b0;
		u.imm = {14'd0, x[10:9]};
	     end
	   if((c.xk == 3'd2) && x[11])
	     begin
		/* (uisa_uop's rd = x0 ALU op) */
		u.op = NOP;
		u.is_int = 1'b0;
		u.srcA = '0;
		u.srcB = '0;
		u.dst = '0;
		u.srcA_valid = 1'b0;
		u.srcB_valid = 1'b0;
		u.dst_valid = 1'b0;
	     end
	end
      if(c.xk >= 3'd4)
	begin
	   u.idx = 1'b1;
	   u.idx_l = x[11];
	   u.idx_sh = x[10:9];
	   u.srcB = `LG_PRF_ENTRIES'(pla_xreg(x));
	   u.srcB_valid = 1'b1;
	   if((c.xk == 3'd5) && pla_xbs(x))
	     begin
		u.srcA = '0;
	     end
	end
      /* (T4: a suppressed base and scale 1: addi rd, Xn, bd) */
      if((c.xk == 3'd3) && pla_xbs(x) && (x[10:9] == 2'd0))
	u.srcA = `LG_PRF_ENTRIES'(pla_xreg(x));
      u.pc = rec.pc;
      u.npc = rec.npc;
      u.br_pred = pred;
      u.pred_target = pred ? rec.ptgt : rec.npc;
      u.bpu_idx = plast ? rec.bpu : '0;
      u.frec = rec.frec;
      if(pred & c.pser)
	begin
	   u.serializing_op = 1'b1;
	   u.br_type = BT_NOTBR;
	end
`ifdef VERILATOR
      u.raw_insn = rec.tag[31:0] + {29'd0, fstep};
`endif
      pla_cfill = u;
   end
endfunction

`endif

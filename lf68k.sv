`include "machine.vh"
`include "rob.vh"
`include "uop.vh"
`include "fe_seq.vh"

/* lf68k: MOVEM (N5g; W2: a sequencer).  The model's lowering (fe68k_scope.hh
 * lower_movem, with lower_idx's address setup for the indexed modes), its
 * chunks (chunk_flow: the cut at the longest last chunk) and the hand of its
 * pieces (at most 4 core uops each, inside a chunk), one piece a cycle.
 *
 * W2: the flow is not built as a list.  It is a run of segments --
 *   A  the indexed modes' address setup (lower_idx, at most NX uops)
 *   S  to memory, predecrement, the base register among the stored: its
 *      value before the stores (x29)
 *   M  a load or store per mask bit, in order
 *   V1 to registers: the moves from the temporaries, in order
 *   V2 to registers, when it does not fit: the address readers' moves last
 *   F  to memory, predecrement: the base update
 *   U  to registers, postincrement: the base update
 *   N  an empty mask on a plain EA: a nop carries the instruction
 * -- and a cursor (the segment, its mask bits left, the uop index j) walks
 * it, up to 4 uops a cycle.  The chunk ends come from the flow's shape,
 * which is known at the take: its length n, the start of the last chunk s0
 * and the first guest write g0, and the greedy chunks' counters (at most 8
 * core uops, 6 stores) carried with the cursor.  The old unit (a 56-slot
 * list packed into 40, then chunked: 27K LUTs) is lf68k_ref.sv, which the
 * simulation checks this one against uop by uop.
 *
 * take latches the instruction (opword, mask, EA words, pc / npc, the fetch
 * record, the first tag); its pieces start three cycles later; busy holds
 * until the last piece is handed.  An MA
 * re-run's take (ma) instead writes the flow into ul, a uop a cycle, for the
 * long-flow engine (ma_rdy the cycle it is complete). */
module lf68k(clk, reset, flush, take, ma, op, mask, e16, e32, w, pc, npc, frec, tag, go, busy, busy_n, n_pieces, lanes, plen,
	     ma_rdy, ul_ra, ul_rd, un);
   input logic clk;
   input logic reset;
   input logic flush;                    /* a restart: the flow is dropped */
   input logic take;
   input logic ma;                       /* N8i: an MA re-run: the list goes to the long-flow engine (ma_rdy, ul, un) */
   input logic [15:0] op, mask, e16;
   input logic [31:0] e32, pc, npc;
   input logic [159:0] w;                /* the extension words (word i at byte 2 + 2i) */
   input logic [5:0] frec;
   input logic [63:0] tag;
   input logic [1:0] go;                 /* the hand port takes the piece this cycle (W1: 0 or 1) */
   output logic busy;
   output logic busy_n;                  /* busy after this cycle */
   output logic [1:0] n_pieces;          /* pieces ready this cycle (0 or 1) */
   output fe_lane_t lanes[2][4];         /* (piece 1 is never used) */
   output logic [2:0] plen[2];
   output logic ma_rdy;                  /* the cycle the MA flow in ul is complete */
   input logic [5:0] ul_ra;              /* W3a: the MA flow read in place (lfe68k's copy pass) */
   output lfe_u_t ul_rd;
   output logic [5:0] un;

   import uisa_pkg::*;
   localparam NB = 40, NX = 6;
   localparam logic [3:0] G_A = 4'd0, G_S = 4'd1, G_M = 4'd2, G_V1 = 4'd3, G_V2 = 4'd4, G_F = 4'd5, G_U = 4'd6,
     G_N = 4'd7, G_DONE = 4'd8;

   typedef struct packed {
      logic v;
      uisa_op_t op;
      logic [5:0] rd, rs1, rs2;
      logic [31:0] imm;
   } mslot_t;

   logic [15:0] r_op, r_mask, r_e16;
   logic [31:0] r_e32, r_pc, r_npc;
   logic [159:0] r_w;
   logic [5:0] r_frec;
   logic [63:0] r_tag;
   logic r_busy, r_fill, r_rdy;
   /* the cursor */
   logic [3:0] r_seg, n_seg;
   logic [15:0] r_rem, n_rem;
   logic [2:0] r_xi, n_xi;
   logic [5:0] r_j, n_j;
   logic [3:0] r_cur, n_cur;
   logic [2:0] r_cst, n_cst;
   logic r_first, n_first;
   lfe_u_t r_ul[NB];

   /* the setup (A) and the addressing */
   mslot_t t_s[NX];
   logic [2:0] t_x;
   logic [5:0] t_b, t_rd0, t_rd1, t_an;
   logic [31:0] t_d, t_size;
   logic t_to_regs, t_sz4, t_idx;
   logic [2:0] t_mode;

   function automatic logic [15:0] ew(input logic [159:0] ww, input int off);
      ew = (off < 2 || off > 20) ? 16'd0 : ww[16 * ((off - 2) / 2) +: 16];
   endfunction
   function automatic uisa_op_t shadd(input logic [1:0] sh);
      shadd = (sh == 2'd0) ? UISA_ADD : (sh == 2'd1) ? UISA_SH1ADD : (sh == 2'd2) ? UISA_SH2ADD : UISA_SH3ADD;
   endfunction
   /* k registers' bytes (a shift: a product here was built of DSPs) */
   function automatic logic [31:0] kbytes(input logic [5:0] k, input logic four);
      kbytes = four ? {24'd0, k, 2'b00} : {25'd0, k, 1'b0};
   endfunction
   function automatic logic [4:0] pop16(input logic [15:0] m);
      pop16 = 5'd0;
      for(int i = 0; i < 16; i++)
	pop16 = pop16 + {4'd0, m[i]};
   endfunction
   function automatic logic [3:0] ffs16(input logic [15:0] m);
      ffs16 = 4'd0;
      for(int i = 15; i >= 0; i--)
	if(m[i])
	  ffs16 = 4'(i);
   endfunction

   always_comb
     begin
	logic to_regs, sz4, idx, pcb;
	logic [2:0] mode, rg;
	logic [5:0] an, b, r, xr, rd0, rd1;
	logic [31:0] d, size;
	logic [15:0] iw, bw;
	logic full, bs, is, lng, konst;
	logic [1:0] sh;
	logic [2:0] iis;
	logic [31:0] bd, od, c;
	int x, p;
	/* (every local set first: no latches) */
	r = 6'd0; b = 6'd0; rd0 = 6'd63; rd1 = 6'd63; d = 32'd0; bw = 16'd0; konst = 1'b0; c = 32'd0;
	x = 0; p = 0;
	to_regs = r_op[10];
	sz4 = r_op[6];
	size = sz4 ? 32'd4 : 32'd2;
	mode = r_op[5:3];
	rg = r_op[2:0];
	an = 6'd40 + {3'd0, rg};
	idx = (mode == 3'd6) || ((mode == 3'd7) && (rg == 3'd3));
	pcb = (mode == 3'd7) && (rg == 3'd3);
	for(int q = 0; q < NX; q++)
	  begin
	     t_s[q] = '0;
	  end
	/* the index word at +4, its base and outer displacements after it */
	iw = ew(r_w, 4);
	full = idx && iw[8];   /* (the word at +4 is an index word only in an indexed mode) */
	bs = full && iw[7];
	is = full && iw[6];
	iis = full ? iw[2:0] : 3'd0;
	lng = iw[11];
	sh = iw[10:9];
	xr = 6'd32 + {2'd0, iw[15], iw[14:12]};
	p = 6;
	bd = 32'd0;
	od = 32'd0;
	if(full && (iw[5:4] == 2'd2))
	  begin
	     bw = ew(r_w, p);
	     bd = {{16{bw[15]}}, bw};
	     p = p + 2;
	  end
	else if(full && (iw[5:4] == 2'd3))
	  begin
	     bd = {ew(r_w, p), ew(r_w, p + 2)};
	     p = p + 4;
	  end
	if(full && (iw[1:0] == 2'd2))
	  begin
	     bw = ew(r_w, p);
	     od = {{16{bw[15]}}, bw};
	  end
	else if(full && (iw[1:0] == 2'd3))
	  begin
	     od = {ew(r_w, p), ew(r_w, p + 2)};
	  end
	konst = pcb || bs;
	c = bs ? 32'd0 : (r_pc + 32'd4 + ((pcb && !full) ? {{24{iw[7]}}, iw[7:0]} : 32'd0));
	x = 0;
	if(idx)
	  begin
	     /* base_plus_x(cadd), cadd = bd when there is no memory indirection */
	     if(!full || ((iis == 3'd0) && !is) || ((iis != 3'd0) && (iis < 3'd4) && !is))
	       begin
		  if(konst)
		    begin
		       r = xr;
		       if(!lng)
			 begin
			    t_s[x] = '{v: 1'b1, op: UISA_SEXT16, rd: 6'd30, rs1: xr, rs2: 6'd0, imm: 32'd0};
			    x = x + 1;
			    r = 6'd30;
			 end
		       if(sh != 2'd0)
			 begin
			    t_s[x] = '{v: 1'b1, op: UISA_SLLI, rd: 6'd30, rs1: r, rs2: 6'd0, imm: {30'd0, sh}};
			    x = x + 1;
			    r = 6'd30;
			 end
		       t_s[x] = '{v: 1'b1, op: UISA_ADDI, rd: 6'd30, rs1: r, rs2: 6'd0,
				  imm: c + ((full && (iis == 3'd0)) ? bd : 32'd0)};
		       x = x + 1;
		    end
		  else
		    begin
		       if(lng)
			 begin
			    t_s[x] = '{v: 1'b1, op: shadd(sh), rd: 6'd30, rs1: an, rs2: xr, imm: 32'd0};
			    x = x + 1;
			 end
		       else
			 begin
			    t_s[x] = '{v: 1'b1, op: UISA_SEXT16, rd: 6'd30, rs1: xr, rs2: 6'd0, imm: 32'd0};
			    t_s[x + 1] = '{v: 1'b1, op: shadd(sh), rd: 6'd30, rs1: an, rs2: 6'd30, imm: 32'd0};
			    x = x + 2;
			 end
		       if(full && (iis == 3'd0) && (bd != 32'd0))
			 begin
			    t_s[x] = '{v: 1'b1, op: UISA_ADDI, rd: 6'd30, rs1: 6'd30, rs2: 6'd0, imm: bd};
			    x = x + 1;
			 end
		    end
	       end
	     if(full && (iis == 3'd0) && is)
	       begin
		  t_s[x] = '{v: 1'b1, op: UISA_ADDI, rd: 6'd30, rs1: konst ? 6'd0 : an, rs2: 6'd0, imm: konst ? c + bd : bd};
		  x = x + 1;
	       end
	     if(full && (iis != 3'd0) && (iis < 3'd4))
	       begin
		  /* pre-indexed: [base + bd + index] + od */
		  t_s[x] = is ? '{v: 1'b1, op: UISA_LD_32_GD, rd: 6'd30, rs1: konst ? 6'd0 : an, rs2: 6'd0, imm: konst ? c + bd : bd} :
			   '{v: 1'b1, op: UISA_LD_32_GD, rd: 6'd30, rs1: 6'd30, rs2: 6'd0, imm: bd};
		  x = x + 1;
	       end
	     if(full && (iis >= 3'd4))
	       begin
		  /* post-indexed: [base + bd] + index + od (the index through x27) */
		  t_s[x] = '{v: 1'b1, op: UISA_LD_32_GD, rd: 6'd30, rs1: konst ? 6'd0 : an, rs2: 6'd0, imm: konst ? c + bd : bd};
		  x = x + 1;
		  if(lng)
		    begin
		       t_s[x] = '{v: 1'b1, op: shadd(sh), rd: 6'd30, rs1: 6'd30, rs2: xr, imm: 32'd0};
		       x = x + 1;
		    end
		  else
		    begin
		       t_s[x] = '{v: 1'b1, op: UISA_SEXT16, rd: 6'd27, rs1: xr, rs2: 6'd0, imm: 32'd0};
		       t_s[x + 1] = '{v: 1'b1, op: shadd(sh), rd: 6'd30, rs1: 6'd30, rs2: 6'd27, imm: 32'd0};
		       x = x + 2;
		    end
	       end
	     if(full && (iis != 3'd0) && (od != 32'd0))
	       begin
		  t_s[x] = '{v: 1'b1, op: UISA_ADDI, rd: 6'd30, rs1: 6'd30, rs2: 6'd0, imm: od};
		  x = x + 1;
	       end
	  end
	/* the base and displacement; the registers the address reads */
	b = idx ? 6'd30 : (mode == 3'd7) ? 6'd0 : an;
	d = idx ? ((!pcb && !full) ? {{24{iw[7]}}, iw[7:0]} : 32'd0) :
	    (mode == 3'd7) ? ((rg == 3'd0) ? {{16{r_e16[15]}}, r_e16} : (rg == 3'd1) ? r_e32 :
			      r_pc + 32'd4 + {{16{r_e16[15]}}, r_e16}) :
	    (mode == 3'd5) ? {{16{r_e16[15]}}, r_e16} : 32'd0;
	rd0 = ((mode == 3'd7) || bs) ? 6'd63 : an;
	rd1 = (idx && !is) ? xr : 6'd63;
	t_x = 3'(x);
	t_idx = idx;   /* (an indexed mode has at least one setup uop: t_x != 0) */
	t_b = b;
	t_d = d;
	t_rd0 = rd0;
	t_rd1 = rd1;
	t_an = an;
	t_size = size;
	t_to_regs = to_regs;
	t_sz4 = sz4;
	t_mode = mode;
     end

   /* the flow's shape: the segments' masks and lengths, n, s0, g0 */
   logic [15:0] t_qm, t_q1, t_q2, t_rdr, t_ign, t_via;
   logic [4:0] t_nn, t_rr, t_n1, t_n2;
   logic t_self, t_upd, t_fits, t_f, t_nop;
   logic [5:0] t_n, t_s0, t_g0;
   logic [8:0] t_pres;           /* the segments present */
   always_comb
     begin
	logic [5:0] r;
	logic [15:0] dir;
	logic [5:0] tl, st, rest;
	/* (every local and output set first: no latches) */
	tl = 6'd0; st = 6'd0; rest = 6'd0; dir = 16'd0; t_s0 = 6'd0; t_g0 = 6'd0;
	t_rdr = '0; t_ign = '0; t_self = 1'b0; t_rr = 5'd0;
	for(int i = 0; i < 16; i++)
	  begin
	     r = 6'd32 + ((t_mode == 3'd4) ? 6'(15 - i) : 6'(i));
	     if(r_mask[i])
	       begin
		  t_self = t_self || ((t_mode == 3'd4) && (r == t_an));
		  t_rr = t_rr + ((((r == t_rd0) || (r == t_rd1)) && !((t_mode == 3'd3) && (r == t_an))) ? 5'd1 : 5'd0);
	       end
	     /* (to registers: r is 32 + i) */
	     t_rdr[i] = ((6'd32 + 6'(i)) == t_rd0) || ((6'd32 + 6'(i)) == t_rd1);
	     t_ign[i] = (t_mode == 3'd3) && ((6'd32 + 6'(i)) == t_an);
	  end
	t_via = t_rdr | t_ign;
	t_nn = pop16(r_mask);
	t_upd = t_to_regs && (t_mode == 3'd3) && (t_nn != 5'd0);
	t_fits = ({1'b0, t_nn} + {1'b0, t_rr} + {5'd0, (t_mode == 3'd3) && (t_nn != 5'd0)}) <= 6'd8;
	t_self = t_self && !t_to_regs;
	t_q1 = t_to_regs ? (r_mask & (t_fits ? (t_via & ~t_ign) : (~t_ign & ~t_rdr))) : 16'd0;
	t_q2 = (t_to_regs && !t_fits) ? (r_mask & ~t_ign & t_rdr) : 16'd0;
	t_n1 = pop16(t_q1);
	t_n2 = pop16(t_q2);
	t_f = !t_to_regs && (t_mode == 3'd4) && (t_nn != 5'd0);
	t_nop = (t_nn == 5'd0) && !t_upd && !t_f && !t_self && !t_idx;
	t_pres = '0;
	t_pres[G_A] = t_idx;
	t_pres[G_S] = t_self;
	t_pres[G_M] = t_nn != 5'd0;
	t_pres[G_V1] = t_n1 != 5'd0;
	t_pres[G_V2] = t_n2 != 5'd0;
	t_pres[G_F] = t_f;
	t_pres[G_U] = t_upd;
	t_pres[G_N] = t_nop;
	t_pres[G_DONE] = 1'b1;
	t_qm = r_mask;
	t_n = 6'(t_x) + {5'd0, t_self} + {1'b0, t_nn} + {1'b0, t_n1} + {1'b0, t_n2} + {5'd0, t_f} + {5'd0, t_upd} + {5'd0, t_nop};
	/* last_chunk_start: the longest suffix of at most 8 uops and 6 stores
	 * (the stores are M's, to memory) */
	if(t_to_regs)
	  begin
	     tl = (t_n < 6'd8) ? t_n : 6'd8;
	  end
	else
	  begin
	     tl = {5'd0, t_f} + {5'd0, t_nop};
	     st = {1'b0, t_nn};
	     if(st > 6'd6) st = 6'd6;
	     if(st > 6'd8 - tl) st = 6'd8 - tl;
	     tl = tl + st;
	     if(st == {1'b0, t_nn})
	       begin
		  rest = 6'(t_x) + {5'd0, t_self};
		  tl = tl + ((rest < 6'd8 - tl) ? rest : 6'd8 - tl);
	       end
	  end
	t_s0 = t_n - tl;
	/* the first guest write */
	dir = r_mask & ~t_via;
	if(!t_to_regs)
	  t_g0 = t_f ? 6'(t_x) + {5'd0, t_self} + {1'b0, t_nn} : t_n;
	else if(t_fits && (dir != 16'd0))
	  t_g0 = 6'(t_x) + {1'b0, pop16(r_mask & ((16'd1 << ffs16(dir)) - 16'd1))};
	else if((t_n1 != 5'd0) || (t_n2 != 5'd0) || t_upd)
	  t_g0 = 6'(t_x) + {1'b0, t_nn};
	else
	  t_g0 = t_n;
     end

   /* registered: the address setup and the shape, the cycle after a take
    * (r_shape).  They are the latched instruction's, so they stay for the
    * whole flow, and the pieces are not formed in their cycle */
   mslot_t r_s[NX];
   logic [2:0] r_x;
   logic [5:0] r_b, r_an, r_n, r_s0, r_g0;
   logic [31:0] r_d, r_size;
   logic r_to_regs, r_sz4, r_self, r_fits, r_shape;
   logic [2:0] r_mode;
   logic [15:0] r_qm, r_q1, r_q2, r_via;
   logic [4:0] r_nn;
   logic [8:0] r_pres;
   always_ff@(posedge clk)
     begin
	r_s <= t_s;
	r_x <= t_x;
	r_b <= t_b;
	r_an <= t_an;
	r_d <= t_d;
	r_size <= t_size;
	r_to_regs <= t_to_regs;
	r_sz4 <= t_sz4;
	r_mode <= t_mode;
	r_qm <= t_qm;
	r_q1 <= t_q1;
	r_q2 <= t_q2;
	r_via <= t_via;
	r_nn <= t_nn;
	r_self <= t_self;
	r_fits <= t_fits;
	r_n <= t_n;
	r_s0 <= t_s0;
	r_g0 <= t_g0;
	r_pres <= t_pres;
     end

   /* the first present segment from s, and its mask */
   function automatic logic [3:0] seg_from(input logic [3:0] s, input logic [8:0] pres);
      seg_from = G_DONE;
      for(int g = 8; g >= 0; g--)
	if((4'(g) >= s) && pres[g])
	  seg_from = 4'(g);
   endfunction
   function automatic logic [15:0] seg_mask(input logic [3:0] s, input logic [15:0] qm, input logic [15:0] q1,
					    input logic [15:0] q2);
      seg_mask = (s == G_M) ? qm : (s == G_V1) ? q1 : (s == G_V2) ? q2 : 16'd0;
   endfunction

   /* the next up to 4 uops from the cursor; a chunk end closes the piece (an
    * MA fill takes one a cycle).  The shape's cycle (r_shape) sets the
    * cursor to the flow's first segment. */
   mslot_t t_u[4];
   logic t_end[4];
   logic [2:0] t_pn;
   logic [3:0] t_seg0;
   logic [15:0] t_rem0;
   logic [2:0] t_xi0;
   logic [5:0] t_j0;
   logic [3:0] t_cur0;
   logic [2:0] t_cst0;
   logic t_first0;
   logic [3:0] t_seg1;           /* the flow's first segment, from its shape */
   assign t_seg1 = seg_from(G_A, t_pres);
   always_comb
     begin
	logic [3:0] seg, sg, i;
	logic [15:0] rem;
	logic [2:0] xi;
	logic [5:0] j, r, k;
	logic [3:0] cur;
	logic [2:0] cst;
	logic first, closed, st, stn, c1, c2;
	mslot_t u;
	int lim;
	t_seg0 = r_seg; t_rem0 = r_rem; t_xi0 = r_xi; t_j0 = r_j; t_cur0 = r_cur; t_cst0 = r_cst; t_first0 = r_first;
	seg = t_seg0; rem = t_rem0; xi = t_xi0; j = t_j0; cur = t_cur0; cst = t_cst0; first = t_first0;
	sg = seg; closed = 1'b0; i = 4'd0; r = 6'd0; k = 6'd0; st = 1'b0; stn = 1'b0; c1 = 1'b0; c2 = 1'b0; u = '0;
	t_pn = 3'd0;
	lim = r_fill ? 1 : 4;
	for(int l = 0; l < 4; l++)
	  begin
	     t_u[l] = '0;
	     t_end[l] = 1'b0;
	     if((r_busy || r_fill) && !r_shape && (seg != G_DONE) && !closed && (l < lim))
	       begin
		  sg = seg;
		  u = '0;
		  u.v = 1'b1;
		  i = ffs16(rem);
		  /* (the mask's bits below rem's lowest, and rem without it: no
		   * wait for i) */
		  k = {1'b0, pop16(r_qm & ~rem & (rem - 16'd1))};
		  r = 6'd32 + {2'd0, (r_mode == 3'd4) ? ~i : i};   /* (15 - i, or i) */
		  case(sg)
		    G_A: begin
		       u = r_s[xi];
		    end
		    G_S: begin
		       u.op = UISA_ADDI; u.rd = 6'd29; u.rs1 = r_an; u.imm = 32'd0 - r_size;
		    end
		    G_M: begin
		       if(!r_to_regs)
			 begin
			    u.op = r_sz4 ? UISA_ST_32_GD : UISA_ST_16_GD;
			    u.rd = ((r_mode == 3'd4) && (r == r_an)) ? 6'd29 : r;
			    u.rs1 = r_b;
			    u.imm = (r_mode == 3'd4) ? 32'd0 - kbytes(k + 6'd1, r_sz4) : r_d + kbytes(k, r_sz4);
			 end
		       else
			 begin
			    u.op = r_sz4 ? UISA_LD_32_GD : UISA_LD_16S_GD;
			    u.rd = (r_fits && !r_via[i]) ? r : 6'd1 + k;
			    u.rs1 = r_b;
			    u.imm = r_d + kbytes(k, r_sz4);
			 end
		    end
		    G_V1, G_V2: begin
		       u.op = UISA_ADD; u.rd = r; u.rs1 = 6'd1 + k;
		    end
		    G_F: begin
		       u.op = UISA_ADDI; u.rd = r_an; u.rs1 = r_an; u.imm = 32'd0 - kbytes({1'b0, r_nn}, r_sz4);
		    end
		    G_U: begin
		       u.op = UISA_ADDI; u.rd = r_an; u.rs1 = r_an; u.imm = kbytes({1'b0, r_nn}, r_sz4);
		    end
		    default: begin   /* G_N */
		       u.op = UISA_ADDI;
		    end
		  endcase
		  /* the cursor */
		  if(sg == G_A)
		    begin
		       xi = xi + 3'd1;
		       if(xi == r_x)
			 begin
			    seg = seg_from(G_S, r_pres);
			    rem = seg_mask(seg, r_qm, r_q1, r_q2);
			 end
		    end
		  else if((sg == G_M) || (sg == G_V1) || (sg == G_V2))
		    begin
		       rem = rem & (rem - 16'd1);
		       if(rem == 16'd0)
			 begin
			    seg = seg_from(sg + 4'd1, r_pres);
			    rem = seg_mask(seg, r_qm, r_q1, r_q2);
			 end
		    end
		  else
		    begin
		       seg = seg_from(sg + 4'd1, r_pres);
		       rem = seg_mask(seg, r_qm, r_q1, r_q2);
		    end
		  /* the chunk ends (chunk_flow's cut_at(s0)): the greedy chunks
		   * before s0 (8 uops, 6 stores), the first ending before the
		   * first guest write; s0 - 1 and the last end one */
		  st = !r_to_regs && (sg == G_M);
		  cur = cur + 4'd1;
		  cst = cst + {2'd0, st};
		  /* (the next uop is a store when it is M's, to memory) */
		  stn = !r_to_regs && (j + 6'd1 >= 6'(r_x) + {5'd0, r_self}) &&
			(j + 6'd1 < 6'(r_x) + {5'd0, r_self} + {1'b0, r_nn});
		  c1 = first && (j + 6'd1 == r_g0);
		  c2 = (cur + 4'd1 > 4'd8) || ({1'b0, cst} + {3'd0, stn} > 4'd6);
		  t_end[l] = (j == r_n - 6'd1) || ((r_s0 != 6'd0) && (j == r_s0 - 6'd1)) ||
			     ((j + 6'd1 < r_s0) && (c1 || c2));
		  if((j + 6'd1 < r_s0) && (c1 || c2))
		    begin
		       first = 1'b0;
		       cur = 4'd0;
		       cst = 3'd0;
		    end
		  t_u[l] = u;
		  closed = t_end[l] && !r_fill;
		  j = j + 6'd1;
		  t_pn = t_pn + 3'd1;
	       end
	  end
	n_seg = seg; n_rem = rem; n_xi = xi; n_j = j; n_cur = cur; n_cst = cst; n_first = first;
     end

   /* the piece */
   fe_lane_t t_lanes[2][4], r_lanes[2][4];
   logic [2:0] t_plen[2], r_plen[2];
   logic r_pv;
   logic t_adv, t_last;
   always_comb
     begin
	for(int f = 0; f < 2; f++)
	  begin
	     t_plen[f] = 3'd0;
	     for(int l = 0; l < 4; l++)
	       t_lanes[f][l] = '0;
	  end
	for(int l = 0; l < 4; l++)
	  begin
	     if(r_busy && t_u[l].v)
	       begin
		  t_lanes[0][l].valid = 1'b1;
		  t_lanes[0][l].op = t_u[l].op;
		  t_lanes[0][l].rd = t_u[l].rd;
		  t_lanes[0][l].rs1 = t_u[l].rs1;
		  t_lanes[0][l].rs2 = t_u[l].rs2;
		  t_lanes[0][l].imm = t_u[l].imm;
		  t_lanes[0][l].pc = r_pc;
		  t_lanes[0][l].npc = r_npc;
		  t_lanes[0][l].ptgt = r_npc;
		  t_lanes[0][l].eoi = t_end[l];
		  t_lanes[0][l].iend = ((t_j0 + 6'(l)) == r_n - 6'd1);
		  t_lanes[0][l].frec = r_frec;
		  t_lanes[0][l].tag = r_tag + 64'(t_j0) + 64'(l);
	       end
	  end
	t_plen[0] = r_busy ? t_pn : 3'd0;
     end
   /* registered: the piece the hand port sees; the next is formed as it goes */
   always_ff@(posedge clk)
     begin
	r_pv <= !reset && !flush && ((r_busy && t_adv) || (r_pv && (go == 2'd0)));
	if(t_adv)
	  begin
	     r_lanes <= t_lanes;
	     r_plen <= t_plen;
	  end
     end
   assign lanes = r_lanes;
   assign plen = r_plen;
   assign n_pieces = {1'b0, r_pv};

   assign t_adv = (r_fill && !r_shape) || (r_busy && (!r_pv || (go != 2'd0)) && (t_pn != 3'd0));
   assign t_last = (n_seg == G_DONE);
   assign busy = r_busy || r_fill || r_rdy || r_pv;   /* (an MA take holds the decode until the engine starts) */
   assign busy_n = !flush && (take || (r_busy && !(t_adv && t_last)) || (r_fill && !(t_adv && t_last)) || (r_busy && t_adv) ||
			       (r_pv && (go == 2'd0)));
   assign ma_rdy = r_rdy;
   assign un = r_n;
   assign ul_rd = r_ul[ul_ra];

   always_ff@(posedge clk)
     begin
	r_rdy <= !reset && !flush && t_adv && r_fill && t_last;
	if(reset || flush)
	  begin
	     r_busy <= 1'b0;
	     r_fill <= 1'b0;
	     r_shape <= 1'b0;
	  end
	else if(take)
	  begin
	     r_busy <= !ma;
	     r_fill <= ma;
	     r_shape <= 1'b1;
	     r_op <= op;
	     r_mask <= mask;
	     r_e16 <= e16;
	     r_e32 <= e32;
	     r_w <= w;
	     r_pc <= pc;
	     r_npc <= npc;
	     r_frec <= frec;
	     r_tag <= tag;
	  end
	else
	  begin
	     r_shape <= 1'b0;
	     if(r_shape)
	       begin
		  r_seg <= t_seg1; r_rem <= seg_mask(t_seg1, t_qm, t_q1, t_q2);
		  r_xi <= 3'd0; r_j <= 6'd0; r_cur <= 4'd0; r_cst <= 3'd0; r_first <= 1'b1;
	       end
	     else if(t_adv)
	       begin
		  r_seg <= n_seg; r_rem <= n_rem; r_xi <= n_xi; r_j <= n_j; r_cur <= n_cur; r_cst <= n_cst; r_first <= n_first;
		  if(t_last)
		    begin
		       r_busy <= 1'b0;
		       r_fill <= 1'b0;
		    end
	       end
	  end
	/* the MA fill: a uop a cycle */
	if(r_fill && t_u[0].v)
	  begin
	     r_ul[t_j0] <= '{op: t_u[0].op, rd: t_u[0].rd, rs1: t_u[0].rs1, rs2: t_u[0].rs2, imm: t_u[0].imm, mis: 4'd0};
	  end
     end

`ifdef VERILATOR
   /* W2: the check against the old unit (lf68k_ref.sv) -- every uop handed
    * or filled, its chunk end, and the flow's length */
   lfe_u_t w_rul[NB];
   logic w_rend[NB];
   logic [5:0] w_run;
   fe_lane_t w_rlanes[2][4];
   logic [2:0] w_rplen[2];
   logic [1:0] w_rnp;
   logic w_rbusy, w_rbusy_n, w_rrdy, r_init;
   lf68k_ref lfr(.clk(clk), .reset(reset), .flush(flush), .take(take), .ma(1'b0), .op(op), .mask(mask), .e16(e16), .e32(e32),
		 .w(w), .pc(pc), .npc(npc), .frec(frec), .tag(tag), .go(2'd0), .busy(w_rbusy), .busy_n(w_rbusy_n),
		 .n_pieces(w_rnp), .lanes(w_rlanes), .plen(w_rplen), .ma_rdy(w_rrdy), .ul(w_rul), .un(w_run), .uend(w_rend));
   always_ff@(posedge clk)
     begin
	r_init <= !reset && !flush && !take && r_shape;
	if(!reset && !flush && (r_busy || r_fill) && r_init && (r_n != w_run))
	  begin
	     $display("LF68K W2: op %04x mask %04x: %0d uops, the old unit %0d", r_op, r_mask, r_n, w_run);
	     $stop;
	  end
	for(int l = 0; l < 4; l++)
	  begin
	     if(!reset && !flush && t_adv && t_u[l].v &&
		((t_u[l].op != w_rul[t_j0 + 6'(l)].op) || (t_u[l].rd != w_rul[t_j0 + 6'(l)].rd) ||
		 (t_u[l].rs1 != w_rul[t_j0 + 6'(l)].rs1) || (t_u[l].rs2 != w_rul[t_j0 + 6'(l)].rs2) ||
		 (t_u[l].imm != w_rul[t_j0 + 6'(l)].imm) || (!r_fill && (t_end[l] != w_rend[t_j0 + 6'(l)]))))
	       begin
		  $display("LF68K W2: op %04x mask %04x uop %0d: op %0d rd %0d rs1 %0d rs2 %0d imm %x end %b, the old unit op %0d rd %0d rs1 %0d rs2 %0d imm %x end %b",
			   r_op, r_mask, t_j0 + 6'(l), t_u[l].op, t_u[l].rd, t_u[l].rs1, t_u[l].rs2, t_u[l].imm, t_end[l],
			   w_rul[t_j0 + 6'(l)].op, w_rul[t_j0 + 6'(l)].rd, w_rul[t_j0 + 6'(l)].rs1, w_rul[t_j0 + 6'(l)].rs2,
			   w_rul[t_j0 + 6'(l)].imm, w_rend[t_j0 + 6'(l)]);
		  $stop;
	       end
	  end
     end
`endif
endmodule

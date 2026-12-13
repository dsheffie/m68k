`include "machine.vh"
`include "rob.vh"
`include "uop.vh"
`include "fe_seq.vh"

/* lf68k_ref: W2 -- the N5g MOVEM unit kept for simulation only, the reference
 * the sequencer (lf68k.sv) is checked against uop by uop.
 *
 * lf68k: N5g (docs/FE68K.md "N5g") -- MOVEM in RTL: the model's lowering
 * (fe68k_scope.hh lower_movem, the non-indexed modes), its chunks (chunk_flow:
 * for MOVEM always the cut at the longest last chunk, cut_at(last_chunk_start),
 * checked by gen analysis over every non-indexed MOVEM opword and 4,000
 * masks each), and the hand of its pieces (fe68k.cc hand_over: at most 4
 * core uops each, inside a chunk), two a cycle.
 *
 * take latches the instruction (opword, mask, EA words, pc / npc, the fetch
 * record, the first tag); busy holds until the last piece is handed.  The
 * flow is combinational from those registers, so it is computed only when
 * a take changes them; a piece goes out when the hand port is free (go). */
module lf68k_ref(clk, reset, flush, take, ma, op, mask, e16, e32, w, pc, npc, frec, tag, go, busy, busy_n, n_pieces, lanes, plen,
	     ma_rdy, ul, un, uend);
   input logic clk;
   input logic reset;
   input logic flush;                    /* a restart: the flow is dropped (the model cleared its queue) */
   input logic take;
   input logic ma;                       /* N8i: an MA re-run: the list goes to the long-flow engine (ma_rdy, ul, un) */
   input logic [15:0] op, mask, e16;
   input logic [31:0] e32, pc, npc;
   input logic [159:0] w;                /* W0: the extension words (word i at byte 2 + 2i): an indexed mode's index word and displacements */
   input logic [5:0] frec;
   input logic [63:0] tag;
   input logic [1:0] go;                 /* the pieces the hand port takes this cycle (0-2) */
   output logic busy;
   output logic busy_n;                  /* busy after this cycle (the model holds its decode on it) */
   output logic [1:0] n_pieces;          /* pieces ready this cycle (0-2) */
   output fe_lane_t lanes[2][4];
   output logic [2:0] plen[2];
   output logic ma_rdy;                  /* (the cycle after an MA take: ul / un are its flow) */
   output lfe_u_t ul[40];
   output logic [5:0] un;
   output logic uend[40];                /* (W2: the chunk ends, for lf68k's check) */

   import uisa_pkg::*;
   localparam NB = 40, NX = 6, NS = 50 + NX;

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
   logic r_busy, r_rdy;
   logic [5:0] r_k;

   /* the flow (t_u, t_n) and its chunk ends (t_end) */
   mslot_t t_s[NS];
   mslot_t t_u[NB];
   logic t_end[NB];
   int t_n;

   function automatic logic guest_w(input mslot_t s);
      guest_w = s.v && op_writes_rd(s.op) && (s.rd >= 6'd32) && (s.rd <= 6'd49);
   endfunction

   /* the extension word at byte offset off (>= 2) */
   function automatic logic [15:0] ew(input logic [159:0] ww, input int off);
      ew = (off < 2 || off > 20) ? 16'd0 : ww[16 * ((off - 2) / 2) +: 16];
   endfunction
   function automatic uisa_op_t shadd(input logic [1:0] sh);
      shadd = (sh == 2'd0) ? UISA_ADD : (sh == 2'd1) ? UISA_SH1ADD : (sh == 2'd2) ? UISA_SH2ADD : UISA_SH3ADD;
   endfunction

   /* lower_movem (fe68k_scope.hh): an indexed mode's address setup (slots
    * 0 .. NX-1: lower_idx into x30, the base), then three slot groups, then
    * packed */
   always_comb
     begin
	logic to_regs, sz4, upd, fits, self, via, ign, rdr, idx, pcb;
	logic [2:0] mode, rg;
	logic [5:0] an, b, r, xr, rd0, rd1;
	logic [31:0] d, size;
	/* the index word (W0: lower_idx) */
	logic [15:0] iw, bw;
	logic full, bs, is, lng, konst;
	logic [1:0] sh;
	logic [2:0] iis;
	logic [31:0] bd, od, c;
	int k, nn, rr, x, p;
	/* (every local set first: no latches) */
	upd = 1'b0; fits = 1'b0; self = 1'b0; via = 1'b0; ign = 1'b0; rdr = 1'b0;
	r = 6'd0; b = 6'd0; rd0 = 6'd63; rd1 = 6'd63; d = 32'd0; bw = 16'd0; konst = 1'b0; c = 32'd0;
	k = 0; nn = 0; rr = 0; x = 0; p = 0;
	to_regs = r_op[10];
	sz4 = r_op[6];
	size = sz4 ? 32'd4 : 32'd2;
	mode = r_op[5:3];
	rg = r_op[2:0];
	an = 6'd40 + {3'd0, rg};
	idx = (mode == 3'd6) || ((mode == 3'd7) && (rg == 3'd3));
	pcb = (mode == 3'd7) && (rg == 3'd3);
	for(int q = 0; q < NS; q++)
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
	nn = 0;
	self = 1'b0;
	rr = 0;
	for(int i = 0; i < 16; i++)
	  begin
	     r = 6'd32 + ((mode == 3'd4) ? 6'(15 - i) : 6'(i));
	     if(r_mask[i])
	       begin
		  nn = nn + 1;
		  self = self || ((mode == 3'd4) && (r == an));
		  rr = rr + ((((r == rd0) || (r == rd1)) && !((mode == 3'd3) && (r == an))) ? 1 : 0);
	       end
	  end
	upd = (mode == 3'd3) && (nn > 0);
	fits = (nn + rr + (upd ? 1 : 0)) <= 8;
	k = 0;
	via = 1'b0;
	ign = 1'b0;
	rdr = 1'b0;
	if(!to_regs)
	  begin
	     t_s[NX + 0] = '{v: self, op: UISA_ADDI, rd: 6'd29, rs1: an, rs2: 6'd0, imm: 32'd0 - size};
	     for(int i = 0; i < 16; i++)
	       begin
		  r = 6'd32 + ((mode == 3'd4) ? 6'(15 - i) : 6'(i));
		  if(r_mask[i])
		    begin
		       t_s[NX + 1 + i] = '{v: 1'b1, op: sz4 ? UISA_ST_32_GD : UISA_ST_16_GD,
					  rd: ((mode == 3'd4) && (r == an)) ? 6'd29 : r, rs1: b, rs2: 6'd0,
					  imm: (mode == 3'd4) ? 32'd0 - 32'(k + 1) * size : d + 32'(k) * size};
		       k = k + 1;
		    end
	       end
	     t_s[NX + 17] = '{v: (mode == 3'd4) && (nn > 0), op: UISA_ADDI, rd: an, rs1: an, rs2: 6'd0,
			      imm: 32'd0 - 32'(nn) * size};
	  end
	else
	  begin
	     for(int i = 0; i < 16; i++)
	       begin
		  r = 6'd32 + 6'(i);
		  rdr = (r == rd0) || (r == rd1);
		  ign = (mode == 3'd3) && (r == an);
		  via = rdr || ign;
		  if(r_mask[i])
		    begin
		       t_s[NX + i] = '{v: 1'b1, op: sz4 ? UISA_LD_32_GD : UISA_LD_16S_GD,
				       rd: (fits && !via) ? r : 6'(1 + k), rs1: b, rs2: 6'd0, imm: d + 32'(k) * size};
		       /* the moves: in order; when it does not fit, the readers' last */
		       if(fits ? (via && !ign) : (!ign && !rdr))
			 begin
			    t_s[NX + 16 + i] = '{v: 1'b1, op: UISA_ADD, rd: r, rs1: 6'(1 + k), rs2: 6'd0, imm: 32'd0};
			 end
		       if(!fits && !ign && rdr)
			 begin
			    t_s[NX + 32 + i] = '{v: 1'b1, op: UISA_ADD, rd: r, rs1: 6'(1 + k), rs2: 6'd0, imm: 32'd0};
			 end
		       k = k + 1;
		    end
	       end
	     t_s[NX + 48] = '{v: upd, op: UISA_ADDI, rd: an, rs1: an, rs2: 6'd0, imm: 32'(nn) * size};
	  end
	/* an empty mask on a plain EA: a nop carries the instruction */
	t_s[NX + 49] = '{v: (nn == 0) && !upd && !(t_s[NX + 17].v) && !(t_s[NX + 0].v) && (x == 0), op: UISA_ADDI,
			 rd: 6'd0, rs1: 6'd0, rs2: 6'd0, imm: 32'd0};
     end
   always_comb
     begin
	int r;
	int rank[NS];
	r = 0;
	for(int s = 0; s < NS; s++)
	  begin
	     rank[s] = r;
	     r = r + (t_s[s].v ? 1 : 0);
	  end
	t_n = r;
	for(int i = 0; i < NB; i++)
	  begin
	     t_u[i] = '0;
	     for(int s = 0; s < NS; s++)
	       begin
		  if(t_s[s].v && (rank[s] == i))
		    begin
		       t_u[i] = t_s[s];
		    end
	       end
	  end
     end
   /* the chunks: cut_at(last_chunk_start) -- the first chunk ends before
    * the first guest write, the rest greedily (8 core uops, 6 stores), the
    * last from s0 */
   always_comb
     begin
	int s0, acc, nst, g0, cur, cst;
	logic first;
	s0 = t_n;
	acc = 0;
	nst = 0;
	for(int i = NB - 1; i >= 0; i--)
	  begin
	     if((i < t_n) && (i == s0 - 1) && (acc + 1 <= 8) &&
		(nst + (op_is_store(t_u[i].op) ? 1 : 0) <= 6))
	       begin
		  acc = acc + 1;
		  nst = nst + (op_is_store(t_u[i].op) ? 1 : 0);
		  s0 = i;
	       end
	  end
	g0 = t_n;
	for(int i = NB - 1; i >= 0; i--)
	  begin
	     if((i < t_n) && guest_w(t_u[i]))
	       begin
		  g0 = i;
	       end
	  end
	for(int i = 0; i < NB; i++)
	  begin
	     t_end[i] = 1'b0;
	  end
	cur = 0;
	cst = 0;
	first = 1'b1;
	for(int i = 0; i < NB; i++)
	  begin
	     if(i < s0)
	       begin
		  if(first && (i == g0) && (i > 0))
		    begin
		       t_end[i - 1] = 1'b1;
		       first = 1'b0;
		       cur = 0;
		       cst = 0;
		    end
		  if((cur + 1 > 8) || (cst + (op_is_store(t_u[i].op) ? 1 : 0) > 6))
		    begin
		       if(i > 0)
			 begin
			    t_end[i - 1] = 1'b1;
			 end
		       first = 1'b0;
		       cur = 0;
		       cst = 0;
		    end
		  cur = cur + 1;
		  cst = cst + (op_is_store(t_u[i].op) ? 1 : 0);
	       end
	     if((s0 > 0) && (i == s0 - 1))
	       begin
		  t_end[i] = 1'b1;
	       end
	     if(i == t_n - 1)
	       begin
		  t_end[i] = 1'b1;
	       end
	  end
     end
   /* the next two pieces from r_k: up to 4 uops, a chunk's end closes one */
   always_comb
     begin
	int k, p;
	logic closed;
	k = int'(r_k);
	p = 0;
	closed = 1'b0;
	n_pieces = 2'd0;
	for(int f = 0; f < 2; f++)
	  begin
	     p = 0;
	     closed = 1'b0;
	     for(int j = 0; j < 4; j++)
	       begin
		  lanes[f][j] = '0;
		  if(r_busy && (k < t_n) && !closed)
		    begin
		       lanes[f][j].valid = 1'b1;
		       lanes[f][j].op = t_u[k].op;
		       lanes[f][j].rd = t_u[k].rd;
		       lanes[f][j].rs1 = t_u[k].rs1;
		       lanes[f][j].rs2 = t_u[k].rs2;
		       lanes[f][j].imm = t_u[k].imm;
		       lanes[f][j].pc = r_pc;
		       lanes[f][j].npc = r_npc;
		       lanes[f][j].ptgt = r_npc;
		       lanes[f][j].eoi = t_end[k];
		       lanes[f][j].iend = (k == t_n - 1);
		       lanes[f][j].frec = r_frec;
		       lanes[f][j].tag = r_tag + 64'(k);
		       closed = t_end[k];
		       p = p + 1;
		       k = k + 1;
		    end
	       end
	     plen[f] = 3'(p);
	     n_pieces = n_pieces + ((p != 0) ? 2'd1 : 2'd0);
	  end
     end
   assign busy = r_busy || r_rdy;   /* (an MA take holds the decode until the engine starts) */
   assign ma_rdy = r_rdy;
   assign un = 6'(t_n);
   always_comb for(int i = 0; i < NB; i++) uend[i] = t_end[i];
   always_comb
     begin
	for(int i = 0; i < NB; i++)
	  begin
	     ul[i] = '0;
	     ul[i].op = t_u[i].op;
	     ul[i].rd = t_u[i].rd;
	     ul[i].rs1 = t_u[i].rs1;
	     ul[i].rs2 = t_u[i].rs2;
	     ul[i].imm = t_u[i].imm;
	  end
     end
   assign busy_n = !flush && (take || (r_busy && !((go != 2'd0) &&
						    ((int'(r_k) + int'(plen[0]) + ((go == 2'd2) ? int'(plen[1]) : 0)) >= t_n))));
   always_ff@(posedge clk)
     begin
	r_rdy <= !reset && !flush && take && ma;
	if(reset || flush)
	  begin
	     r_busy <= 1'b0;
	     r_k <= 6'd0;
	  end
	else if(take)
	  begin
	     r_busy <= !ma;
	     r_k <= 6'd0;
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
	else if(r_busy && (go != 2'd0))
	  begin
	     r_k <= r_k + 6'(plen[0]) + ((go == 2'd2) ? 6'(plen[1]) : 6'd0);
	     r_busy <= (int'(r_k) + int'(plen[0]) + ((go == 2'd2) ? int'(plen[1]) : 0)) < t_n;
	  end
     end
endmodule

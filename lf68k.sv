`include "machine.vh"
`include "rob.vh"
`include "uop.vh"
`include "fe_seq.vh"

/* lf68k: N5g (docs/FE68K.md "N5g") -- MOVEM in RTL: the model's lowering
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
module lf68k(clk, reset, flush, take, ma, op, mask, e16, e32, pc, npc, frec, tag, go, busy, busy_n, n_pieces, lanes, plen,
	     ma_rdy, ul, un);
   input logic clk;
   input logic reset;
   input logic flush;                    /* a restart: the flow is dropped (the model cleared its queue) */
   input logic take;
   input logic ma;                       /* N8i: an MA re-run: the list goes to the long-flow engine (ma_rdy, ul, un) */
   input logic [15:0] op, mask, e16;
   input logic [31:0] e32, pc, npc;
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

   import uisa_pkg::*;
   localparam NB = 40, NS = 50;

   typedef struct packed {
      logic v;
      uisa_op_t op;
      logic [5:0] rd, rs1;
      logic [31:0] imm;
   } mslot_t;

   logic [15:0] r_op, r_mask, r_e16;
   logic [31:0] r_e32, r_pc, r_npc;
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

   /* lower_movem: three slot groups, then packed */
   always_comb
     begin
	logic to_regs, sz4, upd, fits, self, via, ign, rdr;
	logic [2:0] mode, rg;
	logic [5:0] an, b, r;
	logic [31:0] d, size;
	int k, nn, rr;
	to_regs = r_op[10];
	sz4 = r_op[6];
	size = sz4 ? 32'd4 : 32'd2;
	mode = r_op[5:3];
	rg = r_op[2:0];
	an = 6'd40 + {3'd0, rg};
	b = (mode == 3'd7) ? 6'd0 : an;
	d = (mode == 3'd7) ? ((rg == 3'd0) ? {{16{r_e16[15]}}, r_e16} : (rg == 3'd1) ? r_e32 :
			      r_pc + 32'd4 + {{16{r_e16[15]}}, r_e16}) :
	    (mode == 3'd5) ? {{16{r_e16[15]}}, r_e16} : 32'd0;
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
		  rr = rr + (((mode != 3'd7) && (r == an) && !((mode == 3'd3) && (r == an))) ? 1 : 0);
	       end
	  end
	upd = (mode == 3'd3) && (nn > 0);
	fits = (nn + rr + (upd ? 1 : 0)) <= 8;
	for(int s = 0; s < NS; s++)
	  begin
	     t_s[s] = '0;
	  end
	k = 0;
	via = 1'b0;
	ign = 1'b0;
	rdr = 1'b0;
	if(!to_regs)
	  begin
	     t_s[0] = '{v: self, op: UISA_ADDI, rd: 6'd29, rs1: an, imm: 32'd0 - size};
	     for(int i = 0; i < 16; i++)
	       begin
		  r = 6'd32 + ((mode == 3'd4) ? 6'(15 - i) : 6'(i));
		  if(r_mask[i])
		    begin
		       t_s[1 + i] = '{v: 1'b1, op: sz4 ? UISA_ST_32_GD : UISA_ST_16_GD,
				     rd: ((mode == 3'd4) && (r == an)) ? 6'd29 : r, rs1: b,
				     imm: (mode == 3'd4) ? 32'd0 - 32'(k + 1) * size : d + 32'(k) * size};
		       k = k + 1;
		    end
	       end
	     t_s[17] = '{v: (mode == 3'd4) && (nn > 0), op: UISA_ADDI, rd: an, rs1: an, imm: 32'd0 - 32'(nn) * size};
	  end
	else
	  begin
	     for(int i = 0; i < 16; i++)
	       begin
		  r = 6'd32 + 6'(i);
		  rdr = (mode != 3'd7) && (r == an);
		  ign = (mode == 3'd3) && (r == an);
		  via = rdr || ign;
		  if(r_mask[i])
		    begin
		       t_s[i] = '{v: 1'b1, op: sz4 ? UISA_LD_32_GD : UISA_LD_16S_GD,
				  rd: (fits && !via) ? r : 6'(1 + k), rs1: b, imm: d + 32'(k) * size};
		       /* the moves: in order; when it does not fit, the readers' last */
		       if(fits ? (via && !ign) : (!ign && !rdr))
			 begin
			    t_s[16 + i] = '{v: 1'b1, op: UISA_ADD, rd: r, rs1: 6'(1 + k), imm: 32'd0};
			 end
		       if(!fits && !ign && rdr)
			 begin
			    t_s[32 + i] = '{v: 1'b1, op: UISA_ADD, rd: r, rs1: 6'(1 + k), imm: 32'd0};
			 end
		       k = k + 1;
		    end
	       end
	     t_s[48] = '{v: upd, op: UISA_ADDI, rd: an, rs1: an, imm: 32'(nn) * size};
	  end
	/* an empty mask on a plain EA: a nop carries the instruction */
	t_s[49] = '{v: nn == 0 && !upd && !(t_s[17].v) && !(t_s[0].v), op: UISA_ADDI, rd: 6'd0, rs1: 6'd0,
		    imm: 32'd0};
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
   always_comb
     begin
	for(int i = 0; i < NB; i++)
	  begin
	     ul[i] = '0;
	     ul[i].op = t_u[i].op;
	     ul[i].rd = t_u[i].rd;
	     ul[i].rs1 = t_u[i].rs1;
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

/* R3: the 68k front end's fetch block and history types and the history
 * operations (fetch68k.sv's, shared with rec68k.sv's verify stage).  The
 * includer defines NR, RAS and BC_COND / BC_CALL / BC_RET first. */
   typedef struct packed {
      logic [47:0] ghr;
      logic [2:0]  tos;
      logic [3:0]  n;
      logic [RAS-1:0][31:0] ras;
   } hist_t;

   typedef struct packed {
      logic [4:0]  frec;     /* R1: its fetch record (index and wrap bit) */
      logic [31:0] line;
      logic [31:0] start;
      logic [31:0] fin;      /* the model's end */
      logic [31:0] target;
      logic [31:0] pa;
      logic 	   taken;
      logic 	   nc;
      logic 	   fault;
      logic 	   filled;
      logic [127:0] w;       /* the line, as the model's words: word k = bytes 4k..4k+3, big-endian */
      logic [2:0]   nr;
      logic [NR-1:0][2:0] rslot;
      logic [NR-1:0][2:0] rcls;
      logic [NR-1:0] rtk;
      logic [NR-1:0][31:0] rtgt;
      /* the history checkpoint before its predictions */
      logic [47:0]  cghr;
      logic [2:0]   ctos;
      logic [3:0]   cn;
      logic [31:0]  ctop;
   } blk_t;

   /* ---- the history ops (fe68k.cc hist_t) ---- */
   function automatic hist_t h_shift(input hist_t h, input logic t);
      h_shift = h;
      h_shift.ghr = {h.ghr[46:0], t};
   endfunction
   function automatic hist_t h_push(input hist_t h, input logic [31:0] v);
      /* the index in a variable of its own: sv2v flattens ras and would do the
       * sum in 32 bits, so tos = 7 would not wrap to entry 0 */
      logic [2:0] tos;
      tos = h.tos + 3'd1;
      h_push = h;
      h_push.tos = tos;
      h_push.ras[tos] = v;
      h_push.n = (h.n == 4'd8) ? h.n : h.n + 4'd1;
   endfunction
   function automatic hist_t h_pop(input hist_t h);
      h_pop = h;
      h_pop.tos = h.tos - 3'd1;
      h_pop.n = (h.n == 4'd0) ? h.n : h.n - 4'd1;
   endfunction
   /* a block's prediction applied (fe68k.cc apply) */
   function automatic hist_t h_apply(input hist_t h, input logic [2:0] cls, input logic tk, input logic [31:0] e);
      h_apply = (cls == BC_COND) ? h_shift(h, tk) : (cls == BC_CALL) ? h_push(h, e) : (cls == BC_RET) ? h_pop(h) : h;
   endfunction
   function automatic logic [31:0] r_end(input blk_t b, input int i);
      r_end = b.line + {28'd0, b.rslot[i], 1'b0} + 32'd2;
   endfunction
   /* which of block b's predictions end before e (lt) and at e (eq): one
    * subtract, e from the block's line, for all of them -- an end is 2 to 16
    * past the line, which is never the last of the address space */
   typedef struct packed {
      logic [NR-1:0] lt;
      logic [NR-1:0] eq;
   } hcmp_t;
   function automatic hcmp_t h_cmp(input blk_t b, input logic [31:0] e);
      logic [32:0] d;
      logic [4:0]  o;
      logic 	   big;
      begin
	 d = {1'b0, e} - {1'b0, b.line};
	 big = (d[31:5] != 27'd0);
	 h_cmp = '0;
	 for(int i = 0; i < NR; i++)
	   begin
	      o = {1'b0, b.rslot[i], 1'b0} + 5'd2;
	      h_cmp.lt[i] = !d[32] && (big || (o < d[4:0]));
	      h_cmp.eq[i] = !d[32] && !big && (o == d[4:0]);
	   end
      end
   endfunction
   /* the history after block b's predictions ending before e (with incl, at e too).
    * N9 step 4: fetch68k's stage B ends a block at its first taken record
    * (a call or a return is always taken), and a resteer only cuts the
    * records' tail, so every record but the last is a not-taken
    * conditional, in end order: the applied ones are a prefix, the history
    * is the checkpoint shifted by one zero per conditional (the last's
    * direction in bit 0) and at most one RAS op, the last record's -- the
    * same history as applying them one by one, without the chain.
    * A block's checkpoint goes over the history first (fe68k.cc ras_repair) */
   /* (in two steps: what block b gives, h_sum, which does not read the
    * history fetch has now, so fetch68k makes it for every block beside the
    * pop that picks one; and that over the history, h_do) */
   typedef struct packed {
      logic [47:0] ghr;
      logic [2:0]  tos;
      logic [3:0]  n;
      logic [31:0] top;      /* the checkpoint's stack top */
      logic 	   push, pop;
      logic [31:0] pv;       /* the push's value */
   } hsum_t;
   function automatic hsum_t h_sum(input blk_t b, input logic [31:0] e, input logic incl);
      logic [2:0] m, j, s;
      logic 	  lc;
      hcmp_t 	  q;
      begin
	 q = h_cmp(b, e);
	 m = 3'd0;
	 for(int i = 0; i < NR; i++)
	   begin
	      if((3'(i) < b.nr) && (q.lt[i] || (incl && q.eq[i])))
		begin
		   m = m + 3'd1;
		end
	   end
	 j = m - 3'd1;
	 lc = (b.rcls[2'(j)] == BC_COND);
	 s = lc ? m : j;
	 h_sum.ghr = (m == 3'd0) ? b.cghr : ((b.cghr << s) | {47'd0, lc && b.rtk[2'(j)]});
	 h_sum.tos = b.ctos;
	 h_sum.n = b.cn;
	 h_sum.top = b.ctop;
	 h_sum.push = (m != 3'd0) && (b.rcls[2'(j)] == BC_CALL);
	 h_sum.pop = (m != 3'd0) && (b.rcls[2'(j)] == BC_RET);
	 h_sum.pv = r_end(b, int'(j));
      end
   endfunction
   function automatic hist_t h_do(input hist_t cur, input hsum_t s);
      hist_t h;
      begin
	 h = cur;
	 h.ghr = s.ghr;
	 h.tos = s.tos;
	 h.n = s.n;
	 h.ras[s.tos] = s.top;
	 h_do = s.push ? h_push(h, s.pv) : s.pop ? h_pop(h) : h;
      end
   endfunction
   function automatic hist_t h_at(input hist_t cur, input blk_t b, input logic [31:0] e, input logic incl);
      h_at = h_do(cur, h_sum(b, e, incl));
   endfunction

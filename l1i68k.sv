/* F1 (FE68K.md "Milestone 3"): the 68k front end's L1I in RTL.  4 KB, 4-way
 * set associative, 16-byte lines, true LRU, physically indexed and tagged:
 * the C++ model's geometry (fe68k.cc), which it replaces.  Fetch looks a
 * line up (lk_valid / lk_pa) and takes the answer (lk_hit / lk_data,
 * combinational from this cycle's state) at its next step.  The fill port
 * (fe.sv's fetch queue) installs a line when its answer comes, unless it
 * is uncached (used once: r9999 / superdupersparc l1i.sv), an invalidate came
 * after it was requested (fill_install clear) or the walker is running.
 *
 * The data is in block RAM, one per way (ram1r1w, read at the edge before
 * the lookup with its set, rd_set: the set index, PA[9:4], is inside the
 * page offset, so the lookup's VA gives it).  A line installed at that same
 * edge reaches the lookup through a bypass.
 *
 * W2c: each way's tag and valid bit are a 64-entry distributed RAM with one
 * write port, read combinationally at the lookup's set, the fill's set and
 * the walker's set.  Everything that clears lines is one set-walker, one set
 * a cycle (as rv64core l1i_2way.sv's FLUSH_CACHE and the uisa l1i.sv's
 * block-invalidate walk), which owns the write port while it runs (no
 * install then: fetch still takes the fill's bytes from the fill itself):
 *   init  after reset, every set's ways cleared; no lookup hits meanwhile
 *   inv   CPUSH / CINV of the I-cache (inv_*, a level held until inv_done:
 *         op 0 the line -- its one set -- 1 its page (8 KB when TC.P,
 *         inv_8k) and 2 everything -- all 64 sets, as a page's lines are
 *         in every set); inv_done pulses after the last set's write
 *   drop  the L2's drop (drop_*, a pulse; the L2 waits for drop_done before
 *         the next: the line's one set, or its 128-byte block's 8 sets)
 * A drop that comes while the walker is busy waits in r_dp_*; drops go
 * before a waiting invalidate.  The LRU ranks stay flops (the lookup's touch
 * and the fill's install write different sets in a cycle).  The touch is made
 * the cycle after its lookup (r_tch_*), before that cycle's install.
 */

module l1i68k(input logic clk,
	      input logic 	  reset,
	      input logic 	  rd_valid,
	      input logic [5:0]   rd_set,
	      input logic 	  lk_valid,
	      input logic [31:0]  lk_pa,
	      output logic 	  lk_hit,
	      output logic [127:0] lk_data,
	      input logic 	  fill_valid,
	      input logic 	  fill_install,
	      input logic [31:0]  fill_addr,
	      input logic [127:0] fill_data,
	      input logic 	  inv_valid,
	      input logic [1:0]   inv_op,
	      input logic [31:0]  inv_addr,
	      input logic 	  inv_8k,
	      output logic 	  inv_done,
	      input logic 	  drop_valid,
	      input logic [31:0]  drop_addr,
	      input logic 	  drop_line,
	      output logic 	  drop_done,
	      /* the model's counters (fe68k.hh l1i_*): this cycle's eviction,
	       * and the valid lines the walker's invalidate and drop cleared */
	      output logic 	  st_evict,
	      output logic [8:0]  st_inv_n,
	      output logic [8:0]  st_drop_n);

   localparam SETS = 64, WAYS = 4, LG_SETS = 6, LG_WAYS = 2;
   localparam TAG_W = 32 - 4 - LG_SETS;
   localparam WK_INIT = 2'd0, WK_INV = 2'd1, WK_DROP = 2'd2;

   /* LRU rank per way: 0 most recent, WAYS-1 the victim */
   logic [LG_WAYS-1:0] 	  r_rank[SETS][WAYS], n_rank[SETS][WAYS];
   /* the last cycle's hit: its touch */
   logic 		  r_tch_v;
   logic [LG_SETS-1:0] 	  r_tch_set;
   logic [LG_WAYS-1:0] 	  r_tch_way;
   logic [127:0] 	  w_rdata[WAYS];
   /* the line installed at the edge the lookup's data was read */
   logic 		  r_byp_v;
   logic [LG_SETS-1:0] 	  r_byp_set;
   logic [LG_WAYS-1:0] 	  r_byp_way;
   logic [127:0] 	  r_byp_data;

   /* each way's {valid, tag} at the three read sets, and the write port */
   logic [TAG_W:0] 	  w_tv_lk[WAYS], w_tv_fl[WAYS], w_tv_wk[WAYS];
   logic [WAYS-1:0] 	  t_tv_we;
   logic [LG_SETS-1:0] 	  t_tv_wset;
   logic [TAG_W:0] 	  t_tv_wd;

   /* the walker */
   logic 		  r_wk_v, n_wk_v;
   logic [1:0] 		  r_wk_kind, n_wk_kind;
   logic [LG_SETS-1:0] 	  r_wk_set, n_wk_set, r_wk_end, n_wk_end;
   logic [1:0] 		  r_wk_op, n_wk_op;
   logic [31:0] 	  r_wk_addr, n_wk_addr;
   logic 		  r_wk_ln, n_wk_ln, r_wk_8k, n_wk_8k;
   /* a drop waiting for the walker */
   logic 		  r_dp_v, n_dp_v, r_dp_ln, n_dp_ln;
   logic [31:0] 	  r_dp_addr, n_dp_addr;
   /* this invalidate request has been walked (or is): cleared when it drops */
   logic 		  r_inv_taken, n_inv_taken;
   logic 		  r_inv_done, r_drop_done;
   logic 		  t_wk_last;
   logic [WAYS-1:0] 	  t_wk_m;

   wire [LG_SETS-1:0] 	  w_lk_set = lk_pa[4 +: LG_SETS];
   wire [TAG_W-1:0] 	  w_lk_tag = lk_pa[31 -: TAG_W];
   wire [LG_SETS-1:0] 	  w_fill_set = fill_addr[4 +: LG_SETS];
   wire [TAG_W-1:0] 	  w_fill_tag = fill_addr[31 -: TAG_W];

   logic [LG_WAYS-1:0] 	  t_lk_way, t_fill_way;
   logic 		  t_lk_hit, t_fill_have, t_fill_inst;
   logic [31:0] 	  t_line;
   logic [8:0] 		  t_inv_n, t_drop_n;
   logic 		  t_evict;

   /* whether an invalidate or a drop covers a line */
   function automatic logic inv_covers(input logic [31:0] line, input logic [1:0] op, input logic [31:0] a,
				       input logic p8k);
      inv_covers = (op == 2'd2) || ((op == 2'd1) && (p8k ? (line[31:13] == a[31:13]) : (line[31:12] == a[31:12]))) ||
		   ((op == 2'd0) && (line[31:4] == a[31:4]));
   endfunction
   function automatic logic drop_covers(input logic [31:0] line, input logic [31:0] a, input logic ln);
      drop_covers = ln ? (line[31:4] == a[31:4]) : (line[31:7] == a[31:7]);
   endfunction

   generate
      for(genvar w = 0; w < WAYS; w++)
	begin : g_tv
	   logic [TAG_W:0] r_m[SETS];
	   always_ff@(posedge clk)
	     begin
		if(t_tv_we[w])
		  begin
		     r_m[t_tv_wset] <= t_tv_wd;
		  end
	     end
	   assign w_tv_lk[w] = r_m[w_lk_set];
	   assign w_tv_fl[w] = r_m[w_fill_set];
	   assign w_tv_wk[w] = r_m[r_wk_set];
	end
   endgenerate

   /* the lookup: a hit in the set (none while the init walk runs) */
   always_comb
     begin
	t_lk_hit = 1'b0;
	t_lk_way = '0;
	for(int w = 0; w < WAYS; w++)
	  begin
	     if(w_tv_lk[w][TAG_W] && (w_tv_lk[w][TAG_W-1:0] == w_lk_tag))
	       begin
		  t_lk_hit = 1'b1;
		  t_lk_way = LG_WAYS'(w);
	       end
	  end
	if(r_wk_v && (r_wk_kind == WK_INIT))
	  begin
	     t_lk_hit = 1'b0;
	  end
     end
   assign lk_hit = lk_valid & t_lk_hit;
   assign lk_data = (r_byp_v && (r_byp_set == w_lk_set) && (r_byp_way == t_lk_way)) ? r_byp_data : w_rdata[t_lk_way];

   /* the walker's set: which ways it clears, and the next op */
   always_comb
     begin
	t_wk_last = (r_wk_set == r_wk_end);
	t_inv_n = '0;
	t_drop_n = '0;
	t_wk_m = '0;
	t_line = '0;
	for(int w = 0; w < WAYS; w++)
	  begin
	     t_line = {w_tv_wk[w][TAG_W-1:0], r_wk_set, 4'd0};
	     case(r_wk_kind)
	       WK_INV: t_wk_m[w] = w_tv_wk[w][TAG_W] && inv_covers(t_line, r_wk_op, r_wk_addr, r_wk_8k);
	       WK_DROP: t_wk_m[w] = w_tv_wk[w][TAG_W] && drop_covers(t_line, r_wk_addr, r_wk_ln);
	       default: t_wk_m[w] = 1'b1;
	     endcase
	     if(r_wk_v && t_wk_m[w] && (r_wk_kind == WK_INV))
	       begin
		  t_inv_n = t_inv_n + 9'd1;
	       end
	     if(r_wk_v && t_wk_m[w] && (r_wk_kind == WK_DROP))
	       begin
		  t_drop_n = t_drop_n + 9'd1;
	       end
	  end
	n_wk_v = r_wk_v;
	n_wk_kind = r_wk_kind;
	n_wk_set = r_wk_set;
	n_wk_end = r_wk_end;
	n_wk_op = r_wk_op;
	n_wk_addr = r_wk_addr;
	n_wk_ln = r_wk_ln;
	n_wk_8k = r_wk_8k;
	n_dp_v = r_dp_v;
	n_dp_ln = r_dp_ln;
	n_dp_addr = r_dp_addr;
	n_inv_taken = r_inv_taken && inv_valid;
	if(drop_valid)
	  begin
	     n_dp_v = 1'b1;
	     n_dp_ln = drop_line;
	     n_dp_addr = drop_addr;
	  end
	if(r_wk_v)
	  begin
	     n_wk_set = r_wk_set + 1'b1;
	     n_wk_v = !t_wk_last;
	  end
	else if(r_dp_v)
	  begin
	     n_dp_v = 1'b0;
	     n_wk_v = 1'b1;
	     n_wk_kind = WK_DROP;
	     n_wk_addr = r_dp_addr;
	     n_wk_ln = r_dp_ln;
	     n_wk_set = r_dp_ln ? r_dp_addr[4 +: LG_SETS] : {r_dp_addr[9:7], 3'd0};
	     n_wk_end = r_dp_ln ? r_dp_addr[4 +: LG_SETS] : {r_dp_addr[9:7], 3'd7};
	  end
	else if(inv_valid && !r_inv_taken)
	  begin
	     n_inv_taken = 1'b1;
	     n_wk_v = 1'b1;
	     n_wk_kind = WK_INV;
	     n_wk_op = inv_op;
	     n_wk_addr = inv_addr;
	     n_wk_8k = inv_8k;
	     n_wk_set = (inv_op == 2'd0) ? inv_addr[4 +: LG_SETS] : '0;
	     n_wk_end = (inv_op == 2'd0) ? inv_addr[4 +: LG_SETS] : '1;
	  end
     end

   /* this cycle's next LRU state: the last lookup's touch, then the fill's install
    * (an invalid way, else the LRU one; a line already present -- a second
    * fill of it -- is rewritten in place) */
   always_comb
     begin
	for(int s = 0; s < SETS; s++)
	  begin
	     for(int w = 0; w < WAYS; w++)
	       begin
		  n_rank[s][w] = r_rank[s][w];
	       end
	  end
	if(r_tch_v)
	  begin
	     for(int w = 0; w < WAYS; w++)
	       begin
		  if(r_rank[r_tch_set][w] < r_rank[r_tch_set][r_tch_way])
		    begin
		       n_rank[r_tch_set][w] = r_rank[r_tch_set][w] + 1'b1;
		    end
	       end
	     n_rank[r_tch_set][r_tch_way] = '0;
	  end
	/* the fill's way */
	t_fill_have = 1'b0;
	t_fill_way = '0;
	for(int w = 0; w < WAYS; w++)
	  begin
	     if(w_tv_fl[w][TAG_W] && (w_tv_fl[w][TAG_W-1:0] == w_fill_tag))
	       begin
		  t_fill_have = 1'b1;
		  t_fill_way = LG_WAYS'(w);
	       end
	  end
	if(!t_fill_have)
	  begin
	     for(int w = WAYS - 1; w >= 0; w--)
	       begin
		  if(n_rank[w_fill_set][w] == LG_WAYS'(WAYS - 1))
		    begin
		       t_fill_way = LG_WAYS'(w);
		    end
	       end
	     for(int w = WAYS - 1; w >= 0; w--)
	       begin
		  if(!w_tv_fl[w][TAG_W])
		    begin
		       t_fill_way = LG_WAYS'(w);
		    end
	       end
	  end
	t_fill_inst = fill_valid && fill_install && !r_wk_v;
	t_evict = t_fill_inst && !t_fill_have && w_tv_fl[t_fill_way][TAG_W];
	if(t_fill_inst)
	  begin
	     for(int w = 0; w < WAYS; w++)
	       begin
		  if(n_rank[w_fill_set][w] < n_rank[w_fill_set][t_fill_way])
		    begin
		       n_rank[w_fill_set][w] = n_rank[w_fill_set][w] + 1'b1;
		    end
	       end
	     n_rank[w_fill_set][t_fill_way] = '0;
	  end
     end

   /* the tag RAMs' one write port: the walker's set, else the install */
   always_comb
     begin
	t_tv_we = '0;
	t_tv_wset = w_fill_set;
	t_tv_wd = {1'b1, w_fill_tag};
	if(r_wk_v)
	  begin
	     t_tv_we = t_wk_m;
	     t_tv_wset = r_wk_set;
	     t_tv_wd = '0;
	  end
	else if(t_fill_inst)
	  begin
	     t_tv_we[t_fill_way] = 1'b1;
	  end
     end

   assign st_evict = t_evict;
   assign st_inv_n = t_inv_n;
   assign st_drop_n = t_drop_n;
   assign inv_done = r_inv_done;
   assign drop_done = r_drop_done;

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     for(int s = 0; s < SETS; s++)
	       begin
		  for(int w = 0; w < WAYS; w++)
		    begin
		       r_rank[s][w] <= LG_WAYS'(w);
		    end
	       end
	     r_wk_v <= 1'b1;
	     r_wk_kind <= WK_INIT;
	     r_wk_set <= '0;
	     r_wk_end <= '1;
	     r_dp_v <= 1'b0;
	     r_inv_taken <= 1'b0;
	     r_inv_done <= 1'b0;
	     r_drop_done <= 1'b0;
	  end
	else
	  begin
	     for(int s = 0; s < SETS; s++)
	       begin
		  for(int w = 0; w < WAYS; w++)
		    begin
		       r_rank[s][w] <= n_rank[s][w];
		    end
	       end
	     r_wk_v <= n_wk_v;
	     r_wk_kind <= n_wk_kind;
	     r_wk_set <= n_wk_set;
	     r_wk_end <= n_wk_end;
	     r_dp_v <= n_dp_v;
	     r_inv_taken <= n_inv_taken;
	     r_inv_done <= r_wk_v && t_wk_last && (r_wk_kind == WK_INV);
	     r_drop_done <= r_wk_v && t_wk_last && (r_wk_kind == WK_DROP);
	  end
	r_tch_v <= !reset && lk_valid && t_lk_hit;
	r_tch_set <= w_lk_set;
	r_tch_way <= t_lk_way;
	r_wk_op <= n_wk_op;
	r_wk_addr <= n_wk_addr;
	r_wk_ln <= n_wk_ln;
	r_wk_8k <= n_wk_8k;
	r_dp_ln <= n_dp_ln;
	r_dp_addr <= n_dp_addr;
     end

`ifdef VERILATOR
   /* the L2 sends one drop at a time (it waits for drop_done) */
   always_ff@(negedge clk)
     begin
	if(!reset && drop_valid && r_dp_v)
	  begin
	     $display("l1i68k: a drop while one waits");
	     $stop;
	  end
     end
`endif

   generate
      for(genvar w = 0; w < WAYS; w++)
	begin : g_data
	   ram1r1w #(.WIDTH(128), .LG_DEPTH(LG_SETS)) data
	     (.clk(clk), .rd_addr(rd_set), .wr_addr(w_fill_set), .wr_data(fill_data),
	      .wr_en(t_fill_inst && (t_fill_way == LG_WAYS'(w))), .rd_data(w_rdata[w]));
	end
   endgenerate
   always_ff@(posedge clk)
     begin
	r_byp_v <= !reset && t_fill_inst && rd_valid && (rd_set == w_fill_set);
	r_byp_set <= w_fill_set;
	r_byp_way <= t_fill_way;
	r_byp_data <= fill_data;
     end

endmodule

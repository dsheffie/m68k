/* F1 (FE68K.md "Milestone 3"): the 68k front end's L1I in RTL.  4 KB, 4-way
 * set associative, 16-byte lines, true LRU, physically indexed and tagged:
 * the C++ model's geometry (fe68k.cc), which it replaces.  The model's fetch
 * looks a line up (lk_valid / lk_pa, from its registered outputs) and takes
 * the answer (lk_hit / lk_data, combinational from this cycle's state) at its
 * next tick.  The fill port (fe_cxx.sv's fetch queue) installs a line when
 * its answer comes, unless it is uncached (used once: r9999 / superdupersparc
 * l1i.sv) or an invalidate came after it was requested (fill_install clear).
 * CPUSH / CINV of the I-cache (inv_*: 0 the line, 1 its page -- 8 KB when
 * TC.P, inv_8k -- 2 everything) and the L2's drops (drop_*: the line, or its
 * 128-byte block) clear lines.  An invalidate or a drop of the line being
 * filled in the same cycle wins over the install.
 *
 * The data is in block RAM, one per way (ram1r1w, read at the edge before
 * the lookup with its set, rd_set: the set index, PA[9:4], is inside the
 * page offset, so the lookup's VA gives it).  A line installed at that same
 * edge reaches the lookup through a bypass.  The tags, valid bits and LRU
 * ranks stay flops: an invalidate of a page or of everything compares every
 * line's tag in its cycle.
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
	      input logic 	  drop_valid,
	      input logic [31:0]  drop_addr,
	      input logic 	  drop_line,
	      /* the model's counters (fe68k.hh l1i_*): this cycle's eviction,
	       * and the valid lines an invalidate and a drop cleared */
	      output logic 	  st_evict,
	      output logic [8:0]  st_inv_n,
	      output logic [8:0]  st_drop_n);

   localparam SETS = 64, WAYS = 4, LG_SETS = 6, LG_WAYS = 2;
   localparam TAG_W = 32 - 4 - LG_SETS;

   logic 		  r_v[SETS][WAYS], n_v[SETS][WAYS];
   logic [TAG_W-1:0] 	  r_tag[SETS][WAYS], n_tag[SETS][WAYS];
   /* LRU rank per way: 0 most recent, WAYS-1 the victim */
   logic [LG_WAYS-1:0] 	  r_rank[SETS][WAYS], n_rank[SETS][WAYS];
   logic [127:0] 	  w_rdata[WAYS];
   /* the line installed at the edge the lookup's data was read */
   logic 		  r_byp_v;
   logic [LG_SETS-1:0] 	  r_byp_set;
   logic [LG_WAYS-1:0] 	  r_byp_way;
   logic [127:0] 	  r_byp_data;

   wire [LG_SETS-1:0] 	  w_lk_set = lk_pa[4 +: LG_SETS];
   wire [TAG_W-1:0] 	  w_lk_tag = lk_pa[31 -: TAG_W];
   wire [LG_SETS-1:0] 	  w_fill_set = fill_addr[4 +: LG_SETS];
   wire [TAG_W-1:0] 	  w_fill_tag = fill_addr[31 -: TAG_W];

   logic [LG_WAYS-1:0] 	  t_lk_way, t_fill_way;
   logic 		  t_lk_hit, t_fill_have, t_fill_inst, t_fill_killed;
   logic [31:0] 	  t_line;
   logic 		  t_inv_m, t_drop_m;
   logic [8:0] 		  t_inv_n, t_drop_n;
   logic 		  t_evict;

   /* the line a way of a set holds, and whether an invalidate or a drop
    * this cycle covers it */
   function automatic logic inv_covers(input logic [31:0] line, input logic [1:0] op, input logic [31:0] a,
				       input logic p8k);
      inv_covers = (op == 2'd2) || ((op == 2'd1) && (p8k ? (line[31:13] == a[31:13]) : (line[31:12] == a[31:12]))) ||
		   ((op == 2'd0) && (line[31:4] == a[31:4]));
   endfunction
   function automatic logic drop_covers(input logic [31:0] line, input logic [31:0] a, input logic ln);
      drop_covers = ln ? (line[31:4] == a[31:4]) : (line[31:7] == a[31:7]);
   endfunction

   /* the lookup: a hit in the set */
   always_comb
     begin
	t_lk_hit = 1'b0;
	t_lk_way = '0;
	for(int w = 0; w < WAYS; w++)
	  begin
	     if(r_v[w_lk_set][w] && (r_tag[w_lk_set][w] == w_lk_tag))
	       begin
		  t_lk_hit = 1'b1;
		  t_lk_way = LG_WAYS'(w);
	       end
	  end
     end
   assign lk_hit = lk_valid & t_lk_hit;
   assign lk_data = (r_byp_v && (r_byp_set == w_lk_set) && (r_byp_way == t_lk_way)) ? r_byp_data : w_rdata[t_lk_way];

   /* this cycle's next state: invalidates and drops, the lookup's LRU touch,
    * then the fill's install (an invalid way, else the LRU one; a line already
    * present -- a second fill of it -- is rewritten in place) */
   always_comb
     begin
	t_inv_n = '0;
	t_drop_n = '0;
	for(int s = 0; s < SETS; s++)
	  begin
	     for(int w = 0; w < WAYS; w++)
	       begin
		  n_v[s][w] = r_v[s][w];
		  n_tag[s][w] = r_tag[s][w];
		  n_rank[s][w] = r_rank[s][w];
		  t_line = {r_tag[s][w], LG_SETS'(s), 4'd0};
		  t_inv_m = inv_valid && inv_covers(t_line, inv_op, inv_addr, inv_8k);
		  t_drop_m = drop_valid && drop_covers(t_line, drop_addr, drop_line);
		  if(t_inv_m || t_drop_m)
		    begin
		       n_v[s][w] = 1'b0;
		    end
		  if(r_v[s][w] && t_inv_m)
		    begin
		       t_inv_n = t_inv_n + 9'd1;
		    end
		  else if(r_v[s][w] && t_drop_m)
		    begin
		       t_drop_n = t_drop_n + 9'd1;
		    end
	       end
	  end
	if(lk_valid && t_lk_hit)
	  begin
	     for(int w = 0; w < WAYS; w++)
	       begin
		  if(r_rank[w_lk_set][w] < r_rank[w_lk_set][t_lk_way])
		    begin
		       n_rank[w_lk_set][w] = r_rank[w_lk_set][w] + 1'b1;
		    end
	       end
	     n_rank[w_lk_set][t_lk_way] = '0;
	  end
	/* the fill's way */
	t_fill_have = 1'b0;
	t_fill_way = '0;
	for(int w = 0; w < WAYS; w++)
	  begin
	     if(r_v[w_fill_set][w] && (r_tag[w_fill_set][w] == w_fill_tag))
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
		  if(!r_v[w_fill_set][w])
		    begin
		       t_fill_way = LG_WAYS'(w);
		    end
	       end
	  end
	t_fill_killed = (inv_valid && inv_covers({fill_addr[31:4], 4'd0}, inv_op, inv_addr, inv_8k)) ||
			(drop_valid && drop_covers({fill_addr[31:4], 4'd0}, drop_addr, drop_line));
	t_fill_inst = fill_valid && fill_install && !t_fill_killed;
	t_evict = t_fill_inst && !t_fill_have && n_v[w_fill_set][t_fill_way];
	if(t_fill_inst)
	  begin
	     n_v[w_fill_set][t_fill_way] = 1'b1;
	     n_tag[w_fill_set][t_fill_way] = w_fill_tag;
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

   assign st_evict = t_evict;
   assign st_inv_n = t_inv_n;
   assign st_drop_n = t_drop_n;

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     for(int s = 0; s < SETS; s++)
	       begin
		  for(int w = 0; w < WAYS; w++)
		    begin
		       r_v[s][w] <= 1'b0;
		       r_tag[s][w] <= '0;
		       r_rank[s][w] <= LG_WAYS'(w);
		    end
	       end
	  end
	else
	  begin
	     for(int s = 0; s < SETS; s++)
	       begin
		  for(int w = 0; w < WAYS; w++)
		    begin
		       r_v[s][w] <= n_v[s][w];
		       r_tag[s][w] <= n_tag[s][w];
		       r_rank[s][w] <= n_rank[s][w];
		    end
	       end
	  end
     end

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

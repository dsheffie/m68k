/* F2 (FE68K.md "Milestone 3"): the 68k front end's instruction translation in
 * RTL, in the cycle of the L1I lookup it feeds (l1i68k.sv: the set index,
 * PA[9:4], is inside the page offset).  The C++ model's (fe68k.cc), which it
 * replaces:
 *   - ITT0 / ITT1 (the first that matches, for this S) give PA = VA and the
 *     cache mode; TC.E clear and none matching is untranslated, cachable;
 *   - else the 16-entry fully associative ITLB, by {S, VA[31:12]}, true LRU:
 *     a hit gives the page's PA and its cache mode (from the walk's MMUSR);
 *   - else a miss.
 * nc: the cache mode is 1x (cache-inhibited: an uncached fetch, used once).
 * A walk's answer the model keeps (fill_*, its registered output, a cycle
 * after the walker's response) goes into the LRU entry, an invalid one first;
 * the lookup in that cycle sees it already (a bypass), so the block the walk
 * was for is not refused again.  An ATC flush (PFLUSH, a TC / root pointer
 * write) empties it.  The walk itself, the policy of when to ask for one,
 * the faulted-page record and the gsr hold stay in the model. */
module itlb68k(input logic clk,
	       input logic 	   reset,
	       input logic 	   lk_valid,
	       input logic [31:0]  lk_va,
	       input logic 	   lk_sup,
	       input logic [31:0]  tc,
	       input logic [31:0]  itt0,
	       input logic [31:0]  itt1,
	       output logic 	   tr_hit,
	       output logic 	   tr_untranslated,
	       output logic 	   tr_nc,
	       output logic [31:0] tr_pa,
	       input logic 	   fill_valid,
	       input logic [31:0]  fill_va,
	       input logic 	   fill_sup,
	       input logic 	   fill_nc,
	       input logic [31:0]  fill_pa,
	       input logic 	   flush);

   localparam N = 16, LG_N = 4;

   logic 		  r_v[N], n_v[N];
   logic 		  r_s[N], n_s[N];
   logic 		  r_nc[N], n_nc[N];
   logic [19:0] 	  r_vpn[N], n_vpn[N];
   logic [19:0] 	  r_ppn[N], n_ppn[N];
   /* LRU rank per entry: 0 most recent, N-1 the victim */
   logic [LG_N-1:0] 	  r_rank[N], n_rank[N];

   /* an ITT matches va in state sup (FE68K.md W6: base / mask on VA[31:24],
    * the S field 0 user only, 1 supervisor only, 2 / 3 both) */
   function automatic logic tt_match(input logic [31:0] tt, input logic [31:0] va, input logic sup);
      logic [7:0] base, mask;
      logic [1:0] sf;
      begin
	 base = tt[31:24];
	 mask = tt[23:16];
	 sf = tt[14:13];
	 tt_match = tt[15] && (((va[31:24] ^ base) & ~mask) == 8'd0) && !((sf == 2'd0) && sup) &&
		    !((sf == 2'd1) && !sup);
      end
   endfunction

   logic 		  t_tt0, t_tt1, t_ent_hit, t_byp_hit;
   logic [LG_N-1:0] 	  t_way, t_vict;

   always_comb
     begin
	t_tt0 = tt_match(itt0, lk_va, lk_sup);
	t_tt1 = tt_match(itt1, lk_va, lk_sup);
	t_ent_hit = 1'b0;
	t_way = '0;
	for(int i = 0; i < N; i++)
	  begin
	     if(r_v[i] && (r_s[i] == lk_sup) && (r_vpn[i] == lk_va[31:12]))
	       begin
		  t_ent_hit = 1'b1;
		  t_way = LG_N'(i);
	       end
	  end
	t_byp_hit = fill_valid && (fill_sup == lk_sup) && (fill_va[31:12] == lk_va[31:12]);
	tr_untranslated = t_tt0 || t_tt1 || !tc[15];
	tr_hit = lk_valid && (tr_untranslated || t_ent_hit || t_byp_hit);
	if(t_tt0)
	  begin
	     tr_pa = lk_va;
	     tr_nc = itt0[6];
	  end
	else if(t_tt1)
	  begin
	     tr_pa = lk_va;
	     tr_nc = itt1[6];
	  end
	else if(!tc[15])
	  begin
	     tr_pa = lk_va;
	     tr_nc = 1'b0;
	  end
	else if(t_byp_hit)
	  begin
	     tr_pa = {fill_pa[31:12], lk_va[11:0]};
	     tr_nc = fill_nc;
	  end
	else
	  begin
	     tr_pa = {r_ppn[t_way], lk_va[11:0]};
	     tr_nc = r_nc[t_way];
	  end
     end

   /* next state: the lookup's LRU touch, then the fill (an invalid entry
    * first, else the LRU one), then the flush */
   always_comb
     begin
	for(int i = 0; i < N; i++)
	  begin
	     n_v[i] = r_v[i];
	     n_s[i] = r_s[i];
	     n_nc[i] = r_nc[i];
	     n_vpn[i] = r_vpn[i];
	     n_ppn[i] = r_ppn[i];
	     n_rank[i] = r_rank[i];
	  end
	if(lk_valid && !tr_untranslated && t_ent_hit && !t_byp_hit)
	  begin
	     for(int i = 0; i < N; i++)
	       begin
		  if(r_rank[i] < r_rank[t_way])
		    begin
		       n_rank[i] = r_rank[i] + 1'b1;
		    end
	       end
	     n_rank[t_way] = '0;
	  end
	t_vict = '0;
	for(int i = N - 1; i >= 0; i--)
	  begin
	     if(n_rank[i] == LG_N'(N - 1))
	       begin
		  t_vict = LG_N'(i);
	       end
	  end
	for(int i = N - 1; i >= 0; i--)
	  begin
	     if(!r_v[i])
	       begin
		  t_vict = LG_N'(i);
	       end
	  end
	if(fill_valid)
	  begin
	     n_v[t_vict] = 1'b1;
	     n_s[t_vict] = fill_sup;
	     n_nc[t_vict] = fill_nc;
	     n_vpn[t_vict] = fill_va[31:12];
	     n_ppn[t_vict] = fill_pa[31:12];
	     for(int i = 0; i < N; i++)
	       begin
		  if(n_rank[i] < n_rank[t_vict])
		    begin
		       n_rank[i] = n_rank[i] + 1'b1;
		    end
	       end
	     n_rank[t_vict] = '0;
	  end
	if(flush)
	  begin
	     for(int i = 0; i < N; i++)
	       begin
		  n_v[i] = 1'b0;
	       end
	  end
     end

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     for(int i = 0; i < N; i++)
	       begin
		  r_v[i] <= 1'b0;
		  r_s[i] <= 1'b0;
		  r_nc[i] <= 1'b0;
		  r_vpn[i] <= '0;
		  r_ppn[i] <= '0;
		  r_rank[i] <= LG_N'(i);
	       end
	  end
	else
	  begin
	     for(int i = 0; i < N; i++)
	       begin
		  r_v[i] <= n_v[i];
		  r_s[i] <= n_s[i];
		  r_nc[i] <= n_nc[i];
		  r_vpn[i] <= n_vpn[i];
		  r_ppn[i] <= n_ppn[i];
		  r_rank[i] <= n_rank[i];
	       end
	  end
     end

endmodule

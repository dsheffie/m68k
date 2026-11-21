`include "machine.vh"
`include "rob.vh"

/* The 68040 guest data ATC (FE68K.md "Milestone 2", W4), forked from tlb.sv:
 * fully associative, outputs registered (valid the cycle after req, lined up
 * with the l1d's r_req2, as the dtlb's), round-robin replacement, filled from
 * the 68040 walker (mmu040.sv).
 *
 * An entry is tagged {S, VA[31:12]} and maps one 4K granule: an 8K page
 * (TC.P) fills one entry per 4K half it is accessed through, each with the
 * PA the walker made for that half (VA bit 12 is the VA's: mmu040.sv
 * rsp_pa), so the ATC itself has no page-size logic.  The tag carries no
 * function-code bits beyond S: the tables an access walks depend only on
 * S (SRP / URP), and a program-space access walks the same tables (only
 * its TTRs differ, and those are exec.sv's, before the ATC).
 *
 * Per entry: the PA's page, the page's cache mode (CM), W (the write
 * protect accumulated over the root, pointer and page descriptors) and M
 * (the page descriptor's M after the walk: a store needs it set, so a store
 * hitting an entry with M = 0 walks again with write = 1, as q800sim's
 * access1 re-walks a write whose entry has wok = 0).  A fault fills nothing.
 * clear (any ATC flush pulse: a PFLUSH of any form, or a TC / TTR / URP /
 * SRP write) invalidates every entry: q800sim flushes everything too. */
module atc040(clk,
	      reset,
	      clear,
	      active,
	      req,
	      va,
	      sup,
	      hit,
	      ppn,
	      cm,
	      w,
	      m,
	      fill,
	      fill_va,
	      fill_sup,
	      fill_prog,
	      fill_pa,
	      fill_mmusr,
	      fill_wp,
	      fill_m);

   input logic clk;
   input logic reset;
   input logic clear;
   input logic active;
   input logic req;
   input logic [31:0] va;
   input logic sup;
   output logic hit;
   output logic [19:0] ppn;
   output logic [1:0] cm;
   output logic w;
   output logic m;
   input logic fill;
   input logic [31:0] fill_va;
   input logic fill_sup;
   input logic fill_prog;   /* the access's FC was a program space (the checker's) */
   input logic [31:0] fill_pa;
   input logic [31:0] fill_mmusr;   /* the walked MMUSR: CM 6:5 (and the checker's attrs) */
   input logic fill_wp;
   input logic fill_m;

   parameter N = 16;
   localparam LG_N = $clog2(N);

`ifdef VERILATOR
   /* every fill, for the checker (top.cc m68k_atc_fill): the reference's
    * translation of the same function code and VA in its memory.  attrs are
    * the walked MMUSR's low bits (the page's own W, CM, S, U1/U0, G, R), as
    * the reference's probe gives them */
   import "DPI-C" function void m68k_atc_fill(input int va, input int fc_s, input int pa, input int attrs);
   always_ff@(posedge clk)
     begin
	if(!reset && fill)
	  begin
	     m68k_atc_fill(int'(fill_va), int'({30'd0, fill_prog, fill_sup}), int'(fill_pa),
			   int'(fill_mmusr & 32'h7ff));
	  end
     end
`endif

   logic [N-1:0] r_valid;
   logic [N-1:0] r_sup;
   logic [19:0]  r_vpn[N-1:0];
   logic [19:0]  r_ppn[N-1:0];
   logic [1:0] 	 r_cm[N-1:0];
   logic [N-1:0] r_w;
   logic [N-1:0] r_m;

   logic [N-1:0] w_hits, w_rep_hits;
   always_comb
     begin
	for(integer i = 0; i < N; i = i + 1)
	  begin
	     w_hits[i] = r_valid[i] & (r_sup[i] == sup) & (r_vpn[i] == va[31:12]);
	     w_rep_hits[i] = r_valid[i] & (r_sup[i] == fill_sup) & (r_vpn[i] == fill_va[31:12]);
	  end
     end

   logic [LG_N-1:0] t_idx, t_rep_idx, r_replace;
   always_comb
     begin
	t_idx = 'd0;
	t_rep_idx = r_replace;
	for(integer i = N - 1; i >= 0; i = i - 1)
	  begin
	     if(w_hits[i])
	       begin
		  t_idx = LG_N'(i);
	       end
	     if(w_rep_hits[i])
	       begin
		  t_rep_idx = LG_N'(i);
	       end
	  end
     end

`ifdef VERILATOR
   always_ff@(negedge clk)
     begin
	if(!reset && active && req && ($countones(w_hits) > 1))
	  begin
	     $display("[GATC] multiple hits %b for va %x sup %b", w_hits, va, sup);
	     $stop();
	  end
     end
`endif

   always_ff@(posedge clk)
     begin
	hit <= reset ? 1'b0 : (active & req & (|w_hits));
	ppn <= r_ppn[t_idx];
	cm <= r_cm[t_idx];
	w <= r_w[t_idx];
	m <= r_m[t_idx];
     end

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_replace <= 'd0;
	  end
	else if(fill && (w_rep_hits == 'd0))
	  begin
	     r_replace <= ({1'b0, r_replace} == (N-1)) ? 'd0 : (r_replace + 'd1);
	  end
     end

   always_ff@(posedge clk)
     begin
	if(reset || clear)
	  begin
	     r_valid <= 'd0;
	  end
	else if(fill)
	  begin
	     r_valid[t_rep_idx] <= 1'b1;
	  end
     end

   always_ff@(posedge clk)
     begin
	if(fill)
	  begin
	     r_sup[t_rep_idx] <= fill_sup;
	     r_vpn[t_rep_idx] <= fill_va[31:12];
	     r_ppn[t_rep_idx] <= fill_pa[31:12];
	     r_cm[t_rep_idx] <= fill_mmusr[6:5];
	     r_w[t_rep_idx] <= fill_wp;
	     r_m[t_rep_idx] <= fill_m;
	  end
     end

`ifdef VERILATOR
   longint unsigned c_fills, c_flushes;
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     c_fills <= 0;
	     c_flushes <= 0;
	  end
	else
	  begin
	     if(fill) c_fills <= c_fills + 1;
	     if(clear && (r_valid != 'd0)) c_flushes <= c_flushes + 1;
	  end
     end
   final
     begin
	$display("[GATC] fills %0d, flushes of a non-empty ATC %0d", c_fills, c_flushes);
     end
`endif
endmodule // atc040

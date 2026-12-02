`include "machine.vh"
`include "rob.vh"

`ifdef VERILATOR
/* sim-only checker hooks (top.cc):
 *   m68k_walk_set   the walker's U / M write (the L2 ORed bits into a
 *                   descriptor with this read), mirrored into the checker's
 *                   memory (W1)
 *   m68k_walk_um    top.cc --walk-um: a probe walk sets U / M as an access's
 *                   walk would (the checker's reference does the same), so
 *                   the U / M path is exercised before the D-ATC (W4) makes
 *                   access walks
 *   m68k_walk_done  a walk finished: fc_s bit 0 supervisor, write, probe as
 *                   walked (the reference's own U / M writes under --walk-um
 *                   in --m68k mode); stale (W5): it was outstanding across a
 *                   pipeline restart */
import "DPI-C" function void m68k_walk_set(input int pa, input int bits);
import "DPI-C" function int m68k_walk_um();
import "DPI-C" function void m68k_walk_done(input int va, input int fc_s, input int write, input int probe,
					    input int stale);
`endif

/* The 68040 hardware table walker (FE68K.md "Milestone 2", W3; W4 adds the
 * l1d's D-ATC fills: req_probe = 0, answered with rsp_pa, rsp_wp and rsp_m
 * too).  Not the
 * SRMMU's mmu.sv (context table, ET encoding, walk caches): this is q800sim
 * cpu.cc mmu_translate's table search, for a VA that no TTR matches with
 * TC.E set (exec.sv resolves the TTR and TC.E = 0 cases at address
 * generation):
 *
 *   root     (S ? SRP : URP) & ~0x1ff  + 4 * VA[31:25]    valid if UDT >= 2
 *   pointer  root desc & ~0x1ff        + 4 * VA[24:18]    valid if UDT >= 2
 *   page     4K: ptr desc & ~0xff      + 4 * VA[17:12]
 *            8K: ptr desc & ~0x7f      + 4 * VA[17:13]    (TC.P)
 *            PDT 2 (indirect): one more read at desc & ~3, whose PDT must
 *            be 1 or 3; PDT 0 (or 2 after an indirect) is invalid
 *
 * WP accumulates over the root, pointer and (final) page descriptors.  The
 * result: MMUSR = (pg & pmask) | (pg & 0x7e4) | R, exactly q800sim's (no M,
 * no T: compared after every 68k instruction); PA = (pg & pmask) | (VA &
 * ~pmask); a fault on an invalid descriptor (MMUSR 0), a supervisor-only
 * page for a user access, or a write with WP (MMUSR as for a valid page).
 * The walker's memory never answers with a bus error, so MMUSR 0x800 (B)
 * cannot occur.
 *
 * U / M: a non-probe walk sets U on the root and pointer descriptors it
 * finds valid, and U (M too for a write) on a page descriptor that does not
 * fault -- q800sim's writes.  They are made by the L2 inside each table read
 * (as the SRMMU's R/M, mmu.sv), atomic with it: mem_req_data carries, in the
 * entry's bus word, the bits to OR and in its bits 1:0 (descriptor bits
 * 25:24, never one to set) the descriptor kind, which l2.sv pte_set checks
 * against the word it read:
 *   1  a table (root / pointer) descriptor: OR if UDT[1] (resident)
 *   2  a page descriptor, supervisor access: OR if PDT is 1 or 3 (never an
 *      indirect pointer, PDT 2) and not (M requested and W set)
 *   3  the same for a user access, and not if S is set
 * The accumulated WP of the table levels is the walker's: a write with WP
 * already set asks for no bits on the page.  Every bit the walker expects the
 * L2 to have written is mirrored into the checker (m68k_walk_set).  A probe
 * (PTEST) writes nothing.
 *
 * The second-level ATC (sparc mmu.sv's second-level TLB, LG_L2ATC_ENTRIES):
 * a direct-mapped table of completed walks, indexed by VA[19:12] ^ S and
 * tagged {S, VA[31:12]}, one entry per 4K (an 8K page fills one per half, as
 * the D-ATC does). It is looked up in LOOKUP (the cycle after the request:
 * its read is registered). A hit answers the walk without reading memory,
 * and is taken only when a full walk would write nothing: the walk that
 * filled the entry set every U bit, so a read hits, and a write hits only an
 * entry with M set and no write protect (otherwise the full walk sets M or
 * faults). Probes (PTEST) neither look up nor fill. A walk that faults does
 * not fill. Every flush (any PFLUSH, a TC / TTR / URP / SRP write) and reset
 * clear it, and a walk in flight across a flush fills nothing (r_nofill).
 *
 * A lookup-only request (req_look, l1d.sv: a D-ATC miss that has not
 * waited for its older stores) answers from the second level or, on a miss,
 * with rsp_nohit and nothing read or written: the requester then makes the
 * full walk under its drain rules. The checker hook is not called for it.
 *
 * One walk at a time; requests are pulses, the requester holds nothing (the
 * request is latched).  The memory port is mmu.sv's (GNT_MMU on the L1 -> L2
 * port, core_l1d_l1i.sv), which the SRMMU leaves idle in m68k / uisa mode. */
module mmu040(clk,
	      reset,
	      tc,
	      urp,
	      srp,
	      req_valid,
	      req_va,
	      req_sup,
	      req_write,
	      req_probe,
	      req_insn,
	      req_look,
	      flush,
	      busy,
	      rsp_valid,
	      stale,
	      rsp_fault,
	      rsp_mmusr,
	      rsp_pa,
	      rsp_wp,
	      rsp_m,
	      rsp_nohit,
	      mem_req_valid,
	      mem_req_addr,
	      mem_req_data,
	      mem_req_ack,
	      mem_rsp_valid,
	      mem_rsp_data);
   input logic clk;
   input logic reset;
   input logic [31:0] tc;
   input logic [31:0] urp;
   input logic [31:0] srp;

   input logic 	      req_valid;
   input logic [31:0] req_va;
   input logic 	      req_sup;
   input logic 	      req_write;
   input logic 	      req_probe;
   /* W6: the walk is the front end's ITLB's (instruction space: only the
    * checker hook's function code differs -- the table search is the same) */
   input logic 	      req_insn;
   input logic 	      req_look;   /* lookup only: the second level, no table read */
   input logic 	      flush;   /* the ATC flush: clears the second-level ATC */
   output logic       busy;
   output logic       rsp_valid;
   input logic 	      stale;   /* W5: l1d.sv gwalk_stale (the checker hook only) */
   output logic       rsp_fault;
   output logic [31:0] rsp_mmusr;
   output logic [31:0] rsp_pa;
   /* W4 (the D-ATC fill): the write protect accumulated over the root,
    * pointer and page descriptors, and the page's M after the walk */
   output logic        rsp_wp;
   output logic        rsp_m;
   output logic        rsp_nohit;   /* a lookup-only request missed: no answer */

   output logic        mem_req_valid;
   output logic [`PA_WIDTH-1:0] mem_req_addr;   /* line aligned */
   output logic [127:0] 	mem_req_data;
   input logic 			mem_req_ack;
   input logic 			mem_rsp_valid;
   input logic [127:0] 		mem_rsp_data;

   typedef enum logic [2:0] {
			     IDLE,
			     LOOKUP,
			     RD,
			     RD_WAIT,
			     DONE
			     } state_t;
   state_t r_state, n_state;
   /* level: 0 root, 1 pointer, 2 page, 3 the page an indirect descriptor names */
   logic [1:0] r_level, n_level;
   logic [31:0] r_ea, n_ea;
   logic [31:0] r_va, n_va;
   logic 	r_sup, n_sup, r_write, n_write, r_probe, n_probe;
   logic 	r_insn;   /* (W6: the checker hook's FC only) */
   logic 	r_wp, n_wp;
   logic 	r_fault, n_fault;
   logic [31:0] r_mmusr, n_mmusr, r_pa, n_pa;
   logic 	r_m, n_m;
   logic 	r_mem_req, n_mem_req;
   logic 	r_rsp, n_rsp;

   /* the second-level ATC */
   localparam LG_L2A = `LG_L2ATC_ENTRIES;
   localparam L2A_ON = (LG_L2A != 0);
   localparam LG_L2A_A = L2A_ON ? LG_L2A : 1;
   typedef struct packed {
      logic 	   sup;
      logic [19:0] tag;     /* VA[31:12] */
      logic [19:0] ppn;     /* PA[31:12] */
      logic [11:0] mmusr;   /* the walk's MMUSR low bits (the high ones are PA's under pmask) */
      logic 	   wp;
      logic 	   m;
   } l2a_ent_t;
   l2a_ent_t r_l2a[(1<<LG_L2A_A)-1:0];
   l2a_ent_t r_l2a_q;
   logic [(1<<LG_L2A_A)-1:0] r_l2a_v;
   logic 	r_l2a_qv;
   logic 	r_nofill, n_nofill;
   logic 	r_walked, n_walked;   /* this answer came from memory (it may fill) */
   logic 	r_look, n_look, r_nohit, n_nohit;
   logic 	t_l2a_wr;
   function automatic logic [LG_L2A_A-1:0] l2a_idx(input logic [31:0] va, input logic s);
      begin
	 l2a_idx = LG_L2A_A'(va[31:12]) ^ LG_L2A_A'({s, {(LG_L2A_A-1){1'b0}}});
      end
   endfunction
   wire 	w_l2a_hit = L2A_ON & r_l2a_qv & (r_l2a_q.sup == r_sup) & (r_l2a_q.tag == r_va[31:12]) &
			    !(r_nofill | flush) &
			    (!r_write | (r_l2a_q.m & !r_l2a_q.wp));

   /* --walk-um (top.cc): probes walk as accesses do (sim only) */
   logic 	r_um;
`ifdef VERILATOR
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_um <= (m68k_walk_um() != 0);
	  end
     end
`else
   always_ff@(posedge clk)
     begin
	r_um <= 1'b0;
     end
`endif
   wire 	w_um = r_um;

   wire 	w_p8k = tc[14];
   wire [31:0] 	w_pmask = w_p8k ? 32'hffffe000 : 32'hfffff000;

   /* the entry at r_ea in a 128-bit line: bus word k holds the bytes at
    * line + 4k little-endian, so the big-endian descriptor is that word
    * byte-swapped (mmu.sv) */
   wire [31:0] w_bus_word = (r_ea[3:2] == 2'd0) ? mem_rsp_data[31:0] :
			    (r_ea[3:2] == 2'd1) ? mem_rsp_data[63:32] :
			    (r_ea[3:2] == 2'd2) ? mem_rsp_data[95:64] :
			    mem_rsp_data[127:96];
   wire [31:0] w_d = {w_bus_word[7:0], w_bus_word[15:8], w_bus_word[23:16], w_bus_word[31:24]};

   /* the bits this read asks the L2 to set (descriptor layout: U 0x8, M 0x10)
    * and its kind; none for a probe, nor on the page for a write the table
    * levels already write-protect */
   wire 	w_tbl = (r_level == 2'd0) | (r_level == 2'd1);
   wire [31:0] 	w_set = r_probe ? 32'd0 :
			w_tbl ? 32'h8 :
			(r_write & r_wp) ? 32'd0 :
			(32'h8 | (r_write ? 32'h10 : 32'h0));
   wire [1:0] 	w_kind = w_tbl ? 2'd1 : (r_sup ? 2'd2 : 2'd3);
   wire [31:0] 	w_set_word = (w_set == 32'd0) ? 32'd0 :
			     ({w_set[7:0], w_set[15:8], w_set[23:16], w_set[31:24]} | {30'd0, w_kind});

   /* did the L2 apply w_set to w_d (l2.sv pte_set's rule, from the walker's side) */
   wire 	w_set_ok = w_tbl ? w_d[1] :
			   (w_d[0] & !(!r_sup & w_d[7]) & !(w_set[4] & w_d[2]));

   /* the page descriptor's verdict (levels 2 and 3, not indirect) */
   wire 	w_pg_valid = (w_d[1:0] == 2'd1) | (w_d[1:0] == 2'd3);
   wire 	w_pg_wp = r_wp | w_d[2];
   wire [31:0] 	w_pg_mmusr = (w_d & w_pmask) | (w_d & 32'h7e4) | 32'h1;

   assign busy = (r_state != IDLE);
   assign rsp_valid = r_rsp;
   assign rsp_fault = r_fault;
   assign rsp_mmusr = r_mmusr;
   assign rsp_pa = r_pa;
   assign rsp_wp = r_wp;
   assign rsp_m = r_m;
   assign rsp_nohit = r_nohit;
   assign mem_req_valid = r_mem_req;
   assign mem_req_addr = {{(`PA_WIDTH-32){1'b0}}, r_ea[31:4], 4'd0};
   assign mem_req_data = {(r_ea[3:2] == 2'd3) ? w_set_word : 32'd0,
			  (r_ea[3:2] == 2'd2) ? w_set_word : 32'd0,
			  (r_ea[3:2] == 2'd1) ? w_set_word : 32'd0,
			  (r_ea[3:2] == 2'd0) ? w_set_word : 32'd0};

   always_comb
     begin
	n_state = r_state;
	n_level = r_level;
	n_ea = r_ea;
	n_va = r_va;
	n_sup = r_sup;
	n_write = r_write;
	n_probe = r_probe;
	n_wp = r_wp;
	n_fault = r_fault;
	n_mmusr = r_mmusr;
	n_pa = r_pa;
	n_m = r_m;
	n_mem_req = r_mem_req & !mem_req_ack;
	n_rsp = 1'b0;
	n_nofill = r_nofill | flush;
	n_walked = r_walked;
	n_look = r_look;
	n_nohit = r_nohit;
	t_l2a_wr = 1'b0;
	case(r_state)
	  IDLE:
	    begin
	       if(req_valid)
		 begin
		    n_va = req_va;
		    n_sup = req_sup;
		    n_write = req_write;
		    n_probe = req_probe & !w_um;
		    n_wp = 1'b0;
		    n_fault = 1'b0;
		    n_mmusr = 32'd0;
		    n_pa = 32'd0;
		    n_m = 1'b0;
		    n_level = 2'd0;
		    n_ea = ((req_sup ? srp : urp) & 32'hfffffe00) + {23'd0, req_va[31:25], 2'd0};
		    n_nofill = flush;
		    n_walked = 1'b1;
		    n_look = req_look & !req_probe;
		    n_nohit = 1'b0;
		    n_state = (L2A_ON & !req_probe) ? LOOKUP : RD;
		    if(req_look & !req_probe & !L2A_ON)
		      begin
			 n_walked = 1'b0;
			 n_nohit = 1'b1;
			 n_state = DONE;
		      end
		 end
	    end
	  LOOKUP:
	    begin
	       /* r_l2a_q was read with this walk's VA */
	       if(w_l2a_hit)
		 begin
		    n_walked = 1'b0;
		    n_pa = {r_l2a_q.ppn, r_va[11:0]};
		    n_mmusr = ({r_l2a_q.ppn, 12'd0} & w_pmask) | {20'd0, r_l2a_q.mmusr};
		    n_wp = r_l2a_q.wp;
		    n_m = r_l2a_q.m;
		    n_fault = 1'b0;
		    n_state = DONE;
		 end
	       else if(r_look)
		 begin
		    n_walked = 1'b0;
		    n_nohit = 1'b1;
		    n_state = DONE;
		 end
	       else
		 begin
		    n_state = RD;
		 end
	    end
	  RD:
	    begin
	       n_mem_req = 1'b1;
	       n_state = RD_WAIT;
	    end
	  RD_WAIT:
	    begin
	       if(mem_rsp_valid)
		 begin
		    if(w_tbl)
		      begin
			 if(!w_d[1])
			   begin
			      /* UDT 0 / 1: invalid */
			      n_fault = 1'b1;
			      n_mmusr = 32'd0;
			      n_state = DONE;
			   end
			 else
			   begin
			      n_wp = r_wp | w_d[2];
			      n_level = r_level + 2'd1;
			      n_ea = (r_level == 2'd0) ? ((w_d & 32'hfffffe00) + {23'd0, r_va[24:18], 2'd0}) :
				     w_p8k ? ((w_d & 32'hffffff80) + {25'd0, r_va[17:13], 2'd0}) :
				     ((w_d & 32'hffffff00) + {24'd0, r_va[17:12], 2'd0});
			      n_state = RD;
			   end
		      end
		    else if((r_level == 2'd2) && (w_d[1:0] == 2'd2))
		      begin
			 /* indirect: the page descriptor is at desc & ~3 */
			 n_level = 2'd3;
			 n_ea = {w_d[31:2], 2'd0};
			 n_state = RD;
		      end
		    else if(!w_pg_valid)
		      begin
			 n_fault = 1'b1;
			 n_mmusr = 32'd0;
			 n_state = DONE;
		      end
		    else
		      begin
			 n_wp = w_pg_wp;
			 n_mmusr = w_pg_mmusr;
			 n_pa = (w_d & w_pmask) | (r_va & ~w_pmask);
			 n_fault = (w_d[7] & !r_sup) | (r_write & w_pg_wp);
			 n_m = w_d[4] | (r_write & !r_probe & !w_pg_wp);
			 n_state = DONE;
		      end
		 end
	    end
	  DONE:
	    begin
	       n_rsp = 1'b1;
	       n_state = IDLE;
	       /* a full access walk that did not fault fills the second level
		* (not one outstanding across a pipeline restart: the D-ATC drops
		* that fill too, W5) */
	       t_l2a_wr = L2A_ON & r_walked & !r_probe & !r_fault & !r_nofill & !flush & !stale;
	    end
	  default:
	    begin
	    end
	endcase // case (r_state)
     end // always_comb

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_state <= IDLE;
	     r_mem_req <= 1'b0;
	     r_rsp <= 1'b0;
	  end
	else
	  begin
	     r_state <= n_state;
	     r_mem_req <= n_mem_req;
	     r_rsp <= n_rsp;
	  end
	r_level <= n_level;
	r_ea <= n_ea;
	r_va <= n_va;
	r_sup <= n_sup;
	r_write <= n_write;
	r_probe <= n_probe;
	if((r_state == IDLE) && req_valid)
	  begin
	     r_insn <= req_insn;
	  end
	r_wp <= n_wp;
	r_fault <= n_fault;
	r_mmusr <= n_mmusr;
	r_pa <= n_pa;
	r_m <= n_m;
	r_walked <= n_walked;
	r_look <= n_look;
	r_nohit <= reset ? 1'b0 : n_nohit;
     end // always_ff@ (posedge clk)

   /* the second-level ATC: a registered read (RAM), its valid bits in flops */
   always_ff@(posedge clk)
     begin
	r_l2a_q <= r_l2a[l2a_idx(n_va, n_sup)];
	if(t_l2a_wr)
	  begin
	     r_l2a[l2a_idx(r_va, r_sup)] <= '{sup: r_sup, tag: r_va[31:12], ppn: r_pa[31:12],
					    mmusr: r_mmusr[11:0], wp: r_wp, m: r_m};
	  end
     end
   always_ff@(posedge clk)
     begin
	if(reset | flush)
	  begin
	     r_l2a_v <= 'd0;
	     r_l2a_qv <= 1'b0;
	  end
	else
	  begin
	     r_l2a_qv <= r_l2a_v[l2a_idx(n_va, n_sup)];
	     if(t_l2a_wr)
	       begin
		  r_l2a_v[l2a_idx(r_va, r_sup)] <= 1'b1;
	       end
	  end
	r_nofill <= reset ? 1'b1 : n_nofill;
     end

`ifdef VERILATOR
   /* the checker: each U / M write the L2 made with a read (the bits it did
    * not already hold), and the walk's end */
   longint unsigned c_walks, c_reads, c_sets, c_faults, c_indirect, c_l2a_hits, c_looks, c_look_miss;
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     c_walks <= 0; c_reads <= 0; c_sets <= 0; c_faults <= 0; c_indirect <= 0; c_l2a_hits <= 0; c_looks <= 0; c_look_miss <= 0;
	  end
	else
	  begin
	     if((r_state == RD_WAIT) && mem_rsp_valid)
	       begin
		  c_reads <= c_reads + 1;
		  if((w_set != 32'd0) && w_set_ok && ((w_d | w_set) != w_d))
		    begin
		       c_sets <= c_sets + 1;
		       m68k_walk_set(int'(r_ea), int'(w_set));
		    end
		  if(!w_tbl && (r_level == 2'd2) && (w_d[1:0] == 2'd2))
		    begin
		       c_indirect <= c_indirect + 1;
		    end
	       end
	     if((r_state == LOOKUP) && w_l2a_hit)
	       begin
		  c_l2a_hits <= c_l2a_hits + 1;
	       end
	     if((r_state == DONE) && r_look)
	       begin
		  c_looks <= c_looks + 1;
		  if(r_nohit) c_look_miss <= c_look_miss + 1;
	       end
	     if((r_state == DONE) && !r_nohit)
	       begin
		  c_walks <= c_walks + 1;
		  if(r_fault) c_faults <= c_faults + 1;
		  m68k_walk_done(int'(r_va), {30'd0, r_insn, r_sup}, {31'd0, r_write}, {31'd0, r_probe}, {31'd0, stale});
	       end
	  end
     end
   final
     begin
	$display("[WALK040] lookup-only requests %0d (missed %0d)", c_looks, c_look_miss);
	$display("[WALK040] walks %0d (faulted %0d), second-level ATC hits %0d, descriptor reads %0d (indirect %0d), U/M writes %0d",
		 c_walks, c_faults, c_l2a_hits, c_reads, c_indirect, c_sets);
     end
`endif
endmodule // mmu040

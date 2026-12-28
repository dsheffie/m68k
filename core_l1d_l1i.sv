`include "machine.vh"
`include "rob.vh"
`include "uop.vh"

module core_l1d_l1i(clk, 
		    reset,
		    sys_reset,
		    retire_allowed,
		    single_step,
		    pmu_sel,
		    pmu_value,
		    crack_mode,
		    pla_only,
		    m68k_mode,
		    m68k_ipl,
		    m68k_irq_ack,
		    m68k_rsto,
		    m68k_irq_ack_level,
		    bp_enable,
		    fault_clear,
		    bp_pc,
		    bp_wp_addr,
		    bp_wp_val,
		    bp_fault_only,
		    rt_oneshot,
		    l2_nocache,
		    step,
		    in_flush_mode,
		    resume,
		    resume_pc,
		    ready_for_resume,
		    
		    mem_req_valid, 
		    mem_req_addr, 
		    mem_req_store_data,
		    mem_req_opcode,
		    mem_req_mask,
		    mem_req_uncached,
		    mem_rsp_valid,
		    mem_rsp_bad,
		    mem_rsp_retry,
		    mem_rsp_load_data,
		    
		    retire_fp_reg_ptr,
		    retire_fp_reg_data,
		    retire_fp_reg_valid,
		    retire_fp_reg_two_ptr,
		    retire_fp_reg_two_data,
		    retire_fp_reg_two_valid,
		    retire_fcr_reg_ptr,
		    retire_fcr_reg_data,
		    retire_fcr_reg_valid,
		    retire_fcr_reg_two_ptr,
		    retire_fcr_reg_two_data,
		    retire_fcr_reg_two_valid,
		    retire_load_addr,
		    retire_load_addr_two,
		    wf_epc,
		    wf_badv,
		    wf_stat,
		    retire_reg_ptr,
		    retire_reg_data,
		    retire_reg_valid,
		    retire_reg_two_ptr,
		    retire_reg_two_data,
		    retire_reg_two_valid,
		    retire_breg_ptr,
		    retire_breg_data,
		    retire_breg_valid,
		    retire_breg_two_ptr,
		    retire_breg_two_data,
		    retire_breg_two_valid,
		    retire_valid,
		    retire_two_valid,
		    retire_pc,
		    retire_two_pc,
		    retire_insn_end,
		    retire_two_insn_end,
		    retire_mc,
		    retire_two_mc,
`ifdef VERILATOR
		    retire_uop_valid,
		    retire_uop_two_valid,
		    retire_insn,
		    retire_two_insn,
`endif
		    retire_op,
		    retire_two_op,
		    branch_pc,
		    branch_pc_valid,		    
		    branch_fault,
		    l1i_cache_accesses,
		    l1i_cache_hits,
		    l1d_cache_accesses,
		    l1d_cache_hits,
		    l2_cache_accesses,
		    l2_cache_hits,
		    got_break,
		    fault_tt,
		    fault_pc,
		    got_ud,
		    got_bad_addr,
		    core_state,
		    l1i_state,
		    l1d_state,
		    l2_state,
		    l2_rsp_state,
		    inflight,
		    dbg_rob_inflight,
		    epc,
		    dbg_frozen,
		    dbg_wp_data,
		    l1i_flush_done,
		    l1d_flush_done,
		    l2_flush_done,
		    ext_flush_req,
		    ext_flush_done,
		    ext_flush_ppn,
		    ext_flush_whole,
		    ext_flush_drop,
		    ext_flush_dirty_cnt,
		    dbg_flush,
		    dma_inval_req,
		    dma_inval_addr,
		    dma_inval_ack,
		    snoop_req_valid,
		    snoop_req_addr,
		    snoop_req_ack,
		    snoop_req_wbinv,
		    snoop_done,
		    dbg_head_pc,
		    dbg_head_status,
		    dbg_head_fetch_cycle,
		    dbg_head_alloc_cycle,
		    dbg_serialize_cycle,
		    dbg_cycle,
		    dbg_oldest_first_pending,
		    dbg_trace_index,
		    dbg_trace_data,
		    dbg_trace_wptr
		    );

   localparam L1D_CL_LEN = 1 << `LG_L1D_CL_LEN;
   localparam L1D_CL_LEN_BITS = 1 << (`LG_L1D_CL_LEN + 3);
   
   input logic clk;
   input logic reset;
   /* a system reset (the SS-20 sysctrl): resets the core as reset does, except
    * the MMU keeps its context, table pointer and fault registers (mmu.sv) */
   input logic sys_reset;
   wire w_reset = reset | sys_reset;
   input logic retire_allowed;
   
   
   input logic single_step;
   /* HW_TOPDOWN counters: 0-15 the core's (core.sv), 16-23 this module's (below);
    * pmu_value follows pmu_sel two cycles later */
   input logic [4:0] pmu_sel;
   output logic [47:0] pmu_value;
   /* test-only uop cracking (decode_uisa.sv crack, uop.vh CRACK_*); 0 in use */
   input logic [15:0] crack_mode;   /* [13:6]: fe_uisa.sv's long-flow pads; [15:14] S7 fold (uop.vh) */
   /* --m68k: PLA-only mode (dec68k.sv): no slow path; an instruction off the
    * fast path decodes as a stop (uop.vh UISA_TT_PLAONLY) */
   input logic pla_only;
   /* ooo_core --m68k: the C++ 68k front end (fe.sv) feeds the core instead
    * of the l1i and fe_uisa (which then never restart: the l1i stays idle).
    * Held for the whole run; 0 leaves the uisa machine exactly as it was. */
   input logic m68k_mode;
   /* m68k mode (FE68K.md S6): the interrupt priority level pins (top.cc's
    * test source), and the interrupt acknowledge (the front end's, when the
    * interrupt's routine has retired: the source drops the request) */
   input logic [2:0] m68k_ipl;
   output logic m68k_irq_ack;
   /* the 68040's RSTO (active high here): a RESET instruction holds it for 512
    * cycles or more, to reset what is outside the processor */
   output logic m68k_rsto;
   output logic [2:0] m68k_irq_ack_level;
   input logic bp_enable;
   input logic fault_clear;
   input logic [31:0] bp_pc;
   input logic [31:0] bp_wp_addr;
   input logic [31:0] bp_wp_val;
   input logic bp_fault_only;
   input logic rt_oneshot;
   input logic l2_nocache;
   input logic step;
   input logic resume;
   input logic [(`M_WIDTH-1):0] resume_pc;
   output logic 		in_flush_mode;
   output logic 		ready_for_resume;
   

   logic [(`M_WIDTH-1):0] 	restart_pc;
   logic 			restart_valid;
   logic 			restart_mc;   /* core.sv: the restart pc is a millicode address (fe only) */
   logic 			restart_irq;  /* core.sv B5: the wake from STOPPED, the interrupt first (fe only) */
   logic 			restart_ack;
   wire 			w_l1i_restart_ack, w_cxx_restart_ack;   /* the front ends' (m68k_mode mux) */
   logic [`LG_BPU_TBL_SZ-1:0] 	branch_bpu_idx;
   logic [5:0] 			retire_frec;   /* R2: core.sv retire_frec */
   logic [`M_WIDTH-1:0] 	branch_npc;    /* R2: the retired branch's end, record, millicode bit */
   logic [5:0] 			branch_frec;
   logic 			branch_mc;
   logic 			took_branch;

   logic [(`M_WIDTH-1):0] 	t_branch_pc;
   logic [(`M_WIDTH-1):0] 	t_branch_target;
   logic 			t_branch_is_indirect;
   br_type_t 			t_branch_type;
   logic 			t_branch_pc_valid;
   logic 			t_branch_fault;

   output logic [(`M_WIDTH-1):0] branch_pc;
   output logic 		 branch_pc_valid;
   output logic 		 branch_fault;
   
   assign branch_pc = t_branch_pc;
   assign branch_pc_valid = t_branch_pc_valid;   
   assign branch_fault = t_branch_fault;

   output logic [63:0] 			l1i_cache_accesses;
   output logic [63:0] 			l1i_cache_hits;
   output logic [63:0] 			l1d_cache_accesses;
   output logic [63:0] 			l1d_cache_hits;
   output logic [63:0] 			l2_cache_accesses;
   output logic [63:0] 			l2_cache_hits;   

   
   /* mem port */
   output logic 		 mem_req_valid;
   output logic [`PA_WIDTH-1:0] 	 mem_req_addr;
   output logic [127:0] 	 mem_req_store_data;
   output logic [4:0] 		 mem_req_opcode;
   output logic [15:0]		 mem_req_mask;
   output logic 		 mem_req_uncached;
   
   
   input logic  			  mem_rsp_valid;
   input logic				  mem_rsp_bad;
   input logic				  mem_rsp_retry;   /* the uncached load was NACKed (l2.sv) */
   
   input logic [127:0] 			  mem_rsp_load_data;

   /* henry_soc taps.  The FP / FCR retire ports are the core's (core.sv).  The
    * retiring loads' VAs are stubs: no core implements them, and they are tied
    * to zero so the SoC elaborates (they READ ZERO, they are not measurements).
    * Implement them for real before trusting any register that shows them. */
   output logic [4:0] 			  retire_fp_reg_ptr;
   output logic [`FP_WIDTH-1:0]		  retire_fp_reg_data;
   output logic 			  retire_fp_reg_valid;
   output logic [4:0] 			  retire_fp_reg_two_ptr;
   output logic [`FP_WIDTH-1:0]		  retire_fp_reg_two_data;
   output logic 			  retire_fp_reg_two_valid;
   output logic [4:0] 			  retire_fcr_reg_ptr;
   output logic [`M_WIDTH-1:0]		  retire_fcr_reg_data;
   output logic 			  retire_fcr_reg_valid;
   output logic [4:0] 			  retire_fcr_reg_two_ptr;
   output logic [`M_WIDTH-1:0]		  retire_fcr_reg_two_data;
   output logic 			  retire_fcr_reg_two_valid;
   output logic [31:0] 			  retire_load_addr;
   output logic [31:0] 			  retire_load_addr_two;
   output logic [31:0] 			  wf_epc;
   output logic [31:0] 			  wf_badv;
   output logic [31:0] 			  wf_stat;

   assign retire_load_addr         = 32'd0;
   assign retire_load_addr_two     = 32'd0;
   assign wf_epc                   = 32'd0;
   assign wf_badv                  = 32'd0;
   assign wf_stat                  = 32'd0;

   output logic [`LG_PRF_ENTRIES-1:0] 	  retire_reg_ptr;
   output logic [`M_WIDTH-1:0]		  retire_reg_data;
   output logic 			  retire_reg_valid;

   output logic [`LG_PRF_ENTRIES-1:0] 	  retire_reg_two_ptr;
   output logic [`M_WIDTH-1:0]		  retire_reg_two_data;
   output logic 			  retire_reg_two_valid;
   output logic [`LG_PRF_ENTRIES-1:0] 	  retire_breg_ptr;
   output logic [`M_WIDTH-1:0]		  retire_breg_data;
   output logic 			  retire_breg_valid;
   output logic [`LG_PRF_ENTRIES-1:0] 	  retire_breg_two_ptr;
   output logic [`M_WIDTH-1:0]		  retire_breg_two_data;
   output logic 			  retire_breg_two_valid;
   
   output logic 			  retire_valid;
   output logic 			  retire_two_valid;
   output logic [(`M_WIDTH-1):0] 	  retire_pc;
   output logic [(`M_WIDTH-1):0] 	  retire_two_pc;
   /* the 68k front end's per-uop bits of the retiring uops (uop.vh insn_end, mc):
    * the checker steps the 68040 at insn_end (top.cc) */
   output logic 			  retire_insn_end;
   output logic 			  retire_two_insn_end;
   output logic 			  retire_mc;
   output logic 			  retire_two_mc;
`ifdef VERILATOR
   /* every retiring uop (core.sv retired_rob_ptr_valid / _two_valid; retire_valid
    * is only instruction ends): top.cc's CPI breakdown and UPC */
   output logic 			  retire_uop_valid;
   output logic 			  retire_uop_two_valid;
   output logic [31:0] 			  retire_insn;
   output logic [31:0] 			  retire_two_insn;
`endif

   output logic [8:0]			  retire_op;
   output logic [8:0]			  retire_two_op;   
   
   logic 				  retired_call;
   logic 				  retired_ret;

   logic 				  retired_rob_ptr_valid;
   logic 				  retired_rob_ptr_two_valid;
   logic [`LG_ROB_ENTRIES-1:0] 		  retired_rob_ptr;
   logic [`LG_ROB_ENTRIES-1:0] 		  retired_rob_ptr_two;

   
   output logic 			  got_break;
   output logic [7:0] 			  fault_tt;
   output logic [31:0] 			  fault_pc;
   output logic 			  got_ud;
   output logic 			  got_bad_addr;
   
   output logic [`LG_ROB_ENTRIES:0] 	  inflight;
   output logic [31:0]                    dbg_rob_inflight;
   wire [(1<<`LG_ROB_ENTRIES)-1:0] w_core_dbg_rob, w_l1d_dbg_rob;
   /* 32b AXI debug reg = {l1d, core} x 16 ROB entries; a larger ROB shows only entries 15..0 */
   generate
      if(`LG_ROB_ENTRIES > 4)
	begin
	   assign dbg_rob_inflight = {w_l1d_dbg_rob[15:0], w_core_dbg_rob[15:0]};
	end
      else
	begin
	   assign dbg_rob_inflight = {{(16-(1<<`LG_ROB_ENTRIES)){1'b0}}, w_l1d_dbg_rob,
				      {(16-(1<<`LG_ROB_ENTRIES)){1'b0}}, w_core_dbg_rob};
	end
   endgenerate
   output logic [4:0]			  core_state; 
   output logic [3:0]			  l1i_state;
   output logic [3:0]			  l1d_state;
   output logic [3:0]			  l2_state;
   output logic [3:0]			  l2_rsp_state;
   
   output logic [`M_WIDTH-1:0]		  epc;
   output logic [2:0]			  dbg_frozen;
   output logic [31:0]			  dbg_wp_data;

   
      
   output logic			 l1d_flush_done;
   output logic			 l1i_flush_done;
   output logic			 l2_flush_done;
   /* DMA-completion invalidate (henry SoC -> L1D, which forwards MEM_INVL to L2).
    * Independent of the CPU CACHE-op handshake: the core never stalls on it, and
    * it must NOT pulse l1d flush_complete (that latches into the whole-cache flush
    * arbiter above and would falsely satisfy a pending CACHE_FLUSH). */
   /* Whole-cache flush request from the SoC (DMA completion).  Feeds the SAME
    * L1I->L1D->L2 sequencer the CPU's CACHE_FLUSH uses; the sticky req/done
    * latches below mean a concurrent CPU request cannot be dropped.  Over-
    * flushing is always safe, so a shared sequence satisfying both is fine.
    * Observe completion via in_flush_mode (r_flush) going 1 -> 0. */
   input logic 		 ext_flush_req;
   /* Explicit completion PULSE for the external requester.  Do NOT have the SoC
    * poll in_flush_mode instead: r_flush takes a couple of cycles to rise after
    * ext_flush_req, so a requester that samples it immediately sees 0, concludes
    * the flush already finished, and drops the ordering guarantee silently.
    * Request -> wait for this pulse has no such gap. */
   output logic 	 ext_flush_done;
   /* what the ARM-requested flush covers, sampled with ext_flush_req: the physical
    * page, or (ext_flush_whole) the whole cache.  ext_flush_drop picks the page op:
    * 1 = drop without write back (after a deposit), 0 = write back + invalidate. */
   input logic [`PA_WIDTH-1:`LG_PG_SZ] ext_flush_ppn;
   input logic 		 ext_flush_whole;
   /* page mode only: 0 = write back + invalidate (before a transfer), 1 = drop
    * (after a deposit) */
   input logic 		 ext_flush_drop;
   /* dirty lines an XPG_INV page drop found (L1D + L2, saturating): nonzero = a page
    * was not cleaned before its DMA deposit, i.e. a coherence bug */
   output logic [15:0] 	 ext_flush_dirty_cnt;
   /* On-silicon flush diagnostics, readable over AXI even when the CORE is wedged
    * (mips-axi reads registers on the ARM bus).  REQ != DONE counts => a flush is
    * outstanding, and [2:0] says which stage owns it.  Localising the L2 stall
    * cost three board deploys without this. */
   output logic [31:0]   dbg_flush;
   input logic 		 dma_inval_req;
   input logic [`PA_WIDTH-1:0] dma_inval_addr;
   output logic 	 dma_inval_ack;
   input logic 		 snoop_req_valid;
   input logic [`PA_WIDTH-1:0] snoop_req_addr;
   output logic		 snoop_req_ack;
   input logic 		 snoop_req_wbinv;   /* 1 = WBINV (probe + writeback + invalidate), 0 = discard */
   output logic		 snoop_done;        /* the snoop has fully completed */
   output logic [31:0]  dbg_head_pc;
   output logic [31:0]  dbg_head_status;
   output logic [31:0]  dbg_head_fetch_cycle;
   output logic [31:0]  dbg_head_alloc_cycle;
   output logic [31:0]  dbg_serialize_cycle;
   output logic [31:0]  dbg_cycle;
   output logic         dbg_oldest_first_pending;
   input  logic [19:0]  dbg_trace_index;
   output logic [31:0]  dbg_trace_data;
   output logic [15:0]  dbg_trace_wptr;
      


   logic 				  head_of_rob_ptr_valid;
   logic [`LG_ROB_ENTRIES-1:0] 		  head_of_rob_ptr;
   logic 				  rob_one_insn;   /* core.sv: the ROB is one serialized instruction */
   logic 				  ser_order;      /* core.sv: B0, a re-run's program order */
   logic [`LG_ROB_ENTRIES-1:0] 		  ser_first_ptr;
   logic [(1<<`LG_ROB_ENTRIES)-1:0] 	  head_insn_mask;   /* core.sv: the head instruction's ROB entries (W4) */
   

   wire 				  flush_req_l1i, flush_req_l1d;
   logic 				  flush_cl_req;
   logic [`M_WIDTH-1:0] 		  flush_cl_addr;
   logic 				  flush_cl_inval;
   logic 				  flush_pg_req;
   logic 				  flush_discard;   /* uisa cinv: drop dirty L1D lines, keep the L2's */
   logic 				  flush_to_l2;     /* a CPUSHA stopping at the L2 (machine.vh CPUSH_TO_DRAM) */
   logic 				  flush_pg_8k;     /* the page op's page is 8 KB (TC.P) */
   wire 				  l1d_flush_complete;
   wire 				  l1i_flush_complete;
   /* per-line L1I invalidate (I-side CACHE ops), core <-> l1i only */
   wire 				  w_flush_line_req_l1i, w_l1i_flush_line_complete;
   /* the l1i's own flush completions.  In m68k mode the l1i is not the
    * instruction source (fe's fetch port is; it holds no lines and is not
    * coherent, FE68K.md S6) and stays IDLE, where it takes no flush: a
    * whole-L1I or per-line flush (cpush / cinv of the I-cache, millicode S4)
    * completes a cycle after its request (r_m68k_l1i_fl / _fline, always 0 in
    * uisa mode) */
   wire 				  w_l1i_flush_complete_raw, w_l1i_flush_line_complete_raw;
   /* S6: in m68k mode the I-side of a cpush / cinv goes to the 68k front
    * end's L1I (fe.sv's invalidate port: op = the scope, address =
    * flush_cl_addr), and its ack completes the core's request: a line's as
    * the per-line completion, a page's or the whole cache's as the whole-L1I
    * one (the core asks for those with flush_req_l1i) */
   logic 				  r_m68k_inv_line;
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_m68k_inv_line <= 1'b0;
	  end
	else if(m68k_mode & (flush_req_l1i | w_flush_line_req_l1i))
	  begin
	     r_m68k_inv_line <= w_flush_line_req_l1i;
	  end
     end
   /* (the l1i's own completions still pass: its reset-time flush) */
   assign l1i_flush_complete = w_l1i_flush_complete_raw | (m68k_mode & w_cxx_inv_ack & !r_m68k_inv_line);
   assign w_l1i_flush_line_complete = w_l1i_flush_line_complete_raw | (m68k_mode & w_cxx_inv_ack & r_m68k_inv_line);
   wire [`LG_L1I_NUM_SETS-1:0] 		  w_flush_line_idx_l1i;

   
   mem_req_t core_mem_req;
   mem_rsp_t core_mem_rsp;
   
   logic 				  core_mem_req_valid;
   logic 				  core_mem_req_ack;
   logic 				  core_mem_rsp_valid;
   logic 				  core_mem_blk_valid, core_mem_wake_valid;
   logic 				  core_mem_st_done_valid;
   logic [`LG_MEM_SCHED_ENTRIES-1:0] 	  core_mem_st_done_idx;
   lsu_sb_t lsu_sb;
   logic 				  restart_color;
   logic [1:0] 				  mem_color_busy;
   logic 				  mem_quiet;
   
   
   typedef enum logic [2:0] {
			     FLUSH_IDLE = 'd0,
			     WAIT_FOR_L1D_L1I = 'd1,
			     GOT_L1D = 'd2,
			     GOT_L1I = 'd3,
			     FLUSH_L2 = 'd4
   } flush_state_t;
   flush_state_t n_flush_state, r_flush_state;
   logic 	r_flush, n_flush;
   logic 	r_ext_pend, n_ext_pend;      /* an external flush is outstanding */
   logic 	r_ext_cov,  n_ext_cov;       /* the IN-FLIGHT sequence started while pending */
   logic 	r_ext_done, n_ext_done;
   /* the ARM's whole-cache flush now runs through the CORE, like an IRQ (decode
    * injects a serializing whole-L1D CACHE op; see core.sv ext_flush_req), so the
    * caches are never flushed under live core traffic.  The sequencer's own
    * ext path below is no longer driven (r_ext_pend stays 0). */
   wire 	w_core_ext_done;
   assign ext_flush_done = w_core_ext_done;

   logic [7:0] r_ext_req_cnt, r_ext_done_cnt;
   always_ff@(posedge clk)
     begin
	if(w_reset)
	  begin
	     r_ext_req_cnt <= 8'd0;
	     r_ext_done_cnt <= 8'd0;
	  end
	else
	  begin
	     if(ext_flush_req)
	       begin
		  r_ext_req_cnt <= r_ext_req_cnt + 8'd1;
	       end
	     if(w_core_ext_done)
	       begin
		  r_ext_done_cnt <= r_ext_done_cnt + 8'd1;
	       end
	  end
     end // always_ff

   assign dbg_flush = { r_ext_done_cnt,            /* [31:24] completed flushes */
			r_ext_req_cnt,             /* [23:16] requested flushes */
			5'd0,
			w_l2_flush_complete,       /* [10] */
			r_dn_l1d, r_dn_l1i,        /* [9:8] */
			r_req_l1d_l, r_req_l1i_l,  /* [7:6] */
			r_ext_done,                /* [5] */
			r_ext_cov,                 /* [4] */
			r_ext_pend,                /* [3] */
			r_flush_state[2:0] };      /* [2:0] 0=IDLE 4=FLUSH_L2 */

`ifdef VERILATOR
   /* Which stage stalls?  Print every flush-FSM transition plus the handshake
    * latches, and nag if a sequence sits in one state -- distinguishes "never
    * started" (stuck in FLUSH_IDLE waiting for mem_q_empty) from "started and
    * hung" (WAIT_FOR_L1D_L1I awaiting a cache that never completes) from
    * "L2 never finishes" (FLUSH_L2). */
   logic [63:0] r_dbg_cyc, r_dbg_stuck;
   always_ff@(posedge clk)
     begin
	if(w_reset)
	  begin
	     r_dbg_cyc <= 64'd0;
	     r_dbg_stuck <= 64'd0;
	  end
	else
	  begin
	     r_dbg_cyc <= r_dbg_cyc + 64'd1;
	     if(n_flush_state != r_flush_state)
	       begin
		  r_dbg_stuck <= 64'd0;
		  $display("[flushfsm] cyc=%0d st %0d->%0d req(i=%b d=%b) dn(i=%b d=%b) l2dn=%b pend=%b cov=%b",
			   r_dbg_cyc, r_flush_state, n_flush_state,
			   n_req_l1i_l, n_req_l1d_l, n_dn_l1i, n_dn_l1d,
			   w_l2_flush_complete, r_ext_pend, r_ext_cov);
	       end
	     else if(r_flush_state != FLUSH_IDLE)
	       begin
		  r_dbg_stuck <= r_dbg_stuck + 64'd1;
		  if(r_dbg_stuck == 64'd200000)
		    begin
		       $display("[flushfsm] STUCK cyc=%0d in st %0d for 200k cyc: req(i=%b d=%b) dn(i=%b d=%b) l2dn=%b pend=%b cov=%b",
				r_dbg_cyc, r_flush_state,
				n_req_l1i_l, n_req_l1d_l, n_dn_l1i, n_dn_l1d,
				w_l2_flush_complete, r_ext_pend, r_ext_cov);
		    end
	       end
	     else if(r_ext_pend && (r_dbg_stuck == 64'd200000))
	       begin
		  /* pending but FSM never left IDLE -> the cache never reached a
		   * quiescent point to begin the flush */
		  $display("[flushfsm] PEND-IN-IDLE cyc=%0d req(i=%b d=%b)", r_dbg_cyc, n_req_l1i_l, n_req_l1d_l);
	       end
	     else if(r_ext_pend)
	       begin
		  r_dbg_stuck <= r_dbg_stuck + 64'd1;
	       end
	  end
     end // always_ff
`endif
   logic 	r_flush_l2, n_flush_l2;
   /* sticky latches for the flush handshake: flush_req_l1i/l1d and
    * l1i/l1d_flush_complete arrive as SINGLE-CYCLE pulses.  The old arbiter checked
    * each pulse only in one specific state, so a pulse that arrived when the arbiter
    * was elsewhere (blast_icache32 fires CACHE ops back-to-back and timing drifts --
    * e.g. ROB-16 / skid-off) was LOST -> arbiter never chained the L2 flush -> the
    * core's CACHE_FLUSH waited forever on l2_flush_complete -> boot deadlock.  Latch
    * the pulses so none is dropped; cleared at sequence end (FLUSH_L2 done). */
   logic 	r_req_l1i_l, n_req_l1i_l;
   logic 	r_req_l1d_l, n_req_l1d_l;
   logic 	r_dn_l1i, n_dn_l1i;
   logic 	r_dn_l1d, n_dn_l1d;
   wire 	w_l2_flush_complete;
   wire 	w_l1_mem_rsp_valid;   
   wire 	w_l1_mem_rsp_bad;
   logic 	memq_empty;   
   assign in_flush_mode = r_flush;

 
   always_ff@(posedge clk)
     begin
	if(w_reset)
	  begin
	     r_flush_state <= FLUSH_IDLE;
	     r_flush <= 1'b0;
	     r_ext_pend <= 1'b0;
	     r_ext_cov <= 1'b0;
	     r_ext_done <= 1'b0;
	     r_flush_l2 <= 1'b0;
	     r_req_l1i_l <= 1'b0;
	     r_req_l1d_l <= 1'b0;
	     r_dn_l1i <= 1'b0;
	     r_dn_l1d <= 1'b0;
	  end
	else
	  begin
	     r_flush_state <= n_flush_state;
	     r_flush <= n_flush;
	     r_flush_l2 <= n_flush_l2;
	     r_ext_pend <= n_ext_pend;
	     r_ext_cov <= n_ext_cov;
	     r_ext_done <= n_ext_done;
	     r_req_l1i_l <= n_req_l1i_l;
	     r_req_l1d_l <= n_req_l1d_l;
	     r_dn_l1i <= n_dn_l1i;
	     r_dn_l1d <= n_dn_l1d;
	  end
     end // always_ff@ (posedge clk)

	      
   always_comb
     begin
	n_flush_state = r_flush_state;
	n_flush = r_flush;
	n_flush_l2 = 1'b0;
	/* accumulate the single-cycle req/complete pulses so no state can miss one */
	n_ext_pend  = r_ext_pend;
	n_ext_cov   = r_ext_cov;
	n_ext_done  = 1'b0;
	/* drive from the PENDING flag, not the request pulse: a request arriving
	 * mid-sequence would otherwise be stranded (pulse gone by the time the FSM
	 * returns to FLUSH_IDLE) and the SoC would wait for a done that never comes. */
	n_req_l1i_l = r_req_l1i_l | flush_req_l1i | n_ext_pend;
	n_req_l1d_l = r_req_l1d_l | flush_req_l1d | n_ext_pend;
	n_dn_l1i    = r_dn_l1i    | l1i_flush_complete;
	n_dn_l1d    = r_dn_l1d    | l1d_flush_complete;

	case(r_flush_state)
	  FLUSH_IDLE:
	    begin
	       /* between sequences the complete-latches must read clear so a stale
		* prior-sequence pulse can't pre-satisfy this one. */
	       n_dn_l1i = 1'b0;
	       n_dn_l1d = 1'b0;
	       /* a pending external request is only covered by a sequence that
		* STARTS now -- one already in flight may have walked past the
		* DMA'd lines before the transfer landed. */
	       if(n_req_l1i_l | n_req_l1d_l)
		 begin
		    n_ext_cov = n_ext_pend;
		 end
	       if(n_req_l1i_l && n_req_l1d_l)
		 begin
		    n_flush_state = WAIT_FOR_L1D_L1I;
		    n_flush = 1'b1;
		 end
	       else if(n_req_l1i_l && !n_req_l1d_l)
		 begin
		    n_flush_state = GOT_L1D;
		    n_flush = 1'b1;
		 end
	       else if(!n_req_l1i_l && n_req_l1d_l)
		 begin
		    n_flush_state = GOT_L1I;
		    n_flush = 1'b1;
		 end
	    end
	  WAIT_FOR_L1D_L1I:
	    begin
	       if(n_dn_l1d && !n_dn_l1i)
		 begin
		    n_flush_state = GOT_L1D;
		 end
	       else if(!n_dn_l1d && n_dn_l1i)
		 begin
		    n_flush_state = GOT_L1I;
		 end
	       else if(n_dn_l1d && n_dn_l1i)
		 begin
		    if(flush_to_l2 && !r_ext_cov)
		      begin
			 /* a uisa cpush that stops at the L2: no L2 flush */
			 n_flush = 1'b0;
			 n_flush_state = FLUSH_IDLE;
			 n_req_l1i_l = 1'b0;
			 n_req_l1d_l = 1'b0;
			 n_dn_l1i = 1'b0;
			 n_dn_l1d = 1'b0;
		      end
		    else
		      begin
			 $display("flush l2");
			 n_flush_state = FLUSH_L2;
			 n_flush_l2 = 1'b1;
		      end
		 end
	    end
	  GOT_L1D:
	    begin
	       /* L1I-only flush (the I-side CACHE op): DONE once the L1I is
		* invalidated.  Do NOT chain an L2 flush -- the I-cache is read-only
		* and L2 is its refill source; flushing L2 here was wrong and the
		* deadlock/O(n^2) source.  Return to IDLE and clear the latches. */
	       if(n_dn_l1i)
		 begin
		    n_flush = 1'b0;
		    n_flush_state = FLUSH_IDLE;
		    n_req_l1i_l = 1'b0;
		    n_req_l1d_l = 1'b0;
		    n_dn_l1i = 1'b0;
		    n_dn_l1d = 1'b0;
		 end
	    end
	  GOT_L1I:
	    begin
	       if(n_dn_l1d)
		 begin
		    if(flush_to_l2 && !r_ext_cov)
		      begin
			 /* a uisa cpush that stops at the L2: no L2 flush */
			 n_flush = 1'b0;
			 n_flush_state = FLUSH_IDLE;
			 n_req_l1i_l = 1'b0;
			 n_req_l1d_l = 1'b0;
			 n_dn_l1i = 1'b0;
			 n_dn_l1d = 1'b0;
		      end
		    else
		      begin
			 $display("flush l2");
			 n_flush_state = FLUSH_L2;
			 n_flush_l2 = 1'b1;
		      end
		 end
	    end
	  FLUSH_L2:
	    begin
	       if(w_l2_flush_complete)
		 begin
		    $display("L2 FLUSH COMPLETE");
		    n_flush = 1'b0;
		    n_flush_state = FLUSH_IDLE;
		    /* an externally-requested flush is satisfied by ANY completed
		     * sequence -- the caches are scrubbed either way. */
		    if(r_ext_cov)
		      begin
			 n_ext_done = 1'b1;
			 n_ext_pend = 1'b0;
			 n_ext_cov  = 1'b0;
		      end
		    /* sequence done: clear all handshake latches */
		    n_req_l1i_l = 1'b0;
		    n_req_l1d_l = 1'b0;
		    n_dn_l1i = 1'b0;
		    n_dn_l1d = 1'b0;
		 end
	    end
	  default:
	    begin
	    end
	endcase // case (r_flush_state)
     end // always_comb
   
   typedef enum logic [2:0] {
      IDLE = 'd0,
      GNT_L1D = 'd1,
      GNT_L1I = 'd2,
      GNT_MMU = 'd3,
      GNT_L1DP = 'd4   /* the L1D's second miss engine (L1D_MULTI_MISS) */
   } state_t;

   /* the 68040 table walker (mmu040.sv): a third requester on the L1 -> L2
    * port (GNT_MMU, source 2), ahead of both L1s.  It holds its request until
    * the ack and takes the response only while it waits for one */
   wire 				  w_mmu_mem_req_valid;
   wire [`PA_WIDTH-1:0] 		  w_mmu_mem_req_addr;
   wire [127:0] 			  w_mmu_mem_req_data;
   logic 				  t_mmu_mem_req_ack, t_mmu_mem_rsp_valid;
   
   logic 				  l1d_mem_req_ack;
   logic 				  l1d_mem_req_valid;
   logic [(`PA_WIDTH-1):0] 		  l1d_mem_req_addr;
   logic [`L1D_N_COLOUR-1:0] 		  l1d_mem_req_colour;
   logic [L1D_CL_LEN_BITS-1:0] 		  l1d_mem_req_store_data;
   logic [5:0] 				  l1d_mem_req_opcode;
   logic				  l1d_mem_req_cacheable;
   logic [15:0]				  l1d_mem_req_mask;
   
   logic 				  l1i_mem_req_ack;   
   logic 				  l1i_mem_req_valid;
   logic				  l1i_mem_req_cacheable;
   logic [(`PA_WIDTH-1):0]		  l1i_mem_req_addr;
   logic [15:0]				  l1i_mem_req_mask;
   
   logic [L1D_CL_LEN_BITS-1:0] 		  l1i_mem_req_store_data;
   logic [5:0] 				  l1i_mem_req_opcode;
   logic 				  l1d_mem_rsp_valid, l1i_mem_rsp_valid;
   
   state_t t_sel;
   logic 				  r_l1d_req, n_l1d_req;
   logic 				  r_l1i_req, n_l1i_req;
   logic 				  r_last_gnt, n_last_gnt;
   /* one L2 transaction per requester: a grant ends at the L2's ack, and the requester
    * stays outstanding until the response the L2 tags with its id (l1_mem_rsp_src) --
    * with L2_HIT_UNDER_MISS the L2 may answer another requester first */
   /* the L1D's second-miss engines (L1D_MULTI_MISS) are sources 3.. , one each */
   localparam NPF = `L1D_PF_ENGINES;
   localparam LG_NPF = (NPF > 1) ? $clog2(NPF) : 1;
   logic 				  r_out_d, r_out_i, r_out_m;
   logic 				  t_ack_d, t_ack_i, t_ack_m;
   logic [NPF-1:0] 			  r_out_p, t_ack_p;
   logic [NPF-1:0] 			  r_l1dp_req, n_l1dp_req;
   wire [NPF-1:0] 			  w_pf_req_valid;
   wire [NPF-1:0][`PA_WIDTH-1:0] 	  w_pf_req_addr;
   wire [NPF-1:0][`L1D_N_COLOUR-1:0] 	  w_pf_req_colour;
   logic [NPF-1:0] 			  t_pf_rsp_valid;
   logic [LG_NPF-1:0] 			  t_sel_p;   /* the engine offered, with GNT_L1DP */
   logic [2:0] 				  t_l2_req_src;
   wire [2:0] 				  w_l1_mem_rsp_src;

   logic 				  insn_valid,insn_valid2;
   logic 				  insn_ack, insn_ack2;
   insn_fetch_t insn, insn2;
   /* front end (fe_uisa.sv) <-> core: the decoded-uop lanes into the core's
    * decode queue, and the back end's decode control (core.sv port comment) */
   uop_t w_fe_uop0, w_fe_uop1;
   logic w_fe_uop0_valid, w_fe_uop1_valid, w_fe_uop_pair, w_fe_exc_pending;
   logic w_be_dq_ack0, w_be_dq_ack1, w_be_dq_clear, w_be_dec_active, w_be_dec_hold;
   /* the core's decode-queue port (core.sv): up to four uops, no ack */
   uop_t w_fe_push[2];
   logic [2:0] w_fe_n;
   logic [`LG_DQ_ENTRIES:0] w_be_dq_free;
   logic [2:0] w_be_arch_csp;
   logic w_be_gidx_valid;
   logic [4:0] w_be_gidx;
   logic [`M_WIDTH-1:0] w_be_gidx_pc;
   logic w_be_xflush_req;
   opcode_t w_be_xflush_op;
   logic w_be_exc_req;
   logic [1:0] w_be_exc_acc;
   logic [`M_WIDTH-1:0] w_be_exc_upc;   /* W5: the access-fault assist (core.sv be_exc_acc) */
   logic w_be_exc_aerr;   /* an address error */
   logic w_be_exc_trc;   /* a trace exception (core.sv be_exc_trc) */
   logic [31:0] w_be_exc_ipc;
   logic w_be_exc_unc;   /* U1: B0's re-run of a 68k instruction (core.sv be_exc_unc) */
   logic w_be_exc_mis;   /* MA: the misaligned-access re-run (core.sv be_exc_mis) */
   logic [`M_WIDTH-1:0] w_be_exc_pc;
   logic [2:0] w_be_irq_level;
   /* W6: the I side's MMU (core.sv be_gsr_s / be_gsr_busy / be_iwalk_ok;
    * fe.sv's walk request; the walker arbitration below) */
   logic w_be_gsr_s, w_be_gsr_busy, w_be_iwalk_ok;
   logic w_cxx_iwalk_req, w_cxx_iwalk_sup;
   logic [31:0] w_cxx_iwalk_va;
   logic [1:0] w_flush_l1i_scope;
   wire w_cxx_inv_ack;


   logic [`PA_WIDTH-1:0]			  t_l2_req_addr;
   logic [5:0] 				  t_l2_req_opcode;
   logic				  t_l2_req_cacheable;
   logic [15:0]				  t_l2_req_mask;
   logic [127:0]			  t_l2_req_store_data;


   
   wire w_l1_mem_req_ack;
   

   /* the request offered to the L2 this cycle: the MMU first, then the L1D and the
    * L1I (alternating when both wait), then the L1D's second miss engine, each with
    * at most one transaction outstanding.  The L2 acks in the cycle it takes the
    * request (l1_mem_req_ack is combinational), so another can follow the next
    * cycle; an L1's request is offered in the cycle it raises it. */
   wire w_d_pend = (r_l1d_req || l1d_mem_req_valid) && !r_out_d;
   wire w_i_pend = (r_l1i_req || l1i_mem_req_valid) && !r_out_i;
   wire [NPF-1:0] w_p_pend = (r_l1dp_req | w_pf_req_valid) & ~r_out_p;
   always_comb
     begin
	t_sel = IDLE;
	t_sel_p = 'd0;
	for(integer e = NPF-1; e >= 0; e = e - 1)
	  begin
	     if(w_p_pend[e])
	       begin
		  t_sel_p = LG_NPF'(e);
	       end
	  end
	if(w_mmu_mem_req_valid && !r_out_m)
	  begin
	     t_sel = GNT_MMU;
	  end
	else if(w_d_pend && w_i_pend)
	  begin
	     t_sel = r_last_gnt ? GNT_L1D : GNT_L1I;
	  end
	else if(w_d_pend)
	  begin
	     t_sel = GNT_L1D;
	  end
	else if(w_i_pend)
	  begin
	     t_sel = GNT_L1I;
	  end
	else if(|w_p_pend)
	  begin
	     t_sel = GNT_L1DP;
	  end
	t_l2_req_addr = (t_sel == GNT_MMU) ? w_mmu_mem_req_addr :
			(t_sel == GNT_L1I) ? l1i_mem_req_addr :
			(t_sel == GNT_L1DP) ? w_pf_req_addr[t_sel_p] : l1d_mem_req_addr;
	t_l2_req_opcode = (t_sel == GNT_MMU) ? MEM_LW :
			  (t_sel == GNT_L1I) ? l1i_mem_req_opcode :
			  (t_sel == GNT_L1DP) ? MEM_LW : l1d_mem_req_opcode;
	t_l2_req_cacheable = (t_sel == GNT_MMU) ? 1'b1 :
			     (t_sel == GNT_L1I) ? l1i_mem_req_cacheable :
			     (t_sel == GNT_L1DP) ? 1'b1 : l1d_mem_req_cacheable;
	t_l2_req_mask = (t_sel == GNT_MMU) ? 16'hffff :
			(t_sel == GNT_L1I) ? l1i_mem_req_mask :
			(t_sel == GNT_L1DP) ? 16'hffff : l1d_mem_req_mask;
	t_l2_req_store_data = (t_sel == GNT_MMU) ? w_mmu_mem_req_data : l1d_mem_req_store_data;
	t_l2_req_src = (t_sel == GNT_MMU) ? 3'd2 : ((t_sel == GNT_L1I) ? 3'd1 :
						    ((t_sel == GNT_L1DP) ? (3'd3 + 3'(t_sel_p)) : 3'd0));
     end // always_comb

   always_comb
     begin
	n_last_gnt = r_last_gnt;
	n_l1i_req = r_l1i_req || l1i_mem_req_valid;
	n_l1d_req = r_l1d_req || l1d_mem_req_valid;
	n_l1dp_req = r_l1dp_req | w_pf_req_valid;
	l1d_mem_rsp_valid = 1'b0;
	l1i_mem_rsp_valid = 1'b0;
	t_mmu_mem_req_ack = 1'b0;
	t_mmu_mem_rsp_valid = 1'b0;
	t_ack_d = 1'b0;
	t_ack_i = 1'b0;
	t_ack_m = 1'b0;
	t_ack_p = 'd0;
	t_pf_rsp_valid = 'd0;
	if(w_l1_mem_req_ack)
	  begin
	     case(t_sel)
	       GNT_L1D:
		 begin
		    n_l1d_req = 1'b0;
		    n_last_gnt = 1'b0;
		    t_ack_d = 1'b1;
		 end
	       GNT_L1I:
		 begin
		    n_l1i_req = 1'b0;
		    n_last_gnt = 1'b1;
		    t_ack_i = 1'b1;
		 end
	       GNT_MMU:
		 begin
		    t_ack_m = 1'b1;
		    t_mmu_mem_req_ack = 1'b1;
		 end
	       GNT_L1DP:
		 begin
		    n_l1dp_req[t_sel_p] = 1'b0;
		    t_ack_p[t_sel_p] = 1'b1;
		 end
	       default:
		 begin
		 end
	     endcase // case (t_sel)
	  end
	/* responses go to the requester the L2 names */
	if(w_l1_mem_rsp_valid)
	  begin
	     l1d_mem_rsp_valid = (w_l1_mem_rsp_src == 3'd0);
	     l1i_mem_rsp_valid = (w_l1_mem_rsp_src == 3'd1);
	     t_mmu_mem_rsp_valid = (w_l1_mem_rsp_src == 3'd2);
	     for(integer e = 0; e < NPF; e = e + 1)
	       begin
		  t_pf_rsp_valid[e] = (w_l1_mem_rsp_src == (3'd3 + 3'(e)));
	       end
	  end
     end // always_comb


   
   wire [127:0] w_l1_mem_load_data;

`ifdef PIPETRACE
   /* pipetrace: the L1D fill's trip through the arbiter and L2, stamped on the
    * load that owns it (dcache.r_req; stores/commits skipped) */
   import "DPI-C" function void pt_event(input int rob_ptr, input int letter, input longint cycle);
   logic [63:0] r_pt_cycle;
   state_t r_pt_sel;
   always_ff@(posedge clk)
     begin
	r_pt_cycle <= w_reset ? 64'd0 : r_pt_cycle + 64'd1;
	r_pt_sel <= w_reset ? IDLE : ((w_l1_mem_req_ack || (t_sel != GNT_L1D)) ? IDLE : t_sel);
     end
   always_ff@(negedge clk)
     begin
	if(!w_reset && !dcache.r_req.is_store)
	  begin
	     if((t_sel == GNT_L1D) && (r_pt_sel != GNT_L1D))
	       begin
		  pt_event({{(32-`LG_ROB_ENTRIES){1'b0}}, dcache.r_req.rob_ptr}, "G", r_pt_cycle);
	       end
	     if((t_sel == GNT_L1D) && w_l1_mem_req_ack)
	       begin
		  pt_event({{(32-`LG_ROB_ENTRIES){1'b0}}, dcache.r_req.rob_ptr}, "N", r_pt_cycle);
	       end
	     if(l1d_mem_rsp_valid)
	       begin
		  pt_event({{(32-`LG_ROB_ENTRIES){1'b0}}, dcache.r_req.rob_ptr}, "L", r_pt_cycle);
	       end
	  end
     end // always_ff@ (negedge clk)
`endif

   
   /* inclusive-l2-v2 stage B: L2 -> L1D back-invalidate probe */
   wire 		 w_probe_req;
   wire [`PA_WIDTH-1:0] w_probe_addr;
   wire [`L1D_N_COLOUR-1:0] w_probe_colour;
   wire 		 w_probe_ack;
   wire 		 w_probe_dirty;
   wire [127:0] 	 w_probe_data;

   /* R10000 block op: the L2 has the L1I invalidate the block (l2.sv, l1i.sv) */
   wire w_l1i_blk_inv_req, w_l1i_blk_inv_done, w_l1i_blk_inv_line;
   /* W2c: in m68k mode the L2's drop is done when fe's L1I has walked it */
   wire w_uisa_blk_inv_done, w_cxx_drop_done;
   assign w_l1i_blk_inv_done = m68k_mode ? w_cxx_drop_done : w_uisa_blk_inv_done;
   wire [`PA_WIDTH-1:0] w_l1i_blk_inv_addr;
   l2 l2cache (
	       .clk(clk),
	       .reset(w_reset),
	       .state(l2_state),
	       .rsp_state(l2_rsp_state),
	       /* the L2 keys its own flush off these (n_need_l1i/l1d in l2.sv), so the
		* external request must be OR'd here TOO -- omitting it left the L2
		* never starting and w_l2_flush_complete never asserting, hanging the
		* sequence in FLUSH_L2 forever. */
	       .l1i_flush_req(flush_req_l1i ),
	       .l1d_flush_req(flush_req_l1d ),
	       /* a CPUSHA that stops at the L2 (machine.vh CPUSH_TO_DRAM): no walk */
	       .flush_no_l2(flush_to_l2 & !r_ext_cov),
	       .l1i_flush_complete(l1i_flush_complete),
	       .l1d_flush_complete(l1d_flush_complete),
	       
	       .flush_complete(w_l2_flush_complete),
	       
	       .l1_mem_req_valid(t_sel != IDLE),
	       .l1_mem_req_ack(w_l1_mem_req_ack),
	       .l1_mem_req_addr(t_l2_req_addr),
	       .l1_mem_req_cacheable(t_l2_req_cacheable),
	       .l1_mem_req_mask(t_l2_req_mask),
	       .l1_mem_req_store_data(t_l2_req_store_data),
	       .l1_mem_req_opcode(t_l2_req_opcode),
	       .l1_mem_req_from_d(t_sel != GNT_L1I),
	       .l1_mem_req_colour((t_sel == GNT_L1DP) ? w_pf_req_colour[t_sel_p] :
				  (((t_sel != GNT_L1I) && (t_sel != GNT_MMU)) ? l1d_mem_req_colour : '0)),
	       .l1_mem_req_src(t_l2_req_src),
		       .l2_nocache(l2_nocache),
	       
	       .l1_mem_rsp_valid(w_l1_mem_rsp_valid),
	       .l1_mem_rsp_bad(w_l1_mem_rsp_bad),
	       .l1_mem_rsp_src(w_l1_mem_rsp_src),
	       .l1_mem_load_data(w_l1_mem_load_data),
	       
	       .mem_req_ack(),
	       .mem_req_valid(mem_req_valid),
	       .mem_req_addr(mem_req_addr),
	       .mem_req_store_data(mem_req_store_data),
	       .mem_req_opcode(mem_req_opcode),
	       .mem_req_mask(mem_req_mask),
	       .mem_req_uncached(mem_req_uncached),
	       
	       .mem_rsp_valid(mem_rsp_valid),
	       .mem_rsp_bad(mem_rsp_bad),
	       .mem_rsp_retry(mem_rsp_retry),
	       .mem_rsp_load_data(mem_rsp_load_data),
	       .cache_accesses(l2_cache_accesses),
	       .cache_hits(l2_cache_hits),
		       .snoop_req_valid(snoop_req_valid),
		       .snoop_req_wbinv(snoop_req_wbinv),
		       .snoop_done(snoop_done),
		       .snoop_req_addr(snoop_req_addr),
		       .snoop_req_ack(snoop_req_ack),
	       .probe_req(w_probe_req),
	       .probe_addr(w_probe_addr),
	       .probe_colour(w_probe_colour),
	       .probe_ack(w_probe_ack),
	       .probe_dirty(w_probe_dirty),
	       .probe_data(w_probe_data),
	       .l1i_blk_inv_req(w_l1i_blk_inv_req),
	       .l1i_blk_inv_addr(w_l1i_blk_inv_addr),
	       .l1i_blk_inv_line(w_l1i_blk_inv_line),
	       .l1i_blk_inv_done(w_l1i_blk_inv_done)
	       );
   
   
   always_ff@(posedge clk)
     begin
	if(w_reset)
	  begin
	     r_last_gnt <= 1'b0;
	     r_l1d_req <= 1'b0;
	     r_l1i_req <= 1'b0;
	     r_out_d <= 1'b0;
	     r_out_i <= 1'b0;
	     r_out_m <= 1'b0;
	     r_out_p <= 'd0;
	     r_l1dp_req <= 'd0;
	  end
	else
	  begin
	     r_last_gnt <= n_last_gnt;
	     r_l1d_req <= n_l1d_req;
	     r_l1i_req <= n_l1i_req;
	     r_out_d <= (r_out_d | t_ack_d) & !l1d_mem_rsp_valid;
	     r_out_i <= (r_out_i | t_ack_i) & !l1i_mem_rsp_valid;
	     r_out_m <= (r_out_m | t_ack_m) & !t_mmu_mem_rsp_valid;
	     r_out_p <= (r_out_p | t_ack_p) & ~t_pf_rsp_valid;
	     r_l1dp_req <= n_l1dp_req;
	  end
     end

   wire 			  w_tlb_busy;
   /* W2: the guest (68040) MMU CSRs and the ATC flush from exec.sv, for the
    * 68040 walker (W3, mmu040.sv), the l1d's guest D-ATC (W4: flushed by
    * every pulse) and fe's I side (W6). */
   g_mmu_regs_t 		  w_g_mmu_regs;
   atc_flush_t 			  w_atc_flush;

   /* the 68040 table walker (mmu040.sv): the l1d's walked probes (W3) and
    * D-ATC fills (W4) */
   wire 			  w_gwalk_req_valid, w_gwalk_req_sup, w_gwalk_req_write, w_gwalk_req_probe;
   wire [31:0] 			  w_gwalk_req_va;
   wire 			  w_gwalk_rsp_valid, w_gwalk_rsp_fault, w_gwalk_busy, w_gwalk_stale;
   wire [31:0] 			  w_gwalk_rsp_mmusr, w_gwalk_rsp_pa;
   wire 			  w_gwalk_rsp_wp, w_gwalk_rsp_m;
   wire 			  w_gwalk_req_look, w_gwalk_rsp_nohit;
   /* W6: the walker is shared by the l1d (D-ATC fills, walked probes) and
    * the front end's ITLB (fe.sv).  One walk at a time: the I side is
    * granted when the walker and the l1d are idle (no D walk pending or in
    * flight, no request this cycle), nothing older than the fetch is in the
    * core (be_iwalk_ok) and the l1d is drained (its walks' drain rule:
    * every retired store has reached the L1D, whose lines the walker's L2
    * reads see); while the I side owns the walker (and in the grant cycle)
    * the l1d holds its request (iwalk_busy).  The response goes to the
    * owner. */
   wire 			  w_l1d_gwalk_drained;
   logic 			  r_iwalk_own, r_iwalk_stale;
   wire 			  w_iwalk_grant = m68k_mode & w_cxx_iwalk_req & w_be_iwalk_ok & w_l1d_gwalk_drained &
						  !w_gwalk_busy & !w_tlb_busy & !w_gwalk_req_valid & !r_iwalk_own;
   wire 			  w_iwalk_busy = r_iwalk_own | w_iwalk_grant;
   always_ff@(posedge clk)
     begin
	if(w_reset)
	  begin
	     r_iwalk_own <= 1'b0;
	     r_iwalk_stale <= 1'b0;
	  end
	else if(w_iwalk_grant)
	  begin
	     r_iwalk_own <= 1'b1;
	     r_iwalk_stale <= restart_valid;
	  end
	else if(r_iwalk_own & w_gwalk_rsp_valid)
	  begin
	     r_iwalk_own <= 1'b0;
	     r_iwalk_stale <= 1'b0;
	  end
	else if(r_iwalk_own & restart_valid)
	  begin
	     r_iwalk_stale <= 1'b1;
	  end
     end
   mmu040 walk040(
		  .clk(clk),
		  .reset(w_reset),
		  .tc(w_g_mmu_regs.tc),
		  .urp(w_g_mmu_regs.urp),
		  .srp(w_g_mmu_regs.srp),
		  .req_valid(w_gwalk_req_valid | w_iwalk_grant),
		  .req_va(w_iwalk_grant ? w_cxx_iwalk_va : w_gwalk_req_va),
		  .req_sup(w_iwalk_grant ? w_cxx_iwalk_sup : w_gwalk_req_sup),
		  .req_write(w_gwalk_req_write & !w_iwalk_grant),
		  .req_probe(w_gwalk_req_probe & !w_iwalk_grant),
		  .req_insn(w_iwalk_grant),
		  .req_look(w_gwalk_req_look & !w_iwalk_grant),
		  .flush(w_atc_flush.valid),
		  .busy(w_gwalk_busy),
		  .rsp_valid(w_gwalk_rsp_valid),
		  .stale(r_iwalk_own ? (r_iwalk_stale | restart_valid) : w_gwalk_stale),
		  .rsp_fault(w_gwalk_rsp_fault),
		  .rsp_mmusr(w_gwalk_rsp_mmusr),
		  .rsp_pa(w_gwalk_rsp_pa),
		  .rsp_wp(w_gwalk_rsp_wp),
		  .rsp_m(w_gwalk_rsp_m),
		  .rsp_nohit(w_gwalk_rsp_nohit),
		  .mem_req_valid(w_mmu_mem_req_valid),
		  .mem_req_addr(w_mmu_mem_req_addr),
		  .mem_req_data(w_mmu_mem_req_data),
		  .mem_req_ack(t_mmu_mem_req_ack),
		  .mem_rsp_valid(t_mmu_mem_rsp_valid),
		  .mem_rsp_data(w_l1_mem_load_data)
		  );

   logic 			  drain_ds_complete;
   logic [(1<<`LG_ROB_ENTRIES)-1:0] dead_rob_mask;
   
   l1d dcache (
	       .clk(clk),
	       .reset(w_reset),
	       .state(l1d_state),
	       .head_of_rob_ptr_valid(head_of_rob_ptr_valid),
	       .head_of_rob_ptr(head_of_rob_ptr),
	       .rob_one_insn(rob_one_insn),
	       .ser_order(ser_order),
	       .ser_first_ptr(ser_first_ptr),
	       .head_insn_mask(head_insn_mask),
	       .retired_rob_ptr_valid(retired_rob_ptr_valid),
	       .retired_rob_ptr_two_valid(retired_rob_ptr_two_valid),
	       .retired_rob_ptr(retired_rob_ptr),
	       .retired_rob_ptr_two(retired_rob_ptr_two),
	       .restart_valid(restart_valid),
	       .memq_empty(memq_empty),
	       .dbg_rob_inflight(w_l1d_dbg_rob),
	       .drain_ds_complete(drain_ds_complete),
	       .dead_rob_mask(dead_rob_mask),
	       /* BUGFIX: the external (DMA-completion) request must reach the CACHE
		* itself, not just the FSM's bookkeeping latches.  Wiring only the
		* latches made the FSM wait forever in WAIT_FOR_L1D_L1I for a
		* completion from a cache that was never told to flush -> ext_flush_done
		* never fired -> the SCSI IRQ was held forever and the disk never
		* attached.  l1d/l1i latch flush_req stickily, so a pulse suffices. */
	       .flush_req(flush_req_l1d ),
	       .flush_cl_req(flush_cl_req),
	       .flush_cl_addr(flush_cl_addr),
	       .flush_cl_inval(flush_cl_inval),
	       .dma_inval_req(dma_inval_req),
	       .dma_inval_addr(dma_inval_addr),
	       .dma_inval_ack(dma_inval_ack),
	       .probe_req(w_probe_req),
	       .probe_addr(w_probe_addr),
	       .probe_colour(w_probe_colour),
	       .probe_ack(w_probe_ack),
	       .probe_dirty(w_probe_dirty),
	       .probe_data(w_probe_data),
	       .flush_pg_req(flush_pg_req),
	       .flush_discard(flush_discard),
	       .flush_pg_8k(flush_pg_8k),
	       .pg_drop_dirty_cnt(ext_flush_dirty_cnt),
	       .flush_complete(l1d_flush_complete),
	       .core_mem_req_valid(core_mem_req_valid),
	       .core_mem_req(core_mem_req),
	       .core_mem_req_ack(core_mem_req_ack),

	       
	       .core_mem_rsp_valid(core_mem_rsp_valid),
	       .core_mem_blk_valid(core_mem_blk_valid),
	       .core_mem_wake_valid(core_mem_wake_valid),
	       .core_mem_st_done_valid(core_mem_st_done_valid),
	       .core_mem_st_done_idx(core_mem_st_done_idx),
	       .lsu_sb(lsu_sb),
	       .restart_color(restart_color),
	       .mem_color_busy(mem_color_busy),
	     .mem_quiet(mem_quiet),
	       .core_mem_rsp(core_mem_rsp),

	       .mem_req_ack(l1d_mem_req_ack),
	       .mem_req_valid(l1d_mem_req_valid),
	       .mem_req_addr(l1d_mem_req_addr),
	       .mem_req_colour(l1d_mem_req_colour),
	       .mem_req_store_data(l1d_mem_req_store_data),
	       .mem_req_opcode(l1d_mem_req_opcode),
	       .mem_req_cacheable(l1d_mem_req_cacheable),
	       .mem_req_mask(l1d_mem_req_mask),

	       
	       .mem_rsp_valid(l1d_mem_rsp_valid),
	       .pf_req_valid(w_pf_req_valid),
	       .pf_req_addr(w_pf_req_addr),
	       .pf_req_colour(w_pf_req_colour),
	       .pf_rsp_valid(t_pf_rsp_valid),
	       .mem_rsp_bad(w_l1_mem_rsp_bad),
	       .mem_rsp_load_data(w_l1_mem_load_data),

	       .cache_accesses(l1d_cache_accesses),
	       .cache_hits(l1d_cache_hits),
	       .gwalk_req_valid(w_gwalk_req_valid),
	       .gwalk_req_va(w_gwalk_req_va),
	       .gwalk_req_sup(w_gwalk_req_sup),
	       .gwalk_req_write(w_gwalk_req_write),
	       .gwalk_req_probe(w_gwalk_req_probe),
	       .gwalk_rsp_valid(w_gwalk_rsp_valid & !r_iwalk_own),
	       .gwalk_stale(w_gwalk_stale),
	       .iwalk_busy(w_iwalk_busy),
	       .gwalk_drained(w_l1d_gwalk_drained),
	       .gwalk_rsp_mmusr(w_gwalk_rsp_mmusr),
	       .gwalk_rsp_fault(w_gwalk_rsp_fault),
	       .gwalk_rsp_pa(w_gwalk_rsp_pa),
	       .gwalk_rsp_wp(w_gwalk_rsp_wp),
	       .gwalk_rsp_m(w_gwalk_rsp_m),
	       .gwalk_req_look(w_gwalk_req_look),
	       .gwalk_rsp_nohit(w_gwalk_rsp_nohit),
	       .gatc_flush(w_atc_flush.valid),
	       .tlb_busy(w_tlb_busy)
	       );

   /* FETCH-L2: the L2's L1I port is the uisa l1i's, or in m68k mode fe's
    * fetch queue (whole-line cacheable MEM_LW fills; the l1i is idle then) */
   logic w_uisa_l1i_req_valid, w_uisa_l1i_req_cacheable;
   logic [15:0] w_uisa_l1i_req_mask;
   logic [(`PA_WIDTH-1):0] w_uisa_l1i_req_addr;
   logic [5:0] w_uisa_l1i_req_opcode;
   logic w_cxx_ifill_req_valid;
   logic [(`PA_WIDTH-1):0] w_cxx_ifill_req_addr;
   logic w_cxx_ifill_req_nc;   /* a cache-inhibited fetch: the L2 reads it uncached */
   assign l1i_mem_req_valid = m68k_mode ? w_cxx_ifill_req_valid : w_uisa_l1i_req_valid;
   assign l1i_mem_req_cacheable = m68k_mode ? !w_cxx_ifill_req_nc : w_uisa_l1i_req_cacheable;
   assign l1i_mem_req_mask = m68k_mode ? 16'hffff : w_uisa_l1i_req_mask;
   assign l1i_mem_req_addr = m68k_mode ? w_cxx_ifill_req_addr : w_uisa_l1i_req_addr;
   assign l1i_mem_req_opcode = m68k_mode ? 6'(MEM_LW) : w_uisa_l1i_req_opcode;
   l1i icache(
	      .clk(clk),
	      .reset(w_reset),
	      .state(l1i_state),
	      .flush_req(flush_req_l1i ),
	      .flush_line_req(w_flush_line_req_l1i),
	      .flush_line_idx(w_flush_line_idx_l1i),
	      .flush_line_complete(w_l1i_flush_line_complete_raw),
	      .blk_inv_req(w_l1i_blk_inv_req),
	      .blk_inv_addr(w_l1i_blk_inv_addr),
	      .blk_inv_line(w_l1i_blk_inv_line),
	      .blk_inv_done(w_uisa_blk_inv_done),
	      .flush_complete(w_l1i_flush_complete_raw),
	      .restart_pc(restart_pc),
	      .dbg_arch_hist(w_dbg_arch_hist),
	      .dbg_spec_hist(w_dbg_spec_hist),
	      .restart_valid(restart_valid & !m68k_mode),
	      .restart_ack(w_l1i_restart_ack),
	      .branch_pc_valid(t_branch_pc_valid & !m68k_mode),
	      .branch_pc(t_branch_pc),
	      .branch_target(t_branch_target),
	      .branch_is_indirect(t_branch_is_indirect),
	      .took_branch(took_branch),
	      .branch_fault(t_branch_fault),
	      .branch_bpu_idx(branch_bpu_idx),
	      .branch_type(t_branch_type),
	      .insn(insn),
	      .insn_valid(insn_valid),
	      .insn_ack(insn_ack),
	      .insn_two(insn2),
	      .insn_valid_two(insn_valid2),
	      .insn_ack_two(insn_ack2),
	      .mem_req_ack(l1i_mem_req_ack),
	      .mem_req_valid(w_uisa_l1i_req_valid),
	      .mem_req_cacheable(w_uisa_l1i_req_cacheable),
	      .mem_req_mask(w_uisa_l1i_req_mask),
	      .mem_req_addr(w_uisa_l1i_req_addr),
	      .mem_req_opcode(w_uisa_l1i_req_opcode),
	      .mem_rsp_valid(l1i_mem_rsp_valid & !m68k_mode),
	      .mem_rsp_load_data(w_l1_mem_load_data),
	      .cache_accesses(l1i_cache_accesses),
	      .cache_hits(l1i_cache_hits)
	      );

   /* the front ends: fe_uisa (uisa: l1i instructions -> uops), or with
    * m68k_mode fe (68k: the C++ front end through DPI).  The lanes and the
    * restart handshake are muxed; fe_uisa sees decode inactive and no
    * exceptions in m68k mode, so it never acks the (idle) l1i.  The core's
    * retired-branch report trains the l1i's predictor, or in m68k mode
    * fe's (the l1i then sees none). */
   assign restart_ack = m68k_mode ? w_cxx_restart_ack : w_l1i_restart_ack;
   uop_t w_uisa_uop0, w_uisa_uop1;
   logic w_uisa_uop0_valid, w_uisa_uop1_valid, w_uisa_uop_pair, w_uisa_exc_pending;
   logic w_cxx_exc_pending;
   uop_t w_cxx_push[2];
   logic [2:0] w_cxx_n;
   always_comb
     begin
	w_fe_uop0 = w_uisa_uop0;
	w_fe_uop1 = w_uisa_uop1;
	w_fe_uop0_valid = w_uisa_uop0_valid & !m68k_mode;
	w_fe_uop1_valid = w_uisa_uop1_valid & !m68k_mode;
	w_fe_uop_pair = w_uisa_uop_pair;
	w_fe_exc_pending = m68k_mode ? w_cxx_exc_pending : w_uisa_exc_pending;
     end

   /* the two-lane front end's acks (fe_uisa), from the queue's room (the rule
    * the core applied: lane 0 if it fits, and lane 1 with it when they are a
    * pair; lane 1 if it fits too), and the uops written; the 68k front end
    * (fe) writes up to four itself */
   always_comb
     begin
	w_be_dq_ack0 = w_fe_uop0_valid && (w_be_dq_free != '0) &&
		       (!w_fe_uop_pair || (w_be_dq_free > (`LG_DQ_ENTRIES+1)'(1)));
	w_be_dq_ack1 = w_be_dq_ack0 && w_fe_uop1_valid && (w_be_dq_free > (`LG_DQ_ENTRIES+1)'(1));
	w_fe_n = m68k_mode ? w_cxx_n : {1'b0, w_be_dq_ack1, w_be_dq_ack0 & !w_be_dq_ack1};
	w_fe_push[0] = m68k_mode ? w_cxx_push[0] : w_fe_uop0;
	w_fe_push[1] = m68k_mode ? w_cxx_push[1] : w_fe_uop1;
     end

   fe fe68 (
	       .clk(clk),
	       .reset(w_reset),
	       .m68k_mode(m68k_mode),
`ifdef ENABLE_FOLD
	       .no_fold(crack_mode[`CRACK_NOFOLD_M68K]),
`else
	       .no_fold(1'b1),   /* (no folding in this build: machine.vh ENABLE_FOLD) */
`endif
	       .mc_crack(crack_mode[5:0] & 6'b000110),
	       .pla_only(pla_only),
	       .fe_push(w_cxx_push),
	       .fe_n(w_cxx_n),
	       .fe_exc_pending(w_cxx_exc_pending),
	       .be_dq_free(w_be_dq_free),
	       .be_dq_clear(w_be_dq_clear),
	       .be_dec_active(w_be_dec_active),
	       .be_dec_hold(w_be_dec_hold),
	       .be_arch_csp(w_be_arch_csp),
	       .be_gidx_valid(w_be_gidx_valid),
	       .be_gidx(w_be_gidx),
	       .be_gidx_pc(w_be_gidx_pc),
	       .be_xflush_req(w_be_xflush_req),
	       .be_xflush_op(w_be_xflush_op),
	       .be_exc_req(w_be_exc_req),
	       .be_exc_pc(w_be_exc_pc),
	       .be_exc_acc(w_be_exc_acc),
	       .be_exc_upc(w_be_exc_upc),
	       .be_exc_mis(w_be_exc_mis),
	       .be_exc_unc(w_be_exc_unc),
	       .be_exc_trc(w_be_exc_trc),
	       .be_exc_aerr(w_be_exc_aerr),
	       .be_exc_ipc(w_be_exc_ipc),
	       .be_irq_level(w_be_irq_level),
	       .irq_ack(m68k_irq_ack),
	       .irq_ack_level(m68k_irq_ack_level),
	       .ic_inv_req(m68k_mode & (flush_req_l1i | w_flush_line_req_l1i)),
	       .ic_inv_op(w_flush_line_req_l1i ? 2'd0 : w_flush_l1i_scope),
	       .ic_inv_addr(32'(flush_cl_addr)),
	       .ic_inv_ack(w_cxx_inv_ack),
	       /* every retired store is in the L1D: a plain store's LSU entry is
		* freed only when the l1d has written it (exec.sv mem_st_done), so
		* no retired one pending is the drain an I-fill's probe needs */
	       .ifill_drained(!lsu_sb.retired_pending),
	       .ifill_req_valid(w_cxx_ifill_req_valid),
	       .ifill_req_addr(w_cxx_ifill_req_addr),
	       .ifill_req_nc(w_cxx_ifill_req_nc),
	       .ifill_rsp_valid(l1i_mem_rsp_valid),
	       .ifill_rsp_bad(w_l1_mem_rsp_bad),
	       .ifill_rsp_data(w_l1_mem_load_data),
	       .l2_drop_req(w_l1i_blk_inv_req),
	       .l2_drop_addr(w_l1i_blk_inv_addr),
	       .l2_drop_line(w_l1i_blk_inv_line),
	       .l2_drop_done(w_cxx_drop_done),
	       .g_mmu_regs(w_g_mmu_regs),
	       .atc_flush(w_atc_flush),
	       .be_gsr_s(w_be_gsr_s),
	       .be_gsr_busy(w_be_gsr_busy),
	       .be_iwalk_ok(w_be_iwalk_ok),
	       .iwalk_req(w_cxx_iwalk_req),
	       .iwalk_va(w_cxx_iwalk_va),
	       .iwalk_sup(w_cxx_iwalk_sup),
	       .iwalk_ack(w_iwalk_grant),
	       .iwalk_rsp_valid(w_gwalk_rsp_valid & r_iwalk_own),
	       .iwalk_rsp_fault(w_gwalk_rsp_fault),
	       .iwalk_rsp_mmusr(w_gwalk_rsp_mmusr),
	       .iwalk_rsp_pa(w_gwalk_rsp_pa),
	       .branch_pc_valid(t_branch_pc_valid),
	       .branch_pc(t_branch_pc),
	       .branch_target(t_branch_target),
	       .took_branch(took_branch),
	       .branch_type(t_branch_type),
	       .branch_fault(t_branch_fault),
	       .branch_bpu_idx(branch_bpu_idx),
	       .retire_frec(retire_frec),
	       .branch_npc(branch_npc),
	       .branch_frec(branch_frec),
	       .branch_mc(branch_mc),
	       .restart_pc(restart_pc),
	       .restart_mc(restart_mc),
	       .restart_irq(restart_irq),
	       .restart_valid(restart_valid),
	       .restart_ack(w_cxx_restart_ack)
	       );

   /* the uisa decode front end: l1i instructions -> uops for the core */
   fe_uisa fe (
	       .clk(clk),
	       .reset(w_reset),
	       .crack_mode(crack_mode),
	       .insn(insn),
	       .insn_valid(insn_valid),
	       .insn_ack(insn_ack),
	       .insn_two(insn2),
	       .insn_valid_two(insn_valid2),
	       .insn_ack_two(insn_ack2),
	       .fe_uop0(w_uisa_uop0),
	       .fe_uop0_valid(w_uisa_uop0_valid),
	       .fe_uop1(w_uisa_uop1),
	       .fe_uop1_valid(w_uisa_uop1_valid),
	       .fe_uop_pair(w_uisa_uop_pair),
	       .fe_exc_pending(w_uisa_exc_pending),
	       .be_dq_ack0(w_be_dq_ack0),
	       .be_dq_ack1(w_be_dq_ack1),
	       .be_dq_clear(w_be_dq_clear),
	       .be_dec_active(w_be_dec_active & !m68k_mode),
	       .be_dec_hold(w_be_dec_hold),
	       .be_arch_csp(w_be_arch_csp),
	       .be_gidx_valid(w_be_gidx_valid),
	       .be_gidx(w_be_gidx),
	       .be_gidx_pc(w_be_gidx_pc),
	       .be_xflush_req(w_be_xflush_req),
	       .be_xflush_op(w_be_xflush_op)
	       );

   /* two stages on both sides: the core registers its pick, this side registers
    * its own, then the final select (pmu_sel[4] a cycle late)
    *   16 L1I lines fetched (fe.sv's fills, prefetches too)   17 I-side table walks (or L2 ATC hits)
    *   18, 19 L1D load lookups, hits    20, 21 L2 accesses, hits
    *   22 millicode uops retired        23 D-side, likewise */
   wire [47:0] w_core_pmu_value;
   logic [47:0] r_mem_pmu, r_pmu_value;
   logic 	r_pmu_sel4;
   assign pmu_value = r_pmu_value;
`ifdef HW_TOPDOWN
   logic [47:0] r_pmu_ifill, r_pmu_iwalk, r_pmu_dwalk, r_pmu_mc;
   logic [1:0] 	r_pmu_nmc;
   logic 	r_pmu_ifill_v, r_pmu_iwalk_v, r_pmu_dwalk_v;
   always_ff@(posedge clk)
     begin
	r_pmu_ifill_v <= l1i_mem_req_valid;
	r_pmu_iwalk_v <= w_gwalk_rsp_valid & !w_gwalk_rsp_nohit & r_iwalk_own;
	r_pmu_dwalk_v <= w_gwalk_rsp_valid & !w_gwalk_rsp_nohit & !r_iwalk_own;
	r_pmu_nmc <= {1'b0, retired_rob_ptr_valid & retire_mc} + {1'b0, retired_rob_ptr_two_valid & retire_two_mc};
	r_pmu_ifill <= w_reset ? 48'd0 : (r_pmu_ifill + {47'd0, r_pmu_ifill_v});
	r_pmu_iwalk <= w_reset ? 48'd0 : (r_pmu_iwalk + {47'd0, r_pmu_iwalk_v});
	r_pmu_dwalk <= w_reset ? 48'd0 : (r_pmu_dwalk + {47'd0, r_pmu_dwalk_v});
	r_pmu_mc <= w_reset ? 48'd0 : (r_pmu_mc + {46'd0, r_pmu_nmc});
	r_mem_pmu <= (pmu_sel[2:0] == 3'd0) ? r_pmu_ifill :
		     (pmu_sel[2:0] == 3'd1) ? r_pmu_iwalk :
		     (pmu_sel[2:0] == 3'd2) ? l1d_cache_accesses[47:0] :
		     (pmu_sel[2:0] == 3'd3) ? l1d_cache_hits[47:0] :
		     (pmu_sel[2:0] == 3'd4) ? l2_cache_accesses[47:0] :
		     (pmu_sel[2:0] == 3'd5) ? l2_cache_hits[47:0] :
		     (pmu_sel[2:0] == 3'd6) ? r_pmu_mc : r_pmu_dwalk;
     end // always_ff
`else
   assign r_mem_pmu = 48'd0;
`endif
   always_ff@(posedge clk)
     begin
	r_pmu_sel4 <= pmu_sel[4];
	r_pmu_value <= r_pmu_sel4 ? r_mem_pmu : w_core_pmu_value;
     end // always_ff

   core cpu (
	     .clk(clk),
	     .reset(w_reset),
	     .single_step(single_step),
	     .pmu_sel(pmu_sel[3:0]),
	     .pmu_value(w_core_pmu_value),
	     .bp_enable(bp_enable),
	     .fault_clear(fault_clear),
	     .bp_pc(bp_pc),
	     .bp_wp_addr(bp_wp_addr),
	     .bp_wp_val(bp_wp_val),
	     .bp_fault_only(bp_fault_only),
	     .rt_oneshot(rt_oneshot),
	     .step(step),
	     .resume(resume),
	     .memq_empty(memq_empty),
	     .drain_ds_complete(drain_ds_complete),
	     .dead_rob_mask(dead_rob_mask),	     
	     .head_of_rob_ptr_valid(head_of_rob_ptr_valid),
	     .head_of_rob_ptr(head_of_rob_ptr),
	     .rob_one_insn(rob_one_insn),
	     .ser_order(ser_order),
	     .ser_first_ptr(ser_first_ptr),
	     .head_insn_mask(head_insn_mask),
	     .resume_pc(resume_pc),
	     .ready_for_resume(ready_for_resume),  
	     .flush_req_l1d(flush_req_l1d),
	     .flush_req_l1i(flush_req_l1i),
	     .flush_line_req_l1i(w_flush_line_req_l1i),
	     .flush_line_idx_l1i(w_flush_line_idx_l1i),
	     .flush_l1i_scope(w_flush_l1i_scope),
	     .l1i_flush_line_complete(w_l1i_flush_line_complete),	     
	     .flush_cl_req(flush_cl_req),
	     .flush_cl_addr(flush_cl_addr),
	     .flush_cl_inval(flush_cl_inval),
	     .flush_pg_req(flush_pg_req),
	     .flush_discard(flush_discard),
	     .flush_to_l2(flush_to_l2),
	     .flush_pg_8k(flush_pg_8k),
	     .l1d_flush_complete(l1d_flush_complete),
	     .l1i_flush_complete(l1i_flush_complete),
	     .l2_flush_complete(w_l2_flush_complete),
	     .ext_flush_req(ext_flush_req),
	     .ext_flush_ppn(ext_flush_ppn),
	     .ext_flush_whole(ext_flush_whole),
	     .ext_flush_drop(ext_flush_drop),
	     .ext_flush_done(w_core_ext_done),
	     .fe_uop(w_fe_push),
	     .fe_n(w_fe_n),
	     .fe_exc_pending(w_fe_exc_pending),
	     .be_dq_free(w_be_dq_free),
	     .be_dq_clear(w_be_dq_clear),
	     .be_dec_active(w_be_dec_active),
	     .be_dec_hold(w_be_dec_hold),
	     .be_arch_csp(w_be_arch_csp),
	     .be_gidx_valid(w_be_gidx_valid),
	     .be_gidx(w_be_gidx),
	     .be_gidx_pc(w_be_gidx_pc),
	     .be_xflush_req(w_be_xflush_req),
	     .be_xflush_op(w_be_xflush_op),
	     .be_exc_req(w_be_exc_req),
	     .be_exc_pc(w_be_exc_pc),
	     .be_exc_acc(w_be_exc_acc),
	     .be_exc_upc(w_be_exc_upc),
	     .be_exc_mis(w_be_exc_mis),
	     .be_exc_unc(w_be_exc_unc),
	     .be_exc_trc(w_be_exc_trc),
	     .be_exc_aerr(w_be_exc_aerr),
	     .be_exc_ipc(w_be_exc_ipc),
	     .m68k_mode(m68k_mode),
	     .m68k_ipl(m68k_ipl),
	     .be_irq_level(w_be_irq_level),
	     .be_gsr_s(w_be_gsr_s),
	     .rsto(m68k_rsto),
	     .be_gsr_busy(w_be_gsr_busy),
	     .be_iwalk_ok(w_be_iwalk_ok),
	     .branch_pc(t_branch_pc),
	     .branch_target(t_branch_target),
	     .branch_is_indirect(t_branch_is_indirect),
	     .branch_pc_valid(t_branch_pc_valid),
	     .branch_fault(t_branch_fault),
	     .took_branch(took_branch),
	     .branch_bpu_idx(branch_bpu_idx),
	     .retire_frec(retire_frec),
	     .branch_npc(branch_npc),
	     .branch_frec(branch_frec),
	     .branch_mc(branch_mc),
	     .branch_type(t_branch_type),
	     .restart_pc(restart_pc),
	     .restart_mc(restart_mc),
	     .restart_irq(restart_irq),
	     .restart_src_pc(),
	     .restart_src_is_indirect(),
	     .restart_valid(restart_valid),
	     .restart_ack(restart_ack),

	     .core_mem_req_ack(core_mem_req_ack),
	     .core_mem_req_valid(core_mem_req_valid),
	     .core_mem_req(core_mem_req),
	     
	     
	     .core_mem_rsp_valid(core_mem_rsp_valid),
	     .core_mem_blk_valid(core_mem_blk_valid),
	     .core_mem_wake_valid(core_mem_wake_valid),
	     .core_mem_st_done_valid(core_mem_st_done_valid),
	     .core_mem_st_done_idx(core_mem_st_done_idx),
	     .lsu_sb(lsu_sb),
	     .restart_color(restart_color),
	     .mem_color_busy(mem_color_busy),
	     .mem_quiet(mem_quiet),
	     .core_mem_rsp(core_mem_rsp),
	     
	     .retire_reg_ptr(retire_reg_ptr),
	     .retire_reg_data(retire_reg_data),
	     .retire_reg_valid(retire_reg_valid),
	     .retire_reg_two_ptr(retire_reg_two_ptr),
	     .retire_reg_two_data(retire_reg_two_data),
	     .retire_reg_two_valid(retire_reg_two_valid),
	     .retire_breg_ptr(retire_breg_ptr),
	     .retire_breg_data(retire_breg_data),
	     .retire_breg_valid(retire_breg_valid),
	     .retire_breg_two_ptr(retire_breg_two_ptr),
	     .retire_breg_two_data(retire_breg_two_data),
	     .retire_breg_two_valid(retire_breg_two_valid),
	     .retire_fp_reg_ptr(retire_fp_reg_ptr),
	     .retire_fp_reg_data(retire_fp_reg_data),
	     .retire_fp_reg_valid(retire_fp_reg_valid),
	     .retire_fp_reg_two_ptr(retire_fp_reg_two_ptr),
	     .retire_fp_reg_two_data(retire_fp_reg_two_data),
	     .retire_fp_reg_two_valid(retire_fp_reg_two_valid),
	     .retire_fcr_reg_ptr(retire_fcr_reg_ptr),
	     .retire_fcr_reg_data(retire_fcr_reg_data),
	     .retire_fcr_reg_valid(retire_fcr_reg_valid),
	     .retire_fcr_reg_two_ptr(retire_fcr_reg_two_ptr),
	     .retire_fcr_reg_two_data(retire_fcr_reg_two_data),
	     .retire_fcr_reg_two_valid(retire_fcr_reg_two_valid),
	     .retire_valid(retire_valid),
	     .retire_two_valid(retire_two_valid),
	     .retire_pc(retire_pc),
	     .retire_two_pc(retire_two_pc),
	     .retire_insn_end(retire_insn_end),
	     .retire_two_insn_end(retire_two_insn_end),
	     .retire_mc(retire_mc),
	     .retire_two_mc(retire_two_mc),
`ifdef VERILATOR
	     .retire_insn(retire_insn),
	     .retire_two_insn(retire_two_insn),
`endif
	     .retire_op(retire_op),
	     .retire_two_op(retire_two_op),
	     .retired_call(retired_call),
	     .retired_ret(retired_ret),
	     .retired_rob_ptr_valid(retired_rob_ptr_valid),
	     .retired_rob_ptr_two_valid(retired_rob_ptr_two_valid),
	     .retired_rob_ptr(retired_rob_ptr),
	     .retired_rob_ptr_two(retired_rob_ptr_two),
	     .got_break(got_break),
	     .fault_tt(fault_tt),
	     .fault_pc(fault_pc),
	     .got_ud(got_ud),
	     .got_bad_addr(got_bad_addr),
	     .core_state(core_state),
	     .inflight(inflight),
	     .dbg_rob_inflight(w_core_dbg_rob),
	     .epc(epc),
	     .dbg_frozen(dbg_frozen),
	     .dbg_wp_data(dbg_wp_data),
	     .l1i_flush_done(l1i_flush_done),
	     .l1d_flush_done(l1d_flush_done),
	     .l2_flush_done(l2_flush_done),
	     .dbg_head_pc(dbg_head_pc),
	     .dbg_head_status(dbg_head_status),
	     .dbg_head_fetch_cycle(dbg_head_fetch_cycle),
	     .dbg_head_alloc_cycle(dbg_head_alloc_cycle),
	     .dbg_serialize_cycle(dbg_serialize_cycle),
	     .dbg_cycle(dbg_cycle),
	     .dbg_oldest_first_pending(dbg_oldest_first_pending),
	     .dbg_trace_index(dbg_trace_index),
	     .dbg_trace_data(w_core_trace_data),
	     .dbg_trace_wptr(w_core_trace_wptr),
	     .tlb_busy(w_tlb_busy),
	     .g_mmu_regs(w_g_mmu_regs),
	     .atc_flush(w_atc_flush)
	     );

   /* ---- L2<->AXI event trace ring (debug the uncached-turnaround deadlock) ----
    * Logs the L2<->AXI boundary on each AXI req-issue (mem_req_valid rising) and
    * each response (mem_rsp_valid): {dbg_cycle, l2_state, req, rsp, opcode, addr}.
    * On a freeze the last entries show the exact req->rsp sequence + the L2 state
    * at each -- e.g. a req issued with no following rsp = stuck AXI turnaround.
    * Muxed into the existing dbg_trace readback on dbg_trace_index[11] (1=L2 ring,
    * 0=core retire ring), so it reuses the driver's trace readback path. */
   logic [63:0] w_dbg_arch_hist, w_dbg_spec_hist;
   /* Free word slots on the existing debug read port.  dbg_trace_index is
    * {row[7:0], word[3:0]}; bit 11 already selects the L2 trace, and the retire
    * ring uses words 0-3, so words 4-7 are free.  One register dumped once beats
    * replicating predictor state into all 256 ring entries. */
   wire [31:0] w_hist_word = (dbg_trace_index[16:15] == 2'd0) ? w_dbg_arch_hist[31:0]  :
			     (dbg_trace_index[16:15] == 2'd1) ? w_dbg_arch_hist[63:32] :
			     (dbg_trace_index[16:15] == 2'd2) ? w_dbg_spec_hist[31:0]  :
							      w_dbg_spec_hist[63:32];
   wire        w_hist_sel  = (dbg_trace_index[17:15] >= 3'd4);

   logic [31:0] w_core_trace_data;
   logic [15:0] w_core_trace_wptr;
   /* Gated debug: define ENABLE_L2_EVENT_RING (e.g. sv2v -DENABLE_L2_EVENT_RING, or
    * a Verilator +define) to synthesize the ring; a bare per-file `ifdef strips
    * cleanly through sv2v (unlike the machine.vh-scoped ENABLE_TRACE_BUFFER). When
    * off, dbg_trace_data/wptr pass through the core retire ring unchanged. */
`ifdef ENABLE_L2_EVENT_RING
   (* ram_style = "block" *) logic [3:0][31:0] r_l2trace_ram [255:0];
   logic [7:0] 	     r_l2trace_wptr;
   logic [3:0][31:0] r_l2trace_row;
   logic 	     r_mem_req_valid_d;
   wire 	     w_l2_evt = (mem_req_valid & ~r_mem_req_valid_d) | mem_rsp_valid;
   always_ff@(posedge clk)
     begin
	if(w_reset)
	  begin
	     r_l2trace_wptr    <= 8'd0;
	     r_mem_req_valid_d <= 1'b0;
	  end
	else
	  begin
	     r_mem_req_valid_d <= mem_req_valid;
	     if(w_l2_evt)
	       begin
		  r_l2trace_ram[r_l2trace_wptr] <=
		    { {28'd0, mem_req_addr[`PA_WIDTH-1:32]},
		      mem_req_addr[31:0],
		      {l2_state, 21'd0, mem_req_valid, mem_rsp_valid, mem_req_opcode},
		      dbg_cycle };
		  r_l2trace_wptr <= r_l2trace_wptr + 8'd1;
	       end
	  end
	r_l2trace_row <= r_l2trace_ram[dbg_trace_index[9:2]];
     end // always_ff
   assign dbg_trace_data = dbg_trace_index[19] ? r_l2trace_row[dbg_trace_index[1:0]] :
			   w_hist_sel                ? w_hist_word :
						       w_core_trace_data;
   assign dbg_trace_wptr = dbg_trace_index[19] ? {8'd0, r_l2trace_wptr}              : w_core_trace_wptr;
`else
   assign dbg_trace_data = w_hist_sel ? w_hist_word : w_core_trace_data;
   assign dbg_trace_wptr = w_core_trace_wptr;
`endif

   


`ifdef VERILATOR
   /* inclusive-l2-v2 stage A shadow check (sim only): every 16K cycles walk the L1D and,
    * for each valid line, look its PA up in the L2.  Two outcomes are counted separately:
    *   not in the L2 at all  -> an inclusion violation (expected until stage B adds the
    *                            back-invalidate probe: an L1I miss can evict an L1D line)
    *   in the L2 but pd clear or pidx != the line's colour -> a stage A tracking BUG */
   localparam CHK_L1D_SETS = 1 << `LG_L1D_NUM_SETS;
   localparam CHK_L1D_TAG_LSB = ((`LG_L1D_CL_LEN + `LG_L1D_NUM_SETS) < `LG_PG_SZ) ?
				(`LG_L1D_CL_LEN + `LG_L1D_NUM_SETS) : `LG_PG_SZ;
   localparam CHK_L2_IDX_STOP = `LG_L2_NUM_SETS + 4;
   localparam CHK_L1D_IDX_STOP = `LG_L1D_CL_LEN + `LG_L1D_NUM_SETS;
   logic [13:0] r_preschk_cnt;
   logic [63:0] r_preschk_bad, r_preschk_incl, r_preschk_lines, r_preschk_infl, r_preschk_dup;
   localparam CHK_IDX_IN_PG = CHK_L1D_TAG_LSB - `LG_L1D_CL_LEN;   /* set bits below the colour */
   always_ff@(posedge clk)
     begin
	if(w_reset)
	  begin
	     r_preschk_cnt <= 'd0;
	     r_preschk_bad <= 'd0;
	     r_preschk_incl <= 'd0;
	     r_preschk_lines <= 'd0;
	     r_preschk_infl <= 'd0;
	     r_preschk_dup <= 'd0;
	  end
	else
	  begin
	     r_preschk_cnt <= r_preschk_cnt + 'd1;
	     if(r_preschk_cnt == 'd0)
	       begin
		  logic [63:0] t_lines, t_bad, t_incl, t_infl, t_dup;
		  int seen[logic [63:0]];   /* stage C2: PA -> the set holding it (one copy only) */
		  t_lines = 'd0; t_bad = 'd0; t_incl = 'd0; t_infl = 'd0; t_dup = 'd0;
		  seen.delete();   /* static storage: clear it every scan */
		  for(integer i = 0; i < CHK_L1D_SETS; i = i + 1)
		    begin
		       if(dcache.dc_valid.b0.r_ram[i] != 'd0)
			 begin
			    logic [63:0] pa, l2i;
			    logic [63:0] l2t;
			    int l2w;   /* the L2 way holding pa, -1 if none (l2.sv's sim mirror) */
			    pa = ({{(64-$bits(dcache.dc_tag.b0.r_ram[i])){1'b0}}, dcache.dc_tag.b0.r_ram[i]} << CHK_L1D_TAG_LSB)
			       | ((64'(i) << `LG_L1D_CL_LEN) & ((64'd1 << CHK_L1D_TAG_LSB) - 64'd1));
			    l2i = (pa >> 4) & ((64'd1 << `LG_L2_NUM_SETS) - 64'd1);
			    l2t = pa >> CHK_L2_IDX_STOP;
			    t_lines = t_lines + 'd1;
			    if(seen.exists(pa) != 0)
			      begin
				 if((r_preschk_dup + t_dup) < 'd20)
				   begin
				      $display("[PRESCHK] DUPLICATE: pa %x in L1D sets %0d and %0d", pa, seen[pa], i);
				   end
				 t_dup = t_dup + 'd1;
			      end
			    seen[pa] = i;
			    l2w = -1;
			    for(integer k = 0; k < `L2_WAYS; k = k + 1)
			      begin
				 if(l2cache.dbg_valid[k][l2i[`LG_L2_NUM_SETS-1:0]] &&
				    (64'(l2cache.dbg_tag[k][l2i[`LG_L2_NUM_SETS-1:0]]) == l2t))
				   begin
				      l2w = k;
				   end
			      end
			    if(l2w < 0)
			      begin
				 /* benign transient: the L1D has a fill outstanding to this very
				  * index -- its old clean line stays valid until the fill lands,
				  * but the L2 already (correctly) evicted it on the L1D's behalf */
				 if((dcache.r_state != dcache.ACTIVE) &&
				    (dcache.r_mem_req_idx == i[`LG_L1D_NUM_SETS-1:0]))
				   begin
				      t_infl = t_infl + 'd1;
				   end
				 else
				   begin
				      if((r_preschk_incl + t_incl) < 'd20)
					begin
					   $display("[PRESCHK] NOT-IN-L2: L1D set %0d pa %x dirty %b | L2 idx %x valid %b tag %x pres %b | l1d state %0d mem_req_idx %0d | l2 state %0d",
						    i, pa, dcache.dc_dirty.b0.r_ram[i], l2i[`LG_L2_NUM_SETS-1:0],
						    l2cache.dbg_valid[0][l2i[`LG_L2_NUM_SETS-1:0]],
						    l2cache.dbg_tag[0][l2i[`LG_L2_NUM_SETS-1:0]],
						    l2cache.dbg_pres[0][l2i[`LG_L2_NUM_SETS-1:0]],
						    dcache.r_state, dcache.r_mem_req_idx, l2cache.r_state);
					   $display("[PRESCHK]   L1D set %0d history: last valid write cyc %0d state %0d val %0d | last fill cyc %0d pa %x state %0d",
						    i, dcache.dbg_v_cyc[i], dcache.dbg_v_state[i], dcache.dbg_v_val[i],
						    dcache.dbg_f_cyc[i], dcache.dbg_f_pa[i], dcache.dbg_f_state[i]);
					   $display("[PRESCHK]   L2 idx %x history: last valid/tag write cyc %0d state %0d op %0d uncache %0d valid %0d->%0d tag %x->%x pres %b probed %0d | last pres write cyc %0d op %0d val %b (now cyc %0d)",
						    l2i[`LG_L2_NUM_SETS-1:0],
						    l2cache.dbg_v_cyc[l2i[`LG_L2_NUM_SETS-1:0]], l2cache.dbg_v_state[l2i[`LG_L2_NUM_SETS-1:0]],
						    l2cache.dbg_v_op[l2i[`LG_L2_NUM_SETS-1:0]], l2cache.dbg_v_unc[l2i[`LG_L2_NUM_SETS-1:0]],
						    l2cache.dbg_v_oldval[l2i[`LG_L2_NUM_SETS-1:0]], l2cache.dbg_v_newval[l2i[`LG_L2_NUM_SETS-1:0]],
						    l2cache.dbg_v_oldtag[l2i[`LG_L2_NUM_SETS-1:0]], l2cache.dbg_v_newtag[l2i[`LG_L2_NUM_SETS-1:0]],
						    l2cache.dbg_v_pres[l2i[`LG_L2_NUM_SETS-1:0]][2:0], l2cache.dbg_v_probed[l2i[`LG_L2_NUM_SETS-1:0]],
						    l2cache.dbg_p_cyc[l2i[`LG_L2_NUM_SETS-1:0]], l2cache.dbg_p_op[l2i[`LG_L2_NUM_SETS-1:0]],
						    l2cache.dbg_p_val[l2i[`LG_L2_NUM_SETS-1:0]][2:0], dcache.r_cycle);
					end
				      t_incl = t_incl + 'd1;
				   end
			      end
			    else if(!l2cache.dbg_pres[l2w][l2i[`LG_L2_NUM_SETS-1:0]][l2cache.N_PIDX] ||
				    (64'(l2cache.dbg_pres[l2w][l2i[`LG_L2_NUM_SETS-1:0]][l2cache.N_PIDX-1:0]) !=
				     ((64'(i) >> CHK_IDX_IN_PG) & ((64'd1 << l2cache.N_PIDX) - 64'd1))))
			      begin
				 if((r_preschk_bad + t_bad) < 'd20)
				   begin
				      $display("[PRESCHK] L1D set %0d pa %x: L2 pres %b (want pd=1 pidx=%0d)",
					       i, pa, l2cache.dbg_pres[l2w][l2i[`LG_L2_NUM_SETS-1:0]],
					       (64'(i) >> CHK_IDX_IN_PG) & ((64'd1 << l2cache.N_PIDX) - 64'd1));
				   end
				 t_bad = t_bad + 'd1;
			      end
			 end
		    end
		  r_preschk_lines <= r_preschk_lines + t_lines;
		  r_preschk_bad <= r_preschk_bad + t_bad;
		  r_preschk_incl <= r_preschk_incl + t_incl;
		  r_preschk_infl <= r_preschk_infl + t_infl;
		  r_preschk_dup <= r_preschk_dup + t_dup;
	       end
	  end
     end
   /* back-invalidate (L2 -> L1D probe) statistics by reason, counted where the L1D
    * answers (PROBE_CHK: n_prb_ack).  Reasons are l2cache.r_probe_reason. */
   logic [63:0] r_bi_cnt[10][3];   /* [reason][0 probes, 1 L1D hit, 2 dirty] */
   always_ff@(posedge clk)
     begin
	if(w_reset)
	  begin
	     for(integer r = 0; r < 10; r = r + 1)
	       begin
		  r_bi_cnt[r][0] <= 'd0;
		  r_bi_cnt[r][1] <= 'd0;
		  r_bi_cnt[r][2] <= 'd0;
	       end
	  end
	else if(dcache.n_prb_ack)
	  begin
	     r_bi_cnt[l2cache.r_probe_reason][0] <= r_bi_cnt[l2cache.r_probe_reason][0] + 'd1;
	     r_bi_cnt[l2cache.r_probe_reason][1] <= r_bi_cnt[l2cache.r_probe_reason][1] + {63'd0, dcache.t_prb_hit};
	     r_bi_cnt[l2cache.r_probe_reason][2] <= r_bi_cnt[l2cache.r_probe_reason][2] + {63'd0, dcache.n_prb_dirty};
	  end
     end
   final
     begin
	$display("[PRESCHK] scans: L1D lines checked %0d, tracking mismatches %0d, not-in-L2 (inclusion) %0d, not-in-L2 behind an own in-flight fill %0d, duplicate copies %0d",
		 r_preschk_lines, r_preschk_bad, r_preschk_incl, r_preschk_infl, r_preschk_dup);
	$display("[BISTAT] reason            probes   l1d_hit     dirty");
	$display("[BISTAT] evict_l1i_miss  %8d  %8d  %8d", r_bi_cnt[0][0], r_bi_cnt[0][1], r_bi_cnt[0][2]);
	$display("[BISTAT] evict_l1d_miss  %8d  %8d  %8d", r_bi_cnt[1][0], r_bi_cnt[1][1], r_bi_cnt[1][2]);
	$display("[BISTAT] alias_fill      %8d  %8d  %8d", r_bi_cnt[2][0], r_bi_cnt[2][1], r_bi_cnt[2][2]);
	$display("[BISTAT] alias_invl      %8d  %8d  %8d", r_bi_cnt[3][0], r_bi_cnt[3][1], r_bi_cnt[3][2]);
	$display("[BISTAT] alias_pgdrop    %8d  %8d  %8d", r_bi_cnt[4][0], r_bi_cnt[4][1], r_bi_cnt[4][2]);
	$display("[BISTAT] snoop_wbinv     %8d  %8d  %8d", r_bi_cnt[5][0], r_bi_cnt[5][1], r_bi_cnt[5][2]);
	$display("[BISTAT] snoop_drop      %8d  %8d  %8d", r_bi_cnt[6][0], r_bi_cnt[6][1], r_bi_cnt[6][2]);
	$display("[BISTAT] block_op        %8d  %8d  %8d", r_bi_cnt[7][0], r_bi_cnt[7][1], r_bi_cnt[7][2]);
	$display("[BISTAT] uncached_hit    %8d  %8d  %8d", r_bi_cnt[8][0], r_bi_cnt[8][1], r_bi_cnt[8][2]);
	$display("[BISTAT] coherent_l1i    %8d  %8d  %8d", r_bi_cnt[9][0], r_bi_cnt[9][1], r_bi_cnt[9][2]);
     end
`endif

`ifdef VERILATOR
   /* address-translation stall accounting (sim only): cycles with a D-side walk
    * in flight (l1d tlb_busy) or the fetch waiting on an I-side one (l1i
    * WAIT_FOR_TLB), and the part of each in which nothing retired */
   longint unsigned c_cyc, c_dwalk, c_iwalk, c_anywalk, c_nr, c_nr_dwalk, c_nr_iwalk, c_nr_anywalk;
   wire w_iwalk = (l1i_state == 4'd8);
   wire w_noret = !(retire_valid | retire_two_valid);
   wire w_anywalk = w_tlb_busy | w_iwalk;
   wire w_nr_dwalk = w_noret & w_tlb_busy;
   wire w_nr_iwalk = w_noret & w_iwalk;
   wire w_nr_anywalk = w_noret & w_anywalk;
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     c_cyc <= 0; c_dwalk <= 0; c_iwalk <= 0; c_anywalk <= 0;
	     c_nr <= 0; c_nr_dwalk <= 0; c_nr_iwalk <= 0; c_nr_anywalk <= 0;
	  end
	else
	  begin
	     c_cyc <= c_cyc + 1;
	     c_dwalk <= c_dwalk + 64'(w_tlb_busy);
	     c_iwalk <= c_iwalk + 64'(w_iwalk);
	     c_anywalk <= c_anywalk + 64'(w_anywalk);
	     c_nr <= c_nr + 64'(w_noret);
	     c_nr_dwalk <= c_nr_dwalk + 64'(w_nr_dwalk);
	     c_nr_iwalk <= c_nr_iwalk + 64'(w_nr_iwalk);
	     c_nr_anywalk <= c_nr_anywalk + 64'(w_nr_anywalk);
	  end
     end
   final
     begin
	$display("[XLAT] cycles %0d: walk in flight D %0d I %0d any %0d; no-retire %0d, of which walk in flight D %0d I %0d any %0d",
		 c_cyc, c_dwalk, c_iwalk, c_anywalk, c_nr, c_nr_dwalk, c_nr_iwalk, c_nr_anywalk);
     end
`endif
`ifdef VERILATOR
   assign retire_uop_valid = retired_rob_ptr_valid;
   assign retire_uop_two_valid = retired_rob_ptr_two_valid;
`endif
endmodule // core_l1d_l1i




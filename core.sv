`include "machine.vh"
`include "rob.vh"
`include "uop.vh"

`ifdef VERILATOR
import "DPI-C" function void record_faults(input int n_faults);
import "DPI-C" function void record_branches(input int n_branches);


import "DPI-C" function void record_alloc(input int rob_full,
					  input int alloc_one, 
					  input int alloc_two,
					  input int dq_empty,
					  input int uq_full,
					  input int uq_next_full,
					  input int one_insn_avail,
					  input int two_insn_avail,
					  input int active);

import "DPI-C" function void record_retirement(input longint pc,
					       input longint fetch_cycle,
					       input longint alloc_cycle,
					       input longint complete_cycle,
					       input longint retire_cycle,
					       input int     fault,
					       input int     is_mem,
					       input int     is_fp,
					       input int     missed_l1d);

import "DPI-C" function void record_restart(input int restart_cycles);
`ifdef PIPETRACE
/* pipetrace stage events: clear the rob slot's event list at allocation, and
 * keep what the trace prints of the uop (raw_insn: uisa mode's word, or the
 * 68k front end's tag; eoi, insn_end, mc); name the slot record_retirement is
 * about to retire (see top.cc pt::) */
import "DPI-C" function void pt_alloc(input int rob_ptr, input int raw_insn, input int eoi,
				      input int insn_end, input int mc);
import "DPI-C" function void pt_retire(input int rob_ptr);
`endif
import "DPI-C" function void record_ds_restart(input int delay_cycles);
import "DPI-C" function int check_insn_bytes(input longint pc, input int data);
/* the co-sim checker's copy of the FP retire RAT (top.cc: the FP register compare) */
import "DPI-C" function void fp_rrat_wr(input int arch, input int preg);


`endif

module core(clk,
`ifdef FORMAL_ROBWR_PORTS
	    fml_robwr_badv,
	    fml_robwr_act,
`endif
	    single_step,
	    pmu_sel,
	    pmu_value,
	    step,
	    bp_enable,
	    fault_clear,
	    bp_pc,
	    bp_wp_addr,
	    bp_wp_val,
	    bp_fault_only,
	    rt_oneshot,
	    reset,
	    head_of_rob_ptr_valid,
	    head_of_rob_ptr,
	    rob_one_insn,
	    ser_order,
	    ser_first_ptr,
	    head_insn_mask,
	    resume,
	    memq_empty,
	    drain_ds_complete,
	    dead_rob_mask,
	    resume_pc,
	    ready_for_resume,
	    flush_req_l1d,
	    flush_req_l1i,
	    flush_line_req_l1i,
	    flush_line_idx_l1i,
	    flush_l1i_scope,
	    flush_cl_req,
	    flush_cl_addr,
	    flush_cl_inval,
	    flush_pg_req,
	    flush_discard,
	    flush_to_l2,
	    flush_pg_8k,
	    l1d_flush_complete,
	    l1i_flush_complete,
	    l1i_flush_line_complete,
	    l2_flush_complete,
	    ext_flush_req,
	    ext_flush_done,
	    ext_flush_ppn,
	    ext_flush_whole,
	    ext_flush_drop,
	    fe_uop,
	    fe_n,
	    fe_exc_pending,
	    be_dq_free,
	    be_dq_clear,
	    be_dec_active,
	    be_dec_hold,
	    be_arch_csp,
	    be_gidx_valid,
	    be_gidx,
	    be_gidx_pc,
	    be_xflush_req,
	    be_xflush_op,
	    be_exc_req,
	    be_exc_pc,
	    be_exc_acc,
	    be_exc_upc,
	    be_exc_trc,
	    be_exc_aerr,
	    be_exc_ipc,
	    be_exc_mis,
	    be_exc_unc,
	    m68k_mode,
	    m68k_ipl,
	    be_irq_level,
	    be_gsr_s,
	    rsto,
	    be_gsr_busy,
	    be_iwalk_ok,
	    branch_pc,
	    branch_target,
	    branch_is_indirect,
	    branch_pc_valid,
	    branch_fault,
	    took_branch,
	    branch_bpu_idx,
	    retire_frec,
	    branch_npc,
	    branch_frec,
	    branch_mc,
	    branch_type,
	    restart_pc,
	    restart_mc,
	    restart_irq,
	    restart_src_pc,
	    restart_src_is_indirect,
	    restart_valid,
	    restart_ack,
	    core_mem_req_ack,
	    core_mem_req,
	    core_mem_req_valid,

	    
	    core_mem_rsp,
	    core_mem_rsp_valid,
	    core_mem_blk_valid,
	    core_mem_wake_valid,
	    core_mem_st_done_valid,
	    core_mem_st_done_idx,
	    lsu_sb,
	    restart_color,
	    mem_color_busy,
	    mem_quiet,
	    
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
	    retire_valid,
	    retire_two_valid,
	    retire_pc,
	    retire_two_pc,
	    retire_insn_end,
	    retire_two_insn_end,
	    retire_mc,
	    retire_two_mc,
`ifdef VERILATOR
	    retire_insn,
	    retire_two_insn,
`endif
	    retire_op,
	    retire_two_op,
	    retired_call,
	    retired_ret,
	    retired_rob_ptr_valid,
	    retired_rob_ptr_two_valid,
	    retired_rob_ptr,
	    retired_rob_ptr_two,
	    
	    got_break,
	    fault_tt,
	    fault_pc,
	    got_ud,
	    got_bad_addr,
	    core_state,
	    inflight,
	    dbg_rob_inflight,
	    epc,
	    dbg_frozen,
	    dbg_wp_data,
	    
	    l1i_flush_done,
	    l1d_flush_done,
	    l2_flush_done,
	    dbg_head_pc,
	    dbg_head_status,
	    dbg_head_fetch_cycle,
	    dbg_head_alloc_cycle,
	    dbg_serialize_cycle,
	    dbg_cycle,
	    dbg_oldest_first_pending,
	    dbg_trace_index,
	    dbg_trace_data,
	    dbg_trace_wptr,
	    tlb_busy,
	    g_mmu_regs,
	    atc_flush);

   input logic clk;
   input logic reset;
    
   
   output logic head_of_rob_ptr_valid;
   output logic [`LG_ROB_ENTRIES-1:0] head_of_rob_ptr;
   output logic rob_one_insn;
   /* B0: the re-run's program order for uncached accesses (l1d.sv) */
   output logic ser_order;
   output logic [`LG_ROB_ENTRIES-1:0] ser_first_ptr;
   /* W4: the ROB entries of the head instruction (the ICQ window's h_in, by
    * ROB index): the l1d lets a non-first uop of a flow walk the 68040
    * tables ahead of its own instruction's stores once it is there */
   output logic [(1<<`LG_ROB_ENTRIES)-1:0] head_insn_mask;
   input logic resume;
   input logic single_step;
   /* HW_TOPDOWN counter select / value (registered; see the counter bank) */
   input logic [3:0] pmu_sel;
   output logic [47:0] pmu_value;
   input logic step;
   input logic bp_enable;   /* debug: freeze core after retiring bp_pc (also arms the fault-trap) */
   input logic fault_clear; /* debug: clear the fault-trap latch + re-arm + un-freeze (resettable) */
   input logic [31:0] bp_pc; /* debug: driver-programmable breakpoint PC (slv_reg9) */
   input logic [31:0] bp_wp_addr; /* debug: driver-programmable store-address watchpoint VA (slv_reg10) */
   input logic [31:0] bp_wp_val;  /* debug: expected corrupt store value to freeze on (slv_reg11) */
   /* debug (ctrl bit22): rising edge rewinds + arms the retire ring for ONE
    * full pass, after which it self-freezes -- a coherent dump with the core
    * still RUNNING, so profiling never interrupts the soak. */
   input logic rt_oneshot;
   input logic bp_fault_only;     /* debug (ctrl bit19): freeze ONLY on a FAULT at bp_pc, suppressing
                                   * every retire-match + routine-fatal-fault net.  For a HOT bp_pc
                                   * (e.g. 0e788bc0, a load that usually succeeds) whose crash is a
                                   * rare FAULT: retire-matches would freeze on every normal pass. */
   input logic memq_empty;
   output logic drain_ds_complete;
   output logic [(1<<`LG_ROB_ENTRIES)-1:0] dead_rob_mask;
   
   input logic [(`M_WIDTH-1):0] resume_pc;
   output logic 		ready_for_resume;
   output logic 		flush_req_l1d;
   output logic 		flush_req_l1i;
   /* I-side CACHE op: invalidate one L1I set (both ways) instead of the whole L1I */
   output logic 		flush_line_req_l1i;
   output logic [`LG_L1I_NUM_SETS-1:0] flush_line_idx_l1i;
   /* with flush_req_l1i / flush_line_req_l1i: the I-side scope of a uisa
    * cpush / cinv (0 line, 1 page, 2 all; flush_cl_addr is its address),
    * which the 68k front end's L1I (fe.sv) honours exactly; the uisa
    * l1i flushes a page as the whole cache.  2 for any other L1I flush */
   output logic [1:0] 		flush_l1i_scope;
   
   output logic flush_cl_req;
   output logic [(`M_WIDTH-1):0] flush_cl_addr;
   output logic flush_cl_inval; /* per-line flush is an invalidate-no-writeback (DMA-in) */
   /* injected page op: L1D walks the page at flush_cl_addr (flush_cl_inval = drop) */
   output logic flush_pg_req;
   /* uisa cinv of the L1D (page or whole cache): drop dirty lines WITHOUT writing them
    * back, and leave the L2 / memory copy (MEM_INVL, not MEM_PGDROP); held with the
    * request like flush_cl_inval */
   output logic flush_discard;
   /* a uisa CPUSHA stopping at the L2 (machine.vh CPUSH_TO_DRAM): the whole-L1D
    * push (dirty lines to the L2, MEM_SW) chains no L2 flush.  Held with the
    * request */
   output logic flush_to_l2;
   /* a page op's page is 8 KB (68040 CPUSHP / CINVP: TC.P), else 4 KB; held with
    * flush_cl_addr for the walk */
   output logic flush_pg_8k;

   input logic			 l1d_flush_complete;
   input logic			 l1i_flush_complete;
   input logic			 l1i_flush_line_complete;
   input logic			 l2_flush_complete;
   /* ARM-requested whole-cache flush (via core_l1d_l1i).  Handled like an IRQ:
    * while pending, decode replaces the next instruction with a
    * serializing XFLUSH/XPG_* uop; it flushes L1D then L2 with the
    * core drained, restarts at its own pc, and pulses ext_flush_done. */
   input logic			 ext_flush_req;
   output logic			 ext_flush_done;
   /* sampled when the request is accepted and held until ext_flush_done: the page to
    * flush, or the whole cache. */
   input logic [`PA_WIDTH-1:`LG_PG_SZ] ext_flush_ppn;
   input logic			 ext_flush_whole;
   input logic			 ext_flush_drop;     /* page mode: 1 = drop, 0 = write back + invalidate */
   
	
   /* ---- the front-end interface (fe_uisa.sv; a DPI front end presents the same) ----
    *
    * front end -> back end: up to four uops a cycle into the decode queue (r_dq)
    *   fe_uop / fe_n             fe_uop[0..fe_n-1] (fe_n <= 2), oldest first, written this cycle.
    *                             No ack: the front end writes only what fits
    *                             (be_dq_free); be_dq_clear overrides (nothing written)
    *   (each uop's eoi bit marks an instruction's last uop.  The back end tracks instruction boundaries in the
    *   queue from it alone -- r_dq_open, w_dq_head_whole -- with no side wire.)
    *   fe_exc_pending            (debug only) a trap / NF-skip injection is pending
    *
    * back end -> front end: decode-queue room, and decode control
    *   be_dq_free                the decode queue's free entries this cycle (from its
    *                             count register alone; this cycle's allocation does
    *                             not add to it)
    *   be_dq_clear               the decode queue is cleared this cycle (every restart /
    *                             flush): the front end drops its speculative decode
    *                             state (flow step, return stack depth)
    *   be_dec_active             the back end is ACTIVE: decode may hand over
    *                             instructions and inject a trap
    *   be_dec_hold               decode holds: oldest-first serialization pending, or a
    *                             PSR writer / rdg-wrg first pass (U_GIDX) at the ROB head
    *   be_arch_csp               the retired millicode return stack depth (this cycle's,
    *                             after retirement): the decode depth's reload on a clear
    *   be_gidx_valid / _gidx / _gidx_pc
    *                             a U_GIDX first pass retired with the guest register
    *                             index for the replay of the instruction at _gidx_pc
    *   be_xflush_req / _xflush_op an external cache flush is pending: replace the next
    *                             instruction with this flush op (cleared when it retires)
    *   be_exc_req                an m68k-mode exception is taken at the ROB head (pulse)
    *   be_exc_pc                 the excepting instruction's pc (held until the next one)
    */
   input uop_t	fe_uop[2];
   input logic [2:0] fe_n;
   input logic	fe_exc_pending;
   output logic [`LG_DQ_ENTRIES:0] be_dq_free;
   output logic be_dq_clear;
   output logic be_dec_active;
   output logic be_dec_hold;
   output logic [2:0] be_arch_csp;
   output logic be_gidx_valid;
   output logic [4:0] be_gidx;
   output logic [`M_WIDTH-1:0] be_gidx_pc;
   output logic be_xflush_req;
   output opcode_t be_xflush_op;
   output logic be_exc_req;
   output logic [`M_WIDTH-1:0] be_exc_pc;
   /* W5 (FE68K.md): the trap is the access-fault assist: [0] a guest access
    * fault (be_exc_pc is the 68k instruction's pc), [1] its uop was
    * millicode (the front end stops on a fault inside an exception or
    * interrupt routine: q800sim's double fault) */
   output logic [1:0] be_exc_acc;
   /* a traced instruction (T1 / T0) has retired: enter vector 9 at be_exc_pc,
    * the next pc; be_exc_ipc is the traced instruction's (r_tr_*).
    * be_exc_aerr: an address error, vector 3 at be_exc_pc (the
    * instruction's), be_exc_ipc its odd target less the low bit */
   output logic be_exc_trc;
   output logic be_exc_aerr;
   output logic [31:0] be_exc_ipc;
   output logic [`M_WIDTH-1:0] be_exc_upc;   /* W5: the faulting uop's own pc (a millicode address if [1]) */
   /* MA (FE68K.md): a misaligned guest access reached the ROB head and the
    * core re-runs its ICQ instruction serialized (as B0's); a pulse with the
    * ARCH_FAULT, as be_exc_req's.  be_exc_pc is the restart pc (the
    * faulting uop's: the 68k pc of a flow, the millicode pc of a routine's
    * word), be_exc_acc[1] whether it is a millicode pc.  The front end splits
    * the re-run's accesses into byte pieces (fe68k.cc mis_mode) */
   output logic be_exc_mis;
   /* U1 (FE68K.md "Uncached instructions in millicode"): B0's serialized
    * re-run of a 68k instruction (w_m68k_gflow at a PLA uop, not millicode):
    * the front end learns the pc (be_exc_pc) for its uncached predictor and
    * the uncached routine */
   output logic be_exc_unc;
   /* ooo_core --m68k (fe.sv, docs/FE68K.md S6).  m68k_mode: held for the
    * run; 0 leaves the uisa machine exactly as it was.  m68k_ipl: the 68k
    * interrupt priority level pins (0: none; top.cc's test source).
    * be_irq_level: the pending level when it is above the committed SR
    * interrupt mask (r_gsr_i), else 0 -- the front end takes it at the next
    * 68k instruction boundary it decodes.  Every gsr write serializes, and
    * none is offered while one is in the ROB (r_gsr_wr_pend), so the
    * committed mask is the one in force at decode */
   input logic m68k_mode;
   input logic [2:0] m68k_ipl;
   output logic [2:0] be_irq_level;
   /* W6, for the front end's ITLB (fe.sv): the committed S bit (gsr bit
    * 13, the privilege of instruction fetch: function code 6 / 2), and
    * be_gsr_busy while a gsr writer is allocated or in the ROB -- the
    * serializing writer restarts the front end before it retires, so guest
    * fetch waits for the new S to commit.  be_iwalk_ok: nothing older than
    * the front end's next fetch is in the core (ROB and decode queue empty),
    * so an instruction-side table walk reads tables no unretired store can
    * still change (with the l1d's drain rule, core_l1d_l1i.sv) */
   output logic be_gsr_s;
   output logic rsto;       /* the reset output (exec.sv) */
   output logic be_gsr_busy;
   output logic be_iwalk_ok;
   
   
   output logic [(`M_WIDTH-1):0] restart_pc;
   /* the restart pc is a millicode-ROM address (FE68K.md decision 5, the 68k
    * front end; uop.vh mc): the restarting uop's mc, unless it is its 68k
    * instruction's insn_end (gexit: a millicode uop whose target is 68k).
    * Always 0 in uisa mode (no uop has mc) */
   output logic restart_mc;
   /* B5: with restart_valid, the wake from STOPPED: the front end takes the
    * pending interrupt at restart_pc before the instruction there (no
    * irq_hold).  0 for every other restart */
   output logic restart_irq;
   output logic [(`M_WIDTH-1):0] restart_src_pc;
   output logic 		 restart_src_is_indirect;
   /* with restart_valid: the restart is a uisa call's / ret's (they serialize, so
    * this is where the front end's architectural return stack is updated) */
   output logic 		 restart_valid;
   input logic 			 restart_ack;
   
   output logic [(`M_WIDTH-1):0] branch_pc;
   /* retiring indirect jump (not a return) and its resolved target: trains the BTB */
   output logic [(`M_WIDTH-1):0] branch_target;
   output logic 		 branch_is_indirect;
   output logic 		 branch_pc_valid;
   output logic 		 branch_fault;
   output logic 		 took_branch;
   output logic [`LG_BPU_TBL_SZ-1:0] branch_bpu_idx;
   /* R2: the fetch record of the youngest uop retired this cycle that has
    * one (uop.vh frec; bit 5 valid), registered: the 68k front end frees the
    * records before it */
   output logic [5:0] retire_frec;
   /* R2: the retired branch's fall-through (its end), fetch record and
    * millicode bit, with the branch report */
   output logic [`M_WIDTH-1:0] branch_npc;
   output logic [5:0] branch_frec;
   output logic branch_mc;
   output br_type_t		 branch_type;
   
   /* mem port */
   input logic 	 core_mem_req_ack;
   
   output logic  core_mem_req_valid;
   output 	 mem_req_t core_mem_req;

  
   input 	 mem_rsp_t core_mem_rsp;
   input logic 	 core_mem_rsp_valid;
   input logic 	 core_mem_blk_valid;   /* LSU block code (core_mem_rsp.blk/lsu_idx) */
   input logic 	 core_mem_wake_valid;  /* LSU wakeup (core_mem_rsp.lsu_idx) */
   input logic 	 core_mem_st_done_valid;   /* LSU plain store written */
   input logic [`LG_MEM_SCHED_ENTRIES-1:0] core_mem_st_done_idx;
   output 	 lsu_sb_t lsu_sb;          /* LSU -> l1d store-buffer view */
   output logic	 restart_color;            /* current restart color (to the l1d) */
   input logic [1:0] mem_color_busy;       /* l1d: a memory op of color c is still in flight */
   input logic       mem_quiet;            /* l1d: nothing accepted is still in flight */

   output logic [`LG_PRF_ENTRIES-1:0] 	  retire_reg_ptr;   /* integer arch register number */
   output logic [`M_WIDTH-1:0]		  retire_reg_data;
   output logic 			  retire_reg_valid;

   output logic [`LG_PRF_ENTRIES-1:0] 	  retire_reg_two_ptr;
   output logic [`M_WIDTH-1:0]		  retire_reg_two_data;
   output logic 			  retire_reg_two_valid;
   /* S7: a folded base update's write (uop.vh bdst), per slot, for the co-sim:
    * it lands after its slot's retire_reg write (a different register) */
   output logic [`LG_PRF_ENTRIES-1:0] 	  retire_breg_ptr;
   output logic [`M_WIDTH-1:0]		  retire_breg_data;
   output logic 			  retire_breg_valid;
   output logic [`LG_PRF_ENTRIES-1:0] 	  retire_breg_two_ptr;
   output logic [`M_WIDTH-1:0]		  retire_breg_two_data;
   output logic 			  retire_breg_two_valid;
   /* FP and FCR architectural writes, for the co-sim.  retire_reg_valid tests
    * only valid_dst, so an FP register write was invisible to the checker --
    * every FP value bug stayed silent until it leaked through an mfc1/swc1.
    * rob_entry_t.data already carries the FP result (complete_bundle_2 writes
    * it), and for a compare data[7:0] is the condition-code vector. */
   output logic [4:0] 		  retire_fp_reg_ptr;
   output logic [`FP_WIDTH-1:0] 	  retire_fp_reg_data;
   output logic 		  retire_fp_reg_valid;
   output logic [4:0] 		  retire_fp_reg_two_ptr;
   output logic [`FP_WIDTH-1:0] 	  retire_fp_reg_two_data;
   output logic 		  retire_fp_reg_two_valid;
   output logic [4:0] 		  retire_fcr_reg_ptr;
   output logic [`M_WIDTH-1:0] 	  retire_fcr_reg_data;
   output logic 		  retire_fcr_reg_valid;
   output logic [4:0] 		  retire_fcr_reg_two_ptr;
   output logic [`M_WIDTH-1:0] 	  retire_fcr_reg_two_data;
   output logic 		  retire_fcr_reg_two_valid;
   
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
   /* the instruction word each retiring op was fetched as: the L1I is not coherent with
    * stores, so it can differ from memory (IRIX utlbmiss_reset patches the refill vector
    * with no I-cache flush); the co-sim checker runs this word, not memory's */
   output logic [31:0] 			  retire_insn;
   output logic [31:0] 			  retire_two_insn;
   logic [31:0] 			  r_rob_raw_insn[(1<<`LG_ROB_ENTRIES)-1:0];
`endif

   output logic [8:0]			  retire_op;
   output logic [8:0]			  retire_two_op;
      
   output logic 			  retired_call;
   output logic 			  retired_ret;

   output logic 			  retired_rob_ptr_valid;

   output logic retired_rob_ptr_two_valid;
   output logic [`LG_ROB_ENTRIES-1:0] retired_rob_ptr;
   output logic [`LG_ROB_ENTRIES-1:0] retired_rob_ptr_two;
   
   
   output logic 			  got_break;
   /* the faulting ROB head's trap type and pc (ARCH_FAULT): the harness's
    * halt reason */
   output logic [7:0] 			  fault_tt;
   output logic [31:0] 			  fault_pc;
   output logic 			  got_ud;
   output logic 			  got_bad_addr;
   output logic [`LG_ROB_ENTRIES:0] 	  inflight;
   output logic [N_ROB_ENTRIES-1:0] dbg_rob_inflight;
   output logic [4:0]			  core_state;
   
   output logic [`M_WIDTH-1:0]		  epc;
   
   
   output logic [2:0]			  dbg_frozen; /* {r_bp_hit, r_wp_hit, r_fault_hit} -- real freeze vs stall */
   output logic [31:0]			  dbg_wp_data; /* the DATA of the last store to bp_wp_addr (exact store value) */
   
   
   output logic				  l1i_flush_done;
   output logic				  l1d_flush_done;
   output logic				  l2_flush_done;

   output logic [31:0]			  dbg_head_pc;
   output logic [31:0]			  dbg_head_status;
   output logic [31:0]			  dbg_head_fetch_cycle;
   output logic [31:0]			  dbg_head_alloc_cycle;
   output logic [31:0]			  dbg_serialize_cycle;
   output logic [31:0]			  dbg_cycle;
   output logic				  dbg_oldest_first_pending;
   input logic [19:0] dbg_trace_index;
   output logic [31:0] 			  dbg_trace_data;
   output logic [15:0] 			  dbg_trace_wptr;
   /* a dtlb walk is pending: BLK_TLB loads/stores wait it out in the LSU */
   input logic 				  tlb_busy;
   /* W2: the guest MMU CSRs and the ATC flush pulse (exec.sv; machine.vh
    * g_mmu_regs_t / atc_flush_t), for the 68040 walker and ATCs to come */
   output g_mmu_regs_t 			  g_mmu_regs;
   output atc_flush_t 			  atc_flush;

   /* the trapping instruction's pc (error-mode halt reports it as epc) */
   logic [`M_WIDTH-1:0]			  r_epc, n_epc;

   localparam N_PRF_ENTRIES = (1<<`LG_PRF_ENTRIES);
   localparam N_FP_PRF_ENTRIES = (1<<`LG_FP_PRF_ENTRIES);   /* machine.vh: a bank holds 16 arch pairs + the ROB */
   localparam N_INT_ARCH = `N_INT_ARCH_REGS;

   /* the physical register holding arch register a at reset: the 32 integer
    * registers are identity-mapped, all in the ALU (low) half of the PRF. */
   /* the flat arch register index (0..N_INT_ARCH-1) rides in PRF-width uop fields;
    * narrow it to index the integer RATs */
   localparam LG_N_INT_ARCH = $clog2(`N_INT_ARCH_REGS);
   function automatic logic [LG_N_INT_ARCH-1:0] arch_idx(input logic [`LG_PRF_ENTRIES-1:0] a);
      begin
	 arch_idx = a[LG_N_INT_ARCH-1:0];
      end
   endfunction // arch_idx

   function automatic logic [`LG_PRF_ENTRIES-1:0] reset_preg(input integer a);
      begin
	 integer t;
	 t = (a < `N_INT_ARCH_REGS) ? a : 0;
	 reset_preg = t[`LG_PRF_ENTRIES-1:0];
      end
   endfunction // reset_preg

   /* is physical register p a reset mapping (other than the pinned p0)? */
   function automatic logic reset_mapped(input integer p);
      begin
	 reset_mapped = (p >= 1) && (p < `N_INT_ARCH_REGS);
      end
   endfunction // reset_mapped

   /* N_ROB_ENTRIES = pointer index space (masks/ports indexed by rob_ptr stay 2^LG);
    * ROB_ENTRIES = real capacity (storage arrays, pointer wrap) */
   localparam N_ROB_ENTRIES = (1<<`LG_ROB_ENTRIES);
   localparam ROB_ENTRIES = `ROB_ENTRIES;
   localparam ROB_POW2 = (ROB_ENTRIES == N_ROB_ENTRIES);
   localparam N_UQ_ENTRIES = (1<<`LG_UQ_ENTRIES);
   localparam N_FCR_ENTRIES = (1<<`LG_FCR_PRF_ENTRIES);

   localparam N_DQ_ENTRIES = (1<<`LG_DQ_ENTRIES);
   localparam HI_EBITS = `M_WIDTH-32;

   logic [2:0] 				  t_push_n;
   
   /* the decode queue, banked two ways by entry index into LUTRAM: the
    * front end's up-to-two pushes go to tail / tail+1 and the two reads to
    * head / head+1, each pair in different banks, so each bank needs one
    * write and one read port (as exec.sv's uop queue, r9999 f939744; W2f: the
    * 68k front end pushes two a cycle, as fe_uisa).  Entry i is bank i % 2,
    * row i / 2.  Each entry's eoi is also in flops (the whole-flow scan,
    * w_dq_head_whole) */
   localparam N_DQ_ROWS = N_DQ_ENTRIES / 2;
   logic r_dq_eoi[N_DQ_ENTRIES-1:0];
   uop_t t_dq_rd[2];
   logic [`LG_DQ_ENTRIES-2:0] r_dq_raddr[2];
   logic [`LG_DQ_ENTRIES:0] t_dq_head_nx;
   generate
      if(`LG_DQ_ENTRIES < 2)
	begin
	   $error("core: the banked decode queue needs LG_DQ_ENTRIES >= 2");
	end
   endgenerate

   
   logic [`LG_DQ_ENTRIES:0] 		  r_dq_head_ptr, n_dq_head_ptr;
   logic [`LG_DQ_ENTRIES:0] 		  r_dq_next_head_ptr, n_dq_next_head_ptr;
   logic [`LG_DQ_ENTRIES:0] 		  r_dq_next_tail_ptr, n_dq_next_tail_ptr;
   
   logic [`LG_DQ_ENTRIES:0] 		  r_dq_cnt, n_dq_cnt;
   
   logic [`LG_DQ_ENTRIES:0] 		  r_dq_tail_ptr, n_dq_tail_ptr;
   logic 				  t_dq_empty, t_dq_full, t_dq_next_empty, t_dq_next_full;
   
   logic 				  r_got_restart_ack, n_got_restart_ack;
   
   /* ROB banked even/odd by rob_ptr[0] (rv64core scheme): alloc writes 2 consecutive
    * entries (tail, tail+1) which always differ in bit0 -> one to each bank, so each
    * bank sees a single alloc write (instead of 2 write ports on one wide array).
    * Retire reads head + head+1 -> one from each bank.  Bank index = rob_ptr[hi:1]. */
   /* completion-written fields (multi-ported flops) */
   crob_entry_t r_rob_even[(ROB_ENTRIES/2)-1:0];
   crob_entry_t r_rob_odd[(ROB_ENTRIES/2)-1:0];
   /* alloc-only fields: one write port per bank, no reset (LUTRAM-able) */
   mrob_entry_t r_mrob_even[(ROB_ENTRIES/2)-1:0];
   mrob_entry_t r_mrob_odd[(ROB_ENTRIES/2)-1:0];
   /* S7: a folded base update's value for the co-sim (exec.sv bwb_rob_*;
    * retire_breg_*) */
   wire w_bwb_rob_valid;
   wire [`LG_ROB_ENTRIES-1:0] w_bwb_rob;
   wire [`M_WIDTH-1:0] w_bwb_rob_data;
   logic [`M_WIDTH-1:0] r_rob_bdata[N_ROB_ENTRIES-1:0];
   logic 	t_mrob_even_we, t_mrob_odd_we;
   logic [`LG_ROB_ENTRIES-2:0] t_mrob_even_addr, t_mrob_odd_addr;
   mrob_entry_t t_mrob_even_data, t_mrob_odd_data;

   /* ROB pointers are {wrap, index}: empty = equal, full = index equal + wrap differs.
    * Only advancing a pointer depends on the capacity. */
   function automatic logic [`LG_ROB_ENTRIES:0] rob_ptr_inc_pow2(input logic [`LG_ROB_ENTRIES:0] p, input logic [1:0] k);
      return p + {{(`LG_ROB_ENTRIES-1){1'b0}}, k};
   endfunction // rob_ptr_inc_pow2

   /* index wraps at ROB_ENTRIES and flips the wrap bit; k <= 2 and ROB_ENTRIES
    * even, so one conditional subtract suffices */
   function automatic logic [`LG_ROB_ENTRIES:0] rob_ptr_inc_npow2(input logic [`LG_ROB_ENTRIES:0] p, input logic [1:0] k);
      logic [`LG_ROB_ENTRIES:0] t_idx;
      logic 			t_wrap;
      t_idx = {1'b0, p[`LG_ROB_ENTRIES-1:0]} + {{(`LG_ROB_ENTRIES-1){1'b0}}, k};
      t_wrap = (t_idx >= ROB_ENTRIES);
      if(t_wrap)
	begin
	   t_idx = t_idx - ROB_ENTRIES;
	end
      return {p[`LG_ROB_ENTRIES] ^ t_wrap, t_idx[`LG_ROB_ENTRIES-1:0]};
   endfunction // rob_ptr_inc_npow2

`ifdef VERILATOR
   initial
     begin
	if((ROB_ENTRIES % 2) != 0 || ROB_ENTRIES > N_ROB_ENTRIES || ROB_ENTRIES <= (N_ROB_ENTRIES/2))
	  begin
	     $fatal(1, "ROB_ENTRIES %d must be even and in (2^(LG-1), 2^LG]", ROB_ENTRIES);
	  end
     end
`endif

   function automatic logic [`LG_ROB_ENTRIES:0] rob_ptr_inc(input logic [`LG_ROB_ENTRIES:0] p, input logic [1:0] k);
      return ROB_POW2 ? rob_ptr_inc_pow2(p, k) : rob_ptr_inc_npow2(p, k);
   endfunction // rob_ptr_inc

   function automatic mrob_entry_t rob_to_mrob(input rob_entry_t e);
      mrob_entry_t r;
      r.is_ret = e.is_ret;
      r.is_call = e.is_call;
      r.is_irq = e.is_irq;
      r.is_store = e.is_store;
      r.valid_dst = e.valid_dst;
      r.valid_fp_dst = e.valid_fp_dst;
      r.valid_fcr_dst = e.valid_fcr_dst;
      r.valid_flags_dst = e.valid_flags_dst;
      r.icc_pdst = e.icc_pdst;
      r.old_icc_pdst = e.old_icc_pdst;
      r.valid_x_dst = e.valid_x_dst;
      r.x_pdst = e.x_pdst;
      r.old_x_pdst = e.old_x_pdst;
      r.valid_u_dst = e.valid_u_dst;
      r.u_pdst = e.u_pdst;
      r.old_u_pdst = e.old_u_pdst;
      r.valid_bdst = e.valid_bdst;
      r.bldst = e.bldst;
      r.pbdst = e.pbdst;
      r.old_pbdst = e.old_pbdst;
      r.ldst = e.ldst;
      r.srcA_ptr = e.srcA_ptr;
      r.srcA_arch = e.srcA_arch;
      r.pdst = e.pdst;
      r.old_pdst = e.old_pdst;
      r.pc = e.pc;
      r.npc = e.npc;
      r.is_br = e.is_br;
      r.is_indirect = e.is_indirect;
      r.br_type = e.br_type;
      r.is_cache = e.is_cache;
      r.cache_act = e.cache_act;
      r.ucache = e.ucache;
      r.opcode = e.opcode;
      r.bpu_idx = e.bpu_idx;
      r.frec = e.frec;
      r.br_pred = e.br_pred;
      r.oldest_first = e.oldest_first;
      r.eoi = e.eoi;
      r.mc = e.mc;
      r.insn_end = e.insn_end;
      r.m68k_stop = e.m68k_stop;
      r.t0_trc = e.t0_trc;
      r.t0_br = e.t0_br;
      r.mis = e.mis;
      r.post_restart = e.post_restart;
`ifdef ENABLE_CYCLE_ACCOUNTING
      r.fetch_cycle = e.fetch_cycle;
      r.alloc_cycle = e.alloc_cycle;
`endif
      return r;
   endfunction // rob_to_mrob

   function automatic crob_entry_t rob_to_crob(input rob_entry_t e);
      crob_entry_t r;
      r.faulted = e.faulted;
      r.is_ii = e.is_ii;
      r.is_fpe = e.is_fpe;
      r.fp_set_flags = e.fp_set_flags;
      r.overflow = e.overflow;
      r.trap = e.trap;
      r.is_bad_addr = e.is_bad_addr;
      r.mmu = e.mmu;
      r.is_bus_err = e.is_bus_err;
      r.target_pc = e.target_pc;
      r.take_br = e.take_br;
      r.br_go = e.br_go;
      r.data = e.data[`ROB_DATA_WIDTH-1:0];
      r.exec_cycle = e.exec_cycle;
      r.fwd_sel = e.fwd_sel;
      r.fwd_selB = e.fwd_selB;
      r.srcB_val = e.srcB_val;
      r.hi_nzA = e.hi_nzA;
      r.hi_nzB = e.hi_nzB;
      r.wr_echo = e.wr_echo;
`ifdef ENABLE_CYCLE_ACCOUNTING
      r.complete_cycle = e.complete_cycle;
`endif
      return r;
   endfunction // rob_to_crob

   function automatic rob_entry_t rob_merge(input mrob_entry_t m, input crob_entry_t c);
      rob_entry_t r;
      r.faulted = c.faulted;
      r.is_ii = c.is_ii;
      r.is_fpe = c.is_fpe;
      r.fp_set_flags = c.fp_set_flags;
      r.overflow = c.overflow;
      r.trap = c.trap;
      r.is_bad_addr = c.is_bad_addr;
      r.mmu = c.mmu;
      r.is_bus_err = c.is_bus_err;
      r.is_ret = m.is_ret;
      r.is_call = m.is_call;
      r.is_irq = m.is_irq;
      r.is_store = m.is_store;
      r.valid_dst = m.valid_dst;
      r.valid_fp_dst = m.valid_fp_dst;
      r.valid_fcr_dst = m.valid_fcr_dst;
      r.valid_flags_dst = m.valid_flags_dst;
      r.icc_pdst = m.icc_pdst;
      r.old_icc_pdst = m.old_icc_pdst;
      r.valid_x_dst = m.valid_x_dst;
      r.x_pdst = m.x_pdst;
      r.old_x_pdst = m.old_x_pdst;
      r.valid_u_dst = m.valid_u_dst;
      r.u_pdst = m.u_pdst;
      r.old_u_pdst = m.old_u_pdst;
      r.valid_bdst = m.valid_bdst;
      r.bldst = m.bldst;
      r.pbdst = m.pbdst;
      r.old_pbdst = m.old_pbdst;
      r.ldst = m.ldst;
      r.srcA_ptr = m.srcA_ptr;
      r.srcA_arch = m.srcA_arch;
      r.pdst = m.pdst;
      r.old_pdst = m.old_pdst;
      r.pc = m.pc;
      r.npc = m.npc;
      r.target_pc = c.target_pc;
      r.is_br = m.is_br;
      r.is_indirect = m.is_indirect;
      r.br_type = m.br_type;
      r.take_br = c.take_br;
      r.br_go = c.br_go;
      r.is_cache = m.is_cache;
      r.cache_act = m.cache_act;
      r.ucache = m.ucache;
      r.data = `MEM_WIDTH'(c.data);
      r.opcode = m.opcode;
      r.bpu_idx = m.bpu_idx;
      r.frec = m.frec;
      r.br_pred = m.br_pred;
      r.oldest_first = m.oldest_first;
      r.eoi = m.eoi;
      r.mc = m.mc;
      r.insn_end = m.insn_end;
      r.m68k_stop = m.m68k_stop;
      r.t0_trc = m.t0_trc;
      r.t0_br = m.t0_br;
      r.mis = m.mis;
      r.exec_cycle = c.exec_cycle;
      r.fwd_sel = c.fwd_sel;
      r.fwd_selB = c.fwd_selB;
      r.srcB_val = c.srcB_val;
      r.hi_nzA = c.hi_nzA;
      r.hi_nzB = c.hi_nzB;
      r.wr_echo = c.wr_echo;
      r.post_restart = m.post_restart;
`ifdef ENABLE_CYCLE_ACCOUNTING
      r.fetch_cycle = m.fetch_cycle;
      r.alloc_cycle = m.alloc_cycle;
      r.complete_cycle = c.complete_cycle;
`endif
      return r;
   endfunction // rob_merge
   logic [`M_WIDTH-1:0 ] r_addrs[ROB_ENTRIES-1:0];
   /* FP IEEE flags side-band (1W at FP completion / 2R at retire), mirroring
    * r_addrs: {denorm(E), V,Z,O,U,I} of each completed FP op, indexed by ROB ptr.
    * Read at retire to update FCSR.Cause/Flags (gated by the fp_set_flags bit). */
   logic [5:0] 		 r_fp_flags[ROB_ENTRIES-1:0];

   
   logic [N_ROB_ENTRIES-1:0] 		  r_rob_complete;
   logic [N_ROB_ENTRIES-1:0] 		  r_rob_sd_complete;
   /* ROB entry holds a memory op: a flush restarts without waiting for dead memory
    * ops (restart color) -- only non-memory ops still drain */
   logic [N_ROB_ENTRIES-1:0] 		  r_rob_is_mem;

   /* ---- the instruction completion queue (ICQ; uop.vh eoi) ----
    * The ICQ is implicit in the ROB.  A flow's uops are contiguous in the ROB
    * and at most `FLOW_MAX (machine.vh), so everything commit needs about the
    * head instruction -- whole? complete? faulted? -- is read from three bits
    * per ROB entry over a short window starting at the head (ICQ_W entries;
    * the logic is at "(ICQ), implicit in the ROB" below, the commit rules at
    * the retire state machine, ACTIVE):
    *   r_rob_eoi       eoi: 1 ends the entry's instruction
    *   r_rob_xflt      the uop completed with an architectural fault
    *   r_rob_complete & r_rob_sd_complete   the uop completed
    * No per-instruction state, pointer or allocation limit. */
   localparam ICQ_W = `FLOW_MAX + 1;
   /* the window must fit in the ROB (rob_ptr_add takes k < ROB_ENTRIES) */
   if(ICQ_W > ROB_ENTRIES)
     begin : g_icq_w_check
	$error("ICQ: FLOW_MAX + 1 = %0d exceeds the ROB's %0d entries (machine.vh FLOW_MAX)", ICQ_W, ROB_ENTRIES);
     end
   logic [N_ROB_ENTRIES-1:0] 		  r_rob_eoi, r_rob_xflt;
   /* W5: r_rob_gaf: the uop completed with a guest access fault the
    * access-fault assist takes (FT_GUEST, GFAULT_WALK / GFAULT_WP) */
   logic [N_ROB_ENTRIES-1:0] 		  r_rob_gaf;
   /* MOVE16: the uop's fault came from its write pass (mem_rsp_t m16w): the
    * access error frame's SSW.RW */
   logic [N_ROB_ENTRIES-1:0] 		  r_rob_m16w;
   logic [ICQ_W-1:0] 			  w_icq_gaf;
   logic 				  w_icq_h_gaf;
   /* a committed instruction is part-way through retiring its uops */
   logic 				  r_icq_mid, n_icq_mid;
   /* the window, rotated so bit 0 is the ROB head (see the ICQ logic) */
   logic [ICQ_W-1:0] 			  w_icq_v, w_icq_done, w_icq_flt, w_icq_end;
   /* CPI breakdown (dbg_head_status): a window entry is a memory op; it has
    * completed but waits for its store data */
   logic [ICQ_W-1:0] 			  w_icq_mem, w_icq_sdw;
   logic [ICQ_W-1:0] 			  w_icq_h_in, w_icq_n_in;
   logic 				  w_icq_h_closed, w_icq_h_ready, w_icq_h_xcpt;
   logic 				  w_flow_wait, w_flow_disc, w_rob_only_open_flow, w_icq_n_ok;
   /* a serialized flow is being allocated / is the ROB's one instruction */
   logic 				  r_ser_flow;
   /* B0 (FE68K.md): the serialized re-run of an instruction whose flow made an
    * uncached guest access (GFAULT_FLOW at the ROB head, m68k mode).  Set by
    * that fault (w_m68k_gflow), cleared when a uop with insn_end retires (the
    * 68k instruction is done).  While it is set every ICQ instruction is
    * allocated alone into an empty ROB (ALLOC_FOR_SERIALIZE), its uops'
    * uncached accesses do not trap (gflow_ser, exec.sv) and the l1d lets them
    * go in program order (ser_order / ser_first_ptr).  r_ser_own: the ICQ
    * instruction being serialized serializes on its own (a cas flow, a csrw):
    * its last uop restarts the front end as ever; a re-run-only one does not
    * (the next ICQ instruction, a long flow's next chunk, is already in the
    * decode queue). */
   logic 				  r_gflow_ser, n_gflow_ser;
   /* U2: the re-run is B0's at a 68k pc (not millicode, not MA's): when the
    * front end runs it as its uncached routine (the first uop at the dq
    * head is millicode), the re-run is not serialized -- the routine's
    * accesses are one-uop words, which wait for the ROB head anyway.
    * t_gflow_ser: r_gflow_ser as the dq head's uop sees it */
   logic 				  r_gflow_68k, n_gflow_68k;
   logic 				  t_gflow_ser;
   logic 				  gflow_ser;
   logic 				  r_ser_own, n_ser_own;
   logic 				  w_m68k_gflow;
   /* MA (FE68K.md): a misaligned guest access at the ROB head in m68k mode:
    * B0's serialized re-run, with the front end told to split the accesses
    * (be_exc_mis) */
   logic 				  w_m68k_misal;
   wire [1:0] 				  w_exec_color_pending;
   /* the color the next restart flips TO must have nothing left in flight (1-bit
    * color: a straggler from two restarts ago would otherwise alias as live) */
/* debug knob RESTART_MIN_CYC=N: never leave DRAIN/EXCEPTION_DRAIN in fewer than N
 * cycles (tests for completions that trail a flush by a few pipeline stages) */
`ifdef RESTART_MIN_CYC
   logic [7:0] r_drain_age;
   always_ff@(posedge clk)
     begin
	r_drain_age <= (reset || !((r_state == DRAIN) || (r_state == EXCEPTION_DRAIN))) ? 8'd0 :
		       ((r_drain_age == 8'hff) ? r_drain_age : (r_drain_age + 8'd1));
     end
   wire w_drain_min_ok = (r_drain_age >= `RESTART_MIN_CYC);
`else
   wire w_drain_min_ok = 1'b1;
`endif
`ifdef RESTART_MEM_QUIET
   /* debug knob: restart only once the memory system is empty (every accepted op
    * answered, nothing left to send), like main -- the color counters are not used */
   wire 				  w_next_color_busy = !mem_quiet | (w_exec_color_pending != 2'd0);
`else
   wire 				  w_next_color_busy = mem_color_busy[!restart_color] | w_exec_color_pending[!restart_color];
`endif
`ifdef VERILATOR
   /* debug only: a restart that waits a long time names what it is waiting on */
   logic [31:0] r_dbg_drain_cyc;
   always_ff@(posedge clk)
     begin
	r_dbg_drain_cyc <= (reset || !((r_state == DRAIN) || (r_state == EXCEPTION_DRAIN))) ? 32'd0 : (r_dbg_drain_cyc + 32'd1);
	if(r_dbg_drain_cyc == 32'd100000)
	  begin
	     $display("[DRAINWAIT] cyc=%0d state=%0d nonmem_inflight=%x ds_done=%b color=%b mem_color_busy=%b exec_color_pending=%b div_ready=%b",
		      r_cycle, r_state, (r_rob_inflight & ~r_rob_is_mem), r_ds_done, restart_color,
		      mem_color_busy, w_exec_color_pending, t_divide_ready);
	  end
     end
`endif

   logic 				  t_core_store_data_ptr_valid;
   logic [`LG_ROB_ENTRIES-1:0] 		  t_core_store_data_ptr;
 		  
   logic 				  t_rob_head_complete, t_rob_next_head_complete;
   
   
   logic [N_ROB_ENTRIES-1:0] 		  r_rob_inflight, r_rob_dead_insns;
   logic [N_ROB_ENTRIES-1:0] 		  t_clr_mask;
   
   rob_entry_t t_rob_head, t_rob_next_head, t_rob_tail, t_rob_next_tail;

   logic r_bank_sel;
   
   
      
   
   logic [`LG_PRF_ENTRIES-1:0]  n_prf_entry, n_prf_entry2;
   /* S7: each slot's bdst, from the ALU pool of the slot's parity (a folded
    * uop is a memory uop, whose dst takes the MEM pool of that parity) */
   logic [`LG_PRF_ENTRIES-1:0]  n_prf_bentry, n_prf_bentry2;
   logic 			n_prf_bfull, n_prf_bfull2;

   //rob
   logic [`LG_ROB_ENTRIES:0] r_rob_head_ptr, n_rob_head_ptr;
   logic [`LG_ROB_ENTRIES:0] r_rob_next_head_ptr, n_rob_next_head_ptr;
   logic [`LG_ROB_ENTRIES:0] r_rob_tail_ptr, n_rob_tail_ptr;
   logic [`LG_ROB_ENTRIES:0] r_rob_next_tail_ptr, n_rob_next_tail_ptr;
   logic 		     t_rob_empty, t_rob_full, t_rob_next_full, t_rob_next_empty;
   
      
         
   /* indexed by the integer arch register number */
   logic [`LG_PRF_ENTRIES-1:0] r_alloc_rat[`N_INT_ARCH_REGS-1:0];
   logic [`LG_PRF_ENTRIES-1:0] n_alloc_rat[`N_INT_ARCH_REGS-1:0];
   /* two write ports on each integer RAT.  Alloc: port 1 is slot 2's rd.
    * Retire: port 0 is the head's rd, port 1 the second retiree's rd. */
   logic 		       t_rat_wr1;
   logic 		       t_rrat_wr0, t_rrat_wr1;
   logic [LG_N_INT_ARCH-1:0]   t_rrat_idx0, t_rrat_idx1;
   logic [`LG_PRF_ENTRIES-1:0] t_rrat_val0, t_rrat_val1;
   /* S7: ports 2 / 3, the head's / second retiree's folded base update
    * (uop.vh bdst); alloc writes it beside each slot's rd (two more ports) */
   logic 		       t_rrat_wr2, t_rrat_wr3;
   logic [LG_N_INT_ARCH-1:0]   t_rrat_idx2, t_rrat_idx3;
   logic [`LG_PRF_ENTRIES-1:0] t_rrat_val2, t_rrat_val3;
   logic [`LG_PRF_ENTRIES-1:0] r_retire_rat[`N_INT_ARCH_REGS-1:0];
   logic [`LG_PRF_ENTRIES-1:0] n_retire_rat[`N_INT_ARCH_REGS-1:0];
   /* the flags RAT: the physical register of the youngest icc writer (icc is
    * stored in the integer PRF beside the value, uop.vh) */
   /* the icc rename (machine.vh LG_ICC_PRF_ENTRIES): alloc / retire RAT, free
    * lists; two writers can rename in one cycle (the lowest free version for
    * the first, the highest for the second) */
   localparam N_ICC_PRF_ENTRIES = (1<<`LG_ICC_PRF_ENTRIES);
   logic [`LG_ICC_PRF_ENTRIES-1:0] r_icc_alloc_rat, n_icc_alloc_rat;
   logic [`LG_ICC_PRF_ENTRIES-1:0] r_icc_retire_rat, n_icc_retire_rat;
   logic [N_ICC_PRF_ENTRIES-1:0]   r_icc_prf_free, n_icc_prf_free;
   logic [N_ICC_PRF_ENTRIES-1:0]   r_retire_icc_prf_free, n_retire_icc_prf_free;
   wire [`LG_ICC_PRF_ENTRIES:0]    w_icc_ffs_lo, w_icc_ffs_hi_rev;
   wire [`LG_ICC_PRF_ENTRIES-1:0]  w_icc_entry = w_icc_ffs_lo[`LG_ICC_PRF_ENTRIES-1:0];
   wire [`LG_ICC_PRF_ENTRIES-1:0]  w_icc_entry2 = (N_ICC_PRF_ENTRIES - 1) - w_icc_ffs_hi_rev[`LG_ICC_PRF_ENTRIES-1:0];
   /* at most one free version: both writers would get it */
   wire 			   w_icc_two_free = (w_icc_entry != w_icc_entry2);
   wire [N_ICC_PRF_ENTRIES-1:0]    w_icc_free_rev;
   generate
      for(genvar k = 0; k < N_ICC_PRF_ENTRIES; k = k + 1)
	begin : icc_free_rev
	   assign w_icc_free_rev[k] = r_icc_prf_free[N_ICC_PRF_ENTRIES - 1 - k];
	end
   endgenerate
   find_lowest_set_bit#(`LG_ICC_PRF_ENTRIES) ffs_icc_lo(.in(r_icc_prf_free), .y(w_icc_ffs_lo));
   find_lowest_set_bit#(`LG_ICC_PRF_ENTRIES) ffs_icc_hi(.in(w_icc_free_rev), .y(w_icc_ffs_hi_rev));
   /* uisa X: its own rename, the same scheme as icc (machine.vh LG_X_PRF_ENTRIES),
    * so an op that leaves X alone never depends on X's last writer */
   localparam N_X_PRF_ENTRIES = (1<<`LG_X_PRF_ENTRIES);
   logic [`LG_X_PRF_ENTRIES-1:0]   r_x_alloc_rat, n_x_alloc_rat;
   logic [`LG_X_PRF_ENTRIES-1:0]   r_x_retire_rat, n_x_retire_rat;
   logic [N_X_PRF_ENTRIES-1:0]     r_x_prf_free, n_x_prf_free;
   logic [N_X_PRF_ENTRIES-1:0]     r_retire_x_prf_free, n_retire_x_prf_free;
   wire [`LG_X_PRF_ENTRIES:0]      w_x_ffs_lo, w_x_ffs_hi_rev;
   wire [`LG_X_PRF_ENTRIES-1:0]    w_x_entry = w_x_ffs_lo[`LG_X_PRF_ENTRIES-1:0];
   wire [`LG_X_PRF_ENTRIES-1:0]    w_x_entry2 = (N_X_PRF_ENTRIES - 1) - w_x_ffs_hi_rev[`LG_X_PRF_ENTRIES-1:0];
   wire 			   w_x_two_free = (w_x_entry != w_x_entry2);
   wire [N_X_PRF_ENTRIES-1:0] 	   w_x_free_rev;
   generate
      for(genvar k = 0; k < N_X_PRF_ENTRIES; k = k + 1)
	begin : x_free_rev
	   assign w_x_free_rev[k] = r_x_prf_free[N_X_PRF_ENTRIES - 1 - k];
	end
   endgenerate
   find_lowest_set_bit#(`LG_X_PRF_ENTRIES) ffs_x_lo(.in(r_x_prf_free), .y(w_x_ffs_lo));
   find_lowest_set_bit#(`LG_X_PRF_ENTRIES) ffs_x_hi(.in(w_x_free_rev), .y(w_x_ffs_hi_rev));
   /* uisa u (the millicode predicate): a third flag rename, the same scheme */
   localparam N_U_PRF_ENTRIES = (1<<`LG_U_PRF_ENTRIES);
   logic [`LG_U_PRF_ENTRIES-1:0]   r_u_alloc_rat, n_u_alloc_rat;
   logic [`LG_U_PRF_ENTRIES-1:0]   r_u_retire_rat, n_u_retire_rat;
   logic [N_U_PRF_ENTRIES-1:0]     r_u_prf_free, n_u_prf_free;
   logic [N_U_PRF_ENTRIES-1:0]     r_retire_u_prf_free, n_retire_u_prf_free;
   wire [`LG_U_PRF_ENTRIES:0]      w_u_ffs_lo, w_u_ffs_hi_rev;
   wire [`LG_U_PRF_ENTRIES-1:0]    w_u_entry = w_u_ffs_lo[`LG_U_PRF_ENTRIES-1:0];
   wire [`LG_U_PRF_ENTRIES-1:0]    w_u_entry2 = (N_U_PRF_ENTRIES - 1) - w_u_ffs_hi_rev[`LG_U_PRF_ENTRIES-1:0];
   wire 			   w_u_two_free = (w_u_entry != w_u_entry2);
   wire [N_U_PRF_ENTRIES-1:0] 	   w_u_free_rev;
   generate
      for(genvar k = 0; k < N_U_PRF_ENTRIES; k = k + 1)
	begin : u_free_rev
	   assign w_u_free_rev[k] = r_u_prf_free[N_U_PRF_ENTRIES - 1 - k];
	end
   endgenerate
   find_lowest_set_bit#(`LG_U_PRF_ENTRIES) ffs_u_lo(.in(r_u_prf_free), .y(w_u_ffs_lo));
   find_lowest_set_bit#(`LG_U_PRF_ENTRIES) ffs_u_hi(.in(w_u_free_rev), .y(w_u_ffs_hi_rev));
   /* committed reference counts: how many committed mappings (GPR RAT entries
    * plus the flags RAT) hold each integer physical register.  Changed only at
    * retire; a register is freed when its count reaches 0.  p0 (%g0, also the
    * reset flags register) is pinned and never counted. */
   

   /* ---- FP rename domain: mirrors the integer domain (32 arch FP regs). ----
    * FR=1 / N32 model (32 full 64-bit regs, no even/odd arch pairing yet).
    * One FP dst alloc per cycle (dual-FP-dst is serialized via t_enough_next_fprfs). */
   logic [N_FP_PRF_ENTRIES-1:0]     n_fp_prf_free, r_fp_prf_free;
   logic [N_FP_PRF_ENTRIES-1:0]     n_retire_fp_prf_free, r_retire_fp_prf_free;
   logic [`LG_PRF_ENTRIES-1:0]      r_fp_alloc_rat[31:0];
   logic [`LG_PRF_ENTRIES-1:0]      n_fp_alloc_rat[31:0];
   logic [`LG_PRF_ENTRIES-1:0]      r_fp_retire_rat[31:0];
   logic [`LG_PRF_ENTRIES-1:0]      n_fp_retire_rat[31:0];
   logic [`LG_PRF_ENTRIES-1:0]      n_fp_prf_entry;
   logic [`LG_FP_PRF_ENTRIES:0]     t_fp_ffs0, t_fp_ffs1;   // bank0 (fpu) / bank1 (mem) free ptr
   logic 			   t_fp_b0_full, t_fp_b1_full;
   logic 			   w_fp_dst_is_mem;
   wire [N_FP_PRF_ENTRIES-1:0] 	   w_fp_free_b0, w_fp_free_b1;
   logic 			   t_enough_fprfs, t_enough_next_fprfs;
   logic 			   t_free_fp_reg, t_free_fp_reg_two;
   logic [`LG_PRF_ENTRIES-1:0]      t_free_fp_reg_ptr, t_free_fp_reg_two_ptr;

   /* ---- FCR rename domain (FP condition-code byte): scalar, mirrors HI/LO. ----
    * One arch FCR; a compare RMWs it (read old via fcr_src, write new via fcr_dst).
    * The FCR phys-reg ptr is carried in the uop fcr_src/fcr_dst fields and in the
    * rob pdst/old_pdst fields (truncated to LG_FCR_PRF_ENTRIES), exactly like HI/LO. */
   logic [N_FCR_ENTRIES-1:0]        n_fcr_prf_free, r_fcr_prf_free;
   logic [N_FCR_ENTRIES-1:0]        n_retire_fcr_prf_free, r_retire_fcr_prf_free;
   logic [`LG_FCR_PRF_ENTRIES-1:0]  r_fcr_alloc_rat, n_fcr_alloc_rat;
   logic [`LG_FCR_PRF_ENTRIES-1:0]  r_fcr_retire_rat, n_fcr_retire_rat;
   logic [`LG_FCR_PRF_ENTRIES-1:0]  n_fcr_prf_entry;
   logic [`LG_FCR_PRF_ENTRIES:0]    t_fcr_ffs;
   logic 			   t_enough_fcrprfs, t_enough_next_fcrprfs;
   logic 			   t_free_fcr;
   logic [`LG_FCR_PRF_ENTRIES-1:0]  t_free_fcr_ptr;

   /* FCSR (FCR31) Cause/Flags update -> exec (internal), driven at retire/fault */
   logic			   core_fcsr_we;
   logic [5:0]			   core_fcsr_cause6;
   logic [4:0]			   core_fcsr_flags5;

   logic [N_ROB_ENTRIES-1:0] 	    uq_wait, mq_wait, fp_uq_wait;
   /* DEBUG: ROB-indexed mem-op PC readback from exec (dbg_trace_index[14]=1 mode). */
   wire [31:0] 			    w_dbg_memop_pc;
   

   
   
   wire 		     t_next_head_br;   /* the second retiring slot is a branch */
   logic 		     t_alloc, t_alloc_two, t_retire, t_retire_two,
			     t_rat_copy, t_clr_rob;

   logic 		     t_possible_to_alloc;
   
   
   logic 		     t_fold_uop, t_fold_uop2;
   
   logic 		     t_clr_dq;
   logic 		     t_enough_iprfs;
   logic 		     t_enough_next_iprfs;
   

   
   
   logic 		     t_bump_rob_head;
   logic 		     t_disc_st_commit;   /* W5: a discarded store committed (ACTIVE) */
   
   logic [(`M_WIDTH-1):0]    n_restart_pc, r_restart_pc;
   logic 		     n_restart_mc, r_restart_mc;
   logic 		     n_restart_irq, r_restart_irq;   /* B5: restart_irq */
   /* B5: a STOP's uop (uop.vh m68k_stop) retired: DRAIN and RAT lead to
    * STOPPED instead of ACTIVE (no restart until the wake) */
   logic 		     n_m68k_stop_pend, r_m68k_stop_pend;
   logic [(`M_WIDTH-1):0]    n_restart_src_pc, r_restart_src_pc;
   logic 		     n_restart_src_is_indirect, r_restart_src_is_indirect;
   /* DEBUG last-restart record (see dbg_trace_data, index[14]&index[4]).  The
    * retire ring only sees restarts that are FOLLOWED by a retire; this holds
    * the last one even when the machine wedges right after it. */
   localparam RST_WHY_NONE = 3'd0;
   localparam RST_WHY_MISPREDICT = 3'd1;
   localparam RST_WHY_EXCEPTION = 3'd2;
   localparam RST_WHY_SERIALIZE = 3'd3;
   localparam RST_WHY_CACHE_FLUSH = 3'd4;
   localparam RST_WHY_RESUME = 3'd5;
   logic [2:0] 		     n_restart_why, r_restart_why;
   logic [`LG_ROB_ENTRIES-1:0] n_restart_head_ptr, r_restart_head_ptr;
   logic [31:0] 	     r_restart_cycle;
   logic [31:0] 	     r_restart_count;
   logic [31:0] 	     r_restart_retired;
   
   logic [(`M_WIDTH-1):0]    n_branch_pc, r_branch_pc;
   
   logic [(`M_WIDTH-1):0] 	n_branch_target, r_branch_target;
   
   logic 				n_branch_is_indirect, r_branch_is_indirect;
   logic 		     n_took_branch, r_took_branch;
   logic 		     n_branch_valid, r_branch_valid;
   logic 		     n_branch_fault,r_branch_fault;
   logic [`LG_BPU_TBL_SZ-1:0] n_branch_bpu_idx, r_branch_bpu_idx;
   logic [5:0] n_retire_frec, r_retire_frec;
   logic [`M_WIDTH-1:0] n_branch_npc, r_branch_npc;
   logic [5:0] n_branch_frec, r_branch_frec;
   logic n_branch_mc, r_branch_mc;
   br_type_t 		     n_branch_type, r_branch_type;
         
   logic 		     n_restart_valid,r_restart_valid;

   logic 		     n_got_break, r_got_break;
   logic 		     n_pending_break, r_pending_break;
   logic 		     n_pending_ud, r_pending_ud;
   logic 		     n_pending_bad_addr, r_pending_bad_addr;
   logic 		     n_got_ud, r_got_ud;
   logic 		     n_got_bad_addr, r_got_bad_addr;
   

   logic 		     n_l1i_flush_complete, r_l1i_flush_complete;
   logic 		     n_l1d_flush_complete, r_l1d_flush_complete;
   logic 		     n_l2_flush_complete, r_l2_flush_complete;
   logic 		     n_xflush_pend, r_xflush_pend;
   logic 		     n_xflush_done, r_xflush_done;
   logic [`PA_WIDTH-1:`LG_PG_SZ] n_xflush_ppn, r_xflush_ppn;
   logic 		     n_xflush_whole, r_xflush_whole;
   logic 		     n_xflush_drop, r_xflush_drop;
   assign ext_flush_done = r_xflush_done;
   /* the op decode injects into the flush uop, and the page the L1D walks (read at the
    * ROB head; held here until ext_flush_done) */
   wire [`M_WIDTH-1:0] w_xflush_addr = `M_WIDTH'({r_xflush_ppn, {`LG_PG_SZ{1'b0}}});   /* RAM PAs fit 32 bits */
   wire opcode_t w_xflush_op = r_xflush_whole ? XFLUSH : (r_xflush_drop ? XPG_INV : XPG_WBINV);
   
   logic [31:0] 	     r_arch_a0;

   
   
   
   complete_t t_complete_bundle_1;
   logic 		     t_complete_valid_1;
   /* 2nd completion port: FP pipe (fpu) completes here, in parallel with port 1.
    * Ports 1 and 2 always carry distinct rob_ptrs (an insn completes on exactly
    * one port), so the banked rob writes below never collide. */
   complete_t t_complete_bundle_2;
   logic 		     t_complete_valid_2;
`ifdef ENABLE_ALU1
   /* 3rd completion port (S8): ALU1 (exec.sv complete_bundle_3).  Never a
    * fault, a branch or a restart: it marks the entry complete and writes its
    * result (the checker's copy) */
   complete_t t_complete_bundle_3;
   logic 		     t_complete_valid_3;
`endif
   
   logic 		     t_any_complete;
   

   
   
   


   
   logic [`LG_PRF_ENTRIES:0] 	    t_gpr_ffs, t_gpr_ffs2;
   logic 			    t_gpr_ffs_full, t_gpr_ffs2_full;
   wire 		     w_alu_even_full, w_alu_odd_full, w_mem_even_full, w_mem_odd_full;
   wire 		     w_base_even_full, w_base_odd_full;
   logic [2:0] 		     t_gpr_pool, t_gpr_pool2;   /* {bank, parity} of the pool slot 1 / 2 pops */
   wire [`LG_PRF_ENTRIES:0]  w_ffs_alu_even, w_ffs_alu_odd, w_ffs_mem_even, w_ffs_mem_odd;
   
   logic 		     t_uq_full, t_uq_next_full;
   
   logic 		     t_uq_read;
   logic 		     n_ready_for_resume, r_ready_for_resume;
   
   
   mem_req_t t_mem_req;
   logic 		     t_mem_req_valid;

   logic 		     n_machine_clr, r_machine_clr;
   logic r_post_restart_arm;  /* arms at RAT->ACTIVE restart edge, stamps first alloc, disarms */
   logic 		     n_flush_req_l1d, r_flush_req_l1d;
   logic 		     n_flush_req_l1i, r_flush_req_l1i;
   logic 		     n_flush_line_req_l1i, r_flush_line_req_l1i;
   logic [`LG_L1I_NUM_SETS-1:0] n_flush_line_idx_l1i, r_flush_line_idx_l1i;
   logic [1:0] 		     n_flush_l1i_scope, r_flush_l1i_scope;
   
   logic 		     n_flush_cl_req, r_flush_cl_req;
   logic [(`M_WIDTH-1):0]    n_flush_cl_addr, r_flush_cl_addr;
   logic 		     n_flush_cl_inval, r_flush_cl_inval;
   logic 		     n_flush_pg_req, r_flush_pg_req;
   logic 		     n_flush_discard, r_flush_discard;
   logic 		     n_flush_to_l2, r_flush_to_l2;
   logic 		     n_flush_pg_8k, r_flush_pg_8k;
   logic 		     r_ds_done, n_ds_done;
   
   logic 		     t_can_retire_rob_head;
   logic 		     t_arch_fault;
   
   typedef enum logic [4:0] {
			     FLUSH_FOR_HALT = 'd0, //0			     
			     HALT = 'd1, //1
			     ACTIVE = 'd2 , //2
			     DRAIN = 'd3, //3
			     RAT = 'd4, //4
			     STOPPED = 'd5, // B5: after a STOP's uop retired, until an interrupt above the mask
			     ALLOC_FOR_SERIALIZE = 'd6, //6
			     HALT_WAIT_FOR_RESTART = 'd7, //11
			     WAIT_FOR_SERIALIZE_AND_RESTART = 'd8, //12
			     ARCH_FAULT = 'd9,
			     WRITE_EPC = 'd10,
			     EXCEPTION_DRAIN = 'd11,
			     /* 12, 13 unused */
			     CACHE_FLUSH = 'd14, // serializing CACHE op: nuke L1I/L1D/L2, then restart
			     DEAD = 'd15
			     } state_t;
   
   state_t r_state, n_state;
   logic 	r_pending_fault, n_pending_fault;
   logic        r_oldest_first_pending, n_oldest_first_pending;
   
   /* single-step: one architectural commit per 0->1 edge on `step` */
   logic        r_step_d, r_step_credit, n_step_credit;
   logic	r_single_step;
   wire         w_step_edge = step & ~r_step_d;

`ifdef ENABLE_DEBUG_WATCHPOINT
   // On-silicon HW breakpoint + store value+address watchpoint + fault-trap. Gated OFF
   // by default; henry binds bp_pc/bp_wp_x/fault_clear/dbg_frozen/dbg_wp_data
   // unconditionally, so when the guard is off the outputs tie to 0 (else branch) and no
   // compare logic is generated. Retiring insn matching bp_pc, or a store of bp_wp_val to
   // bp_wp_addr, latches r_bp_hit/r_wp_hit and freezes the core so GPRs/DRAM read coherent.
   // bp_pc/bp_wp_x are driver-programmable (slv_reg9-11), no re-synth.
   logic	r_bp_hit;
   /* fault_clear (ctrl bit18) doubles as bp resume: clears r_bp_hit so the core runs
    * full-speed to the NEXT bp_pc match (re-latches next hit). */
   /* bp_fault_only: freeze the pipe on a FAULT at bp_pc (the ROB head always carries the fault,
    * see t_arch_fault); else the classic retire-match.  A hot bp_pc that usually RETIRES would
    * freeze on every normal pass under retire-match -- fault-only waits for the rare crash. */
   wire		w_bp_match = bp_enable &
		(bp_fault_only
		 ? (t_arch_fault & (t_rob_head.pc[31:0] == bp_pc))
		 : ((t_retire     & (t_rob_head.pc[31:0]      == bp_pc)) |
		    (t_retire_two & (t_rob_next_head.pc[31:0] == bp_pc))));

   /* STORE value+address WATCHPOINT (rob_ptr-correlated).  The store ADDRESS (VA) rides
    * t_mem_req (with rob_ptr); the store DATA arrives later from the LSU's
    * store-data capture (t_core_store_data_ptr = its rob_ptr, lsu_sb.data).  On a store whose VA==bp_wp_addr,
    * remember its rob_ptr; when that rob_ptr's data arrives and equals bp_wp_val, FREEZE
    * -- i.e. freeze on the store that writes the CORRUPT value to the watched slot,
    * whichever instruction did it. */
   logic	r_wp_hit;
   logic	r_wp_pending;
   logic [`LG_ROB_ENTRIES-1:0] r_wp_robptr;
   logic [31:0]	r_wp_data;
   assign dbg_wp_data = r_wp_data;
   /* fault-only mode wants ONLY the fault-at-bp_pc freeze: suppress the store watchpoint too
    * (else a store matching a reset/stale bp_wp_addr spuriously freezes retirement -> boot hang). */
   /* PC+THRESHOLD store watchpoint -- the IRIX `be` small-int-in-a-pointer-field BIRTH catch
    * (2026-07-26).  The corrupt struct-field ADDRESS is nondeterministic heap, so we can't preset
    * bp_wp_addr to it; instead key on the store's PC (bp_wp_addr repurposed = producer PC, e.g.
    * 0f377124 `sw r21,0x1c(r17)`) and freeze when its DATA is SMALL (< bp_wp_val, e.g. 0x01000000)
    * -- a small int where a heap pointer belongs.  mem_req_t.pc is un-guarded for synth. */
   wire		w_wp_addr_match = bp_enable & ~bp_fault_only & t_mem_req_valid & t_mem_req.is_store &
		(t_mem_req.pc[31:0] == bp_wp_addr);
   wire		w_wp_data_here  = r_wp_pending & t_core_store_data_ptr_valid &
		(t_core_store_data_ptr == r_wp_robptr);
   /* freeze when the store DATA is a small int (below bp_wp_val threshold) = the corruption. */
   wire		w_wp_match      = w_wp_data_here & (lsu_sb.data[31:0] < bp_wp_val);


   /* this gets consumed by retirement logic */
   wire		w_step_ok   = (r_single_step | r_bp_hit | r_wp_hit) ? (t_step_edge) : 1'b1;
   assign dbg_frozen = {r_bp_hit, r_wp_hit, 1'b0};
`else
   /* debug watchpoint/fault-trap compiled out -- ports tied off, no compare logic generated */
   wire		w_step_ok   = r_single_step ? (t_step_edge) : 1'b1;
   assign dbg_frozen  = 3'd0;
   assign dbg_wp_data = 32'd0;
`endif

   logic	n_step_last, r_step_last, t_step_edge;
   always_comb
     begin
	n_step_last = r_step_last;
	t_step_edge = 1'b0;
	if(r_step_last & (step == 1'b0))
	  begin
	     n_step_last = 1'b0;
	  end
	else if((r_step_last == 1'b0) & (step == 1'b1))
	  begin
	     n_step_last = 1'b1;
	     t_step_edge = 1'b1;
	  end
     end // always_comb


   always_ff@(posedge clk)
     begin
	r_step_last <= reset ? 1'b0 : n_step_last;
	r_single_step <= reset ? 1'b0 : single_step;
`ifdef ENABLE_DEBUG_WATCHPOINT
	r_bp_hit <= reset ? 1'b0 : (fault_clear ? 1'b0 : (r_bp_hit | w_bp_match));
	r_wp_hit <= reset ? 1'b0 : (fault_clear ? 1'b0 : (r_wp_hit | w_wp_match));
	if(reset)
	  r_wp_data <= 32'd0;
	else if(w_wp_data_here)
	  r_wp_data <= lsu_sb.data[31:0];   /* exact data of the store to bp_wp_addr */
	/* single pending slot: remember the rob_ptr of a store to bp_wp_addr, cleared when
	 * its data arrives (or on fault_clear).  A newer match overwrites -- fine, since we
	 * only care about the store carrying the corrupt value bp_wp_val. */
	if(reset)
	  begin
	     r_wp_pending <= 1'b0;
	     r_wp_robptr  <= '0;
	  end
	else if(fault_clear)
	  begin
	     r_wp_pending <= 1'b0;
	  end
	else if(w_wp_addr_match)
	  begin
	     r_wp_pending <= 1'b1;
	     r_wp_robptr  <= t_mem_req.rob_ptr;
	  end
	else if(w_wp_data_here)
	  begin
	     r_wp_pending <= 1'b0;
	  end
`endif
     end


   logic [31:0] r_restart_cycles, n_restart_cycles;
   logic t_divide_ready;
   
   
   always_comb
     begin
	core_mem_req_valid = t_mem_req_valid;
	core_mem_req = t_mem_req;
	core_state = r_state;
     end // always_comb
   

   assign ready_for_resume = r_ready_for_resume;
   /* WAIT_FOR_SERIALIZE_AND_RESTART: the serializing op is alone in the ROB */
   assign head_of_rob_ptr_valid = (r_state == ACTIVE) | (r_state == WAIT_FOR_SERIALIZE_AND_RESTART);
   /* the non-speculative point (an uncached load, an atomic, a fenced or
    * cache-hit op and the exec ops that wait for the ROB head
    * -- BLK_UNCACHEABLE's release, oldest_first -- all compare against it): the
    * plain ROB head.  The head instruction's first uop cannot retire until all
    * of its uops complete (the ICQ), so no such op may be a later uop of a
    * flow (uop.vh eoi): an uncached guest access there traps instead
    * (exec.sv GFAULT_FLOW), decode puts hidden-space loads first, and a flow
    * with a cas is serialized whole.  In WAIT_FOR_SERIALIZE_AND_RESTART the
    * ROB holds exactly one instruction and nothing else -- a serialized flow
    * (allocated whole into an empty ROB by ALLOC_FOR_SERIALIZE), a lone
    * serializing op, or a flow whose last uop serializes
    * (w_rob_only_open_flow) -- so every uop in it is non-speculative
    * (rob_one_insn).  l1d.sv checks the rule (FLOW SPLIT). */
   assign head_of_rob_ptr = r_rob_head_ptr[`LG_ROB_ENTRIES-1:0];
   assign rob_one_insn = (r_state == WAIT_FOR_SERIALIZE_AND_RESTART);
				      
   assign flush_req_l1d = r_flush_req_l1d;
   assign flush_req_l1i = r_flush_req_l1i;
   assign flush_line_req_l1i = r_flush_line_req_l1i;
   assign flush_line_idx_l1i = r_flush_line_idx_l1i;
   assign flush_l1i_scope = r_flush_l1i_scope;
   assign flush_cl_req = r_flush_cl_req;
   assign flush_cl_addr = r_flush_cl_addr;
   assign flush_cl_inval = r_flush_cl_inval;
   assign flush_pg_req = r_flush_pg_req;
   assign flush_discard = r_flush_discard;
   assign flush_to_l2 = r_flush_to_l2;
   assign flush_pg_8k = r_flush_pg_8k;

   
   assign got_break = r_got_break;
   assign got_ud = r_got_ud;
   assign got_bad_addr = r_got_bad_addr;
   assign epc = r_epc;

   assign dbg_head_pc              = t_rob_head.pc[31:0];
   /* why is the head stuck? read-only debug packing of existing head signals.
    * [0] rob_empty (stall is upstream/fetch, not the head)
    * [1] head_complete (head done but not retiring => retire-gate blocked)
    * [2] can_retire   [3] faulted
    * [5:4] unused (were the delay-slot flags)
    * [6] next_head_complete  [7] decode-queue empty
    * CPI breakdown (top.cc cpi_*): [8] the head is millicode, [13:9] r_state,
    * [14] the head is a memory op, [15] B0's serialized re-run (r_gflow_ser),
    * the head instruction (ICQ): [16] not closed (its last uop not allocated),
    * [17] an incomplete memory op, [18] an incomplete non-memory op, [19] a
    * store waiting for its data */
   assign dbg_head_status = { 12'd0,
			      |(w_icq_h_in & w_icq_sdw),
			      |(w_icq_h_in & ~w_icq_done & ~w_icq_sdw & ~w_icq_mem),
			      |(w_icq_h_in & ~w_icq_done & ~w_icq_sdw & w_icq_mem),
			      !w_icq_h_closed,
			      r_gflow_ser,
			      r_rob_is_mem[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]],
			      5'(r_state),
			      t_rob_head.mc,
			      t_dq_empty,
			      w_rob_next_head_complete,
			      2'b00,
			      t_rob_head.faulted,
			      t_can_retire_rob_head,
			      w_rob_head_complete,
			      w_rob_empty };
`ifdef ENABLE_CYCLE_ACCOUNTING
   assign dbg_head_fetch_cycle     = t_rob_head.fetch_cycle[31:0];
   assign dbg_head_alloc_cycle     = t_rob_head.alloc_cycle[31:0];
`else
   assign dbg_head_fetch_cycle     = 'd0;
   assign dbg_head_alloc_cycle     = 'd0;
`endif
   assign dbg_serialize_cycle      = r_serialize_cycle;
   assign dbg_cycle                = r_cycle[31:0];
   assign dbg_oldest_first_pending = r_oldest_first_pending;
`ifdef GHOST_DEBUG
   always_ff@(negedge clk)
     begin
	if(t_retire & t_rob_head.faulted & (r_state == ACTIVE))
	  $display("[flt-retire] cyc=%d pc=%x head=%d", r_cycle, t_rob_head.pc, r_rob_head_ptr);
	if((r_state == DRAIN) | (r_state == RAT))
	  $display("[st] cyc=%d st=%d head=%d hv=%b ds=%b ret=%b hpc=%x", r_cycle, r_state, r_rob_head_ptr, head_of_rob_ptr_valid, r_ds_done, t_retire, t_rob_head.pc);
     end
`endif
`ifdef VERILATOR
   /* instruction boundaries (uop.vh eoi, the ICQ): a restart lands only
    * between instructions.  A fault on any uop of an instruction is handled
    * whole by the ICQ (nothing of the instruction retires; the trap is taken at
    * its pc), but two kinds of restart cannot be: a mispredict and a
    * serialization both retire the uop that restarts, so on a uop that is not
    * its instruction's last they would commit part of it.  decode never makes
    * one (a flow's earlier uops are never branches nor serializing; a cracked
    * instruction's BTB false hit serializes its LAST uop, decode_uisa.sv), and
    * this holds it to that.  So must the ops that cannot wait for their own
    * instruction's later uops: oldest_first (it blocks allocation behind it)
    * on any uop of a flow, and a load after a store in one flow (the load would
    * wait in the LSU for a store that cannot drain before the flow commits).
    * And no flow is longer than `FLOW_MAX uops (machine.vh): commit only looks
    * that far past the ROB head (the ICQ window). */
   /* checker state, from allocation: the youngest allocated uop has eoi clear
    * (its instruction is still open), that instruction's pc, how many of its
    * uops are allocated, and whether one of them is a store (FLOW ORDER) */
   logic 		r_alloc_open, r_alloc_flow_st;
   logic [`M_WIDTH-1:0] r_alloc_pc;
   logic [7:0] 		r_alloc_n;
   wire [7:0] 		w_alloc_n0 = (r_alloc_open ? r_alloc_n : 8'd0) + 8'd1;
   wire [7:0] 		w_alloc_n1 = !t_uop.eoi ? (w_alloc_n0 + 8'd1) : 8'd1;
   // FLOW LENGTH (below); the ICQ window check stands down on it, so the cause
   // is reported, not its same-cycle effect, whatever the simulator's order
   wire 		w_flow_len_err = (t_alloc && (w_alloc_n0 > `FLOW_MAX)) || (t_alloc_two && (w_alloc_n1 > `FLOW_MAX));
   /* and its stores (FLOW STORES, S5): the LSU holds a plain store in a slot
    * until it retires and is written, and an instruction retires whole, so
    * one with more stores than the LSU's MEM_SCHED_ENTRIES slots never
    * retires.  The 68k front end cuts a long flow to fit (fe68k_scope.hh
    * FE68K_FLOW_STORES); this stops on one that does not */
   logic [7:0] 		r_alloc_nst;
   wire [7:0] 		w_alloc_nst0 = (r_alloc_open ? r_alloc_nst : 8'd0) + {7'd0, t_uop.is_mem & t_uop.is_store};
   wire [7:0] 		w_alloc_nst1 = (!t_uop.eoi ? w_alloc_nst0 : 8'd0) + {7'd0, t_uop2.is_mem & t_uop2.is_store};
   always_ff@(posedge clk)
     begin
	if(reset || t_clr_rob)
	  begin
	     /* recovery empties the ROB and the decode queue */
	     r_alloc_open <= 1'b0;
	     r_alloc_flow_st <= 1'b0;
	     r_alloc_n <= 'd0;
	     r_alloc_nst <= 'd0;
	  end
	else if(t_alloc)
	  begin
	     r_alloc_nst <= t_alloc_two ? (!t_uop2.eoi ? w_alloc_nst1 : 8'd0) :
			    (!t_uop.eoi ? w_alloc_nst0 : 8'd0);
	     r_alloc_open <= t_alloc_two ? !t_uop2.eoi : !t_uop.eoi;
	     r_alloc_pc <= t_alloc_two ? t_uop2.pc : t_uop.pc;
	     r_alloc_n <= t_alloc_two ? (!t_uop2.eoi ? w_alloc_n1 : 8'd0) :
			  (!t_uop.eoi ? w_alloc_n0 : 8'd0);
	     r_alloc_flow_st <= (t_alloc_two ? !t_uop2.eoi : !t_uop.eoi) &
				((t_alloc_two & t_uop.eoi) ?
				 (t_uop2.is_mem & t_uop2.is_store) :
				 ((r_alloc_open & r_alloc_flow_st) |
				  (t_uop.is_mem & t_uop.is_store) |
				  (t_alloc_two & t_uop2.is_mem & t_uop2.is_store)));
	  end
     end
   always_ff@(negedge clk)
     begin
	if(!reset && w_flow_len_err)
	  begin
	     $display("FLOW LENGTH: the instruction at pc %x has more than FLOW_MAX = %0d uops, cycle %0d",
		      t_uop.pc, `FLOW_MAX, r_cycle);
	     $stop;
	  end
	if(!reset && ((t_alloc && (w_alloc_nst0 > `MEM_SCHED_ENTRIES)) || (t_alloc_two && (w_alloc_nst1 > `MEM_SCHED_ENTRIES))))
	  begin
	     $display("FLOW STORES: the instruction at pc %x has more than MEM_SCHED_ENTRIES = %0d stores, cycle %0d",
		      t_uop.pc, `MEM_SCHED_ENTRIES, r_cycle);
	     $stop;
	  end
	if(!reset && t_retire && t_rob_head.faulted && !t_rob_head.eoi)
	  begin
	     $display("FLOW SPLIT: a non-final uop at pc %x restarts (mispredict), cycle %0d", t_rob_head.pc, r_cycle);
	     $stop;
	  end
	/* (a flow's FIRST uop may carry serializing_op: it marks a serialized
	 * flow, allocated whole by ALLOC_FOR_SERIALIZE, and restarts nothing) */
	if(!reset && t_alloc && !t_uop.eoi && ((t_uop.serializing_op & r_alloc_open) | t_uop.is_br))
	  begin
	     $display("FLOW SPLIT: a non-final uop at pc %x serializes or branches, cycle %0d", t_uop.pc, r_cycle);
	     $stop;
	  end
	/* a serialized flow is allocated alone, whole, into an empty ROB */
	if(!reset && t_alloc && (r_state != ALLOC_FOR_SERIALIZE) && !t_uop.eoi && t_uop.serializing_op)
	  begin
	     $display("FLOW SPLIT: a serialized flow at pc %x is allocated outside ALLOC_FOR_SERIALIZE, cycle %0d", t_uop.pc, r_cycle);
	     $stop;
	  end
	if(!reset && (r_state == ALLOC_FOR_SERIALIZE) && t_alloc && !t_uop.eoi && t_uop.serializing_op && !t_rob_empty)
	  begin
	     $display("FLOW SPLIT: a serialized flow at pc %x is allocated behind older uops, cycle %0d", t_uop.pc, r_cycle);
	     $stop;
	  end
	/* an interrupt or an injected ext_flush op replaces a whole instruction at
	 * decode, so it is an instruction of its own: never inside a flow, and a
	 * flow's uops all carry its pc (the ICQ takes the macro pc -- the trap
	 * pc -- from whichever of them is at the ROB head) */
	if(!reset && t_alloc && r_alloc_open &&
	   ((t_uop.pc != r_alloc_pc) | (t_uop.op == IRQ) | is_xflush(t_uop.op)))
	  begin
	     $display("FLOW SPLIT: pc %x op %0d continues the instruction at pc %x, cycle %0d",
		      t_uop.pc, t_uop.op, r_alloc_pc, r_cycle);
	     $stop;
	  end
	if(!reset && t_alloc_two && !t_uop.eoi &&
	   ((t_uop2.pc != t_uop.pc) | (t_uop2.op == IRQ) | is_xflush(t_uop2.op)))
	  begin
	     $display("FLOW SPLIT: pc %x op %0d continues the instruction at pc %x, cycle %0d",
		      t_uop2.pc, t_uop2.op, t_uop.pc, r_cycle);
	     $stop;
	  end
	/* (a note, not an error: the tests look for it) */
	if(!reset && (r_state == ACTIVE) && (n_state == ALLOC_FOR_SERIALIZE) && !t_rob_empty)
	  begin
	     $display("[ICQ] pc %x: an instruction's last uop serializes behind its earlier uops, cycle %0d",
		      t_uop.pc, r_cycle);
	  end
	if(!reset && t_alloc && t_uop.oldest_first && (!t_uop.eoi | r_alloc_open))
	  begin
	     $display("FLOW SPLIT: an oldest_first uop in a flow at pc %x, cycle %0d", t_uop.pc, r_cycle);
	     $stop;
	  end
	if(!reset && ((t_alloc && r_alloc_open && r_alloc_flow_st && t_uop.is_mem && !t_uop.is_store) ||
		      (t_alloc_two && !t_uop.eoi && ((r_alloc_open & r_alloc_flow_st) | (t_uop.is_mem & t_uop.is_store)) &&
		       t_uop2.is_mem && !t_uop2.is_store)))
	  begin
	     $display("FLOW ORDER: a load after a store in one instruction at pc %x, cycle %0d", t_uop.pc, r_cycle);
	     $stop;
	  end
     end
`endif


   /* NULL-TARGET FREEZE.  A jump to VA 0 is architecturally legal but is
    * essentially never correct: the 2026-08-24 Linux oops was exactly that -- a
    * JALR that RETIRED with target 0 (epc=0, BadVA=0, ra=__split_vma+0x1a0).
    * Detecting it HERE instead of waiting for the kernel oops is what makes the
    * retire ring usable: the oops does not halt the machine, so the 256-entry
    * ring wraps in microseconds and the evidence is gone.  Freezing on the
    * event keeps the offending JALR and everything before it resident.
    *
    * Catches BOTH zero and BTB_POISON_PC, and the two mean different things:
    * poison => a COLD/INVALID BTB entry reached retire (the predictor made it);
    * zero   => a genuine NULL pointer in the program.  Without the poison split
    * these are indistinguishable, which is why the 2026-08-24 dump could not
    * say whether the predictor or the data was at fault.
    *
    * r_trace_frozen is a flop, so the triggering retire record is still written
    * this cycle and only later writes are suppressed.  Sticky until reset. */
   /* MUST check BOTH retire slots: the machine retires two per cycle, and an
    * indirect that commits in the SECOND slot (t_retire_two / t_rob_next_head)
    * would otherwise never be seen -- a detector that is structurally unable to
    * report the event it exists for. */
   /* COMMIT = either head-advance path (`if(t_retire || t_bump_rob_head)`, the
    * ROB free logic).  A MISPREDICTED branch asserts BOTH (measured: retire=1
    * bump=1 at the jalr commit), so t_retire alone was in fact sufficient for
    * the is_indirect triggers -- verified by directed test, and NOT the reason
    * the ring failed to freeze on 2026-08-27.  What t_retire cannot see is an
    * ARCH-FAULT commit: t_retire = t_rob_head_complete & !t_arch_fault, so a
    * faulting entry commits via t_bump_rob_head with t_retire LOW.  That is
    * what w_null_pc_head below needs, and it also puts the fault records --
    * the crash evidence -- into the ring instead of dropping them. */
   wire 	      w_head_commit = t_retire | t_bump_rob_head;
   wire 	      w_null_tgt_head = w_head_commit & t_rob_head.is_indirect & !(t_rob_head.mc & !t_rob_head.insn_end) &
				        ((t_rob_head.target_pc == 'd0) |
					 (t_rob_head.target_pc == `BTB_POISON_PC));
   wire 	      w_null_tgt_two  = t_retire_two & t_rob_next_head.is_indirect & !(t_rob_next_head.mc & !t_rob_next_head.insn_end) &
				        ((t_rob_next_head.target_pc == 'd0) |
					 (t_rob_next_head.target_pc == `BTB_POISON_PC));
   /* THE CRASH ITSELF, not one way of causing it.  On 2026-08-27 the board
    * took the __split_vma oops (epc=0, cause 2) and the ring did NOT freeze,
    * with the ring provably live -- so the transfer to 0 was NOT a committed
    * indirect with target 0.  The is_indirect triggers above are structurally
    * blind to an ERET into a corrupted EPC, or to any bad restart_pc.  An entry
    * FETCHED from 0 reaching commit catches all of them: the faulting entry
    * carries pc==0 and commits via t_bump_rob_head (t_retire is LOW on an arch
    * fault), which is why this needs w_head_commit and not t_retire. */
   /* (not a millicode uop: the millicode ROM is at 0, uop.vh mc) */
   wire 	      w_null_pc_head = w_head_commit & (t_rob_head.pc == 'd0) & !t_rob_head.mc;
   /* WILD RESTART -- the trigger that cannot be blind to the route taken.
    * Fires on ANY restart into the null page, which covers every way the core
    * can architecturally arrive at pc 0: a mispredicted branch resolving to 0
    * (target_pc) and an ERET into a corrupted EPC (resume_pc).  The
    * is_indirect triggers above see only the first of those, which is why they
    * stayed silent through the 2026-08-27 oops.  This is the silicon twin of
    * the sim-only `if(n_epc < 'd1000) $stop()` in the arch-fault path: the null
    * page is never mapped, so a restart into it is always a bug.  Reading
    * n_restart_* here is safe -- w_null_target is consumed only by always_ff
    * (a comb read would form a t_bump_rob_head/t_retire UNOPTFLAT loop). */
   wire 	      w_wild_restart = n_restart_valid & !n_restart_mc &
				       (n_restart_pc[(`M_WIDTH-1):12] == 'd0);
   wire 	      w_null_target = w_null_tgt_head | w_null_tgt_two |
				      w_null_pc_head | w_wild_restart;

   /* The retire ring is a flight recorder: it NEVER back-pressures retirement.
    * (debug-infra defined this alongside its own ring; the merged tree uses the
    * r_rtrace ring, whose readback encoding is the one rtdump.cc decodes.) */
   wire        w_rt_stall = 1'b0;

`ifdef ENABLE_PC_TRACE
   /* ---- retire trace ring (rich) ---------------------------------------------
    * Every field below is ALREADY unconditional in rob_entry_t, so logging costs
    * ring storage only -- no new pipeline state.  Deliberately over-collects:
    * a reproduction costs ~2.5 h, so a missing field is far more expensive than
    * an unused one.
    *
    * 256 entries x 4 words (~1 BRAM36).  Readback reuses the existing debug port:
    *   dbg_trace_index[7:0] = entry, [9:8] = word
    *   w0 = pc[31:0]         w1 = target_pc[31:0]   (RESOLVED target for branches)
    *   w2 = data[31:0]       (core_mem_rsp.data for a load == the LOADED VALUE)
    *   w3 = {flags, ldst[4:0], opcode[7:0]}
    * take_br is the resolved branch direction -- it answers directly whether the
    * guard beqz was taken, which no register dump can show.
    *
    * Frozen on a retired indirect whose target is 0 or BTB_POISON_PC. */
   /* TWO BANKS, not one array with two write ports: the machine retires two per
    * cycle, and a single array written twice in a cycle will not infer as BRAM
    * (it degrades to LUTRAM, far too costly at 256x128).  Bank E holds the head
    * slot, bank O the second retire slot, both written in the same cycle and
    * sharing one pair index.  Readback keeps the LINEAR order the driver already
    * expects: entry[0] = E[0], entry[1] = O[0], entry[2] = E[1] ...  so
    * dbg_trace_index[0] selects the bank and [7:1] the row, and the driver needs
    * no change.  WHY this matters: logging only the head hid every second
    * instruction -- both 2026-08-29 captures were missing the nop between the
    * faulting load and the branch, so the retire stream was half blind. */
   localparam LG_RT_BANK = `LG_RTRACE_ENTRIES - 1;   /* per-bank depth, log2 */
   logic [215:0]       r_rtrace_e [(1<<LG_RT_BANK)-1:0];
   logic [215:0]       r_rtrace_o [(1<<LG_RT_BANK)-1:0];
   logic [LG_RT_BANK-1:0] r_rtrace_ptr;
   logic 	       r_rtrace_frozen;
   logic [215:0]       r_rtrace_row_e, r_rtrace_row_o;

   /* Cycles since the previous committed head, saturating.  Logged with every
    * record so a long push-out (mispredict recovery, miss, replay) is visible in
    * the trace itself; the value stored with a record is the gap that PRECEDED
    * it.  The record is 144b, not 128b, because each bank is 2 RAMB36 in 512x72
    * SDP mode -- 144b is already paid for, so these bits cost no extra BRAM. */
   localparam RT_GAP_W = 8;
   logic [RT_GAP_W-1:0] r_rt_gap, n_rt_gap;
   always_comb
     begin
	n_rt_gap = w_head_commit ? 'd0 :
		   (r_rt_gap == {RT_GAP_W{1'b1}}) ? r_rt_gap : (r_rt_gap + 'd1);
     end // always_comb
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_rt_gap <= 'd0;
	  end
	else
	  begin
	     r_rt_gap <= n_rt_gap;
	  end
     end // always_ff

   /* ---- TIP-style stall ATTRIBUTION (3 bits, free) ----------------------
    * r_rt_gap already gives the CYCLES chargeable to each instruction (the
    * head-stall that preceded its retirement), so sum(gap)/insns reconciles to
    * CPI.  What it lacks is the REASON, which is what turns a gap histogram
    * into a time-proportional profile.  This adds the reason in the 3 bits that
    * were already sitting as `3'd0` padding at the top of the record -- so the
    * record stays 216b and the BRAM footprint does not change.
    *
    * Deliberately encodes only what CANNOT be recovered offline: the record
    * already carries opcode/is_store/is_br/faulted, so mem-vs-muldiv-vs-alu is
    * derived in post-processing by joining EXEC against opcode.  These codes
    * cover WHY retirement was blocked, which is invisible after the fact.
    *
    * Latched on the FIRST stalled cycle of a gap (r_rt_gap==0 and not
    * committing) and held, so the gap is attributed to what STARTED it rather
    * than to whatever happened to be true when it finally drained. */
   localparam [2:0] RT_ST_NONE  = 3'd0;  /* retired with no stall */
   localparam [2:0] RT_ST_FLUSH = 3'd1;  /* machine not ACTIVE: mispredict recovery/drain/restart */
   localparam [2:0] RT_ST_EMPTY = 3'd2;  /* ROB empty: FRONT-END starved (fetch/icache/TLB) */
   localparam [2:0] RT_ST_BP    = 3'd3;  /* retire back-pressure (single-step) */
   localparam [2:0] RT_ST_EXEC  = 3'd4;  /* head present, NOT complete: join w/ opcode offline */
   /* 5, 6 unused (were the delay-slot stalls) */
   localparam [2:0] RT_ST_OTHER = 3'd7;  /* head complete but retire still gated */
   logic [2:0] r_rt_stall, n_rt_stall;
   wire [2:0]  w_rt_stall_cls = (r_state != ACTIVE)                     ? RT_ST_FLUSH :
			        t_rob_empty                             ? RT_ST_EMPTY :
			        w_rt_stall                              ? RT_ST_BP    :
			        (~t_rob_head_complete)                  ? RT_ST_EXEC  :
			                                                  RT_ST_OTHER;
   always_comb
     begin
	n_rt_stall = w_head_commit   ? RT_ST_NONE :
		     (r_rt_gap == 'd0) ? w_rt_stall_cls :   /* first stalled cycle: latch */
		                        r_rt_stall;         /* hold for the rest of the gap */
     end // always_comb
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_rt_stall <= RT_ST_NONE;
	  end
	else
	  begin
	     r_rt_stall <= n_rt_stall;
	  end
     end // always_ff

   wire [31:0] 	       w_rt_flags = {25'd0,
				     t_rob_head.is_store,
				     t_rob_head.valid_dst,
				     t_rob_head.take_br,
				     t_rob_head.is_br,
				     t_rob_head.is_indirect,
				     1'b0,   /* unused (was in_delay_slot) */
				     t_rob_head.faulted};

   wire [31:0] 	       w_rt_flags2 = {25'd0,
				      t_rob_next_head.is_store,
				      t_rob_next_head.valid_dst,
				      t_rob_next_head.take_br,
				      t_rob_next_head.is_br,
				      t_rob_next_head.is_indirect,
				      1'b0,   /* unused (was in_delay_slot) */
				      t_rob_next_head.faulted};

   wire [215:0]        w_rt_rec_head = { r_rt_stall,
					 t_rob_head.hi_nzB,
					 t_rob_head.hi_nzA,
					 r_rob_head_ptr[`LG_ROB_ENTRIES-1:0],
					 t_rob_head.wr_echo,
					 t_rob_head.srcB_val,
					 t_rob_head.fwd_selB,
					 t_rob_head.post_restart,
					 2'b00,   /* unused (were the delay-slot flags) */
					 t_rob_head.is_ret,
					 t_rob_head.fwd_sel,   /* {fwd_int,fwd_mem} operand-mux select at execute */
					 t_rob_head.srcA_arch[4:0],
					 t_rob_head.srcA_ptr,
					 t_rob_head.pdst,
					 t_rob_head.exec_cycle,
					 r_rt_gap,
					 {{(11-`LG_BPU_TBL_SZ){1'b0}}, t_rob_head.bpu_idx},   /* was pht_idx[10:0]; same 11b slot */
					 t_rob_head.br_pred,
					 w_rt_flags[6:0],
					 t_rob_head.ldst[4:0],
					 t_rob_head.opcode,
					 t_rob_head.data[31:0],
					 t_rob_head.target_pc[31:0],
					 t_rob_head.pc[31:0] };

   wire [215:0]        w_rt_rec_two  = { r_rt_stall,
					 t_rob_next_head.hi_nzB,
					 t_rob_next_head.hi_nzA,
					 r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0],
					 t_rob_next_head.wr_echo,
					 t_rob_next_head.srcB_val,
					 t_rob_next_head.fwd_selB,
					 t_rob_next_head.post_restart,
					 2'b00,   /* unused (were the delay-slot flags) */
					 t_rob_next_head.is_ret,
					 t_rob_next_head.fwd_sel,   /* {fwd_int,fwd_mem} operand-mux select at execute */
					 t_rob_next_head.srcA_arch[4:0],
					 t_rob_next_head.srcA_ptr,
					 t_rob_next_head.pdst,
					 t_rob_next_head.exec_cycle,
					 r_rt_gap,
					 {{(11-`LG_BPU_TBL_SZ){1'b0}}, t_rob_next_head.bpu_idx},   /* was pht_idx[10:0]; same 11b slot */
					 t_rob_next_head.br_pred,
					 w_rt_flags2[6:0],
					 t_rob_next_head.ldst[4:0],
					 t_rob_next_head.opcode,
					 t_rob_next_head.data[31:0],
					 t_rob_next_head.target_pc[31:0],
					 t_rob_next_head.pc[31:0] };

   /* Filler for a cycle that retired ONE instruction: all-ones is impossible for
    * a real record (opcode ff is not a valid uop), so the dump shows ffffffff and
    * op=ff and an odd slot is never mistaken for a retired instruction. */
   wire [215:0]        w_rt_rec_none = {216{1'b1}};

   /* ---- ONE-SHOT capture mode (rt_oneshot, ctrl bit22) -------------------
    * Default is a continuously-wrapping ring that freezes on w_null_target,
    * i.e. "the last 1024 commits BEFORE a trigger".  Right for fault capture,
    * wrong for profiling: the window is only ~82us at CPI 8, it always ENDS at
    * the trigger, and a coherent dump requires HALTING the core because a live
    * ring reads torn (three reads of one index return three different values).
    *
    * One-shot: a rising edge on rt_oneshot rewinds the ring and arms it; it
    * records the next 1024 commits then freezes ITSELF.  The dump is then
    * coherent WITH THE CORE STILL RUNNING -- so the soak is never interrupted
    * and many independent windows can be sampled over time, which is what a
    * time-proportional profile needs.  Costs two flops and a comparator. */
   logic 	       r_rt_os_d, r_rt_os_arm;
   wire 	       w_rt_os_edge = rt_oneshot & ~r_rt_os_d;
   wire 	       w_rt_full    = (r_rtrace_ptr == {LG_RT_BANK{1'b1}});

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_rtrace_ptr <= 'd0;
	     r_rtrace_frozen <= 1'b0;
	     r_rt_os_d <= 1'b0;
	     r_rt_os_arm <= 1'b0;
	  end
	else
	  begin
	     r_rt_os_d <= rt_oneshot;
	     if(w_rt_os_edge)
	       begin
		  /* rewind + arm: the window STARTS here instead of ending at a trigger */
		  r_rtrace_ptr <= 'd0;
		  r_rtrace_frozen <= 1'b0;
		  r_rt_os_arm <= 1'b1;
	       end
	     else
	       begin
		  /* fault_clear (ctrl bit18) releases the freeze and puts the ring
		   * back into continuous wrapping mode.  Previously r_rtrace_frozen
		   * cleared ONLY on reset or another one-shot edge, so a one-shot
		   * profiling capture left FAULT capture blind for the rest of the
		   * run and the only way back was a PL reprogram -- which restarts
		   * the soak and destroys the very window being profiled.  Also
		   * cancels a one-shot still in flight.  w_null_target is evaluated
		   * AFTER this, so a trigger firing in the same cycle as the clear
		   * still freezes and the capture is not lost. */
		  if(fault_clear)
		    begin
		       r_rtrace_frozen <= 1'b0;
		       r_rt_os_arm <= 1'b0;
		    end
		  if(w_null_target)
		    begin
		       r_rtrace_frozen <= 1'b1;
		    end
		  if(w_head_commit & !r_rtrace_frozen)
		    begin
		       r_rtrace_e[r_rtrace_ptr] <= w_rt_rec_head;
		       r_rtrace_o[r_rtrace_ptr] <= t_retire_two ? w_rt_rec_two : w_rt_rec_none;
		       r_rtrace_ptr <= r_rtrace_ptr + 'd1;
		       if(r_rt_os_arm & w_rt_full)
			 begin
			    r_rtrace_frozen <= 1'b1;   /* buffer full: self-freeze */
			    r_rt_os_arm <= 1'b0;
			 end
		    end
	       end
	  end
	r_rtrace_row_e <= r_rtrace_e[dbg_trace_index[LG_RT_BANK:1]];
	r_rtrace_row_o <= r_rtrace_o[dbg_trace_index[LG_RT_BANK:1]];
     end // always_ff

   /* linear next-write slot = pair index * 2, so the driver's 0..255 walk is unchanged */
   wire [215:0]        w_rtrace_row = r_rtrace_sel ? r_rtrace_row_o : r_rtrace_row_e;
   logic 	       r_rtrace_sel;
   always_ff@(posedge clk)
     begin
	r_rtrace_sel <= dbg_trace_index[0];
     end
   /* Keep the frozen flag at bit 15 regardless of ring depth so the host decode
    * (frozen=(s>>15)&1, wptr=s&0x7fff) is independent of LG_RTRACE_ENTRIES. */
   assign dbg_trace_wptr = {r_rtrace_frozen, {(14-LG_RT_BANK){1'b0}}, r_rtrace_ptr, 1'b0};
   /* 216b record = 7 words.  Word select is {index[18], index[16:15]} so index[17]
    * stays free for the GHR readback in core_l1d_l1i (w_hist_sel = index[17:15]>=4). */
   wire [2:0] w_rt_word = {dbg_trace_index[18], dbg_trace_index[16:15]};
   /* DEBUG: index[14]=1 snarfs the ROB-indexed mem-op PC shadow (rob slot in
    * index[3:0]) instead of a ring word.  index[14] is unused by ring reads (row
    * = index[10:1] at LG_RTRACE_ENTRIES<=11, word = index[18]/[16:15]), and with
    * index[17:15]<4 and index[19]=0 the outer core_l1d_l1i mux passes it through. */
   /* DEBUG: index[14]&index[4] snarfs the last-restart record, word = index[2:0].
    * word0's 0x5A top byte is the live-probe discriminator. */
   wire w_rst_sel = dbg_trace_index[14] & dbg_trace_index[4];
   wire [31:0] w_rst_word0 = {8'h5A, 8'd0, {(8-`LG_ROB_ENTRIES){1'b0}}, r_restart_head_ptr, 5'd0, r_restart_why};
   wire [31:0] w_rst_word = (dbg_trace_index[2:0] == 3'd0) ? w_rst_word0 :
			    (dbg_trace_index[2:0] == 3'd1) ? r_restart_pc[31:0] :
			    (dbg_trace_index[2:0] == 3'd2) ? r_restart_src_pc[31:0] :
			    (dbg_trace_index[2:0] == 3'd3) ? r_restart_cycle :
			    (dbg_trace_index[2:0] == 3'd4) ? r_restart_count :
			    r_restart_retired;
   assign dbg_trace_data = w_rst_sel ? w_rst_word :
			   dbg_trace_index[14] ? w_dbg_memop_pc :
			   (w_rt_word == 3'd4) ? w_rtrace_row[159:128] :
			   (w_rt_word == 3'd5) ? w_rtrace_row[191:160] :
			   (w_rt_word == 3'd6) ? {8'd0, w_rtrace_row[215:192]} :
			   (w_rt_word == 3'd7) ? 32'd0 :
			   (dbg_trace_index[16:15] == 2'd0) ? w_rtrace_row[31:0]   :
			   (dbg_trace_index[16:15] == 2'd1) ? w_rtrace_row[63:32]  :
			   (dbg_trace_index[16:15] == 2'd2) ? w_rtrace_row[95:64]  :
			                                      w_rtrace_row[127:96];
`elsif ENABLE_TRACE_BUFFER
   // ---- trace buffer: log head + next_head {pc,counters,flags} on retire OR arch-fault (incl. II) ----
   // row = 12 words = 2 records; record = {pc, fetch_cycle, alloc_cycle, complete_cycle, retire_cycle, {valid,faulted,cause}}
   // NOTE: verilator-only (see machine.vh) -- the 256x384b RAM dominates FPGA build time.
   logic [11:0][31:0] r_trace_ram [255:0];
   logic [7:0] 	      r_trace_wptr;
   logic [11:0][31:0] r_trace_row;
   logic 	      r_trace_frozen;
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_trace_frozen <= 1'b0;
	  end
	else if(w_null_target)
	  begin
	     r_trace_frozen <= 1'b1;
	  end
     end // always_ff

   wire 	      w_trace_we   = (t_retire | (t_arch_fault & (r_state == ARCH_FAULT))) & (r_state != DEAD) & !r_trace_frozen;

`ifdef VERILATOR
   /* make the event loud in sim too -- on silicon it shows up by itself as
    * epc/BadVA = deadcafc in the oops, but a sim run would otherwise only
    * reveal it via the frozen-ring bit, which nobody thinks to read. */
   always_ff@(posedge clk)
     begin
	/* only the FIRST event -- w_null_target can be driven by sticky sources, so an unqualified print emits every cycle
	 * for the rest of the run (8.9GB of log in two minutes of a Linux boot). */
	if(w_null_target & (~r_trace_frozen))
	  begin
	     if(w_wild_restart)
	       begin
		  $display("[WILD-RESTART] cyc=%d restart_pc=%x (head pc=%x op=%d)",
			   r_cycle, n_restart_pc, t_rob_head.pc, t_rob_head.opcode);
	       end
	     if(w_null_pc_head)
	       begin
		  $display("[NULL-PC] cyc=%d commit of an entry FETCHED from 0 (faulted=%b)",
			   r_cycle, t_rob_head.faulted);
	       end
	     $display("[NULL-TARGET] cyc=%d slot=%s pc=%x target=%x src=%s",
		      r_cycle, w_null_tgt_head ? "head" : "two",
		      w_null_tgt_head ? t_rob_head.pc : t_rob_next_head.pc,
		      w_null_tgt_head ? t_rob_head.target_pc : t_rob_next_head.target_pc,
		      ((w_null_tgt_head ? t_rob_head.target_pc : t_rob_next_head.target_pc)
		       == `BTB_POISON_PC) ? "COLD-BTB-POISON" : "REAL-NULL");
	  end
     end // always_ff
`endif
   wire [31:0] 	      w_head_flags = {25'd0, (t_retire | t_arch_fault), t_arch_fault, 5'd0};
   wire [31:0] 	      w_next_flags = {25'd0, t_retire_two, 1'b0, 5'd0};
   always_ff@(posedge clk)
     begin
	if(reset) r_trace_wptr <= 8'd0;
	else if(w_trace_we)
	  begin
	     r_trace_ram[r_trace_wptr] <=
		{ w_next_flags, r_cycle[31:0], t_rob_next_head.complete_cycle[31:0], t_rob_next_head.alloc_cycle[31:0], t_rob_next_head.fetch_cycle[31:0], t_rob_next_head.pc[31:0],
		  w_head_flags, r_cycle[31:0], t_rob_head.complete_cycle[31:0],      t_rob_head.alloc_cycle[31:0],      t_rob_head.fetch_cycle[31:0],      t_rob_head.pc[31:0] };
	     r_trace_wptr <= r_trace_wptr + 8'd1;
	  end
	r_trace_row <= r_trace_ram[dbg_trace_index[11:4]];
     end
   /* MSB of the wptr readback = "ring is frozen on a null-target event", so the
    * host can tell a captured trace from a live wrapping one with no new reg. */
   assign dbg_trace_wptr = {7'd0, r_trace_frozen, r_trace_wptr};   /* port widened to 16b for the 32K PC-trace ring */
   assign dbg_trace_data = r_trace_row[dbg_trace_index[3:0]];
`elsif STALL_SNAP
   /* debug: stall snapshot on the otherwise-unused trace port (index[4:0] = word).
    * The machine is wedged when this is read, so live values are the snapshot. */
   logic [31:0] r_snap_since_retire;
   logic [31:0] r_snap_word;
   always_ff@(posedge clk)
     begin
	r_snap_since_retire <= (reset || t_retire) ? 32'd0 : (r_snap_since_retire + 32'd1);
	r_snap_word <= (dbg_trace_index[4:0] == 5'd0) ? {16'h5AA5, 2'd0, r_state, t_rob_head_complete, t_rob_head.faulted, t_rob_empty, 6'd0} :
		       (dbg_trace_index[4:0] == 5'd1) ? t_rob_head.pc[31:0] :
		       (dbg_trace_index[4:0] == 5'd2) ? {1'b0, t_rob_head.srcA_ptr, 1'b0, t_rob_head.pdst, 1'b0, t_rob_head.old_pdst, {(8-`LG_ROB_ENTRIES-1){1'b0}}, r_rob_head_ptr} :
		       (dbg_trace_index[4:0] == 5'd3) ? {{(32-N_ROB_ENTRIES){1'b0}}, r_rob_inflight} :
		       (dbg_trace_index[4:0] == 5'd4) ? {24'd0, mem_quiet, mem_color_busy, restart_color, w_exec_color_pending, memq_empty, 1'b0} :
		       (dbg_trace_index[4:0] == 5'd5) ? r_snap_since_retire :
		       (dbg_trace_index[4:0] == 5'd6) ? {1'b0, r_alloc_rat[arch_idx(27)], 1'b0, r_retire_rat[arch_idx(27)], 1'b0, r_alloc_rat[arch_idx(26)], 1'b0, r_retire_rat[arch_idx(26)]} :
		       (dbg_trace_index[4:0] == 5'd7) ? {{(8-`LG_ROB_ENTRIES-1){1'b0}}, r_rob_tail_ptr, 24'd0} :
		       (dbg_trace_index[4:0] >= 5'd8 && dbg_trace_index[4:0] < 5'd18) ? w_dbg_exec_snap[{dbg_trace_index[4:0] - 5'd8, 5'd0} +: 32] :
		       32'hDEADBEEF;
     end
   assign dbg_trace_wptr = 'd0;
   assign dbg_trace_data = r_snap_word;
`else
   assign dbg_trace_wptr = 'd0;
   assign dbg_trace_data = 'd0;
`endif

   assign l1i_flush_done = n_l1i_flush_complete;
   assign l1d_flush_done = n_l1d_flush_complete;
   assign l2_flush_done = n_l2_flush_complete;
   
   assign dbg_rob_inflight = r_rob_inflight;
   popcount #(`LG_ROB_ENTRIES) inflight0 (.in(r_rob_inflight), 
					  .out(inflight));

   
   uop_t t_uop, t_alloc_uop;
   uop_t t_uop2, t_alloc_uop2;

   /* integer RAT read ports: 4 rename reads, 2 displaced-mapping reads.  A uop
    * that reads more than srcA/srcB from the GPRs (srcC: a reg+reg address
    * index; srcD: std's rd+1) allocates alone (t_enough_next_iprfs), so it
    * borrows slot 2's two rename ports. */
   wire w_uop_cd  = (t_uop.srcC_valid & !t_uop.flags_src_valid) | t_uop.srcD_valid;
   wire w_uop2_cd = (t_uop2.srcC_valid & !t_uop2.flags_src_valid) | t_uop2.srcD_valid;
   wire [LG_N_INT_ARCH-1:0] w_rat_rp2 = w_uop_cd ? arch_idx(t_uop.srcC) : arch_idx(t_uop2.srcA);
   wire [LG_N_INT_ARCH-1:0] w_rat_rp3 = w_uop_cd ? arch_idx(t_uop.srcD) : arch_idx(t_uop2.srcB);
   wire [LG_N_INT_ARCH-1:0] w_rat_op1 = arch_idx(t_uop2.dst);
   wire [`LG_PRF_ENTRIES-1:0] w_rat_rd0 = r_alloc_rat[arch_idx(t_uop.srcA)];
   wire [`LG_PRF_ENTRIES-1:0] w_rat_rd1 = r_alloc_rat[arch_idx(t_uop.srcB)];
   wire [`LG_PRF_ENTRIES-1:0] w_rat_rd2 = r_alloc_rat[w_rat_rp2];
   wire [`LG_PRF_ENTRIES-1:0] w_rat_rd3 = r_alloc_rat[w_rat_rp3];
   wire [`LG_PRF_ENTRIES-1:0] w_rat_old0 = r_alloc_rat[arch_idx(t_uop.dst)];
   wire [`LG_PRF_ENTRIES-1:0] w_rat_old1 = r_alloc_rat[w_rat_op1];
   /* S7: a folded base update's displaced mapping (uop.vh bdst): bdst is
    * srcA's register (uisa_uop.sv; an illegal tie clears bdst_valid), so it is
    * the srcA read -- slot 1's rd0, slot 2's rd2 (a uop that borrows rd2 for
    * srcC/srcD allocates alone).  (Were two more 64:1 RAT read ports.) */
   wire [`LG_PRF_ENTRIES-1:0] w_rat_bold0 = w_rat_rd0;
   wire [`LG_PRF_ENTRIES-1:0] w_rat_bold1 = w_rat_rd2;
`ifdef VERILATOR
   always_ff@(negedge clk)
     begin
	if(!reset && ((t_alloc && t_uop.bdst_valid && (arch_idx(t_uop.bdst) >> 3) != 'd5) ||
		      (t_alloc_two && t_uop2.bdst_valid && (arch_idx(t_uop2.bdst) >> 3) != 'd5)))
	  begin
	     $display("core: a base update's register %0d / %0d is not A0-A7", t_uop.bdst, t_uop2.bdst);
	     $stop;
	  end
	if(!reset && t_alloc && t_uop.bdst_valid && (t_uop.bdst != t_uop.srcA))
	  begin
	     $display("core: slot 1's bdst %0d is not its srcA %0d", t_uop.bdst, t_uop.srcA);
	     $stop;
	  end
	if(!reset && t_alloc_two && t_uop2.bdst_valid && ((t_uop2.bdst != t_uop2.srcA) || w_uop_cd))
	  begin
	     $display("core: slot 2's bdst %0d is not its srcA %0d (cd %b)", t_uop2.bdst, t_uop2.srcA, w_uop_cd);
	     $stop;
	  end
     end
`endif
   uop_t t_dq_push[2];   /* what the decode queue takes (fe_uop) */
   /* the instruction at the decode queue's head is all in the queue: a
    * serialized flow (ALLOC_FOR_SERIALIZE) is allocated whole, and nothing is
    * pushed outside ACTIVE.  Only the youngest instruction in the queue can be
    * partial (its youngest uop has eoi clear, so its end-of-instruction uop is
    * still to come), so the head instruction is whole exactly when some uop in
    * the queue has eoi set: the first one from the head ends it.  (Was
    * eoi | !open | cnt > 2, exact only for flows of at most 3 uops; the two
    * agree there.)  A serialized flow must therefore fit in the queue
    * (machine.vh FLOW_MAX; checked below, SERIALIZED FLOW LENGTH). */
   logic r_dq_open;
   always_ff@(posedge clk)
     begin
	if(reset | t_clr_dq)
	  r_dq_open <= 1'b0;
	else if(t_push_n != 3'd0)
	  r_dq_open <= !t_dq_push[t_push_n[0] - 1'b1].eoi;
     end
   logic w_dq_head_whole;
   always_comb
     begin
	logic [`LG_DQ_ENTRIES:0] t_k;
	w_dq_head_whole = 1'b0;
	for(integer k = 0; k < N_DQ_ENTRIES; k = k + 1)
	  begin
	     t_k = (`LG_DQ_ENTRIES+1)'(k);
	     if((t_k < r_dq_cnt) && r_dq_eoi[r_dq_head_ptr[`LG_DQ_ENTRIES-1:0] + `LG_DQ_ENTRIES'(k)])
	       begin
		  w_dq_head_whole = 1'b1;
	       end
	  end
     end
`ifdef VERILATOR
   /* a serialized flow longer than the decode queue could never be whole in
    * it: decode must not make one (machine.vh FLOW_MAX) */
   always_ff@(negedge clk)
     begin
	if(!reset && (r_state == ACTIVE) && !t_dq_empty && t_uop.serializing_op && !t_uop.eoi &&
	   !w_dq_head_whole && (r_dq_cnt == N_DQ_ENTRIES))
	  begin
	     $display("SERIALIZED FLOW LENGTH: the serialized flow at pc %x does not fit in the %0d-entry decode queue, cycle %0d",
		      t_uop.pc, N_DQ_ENTRIES, r_cycle);
	     $stop;
	  end
     end
`endif

`ifdef VERILATOR
   /* the front end writes only what fits (no ack) */
   always_ff@(negedge clk)
     begin
	if(!reset && !t_clr_dq && ({1'b0, fe_n} > 4'(be_dq_free)))
	  begin
	     $display("DQ OVERFLOW: %0d uops written with %0d free, cycle %0d", fe_n, be_dq_free, r_cycle);
	     $stop;
	  end
     end
`endif

   /* back end -> front end (see the port comment) */
   assign be_dq_clear = t_clr_dq;
   /* B0: a re-run ICQ instruction (not one that serializes on its own) may be
    * longer than the decode queue (a 68k flow is up to FLOW_MAX uops, the
    * queue 2^LG_DQ_ENTRIES): ALLOC_FOR_SERIALIZE starts with its first uops
    * and decode goes on handing them over until its last (eoi) */
   assign be_dec_active = (r_state == ACTIVE) | ((r_state == ALLOC_FOR_SERIALIZE) & r_gflow_ser & !r_ser_own);
   assign be_dec_hold = r_oldest_first_pending | w_dec_hold;
   /* B0: no xflush lands inside a serialized re-run: it would restart a long
    * flow at its first chunk, whose uncached accesses the re-run has made */
   assign be_xflush_req = r_xflush_pend & !r_gflow_ser;
   assign be_xflush_op = w_xflush_op;
   
   assign restart_pc = r_restart_pc;
   assign restart_mc = r_restart_mc;
   assign restart_irq = r_restart_irq;
   assign restart_src_pc = r_restart_src_pc;
   assign restart_src_is_indirect = r_restart_src_is_indirect;

   assign dead_rob_mask = r_rob_dead_insns;
   assign restart_valid = r_restart_valid;


   
   assign branch_pc = r_branch_pc;
   assign branch_target = r_branch_target;
   assign branch_is_indirect = r_branch_is_indirect;
   assign branch_pc_valid = r_branch_valid;
   assign branch_fault = r_branch_fault;
   assign branch_bpu_idx = r_branch_bpu_idx;
   assign retire_frec = r_retire_frec;
   assign branch_npc = r_branch_npc;
   assign branch_frec = r_branch_frec;
   assign branch_mc = r_branch_mc;
   assign branch_type = r_branch_type;
   
   assign took_branch = r_took_branch;
   
   
   logic [63:0] r_cycle;
   logic [31:0] r_serialize_cycle;
   always_ff@(posedge clk)
     begin
	r_cycle <= reset ? 'd0 : r_cycle + 'd1;

     end

   /* DEBUG last-restart record: stamp the cycle + count on the restart edge
    * (restart_valid is held until acked in the serialize/flush states), and
    * count retires since -- 0 retired = wedged straight out of the restart. */
   wire w_restart_edge = n_restart_valid & !r_restart_valid;
   always_ff@(posedge clk)
     begin
	r_restart_cycle <= reset ? 'd0 : w_restart_edge ? r_cycle[31:0] : r_restart_cycle;
	r_restart_count <= reset ? 'd0 : w_restart_edge ? (r_restart_count + 'd1) : r_restart_count;
	r_restart_retired <= (reset | w_restart_edge) ? 'd0 :
			     (r_restart_retired + {30'd0, t_retire_two, t_retire & !t_retire_two});
     end // always_ff@ (posedge clk)



`ifdef VERILATOR
   logic [31:0] r_clear_cnt;
   
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_clear_cnt <= 'd0;
	  end
	else if(n_ds_done)
	  begin
	     r_clear_cnt <=  r_clear_cnt + 'd1;
	  end
     end
`endif


   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_flush_req_l1i <= 1'b0;
	     r_flush_line_req_l1i <= 1'b0;
	     r_flush_line_idx_l1i <= 'd0;
	     r_flush_l1i_scope <= 2'd2;
	     r_flush_req_l1d <= 1'b0;
	     r_flush_cl_req <= 1'b0;
	     r_flush_cl_addr <= 'd0;
	     r_flush_cl_inval <= 1'b0;
	     r_flush_pg_req <= 1'b0;
	     r_flush_discard <= 1'b0;
	     r_flush_to_l2 <= 1'b0;
	     r_flush_pg_8k <= 1'b0;
	     r_restart_pc <= 'd0;
	     r_restart_mc <= 1'b0;
	     r_restart_irq <= 1'b0;
	     r_m68k_stop_pend <= 1'b0;
	     r_restart_src_pc <= 'd0;
	     r_restart_src_is_indirect <= 1'b0;
	     r_restart_why <= RST_WHY_NONE;
	     r_restart_head_ptr <= 'd0;
	     r_branch_pc <= 'd0;
	     r_branch_target <= 'd0;
	     r_branch_is_indirect <= 1'b0;
	     r_took_branch <= 1'b0;
	     r_branch_valid <= 1'b0;
	     r_branch_fault <= 1'b0;
	     r_branch_bpu_idx <= 'd0;
	     r_retire_frec <= 6'd0;
	     r_branch_npc <= 'd0;
	     r_branch_frec <= 6'd0;
	     r_branch_mc <= 1'b0;
	     r_branch_type <= BT_NONE;
	     r_restart_valid <= 1'b0;
	     r_got_break <= 1'b0;
	     r_pending_break <= 1'b0;
	     r_pending_ud <= 1'b0;
	     r_pending_bad_addr <= 1'b0;	     	     
	     r_got_ud <= 1'b0;
	     r_got_bad_addr <= 1'b0;
	     r_ready_for_resume <= 1'b0;
	     r_l1i_flush_complete <= 1'b0;
	     r_l1d_flush_complete <= 1'b0;
	     r_l2_flush_complete <= 1'b0;
	     r_xflush_pend <= 1'b0;
	     r_xflush_done <= 1'b0;
	     r_xflush_ppn <= 'd0;
	     r_xflush_whole <= 1'b1;
	     r_xflush_drop <= 1'b0;
	     r_ds_done <= 1'b0;
	     drain_ds_complete <= 1'b0;
	     r_epc <= 'd0;
	  end
	else
	  begin
	     r_flush_req_l1d <= n_flush_req_l1d;
	     r_flush_req_l1i <= n_flush_req_l1i;
	     r_flush_line_req_l1i <= n_flush_line_req_l1i;
	     r_flush_line_idx_l1i <= n_flush_line_idx_l1i;
	     r_flush_l1i_scope <= n_flush_l1i_scope;
	     r_flush_cl_req <= n_flush_cl_req;
	     r_flush_cl_addr <= n_flush_cl_addr;
	     r_flush_cl_inval <= n_flush_cl_inval;
	     r_flush_pg_req <= n_flush_pg_req;
	     r_flush_discard <= n_flush_discard;
	     r_flush_to_l2 <= n_flush_to_l2;
	     r_flush_pg_8k <= n_flush_pg_8k;
	     r_restart_pc <= n_restart_pc;
	     r_restart_mc <= n_restart_mc;
	     r_restart_irq <= n_restart_irq;
	     r_m68k_stop_pend <= n_m68k_stop_pend;
	     r_restart_src_pc <= n_restart_src_pc;
	     r_restart_src_is_indirect <= n_restart_src_is_indirect;
	     r_restart_why <= n_restart_why;
	     r_restart_head_ptr <= n_restart_head_ptr;
	     r_branch_pc <= n_branch_pc;
	     r_branch_target <= n_branch_target;
	     r_branch_is_indirect <= n_branch_is_indirect;
	     r_took_branch <= n_took_branch;
	     r_branch_valid <= n_branch_valid;
	     r_branch_fault <= n_branch_fault;
	     r_branch_bpu_idx <= n_branch_bpu_idx;
	     r_retire_frec <= n_retire_frec;
	     r_branch_npc <= n_branch_npc;
	     r_branch_frec <= n_branch_frec;
	     r_branch_mc <= n_branch_mc;
	     r_branch_type <= n_branch_type;
	     r_restart_valid <= n_restart_valid;
	     r_got_break <= n_got_break;
	     r_pending_break <= n_pending_break;
	     r_pending_ud <= n_pending_ud;
	     r_pending_bad_addr <= n_pending_bad_addr;	     	     
	     r_got_ud <= n_got_ud;
	     r_got_bad_addr <= n_got_bad_addr;
	     r_ready_for_resume <= n_ready_for_resume;
	     r_l1i_flush_complete <= n_l1i_flush_complete;
	     r_l1d_flush_complete <= n_l1d_flush_complete;
	     r_l2_flush_complete <= n_l2_flush_complete;
	     r_xflush_pend <= n_xflush_pend;
	     r_xflush_done <= n_xflush_done;
	     r_xflush_ppn <= n_xflush_ppn;
	     r_xflush_whole <= n_xflush_whole;
	     r_xflush_drop <= n_xflush_drop;
	     r_ds_done <= n_ds_done;
	     drain_ds_complete <= r_ds_done;
	     r_epc <= n_epc;
	  end
     end // always_ff@ (posedge clk)

   
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_state <= FLUSH_FOR_HALT;
	     r_restart_cycles <= 'd0;
	     r_machine_clr <= 1'b0;
	     r_post_restart_arm <= 1'b0;
	     r_got_restart_ack <= 1'b0;
	     r_pending_fault <= 1'b0;
	     r_oldest_first_pending <= 1'b0;
	     r_serialize_cycle <= 32'd0;
	  end
	else
	  begin
	     r_state <= n_state;
	     r_restart_cycles <= n_restart_cycles;
	     r_machine_clr <= n_machine_clr;
	     if(r_state == RAT && n_state == ACTIVE)
	       begin
		  r_post_restart_arm <= 1'b1;
	       end
	     else if(t_alloc)
	       begin
		  r_post_restart_arm <= 1'b0;
	       end
	     r_got_restart_ack <= n_got_restart_ack;
	     r_pending_fault <= n_pending_fault;
	     r_oldest_first_pending <= n_oldest_first_pending;
	     r_serialize_cycle <= (n_oldest_first_pending && !r_oldest_first_pending) ? r_cycle[31:0] : r_serialize_cycle;
	  end
     end

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_arch_a0 <= 'd0;
	  end
	else if(t_rob_head.valid_dst && t_retire && t_rob_head.ldst == 'd4)
	  begin
	     r_arch_a0 <= t_rob_head.data[31:0];
	  end
     end
   
   /* uisa: the committed guest SR's S bit (gsr, arch register 49, bit 13), the
    * privilege of every guest-space access (exec.sv w_g_fc).  A uop that writes
    * gsr serializes (decode_uisa.sv), so no access is in flight across a change:
    * the ones older than the write have executed, the younger ones are allocated
    * after it retires.  (Reset: 0, user, as the register file's gsr.) */
`include "mc68k_sym.vh"
   logic r_gsr_s;
   /* ooo_core --m68k (S6): the committed interrupt mask (gsr bits 10:8),
    * as r_gsr_s; at reset 7, the 68040's (the front end's reset sequence
    * writes gsr = 0x2700 first) */
   logic [2:0] r_gsr_i;
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_gsr_s <= 1'b0;
	     r_gsr_i <= 3'd7;
	  end
	else if(t_retire_two && t_rob_next_head.valid_dst &&
		(t_rob_next_head.ldst == `LG_PRF_ENTRIES'(`UISA_GSR_REG)))
	  begin
	     r_gsr_s <= t_rob_next_head.data[13];
	     r_gsr_i <= t_rob_next_head.data[10:8];
	  end
	else if(t_retire && t_rob_head.valid_dst && (t_rob_head.ldst == `LG_PRF_ENTRIES'(`UISA_GSR_REG)))
	  begin
	     r_gsr_s <= t_rob_head.data[13];
	     r_gsr_i <= t_rob_head.data[10:8];
	  end
     end
   /* A gsr write serializes, but the serializing uop restarts the front end
    * before it retires, and the front end decodes on at once (the millicode
    * ROM has no latency): in that window the committed mask is the old one.
    * So no interrupt is offered while a gsr writer is in the ROB (allocated,
    * not retired); it is offered again once the new mask is committed.  (A
    * rand-seed campaign at --irq-every 5 found the window: the core took a
    * level 5 interrupt behind a MOVE to SR that raised the mask to 7.) */
   logic r_gsr_wr_pend;
   wire w_alloc_gsr = (t_alloc && t_uop.dst_valid && (t_uop.dst == `LG_PRF_ENTRIES'(`UISA_GSR_REG))) ||
		      (t_alloc_two && t_uop2.dst_valid && (t_uop2.dst == `LG_PRF_ENTRIES'(`UISA_GSR_REG)));
   wire w_retire_gsr = (t_retire && t_rob_head.valid_dst && (t_rob_head.ldst == `LG_PRF_ENTRIES'(`UISA_GSR_REG))) ||
		       (t_retire_two && t_rob_next_head.valid_dst &&
			(t_rob_next_head.ldst == `LG_PRF_ENTRIES'(`UISA_GSR_REG)));
   always_ff@(posedge clk)
     begin
	if(reset || t_clr_rob)
	  begin
	     r_gsr_wr_pend <= 1'b0;
	  end
	else if(w_alloc_gsr)
	  begin
	     r_gsr_wr_pend <= 1'b1;
	  end
	else if(w_retire_gsr)
	  begin
	     r_gsr_wr_pend <= 1'b0;
	  end
     end
   /* Trace (T1 = gsr 15, T0 = gsr 14).  r_tr_t: the T bits when the current
    * 68k instruction started, latched as the one before it ends, so an SR
    * write or RTE that sets T is not traced and one that clears it is.  When
    * a traced instruction's last uop retires, r_tr_pend is set; ACTIVE (or
    * RAT, a STOP's) then squashes what is younger, restarts at the pc after
    * it and tells the front end to enter vector 9 (be_exc_trc).  The
    * exception and interrupt routines' own gsr write cancels it: an
    * instruction that took an exception is not traced (68040; TRAP and CHK
    * too).  Those routines are the millicode from MC_EP_EXC_A up to
    * MC_SYM_TRAP_A (RTE is after it). */
   logic [1:0]  r_gsr_t, n_gsr_t, r_tr_t, n_tr_t;
   logic 	r_tr_pend, n_tr_pend, t_tr_clr, t_tr_hit, t_tr_exc, t_tr_br, t_tr_flow, r_tr_cas;
   logic [31:0] r_tr_npc, r_tr_ipc, r_tr_fall, t_tr_npc;   /* r_tr_fall: a routine instruction's fall-through (its entry's npc) */
   wire 	w_head_iend = t_retire & t_rob_head.eoi & t_rob_head.insn_end;
   wire 	w_two_iend = t_retire_two & t_rob_next_head.eoi & t_rob_next_head.insn_end;
   always_comb
     begin
	n_gsr_t = r_gsr_t;
	t_tr_exc = 1'b0;
	if(t_retire_two && t_rob_next_head.valid_dst && (t_rob_next_head.ldst == `LG_PRF_ENTRIES'(`UISA_GSR_REG)))
	  begin
	     n_gsr_t = t_rob_next_head.data[15:14];
	  end
	else if(t_retire && t_rob_head.valid_dst && (t_rob_head.ldst == `LG_PRF_ENTRIES'(`UISA_GSR_REG)))
	  begin
	     n_gsr_t = t_rob_head.data[15:14];
	     t_tr_exc = t_rob_head.mc & (t_rob_head.pc[31:0] >= MC_EP_EXC_A) & (t_rob_head.pc[31:0] < MC_SYM_TRAP_A);
	  end
	/* (a traced instruction retires one uop at a time: the head's) */
	t_tr_br = t_rob_head.is_br & (t_rob_head.br_type != BT_NOTBR);
	t_tr_npc = t_tr_br ? t_rob_head.target_pc[31:0] : t_rob_head.npc[31:0];
	/* a flow's branch: taken; a routine's: not to the pc after it; a cas; NOP */
	t_tr_flow = t_rob_head.t0_trc | r_tr_cas | (!t_rob_head.mc & (t_rob_head.opcode == NOP)) | (!t_rob_head.mc & t_tr_br & t_rob_head.br_go) |
		    (t_rob_head.t0_br & (t_tr_npc != r_tr_fall));
	t_tr_hit = w_head_iend & (r_tr_t[1] | (r_tr_t[0] & t_tr_flow));
	n_tr_t = (w_head_iend | w_two_iend) ? n_gsr_t : t_tr_exc ? 2'd0 : r_tr_t;
	n_tr_pend = t_tr_hit ? m68k_mode : t_tr_clr ? 1'b0 : r_tr_pend;
     end
   always_ff@(posedge clk)
     begin
	r_gsr_t <= reset ? 2'd0 : n_gsr_t;
	r_tr_t <= reset ? 2'd0 : n_tr_t;
	r_tr_pend <= reset ? 1'b0 : n_tr_pend;
	r_tr_cas <= (reset | w_head_iend | w_two_iend) ? 1'b0 : (r_tr_cas | (t_retire & (t_rob_head.opcode == S_CASA)));
	if(t_retire & !t_rob_head.mc)
	  begin
	     r_tr_fall <= t_rob_head.npc[31:0];
	  end
	if(t_tr_hit)
	  begin
	     r_tr_npc <= t_tr_npc;
	     r_tr_ipc <= t_rob_head.mc ? r_last_gpc[31:0] : t_rob_head.pc[31:0];
	  end
     end
   /* Level 7 is not maskable, and edge-triggered: a change to 7 is held
    * (r_nmi_pend) and offered whatever the mask, until the interrupt
    * routine it enters writes its mask, 7 (its gsr write; the routine is
    * after MC_EP_IRQ_A).  A level 7 that stays is offered again only by the
    * mask's rule, below 7. */
   logic r_nmi_pend, r_ipl7;
   wire  w_nmi_taken = (t_retire & t_rob_head.valid_dst & (t_rob_head.ldst == `LG_PRF_ENTRIES'(`UISA_GSR_REG)) & t_rob_head.mc &
			(t_rob_head.pc[31:0] >= MC_EP_IRQ_A) & (t_rob_head.pc[31:0] < MC_SYM_TRAP_A) &
			(t_rob_head.data[10:8] == 3'd7)) |
		       (t_retire_two & t_rob_next_head.valid_dst & (t_rob_next_head.ldst == `LG_PRF_ENTRIES'(`UISA_GSR_REG)) & t_rob_next_head.mc &
			(t_rob_next_head.pc[31:0] >= MC_EP_IRQ_A) & (t_rob_next_head.pc[31:0] < MC_SYM_TRAP_A) &
			(t_rob_next_head.data[10:8] == 3'd7));
   always_ff@(posedge clk)
     begin
	r_ipl7 <= !reset & (m68k_ipl == 3'd7);
	r_nmi_pend <= reset ? 1'b0 : ((m68k_ipl == 3'd7) & !r_ipl7) ? m68k_mode : (r_nmi_pend & !w_nmi_taken);
     end
   assign be_irq_level = (!m68k_mode | r_gsr_wr_pend | w_alloc_gsr) ? 3'd0 :
			 r_nmi_pend ? 3'd7 :
			 (m68k_ipl > r_gsr_i) ? m68k_ipl : 3'd0;
   assign be_gsr_s = r_gsr_s;
   assign be_gsr_busy = r_gsr_wr_pend | w_alloc_gsr;
   assign be_iwalk_ok = t_rob_empty & t_dq_empty & (r_state == ACTIVE);

   always_ff@(posedge clk)
     begin
   	if(reset)
   	  begin
   	     retire_reg_ptr <= 'd0;
   	     retire_reg_data <= 'd0;
   	     retire_reg_valid <= 1'b0;
   	     retire_reg_two_ptr <= 'd0;
   	     retire_reg_two_data <= 'd0;
   	     retire_reg_two_valid <= 1'b0;
   	     retire_breg_ptr <= 'd0;
   	     retire_breg_data <= 'd0;
   	     retire_breg_valid <= 1'b0;
   	     retire_breg_two_ptr <= 'd0;
   	     retire_breg_two_data <= 'd0;
   	     retire_breg_two_valid <= 1'b0;
   	     retire_fp_reg_ptr <= 'd0;
   	     retire_fp_reg_data <= 'd0;
   	     retire_fp_reg_valid <= 1'b0;
   	     retire_fp_reg_two_ptr <= 'd0;
   	     retire_fp_reg_two_data <= 'd0;
   	     retire_fp_reg_two_valid <= 1'b0;
   	     retire_fcr_reg_ptr <= 'd0;
   	     retire_fcr_reg_data <= 'd0;
   	     retire_fcr_reg_valid <= 1'b0;
   	     retire_fcr_reg_two_ptr <= 'd0;
   	     retire_fcr_reg_two_data <= 'd0;
   	     retire_fcr_reg_two_valid <= 1'b0;
   	     retire_valid <= 1'b0;
	     retire_two_valid <= 1'b0;
	     
   	     retire_pc <= 'd0;
	     retire_two_pc <= 'd0;
	     retire_insn_end <= 1'b0;
	     retire_two_insn_end <= 1'b0;
	     retire_mc <= 1'b0;
	     retire_two_mc <= 1'b0;
	     retire_op <= 'd0;
	     retire_two_op <= 'd0;
	     
	     retired_call <= 1'b0;
	     retired_ret <= 1'b0;
	     retired_rob_ptr_valid <= 1'b0;
	     
	     retired_rob_ptr_two_valid <= 1'b0;
	     retired_rob_ptr <= 'd0;
	     retired_rob_ptr_two <= 'd0;
   	  end
   	else
   	  begin
   	     retire_reg_ptr <= t_rob_head.ldst;
   	     /* a write to x0 is not architectural */
   	     retire_reg_data <= t_rob_head.data[`M_WIDTH-1:0];
   	     retire_reg_valid <= t_rob_head.valid_dst && (t_rob_head.ldst != 'd0) && t_retire;
   	     retire_reg_two_ptr <= t_rob_next_head.ldst;
   	     retire_reg_two_data <= t_rob_next_head.data[`M_WIDTH-1:0];
   	     retire_reg_two_valid <= t_rob_next_head.valid_dst && (t_rob_next_head.ldst != 'd0) && t_retire_two;
   	     retire_breg_ptr <= t_rob_head.bldst;
   	     retire_breg_data <= r_rob_bdata[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]];
   	     retire_breg_valid <= t_rob_head.valid_bdst && t_retire;
   	     retire_breg_two_ptr <= t_rob_next_head.bldst;
   	     retire_breg_two_data <= r_rob_bdata[r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0]];
   	     retire_breg_two_valid <= t_rob_next_head.valid_bdst && t_retire_two;
   	     retire_fp_reg_ptr <= t_rob_head.ldst[4:0];
   	     retire_fp_reg_data <= t_rob_head.data;
   	     retire_fp_reg_valid <= t_rob_head.valid_fp_dst && t_retire;
   	     retire_fp_reg_two_ptr <= t_rob_next_head.ldst[4:0];
   	     retire_fp_reg_two_data <= t_rob_next_head.data;
   	     retire_fp_reg_two_valid <= t_rob_next_head.valid_fp_dst && t_retire_two;
   	     retire_fcr_reg_ptr <= t_rob_head.ldst[4:0];
   	     retire_fcr_reg_data <= t_rob_head.data[`M_WIDTH-1:0];
   	     retire_fcr_reg_valid <= t_rob_head.valid_fcr_dst && t_retire;
   	     retire_fcr_reg_two_ptr <= t_rob_next_head.ldst[4:0];
   	     retire_fcr_reg_two_data <= t_rob_next_head.data[`M_WIDTH-1:0];
   	     retire_fcr_reg_two_valid <= t_rob_next_head.valid_fcr_dst && t_retire_two;
	     
   	     /* an injected ext_flush uop (XFLUSH/XPG_*) leaves the ROB like any CACHE op
   	      * but is NOT an architectural instruction -- it replaced the insn at .pc,
   	      * which the restart re-executes -- so it must not count as retired (an IRQ
   	      * uop never retires either: it commits through the fault path). */
   	     /* instruction boundaries (uop.vh eoi): only the last uop of an
   	      * instruction is its architectural retirement, so the checker steps the
   	      * ISS once per instruction, after all of its uops have written: a cracked
   	      * writeback store's store by its add (decode_uisa.sv).
   	      * A non-eoi uop in slot 0 retires alone, and in slot 2 only a
   	      * store-only first uop (t_retire_two), so an architectural retirement
   	      * in slot 2 always has one in slot 0 and no cycle with an
   	      * architectural retirement carries a non-final uop's register write
   	      * (top.cc compares then).  The ICQ retires an instruction's uops only
   	      * once all have completed without a fault, in consecutive cycles with
   	      * nothing between them, so the checker never sees part of one. */
   	     /* nor is an rdg/wrg first pass (U_GIDX): its replay retires as the
   	      * instruction */
   	     retire_valid <= t_retire & !is_xflush(t_rob_head.opcode) & t_rob_head.eoi &
   			     (t_rob_head.opcode != U_GIDX);
	     retire_two_valid <= t_retire_two & t_rob_next_head.eoi;
   	     retire_pc <= t_rob_head.pc;
	     retire_two_pc <= t_rob_next_head.pc;
	     retire_insn_end <= t_retire & !is_xflush(t_rob_head.opcode) & t_rob_head.eoi &
			    (t_rob_head.opcode != U_GIDX) & t_rob_head.insn_end;
	     retire_two_insn_end <= t_retire_two & t_rob_next_head.eoi & t_rob_next_head.insn_end;
	     retire_mc <= t_rob_head.mc;
	     retire_two_mc <= t_rob_next_head.mc;
`ifdef VERILATOR
	     retire_insn <= r_rob_raw_insn[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]];
	     retire_two_insn <= r_rob_raw_insn[r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0]];
`endif
	     retired_ret <= t_rob_head.is_ret && t_retire;
	     retired_call <= t_rob_head.is_call && t_retire;

	     retire_op <= t_rob_head.opcode;
	     retire_two_op <= t_rob_next_head.opcode;
	     
	     retired_rob_ptr_valid <= t_retire | t_disc_st_commit;
	     
	     retired_rob_ptr_two_valid <= t_retire_two;
	     retired_rob_ptr <= r_rob_head_ptr[`LG_ROB_ENTRIES-1:0];
	     retired_rob_ptr_two <= r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0];
   	  end
     end
`ifdef VERILATOR
   logic [63:0] last_retire_pc;
   always_ff@(posedge clk)
     begin
	if(retire_valid)
	  begin
	     last_retire_pc <= 64'(retire_pc);
	  end
     end
   always_ff@(negedge clk)
     begin
	localparam ZP = (64-`M_WIDTH);	
	
	/* sim-only "ran off into nowhere" guard, tuned for the Linux kernel (all
	 * kseg0 @ 0x88xxxxxx).  DISABLED: it false-trips on IRIX, which legitimately
	 * executes uncached in kseg1 -- its cache-init jumps to the kseg1 alias of its
	 * own text (e.g. `or v0,0x88011734,0xa0000000; jr v0` -> 0xa8011734) to size/
	 * flush the caches uncached.  The FPGA has no such guard anyway. */
	// if(retire_valid & retire_pc[63] & (retire_pc[31:0] > 32'h89000000)
	//    & ~((retire_pc[31:0] >= 32'hbfc00000) & (retire_pc[31:0] <= 32'hbfc0ffff)))
	//   begin
	//      $display("jumped into lala land at with pc %x at cycle %d, last retire pc %x", retire_pc, r_cycle, last_retire_pc);
	//      $stop();
	//   end
	
	

	record_alloc(t_rob_full ? 32'd1 : 32'd0,
		     t_alloc ? 32'd1 : 32'd0,
		     t_alloc_two ? 32'd1 : 32'd0,
		     t_dq_empty ? 32'd1 : 32'd0,
		     
		     t_uq_full ? 32'd1 : 32'd0,
		     t_uq_next_full ? 32'd1 : 32'd0,
		     
		     t_dq_empty ? 32'd0 : 32'd1,
		     !t_dq_next_empty && !t_dq_empty ? 32'd1 : 32'd0,
		     t_possible_to_alloc ? 32'd1 : 32'd0);
			    
   	if(t_retire)
   	  begin
`ifdef PIPETRACE
	     pt_retire({{(32-`LG_ROB_ENTRIES){1'b0}}, r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]});
`endif
	     record_retirement({{ZP{1'b0}},t_rob_head.pc}, 
   			       t_rob_head.fetch_cycle,
   			       t_rob_head.alloc_cycle,
   			       t_rob_head.complete_cycle,
   			       r_cycle,
			       t_rob_head.faulted ? 32'd1 : 32'd0,
			       32'd0,
			       32'd0,
			       32'd0);
   	  end
   	if(t_retire_two)
   	  begin
`ifdef PIPETRACE
	     pt_retire({{(32-`LG_ROB_ENTRIES){1'b0}}, r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0]});
`endif
	     record_retirement({{ZP{1'b0}},t_rob_next_head.pc},
   			       t_rob_next_head.fetch_cycle,
   			       t_rob_next_head.alloc_cycle,
   			       t_rob_next_head.complete_cycle,
   			       r_cycle,
			       t_rob_next_head.faulted ? 32'd1 : 32'd0,
			       32'd0,
			       32'd0,
			       32'd0);	     
   	  end // if (t_retire_two)


	if(r_state == RAT && n_state == ACTIVE)
	  begin
	     record_restart(r_restart_cycles);
	  end
	if(r_state == DRAIN && n_state == RAT)
	  begin
	     record_ds_restart(r_restart_cycles);
	  end
	    
     end // always_ff@ (negedge clk)
`endif
   
   
//`define DEBUG
`ifdef VERILATOR
   logic [31:0] t_faults, t_branches;
   rob_entry_t t_dbg_rob;
   always_comb
     begin
	t_faults = 'd0;
	t_branches = 'd0;
	t_dbg_rob = '0;
	for(logic [`LG_ROB_ENTRIES:0] i = r_rob_head_ptr; i != (r_rob_tail_ptr); i=rob_ptr_inc(i, 2'd1))
	  begin
	     t_dbg_rob = i[0] ? rob_merge(r_mrob_odd[i[`LG_ROB_ENTRIES-1:1]], r_rob_odd[i[`LG_ROB_ENTRIES-1:1]]) :
		  rob_merge(r_mrob_even[i[`LG_ROB_ENTRIES-1:1]], r_rob_even[i[`LG_ROB_ENTRIES-1:1]]);
	     if(r_rob_complete[i[`LG_ROB_ENTRIES-1:0]]  && t_dbg_rob.faulted)
	       begin
		  t_faults = t_faults + 'd1;
	       end
	     if(t_dbg_rob.is_br && r_rob_complete[i[`LG_ROB_ENTRIES-1:0]])
	       begin
		  t_branches = t_branches + 'd1;
	       end
	  end
     end // always_comb
   
   always_ff@(negedge clk)
     begin
	record_faults(t_faults);
	record_branches(t_branches);
     end
`endif
   
//`define DUMP_ROB
`ifdef DUMP_ROB
   rob_entry_t t_dbg_dump;
   always_ff@(negedge clk)
     begin
 	if(r_cycle > 'd50)
	  begin
	     $display("cycle %d : oldp %b, state = %d, aluc  %b, memc %b,head_ptr %d, inflight %d, complete %b,  can_retire_rob_head %b, head pc %x, empty %b, full %b", 
		      r_cycle,
		      r_oldest_first_pending,
		      r_state,
		      t_complete_valid_1,
		      core_mem_rsp_valid,
		      r_rob_head_ptr,
		      r_rob_inflight,
		      t_rob_head_complete && !t_rob_empty, 
		      t_can_retire_rob_head,
		      t_rob_head.pc,
		      t_rob_empty, 
		      t_rob_full);

	     for(logic [`LG_ROB_ENTRIES:0] i = r_rob_head_ptr; i != (r_rob_tail_ptr); i=rob_ptr_inc(i, 2'd1))
	       begin
		  t_dbg_dump = i[0] ? rob_merge(r_mrob_odd[i[`LG_ROB_ENTRIES-1:1]], r_rob_odd[i[`LG_ROB_ENTRIES-1:1]]) :
		  rob_merge(r_mrob_even[i[`LG_ROB_ENTRIES-1:1]], r_rob_even[i[`LG_ROB_ENTRIES-1:1]]);
		  $display("\trob entry %d, pc %x, complete %b, is br %b, faulted %b",
			   i[`LG_ROB_ENTRIES-1:0],
			   t_dbg_dump.pc,
			   r_rob_complete[i[`LG_ROB_ENTRIES-1:0]],
			   t_dbg_dump.is_br,
			   t_dbg_dump.faulted,
			   );
	       end
	  end
     end // always_ff@ (negedge clk)
`endif
   logic t_restart_complete;
   
   wire	w_rob_next_empty = (r_rob_next_head_ptr == r_rob_tail_ptr);
   wire w_rob_empty = (r_rob_head_ptr == r_rob_tail_ptr);

   wire w_rob_head_complete = r_rob_sd_complete[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]] &
	r_rob_complete[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]];
   
   wire	w_rob_next_head_complete = r_rob_sd_complete[r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0]] &
	r_rob_complete[r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0]];
   
								      
   wire	w_can_retire = w_rob_empty ? 1'b0 : w_rob_head_complete;
   
								      
   always_comb
     begin
	
	t_restart_complete = 1'b0;
	

	n_machine_clr = r_machine_clr;
	t_alloc = 1'b0;
	t_alloc_two = 1'b0;
	t_possible_to_alloc = 1'b0;
	n_oldest_first_pending = r_oldest_first_pending;
	
	t_retire = 1'b0;
	t_retire_two = 1'b0;
	core_fcsr_we = 1'b0;
	core_fcsr_cause6 = 6'd0;
	core_fcsr_flags5 = 5'd0;
	t_rat_copy = 1'b0;
	t_clr_rob = 1'b0;
	t_clr_dq = 1'b0;
	n_state = r_state;
	n_restart_cycles = r_restart_cycles + 'd1;
	n_restart_pc = r_restart_pc;
	n_restart_mc = r_restart_mc;
	n_restart_irq = 1'b0;
	n_m68k_stop_pend = r_m68k_stop_pend;
	t_tr_clr = 1'b0;
	n_restart_src_pc = r_restart_src_pc;
	n_restart_src_is_indirect = r_restart_src_is_indirect;
	n_restart_why = r_restart_why;
	n_restart_head_ptr = r_restart_head_ptr;
	n_restart_valid = 1'b0;
	t_bump_rob_head = 1'b0;
	t_disc_st_commit = 1'b0;

	n_pending_fault = r_pending_fault;
	n_epc = r_epc;
	
	
	t_enough_iprfs = !((t_uop.dst_valid) && t_gpr_ffs_full) &&
			 !(t_uop.bdst_valid && n_prf_bfull) &&
			 !(t_uop.flags_dst_valid && (r_icc_prf_free == 'd0)) &&
			 !(t_uop.x_dst_valid && (r_x_prf_free == 'd0)) &&
			 !(t_uop.u_dst_valid && (r_u_prf_free == 'd0));
	t_enough_fprfs = !((t_uop.fp_dst_valid) && (t_uop.is_mem ? t_fp_b1_full : t_fp_b0_full));
	t_enough_fcrprfs = !((t_uop.fcr_dst_valid) && (r_fcr_prf_free == 'd0));


	t_enough_next_iprfs = !((t_uop2.dst_valid) && t_gpr_ffs2_full) &&
			      !(t_uop2.bdst_valid && n_prf_bfull2) &&
			      /* srcC / srcD GPR readers allocate alone (they borrow slot 2's RAT ports) */
			      !w_uop_cd && !w_uop2_cd &&
			      /* a second icc writer needs a second free version */
			      !(t_uop2.flags_dst_valid && ((r_icc_prf_free == 'd0) ||
							   (t_uop.flags_dst_valid && !w_icc_two_free))) &&
			      !(t_uop2.x_dst_valid && ((r_x_prf_free == 'd0) ||
						       (t_uop.x_dst_valid && !w_x_two_free))) &&
			      !(t_uop2.u_dst_valid && ((r_u_prf_free == 'd0) ||
						       (t_uop.u_dst_valid && !w_u_two_free)));
	/* one FP dst alloc per cycle: slot 1 FP-dst needs a free FP reg AND slot 0 not also FP-dst */
	t_enough_next_fprfs = !((t_uop2.fp_dst_valid) && ((t_uop2.is_mem ? t_fp_b1_full : t_fp_b0_full) || t_uop.fp_dst_valid));
	/* one FCR dst alloc per cycle: slot 1 FCR-dst serialized to slot 0 next cycle */
	t_enough_next_fcrprfs = !(t_uop2.fcr_dst_valid);



	
	t_fold_uop = (t_uop.op == NOP |
		      t_uop.op == IRQ |
		      t_uop.op == II);

	t_fold_uop2 = (t_uop2.op == NOP |
		      t_uop2.op == IRQ |
		      t_uop2.op == II);
	
	n_ds_done = r_ds_done;
	n_flush_req_l1d = 1'b0;
	n_flush_req_l1i = 1'b0;
	n_flush_line_req_l1i = 1'b0;
	n_flush_line_idx_l1i = r_flush_line_idx_l1i;
	n_flush_l1i_scope = 2'd2;
	n_flush_cl_req = 1'b0;
	n_flush_cl_addr = r_flush_cl_addr;
	n_flush_cl_inval = r_flush_cl_inval;
	n_flush_pg_req = 1'b0;
	n_flush_discard = r_flush_discard;
	n_flush_to_l2 = r_flush_to_l2;
	n_flush_pg_8k = r_flush_pg_8k;
	n_got_break = r_got_break;
	n_pending_break = r_pending_break;
	n_pending_ud = r_pending_ud;
	n_pending_bad_addr = r_pending_bad_addr;
	n_got_ud = r_got_ud;
	n_got_bad_addr = r_got_bad_addr;
	n_got_restart_ack = r_got_restart_ack;
	n_ready_for_resume = 1'b0;
	n_l1i_flush_complete = r_l1i_flush_complete || l1i_flush_complete || l1i_flush_line_complete;
	n_l1d_flush_complete = r_l1d_flush_complete || l1d_flush_complete;
	n_l2_flush_complete = r_l2_flush_complete || l2_flush_complete;
	n_xflush_pend = r_xflush_pend | ext_flush_req;
	n_ser_own = r_ser_own;
	n_xflush_ppn = r_xflush_ppn;
	n_xflush_whole = r_xflush_whole;
	n_xflush_drop = r_xflush_drop;
	if(ext_flush_req & !r_xflush_pend)
	  begin
	     n_xflush_ppn = ext_flush_ppn;
	     n_xflush_whole = ext_flush_whole;
	     n_xflush_drop = ext_flush_drop;
	  end
	n_xflush_done = 1'b0;
	
	
	if(r_state == ACTIVE)
	  begin
	     n_got_restart_ack = 1'b0;
	  end
	else if(!r_got_restart_ack)
	  begin
	     n_got_restart_ack = restart_ack;
	  end	
	
	/* the ICQ (uop.vh eoi): an instruction's first uop does not retire
	 * before the instruction is whole and complete (w_flow_wait), and a
	 * committed instruction's later uops retire with no single-step stop
	 * between them (r_icq_mid) */
	t_can_retire_rob_head = w_can_retire & (w_step_ok | r_icq_mid) & !w_rt_stall & !w_flow_wait;

	if(t_complete_valid_1)
	  begin
	     n_pending_fault = r_pending_fault | t_complete_bundle_1.faulted;
	  end
	if(t_complete_valid_2)
	  begin
	     n_pending_fault = n_pending_fault | t_complete_bundle_2.faulted;
	  end

	t_arch_fault = t_rob_head.faulted & 
		       (t_rob_head.is_ii |
			t_rob_head.is_fpe |
			t_rob_head.is_bad_addr |
			t_rob_head.mmu.fault |
			t_rob_head.is_bus_err |
			t_rob_head.overflow | 
			t_rob_head.trap | 
			t_rob_head.is_irq);
	
	
	unique case (r_state)
	  ACTIVE:
	    begin
	       if(r_tr_pend)
		 begin
		    /* a traced instruction has retired: nothing younger does */
		    t_tr_clr = 1'b1;
		    n_state = WRITE_EPC;
		 end
	       else if(t_can_retire_rob_head)
		 begin
		    //$display("t_rob_head.faulted = %b, pc =%x", 
		    //t_rob_head.faulted, t_rob_head.pc);

		    /* Instruction commit (the ICQ; uop.vh eoi).  The head is
		     * always an instruction's first uop or, once that has retired, a
		     * later uop of a committed instruction (r_icq_mid).
		     *  - one-uop instruction: as ever (its ICQ window is its own
		     *    complete and fault bits).
		     *  - a flow's first uop waits (w_flow_wait, t_can_retire_rob_head)
		     *    until every uop of the instruction is allocated and has
		     *    completed (w_icq_h_ready: the window has its end bit and
		     *    every done bit up to it).  Then, unfaulted, its uops retire
		     *    one per cycle with nothing between them -- no
		     *    allocation-time interrupt can land
		     *    there, as an interrupt is an instruction of its own, younger.
		     *  - if any uop of the flow faulted (w_icq_h_xcpt), NONE retires: the
		     *    head's clean, complete uops leave the ROB unretired
		     *    (w_flow_disc: no RAT, free-list, store, return-stack, flags or
		     *    PSR effect -- all of those happen at t_retire) until the head
		     *    is the oldest faulting uop, whose fault is then taken as the
		     *    instruction's (ARCH_FAULT, at the instruction's pc).  This does
		     *    not wait for the rest of the instruction: uops behind the fault
		     *    need never complete.  The recovery restores from the retired
		     *    state.
		     *  - W5: when that oldest faulting uop is a guest access fault
		     *    the assist takes (m68k mode, w_icq_h_gaf), the discarded
		     *    plain stores before it are committed all the same
		     *    (t_disc_st_commit: the LSU and the l1d see them retire, no
		     *    other effect).  q800sim's 68040 writes access by access
		     *    and keeps the writes before a fault; the restart re-runs
		     *    the instruction from its first uop. */
		    if(w_flow_disc)
		      begin
			 t_bump_rob_head = 1'b1;
			 t_disc_st_commit = m68k_mode & w_icq_h_gaf & t_rob_head.is_store &
					    (t_rob_head.opcode != S_CASA);
		      end
		    else if(t_rob_head.faulted | t_rob_head.m68k_stop)
		      begin
			 if(t_arch_fault)
			   begin
			      n_state = ARCH_FAULT;
			   end
			 else
			   begin
			      /* a mispredict: it retires, and everything younger is
			       * the wrong path (there are no delay slots).
			       * B5: so does a STOP's uop (uop.vh m68k_stop), which
			       * makes no restart here: RAT goes to STOPPED, whose
			       * wake restarts at the pc after the STOP (r_restart_pc) */
			      n_ds_done = 1'b1;
			      n_state = DRAIN;
			      n_restart_cycles = 'd1;
			      n_restart_valid = !t_rob_head.m68k_stop;
			      n_m68k_stop_pend = t_rob_head.m68k_stop;
			      n_restart_why = RST_WHY_MISPREDICT;
			      n_restart_head_ptr = r_rob_head_ptr[`LG_ROB_ENTRIES-1:0];
			      t_bump_rob_head = 1'b1;			      
			   end // else: !if(t_rob_head.is_ii)
			 n_machine_clr = 1'b1;
			 /* (B5: the reset sequence's gsr write, marked when a
			  * checkpoint was taken during STOP, is no branch: its npc) */
			 n_restart_pc = (t_rob_head.m68k_stop & !t_rob_head.is_br) ? t_rob_head.npc : t_rob_head.target_pc;
			 n_restart_mc = t_rob_head.mc & !t_rob_head.insn_end;
			 n_restart_src_pc = t_rob_head.pc;
			 n_restart_src_is_indirect = t_rob_head.is_indirect && !t_rob_head.is_ret;
		      end // if (t_rob_head.faulted)
		    else if(!t_dq_empty)
		      begin
			 if(t_uop.serializing_op | t_gflow_ser)
			   begin
			      /* or only its own instruction's earlier uops are in the ROB:
			       * a cracked instruction's last uop (decode_uisa.sv).  B0: a
			       * re-run ICQ instruction goes alone into an empty ROB */
			      if((/*r_inflight*/t_rob_empty | (w_rob_only_open_flow & !t_gflow_ser)) &
				 (w_dq_head_whole | (t_gflow_ser & !t_uop.serializing_op)))
				begin
				   n_state = ALLOC_FOR_SERIALIZE;
				   n_ser_own = t_uop.serializing_op;
				end
			   end
			 else
			   begin
			      t_possible_to_alloc = !t_rob_full
						    && !t_uq_full
						    && !t_dq_empty;

			      t_alloc = !t_rob_full
					&& !t_uq_full
					&& !t_dq_empty
					&& t_enough_iprfs
					&& t_enough_fprfs
					&& t_enough_fcrprfs
					&& !r_oldest_first_pending
					&& !r_pending_fault;


			      t_alloc_two = t_alloc
					    && (t_uop.is_br ? !t_uop2.is_br : 1'b1)   /* one branch per cycle */
					    && !t_uop.oldest_first
					    && !t_uop2.serializing_op
					    && !t_uop2.oldest_first
					    && !t_dq_next_empty
					    && !t_rob_next_full
					    && !t_uq_next_full
					    && t_enough_next_iprfs
					    && t_enough_next_fprfs
					    && t_enough_next_fcrprfs;

			      //&& (t_uop2.op == NOP || t_uop2.op == J);
			   end // else: !if(t_uop.serializing_op && !t_dq_empty)
		      end // if (!t_dq_empty)
		    t_retire = t_rob_head_complete & !t_arch_fault & !w_flow_disc;
`ifdef SINGLE_RETIRE
		    /* Bug-hunt knob: force single (in-order, one-per-cycle) retirement.
		     * Two purposes: it halves the retire-PC ring (one record per row,
		     * no slot-2 entry to miss), and it BISECTS the bug -- if
		     * __split_vma still reproduces with dual retire off, the entire
		     * dual-retire path is exonerated. */
		    t_retire_two = 1'b0;
`else
		    t_retire_two = !t_rob_next_empty
				   /* trace: one at a time, from the instruction after
				    * the SR write that sets T (r_gsr_t) on */
				   & (r_tr_t == 2'd0) & (r_gsr_t == 2'd0)
		    		   & !t_rob_head.faulted
		    		   & !t_rob_next_head.faulted 				    
				   /* B5: a STOP's uop retires alone, at the head (the
				    * ACTIVE case above squashes everything behind it) */
				   & !t_rob_head.m68k_stop
				   & !t_rob_next_head.m68k_stop
		    		   & t_rob_head_complete
		    		   & t_rob_next_head_complete				    
				   /* one branch per cycle (the predictor/history update has one
				    * port), as rv64core.  Mispredicted ones are faulted and already
				    * excluded above, which covers the restart / drain paths. */
				   & (t_rob_head.is_br ? !t_rob_next_head.is_br : 1'b1)
				   /* an instruction's non-final uop (eoi clear: a
				    * writeback store's store) retires alone, so the
				    * instruction's final uop reports in slot 0 or behind an
				    * architectural retirement in slot 0.  A flow's first uop
				    * retires second (behind the head's instruction) only once
				    * the ICQ has its instruction whole, complete and
				    * unfaulted (w_icq_n_ok); it then commits as at the head.
				    * Only a store, though: the checker compares the registers
				    * and flags after every cycle with an architectural
				    * retirement (top.cc), so a non-final uop's register or
				    * flags write must not share a cycle with one. */
				   /* m68k mode: the checker (top.cc) compares after each slot
				    * that ends an instruction, before the other slot's writes,
				    * so any two uops pair: a non-final head with the rest of
				    * its (whole, complete: w_flow_wait) instruction, and a
				    * final head with the next instruction's first uop once
				    * that instruction is whole, complete and unfaulted
				    * (w_icq_n_ok).  A 68k instruction is about two uops, so
				    * this is most of the retire width. */
				   & (m68k_mode ?
				      (!t_rob_head.eoi | t_rob_next_head.eoi | w_icq_n_ok) :
				      (t_rob_head.eoi
				       & (t_rob_next_head.eoi |
					  (w_icq_n_ok & t_rob_next_head.is_store & !t_rob_next_head.valid_dst &
					   !t_rob_next_head.valid_bdst &
					   !t_rob_next_head.valid_flags_dst & !t_rob_next_head.valid_x_dst &
					   !t_rob_next_head.valid_u_dst))))
				   & !w_flow_disc
				   & !t_rob_next_head.is_ret
				   & !t_rob_next_head.is_call
				   & !t_rob_next_head.valid_fcr_dst 
				   & ~single_step;
`endif
		    /* non-trapping FP ops retiring this cycle: accumulate IEEE flags
		     * into FCSR.Flags and set Cause to the youngest's exceptions. */
		    if(t_retire & t_rob_head.fp_set_flags)
		      begin
			 core_fcsr_we = 1'b1;
			 core_fcsr_cause6 = r_fp_flags[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]];
			 core_fcsr_flags5 = r_fp_flags[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]][4:0];
		      end
		    if(t_retire_two & t_rob_next_head.fp_set_flags)
		      begin
			 core_fcsr_we = 1'b1;
			 core_fcsr_cause6 = r_fp_flags[r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0]];
			 core_fcsr_flags5 = core_fcsr_flags5 |
					    r_fp_flags[r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0]][4:0];
		      end
		 end // if (t_can_retire_rob_head)
	       else if(!t_dq_empty)
		 begin
		    if((t_uop.serializing_op | t_gflow_ser) && (t_rob_empty | (w_rob_only_open_flow & !t_gflow_ser)) &&
		       (w_dq_head_whole | (t_gflow_ser & !t_uop.serializing_op)))
		      begin
			 n_state =  ALLOC_FOR_SERIALIZE;
			 n_ser_own = t_uop.serializing_op;
		      end // if (t_uop.serializing_op)
		    else if(!t_uop.serializing_op & !t_gflow_ser)
		      begin
			 t_possible_to_alloc = !t_rob_full
					       && !t_uq_full
					       && !t_dq_empty;
			 
			 t_alloc = !t_rob_full
				   && !t_uop.serializing_op
				   && !t_uq_full
				   && !t_dq_empty
				   && t_enough_iprfs
				   && t_enough_fprfs
				   && t_enough_fcrprfs
				   && !r_oldest_first_pending
				   && !r_pending_fault;

			 t_alloc_two = t_alloc
				       && (t_uop.is_br ? !t_uop2.is_br : 1'b1)   /* one branch per cycle */
				       && !t_uop.oldest_first
				       && !t_uop2.serializing_op
				       && !t_uop2.oldest_first
				       && !t_dq_next_empty
				       && !t_rob_next_full
				       && !t_uq_next_full
				       && t_enough_next_iprfs
				       && t_enough_next_fprfs
				       && t_enough_next_fcrprfs;

		      end
		 end
	    end // case: ACTIVE
	  DRAIN:	    
	    begin
	       /* restart once non-memory ops have drained; dead memory ops are left in
		* flight and their responses dropped by color (was: r_rob_inflight == 0
		* && memq_empty, i.e. wait out every wrong-path miss) */
	       if(((r_rob_inflight & ~r_rob_is_mem) == 'd0) && !w_next_color_busy && t_divide_ready && w_drain_min_ok)
		 begin
		    //$display("%d : wait for drain and memq_empty  took  %d cycles",r_cycle, r_restart_cycles);		    
		    n_state = RAT;
`ifdef REPORT_FAULTS		    
		    $display(">>> restarting after fault at cycle %d", r_cycle);
`endif
		 end


	    end // case: DRAIN
	  EXCEPTION_DRAIN:
	    begin
	       //$display("memq_empty = %b, r_rob_inflight = %d",
	       //memq_empty, r_rob_inflight);
	       if(((r_rob_inflight & ~r_rob_is_mem) == 'd0) && !w_next_color_busy && t_divide_ready && w_drain_min_ok)
		 begin
		    n_state = RAT;
		 end
	    end
	  RAT:
	    begin
	       t_rat_copy = 1'b1;
	       t_clr_rob = 1'b1;
	       t_clr_dq = 1'b1;
	       n_machine_clr = 1'b0;
	       
	       if(r_m68k_stop_pend & r_tr_pend)
		 begin
		    /* a traced STOP does not stop */
		    t_tr_clr = 1'b1;
		    n_m68k_stop_pend = 1'b0;
		    n_state = WRITE_EPC;
		 end
	       else if(r_m68k_stop_pend)
		 begin
		    /* B5: the ROB, the decode queue and the RAT are clean (one
		     * cycle of this state); wait for the interrupt */
		    n_state = STOPPED;
		    n_m68k_stop_pend = 1'b0;
		    n_pending_fault = 1'b0;
		    n_ds_done = 1'b0;
		 end
	       else if(n_got_restart_ack)
		 begin
		    n_state = ACTIVE;
		    n_pending_fault = 1'b0;
		    n_ds_done = 1'b0;
		    t_restart_complete = 1'b1;
		 end
	    end
	  STOPPED:
	    begin
	       /* B5: a STOP retired; nothing is allocated (the front end may
		* decode past the STOP into the decode queue meanwhile: the
		* wake's restart and RAT clear it).  The wake: a level above the
		* committed mask (be_irq_level's test, the level the front end
		* takes: no gsr write is pending or being allocated here).
		* The restart at the pc after the STOP takes the interrupt
		* there first (restart_irq), which stacks that pc */
	       n_got_restart_ack = 1'b0;
	       if((m68k_ipl > r_gsr_i) | r_nmi_pend)
		 begin
		    n_restart_valid = 1'b1;
		    n_restart_irq = 1'b1;
		    n_restart_mc = 1'b0;
		    n_restart_why = RST_WHY_RESUME;
		    n_restart_head_ptr = r_rob_head_ptr[`LG_ROB_ENTRIES-1:0];
		    n_restart_src_is_indirect = 1'b0;
		    n_state = RAT;
		 end
	    end
	  ALLOC_FOR_SERIALIZE:
	    begin
	       /* CTC1 now takes an FCR dst, so the serialize path must check the
		* non-integer free lists too -- find_lowest_set_bit hands out index
		* 0 on an empty bank, i.e. physreg 0. */
	       t_alloc = !t_rob_full && !t_uq_full
			 && !t_dq_empty
			 && t_enough_iprfs
			 && t_enough_fprfs
			 && t_enough_fcrprfs;
	       /* a serialized flow (decode marks its first uop serializing: a flow
		* with a cas, uop.vh eoi) is allocated whole, one uop a
		* cycle, up to its last (eoi = 1), and nothing else: the
		* decode queue holds it whole (w_dq_head_whole) and nothing is
		* pushed outside ACTIVE.  Then the ROB is that one instruction */
	       n_state = (t_alloc & t_uop.eoi) ? WAIT_FOR_SERIALIZE_AND_RESTART : ALLOC_FOR_SERIALIZE;
	    end
	  WAIT_FOR_SERIALIZE_AND_RESTART:
	    begin
	       /* a SPARC flush makes earlier stores visible to instruction fetch: its
		* L1I line invalidate (and the refetch, whose fill probes the L1D)
		* waits for every older store to be written into the L1D -- an LSU
		* store slot frees only when the l1d has written it (st_done) */
	       if(!t_rob_head.eoi)
		 begin
		    /* the head is a non-final uop of the one instruction in the ROB:
		     * a serialized flow (r_ser_flow, allocated whole), or a flow whose
		     * last uop serializes (a cracked instruction's BTB false hit,
		     * decode_uisa.sv).  Commit by the ICQ's rules (ACTIVE).
		     * Unfaulted, the non-final uops retire here and the last uop at
		     * the head then restarts the front end and retires (ACTIVE) --
		     * the restart only refetches what follows the instruction,
		     * nothing else can retire between them.  Faulted, the
		     * instruction is discarded (a fault on the last uop: it restarts
		     * below, then traps in ACTIVE). */
		    if(t_rob_head_complete & (w_icq_h_ready | w_icq_h_xcpt))
		      begin
			 if(t_rob_head.faulted)
			   begin
			      n_machine_clr = 1'b1;
			      n_state = ARCH_FAULT;
			   end
			 else if(w_icq_h_xcpt)
			   begin
			      t_bump_rob_head = 1'b1;
			      /* MA: W5's partial-store commit (ACTIVE's w_flow_disc
			       * case) here too: a re-run ICQ instruction (B0 /
			       * MA, serialized) whose oldest fault is a guest
			       * access fault commits the stores before it -- a
			       * split store's bytes on the page before the one
			       * that faults, as q800sim keeps them */
			      t_disc_st_commit = m68k_mode & w_icq_h_gaf & t_rob_head.is_store &
						 (t_rob_head.opcode != S_CASA);
			   end
			 else
			   begin
			      t_retire = 1'b1;
			   end
		      end
		 end
	       else if(t_rob_head_complete & r_gflow_ser & !r_ser_own)
		 begin
		    /* B0: the last uop of a re-run ICQ instruction that does not
		     * serialize on its own: back to ACTIVE, which retires it (or
		     * takes its fault, or its mispredict) as ever.  No restart: the
		     * decode queue already holds what follows (a long flow's next
		     * chunk, the routine's next word) */
		    n_state = ACTIVE;
		 end
	       else if(t_rob_head_complete && !((t_rob_head.opcode == S_FLUSH) && w_lsu_st_pending))
		 begin
		    if(t_rob_head.is_cache | is_xflush(t_rob_head.opcode))
		      begin
`ifdef IRIX_CACHE_TRACE
			 $display("[cache] pc=%x act=%0d EA=%x",
				  t_rob_head.pc[31:0], t_rob_head.cache_act,
				  t_rob_head.data[31:0] & 32'h1fffffff);
`endif
			 /* CACHE op: D-side does a surgical per-line writeback of the
			  * addressed line to L2 (flush_cl at EA = rob.data); I-side
			  * invalidates the addressed L1I set (flush_line). Fake
			  * the completes of the caches we don't touch so CACHE_FLUSH's
			  * uniform all-three wait still fires. Restart afterward to
			  * refetch (mandatory once L1I is gone; harmless for D). */
			 if(t_rob_head.opcode == XFLUSH)
			   begin
			      /* injected whole-cache ext_flush: the whole L1D, and the
			       * sequencer chains the L2. */
			      n_flush_req_l1d = 1'b1;
			      n_l1i_flush_complete = 1'b1;          /* not flushing L1I */
			   end
			 else if(is_xflush(t_rob_head.opcode))
			   begin
			      /* injected page op (XPG_WBINV / XPG_INV) on the page latched with
			       * the request (one pending at a time).  The L1D walks the page line
			       * by line and carries each line to the L2 itself, so no L2 flush. */
			      n_flush_pg_req = 1'b1;
			      n_flush_cl_addr = w_xflush_addr;
			      n_flush_cl_inval = (t_rob_head.opcode == XPG_INV);
			      n_flush_pg_8k = 1'b0;
			      n_l1i_flush_complete = 1'b1;          /* not flushing L1I */
			      n_l2_flush_complete  = 1'b1;          /* the page walk covers the L2 */
			   end
			 else if(t_rob_head.cache_act == CA_UISA)
			   begin
			      /* uisa cpush / cinv (decode_uisa.sv): the L1D side and the L1I
			       * side at once (the L1I goes IDLE after its invalidate and
			       * fetches nothing until the restart, which waits for both, so
			       * the refetch sees the pushed data).  EA = rob.data, physical
			       * (no translation).  A cache not named fakes its complete. */
			      n_flush_cl_addr = t_rob_head.data[`M_WIDTH-1:0];
			      n_flush_cl_inval = !t_rob_head.ucache.push;
			      n_flush_discard = !t_rob_head.ucache.push;
`ifdef CPUSH_TO_DRAM
			      n_flush_to_l2 = 1'b0;
`else
			      n_flush_to_l2 = t_rob_head.ucache.push & t_rob_head.ucache.scope[1];   /* all (uisa scope 2 / 3) */
`endif
			      /* the 68040's page is TC.P's: 8 KB when set (Mac OS runs so) */
			      n_flush_pg_8k = g_mmu_regs.tc[14];
			      /* only a whole-L1D flush chains the L2 flush (core_l1d_l1i.sv),
			       * and not a push that stops at the L2 */
			      if(!(t_rob_head.ucache.dcache && t_rob_head.ucache.scope[1]) || n_flush_to_l2)
				begin
				   n_l2_flush_complete = 1'b1;
				end
			      else
				begin
				   /* (W5: wait for this flush's own L2 completion, not a
				    * stale one; see FLUSH_FOR_HALT's entry) */
				   n_l2_flush_complete = 1'b0;
				end
			      if(!t_rob_head.ucache.dcache)
				begin
				   n_l1d_flush_complete = 1'b1;
				end
			      else if(t_rob_head.ucache.scope == 2'd0)
				begin
				   /* FLUSH_CL: push = write back a dirty line (MEM_WB) and
				    * invalidate; cinv = drop the line, MEM_INVL (the L2 keeps
				    * memory's copy: a dirty L2 line goes to DRAM, not away) */
				   n_flush_cl_req = 1'b1;
				end
			      else if(t_rob_head.ucache.scope == 2'd1)
				begin
				   /* FLUSH_PG: the page's 256 lines (512 for an 8 KB page), the
				    * same per line */
				   n_flush_pg_req = 1'b1;
				end
			      else
				begin
				   /* FLUSH_CACHE: every L1D line (push: MEM_SW to the L2;
				    * cinv: drop, MEM_INVL), then the L2 flush */
				   n_flush_req_l1d = 1'b1;
				end
			      n_flush_l1i_scope = (t_rob_head.ucache.scope == 2'd3) ? 2'd2 : t_rob_head.ucache.scope;
			      if(!t_rob_head.ucache.icache)
				begin
				   n_l1i_flush_complete = 1'b1;
				end
			      else if(t_rob_head.ucache.scope == 2'd0)
				begin
				   n_flush_line_req_l1i = 1'b1;
				   n_flush_line_idx_l1i = t_rob_head.data[`LG_L1D_CL_LEN+`LG_L1I_NUM_SETS-1:`LG_L1D_CL_LEN];
				end
			      else
				begin
				   /* a page or more: the whole L1I (a superset) */
				   n_flush_req_l1i = 1'b1;
				end
			   end
			 else if((t_rob_head.cache_act == CA_D_LINE_WB) || (t_rob_head.cache_act == CA_D_LINE_INV))
			   begin
			      n_flush_cl_req  = 1'b1;
			      /* EA = base+offset, masked to a physical address (kseg0/kseg1
			       * unmapped: PA = VA & 0x1fffffff) so L1D can tag-match it and
			       * the L2 drop targets the right line. */
			      n_flush_cl_addr = t_rob_head.data[`M_WIDTH-1:0] & 32'h1fffffff;
			      n_flush_cl_inval = (t_rob_head.cache_act == CA_D_LINE_INV); /* drop, no WB */
			      n_l1i_flush_complete = 1'b1;          /* not flushing L1I */
			      n_l2_flush_complete  = 1'b1;          /* flush_cl bypasses the L2 flush */
			   end
			 else
			   begin
			      /* I-side op (Index/Hit Invalidate_I, Fill_I, Index tag ops, and
			       * the secondary-I ops r9999 routes here): invalidate the one L1I
			       * set the EA indexes, both ways -- a superset of what each op
			       * needs.  Was a whole-L1I flush per op: IRIX's
			       * __cache_wb_inval runs one op per 16B over a whole DMA buffer
			       * (userdma -> _bclean_caches), ~29% of all cycles under Doom. */
			      n_flush_line_req_l1i = 1'b1;
			      n_flush_line_idx_l1i = t_rob_head.data[`LG_L1D_CL_LEN+`LG_L1I_NUM_SETS-1:`LG_L1D_CL_LEN];
			      n_l1d_flush_complete = 1'b1;          /* not flushing L1D */
			      n_l2_flush_complete  = 1'b1;          /* no L2 work for an L1I line */
			   end
			 n_state = CACHE_FLUSH;
		      end
		    else
		      begin
			 t_clr_dq = 1'b1;
			 /* pc + 4, or rett's target.  A BTB false hit (BT_NOTBR,
			  * decode_uisa.sv) restarts at pc + 4 whatever its unit left in
			  * target_pc (mul/div completions leave 0). */
			 /* so does a serializing multiply / divide (rd = gsr: decode_uisa.sv),
			  * whose completion leaves target_pc 0 too */
			 /* and a serialized flow's last uop (a cas: r_ser_flow) */
			 n_restart_mc = t_rob_head.mc & !t_rob_head.insn_end;
			 n_restart_pc = ((t_rob_head.br_type == BT_NOTBR) | (t_rob_head.opcode == U_MUL) |
					 (t_rob_head.opcode == U_DIV) | r_ser_flow) ? t_rob_head.npc :
					t_rob_head.target_pc;
			 n_restart_src_pc = t_rob_head.pc;
			 n_restart_why = RST_WHY_SERIALIZE;
			 n_restart_head_ptr = r_rob_head_ptr[`LG_ROB_ENTRIES-1:0];
			 n_restart_src_is_indirect = 1'b0;
			 n_restart_valid = 1'b1;
			 n_pending_fault = 1'b0;
			 if(n_got_restart_ack)
			   begin
			      /* restart debug removed */
			      n_state = ACTIVE;
			   end
		      end
		 end
	    end
	  CACHE_FLUSH:
	    begin
	       /* hold until L1I, L1D and L2 flushes have all completed, then
		* restart at the CACHE op's sequential target (refetch the I-stream
		* now that L1I is empty). Mirrors WAIT_FOR_SERIALIZE_AND_RESTART.
		* NB: keep the latched completes asserted until the restart is
		* acked -- clearing them early drops the condition before the ack
		* and deadlocks. */
	       if(n_l1i_flush_complete && n_l1d_flush_complete && n_l2_flush_complete)
		 begin
		    t_clr_dq = 1'b1;
		    /* an injected ext_flush replaced the instruction at .pc: re-run it */
		    n_restart_pc = is_xflush(t_rob_head.opcode) ? t_rob_head.pc : t_rob_head.target_pc;
		    /* an xflush uop never has insn_end (fe.sv): it re-runs its uop */
		    n_restart_mc = t_rob_head.mc & !t_rob_head.insn_end;
		    n_restart_src_pc = t_rob_head.pc;
		    n_restart_why = RST_WHY_CACHE_FLUSH;
		    n_restart_head_ptr = r_rob_head_ptr[`LG_ROB_ENTRIES-1:0];
		    n_restart_src_is_indirect = 1'b0;
		    n_restart_valid = 1'b1;
		    n_pending_fault = 1'b0;
		    if(n_got_restart_ack)
		      begin
			 n_l1i_flush_complete = 1'b0;
			 n_l1d_flush_complete = 1'b0;
			 n_l2_flush_complete = 1'b0;
			 n_flush_discard = 1'b0;
			 n_flush_to_l2 = 1'b0;
			 if(is_xflush(t_rob_head.opcode))
			   begin
			      n_xflush_pend = 1'b0;
			      n_xflush_done = 1'b1;
			   end
			 n_state = ACTIVE;
		      end
		 end
	    end
	  FLUSH_FOR_HALT:
	    begin
	       //$display("%d : %b %b %b", r_cycle, n_l1i_flush_complete, n_l1d_flush_complete, n_l2_flush_complete);
	       if(n_l1i_flush_complete && n_l1d_flush_complete && n_l2_flush_complete)
		 begin
		    n_state = HALT;
		    n_got_break = r_pending_break;
		    n_got_bad_addr = r_pending_bad_addr;
		    n_got_ud = r_pending_ud;
		    n_pending_break = 1'b0;
		    n_pending_ud = 1'b0;
		    n_pending_bad_addr = 1'b0;
		    n_ready_for_resume = 1'b1;		    		    
		    n_l1i_flush_complete = 1'b0;
		    n_l1d_flush_complete = 1'b0;
		    n_l2_flush_complete = 1'b0;
		 end	       
	    end
	  HALT:
	    begin
	       if(resume)
		 begin
		    n_restart_pc = resume_pc;
		    n_restart_mc = 1'b0;
		    n_restart_src_pc = t_rob_head.pc;
		    n_restart_why = RST_WHY_RESUME;
		    n_restart_head_ptr = r_rob_head_ptr[`LG_ROB_ENTRIES-1:0];
		    n_restart_src_is_indirect = 1'b0;
		    n_restart_valid = 1'b1;
		    n_state = HALT_WAIT_FOR_RESTART;
		    n_got_break = 1'b0;
		    n_got_ud = 1'b0;
		    t_clr_dq = 1'b1;			    
		 end
	       else
		 begin
		    n_ready_for_resume = 1'b1;		    
		 end
	    end // case: HALT
	  HALT_WAIT_FOR_RESTART:
	    begin
	       n_pending_fault = 1'b0;
	       if(n_got_restart_ack)
		 begin
		    n_state = ACTIVE;
		 end
	    end
	  ARCH_FAULT:
	    begin
	       /* a fault at the ROB head: the faulting instruction does not retire.
		* In m68k mode an assist / access fault / flow re-run / misaligned
		* re-run restarts (WRITE_EPC); anything else halts. */
	       /* the faulting instruction's pc (the ICQ: with discarded earlier uops
		* the head is the oldest faulting uop of the instruction, and every
		* uop of a flow carries the instruction's pc) */
	       n_epc = t_rob_head.pc;
	       t_bump_rob_head = 1'b1;
	       if(w_m68k_assist | w_m68k_afault | w_m68k_gflow | w_m68k_misal | w_m68k_aerr)
		 begin
		    n_state = WRITE_EPC;
		 end
	       else
		 begin
		    /* write the dirty L1D (the L2 chains its own flush, as for
		     * XFLUSH) back before halting, so memory holds the final
		     * state; the L1I holds nothing dirty */
		    n_pending_break = 1'b1;
		    n_flush_req_l1d = 1'b1;
		    n_l1i_flush_complete = 1'b1;
		    /* (W5: drop a stale L2 completion: the L2 also answers an
		     * L1I-only flush -- CINV / CPUSH of the I-cache, which does not
		     * wait for it -- and the pulse latched in ACTIVE let a later
		     * halt stop before its own L2 write-back, so the memory compare
		     * saw old memory: afaultcf_99905) */
		    n_l2_flush_complete = 1'b0;
		    n_state = FLUSH_FOR_HALT;
		 end
	    end
	  WRITE_EPC:
	    begin
	       
	       n_machine_clr = 1'b1;
	       
	       /* a 68k assist (m68k mode): the trapped instruction itself, which
		* the front end then runs through millicode */
	       /* B0, an uncached access in a flow: the faulting ICQ instruction
		* itself (its uop's pc: the 68k pc of a PLA flow or long flow, the
		* millicode pc of a routine's word), serialized (r_gflow_ser) */
	       n_restart_pc = r_exc_gflow ? r_trap_upc : r_trap_pc;
	       n_restart_mc = r_exc_gflow & r_trap_umc;
	       n_restart_src_pc = 'd0;
	       n_restart_why = RST_WHY_EXCEPTION;
	       n_restart_head_ptr = r_rob_head_ptr[`LG_ROB_ENTRIES-1:0];
	       n_restart_src_is_indirect = 1'b0;
	       n_restart_valid = 1'b1;

	       n_got_break = 1'b0;
	       n_got_ud = 1'b0;
	       t_clr_dq = 1'b1;
	       n_ds_done = 1'b1;	       
	       n_state = EXCEPTION_DRAIN;
	    end
	  DEAD:
	    begin
	       n_state = DEAD;
	    end
	  default:
	    begin
	    end
	endcase // unique case (r_state)

	if(t_clr_rob)
	  n_oldest_first_pending = 1'b0;
	else if((t_retire && t_rob_head.oldest_first) ||
		(t_retire_two && t_rob_next_head.oldest_first))
	  n_oldest_first_pending = 1'b0;
	else if(t_alloc && t_uop.oldest_first)
	  n_oldest_first_pending = 1'b1;
     end // always_comb
   
      
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_rob_head_ptr <= 'd0;
	     r_rob_tail_ptr <= 'd0;
	     r_rob_next_head_ptr <= 'd1;
	     r_rob_next_tail_ptr <= 'd1;
	  end
	else
	  begin
	     r_rob_head_ptr <= n_rob_head_ptr;
	     r_rob_tail_ptr <= n_rob_tail_ptr;
	     r_rob_next_head_ptr <= n_rob_next_head_ptr;
	     r_rob_next_tail_ptr <= n_rob_next_tail_ptr;
	  end
     end // always_ff@ (posedge clk)



   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_fcr_alloc_rat <= 'd0;
	     r_fcr_retire_rat <= 'd0;
	  end
	else
	  begin
	     r_fcr_alloc_rat <= t_rat_copy ? r_fcr_retire_rat : n_fcr_alloc_rat;
	     r_fcr_retire_rat <= n_fcr_retire_rat;
	  end
     end

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_icc_alloc_rat <= 'd0;
	     r_icc_retire_rat <= 'd0;
	  end
	else
	  begin
	     r_icc_alloc_rat <= t_rat_copy ? r_icc_retire_rat : n_icc_alloc_rat;
	     r_icc_retire_rat <= n_icc_retire_rat;
	  end
     end // always_ff@ (posedge clk)

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_x_alloc_rat <= 'd0;
	     r_x_retire_rat <= 'd0;
	     r_u_alloc_rat <= 'd0;
	     r_u_retire_rat <= 'd0;
	  end
	else
	  begin
	     r_x_alloc_rat <= t_rat_copy ? r_x_retire_rat : n_x_alloc_rat;
	     r_x_retire_rat <= n_x_retire_rat;
	     r_u_alloc_rat <= t_rat_copy ? r_u_retire_rat : n_u_alloc_rat;
	     r_u_retire_rat <= n_u_retire_rat;
	  end
     end // always_ff@ (posedge clk)
`ifdef VERILATOR
   /* how often a flag writer waited for a free NZVC / X version (uop at the
    * head of the decode queue, rename otherwise able to go) */
   logic [63:0] r_icc_full_cycles, r_x_full_cycles;
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_icc_full_cycles <= 'd0;
	     r_x_full_cycles <= 'd0;
	  end
	else if(!t_dq_empty && (r_state == ACTIVE))
	  begin
	     r_icc_full_cycles <= r_icc_full_cycles + {63'd0, t_uop.flags_dst_valid && (r_icc_prf_free == 'd0)};
	     r_x_full_cycles <= r_x_full_cycles + {63'd0, t_uop.x_dst_valid && (r_x_prf_free == 'd0)};
	  end
     end
   final
     begin
	$display("[FLAGS] rename waited for a free version: NZVC %0d cycles, X %0d cycles",
		 r_icc_full_cycles, r_x_full_cycles);
     end
   /* S7: the per-cycle allocation / retirement mix (uops a cycle: 0, 1, 2),
    * and the uops with a folded base update (uop.vh bdst) retired */
   logic [63:0] r_mix_alloc[3], r_mix_retire[3], r_mix_bdst_retired;
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     for(integer i = 0; i < 3; i = i + 1)
	       begin
		  r_mix_alloc[i] <= 'd0;
		  r_mix_retire[i] <= 'd0;
	       end
	     r_mix_bdst_retired <= 'd0;
	  end
	else
	  begin
	     r_mix_alloc[{1'b0, t_alloc} + {1'b0, t_alloc_two}] <= r_mix_alloc[{1'b0, t_alloc} + {1'b0, t_alloc_two}] + 'd1;
	     r_mix_retire[{1'b0, t_retire} + {1'b0, t_retire_two}] <= r_mix_retire[{1'b0, t_retire} + {1'b0, t_retire_two}] + 'd1;
	     r_mix_bdst_retired <= r_mix_bdst_retired + {63'd0, t_retire & t_rob_head.valid_bdst} +
				   {63'd0, t_retire_two & t_rob_next_head.valid_bdst};
	  end
     end
   final
     begin
	$display("[MIX] cycles allocating 0/1/2 uops: %0d %0d %0d; retiring 0/1/2: %0d %0d %0d; folded base updates retired %0d",
		 r_mix_alloc[0], r_mix_alloc[1], r_mix_alloc[2], r_mix_retire[0], r_mix_retire[1], r_mix_retire[2],
		 r_mix_bdst_retired);
     end
   /* the checker's view of the committed flags (top.cc): the retired NZVC, X
    * and u versions, read in exec.sv's mirrors of r_icc_prf / r_x_prf / r_u_prf */
   /* the checker's view of ICQ boundaries (top.cc): the cycle's last retired
    * uop leaves its ICQ instruction open (an instruction that has begun to
    * retire is complete and unfaulted: no restart lands inside it, so the
    * m68k PNR probe waits for its end) */
   import "DPI-C" function void rtl_icq_open(input int open);
   always_ff@(posedge clk)
     begin
	if(!reset && t_retire)
	  begin
	     rtl_icq_open((t_retire_two ? !t_rob_next_head.eoi : !t_rob_head.eoi) ? 1 : 0);
	  end
     end
   import "DPI-C" function void flags_rrat_wr(input int icc0, input int x0, input int u0,
					      input int icc, input int x, input int u);
   /* the versions after slot 0 alone: the checker compares there when slot 0
    * ends a 68k instruction and slot 1 begins the next */
   wire [`LG_ICC_PRF_ENTRIES-1:0] w_icc_rrat0 = (t_retire & t_rob_head.valid_flags_dst) ? t_rob_head.icc_pdst : r_icc_retire_rat;
   wire [`LG_X_PRF_ENTRIES-1:0]   w_x_rrat0   = (t_retire & t_rob_head.valid_x_dst) ? t_rob_head.x_pdst : r_x_retire_rat;
   wire [`LG_U_PRF_ENTRIES-1:0]   w_u_rrat0   = (t_retire & t_rob_head.valid_u_dst) ? t_rob_head.u_pdst : r_u_retire_rat;
   always_ff@(posedge clk)
     begin
	if(!reset && ((n_icc_retire_rat != r_icc_retire_rat) || (n_x_retire_rat != r_x_retire_rat) ||
		      (n_u_retire_rat != r_u_retire_rat)))
	  begin
	     flags_rrat_wr(32'(w_icc_rrat0), 32'(w_x_rrat0), 32'(w_u_rrat0),
			   32'(n_icc_retire_rat), 32'(n_x_retire_rat), 32'(n_u_retire_rat));
	  end
     end
`endif

   /* per entry: a reset loop over 136 (256) unpacked entries is past what
    * Verilator unrolls */
   generate
      for(genvar i = 0; i < N_INT_ARCH; i = i + 1)
	begin : int_rat
	   always_ff@(posedge clk)
	     begin
		if(reset)
		  begin
		     r_alloc_rat[i] <= reset_preg(i);
		     r_retire_rat[i] <= reset_preg(i);
		  end
		else
		  begin
		     r_alloc_rat[i] <= t_rat_copy ? r_retire_rat[i] : n_alloc_rat[i];
		     r_retire_rat[i] <= n_retire_rat[i];
		  end
	     end // always_ff@ (posedge clk)
	end // block: int_rat
   endgenerate

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     for(logic [`LG_PRF_ENTRIES-1:0] i_rat = 'd0; i_rat < 'd32; i_rat = i_rat + 'd1)
	       begin
		  /* only the even arch indices are used (decode_sparc.sv fidx): an
		   * odd slot aliases its even neighbour and takes no register */
		  r_fp_alloc_rat[i_rat[4:0]] <= {i_rat[`LG_PRF_ENTRIES-1:1], 1'b0};
		  r_fp_retire_rat[i_rat[4:0]] <= {i_rat[`LG_PRF_ENTRIES-1:1], 1'b0};
	       end
	  end
	else
	  begin
	     r_fp_alloc_rat <= t_rat_copy ? r_fp_retire_rat : n_fp_alloc_rat;
	     r_fp_retire_rat <= n_fp_retire_rat;
	  end
     end // always_ff@ (posedge clk)
`ifdef VERILATOR
   always_ff@(posedge clk)
     begin
	if(!reset)
	  begin
	     for(integer i = 0; i < 32; i = i + 2)
	       begin
		  if(n_fp_retire_rat[i] != r_fp_retire_rat[i])
		    begin
		       fp_rrat_wr(i, 32'(n_fp_retire_rat[i]));
		    end
	       end
	  end
     end // always_ff@ (posedge clk)
`endif

   // always_ff@(negedge clk)
   //   begin
   // 	if(t_alloc) $display("alloc1 %x at cycle %d of type %d, monitor=%b", t_uop.pc, r_cycle, t_uop.op, t_uop.op == MONITOR);
   // 	if(t_alloc_two) $display("alloc2 %x at cycle %d of type %d, monitor=%b", t_uop2.pc, r_cycle, t_uop2.op, t_uop2.op == MONITOR);
   //   end
   // 	if(n_state == ACTIVE && r_state == RAT)
   // 	  begin
   // 	     $display("RESTART COMPLETE at cycle %d", r_cycle);
   // 	  end
   // 	if(t_uop.pc == 'h20d2c && t_uop.srcA_valid)
   // 	  begin
   // 	     $display("at %d, pc %x SLL with lsrcA = %d, psrcA = %d, uuid = %d", 
   // 		      r_cycle, t_alloc_uop.pc, t_uop.srcA, t_alloc_uop.srcA, t_alloc_uop.fetch_cycle);
   // 	  end
   // 	if(t_uop2.pc == 'h20d2c && t_uop2.srcA_valid)
   // 	  begin
   // 	     $display("at %d, pc %x SLL with lsrcA = %d, psrcA = %d, uuid = %d", 
   // 		      r_cycle, t_alloc_uop2.pc, t_uop2.srcA, t_alloc_uop2.srcA, t_alloc_uop.fetch_cycle);
   // 	  end
   // 	if(t_uop.pc == 'h20d28 && t_uop.srcA_valid)
   // 	  begin
   // 	     $display("at %d, pc %x dst %d with lsrcA = %d, psrcA = %d, uuid = %d", 
   // 		      r_cycle, t_alloc_uop.pc, t_alloc_uop.dst, t_uop.srcA, t_alloc_uop.srcA, t_alloc_uop.fetch_cycle);
   // 	  end
   // 	if(t_uop2.pc == 'h20d28 && t_uop2.srcA_valid)
   // 	  begin
   // 	     $display("at %d, pc %x dst %d with lsrcA = %d, psrcA = %d, uuid = %d", 
   // 		      r_cycle, t_alloc_uop2.pc, t_alloc_uop2.dst, t_uop2.srcA, t_alloc_uop2.srcA, t_alloc_uop.fetch_cycle);
   // 	  end
	
   //   end

   
   always_comb
     begin
	n_alloc_rat = r_alloc_rat;
	t_rat_wr1 = 1'b0;
	n_icc_alloc_rat = r_icc_alloc_rat;
	n_x_alloc_rat = r_x_alloc_rat;
	n_u_alloc_rat = r_u_alloc_rat;
	n_fcr_alloc_rat = r_fcr_alloc_rat;
	n_fp_alloc_rat = r_fp_alloc_rat;
	
	t_alloc_uop = t_uop;
	t_alloc_uop2 = t_uop2;
`ifdef VERILATOR
	t_alloc_uop.clear_id = r_clear_cnt;
	t_alloc_uop2.clear_id = r_clear_cnt;
`endif
	
	if(t_uop.srcA_valid)
	  begin
	     t_alloc_uop.srcA = w_rat_rd0;
	  end
	if(t_uop.srcB_valid)
	  begin
	     t_alloc_uop.srcB = w_rat_rd1;
	  end
	/* FP sources: looked up in the FP RAT (mutually exclusive with the int valids above) */
	if(t_uop.fp_srcA_valid)
	  t_alloc_uop.srcA = r_fp_alloc_rat[t_uop.srcA[4:0]];
	if(t_uop.fp_srcB_valid)
	  t_alloc_uop.srcB = r_fp_alloc_rat[t_uop.srcB[4:0]];
	if(t_uop.srcD_valid)
	  begin
	     t_alloc_uop.srcD = w_rat_rd3;   /* slot 2's port (allocates alone) */
	  end
	/* an icc reader takes the youngest icc version (srcC carries nothing) */
	if(t_uop.flags_src_valid)
	  begin
	     t_alloc_uop.icc_src = r_icc_alloc_rat;
	     t_alloc_uop.srcC_valid = 1'b0;
	  end
	else if(t_uop.srcC_valid)
	  begin
	     t_alloc_uop.srcC = w_rat_rd2;   /* slot 2's port (allocates alone) */
	  end
	if(t_uop.fp_srcC_valid)
	  t_alloc_uop.srcC = r_fp_alloc_rat[t_uop.srcC[4:0]];
	if(t_uop.x_src_valid)
	  begin
	     t_alloc_uop.x_src = r_x_alloc_rat;
	  end
	if(t_uop.u_src_valid)
	  begin
	     t_alloc_uop.u_src = r_u_alloc_rat;
	  end

		if(t_uop.fcr_src_valid)
	  begin
	     t_alloc_uop.fcr_src = r_fcr_alloc_rat;
	  end

	//2nd uop begins here
	if(t_uop2.srcA_valid)
	  begin
	     t_alloc_uop2.srcA = (t_uop.dst_valid && (t_uop.dst != 'd0) && (t_uop2.srcA == t_uop.dst)) ?
				 n_prf_entry :
				 (t_uop.bdst_valid && (t_uop2.srcA == t_uop.bdst)) ? n_prf_bentry : w_rat_rd2;
	  end
	if(t_uop2.srcB_valid )
	  begin
	     t_alloc_uop2.srcB = (t_uop.dst_valid && (t_uop.dst != 'd0) && (t_uop2.srcB == t_uop.dst)) ?
				 n_prf_entry :
				 (t_uop.bdst_valid && (t_uop2.srcB == t_uop.bdst)) ? n_prf_bentry : w_rat_rd3;
	  end
	/* FP sources for slot 1, with bypass from a slot-0 FP dst */
	if(t_uop2.fp_srcA_valid)
	  t_alloc_uop2.srcA = (t_uop.fp_dst_valid && (t_uop2.srcA[4:0] == t_uop.dst[4:0])) ?
			      n_fp_prf_entry : r_fp_alloc_rat[t_uop2.srcA[4:0]];
	if(t_uop2.fp_srcB_valid)
	  t_alloc_uop2.srcB = (t_uop.fp_dst_valid && (t_uop2.srcB[4:0] == t_uop.dst[4:0])) ?
			      n_fp_prf_entry : r_fp_alloc_rat[t_uop2.srcB[4:0]];
	/* slot 2 never renames srcD / srcC from the GPRs: such a uop allocates alone,
	 * from slot 1 */
	if(t_uop2.flags_src_valid)
	  begin
	     t_alloc_uop2.icc_src = t_uop.flags_dst_valid ? w_icc_entry : r_icc_alloc_rat;
	     t_alloc_uop2.srcC_valid = 1'b0;
	  end
	if(t_uop2.x_src_valid)
	  begin
	     t_alloc_uop2.x_src = t_uop.x_dst_valid ? w_x_entry : r_x_alloc_rat;
	  end
	if(t_uop2.u_src_valid)
	  begin
	     t_alloc_uop2.u_src = t_uop.u_dst_valid ? w_u_entry : r_u_alloc_rat;
	  end

	if(t_uop2.fp_srcC_valid)
	  t_alloc_uop2.srcC = (t_uop.fp_dst_valid && (t_uop2.srcC[4:0] == t_uop.dst[4:0])) ?
			      n_fp_prf_entry : r_fp_alloc_rat[t_uop2.srcC[4:0]];

	/* FCR source for slot 1, with bypass from a slot-0 FCR dst */
	if(t_uop2.fcr_src_valid)
	  begin
	     t_alloc_uop2.fcr_src = t_uop.fcr_dst_valid ? n_fcr_prf_entry : r_fcr_alloc_rat;
	  end
	

	if(t_alloc)
	  begin
	     if(t_uop.dst_valid)
	       begin
		  /* a write to %g0 (cmp) gets a register but leaves %g0 mapped to p0 */
		  if(t_uop.dst != 'd0)
		    begin
		       n_alloc_rat[arch_idx(t_uop.dst)] = n_prf_entry;
		    end
		  t_alloc_uop.dst = n_prf_entry;
	       end
	     else if(t_uop.fcr_dst_valid)
	       begin
		  n_fcr_alloc_rat = n_fcr_prf_entry;
		  t_alloc_uop.fcr_dst = n_fcr_prf_entry;
	       end
	     else if(t_uop.fp_dst_valid)
	       begin
		  n_fp_alloc_rat[t_uop.dst[4:0]] = n_fp_prf_entry;
		  t_alloc_uop.dst = n_fp_prf_entry;
	       end
	     /* the flags beside (or without) rd: a uisa compare writes only NZVC */
	     if(t_uop.flags_dst_valid)
	       begin
		  n_icc_alloc_rat = w_icc_entry;
		  t_alloc_uop.icc_dst = w_icc_entry;
	       end
	     if(t_uop.x_dst_valid)
	       begin
		  n_x_alloc_rat = w_x_entry;
		  t_alloc_uop.x_dst = w_x_entry;
	       end
	     if(t_uop.u_dst_valid)
	       begin
		  n_u_alloc_rat = w_u_entry;
		  t_alloc_uop.u_dst = w_u_entry;
	       end

	     /* S7: the folded base update (a different arch register than dst) */
	     if(t_uop.bdst_valid)
	       begin
		  n_alloc_rat[{3'b101, t_uop.bdst[2:0]}] = n_prf_bentry;   /* (bdst is A0-A7, 40-47) */
		  t_alloc_uop.bdst = n_prf_bentry;
	       end

	     t_alloc_uop.rob_ptr = r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0];
	  end // if (t_alloc)

	if(t_alloc_two)
	  begin
	     if(t_uop2.dst_valid)
	       begin
		  if(t_uop2.dst != 'd0)
		    begin
		       t_rat_wr1 = 1'b1;
		    end
		  t_alloc_uop2.dst = n_prf_entry2;
	       end
	     else if(t_uop2.fp_dst_valid)
	       begin
		  n_fp_alloc_rat[t_uop2.dst[4:0]] = n_fp_prf_entry;
		  t_alloc_uop2.dst = n_fp_prf_entry;
	       end
	     if(t_uop2.flags_dst_valid)
	       begin
		  n_icc_alloc_rat = w_icc_entry2;
		  t_alloc_uop2.icc_dst = w_icc_entry2;
	       end
	     if(t_uop2.x_dst_valid)
	       begin
		  n_x_alloc_rat = w_x_entry2;
		  t_alloc_uop2.x_dst = w_x_entry2;
	       end
	     if(t_uop2.u_dst_valid)
	       begin
		  n_u_alloc_rat = w_u_entry2;
		  t_alloc_uop2.u_dst = w_u_entry2;
	       end
	     t_alloc_uop2.rob_ptr = r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0];
	  end
	/* w_rat_op1 is the same select as the displaced-mapping read */
	if(t_rat_wr1)
	  begin
	     n_alloc_rat[w_rat_op1] = n_prf_entry2;
	  end
	/* S7: slot 2's folded base update, last (it is the youngest write) */
	if(t_alloc_two && t_uop2.bdst_valid)
	  begin
	     n_alloc_rat[{3'b101, t_uop2.bdst[2:0]}] = n_prf_bentry2;   /* (A0-A7) */
	     t_alloc_uop2.bdst = n_prf_bentry2;
	  end
	
     end // always_comb


   //always_ff@(negedge clk)
   //begin
   //$display("r_cycle %d : $v1 -> %d", r_cycle, n_alloc_rat[arch_idx('d3)]);
   //end
  
   always_comb
     begin
	n_retire_rat = r_retire_rat;
	t_rrat_wr0 = 1'b0;
	t_rrat_idx0 = 'd0;
	t_rrat_val0 = 'd0;
	t_rrat_wr1 = 1'b0;
	t_rrat_idx1 = 'd0;
	t_rrat_val1 = 'd0;
	t_rrat_wr2 = 1'b0;
	t_rrat_idx2 = 'd0;
	t_rrat_val2 = 'd0;
	t_rrat_wr3 = 1'b0;
	t_rrat_idx3 = 'd0;
	t_rrat_val3 = 'd0;
	n_icc_retire_rat = r_icc_retire_rat;
	n_x_retire_rat = r_x_retire_rat;
	n_u_retire_rat = r_u_retire_rat;
	n_fcr_retire_rat = r_fcr_retire_rat;
	n_fp_retire_rat = r_fp_retire_rat;
	
	
	
	t_free_fcr = 1'b0;
	t_free_fcr_ptr = 'd0;
	t_free_fp_reg = 1'b0;
	t_free_fp_reg_ptr = 'd0;
	t_free_fp_reg_two = 1'b0;
	t_free_fp_reg_two_ptr = 'd0;

	n_retire_fcr_prf_free = r_retire_fcr_prf_free;
	n_retire_fp_prf_free = r_retire_fp_prf_free;
	
	n_branch_pc = {{HI_EBITS{1'b0}}, 32'd0};
	n_branch_target = 'd0;
	n_branch_is_indirect = 1'b0;
	n_took_branch = 1'b0;
	n_branch_valid = 1'b0;
	n_branch_fault = 1'b0;
	n_branch_bpu_idx = 'd0;
	n_branch_type = BT_NONE;
	n_retire_frec = 6'd0;
	n_branch_npc = 'd0;
	n_branch_frec = 6'd0;
	n_branch_mc = 1'b0;
	if(t_retire)
	  begin
	     n_retire_frec = t_rob_head.frec;
	     if(t_retire_two && t_rob_next_head.frec[5])
	       begin
		  n_retire_frec = t_rob_next_head.frec;
	       end
	  end
	
	if(t_retire)
	  begin
	     /* the integer and icc free lists are updated below (w_ret0 / w_ret1) */
	     /* S7: a folded base update, the retire RAT's third and fourth
	      * ports (head, second slot) */
	     if(t_rob_head.valid_bdst)
	       begin
		  t_rrat_wr2 = 1'b1;
		  t_rrat_idx2 = arch_idx(t_rob_head.bldst);
		  t_rrat_val2 = t_rob_head.pbdst;
	       end
	     if(t_retire_two && t_rob_next_head.valid_bdst)
	       begin
		  t_rrat_wr3 = 1'b1;
		  t_rrat_idx3 = arch_idx(t_rob_next_head.bldst);
		  t_rrat_val3 = t_rob_next_head.pbdst;
	       end
	     if(t_rob_head.valid_dst)
	       begin
		  if(t_rob_head.ldst != 'd0)
		    begin
		       t_rrat_wr0 = 1'b1;
		       t_rrat_idx0 = arch_idx(t_rob_head.ldst);
		       t_rrat_val0 = t_rob_head.pdst;
		    end
	       end
	     else if(t_rob_head.valid_fcr_dst)
	       begin
		  t_free_fcr = 1'b1;
		  t_free_fcr_ptr = t_rob_head.old_pdst[`LG_FCR_PRF_ENTRIES-1:0];
		  n_fcr_retire_rat = t_rob_head.pdst[`LG_FCR_PRF_ENTRIES-1:0];
		  n_retire_fcr_prf_free[t_rob_head.pdst[`LG_FCR_PRF_ENTRIES-1:0]] = 1'b0;
		  n_retire_fcr_prf_free[t_rob_head.old_pdst[`LG_FCR_PRF_ENTRIES-1:0]] = 1'b1;
	       end
	     else if(t_rob_head.valid_fp_dst)
	       begin
		  t_free_fp_reg = 1'b1;
		  t_free_fp_reg_ptr = t_rob_head.old_pdst;
		  n_fp_retire_rat[t_rob_head.ldst[4:0]] = t_rob_head.pdst;
		  n_retire_fp_prf_free[t_rob_head.pdst[`LG_FP_PRF_ENTRIES-1:0]] = 1'b0;
		  n_retire_fp_prf_free[t_rob_head.old_pdst[`LG_FP_PRF_ENTRIES-1:0]] = 1'b1;
	       end
	     /* the flags, beside rd or alone */
	     if(t_rob_head.valid_flags_dst)
	       begin
		  n_icc_retire_rat = t_rob_head.icc_pdst;
	       end
	     if(t_rob_head.valid_x_dst)
	       begin
		  n_x_retire_rat = t_rob_head.x_pdst;
	       end
	     if(t_rob_head.valid_u_dst)
	       begin
		  n_u_retire_rat = t_rob_head.u_pdst;
	       end
	     if(t_retire_two && t_rob_next_head.valid_flags_dst)
	       begin
		  n_icc_retire_rat = t_rob_next_head.icc_pdst;
	       end
	     if(t_retire_two && t_rob_next_head.valid_x_dst)
	       begin
		  n_x_retire_rat = t_rob_next_head.x_pdst;
	       end
	     if(t_retire_two && t_rob_next_head.valid_u_dst)
	       begin
		  n_u_retire_rat = t_rob_next_head.u_pdst;
	       end

	     if(t_retire_two && t_rob_next_head.valid_dst)
	       begin
		  if(t_rob_next_head.ldst != 'd0)
		    begin
		       t_rrat_wr1 = 1'b1;
		       t_rrat_idx1 = arch_idx(t_rob_next_head.ldst);
		       t_rrat_val1 = t_rob_next_head.pdst;
		    end
	       end
	     else if(t_retire_two && t_rob_next_head.valid_fp_dst)
	       begin
		  t_free_fp_reg_two = 1'b1;
		  t_free_fp_reg_two_ptr = t_rob_next_head.old_pdst;
		  n_fp_retire_rat[t_rob_next_head.ldst[4:0]] = t_rob_next_head.pdst;
		  n_retire_fp_prf_free[t_rob_next_head.pdst[`LG_FP_PRF_ENTRIES-1:0]] = 1'b0;
		  n_retire_fp_prf_free[t_rob_next_head.old_pdst[`LG_FP_PRF_ENTRIES-1:0]] = 1'b1;
	       end

	     /* train on whichever retiring slot holds the branch (at most one branch
	      * retires per cycle -- see t_retire_two) */
	     n_branch_pc = t_next_head_br ? t_rob_next_head.pc : t_rob_head.pc;
	     n_branch_target = t_next_head_br ? t_rob_next_head.target_pc : t_rob_head.target_pc;
	     n_branch_is_indirect = t_next_head_br ? (t_rob_next_head.is_indirect && !t_rob_next_head.is_ret) :
				    (t_rob_head.is_indirect && !t_rob_head.is_ret);
	     n_took_branch = t_next_head_br ? t_rob_next_head.take_br : t_rob_head.take_br;
	     /* a BTB false hit (BT_NOTBR) reports too: the l1i drops the entry */
	     n_branch_valid = t_next_head_br ? t_rob_next_head.is_br :
			      (t_rob_head.is_br | (t_rob_head.br_type == BT_NOTBR));
	     n_branch_type = t_next_head_br ? t_rob_next_head.br_type : t_rob_head.br_type;
	     n_branch_fault = t_rob_head.faulted;
	     n_branch_bpu_idx = t_next_head_br ? t_rob_next_head.bpu_idx : t_rob_head.bpu_idx;
	     n_branch_npc = t_next_head_br ? t_rob_next_head.npc : t_rob_head.npc;
	     n_branch_frec = t_next_head_br ? t_rob_next_head.frec : t_rob_head.frec;
	     n_branch_mc = t_next_head_br ? t_rob_next_head.mc : t_rob_head.mc;
	  end // if (t_retire)
	/* in program order: the head's dst and base update (distinct arch
	 * registers), then the second slot's */
	if(t_rrat_wr0)
	  begin
	     n_retire_rat[t_rrat_idx0] = t_rrat_val0;
	  end
	if(t_rrat_wr2)
	  begin
	     n_retire_rat[{3'b101, t_rrat_idx2[2:0]}] = t_rrat_val2;   /* (a base update: A0-A7) */
	  end
	if(t_rrat_wr1)
	  begin
	     n_retire_rat[t_rrat_idx1] = t_rrat_val1;
	  end
	if(t_rrat_wr3)
	  begin
	     n_retire_rat[{3'b101, t_rrat_idx3[2:0]}] = t_rrat_val3;   /* (A0-A7) */
	  end
	
     end // always_comb
   
   
   always_comb
     begin
	t_rob_tail.faulted  = 1'b0;
	t_rob_tail.valid_dst  = 1'b0;
	t_rob_tail.valid_fcr_dst = 1'b0;
	t_rob_tail.valid_fp_dst = 1'b0;
	t_rob_tail.ldst  = 'd0;
	t_rob_tail.pdst  = 'd0;
	t_rob_tail.old_pdst  = 'd0;
	t_rob_tail.valid_flags_dst = 1'b0;
	t_rob_tail.icc_pdst = 'd0;
	t_rob_tail.old_icc_pdst = 'd0;
	t_rob_tail.valid_x_dst = 1'b0;
	t_rob_tail.x_pdst = 'd0;
	t_rob_tail.old_x_pdst = 'd0;
	t_rob_tail.valid_u_dst = 1'b0;
	t_rob_tail.u_pdst = 'd0;
	t_rob_tail.old_u_pdst = 'd0;
	t_rob_tail.valid_bdst = t_alloc & t_uop.bdst_valid;
	t_rob_tail.bldst = t_uop.bdst;
	t_rob_tail.pbdst = n_prf_bentry;
	t_rob_tail.old_pbdst = w_rat_bold0;
	/* renamed srcA + its arch name, for the retire trace's rename self-check */
	t_rob_tail.srcA_ptr  = t_alloc_uop.srcA;
	t_rob_tail.srcA_arch = t_uop.srcA;
	t_rob_tail.post_restart = r_post_restart_arm;
	t_rob_tail.pc = t_alloc_uop.pc;
	/* default to the fall-through (uop.vh npc) so a serializing op restarts
	 * there; branches overwrite this with the resolved target at completion (~1963). */
	t_rob_tail.npc = t_alloc_uop.npc;
	t_rob_tail.target_pc = t_alloc_uop.npc;

	t_rob_tail.is_call = t_alloc_uop.is_call;
	t_rob_tail.is_irq = t_alloc_uop.op == IRQ;
	t_rob_tail.is_ret = t_alloc_uop.is_ret;
	t_rob_tail.is_cache  = t_alloc_uop.is_cache;
	t_rob_tail.cache_act = t_alloc_uop.cache_act;
	t_rob_tail.ucache = t_alloc_uop.ucache;
	t_rob_tail.is_indirect = (t_alloc_uop.br_type == BT_IND);
	t_rob_tail.br_type = t_alloc_uop.br_type;
	
	t_rob_tail.is_ii = 1'b0;
	t_rob_tail.is_fpe = 1'b0;
	t_rob_tail.fp_set_flags = 1'b0;
	t_rob_tail.overflow = 1'b0;
	t_rob_tail.trap = 1'b0;
	
	t_rob_tail.is_bad_addr = 1'b0;
	t_rob_tail.mmu = '0;
	t_rob_tail.is_bus_err = 1'b0;
	t_rob_tail.take_br = 1'b0;
	t_rob_tail.br_go = 1'b0;
	t_rob_tail.is_br = t_alloc_uop.is_br;
	t_rob_tail.is_store = is_store(t_alloc_uop.op);

	
	t_rob_tail.data = 'd0;
	t_rob_tail.opcode = t_alloc_uop.op;
	t_rob_tail.bpu_idx = t_alloc_uop.bpu_idx;
	t_rob_tail.frec = t_alloc_uop.frec;
	t_rob_tail.br_pred = t_alloc_uop.br_pred;
	t_rob_tail.oldest_first = t_uop.oldest_first;
	t_rob_tail.eoi = t_alloc_uop.eoi;
	t_rob_tail.mc = t_alloc_uop.mc;
	t_rob_tail.insn_end = t_alloc_uop.insn_end;
	t_rob_tail.m68k_stop = t_alloc_uop.m68k_stop;
	t_rob_tail.t0_trc = t_alloc_uop.t0_trc;
	t_rob_tail.t0_br = t_alloc_uop.t0_br;
	t_rob_tail.mis = t_alloc_uop.mis;
	
	t_rob_next_tail.faulted  = 1'b0;
	t_rob_next_tail.valid_dst  = 1'b0;
	t_rob_next_tail.valid_fcr_dst = 1'b0;
	t_rob_next_tail.valid_fp_dst = 1'b0;
	t_rob_next_tail.ldst  = 'd0;
	t_rob_next_tail.pdst  = 'd0;
	t_rob_next_tail.old_pdst  = 'd0;
	t_rob_next_tail.valid_flags_dst = 1'b0;
	t_rob_next_tail.icc_pdst = 'd0;
	t_rob_next_tail.old_icc_pdst = 'd0;
	t_rob_next_tail.valid_x_dst = 1'b0;
	t_rob_next_tail.x_pdst = 'd0;
	t_rob_next_tail.old_x_pdst = 'd0;
	t_rob_next_tail.valid_u_dst = 1'b0;
	t_rob_next_tail.u_pdst = 'd0;
	t_rob_next_tail.old_u_pdst = 'd0;
	/* S7: slot 2's base update displaces slot 1's write of the same register */
	t_rob_next_tail.valid_bdst = t_alloc_two & t_uop2.bdst_valid;
	t_rob_next_tail.bldst = t_uop2.bdst;
	t_rob_next_tail.pbdst = n_prf_bentry2;
	t_rob_next_tail.old_pbdst = (t_uop.dst_valid && (t_uop.dst != 'd0) && (t_uop.dst == t_uop2.bdst)) ? n_prf_entry :
				    (t_uop.bdst_valid && (t_uop.bdst == t_uop2.bdst)) ? n_prf_bentry : w_rat_bold1;
	t_rob_next_tail.srcA_ptr  = t_alloc_uop2.srcA;
	t_rob_next_tail.srcA_arch = t_uop2.srcA;
	t_rob_next_tail.post_restart = r_post_restart_arm & ~t_alloc;
	t_rob_next_tail.pc = t_alloc_uop2.pc;
	t_rob_next_tail.npc = t_alloc_uop2.npc;
	t_rob_next_tail.target_pc = t_alloc_uop2.npc;
	t_rob_next_tail.opcode = t_alloc_uop2.op;
	t_rob_next_tail.is_call = t_alloc_uop2.is_call;
	t_rob_next_tail.is_irq = t_alloc_uop2.op == IRQ;
	
	t_rob_next_tail.is_ret = t_alloc_uop2.is_ret;
	t_rob_next_tail.is_cache = t_alloc_uop2.is_cache;
	t_rob_next_tail.cache_act = t_alloc_uop2.cache_act;
	t_rob_next_tail.ucache = t_alloc_uop2.ucache;
	t_rob_next_tail.is_indirect = (t_alloc_uop2.br_type == BT_IND);
	t_rob_next_tail.br_type = t_alloc_uop2.br_type;
	t_rob_next_tail.is_fpe = 1'b0;
	t_rob_next_tail.fp_set_flags = 1'b0;
	t_rob_next_tail.overflow = 1'b0;
	t_rob_next_tail.trap = 1'b0;
	
	t_rob_next_tail.is_ii = 1'b0;
	t_rob_next_tail.is_bad_addr = 1'b0;
	t_rob_next_tail.mmu = '0;
	t_rob_next_tail.is_bus_err = 1'b0;
	t_rob_next_tail.take_br = 1'b0;
	t_rob_next_tail.br_go = 1'b0;
	t_rob_next_tail.is_br = t_alloc_uop2.is_br;	
	t_rob_next_tail.is_store = is_store(t_alloc_uop2.op);
	
	t_rob_next_tail.data = 'd0;
	t_rob_next_tail.bpu_idx = t_alloc_uop2.bpu_idx;
	t_rob_next_tail.frec = t_alloc_uop2.frec;
	t_rob_next_tail.br_pred = t_alloc_uop2.br_pred;
	t_rob_next_tail.oldest_first = t_uop2.oldest_first;
	t_rob_next_tail.eoi = t_alloc_uop2.eoi;
	t_rob_next_tail.mc = t_alloc_uop2.mc;
	t_rob_next_tail.insn_end = t_alloc_uop2.insn_end;
	t_rob_next_tail.m68k_stop = t_alloc_uop2.m68k_stop;
	t_rob_next_tail.t0_trc = t_alloc_uop2.t0_trc;
	t_rob_next_tail.t0_br = t_alloc_uop2.t0_br;
	t_rob_next_tail.mis = t_alloc_uop2.mis;

`ifdef ENABLE_CYCLE_ACCOUNTING
	// unconditional defaults so the cycle fields never infer a latch (only assigned in if(t_alloc)/if(t_alloc_two) below)
	t_rob_tail.fetch_cycle = t_alloc_uop.fetch_cycle;
	t_rob_tail.alloc_cycle = r_cycle;
	t_rob_tail.complete_cycle = 'd0;
	t_rob_next_tail.fetch_cycle = t_alloc_uop2.fetch_cycle;
	t_rob_next_tail.alloc_cycle = r_cycle;
	t_rob_next_tail.complete_cycle = 'd0;
`endif
	
	if(t_alloc)
	  begin	     
`ifdef ENABLE_CYCLE_ACCOUNTING
	     t_rob_tail.fetch_cycle = t_alloc_uop.fetch_cycle;
	     t_rob_tail.alloc_cycle = r_cycle;
	     t_rob_tail.complete_cycle = 'd0;
`endif	     
	     if(t_uop.dst_valid)
	       begin
		  t_rob_tail.valid_dst = 1'b1;
		  /* this is correct, we do not want the renamed version */
		  t_rob_tail.ldst = t_uop.dst;
		  t_rob_tail.pdst = n_prf_entry;
		  t_rob_tail.old_pdst = w_rat_old0;
	       end
	     else if(t_uop.fcr_dst_valid)
	       begin
		  t_rob_tail.valid_fcr_dst = 1'b1;
		  t_rob_tail.pdst = {{(`LG_PRF_ENTRIES-`LG_FCR_PRF_ENTRIES){1'b0}}, n_fcr_prf_entry};
		  t_rob_tail.old_pdst = {{(`LG_PRF_ENTRIES-`LG_FCR_PRF_ENTRIES){1'b0}}, r_fcr_alloc_rat};
	       end
	     else if(t_uop.fp_dst_valid)
	       begin
		  t_rob_tail.valid_fp_dst = 1'b1;
		  t_rob_tail.ldst = t_uop.dst;
		  t_rob_tail.pdst = n_fp_prf_entry;
		  t_rob_tail.old_pdst = r_fp_alloc_rat[t_uop.dst[4:0]];
	       end
	     t_rob_tail.valid_flags_dst = t_uop.flags_dst_valid;
	     t_rob_tail.icc_pdst = w_icc_entry;
	     t_rob_tail.old_icc_pdst = r_icc_alloc_rat;
	     t_rob_tail.valid_x_dst = t_uop.x_dst_valid;
	     t_rob_tail.x_pdst = w_x_entry;
	     t_rob_tail.old_x_pdst = r_x_alloc_rat;
	     t_rob_tail.valid_u_dst = t_uop.u_dst_valid;
	     t_rob_tail.u_pdst = w_u_entry;
	     t_rob_tail.old_u_pdst = r_u_alloc_rat;
	     
	     if(t_fold_uop)
	       begin
`ifdef ENABLE_CYCLE_ACCOUNTING
		  t_rob_tail.complete_cycle = r_cycle;
`endif		  
		  if(t_uop.op == II)
		    begin
		       t_rob_tail.faulted = 1'b1;
		       t_rob_tail.is_ii = 1'b1;
		       /* (W6: a 68k instruction-fetch fault -- fe.sv's fault
			* uop, mmu FT_GUEST -- carries the faulting word's VA in
			* imm: the access-fault assist's address, as a data
			* fault's VA in data) */
		       t_rob_tail.data = (t_uop.mmu.fault && (t_uop.mmu.ft == FT_GUEST)) ? `MEM_WIDTH'({t_uop.jmp_imm, t_uop.imm}) :
					 `MEM_WIDTH'(t_uop.imm[7:0]);   /* the decode trap type */
		       t_rob_tail.mmu = t_uop.mmu;   /* an instruction_access_exception's FSR */
		    end
		  else if(t_uop.op == IRQ)
		    begin
		       t_rob_tail.faulted = 1'b1;
		    end
	       end
	     
	  end // if (t_alloc)


	if(t_alloc_two)
	  begin

	     
`ifdef ENABLE_CYCLE_ACCOUNTING
	     t_rob_next_tail.fetch_cycle = t_alloc_uop2.fetch_cycle;
	     t_rob_next_tail.alloc_cycle = r_cycle;
	     t_rob_next_tail.complete_cycle = 'd0;
`endif

	     if(t_uop2.dst_valid)
	       begin
		  t_rob_next_tail.valid_dst = 1'b1;
		  /* this is correct, we do not want the renamed version */
		  t_rob_next_tail.ldst = t_uop2.dst;
		  t_rob_next_tail.pdst = n_prf_entry2;
		  t_rob_next_tail.old_pdst = (t_uop.dst_valid && (t_uop.dst != 'd0) && (t_uop.dst == t_uop2.dst)) ?
					     t_rob_tail.pdst :
					     (t_uop.bdst_valid && (t_uop.bdst == t_uop2.dst)) ? n_prf_bentry : w_rat_old1;
	       end
	     else if(t_uop2.fp_dst_valid)
	       begin
		  t_rob_next_tail.valid_fp_dst = 1'b1;
		  t_rob_next_tail.ldst = t_uop2.dst;
		  t_rob_next_tail.pdst = n_fp_prf_entry;
		  t_rob_next_tail.old_pdst = (t_uop.fp_dst_valid && (t_uop.dst == t_uop2.dst)) ? t_rob_tail.pdst : r_fp_alloc_rat[t_uop2.dst[4:0]];
	       end
	     t_rob_next_tail.valid_flags_dst = t_uop2.flags_dst_valid;
	     t_rob_next_tail.icc_pdst = w_icc_entry2;
	     t_rob_next_tail.old_icc_pdst = t_uop.flags_dst_valid ? w_icc_entry : r_icc_alloc_rat;
	     t_rob_next_tail.valid_x_dst = t_uop2.x_dst_valid;
	     t_rob_next_tail.x_pdst = w_x_entry2;
	     t_rob_next_tail.old_x_pdst = t_uop.x_dst_valid ? w_x_entry : r_x_alloc_rat;
	     t_rob_next_tail.valid_u_dst = t_uop2.u_dst_valid;
	     t_rob_next_tail.u_pdst = w_u_entry2;
	     t_rob_next_tail.old_u_pdst = t_uop.u_dst_valid ? w_u_entry : r_u_alloc_rat;




	     if(t_fold_uop2)
	       begin
`ifdef ENABLE_CYCLE_ACCOUNTING
		  t_rob_next_tail.complete_cycle = r_cycle;
`endif		  
		  if(t_uop2.op == II)
		    begin
		       t_rob_next_tail.faulted = 1'b1;
		       t_rob_next_tail.is_ii = 1'b1;
		       t_rob_next_tail.data = (t_uop2.mmu.fault && (t_uop2.mmu.ft == FT_GUEST)) ? `MEM_WIDTH'({t_uop2.jmp_imm, t_uop2.imm}) :
					      `MEM_WIDTH'(t_uop2.imm[7:0]);   /* (W6: as lane 0) */
		       t_rob_next_tail.mmu = t_uop2.mmu;
		    end
		  else if(t_uop2.op == IRQ)
		    begin
		       t_rob_next_tail.faulted = 1'b1;
		    end
	       end // if (t_fold_uop2)
	  end // if (t_alloc_two)
	
	

	

     end // always_comb
   


   always_ff@(posedge clk)
     begin
	if(reset || t_clr_rob)
	  begin
	     r_rob_complete <= 'd0;
	     r_rob_sd_complete <= 'd0;
	     r_rob_is_mem <= 'd0;
	  end
	else
	  begin
	     if(t_alloc)
	       begin
		  r_rob_is_mem[r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= t_uop.is_mem;
		  r_rob_complete[r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= t_fold_uop;
		  /* must match exec.sv w_uop_has_sdata: an FP store's data operand is
		   * fp_srcB (srcB_valid=0).  Without the fp term sdc1/swc1 retired
		   * BEFORE their data half was read; the src physreg could then be
		   * freed + reallocated (find-lowest free list) to a younger load that
		   * sits behind the dataless graduated store in the L1D -> deadlock
		   * (an FP wedge), or to an op that completes -> wrong store data. */
		  /* a store waits for its data */
		  r_rob_sd_complete[r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= !(t_uop.is_mem & (t_uop.srcB_valid | (t_uop.fp_srcB_valid & t_uop.is_store)));
	       end
	     if(t_alloc_two)
	       begin
		  r_rob_is_mem[r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= t_uop2.is_mem;
		  r_rob_complete[r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= t_fold_uop2;
		  r_rob_sd_complete[r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= !(t_uop2.is_mem & (t_uop2.srcB_valid | (t_uop2.fp_srcB_valid & t_uop2.is_store)));
	       end
	     if(t_complete_valid_1)
	       begin
		  //$display("rob entry %d marked complete by port 1", t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:0]);
		  r_rob_complete[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:0]] <= t_complete_bundle_1.complete;
	       end
	     if(t_complete_valid_2)
	       begin
		  r_rob_complete[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:0]] <= t_complete_bundle_2.complete;
	       end
`ifdef ENABLE_ALU1
	     if(t_complete_valid_3)
	       begin
		  r_rob_complete[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:0]] <= t_complete_bundle_3.complete;
	       end
`endif

	     if(core_mem_rsp_valid)
	       begin
		  //$display("rob entry %d marked complete by mem port", core_mem_rsp.rob_ptr);
		  r_rob_complete[core_mem_rsp.rob_ptr] <= 1'b1;
	       end

	     if(t_core_store_data_ptr_valid)
	       begin
		  r_rob_sd_complete[t_core_store_data_ptr] <= 1'b1;
	       end
	  end
     end // always_ff@ (posedge clk)

   /* ---- the instruction completion queue (ICQ), implicit in the ROB
    * (declarations at ICQ_W; the commit rules at the retire state machine,
    * ACTIVE; uop.vh eoi) ----
    *
    * A flow's uops are contiguous in the ROB and there are at most `FLOW_MAX
    * of them (machine.vh; checked at allocation, FLOW LENGTH), so the head
    * instruction is entirely within the first FLOW_MAX ROB entries from the
    * head.  Three bits per ROB entry describe it: eoi (r_rob_eoi), an
    * architectural fault at completion (r_rob_xflt) and the complete bits.
    * They are rotated into a window of ICQ_W = FLOW_MAX + 1 entries, bit k
    * being ROB entry head + k: ICQ_W N:1 muxes, not a barrel shifter.  In it,
    *   v[k]     entry head + k is allocated (between head and tail)
    *   done[k]  it has completed (complete & sd_complete: both are set at
    *            allocation for a folded uop; sd_complete waits for a store's
    *            data) without an architectural
    *            fault
    *   flt[k]   it completed with an architectural fault (the classes
    *            t_arch_fault takes; a mispredict is not one; II and IRQ are
    *            set at allocation)
    *   end[k]   it ends its instruction (eoi = 1)
    * and with e the first k with v & end, the head instruction is bits 0..e
    * (h_in), the next instruction e+1 up to the next end (n_in):
    *   w_icq_h_closed  e exists: the instruction is fully allocated
    *   w_icq_h_ready   closed and done[0..e] all set
    *   w_icq_h_xcpt    any flt[0..e] (all of v if not closed); the first set
    *                   one is the oldest faulting uop: the head discards
    *                   (w_flow_disc) until it is that uop, flt[0]
    *   w_icq_n_ok      the next instruction is closed in the window and all
    *                   done -- the second retire slot's rule.  That slot takes
    *                   a flow's uop only behind a one-uop head instruction
    *                   (e = 0), so the next instruction is at most bits
    *                   1..FLOW_MAX: hence FLOW_MAX + 1.  With e > 0 the next
    *                   instruction may not fit and n_ok is merely 0.
    *   macro pc        the head uop's pc: every uop of a flow carries it
    *                   (checked at allocation, FLOW SPLIT)
    * Recovery empties the ROB, and with it the ICQ (r_icq_mid resets).
    *
    * (An alternative with no rotation: a full-width thermometer mask from the
    * head to the head instruction's end and a full-width AND-reduce of
    * done | ~mask.  Finding the end from the head is a full-width priority
    * search, though, so the short rotated window is cheaper.) */

   /* head + k (k < ROB_ENTRIES) */
   function automatic logic [`LG_ROB_ENTRIES:0] rob_ptr_add(input logic [`LG_ROB_ENTRIES:0] p, input logic [`LG_ROB_ENTRIES-1:0] k);
      logic [`LG_ROB_ENTRIES:0] t_idx;
      logic 			t_wrap;
      if(ROB_POW2)
	begin
	   return p + {1'b0, k};
	end
      t_idx = {1'b0, p[`LG_ROB_ENTRIES-1:0]} + {1'b0, k};
      t_wrap = (t_idx >= ROB_ENTRIES);
      if(t_wrap)
	begin
	   t_idx = t_idx - ROB_ENTRIES;
	end
      return {p[`LG_ROB_ENTRIES] ^ t_wrap, t_idx[`LG_ROB_ENTRIES-1:0]};
   endfunction // rob_ptr_add

   /* the rotation: window bit k is ROB entry head + k */
   always_comb
     begin
	logic [`LG_ROB_ENTRIES:0] t_p;
	logic [`LG_ROB_ENTRIES-1:0] t_i;
	logic 			    t_v;
	t_v = 1'b1;
	for(integer k = 0; k < ICQ_W; k = k + 1)
	  begin
	     t_p = rob_ptr_add(r_rob_head_ptr, `LG_ROB_ENTRIES'(k));
	     t_i = t_p[`LG_ROB_ENTRIES-1:0];
	     t_v = t_v & (t_p != r_rob_tail_ptr);
	     w_icq_v[k] = t_v;
	     w_icq_done[k] = r_rob_complete[t_i] & r_rob_sd_complete[t_i] & !r_rob_xflt[t_i];
	     w_icq_flt[k] = r_rob_xflt[t_i];
	     w_icq_gaf[k] = r_rob_gaf[t_i];
	     w_icq_mem[k] = r_rob_is_mem[t_i];
	     w_icq_sdw[k] = r_rob_complete[t_i] & !r_rob_sd_complete[t_i];
	     w_icq_end[k] = r_rob_eoi[t_i];
	  end
     end // always_comb

   /* the head instruction (h_in) and the next (n_in) in the window */
   always_comb
     begin
	logic t_hend, t_nend;
	t_hend = 1'b0;
	t_nend = 1'b0;
	for(integer k = 0; k < ICQ_W; k = k + 1)
	  begin
	     w_icq_h_in[k] = w_icq_v[k] & !t_hend;
	     w_icq_n_in[k] = w_icq_v[k] & t_hend & !t_nend;
	     t_nend = t_nend | (w_icq_v[k] & w_icq_end[k] & t_hend);
	     t_hend = t_hend | (w_icq_v[k] & w_icq_end[k]);
	  end
     end // always_comb

   always_comb
     begin
	logic [`LG_ROB_ENTRIES:0] t_p;
	head_insn_mask = 'd0;
	for(integer k = 0; k < ICQ_W; k = k + 1)
	  begin
	     t_p = rob_ptr_add(r_rob_head_ptr, `LG_ROB_ENTRIES'(k));
	     if(w_icq_h_in[k])
	       begin
		  head_insn_mask[t_p[`LG_ROB_ENTRIES-1:0]] = 1'b1;
	       end
	  end
     end
   assign w_icq_h_closed = |(w_icq_h_in & w_icq_end);
   assign w_icq_h_ready = w_icq_h_closed & (&(w_icq_done | ~w_icq_h_in));
   assign w_icq_h_xcpt = |(w_icq_h_in & w_icq_flt);
   /* W5: the head instruction's oldest faulting uop is a guest access fault */
   always_comb
     begin
	logic t_found;
	t_found = 1'b0;
	w_icq_h_gaf = 1'b0;
	for(integer k = 0; k < ICQ_W; k = k + 1)
	  begin
	     if(!t_found & w_icq_h_in[k] & w_icq_flt[k])
	       begin
		  w_icq_h_gaf = w_icq_gaf[k];
		  t_found = 1'b1;
	       end
	  end
     end
   assign w_icq_n_ok = (|(w_icq_n_in & w_icq_end)) & (&(w_icq_done | ~w_icq_n_in));
   /* the head is a flow's uop and the flow is neither whole and complete nor
    * known to have faulted: it cannot retire yet */
   assign w_flow_wait = !w_rob_empty & !t_rob_head.eoi & !w_icq_h_ready & !w_icq_h_xcpt;
   /* the head instruction has faulted and the head is not (yet) its oldest
    * faulting uop: the head leaves unretired (meaningful once the head is
    * complete) */
   assign w_flow_disc = !w_rob_empty & w_icq_h_xcpt & !w_icq_flt[0];
   /* the ROB holds nothing but the open (youngest, not fully allocated)
    * instruction's earlier uops: its last uop may serialize
    * (ALLOC_FOR_SERIALIZE).  Only the youngest instruction can be open, and
    * all of it is in the window. */
   assign w_rob_only_open_flow = !w_rob_empty & !w_icq_h_closed;

   /* a serialized flow (uop.vh eoi) is being allocated or is the one
    * instruction in the ROB: its last uop restarts at pc + 4 (a cas leaves no
    * target_pc; declared with the ICQ) */
   always_ff@(posedge clk)
     begin
	if(reset || !((r_state == ALLOC_FOR_SERIALIZE) || (r_state == WAIT_FOR_SERIALIZE_AND_RESTART)))
	  begin
	     r_ser_flow <= 1'b0;
	  end
	else if((r_state == ALLOC_FOR_SERIALIZE) && t_alloc && !t_uop.eoi)
	  begin
	     r_ser_flow <= 1'b1;
	  end
     end

   /* B0: the serialized re-run (declared with the ICQ) */
   always_comb
     begin
	n_gflow_ser = r_gflow_ser;
	n_gflow_68k = r_gflow_68k;
	t_gflow_ser = r_gflow_ser & !(r_gflow_68k & !t_dq_empty & t_uop.mc);
	if((t_retire & t_rob_head.eoi & t_rob_head.insn_end) |
	   (t_retire_two & t_rob_next_head.eoi & t_rob_next_head.insn_end))
	  begin
	     n_gflow_ser = 1'b0;
	  end
	/* U2: the uncached routine's first uop reached the dq head (ACTIVE, the
	 * ROB empty after the restart): the re-run is not serialized */
	if((r_state == ACTIVE) & r_gflow_ser & r_gflow_68k & !t_dq_empty & t_uop.mc)
	  begin
	     n_gflow_ser = 1'b0;
	  end
	if(!n_gflow_ser)
	  begin
	     n_gflow_68k = 1'b0;
	  end
	if(w_m68k_gflow | w_m68k_misal)
	  begin
	     n_gflow_ser = 1'b1;
	     n_gflow_68k = w_m68k_gflow & !t_rob_head.mc;
	  end
     end
   always_ff@(posedge clk)
     begin
	r_gflow_ser <= reset ? 1'b0 : n_gflow_ser;
	r_gflow_68k <= reset ? 1'b0 : n_gflow_68k;
	r_ser_own <= reset ? 1'b0 : n_ser_own;
     end
   /* exec.sv: the uops of a re-run ICQ instruction (the ROB holds nothing
    * else from ALLOC_FOR_SERIALIZE on) make their uncached accesses */
   assign gflow_ser = r_gflow_ser & ((r_state == ALLOC_FOR_SERIALIZE) | (r_state == WAIT_FOR_SERIALIZE_AND_RESTART));
   /* the l1d: in the re-run, the non-speculative point is the oldest uop of
    * the ICQ instruction that has not completed cleanly (an uncached access
    * goes only when every older uop of its instruction has completed without
    * a fault: program order, and no access past a fault the 68040 takes
    * first) */
   assign ser_order = r_gflow_ser & rob_one_insn;
   always_comb
     begin
	logic [`LG_ROB_ENTRIES:0] t_p;
	logic t_found;
	t_found = 1'b0;
	ser_first_ptr = r_rob_head_ptr[`LG_ROB_ENTRIES-1:0];
	for(integer k = 0; k < ICQ_W; k = k + 1)
	  begin
	     t_p = rob_ptr_add(r_rob_head_ptr, `LG_ROB_ENTRIES'(k));
	     if(!t_found & w_icq_v[k] & !w_icq_done[k])
	       begin
		  ser_first_ptr = t_p[`LG_ROB_ENTRIES-1:0];
		  t_found = 1'b1;
	       end
	  end
     end

   /* a committed instruction's later uops retire with nothing between them */
   always_comb
     begin
	n_icq_mid = r_icq_mid;
	if((t_retire | t_bump_rob_head) & t_rob_head.eoi)
	  begin
	     n_icq_mid = 1'b0;
	  end
	else if(t_retire & !t_rob_head.eoi)
	  begin
	     n_icq_mid = 1'b1;
	  end
	if(t_retire_two & !t_rob_next_head.eoi)
	  begin
	     n_icq_mid = 1'b1;
	  end
     end // always_comb

   always_ff@(posedge clk)
     begin
	r_icq_mid <= (reset || t_clr_rob) ? 1'b0 : n_icq_mid;
     end

   /* per ROB entry: eoi, and an architectural fault (the completion
    * ports that can report one: the ALU's II / overflow / trap, the FPU's
    * exception, the memory response's) */
   always_ff@(posedge clk)
     begin
	if(t_alloc)
	  begin
	     r_rob_eoi[r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= t_uop.eoi;
	  end
	if(t_alloc_two)
	  begin
	     r_rob_eoi[r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= t_uop2.eoi;
	  end
	if(t_complete_valid_1 && t_complete_bundle_1.faulted &&
	   (t_complete_bundle_1.is_ii | t_complete_bundle_1.overflow | t_complete_bundle_1.trap))
	  begin
	     r_rob_xflt[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:0]] <= 1'b1;
	  end
	if(t_complete_valid_2 && t_complete_bundle_2.faulted)   /* is_fpe */
	  begin
	     r_rob_xflt[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:0]] <= 1'b1;
	  end
	if(core_mem_rsp_valid && (core_mem_rsp.bad_addr | core_mem_rsp.bus_err | core_mem_rsp.mmu.fault))
	  begin
	     r_rob_xflt[core_mem_rsp.rob_ptr] <= 1'b1;
	     r_rob_m16w[core_mem_rsp.rob_ptr] <= core_mem_rsp.m16w;
	     r_rob_gaf[core_mem_rsp.rob_ptr] <= !core_mem_rsp.bad_addr &
						((core_mem_rsp.bus_err & m68k_mode) |
						 (!core_mem_rsp.bus_err & (core_mem_rsp.mmu.ft == FT_GUEST) &
						  ((core_mem_rsp.mmu.level == GFAULT_WALK) | (core_mem_rsp.mmu.level == GFAULT_WP))));
	  end
	if(t_alloc)
	  begin
	     r_rob_xflt[r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= (t_uop.op == II) | (t_uop.op == IRQ);
	     r_rob_gaf[r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= 1'b0;
	  end
	if(t_alloc_two)
	  begin
	     r_rob_xflt[r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= (t_uop2.op == II) | (t_uop2.op == IRQ);
	     r_rob_gaf[r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= 1'b0;
	  end
     end // always_ff@ (posedge clk)

`ifdef VERILATOR
   /* debug only: the commit rules, and that the window is wide enough.
    * Nothing of an instruction with a fault retires, and a flow's uop retires
    * only once its instruction is whole and complete (as head or second).
    * The oldest faulting uop of a faulted instruction is an architectural
    * fault, not a mispredict.  With FLOW_MAX uops in the ROB the head
    * instruction ends in the window, and so does the next behind a one-uop
    * head (FLOW LENGTH at allocation is the cause; this is the effect). */
   always_ff@(negedge clk)
     begin
	if(!reset && t_retire && (w_icq_h_xcpt || (!t_rob_head.eoi && !w_icq_h_ready)))
	  begin
	     $display("ICQ: pc %x retired a uop of an instruction that faulted (%b) or is incomplete, cycle %0d",
		      t_rob_head.pc, w_icq_h_xcpt, r_cycle);
	     $stop;
	  end
	if(!reset && t_retire_two && t_rob_head.eoi && !t_rob_next_head.eoi && !w_icq_n_ok)
	  begin
	     $display("ICQ: pc %x retired second, a uop of an instruction that is not ready, cycle %0d",
		      t_rob_next_head.pc, r_cycle);
	     $stop;
	  end
	if(!reset && (r_state == ACTIVE) && t_can_retire_rob_head && w_icq_h_xcpt && t_rob_head.faulted && !w_icq_flt[0])
	  begin
	     $display("ICQ: pc %x: the oldest faulting uop of a faulted instruction is a mispredict, cycle %0d", t_rob_head.pc, r_cycle);
	     $stop;
	  end
	if(!reset && !t_clr_rob && !w_flow_len_err &&
	   ((w_icq_v[`FLOW_MAX-1] && !w_icq_h_closed) ||
	    (w_icq_v[`FLOW_MAX] && w_icq_end[0] && !(|(w_icq_n_in & w_icq_end)))))
	  begin
	     $display("ICQ: an instruction at rob %0d does not end within FLOW_MAX = %0d uops, cycle %0d",
		      r_rob_head_ptr, `FLOW_MAX, r_cycle);
	     $stop;
	  end
     end // always_ff@ (negedge clk)
`endif
`ifdef VERILATOR
   /* debug only: the RAT/free-list restore reads the REGISTERED retire state, so a
    * retirement in the same cycle would be invisible to it (its pdst would come back
    * free while committed) */
   always_ff@(negedge clk)
     begin
	if(!reset && t_rat_copy && (t_retire || t_retire_two))
	  $display("[RATCOPYRETIRE] cyc=%0d state=%0d retire=%b retire_two=%b pc=%x", r_cycle, r_state, t_retire, t_retire_two, t_rob_head.pc);
     end
`endif
`ifdef VERILATOR
   /* debug only: in ACTIVE a completion must land on an entry that is in flight -- one
    * that is not came from a flushed path (during DRAIN these are routine and wiped by
    * the RAT clear).  NOTE: blind to a stale completion on a slot a NEW op already
    * occupies (it is in flight); exec's [STALEEXEC] epoch check covers that case. */
   always_ff@(negedge clk)
     begin
	if(!reset && !t_clr_rob && (r_state == ACTIVE) && t_complete_valid_1 && !r_rob_inflight[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:0]])
	  $display("[STALECOMPL] cyc=%0d port1 rob=%0d state=%0d", r_cycle, t_complete_bundle_1.rob_ptr, r_state);
	if(!reset && !t_clr_rob && (r_state == ACTIVE) && t_complete_valid_2 && !r_rob_inflight[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:0]])
	  $display("[STALECOMPL] cyc=%0d port2 rob=%0d state=%0d", r_cycle, t_complete_bundle_2.rob_ptr, r_state);
`ifdef ENABLE_ALU1
	if(!reset && !t_clr_rob && (r_state == ACTIVE) && t_complete_valid_3 && !r_rob_inflight[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:0]])
	  $display("[STALECOMPL] cyc=%0d port3 rob=%0d state=%0d", r_cycle, t_complete_bundle_3.rob_ptr, r_state);
	/* S8: an entry completes on exactly one port */
	if(!reset && t_complete_valid_3 &&
	   ((t_complete_valid_1 && (t_complete_bundle_1.rob_ptr == t_complete_bundle_3.rob_ptr)) ||
	    (t_complete_valid_2 && (t_complete_bundle_2.rob_ptr == t_complete_bundle_3.rob_ptr)) ||
	    (core_mem_rsp_valid && (core_mem_rsp.rob_ptr == t_complete_bundle_3.rob_ptr))))
	  begin
	     $display("[ALU1CMPL] cyc=%0d rob %0d completes on port 3 and another port", r_cycle, t_complete_bundle_3.rob_ptr);
	     $stop;
	  end
`endif
	if(!reset && !t_clr_rob && (r_state == ACTIVE) && core_mem_rsp_valid && !r_rob_inflight[core_mem_rsp.rob_ptr])
	  $display("[STALECOMPL] cyc=%0d mem rob=%0d state=%0d", r_cycle, core_mem_rsp.rob_ptr, r_state);
     end
`endif
   
   always_comb
     begin
	t_mrob_even_we = 1'b0;
	t_mrob_odd_we = 1'b0;
	t_mrob_even_addr = r_rob_tail_ptr[`LG_ROB_ENTRIES-1:1];
	t_mrob_odd_addr = r_rob_tail_ptr[`LG_ROB_ENTRIES-1:1];
	t_mrob_even_data = rob_to_mrob(t_rob_tail);
	t_mrob_odd_data = rob_to_mrob(t_rob_tail);
	if(!(reset || t_clr_rob))
	  begin
	     if(t_alloc)
	       begin
		  if(r_rob_tail_ptr[0])
		    begin
		       t_mrob_odd_we = 1'b1;
		    end
		  else
		    begin
		       t_mrob_even_we = 1'b1;
		    end
	       end
	     if(t_alloc_two)
	       begin
		  if(r_rob_next_tail_ptr[0])
		    begin
		       t_mrob_odd_we = 1'b1;
		       t_mrob_odd_addr = r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:1];
		       t_mrob_odd_data = rob_to_mrob(t_rob_next_tail);
		    end
		  else
		    begin
		       t_mrob_even_we = 1'b1;
		       t_mrob_even_addr = r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:1];
		       t_mrob_even_data = rob_to_mrob(t_rob_next_tail);
		    end
	       end
	  end
     end // always_comb

   always_ff@(posedge clk)
     begin
	if(t_mrob_even_we)
	  begin
	     r_mrob_even[t_mrob_even_addr] <= t_mrob_even_data;
	  end
	if(t_mrob_odd_we)
	  begin
	     r_mrob_odd[t_mrob_odd_addr] <= t_mrob_odd_data;
	  end
     end // always_ff@ (posedge clk)

   always_ff@(posedge clk)
     begin
	if(reset || t_clr_rob)
	  begin
	     for(integer i = 0; i < (ROB_ENTRIES/2); i=i+1)
	       begin
		  r_rob_even[i].faulted <= 1'b0;
		  r_rob_odd[i].faulted <= 1'b0;
	       end
	  end
	else
	  begin
	     if(t_alloc)
	       begin
		  if(r_rob_tail_ptr[0])
		    r_rob_odd[r_rob_tail_ptr[`LG_ROB_ENTRIES-1:1]] <= rob_to_crob(t_rob_tail);
		  else
		    r_rob_even[r_rob_tail_ptr[`LG_ROB_ENTRIES-1:1]] <= rob_to_crob(t_rob_tail);
`ifdef ENABLE_EXC_RING
		  r_fetch_insn[r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= t_alloc_uop.insn;
`endif
`ifdef VERILATOR
		  r_rob_raw_insn[r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= t_alloc_uop.raw_insn;
`endif
	       end
	     if(t_alloc_two)
	       begin
		  if(r_rob_next_tail_ptr[0])
		    r_rob_odd[r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:1]] <= rob_to_crob(t_rob_next_tail);
		  else
		    r_rob_even[r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:1]] <= rob_to_crob(t_rob_next_tail);
`ifdef ENABLE_EXC_RING
		  r_fetch_insn[r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= t_alloc_uop2.insn;
`endif
`ifdef VERILATOR
		  r_rob_raw_insn[r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= t_alloc_uop2.raw_insn;
`endif
	       end
	     if(t_complete_valid_1)
	       begin
		  if(t_complete_bundle_1.rob_ptr[0]) begin
		     r_rob_odd[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].faulted <= t_complete_bundle_1.faulted;
		     r_rob_odd[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].target_pc <= t_complete_bundle_1.restart_pc;
		     r_rob_odd[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].is_ii <= t_complete_bundle_1.is_ii;
		     r_rob_odd[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].take_br <= t_complete_bundle_1.take_br;
		     r_rob_odd[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].br_go <= t_complete_bundle_1.br_go;
		     r_rob_odd[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].data <= t_complete_bundle_1.data[`ROB_DATA_WIDTH-1:0];
		     r_rob_odd[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].overflow <= t_complete_bundle_1.overflow;
		     r_rob_odd[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].trap <= t_complete_bundle_1.trap;
		     r_rob_odd[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].exec_cycle <= r_cycle[7:0];
		     r_rob_odd[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].fwd_selB <= t_complete_bundle_1.fwd_selB;
		     r_rob_odd[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].srcB_val <= t_complete_bundle_1.srcB_val;
		     r_rob_odd[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].hi_nzA <= t_complete_bundle_1.hi_nzA;
		     r_rob_odd[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].hi_nzB <= t_complete_bundle_1.hi_nzB;
		     r_rob_odd[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].wr_echo <= t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:0];
		     r_rob_odd[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].fwd_sel <= t_complete_bundle_1.fwd_sel;
`ifdef ENABLE_CYCLE_ACCOUNTING
		     r_rob_odd[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].complete_cycle <= r_cycle;
`endif
		  end
		  else begin
		     r_rob_even[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].faulted <= t_complete_bundle_1.faulted;
		     r_rob_even[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].target_pc <= t_complete_bundle_1.restart_pc;
		     r_rob_even[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].is_ii <= t_complete_bundle_1.is_ii;
		     r_rob_even[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].take_br <= t_complete_bundle_1.take_br;
		     r_rob_even[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].br_go <= t_complete_bundle_1.br_go;
		     r_rob_even[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].data <= t_complete_bundle_1.data[`ROB_DATA_WIDTH-1:0];
		     r_rob_even[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].overflow <= t_complete_bundle_1.overflow;
		     r_rob_even[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].trap <= t_complete_bundle_1.trap;
		     r_rob_even[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].exec_cycle <= r_cycle[7:0];
		     r_rob_even[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].fwd_selB <= t_complete_bundle_1.fwd_selB;
		     r_rob_even[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].srcB_val <= t_complete_bundle_1.srcB_val;
		     r_rob_even[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].hi_nzA <= t_complete_bundle_1.hi_nzA;
		     r_rob_even[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].hi_nzB <= t_complete_bundle_1.hi_nzB;
		     r_rob_even[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].wr_echo <= t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:0];
		     r_rob_even[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].fwd_sel <= t_complete_bundle_1.fwd_sel;
`ifdef ENABLE_CYCLE_ACCOUNTING
		     r_rob_even[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].complete_cycle <= r_cycle;
`endif
		  end
	       end
`ifdef ENABLE_ALU1
	     /* S8: ALU1's completion, as port 1's */
	     if(t_complete_valid_3)
	       begin
		  if(t_complete_bundle_3.rob_ptr[0]) begin
		     r_rob_odd[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].faulted <= t_complete_bundle_3.faulted;
		     r_rob_odd[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].target_pc <= t_complete_bundle_3.restart_pc;
		     r_rob_odd[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].is_ii <= t_complete_bundle_3.is_ii;
		     r_rob_odd[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].take_br <= t_complete_bundle_3.take_br;
		     r_rob_odd[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].br_go <= t_complete_bundle_3.br_go;
		     r_rob_odd[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].data <= t_complete_bundle_3.data[`ROB_DATA_WIDTH-1:0];
		     r_rob_odd[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].overflow <= t_complete_bundle_3.overflow;
		     r_rob_odd[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].trap <= t_complete_bundle_3.trap;
		     r_rob_odd[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].exec_cycle <= r_cycle[7:0];
		     r_rob_odd[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].fwd_selB <= t_complete_bundle_3.fwd_selB;
		     r_rob_odd[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].srcB_val <= t_complete_bundle_3.srcB_val;
		     r_rob_odd[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].hi_nzA <= t_complete_bundle_3.hi_nzA;
		     r_rob_odd[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].hi_nzB <= t_complete_bundle_3.hi_nzB;
		     r_rob_odd[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].wr_echo <= t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:0];
		     r_rob_odd[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].fwd_sel <= t_complete_bundle_3.fwd_sel;
`ifdef ENABLE_CYCLE_ACCOUNTING
		     r_rob_odd[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].complete_cycle <= r_cycle;
`endif
		  end
		  else begin
		     r_rob_even[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].faulted <= t_complete_bundle_3.faulted;
		     r_rob_even[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].target_pc <= t_complete_bundle_3.restart_pc;
		     r_rob_even[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].is_ii <= t_complete_bundle_3.is_ii;
		     r_rob_even[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].take_br <= t_complete_bundle_3.take_br;
		     r_rob_even[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].br_go <= t_complete_bundle_3.br_go;
		     r_rob_even[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].data <= t_complete_bundle_3.data[`ROB_DATA_WIDTH-1:0];
		     r_rob_even[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].overflow <= t_complete_bundle_3.overflow;
		     r_rob_even[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].trap <= t_complete_bundle_3.trap;
		     r_rob_even[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].exec_cycle <= r_cycle[7:0];
		     r_rob_even[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].fwd_selB <= t_complete_bundle_3.fwd_selB;
		     r_rob_even[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].srcB_val <= t_complete_bundle_3.srcB_val;
		     r_rob_even[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].hi_nzA <= t_complete_bundle_3.hi_nzA;
		     r_rob_even[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].hi_nzB <= t_complete_bundle_3.hi_nzB;
		     r_rob_even[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].wr_echo <= t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:0];
		     r_rob_even[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].fwd_sel <= t_complete_bundle_3.fwd_sel;
`ifdef ENABLE_CYCLE_ACCOUNTING
		     r_rob_even[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].complete_cycle <= r_cycle;
`endif
		  end
	       end
`endif
	     if(t_complete_valid_2)
	       begin
		  if(t_complete_bundle_2.rob_ptr[0]) begin
		     r_rob_odd[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].faulted <= t_complete_bundle_2.faulted;
		     r_rob_odd[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].is_fpe <= t_complete_bundle_2.faulted;
		     r_rob_odd[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].fp_set_flags <= 1'b1;
		     r_rob_odd[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].target_pc <= t_complete_bundle_2.restart_pc;
		     r_rob_odd[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].is_ii <= t_complete_bundle_2.is_ii;
		     r_rob_odd[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].take_br <= t_complete_bundle_2.take_br;
		     r_rob_odd[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].br_go <= t_complete_bundle_2.br_go;
`ifdef VERILATOR
		     /* FP results reach the ROB only for the checker (machine.vh ROB_DATA_WIDTH) */
		     r_rob_odd[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].data <= t_complete_bundle_2.data;
`endif
		     r_rob_odd[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].overflow <= t_complete_bundle_2.overflow;
		     r_rob_odd[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].trap <= t_complete_bundle_2.trap;
		     r_rob_odd[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].exec_cycle <= r_cycle[7:0];
		     r_rob_odd[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].wr_echo <= t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:0];
		     r_rob_odd[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].fwd_sel <= t_complete_bundle_2.fwd_sel;
`ifdef ENABLE_CYCLE_ACCOUNTING
		     r_rob_odd[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].complete_cycle <= r_cycle;
`endif
		  end
		  else begin
		     r_rob_even[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].faulted <= t_complete_bundle_2.faulted;
		     r_rob_even[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].is_fpe <= t_complete_bundle_2.faulted;
		     r_rob_even[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].fp_set_flags <= 1'b1;
		     r_rob_even[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].target_pc <= t_complete_bundle_2.restart_pc;
		     r_rob_even[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].is_ii <= t_complete_bundle_2.is_ii;
		     r_rob_even[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].take_br <= t_complete_bundle_2.take_br;
		     r_rob_even[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].br_go <= t_complete_bundle_2.br_go;
`ifdef VERILATOR
		     /* FP results reach the ROB only for the checker (machine.vh ROB_DATA_WIDTH) */
		     r_rob_even[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].data <= t_complete_bundle_2.data;
`endif
		     r_rob_even[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].overflow <= t_complete_bundle_2.overflow;
		     r_rob_even[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].trap <= t_complete_bundle_2.trap;
		     r_rob_even[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].exec_cycle <= r_cycle[7:0];
		     r_rob_even[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].wr_echo <= t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:0];
		     r_rob_even[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].fwd_sel <= t_complete_bundle_2.fwd_sel;
`ifdef ENABLE_CYCLE_ACCOUNTING
		     r_rob_even[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].complete_cycle <= r_cycle;
`endif
		  end
		  /* FP IEEE flags side-band (1W), read at retire (see core_fcsr_*) */
		  r_fp_flags[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:0]] <= t_complete_bundle_2.fp_flags;
	       end
	     if(core_mem_rsp_valid)
	       begin
		  if(core_mem_rsp.rob_ptr[0]) begin
		     r_rob_odd[core_mem_rsp.rob_ptr[`LG_ROB_ENTRIES-1:1]].data <= core_mem_rsp.data[`ROB_DATA_WIDTH-1:0];
		     r_rob_odd[core_mem_rsp.rob_ptr[`LG_ROB_ENTRIES-1:1]].faulted <= core_mem_rsp.bad_addr | core_mem_rsp.bus_err | core_mem_rsp.mmu.fault;
		     r_rob_odd[core_mem_rsp.rob_ptr[`LG_ROB_ENTRIES-1:1]].mmu <= core_mem_rsp.mmu;
		     r_rob_odd[core_mem_rsp.rob_ptr[`LG_ROB_ENTRIES-1:1]].is_bad_addr <= core_mem_rsp.bad_addr;
		     r_rob_odd[core_mem_rsp.rob_ptr[`LG_ROB_ENTRIES-1:1]].is_bus_err <= core_mem_rsp.bus_err;
		     r_rob_odd[core_mem_rsp.rob_ptr[`LG_ROB_ENTRIES-1:1]].exec_cycle <= r_cycle[7:0];
		     r_rob_odd[core_mem_rsp.rob_ptr[`LG_ROB_ENTRIES-1:1]].wr_echo <= core_mem_rsp.rob_ptr[`LG_ROB_ENTRIES-1:0];
`ifdef ENABLE_CYCLE_ACCOUNTING
		     r_rob_odd[core_mem_rsp.rob_ptr[`LG_ROB_ENTRIES-1:1]].complete_cycle <= r_cycle;
`endif
		  end
		  else begin
		     r_rob_even[core_mem_rsp.rob_ptr[`LG_ROB_ENTRIES-1:1]].data <= core_mem_rsp.data[`ROB_DATA_WIDTH-1:0];
		     r_rob_even[core_mem_rsp.rob_ptr[`LG_ROB_ENTRIES-1:1]].faulted <= core_mem_rsp.bad_addr | core_mem_rsp.bus_err | core_mem_rsp.mmu.fault;
		     r_rob_even[core_mem_rsp.rob_ptr[`LG_ROB_ENTRIES-1:1]].mmu <= core_mem_rsp.mmu;
		     r_rob_even[core_mem_rsp.rob_ptr[`LG_ROB_ENTRIES-1:1]].is_bad_addr <= core_mem_rsp.bad_addr;
		     r_rob_even[core_mem_rsp.rob_ptr[`LG_ROB_ENTRIES-1:1]].is_bus_err <= core_mem_rsp.bus_err;
		     r_rob_even[core_mem_rsp.rob_ptr[`LG_ROB_ENTRIES-1:1]].exec_cycle <= r_cycle[7:0];
		     r_rob_even[core_mem_rsp.rob_ptr[`LG_ROB_ENTRIES-1:1]].wr_echo <= core_mem_rsp.rob_ptr[`LG_ROB_ENTRIES-1:0];
`ifdef ENABLE_CYCLE_ACCOUNTING
		     r_rob_even[core_mem_rsp.rob_ptr[`LG_ROB_ENTRIES-1:1]].complete_cycle <= r_cycle;
`endif
		  end
		  r_addrs[core_mem_rsp.rob_ptr] <= core_mem_rsp.data[`M_WIDTH-1:0];
	       end
	  end
     end // always_ff@ (posedge clk)


   
   always_ff@(posedge clk)
     begin
	if(reset || t_clr_rob)
	  begin 
	     r_rob_dead_insns <= 'd0;
	  end
	else
	  begin
	     if(t_retire)
	       begin
		  r_rob_dead_insns[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]] <= 1'b0;		  
	       end
	     if(t_retire_two)
	       begin
		  r_rob_dead_insns[r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0]] <= 1'b0;
	       end
	     if(t_alloc)
	       begin
		  r_rob_dead_insns[r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= 1'b1;		  
	       end
	     if(t_alloc_two)
	       begin
		  r_rob_dead_insns[r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= 1'b1;		  
	       end
	  end // else: !if(reset || t_clr_rob)
     end // always_ff@ (posedge clk)


   always_comb
     begin
	t_clr_mask = uq_wait|mq_wait|fp_uq_wait;
	if(t_complete_valid_1)
	  begin
	     t_clr_mask[t_complete_bundle_1.rob_ptr] = 1'b1;
	  end
	if(t_complete_valid_2)
	  begin
	     t_clr_mask[t_complete_bundle_2.rob_ptr] = 1'b1;
	  end
`ifdef ENABLE_ALU1
	if(t_complete_valid_3)
	  begin
	     t_clr_mask[t_complete_bundle_3.rob_ptr] = 1'b1;
	  end
`endif
	if(core_mem_rsp_valid)
	  begin
	     t_clr_mask[core_mem_rsp.rob_ptr] = 1'b1;
	  end
     end
    
   always_ff@(posedge clk)
     begin
	if(reset || t_clr_rob)
	  begin
	     /* at restart everything still in flight is dead (memory ops keep going
	      * and are dropped by restart color) */
	     r_rob_inflight <= 'd0;
	  end
	else
	  begin
	     if(r_ds_done)
	       begin
		  r_rob_inflight <= r_rob_inflight & (~t_clr_mask);
	       end
	     else
	       begin
		  if(t_complete_valid_1)
		    begin
		       //$display("cycle %d, 1 rob ptr %d complete\n", r_cycle, t_complete_bundle_1.rob_ptr);
		       r_rob_inflight[t_complete_bundle_1.rob_ptr] <= 1'b0;
		    end
		  if(t_complete_valid_2)
		    begin
		       r_rob_inflight[t_complete_bundle_2.rob_ptr] <= 1'b0;
		    end
`ifdef ENABLE_ALU1
		  if(t_complete_valid_3)
		    begin
		       r_rob_inflight[t_complete_bundle_3.rob_ptr] <= 1'b0;
		    end
`endif
		  if(core_mem_rsp_valid)
		    begin
		       //$display("cycle %d, M rob ptr %d complete\n", r_cycle, core_mem_rsp.rob_ptr);
		       r_rob_inflight[core_mem_rsp.rob_ptr] <= 1'b0;
		    end
		  if(t_alloc && !t_fold_uop)
		    begin
		       r_rob_inflight[r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= 1'b1;		  
		    end
		  if(t_alloc_two && !t_fold_uop2)
		    begin
		       r_rob_inflight[r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= 1'b1;
		    end
	       end
	  end // else: !if(reset)
     end // always_ff@ (posedge clk)
	          
   
   always_comb
     begin
	n_rob_head_ptr = r_rob_head_ptr;
	n_rob_tail_ptr = r_rob_tail_ptr;
	n_rob_next_head_ptr = r_rob_next_head_ptr;
	n_rob_next_tail_ptr = r_rob_next_tail_ptr;
	
	//rob control 
	if(t_clr_rob)
	  begin
	     n_rob_head_ptr = 'd0;
	     n_rob_tail_ptr = 'd0;
	     n_rob_next_head_ptr = 'd1;
	     n_rob_next_tail_ptr = 'd1;
	  end
	else
	  begin
	     if(t_alloc && !t_alloc_two)
	       begin
		  n_rob_tail_ptr = rob_ptr_inc(r_rob_tail_ptr, 2'd1);
		  n_rob_next_tail_ptr = rob_ptr_inc(r_rob_next_tail_ptr, 2'd1);
	       end
	     else if(t_alloc && t_alloc_two)
	       begin
		  n_rob_tail_ptr = rob_ptr_inc(r_rob_tail_ptr, 2'd2);
		  n_rob_next_tail_ptr = rob_ptr_inc(r_rob_next_tail_ptr, 2'd2);
	       end

	     
	     if(t_retire || t_bump_rob_head)
	       begin
		  n_rob_head_ptr = t_retire_two ? rob_ptr_inc(r_rob_head_ptr, 2'd2) : 
				   rob_ptr_inc(r_rob_head_ptr, 2'd1);
		  n_rob_next_head_ptr = t_retire_two ? rob_ptr_inc(r_rob_next_head_ptr, 2'd2) : 
					rob_ptr_inc(r_rob_next_head_ptr, 2'd1);
	       end
	  end // else: !if(t_clr_rob)


	
	
	
	t_rob_empty = (r_rob_head_ptr == r_rob_tail_ptr);
	t_rob_next_empty = (r_rob_next_head_ptr == r_rob_tail_ptr);
	t_rob_full = (r_rob_head_ptr[`LG_ROB_ENTRIES-1:0] == r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]) && (r_rob_head_ptr != r_rob_tail_ptr);
	t_rob_next_full = (r_rob_head_ptr[`LG_ROB_ENTRIES-1:0] == r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]) && (r_rob_head_ptr != r_rob_next_tail_ptr);



	
     end // always_comb


   always_comb
     begin
	t_rob_head = r_rob_head_ptr[0] ? rob_merge(r_mrob_odd[r_rob_head_ptr[`LG_ROB_ENTRIES-1:1]], r_rob_odd[r_rob_head_ptr[`LG_ROB_ENTRIES-1:1]]) :
	  rob_merge(r_mrob_even[r_rob_head_ptr[`LG_ROB_ENTRIES-1:1]], r_rob_even[r_rob_head_ptr[`LG_ROB_ENTRIES-1:1]]);
	t_rob_next_head = r_rob_next_head_ptr[0] ? rob_merge(r_mrob_odd[r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:1]], r_rob_odd[r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:1]]) :
	  rob_merge(r_mrob_even[r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:1]], r_rob_even[r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:1]]);
	
	t_rob_head_complete = r_rob_sd_complete[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]] &
			      r_rob_complete[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]];
	
	t_rob_next_head_complete = r_rob_sd_complete[r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0]] &
				   r_rob_complete[r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0]];
     end // always_comb

   


   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     for(integer i = 0; i < N_FCR_ENTRIES; i = i + 1)
	       begin
		  r_fcr_prf_free[i] <= (i==0) ? 1'b0 : 1'b1;
		  r_retire_fcr_prf_free[i] <= (i==0) ? 1'b0 : 1'b1;
	       end
	  end
	else
	  begin
	     r_fcr_prf_free <= t_rat_copy ? r_retire_fcr_prf_free : n_fcr_prf_free;
	     r_retire_fcr_prf_free <= n_retire_fcr_prf_free;
	  end
     end // always_ff@ (posedge clk)
   
   


   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     /* the initial RAT maps the 16 used (even) arch pairs to physical 0, 2,
	      * .. 30 (the odd slots alias them): only those are taken */
	     for(integer i = 0; i < N_FP_PRF_ENTRIES; i = i + 1)
	       begin
		  r_fp_prf_free[i] <= ((i < 32) && ((i % 2) == 0)) ? 1'b0 : 1'b1;
		  r_retire_fp_prf_free[i] <= ((i < 32) && ((i % 2) == 0)) ? 1'b0 : 1'b1;
	       end
	  end
	else
	  begin
	     r_fp_prf_free <= t_rat_copy ? r_retire_fp_prf_free : n_fp_prf_free;
	     r_retire_fp_prf_free <= n_retire_fp_prf_free;
	  end
     end // always_ff@ (posedge clk)



   
   find_lowest_set_bit#(`LG_FCR_PRF_ENTRIES) ffs_fcr(.in(r_fcr_prf_free),
						.y(t_fcr_ffs));
   always_comb
     begin
	n_fcr_prf_free = r_fcr_prf_free;
	n_fcr_prf_entry = t_fcr_ffs[`LG_FCR_PRF_ENTRIES-1:0];

	if(t_alloc & t_uop.fcr_dst_valid)
	  begin
	     n_fcr_prf_free[n_fcr_prf_entry] = 1'b0;
	  end
	if(t_free_fcr)
	  begin
	     n_fcr_prf_free[t_free_fcr_ptr] = 1'b1;
	  end
     end // always_comb

   /* FP free-list banked to match fp_regfile: bank0 = low half (ptr MSB=0) = fpu-arith
    * results; bank1 = high half (MSB=1) = mem-pipe FP results (loads + mtc1).  Allocate
    * the (single, per the gating) fp dst from the bank matching its producing write port
    * -- is_mem (load/mtc1) -> bank1, else (fpu arith) -> bank0 -- so the ptr MSB the
    * regfile reads by is meaningful.  Free/retire stay on the flat r_fp_prf_free vector. */
   generate
      for(genvar fpgi = 0; fpgi < N_FP_PRF_ENTRIES; fpgi = fpgi + 1)
	begin : fp_free_bank_split
	   assign w_fp_free_b0[fpgi] = (fpgi <  N_FP_PRF_ENTRIES/2) ? r_fp_prf_free[fpgi] : 1'b0;
	   assign w_fp_free_b1[fpgi] = (fpgi >= N_FP_PRF_ENTRIES/2) ? r_fp_prf_free[fpgi] : 1'b0;
	end
   endgenerate
   find_lowest_set_bit#(`LG_FP_PRF_ENTRIES) ffs_fp0(.in(w_fp_free_b0), .y(t_fp_ffs0));
   find_lowest_set_bit#(`LG_FP_PRF_ENTRIES) ffs_fp1(.in(w_fp_free_b1), .y(t_fp_ffs1));
   always_comb
     begin
	n_fp_prf_free = r_fp_prf_free;
	t_fp_b0_full = t_fp_ffs0[`LG_FP_PRF_ENTRIES];
	t_fp_b1_full = t_fp_ffs1[`LG_FP_PRF_ENTRIES];
	w_fp_dst_is_mem = (t_alloc & t_uop.fp_dst_valid) ? t_uop.is_mem :
			  (t_alloc_two & t_uop2.fp_dst_valid) ? t_uop2.is_mem : 1'b0;
	/* zero-extended into the integer-width uop/ROB register fields */
	n_fp_prf_entry = {{(`LG_PRF_ENTRIES-`LG_FP_PRF_ENTRIES){1'b0}},
			  (w_fp_dst_is_mem ? t_fp_ffs1[`LG_FP_PRF_ENTRIES-1:0] : t_fp_ffs0[`LG_FP_PRF_ENTRIES-1:0])};
	if(t_alloc & t_uop.fp_dst_valid)
	  n_fp_prf_free[n_fp_prf_entry[`LG_FP_PRF_ENTRIES-1:0]] = 1'b0;
	if(t_alloc_two & t_uop2.fp_dst_valid)
	  n_fp_prf_free[n_fp_prf_entry[`LG_FP_PRF_ENTRIES-1:0]] = 1'b0;
	if(t_free_fp_reg)
	  n_fp_prf_free[t_free_fp_reg_ptr[`LG_FP_PRF_ENTRIES-1:0]] = 1'b1;
	if(t_free_fp_reg_two)
	  n_fp_prf_free[t_free_fp_reg_two_ptr[`LG_FP_PRF_ENTRIES-1:0]] = 1'b1;
     end


   always_ff@(posedge clk)
     begin
	r_bank_sel <= reset ? 1'b0 : ~r_bank_sel;
     end

   always_comb
     begin
	/* uop1 takes the bank_sel parity, uop2 the opposite (the two renamed dsts
	 * differ even within one bank); bank chosen by is_mem. */
	if(t_uop.is_mem)
	  begin
	     t_gpr_ffs      = r_bank_sel ? w_ffs_mem_even : w_ffs_mem_odd;
	     t_gpr_ffs_full = r_bank_sel ? w_mem_even_full : w_mem_odd_full;
	     t_gpr_pool     = {2'd1, ~r_bank_sel};
	  end
	else
	  begin
	     t_gpr_ffs      = r_bank_sel ? w_ffs_alu_even : w_ffs_alu_odd;
	     t_gpr_ffs_full = r_bank_sel ? w_alu_even_full : w_alu_odd_full;
	     t_gpr_pool     = {2'd0, ~r_bank_sel};
	  end
	if(t_uop2.is_mem)
	  begin
	     t_gpr_ffs2      = r_bank_sel ? w_ffs_mem_odd : w_ffs_mem_even;
	     t_gpr_ffs2_full = r_bank_sel ? w_mem_odd_full : w_mem_even_full;
	     t_gpr_pool2     = {2'd1, r_bank_sel};
	  end
	else
	  begin
	     t_gpr_ffs2      = r_bank_sel ? w_ffs_alu_odd : w_ffs_alu_even;
	     t_gpr_ffs2_full = r_bank_sel ? w_alu_odd_full : w_alu_even_full;
	     t_gpr_pool2     = {2'd0, r_bank_sel};
	  end
     end
   
   always_comb
     begin
	n_prf_entry = t_gpr_ffs[`LG_PRF_ENTRIES-1:0];
	n_prf_entry2 = t_gpr_ffs2[`LG_PRF_ENTRIES-1:0];
	/* S7: slot 1's lane parity is ~r_bank_sel's pools, slot 2's r_bank_sel's
	 * (as t_gpr_pool / t_gpr_pool2): the BASE pool of that parity, so no
	 * pool pops twice */
	n_prf_bentry = r_bank_sel ? w_fl_head[4] : w_fl_head[5];
	n_prf_bfull = r_bank_sel ? w_base_even_full : w_base_odd_full;
	n_prf_bentry2 = r_bank_sel ? w_fl_head[5] : w_fl_head[4];
	n_prf_bfull2 = r_bank_sel ? w_base_odd_full : w_base_even_full;
     end // always_comb

   /* integer frees at retire (r9999's scheme): a GPR writer frees the register it
    * displaces (old_pdst); one whose rd is x0 (a flags-only writer) frees its
    * own pdst, which nothing maps. */
   wire w_ret0 = t_retire & t_rob_head.valid_dst;
   wire w_ret0_gpr = w_ret0 & (t_rob_head.ldst != 'd0);
   wire w_ret1 = t_retire & t_retire_two & t_rob_next_head.valid_dst;
   wire w_ret1_gpr = w_ret1 & (t_rob_next_head.ldst != 'd0);
   wire [`LG_PRF_ENTRIES-1:0] w_free0 = w_ret0_gpr ? t_rob_head.old_pdst : t_rob_head.pdst;
   wire [`LG_PRF_ENTRIES-1:0] w_free1 = w_ret1_gpr ? t_rob_next_head.old_pdst : t_rob_next_head.pdst;
   /* two free ports, as the retire RAT: port 0 is the head, port 1 the second
    * retiree.  Port 1 pushes after port 0. */
   wire w_fp0_set = w_ret0;
   wire [`LG_PRF_ENTRIES-1:0] w_fp0_set_idx = w_free0;
   wire w_fp1_set = w_ret1;
   wire [`LG_PRF_ENTRIES-1:0] w_fp1_set_idx = w_free1;
   /* S7: ports 2 / 3 free the mapping a folded base update displaces (head,
    * second retiree); its bdst is never x0, so it never frees its own */
   wire w_ret0_b = t_retire & t_rob_head.valid_bdst;
   wire w_ret1_b = t_retire & t_retire_two & t_rob_next_head.valid_bdst;
   wire w_fp2_set = w_ret0_b;
   wire [`LG_PRF_ENTRIES-1:0] w_fp2_set_idx = t_rob_head.old_pbdst;
   wire w_fp3_set = w_ret1_b;
   wire [`LG_PRF_ENTRIES-1:0] w_fp3_set_idx = t_rob_next_head.old_pbdst;

   /* the integer free list: six FIFOs of free physical register numbers
    * (free_fifo.sv), two per PRF bank (rf4r2w.sv: ALU 0xx, MEM 100-110, BASE
    * 111 in the top bits), p[0] the parity; pool index {bank, parity}.  Only
    * A0-A7 take a base update (uisa_uop.sv), so a BASE pool holds the eight
    * mapped and a 16-entry ROB's.  Rename pops
    * at most one register per pool per cycle (slot 2 takes the other parity);
    * retire pushes the registers it frees and commits the ones it allocated;
    * recovery (t_rat_copy) returns the in-flight allocations by moving each head
    * back to its retire head. */
   localparam N_POOL = N_PRF_ENTRIES/4;
   localparam LG_N_POOL = `LG_PRF_ENTRIES-2;

   function automatic logic [2:0] gpr_pool(input logic [`LG_PRF_ENTRIES-1:0] p);
      begin
	 gpr_pool = {(p[`LG_PRF_ENTRIES-1:`LG_PRF_ENTRIES-3] == 3'b111) ? 2'd2 : {1'b0, p[`LG_PRF_ENTRIES-1]}, p[0]};
      end
   endfunction // gpr_pool

   /* after reset each pool is filled two entries a cycle (N_POOL/2 cycles; the
    * pools read empty until then, which stalls rename).  Pool entry j is
    * physical register {half, j, parity} (BASE: {111, j, parity}); the ALU pools skip j < 16, p0..p31
    * (p0 is pinned, p1..p31 are the reset mappings of r1..r31). */
   logic 		     r_fl_init;
   logic [LG_N_POOL-2:0]     r_fl_idx;
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_fl_init <= 1'b1;
	     r_fl_idx <= 'd0;
	  end
	else if(r_fl_init)
	  begin
	     r_fl_idx <= r_fl_idx + 'd1;
	     r_fl_init <= (r_fl_idx != {(LG_N_POOL-1){1'b1}});
	  end
     end // always_ff@ (posedge clk)

   /* retire's frees, as two ports (port 0 first, see w_fp0_set) */
   wire w_push0_ok = w_fp0_set & (w_fp0_set_idx != 'd0);   /* p0 is pinned */
   wire w_push1_ok = w_fp1_set & (w_fp1_set_idx != 'd0);
   wire w_push2_ok = w_fp2_set & (w_fp2_set_idx != 'd0);
   wire w_push3_ok = w_fp3_set & (w_fp3_set_idx != 'd0);
   wire w_bpop1 = t_alloc & t_uop.bdst_valid;
   wire w_bpop2 = t_alloc_two & t_uop2.bdst_valid;
   wire w_pop1 = t_alloc & t_uop.dst_valid;
   wire w_pop2 = t_alloc_two & t_uop2.dst_valid;
   wire w_fl_recover = t_rat_copy;

   logic [`LG_PRF_ENTRIES-1:0] w_fl_head[5:0];
   logic 		       w_fl_empty[5:0];

   generate
      for(genvar q = 0; q < 6; q = q + 1)
	begin : int_fl
	   localparam logic HALF = (q >= 2);
	   localparam logic PAR = q[0];
	   /* SKIP: the first j; LIM: how many (the MEM pools stop where BASE starts) */
	   localparam integer SKIP = (q < 2) ? (`N_INT_ARCH_REGS / 2) : (q < 4) ? 0 : (N_POOL * 3 / 4);
	   localparam integer LIM = (q < 2) ? (N_POOL - SKIP) : (q < 4) ? (N_POOL * 3 / 4) : (N_POOL / 4);
	   wire [LG_N_POOL-1:0] w_k0 = {r_fl_idx, 1'b0};
	   wire [LG_N_POOL-1:0] w_k1 = {r_fl_idx, 1'b1};
	   wire [LG_N_POOL-1:0] w_j0 = w_k0 + LG_N_POOL'(SKIP);
	   wire [LG_N_POOL-1:0] w_j1 = w_k1 + LG_N_POOL'(SKIP);
	   wire w_init0 = r_fl_init & (32'(w_k0) < LIM);
	   wire w_init1 = r_fl_init & (32'(w_k1) < LIM);
	   wire w_c0 = w_push0_ok & (gpr_pool(w_fp0_set_idx) == q);
	   wire w_c1 = w_push1_ok & (gpr_pool(w_fp1_set_idx) == q);
	   wire w_c2 = w_push2_ok & (gpr_pool(w_fp2_set_idx) == q);
	   wire w_c3 = w_push3_ok & (gpr_pool(w_fp3_set_idx) == q);
	   wire w_pop = (w_pop1 & (t_gpr_pool == q)) | (w_pop2 & (t_gpr_pool2 == q)) |
			(w_bpop1 & (q == {2'd2, ~r_bank_sel})) | (w_bpop2 & (q == {2'd2, r_bank_sel}));
	   wire [2:0] w_commit = {2'b0, w_ret0 & (gpr_pool(t_rob_head.pdst) == q)} +
				 {2'b0, w_ret1 & (gpr_pool(t_rob_next_head.pdst) == q)} +
				 {2'b0, w_ret0_b & (gpr_pool(t_rob_head.pbdst) == q)} +
				 {2'b0, w_ret1_b & (gpr_pool(t_rob_next_head.pbdst) == q)};
	   free_fifo #(.LG_Q((q < 4) ? LG_N_POOL : (LG_N_POOL-2)), .W(`LG_PRF_ENTRIES))
	   fl (.clk(clk),
	       .reset(reset),
	       .push0(r_fl_init ? w_init0 : w_c0),
	       .push0_val(r_fl_init ? {HALF, w_j0, PAR} : w_fp0_set_idx),
	       .push1(r_fl_init ? w_init1 : w_c1),
	       .push1_val(r_fl_init ? {HALF, w_j1, PAR} : w_fp1_set_idx),
	       .push2(!r_fl_init & w_c2),
	       .push2_val(w_fp2_set_idx),
	       .push3(!r_fl_init & w_c3),
	       .push3_val(w_fp3_set_idx),
	       .pop(w_pop),
	       .commit(w_commit),
	       .recover(w_fl_recover),
	       .head_val(w_fl_head[q]),
	       .empty(w_fl_empty[q]),
	       .count()
	       );
	end
   endgenerate

   assign w_alu_even_full = w_fl_empty[0] | r_fl_init;
   assign w_alu_odd_full  = w_fl_empty[1] | r_fl_init;
   assign w_mem_even_full = w_fl_empty[2] | r_fl_init;
   assign w_mem_odd_full  = w_fl_empty[3] | r_fl_init;
   assign w_base_even_full = w_fl_empty[4] | r_fl_init;
   assign w_base_odd_full  = w_fl_empty[5] | r_fl_init;
   assign w_ffs_alu_even = {1'b0, w_fl_head[0]};
   assign w_ffs_alu_odd  = {1'b0, w_fl_head[1]};
   assign w_ffs_mem_even = {1'b0, w_fl_head[2]};
   assign w_ffs_mem_odd  = {1'b0, w_fl_head[3]};



   /* the icc versions: allocated at rename, the displaced one freed at retire */
   always_comb
     begin
	n_icc_prf_free = r_icc_prf_free;
	n_retire_icc_prf_free = r_retire_icc_prf_free;
	if(t_alloc & t_uop.flags_dst_valid)
	  begin
	     n_icc_prf_free[w_icc_entry] = 1'b0;
	  end
	if(t_alloc_two & t_uop2.flags_dst_valid)
	  begin
	     n_icc_prf_free[w_icc_entry2] = 1'b0;
	  end
	if(t_retire & t_rob_head.valid_flags_dst)
	  begin
	     n_icc_prf_free[t_rob_head.old_icc_pdst] = 1'b1;
	     n_retire_icc_prf_free[t_rob_head.icc_pdst] = 1'b0;
	     n_retire_icc_prf_free[t_rob_head.old_icc_pdst] = 1'b1;
	  end
	if(t_retire & t_retire_two & t_rob_next_head.valid_flags_dst)
	  begin
	     n_icc_prf_free[t_rob_next_head.old_icc_pdst] = 1'b1;
	     n_retire_icc_prf_free[t_rob_next_head.icc_pdst] = 1'b0;
	     n_retire_icc_prf_free[t_rob_next_head.old_icc_pdst] = 1'b1;
	  end
     end // always_comb
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     /* version 0 holds the reset (or checkpoint) icc */
	     r_icc_prf_free <= {{(N_ICC_PRF_ENTRIES-1){1'b1}}, 1'b0};
	     r_retire_icc_prf_free <= {{(N_ICC_PRF_ENTRIES-1){1'b1}}, 1'b0};
	  end
	else
	  begin
	     r_icc_prf_free <= t_rat_copy ? r_retire_icc_prf_free : n_icc_prf_free;
	     r_retire_icc_prf_free <= n_retire_icc_prf_free;
	  end
     end // always_ff@ (posedge clk)

   /* the X versions: as the icc ones */
   always_comb
     begin
	n_x_prf_free = r_x_prf_free;
	n_retire_x_prf_free = r_retire_x_prf_free;
	if(t_alloc & t_uop.x_dst_valid)
	  begin
	     n_x_prf_free[w_x_entry] = 1'b0;
	  end
	if(t_alloc_two & t_uop2.x_dst_valid)
	  begin
	     n_x_prf_free[w_x_entry2] = 1'b0;
	  end
	if(t_retire & t_rob_head.valid_x_dst)
	  begin
	     n_x_prf_free[t_rob_head.old_x_pdst] = 1'b1;
	     n_retire_x_prf_free[t_rob_head.x_pdst] = 1'b0;
	     n_retire_x_prf_free[t_rob_head.old_x_pdst] = 1'b1;
	  end
	if(t_retire & t_retire_two & t_rob_next_head.valid_x_dst)
	  begin
	     n_x_prf_free[t_rob_next_head.old_x_pdst] = 1'b1;
	     n_retire_x_prf_free[t_rob_next_head.x_pdst] = 1'b0;
	     n_retire_x_prf_free[t_rob_next_head.old_x_pdst] = 1'b1;
	  end
     end // always_comb
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     /* version 0 holds the reset X */
	     r_x_prf_free <= {{(N_X_PRF_ENTRIES-1){1'b1}}, 1'b0};
	     r_retire_x_prf_free <= {{(N_X_PRF_ENTRIES-1){1'b1}}, 1'b0};
	  end
	else
	  begin
	     r_x_prf_free <= t_rat_copy ? r_retire_x_prf_free : n_x_prf_free;
	     r_retire_x_prf_free <= n_retire_x_prf_free;
	  end
     end // always_ff@ (posedge clk)

   /* the u versions: as the X ones (version 0 holds the reset u, clear) */
   always_comb
     begin
	n_u_prf_free = r_u_prf_free;
	n_retire_u_prf_free = r_retire_u_prf_free;
	if(t_alloc & t_uop.u_dst_valid)
	  begin
	     n_u_prf_free[w_u_entry] = 1'b0;
	  end
	if(t_alloc_two & t_uop2.u_dst_valid)
	  begin
	     n_u_prf_free[w_u_entry2] = 1'b0;
	  end
	if(t_retire & t_rob_head.valid_u_dst)
	  begin
	     n_u_prf_free[t_rob_head.old_u_pdst] = 1'b1;
	     n_retire_u_prf_free[t_rob_head.u_pdst] = 1'b0;
	     n_retire_u_prf_free[t_rob_head.old_u_pdst] = 1'b1;
	  end
	if(t_retire & t_retire_two & t_rob_next_head.valid_u_dst)
	  begin
	     n_u_prf_free[t_rob_next_head.old_u_pdst] = 1'b1;
	     n_retire_u_prf_free[t_rob_next_head.u_pdst] = 1'b0;
	     n_retire_u_prf_free[t_rob_next_head.old_u_pdst] = 1'b1;
	  end
     end // always_comb
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     /* version 0 holds the reset u */
	     r_u_prf_free <= {{(N_U_PRF_ENTRIES-1){1'b1}}, 1'b0};
	     r_retire_u_prf_free <= {{(N_U_PRF_ENTRIES-1){1'b1}}, 1'b0};
	  end
	else
	  begin
	     r_u_prf_free <= t_rat_copy ? r_retire_u_prf_free : n_u_prf_free;
	     r_retire_u_prf_free <= n_retire_u_prf_free;
	  end
     end // always_ff@ (posedge clk)

`ifdef VERILATOR
   /* debug only: physical-register ownership invariants (silicon deadlocked on a
    * register handed out twice: mfc0 k1 and a younger li k0 both got P1) */
   always_ff@(negedge clk)
     begin
	for(integer i = 0; i < N_ICC_PRF_ENTRIES; i = i + 1)
	  begin
	     if(!reset && t_retire && t_rob_head.valid_flags_dst && (t_rob_head.old_icc_pdst == i[`LG_ICC_PRF_ENTRIES-1:0]) && r_icc_prf_free[i])
	       $display("[DBLFREE] cyc=%0d icc%0d freed while already free, retiring pc=%x", r_cycle, i, t_rob_head.pc);
	  end
	for(integer i = 0; i < N_INT_ARCH; i = i + 1)
	  begin
	     if(!reset && t_alloc && t_uop.dst_valid && (r_retire_rat[i] == n_prf_entry) && (i != 0))
	       $display("[DBLALLOC] cyc=%0d p%0d allocated to pc=%x but retire RAT maps r%0d to it", r_cycle, n_prf_entry, t_uop.pc, i);
	     if(!reset && t_alloc_two && t_uop2.dst_valid && (r_retire_rat[i] == n_prf_entry2) && (i != 0))
	       $display("[DBLALLOC] cyc=%0d p%0d allocated (slot 2) to pc=%x but retire RAT maps r%0d to it", r_cycle, n_prf_entry2, t_uop2.pc, i);
	     if(!reset && t_alloc && t_uop.bdst_valid && (r_retire_rat[i] == n_prf_bentry) && (i != 0))
	       $display("[DBLALLOC] cyc=%0d p%0d allocated (bdst) to pc=%x but retire RAT maps r%0d to it", r_cycle, n_prf_bentry, t_uop.pc, i);
	     if(!reset && t_alloc_two && t_uop2.bdst_valid && (r_retire_rat[i] == n_prf_bentry2) && (i != 0))
	       $display("[DBLALLOC] cyc=%0d p%0d allocated (slot 2 bdst) to pc=%x but retire RAT maps r%0d to it", r_cycle, n_prf_bentry2, t_uop2.pc, i);
	  end
     end
`endif



   



`ifdef VERILATOR
   logic [31:0] r_stall_dbg, r_ser_dbg;
   always_ff@(posedge clk)
     begin
	r_ser_dbg <= (reset || (r_state != WAIT_FOR_SERIALIZE_AND_RESTART)) ? 32'd0 : (r_ser_dbg + 32'd1);
     end
   always_ff@(posedge clk)
     begin
	r_stall_dbg <= (reset || t_alloc || !t_rob_empty || t_dq_empty) ? 32'd0 : (r_stall_dbg + 32'd1);
     end
   always_ff@(negedge clk)
     begin
	if(!reset && (r_state == WAIT_FOR_SERIALIZE_AND_RESTART) && (r_ser_dbg == 32'd5000))
	  begin
	     $display("[SERSTALL] cyc %0d head pc %x op %0d complete %b st_pending %b memq_empty %b", r_cycle, t_rob_head.pc, t_rob_head.opcode,
		      t_rob_head_complete, w_lsu_st_pending, memq_empty);
	  end
	if(!reset && (r_stall_dbg == 32'd5000))
	  begin
	     $display("[STALL] cyc %0d state %0d: dq head pc %x op %0d ser %b ii %b | rob_full %b uq_full %b iprf %b fprf %b fcrprf %b trap_inj %b dec_hold %b ds %b | dq %0d whole %b gflow_ser %b",
		      r_cycle, r_state, t_uop.pc, t_uop.op, t_uop.serializing_op, (t_uop.op == II), t_rob_full, t_uq_full,
		      t_enough_iprfs, t_enough_fprfs, t_enough_fcrprfs, fe_exc_pending, w_dec_hold, r_ds_done,
		      r_dq_cnt, w_dq_head_whole, r_gflow_ser);
	  end
     end
`endif


   /* ---- faults at the ROB head ---- */
   /* the trap type of the faulting ROB head: decode traps (II) and exec traps
    * carry it in data[7:0]; an exec op that is not implemented is
    * illegal_instruction; a misaligned access mem_address_not_aligned */
   wire [7:0] w_trap_tt = (t_rob_head.is_ii | t_rob_head.trap) ?
			  ((t_rob_head.data[7:0] != 8'd0) ? t_rob_head.data[7:0] : 8'h02) :
			  t_rob_head.is_bad_addr ? 8'h07 :
			  /* a uisa guest translation fault (exec.sv w_g_fault) */
			  (t_rob_head.mmu.fault & (t_rob_head.mmu.ft == FT_GUEST)) ?
			  ((t_rob_head.mmu.level == GFAULT_WALK) ? `UISA_TT_GWALK :
			   (t_rob_head.mmu.level == GFAULT_FLOW) ? `UISA_TT_GFLOW : `UISA_TT_GACCESS) :
			  t_rob_head.mmu.fault ? 8'h09 :
			  t_rob_head.is_bus_err ? 8'h29 :
			  t_rob_head.is_fpe ? 8'h08 :   /* fp_exception */
			  8'h02;
   /* ooo_core --m68k (FE68K.md S6): the PLA's trap -- a guest divide with a
    * zero divisor (UISA_TT_GTRAP) in a 68k instruction's flow (not
    * millicode, whose divides never see a zero divisor) -- is an assist:
    * nothing of the instruction commits, the core restarts at it (68k mode)
    * and tells the front end (be_exc_req, be_exc_pc), which runs it again as
    * its millicode routine.  The routine commits the 68040's side effects
    * and raises the zero-divide exception (gfault 5). */
   wire w_m68k_assist = (r_state == ARCH_FAULT) & m68k_mode & !t_rob_head.mc &
			(w_trap_tt == `UISA_TT_GTRAP);
   /* W5 (FE68K.md): a guest access fault at the ROB head -- a fill walk's
    * verdict (invalid, S-only from user, WP over the walk) or a TTR's W on
    * a store -- in m68k mode is the access-fault assist: nothing of the
    * instruction commits, the fault CSRs (0x41-0x50, uisa.yaml) are written
    * as q800sim's format 7 frame wants them (w_afault_*), the millicode
    * return stack is emptied (the fault may be inside a call), and the core
    * restarts at the 68k instruction, where the front end enters the
    * `exception` routine with vector 2 (be_exc_acc).  The frame's pc is the
    * instruction's: a PLA flow's uops carry it; a millicode uop's is the
    * last retired non-millicode uop's (r_last_gpc: the instruction's entry
    * sequence).  GFAULT_FLOW (an uncached access in a flow) is B0's
    * serialized re-run (w_m68k_gflow), not this assist. */
   /* Bus errors (FE68K.md): a device read the board answers with a bus
    * error (l1d.sv: bus_err, data = the VA, mmu.at = the FC) takes the same
    * assist and frame, with SSW.ATC clear (q800sim cpu.cc access1) */
   wire w_m68k_afault = (r_state == ARCH_FAULT) & m68k_mode &
			((t_rob_head.mmu.fault & (t_rob_head.mmu.ft == FT_GUEST) &
			  ((t_rob_head.mmu.level == GFAULT_WALK) | (t_rob_head.mmu.level == GFAULT_WP))) |
			 (t_rob_head.is_bus_err & !t_rob_head.is_bad_addr));
   /* An address error (vector 3): a 68k jump to an odd pc (exec.sv
    * t_odd_tgt; its target in target_pc).  As an access fault: nothing of a
    * flow commits, and a routine makes the jump before it changes anything
    * (or an exception's handler is at an odd address); the core restarts at
    * the instruction, where the front end enters `exception` with vector 3
    * and the target less its low bit. */
   wire w_m68k_aerr = (r_state == ARCH_FAULT) & m68k_mode & t_rob_head.trap & (w_trap_tt == `UISA_TT_GADDR);
   logic [`M_WIDTH-1:0] r_last_gpc;
   always_ff@(posedge clk)
     begin
	if(reset)
	  r_last_gpc <= 'd0;
	else if(t_retire_two & !t_rob_next_head.mc)
	  r_last_gpc <= t_rob_next_head.pc;
	else if(t_retire & !t_rob_head.mc)
	  r_last_gpc <= t_rob_head.pc;
     end
   wire [`M_WIDTH-1:0] w_afault_pc = t_rob_head.mc ? r_last_gpc : t_rob_head.pc;
   /* the SSW (q800sim cpu.cc fault()): TM = the access's FC (l1d.sv puts it
    * in mmu.at for FT_GUEST), SIZE (byte 01, word 10, long 00: a cas is
    * cas.32), RW = a read, ATC unless a bus error (no bus-error walks); MA never (no
    * access crosses a page here: natural alignment) */
   /* MA: a byte piece of a split misaligned access (uop.vh mis) reports the
    * whole access's SIZE, and MA when it is not the access's first byte
    * (q800sim splits a page-crossing access into bytes; a fault on byte i > 0
    * sets MA, cpu.cc mem_read / mem_write) */
   /* (W6: an instruction-fetch fault, the fault uop -- an II -- is a word
    * fetch: q800sim fetch16) */
   /* MOVE16 (S_MOV16 / S_MOV16R, the 68040 UM's access error frame): a line
    * transfer, SIZE = line (11) and TT = 01 (a MOVE16 access), RW by the pass
    * that faulted (r_rob_m16w: the l1d marks a write pass's answer); the
    * address is that pass's (the source or the destination register, low
    * bits and all: the FA is the access's initial address).  (Not a flop of
    * the last pass issued: a younger MOVE16's read pass may issue,
    * speculatively, once the faulting one's answer frees its LSU entry.) */
   wire       w_m16_wside = r_rob_m16w[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]];
   wire       w_afault_m16 = (t_rob_head.opcode == S_MOV16) | (t_rob_head.opcode == S_MOV16R);
   wire [1:0] w_afault_size = w_afault_m16 ? 2'b11 :
			      t_rob_head.is_ii ? 2'b10 :
			      t_rob_head.mis[3] ? t_rob_head.mis[1:0] :
			      ((t_rob_head.opcode == LB) | (t_rob_head.opcode == LBU) | (t_rob_head.opcode == SB)) ? 2'b01 :
			      ((t_rob_head.opcode == LH) | (t_rob_head.opcode == LHU) | (t_rob_head.opcode == SH)) ? 2'b10 :
			      2'b00;
   wire w_afault_ma = t_rob_head.mis[3] & t_rob_head.mis[2];
   wire [15:0] w_afault_ssw = {4'd0, w_afault_ma, !t_rob_head.is_bus_err, 1'b0,
			       w_afault_m16 ? !w_m16_wside : !t_rob_head.is_store, 1'b0, w_afault_size,
			       {1'b0, w_afault_m16}, t_rob_head.mmu.at};
   g_fault_wr_t g_fault_wr;
   always_comb
     begin
	g_fault_wr.valid = w_m68k_afault;
	g_fault_wr.addr = t_rob_head.data[31:0];
	g_fault_wr.ssw = w_afault_ssw;
	g_fault_wr.pc = 32'(w_afault_pc);
     end
   /* B0 (FE68K.md): an uncached guest access by a uop of a flow at the ROB
    * head (GFAULT_FLOW: exec.sv made no access) in m68k mode.  Nothing of the
    * ICQ instruction commits (GFAULT_FLOW is not r_rob_gaf: no partial
    * stores); the core restarts at it and re-runs it serialized
    * (r_gflow_ser), where its uncached accesses are non-speculative and are
    * made.  No front-end exception (be_exc_req stays 0). */
   assign w_m68k_gflow = (r_state == ARCH_FAULT) & m68k_mode & t_rob_head.mmu.fault &
			 (t_rob_head.mmu.ft == FT_GUEST) & (t_rob_head.mmu.level == GFAULT_FLOW) &
			 !t_rob_head.is_bad_addr & !t_rob_head.is_bus_err;
   /* MA (FE68K.md): a misaligned guest access (mem_address_not_aligned at
    * the ROB head: exec.sv bad_addr; the l1d made no access) in m68k mode.
    * As w_m68k_gflow: nothing of the ICQ instruction commits, the core
    * restarts at the faulting uop's own pc and re-runs serialized
    * (r_gflow_ser), and the front end splits every access of the re-run into
    * naturally aligned byte pieces (be_exc_mis).  In uisa mode a misaligned
    * access still halts (the uisa ISS's STOP_MISALIGN) */
   assign w_m68k_misal = (r_state == ARCH_FAULT) & m68k_mode & t_rob_head.is_bad_addr & !t_rob_head.is_ii &
			 !t_rob_head.trap;
`ifdef VERILATOR
   import "DPI-C" function void m68k_gflow_rerun(input int pc, input int mc);
   import "DPI-C" function void m68k_misal_rerun(input int pc, input int mc, input int va);
   always_ff@(posedge clk)
     begin
	if(!reset && w_m68k_gflow)
	  begin
	     m68k_gflow_rerun(int'(t_rob_head.pc), t_rob_head.mc ? 1 : 0);
	  end
	if(!reset && w_m68k_misal)
	  begin
	     m68k_misal_rerun(int'(t_rob_head.pc), t_rob_head.mc ? 1 : 0, int'(t_rob_head.data[31:0]));
	  end
     end
`endif
`ifdef VERILATOR
   always_ff@(negedge clk)
     begin
	if(!reset && (r_state == ARCH_FAULT))
	  begin
	     $display(">>>>>>>> at cycle %0d, trap tt %02x at pc %x",
		      r_cycle, w_trap_tt, t_rob_head.pc);
	  end
     end
`endif
   /* an m68k-mode exception taken at the ROB head (ARCH_FAULT): its pc, and
    * how the front end re-runs it (fe.sv) */
   logic r_exc_gflow, r_trap_umc;
   logic [1:0] r_exc_acc;
   logic [`M_WIDTH-1:0] r_trap_pc, r_trap_upc;
   always_ff@(posedge clk)
     begin
	if(t_tr_clr)
	  begin
	     r_exc_gflow <= 1'b0;
	     r_trap_umc <= 1'b0;
	     r_trap_pc <= `M_WIDTH'(r_tr_npc);
	     r_exc_acc <= 2'd0;
	     r_trap_upc <= `M_WIDTH'(r_tr_npc);
	  end
	else if(w_m68k_assist | w_m68k_afault | w_m68k_gflow | w_m68k_misal | w_m68k_aerr)
	  begin
	     r_exc_gflow <= w_m68k_gflow | w_m68k_misal;
	     r_trap_umc <= t_rob_head.mc;
	     r_trap_pc <= (w_m68k_afault | w_m68k_aerr) ? w_afault_pc : t_rob_head.pc;
	     r_exc_acc <= {(w_m68k_afault | w_m68k_misal) & t_rob_head.mc, w_m68k_afault};
	     r_trap_upc <= t_rob_head.pc;
	  end
     end
   assign fault_tt = w_trap_tt;
   assign fault_pc = t_rob_head.pc[31:0];
   logic r_exc_aerr;
   logic [31:0] r_aerr_tgt;
   always_ff@(posedge clk)
     begin
	r_exc_aerr <= (t_tr_clr | reset) ? 1'b0 : (w_m68k_aerr | r_exc_aerr);
	if(w_m68k_aerr)
	  begin
	     r_aerr_tgt <= {t_rob_head.target_pc[31:1], 1'b0};
	  end
     end
   assign be_exc_req = w_m68k_assist | w_m68k_afault | w_m68k_aerr | t_tr_clr;
   assign be_exc_trc = t_tr_clr;
   assign be_exc_aerr = w_m68k_aerr;
   assign be_exc_ipc = r_exc_aerr ? r_aerr_tgt : r_tr_ipc;
   assign be_exc_pc = r_trap_pc;
   assign be_exc_acc = r_exc_acc;
   assign be_exc_upc = r_trap_upc;
   assign be_exc_mis = w_m68k_misal;
   assign be_exc_unc = w_m68k_gflow & !t_rob_head.mc;


`ifdef VERILATOR
   /* debug only: free-list ownership.  With the ROB empty and the core ACTIVE
    * nothing is in flight, so every physical register but p0 is either free
    * (in one pool between head and tail) or mapped in the retire RAT --
    * exactly once.  A leak, a double free or a double allocation breaks it. */
   logic [N_PRF_ENTRIES-1:0] t_dbg_rat_mapped, t_dbg_rat_dup;
   always_comb
     begin
	t_dbg_rat_mapped = 'd0;
	t_dbg_rat_dup = 'd0;
	for(integer i = 0; i < N_INT_ARCH; i = i + 1)
	  begin
	     if(r_retire_rat[i] != 'd0)
	       begin
		  t_dbg_rat_dup[r_retire_rat[i]] = t_dbg_rat_dup[r_retire_rat[i]] | t_dbg_rat_mapped[r_retire_rat[i]];
		  t_dbg_rat_mapped[r_retire_rat[i]] = 1'b1;
	       end
	  end
     end // always_comb
   wire [N_PRF_ENTRIES-1:0] w_dbg_q0 = int_fl[0].fl.w_dbg_free;
   wire [N_PRF_ENTRIES-1:0] w_dbg_q1 = int_fl[1].fl.w_dbg_free;
   wire [N_PRF_ENTRIES-1:0] w_dbg_q2 = int_fl[2].fl.w_dbg_free;
   wire [N_PRF_ENTRIES-1:0] w_dbg_q3 = int_fl[3].fl.w_dbg_free;
   wire [N_PRF_ENTRIES-1:0] w_dbg_q4 = int_fl[4].fl.w_dbg_free;
   wire [N_PRF_ENTRIES-1:0] w_dbg_q5 = int_fl[5].fl.w_dbg_free;
   wire [N_PRF_ENTRIES-1:0] w_dbg_free_any = w_dbg_q0 | w_dbg_q1 | w_dbg_q2 | w_dbg_q3 | w_dbg_q4 | w_dbg_q5;
   always_ff@(negedge clk)
     begin
	if(!reset && !r_fl_init && t_rob_empty && (r_state == ACTIVE))
	  begin
	     for(integer i = 0; i < N_PRF_ENTRIES; i = i + 1)
	       begin
		  if((i != 0) && !w_dbg_free_any[i] && !t_dbg_rat_mapped[i])
		    begin
		       $display("[FREEOWN] cyc=%0d p%0d leaked: neither free nor mapped", r_cycle, i);
		    end
		  if(w_dbg_free_any[i] && t_dbg_rat_mapped[i])
		    begin
		       $display("[FREEOWN] cyc=%0d p%0d both free and mapped", r_cycle, i);
		    end
		  if(t_dbg_rat_dup[i])
		    begin
		       $display("[FREEOWN] cyc=%0d p%0d mapped twice in the retire RAT", r_cycle, i);
		    end
		  if((i == 0) && w_dbg_free_any[0])
		    begin
		       $display("[FREEOWN] cyc=%0d p0 is in a free pool", r_cycle);
		    end
	       end
	  end
     end
`endif

   /* decode waits out a serializing PSR writer at the ROB head, and an rdg/wrg
    * first pass (r_gidx) */
   wire w_dec_hold = !t_rob_empty & (t_rob_head.opcode == U_GIDX);



   /* rdg/wrg (decode_uisa.sv): the U_GIDX first pass retires with the guest
    * register index for the instruction's replay (the front end's r_gidx) */
   assign be_gidx_valid = t_retire && (t_rob_head.opcode == U_GIDX);
   assign be_gidx = t_rob_head.data[4:0];
   assign be_gidx_pc = t_rob_head.pc;

   /* the millicode return stack depth (decode_uisa.sv: its entries are the
    * renamed arch registers 50..53).  r_arch_csp is the depth after every
    * retired insn; the front end keeps the decode-side depth and reloads it
    * from this cycle's retired depth (be_arch_csp) when the queue clears. */
   logic [2:0] r_arch_csp, n_arch_csp;
   function automatic logic [2:0] csp_delta(input opcode_t op, input br_type_t bt);
      begin
	 csp_delta = ((op == U_BR) && (bt == BT_CALL)) ? 3'd1 :
		     ((op == U_BR) && (bt == BT_RET)) ? 3'd7 : 3'd0;
      end
   endfunction
   always_comb
     begin
	n_arch_csp = r_arch_csp;
	if(t_retire)
	  begin
	     n_arch_csp = n_arch_csp + csp_delta(opcode_t'(t_rob_head.opcode), t_rob_head.br_type);
	  end
	if(t_retire_two)
	  begin
	     n_arch_csp = n_arch_csp + csp_delta(opcode_t'(t_rob_next_head.opcode), t_rob_next_head.br_type);
	  end
	/* W5: the access-fault assist enters `exception` with an empty
	 * return stack (a routine may fault inside a call) */
	if(w_m68k_afault)
	  begin
	     n_arch_csp = 3'd0;
	  end
     end
   assign be_arch_csp = n_arch_csp;
   always_ff@(posedge clk)
     begin
	r_arch_csp <= reset ? 3'd0 : n_arch_csp;
     end


   
   logic t_push_1, t_push_2;
   
   always_comb
     begin
	t_any_complete = t_complete_valid_1 | t_complete_valid_2 | core_mem_rsp_valid;
`ifdef ENABLE_ALU1
	t_any_complete = t_any_complete | t_complete_valid_3;
`endif
	t_push_1 = t_alloc && !t_fold_uop;
	t_push_2 = t_alloc_two && !t_fold_uop2;
     end

   
   
   logic [319:0] w_dbg_exec_snap;
   /* S7: a folded base update's value, reported at address generation for
    * the co-sim's retire report (retire_breg_*): the ROB's only copy of it is
    * this debug field (the value itself lives in the PRF) */
   always_ff@(posedge clk)
     begin
	if(w_bwb_rob_valid)
	  begin
	     r_rob_bdata[w_bwb_rob] <= w_bwb_rob_data;
	  end
     end
`ifdef VERILATOR
   /* S7 checker (simulation only): a uop with a folded base update retires
    * only after its AGU wrote the base (exec.sv w_bwb_*): the value its
    * dependents and the retire RAT see.  "BWB CHECK" stops the test
    * (m68k_tests/run_m68k.py) */
   logic [N_ROB_ENTRIES-1:0] r_rob_bwb_done;
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_rob_bwb_done <= 'd0;
	  end
	else
	  begin
	     if(t_alloc)
	       r_rob_bwb_done[r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= 1'b0;
	     if(t_alloc_two)
	       r_rob_bwb_done[r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= 1'b0;
	     if(w_bwb_rob_valid)
	       r_rob_bwb_done[w_bwb_rob] <= 1'b1;
	  end
     end
   always_ff@(negedge clk)
     begin
	if(!reset && t_retire && t_rob_head.valid_bdst && !r_rob_bwb_done[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]])
	  $display("BWB CHECK: pc %x retires its base update (r%0d) before the AGU wrote it, cycle %0d",
		   t_rob_head.pc, t_rob_head.bldst, r_cycle);
	if(!reset && t_retire_two && t_rob_next_head.valid_bdst &&
	   !r_rob_bwb_done[r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0]])
	  $display("BWB CHECK: pc %x retires its base update (r%0d, slot 2) before the AGU wrote it, cycle %0d",
		   t_rob_next_head.pc, t_rob_next_head.bldst, r_cycle);
	if(!reset && t_alloc && t_uop.bdst_valid && t_uop.dst_valid && (t_uop.dst == t_uop.bdst))
	  $display("BWB CHECK: pc %x folds a base update into a load of the same register r%0d", t_uop.pc, t_uop.dst);
	if(!reset && t_alloc_two && t_uop2.bdst_valid && t_uop2.dst_valid && (t_uop2.dst == t_uop2.bdst))
	  $display("BWB CHECK: pc %x folds a base update into a load of the same register r%0d", t_uop2.pc, t_uop2.dst);
     end
`endif
   wire w_lsu_st_pending;

   exec e (
	   .bwb_rob_valid(w_bwb_rob_valid),
	   .bwb_rob(w_bwb_rob),
	   .bwb_rob_data(w_bwb_rob_data),
	   .gsr_s(r_gsr_s),
	   .rsto(rsto),
	   .dbg_exec_snap(w_dbg_exec_snap),
	   .clk(clk), 
	   .reset(reset),
	   .core_fcsr_we(core_fcsr_we),
	   .core_fcsr_cause6(core_fcsr_cause6),
	   .core_fcsr_flags5(core_fcsr_flags5),

	   .divide_ready(t_divide_ready),
`ifdef VERILATOR
	   .clear_cnt(r_clear_cnt),
`endif
	   .ds_done(r_ds_done),
	   .restart_complete(t_restart_complete),
	   .head_of_rob_ptr_valid(head_of_rob_ptr_valid),
	   .head_of_rob_ptr(head_of_rob_ptr),
	   .rob_one_insn(rob_one_insn),
	   .gflow_ser(gflow_ser),
	   .m68k_mode(m68k_mode),
	   .ser_order(ser_order),
	   .ser_first_ptr(ser_first_ptr),
	   .mq_wait(mq_wait),
	   .uq_wait(uq_wait),
	   .fp_uq_wait(fp_uq_wait),
	   .dbg_memop_idx(dbg_trace_index[`LG_ROB_ENTRIES-1:0]),
	   .dbg_memop_pc(w_dbg_memop_pc),
	   .uq_full(t_uq_full),
	   .uq_next_full(t_uq_next_full),
	   .uq_uop(t_push_1 ? t_alloc_uop : t_alloc_uop2),
	   .uq_uop_two(t_alloc_uop2),	   
	   .uq_push(t_push_1 || (!t_push_1 && t_push_2)),
	   .uq_push_two(t_push_2 && t_push_1),
	   	   
	   .complete_bundle_1(t_complete_bundle_1),
	   .complete_valid_1(t_complete_valid_1),
	   .complete_bundle_2(t_complete_bundle_2),
	   .complete_valid_2(t_complete_valid_2),
`ifdef ENABLE_ALU1
	   .complete_bundle_3(t_complete_bundle_3),
	   .complete_valid_3(t_complete_valid_3),
`endif

	   .mem_req(t_mem_req),
	   .mem_req_valid(t_mem_req_valid),
	   .mem_req_ack(core_mem_req_ack),
	   .core_store_data_ptr_valid(t_core_store_data_ptr_valid),
	   .core_store_data_ptr(t_core_store_data_ptr),
	   .mem_rsp_dst_ptr_in(core_mem_rsp.dst_ptr),
	   .mem_rsp_dst_valid_in(core_mem_rsp.dst_valid),
	   .mem_rsp_fp_dst_in(core_mem_rsp.fp_dst),
	   .mem_rsp_fp_merge(core_mem_rsp.fp_merge),
	   .mem_rsp_fp_hi(core_mem_rsp.fp_hi),
	   .mem_rsp_fp_pres(core_mem_rsp.fp_pres),
	   .mem_rsp_load_data(core_mem_rsp.data),
	   .mem_rsp_rob_ptr(core_mem_rsp.rob_ptr),
	   .mem_rsp_faulted(core_mem_rsp.bad_addr | core_mem_rsp.bus_err | core_mem_rsp.mmu.fault),
	   .mem_rsp_valid(core_mem_rsp_valid),
	   .mem_rsp_lsu_hold(core_mem_rsp.lsu_hold),
	   .mem_rsp_lsu_idx(core_mem_rsp.lsu_idx),
	   .mem_blk_valid(core_mem_blk_valid),
	   .mem_blk_code(core_mem_rsp.blk),
	   .mem_blk_st(core_mem_rsp.blk_st),
	   .mem_wake_valid(core_mem_wake_valid),
	   .mem_tlb_busy(tlb_busy),
	   .lsu_st_pending(w_lsu_st_pending),
	   .mem_st_done_valid(core_mem_st_done_valid),
	   .mem_st_done_idx(core_mem_st_done_idx),
	   .lsu_sb(lsu_sb),
	   .restart_color(restart_color),
	   .mem_color_pending(w_exec_color_pending),
	   .retired_rob_ptr_valid(retired_rob_ptr_valid),
	   .retired_rob_ptr_two_valid(retired_rob_ptr_two_valid),
	   .retired_rob_ptr(retired_rob_ptr),
	   .retired_rob_ptr_two(retired_rob_ptr_two),
	   .g_mmu_regs(g_mmu_regs),
	   .atc_flush(atc_flush),
	   .g_fault_wr(g_fault_wr)
	   );


   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_dq_head_ptr <= 'd0;
	     r_dq_next_head_ptr <= 'd1;
	     r_dq_next_tail_ptr <= 'd1;
	     r_dq_tail_ptr <= 'd0;
	     r_dq_cnt <= 'd0;
	  end
	else
	  begin
	     r_dq_head_ptr <= t_clr_rob ? 'd0 :n_dq_head_ptr;
	     r_dq_tail_ptr <= t_clr_rob ? 'd0 :n_dq_tail_ptr;	     
	     r_dq_next_head_ptr <= t_clr_rob ? 'd1 : n_dq_next_head_ptr;
	     r_dq_next_tail_ptr <= t_clr_rob ? 'd1 : n_dq_next_tail_ptr;
	     r_dq_cnt <= t_clr_rob ? 'd0 : n_dq_cnt;
	  end
     end // always_ff@ (posedge clk)

   always_ff@(posedge clk)
     begin
	for(integer k = 0; k < 2; k = k + 1)
	  begin
	     if(3'(k) < t_push_n)
	       begin
		  r_dq_eoi[r_dq_tail_ptr[`LG_DQ_ENTRIES-1:0] + `LG_DQ_ENTRIES'(k)] <= t_dq_push[k].eoi;
	       end
	  end
     end
   /* bank b takes push k = (b - tail) % 2, at row (tail + k) / 2; it is read at
    * the row of whichever of head / head+1 is in it, registered from the next
    * head so the LUTRAM address comes straight from a flop */
   always_comb
     begin
	t_dq_head_nx = (reset | t_clr_rob) ? 'd0 : n_dq_head_ptr;
     end
   generate
      for(genvar b = 0; b < 2; b++)
	begin : dqb
	   (* ram_style = "distributed" *) uop_t r_rows[N_DQ_ROWS];
	   logic [0:0] t_k;
	   logic [`LG_DQ_ENTRIES-1:0] t_wi;
	   logic [`LG_DQ_ENTRIES:0] t_h1;
	   always_comb
	     begin
		t_k = 1'(b) - r_dq_tail_ptr[0:0];
		t_wi = r_dq_tail_ptr[`LG_DQ_ENTRIES-1:0] + `LG_DQ_ENTRIES'(t_k);
		t_h1 = t_dq_head_nx + 'd1;
		t_dq_rd[b] = r_rows[r_dq_raddr[b]];
	     end
	   always_ff@(posedge clk)
	     begin
		if(3'(t_k) < t_push_n)
		  r_rows[t_wi[`LG_DQ_ENTRIES-1:1]] <= t_dq_push[t_k];
		r_dq_raddr[b] <= (t_dq_head_nx[0:0] == 1'(b)) ? t_dq_head_nx[`LG_DQ_ENTRIES-1:1] : t_h1[`LG_DQ_ENTRIES-1:1];
	     end
	end
   endgenerate
`ifdef VERILATOR
   /* the banks against a flop copy of the queue as it was */
   uop_t r_dq_sh[N_DQ_ENTRIES-1:0];
   always_ff@(posedge clk)
     begin
	for(integer k = 0; k < 2; k = k + 1)
	  if(3'(k) < t_push_n)
	    r_dq_sh[r_dq_tail_ptr[`LG_DQ_ENTRIES-1:0] + `LG_DQ_ENTRIES'(k)] <= t_dq_push[k];
     end
   always_ff@(negedge clk)
     begin
	if(!reset && (r_dq_cnt != 'd0) && (t_dq_rd[r_dq_head_ptr[0]] != r_dq_sh[r_dq_head_ptr[`LG_DQ_ENTRIES-1:0]]))
	  begin
	     $display("DQ BANKS: the head entry differs from the flop copy");
	     $stop;
	  end
	if(!reset && (r_dq_cnt > 'd1) &&
	   (t_dq_rd[r_dq_next_head_ptr[0]] != r_dq_sh[r_dq_next_head_ptr[`LG_DQ_ENTRIES-1:0]]))
	  begin
	     $display("DQ BANKS: the head+1 entry differs from the flop copy");
	     $stop;
	  end
     end
`endif

   /* W3 (FE68K.md "Milestone 2"): with TC.E set a probe may walk the
    * 68040 tables, which only the l1d can (mmu040.sv): it goes to the LSU
    * (exec.sv w_mp_*), its rd from the mem PRF pool.  TC is final here: a
    * CSR write serializes, so nothing younger is allocated before it has
    * executed.  With TC.E clear a probe stays in the ALU (exec.sv w_pr_*) */
   function automatic uop_t probe_lsu(input uop_t u, input logic tce);
      logic m;
      m = (u.op == U_PROBE) & tce;
      probe_lsu = u;
      probe_lsu.is_int = u.is_int & !m;
      probe_lsu.is_mem = u.is_mem | m;
   endfunction
   /* assigns, not in the block below: it reads t_clr_dq and t_alloc, which come
    * from t_uop, and a default then an overwrite there loops forever in an
    * event-driven simulator (XSIM) */
   assign t_uop = probe_lsu(t_dq_rd[r_dq_head_ptr[0]], g_mmu_regs.tc[15]);
   assign t_uop2 = probe_lsu(t_dq_rd[r_dq_next_head_ptr[0]], g_mmu_regs.tc[15]);

   always_comb
     begin
	t_push_n = 3'd0;
	n_dq_tail_ptr = r_dq_tail_ptr;
	n_dq_head_ptr = r_dq_head_ptr;
	n_dq_next_head_ptr = r_dq_next_head_ptr;
	n_dq_next_tail_ptr = r_dq_next_tail_ptr;
	
	t_dq_empty = (r_dq_tail_ptr == r_dq_head_ptr);
	t_dq_next_empty = (r_dq_tail_ptr == r_dq_next_head_ptr);
	
	t_dq_full = (r_dq_tail_ptr[`LG_DQ_ENTRIES-1:0] == r_dq_head_ptr[`LG_DQ_ENTRIES-1:0]) && (r_dq_tail_ptr != r_dq_head_ptr);

	t_dq_next_full = (r_dq_next_tail_ptr[`LG_DQ_ENTRIES-1:0] == r_dq_head_ptr[`LG_DQ_ENTRIES-1:0]) && (r_dq_next_tail_ptr != r_dq_head_ptr);
	
	n_dq_cnt = r_dq_cnt;
		
	for(integer k = 0; k < 2; k = k + 1)
	  begin
	     t_dq_push[k] = fe_uop[k];
	  end
	/* the front end's lanes (fe_uisa.sv): lane 0 if there is room for it (and
	 * for lane 1 too when they are a pair), lane 1 with it if there is room */
	be_dq_free = (`LG_DQ_ENTRIES+1)'(N_DQ_ENTRIES) - r_dq_cnt;
	if(t_clr_dq)
	  begin
	     n_dq_tail_ptr = 'd0;
	     n_dq_head_ptr = 'd0;
	     n_dq_next_head_ptr = 'd1;
	     n_dq_next_tail_ptr = 'd1;
	     n_dq_cnt = 'd0;
	  end
	else
	  begin
	     t_push_n = fe_n;
	     n_dq_tail_ptr = r_dq_tail_ptr + (`LG_DQ_ENTRIES+1)'(fe_n);
	     n_dq_next_tail_ptr = r_dq_next_tail_ptr + (`LG_DQ_ENTRIES+1)'(fe_n);
	     n_dq_cnt = n_dq_cnt + (`LG_DQ_ENTRIES+1)'(fe_n);

	     if(t_alloc && !t_alloc_two)
	       begin
		  n_dq_head_ptr = r_dq_head_ptr + 'd1;
		  n_dq_next_head_ptr = r_dq_next_head_ptr + 'd1;
		  n_dq_cnt = n_dq_cnt - 'd1;
	       end
	     else if(t_alloc && t_alloc_two)
	       begin
		  n_dq_head_ptr = r_dq_head_ptr + 'd2;
		  n_dq_next_head_ptr = r_dq_next_head_ptr + 'd2;
		  n_dq_cnt = n_dq_cnt - 'd2;
	       end
	  end
     end // always_comb
   

   assign t_next_head_br = t_retire_two & t_rob_next_head.is_br;

`ifdef PIPETRACE
   always_ff@(negedge clk)
     begin
	if(!reset)
	  begin
	     if(t_alloc)
	       begin
		  pt_alloc({{(32-`LG_ROB_ENTRIES){1'b0}}, r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]},
			   t_alloc_uop.raw_insn, t_alloc_uop.eoi ? 1 : 0,
			   t_alloc_uop.insn_end ? 1 : 0, t_alloc_uop.mc ? 1 : 0);
	       end
	     if(t_alloc & t_alloc_two)
	       begin
		  pt_alloc({{(32-`LG_ROB_ENTRIES){1'b0}}, r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]},
			   t_alloc_uop2.raw_insn, t_alloc_uop2.eoi ? 1 : 0,
			   t_alloc_uop2.insn_end ? 1 : 0, t_alloc_uop2.mc ? 1 : 0);
	       end
	  end
     end // always_ff@ (negedge clk)
`endif

   /* top-down slot classification, shared by the TOPDOWN DPI and the HW_TOPDOWN
    * counters (reason codes in the TOPDOWN comment below) */
   wire [1:0] w_td_avail = t_dq_empty ? 2'd0 : (t_dq_next_empty ? 2'd1 : 2'd2);
   logic [2:0] t_td_be0, t_td_be1;
   always_comb
     begin
	t_td_be0 = 3'd0;
	t_td_be1 = 3'd0;
	if((w_td_avail != 2'd0) & !t_alloc)
	  begin
	     t_td_be0 = t_rob_full ? 3'd1 :
			t_uq_full ? 3'd2 :
			!(t_enough_iprfs & t_enough_fprfs & t_enough_fcrprfs) ? 3'd3 :
			r_oldest_first_pending ? 3'd4 :
			r_pending_fault ? 3'd5 : 3'd6;
	  end
	if((w_td_avail == 2'd2) & t_alloc & !t_alloc_two)
	  begin
	     t_td_be1 = t_rob_next_full ? 3'd1 :
			t_uq_next_full ? 3'd2 :
			!(t_enough_next_iprfs & t_enough_next_fprfs & t_enough_next_fcrprfs) ? 3'd3 :
			((t_uop.is_br & t_uop2.is_br) | t_uop.oldest_first | t_uop2.oldest_first | t_uop2.serializing_op) ? 3'd7 : 3'd6;
	  end
     end // always_comb
`ifdef TOPDOWN
   /* TOP-DOWN accounting (Verilator-only; +define+TOPDOWN, top.cc --topdown).  The
    * allocation stage is the dispatch point: 2 slots per cycle.  Each cycle report
    * the state, how many uops the decode queue OFFERS (0/1/2), how many allocated
    * and retired, and WHY an offered slot did not allocate:
    *   1 ROB full  2 uop queue full  3 PRF/FP/FCR free list short
    *   4 oldest-first pending  5 pending fault  6 other  7 pairing rule (slot 1 only:
    *   two branches, oldest-first or serializing second uop)
    * top.cc turns that into retiring / bad speculation / frontend / backend. */
   import "DPI-C" function void topdown_cycle(input int st, input int avail, input int nalloc,
					      input int nret, input int be0, input int be1);
   /* per-uop stage stamps: allocation here, scheduler entry / issue in exec.sv,
    * joined in top.cc by rob index at retirement */
   import "DPI-C" function void topdown_uop(input int ev, input int rob_ptr);
   import "DPI-C" function void topdown_retire_uop(input int rob_ptr, input longint alloc_c,
						   input longint complete_c, input longint retire_c,
						   input int is_br, input int is_store);
   always_ff@(negedge clk)
     begin
	if(!reset)
	  begin
	     if(t_alloc)
	       begin
		  topdown_uop(0, {{(32-`LG_ROB_ENTRIES){1'b0}}, r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]});
	       end
	     if(t_alloc & t_alloc_two)
	       begin
		  topdown_uop(0, {{(32-`LG_ROB_ENTRIES){1'b0}}, r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]});
	       end
	     if(t_retire)
	       begin
		  topdown_retire_uop({{(32-`LG_ROB_ENTRIES){1'b0}}, r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]},
				     t_rob_head.alloc_cycle, t_rob_head.complete_cycle, r_cycle,
				     {31'd0, t_rob_head.is_br}, {31'd0, t_rob_head.is_store});
	       end
	     if(t_retire & t_retire_two)
	       begin
		  topdown_retire_uop({{(32-`LG_ROB_ENTRIES){1'b0}}, r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0]},
				     t_rob_next_head.alloc_cycle, t_rob_next_head.complete_cycle, r_cycle,
				     {31'd0, t_rob_next_head.is_br}, {31'd0, t_rob_next_head.is_store});
	       end
	  end
     end // always_ff
   always_ff@(negedge clk)
     begin
	if(!reset)
	  begin
	     topdown_cycle({27'd0, r_state}, {30'd0, w_td_avail},
			   t_alloc ? (t_alloc_two ? 32'd2 : 32'd1) : 32'd0,
			   t_retire ? (t_retire_two ? 32'd2 : 32'd1) : 32'd0,
			   {29'd0, t_td_be0}, {29'd0, t_td_be1});
	  end
     end // always_ff
`endif

`ifdef HW_TOPDOWN
   /* HW_TOPDOWN: the TOPDOWN accounting above as synthesizable counters (r9999
    * 6bab220), so the card can measure it.  pmu_sel picks one, pmu_value is that
    * counter one cycle later (core_l1d_l1i adds a stage).  The events are flopped
    * first (r_td_*) so each 48-bit adder sees only flops, not the allocation logic.
    *   0 cycles                     1 uops retired        2 uops allocated
    *   3 frontend-latency slots (ACTIVE, nothing offered: 2 per cycle)
    *   4 frontend-bandwidth slots (ACTIVE, one offered: 1 per cycle)
    *   5..11 offered-but-not-allocated slots by reason 1..7 (ROB full, uop queue
    *         full, free list short, oldest-first pending, pending fault, other: a
    *         serializing uop waiting for the ROB to empty, pairing rule)
    *   12 cycles outside ACTIVE, of which
    *   13 serializing (ALLOC_FOR_SERIALIZE, WAIT_FOR_SERIALIZE_AND_RESTART, CACHE_FLUSH)
    *   14 stopped (STOP: Linux's idle loop); the rest is mispredicts and exceptions
    *   15 mispredicts */
   localparam N_PMU = 16;
   logic [47:0] r_pmu[N_PMU-1:0];
   logic [1:0] 	r_td_avail, r_td_nalloc, r_td_nret;
   logic [2:0] 	r_td_be0, r_td_be1;
   logic 	r_td_active, r_td_serial, r_td_stopped, r_td_mispredict;
   logic [1:0] 	t_pmu_inc[N_PMU-1:0];
   logic [47:0] r_pmu_value;
   assign pmu_value = r_pmu_value;
   always_ff@(posedge clk)
     begin
	r_td_active <= (r_state == ACTIVE);
	r_td_serial <= (r_state == ALLOC_FOR_SERIALIZE) | (r_state == WAIT_FOR_SERIALIZE_AND_RESTART) |
		       (r_state == CACHE_FLUSH);
	r_td_stopped <= (r_state == STOPPED);
	r_td_mispredict <= (r_state == ACTIVE) & (n_state == DRAIN) & !n_m68k_stop_pend;
	r_td_avail <= w_td_avail;
	r_td_nalloc <= t_alloc ? (t_alloc_two ? 2'd2 : 2'd1) : 2'd0;
	r_td_nret <= t_retire ? (t_retire_two ? 2'd2 : 2'd1) : 2'd0;
	r_td_be0 <= t_td_be0;
	r_td_be1 <= t_td_be1;
     end // always_ff
   always_comb
     begin
	t_pmu_inc[0] = 2'd1;
	t_pmu_inc[1] = r_td_nret;
	t_pmu_inc[2] = r_td_nalloc;
	t_pmu_inc[3] = (r_td_active & (r_td_avail == 2'd0)) ? 2'd2 : 2'd0;
	t_pmu_inc[4] = (r_td_active & (r_td_avail == 2'd1)) ? 2'd1 : 2'd0;
	for(integer k = 1; k < 8; k = k + 1)
	  begin
	     /* be0 is set only when nothing allocated, be1 only when one did: at
	      * most one of them names a reason in a cycle */
	     t_pmu_inc[4 + k] = !r_td_active ? 2'd0 :
				(r_td_be0 == k[2:0]) ? r_td_avail :
				(r_td_be1 == k[2:0]) ? 2'd1 : 2'd0;
	  end // for (integer k = 1; k < 8; k = k + 1)
	t_pmu_inc[12] = {1'b0, !r_td_active};
	t_pmu_inc[13] = {1'b0, r_td_serial};
	t_pmu_inc[14] = {1'b0, r_td_stopped};
	t_pmu_inc[15] = {1'b0, r_td_mispredict};
     end // always_comb
   always_ff@(posedge clk)
     begin
	for(integer k = 0; k < N_PMU; k = k + 1)
	  begin
	     r_pmu[k] <= reset ? 48'd0 : (r_pmu[k] + {46'd0, t_pmu_inc[k]});
	  end // for (integer k = 0; k < N_PMU; k = k + 1)
	r_pmu_value <= r_pmu[pmu_sel];
     end // always_ff
`else
   assign pmu_value = 48'd0;
`endif

`ifdef FORMAL
   // cover: can the BMC reach a committed Reserved Instruction (the P-mode-hazard gate)?
   always_ff@(posedge clk)
     if(!reset)
       cover((r_state == ARCH_FAULT) && t_rob_head.is_ii);
`endif





`ifdef FORMAL_ROBWR_MON
   /* ------------------------------------------------------------------------
    * ROB write-integrity monitor (2026-09-05).  Three field-writers exist
    * (bundle_1, bundle_2, core_mem_rsp) across two always_ff blocks with
    * independent pointer fanouts.  Prove, in RTL, that
    *   [0] the two exec bundles never target the same slot in one cycle,
    *   [1] bundle_1 never writes a slot already marked complete,
    *   [2] bundle_2 never writes a slot already marked complete,
    *   [3] a mem response never completes an already-complete slot,
    *   [4] a mem response never collides with an exec bundle on one slot.
    * If these PROVE, a ring row with foreign fields (wr_echo mismatch) can only
    * be a physical mis-latch, never a logical double/misdirected write.
    * ENV: core_mem_rsp is a free input at -top core; a scoreboard tracks
    * outstanding request rob_ptrs and r_fml_env_ok goes 0 forever on any
    * response to a non-outstanding slot -- all bads are gated by it, so the
    * proof quantifies only over protocol-legal environments.
    * ---------------------------------------------------------------------- */
`ifdef FORMAL_ROBWR_PORTS
   output logic [4:0] fml_robwr_badv;
   output logic [2:0] fml_robwr_act;
`endif
   logic [N_ROB_ENTRIES-1:0] r_fml_out;
   logic r_fml_env_ok;
   logic [4:0] r_fml_badv;
   logic [2:0] r_fml_act;
   wire [`LG_ROB_ENTRIES-1:0] w_fml_p1 = t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:0];
   wire [`LG_ROB_ENTRIES-1:0] w_fml_p2 = t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:0];
   wire [`LG_ROB_ENTRIES-1:0] w_fml_pm = core_mem_rsp.rob_ptr[`LG_ROB_ENTRIES-1:0];
   wire w_fml_rsp_legal = core_mem_rsp_valid & r_fml_out[w_fml_pm];
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_fml_out <= 'd0;
	     r_fml_env_ok <= 1'b1;
	     r_fml_badv <= 5'd0;
	     r_fml_act <= 3'd0;
	  end
	else
	  begin
	     if(t_clr_rob)
	       begin
		  r_fml_out <= 'd0;
	       end
	     else
	       begin
		  if(core_mem_req_valid & core_mem_req_ack)
		    begin
		       r_fml_out[core_mem_req.rob_ptr[`LG_ROB_ENTRIES-1:0]] <= 1'b1;
		    end
		  if(core_mem_rsp_valid)
		    begin
		       r_fml_out[w_fml_pm] <= 1'b0;
		    end
	       end
	     if(core_mem_rsp_valid & !r_fml_out[w_fml_pm])
	       begin
		  r_fml_env_ok <= 1'b0;
	       end
	     /* a response is only protocol-legal THIS cycle if it targets an
	      * outstanding request; the sticky env_ok covers history, the
	      * combinational term covers the violating cycle itself. */
	     if(r_fml_env_ok)
	       begin
		  r_fml_badv[0] <= r_fml_badv[0] | (t_complete_valid_1 & t_complete_valid_2 & (w_fml_p1 == w_fml_p2));
		  r_fml_badv[1] <= r_fml_badv[1] | (t_complete_valid_1 & r_rob_complete[w_fml_p1]);
		  r_fml_badv[2] <= r_fml_badv[2] | (t_complete_valid_2 & r_rob_complete[w_fml_p2]);
		  r_fml_badv[3] <= r_fml_badv[3] | (w_fml_rsp_legal & r_rob_complete[w_fml_pm]);
		  r_fml_badv[4] <= r_fml_badv[4] | (w_fml_rsp_legal &
						    ((t_complete_valid_1 & (w_fml_p1 == w_fml_pm)) |
						     (t_complete_valid_2 & (w_fml_p2 == w_fml_pm))));
	       end
	     r_fml_act[0] <= r_fml_act[0] | t_complete_valid_1;
	     r_fml_act[1] <= r_fml_act[1] | t_complete_valid_2;
	     r_fml_act[2] <= r_fml_act[2] | (core_mem_rsp_valid & r_fml_env_ok & r_fml_out[w_fml_pm]);
	  end
     end // always_ff
`ifdef FORMAL_ROBWR_PORTS
   assign fml_robwr_badv = r_fml_badv;
   assign fml_robwr_act = r_fml_act;
`endif
`ifdef VERILATOR
   always_ff@(posedge clk)
     begin
	if(|r_fml_badv)
	  begin
	     $display("[ROBWR-BAD] cyc=%0d badv=%b", r_cycle, r_fml_badv);
	     $stop();
	  end
     end
`endif
`endif //  FORMAL_ROBWR_MON

endmodule

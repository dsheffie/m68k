`include "uop.vh"
`include "rob.vh"
`include "uisa_csr.vh"

`ifdef VERILATOR
/* sim-only: a uisa CSR's reset value (top.cc --cacr; 0 for the others) */
import "DPI-C" function int uisa_csr_preload(input int csr);
import "DPI-C" function void report_exec(input int int_valid, 
					 input int int_blocked,
					 input int mem_valid, 
					 input int mem_blocked,
					 input int fp_valid, 
					 input int fp_blocked,
					 input int iq_full,
					 input int mq_full,
					 input int fq_full,
					 input int blocked_by_store,
					 input int int_ready
					 );
`endif

module exec(clk, m68k_mode,
	    bwb_rob_valid,
	    bwb_rob,
	    bwb_rob_data,
	    gsr_s,
	    rsto,
	    reset,
	    fp_ret_valid,
	    fp_ret_flags,
	    fp_ret_two_valid,
	    fp_ret_two_flags,
	    fp_ret_pc,
	    fp_ret_two_pc,
`ifdef VERILATOR
	    clear_cnt,
`endif
	    divide_ready,
	    ds_done,
	    restart_complete,
	    head_of_rob_ptr_valid,
	    head_of_rob_ptr,
	    rob_one_insn,
	    gflow_ser,
	    ser_order,
	    ser_first_ptr,
	    dbg_exec_snap,
	    uq_wait,
	    mq_wait,
	    fp_uq_wait,
	    dbg_memop_idx,
	    dbg_memop_pc,
	    uq_full,
	    uq_next_full,
	    uq_uop,
	    uq_uop_two,
	    uq_push,
	    uq_push_two,
	    complete_bundle_1,
	    complete_valid_1,
	    complete_bundle_2,
	    complete_valid_2,
`ifdef ENABLE_ALU1
	    complete_bundle_3,
	    complete_valid_3,
`endif
	    mem_req,
	    mem_req_valid, 
	    mem_req_ack,
	    //tell rob store data has been read
	    core_store_data_ptr,
	    core_store_data_ptr_valid,
	    core_store_data_flags,
	    core_store_flags_valid,
	    core_store_flags_ptr,
	    mem_rsp_dst_ptr_in,
	    mem_rsp_dst_valid_in,
	    mem_rsp_fp_dst_in,
	    mem_rsp_fp_fmt,
	    mem_rsp_fp_hi,
	    mem_rsp_rob_ptr,
	    mem_rsp_faulted,
	    mem_rsp_load_data,
	    mem_rsp_valid,
	    mem_rsp_lsu_hold,
	    mem_rsp_lsu_idx,
	    mem_blk_valid,
	    mem_blk_code,
	    mem_blk_st,
	    mem_wake_valid,
	    mem_tlb_busy,
	    lsu_st_pending,
	    mem_st_done_valid,
	    mem_st_done_idx,
	    lsu_sb,
	    restart_color,
	    mem_color_pending,
	    retired_rob_ptr_valid,
	    retired_rob_ptr_two_valid,
	    retired_rob_ptr,
	    retired_rob_ptr_two,
	    g_mmu_regs,
	    atc_flush,
	    g_fault_wr
	    );
   input logic clk;
   input logic reset;
   /* the committed guest SR's S bit (core.sv r_gsr_s): the privilege of a .gd /
    * .gp access (every gsr write serializes, decode_uisa.sv) */
   input logic 	      gsr_s;
   /* CSR 0x25 bit 0: the reset output (68040 RSTO), high for the 512 cycles of a
    * RESET instruction (the uisa tree's millicode/system.s reset_insn) */
   output logic	      rsto;
   /* S7: a folded base update was written (the value, for the co-sim's ROB copy) */
   output logic bwb_rob_valid;
   output logic [`LG_ROB_ENTRIES-1:0] bwb_rob;
   output logic [`M_WIDTH-1:0] bwb_rob_data;
       
   /* the IEEE flags {NV,DZ,OF,UF,NX} the FP ops retiring this cycle raised, ORed
    * into the fflags CSR */
   /* the FP ops retiring this cycle, oldest first (core.sv) */
   input logic		      fp_ret_valid;
   input fp_flags_t	      fp_ret_flags;
   input logic		      fp_ret_two_valid;
   input fp_flags_t	      fp_ret_two_flags;
   /* their 68k instructions' addresses (FPIAR) */
   input logic [31:0]	      fp_ret_pc;
   input logic [31:0]	      fp_ret_two_pc;

   




   
   
`ifdef VERILATOR
   input logic [31:0] clear_cnt;
`endif
   output logic       divide_ready;
   input logic ds_done;
   input logic restart_complete;
   input logic head_of_rob_ptr_valid;
   input logic [`LG_ROB_ENTRIES-1:0] head_of_rob_ptr;
   /* the ROB is one serialized instruction (core.sv): every uop in it is
    * non-speculative, as the head is */
   input logic rob_one_insn;
   /* B0 (FE68K.md): the uops in the ROB are a serialized re-run's (core.sv
    * r_gflow_ser): an uncached guest access by a uop of a flow is made, not
    * trapped (GFAULT_FLOW); and the order in which they may go (ser_order:
    * only the oldest uop not yet completed cleanly, ser_first_ptr) */
   input logic gflow_ser;
   /* MA: in m68k mode a guest access that stays in its page is not misaligned
    * (the L1D makes it in line, or in two passes); in uisa mode the uisa ISS
    * stops at every misaligned access, so the natural-alignment rule stands */
   input logic m68k_mode;
   input logic ser_order;
   input logic [`LG_ROB_ENTRIES-1:0] ser_first_ptr;
   output logic [319:0] dbg_exec_snap;   /* STALL_SNAP: head/scheduler/LSU/PRF state for the AXI debug port */
      
   localparam N_ROB_ENTRIES = (1<<`LG_ROB_ENTRIES);   
   output logic [N_ROB_ENTRIES-1:0]  uq_wait;
   output logic [N_ROB_ENTRIES-1:0]  mq_wait;
   output logic [N_ROB_ENTRIES-1:0]  fp_uq_wait;
   /* DEBUG: ROB-indexed PC of the last memory op scheduled into each ROB slot.
    * Written at the one-mem-op-per-cycle schedule point (t_pop_mem_uq); survives
    * squash (only overwritten when the slot is reused).  Snarfed by rob index to
    * identify a memory op that stranded its L1D r_rob_inflight bit but never
    * retired (the FP-wedge orphan). */
   input logic [`LG_ROB_ENTRIES-1:0] dbg_memop_idx;
   output logic [31:0] 		     dbg_memop_pc;
   
   output logic 			     uq_full;
   output logic 			     uq_next_full;
   
   input 				     uop_t uq_uop;
   input 				     uop_t uq_uop_two;
   
   input logic 				     uq_push;
   input logic 				     uq_push_two;
   
   output 	complete_t complete_bundle_1;
   output logic complete_valid_1;
   output 	complete_t complete_bundle_2;
   output logic complete_valid_2;
`ifdef ENABLE_ALU1
   /* S8: ALU1's completions (never a fault, a branch or a restart) */
   output 	complete_t complete_bundle_3;
   output logic complete_valid_3;
`endif


   output 	mem_req_t mem_req;
   output 	logic mem_req_valid;
   input logic 	      mem_req_ack;

   
   output logic [`LG_ROB_ENTRIES-1:0] core_store_data_ptr;
   output logic 		      core_store_data_ptr_valid;
   output logic 		      core_store_data_flags;    /* (a st.N.f: complete at the next two) */
   output logic 		      core_store_flags_valid;
   output logic [`LG_ROB_ENTRIES-1:0] core_store_flags_ptr;
   
   
   input logic [`LG_PRF_ENTRIES-1:0] mem_rsp_dst_ptr_in;
   input logic 			     mem_rsp_dst_valid_in;
   input logic 			     mem_rsp_fp_dst_in;
   input logic [1:0]		     mem_rsp_fp_fmt;
   input logic [47:0]		     mem_rsp_fp_hi;
   input logic [`MEM_WIDTH-1:0]	     mem_rsp_load_data;
   input logic [`LG_ROB_ENTRIES-1:0] mem_rsp_rob_ptr;
   input logic 			     mem_rsp_faulted;   /* the access trapped */
   /* LSU: a completing simple load frees its entry (mem_rsp_valid & lsu_hold);
    * a block parks it with a code; a wakeup makes it issuable again */
   input logic 			     mem_rsp_valid;
   input logic 			     mem_rsp_lsu_hold;
   input logic [`LG_MEM_SCHED_ENTRIES-1:0] mem_rsp_lsu_idx;
   input logic 			     mem_blk_valid;
   input 			     blk_code_t mem_blk_code;
   input logic [(1<<`LG_MEM_SCHED_ENTRIES)-1:0] mem_blk_st;
   input logic 			     mem_wake_valid;
   input logic 			     mem_tlb_busy;   /* a dtlb walk is pending (BLK_TLB release) */
   /* the LSU holds a store (unretired, or retired and not yet written by the
    * l1d): a flush waits for none before it invalidates the L1I line */
   output logic 			     lsu_st_pending;
   input logic 			     mem_st_done_valid;
   input logic [`LG_MEM_SCHED_ENTRIES-1:0] mem_st_done_idx;
   output 			     lsu_sb_t lsu_sb;
   /* restart color: flips at every restart; stamped into each memory request */
   output logic 		     restart_color;
   /* a request of color c is between issue and the l1d (AGU stage / request FIFO) */
   output logic [1:0] 		     mem_color_pending;
   /* retirement: a plain store in the LSU becomes committable */
   input logic 			     retired_rob_ptr_valid;
   input logic 			     retired_rob_ptr_two_valid;
   input logic [`LG_ROB_ENTRIES-1:0] retired_rob_ptr;
   input logic [`LG_ROB_ENTRIES-1:0] retired_rob_ptr_two;
   /* W2: the guest MMU CSRs and the ATC flush (machine.vh g_mmu_regs_t,
    * atc_flush_t; below, after the CSR file) */
   output g_mmu_regs_t g_mmu_regs;
   output atc_flush_t atc_flush;
   /* W5: the access-fault assist's fault CSR write (core.sv, machine.vh) */
   input g_fault_wr_t g_fault_wr;

   /* int-domain mem writeback: an FP mem result (mem_rsp_fp_dst) writes the FP
    * PRF, not the int PRF.  int/FP physical reg numbers OVERLAP, so int-domain
    * wakeup/bypass must gate on this -- else an FP load whose FP pdst happens to
    * equal an int op's source pdst would falsely forward FP data into the int op. */
   /* PRODUCER-SIDE $zero GUARD (mem).  rf4r2w refuses to WRITE physreg 0
    * (wrptr0 != 'd0, the r0/SSNOP fix) but nothing refused to BYPASS onto it: a
    * producer with dst==0 was blocked from the register file yet would still
    * forward its result to every consumer reading $zero.  That asymmetry is the
    * hazard; the decode-side work only removed some of the readers.  Qualifying
    * the single valid signal here covers every mem forward and wakeup compare at
    * once.  Per the decode audit this is currently redundant (all 13 integer
    * loads set dst_valid=(rt!='d0)), which is the point --
    * it makes the invariant STRUCTURAL instead of resting on ~68 per-arm guards,
    * two of which were already found missing this month. */
   /* the effective load response */
   wire [`LG_PRF_ENTRIES-1:0] mem_rsp_dst_ptr = mem_rsp_dst_ptr_in;
   wire mem_rsp_dst_valid = mem_rsp_dst_valid_in;
   wire mem_rsp_fp_dst = mem_rsp_fp_dst_in;
   wire w_mem_rsp_int_valid = mem_rsp_dst_valid & ~mem_rsp_fp_dst &
			      (mem_rsp_dst_ptr != 'd0);
   wire [`M_WIDTH-1:0] w_mem_rsp_int_data = mem_rsp_load_data[`M_WIDTH-1:0];

   /* S7: a memory uop's folded base update (uop.vh bdst): bdst = srcA +
    * sext(binc), computed beside the address in the AGU stage (r_mem_ready,
    * the cycle after the pick) and written there into the PRF's BASE bank
    * through its own write port (rf4r2w wr2), with its wakeup and bypass a
    * third result bus beside the ALU's (t_iwb) and the load's (mem_rsp): a
    * dependent picked this cycle reads it next cycle, as behind an addi.  It
    * does not wait for the access, nor take the load's write port.  Not on a
    * store's commit pass (its srcA may be freed by then).  A re-issued access
    * (an LSU block, an uncached access at the head) writes the same value
    * again.  A faulting uop's write is harmless: the uop never retires, so
    * its bdst never enters the retire RAT and is freed at the recovery. */
   logic w_bwb_valid;
   logic [`LG_PRF_ENTRIES-1:0] w_bwb_dst;
   logic [`M_WIDTH-1:0] w_bwb_data;
   /* MULx.L #imm,Dh:Dl (uop.vh bdst): the multiplier writes the high word
    * through the same port, in the cycle it writes the low one.  The memory
    * scheduler keeps the port free for it: no uop with a base update is
    * picked the cycle before (w_mul_bnext). */
   wire 	w_mul_bdst_val, w_mul_bnext;
   wire [`LG_PRF_ENTRIES-1:0] w_mul_bdst;
   /* S8: the port-2 bus.  The PRF's BASE-bank write port (rf4r2w wr2) and
    * the third wakeup / bypass tag carry the AGU's base update or, in a
    * cycle without one, ALU1's result (machine.vh ENABLE_ALU1).  Every
    * consumer of the base update (the scheduler wakeups, the forwards, the
    * in-flight clear, the debug shadows) reads this bus, so ALU1 adds no
    * register-tag compare anywhere.  ALU1 never issues a register writer into
    * a cycle with a base update (w_bwb_next): the AGU wins. */
   logic w_p2_valid;
   logic [`LG_PRF_ENTRIES-1:0] w_p2_dst;
   logic [`M_WIDTH-1:0] w_p2_data;
   /* S8: ALU1's NZVC write (a second icc write port and wakeup tag; 0 without
    * ENABLE_ALU1) */
   logic w_a1_flags;
   logic [`LG_ICC_PRF_ENTRIES-1:0] w_a1_icc_dst;
   logic [3:0] w_a1_icc;
`ifdef ENABLE_ALU1
   /* ALU1's pick (t_picked1_uop), its execute stage (alu1_uop, r_start_alu1) */
   uop_t t_picked1_uop, alu1_uop;
   logic r_start_alu1;
`endif
   


   
   
   localparam N_INT_SCHED_ENTRIES = 1<<`LG_INT_SCHED_ENTRIES;
   localparam logic [N_INT_SCHED_ENTRIES-1:0] INT_SCHED_USABLE = {N_INT_SCHED_ENTRIES{1'b1}} >> (N_INT_SCHED_ENTRIES - `INT_SCHED_ENTRIES);
   
   localparam N_MQ_ENTRIES = (1<<`LG_MQ_ENTRIES);
   localparam N_INT_PRF_ENTRIES = (1<<`LG_PRF_ENTRIES);
   localparam N_FP_PRF_ENTRIES = (1<<`LG_FP_PRF_ENTRIES);
   
   localparam N_UQ_ENTRIES = (1<<`LG_UQ_ENTRIES);
   localparam N_MEM_UQ_ENTRIES = (1<<`LG_MEM_UQ_ENTRIES);
   localparam N_MEM_DQ_ENTRIES = (1<<`LG_MEM_DQ_ENTRIES);
   
      
   logic [N_INT_PRF_ENTRIES-1:0]  r_prf_inflight, n_prf_inflight;

   /* FP register file: clustered/banked (fp_regfile, instanced below).  The read
    * ports are synchronous: rd0/rd1 = the FP queue's operands, rd2 = the mem
    * pipe's (srcB). */
   logic [`FP_WIDTH-1:0] 	  w_fp_srcA, w_fp_srcB;
   logic [`FP_WIDTH-1:0] 	  r_fp_rd_srcB;
   logic [N_FP_PRF_ENTRIES-1:0]   r_fp_prf_inflight, n_fp_prf_inflight;

   logic 			  t_wr_int_prf;
   /* the FPCR's rounding mode and precision (CSR 0x20; assigned after the CSR
    * file).  A write of it serializes (csrw), so they are stable per FP op */
   logic [1:0] w_fpcr_rm, w_fpcr_prec;
   
   logic	t_overflow;
   logic	t_trap;
   
   logic 	t_take_br;
   logic 	t_odd_tgt;   /* a 68k jump to an odd pc */
   logic 	t_br_go;   /* the jump is made, to the next pc too (rob.vh br_go) */
   logic 	t_mispred_br;
   logic 	t_alu_valid;
      
   
   mem_req_t r_mem_q[N_MQ_ENTRIES-1:0];
   logic [`LG_MQ_ENTRIES:0] r_mq_head_ptr, n_mq_head_ptr;
   logic [`LG_MQ_ENTRIES:0] r_mq_tail_ptr, n_mq_tail_ptr;
   logic [`LG_MQ_ENTRIES:0] r_mq_next_tail_ptr, n_mq_next_tail_ptr;
   mem_req_t t_mem_tail, t_mem_head;
   logic 		    mem_q_full,mem_q_next_full, mem_q_empty;


   
   

   
   

   logic 	t_pop_uq,t_pop_mem_uq;
   logic 	r_mem_ready;
   
   
   localparam E_BITS = `M_WIDTH-16;
   localparam HI_EBITS = `M_WIDTH-32;
   
   logic [`M_WIDTH-1:0] t_mem_simm;
   logic [`M_WIDTH-1:0] t_result;

   
   
   logic [`M_WIDTH-1:0] t_pc;
   /* the fall-through (uop.vh npc): an op's not-taken target, link and
    * restart */
   logic [`M_WIDTH-1:0] t_npc;
   logic 	t_srcs_rdy;

   
   wire [`M_WIDTH-1:0] w_srcA, w_srcB;
   wire [`M_WIDTH-1:0] w_mem_srcA, w_mem_srcB;
   wire [`M_WIDTH-1:0] w_mem_srcC;   /* an indexed access's index (rf port 4) */
   
   logic 	r_fwd_int_srcA, r_fwd_int_srcB;
   /* S7: forwarded from a folded base update (w_bwb_*) */
   logic 	r_fwd_bwb_srcA, r_fwd_bwb_srcB, r_fwd_bwb_mem_srcA, r_fwd_bwb_mem_srcC;
   logic 	t_fwd_bwb_mem_srcA, t_fwd_bwb_mem_srcC;
   logic 	r_fwd_mem_srcA, r_fwd_mem_srcB;

   logic t_fwd_int_mem_srcA,t_fwd_mem_mem_srcA;
   logic r_fwd_int_mem_srcA,r_fwd_mem_mem_srcA;
   logic t_fwd_int_mem_srcC,t_fwd_mem_mem_srcC;
   logic r_fwd_int_mem_srcC,r_fwd_mem_mem_srcC;
   
   /* Dedicated forward-DATA registers, one per forward flag, captured in the
    * SAME if() that sets the flag.  ROOT-CAUSE FIX for the 2026-09-02/03 stale
    * forward (4 silicon ring captures, fwd_sel field): the flags are one-shot
    * but the old free-running result registers (since removed) were overwritten EVERY
    * cycle, so any consumer that executes later than pick+1 forwards a LATER
    * producer's value.  Capture 20260903_120637 shows it exactly: two load
    * responses one cycle apart, the bnez forwarded from MEM and received the
    * SECOND load's data (the ra value, non-zero) while its own producer had
    * written 0 -- so the never-taken __free_hook branch was taken and jr t9
    * jumped to 0.  REG_L1D_RSP moved the timing and the fault survived, which
    * proves the defect is this flag/data lifetime mismatch and not the L1D
    * response path.  With the data captured beside its flag the pair cannot
    * desynchronise, whatever the pick-to-execute delay. */
   logic [`M_WIDTH-1:0]     r_fwd_srcA_data, r_fwd_srcB_data;
   logic [`M_WIDTH-1:0]     r_fwd_mem_srcA_data;
   logic [`M_WIDTH-1:0]     r_fwd_mem_srcC_data;
      
   logic [`M_WIDTH-1:0] t_srcA, t_srcB;
   logic [`M_WIDTH-1:0] t_mem_srcA;
   logic [`M_WIDTH-1:0] t_mem_srcC;
   
   
   logic [`M_WIDTH-1:0] t_cpr0_srcA;
   
   
   logic 	t_unimp_op;
   logic 	t_fault;
   

   logic 	t_start_mul;
   logic 	w_mul_hi;   /* the completing multiply writes the high word (uisa mulh, mulhu) */
   logic 	t_mul_complete;
   logic [`LG_PRF_ENTRIES-1:0] w_mul_dst;
   logic 	w_mul_dst_val, w_mul_cc;
   logic 	t_iwb, t_iwb_flags;
   logic [`LG_PRF_ENTRIES-1:0] t_iwb_dst;
   logic [`M_WIDTH-1:0] t_iwb_data;
   logic [3:0] 	t_iwb_icc;
   logic [`LG_ICC_PRF_ENTRIES-1:0] t_iwb_icc_dst;
   /* the ALU writes NZVC (t_wr_flags, t_icc_out) / X (t_wr_x, t_x_out), with or
    * without a register; the X writeback is the ALU's alone */
   logic 	t_wr_flags, t_wr_x, t_x_out;
   logic 	t_iwb_x;
   logic [`LG_X_PRF_ENTRIES-1:0] t_iwb_x_dst;
   wire 	w_iwb_xwr = r_start_int & t_wr_x;
   /* ... and u, the millicode predicate (t_wr_u, t_u_out): the probes .us/.ua */
   logic 	t_wr_u, t_u_out;
   logic 	t_iwb_u;
   logic [`LG_U_PRF_ENTRIES-1:0] t_iwb_u_dst;
   wire 	w_iwb_uwr = r_start_int & t_wr_u;
   /* ... and the mem pipe's: a probe's u, written with its response (W3, w_mwb_u*) */
   logic 	w_mwb_uwr, w_mwb_u;
   logic [`LG_U_PRF_ENTRIES-1:0] w_mwb_u_dst;
   logic [31:0] w_s_op2;	/* operand 2 (the datapath below) */
   logic [63:0] w_div_y;	/* int_divider: {remainder, quotient} */
   logic [(`M_WIDTH*2)-1:0] t_mul_result;
   
   logic [`LG_ROB_ENTRIES-1:0] t_rob_ptr_out;

   
   
   logic [`MAX_LAT:0] r_wb_bitvec, n_wb_bitvec;

   /* divider */
   logic 	t_div_ready, t_signed_div, t_start_div;
   logic [`LG_ROB_ENTRIES-1:0] t_div_rob_ptr_out;
   logic 			    t_div_complete;

   logic [N_ROB_ENTRIES-1:0] 	    r_uq_wait, r_mq_wait, r_fp_uq_wait;
   /* DEBUG mem-op PC shadow, ROB-indexed (see dbg_memop_pc port). */
   logic [31:0] 		    r_memop_pc [N_ROB_ENTRIES-1:0];
   /* non mem uop queue: banked by entry parity into LUTRAM (r9999 f939744).
    * The two pushes go to tail/tail+1 and the two reads to head/head+1, which
    * always differ in parity, so each bank needs one write and one read port
    * (as the ROB's even/odd banks): as flops it was a 2-write-port mux per bit
    * and an 8:1 read mux. */
   localparam N_UQ_BANK = N_UQ_ENTRIES/2;
   (* ram_style = "distributed" *) uop_t r_uq_even[N_UQ_BANK];
   (* ram_style = "distributed" *) uop_t r_uq_odd[N_UQ_BANK];
   logic [`LG_UQ_ENTRIES-2:0] r_uq_even_raddr, r_uq_odd_raddr;
   logic [`LG_UQ_ENTRIES-2:0] t_uq_even_waddr, t_uq_odd_waddr;
   logic t_uq_even_we, t_uq_odd_we;
   uop_t t_uq_even_wdata, t_uq_odd_wdata;
   uop_t t_uq_even_rdata, t_uq_odd_rdata;
   uop_t uq, int_uop;
   /* ENABLE_UQ_DUAL_POP: second uq entry written into a second free entry */
   uop_t uq2;
   logic t_pop_uq2;
   logic 			    r_start_int;
   
   
   
   logic 			    t_uq_read, t_uq_empty, t_uq_full, t_uq_next_full;
   logic [`LG_UQ_ENTRIES:0] 	    r_uq_head_ptr, n_uq_head_ptr;
   logic [`LG_UQ_ENTRIES:0] 	    r_uq_tail_ptr, n_uq_tail_ptr;
   logic [`LG_UQ_ENTRIES:0] 	    r_uq_next_head_ptr, n_uq_next_head_ptr;
   logic [`LG_UQ_ENTRIES:0] 	    r_uq_next_tail_ptr, n_uq_next_tail_ptr;

   /* mem uop queue */
   uop_t r_mem_uq[N_MEM_UQ_ENTRIES];
   uop_t t_mem_uq, mem_uq;
   logic 	      t_mem_uq_read, t_mem_uq_empty, t_mem_uq_full,
		      t_mem_uq_next_full;
   
   logic [`LG_MEM_UQ_ENTRIES:0]  r_mem_uq_head_ptr, n_mem_uq_head_ptr;
   logic [`LG_MEM_UQ_ENTRIES:0]  r_mem_uq_tail_ptr, n_mem_uq_tail_ptr;
   logic [`LG_MEM_UQ_ENTRIES:0] r_mem_uq_next_head_ptr, n_mem_uq_next_head_ptr;
   logic [`LG_MEM_UQ_ENTRIES:0] r_mem_uq_next_tail_ptr, n_mem_uq_next_tail_ptr;

   /* LSU: the memory scheduler (rv64core's age-matrix scheduler, extended to
    * hold loads until answered and stores until written -- see the LSU block) */
   localparam N_MEM_SCHED_ENTRIES = 1<<`LG_MEM_SCHED_ENTRIES;
   localparam logic [N_MEM_SCHED_ENTRIES-1:0] MEM_SCHED_USABLE = {N_MEM_SCHED_ENTRIES{1'b1}} >> (N_MEM_SCHED_ENTRIES - `MEM_SCHED_ENTRIES);
   uop_t r_mem_sched_uops[N_MEM_SCHED_ENTRIES-1:0];
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_valid, n_mem_sched_valid;
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_ld, n_mem_sched_ld;          /* simple load */
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_st, n_mem_sched_st;          /* plain store */
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_old1, n_mem_sched_old1;      /* cas / mov16: a held op that issues only when oldest */
   /* mov16 (S_MOV16): its read pass is done (the l1d's wakeup); it re-issues
    * as its write pass, S_MOV16W at srcD (t_picked_mem_uop) */
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_m16w, n_mem_sched_m16w;
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_mg, n_mem_sched_mg;          /* cas, st.c: needs its store data (captured) before issue */
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_mv, n_mem_sched_mv;          /* FGET / FSET: register move, no memory ordering */
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_issued, n_mem_sched_issued;  /* address pass issued */
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_sd_sel, n_mem_sched_sd_sel;  /* store data read issued */
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_sd_ok, n_mem_sched_sd_ok;    /* store data in the l1d */
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_ret, n_mem_sched_ret;        /* store retired */
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_cmt, n_mem_sched_cmt;        /* store commit issued */
   blk_code_t r_mem_sched_blk[N_MEM_SCHED_ENTRIES-1:0];
   blk_code_t n_mem_sched_blk[N_MEM_SCHED_ENTRIES-1:0];
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_blk_st[N_MEM_SCHED_ENTRIES-1:0];   /* LSU-owned block: stores waited on */
   logic [N_MEM_SCHED_ENTRIES-1:0] n_mem_sched_blk_st[N_MEM_SCHED_ENTRIES-1:0];
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_matrix[N_MEM_SCHED_ENTRIES-1:0];
   logic [N_MEM_SCHED_ENTRIES-1:0] n_mem_sched_matrix[N_MEM_SCHED_ENTRIES-1:0];
   logic [N_MEM_SCHED_ENTRIES-1:0] t_mem_entry_rdy, t_mem_elig, t_mem_strict, t_mem_pending, t_mem_st_live;
   logic [N_MEM_SCHED_ENTRIES-1:0] t_mem_alloc_entry, t_mem_select_entry, t_mem_free_entry;
   logic [N_MEM_SCHED_ENTRIES-1:0] t_mem_sched_mask_valid, t_mem_survive;
   logic [N_MEM_SCHED_ENTRIES-1:0] t_mem_cmt_rdy, t_mem_sd_rdy, t_mem_st_retire, t_blk_release;
   wire [N_MEM_SCHED_ENTRIES-1:0]  w_mem_sched_oldest_ready;
   logic [`LG_MEM_SCHED_ENTRIES:0] t_mem_sched_alloc_ptr, t_mem_sched_select_ptr, t_mem_sched_pick_ptr;
   logic [`LG_MEM_SCHED_ENTRIES:0] t_mem_cmt_ptr, t_mem_sd_ptr;
   uop_t t_picked_mem_uop;
   logic 	t_mem_issue, t_mem_issue_addr, t_mem_issue_cmt;
   /* a conditional access (ld.c / st.c: u_src_valid) issued with u false: it
    * makes no access (t_mem_kill, registered with the AGU stage as r_mem_uq_kill) */
   logic 	t_mem_kill, r_mem_uq_kill;
   logic 	t_mem_uq_generic_load, t_mem_uq_plain_store, t_mem_uq_old1, t_mem_uq_move, t_mem_uq_atomic;
   /* the issued op, one stage on (AGU) */
   logic [`LG_MEM_SCHED_ENTRIES-1:0] r_mem_uq_lsu_idx;
   logic 	r_mem_uq_lsu_hold, r_mem_uq_commit, r_mem_uq_color;
   logic 	r_restart_color;
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_uq_older_st;
   /* store data capture */
   logic 	t_sd_go, r_sd_go, r_sd_zero, r_sd_std;
   /* a cas reads its two data registers through the one store-data port on
    * consecutive cycles: r_sd_std_ph2 = this cycle reads the compare value (r_sd_hi holds the swap value) */
   logic 	r_sd_std_ph2;
   logic [31:0] r_sd_hi;
   logic [`LG_PRF_ENTRIES-1:0] t_sd_src;
   logic [`LG_MEM_SCHED_ENTRIES-1:0] r_sd_idx;
   logic [`LG_ROB_ENTRIES-1:0] r_sd_rob;

   
   logic             t_push_two_mem,  t_push_two_int;
   logic             t_push_one_mem,  t_push_one_int;
   
   logic 			t_flash_clear;
   always_comb
     begin
	t_flash_clear = ds_done;
     end

   always_comb
     begin
	uq_full = t_uq_full || t_mem_uq_full || t_fp_uq_full;
	uq_next_full = t_uq_next_full || t_mem_uq_next_full || t_fp_uq_next_full;
     end
   
   always_ff@(posedge clk)
     begin
	if(reset || t_flash_clear)
	  begin
	     r_uq_head_ptr <= 'd0;
	     r_uq_tail_ptr <= 'd0;
	     r_uq_next_head_ptr <= 'd1;
	     r_uq_next_tail_ptr <= 'd1;	     
	  end
	else
	  begin
	     r_uq_head_ptr <=  n_uq_head_ptr;
	     r_uq_tail_ptr <=  n_uq_tail_ptr;
	     r_uq_next_head_ptr <= n_uq_next_head_ptr;
	     r_uq_next_tail_ptr <= n_uq_next_tail_ptr;	     
	  end
     end // always_ff@ (posedge clk)

   always_ff@(posedge clk)
     begin
	if(reset  || t_flash_clear)
	  begin
	     r_mem_uq_head_ptr <= 'd0;
	     r_mem_uq_tail_ptr <= 'd0;
	     r_mem_uq_next_head_ptr <= 'd1;
	     r_mem_uq_next_tail_ptr <= 'd1;
	  end
	else
	  begin
	     r_mem_uq_head_ptr <= n_mem_uq_head_ptr;
	     r_mem_uq_tail_ptr <= n_mem_uq_tail_ptr;
	     r_mem_uq_next_head_ptr <= n_mem_uq_next_head_ptr;
	     r_mem_uq_next_tail_ptr <= n_mem_uq_next_tail_ptr;
	  end
     end // always_ff@ (posedge clk// )
   
   
   


   always_comb
     begin
	n_mem_uq_head_ptr = r_mem_uq_head_ptr;
	n_mem_uq_tail_ptr = r_mem_uq_tail_ptr;
	n_mem_uq_next_head_ptr = r_mem_uq_next_head_ptr;
	n_mem_uq_next_tail_ptr = r_mem_uq_next_tail_ptr;


	
	t_mem_uq_empty = (r_mem_uq_head_ptr == r_mem_uq_tail_ptr);
	t_mem_uq_full = (r_mem_uq_head_ptr != r_mem_uq_tail_ptr) && (r_mem_uq_head_ptr[`LG_MEM_UQ_ENTRIES-1:0] == r_mem_uq_tail_ptr[`LG_MEM_UQ_ENTRIES-1:0]);

	t_mem_uq_next_full = (r_mem_uq_head_ptr != r_mem_uq_next_tail_ptr) && 
			     (r_mem_uq_head_ptr[`LG_MEM_UQ_ENTRIES-1:0] == r_mem_uq_next_tail_ptr[`LG_MEM_UQ_ENTRIES-1:0]);

		
	t_mem_uq = r_mem_uq[r_mem_uq_head_ptr[`LG_MEM_UQ_ENTRIES-1:0]];


	t_push_two_mem = uq_push && uq_push_two && uq_uop.is_mem && uq_uop_two.is_mem;
	t_push_one_mem = ((uq_push && uq_uop.is_mem) || (uq_push_two && uq_uop_two.is_mem)) && !t_push_two_mem;

	
	/* these need work */
	if(t_push_two_mem)
	  begin
	     n_mem_uq_tail_ptr = r_mem_uq_tail_ptr + 'd2;
	     n_mem_uq_next_tail_ptr = r_mem_uq_next_tail_ptr + 'd2;

	  end
	else if(uq_push_two && uq_uop_two.is_mem || uq_push && uq_uop.is_mem)
	  begin
	     n_mem_uq_tail_ptr = r_mem_uq_tail_ptr + 'd1;
	     n_mem_uq_next_tail_ptr = r_mem_uq_next_tail_ptr + 'd1;
	  end
	
	if(t_pop_mem_uq)
	  begin
	     n_mem_uq_head_ptr = r_mem_uq_head_ptr + 'd1;
	  end
     end // always_comb

   always_ff@(posedge clk)
     begin
	mem_uq <= t_picked_mem_uop;
	r_mem_uq_lsu_idx <= t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0];
	r_mem_uq_lsu_hold <= r_mem_sched_ld[t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] |
			     r_mem_sched_st[t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0]];
	r_mem_uq_commit <= t_mem_issue_cmt;
	r_mem_uq_kill <= t_mem_kill;
	r_mem_uq_color <= r_restart_color;
	r_mem_uq_older_st <= r_mem_sched_matrix[t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] & t_mem_st_live;
     end

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_mq_wait <= 'd0;
	     r_uq_wait <= 'd0;
	     r_fp_uq_wait <= 'd0;
	  end
	else if(restart_complete)
	  begin
	     r_mq_wait <= 'd0;
	     r_uq_wait <= 'd0;
	     r_fp_uq_wait <= 'd0;
	  end
	else
	  begin
	     //mem port
	     if(t_push_two_mem)
	       begin
		  r_mq_wait[uq_uop_two.rob_ptr] <= 1'b1;
		  r_mq_wait[uq_uop.rob_ptr] <= 1'b1;
	       end
	     else if(t_push_one_mem)
	       begin
		  r_mq_wait[uq_uop.is_mem ? uq_uop.rob_ptr : uq_uop_two.rob_ptr] <= 1'b1; 
	       end
	     if(t_mem_issue_addr)
	       begin
		  r_mq_wait[t_picked_mem_uop.rob_ptr] <= 1'b0;
		  r_memop_pc[t_picked_mem_uop.rob_ptr] <= t_picked_mem_uop.pc[31:0];
	       end
	     /* r_mq_wait = "this op is back in the LSU and will not complete if the
	      * machine flushes now" (t_clr_mask drops its ROB inflight bit).  Only an
	      * LSU-owned block puts it back (it is re-picked, which clears the bit); a
	      * cache-owned block (BLK_MISS/BLK_ST_CONFLICT) stays in the l1d and is
	      * ANSWERED, never re-picked, so setting the bit there leaked it to the next
	      * op in the ROB slot -- a multiply then lost its inflight bit at a flush, the
	      * restart did not wait for it, and its completion landed on a new op. */
	     if(mem_rsp_valid)
	       begin
		  r_mq_wait[mem_rsp_rob_ptr] <= 1'b0;
	       end
	     if(mem_blk_valid && mem_blk_code[2])
	       begin
		  r_mq_wait[mem_rsp_rob_ptr] <= 1'b1;
	       end
	     
	     //int port
	     if(t_push_two_int)
	       begin
		  r_uq_wait[uq_uop.rob_ptr] <= 1'b1;
		  r_uq_wait[uq_uop_two.rob_ptr] <= 1'b1;
	       end
	     else if(t_push_one_int)
	       begin
		  r_uq_wait[uq_uop.is_int ? uq_uop.rob_ptr : uq_uop_two.rob_ptr] <= 1'b1; 
	       end
	     
	     if(r_start_int)
	       begin
		  r_uq_wait[int_uop.rob_ptr] <= 1'b0;
	       end
`ifdef ENABLE_ALU1
	     if(r_start_alu1)
	       begin
		  r_uq_wait[alu1_uop.rob_ptr] <= 1'b0;
	       end
`endif

	     //fp port (track ops sitting in fp_uq so a
	     // fault-drain can flash-clear their r_rob_inflight via t_clr_mask).
	     if(t_push_two_fp)
	       begin
		  r_fp_uq_wait[uq_uop.rob_ptr] <= 1'b1;
		  r_fp_uq_wait[uq_uop_two.rob_ptr] <= 1'b1;
	       end
	     else if(t_push_one_fp)
	       begin
		  r_fp_uq_wait[uq_uop.is_fp ? uq_uop.rob_ptr : uq_uop_two.rob_ptr] <= 1'b1;
	       end
	     if(t_pop_fp_uq)
	       begin
		  r_fp_uq_wait[fp_uq.rob_ptr] <= 1'b0;
	       end

	  end // else: !if(reset)
     end // always_ff@ (posedge clk)

   
   always_ff@(posedge clk)
     begin
	if(t_push_two_mem)
	  begin
	     //$display("cycle %d : pushing mem ops for rob slots %d & %d", r_cycle, uq_uop_two.rob_ptr, uq_uop.rob_ptr);
	     r_mem_uq[r_mem_uq_next_tail_ptr[`LG_MEM_UQ_ENTRIES-1:0]] <= uq_uop_two;
	     r_mem_uq[r_mem_uq_tail_ptr[`LG_MEM_UQ_ENTRIES-1:0]] <= uq_uop;
	  end
	else if(t_push_one_mem)
	  begin
	     //$display("cycle %d : pushing mem ops for rob slots %d", r_cycle, uq_uop.rob_ptr);
	     r_mem_uq[r_mem_uq_tail_ptr[`LG_MEM_UQ_ENTRIES-1:0]] <= uq_uop.is_mem ? uq_uop : uq_uop_two;
	  end	
     end // always_ff@ (posedge clk)


   
   

   
   always_comb
     begin
	n_uq_head_ptr = r_uq_head_ptr;
	n_uq_tail_ptr = r_uq_tail_ptr;
	n_uq_next_head_ptr = r_uq_next_head_ptr;
	n_uq_next_tail_ptr = r_uq_next_tail_ptr;
	
	
	t_uq_empty = (r_uq_head_ptr == r_uq_tail_ptr);
	t_uq_full = (r_uq_head_ptr != r_uq_tail_ptr) && 
		    (r_uq_head_ptr[`LG_UQ_ENTRIES-1:0] == r_uq_tail_ptr[`LG_UQ_ENTRIES-1:0]);
	
	t_uq_next_full = (r_uq_head_ptr != r_uq_next_tail_ptr) && 
			 (r_uq_head_ptr[`LG_UQ_ENTRIES-1:0] == r_uq_next_tail_ptr[`LG_UQ_ENTRIES-1:0]);

	t_push_two_int = uq_push && uq_push_two && uq_uop.is_int && uq_uop_two.is_int;
	t_push_one_int = ((uq_push && uq_uop.is_int) || (uq_push_two && uq_uop_two.is_int)) && !t_push_two_int;
	
	t_uq_even_rdata = r_uq_even[r_uq_even_raddr];
	t_uq_odd_rdata = r_uq_odd[r_uq_odd_raddr];
	uq = r_uq_head_ptr[0] ? t_uq_odd_rdata : t_uq_even_rdata;
	uq2 = r_uq_head_ptr[0] ? t_uq_even_rdata : t_uq_odd_rdata;
	
	if(t_push_two_int)
	  begin	     
	     n_uq_tail_ptr = r_uq_tail_ptr + 'd2;
	     n_uq_next_tail_ptr = r_uq_next_tail_ptr + 'd2;
	  end
	else if(uq_push_two && uq_uop_two.is_int || uq_push && uq_uop.is_int)
	  begin	     
	     n_uq_tail_ptr = r_uq_tail_ptr + 'd1;
	     n_uq_next_tail_ptr = r_uq_next_tail_ptr + 'd1;
	  end

	
	if(t_pop_uq2)
	  begin
	     n_uq_head_ptr = r_uq_head_ptr + 'd2;
	     n_uq_next_head_ptr = r_uq_next_head_ptr + 'd2;
	  end
	else if(t_pop_uq)
	  begin
	     n_uq_head_ptr = r_uq_head_ptr + 'd1;
	     n_uq_next_head_ptr = r_uq_next_head_ptr + 'd1;
	  end
     end // always_comb

   /* the banks' write ports: a push-two writes uq_uop at tail and uq_uop_two
    * at tail+1; a push-one writes whichever of the two is the int op at tail */
   always_comb
     begin
	t_uq_even_waddr = r_uq_tail_ptr[0] ? r_uq_next_tail_ptr[`LG_UQ_ENTRIES-1:1] : r_uq_tail_ptr[`LG_UQ_ENTRIES-1:1];
	t_uq_odd_waddr = r_uq_tail_ptr[0] ? r_uq_tail_ptr[`LG_UQ_ENTRIES-1:1] : r_uq_next_tail_ptr[`LG_UQ_ENTRIES-1:1];
	t_uq_even_we = t_push_two_int | (t_push_one_int & !r_uq_tail_ptr[0]);
	t_uq_odd_we = t_push_two_int | (t_push_one_int & r_uq_tail_ptr[0]);
	t_uq_even_wdata = ((t_push_two_int & r_uq_tail_ptr[0]) | (t_push_one_int & !uq_uop.is_int)) ? uq_uop_two : uq_uop;
	t_uq_odd_wdata = ((t_push_two_int & !r_uq_tail_ptr[0]) | (t_push_one_int & !uq_uop.is_int)) ? uq_uop_two : uq_uop;
     end
   always_ff@(posedge clk)
     begin
	if(t_uq_even_we)
	  r_uq_even[t_uq_even_waddr] <= t_uq_even_wdata;
	if(t_uq_odd_we)
	  r_uq_odd[t_uq_odd_waddr] <= t_uq_odd_wdata;
     end
   /* the banks' read addresses, registered from the next head pointers so the
    * LUTRAM address comes straight from a flop */
   always_ff@(posedge clk)
     begin
	if(reset || t_flash_clear)
	  begin
	     r_uq_even_raddr <= 'd0;
	     r_uq_odd_raddr <= 'd0;
	  end
	else
	  begin
	     r_uq_even_raddr <= n_uq_head_ptr[0] ? n_uq_next_head_ptr[`LG_UQ_ENTRIES-1:1] : n_uq_head_ptr[`LG_UQ_ENTRIES-1:1];
	     r_uq_odd_raddr <= n_uq_head_ptr[0] ? n_uq_head_ptr[`LG_UQ_ENTRIES-1:1] : n_uq_next_head_ptr[`LG_UQ_ENTRIES-1:1];
	  end
     end
`ifdef VERILATOR
   always_ff@(negedge clk)
     begin
	if(!reset && ((r_uq_even_raddr != (r_uq_head_ptr[0] ? r_uq_next_head_ptr[`LG_UQ_ENTRIES-1:1] : r_uq_head_ptr[`LG_UQ_ENTRIES-1:1])) ||
		      (r_uq_odd_raddr != (r_uq_head_ptr[0] ? r_uq_head_ptr[`LG_UQ_ENTRIES-1:1] : r_uq_next_head_ptr[`LG_UQ_ENTRIES-1:1])) ||
		      (r_uq_next_head_ptr != (r_uq_head_ptr + (`LG_UQ_ENTRIES+1)'(1))) ||
		      (r_uq_next_tail_ptr != (r_uq_tail_ptr + (`LG_UQ_ENTRIES+1)'(1)))))
	  begin
	     $display("UQ BANKS: the read address registers disagree with the head: head %d next %d tail %d next %d raddr even %d odd %d",
		      r_uq_head_ptr, r_uq_next_head_ptr, r_uq_tail_ptr, r_uq_next_tail_ptr, r_uq_even_raddr, r_uq_odd_raddr);
	     $stop;
	  end
     end
`endif
   
   logic [63:0]        r_cycle;
   always_ff@(posedge clk)
     begin
	r_cycle <= reset ? 'd0 : r_cycle + 'd1;
	
     end

   


   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_wb_bitvec <= 'd0;
	  end
	else
	  begin
	     r_wb_bitvec <= n_wb_bitvec;
	  end
     end // always_ff@ (posedge clk)

   always_comb
     begin
	for(integer i = (`MAX_LAT-1); i > -1; i = i-1)
	  begin
	     n_wb_bitvec[i] = r_wb_bitvec[i+1];	     
	  end
	n_wb_bitvec[`DIV32_LAT] = t_start_div & r_start_int;
	
	if(t_start_mul&r_start_int)
	  begin
	     n_wb_bitvec[`MUL_LAT] = 1'b1;
	  end
     end // always_comb

   
   always_comb
     begin
	/* forwarded operands come from the data captured WITH the flag (see the
	 * r_fwd_*_data declarations), never from the free-running result registers */
	t_srcA = r_fwd_int_srcA ? r_fwd_srcA_data :
		 r_fwd_mem_srcA ? r_fwd_srcA_data :
		 r_fwd_bwb_srcA ? r_fwd_srcA_data :
		 w_srcA;
	
	t_srcB = r_fwd_int_srcB ? r_fwd_srcB_data :
		 r_fwd_mem_srcB ? r_fwd_srcB_data :
		 r_fwd_bwb_srcB ? r_fwd_srcB_data :
		 w_srcB;

	t_mem_srcA = r_fwd_int_mem_srcA ? r_fwd_mem_srcA_data :
		     r_fwd_mem_mem_srcA ? r_fwd_mem_srcA_data :
		     r_fwd_bwb_mem_srcA ? r_fwd_mem_srcA_data :
		     w_mem_srcA;

	t_mem_srcC = r_fwd_int_mem_srcC ? r_fwd_mem_srcC_data :
		     r_fwd_mem_mem_srcC ? r_fwd_mem_srcC_data :
		     r_fwd_bwb_mem_srcC ? r_fwd_mem_srcC_data :
		     w_mem_srcC;

	
     end // always_comb




   //does this scheduler entry contain a valid uop?
   logic [N_INT_SCHED_ENTRIES-1:0] r_alu_sched_valid;
   logic [`LG_INT_SCHED_ENTRIES:0] t_alu_sched_alloc_ptr;
   logic 			  t_alu_sched_full;
   /* ENABLE_SCHED_BYPASS: uq head issues straight to the ALU this cycle */
   logic 			  t_uq_bypass;
   logic [`LG_INT_SCHED_ENTRIES:0] t_alu_sched_alloc2_ptr;
   logic [N_INT_SCHED_ENTRIES-1:0] t_alu_alloc2_entry;
   logic [N_INT_SCHED_ENTRIES-1:0] t_alu_sched_free2;
   logic t_alu_alloc2_srcA_match,
	 t_alu_alloc2_srcB_match;
   
   logic [N_INT_SCHED_ENTRIES-1:0] t_alu_alloc_entry, t_alu_select_entry;

   uop_t r_alu_sched_uops[N_INT_SCHED_ENTRIES-1:0];
   uop_t t_picked_uop;

   
   logic [N_INT_SCHED_ENTRIES-1:0] t_alu_entry_rdy;
   logic [`LG_INT_SCHED_ENTRIES:0]  t_alu_sched_select_ptr;
   
	
   logic [N_INT_SCHED_ENTRIES-1:0] r_alu_srcA_rdy,
				   r_alu_srcB_rdy;
   /* srcC (movn/movz rt) ready, or no srcC */
   logic [N_INT_SCHED_ENTRIES-1:0] t_alu_srcC_ok;
`ifdef ENABLE_INT_SRCC
   /* movn/movz: rt is only a condition, "is its physical register zero" -- one
    * flag bit per int physical register, written with every int PRF write (never
    * physreg 0, which rf4r2w does not write either: its flag stays 1), and a
    * third ready bit that wakes on the same producers as srcA/srcB.  A consumer
    * selected on a writeback match executes the next cycle, after the flag write. */
   logic [N_INT_PRF_ENTRIES-1:0]   r_prf_zero;
   localparam N_ICC_PRF_ENTRIES = (1<<`LG_ICC_PRF_ENTRIES);
   logic [3:0] 			   r_icc_prf[N_ICC_PRF_ENTRIES-1:0];   /* {N, Z, V, C}, by icc version */
   logic [N_ICC_PRF_ENTRIES-1:0]   r_icc_inflight, n_icc_inflight;
   localparam N_X_PRF_ENTRIES = (1<<`LG_X_PRF_ENTRIES);
   logic 			   r_x_prf[N_X_PRF_ENTRIES-1:0];   /* uisa X, by X version */
   logic [N_X_PRF_ENTRIES-1:0] 	   r_x_inflight, n_x_inflight;
   /* the incoming flags: the NZVC and X versions the reader renamed
    * (flags_src_valid / x_src_valid) */
   wire [3:0] 			   w_s_icc = r_icc_prf[int_uop.icc_src];
   wire 			   w_s_x = r_x_prf[int_uop.x_src];
`ifdef VERILATOR
   /* checkpoint resume: the flags come from the harness at reset (top.cc) */
   import "DPI-C" function int have_checkpoint();
   import "DPI-C" function int ckpt_sreg(input int id);
`endif
   logic [3:0] 			   t_icc_out;
   logic [N_INT_SCHED_ENTRIES-1:0] r_alu_srcC_rdy, t_alu_srcC_match;
   logic 			   t_alu_alloc_srcC_match, t_alu_alloc2_srcC_match;
`endif

   logic [N_INT_SCHED_ENTRIES-1:0] t_alu_srcA_match,
				   t_alu_srcB_match;
   /* icc readers (flags_src_valid): the icc version they read is written */
   logic [N_INT_SCHED_ENTRIES-1:0] r_alu_icc_rdy, t_alu_icc_match;
   logic 			   t_alu_alloc_icc_match, t_alu_alloc2_icc_match;
   /* X readers (x_src_valid): likewise, on the X version */
   logic [N_INT_SCHED_ENTRIES-1:0] r_alu_x_rdy, t_alu_x_match;
   logic 			   t_alu_alloc_x_match, t_alu_alloc2_x_match;
   /* uisa u, the millicode predicate (machine.vh LG_U_PRF_ENTRIES), by u
    * version: written by the ALU (a probe .us/.ua), read by u_src -- in the ALU
    * (probe .ua, b.u/b.nu), woken as X; in the LSU (ld.c/st.c), which issues
    * one only once its version is written (!r_u_inflight) and reads the value
    * at issue (a false one makes no access: t_mem_kill) */
   localparam N_U_PRF_ENTRIES = (1<<`LG_U_PRF_ENTRIES);
   /* fcond's, from the FP queue */
   logic 			   w_fwb_uwr, w_fwb_u;
   logic [`LG_U_PRF_ENTRIES-1:0]   w_fwb_u_dst;
   logic 			   r_u_prf[N_U_PRF_ENTRIES-1:0];
   logic [N_U_PRF_ENTRIES-1:0] 	   r_u_inflight, n_u_inflight;
   wire 			   w_s_u = r_u_prf[int_uop.u_src];
   /* W3: a probe in the mem pipe (w_mp_*) writes u with its response: the
    * MMUSR is the load data and the probe's LSU entry (held until this
    * response frees it) names u_src / u_dst, the space (usp) and probe.w
    * (cond[0]).  ok is spec probe_ok, as the ALU's w_pr_ok; .ua reads its u
    * version here (the LSU issued it only once that version was written) */
   wire [`LG_MEM_SCHED_ENTRIES-1:0] w_mwb_idx = mem_rsp_lsu_idx;
   wire 			   w_mwb_probe = mem_rsp_valid & mem_rsp_lsu_hold & r_mem_sched_valid[w_mwb_idx] &
					 (r_mem_sched_uops[w_mwb_idx].op == U_PROBE);
   wire [31:0] 			   w_mwb_mmusr = mem_rsp_load_data[31:0];
   wire [2:0] 			   w_mwb_fc = (r_mem_sched_uops[w_mwb_idx].usp == 2'd3) ? r_csr[8'h02][2:0] :
					      (r_mem_sched_uops[w_mwb_idx].usp == 2'd2) ? {gsr_s, 2'b10} : {gsr_s, 2'b01};
   wire 			   w_mwb_ok = (!r_csr[8'h04][15] & (w_mwb_mmusr == 32'd0)) |
					      ((w_mwb_mmusr[1:0] != 2'b00) & !w_mwb_mmusr[11] &
					       !(r_mem_sched_uops[w_mwb_idx].cond[0] & w_mwb_mmusr[2]) &
					       !(!w_mwb_fc[2] & w_mwb_mmusr[7]));
   assign w_mwb_uwr = w_mwb_probe & r_mem_sched_uops[w_mwb_idx].u_dst_valid;
   assign w_mwb_u_dst = r_mem_sched_uops[w_mwb_idx].u_dst;
   assign w_mwb_u = (r_mem_sched_uops[w_mwb_idx].u_src_valid ? r_u_prf[r_mem_sched_uops[w_mwb_idx].u_src] : 1'b1) & w_mwb_ok;
   /* ld.N.f (uisa_uop.sv): a load that also writes NZVC, MOVE's flags from
    * its data (N = its top bit, Z = zero, V = C = 0), written with the PRF at the
    * response.  A load holds its LSU slot until its data returns (lsu_hold),
    * so the slot is still the load's; a stale response has no dst_valid
    * (l1d.sv w_rsp_stale).  A third icc write port beside ALU0's and ALU1's. */
   wire 			   w_mwb_ld_iccwr = mem_rsp_dst_valid & ~mem_rsp_fp_dst & mem_rsp_lsu_hold &
					 r_mem_sched_valid[w_mwb_idx] & r_mem_sched_uops[w_mwb_idx].flags_dst_valid;
   /* st.N.f: a store that also writes NZVC, MOVE's flags from its data.  They
    * are taken as the data is captured (r_sd_go) and written through this same
    * port in a cycle no load uses it: r_stf_* holds up to three, oldest first
    * (t_sd_go stops while there might be no room).  The store completes only
    * when its flags are written (core.sv r_rob_sd_complete), so a flush drops
    * only entries that never retire. */
   logic [2:0] 			   r_stf_valid, n_stf_valid;
   logic [3:0] 			   r_stf_icc[2:0], n_stf_icc[2:0];
   logic [`LG_ICC_PRF_ENTRIES-1:0] r_stf_dst[2:0], n_stf_dst[2:0];
   logic [`LG_ROB_ENTRIES-1:0] 	   r_stf_rob[2:0], n_stf_rob[2:0];
   logic 			   r_sd_flags;
   wire 			   w_stf_pop = r_stf_valid[0] & !w_mwb_ld_iccwr;
   wire 			   w_stf_hold = r_stf_valid[2] | (r_stf_valid[1] & r_sd_flags);
   wire 			   w_mwb_iccwr = w_mwb_ld_iccwr | r_stf_valid[0];
   wire [`LG_ICC_PRF_ENTRIES-1:0]  w_mwb_icc_dst = w_mwb_ld_iccwr ? r_mem_sched_uops[w_mwb_idx].icc_dst : r_stf_dst[0];
   wire 			   w_mwb_b = (r_mem_sched_uops[w_mwb_idx].op == LBU);
   wire 			   w_mwb_w = (r_mem_sched_uops[w_mwb_idx].op == LHU);
   wire 			   w_mwb_n = w_mwb_b ? w_mem_rsp_int_data[7] :
				   w_mwb_w ? w_mem_rsp_int_data[15] : w_mem_rsp_int_data[31];
   /* (the bits above the byte or word are a merging load's old register) */
   wire 			   w_mwb_z = (w_mem_rsp_int_data[7:0] == 8'd0) &
				   (w_mwb_b | (w_mem_rsp_int_data[15:8] == 8'd0)) &
				   (w_mwb_b | w_mwb_w | (w_mem_rsp_int_data[31:16] == 16'd0));
   wire [3:0] 			   w_mwb_icc = w_mwb_ld_iccwr ? {w_mwb_n, w_mwb_z, 2'b00} : r_stf_icc[0];

   wire [31:0] 			   w_stf_data = r_sd_zero ? 32'd0 : w_mem_srcB[31:0];
   wire 			   w_stf_b = (r_mem_sched_uops[r_sd_idx].op == SB);
   wire 			   w_stf_w = (r_mem_sched_uops[r_sd_idx].op == SH);
   wire 			   w_stf_n = w_stf_b ? w_stf_data[7] : w_stf_w ? w_stf_data[15] : w_stf_data[31];
   wire 			   w_stf_z = (w_stf_data[7:0] == 8'd0) &
				   (w_stf_b | (w_stf_data[15:8] == 8'd0)) &
				   (w_stf_b | w_stf_w | (w_stf_data[31:16] == 16'd0));
   always_comb
     begin
	n_stf_valid = w_stf_pop ? {1'b0, r_stf_valid[2:1]} : r_stf_valid;
	n_stf_icc[0] = w_stf_pop ? r_stf_icc[1] : r_stf_icc[0];
	n_stf_icc[1] = w_stf_pop ? r_stf_icc[2] : r_stf_icc[1];
	n_stf_icc[2] = r_stf_icc[2];
	n_stf_dst[0] = w_stf_pop ? r_stf_dst[1] : r_stf_dst[0];
	n_stf_dst[1] = w_stf_pop ? r_stf_dst[2] : r_stf_dst[1];
	n_stf_dst[2] = r_stf_dst[2];
	n_stf_rob[0] = w_stf_pop ? r_stf_rob[1] : r_stf_rob[0];
	n_stf_rob[1] = w_stf_pop ? r_stf_rob[2] : r_stf_rob[1];
	n_stf_rob[2] = r_stf_rob[2];
	if(r_sd_flags)
	  begin
	     /* the first free entry after the pop */
	     for(integer i = 0; i < 3; i = i + 1)
	       begin
		  if(!n_stf_valid[i] & ((i == 0) ? 1'b1 : n_stf_valid[(i == 0) ? 0 : (i - 1)]))
		    begin
		       n_stf_icc[i] = {w_stf_n, w_stf_z, 2'b00};
		       n_stf_dst[i] = r_mem_sched_uops[r_sd_idx].icc_dst;
		       n_stf_rob[i] = r_sd_rob;
		    end
	       end
	     n_stf_valid = {n_stf_valid[1:0], 1'b1};
	  end
	core_store_data_flags = r_sd_flags;
	core_store_flags_valid = w_stf_pop;
	core_store_flags_ptr = r_stf_rob[0];
     end // always_comb
   always_ff@(posedge clk)
     begin
	r_stf_valid <= (reset | t_flash_clear) ? 3'd0 : n_stf_valid;
	r_stf_icc <= n_stf_icc;
	r_stf_dst <= n_stf_dst;
	r_stf_rob <= n_stf_rob;
     end // always_ff@ (posedge clk)
   logic [N_INT_SCHED_ENTRIES-1:0] r_alu_u_rdy, t_alu_u_match;
   logic 			   t_alu_alloc_u_match, t_alu_alloc2_u_match;



   logic t_alu_alloc_srcA_match,
	 t_alu_alloc_srcB_match;
   
   wire [N_INT_SCHED_ENTRIES-1:0] w_alu_sched_oldest_ready;
   
   find_lowest_set_bit#(`LG_INT_SCHED_ENTRIES) ffs_int_sched_alloc( .in(~r_alu_sched_valid & INT_SCHED_USABLE),
							      .y(t_alu_sched_alloc_ptr));

   find_lowest_set_bit#(`LG_INT_SCHED_ENTRIES) ffs_int_sched_alloc2( .in(t_alu_sched_free2),
							       .y(t_alu_sched_alloc2_ptr));

   find_lowest_set_bit#(`LG_INT_SCHED_ENTRIES) ffs_int_sched_select( .in(w_alu_sched_oldest_ready),
								.y(t_alu_sched_select_ptr));

   
   
   always_comb
     begin
	t_alu_alloc_entry = 'd0;
	t_alu_alloc2_entry = 'd0;
	t_alu_select_entry = 'd0;
	if(t_pop_uq && !t_uq_bypass)
	  begin
	     t_alu_alloc_entry[t_alu_sched_alloc_ptr[`LG_INT_SCHED_ENTRIES-1:0]] = 1'b1;
	  end
	if(t_pop_uq2)
	  begin
	     t_alu_alloc2_entry[t_alu_sched_alloc2_ptr[`LG_INT_SCHED_ENTRIES-1:0]] = 1'b1;
	  end
	if(t_alu_entry_rdy != 'd0)
	  begin
	     t_alu_select_entry[t_alu_sched_select_ptr[`LG_INT_SCHED_ENTRIES-1:0]] = 1'b1;
	  end
     end // always_comb




   always_comb
     begin
	t_picked_uop = t_uq_bypass ? uq : r_alu_sched_uops[t_alu_sched_select_ptr[`LG_INT_SCHED_ENTRIES-1:0]];
     end

   /* the entries leaving the scheduler this cycle: ALU0's pick, and ALU1's */
   logic [N_INT_SCHED_ENTRIES-1:0] t_alu_sel_any;
   
   always_ff@(posedge clk)
     begin
	int_uop <= t_picked_uop;
     end

   /* the wide-field table (r9999 f939744's WIT): the ALU's pc, npc,
    * pred_target and jmp_imm (a uisa immediate's high half) live in a
    * ROB-indexed LUTRAM instead of riding in every uop-queue and scheduler
    * entry.  Written when the uop is pushed to the issue queues; read with the
    * picked uop's rob_ptr into r_int_*, which line up with int_uop.  The two
    * uops pushed in a cycle hold adjacent ROB slots, so banking by rob_ptr[0]
    * gives each bank one write port.  uop_t is unchanged: synthesis drops the
    * unread bits from r_uq and r_alu_sched_uops.  (ALU1, ENABLE_ALU1, still
    * reads its uop's own.) */
   localparam N_WIT_BANK = N_ROB_ENTRIES/2;
   localparam WIT_W = 3 * `M_WIDTH + (`M_WIDTH - 16);
   (* ram_style = "distributed" *) logic [WIT_W-1:0] r_wit_even[N_WIT_BANK];
   (* ram_style = "distributed" *) logic [WIT_W-1:0] r_wit_odd[N_WIT_BANK];
   logic [`M_WIDTH-1:0] r_int_pc, r_int_npc, r_int_ptgt;
   logic [`M_WIDTH-17:0] r_int_jmp_imm;
   logic t_wit_even_we, t_wit_odd_we, t_wit_even_two, t_wit_odd_two;
   uop_t t_wit_even_uop, t_wit_odd_uop;
   logic [`LG_ROB_ENTRIES-2:0] t_wit_raddr;
   always_comb
     begin
	t_wit_even_two = uq_push_two & !uq_uop_two.rob_ptr[0];
	t_wit_odd_two = uq_push_two & uq_uop_two.rob_ptr[0];
	t_wit_even_we = (uq_push & !uq_uop.rob_ptr[0]) | t_wit_even_two;
	t_wit_odd_we = (uq_push & uq_uop.rob_ptr[0]) | t_wit_odd_two;
	t_wit_even_uop = t_wit_even_two ? uq_uop_two : uq_uop;
	t_wit_odd_uop = t_wit_odd_two ? uq_uop_two : uq_uop;
	t_wit_raddr = t_picked_uop.rob_ptr[`LG_ROB_ENTRIES-1:1];
     end
   always_ff@(posedge clk)
     begin
	if(t_wit_even_we)
	  r_wit_even[t_wit_even_uop.rob_ptr[`LG_ROB_ENTRIES-1:1]] <= {t_wit_even_uop.pc, t_wit_even_uop.npc,
								     t_wit_even_uop.pred_target, t_wit_even_uop.jmp_imm};
	if(t_wit_odd_we)
	  r_wit_odd[t_wit_odd_uop.rob_ptr[`LG_ROB_ENTRIES-1:1]] <= {t_wit_odd_uop.pc, t_wit_odd_uop.npc,
								   t_wit_odd_uop.pred_target, t_wit_odd_uop.jmp_imm};
     end
   always_ff@(posedge clk)
     begin
	{r_int_pc, r_int_npc, r_int_ptgt, r_int_jmp_imm} <= t_picked_uop.rob_ptr[0] ? r_wit_odd[t_wit_raddr] :
							     r_wit_even[t_wit_raddr];
     end
`ifdef VERILATOR
   always_ff@(posedge clk)
     begin
	if(!reset && uq_push && uq_push_two && (uq_uop.rob_ptr[0] == uq_uop_two.rob_ptr[0]))
	  begin
	     $display("WIT: two pushes to the same bank, rob_ptr %d and %d", uq_uop.rob_ptr, uq_uop_two.rob_ptr);
	     $stop;
	  end
	if(!reset && r_start_int && ((r_int_pc != int_uop.pc) || (r_int_npc != int_uop.npc) ||
				     (r_int_ptgt != int_uop.pred_target) || (r_int_jmp_imm != int_uop.jmp_imm)))
	  begin
	     $display("WIT: table mismatch at rob_ptr %d: pc %x/%x npc %x/%x ptgt %x/%x jmp_imm %x/%x", int_uop.rob_ptr,
		      r_int_pc, int_uop.pc, r_int_npc, int_uop.npc, r_int_ptgt, int_uop.pred_target,
		      r_int_jmp_imm, int_uop.jmp_imm);
	     $stop;
	  end
     end
`endif

`ifdef TOPDOWN
   /* per-uop stage stamps (see core.sv TOPDOWN): 1 = enters the ALU scheduler,
    * 2 = ALU execute starts, 3 = memory uop dispatched to address generation */
   import "DPI-C" function void topdown_uop(input int ev, input int rob_ptr);
   always_ff@(negedge clk)
     begin
	if(!reset)
	  begin
	     if(t_pop_uq)
	       begin
		  topdown_uop(1, {{(32-`LG_ROB_ENTRIES){1'b0}}, uq.rob_ptr});
	       end
	     if(t_pop_uq2)
	       begin
		  topdown_uop(1, {{(32-`LG_ROB_ENTRIES){1'b0}}, uq2.rob_ptr});
	       end
	     if(r_start_int)
	       begin
		  topdown_uop(2, {{(32-`LG_ROB_ENTRIES){1'b0}}, int_uop.rob_ptr});
	       end
`ifdef ENABLE_ALU1
	     if(r_start_alu1)
	       begin
		  topdown_uop(2, {{(32-`LG_ROB_ENTRIES){1'b0}}, alu1_uop.rob_ptr});
	       end
`endif
	     if(t_mem_issue_addr)
	       begin
		  topdown_uop(3, {{(32-`LG_ROB_ENTRIES){1'b0}}, t_picked_mem_uop.rob_ptr});
	       end
	  end
     end // always_ff
`endif

`ifdef PIPETRACE
   /* pipetrace stage events (letters in gen_html.cc), joined by rob index in top.cc */
   import "DPI-C" function void pt_event(input int rob_ptr, input int letter, input longint cycle);
   function int pt_rob(logic [`LG_ROB_ENTRIES-1:0] p);
      return {{(32-`LG_ROB_ENTRIES){1'b0}}, p};
   endfunction
   always_ff@(negedge clk)
     begin
	if(!reset)
	  begin
	     if(r_start_int)
	       begin
		  pt_event(pt_rob(int_uop.rob_ptr), "S", r_cycle);
	       end
`ifdef ENABLE_ALU1
	     /* S8: T = executes on ALU1 (S = ALU0, or the LSU's address pass) */
	     if(r_start_alu1)
	       begin
		  pt_event(pt_rob(alu1_uop.rob_ptr), "T", r_cycle);
	       end
`endif
	     if(t_pop_mem_uq)
	       begin
		  pt_event(pt_rob(t_mem_uq.rob_ptr), "Q", r_cycle);
	       end
	     if(t_mem_issue_addr)
	       begin
		  pt_event(pt_rob(t_picked_mem_uop.rob_ptr), "S", r_cycle);
	       end
	     if(mem_blk_valid)
	       begin
		  pt_event(pt_rob(mem_rsp_rob_ptr),
			   (mem_blk_code == BLK_MISS) ? "B" :
			   (mem_blk_code == BLK_ST_CONFLICT) ? "X" :
			   (mem_blk_code == BLK_SB_CONFLICT) ? "W" :
			   (mem_blk_code == BLK_UNCACHEABLE) ? "U" : "D", r_cycle);
	       end
	     if(mem_wake_valid && r_mem_sched_valid[mem_rsp_lsu_idx])
	       begin
		  pt_event(pt_rob(r_mem_sched_uops[mem_rsp_lsu_idx].rob_ptr), "K", r_cycle);
	       end
	     for(integer i = 0; i < N_MEM_SCHED_ENTRIES; i = i + 1)
	       begin
		  if(t_blk_release[i] && r_mem_sched_valid[i])
		    begin
		       pt_event(pt_rob(r_mem_sched_uops[i].rob_ptr), "K", r_cycle);
		    end
	       end
	     if(r_sd_go)
	       begin
		  pt_event(pt_rob(r_sd_rob), "Z", r_cycle);
	       end
	  end
     end // always_ff@ (negedge clk)
`endif

   always_ff@(posedge clk)
     begin
	r_start_int <= reset ? 1'b0 : (((t_alu_entry_rdy != 'd0) | t_uq_bypass) & !ds_done);
     end // always_comb

   
   
   always_comb
     begin
	//allocation forwarding
	t_alu_alloc_srcA_match = uq.srcA_valid && (
						   (w_mem_rsp_int_valid & (mem_rsp_dst_ptr == uq.srcA)) ||
						   (t_iwb & (t_iwb_dst != 'd0) & (t_iwb_dst == uq.srcA)) ||
						   (w_p2_valid & (w_p2_dst == uq.srcA))
						   );
	t_alu_alloc_srcB_match = uq.srcB_valid && (
						   (w_mem_rsp_int_valid & (mem_rsp_dst_ptr == uq.srcB)) ||
						   (t_iwb & (t_iwb_dst != 'd0) & (t_iwb_dst == uq.srcB)) ||
						   (w_p2_valid & (w_p2_dst == uq.srcB))
						   );


	t_alu_alloc2_srcA_match = uq2.srcA_valid && (
						     (w_mem_rsp_int_valid & (mem_rsp_dst_ptr == uq2.srcA)) ||
						     (t_iwb & (t_iwb_dst != 'd0) & (t_iwb_dst == uq2.srcA)) ||
						   (w_p2_valid & (w_p2_dst == uq2.srcA))
						     );
	t_alu_alloc2_srcB_match = uq2.srcB_valid && (
						     (w_mem_rsp_int_valid & (mem_rsp_dst_ptr == uq2.srcB)) ||
						     (t_iwb & (t_iwb_dst != 'd0) & (t_iwb_dst == uq2.srcB)) ||
						   (w_p2_valid & (w_p2_dst == uq2.srcB))
						     );
	t_alu_alloc_icc_match = uq.flags_src_valid &&
				((t_iwb_flags & (t_iwb_icc_dst == uq.icc_src)) |
				 (w_a1_flags & (w_a1_icc_dst == uq.icc_src)) |
				 (w_mwb_iccwr & (w_mwb_icc_dst == uq.icc_src)));
	t_alu_alloc2_icc_match = uq2.flags_src_valid &&
				 ((t_iwb_flags & (t_iwb_icc_dst == uq2.icc_src)) |
				  (w_a1_flags & (w_a1_icc_dst == uq2.icc_src)) |
				  (w_mwb_iccwr & (w_mwb_icc_dst == uq2.icc_src)));
	t_alu_alloc_x_match = uq.x_src_valid && (w_iwb_xwr & (t_iwb_x_dst == uq.x_src));
	t_alu_alloc2_x_match = uq2.x_src_valid && (w_iwb_xwr & (t_iwb_x_dst == uq2.x_src));
	t_alu_alloc_u_match = uq.u_src_valid && ((w_iwb_uwr & (t_iwb_u_dst == uq.u_src)) |
						 (w_mwb_uwr & (w_mwb_u_dst == uq.u_src)) | (w_fwb_uwr & (w_fwb_u_dst == uq.u_src)));
	t_alu_alloc2_u_match = uq2.u_src_valid && ((w_iwb_uwr & (t_iwb_u_dst == uq2.u_src)) |
						   (w_mwb_uwr & (w_mwb_u_dst == uq2.u_src)) | (w_fwb_uwr & (w_fwb_u_dst == uq2.u_src)));
`ifdef ENABLE_INT_SRCC
	t_alu_alloc_srcC_match = uq.srcC_valid && (
						   (w_mem_rsp_int_valid & (mem_rsp_dst_ptr == uq.srcC)) ||
						   (t_iwb & (t_iwb_dst != 'd0) & (t_iwb_dst == uq.srcC)) ||
						   (w_p2_valid & (w_p2_dst == uq.srcC))
						   );
	t_alu_alloc2_srcC_match = uq2.srcC_valid && (
						     (w_mem_rsp_int_valid & (mem_rsp_dst_ptr == uq2.srcC)) ||
						     (t_iwb & (t_iwb_dst != 'd0) & (t_iwb_dst == uq2.srcC)) ||
						   (w_p2_valid & (w_p2_dst == uq2.srcC))
						     );
`endif

     end // always_comb
  

   logic [N_INT_SCHED_ENTRIES-1:0] t_alu_sched_mask_valid;
   logic [N_INT_SCHED_ENTRIES-1:0] r_alu_sched_matrix [N_INT_SCHED_ENTRIES-1:0];

   
   always_comb
     begin
	t_alu_sched_mask_valid = r_alu_sched_valid & (~t_alu_sel_any);
     end

   generate
      for(genvar i = 0; i < N_INT_SCHED_ENTRIES; i=i+1)
	begin
	   assign w_alu_sched_oldest_ready[i] = t_alu_entry_rdy[i] & (~(|(t_alu_entry_rdy & r_alu_sched_matrix[i])));
	   always_ff@(posedge clk)
	     begin
		if(reset || t_flash_clear)
		  begin
		     r_alu_sched_matrix[i] <= 'd0;
		  end
		else if(t_alu_alloc_entry[i])
		  begin
		     r_alu_sched_matrix[i] <= t_alu_sched_mask_valid;
		  end
		else if(t_alu_alloc2_entry[i])
		  begin
		     r_alu_sched_matrix[i] <= t_alu_sched_mask_valid | t_alu_alloc_entry;
		  end
		else if(t_alu_entry_rdy != 'd0)
		  begin
		     r_alu_sched_matrix[i] <= r_alu_sched_matrix[i] & (~t_alu_sel_any);
		  end
	     end
	end // for (genvar i = 0; i < N_INT_SCHED_ENTRIES; i=i+1)
   endgenerate

`ifdef ENABLE_ALU1
   /* ---- S8: ALU1, the second integer pipe (machine.vh ENABLE_ALU1) ----
    * Which uops it takes (alu1_ok, decided once, as a uop enters the
    * scheduler, into r_alu_sched_simple): the uisa ALU ops below
    * (alu1_u_op), and the guest ops add sub neg cmp and or eor not mov ext
    * extb in a guest form (alu1_g_op) that read no flag (NZVC, X, u) and
    * write no X or u.  It may write NZVC.  Nothing that can fault, branch,
    * restart, serialize, wait for the ROB head, or use the multiplier,
    * divider, CSRs or srcC.
    *
    * The pick (lean: no new find-first on ALU0's path, which is unchanged):
    * the candidates are the ready simple entries other than ALU0's (the
    * one-hot oldest-ready vector), and ALU1 takes the oldest of them through
    * the same age matrix.  A register writer is held back (stays in the
    * scheduler) when the LSU issues a folded uop this cycle: its base update
    * takes the shared write port next cycle (w_bwb_next, from the LSU's
    * one-hot oldest-ready vector, before its find-first). */
   logic [N_INT_SCHED_ENTRIES-1:0] r_alu_sched_simple;
   logic [N_INT_SCHED_ENTRIES-1:0] t_alu1_cand, t_alu1_pick, t_alu1_select_entry, t_alu1_dstv;
   logic [`LG_INT_SCHED_ENTRIES:0] t_alu1_select_ptr;
   logic [N_MEM_SCHED_ENTRIES-1:0] t_mem_bdst;
   logic 			   w_bwb_next, t_alu1_cancel;

   function automatic logic alu1_u_op(input uisa_pkg::uisa_op_t op);
      case(op)
	uisa_pkg::UISA_ADD, uisa_pkg::UISA_ADDI, uisa_pkg::UISA_SUB,
	uisa_pkg::UISA_AND, uisa_pkg::UISA_ANDI, uisa_pkg::UISA_OR, uisa_pkg::UISA_ORI,
	uisa_pkg::UISA_XOR, uisa_pkg::UISA_XORI, uisa_pkg::UISA_ANDN, uisa_pkg::UISA_ORN,
	uisa_pkg::UISA_SLL, uisa_pkg::UISA_SLLI, uisa_pkg::UISA_SRL, uisa_pkg::UISA_SRLI,
	uisa_pkg::UISA_SRA, uisa_pkg::UISA_SRAI,
	uisa_pkg::UISA_SLT, uisa_pkg::UISA_SLTI, uisa_pkg::UISA_SLTU, uisa_pkg::UISA_SLTIU,
	uisa_pkg::UISA_SEXT8, uisa_pkg::UISA_SEXT16, uisa_pkg::UISA_ZEXT8, uisa_pkg::UISA_ZEXT16,
	uisa_pkg::UISA_MRG8, uisa_pkg::UISA_MRG16, uisa_pkg::UISA_LUI:
	  alu1_u_op = 1'b1;
	default:
	  alu1_u_op = 1'b0;
      endcase
   endfunction
   /* uisa_alu's result for the ops above (the same expressions) */
   function automatic logic [31:0] alu1_u(input uisa_pkg::uisa_op_t op, input logic [31:0] a,
					  input logic [31:0] b, input logic [31:0] imm);
      case(op)
	uisa_pkg::UISA_ADD, uisa_pkg::UISA_ADDI: alu1_u = a + b;
	uisa_pkg::UISA_SUB: alu1_u = a - b;
	uisa_pkg::UISA_AND, uisa_pkg::UISA_ANDI: alu1_u = a & b;
	uisa_pkg::UISA_OR, uisa_pkg::UISA_ORI: alu1_u = a | b;
	uisa_pkg::UISA_XOR, uisa_pkg::UISA_XORI: alu1_u = a ^ b;
	uisa_pkg::UISA_ANDN: alu1_u = a & ~b;
	uisa_pkg::UISA_ORN: alu1_u = a | ~b;
	uisa_pkg::UISA_SLL, uisa_pkg::UISA_SLLI: alu1_u = a << b[4:0];
	uisa_pkg::UISA_SRL, uisa_pkg::UISA_SRLI: alu1_u = a >> b[4:0];
	uisa_pkg::UISA_SRA, uisa_pkg::UISA_SRAI: alu1_u = 32'($signed(a) >>> b[4:0]);
	uisa_pkg::UISA_SLT, uisa_pkg::UISA_SLTI: alu1_u = {31'd0, $signed(a) < $signed(b)};
	uisa_pkg::UISA_SLTU, uisa_pkg::UISA_SLTIU: alu1_u = {31'd0, a < b};
	uisa_pkg::UISA_SEXT8: alu1_u = {{24{a[7]}}, a[7:0]};
	uisa_pkg::UISA_SEXT16: alu1_u = {{16{a[15]}}, a[15:0]};
	uisa_pkg::UISA_ZEXT8: alu1_u = {24'd0, a[7:0]};
	uisa_pkg::UISA_ZEXT16: alu1_u = {16'd0, a[15:0]};
	uisa_pkg::UISA_MRG8: alu1_u = {a[31:8], b[7:0]};
	uisa_pkg::UISA_MRG16: alu1_u = {a[31:16], b[15:0]};
	uisa_pkg::UISA_LUI: alu1_u = imm << 12;
	default: alu1_u = 32'd0;
      endcase
   endfunction
   /* the guest-op families (uisa_gop_pkg fn, sz) */
   function automatic logic alu1_g_op(input logic [5:0] fn, input logic [1:0] sz);
      case(fn)
	6'd0, 6'd2, 6'd4, 6'd6, 6'd7, 6'd8, 6'd9, 6'd10, 6'd11:   /* add sub neg cmp and or eor not mov */
	  alu1_g_op = (sz != 2'd3);
	6'd27: alu1_g_op = (sz == 2'd1) | (sz == 2'd2);         /* ext.w ext.l */
	6'd28: alu1_g_op = (sz == 2'd2);                         /* extb.l */
	default: alu1_g_op = 1'b0;
      endcase
   endfunction
   /* their generated semantics (spec/uisa.yaml), with no flag inputs: the
    * families above never pass an input flag to NZVC or the result (an op
    * whose variant reads NZVC has flags_src_valid and is not ALU1's) */
   function automatic uisa_gop_pkg::uisa_gop_out_t alu1_g(input logic [5:0] fn, input logic [1:0] sz,
							   input logic [31:0] a, input logic [31:0] b);
      uisa_gop_pkg::uisa_gop_out_t o;
      case({fn, sz})
	{6'd0, 2'd0}: o = uisa_gop_pkg::uisa_gop_add_8(a, b, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);
	{6'd0, 2'd1}: o = uisa_gop_pkg::uisa_gop_add_16(a, b, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);
	{6'd0, 2'd2}: o = uisa_gop_pkg::uisa_gop_add_32(a, b, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);
	{6'd2, 2'd0}: o = uisa_gop_pkg::uisa_gop_sub_8(a, b, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);
	{6'd2, 2'd1}: o = uisa_gop_pkg::uisa_gop_sub_16(a, b, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);
	{6'd2, 2'd2}: o = uisa_gop_pkg::uisa_gop_sub_32(a, b, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);
	{6'd4, 2'd0}: o = uisa_gop_pkg::uisa_gop_neg_8(a, b, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);
	{6'd4, 2'd1}: o = uisa_gop_pkg::uisa_gop_neg_16(a, b, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);
	{6'd4, 2'd2}: o = uisa_gop_pkg::uisa_gop_neg_32(a, b, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);
	{6'd6, 2'd0}: o = uisa_gop_pkg::uisa_gop_cmp_8(a, b, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);
	{6'd6, 2'd1}: o = uisa_gop_pkg::uisa_gop_cmp_16(a, b, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);
	{6'd6, 2'd2}: o = uisa_gop_pkg::uisa_gop_cmp_32(a, b, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);
	{6'd7, 2'd0}: o = uisa_gop_pkg::uisa_gop_and_8(a, b, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);
	{6'd7, 2'd1}: o = uisa_gop_pkg::uisa_gop_and_16(a, b, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);
	{6'd7, 2'd2}: o = uisa_gop_pkg::uisa_gop_and_32(a, b, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);
	{6'd8, 2'd0}: o = uisa_gop_pkg::uisa_gop_or_8(a, b, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);
	{6'd8, 2'd1}: o = uisa_gop_pkg::uisa_gop_or_16(a, b, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);
	{6'd8, 2'd2}: o = uisa_gop_pkg::uisa_gop_or_32(a, b, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);
	{6'd9, 2'd0}: o = uisa_gop_pkg::uisa_gop_eor_8(a, b, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);
	{6'd9, 2'd1}: o = uisa_gop_pkg::uisa_gop_eor_16(a, b, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);
	{6'd9, 2'd2}: o = uisa_gop_pkg::uisa_gop_eor_32(a, b, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);
	{6'd10, 2'd0}: o = uisa_gop_pkg::uisa_gop_not_8(a, b, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);
	{6'd10, 2'd1}: o = uisa_gop_pkg::uisa_gop_not_16(a, b, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);
	{6'd10, 2'd2}: o = uisa_gop_pkg::uisa_gop_not_32(a, b, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);
	{6'd11, 2'd0}: o = uisa_gop_pkg::uisa_gop_mov_8(a, b, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);
	{6'd11, 2'd1}: o = uisa_gop_pkg::uisa_gop_mov_16(a, b, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);
	{6'd11, 2'd2}: o = uisa_gop_pkg::uisa_gop_mov_32(a, b, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);
	{6'd27, 2'd1}: o = uisa_gop_pkg::uisa_gop_ext_16(a, b, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);
	{6'd27, 2'd2}: o = uisa_gop_pkg::uisa_gop_ext_32(a, b, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);
	{6'd28, 2'd2}: o = uisa_gop_pkg::uisa_gop_extb_32(a, b, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);
	default: o = '0;
      endcase
      alu1_g = o;
   endfunction
   function automatic logic alu1_ok(input uop_t u);
      logic common;
      common = !u.oldest_first & !u.serializing_op & !u.must_restart &
	       !u.u_src_valid & !u.u_dst_valid &
	       !u.srcC_valid & !u.fp_srcA_valid & !u.fp_srcB_valid &
	       !u.x_src_valid & !u.x_dst_valid & !u.flags_src_valid;
      alu1_ok = common &
		(((u.op == U_ALU) & alu1_u_op(u.uisa_op) & !u.flags_dst_valid) |
		 ((u.op == U_GOP) & (u.gform != 3'd0) & alu1_g_op(u.gfn, u.gsz)));
   endfunction

   always_comb
     begin
	t_alu1_cand = t_alu_entry_rdy & r_alu_sched_simple & ~w_alu_sched_oldest_ready;
	for(integer i = 0; i < N_INT_SCHED_ENTRIES; i = i + 1)
	  begin
	     t_alu1_pick[i] = t_alu1_cand[i] & ~(|(t_alu1_cand & r_alu_sched_matrix[i]));
	     t_alu1_dstv[i] = r_alu_sched_uops[i].dst_valid;
	  end
	for(integer i = 0; i < N_MEM_SCHED_ENTRIES; i = i + 1)
	  begin
	     t_mem_bdst[i] = r_mem_sched_uops[i].bdst_valid;
	  end
	/* the LSU's address pass issued this cycle is a folded uop: its base
	 * update is on port 2 next cycle (w_bwb_valid) */
	w_bwb_next = |(w_mem_sched_oldest_ready & t_mem_bdst);
	t_alu1_cancel = w_bwb_next & (|(t_alu1_pick & t_alu1_dstv));
	t_alu1_select_entry = t_alu1_cancel ? 'd0 : t_alu1_pick;
	t_alu_sel_any = t_alu_select_entry | t_alu1_select_entry;
     end
   find_lowest_set_bit#(`LG_INT_SCHED_ENTRIES) ffs_int_sched_select1( .in(t_alu1_select_entry),
								 .y(t_alu1_select_ptr));
   always_comb
     begin
	t_picked1_uop = r_alu_sched_uops[t_alu1_select_ptr[`LG_INT_SCHED_ENTRIES-1:0]];
     end
   always_ff@(posedge clk)
     begin
	alu1_uop <= t_picked1_uop;
	r_start_alu1 <= reset ? 1'b0 : ((|t_alu1_select_entry) & !ds_done);
	if(t_pop_uq && !t_uq_bypass)
	  begin
	     r_alu_sched_simple[t_alu_sched_alloc_ptr[`LG_INT_SCHED_ENTRIES-1:0]] <= alu1_ok(uq);
	  end
	if(t_pop_uq2)
	  begin
	     r_alu_sched_simple[t_alu_sched_alloc2_ptr[`LG_INT_SCHED_ENTRIES-1:0]] <= alu1_ok(uq2);
	  end
     end
`else
   always_comb
     begin
	t_alu_sel_any = t_alu_select_entry;
     end
`endif

   //always_ff@(negedge clk)
   //begin
   //if(t_alu_entry_rdy != 'd0)
   //	  $display("w_alu_sched_oldest = %b, w_alu_sched_oldest_ready = %b, t_alu_entry_rdy = %b", 
   //w_alu_sched_oldest, w_alu_sched_oldest_ready, t_alu_entry_rdy);
   //end
   
   generate
      for(genvar i = 0; i < N_INT_SCHED_ENTRIES; i=i+1)
	begin
	   always_comb
	     begin
		t_alu_srcA_match[i] = r_alu_sched_uops[i].srcA_valid && (
									 (w_mem_rsp_int_valid & (mem_rsp_dst_ptr == r_alu_sched_uops[i].srcA)) ||
									 (t_iwb & (t_iwb_dst != 'd0) & (t_iwb_dst == r_alu_sched_uops[i].srcA)) ||
						   (w_p2_valid & (w_p2_dst == r_alu_sched_uops[i].srcA))
									 );
		t_alu_srcB_match[i] = r_alu_sched_uops[i].srcB_valid && (
									 (w_mem_rsp_int_valid & (mem_rsp_dst_ptr == r_alu_sched_uops[i].srcB)) ||
									 (t_iwb & (t_iwb_dst != 'd0) & (t_iwb_dst == r_alu_sched_uops[i].srcB)) ||
						   (w_p2_valid & (w_p2_dst == r_alu_sched_uops[i].srcB))
									 );
		
		t_alu_icc_match[i] = r_alu_sched_uops[i].flags_src_valid &&
				     ((t_iwb_flags & (t_iwb_icc_dst == r_alu_sched_uops[i].icc_src)) |
				      (w_a1_flags & (w_a1_icc_dst == r_alu_sched_uops[i].icc_src)) |
				      (w_mwb_iccwr & (w_mwb_icc_dst == r_alu_sched_uops[i].icc_src)));
		t_alu_x_match[i] = r_alu_sched_uops[i].x_src_valid &&
				   (w_iwb_xwr & (t_iwb_x_dst == r_alu_sched_uops[i].x_src));
		t_alu_u_match[i] = r_alu_sched_uops[i].u_src_valid &&
				   ((w_iwb_uwr & (t_iwb_u_dst == r_alu_sched_uops[i].u_src)) |
				    (w_mwb_uwr & (w_mwb_u_dst == r_alu_sched_uops[i].u_src)) | (w_fwb_uwr & (w_fwb_u_dst == r_alu_sched_uops[i].u_src)));
`ifdef ENABLE_INT_SRCC
		t_alu_srcC_match[i] = r_alu_sched_uops[i].srcC_valid && (
									 (w_mem_rsp_int_valid & (mem_rsp_dst_ptr == r_alu_sched_uops[i].srcC)) ||
									 (t_iwb & (t_iwb_dst != 'd0) & (t_iwb_dst == r_alu_sched_uops[i].srcC)) ||
						   (w_p2_valid & (w_p2_dst == r_alu_sched_uops[i].srcC))
									 );
		t_alu_srcC_ok[i] = t_alu_srcC_match[i] | r_alu_srcC_rdy[i];
`else
		t_alu_srcC_ok[i] = 1'b1;
`endif
	

		//is_mult(r_alu_sched_uops[i].op);
		
		t_alu_entry_rdy[i] = r_alu_sched_valid[i] &&
				     (is_div(r_alu_sched_uops[i].op) ?  (t_div_ready & !r_wb_bitvec[1]) :  (is_mult(r_alu_sched_uops[i].op) ?  !r_wb_bitvec[`MUL_LAT+2] : !r_wb_bitvec[1]))
				     ? (
					(t_alu_srcA_match[i] |r_alu_srcA_rdy[i]) &
					(t_alu_srcB_match[i] |r_alu_srcB_rdy[i]) &
					(t_alu_icc_match[i] |r_alu_icc_rdy[i]) &
					(t_alu_x_match[i] |r_alu_x_rdy[i]) &
					(t_alu_u_match[i] |r_alu_u_rdy[i]) &
					t_alu_srcC_ok[i] &
					(!r_alu_sched_uops[i].oldest_first ||
					 (head_of_rob_ptr_valid &&
					  ((r_alu_sched_uops[i].rob_ptr == head_of_rob_ptr) | rob_one_insn))) ) : 1'b0;
	     end // always_comb
	   
	   always_ff@(posedge clk)
	     begin
		if(reset)
		  begin
		     r_alu_srcA_rdy[i] <= 1'b0;
		     r_alu_srcB_rdy[i] <= 1'b0;
		     r_alu_icc_rdy[i] <= 1'b0;
		     r_alu_x_rdy[i] <= 1'b0;
		     r_alu_u_rdy[i] <= 1'b0;
		  end
		else
		  begin
		     if(t_alu_alloc_entry[i])
		       begin //allocating to this entry
			  r_alu_srcA_rdy[i] <= uq.srcA_valid ? (!r_prf_inflight[uq.srcA] | t_alu_alloc_srcA_match) : 1'b1;
			  r_alu_srcB_rdy[i] <= uq.srcB_valid ? (!r_prf_inflight[uq.srcB] | t_alu_alloc_srcB_match) : 1'b1;
			  r_alu_icc_rdy[i] <= uq.flags_src_valid ? (!r_icc_inflight[uq.icc_src] | t_alu_alloc_icc_match) : 1'b1;
			  r_alu_x_rdy[i] <= uq.x_src_valid ? (!r_x_inflight[uq.x_src] | t_alu_alloc_x_match) : 1'b1;
			  r_alu_u_rdy[i] <= uq.u_src_valid ? (!r_u_inflight[uq.u_src] | t_alu_alloc_u_match) : 1'b1;
		       end
		     else if(t_alu_alloc2_entry[i])
		       begin
			  r_alu_srcA_rdy[i] <= uq2.srcA_valid ? (!r_prf_inflight[uq2.srcA] | t_alu_alloc2_srcA_match) : 1'b1;
			  r_alu_srcB_rdy[i] <= uq2.srcB_valid ? (!r_prf_inflight[uq2.srcB] | t_alu_alloc2_srcB_match) : 1'b1;
			  r_alu_icc_rdy[i] <= uq2.flags_src_valid ? (!r_icc_inflight[uq2.icc_src] | t_alu_alloc2_icc_match) : 1'b1;
			  r_alu_x_rdy[i] <= uq2.x_src_valid ? (!r_x_inflight[uq2.x_src] | t_alu_alloc2_x_match) : 1'b1;
			  r_alu_u_rdy[i] <= uq2.u_src_valid ? (!r_u_inflight[uq2.u_src] | t_alu_alloc2_u_match) : 1'b1;
		       end
		     else if(t_alu_sel_any[i])
		       begin
			  r_alu_srcA_rdy[i] <= 1'b0;
			  r_alu_srcB_rdy[i] <= 1'b0;
			  r_alu_icc_rdy[i] <= 1'b0;
			  r_alu_x_rdy[i] <= 1'b0;
			  r_alu_u_rdy[i] <= 1'b0;
		       end
		     else if(r_alu_sched_valid[i])
		       begin
			  r_alu_srcA_rdy[i] <= r_alu_srcA_rdy[i] | t_alu_srcA_match[i];
			  r_alu_srcB_rdy[i] <= r_alu_srcB_rdy[i] | t_alu_srcB_match[i];
			  r_alu_icc_rdy[i] <= r_alu_icc_rdy[i] | t_alu_icc_match[i];
			  r_alu_x_rdy[i] <= r_alu_x_rdy[i] | t_alu_x_match[i];
			  r_alu_u_rdy[i] <= r_alu_u_rdy[i] | t_alu_u_match[i];
		       end // else: !if(t_pop_uq&&(t_alu_sched_alloc_ptr == i))
		     
		  end // else: !if(reset)
	     end // always_ff@ (posedge clk)
`ifdef ENABLE_INT_SRCC
	   always_ff@(posedge clk)
	     begin
		if(reset)
		  begin
		     r_alu_srcC_rdy[i] <= 1'b0;
		  end
		else if(t_alu_alloc_entry[i])
		  begin
		     r_alu_srcC_rdy[i] <= uq.srcC_valid ? (!r_prf_inflight[uq.srcC] | t_alu_alloc_srcC_match) : 1'b1;
		  end
		else if(t_alu_alloc2_entry[i])
		  begin
		     r_alu_srcC_rdy[i] <= uq2.srcC_valid ? (!r_prf_inflight[uq2.srcC] | t_alu_alloc2_srcC_match) : 1'b1;
		  end
		else if(t_alu_sel_any[i])
		  begin
		     r_alu_srcC_rdy[i] <= 1'b0;
		  end
		else if(r_alu_sched_valid[i])
		  begin
		     r_alu_srcC_rdy[i] <= r_alu_srcC_rdy[i] | t_alu_srcC_match[i];
		  end
	     end // always_ff@ (posedge clk)
`endif
	end // for (genvar i = 0; i < LG_INT_SCHED_ENTRIES; i=i+1)
   endgenerate
   
   
   
   /* second free entry: any free entry other than the first allocation's */
   always_comb
     begin
	t_alu_sched_free2 = ~r_alu_sched_valid & INT_SCHED_USABLE;
	t_alu_sched_free2[t_alu_sched_alloc_ptr[`LG_INT_SCHED_ENTRIES-1:0]] = 1'b0;
     end

   always_comb
     begin
	t_pop_uq = 1'b0;
	t_uq_bypass = 1'b0;
	t_alu_sched_full = (&(r_alu_sched_valid | ~INT_SCHED_USABLE));
`ifdef ENABLE_SCHED_BYPASS
	/* An entry written into the scheduler is not selectable until the next
	 * cycle, so a uq-head uop whose operands are already ready would wait a
	 * cycle for nothing.  When no scheduler entry is ready (so oldest-ready
	 * priority is unaffected), issue the uq head directly.  Readiness is the
	 * same !inflight|alloc-match test used when the uop is written into an
	 * entry; the operand read and the r_fwd_* capture follow t_picked_uop.
	 * div/mult/oldest_first keep the normal path. */
	t_uq_bypass = !(t_flash_clear || t_uq_empty) && (t_alu_entry_rdy == 'd0) &&
		      !is_div(uq.op) && !is_mult(uq.op) && !uq.oldest_first && !r_wb_bitvec[1] &&
		      (uq.srcA_valid ? (!r_prf_inflight[uq.srcA] | t_alu_alloc_srcA_match) : 1'b1) &&
		      (uq.srcB_valid ? (!r_prf_inflight[uq.srcB] | t_alu_alloc_srcB_match) : 1'b1) &&
		      (uq.flags_src_valid ? (!r_icc_inflight[uq.icc_src] | t_alu_alloc_icc_match) : 1'b1) &&
		      (uq.x_src_valid ? (!r_x_inflight[uq.x_src] | t_alu_alloc_x_match) : 1'b1) &&
		      (uq.u_src_valid ? (!r_u_inflight[uq.u_src] | t_alu_alloc_u_match) : 1'b1)
`ifdef ENABLE_INT_SRCC
		      && (uq.srcC_valid ? (!r_prf_inflight[uq.srcC] | t_alu_alloc_srcC_match) : 1'b1)
`endif
		      ;
`endif
	t_pop_uq = !(t_flash_clear || t_uq_empty ||t_alu_sched_full) || t_uq_bypass;
	t_pop_uq2 = 1'b0;
`ifdef ENABLE_UQ_DUAL_POP
	/* The uq pops one uop per cycle but allocation pushes up to two, so
	 * back-to-back int pairs queue here.  Pop the second uq entry into a
	 * second free scheduler entry.  Both uops were pushed in earlier cycles,
	 * so their inflight bits already reflect each other (no pair hazard). */
	t_pop_uq2 = t_pop_uq && (r_uq_next_head_ptr != r_uq_tail_ptr) && (t_alu_sched_free2 != 'd0);
`endif
     end
   
   always_ff@(posedge clk)
     begin
	if(reset || t_flash_clear)
	  begin
	     r_alu_sched_valid <= 'd0;
	  end
	else
	  begin
	     if(t_pop_uq && !t_uq_bypass)
	       begin
		  /* USABLE, not 1: unusable entries' valid bits are then a constant 0 */
		  r_alu_sched_valid[t_alu_sched_alloc_ptr[`LG_INT_SCHED_ENTRIES-1:0]] <= INT_SCHED_USABLE[t_alu_sched_alloc_ptr[`LG_INT_SCHED_ENTRIES-1:0]];
		  r_alu_sched_uops[t_alu_sched_alloc_ptr[`LG_INT_SCHED_ENTRIES-1:0]] <= uq;
	       end
	     if(t_pop_uq2)
	       begin
		  r_alu_sched_valid[t_alu_sched_alloc2_ptr[`LG_INT_SCHED_ENTRIES-1:0]] <= INT_SCHED_USABLE[t_alu_sched_alloc2_ptr[`LG_INT_SCHED_ENTRIES-1:0]];
		  r_alu_sched_uops[t_alu_sched_alloc2_ptr[`LG_INT_SCHED_ENTRIES-1:0]] <= uq2;
	       end
	     if(t_alu_entry_rdy != 'd0)
	       begin
		  r_alu_sched_valid[t_alu_sched_select_ptr[`LG_INT_SCHED_ENTRIES-1:0]] <= 1'b0;
	       end
`ifdef ENABLE_ALU1
	     if(t_alu1_select_entry != 'd0)
	       begin
		  r_alu_sched_valid[t_alu1_select_ptr[`LG_INT_SCHED_ENTRIES-1:0]] <= 1'b0;
	       end
`endif
	  end // else: !if(reset)
     end

   /* uisa guest multiplies (U_MUL with gform set): mulu / muls at 16 bits take
    * the low halves zero- or sign-extended, and write the low word; NZVC from
    * the product, V a .32 overflow (mul.sv gv_in) */
   wire        w_gmul = (int_uop.op == U_MUL) & (int_uop.gform != 3'd0);
   wire        w_gmul_s = w_gmul & (int_uop.gfn == 6'd24);   /* muls */
   wire        w_gmul_16 = w_gmul & (int_uop.gsz == 2'd1);
   wire [31:0] w_gmul_a = !w_gmul_16 ? t_srcA[31:0] :
	       w_gmul_s ? {{16{t_srcA[15]}}, t_srcA[15:0]} : {16'd0, t_srcA[15:0]};
   wire [31:0] w_gmul_b = !w_gmul_16 ? w_s_op2 :
	       w_gmul_s ? {{16{w_s_op2[15]}}, w_s_op2[15:0]} : {16'd0, w_s_op2[15:0]};
   wire        w_mul_v;
   mul #(.W(`M_WIDTH)) m(
			 .clk(clk),
			 .reset(reset),
			 .is_signed(((int_uop.op == U_MUL) && (int_uop.uisa_op == uisa_pkg::UISA_MULH)) ||
				    w_gmul_s),
			 .hi_in((int_uop.op == U_MUL) && !w_gmul && (int_uop.uisa_op != uisa_pkg::UISA_MUL)),
			 .hi_out(w_mul_hi),
			 .gv_in({w_gmul_s & !w_gmul_16, w_gmul & !w_gmul_s & !w_gmul_16}),
			 .v_out(w_mul_v),
			 .bdst_ptr_in(int_uop.bdst),
			 .bdst_val_in(int_uop.bdst_valid),
			 .bdst_ptr_out(w_mul_bdst),
			 .bdst_val_out(w_mul_bdst_val),
			 .bdst_next(w_mul_bnext),
			 .go(t_start_mul&r_start_int),
			 .src_A(w_gmul ? w_gmul_a : t_srcA),
			 .src_B(w_gmul ? w_gmul_b : w_s_op2),
			 .rob_ptr_in(int_uop.rob_ptr),
			 .dst_ptr_in(int_uop.dst),
			 .dst_val_in(int_uop.dst_valid),
			 .cc_in(int_uop.flags_dst_valid),
			 .icc_ptr_in(int_uop.icc_dst),
			 .y(t_mul_result),
			 .complete(t_mul_complete),
			 .rob_ptr_out(t_rob_ptr_out),
			 .dst_ptr_out(w_mul_dst),
			 .dst_val_out(w_mul_dst_val),
			 .cc_out(w_mul_cc),
			 .icc_ptr_out(w_mul_icc_dst)
	 );

   /* ---- multiply / divide writeback ----
    * One divide is in flight (int_divider): its rd and result rules are held
    * here from its start. */
   logic [`LG_PRF_ENTRIES-1:0] r_div_dst;
   logic [`LG_ICC_PRF_ENTRIES-1:0] r_div_icc_dst;
   wire [`LG_ICC_PRF_ENTRIES-1:0] w_mul_icc_dst;
   logic 		       r_div_dst_val, r_div_cc, r_div_signed, r_div_min_m1;
   /* uisa rem: the 32-bit remainder */
   logic 		       r_div_rem;
   /* uisa guest divides (U_DIV with gform set): divu / divs, .16 (32 / 16 ->
    * remainder:quotient) or .32 (the quotient); an overflow keeps rd (the
    * dividend: rs1 is tied to rd) and N, Z, and sets V.  A zero divisor traps
    * in the ALU (UISA_TT_GTRAP).  Held from the start, as the rest. */
   wire        w_gdiv = (int_uop.op == U_DIV) & (int_uop.gform != 3'd0);
   wire        w_gdiv_s = w_gdiv & (int_uop.gfn == 6'd26);   /* divs */
   wire        w_gdiv_16 = w_gdiv & (int_uop.gsz == 2'd1);
   /* the divisor: .16 takes rs2's low half, zero- or sign-extended */
   wire [31:0] w_div_b = !w_gdiv_16 ? w_s_op2 :
	       w_gdiv_s ? {{16{w_s_op2[15]}}, w_s_op2[15:0]} : {16'd0, w_s_op2[15:0]};
   logic       r_div_g, r_div_g16;
   logic [31:0] r_div_a;
   logic [1:0] r_div_nz;
   /* the word a multiply writes: the low one, or the high one (mulh, mulhu) */
   wire [31:0] 		       w_mul_rd = w_mul_hi ? t_mul_result[63:32] : t_mul_result[31:0];
   always_ff@(posedge clk)
     begin
	if(t_start_div)
	  begin
	     r_div_dst <= int_uop.dst;
	     r_div_dst_val <= int_uop.dst_valid;
	     r_div_cc <= int_uop.flags_dst_valid;
	     r_div_icc_dst <= int_uop.icc_dst;
	     r_div_signed <= t_signed_div;
	     r_div_rem <= (int_uop.uisa_op == uisa_pkg::UISA_REM) | (int_uop.uisa_op == uisa_pkg::UISA_REMU);
	     r_div_g <= w_gdiv;
	     r_div_g16 <= w_gdiv_16;
	     r_div_a <= t_srcA[31:0];
	     r_div_nz <= w_s_icc[3:2];
	     r_div_min_m1 <= t_signed_div & (t_srcA[31:0] == 32'h80000000) & (w_div_b == 32'hffffffff);
	  end
     end // always_ff@ (posedge clk)
   wire [31:0] w_div_q = w_div_y[31:0];
   /* guest: the quotient does not fit (.16: 16 bits; .32: only -2^31 / -1) */
   wire        w_gdiv_ovf = !r_div_g16 ? r_div_min_m1 :
	       r_div_signed ? (w_div_q[31:15] != {17{w_div_q[31]}}) : (w_div_q[31:16] != 16'd0);
   wire [31:0] w_gdiv_rd = w_gdiv_ovf ? r_div_a : r_div_g16 ? {w_div_y[47:32], w_div_q[15:0]} : w_div_q;
   /* {N, Z, V, C}: N and Z of the quotient (its 16 bits for .16), kept on overflow */
   wire [3:0]  w_gdiv_icc = w_gdiv_ovf ? {r_div_nz, 2'b10} :
	       r_div_g16 ? {w_div_q[15], (w_div_q[15:0] == 16'd0), 2'b00} :
	       {w_div_q[31], (w_div_q == 32'd0), 2'b00};
   wire [31:0] w_div_rd = r_div_g ? w_gdiv_rd : r_div_rem ? w_div_y[63:32] : w_div_q;
   wire        w_mul_wb = t_mul_complete & w_mul_dst_val;
   wire        w_div_wb = t_div_complete & r_div_dst_val;

   /* integer writeback port 0 (and its wakeup / forwarding): the ALU, or a
    * multiply or divide completing.  They are exclusive -- r_wb_bitvec reserves
    * the multiplier's slot, and int_divider drains only into a free one. */
   always_comb
     begin
	t_iwb = (r_start_int & t_wr_int_prf) | w_mul_wb | w_div_wb;
	t_iwb_dst = w_mul_wb ? w_mul_dst : w_div_wb ? r_div_dst : int_uop.dst;
	t_iwb_data = w_mul_wb ? w_mul_rd : w_div_wb ? w_div_rd : t_result;
	/* NZVC: written by the ALU, or a multiply or divide completing, with or
	 * without a register (a uisa compare has none) */
	t_iwb_flags = (r_start_int & t_wr_flags) | (t_mul_complete & w_mul_cc) | (t_div_complete & r_div_cc);
	t_iwb_icc_dst = t_mul_complete ? w_mul_icc_dst : t_div_complete ? r_div_icc_dst : int_uop.icc_dst;
	/* (a 64-bit product: N and Z of all of it, V = 0) */
	t_iwb_icc = (t_mul_complete & w_mul_bdst_val) ? {t_mul_result[63], (t_mul_result == 64'd0), 2'b00} :
		    t_mul_complete ? {t_mul_result[31], (t_mul_result[31:0] == 32'd0), w_mul_v, 1'b0} :
		    t_div_complete ? w_gdiv_icc :
		    t_icc_out;
	t_iwb_x = t_x_out;
	t_iwb_x_dst = int_uop.x_dst;
	t_iwb_u = t_u_out;
	t_iwb_u_dst = int_uop.u_dst;
     end // always_comb
`ifdef VERILATOR
   always_ff@(negedge clk)
     begin
	if(!reset && ((r_start_int & t_alu_valid & (t_mul_complete | t_div_complete)) ||
		      (t_mul_complete & t_div_complete)))
	  begin
	     $display("[IWB] cyc=%0d writeback collision: alu %b mul %b div %b",
		      r_cycle, r_start_int & t_alu_valid, t_mul_complete, t_div_complete);
	     $stop;
	  end
     end
`endif

   /* CLZ-accelerated divider (ported from rv64core/nu_divider). It finishes
    * early and holds the result until a writeback slot is free (no multiply
    * or ALU op completing). The DIV32/64_LAT reservation above is the
    * backstop that guarantees a free slot by the worst-case latency. */
   int_divider
   d0 (
       .clk(clk),
       .reset(reset),
       /* ds_done: the faulting instruction has retired (recovery has begun), so an op
	* still in d0 is dead */
       .flush(ds_done),
       /* defer the divide's WB drain for ANY int completion: the divide shares the ROB completion port complete_bundle_1 with plain
	* ALU ops (r_start_int & t_alu_valid), and div wins that mux -- so draining in
	* the same cycle an ALU op completes DROPS the ALU op's completion -> its ROB
	* entry never completes -> head wedge.  (rv64core's `r_start_int |
	* t_mul_complete` guard.) */
       .wb_slot_used(t_mul_complete | r_start_int),
       .srcA(t_srcA[31:0]),
       .srcB(w_div_b),
       .rob_ptr_in(int_uop.rob_ptr),
       .is_signed_div(t_signed_div),
       .start_div(t_start_div),
       .y(w_div_y),
       .rob_ptr_out(t_div_rob_ptr_out),
       .complete(t_div_complete),
       .ready(t_div_ready)
       );
   
   assign divide_ready = t_div_ready;




   
   always_comb
     begin
	n_mq_head_ptr = r_mq_head_ptr;
	n_mq_tail_ptr = r_mq_tail_ptr;
	n_mq_next_tail_ptr = r_mq_next_tail_ptr;
	
`ifdef ENABLE_L1D_SKID
	/* skid: enqueue a fresh request only if it was NOT bypassed-and-accepted this
	 * cycle; advance head only for requests that actually came from the FIFO. */
	if(r_mem_ready & !(w_skid_bypass & mem_req_ack))
	  begin
	     n_mq_tail_ptr = r_mq_tail_ptr + 'd1;
	     n_mq_next_tail_ptr = r_mq_next_tail_ptr + 'd1;
	  end
	if(mem_req_ack & !w_skid_bypass)
	  begin
	     n_mq_head_ptr = r_mq_head_ptr + 'd1;
	  end
`else
	if(r_mem_ready)
	  begin
	     n_mq_tail_ptr = r_mq_tail_ptr + 'd1;
	     n_mq_next_tail_ptr = r_mq_next_tail_ptr + 'd1;
	  end
	if(mem_req_ack)
	  begin
	     n_mq_head_ptr = r_mq_head_ptr + 'd1;
	  end
`endif
	
	t_mem_head = r_mem_q[r_mq_head_ptr[`LG_MQ_ENTRIES-1:0]];
	
	mem_q_empty = (r_mq_head_ptr == r_mq_tail_ptr);
	
	mem_q_full = (r_mq_head_ptr != r_mq_tail_ptr) &&
		     (r_mq_head_ptr[`LG_MQ_ENTRIES-1:0] == r_mq_tail_ptr[`LG_MQ_ENTRIES-1:0]);

	mem_q_next_full = (r_mq_head_ptr != r_mq_next_tail_ptr) &&
			  (r_mq_head_ptr[`LG_MQ_ENTRIES-1:0] == r_mq_next_tail_ptr[`LG_MQ_ENTRIES-1:0]);
	
     end // always_comb
   
   always_ff@(posedge clk)
     begin
`ifdef ENABLE_L1D_SKID
	if(r_mem_ready & !(w_skid_bypass & mem_req_ack))
	  begin
	     r_mem_q[r_mq_tail_ptr[`LG_MQ_ENTRIES-1:0]] <= t_mem_tail;
	  end
`else
	if(r_mem_ready)
	  begin
	     r_mem_q[r_mq_tail_ptr[`LG_MQ_ENTRIES-1:0]] <= t_mem_tail;
	  end
`endif
     end


   
   

   
`ifdef ENABLE_L1D_SKID
   /* bypass the FIFO when it is empty and a fresh AGU'd request is ready this
    * cycle: drive t_mem_tail straight to the L1D (which accepts combinationally
    * and registers into r_req2), saving the enqueue->dequeue cycle. */
   wire w_skid_bypass = (r_mq_head_ptr == r_mq_tail_ptr) & r_mem_ready;
   assign mem_req       = w_skid_bypass ? t_mem_tail : t_mem_head;
   assign mem_req_valid = !mem_q_empty | r_mem_ready;
`else
   assign mem_req = t_mem_head;
   assign mem_req_valid = !mem_q_empty;
`endif
   assign uq_wait = r_uq_wait;
   assign mq_wait = r_mq_wait;
   assign dbg_memop_pc = r_memop_pc[dbg_memop_idx];
   assign fp_uq_wait = r_fp_uq_wait;
   
   
   always_ff@(posedge clk)
     begin
	r_mq_head_ptr <= reset ? 'd0 : n_mq_head_ptr;
	r_mq_tail_ptr <= reset ? 'd0 : n_mq_tail_ptr;
	r_mq_next_tail_ptr <= reset ? 'd1 : n_mq_next_tail_ptr;
     end

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_prf_inflight <= 'd0;
	     r_fp_prf_inflight <= 'd0;
	  end
	else
	  begin
	     r_prf_inflight <= ds_done ? 'd0 : n_prf_inflight;
	     r_fp_prf_inflight <= ds_done ? 'd0 : n_fp_prf_inflight;
	  end
     end // always_ff@ (posedge clk)

   /* What follows an op down the pipeline (fpu80.sv) to its writeback. */
   typedef struct packed {
      logic valid;
      logic wr;			/* writes an FP register */
      logic [`LG_FP_PRF_ENTRIES-1:0] dst;
      logic [`LG_ROB_ENTRIES-1:0] rob_ptr;
      logic post;		/* fexc */
      logic sets_fpsr;
      logic sets_fflags;
      logic used;		/* fcond (rob.vh fp_flags_t) */
      logic bsun;
      logic wr_u;		/* fcond: writes u version u_dst with u */
      logic u;
      logic [`LG_U_PRF_ENTRIES-1:0] u_dst;
   } fp_op_t;
   fp_op_t r_fp1, r_fp2, r_fp3, r_fp4, r_fp5, r_fpdv, r_fpmv;
   logic [79:0] r_fpmv_y;
   /* the op writing back: a move, else the pipeline's */
   wire fp_op_t w_fp_done = r_fpmv.valid ? r_fpmv : r_fp5;
   wire [79:0] w_fpu_y;
   assign w_fwb_uwr = w_fp_done.valid & w_fp_done.wr_u;
   assign w_fwb_u_dst = w_fp_done.u_dst;
   assign w_fwb_u = w_fp_done.u;
   /* the mem pipe's result being written */
   logic r_fpld_valid;
   logic [`LG_FP_PRF_ENTRIES-1:0] r_fpld_dst;
   wire [79:0] w_fpld_y;

   /* the FP register file (fp_regfile.sv).  Bank 0 / write port 0: the FP
    * queue's results; bank 1 / write port 1: the mem pipe's.  rd0/rd1: the FP
    * queue head's operands, a cycle later; rd2: fget's and fsetlo's old value,
    * aligned with mem_uq.  Read-before-write on a same-cycle collision is a
    * non-issue: inflight pop-gating never lets a source be read the cycle it is
    * written. */
   fp_regfile #(.WIDTH(`FP_WIDTH), .LG_DEPTH(`LG_FP_PRF_ENTRIES))
   fpprf (.clk(clk),
	  .reset(reset),
	  .rdptr0(fp_uq.srcA[`LG_FP_PRF_ENTRIES-1:0]),
	  .rdptr1(fp_uq.srcB[`LG_FP_PRF_ENTRIES-1:0]),
	  .rdptr2(t_picked_mem_uop.srcB[`LG_FP_PRF_ENTRIES-1:0]),
	  .wrptr0(w_fp_done.dst),
	  .wrptr1(r_fpld_dst),
	  .wen0(w_fp_done.valid & w_fp_done.wr),
	  .wen1(r_fpld_valid),
	  .wr0(r_fpmv.valid ? r_fpmv_y : w_fpu_y),
	  .wr1(w_fpld_y),
	  .rd0(w_fp_srcA),
	  .rd1(w_fp_srcB),
	  .rd2(r_fp_rd_srcB)
	  );

   /* An FP result of the mem pipe (fset*, fcvt.x.*) has a cycle of its own to
    * become the register's value, then is written */
   logic [1:0] 			  r_fpld_fmt;
   logic [79:0] 		  r_fpld_d;
   always_ff@(posedge clk)
     begin
	r_fpld_valid <= !reset & mem_rsp_dst_valid & mem_rsp_fp_dst;
	r_fpld_dst <= mem_rsp_dst_ptr[`LG_FP_PRF_ENTRIES-1:0];
	r_fpld_fmt <= mem_rsp_fp_fmt;
	r_fpld_d <= {mem_rsp_fp_hi, mem_rsp_load_data[31:0]};
     end // always_ff@ (posedge clk)
   fpu80_ld fpld(.fmt(r_fpld_fmt), .d(r_fpld_d), .y(w_fpld_y));

   
   always_comb
     begin
	n_prf_inflight = r_prf_inflight;
	n_fp_prf_inflight = r_fp_prf_inflight;


	if(uq_push && uq_uop.dst_valid)
	  begin
	     n_prf_inflight[uq_uop.dst] = 1'b1;
	  end
	if(uq_push_two && uq_uop_two.dst_valid)
	  begin
	     n_prf_inflight[uq_uop_two.dst] = 1'b1;
	  end
	if(uq_push && uq_uop.bdst_valid)
	  begin
	     n_prf_inflight[uq_uop.bdst] = 1'b1;
	  end
	if(uq_push_two && uq_uop_two.bdst_valid)
	  begin
	     n_prf_inflight[uq_uop_two.bdst] = 1'b1;
	  end
	/* FP dst allocation marks the FP physical reg inflight */
	if(uq_push && uq_uop.fp_dst_valid)
	  n_fp_prf_inflight[uq_uop.dst[`LG_FP_PRF_ENTRIES-1:0]] = 1'b1;
	if(uq_push_two && uq_uop_two.fp_dst_valid)
	  n_fp_prf_inflight[uq_uop_two.dst[`LG_FP_PRF_ENTRIES-1:0]] = 1'b1;

	if(mem_rsp_dst_valid & !mem_rsp_fp_dst)
	  begin
	     n_prf_inflight[mem_rsp_dst_ptr] = 1'b0;
	  end
	/* the FP results: the mem pipe's, the FP queue's */
	if(r_fpld_valid)
	  begin
	     n_fp_prf_inflight[r_fpld_dst] = 1'b0;
	  end
	if(w_fp_done.valid & w_fp_done.wr)
	  begin
	     n_fp_prf_inflight[w_fp_done.dst] = 1'b0;
	  end

	if(t_iwb)
	  begin
	     n_prf_inflight[t_iwb_dst] = 1'b0;
	  end
	if(w_p2_valid)
	  begin
	     n_prf_inflight[w_p2_dst] = 1'b0;
	  end
     end // always_comb

   // =================================================================
   // FP execution pipe (in-order FP UQ -> fpu -> port 2)
   // =================================================================
   localparam N_FP_UQ_ENTRIES   = (1<<`LG_FP_UQ_ENTRIES);

   /* FP issue queue: a normal circular queue, issued strictly in-order (no
    * scheduler).  Sources wake on r_fp_prf_inflight.  FP completes 1/cycle on its
    * own ROB port (complete_bundle_2). */
   uop_t r_fp_uq[N_FP_UQ_ENTRIES];
   uop_t fp_uq;
   logic t_fp_uq_empty, t_fp_uq_full, t_fp_uq_next_full;
   logic [`LG_FP_UQ_ENTRIES:0] r_fp_uq_head_ptr, n_fp_uq_head_ptr;
   logic [`LG_FP_UQ_ENTRIES:0] r_fp_uq_tail_ptr, n_fp_uq_tail_ptr;
   logic [`LG_FP_UQ_ENTRIES:0] r_fp_uq_next_tail_ptr, n_fp_uq_next_tail_ptr;
   logic t_push_one_fp, t_push_two_fp, t_pop_fp_uq;


   /* The writeback slots: bit i, a result is written (and completes) i cycles
    * from now.  From its pop a pipeline op takes FPU_LAT + 1 cycles (the
    * register read, then the pipeline), fmov.x and fexc 2; the head waits for its
    * slot.  The divider's result enters the pipeline at its third stage, three
    * cycles from its writeback. */
   localparam FP_WB_BITS = `FPU_LAT + 2;
   localparam FP_DV_DIST = 3;
   logic [FP_WB_BITS-1:0] r_fp_wb_bitvec, n_fp_wb_bitvec;

   /* the issue stage: the head popped the cycle before, its operands
    * (w_fp_srcA/B) just read */
   uop_t       r_fp_iss_uop;
   logic       r_fp_iss_valid;
   wire [6:0]  w_fp_fn = r_fp_iss_uop.imm[6:0];
   wire        w_iss_is_dv = r_fp_iss_valid & (r_fp_iss_uop.op == FP_DIVSQ);
   wire        w_iss_is_mv = r_fp_iss_valid & ((r_fp_iss_uop.op == FP_MOV) | (r_fp_iss_uop.op == FP_EXC) |
						(r_fp_iss_uop.op == FP_COND));
   wire        w_head_is_dv = (fp_uq.op == FP_DIVSQ);
   wire        w_head_is_cond = (fp_uq.op == FP_COND);
   /* (condition 0, f, reads no codes: FMOVEM's, and FNOP) */
   wire        w_head_reads_cc = w_head_is_cond & (fp_uq.srcA[4:0] != 5'd0);
   wire        w_head_is_mv = (fp_uq.op == FP_MOV) | (fp_uq.op == FP_EXC) | w_head_is_cond;
   /* the head writes the FPSR's condition codes */
   wire        w_head_sets_cc = (fp_uq.op == FP_DIVSQ) | ((fp_uq.op == FP_PIPE) & (fp_uq.imm[6:0] < 7'd60));

   /* The FPSR's condition codes {N, Z, I, NAN} ahead of retirement, for fcond.
    *
    * THIS RELIES ON THE FP QUEUE ISSUING IN ORDER (t_pop_fp_uq takes only the
    * head).  There is one copy, not a renamed one.  When fcond is the head, every
    * older FP op has issued and no younger one has, so the codes it wants are
    * those of the last op issued that sets them.  Completion is not in order (a
    * divide finishes after younger pipeline ops), hence:
    *	- fcond waits until no such op is in flight (r_fpcc_n == 0);
    *	- only the last one issued (r_fpcc_rob) writes r_fpcc.
    * Were FP to issue out of order, the codes would have to be renamed, as NZVC
    * is (r_icc_prf).
    *
    * A restart (ds_done) reloads it from the retired FPSR: the core has drained,
    * so nothing older is still to write it. */
   logic [3:0] r_fpcc, n_fpcc;
   logic       w_fpcc_csrw;			/* a csrw of the FPSR, and its codes */
   logic [3:0] w_fpcc_csr, w_fpcc_ret;		/* the retired FPSR's (both below) */
   logic [`LG_ROB_ENTRIES:0] r_fpcc_n, n_fpcc_n;
   logic [`LG_ROB_ENTRIES-1:0] r_fpcc_rob, n_fpcc_rob;
   wire        w_fpcc_issue = t_pop_fp_uq & w_head_sets_cc;
   wire        w_fpcc_done = w_fp_done.valid & w_fp_done.sets_fpsr;
   always_comb
     begin
	n_fpcc = r_fpcc;
	n_fpcc_n = r_fpcc_n;
	n_fpcc_rob = r_fpcc_rob;
	if(w_fpcc_issue)
	  begin
	     n_fpcc_rob = fp_uq.rob_ptr;
	  end
	if(w_fpcc_issue & !w_fpcc_done)
	  begin
	     n_fpcc_n = r_fpcc_n + 'd1;
	  end
	else if(!w_fpcc_issue & w_fpcc_done)
	  begin
	     n_fpcc_n = r_fpcc_n - 'd1;
	  end
	if(w_fpcc_done & (w_fp_done.rob_ptr == r_fpcc_rob))
	  begin
	     n_fpcc = w_fpu_cc;
	  end
	if(w_fpcc_csrw)
	  begin
	     n_fpcc = w_fpcc_csr;
	  end
	if(ds_done)
	  begin
	     n_fpcc = w_fpcc_ret;
	     n_fpcc_n = 'd0;
	  end
     end // always_comb
   always_ff@(posedge clk)
     begin
	/* (through reset too: the FPSR's reset value) */
	r_fpcc <= reset ? w_fpcc_ret : n_fpcc;
	r_fpcc_n <= reset ? 'd0 : n_fpcc_n;
	r_fpcc_rob <= reset ? 'd0 : n_fpcc_rob;
     end // always_ff@ (posedge clk)
   /* the conditions 0-15 (uisa.yaml fp_conds); 16-31 repeat them, signaling */
   wire        w_fpcc_n = r_fpcc[3];
   wire        w_fpcc_z = r_fpcc[2];
   wire        w_fpcc_nan = r_fpcc[0];
   logic       t_fcond;
   always_comb
     begin
	t_fcond = 1'b0;
	case(r_fp_iss_uop.srcA[3:0])
	  4'd0: t_fcond = 1'b0;
	  4'd1: t_fcond = w_fpcc_z;
	  4'd2: t_fcond = !(w_fpcc_nan | w_fpcc_z | w_fpcc_n);
	  4'd3: t_fcond = w_fpcc_z | !(w_fpcc_nan | w_fpcc_n);
	  4'd4: t_fcond = w_fpcc_n & !(w_fpcc_nan | w_fpcc_z);
	  4'd5: t_fcond = w_fpcc_z | (w_fpcc_n & !w_fpcc_nan);
	  4'd6: t_fcond = !(w_fpcc_nan | w_fpcc_z);
	  4'd7: t_fcond = !w_fpcc_nan;
	  4'd8: t_fcond = w_fpcc_nan;
	  4'd9: t_fcond = w_fpcc_nan | w_fpcc_z;
	  4'd10: t_fcond = w_fpcc_nan | !(w_fpcc_n | w_fpcc_z);
	  4'd11: t_fcond = w_fpcc_nan | w_fpcc_z | !w_fpcc_n;
	  4'd12: t_fcond = w_fpcc_nan | (w_fpcc_n & !w_fpcc_z);
	  4'd13: t_fcond = w_fpcc_nan | w_fpcc_z | w_fpcc_n;
	  4'd14: t_fcond = !w_fpcc_z;
	  default: t_fcond = 1'b1;
	endcase // case (r_fp_iss_uop.srcA[3:0])
     end // always_comb

   fp_op_t t_fp_iss;
   always_comb
     begin
	t_fp_iss.valid = r_fp_iss_valid;
	t_fp_iss.wr = r_fp_iss_uop.fp_dst_valid;
	t_fp_iss.dst = r_fp_iss_uop.dst[`LG_FP_PRF_ENTRIES-1:0];
	t_fp_iss.rob_ptr = r_fp_iss_uop.rob_ptr;
	t_fp_iss.post = (r_fp_iss_uop.op == FP_EXC);
	/* the conversions for a store (fcvt.l.x and up) */
	t_fp_iss.sets_fflags = (r_fp_iss_uop.op == FP_PIPE) & (w_fp_fn >= 7'd60);
	t_fp_iss.wr_u = (r_fp_iss_uop.op == FP_COND);
	t_fp_iss.u = t_fcond;
	t_fp_iss.u_dst = r_fp_iss_uop.u_dst;
	/* (an odd displacement: the branch is an address error, and this changes
	 * nothing the guest sees) */
	t_fp_iss.used = t_fp_iss.wr_u & !r_fp_iss_uop.imm[0];
	t_fp_iss.bsun = t_fp_iss.used & r_fp_iss_uop.srcA[4] & w_fpcc_nan;
	t_fp_iss.sets_fpsr = !t_fp_iss.post & !t_fp_iss.sets_fflags & (r_fp_iss_uop.op != FP_MOV) & !t_fp_iss.wr_u;
     end // always_comb

   /* the pipeline's results and the divider's request for its third stage */
   wire [3:0]  w_fpu_cc;
   wire [5:0]  w_fpu_exc;
   wire        w_dv_ready, w_dv_done;
   wire        w_dv_ack = w_dv_done & !r_fp_wb_bitvec[FP_DV_DIST];
   wire        w_dv_as_is, w_dv_sign;
   wire signed [17:0] w_dv_exp;
   wire [67:0] w_dv_sig;
   wire [1:0]  w_dv_kind, w_dv_prec, w_dv_range, w_dv_rm;
   wire [5:0]  w_dv_exc;

   always_ff@(posedge clk)
     begin
	/* NOT flushed on t_flash_clear: an FP op already popped must run to
	 * completion so it clears its r_rob_inflight bit -- otherwise
	 * EXCEPTION_DRAIN (which waits for r_rob_inflight==0 with flash_clear held
	 * high the whole drain) deadlocks. */
	r_fp1 <= t_fp_iss;
	r_fp1.valid <= !reset & r_fp_iss_valid & !w_iss_is_dv & !w_iss_is_mv;
	r_fpmv <= t_fp_iss;
	r_fpmv.valid <= !reset & w_iss_is_mv;
	r_fpmv_y <= w_fp_srcA;
	if(w_iss_is_dv)
	  begin
	     r_fpdv <= t_fp_iss;
	  end
	r_fp2 <= reset ? '0 : r_fp1;
	r_fp3 <= reset ? '0 : w_dv_ack ? r_fpdv : r_fp2;
	r_fp4 <= reset ? '0 : r_fp3;
	r_fp5 <= reset ? '0 : r_fp4;
     end // always_ff@ (posedge clk)

   fpu80 fpu(.clk(clk),
	     .fn(w_fp_fn),
	     .a(w_fp_srcA),
	     .b(w_fp_srcB),
	     .rm(w_fpcr_rm),
	     .prec(w_fpcr_prec),
	     .dv_valid(w_dv_ack),
	     .dv_as_is(w_dv_as_is),
	     .dv_sign(w_dv_sign),
	     .dv_exp(w_dv_exp),
	     .dv_sig(w_dv_sig),
	     .dv_kind(w_dv_kind),
	     .dv_exc(w_dv_exc),
	     .dv_prec(w_dv_prec),
	     .dv_range(w_dv_range),
	     .dv_rm(w_dv_rm),
	     .y(w_fpu_y),
	     .cc(w_fpu_cc),
	     .exc(w_fpu_exc)
	     );

   fpu80_div fdiv(.clk(clk),
		  .reset(reset),
		  /* ds_done: the faulting instruction has retired, so an op still
		   * here is dead */
		  .flush(ds_done),
		  .start(w_iss_is_dv),
		  .fn(w_fp_fn),
		  .a(w_fp_srcA),
		  .b(w_fp_srcB),
		  .rm(w_fpcr_rm),
		  .prec(w_fpcr_prec),
		  .ack(w_dv_ack),
		  .ready(w_dv_ready),
		  .done(w_dv_done),
		  .dv_as_is(w_dv_as_is),
		  .dv_sign(w_dv_sign),
		  .dv_exp(w_dv_exp),
		  .dv_sig(w_dv_sig),
		  .dv_kind(w_dv_kind),
		  .dv_exc(w_dv_exc),
		  .dv_prec(w_dv_prec),
		  .dv_range(w_dv_range),
		  .dv_rm(w_dv_rm)
		  );

   // ---- FP UQ pointers / full-empty / push-pop bookkeeping ----
   always_comb
     begin
	n_fp_uq_head_ptr = r_fp_uq_head_ptr;
	n_fp_uq_tail_ptr = r_fp_uq_tail_ptr;
	n_fp_uq_next_tail_ptr = r_fp_uq_next_tail_ptr;
	t_fp_uq_empty = (r_fp_uq_head_ptr == r_fp_uq_tail_ptr);
	t_fp_uq_full = (r_fp_uq_head_ptr != r_fp_uq_tail_ptr) &&
		       (r_fp_uq_head_ptr[`LG_FP_UQ_ENTRIES-1:0] == r_fp_uq_tail_ptr[`LG_FP_UQ_ENTRIES-1:0]);
	t_fp_uq_next_full = (r_fp_uq_head_ptr != r_fp_uq_next_tail_ptr) &&
			    (r_fp_uq_head_ptr[`LG_FP_UQ_ENTRIES-1:0] == r_fp_uq_next_tail_ptr[`LG_FP_UQ_ENTRIES-1:0]);
	fp_uq = r_fp_uq[r_fp_uq_head_ptr[`LG_FP_UQ_ENTRIES-1:0]];

	t_push_two_fp = uq_push && uq_push_two && uq_uop.is_fp && uq_uop_two.is_fp;
	t_push_one_fp = ((uq_push && uq_uop.is_fp) || (uq_push_two && uq_uop_two.is_fp)) && !t_push_two_fp;

	if(t_push_two_fp)
	  begin
	     n_fp_uq_tail_ptr = r_fp_uq_tail_ptr + 'd2;
	     n_fp_uq_next_tail_ptr = r_fp_uq_next_tail_ptr + 'd2;
	  end
	else if((uq_push_two && uq_uop_two.is_fp) || (uq_push && uq_uop.is_fp))
	  begin
	     n_fp_uq_tail_ptr = r_fp_uq_tail_ptr + 'd1;
	     n_fp_uq_next_tail_ptr = r_fp_uq_next_tail_ptr + 'd1;
	  end
	if(t_pop_fp_uq)
	  n_fp_uq_head_ptr = r_fp_uq_head_ptr + 'd1;
     end

   always_ff@(posedge clk)
     begin
	if(reset || t_flash_clear)
	  begin
	     r_fp_uq_head_ptr <= 'd0;
	     r_fp_uq_tail_ptr <= 'd0;
	     r_fp_uq_next_tail_ptr <= 'd1;
	  end
	else
	  begin
	     r_fp_uq_head_ptr <= n_fp_uq_head_ptr;
	     r_fp_uq_tail_ptr <= n_fp_uq_tail_ptr;
	     r_fp_uq_next_tail_ptr <= n_fp_uq_next_tail_ptr;
	  end
     end
   always_ff@(posedge clk)
     begin
	if(t_push_two_fp)
	  begin
	     r_fp_uq[r_fp_uq_tail_ptr[`LG_FP_UQ_ENTRIES-1:0]] <= uq_uop;
	     r_fp_uq[r_fp_uq_next_tail_ptr[`LG_FP_UQ_ENTRIES-1:0]] <= uq_uop_two;
	  end
	else if(t_push_one_fp)
	  r_fp_uq[r_fp_uq_tail_ptr[`LG_FP_UQ_ENTRIES-1:0]] <= uq_uop.is_fp ? uq_uop : uq_uop_two;
     end

   // ---- in-order issue: wake on source inflight bits, pop when ready ----
   /* (r_fpcc above, fcond's condition codes, relies on this order) */
   wire w_fp_srcA_rdy = fp_uq.fp_srcA_valid ? !r_fp_prf_inflight[fp_uq.srcA[`LG_FP_PRF_ENTRIES-1:0]] : 1'b1;
   wire w_fp_srcB_rdy = fp_uq.fp_srcB_valid ? !r_fp_prf_inflight[fp_uq.srcB[`LG_FP_PRF_ENTRIES-1:0]] : 1'b1;
   always_comb
     begin
	t_pop_fp_uq = !t_fp_uq_empty && !t_flash_clear && w_fp_srcA_rdy && w_fp_srcB_rdy &&
		      !(w_head_reads_cc & (r_fpcc_n != 'd0)) &&
		      (w_head_is_dv ? (w_dv_ready & !w_iss_is_dv) :
		       w_head_is_mv ? !r_fp_wb_bitvec[2] : !r_fp_wb_bitvec[`FPU_LAT+1]);
     end

   /* the writeback slots move down each cycle; what is reserved now, at a
    * distance from now, is one nearer in the next */
   always_comb
     begin
	n_fp_wb_bitvec = {1'b0, r_fp_wb_bitvec[FP_WB_BITS-1:1]};
	if(t_pop_fp_uq & !w_head_is_dv)
	  begin
	     if(w_head_is_mv)
	       begin
		  n_fp_wb_bitvec[1] = 1'b1;
	       end
	     else
	       begin
		  n_fp_wb_bitvec[`FPU_LAT] = 1'b1;
	       end
	  end
	if(w_dv_ack)
	  begin
	     n_fp_wb_bitvec[FP_DV_DIST-1] = 1'b1;
	  end
     end // always_comb
   always_ff@(posedge clk)
     begin
	/* (not flushed either) */
	r_fp_wb_bitvec <= reset ? 'd0 : n_fp_wb_bitvec;
	r_fp_iss_valid <= !reset & t_pop_fp_uq;
	r_fp_iss_uop <= fp_uq;
     end // always_ff@ (posedge clk)
`ifdef VERILATOR
   always_ff@(negedge clk)
     begin
	if(!reset & ((r_fpmv.valid & r_fp5.valid) | (w_dv_ack & r_fp2.valid) | (w_iss_is_dv & !w_dv_ready)))
	  begin
	     $display("[FPWB] cyc=%0d collision: move %b pipe %b, divider ack %b stage %b, start %b", r_cycle,
		      r_fpmv.valid, r_fp5.valid, w_dv_ack, r_fp2.valid, w_iss_is_dv);
	     $stop;
	  end
     end // always_ff@ (negedge clk)
`endif

`ifdef VERILATOR
   /* fcond's reliance on in-order issue: when one issues, no op that sets the
    * condition codes may be in flight, counted here from the pipeline itself */
   always_ff@(negedge clk)
     begin
	if(!reset & r_fp_iss_valid & (r_fp_iss_uop.op == FP_COND) & (r_fp_iss_uop.srcA[4:0] != 5'd0) &
	   ((r_fp1.valid & r_fp1.sets_fpsr) | (r_fp2.valid & r_fp2.sets_fpsr) | (r_fp3.valid & r_fp3.sets_fpsr) |
	    (r_fp4.valid & r_fp4.sets_fpsr) | (r_fp5.valid & r_fp5.sets_fpsr) | !w_dv_ready | w_dv_done))
	  begin
	     $display("[FPCC] cyc=%0d fcond issued with the condition codes in flight", r_cycle);
	     $stop;
	  end
     end // always_ff@ (negedge clk)
`endif

   // ---- FP completion -> ROB port 2 ----
   always_ff@(posedge clk)
     begin
	if(reset)
	  complete_valid_2 <= 1'b0;
	else
	  /* NOT gated by !ds_done: an in-flight FP op must COMPLETE during
	   * EXCEPTION_DRAIN (see r_fp1) */
	  complete_valid_2 <= w_fp_done.valid;
     end
   always_ff@(posedge clk)
     begin
	complete_bundle_2.rob_ptr <= w_fp_done.rob_ptr;
	complete_bundle_2.complete <= 1'b1;
	complete_bundle_2.faulted <= 1'b0;
	complete_bundle_2.restart_pc <= 'd0;
	complete_bundle_2.is_ii <= 1'b0;
	complete_bundle_2.take_br <= 1'b0;
	complete_bundle_2.br_go <= 1'b0;
	complete_bundle_2.overflow <= 1'b0;
	complete_bundle_2.trap <= 1'b0;
	complete_bundle_2.fp_flags.post <= w_fp_done.post;
	complete_bundle_2.fp_flags.sets_fpsr <= w_fp_done.sets_fpsr;
	complete_bundle_2.fp_flags.sets_fflags <= w_fp_done.sets_fflags;
	complete_bundle_2.fp_flags.used <= w_fp_done.used;
	complete_bundle_2.fp_flags.bsun <= w_fp_done.bsun;
	complete_bundle_2.fp_flags.cc <= w_fpu_cc;
	complete_bundle_2.fp_flags.exc <= w_fpu_exc;
	complete_bundle_2.data <= 'd0;   /* (an FP result stays in its register file) */
	complete_bundle_2.fwd_sel <= 2'b00;   /* FP/convert port: no int srcA mux */
	complete_bundle_2.fwd_selB <= 2'b00;
	complete_bundle_2.srcB_val <= 32'd0;
	complete_bundle_2.hi_nzA <= 1'b0;
	complete_bundle_2.hi_nzB <= 1'b0;
     end

   always_comb
     begin

     end // always_comb

   

   
`ifdef VERILATOR
   logic t_blocked_by_store;
   always_comb
     begin
	t_blocked_by_store = t_mem_uq_empty ? 1'b0 : !t_pop_mem_uq  & is_store(mem_uq.op) & 
			     !r_prf_inflight[mem_uq.srcA] &
			     !mem_q_full;
     end
   always_ff@(negedge clk)
     begin
	report_exec(t_uq_empty ? 32'd0 : 32'd1,
		    t_pop_uq ? 32'd1 : 32'd0,
		    t_mem_uq_empty ? 32'd0 : 32'd1,
		    t_pop_mem_uq ? 32'd1 : 32'd0,
		    32'd1,
		    32'd0,
		    t_uq_full ? 32'd1 : 32'd0,
		    t_mem_uq_full ? 32'd1 : 32'd0,
		    32'd0,
		    t_blocked_by_store ? 32'd1 : 32'd0,
		    {{(32-N_INT_SCHED_ENTRIES){1'b0}}, t_alu_entry_rdy}
		    );
     end
`endif //  `ifdef VERILATOR

   /* operand 2: rs2, or the sign-extended immediate in {jmp_imm[15:0], imm} */
   assign w_s_op2 = int_uop.srcB_valid ? t_srcB[31:0] : {r_int_jmp_imm[15:0], int_uop.imm};

   /* ---- uisa (the U_* ops, uop.vh / decode_uisa.sv) ---- */
   wire [31:0] w_u_imm = {r_int_jmp_imm[15:0], int_uop.imm};
   wire [31:0] w_u_alu;
   uisa_alu ualu(.op(int_uop.uisa_op),
		 .a(t_srcA[31:0]),
		 .b(w_s_op2),
		 .imm(w_u_imm),
		 .pc(r_int_pc[31:0]),
		 .y(w_u_alu));

   /* U_GOP: a guest op from the generated semantics (uisa_gop_pkg, spec/uisa.yaml),
    * then its form's writeback: merge keeps the old rd's upper bits (the old rd
    * is rs1, tied), zero-fill clears them, the rest write the whole result.  Or
    * a base flag op (gform 0): rdccr, wrccr, sel.<c>, s.<c>.  The flag inputs
    * are the renamed versions (w_s_icc, w_s_x); one the op does not read is
    * whatever version it names, which its results do not depend on. */
   uisa_gop_pkg::uisa_gop_out_t t_gop;
   logic [31:0] t_gop_mask, t_gop_rd;
   logic [3:0]  t_gop_nzvc;
   logic        t_gop_x, t_gop_cond;
   always_comb
     begin
	t_gop = uisa_gop_pkg::uisa_gop_alu(int_uop.gfn, int_uop.gsz, t_srcA[31:0], w_s_op2,
					   w_s_x, w_s_icc[3], w_s_icc[2], w_s_icc[1], w_s_icc[0]);
	t_gop_mask = (int_uop.gsz == 2'd0) ? 32'h000000ff : (int_uop.gsz == 2'd1) ? 32'h0000ffff : 32'hffffffff;
	t_gop_cond = uisa_gop_pkg::uisa_guest_cond(int_uop.cond, w_s_icc[3], w_s_icc[2], w_s_icc[1], w_s_icc[0]);
	t_gop_nzvc = {t_gop.N, t_gop.Z, t_gop.V, t_gop.C};
	t_gop_x = t_gop.X;
	case(int_uop.gform)
	  3'd1: t_gop_rd = (t_srcA[31:0] & ~t_gop_mask) | (t_gop.r & t_gop_mask);   /* merge */
	  3'd2: t_gop_rd = t_gop.r & t_gop_mask;                                    /* zero-fill */
	  default: t_gop_rd = t_gop.r;
	endcase
	if(int_uop.gform == 3'd0)
	  begin
	     /* the base flag ops (ccr layout X N Z V C, bits 4..0) */
	     case(int_uop.uisa_op)
	       uisa_pkg::UISA_RDCCR: t_gop_rd = {27'd0, w_s_x, w_s_icc};
	       uisa_pkg::UISA_WRCCR:
		 begin
		    t_gop_rd = 32'd0;
		    t_gop_nzvc = t_srcA[3:0];
		    t_gop_x = t_srcA[4];
		 end
	       default:
		 begin
		    /* sel.<c> rd = cond ? rs1 : rs2, s.<c> rd = cond ? all ones : 0 */
		    t_gop_rd = int_uop.srcA_valid ? (t_gop_cond ? t_srcA[31:0] : t_srcB[31:0]) :
			       {32{t_gop_cond}};
		 end
	     endcase // case (int_uop.uisa_op)
	  end
     end // always_comb

   /* b.<cond> (decode cond: eq ne lt ge ltu geu) on rs1, rs2 */
   function automatic logic u_br_taken(input logic [3:0] c, input logic [31:0] a, input logic [31:0] b);
      begin
	 case(c)
	   4'd0: u_br_taken = (a == b);
	   4'd1: u_br_taken = (a != b);
	   4'd2: u_br_taken = ($signed(a) < $signed(b));
	   4'd3: u_br_taken = ($signed(a) >= $signed(b));
	   4'd4: u_br_taken = (a < b);
	   4'd5: u_br_taken = (a >= b);
	   default: u_br_taken = 1'b0;
	 endcase // case (c)
      end
   endfunction // u_br_taken

   /* bx: next pc = pc + 4 + (field << 2), the field rs1 >> off, wid bits wide
    * (descriptor in imm: off [4:0], wid [9:5], 0 means 32) */
   wire [31:0] w_bx_mask = (w_u_imm[9:5] == 5'd0) ? 32'hffffffff : ~(32'hffffffff << w_u_imm[9:5]);
   wire [31:0] w_bx_target = r_int_pc[31:0] + 32'd4 + (((t_srcA[31:0] >> w_u_imm[4:0]) & w_bx_mask) << 2);
   wire [31:0] w_u_br_target = r_int_pc[31:0] + w_u_imm;
   /* gdb.<c> (68k DBcc), the one conditional branch with a register result:
    * unless the condition holds, Dn.W - 1, and taken if the old Dn.W is not 0 */
   wire        w_u_db = (int_uop.br_type == BT_COND) & int_uop.dst_valid;
   wire        w_db_stop = int_uop.flags_src_valid & t_gop_cond;
   wire [15:0] w_db_dec = w_db_stop ? 16'd0 : 16'hffff;
   wire [15:0] w_db_cnt = t_srcA[15:0] + w_db_dec;

   /* The CSRs.  Every op that writes them is serializing (csrw/csrs/csrc): it
    * is allocated into an empty ROB and so executes non-speculatively, alone;
    * they are updated when it executes.  csrr is not serializing, but a CSR
    * writer older than it has already executed (it serialized) and a younger one
    * waits for it.  (The millicode return stack is renamed registers now:
    * decode_uisa.sv.) */
   logic [31:0] r_csr[255:0];
   wire 	w_u_exec = r_start_int & !ds_done;
   wire [7:0] 	w_csr_idx = int_uop.imm[7:0];
   wire [31:0] 	w_csr_old = r_csr[w_csr_idx];
   wire [31:0] 	w_csr_new = ((int_uop.uisa_op == uisa_pkg::UISA_CSRW) ? t_srcA[31:0] :
			     (int_uop.uisa_op == uisa_pkg::UISA_CSRS) ? (w_csr_old | t_srcA[31:0]) :
			     (w_csr_old & ~t_srcA[31:0])) & uisa_csr_wmask(w_csr_idx);
   wire 	w_csr_wr = w_u_exec & (int_uop.op == U_CSR) & ((int_uop.uisa_op == uisa_pkg::UISA_CSRW) |
								  (int_uop.uisa_op == uisa_pkg::UISA_CSRS) |
								  (int_uop.uisa_op == uisa_pkg::UISA_CSRC));
   /* The FPSR (CSR 0x21) and fflags (0x23, laid out as the FPSR's exception
    * byte) after a retired FP op.  An instruction replaces the condition codes and
    * the exception byte and ORs the accrued exceptions, as the 68881 does; fexc
    * posts fflags, and keeps the condition codes.
    *	exceptions: BSUN 15, SNAN 14, OPERR 13, OVFL 12, UNFL 11, DZ 10, INEX2 9,
    *	INEX1 8; accrued: IOP 7, OVFL 6, UNFL 5, DZ 4, INEX 3 */
   function automatic logic [31:0] fpsr_after(input logic [31:0] fpsr, input logic [31:0] fflags,
					      input logic valid, input fp_flags_t f);
      logic [7:0] x;
      logic [4:0] a;
      begin
	 x = f.post ? fflags[15:8] : {1'b0, f.exc, 1'b0};
	 a = {x[7] | x[6] | x[5], x[4], x[3] & x[1], x[2], x[4] | x[1] | x[0]};
	 fpsr_after = (valid & f.bsun) ? {fpsr[31:16], 1'b1, fpsr[14:8], 1'b1, fpsr[6:0]} :
		      !(valid & (f.post | f.sets_fpsr)) ? fpsr :
		      {fpsr[31:28], (f.post ? fpsr[27:24] : f.cc), fpsr[23:16], x, fpsr[7:3] | a, fpsr[2:0]};
      end
   endfunction // fpsr_after
   function automatic logic [31:0] fflags_after(input logic [31:0] fflags, input logic valid, input fp_flags_t f);
      begin
	 fflags_after = (valid & f.sets_fflags) ? {17'd0, f.exc, 9'd0} : fflags;
      end
   endfunction // fflags_after
   logic      r_fpret0_v, r_fpret1_v;
   fp_flags_t r_fpret0, r_fpret1;
   /* one that is a whole 68k instruction's effect also sets FPIAR and fpused */
   wire	      w_fpret0_insn = fp_ret_valid & (fp_ret_flags.post | fp_ret_flags.sets_fpsr);
   wire	      w_fpret1_insn = fp_ret_two_valid & (fp_ret_two_flags.post | fp_ret_two_flags.sets_fpsr);
   logic      r_fpret_insn, r_fpret_used;	/* (fcond sets fpused only) */
   logic [31:0] r_fpret_iar;
   always_ff@(posedge clk)
     begin
	r_fpret0_v <= !reset & fp_ret_valid;
	r_fpret1_v <= !reset & fp_ret_two_valid;
	r_fpret0 <= fp_ret_flags;
	r_fpret1 <= fp_ret_two_flags;
	r_fpret_insn <= !reset & (w_fpret0_insn | w_fpret1_insn);
	r_fpret_used <= !reset & (w_fpret0_insn | w_fpret1_insn | (fp_ret_valid & fp_ret_flags.used) |
				  (fp_ret_two_valid & fp_ret_two_flags.used));
	r_fpret_iar <= w_fpret1_insn ? fp_ret_two_pc : fp_ret_pc;
     end // always_ff@ (posedge clk)
   wire        w_fpret_any = r_fpret0_v | r_fpret1_v;
   wire [31:0] w_fpsr_0 = fpsr_after(r_csr[8'h21], r_csr[8'h23], r_fpret0_v, r_fpret0);
   wire [31:0] w_fflags_0 = fflags_after(r_csr[8'h23], r_fpret0_v, r_fpret0);
   wire [31:0] w_fpsr_new = fpsr_after(w_fpsr_0, w_fflags_0, r_fpret1_v, r_fpret1);
   wire [31:0] w_fflags_new = fflags_after(w_fflags_0, r_fpret1_v, r_fpret1);
   assign w_fpcc_csrw = w_csr_wr & (w_csr_idx == 8'h21);
   assign w_fpcc_csr = w_csr_new[27:24];
   assign w_fpcc_ret = w_fpsr_new[27:24];

   generate
      for(genvar i = 0; i < 256; i = i + 1)
	begin : csr_file
	   /* W2c: only the CSRs that exist are registers (uisa_csr.vh
	    * UISA_CSR_IMPL, as rv64core builds only its own); the rest read 0 */
	   if(!UISA_CSR_IMPL[i])
	     begin : none
		assign r_csr[i] = 32'd0;
	     end
	   else
	   always_ff@(posedge clk)
	     begin
		if(reset)
		  begin
`ifdef VERILATOR
		     /* sim: the testbench's reset values (top.cc --cacr), which the
		      * checker ISS starts with too */
		     r_csr[i] <= uisa_csr_preload(i);
`else
		     r_csr[i] <= 32'd0;
`endif
		  end
		else if(w_csr_wr && (w_csr_idx == 8'(i)))
		  begin
		     r_csr[i] <= w_csr_new;
		  end
		else if(w_fpret_any && ((i == 'h21) || (i == 'h23)))
		  begin
		     /* the FP ops that retired.  A csrw (serializing) never
		      * retires beside one */
		     r_csr[i] <= (i == 'h21) ? w_fpsr_new : w_fflags_new;
		  end
		else if(r_fpret_insn && (i == 'h22))
		  begin
		     /* FPIAR, from an op that set the FPSR */
		     r_csr[i] <= r_fpret_iar;
		  end
		else if(r_fpret_used && (i == 'h24))
		  begin
		     r_csr[i] <= 32'd1;
		  end
		else if(g_fault_wr.valid && ((i == 'h41) || (i == 'h48)))
		  begin
		     /* W5: fault_addr, fault_ea (q800sim: FA = EA = the VA) */
		     r_csr[i] <= g_fault_wr.addr;
		  end
		else if(g_fault_wr.valid && (i == 'h42))
		  begin
		     r_csr[i] <= {16'd0, g_fault_wr.ssw};
		  end
		else if(g_fault_wr.valid && (i == 'h43))
		  begin
		     r_csr[i] <= g_fault_wr.pc;
		  end
		else if(g_fault_wr.valid && (i >= 'h49) && (i <= 'h50))
		  begin
		     r_csr[i] <= 32'd0;
		  end
	     end
	end // block: csr_file
   endgenerate
`ifdef VERILATOR
   /* the checker's view of the CSRs (top.cc rtl_csr_wr; --m68k compares the
    * inactive stack pointer and the VBR) */
   import "DPI-C" function void rtl_csr_wr(input int idx, input int v);
   always_ff@(posedge clk)
     begin
	if(!reset && w_csr_wr)
	  begin
	     rtl_csr_wr(32'(w_csr_idx), int'(w_csr_new));
	  end
     end
   /* ... and of the FPSR, FPIAR and fpused after each retirement slot of this cycle, ahead of
    * the register (r_fpret*) */
   import "DPI-C" function void rtl_fpsr_ret(input int v0, input int v1, input int insn0, input int insn1, input int pc0, input int pc1);
   wire [31:0] w_chk_fpsr0 = fpsr_after(w_fpsr_new, w_fflags_new, fp_ret_valid, fp_ret_flags);
   wire [31:0] w_chk_fflags0 = fflags_after(w_fflags_new, fp_ret_valid, fp_ret_flags);
   wire [31:0] w_chk_fpsr1 = fpsr_after(w_chk_fpsr0, w_chk_fflags0, fp_ret_two_valid, fp_ret_two_flags);
   always_ff@(posedge clk)
     begin
	if(!reset && (fp_ret_valid | fp_ret_two_valid))
	  begin
	     rtl_fpsr_ret(int'(w_chk_fpsr0), int'(w_chk_fpsr1), {30'd0, fp_ret_valid & fp_ret_flags.used, w_fpret0_insn},
			  {30'd0, fp_ret_two_valid & fp_ret_two_flags.used, w_fpret1_insn},
			  int'(fp_ret_pc), int'(fp_ret_two_pc));
	  end
     end // always_ff@ (posedge clk)
`endif

   assign rsto = r_csr[8'h25][0];

   /* W2: the guest MMU CSRs for the walker and the ATCs (none yet: W3, W4),
    * and the ATC flush: a tlbflush (uisa_uop.sv: a U_CSR that writes no CSR)
    * or a write of TC, ITT0/1, DTT0/1, URP or SRP (CSRs 0x04-0x08, 0x0a,
    * 0x0b; not MMUSR) -- whatever the value, as q800sim ops.cc movec flushes
    * its ATC.  The flush is registered: it is seen the cycle the written CSR
    * holds its new value.  Both kinds serialize, so nothing younger is in
    * flight when it lands. */
   assign g_mmu_regs.tc = r_csr[8'h04];
   assign g_mmu_regs.itt0 = r_csr[8'h05];
   assign g_mmu_regs.itt1 = r_csr[8'h06];
   assign g_mmu_regs.dtt0 = r_csr[8'h07];
   assign g_mmu_regs.dtt1 = r_csr[8'h08];
   assign g_mmu_regs.urp = r_csr[8'h0a];
   assign g_mmu_regs.srp = r_csr[8'h0b];
   assign w_fpcr_rm = r_csr[8'h20][5:4];
   assign w_fpcr_prec = r_csr[8'h20][7:6];
   wire 	w_tlbflush = w_u_exec & (int_uop.op == U_CSR) & (int_uop.uisa_op == uisa_pkg::UISA_TLBFLUSH);
   wire 	w_mmu_csr_wr = w_csr_wr & (((w_csr_idx >= 8'h04) & (w_csr_idx <= 8'h08)) |
					   (w_csr_idx == 8'h0a) | (w_csr_idx == 8'h0b));
   atc_flush_t r_atc_flush;
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_atc_flush <= '0;
	  end
	else
	  begin
	     r_atc_flush.valid <= w_tlbflush | w_mmu_csr_wr;
	     r_atc_flush.how <= w_tlbflush ? int_uop.imm[2:0] : 3'd0;
	     r_atc_flush.fc <= r_csr[8'h02][2:0];
	     r_atc_flush.va <= t_srcA[31:0];
	  end
     end
   assign atc_flush = r_atc_flush;
`ifdef VERILATOR
   import "DPI-C" function void rtl_atc_flush(input int how, input int va);
   always_ff@(posedge clk)
     begin
	if(!reset && r_atc_flush.valid)
	  begin
	     rtl_atc_flush(32'(r_atc_flush.how), int'(r_atc_flush.va));
	  end
     end
`endif

   /* a TTR match (cpu.cc tt_match; the 68040's TTR; w_g_* below) */
   function automatic logic tt_match(input logic [31:0] tt, input logic [7:0] va_hi, input logic sup);
      begin
	 tt_match = tt[15] &
		    (((va_hi ^ tt[31:24]) & ~tt[23:16]) == 8'd0) &
		    ((tt[14:13] == 2'd0) ? !sup :
		     (tt[14:13] == 2'd1) ? sup : 1'b1);
      end
   endfunction // tt_match

   /* ---- uisa probes (U_PROBE: probe.r / probe.w, all um forms and spaces) ----
    * In the ALU, from the TTRs as a guest access's translation (w_g_* below),
    * with no L1D access.  The function code is the uisa model's fc_space(sp,
    * write): .gd and .h (the model's default) S ? 5 : 1, .gp S ? 6 : 2, .ga DFC
    * (probes use DFC, spec spaces).  rd = the 68040 MMUSR as q800sim cpu.cc
    * mmu_translate computes it: a TTR match (TT0 first) is
    *   (va & 0xfffff000) | T (1) | R (0) | (tt & 0x4) W | (tt & 0x60) CM
    *   | (tt & 0x300) U1 U0
    * (the TTR's CM, bits 6:5, copied unchanged); no match with TC.E
    * clear is 0 (untranslated); no match with TC.E set needs the table walker
    * (W3: in the l1d, mmu040.sv), which the ALU cannot use: core.sv sends every
    * probe to the LSU while TC.E is set (w_mp_*, below), so w_pr_walk, a stop
    * (UISA_TT_GWALK), is only a safety net.  ok is spec
    * probe_ok: with TC.E clear an MMUSR of 0 (no TTR) succeeds, else T or R and
    * not B, not W for probe.w (cond[0]), not S for a user function code. */
   wire [31:0] w_pr_va = t_srcA[31:0] + w_u_imm;
   wire [2:0]  w_pr_fc = (int_uop.usp == 2'd3) ? r_csr[8'h02][2:0] :
		         (int_uop.usp == 2'd2) ? {gsr_s, 2'b10} : {gsr_s, 2'b01};
   wire        w_pr_sup = w_pr_fc[2];
   wire        w_pr_prog = (w_pr_fc[1:0] == 2'b10);
   wire [31:0] w_pr_tt0 = w_pr_prog ? r_csr[8'h05] : r_csr[8'h07];
   wire [31:0] w_pr_tt1 = w_pr_prog ? r_csr[8'h06] : r_csr[8'h08];
   wire        w_pr_hit0 = tt_match(w_pr_tt0, w_pr_va[31:24], w_pr_sup);
   wire        w_pr_hit1 = tt_match(w_pr_tt1, w_pr_va[31:24], w_pr_sup);
   wire [31:0] w_pr_tt = w_pr_hit0 ? w_pr_tt0 : w_pr_tt1;
   wire        w_pr_hit = w_pr_hit0 | w_pr_hit1;
   wire        w_pr_tce = r_csr[8'h04][15];
   wire        w_pr_walk = !w_pr_hit & w_pr_tce;
   wire [31:0] w_pr_mmusr = w_pr_hit ? {w_pr_va[31:12], 2'b00, w_pr_tt[9:8], 1'b0, w_pr_tt[6:5], 2'b00, w_pr_tt[2], 2'b11} :
			    32'd0;
   wire        w_pr_ok = (!w_pr_tce & (w_pr_mmusr == 32'd0)) |
			 ((w_pr_mmusr[1:0] != 2'b00) & !w_pr_mmusr[11] & !(int_uop.cond[0] & w_pr_mmusr[2]) &
			  !(!w_pr_sup & w_pr_mmusr[7]));

`ifdef VERILATOR
   /* how often the fetch target of a call (the BTB's) and of a ret (the l1i
    * return stack's) was right, per execution (wrong-path ones included); a
    * wrong one is an ordinary mispredict (l1i.sv [BTB] counts the retired) */
   logic [63:0] r_call_n, r_call_ok, r_ret_n, r_ret_ok;
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_call_n <= 'd0;
	     r_call_ok <= 'd0;
	     r_ret_n <= 'd0;
	     r_ret_ok <= 'd0;
	  end
	else if(w_u_exec & (int_uop.op == U_BR) & (int_uop.br_type == BT_CALL))
	  begin
	     r_call_n <= r_call_n + 'd1;
	     r_call_ok <= r_call_ok + {63'd0, r_int_ptgt[31:0] == w_u_br_target};
	  end
	else if(w_u_exec & (int_uop.op == U_BR) & (int_uop.br_type == BT_RET))
	  begin
	     r_ret_n <= r_ret_n + 'd1;
	     r_ret_ok <= r_ret_ok + {63'd0, r_int_ptgt[31:0] == (t_srcA[31:0] & ~32'd3)};
	  end
     end // always_ff@ (posedge clk)
   final
     begin
	$display("[BTB] fetch target right for call %0d of %0d, ret %0d of %0d", r_call_ok, r_call_n, r_ret_ok, r_ret_n);
     end
`endif

   
   always_comb
     begin
	t_npc = r_int_npc;
	t_pc = t_npc;  /* default restart = the fall-through */
	t_result = zero_extend32(32'd0);
	t_unimp_op = 1'b0;
	t_fault = 1'b0;
	t_wr_int_prf = 1'b0;
	t_take_br = 1'b0;
	t_br_go = 1'b0;
	t_odd_tgt = 1'b0;
	t_mispred_br = 1'b0;
	t_alu_valid = 1'b0;
	t_start_mul = 1'b0;
	t_signed_div = 1'b0;
	t_start_div = 1'b0;	
	t_overflow = 1'b0;
	t_trap = 1'b0;
	t_icc_out = 4'd0;
	t_wr_flags = 1'b0;
	t_wr_x = 1'b0;
	t_x_out = 1'b0;
	t_wr_u = 1'b0;
	t_u_out = 1'b0;
	
	case(int_uop.op)
	  II:
	    begin
	       t_unimp_op = 1'b1;
	       t_alu_valid = 1'b1;
	    end
	  XFLUSH, XPG_WBINV, XPG_INV:
	    begin
	       /* injected ARM flush: nothing to compute (the core holds the page) */
	       t_alu_valid = 1'b1;
	    end
	  S_FLUSH:
	    begin
	       /* the EA, for the retire-time L1I line invalidate (core.sv) */
	       t_result = `M_WIDTH'(t_srcA[31:0] + w_s_op2);
	       t_alu_valid = 1'b1;
	    end
	  /* ---- uisa ---- */
	  U_ALU:
	    begin
	       t_result = `M_WIDTH'(w_u_alu);
	       t_wr_int_prf = int_uop.dst_valid;
	       t_alu_valid = 1'b1;
	    end
	  U_BR:
	    begin
	       /* jal / jalr link pc + 4 (call is a jal, ret a jalr: decode_uisa.sv);
		* a mispredict is a next pc other than the fetch's (pred_target: the
		* BTB's / return stack's target, or pc + 4) */
	       t_br_go = 1'b1;
	       case(int_uop.uisa_op)
		 uisa_pkg::UISA_JAL: t_pc = `M_WIDTH'(w_u_br_target);
		 uisa_pkg::UISA_JALR: t_pc = `M_WIDTH'((t_srcA[31:0] + w_u_imm) & ~32'd3);
		 /* gjr: the 68k front end's indirect jump (uisa_uop GUEST_JR) */
		 uisa_pkg::UISA_GJR: t_pc = `M_WIDTH'(t_srcA[31:0] + w_u_imm);
		 uisa_pkg::UISA_BX: t_pc = `M_WIDTH'(w_bx_target);
		 /* b.u / b.nu (cond 6 / 7): on the millicode predicate u */
		 default:
		   begin
		      t_br_go = w_u_db ? (!w_db_stop & (t_srcA[15:0] != 16'd0)) :
				int_uop.u_src_valid ? (w_s_u ^ int_uop.cond[0]) :
				int_uop.flags_src_valid ? t_gop_cond :   /* bcc.<c>: a guest condition */
				u_br_taken(int_uop.cond, t_srcA[31:0], t_srcB[31:0]);
		      t_pc = t_br_go ? `M_WIDTH'(w_u_br_target) : t_npc;
		   end
	       endcase // case (int_uop.uisa_op)
	       /* a 68k jump to an odd pc is an address error, a conditional one
		* not taken too (the 68040): the assist of core.sv w_m68k_aerr,
		* with the target in restart_pc */
	       /* (bra / bsr are a jal here; millicode's own targets are words) */
	       t_odd_tgt = (int_uop.uisa_op == uisa_pkg::UISA_GJR) ? t_pc[0] :
			   ((int_uop.uisa_op == uisa_pkg::UISA_JALR) | (int_uop.uisa_op == uisa_pkg::UISA_BX)) ? 1'b0 :
			   w_u_br_target[0];
	       if(t_odd_tgt & (int_uop.uisa_op != uisa_pkg::UISA_GJR))
		 begin
		    t_pc = `M_WIDTH'(w_u_br_target);
		 end
	       t_trap = t_odd_tgt;
	       t_fault = t_odd_tgt;
	       t_take_br = (t_pc != t_npc);
	       t_mispred_br = (t_pc != r_int_ptgt);
	       t_result = t_odd_tgt ? `M_WIDTH'(`UISA_TT_GADDR) :
			  w_u_db ? `M_WIDTH'({t_srcA[31:16], w_db_cnt}) : t_npc;
	       t_wr_int_prf = int_uop.dst_valid;
	       t_alu_valid = 1'b1;
	    end
	  U_CSR:
	    begin
	       t_result = `M_WIDTH'(w_csr_old);
	       t_wr_int_prf = int_uop.dst_valid;
	       t_alu_valid = 1'b1;
	    end
	  U_GIDX:
	    begin
	       /* the guest register index, for the core's replay (core.sv r_gidx):
		* the serializing restart refetches this instruction.  Only the guest
		* registers, indices 0-17, are reachable: 18-31 is a millicode fault
		* (UISA_TT_GREG, uisa_iss.hh STOP_GREG) */
	       t_trap = (t_srcA[4:0] > 5'd17);
	       t_fault = t_trap;
	       t_result = t_trap ? `M_WIDTH'(`UISA_TT_GREG) : `M_WIDTH'({27'd0, t_srcA[4:0]});
	       t_pc = r_int_pc;
	       t_alu_valid = 1'b1;
	    end
	  U_GOP:
	    begin
	       t_result = `M_WIDTH'(t_gop_rd);
	       t_wr_int_prf = int_uop.dst_valid;
	       t_wr_flags = int_uop.flags_dst_valid;
	       t_icc_out = t_gop_nzvc;
	       t_wr_x = int_uop.x_dst_valid;
	       t_x_out = t_gop_x;
	       /* a trap (no ALU family has one today: the divides' is below) stops
		* the run here with its code, as the ISS's (uisa_iss.hh STOP_GTRAP) */
	       t_trap = (t_gop.T != 32'd0);
	       t_fault = t_trap;
	       if(t_trap)
		 begin
		    t_result = `M_WIDTH'(`UISA_TT_GTRAP);
		 end
	       t_alu_valid = 1'b1;
	    end
	  U_PROBE:
	    begin
	       /* probe.r / probe.w (w_pr_*): rd = the MMUSR, never an access.  A
		* TC.E walk (never here since W3: core.sv) is a stop
		* (UISA_TT_GWALK); rd and u are still written so no reader waits */
	       t_result = `M_WIDTH'(w_pr_mmusr);
	       t_wr_int_prf = int_uop.dst_valid;
	       t_wr_u = int_uop.u_dst_valid;
	       t_u_out = (int_uop.u_src_valid ? w_s_u : 1'b1) & w_pr_ok;   /* .ua: u && ok; .us: ok */
	       t_trap = w_pr_walk;
	       t_fault = w_pr_walk;
	       if(w_pr_walk)
		 begin
		    t_result = `M_WIDTH'(`UISA_TT_GWALK);
		 end
	       t_alu_valid = 1'b1;
	    end
	  U_MUL:
	    begin
	       t_start_mul = r_start_int&!ds_done;
	    end
	  U_DIV:
	    begin
	       /* a zero divisor completes here: the quotient is all ones, the
		* remainder the dividend (no trap) */
	       t_signed_div = (int_uop.uisa_op == uisa_pkg::UISA_DIV) | (int_uop.uisa_op == uisa_pkg::UISA_REM) |
			      w_gdiv_s;
	       if(w_gdiv && (w_div_b == 32'd0))
		 begin
		    /* a guest divide by zero: the zero-divide trap (vector 5) stops
		     * the run (UISA_TT_GTRAP), the instruction not executed.  Its
		     * flags are still written, so no reader waits on them. */
		    t_trap = 1'b1;
		    t_fault = 1'b1;
		    t_result = `M_WIDTH'(`UISA_TT_GTRAP);
		    t_wr_flags = int_uop.flags_dst_valid;
		    t_icc_out = w_s_icc;
		    t_alu_valid = 1'b1;
		 end
	       else if(w_s_op2 == 32'd0)
		 begin
		    t_result = ((int_uop.uisa_op == uisa_pkg::UISA_DIV) | (int_uop.uisa_op == uisa_pkg::UISA_DIVU)) ?
			       `M_WIDTH'(32'hffffffff) : t_srcA;
		    t_wr_int_prf = int_uop.dst_valid;
		    t_alu_valid = 1'b1;
		 end
	       else
		 begin
		    t_start_div = r_start_int & !ds_done;
		 end
	    end
	  default:
	    begin
	       /* not implemented: illegal_instruction (tt 0x02) */
	       t_unimp_op = 1'b1;
	       t_result = `M_WIDTH'(8'h02);
	       t_alu_valid = 1'b1;
	    end
	endcase // case (int_uop.op)

	
     end // always_comb


   /* base + scaled index + displacement: a 3:2 row in front of the add
    * (uop.vh idx) */
`ifdef ENABLE_INT_SRCC
   wire [`M_WIDTH-1:0] w_mem_off = mem_uq.st_const ? {{(`M_WIDTH-16){mem_uq.binc[15]}}, mem_uq.binc} :
				   {mem_uq.jmp_imm[15:0],mem_uq.imm};
   wire [`M_WIDTH-1:0] w_ix_ext = {mem_uq.idx_l ? t_mem_srcC[31:16] : {16{t_mem_srcC[15]}}, t_mem_srcC[15:0]};
   wire [`M_WIDTH-1:0] w_ix = !mem_uq.idx ? {`M_WIDTH{1'b0}} :
			      (mem_uq.idx_sh == 2'd0) ? w_ix_ext :
			      (mem_uq.idx_sh == 2'd1) ? {w_ix_ext[30:0], 1'b0} :
			      (mem_uq.idx_sh == 2'd2) ? {w_ix_ext[29:0], 2'd0} : {w_ix_ext[28:0], 3'd0};
   wire [`M_WIDTH-1:0] w_agu_s = t_mem_srcA ^ w_ix ^ w_mem_off;
   wire [`M_WIDTH-1:0] w_agu_c = {(t_mem_srcA[30:0] & w_ix[30:0]) | (t_mem_srcA[30:0] & w_mem_off[30:0]) |
				  (w_ix[30:0] & w_mem_off[30:0]), 1'b0};
   wire [`M_WIDTH-1:0] w_agu = w_agu_s + w_agu_c;
`else
   /* the displacement: the full 32-bit immediate {jmp_imm, imm} (a uisa
    * encoding's is a sign-extended 12 bits; a 68k flow's from the front end,
    * fe.sv, can be any 32-bit value: abs.L, d16 + k, ...) */
   wire [`M_WIDTH-1:0] w_mem_off = {mem_uq.jmp_imm[15:0],mem_uq.imm};
   wire [`M_WIDTH-1:0] w_agu = t_mem_srcA + w_mem_off;
`endif
   /* S7: the folded base update, beside the AGU (above) */
`ifdef ENABLE_FOLD
   wire w_agu_bwb = r_mem_ready & !r_mem_uq_commit & mem_uq.bdst_valid;
   assign w_bwb_valid = w_agu_bwb | w_mul_bdst_val;
`ifdef VERILATOR
   always_ff@(negedge clk)
     begin
	if(!reset && w_agu_bwb && w_mul_bdst_val)
	  begin
	     $display("exec: a base update and a multiply's high word both on port 2, cycle %0d", r_cycle);
	     $stop;
	  end
     end
`endif
`else
   /* (no folding: the front end never sets bdst, and the PRF's port 2 is
    * never written -- one write port per bank, machine.vh) */
   assign w_bwb_valid = 1'b0;
`endif
   assign w_bwb_dst = w_mul_bdst_val ? w_mul_bdst : mem_uq.bdst;
   assign w_bwb_data = w_mul_bdst_val ? t_mul_result[63:32] : t_mem_srcA + {{(`M_WIDTH-16){mem_uq.binc[15]}}, mem_uq.binc};
   assign bwb_rob_valid = w_bwb_valid;
   assign bwb_rob = w_mul_bdst_val ? t_rob_ptr_out : mem_uq.rob_ptr;
   assign bwb_rob_data = w_bwb_data;

`ifdef ENABLE_ALU1
   /* ---- S8: ALU1's execute stage (machine.vh ENABLE_ALU1) ----
    * Picked in cycle T-1 (t_picked1_uop: the PRF read, rf4r2w rd5 / rd6, and
    * the forward captures below), executed in T (r_start_alu1, alu1_uop),
    * written in T: the register on port 2 (w_p2_*, with its wakeup and
    * bypass), NZVC on its own icc port (w_a1_*), the ROB at T+1
    * (complete_bundle_3).  Its dependents pick in T and run in T+1, as ALU0's. */
   wire [`M_WIDTH-1:0] w_a1_rdA, w_a1_rdB;
   logic 	       r_fwd1_srcA, r_fwd1_srcB;
   logic [`M_WIDTH-1:0] r_fwd1_srcA_data, r_fwd1_srcB_data;
   /* the forward flags captured at the pick, with their data (as ALU0's
    * r_fwd_*: the ALU0 result, then the load, then port 2) */
   always_ff@(posedge clk)
     begin
	r_fwd1_srcA <= (t_iwb && (t_iwb_dst != 'd0) && (t_picked1_uop.srcA == t_iwb_dst)) ||
		       (w_mem_rsp_int_valid && (t_picked1_uop.srcA == mem_rsp_dst_ptr)) ||
		       (w_p2_valid && (t_picked1_uop.srcA == w_p2_dst));
	r_fwd1_srcB <= (t_iwb && (t_iwb_dst != 'd0) && (t_picked1_uop.srcB == t_iwb_dst)) ||
		       (w_mem_rsp_int_valid && (t_picked1_uop.srcB == mem_rsp_dst_ptr)) ||
		       (w_p2_valid && (t_picked1_uop.srcB == w_p2_dst));
	if(t_iwb && (t_iwb_dst != 'd0) && (t_picked1_uop.srcA == t_iwb_dst))
	  r_fwd1_srcA_data <= t_iwb_data;
	else if(w_mem_rsp_int_valid && (t_picked1_uop.srcA == mem_rsp_dst_ptr))
	  r_fwd1_srcA_data <= w_mem_rsp_int_data;
	else if(w_p2_valid && (t_picked1_uop.srcA == w_p2_dst))
	  r_fwd1_srcA_data <= w_p2_data;
	if(t_iwb && (t_iwb_dst != 'd0) && (t_picked1_uop.srcB == t_iwb_dst))
	  r_fwd1_srcB_data <= t_iwb_data;
	else if(w_mem_rsp_int_valid && (t_picked1_uop.srcB == mem_rsp_dst_ptr))
	  r_fwd1_srcB_data <= w_mem_rsp_int_data;
	else if(w_p2_valid && (t_picked1_uop.srcB == w_p2_dst))
	  r_fwd1_srcB_data <= w_p2_data;
     end
   wire [`M_WIDTH-1:0] t_a1_srcA = r_fwd1_srcA ? r_fwd1_srcA_data : w_a1_rdA;
   wire [`M_WIDTH-1:0] t_a1_srcB = r_fwd1_srcB ? r_fwd1_srcB_data : w_a1_rdB;
   wire [31:0] w_a1_imm = {alu1_uop.jmp_imm[15:0], alu1_uop.imm};
   wire [31:0] w_a1_op2 = alu1_uop.srcB_valid ? t_a1_srcB[31:0] : w_a1_imm;
   uisa_gop_pkg::uisa_gop_out_t t_a1_gop;
   logic [31:0] t_a1_gmask, t_a1_result;
   always_comb
     begin
	t_a1_gop = alu1_g(alu1_uop.gfn, alu1_uop.gsz, t_a1_srcA[31:0], w_a1_op2);
	t_a1_gmask = (alu1_uop.gsz == 2'd0) ? 32'h000000ff : (alu1_uop.gsz == 2'd1) ? 32'h0000ffff : 32'hffffffff;
	if(alu1_uop.op == U_GOP)
	  begin
	     /* the form's writeback, as ALU0's t_gop_rd */
	     case(alu1_uop.gform)
	       3'd1: t_a1_result = (t_a1_srcA[31:0] & ~t_a1_gmask) | (t_a1_gop.r & t_a1_gmask);
	       3'd2: t_a1_result = t_a1_gop.r & t_a1_gmask;
	       default: t_a1_result = t_a1_gop.r;
	     endcase
	  end
	else
	  begin
	     t_a1_result = alu1_u(alu1_uop.uisa_op, t_a1_srcA[31:0], w_a1_op2, w_a1_imm);
	  end
     end
   wire w_alu1_wr = r_start_alu1 & alu1_uop.dst_valid & (alu1_uop.dst != 'd0);
   assign w_a1_flags = r_start_alu1 & (alu1_uop.op == U_GOP) & alu1_uop.flags_dst_valid;
   assign w_a1_icc_dst = alu1_uop.icc_dst;
   assign w_a1_icc = {t_a1_gop.N, t_a1_gop.Z, t_a1_gop.V, t_a1_gop.C};
   /* port 2: the base update, or ALU1 (never both: w_bwb_next) */
   assign w_p2_valid = w_bwb_valid | w_alu1_wr;
   assign w_p2_dst = w_bwb_valid ? w_bwb_dst : alu1_uop.dst;
   assign w_p2_data = w_bwb_valid ? w_bwb_data : `M_WIDTH'(t_a1_result);

   always_ff@(posedge clk)
     begin
	complete_valid_3 <= reset ? 1'b0 : r_start_alu1;
	complete_bundle_3.rob_ptr <= alu1_uop.rob_ptr;
	complete_bundle_3.complete <= 1'b1;
	complete_bundle_3.faulted <= 1'b0;
	complete_bundle_3.restart_pc <= alu1_uop.npc;
	complete_bundle_3.is_ii <= 1'b0;
	complete_bundle_3.take_br <= 1'b0;
	complete_bundle_3.br_go <= 1'b0;
	complete_bundle_3.overflow <= 1'b0;
	complete_bundle_3.trap <= 1'b0;
	complete_bundle_3.data <= `MEM_WIDTH'(t_a1_result);
	complete_bundle_3.fwd_sel <= {r_fwd1_srcA, 1'b0};
	complete_bundle_3.fwd_selB <= {r_fwd1_srcB, 1'b0};
	complete_bundle_3.srcB_val <= t_a1_srcB[31:0];
	complete_bundle_3.hi_nzA <= 1'b0;
	complete_bundle_3.hi_nzB <= 1'b0;
     end
`else
   assign w_p2_valid = w_bwb_valid;
   assign w_p2_dst = w_bwb_dst;
   assign w_p2_data = w_bwb_data;
   assign w_a1_flags = 1'b0;
   assign w_a1_icc_dst = 'd0;
   assign w_a1_icc = 4'd0;
`endif


   /* fget's FP source is the registered FP read r_fp_rd_srcB (aligned with mem_uq).
    * fget (FP src -> address/mem-pop) gates the address pop on its FP source; FP stores
    * read the FP PRF through the store-data queue instead, so they don't gate here. */


   always_comb
     begin
	/* uq -> scheduler whenever a slot is free (rv64core) */
	t_pop_mem_uq = (!t_mem_uq_empty) && ((&(r_mem_sched_valid | ~MEM_SCHED_USABLE)) == 1'b0) && !t_flash_clear;

     end


   /* ---------------- LSU ----------------
    * Entry classes (by op at allocation):
    *   simple load (r_mem_sched_ld): held from issue until its data returns; a
    *     block parks it (code in r_mem_sched_blk) until its wake condition.
    *   plain store (r_mem_sched_st): address pass at issue (translate + fault +
    *     ROB ack; PA/mask land in the l1d store buffer), data captured separately
    *     when its source is ready, held until it retires, then committed oldest
    *     store first and freed when the l1d has written it.
    *   strict (everything else: the GPR<->FPR moves): issues only when every
    *     older entry is gone and leaves at issue.
    * Ordering: an entry may issue only when no older entry is "pending" (a strict
    * op, or a store whose address pass has not issued), so every older store has
    * its PA in the store buffer before a load reaches the l1d, and a load never
    * passes a strict op.  Among eligible entries the oldest issues (ALU select). */
   generate
      for(genvar i = 0; i < N_MEM_SCHED_ENTRIES; i=i+1)
	begin : mem_rdy
	   always_comb
	     begin
		t_mem_entry_rdy[i] = r_mem_sched_valid[i] && !r_mem_sched_issued[i] && (r_mem_sched_blk[i] == BLK_NONE) &&
				     (!r_mem_sched_mg[i] || r_mem_sched_sd_ok[i]) &&
				     !(mem_q_next_full||mem_q_full) && !t_flash_clear &&
				     (r_mem_sched_uops[i].srcA_valid ?
				      (!r_prf_inflight[r_mem_sched_uops[i].srcA] |
				       (t_iwb && (t_iwb_dst != 'd0) && (r_mem_sched_uops[i].srcA == t_iwb_dst)) |
				       (w_p2_valid && (r_mem_sched_uops[i].srcA == w_p2_dst)) |
				       (w_mem_rsp_int_valid && (r_mem_sched_uops[i].srcA == mem_rsp_dst_ptr))) : 1'b1) &&
`ifdef ENABLE_INT_SRCC
				     /* an indexed access: the index (srcC) too */
				     (r_mem_sched_uops[i].srcC_valid ?
				      (!r_prf_inflight[r_mem_sched_uops[i].srcC] |
				       (t_iwb && (t_iwb_dst != 'd0) && (r_mem_sched_uops[i].srcC == t_iwb_dst)) |
				       (w_p2_valid && (r_mem_sched_uops[i].srcC == w_p2_dst)) |
				       (w_mem_rsp_int_valid && (r_mem_sched_uops[i].srcC == mem_rsp_dst_ptr))) : 1'b1) &&
`endif
				     ((r_mem_sched_uops[i].fp_srcB_valid && !r_mem_sched_uops[i].is_store) ?
				      !r_fp_prf_inflight[r_mem_sched_uops[i].srcB[`LG_FP_PRF_ENTRIES-1:0]] : 1'b1) &&
				     /* ld.c / st.c: u's version is written (no wakeup bypass:
				      * t_mem_kill reads r_u_prf at issue) */
				     (r_mem_sched_uops[i].u_src_valid ? !r_u_inflight[r_mem_sched_uops[i].u_src] : 1'b1);
		t_mem_elig[i] = t_mem_entry_rdy[i] & !(w_mul_bnext & r_mem_sched_uops[i].bdst_valid) &
				(r_mem_sched_mv[i] ? 1'b1 :
				 (t_mem_strict[i] | r_mem_sched_old1[i]) ? ((|r_mem_sched_matrix[i]) == 1'b0) :
				 ((|(r_mem_sched_matrix[i] & t_mem_pending)) == 1'b0));
		/* retired store, no older store still to commit, data in the l1d: commit
		 * it (commits stay in program order through the exec mem_q and the MQ,
		 * so they pipeline back to back) */
		t_mem_cmt_rdy[i] = t_mem_st_live[i] && r_mem_sched_ret[i] && r_mem_sched_sd_ok[i] && !r_mem_sched_cmt[i] &&
				   ((|(r_mem_sched_matrix[i] & t_mem_st_live & ~r_mem_sched_cmt)) == 1'b0) &&
				   !(mem_q_next_full||mem_q_full);
		/* store data source ready (read through the store-data PRF port) */
		t_mem_sd_rdy[i] = (t_mem_st_live[i] || (r_mem_sched_valid[i] && r_mem_sched_mg[i])) &&
				  !r_mem_sched_sd_sel[i] && !t_flash_clear &&
				  (r_mem_sched_uops[i].srcB_valid ? !r_prf_inflight[r_mem_sched_uops[i].srcB] : 1'b1) &&
				  /* cas: the compare value, read the cycle after the swap value through the same port */
				  (r_mem_sched_uops[i].srcD_valid ? !r_prf_inflight[r_mem_sched_uops[i].srcD] : 1'b1);
		t_mem_st_retire[i] = t_mem_st_live[i] && r_mem_sched_issued[i] && !r_mem_sched_ret[i] &&
				     ((retired_rob_ptr_valid && (r_mem_sched_uops[i].rob_ptr == retired_rob_ptr)) ||
				      (retired_rob_ptr_two_valid && (r_mem_sched_uops[i].rob_ptr == retired_rob_ptr_two)));
		/* LSU-owned blocks release when the stores they wait on have drained (or,
		 * for BLK_SB_DATA, have their data); the wait mask drops freed slots */
		t_blk_release[i] = ((r_mem_sched_blk[i] == BLK_UNCACHEABLE) &&
				    head_of_rob_ptr_valid && ((head_of_rob_ptr == r_mem_sched_uops[i].rob_ptr) |
							      (rob_one_insn & (!ser_order | (ser_first_ptr == r_mem_sched_uops[i].rob_ptr))))) ||
				   ((r_mem_sched_blk[i] == BLK_SB_CONFLICT) && ((r_mem_sched_blk_st[i] & ~t_mem_free_entry) == 'd0)) ||
				   ((r_mem_sched_blk[i] == BLK_TLB) && !mem_tlb_busy) ||
				   ((r_mem_sched_blk[i] == BLK_SB_DATA) &&
				    ((r_mem_sched_blk_st[i] & ~t_mem_free_entry & ~r_mem_sched_sd_ok) == 'd0));
	     end // always_comb
	   assign w_mem_sched_oldest_ready[i] = t_mem_elig[i] & (~(|(t_mem_elig & r_mem_sched_matrix[i])));
	end // block: mem_rdy
   endgenerate

   find_lowest_set_bit#(`LG_MEM_SCHED_ENTRIES) ffs_mem_sched_alloc( .in(~r_mem_sched_valid & MEM_SCHED_USABLE),
								   .y(t_mem_sched_alloc_ptr));
   find_lowest_set_bit#(`LG_MEM_SCHED_ENTRIES) ffs_mem_sched_select( .in(w_mem_sched_oldest_ready),
								    .y(t_mem_sched_pick_ptr));
   find_lowest_set_bit#(`LG_MEM_SCHED_ENTRIES) ffs_mem_sched_cmt( .in(t_mem_cmt_rdy),
								      .y(t_mem_cmt_ptr));
   find_lowest_set_bit#(`LG_MEM_SCHED_ENTRIES) ffs_mem_sched_sd( .in(t_mem_sd_rdy),
								     .y(t_mem_sd_ptr));

   assign lsu_st_pending = |(r_mem_sched_valid & r_mem_sched_st);

   /* restart color (rv64core's r_restart_counter, 1 bit) */
   always_ff@(posedge clk)
     begin
	r_restart_color <= reset ? 1'b0 : (restart_complete ? !r_restart_color : r_restart_color);
     end
   assign restart_color = r_restart_color;

   /* colors still on their way to the l1d: the AGU stage and the request FIFO
    * (commits are never dead, so their color does not matter) */
   always_comb
     begin
	logic [`LG_MQ_ENTRIES:0] t_cnt, t_p;
	mem_color_pending = 2'd0;
	if(r_mem_ready && !r_mem_uq_commit)
	  begin
	     mem_color_pending[r_mem_uq_color] = 1'b1;
	  end
	t_cnt = r_mq_tail_ptr - r_mq_head_ptr;
	for(integer i = 0; i < N_MQ_ENTRIES; i = i + 1)
	  begin
	     t_p = r_mq_head_ptr + i[`LG_MQ_ENTRIES:0];
	     if((i < t_cnt) && !r_mem_q[t_p[`LG_MQ_ENTRIES-1:0]].commit)
	       begin
		  mem_color_pending[r_mem_q[t_p[`LG_MQ_ENTRIES-1:0]].restart_id] = 1'b1;
	       end
	  end
     end // always_comb

   /* entry classes (registered state only) */
   always_comb
     begin
	t_mem_strict = r_mem_sched_valid & ~r_mem_sched_ld & ~r_mem_sched_st & ~r_mem_sched_mv;
	t_mem_st_live = r_mem_sched_valid & r_mem_sched_st;
	/* an atomic (old1) holds back everything younger until it is answered */
	t_mem_pending = t_mem_strict | (r_mem_sched_valid & r_mem_sched_old1) | (t_mem_st_live & ~r_mem_sched_issued);
     end // always_comb

   always_comb
     begin
	/* one issue per cycle into the mem pipe: loads/address passes first (a
	 * commit is off the critical path; when the LSU fills with retired stores
	 * nothing else is ready, so commits cannot starve) */
	t_mem_issue_addr = |w_mem_sched_oldest_ready;
	t_mem_issue_cmt = (|t_mem_cmt_rdy) & !t_mem_issue_addr;
	t_mem_issue = t_mem_issue_cmt | t_mem_issue_addr;
	t_mem_sched_select_ptr = t_mem_issue_cmt ? t_mem_cmt_ptr : t_mem_sched_pick_ptr;
	t_picked_mem_uop = r_mem_sched_uops[t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0]];
	/* mov16's passes: the read pass (S_MOV16) at the source line, the write
	 * pass (S_MOV16W) at the destination line -- srcA + the displacement on
	 * the mem operand's side, srcD with none on the other (mov16: source
	 * srcA + imm, destination srcD; mov16r the other way) */
	if((t_picked_mem_uop.op == S_MOV16) | (t_picked_mem_uop.op == S_MOV16R))
	  begin
	     if(r_mem_sched_m16w[t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] == (t_picked_mem_uop.op == S_MOV16))
	       begin
		  t_picked_mem_uop.srcA = t_picked_mem_uop.srcD;
		  t_picked_mem_uop.imm = 16'd0;
		  t_picked_mem_uop.jmp_imm = '0;
	       end
	     t_picked_mem_uop.is_store = r_mem_sched_m16w[t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0]];
	     t_picked_mem_uop.op = r_mem_sched_m16w[t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] ? S_MOV16W : S_MOV16;
	  end
	/* ld.c / st.c with u false (its version is written: the entry was ready):
	 * no access.  It leaves the LSU here, at issue, and the AGU stage sends the
	 * l1d a MEM_MOV of 0 instead of the access (r_mem_uq_kill): rd = 0 for a
	 * load, only the ROB completion for a store -- never a translation, a
	 * fault, a store-buffer entry or a bus access.  A st.c's data was captured
	 * before it issued (mg below), so its ROB entry is data-complete too. */
	t_mem_kill = t_mem_issue_addr & t_picked_mem_uop.u_src_valid & !r_u_prf[t_picked_mem_uop.u_src] &
		     (t_picked_mem_uop.op != U_PROBE);
	/* store / merge-load data capture: the store-data PRF read port (port 3) */
	t_sd_go = (|t_mem_sd_rdy) & !r_sd_std_ph2 & !w_stf_hold;
	t_sd_src = r_sd_std_ph2 ? r_mem_sched_uops[r_sd_idx].srcD :
		   r_mem_sched_uops[t_mem_sd_ptr[`LG_MEM_SCHED_ENTRIES-1:0]].srcB;
	t_mem_alloc_entry = 'd0;
	t_mem_select_entry = 'd0;
	if(t_pop_mem_uq)
	  begin
	     t_mem_alloc_entry[t_mem_sched_alloc_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] = 1'b1;
	  end
	if(t_mem_issue)
	  begin
	     t_mem_select_entry[t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] = 1'b1;
	  end
	/* freed: a strict op or FP<->GPR move at issue, a simple load at its data
	 * response, a plain store when the l1d has written it */
	t_mem_free_entry = t_mem_select_entry & (t_mem_strict | r_mem_sched_mv) & {N_MEM_SCHED_ENTRIES{t_mem_issue_addr}};
	t_mem_free_entry = t_mem_free_entry | (t_mem_select_entry & {N_MEM_SCHED_ENTRIES{t_mem_kill}});
	if(mem_rsp_valid && mem_rsp_lsu_hold && r_mem_sched_ld[mem_rsp_lsu_idx])
	  begin
	     t_mem_free_entry[mem_rsp_lsu_idx] = 1'b1;
	  end
	if(mem_st_done_valid)
	  begin
	     t_mem_free_entry[mem_st_done_idx] = 1'b1;
	  end
	t_mem_free_entry = t_mem_free_entry & r_mem_sched_valid;
	t_mem_sched_mask_valid = r_mem_sched_valid & (~t_mem_free_entry);
	/* cas (rv64core's AMOs): held like a load (a block replays it), issued only
	 * as the oldest LSU op so every older store has drained and nothing younger
	 * passes it, and performed non-speculatively by the l1d as one
	 * read-modify-write.  Its store data is captured into its store-buffer data
	 * slot before issue. */
	/* mov16 is held and issued as cas is: the oldest LSU op, made at the ROB
	 * head by the l1d (its two passes, MEM_M16R then MEM_M16W) */
	t_mem_uq_atomic = (t_mem_uq.op == S_CASA) | (t_mem_uq.op == S_MOV16) | (t_mem_uq.op == S_MOV16R);
	t_mem_uq_generic_load = (t_mem_uq.op == LW) |
				(t_mem_uq.op == LB) | (t_mem_uq.op == LBU) |
				(t_mem_uq.op == LH) | (t_mem_uq.op == LHU) |
				t_mem_uq_atomic |
				(t_mem_uq.op == U_PROBE);   /* W3: held until its response (w_mp) */
	t_mem_uq_plain_store = is_lsu_store(t_mem_uq.op);
	/* issue only as the oldest op */
	t_mem_uq_old1 = t_mem_uq_atomic;
	/* GPR<->FPR moves only borrow the mem pipe as a cross-register-file path (MEM_MOV,
	 * echoed by the l1d with no cache access): no memory ordering either way */
	t_mem_uq_move = (t_mem_uq.op == FGET) | (t_mem_uq.op == FSET);
     end // always_comb

   /* LSU state next-values */
   always_comb
     begin
	n_mem_sched_valid = r_mem_sched_valid;
	n_mem_sched_ld = r_mem_sched_ld;
	n_mem_sched_st = r_mem_sched_st;
	n_mem_sched_old1 = r_mem_sched_old1;
	n_mem_sched_m16w = r_mem_sched_m16w;
	n_mem_sched_mg = r_mem_sched_mg;
	n_mem_sched_mv = r_mem_sched_mv;
	n_mem_sched_issued = r_mem_sched_issued;
	n_mem_sched_sd_sel = r_mem_sched_sd_sel;
	n_mem_sched_sd_ok = r_mem_sched_sd_ok;
	n_mem_sched_ret = r_mem_sched_ret | t_mem_st_retire;
	n_mem_sched_cmt = r_mem_sched_cmt;
	for(integer i = 0; i < N_MEM_SCHED_ENTRIES; i = i + 1)
	  begin
	     n_mem_sched_blk[i] = t_blk_release[i] ? BLK_NONE : r_mem_sched_blk[i];
	     n_mem_sched_blk_st[i] = r_mem_sched_blk_st[i] & ~t_mem_free_entry;
	     n_mem_sched_matrix[i] = t_mem_alloc_entry[i] ? t_mem_sched_mask_valid :
				     (r_mem_sched_matrix[i] & ~t_mem_free_entry);
	  end
	if(t_pop_mem_uq)
	  begin
	     n_mem_sched_valid[t_mem_sched_alloc_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] = 1'b1;
	     n_mem_sched_ld[t_mem_sched_alloc_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] = t_mem_uq_generic_load;
	     n_mem_sched_st[t_mem_sched_alloc_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] = t_mem_uq_plain_store;
	     n_mem_sched_old1[t_mem_sched_alloc_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] = t_mem_uq_old1;
	     n_mem_sched_m16w[t_mem_sched_alloc_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] = 1'b0;
	     /* st.c (a plain store reading u) captures its data before it issues,
	      * so a false one, which leaves at issue, still completes its data */
	     n_mem_sched_mg[t_mem_sched_alloc_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] = (t_mem_uq.op == S_CASA) |
										    (t_mem_uq_plain_store & t_mem_uq.u_src_valid);
	     n_mem_sched_mv[t_mem_sched_alloc_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] = t_mem_uq_move;
	  end
	if(t_mem_issue_addr)
	  begin
	     n_mem_sched_issued[t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] = 1'b1;
	  end
	if(t_mem_issue_cmt)
	  begin
	     n_mem_sched_cmt[t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] = 1'b1;
	  end
	if(t_sd_go)
	  begin
	     n_mem_sched_sd_sel[t_mem_sd_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] = 1'b1;
	  end
	if(r_sd_go)
	  begin
	     n_mem_sched_sd_ok[r_sd_idx] = 1'b1;
	  end
	if(mem_blk_valid)
	  begin
	     n_mem_sched_issued[mem_rsp_lsu_idx] = 1'b0;
	     n_mem_sched_blk[mem_rsp_lsu_idx] = mem_blk_code;
	     /* LSU-owned: the stores to wait on, minus any drained (or slot reused)
	      * since the l1d compared: the load's age-matrix row (a reused slot is
	      * never older; a 1-bit epoch snapshot aliased after two reuses) */
	     n_mem_sched_blk_st[mem_rsp_lsu_idx] = mem_blk_st & t_mem_st_live & ~t_mem_free_entry &
						   r_mem_sched_matrix[mem_rsp_lsu_idx];
	  end
	if(mem_wake_valid)
	  begin
	     n_mem_sched_blk[mem_rsp_lsu_idx] = BLK_NONE;
	     /* mov16: the l1d answers its read pass with a wakeup (machine.vh
	      * MEM_M16R); the entry issues again, as its write pass */
	     if(((r_mem_sched_uops[mem_rsp_lsu_idx].op == S_MOV16) | (r_mem_sched_uops[mem_rsp_lsu_idx].op == S_MOV16R)) &
		!r_mem_sched_m16w[mem_rsp_lsu_idx])
	       begin
		  n_mem_sched_m16w[mem_rsp_lsu_idx] = 1'b1;
		  n_mem_sched_issued[mem_rsp_lsu_idx] = 1'b0;
	       end
	  end
	for(integer i = 0; i < N_MEM_SCHED_ENTRIES; i = i + 1)
	  begin
	     if(t_mem_free_entry[i])
	       begin
		  n_mem_sched_m16w[i] = 1'b0;
		  n_mem_sched_valid[i] = 1'b0;
		  n_mem_sched_ld[i] = 1'b0;
		  n_mem_sched_st[i] = 1'b0;
		  n_mem_sched_old1[i] = 1'b0;
		  n_mem_sched_mg[i] = 1'b0;
		  n_mem_sched_mv[i] = 1'b0;
		  n_mem_sched_issued[i] = 1'b0;
		  n_mem_sched_sd_sel[i] = 1'b0;
		  n_mem_sched_sd_ok[i] = 1'b0;
		  n_mem_sched_ret[i] = 1'b0;
		  n_mem_sched_cmt[i] = 1'b0;
		  n_mem_sched_blk[i] = BLK_NONE;
		  n_mem_sched_blk_st[i] = 'd0;
	       end
	  end
	/* flush: everything speculative goes; retired stores are committed state and
	 * stay (they keep draining through the flush) */
	t_mem_survive = n_mem_sched_valid & n_mem_sched_st & n_mem_sched_ret;
	if(t_flash_clear)
	  begin
	     n_mem_sched_valid = t_mem_survive;
	     n_mem_sched_ld = 'd0;
	     n_mem_sched_old1 = n_mem_sched_old1 & t_mem_survive;
	     n_mem_sched_m16w = 'd0;
	     n_mem_sched_mg = 'd0;
	     n_mem_sched_st = t_mem_survive;
	     n_mem_sched_issued = n_mem_sched_issued & t_mem_survive;
	     n_mem_sched_sd_sel = n_mem_sched_sd_sel & t_mem_survive;
	     n_mem_sched_sd_ok = n_mem_sched_sd_ok & t_mem_survive;
	     n_mem_sched_ret = n_mem_sched_ret & t_mem_survive;
	     n_mem_sched_cmt = n_mem_sched_cmt & t_mem_survive;
	     for(integer i = 0; i < N_MEM_SCHED_ENTRIES; i = i + 1)
	       begin
		  n_mem_sched_blk[i] = BLK_NONE;
		  n_mem_sched_blk_st[i] = 'd0;
		  n_mem_sched_matrix[i] = n_mem_sched_matrix[i] & t_mem_survive;
	       end
	  end
	/* unusable slots stay invalid: a constant synthesis can see */
	n_mem_sched_valid = n_mem_sched_valid & MEM_SCHED_USABLE;
     end // always_comb

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_mem_sched_valid <= 'd0;
	     r_mem_sched_ld <= 'd0;
	     r_mem_sched_st <= 'd0;
	     r_mem_sched_old1 <= 'd0;
	     r_mem_sched_m16w <= 'd0;
	     r_mem_sched_mg <= 'd0;
	     r_mem_sched_mv <= 'd0;
	     r_mem_sched_issued <= 'd0;
	     r_mem_sched_sd_sel <= 'd0;
	     r_mem_sched_sd_ok <= 'd0;
	     r_mem_sched_ret <= 'd0;
	     r_mem_sched_cmt <= 'd0;
	     for(integer i = 0; i < N_MEM_SCHED_ENTRIES; i = i + 1)
	       begin
		  r_mem_sched_blk[i] <= BLK_NONE;
		  r_mem_sched_blk_st[i] <= 'd0;
		  r_mem_sched_matrix[i] <= 'd0;
	       end
	  end
	else
	  begin
	     r_mem_sched_valid <= n_mem_sched_valid;
	     r_mem_sched_ld <= n_mem_sched_ld;
	     r_mem_sched_st <= n_mem_sched_st;
	     r_mem_sched_old1 <= n_mem_sched_old1;
	     r_mem_sched_m16w <= n_mem_sched_m16w;
	     r_mem_sched_mg <= n_mem_sched_mg;
	     r_mem_sched_mv <= n_mem_sched_mv;
	     r_mem_sched_issued <= n_mem_sched_issued;
	     r_mem_sched_sd_sel <= n_mem_sched_sd_sel;
	     r_mem_sched_sd_ok <= n_mem_sched_sd_ok;
	     r_mem_sched_ret <= n_mem_sched_ret;
	     r_mem_sched_cmt <= n_mem_sched_cmt;
	     for(integer i = 0; i < N_MEM_SCHED_ENTRIES; i = i + 1)
	       begin
		  r_mem_sched_blk[i] <= n_mem_sched_blk[i];
		  r_mem_sched_blk_st[i] <= n_mem_sched_blk_st[i];
		  r_mem_sched_matrix[i] <= n_mem_sched_matrix[i];
	       end
	  end
     end // always_ff@ (posedge clk)

   always_ff@(posedge clk)
     begin
	if(t_pop_mem_uq)
	  begin
	     r_mem_sched_uops[t_mem_sched_alloc_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] <= t_mem_uq;
	  end
     end // always_ff@ (posedge clk)


   /* store data capture: read at t (store-data PRF port), write the l1d store
    * buffer at t+1 -- which is also the ROB's store-data-complete (retire gate) */
   always_ff@(posedge clk)
     begin
	/* a cas is picked at t (the swap value read), reads the compare value at t+1 (r_sd_std_ph2: no new
	 * pick, the r_sd_* fields hold), and writes the store buffer at t+2 */
	if(reset)
	  begin
	     r_sd_go <= 1'b0;
	     r_sd_flags <= 1'b0;
	     r_sd_std_ph2 <= 1'b0;
	  end
	else
	  begin
	     r_sd_go <= (t_sd_go & !r_mem_sched_uops[t_mem_sd_ptr[`LG_MEM_SCHED_ENTRIES-1:0]].srcD_valid) |
			r_sd_std_ph2;
	     r_sd_flags <= t_sd_go & r_mem_sched_uops[t_mem_sd_ptr[`LG_MEM_SCHED_ENTRIES-1:0]].flags_dst_valid;
	     r_sd_std_ph2 <= t_sd_go & r_mem_sched_uops[t_mem_sd_ptr[`LG_MEM_SCHED_ENTRIES-1:0]].srcD_valid;
	  end
	if(r_sd_std_ph2)
	  begin
	     r_sd_hi <= w_mem_srcB[31:0];
	  end
	else
	  begin
	     r_sd_idx <= t_mem_sd_ptr[`LG_MEM_SCHED_ENTRIES-1:0];
	     r_sd_std <= r_mem_sched_uops[t_mem_sd_ptr[`LG_MEM_SCHED_ENTRIES-1:0]].srcD_valid;
	     r_sd_zero <= !r_mem_sched_uops[t_mem_sd_ptr[`LG_MEM_SCHED_ENTRIES-1:0]].srcB_valid;
	     r_sd_rob <= r_mem_sched_uops[t_mem_sd_ptr[`LG_MEM_SCHED_ENTRIES-1:0]].rob_ptr;
	  end
     end // always_ff@ (posedge clk)

   always_comb
     begin
	lsu_sb.live = t_mem_st_live;
	lsu_sb.data_ok = r_mem_sched_sd_ok;
	for(integer j = 0; j < N_MEM_SCHED_ENTRIES; j = j + 1)
	  begin
	     lsu_sb.matrix[j*N_MEM_SCHED_ENTRIES +: N_MEM_SCHED_ENTRIES] = r_mem_sched_matrix[j];
	  end
	lsu_sb.retired_pending = |(t_mem_st_live & r_mem_sched_ret);
	lsu_sb.data_valid = r_sd_go;
	lsu_sb.data_idx = r_sd_idx;
	lsu_sb.data =
		      r_mem_sched_uops[r_sd_idx].st_const ? {32'd0, r_mem_sched_uops[r_sd_idx].jmp_imm[15:0],
							     r_mem_sched_uops[r_sd_idx].imm} :
		      r_sd_zero ? 64'd0 :
		      /* cas: {swap value, compare value} */
		      r_sd_std ? {r_sd_hi, w_mem_srcB[31:0]} :
		      64'(w_mem_srcB);
     end // always_comb

`ifdef LSU_TRACE
   always_ff@(negedge clk)
     begin
	if(mem_blk_valid)
	  begin
	     $display("[LSU] cyc=%0d blk idx=%0d code=%0d rob=%0d st=%b", r_cycle, mem_rsp_lsu_idx, mem_blk_code, mem_rsp_rob_ptr, mem_blk_st);
	  end
	if(mem_wake_valid)
	  begin
	     $display("[LSU] cyc=%0d wake idx=%0d", r_cycle, mem_rsp_lsu_idx);
	  end
	if(t_mem_issue)
	  begin
	     $display("[LSU] cyc=%0d %s idx=%0d rob=%0d pc=%x", r_cycle, t_mem_issue_cmt ? "commit" : "issue",
		      t_mem_sched_select_ptr, t_picked_mem_uop.rob_ptr, t_picked_mem_uop.pc);
	  end
	if(mem_st_done_valid)
	  begin
	     $display("[LSU] cyc=%0d st_done idx=%0d", r_cycle, mem_st_done_idx);
	  end
	if(r_sd_go)
	  begin
	     $display("[LSU] cyc=%0d sdata idx=%0d data=%x", r_cycle, r_sd_idx, lsu_sb.data);
	  end
     end // always_ff@ (negedge clk)
`endif

   //need another queue to hold store data
   
   always_comb
     begin
	/* store-data complete (the ROB's retire gate): an LSU data capture */
	core_store_data_ptr = r_sd_rob;
	core_store_data_ptr_valid = r_sd_go;
     end


   
   
   
   //always_ff@(negedge clk)
     //begin
   //if(r_dq_ready)
   //begin
   //$display("cycle %d : popping dq, rob ptr %d, src ptr %d, pc %x, tag %d", r_cycle, mem_dq.rob_ptr, mem_dq.src_ptr, mem_dq.pc, mem_dq.tag);
   //	  end
	//if(r_mem_ready)
	  //begin
	    // $display("cycle %d, popping aq , rob ptr %d, srcb ptr %d, srcB val %b", r_cycle, mem_uq.rob_ptr, mem_uq.srcB, mem_uq.srcB_valid);
	  //end
   //end

   //always_ff@(posedge clk)
   //begin
   //core_store_data <= t_core_store_data;
   //end
   
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_mem_ready <= 1'b0;
	  end
	else
	  begin
	     r_mem_ready <= t_mem_issue;
	  end
     end // always_ff@ (posedge clk)

   
   //$stop();
   //end

   wire [`M_WIDTH-1:0] w_agu_la;
   wire		       w_cached, w_mapped;
   wire [1:0]	       w_seg;
   
   /* a hidden-space access goes out at its VA (PA = VA in the l1d), cached and
    * mapped (copyback); a guest access takes its CM / PA from exec's TTR match
    * or the l1d's D-ATC */
   assign w_agu_la = w_agu;
   assign w_cached = 1'b1;
   assign w_mapped = 1'b1;
   assign w_seg = 2'd0;
   assign w_bad_seg_perms = 1'b0;

   wire w_bad_seg_perms;

   /* ---- uisa guest-space translation (the 68040 MMU, before the table walker) ----
    * A guest access (mem_uq.usp: 1 gd, 2 gp, 3 ga) is translated here, at address
    * generation, with the CSRs (r_csr) and the committed guest S bit (gsr_s).  Both
    * are written only by serializing ops (csrw/csrs/csrc write at execute, alone in
    * the ROB; a gsr write serializes, decode_uisa.sv), so every access in flight
    * sees the values of its own program point.
    * The function code (q800sim cpu.cc mmu_translate, the uisa model's fc_space):
    * gd = S ? 5 : 1, gp = S ? 6 : 2, ga = SFC for a load, DFC for a store or cas.
    * Supervisor is FC bit 2; a program FC (FC[1:0] == 2) checks ITT0/ITT1, any other
    * DTT0/DTT1.  A TTR matches (cpu.cc tt_match; the 68040's TTR) when its E (bit 15)
    * is set, VA[31:24] equals its base (31:24) in the bits its mask (23:16) leaves 0,
    * and its S field (14:13) allows the privilege: 0 user only, 1 supervisor only,
    * 2/3 either.  TT0 wins when both match.  A match gives PA = VA with the TTR's CM
    * (6:5); its W (bit 2) makes a store or cas a guest access fault (GFAULT_WP).
    * No match: with TC.E (bit 15) clear PA = VA with the default cache mode,
    * write-through (CM 00: the 68040's with translation off); with TC.E set
    * (W4) the access is translated by the l1d's guest D-ATC (w_g_xlate,
    * mem_req_t gxlate; l1d.sv, atc040.sv), whose entry gives the PA and CM.
    * Cacheable: CACR.DE (bit 31) and CM 00 / 01 (the l1d checks cm again).  Write-
    * through is cached as copyback (the L1D is write-back), and both noncachable
    * modes (10 serialized, 11) take the uncached path's strict ordering. */
   wire [1:0]  w_g_sp = mem_uq.usp;
   wire        w_g_guest = (w_g_sp != 2'd0);
   wire [2:0]  w_g_fc = (w_g_sp == 2'd1) ? {gsr_s, 2'b01} :
		       (w_g_sp == 2'd2) ? {gsr_s, 2'b10} :
		       (mem_uq.is_store ? r_csr[8'h02][2:0] : r_csr[8'h01][2:0]);
   wire        w_g_sup = w_g_fc[2];
   wire        w_g_prog = (w_g_fc[1:0] == 2'b10);
   wire [31:0] w_g_tt0 = w_g_prog ? r_csr[8'h05] : r_csr[8'h07];
   wire [31:0] w_g_tt1 = w_g_prog ? r_csr[8'h06] : r_csr[8'h08];
   wire        w_g_hit0 = tt_match(w_g_tt0, w_agu[31:24], w_g_sup);
   wire        w_g_hit1 = tt_match(w_g_tt1, w_agu[31:24], w_g_sup);
   wire [31:0] w_g_tt = w_g_hit0 ? w_g_tt0 : w_g_tt1;
   wire        w_g_hit = w_g_hit0 | w_g_hit1;
   wire [1:0]  w_g_cm = w_g_hit ? w_g_tt[6:5] : 2'b00;
   /* An uncached guest access by a uop of a multi-uop instruction (uop.vh
    * in_flow) is GFAULT_FLOW: the l1d makes no access -- no bus read, no store
    * buffer entry -- and the instruction traps at its pc if it retires
    * (core.sv UISA_TT_GFLOW: a halt in uisa mode; in m68k mode the
    * serialized re-run, FE68K.md B0, below: gflow_ser).
    * Found here at address generation, before the l1d sees the request, so a
    * wrong-path uop only completes with a fault that never retires.  After the
    * MMU's own faults (a walk, a write-protect).  Hidden space never traps. */
   /* W4: TC.E with no TTR match: the D-ATC's.  cached is CACR.DE alone (the
    * l1d adds the entry's CM), and the l1d makes the GFAULT_FLOW check */
   /* B0: in a serialized re-run (gflow_ser) the instruction is alone in the
    * ROB and its uops go to memory in program order, so an uncached access
    * is made like a one-uop instruction's: no trap here, none in the l1d
    * (g_in_flow), and no FLOW SPLIT (flow_nf) */
   wire        w_g_in_flow = mem_uq.in_flow & !gflow_ser;
   wire        w_g_xlate = w_g_guest & !w_g_hit & r_csr[8'h04][15];
   wire        w_g_cached = r_csr[8'h03][31] & (w_g_xlate | !w_g_cm[1]);
   wire [1:0]  w_g_fault = !w_g_guest ? GFAULT_NONE :
		 w_g_hit ? ((mem_uq.is_store & w_g_tt[2]) ? GFAULT_WP :
			    (w_g_in_flow & !w_g_cached) ? GFAULT_FLOW : GFAULT_NONE) :
		 w_g_xlate ? GFAULT_NONE :
		 (w_g_in_flow & !w_g_cached) ? GFAULT_FLOW : GFAULT_NONE;

   /* W3: a probe in the mem pipe.  core.sv allocates probe.r / probe.w
    * (U_PROBE) to the LSU instead of the ALU while TC.E is set (a CSR write
    * serializes, so TC is final at allocation).  Here, at address
    * generation, its function code, TTR match and MMUSR are the ALU's
    * (w_pr_*, from w_agu).  A TTR match (or TC.E clear: MMUSR 0, never
    * expected here) is answered without the l1d touching anything: a MEM_MOV
    * of the MMUSR (as a false ld.c's 0), held, so its response frees the LSU
    * entry.  No match with TC.E set is a walk: gwalk, which the l1d makes at
    * the ROB head (mmu040.sv) and answers with the walked MMUSR.  u (.us /
    * .ua) is written from the response (w_mwb_u*, below).  Never a fault, a
    * store-buffer entry or a bus access. */
   wire        w_mp = (mem_uq.op == U_PROBE);
   wire [2:0]  w_mp_fc = (mem_uq.usp == 2'd3) ? r_csr[8'h02][2:0] :
		         (mem_uq.usp == 2'd2) ? {gsr_s, 2'b10} : {gsr_s, 2'b01};
   wire        w_mp_sup = w_mp_fc[2];
   wire        w_mp_prog = (w_mp_fc[1:0] == 2'b10);
   wire [31:0] w_mp_tt0 = w_mp_prog ? r_csr[8'h05] : r_csr[8'h07];
   wire [31:0] w_mp_tt1 = w_mp_prog ? r_csr[8'h06] : r_csr[8'h08];
   wire        w_mp_hit0 = tt_match(w_mp_tt0, w_agu[31:24], w_mp_sup);
   wire        w_mp_hit1 = tt_match(w_mp_tt1, w_agu[31:24], w_mp_sup);
   wire [31:0] w_mp_tt = w_mp_hit0 ? w_mp_tt0 : w_mp_tt1;
   wire        w_mp_hit = w_mp_hit0 | w_mp_hit1;
   wire        w_mp_walk = !w_mp_hit & r_csr[8'h04][15];
   wire [31:0] w_mp_mmusr = w_mp_hit ? {w_agu[31:12], 2'b00, w_mp_tt[9:8], 1'b0, w_mp_tt[6:5], 2'b00, w_mp_tt[2], 2'b11} :
			    32'd0;

   /* Unaligned guest accesses: the L1D makes one at any alignment -- in its
    * line by a byte shift, across two lines of a page in two port-1 passes
    * (l1d.sv w_x1, rv64core's in-line rule plus a second pass).  Only one
    * that crosses a page faults (bad_addr: two translations; the MA re-run
    * of core.sv w_m68k_misal splits it into bytes, the second page's fault
    * with SSW.MA).  The page is the MMU's: 8K when TC enables translation
    * with 8K pages (TC.E, TC.P), else 4K.  A 4K boundary inside an 8K page
    * has one translation, so the l1d's second pass (the first's physical
    * line + 16) is right there, and q800sim's byte pieces there fault as one
    * access would (byte 0 first, FA = the address, MA clear).  Not re-running
    * it also keeps an instruction's device read ahead of it from being made
    * twice (Mac OS's SCSI driver: move.l from the ESP's pseudo-DMA port to a
    * buffer at 2 mod 4).  An unaligned guest access the l1d finds uncached
    * faults there too (l1d.sv w_unal2).  Hidden-space accesses (uisa mode,
    * millicode temporaries) and locked ones (CAS) still need natural
    * alignment.  Native uisa code has the same rule, but no re-run: a page
    * crosser under translation, or an unaligned uncached access, stops it. */
   wire        w_pg8k = r_csr[8'h04][15] & r_csr[8'h04][14];
   /* the last line of a page; native code with translation off has no pages */
   wire        w_pgend = (&w_agu[11:4]) & (!w_pg8k | w_agu[12]) & (m68k_mode | r_csr[8'h04][15]);
   wire        w_x16 = &w_agu[3:0];
   wire        w_x32 = (&w_agu[3:2]) & (|w_agu[1:0]);
   wire        w_g_inl = w_g_guest;   /* the in-line rule */
   wire        w_bad16 = w_g_inl ? (w_x16 & w_pgend) : w_agu[0];
   wire        w_bad32 = w_g_inl ? (w_x32 & w_pgend) : (w_agu[1:0] != 2'd0);

   always_comb
     begin
	t_mem_simm = {{E_BITS{mem_uq.imm[15]}},mem_uq.imm};
	t_mem_tail.op = MEM_LW;
	t_mem_tail.addr = `REQ_ADDR_WIDTH'(w_agu_la);
	t_mem_tail.rob_ptr = mem_uq.rob_ptr;
	t_mem_tail.dst_valid = 1'b0;
	t_mem_tail.fp_dst = 1'b0;
	t_mem_tail.fp_fmt = mem_uq.jmp_imm[1:0];
	t_mem_tail.fp_hi = 48'd0;
	t_mem_tail.dst_ptr = mem_uq.dst;
	t_mem_tail.is_store = 1'b0;
	t_mem_tail.is_atomic = 1'b0;
	/* a merging load's old register (its low bits unused) */
	t_mem_tail.data = `MEM_WIDTH'(t_mem_srcC);
	t_mem_tail.ld_mrg = mem_uq.ld_mrg;
	t_mem_tail.bad_addr = 1'b0;
	/* a guest access: untranslated past here (mapped = 0, PA = VA), its
	 * cacheability from its CM (w_g_*); hidden space: cached and mapped */
	t_mem_tail.cached = w_g_guest ? w_g_cached : w_cached;
	t_mem_tail.mapped = w_g_guest ? 1'b0 : w_mapped;
	t_mem_tail.guest = w_g_guest;
	t_mem_tail.cm = w_g_guest ? w_g_cm : 2'b01;
	t_mem_tail.gfault = w_g_fault;
	t_mem_tail.gwalk = 1'b0;
	t_mem_tail.gw_sup = 1'b0;
	t_mem_tail.gw_write = 1'b0;
	t_mem_tail.gxlate = w_g_xlate;
	t_mem_tail.gprog = w_g_prog;
	t_mem_tail.gfc = w_g_fc;
	t_mem_tail.g_in_flow = w_g_in_flow;
	t_mem_tail.gva_hi = 20'd0;   /* l1d.sv t_remapped_req2 sets it */
	t_mem_tail.flow_nf = mem_uq.flow_nf & !gflow_ser;
	t_mem_tail.pc = mem_uq.pc;   /* un-guarded for synth: store-tracer PC watchpoint */
	t_mem_tail.lsu_hold = r_mem_uq_lsu_hold;
	t_mem_tail.lsu_idx = r_mem_uq_lsu_idx;
	t_mem_tail.commit = 1'b0;
	t_mem_tail.restart_id = r_mem_uq_color;
	t_mem_tail.lsu_older_st = r_mem_uq_older_st;
`ifdef VERILATOR
	t_mem_tail.pc = mem_uq.pc;
	t_mem_tail.uuid = {32'd0, r_cycle[31:0]};   /* r_cycle is now 64b; uuid keeps the low 32 */
`endif	
	case(mem_uq.op)
	  SB:
	    begin
	       t_mem_tail.op = MEM_SB;
	       t_mem_tail.is_store = 1'b1;
	       t_mem_tail.dst_valid = 1'b0;
	       t_mem_tail.bad_addr = w_bad_seg_perms;	       
	    end // case: SB
	  SH:
	    begin
	       t_mem_tail.op = MEM_SH;
	       t_mem_tail.is_store = 1'b1;
	       t_mem_tail.dst_valid = 1'b0;
	       t_mem_tail.bad_addr = w_bad16 | w_bad_seg_perms;
	    end // case: SW
	  SW:
	    begin
	       t_mem_tail.op = MEM_SW;
	       t_mem_tail.is_store = 1'b1;
	       t_mem_tail.dst_valid = 1'b0;
	       t_mem_tail.bad_addr = w_bad32 | w_bad_seg_perms;
	    end // case: SW
	  LW:
	    begin
	       t_mem_tail.op = MEM_LW;
	       t_mem_tail.dst_valid = mem_uq.dst_valid;
	       t_mem_tail.bad_addr = w_bad32 | w_bad_seg_perms;
	    end // case: LW
	  LB:
	    begin
	       t_mem_tail.op = MEM_LB;
	       t_mem_tail.dst_valid = mem_uq.dst_valid;
	       t_mem_tail.bad_addr = w_bad_seg_perms;	       
	    end
	  LBU:
	    begin
	       t_mem_tail.op = MEM_LBU;
	       t_mem_tail.dst_valid = mem_uq.dst_valid;
	       t_mem_tail.bad_addr = w_bad_seg_perms;
	    end // case: LBU
	  LHU:
	    begin
	       t_mem_tail.op = MEM_LHU;
	       t_mem_tail.dst_valid = mem_uq.dst_valid;
	       t_mem_tail.bad_addr = w_bad16 | w_bad_seg_perms;
	    end // case: LBU
	  LH:
	    begin
	       t_mem_tail.op = MEM_LH;
	       t_mem_tail.dst_valid = mem_uq.dst_valid;
	       t_mem_tail.bad_addr = w_bad16 | w_bad_seg_perms;
	    end // case: LH
	  S_MOV16, S_MOV16W:
	    begin
	       /* MOVE16's two passes (machine.vh MEM_M16R / MEM_M16W): the low 4
		* address bits are ignored, so never misaligned.  The read pass is
		* a load for the translation (SFC for .ga) and the write pass a
		* store (DFC, the write-protect check) */
	       t_mem_tail.op = (mem_uq.op == S_MOV16W) ? MEM_M16W : MEM_M16R;
	       t_mem_tail.is_store = (mem_uq.op == S_MOV16W);
	       t_mem_tail.is_atomic = 1'b1;
	       t_mem_tail.dst_valid = 1'b0;
	       t_mem_tail.bad_addr = w_bad_seg_perms;
	    end
	  S_CASA:
	    begin
	       /* the store-buffer slot holds {swap value, compare value} */
	       t_mem_tail.op = MEM_CAS;
	       t_mem_tail.is_store = 1'b1;
	       t_mem_tail.is_atomic = 1'b1;
	       t_mem_tail.dst_valid = mem_uq.dst_valid;
	       t_mem_tail.bad_addr = (w_agu[1:0] != 2'd0) | w_bad_seg_perms;
	    end
	  FSET:
	    begin
	       /* an FP register from integer ones (uisa_uop.sv): a MEM_MOV, the l1d
		* echoes {fp_hi, addr}, no access; fpu80_ld.sv then makes the
		* register's value of it, in the format jmp_imm[1:0].
		*	fsethi		{rs1[31:16], rs2, 0}
		*	fsetlo		{the old value's upper bits, rs1}
		*	fcvt.x.l/.s	{x, rs1, x};  fcvt.x.d {x, rs1, rs2} */
	       t_mem_tail.op = MEM_MOV;
	       t_mem_tail.addr = mem_uq.jmp_imm[2] ? `REQ_ADDR_WIDTH'(t_mem_srcA) :
				 (mem_uq.jmp_imm[1:0] == 2'd0) ? 'd0 : `REQ_ADDR_WIDTH'(t_mem_srcC);
	       t_mem_tail.fp_hi = mem_uq.jmp_imm[2] ? r_fp_rd_srcB[79:32] :
				  (mem_uq.jmp_imm[1:0] == 2'd0) ? {t_mem_srcA[31:16], t_mem_srcC} : {16'd0, t_mem_srcA};
	       t_mem_tail.dst_valid = 1'b1;
	       t_mem_tail.fp_dst = 1'b1;
	       t_mem_tail.cached = 1'b1;
	       t_mem_tail.mapped = 1'b0;
	       t_mem_tail.guest = 1'b0;
	       t_mem_tail.gfault = GFAULT_NONE;
	       t_mem_tail.gxlate = 1'b0;
	       t_mem_tail.bad_addr = 1'b0;
	    end
	  FGET:
	    begin
	       /* a word of an FP register (srcB) to the integer rd, echoed as a
		* MEM_MOV: fgetlo 0, fgethi 1, fgetex 2 */
	       t_mem_tail.op = MEM_MOV;
	       t_mem_tail.addr = (mem_uq.jmp_imm[1:0] == 2'd0) ? `REQ_ADDR_WIDTH'(r_fp_rd_srcB[31:0]) :
				 (mem_uq.jmp_imm[1:0] == 2'd1) ? `REQ_ADDR_WIDTH'(r_fp_rd_srcB[63:32]) :
				 `REQ_ADDR_WIDTH'({r_fp_rd_srcB[79:64], 16'd0});
	       t_mem_tail.dst_valid = mem_uq.dst_valid;
	       t_mem_tail.cached = 1'b1;
	       t_mem_tail.mapped = 1'b0;
	       t_mem_tail.guest = 1'b0;
	       t_mem_tail.gfault = GFAULT_NONE;
	       t_mem_tail.gxlate = 1'b0;
	       t_mem_tail.bad_addr = 1'b0;
	    end
	  default:
	    begin
	    end
	endcase // case (mem_uq.op)
	/* W4: a D-ATC access's FC S bit and write (a store or cas) */
	t_mem_tail.gw_sup = w_g_xlate & w_g_sup;
	t_mem_tail.gw_write = w_g_xlate & t_mem_tail.is_store;
	if(w_mp)
	  begin
	     /* W3: a probe (w_mp_*): the MMUSR echoed (a TTR match), or a walk */
	     t_mem_tail.op = w_mp_walk ? MEM_LW : MEM_MOV;
	     t_mem_tail.addr = w_mp_walk ? `REQ_ADDR_WIDTH'(w_agu[31:0]) : `REQ_ADDR_WIDTH'(w_mp_mmusr);
	     t_mem_tail.is_store = 1'b0;
	     t_mem_tail.is_atomic = 1'b0;
	     t_mem_tail.dst_valid = mem_uq.dst_valid;
	     t_mem_tail.bad_addr = 1'b0;
	     t_mem_tail.cached = 1'b1;
	     t_mem_tail.mapped = 1'b0;
	     t_mem_tail.guest = 1'b0;
	     t_mem_tail.cm = 2'b01;
	     t_mem_tail.gfault = GFAULT_NONE;
	     t_mem_tail.gwalk = w_mp_walk;
	     t_mem_tail.gw_sup = w_mp_sup;
	     t_mem_tail.gw_write = mem_uq.cond[0];
	     t_mem_tail.gxlate = 1'b0;
	  end
	if(r_mem_uq_kill)
	  begin
	     /* a false ld.c / st.c (t_mem_kill): the l1d echoes 0 to a load's rd
	      * (MEM_MOV, no memory access; l1d.sv) and completes the ROB entry.
	      * Hidden-space and cached, no fault, no LSU entry to answer. */
	     t_mem_tail.op = MEM_MOV;
	     t_mem_tail.addr = 'd0;
	     t_mem_tail.is_store = 1'b0;
	     t_mem_tail.is_atomic = 1'b0;
	     t_mem_tail.dst_valid = mem_uq.dst_valid & !mem_uq.is_store;
	     t_mem_tail.bad_addr = 1'b0;
	     t_mem_tail.cached = 1'b1;
	     t_mem_tail.mapped = 1'b0;
	     t_mem_tail.guest = 1'b0;
	     t_mem_tail.cm = 2'b01;
	     t_mem_tail.gfault = GFAULT_NONE;
	     t_mem_tail.gxlate = 1'b0;
	     t_mem_tail.flow_nf = 1'b0;
	     t_mem_tail.lsu_hold = 1'b0;
	  end
	if(r_mem_uq_commit)
	  begin
	     /* retired plain store drain: the l1d rebuilds it from its store buffer
	      * (PA, data); mark it non-faulting and cached so admission never waits
	      * on the ROB head */
	     t_mem_tail.commit = 1'b1;
	     t_mem_tail.is_store = 1'b1;
	     t_mem_tail.dst_valid = 1'b0;
	     t_mem_tail.bad_addr = 1'b0;
	     t_mem_tail.cached = 1'b1;
	     t_mem_tail.mapped = 1'b0;
	     t_mem_tail.guest = 1'b0;
	     t_mem_tail.cm = 2'b01;
	     t_mem_tail.gfault = GFAULT_NONE;
	     t_mem_tail.gxlate = 1'b0;
	     t_mem_tail.flow_nf = 1'b0;
	     t_mem_tail.addr = 'd0;
	  end
     end // always_comb
   


   always_comb
     begin
	t_fwd_int_mem_srcA = t_iwb && (t_iwb_dst != 'd0) && (t_picked_mem_uop.srcA == t_iwb_dst);
	t_fwd_mem_mem_srcA = w_mem_rsp_int_valid && (t_picked_mem_uop.srcA == mem_rsp_dst_ptr);
	t_fwd_int_mem_srcC = t_iwb && (t_iwb_dst != 'd0) && (t_picked_mem_uop.srcC == t_iwb_dst);
	t_fwd_mem_mem_srcC = w_mem_rsp_int_valid && (t_picked_mem_uop.srcC == mem_rsp_dst_ptr);
	t_fwd_bwb_mem_srcA = w_p2_valid && (t_picked_mem_uop.srcA == w_p2_dst);
	t_fwd_bwb_mem_srcC = w_p2_valid && (t_picked_mem_uop.srcC == w_p2_dst);
     end
   
   always_ff@(posedge clk)
     begin
	r_fwd_int_mem_srcA <= t_fwd_int_mem_srcA;
	r_fwd_mem_mem_srcA <= t_fwd_mem_mem_srcA;
	if(t_fwd_int_mem_srcA)
	  begin
	     r_fwd_mem_srcA_data <= t_iwb_data;
	  end
	else if(t_fwd_mem_mem_srcA)
	  begin
	     r_fwd_mem_srcA_data <= w_mem_rsp_int_data;
	  end
	else if(t_fwd_bwb_mem_srcA)
	  begin
	     r_fwd_mem_srcA_data <= w_p2_data;
	  end
	r_fwd_bwb_mem_srcA <= t_fwd_bwb_mem_srcA;
	r_fwd_bwb_mem_srcC <= t_fwd_bwb_mem_srcC;
	r_fwd_int_mem_srcC <= t_fwd_int_mem_srcC;
	r_fwd_mem_mem_srcC <= t_fwd_mem_mem_srcC;
	if(t_fwd_int_mem_srcC)
	  begin
	     r_fwd_mem_srcC_data <= t_iwb_data;
	  end
	else if(t_fwd_mem_mem_srcC)
	  begin
	     r_fwd_mem_srcC_data <= w_mem_rsp_int_data;
	  end
	else if(t_fwd_bwb_mem_srcC)
	  begin
	     r_fwd_mem_srcC_data <= w_p2_data;
	  end
	
	r_fwd_int_srcA <= t_iwb && (t_iwb_dst != 'd0) && (t_picked_uop.srcA == t_iwb_dst);
	r_fwd_int_srcB <= t_iwb && (t_iwb_dst != 'd0) && (t_picked_uop.srcB == t_iwb_dst);
	
	r_fwd_mem_srcA <= w_mem_rsp_int_valid && (t_picked_uop.srcA == mem_rsp_dst_ptr);
	r_fwd_mem_srcB <= w_mem_rsp_int_valid && (t_picked_uop.srcB == mem_rsp_dst_ptr);
	r_fwd_bwb_srcA <= w_p2_valid && (t_picked_uop.srcA == w_p2_dst);
	r_fwd_bwb_srcB <= w_p2_valid && (t_picked_uop.srcB == w_p2_dst);

	/* capture the forwarded DATA with its flag -- int result wins if both
	 * match, mirroring the mux priority above */
	if(t_iwb && (t_iwb_dst != 'd0) && (t_picked_uop.srcA == t_iwb_dst))
	  begin
	     r_fwd_srcA_data <= t_iwb_data;
	  end
	else if(w_mem_rsp_int_valid && (t_picked_uop.srcA == mem_rsp_dst_ptr))
	  begin
	     r_fwd_srcA_data <= w_mem_rsp_int_data;
	  end
	else if(w_p2_valid && (t_picked_uop.srcA == w_p2_dst))
	  begin
	     r_fwd_srcA_data <= w_p2_data;
	  end
	if(t_iwb && (t_iwb_dst != 'd0) && (t_picked_uop.srcB == t_iwb_dst))
	  begin
	     r_fwd_srcB_data <= t_iwb_data;
	  end
	else if(w_mem_rsp_int_valid && (t_picked_uop.srcB == mem_rsp_dst_ptr))
	  begin
	     r_fwd_srcB_data <= w_mem_rsp_int_data;
	  end
	else if(w_p2_valid && (t_picked_uop.srcB == w_p2_dst))
	  begin
	     r_fwd_srcB_data <= w_p2_data;
	  end

     end


`ifdef ENABLE_INT_SRCC
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_prf_zero <= '1;
	  end
	else
	  begin
	     if(t_iwb && (t_iwb_dst != 'd0))
	       begin
		  r_prf_zero[t_iwb_dst] <= (t_iwb_data == 'd0);
	       end
	     if(mem_rsp_dst_valid & ~mem_rsp_fp_dst & (mem_rsp_dst_ptr != 'd0))
	       begin
		  r_prf_zero[mem_rsp_dst_ptr] <= (w_mem_rsp_int_data == 'd0);
	       end
	  end
     end // always_ff@ (posedge clk)
`endif

   /* NZVC rename (core.sv): version icc_dst written by the icc writers' ALU
    * writeback (the ALU, or a multiply or divide completing), read by icc_src.
    * Like r_prf_zero, a reader woken by the writer's writeback executes the next
    * cycle, after this write -- no bypass.  Version 0 is the reset icc. */
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_icc_prf <= '{default:4'd0};
`ifdef VERILATOR
	     if(have_checkpoint() != 0)
	       begin
		  r_icc_prf[0] <= 4'(ckpt_sreg(3));
	       end
`endif
	  end
	else
	  begin
	     if(t_iwb_flags)
	       begin
		  r_icc_prf[t_iwb_icc_dst] <= t_iwb_icc;
	       end
	     /* S8: ALU1's (never the same version as ALU0's in a cycle) */
	     if(w_a1_flags)
	       begin
		  r_icc_prf[w_a1_icc_dst] <= w_a1_icc;
	       end
	     /* ld.N.f's, at its response (w_mwb_icc*) */
	     if(w_mwb_iccwr)
	       begin
		  r_icc_prf[w_mwb_icc_dst] <= w_mwb_icc;
	       end
	  end
     end // always_ff@ (posedge clk)

   /* uisa X: version x_dst written by the ALU (t_wr_x), read by x_src, as icc.
    * Version 0 is the reset X. */
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_x_prf <= '{default:1'b0};
`ifdef VERILATOR
	     /* B8 (--q800-restore): the checkpoint's X, at the reset X version */
	     if(have_checkpoint() != 0)
	       begin
		  r_x_prf[0] <= 1'(ckpt_sreg(6) & 1);
	       end
`endif
	  end
	else if(w_iwb_xwr)
	  begin
	     r_x_prf[t_iwb_x_dst] <= t_iwb_x;
	  end
     end // always_ff@ (posedge clk)
   /* uisa u: version u_dst written by the ALU (t_wr_u: a probe .us/.ua), read
    * by u_src.  Version 0 is the reset u, clear (the uisa model's) */
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_u_prf <= '{default:1'b0};
	  end
	else
	  begin
	     if(w_iwb_uwr)
	       begin
		  r_u_prf[t_iwb_u_dst] <= t_iwb_u;
	       end
	     if(w_mwb_uwr)
	       begin
		  r_u_prf[w_mwb_u_dst] <= w_mwb_u;
	       end
	     if(w_fwb_uwr)
	       begin
		  r_u_prf[w_fwb_u_dst] <= w_fwb_u;
	       end
	  end
     end // always_ff@ (posedge clk)
`ifdef VERILATOR
   /* guest zero-divide traps executed, squashed ones included (a trap down a
    * mispredicted path must not stop the run) */
   logic [63:0] r_gtrap_exec;
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_gtrap_exec <= 'd0;
	  end
	else if(r_start_int && (int_uop.op == U_DIV) && w_gdiv && (w_div_b == 32'd0))
	  begin
	     r_gtrap_exec <= r_gtrap_exec + 'd1;
	  end
     end
   final
     begin
	$display("[GOP] guest zero-divide traps executed %0d", r_gtrap_exec);
     end
   /* MOVE16 (mov16 / mov16r): the read and write passes the LSU issued (a
    * mov16 issues only at the ROB head, so these are made, not speculative;
    * a pass that faults or is sent back counts again when it re-issues) */
   logic [63:0] r_m16_rd, r_m16_wr;
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_m16_rd <= 'd0;
	     r_m16_wr <= 'd0;
	  end
	else if(t_mem_issue_addr & (t_picked_mem_uop.op == S_MOV16))
	  r_m16_rd <= r_m16_rd + 'd1;
	else if(t_mem_issue_addr & (t_picked_mem_uop.op == S_MOV16W))
	  r_m16_wr <= r_m16_wr + 'd1;
     end
   final
     begin
	$display("[M16] MOVE16 passes issued: read %0d, write %0d", r_m16_rd, r_m16_wr);
     end
   /* the checker's mirror of the flag versions (top.cc; core.sv flags_rrat_wr
    * names the committed ones) */
   import "DPI-C" function void flags_prf_wr(input int which, input int idx, input int val);
   always_ff@(posedge clk)
     begin
	if(!reset && t_iwb_flags)
	  begin
	     flags_prf_wr(0, 32'(t_iwb_icc_dst), 32'(t_iwb_icc));
	  end
	if(!reset && w_a1_flags)
	  begin
	     flags_prf_wr(0, 32'(w_a1_icc_dst), 32'(w_a1_icc));
	  end
	if(!reset && w_mwb_iccwr)
	  begin
	     flags_prf_wr(0, 32'(w_mwb_icc_dst), 32'(w_mwb_icc));
	  end
	if(!reset && w_iwb_xwr)
	  begin
	     flags_prf_wr(1, 32'(t_iwb_x_dst), 32'(t_iwb_x));
	  end
	if(!reset && w_iwb_uwr)
	  begin
	     flags_prf_wr(2, 32'(t_iwb_u_dst), 32'(t_iwb_u));
	  end
	if(!reset && w_mwb_uwr)
	  begin
	     flags_prf_wr(2, 32'(w_mwb_u_dst), 32'(w_mwb_u));
	  end
	if(!reset && w_fwb_uwr)
	  begin
	     flags_prf_wr(2, 32'(w_fwb_u_dst), 32'(w_fwb_u));
	  end
     end
`endif

   /* u versions in flight, as X */
   always_comb
     begin
	n_u_inflight = r_u_inflight;
	if(uq_push && uq_uop.u_dst_valid)
	  begin
	     n_u_inflight[uq_uop.u_dst] = 1'b1;
	  end
	if(uq_push_two && uq_uop_two.u_dst_valid)
	  begin
	     n_u_inflight[uq_uop_two.u_dst] = 1'b1;
	  end
	if(w_iwb_uwr)
	  begin
	     n_u_inflight[t_iwb_u_dst] = 1'b0;
	  end
	if(w_mwb_uwr)
	  begin
	     n_u_inflight[w_mwb_u_dst] = 1'b0;
	  end
	if(w_fwb_uwr)
	  begin
	     n_u_inflight[w_fwb_u_dst] = 1'b0;
	  end
     end
   always_ff@(posedge clk)
     begin
	if(reset || t_flash_clear)
	  begin
	     r_u_inflight <= 'd0;
	  end
	else
	  begin
	     r_u_inflight <= ds_done ? 'd0 : n_u_inflight;
	  end
     end

   /* icc versions in flight: set when the writer enters the uop queue, cleared
    * at its writeback */
   always_comb
     begin
	n_icc_inflight = r_icc_inflight;
	if(uq_push && uq_uop.flags_dst_valid)
	  begin
	     n_icc_inflight[uq_uop.icc_dst] = 1'b1;
	  end
	if(uq_push_two && uq_uop_two.flags_dst_valid)
	  begin
	     n_icc_inflight[uq_uop_two.icc_dst] = 1'b1;
	  end
	if(t_iwb_flags)
	  begin
	     n_icc_inflight[t_iwb_icc_dst] = 1'b0;
	  end
	if(w_a1_flags)
	  begin
	     n_icc_inflight[w_a1_icc_dst] = 1'b0;
	  end
	if(w_mwb_iccwr)
	  begin
	     n_icc_inflight[w_mwb_icc_dst] = 1'b0;
	  end
     end
   always_ff@(posedge clk)
     begin
	if(reset || t_flash_clear)
	  begin
	     r_icc_inflight <= 'd0;
	  end
	else
	  begin
	     r_icc_inflight <= ds_done ? 'd0 : n_icc_inflight;
	  end
     end

   /* X versions in flight, as icc */
   always_comb
     begin
	n_x_inflight = r_x_inflight;
	if(uq_push && uq_uop.x_dst_valid)
	  begin
	     n_x_inflight[uq_uop.x_dst] = 1'b1;
	  end
	if(uq_push_two && uq_uop_two.x_dst_valid)
	  begin
	     n_x_inflight[uq_uop_two.x_dst] = 1'b1;
	  end
	if(w_iwb_xwr)
	  begin
	     n_x_inflight[t_iwb_x_dst] = 1'b0;
	  end
     end
   always_ff@(posedge clk)
     begin
	if(reset || t_flash_clear)
	  begin
	     r_x_inflight <= 'd0;
	  end
	else
	  begin
	     r_x_inflight <= ds_done ? 'd0 : n_x_inflight;
	  end
     end

   rf4r2w #(.WIDTH(`M_WIDTH), .LG_DEPTH(`LG_PRF_ENTRIES))
   intprf (.clk(clk),
	   .reset(reset),
	   .rdptr0(t_picked_uop.srcA),
	   .rdptr1(t_picked_uop.srcB),
	   .rdptr2(t_picked_mem_uop.srcA),
	   .rdptr3(t_sd_src),
`ifdef ENABLE_INT_SRCC
	   .rdptr4(t_picked_mem_uop.srcC),
`else
	   .rdptr4('d0),
`endif
	   .wrptr0(t_iwb_dst),
	   .wrptr1(mem_rsp_dst_ptr),
	   .wen0(t_iwb),
	   .wen1(mem_rsp_dst_valid & ~mem_rsp_fp_dst),
	   .wr0(t_iwb_data),
	   .wr1(w_mem_rsp_int_data),
	   .wrptr2(w_p2_dst),
	   .wen2(w_p2_valid),
	   .wr2(w_p2_data),
`ifdef ENABLE_ALU1
	   .rdptr5(t_picked1_uop.srcA),
	   .rdptr6(t_picked1_uop.srcB),
	   .rd5(w_a1_rdA),
	   .rd6(w_a1_rdB),
`endif
	   .rd0(w_srcA),
	   .rd1(w_srcB),
	   .rd2(w_mem_srcA),
	   .rd3(w_mem_srcB),
	   .rd4(w_mem_srcC)
	   );

   

  

   
   


   
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     complete_valid_1 <= 1'b0;
	  end
	else
	  begin
	     complete_valid_1 <= r_start_int && t_alu_valid || t_mul_complete || t_div_complete;
	  end
     end // always_ff@ (posedge clk)

   
   always_ff@(posedge clk)
     begin
	if(t_mul_complete || t_div_complete)
	  begin
	     complete_bundle_1.rob_ptr <= t_mul_complete ? t_rob_ptr_out : t_div_rob_ptr_out;
	     complete_bundle_1.complete <= 1'b1;
	     complete_bundle_1.faulted <= 1'b0;
	     complete_bundle_1.restart_pc <= 'd0;
	     complete_bundle_1.is_ii <= 1'b0;
	     complete_bundle_1.take_br <= 1'b0;
	     complete_bundle_1.br_go <= 1'b0;
	     complete_bundle_1.overflow <= 1'b0;
	     complete_bundle_1.trap <= 1'b0;
	     /* {Y, rd}: the core reports data[63:32] as Y (retire_y_data) */
	     complete_bundle_1.data <= t_mul_complete ? (w_mul_hi ? `MEM_WIDTH'(w_mul_rd) : `MEM_WIDTH'(t_mul_result)) :
					 `MEM_WIDTH'(w_div_rd);
	     complete_bundle_1.fwd_sel <= 2'b00;
	     complete_bundle_1.fwd_selB <= 2'b00;
	     complete_bundle_1.srcB_val <= 32'd0;
	     complete_bundle_1.hi_nzA <= 1'b0;
	     complete_bundle_1.hi_nzB <= 1'b0;
	  end
	else
	  begin
	     complete_bundle_1.rob_ptr <= int_uop.rob_ptr;
	     complete_bundle_1.complete <= t_alu_valid;
	     complete_bundle_1.faulted <= t_mispred_br || t_unimp_op || t_fault;
	     complete_bundle_1.restart_pc <= t_pc;
	     complete_bundle_1.is_ii <= t_unimp_op;
	     complete_bundle_1.take_br <= t_take_br;
	     complete_bundle_1.br_go <= t_br_go;
	     complete_bundle_1.overflow <= t_overflow;
	     complete_bundle_1.trap <= t_trap;	     
	     complete_bundle_1.data <= `MEM_WIDTH'(t_result);
	     /* which source fed t_srcA for this uop -- see complete_t.fwd_sel */
	     complete_bundle_1.fwd_sel <= {r_fwd_int_srcA, r_fwd_mem_srcA};
	     /* srcB operand + its mux select, same edge as take_br/data */
	     complete_bundle_1.fwd_selB <= {r_fwd_int_srcB, r_fwd_mem_srcB};
	     complete_bundle_1.srcB_val <= t_srcB[31:0];
	     complete_bundle_1.hi_nzA <= 1'b0;   /* 32-bit: no high half */
	     complete_bundle_1.hi_nzB <= 1'b0;
	  end
	//(uq.rob_ptr == 'd5) ? 1'b1 : 1'b0;
     end
   



`ifdef VERILATOR
   /* ==================================================================
    * OPERAND VALUE CHECK (sim-only).
    *
    * The invariant the silicon violated, twice, on 2026-09-02:
    *   the source operand an instruction CONSUMES must equal the value most
    *   recently written to that physical register.
    *
    * Evidence (captures/CAPTURE_fault_20260902_{0940,1949}.txt): a `lw t9`
    * wrote 0 to physreg P; a `bnez t9` reading P took its branch (so it saw
    * NON-zero -- the encoding in the guest's own libc is `bne $25,$0`, so the
    * second operand is $zero and taken REQUIRES non-zero); a `jr t9` reading
    * the same P, with no intervening write, got 0 and jumped to 0.
    *
    * Why an assertion over real workloads and NOT a directed test: the fault
    * needs a long stall (ring `gap` = 20-57 cycles) to park a consumer on a
    * missing load so that wakeup collides with writeback.  Hand-building that
    * timing is far harder than letting a real boot produce it.  Why not formal:
    * PDR does not converge at 56k latches and BMC from reset cannot reach a
    * state that needs a full cache miss to set up.
    *
    * Unlike the formal harness this shadows EVERY physreg, so every executed
    * instruction is checked.  The two same-cycle write bypasses are modelled
    * explicitly -- without them a legitimately forwarded operand reads as a
    * mismatch, which is a false positive, not a bug.
    * ================================================================== */
   logic [`M_WIDTH-1:0] r_vchk_shadow [N_INT_PRF_ENTRIES-1:0];
   logic [N_INT_PRF_ENTRIES-1:0] r_vchk_valid;
   logic [`M_WIDTH-1:0] t_vchk_expect;
   integer 		vchk_i;

   wire w_vchk_wr0 = t_iwb & (t_iwb_dst != 'd0);
   wire w_vchk_wr1 = mem_rsp_dst_valid & (~mem_rsp_fp_dst) & (mem_rsp_dst_ptr != 'd0);
   wire w_vchk_wr2 = w_p2_valid & (w_p2_dst != 'd0);   /* S7: the AGU's base update */

   wire w_vchk_read = r_start_int & int_uop.srcA_valid & (~int_uop.fp_srcA_valid)
		    & (int_uop.srcA != 'd0) & r_vchk_valid[int_uop.srcA];

`ifdef ENABLE_ALU1
   wire w_vchk1_readA = r_start_alu1 & alu1_uop.srcA_valid & (alu1_uop.srcA != 'd0) & r_vchk_valid[alu1_uop.srcA];
   wire w_vchk1_readB = r_start_alu1 & alu1_uop.srcB_valid & (alu1_uop.srcB != 'd0) & r_vchk_valid[alu1_uop.srcB];
   function automatic logic [`M_WIDTH-1:0] vchk_exp(input logic [`LG_PRF_ENTRIES-1:0] p);
      vchk_exp = (w_vchk_wr1 & (mem_rsp_dst_ptr == p)) ? w_mem_rsp_int_data :
		 (w_vchk_wr0 & (t_iwb_dst     == p)) ? t_iwb_data :
		 (w_vchk_wr2 & (w_p2_dst      == p)) ? w_p2_data :
		 r_vchk_shadow[p];
   endfunction
   wire [`M_WIDTH-1:0] t_vchk1_expA = vchk_exp(alu1_uop.srcA);
   wire [`M_WIDTH-1:0] t_vchk1_expB = vchk_exp(alu1_uop.srcB);
`endif
   always_comb
     begin
	/* a write landing THIS cycle is what the operand mux is supposed to
	 * forward, so it -- not the shadow -- is the correct expectation. */
	t_vchk_expect = (w_vchk_wr1 & (mem_rsp_dst_ptr == int_uop.srcA)) ? w_mem_rsp_int_data :
			(w_vchk_wr0 & (t_iwb_dst     == int_uop.srcA)) ? t_iwb_data :
			(w_vchk_wr2 & (w_p2_dst     == int_uop.srcA)) ? w_p2_data :
			r_vchk_shadow[int_uop.srcA];
     end

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_vchk_valid <= 'd0;
	  end
	else
	  begin
	     if(w_vchk_wr0)
	       begin
		  r_vchk_shadow[t_iwb_dst] <= t_iwb_data;
		  r_vchk_valid[t_iwb_dst]  <= 1'b1;
	       end
	     if(w_vchk_wr1)
	       begin
		  r_vchk_shadow[mem_rsp_dst_ptr] <= w_mem_rsp_int_data;
		  r_vchk_valid[mem_rsp_dst_ptr]  <= 1'b1;
	       end
	     if(w_vchk_wr2)
	       begin
		  r_vchk_shadow[w_p2_dst] <= w_p2_data;
		  r_vchk_valid[w_p2_dst]  <= 1'b1;
	       end

`ifdef ENABLE_ALU1
	     /* S8: ALU1's operands, against the same shadow */
	     if(w_vchk1_readA & (t_a1_srcA != t_vchk1_expA))
	       begin
		  $display("[VALCHK] cyc=%0d ALU1 pc=%x op=%0d srcA=p%0d GOT %x EXPECT %x fwd=%b",
			   r_cycle, alu1_uop.pc, alu1_uop.op, alu1_uop.srcA, t_a1_srcA, t_vchk1_expA, r_fwd1_srcA);
		  $stop();
	       end
	     if(w_vchk1_readB & (t_a1_srcB != t_vchk1_expB))
	       begin
		  $display("[VALCHK] cyc=%0d ALU1 pc=%x op=%0d srcB=p%0d GOT %x EXPECT %x fwd=%b",
			   r_cycle, alu1_uop.pc, alu1_uop.op, alu1_uop.srcB, t_a1_srcB, t_vchk1_expB, r_fwd1_srcB);
		  $stop();
	       end
`endif
	     if(w_vchk_read & (t_srcA != t_vchk_expect))
	       begin
		  $display("[VALCHK] cyc=%0d pc=%x op=%0d srcA=p%0d GOT %x EXPECT %x  fwd_int=%b fwd_mem=%b",
			   r_cycle, int_uop.pc, int_uop.op, int_uop.srcA,
			   t_srcA, t_vchk_expect, r_fwd_int_srcA, r_fwd_mem_srcA);
		  $stop();
	       end
	  end
     end // always_ff
`endif



`ifdef VERILATOR
   /* ==================================================================
    * READER-AGREEMENT CHECK (sim-only).  dsheffie's formulation:
    *   every reader of a given physical register gets the SAME value, unless
    *   the register has been recycled (reallocated to a new producer).
    *
    * Strictly better than the value check above for this bug, because it never
    * models the WRITE path: the first reader of an allocation establishes the
    * reference and every later reader must match it.  Forwarding, bypass
    * timing and read-during-write are all irrelevant to whether two readers
    * AGREE -- which is precisely why the previous harnesses kept producing
    * false positives around same-cycle bypasses.
    *
    * This is exactly what silicon violated on 2026-09-02 (two captures):
    *   lw t9   -> physreg P
    *   bnez t9 -> reads P, branch TAKEN     => saw non-zero
    *   jr t9   -> reads P, target 0         => saw zero
    * with no write to P in between.  Physregs are written once per allocation,
    * so two readers disagreeing is impossible in a correct machine.
    *
    * Recycling: a physreg starts a new life when it is pushed as a dst.  An
    * older consumer of the previous allocation cannot still be pending at that
    * point -- the register is only freed once the overwriting instruction
    * retires, which is after every older reader has retired.
    * ================================================================== */
   logic [`M_WIDTH-1:0] r_rd_ref   [N_INT_PRF_ENTRIES-1:0];
   logic [N_INT_PRF_ENTRIES-1:0] r_rd_seen;

   wire w_rda_valid = r_start_int & int_uop.srcA_valid & (~int_uop.fp_srcA_valid)
		    & (int_uop.srcA != 'd0);
`ifdef ENABLE_ALU1
   wire w_rda1_valid = r_start_alu1 & alu1_uop.srcA_valid & (alu1_uop.srcA != 'd0);
`endif

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_rd_seen <= 'd0;
	  end
	else
	  begin
	     /* recycle: a new producer claims this physreg -> drop the reference */
	     if(uq_push && uq_uop.dst_valid)
	       begin
		  r_rd_seen[uq_uop.dst] <= 1'b0;
	       end
	     if(uq_push_two && uq_uop_two.dst_valid)
	       begin
		  r_rd_seen[uq_uop_two.dst] <= 1'b0;
	       end
	     /* S7: a folded base update's register */
	     if(uq_push && uq_uop.bdst_valid)
	       begin
		  r_rd_seen[uq_uop.bdst] <= 1'b0;
	       end
	     if(uq_push_two && uq_uop_two.bdst_valid)
	       begin
		  r_rd_seen[uq_uop_two.bdst] <= 1'b0;
	       end

`ifdef ENABLE_ALU1
	     /* S8: ALU1's srcA (when ALU0 reads the same register this cycle,
	      * ALU0's read is the one recorded; the two must still agree) */
	     if(w_rda1_valid && r_rd_seen[alu1_uop.srcA] && (r_rd_ref[alu1_uop.srcA] != t_a1_srcA))
	       begin
		  $display("[RDAGREE] cyc=%0d ALU1 pc=%x op=%0d p%0d: first reader saw %x, this reader sees %x  (fwd=%b)",
			   r_cycle, alu1_uop.pc, alu1_uop.op, alu1_uop.srcA,
			   r_rd_ref[alu1_uop.srcA], t_a1_srcA, r_fwd1_srcA);
		  $stop();
	       end
	     if(w_rda1_valid && w_rda_valid && (alu1_uop.srcA == int_uop.srcA) && (t_a1_srcA != t_srcA))
	       begin
		  $display("[RDAGREE] cyc=%0d ALU0 and ALU1 read p%0d as %x and %x", r_cycle, alu1_uop.srcA, t_srcA, t_a1_srcA);
		  $stop();
	       end
	     if(w_rda1_valid && !r_rd_seen[alu1_uop.srcA] && !(w_rda_valid && (int_uop.srcA == alu1_uop.srcA)))
	       begin
		  r_rd_ref[alu1_uop.srcA]  <= t_a1_srcA;
		  r_rd_seen[alu1_uop.srcA] <= 1'b1;
	       end
`endif
	     if(w_rda_valid)
	       begin
		  if(r_rd_seen[int_uop.srcA] == 1'b0)
		    begin
		       r_rd_ref[int_uop.srcA]  <= t_srcA;
		       r_rd_seen[int_uop.srcA] <= 1'b1;
		    end
		  else if(r_rd_ref[int_uop.srcA] != t_srcA)
		    begin
		       $display("[RDAGREE] cyc=%0d pc=%x op=%0d p%0d: first reader saw %x, this reader sees %x  (fwd_int=%b fwd_mem=%b)",
				r_cycle, int_uop.pc, int_uop.op, int_uop.srcA,
				r_rd_ref[int_uop.srcA], t_srcA, r_fwd_int_srcA, r_fwd_mem_srcA);
		       $stop();
		    end
	       end
	  end
     end // always_ff
`endif



`ifdef VERILATOR
   /* debug only: a retired store must commit and free its slot (the r_graduated
    * failure mode: one store retired but never freed wedges every flush/cache op).
    * Per-entry age since retirement, reset when the slot is freed or reallocated. */
   logic [31:0] r_dbg_ret_age [N_MEM_SCHED_ENTRIES-1:0];
   always_ff@(posedge clk)
     begin
	for(integer i = 0; i < N_MEM_SCHED_ENTRIES; i = i + 1)
	  begin
	     if(reset || !(t_mem_st_live[i] && r_mem_sched_ret[i]))
	       begin
		  r_dbg_ret_age[i] <= 32'd0;
	       end
	     else
	       begin
		  r_dbg_ret_age[i] <= r_dbg_ret_age[i] + 32'd1;
		  if(r_dbg_ret_age[i] == 32'd200000)
		    begin
		       $display("[STUCKST] cyc=%0d lsu slot %0d rob=%0d op=%0d retired 200K cycles ago, still live: cmt=%b sd_ok=%b",
				r_cycle, i, r_mem_sched_uops[i].rob_ptr, r_mem_sched_uops[i].op, r_mem_sched_cmt[i], r_mem_sched_sd_ok[i]);
		    end
	       end
	  end
     end
`endif
`ifdef STALL_SNAP
   /* debug: where is the ROB head, and what is it waiting on */
   always_comb
     begin
	logic t_hin_alu, t_hin_mem;
	logic [2:0] t_hai, t_hmi;
	uop_t t_hu;
	t_hin_alu = 1'b0; t_hin_mem = 1'b0; t_hai = 3'd0; t_hmi = 3'd0;
	for(integer i = 0; i < N_INT_SCHED_ENTRIES; i = i + 1)
	  begin
	     if(r_alu_sched_valid[i] && (r_alu_sched_uops[i].rob_ptr == head_of_rob_ptr))
	       begin
		  t_hin_alu = 1'b1;
		  t_hai = i[2:0];
	       end
	  end
	for(integer i = 0; i < N_MEM_SCHED_ENTRIES; i = i + 1)
	  begin
	     if(r_mem_sched_valid[i] && (r_mem_sched_uops[i].rob_ptr == head_of_rob_ptr))
	       begin
		  t_hin_mem = 1'b1;
		  t_hmi = i[2:0];
	       end
	  end
	t_hu = t_hin_alu ? r_alu_sched_uops[t_hai] : r_mem_sched_uops[t_hmi];
	dbg_exec_snap = '0;
	dbg_exec_snap[31:0] = {8'hE0, t_hin_alu, t_hai, r_alu_srcA_rdy[t_hai], r_alu_srcB_rdy[t_hai],
			       t_hu.srcA_valid, t_hu.srcB_valid, t_hin_mem, t_hmi, r_mem_sched_blk[t_hmi],
			       r_mem_sched_issued[t_hmi], t_uq_empty, t_uq_full, t_mem_uq_empty, t_mem_uq_full, r_mem_ready, 3'd0};
	dbg_exec_snap[63:32] = {1'b0, t_hu.srcA[6:0], 1'b0, t_hu.srcB[6:0], 1'b0, t_hu.dst[6:0], t_hu.op[7:0]};
	dbg_exec_snap[95:64] = {{(8-N_INT_SCHED_ENTRIES){1'b0}}, r_alu_sched_valid, {(8-N_INT_SCHED_ENTRIES){1'b0}}, t_alu_entry_rdy,
				r_mem_sched_valid, r_mem_sched_issued};
	dbg_exec_snap[127:96] = {r_mem_sched_ld, r_mem_sched_st, r_mem_sched_ret, r_mem_sched_cmt};
	for(integer i = 0; i < 8; i = i + 1)
	  begin
	     dbg_exec_snap[128 + 3*i +: 3] = r_mem_sched_blk[i];
	  end
	dbg_exec_snap[159:152] = {r_prf_inflight[t_hu.srcA], r_prf_inflight[t_hu.srcB], 6'd0};
	dbg_exec_snap[191:160] = {{(8-`LG_MQ_ENTRIES-1){1'b0}}, r_mq_head_ptr, {(8-`LG_MQ_ENTRIES-1){1'b0}}, r_mq_tail_ptr, r_mem_sched_sd_ok, {N_MEM_SCHED_ENTRIES{1'b0}}};
	dbg_exec_snap[319:192] = r_prf_inflight;
     end
`else
   assign dbg_exec_snap = '0;
`endif
`ifdef RSTWIN_TRACE   /* VERILATOR-only: per-restart completion trace (verbose) */
   /* debug only: name every port-1 completion that lands near a restart, and time
    * the flush -> restart window.  r_dbg_st_* = what last STARTED at each rob slot. */
   logic [31:0] r_dbg_st_pc [N_ROB_ENTRIES-1:0];
   logic [8:0]  r_dbg_st_op [N_ROB_ENTRIES-1:0];
   logic [31:0] r_dbg_st_ep [N_ROB_ENTRIES-1:0];
   logic [3:0]  r_dbg_since_rc;
   logic        r_dbg_dsd;
   always_ff@(posedge clk)
     begin
	if(r_start_int)
	  begin
	     r_dbg_st_pc[int_uop.rob_ptr] <= int_uop.pc[31:0];
	     r_dbg_st_op[int_uop.rob_ptr] <= int_uop.op;
	     r_dbg_st_ep[int_uop.rob_ptr] <= int_uop.clear_id;
	  end
	r_dbg_since_rc <= reset ? 4'hf : (restart_complete ? 4'd0 : ((r_dbg_since_rc == 4'hf) ? 4'hf : (r_dbg_since_rc + 4'd1)));
	r_dbg_dsd <= reset ? 1'b0 : ds_done;
     end
   always_ff@(negedge clk)
     begin
	if(!reset && ds_done && !r_dbg_dsd)
	  $display("[RSTWIN] cyc=%0d flush starts (ds_done rises), clear_cnt=%0d r_start_int=%b int_rob=%0d op=%0d", r_cycle, clear_cnt, r_start_int, int_uop.rob_ptr, int_uop.op);
	if(!reset && restart_complete)
	  $display("[RSTWIN] cyc=%0d restart completes", r_cycle);
	if(!reset && complete_valid_1 && (r_dbg_since_rc < 4'd8))
	  $display("[RSTWIN] cyc=%0d port1 completion %0d cyc after restart: rob=%0d kind=%s op=%0d pc=%x ep=%0d cur=%0d",
		   r_cycle, r_dbg_since_rc, complete_bundle_1.rob_ptr,
		   r_dbg_mulc ? "MUL" : r_dbg_divc ? "DIV" : "ALU",
		   r_dbg_st_op[complete_bundle_1.rob_ptr], r_dbg_st_pc[complete_bundle_1.rob_ptr],
		   r_dbg_st_ep[complete_bundle_1.rob_ptr], clear_cnt);
     end
   logic r_dbg_mulc, r_dbg_divc;
   always_ff@(posedge clk)
     begin
	r_dbg_mulc <= t_mul_complete;
	r_dbg_divc <= !t_mul_complete & t_div_complete;
     end
`endif
`ifdef VERILATOR
   /* debug only: r_prf_inflight is wiped while ds_done is high, so a push in that
    * cycle loses its inflight set and its consumers read the register early */
   always_ff@(negedge clk)
     begin
	if(!reset && ds_done && ((uq_push && uq_uop.dst_valid) || (uq_push_two && uq_uop_two.dst_valid)))
	  $display("[PUSHDSDONE] cyc=%0d push with dst during ds_done: rob=%0d dst=p%0d pc=%x", r_cycle,
		   uq_push ? uq_uop.rob_ptr : uq_uop_two.rob_ptr, uq_push ? uq_uop.dst : uq_uop_two.dst, uq_push ? uq_uop.pc : uq_uop_two.pc);
     end
`endif
`ifdef VERILATOR
   /* debug only: after a restart, NO state may be changed by an op from a flushed
    * epoch (uop.clear_id != clear_cnt).  Every unit that can write state is checked;
    * units that only carry a rob_ptr look the epoch up in a dispatch-time table. */
   logic [31:0] r_dbg_ep [N_ROB_ENTRIES-1:0];
   logic        r_dbg_post;     /* between restart_complete and the next flush */
   always_ff@(posedge clk)
     begin
	if(uq_push)
	  begin
	     r_dbg_ep[uq_uop.rob_ptr] <= uq_uop.clear_id;
	  end
	if(uq_push_two)
	  begin
	     r_dbg_ep[uq_uop_two.rob_ptr] <= uq_uop_two.clear_id;
	  end
	r_dbg_post <= reset ? 1'b0 : (ds_done ? 1'b0 : (restart_complete ? 1'b1 : r_dbg_post));
     end
   always_ff@(negedge clk)
     begin
	if(!reset && r_dbg_post)
	  begin
	     if(r_start_int && (int_uop.clear_id != clear_cnt) &&
		(t_wr_int_prf || t_mispred_br || t_alu_valid))
	       $display("[STALEEXEC] cyc=%0d ALU op=%0d pc=%x rob=%0d ep=%0d cur=%0d wr_prf=%b mispred=%b",
			r_cycle, int_uop.op, int_uop.pc, int_uop.rob_ptr, int_uop.clear_id, clear_cnt,
			t_wr_int_prf, t_mispred_br);
`ifdef ENABLE_ALU1
	     if(r_start_alu1 && (alu1_uop.clear_id != clear_cnt))
	       $display("[STALEEXEC] cyc=%0d ALU1 op=%0d pc=%x rob=%0d ep=%0d cur=%0d",
			r_cycle, alu1_uop.op, alu1_uop.pc, alu1_uop.rob_ptr, alu1_uop.clear_id, clear_cnt);
`endif
	     if(t_mul_complete && (r_dbg_ep[t_rob_ptr_out] != clear_cnt))
	       $display("[STALEEXEC] cyc=%0d MUL complete rob=%0d ep=%0d cur=%0d", r_cycle, t_rob_ptr_out, r_dbg_ep[t_rob_ptr_out], clear_cnt);
	     if(t_div_complete && (r_dbg_ep[t_div_rob_ptr_out] != clear_cnt))
	       $display("[STALEEXEC] cyc=%0d DIV complete rob=%0d ep=%0d cur=%0d", r_cycle, t_div_rob_ptr_out, r_dbg_ep[t_div_rob_ptr_out], clear_cnt);
	     if(w_fp_done.valid && (r_dbg_ep[w_fp_done.rob_ptr] != clear_cnt))
	       $display("[STALEEXEC] cyc=%0d FP complete rob=%0d ep=%0d cur=%0d", r_cycle, w_fp_done.rob_ptr, r_dbg_ep[w_fp_done.rob_ptr], clear_cnt);
	     if(r_sd_go && (r_dbg_ep[r_sd_rob] != clear_cnt))
	       $display("[STALEEXEC] cyc=%0d SD capture rob=%0d ep=%0d cur=%0d", r_cycle, r_sd_rob, r_dbg_ep[r_sd_rob], clear_cnt);
	     if(mem_rsp_valid && (r_dbg_ep[mem_rsp_rob_ptr] != clear_cnt))
	       $display("[STALEEXEC] cyc=%0d MEM rsp rob=%0d ep=%0d cur=%0d dst_valid=%b", r_cycle, mem_rsp_rob_ptr, r_dbg_ep[mem_rsp_rob_ptr], clear_cnt, mem_rsp_dst_valid);
	  end
     end
`endif
`ifdef VERILATOR
   /* S8: the integer pipes' issue counts ([ALU], printed at the end; the
    * one-pipe build prints ALU0's and the dual-ready cycles too) */
   logic [63:0] r_n_alu0, r_n_rdy2;
`ifdef ENABLE_ALU1
   logic [63:0] r_n_alu1, r_n_both, r_n_cancel, r_n_a1flags;
`endif
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_n_alu0 <= 'd0;
	     r_n_rdy2 <= 'd0;
`ifdef ENABLE_ALU1
	     r_n_alu1 <= 'd0;
	     r_n_both <= 'd0;
	     r_n_cancel <= 'd0;
	     r_n_a1flags <= 'd0;
`endif
	  end
	else
	  begin
	     r_n_alu0 <= r_n_alu0 + {63'd0, r_start_int};
	     r_n_rdy2 <= r_n_rdy2 + {63'd0, ((t_alu_entry_rdy & (t_alu_entry_rdy - 'd1)) != 'd0)};
`ifdef ENABLE_ALU1
	     r_n_alu1 <= r_n_alu1 + {63'd0, r_start_alu1};
	     r_n_both <= r_n_both + {63'd0, r_start_int & r_start_alu1};
	     r_n_cancel <= r_n_cancel + {63'd0, t_alu1_cancel};
	     r_n_a1flags <= r_n_a1flags + {63'd0, w_a1_flags};
`endif
	  end
     end
   final
     begin
`ifdef ENABLE_ALU1
	$display("[ALU] issue cycles: ALU0 %0d, ALU1 %0d, both %0d; ALU1 writes NZVC %0d; ALU1 picks held for a base write (port 2) %0d; cycles with >= 2 ready entries %0d",
		 r_n_alu0, r_n_alu1, r_n_both, r_n_a1flags, r_n_cancel, r_n_rdy2);
`else
	$display("[ALU] issue cycles: ALU0 %0d (no ALU1); cycles with >= 2 ready entries %0d", r_n_alu0, r_n_rdy2);
`endif
     end
`ifdef ENABLE_ALU1
   /* S8 checks: the two pipes never take one entry; port 2 never carries the
    * base update and ALU1 in one cycle; the two icc ports never write one
    * version; and ALU1's result and NZVC are what the full ALU computes (the
    * uisa_alu and the generated guest semantics), with the flag inputs at 0
    * and at 1 -- so ALU1's ops do not depend on the flags it does not read */
   wire [31:0] w_a1_chk_u;
   uisa_alu a1chk(.op(alu1_uop.uisa_op), .a(t_a1_srcA[31:0]), .b(w_a1_op2), .imm(w_a1_imm),
		  .pc(alu1_uop.pc[31:0]), .y(w_a1_chk_u));
   uisa_gop_pkg::uisa_gop_out_t t_a1_chk0, t_a1_chk1;
   always_comb
     begin
	t_a1_chk0 = uisa_gop_pkg::uisa_gop_alu(alu1_uop.gfn, alu1_uop.gsz, t_a1_srcA[31:0], w_a1_op2,
					       1'b0, 1'b0, 1'b0, 1'b0, 1'b0);
	t_a1_chk1 = uisa_gop_pkg::uisa_gop_alu(alu1_uop.gfn, alu1_uop.gsz, t_a1_srcA[31:0], w_a1_op2,
					       1'b1, 1'b1, 1'b1, 1'b1, 1'b1);
     end
   always_ff@(negedge clk)
     begin
	if(!reset)
	  begin
	     if((t_alu_select_entry & t_alu1_select_entry) != 'd0)
	       begin
		  $display("[ALU1SEL] cyc=%0d ALU0 and ALU1 pick the same entry %b", r_cycle, t_alu_select_entry);
		  $stop;
	       end
	     if(w_bwb_valid & w_alu1_wr)
	       begin
		  $display("[ALU1PORT] cyc=%0d the base update (p%0d) and ALU1 (p%0d) both on port 2", r_cycle, w_bwb_dst, alu1_uop.dst);
		  $stop;
	       end
	     if(t_iwb_flags & w_a1_flags & (t_iwb_icc_dst == w_a1_icc_dst))
	       begin
		  $display("[ALU1ICC] cyc=%0d ALU0 and ALU1 write icc version %0d", r_cycle, w_a1_icc_dst);
		  $stop;
	       end
	     if(r_start_alu1 && (alu1_uop.op == U_ALU) && (t_a1_result != w_a1_chk_u))
	       begin
		  $display("[ALU1CHK] cyc=%0d pc=%x uisa op %0d: ALU1 %x, uisa_alu %x", r_cycle, alu1_uop.pc,
			   alu1_uop.uisa_op, t_a1_result, w_a1_chk_u);
		  $stop;
	       end
	     if(r_start_alu1 && (alu1_uop.op == U_GOP) &&
		((t_a1_gop.r != t_a1_chk0.r) || (t_a1_gop.r != t_a1_chk1.r) ||
		 (w_a1_icc != {t_a1_chk0.N, t_a1_chk0.Z, t_a1_chk0.V, t_a1_chk0.C}) ||
		 (w_a1_icc != {t_a1_chk1.N, t_a1_chk1.Z, t_a1_chk1.V, t_a1_chk1.C}) ||
		 (t_a1_chk0.T != 32'd0)))
	       begin
		  $display("[ALU1CHK] cyc=%0d pc=%x guest fn %0d sz %0d: ALU1 r %x nzvc %b, full %x %b / %x %b",
			   r_cycle, alu1_uop.pc, alu1_uop.gfn, alu1_uop.gsz, t_a1_gop.r, w_a1_icc,
			   t_a1_chk0.r, {t_a1_chk0.N, t_a1_chk0.Z, t_a1_chk0.V, t_a1_chk0.C},
			   t_a1_chk1.r, {t_a1_chk1.N, t_a1_chk1.Z, t_a1_chk1.V, t_a1_chk1.C});
		  $stop;
	       end
	  end
     end
`endif
`endif
endmodule

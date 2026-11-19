`include "machine.vh"
`include "rob.vh"
`include "uop.vh"

`ifdef VERILATOR
import "DPI-C" function void record_fetch(int push1, int push2, int push3, int push4,
					  longint pc0, longint pc1, longint pc2, longint pc3,
					  int bubble, int fq_full);

`endif





module compute_pht_idx(pc, idx);
   input logic [`M_WIDTH-1:0] pc;
   output logic [`LG_PHT_SZ-1:0]   idx;

   /* the PHT is the PC-indexed bimodal (history goes to the tagged tables), indexed
    * per 16B LINE (bit 4 up): the entry holds a counter for each of the 4 slots */
   assign idx = pc[`LG_PHT_SZ+3:4];
   
endmodule

module l1i(clk,
	   state,
	   reset,
	   flush_req,
	   flush_complete,
	   flush_line_req,
	   flush_line_idx,
	   flush_line_complete,
	   blk_inv_req,
	   blk_inv_addr,
	   blk_inv_line,
	   blk_inv_done,
	   restart_pc,
	   dbg_arch_hist,
	   dbg_spec_hist,
	   restart_valid,
	   restart_ack,
	   branch_pc_valid,
	   branch_pc,
	   branch_target,
	   branch_is_indirect,
	   took_branch,
	   branch_fault,
	   branch_bpu_idx,
	   branch_type,
	   
	   insn,
	   insn_valid,
	   insn_ack,
	   
	   insn_two,
	   insn_valid_two,
	   insn_ack_two,
	   
	   //output to the memory system
	   mem_req_ack,
	   mem_req_valid,
	   mem_req_addr,
	   mem_req_opcode,
	   mem_req_cacheable,
	   mem_req_mask,
	   //reply from memory system
	   mem_rsp_valid,
	   mem_rsp_load_data,
	   cache_accesses,
	   cache_hits,
	   mmu_ctrl_e,
	   mmu_ctrl_bm,
	   mmu_ctx,
	   tlb_flush,
	   psr_s,
	   page_walk_req_valid,
	   page_walk_req_va,
	   page_walk_rsp_valid,
	   page_walk_rsp
	   );

   input logic clk;
   /* SRMMU: enable, context, PSR.S (the fetch ASI 0x8/0x9 for the ACC check), the
    * itlb's walk request (a pulse; the VA is held until the response) and its
    * response */
   input logic mmu_ctrl_e;
   input logic mmu_ctrl_bm;   /* Viking boot mode: MMU-off fetches come from the PROM */
   input logic [`SRMMU_CTX_BITS-1:0] mmu_ctx;
   input logic tlb_flush;   /* clear the itlb (mmu.sv: a ctrl/ctpr write) */
   input logic psr_s;
   output logic page_walk_req_valid;
   output logic [31:0] page_walk_req_va;
   input logic page_walk_rsp_valid;
   input page_walk_rsp_t page_walk_rsp;
   output logic [3:0] state;
   
   input logic reset;
   
   input logic 	      flush_req;
   output logic       flush_complete;
   /* per-line invalidate (I-side CACHE ops): clear both ways of one set, instead of
    * the whole-cache flush above.  Separate handshake, so the L1/L2 flush sequencers
    * never see it. */
   input logic 	      flush_line_req;
   input logic [`LG_L1I_NUM_SETS-1:0] flush_line_idx;
   output logic       flush_line_complete;
   /* R10000 block op, from the L2: clear the 128-byte block's 8 sets at every colour
    * (the kernel may name the block by an address of another colour) in the
    * background -- through the valid arrays' write port, giving way to fills and to a
    * flush -- while fetch carries on.  blk_inv_done pulses when all are clear. */
   input logic 	      blk_inv_req;
   input logic [`PA_WIDTH-1:0] blk_inv_addr;
   /* with blk_inv_req: only the line at blk_inv_addr, at every colour (the L2's
    * coherence drop before an L1D fill or write-around) -- 1 cycle per colour */
   input logic 	      blk_inv_line;
   output logic       blk_inv_done;
   //restart signals
   input logic [`M_WIDTH-1:0] restart_pc;
   /* Global history, read back over the existing trace-index debug port.
    * ARCH is the RETIRED history (updated at branch retirement); SPEC is the
    * speculative copy the PHT is actually indexed with.  Dumping BOTH lets a
    * capture test whether speculative history was correctly restored after a
    * squash (n_spec_gbl_hist = n_arch_gbl_hist) -- if it was not, later
    * predictions index the wrong PHT entry, which no per-instruction pht_idx
    * can reveal. */
   output logic [63:0]        dbg_arch_hist;
   output logic [63:0]        dbg_spec_hist;
   input logic 	      restart_valid;
   output logic       restart_ack;

   input logic 			branch_pc_valid;
   input logic [`M_WIDTH-1:0] 		branch_pc;
   input logic [`M_WIDTH-1:0] 		branch_target;      /* the retiring transfer's resolved target */
   input logic 				branch_is_indirect;
   input 				br_type_t branch_type;
   
   input logic 			took_branch;
   input logic 			branch_fault;
   
   input logic [`LG_BPU_TBL_SZ-1:0] branch_bpu_idx;

   
   output insn_fetch_t insn;
   output logic insn_valid;
   input logic 	insn_ack;
   
   output 	insn_fetch_t insn_two;
   output logic insn_valid_two;
   input logic 	insn_ack_two;

   input logic 	mem_req_ack;
   output logic mem_req_valid;
   
   localparam L1I_NUM_SETS = 1 << `LG_L1I_NUM_SETS;
   localparam L1I_CL_LEN = 1 << `LG_L1D_CL_LEN;
   localparam L1I_CL_LEN_BITS = 1 << (`LG_L1D_CL_LEN + 3);
   localparam LG_WORDS_PER_CL = `LG_L1D_CL_LEN - 2;
   localparam WORDS_PER_CL = 1<<LG_WORDS_PER_CL;
   localparam IDX_START = `LG_L1D_CL_LEN;
   localparam IDX_STOP  = `LG_L1D_CL_LEN + `LG_L1I_NUM_SETS;
   /* VIPT alias handling (mirrors l1d): take the tag down to LG_PG_SZ so it CARRIES
    * the alias bits VA[12..] that the index uses but translation changes.  Cache <=
    * page (IDX_STOP<=LG_PG_SZ): TAG_LSB==IDX_STOP -> identical to the old tag (no-op).
    * Cache > page: the widened tag makes an aliased VA-indexed fetch MISS, and the
    * fill is VA-indexed (r_miss_pc, below) so the reload re-lookup finds it.  Read-only
    * cache: a synonym just makes a harmless duplicate line at the other index -- no
    * writeback / physical-retry needed (unlike l1d's dirty case). */
   localparam TAG_LSB = (IDX_STOP < `LG_PG_SZ) ? IDX_STOP : `LG_PG_SZ;
   localparam LG_ALIAS_BITS = IDX_STOP - TAG_LSB;   // == max(0, IDX_STOP - LG_PG_SZ)
   localparam N_TAG_BITS = `PA_WIDTH - TAG_LSB;
   localparam WORD_START = 2;
   localparam WORD_STOP = WORD_START+LG_WORDS_PER_CL;
   localparam N_FQ_ENTRIES = 1 << `LG_FQ_ENTRIES;
   localparam RETURN_STACK_ENTRIES = 1 << `LG_RET_STACK_ENTRIES;
   localparam PHT_ENTRIES = 1 << `LG_PHT_SZ;
   /* BTB entry: {valid, tag, type, target[M_WIDTH-1:2]} (machine.vh LG_BTB_SZ /
    * BTB_TAG_W).  One bank per slot of the 16B line, all read with the line. */
   localparam BTB_W = 1 + `BTB_TAG_W + 3 + (`M_WIDTH-2);

   output logic [(`PA_WIDTH-1):0] mem_req_addr;
   output logic [5:0] 			  mem_req_opcode;
   output logic				  mem_req_cacheable;
   output logic [15:0]			  mem_req_mask;
   
   input logic 				  mem_rsp_valid;
   input logic [L1I_CL_LEN_BITS-1:0] 	  mem_rsp_load_data;
   output logic [63:0] 			  cache_accesses;
   output logic [63:0] 			  cache_hits;
      
   logic [N_TAG_BITS-1:0] 		  t_cache_tag, r_cache_tag, r_tag_out0, r_tag_out1;

   logic 				  r_pht_update;
   /* PHT entry holds FOUR packed 2-bit counters, one per instruction slot in the
    * 16B line (rv64core l1i_2way parity).  Previously one 2-bit counter indexed at
    * 8-byte granularity, so ADJACENT instructions aliased onto the same counter --
    * and, more importantly, only the first slot's prediction was consulted when
    * forming a fetch group, so a not-taken branch anywhere in the line truncated
    * it.  LG_PHT_SZ drops 16->14 to keep total storage identical (2^14 x 8 bits ==
    * 2^16 x 2 bits = 128Kbit); the bits-per-predicted-branch is unchanged at 2. */
   logic [7:0] 				  r_pht_out_vec, r_pht_update_out;
   logic [7:0] 				  t_pht_val_vec;
   logic [1:0] 				  t_pht_val;
   logic 				  t_do_pht_wr;
   logic [1:0] 				  r_pht_update_slot;
   logic [1:0] 				  t_pht_old;
   
   logic [`LG_PHT_SZ-1:0] 		  n_pht_idx,r_pht_idx;
   logic [`LG_PHT_SZ-1:0] 		  r_pht_update_idx;
   logic [`LG_PHT_SZ-1:0] 		  t_retire_pht_idx;
   /* branch-predictor update state kept in the front end: every pushed fetch group
    * writes its PHT index here and its insns carry only r_bpu_idx (rv64core 291b0cb).
    * At retire the core hands back branch_bpu_idx and the PHT index is looked up. */
   localparam N_BPU_TBL = 1 << `LG_BPU_TBL_SZ;
   logic [`LG_PHT_SZ-1:0] 		  r_bpu_tbl[N_BPU_TBL-1:0];
   logic [`LG_BPU_TBL_SZ-1:0] 		  r_bpu_idx;
   logic 				  t_bpu_alloc;
   /* per-slot predicted direction: the bimodal/gshare counter MSBs, with the tagged
    * table's slot overridden on a hit */
   logic [3:0] 				  t_pred_vec;
   /* tagged table entry: [16] valid, [15:7] tag, [6:5] slot, [4:2] 3b ctr, [1:0] useful */
   localparam T1_W = 1 + `TAGE_TAG_W + 2 + 3 + 2;
   localparam N_T1 = 1 << `LG_TAGE_SZ;
   logic [`LG_TAGE_SZ-1:0] 		  t_t1_n_idx, r_t1_idx;
   logic [`TAGE_TAG_W-1:0] 		  t_t1_n_tag, r_t1_tag;
   logic [T1_W-1:0] 			  r_t1_out;
   logic 				  t_t1_hit;
   /* per fetch group, in the front end */
   logic [`LG_TAGE_SZ-1:0] 		  r_bpu_t1_idx[N_BPU_TBL-1:0];
   logic [`TAGE_TAG_W-1:0] 		  r_bpu_t1_tag[N_BPU_TBL-1:0];
   logic 				  r_bpu_t1_hit[N_BPU_TBL-1:0];
   logic [T1_W-1:0] 			  r_bpu_t1_ent[N_BPU_TBL-1:0];
   /* retire stage (aligned with r_pht_update_out) */
   logic [`LG_TAGE_SZ-1:0] 		  r_t1u_idx;
   logic [`TAGE_TAG_W-1:0] 		  r_t1u_tag;
   logic 				  r_t1u_hit;
   logic [T1_W-1:0] 			  r_t1u_ent;
   logic 				  t_t1_provider, t_t1_wr;
   logic [T1_W-1:0] 			  t_t1_wr_data;
   logic [2:0] 				  t_t1_ctr;
   logic [1:0] 				  t_t1_u;
   /* T2: same geometry, long (48b) history */
   logic [`LG_TAGE_SZ-1:0] 		  t_t2_n_idx, r_t2_idx;
   logic [`TAGE_TAG_W-1:0] 		  t_t2_n_tag, r_t2_tag;
   logic [T1_W-1:0] 			  r_t2_out;
   logic 				  t_t2_hit;
   logic [`LG_TAGE_SZ-1:0] 		  r_bpu_t2_idx[N_BPU_TBL-1:0];
   logic [`TAGE_TAG_W-1:0] 		  r_bpu_t2_tag[N_BPU_TBL-1:0];
   logic 				  r_bpu_t2_hit[N_BPU_TBL-1:0];
   logic [T1_W-1:0] 			  r_bpu_t2_ent[N_BPU_TBL-1:0];
   logic [`LG_TAGE_SZ-1:0] 		  r_t2u_idx;
   logic [`TAGE_TAG_W-1:0] 		  r_t2u_tag;
   logic 				  r_t2u_hit;
   logic [T1_W-1:0] 			  r_t2u_ent;
   logic 				  t_t2_provider, t_t2_wr;
   logic [T1_W-1:0] 			  t_t2_wr_data;
   logic [2:0] 				  t_t2_ctr;
   logic [1:0] 				  t_t2_u;
   logic 				  t_prov_pred, t_alt_pred, t_t1_free, t_t2_free;
   
   logic 				  r_take_br;
   
   logic [BTB_W-1:0] 			  r_btb_out[3:0];   /* the line's 4 slots, read with n_cache_pc */
   logic [3:0] 				  t_btb_hit;
   logic [`M_WIDTH-1:0] 		  t_btb_tgt[3:0];
   /* per slot, the steering code the fetch logic below was written around (it was
    * predecode's): 0 none / BTB miss, 1 conditional, 4 indirect, 5 call,
    * 7 return, 8 always taken */
   logic [(4*WORDS_PER_CL)-1:0] 	  t_btb_pd;
   logic [`LG_BTB_SZ-1:0] 		  t_btb_n_idx, t_btb_wr_idx;
   logic [BTB_W-1:0] 			  t_btb_wr_data;
   logic [3:0] 				  t_btb_wr;
   
   logic [`LG_L1I_NUM_SETS-1:0] 	    t_cache_idx, r_cache_idx;   
   logic [L1I_CL_LEN_BITS-1:0] 		    r_array_out0, r_array_out1, t_array_out;
   logic 				    r_mem_req_valid, n_mem_req_valid;
   logic [(`PA_WIDTH-1):0] r_mem_req_addr, n_mem_req_addr;
   logic				    r_mem_req_cacheable,n_mem_req_cacheable;
   
   

   /* 2-wide fetch queue in two banks: entry i lives in bank i[0] at row i>>1.  The
    * (at most two) pushes per cycle and the two decode reads are always consecutive
    * entries, so each bank sees one write and one read per cycle (1W1R -> LUTRAM). */
   localparam N_FQ_ROWS = N_FQ_ENTRIES/2;
   insn_fetch_t r_fq_b0[N_FQ_ROWS-1:0];
   insn_fetch_t r_fq_b1[N_FQ_ROWS-1:0];
   
   logic [`LG_FQ_ENTRIES:0] r_fq_head_ptr, n_fq_head_ptr;
   logic [`LG_FQ_ENTRIES:0] r_fq_next_head_ptr, n_fq_next_head_ptr;
   logic [`LG_FQ_ENTRIES:0] r_fq_next_tail_ptr, n_fq_next_tail_ptr;
   
   logic [`LG_FQ_ENTRIES:0] r_fq_tail_ptr, n_fq_tail_ptr;
   /* WAIT_FOR_TLB: r_iw_mine = this wait's walk is out (a walk left over from
    * before a restart is waited out first), r_iw_done = it answered last cycle
    * (the itlb has the entry this cycle), r_ihold = a faulting fetch was pushed:
    * fetch nothing more until the restart */
   logic 		    r_iw_mine, n_iw_mine;
   logic 		    r_iw_done;
   logic 		    r_ihold, n_ihold;
   
   
   logic 		    fq_full, fq_next_empty, fq_empty;
   logic 		    fq_full2;
   
   
   logic [(`M_WIDTH-1):0]   r_spec_return_stack [RETURN_STACK_ENTRIES-1:0];
   logic [(`M_WIDTH-1):0]   r_arch_return_stack [RETURN_STACK_ENTRIES-1:0];
   logic [`LG_RET_STACK_ENTRIES-1:0] n_arch_rs_tos, r_arch_rs_tos;
   logic [`LG_RET_STACK_ENTRIES-1:0] n_spec_rs_tos, r_spec_rs_tos;   
   
   logic [`GBL_HIST_LEN-1:0] 	     n_arch_gbl_hist, r_arch_gbl_hist;
   logic [`GBL_HIST_LEN-1:0] 	     n_spec_gbl_hist, r_spec_gbl_hist;
   assign dbg_arch_hist = {{(64-`GBL_HIST_LEN){1'b0}}, r_arch_gbl_hist};
   assign dbg_spec_hist = {{(64-`GBL_HIST_LEN){1'b0}}, r_spec_gbl_hist};

   logic [`GBL_HIST_LEN-1:0] 	     r_last_spec_gbl_hist;
   

   logic [LG_WORDS_PER_CL-1:0] 	     t_insn_idx;
   
   logic [63:0] 			 n_cache_accesses, r_cache_accesses;
   logic [63:0] 			 n_cache_hits, r_cache_hits;
   
function logic [31:0] select_cl32(logic [L1I_CL_LEN_BITS-1:0] cl, logic[LG_WORDS_PER_CL-1:0] pos);
   logic [31:0] 			 w32;
   case(pos)
     2'd0:
       w32 = cl[31:0];
     2'd1:
       w32 = cl[63:32];
     2'd2:
       w32 = cl[95:64];
     2'd3:
       w32 = cl[127:96];
   endcase // case (pos)
   return w32;
endfunction

function logic [3:0] select_pd(logic [15:0] cl, logic[LG_WORDS_PER_CL-1:0] pos);
   logic [3:0] j;
   case(pos)
     2'd0:
       j = cl[3:0];
     2'd1:
       j = cl[7:4];
     2'd2:
       j = cl[11:8];
     2'd3:
       j = cl[15:12];
   endcase // case (pos)
   return j;
endfunction

   
   typedef enum logic [3:0] {INITIALIZE = 'd0,
			     IDLE = 'd1,
                             ACTIVE = 'd2,
                             INJECT_RELOAD = 'd3,
			     RELOAD_TURNAROUND = 'd4,
                             FLUSH_CACHE = 'd5,
			     WAIT_FOR_NOT_FULL = 'd6,
			     INIT_PHT = 'd7,
			     WAIT_FOR_TLB = 'd8
			    } state_t;
   
   logic [(`M_WIDTH-1):0] r_miss_pc, n_miss_pc;
   logic [(`M_WIDTH-1):0] r_cache_pc, n_cache_pc;
   /* mini-ITTAGE: one tagged table {valid, tag, 2b conf, target} indexed by pc ^ global
    * history; on a tag hit it overrides the BTB for an indirect jump.  Allocated only when
    * the BTB mispredicts, so monomorphic jumps stay in the BTB.  Blind-written at retire
    * from the fetch-group metadata, like the TAGE tables. */
   localparam ITT_W = 1 + `ITT_TAG_W + 2 + `M_WIDTH;
   logic [`LG_ITT_SZ-1:0] t_itt_n_idx, r_itt_idx;
   logic [`ITT_TAG_W-1:0] t_itt_n_tag, r_itt_tag;
   logic [ITT_W-1:0] 	  r_itt_out, t_itt_wr_data;
   logic 		  t_itt_hit, t_itt_wr;
   logic [`LG_ITT_SZ-1:0] r_bpu_itt_idx[N_BPU_TBL-1:0];
   logic [`ITT_TAG_W-1:0] r_bpu_itt_tag[N_BPU_TBL-1:0];
   logic 		  r_bpu_itt_hit[N_BPU_TBL-1:0];
   logic [ITT_W-1:0] 	  r_bpu_itt_ent[N_BPU_TBL-1:0];   /* the slot as read at fetch */
   logic [`LG_ITT_SZ-1:0] t_ittu_idx;
   logic [`ITT_TAG_W-1:0] t_ittu_tag;
   logic 		  t_ittu_hit;
   logic [1:0] 		  t_ittu_conf;
   logic [ITT_W-1:0] 	  t_ittu_ent;

   wire [`M_WIDTH-1:0]		  w_la_pc;
   wire [`PA_WIDTH-1:0] w_tlb_pc;
   
   
   
   
   
   state_t n_state, r_state;
   assign state = r_state;
   
   logic 		  r_restart_req, n_restart_req;
   logic 		  r_restart_ack, n_restart_ack;
   logic 		  r_req, n_req;
   logic 		  r_valid_out0, r_valid_out1;
   /* L1I way select / replacement: r_lru_out = the set's LRU way (read with the arrays),
    * r_fill_way = the way the outstanding reload writes */
   logic 		  r_lru_out, r_fill_way, n_fill_way;
   logic 		  t_lru_wr, t_lru_val;
   logic [`LG_L1I_NUM_SETS-1:0] t_lru_idx;
   logic 		  t_miss, t_hit;
   logic 		  t_push_insn, t_push_insn2;
   
   logic 		  t_clear_fq;
   logic 		  r_flush_req, n_flush_req;
   logic 		  r_flush_complete, n_flush_complete;
   logic 		  r_fline_req, n_fline_req;      /* a per-line invalidate is pending */
   logic [`LG_L1I_NUM_SETS-1:0] r_fline_idx, n_fline_idx;
   logic 		  r_fline_one, n_fline_one;      /* FLUSH_CACHE clears just one set */
   logic 		  r_fline_complete, n_fline_complete;
   logic 		  t_fe_two, t_fe_done, t_fe_have;
   logic [1:0] 		  t_fe_rem;
   logic [31:0] 	  t_insn_data, t_insn_data2;

   /* ---- decoupled front end (Reinman/Calder/Austin) ----
    * PREDICTOR: r_bp_pc's BTB/PHT/TAGE/ITT outputs are presented this cycle
    * (r_bp_req).  Its fetch block runs from r_bp_pc's slot to the first
    * predicted-taken slot, or the end of the 16B line; the block is pushed into the
    * FTQ and the predictor moves on (the next line is looked up the same cycle; a
    * predicted-taken target the next, as fetch used to).  Speculative history and
    * return-stack updates happen at the push.
    * FTQ: 2^LG_FTQ_ENTRIES blocks {start pc, end slot, taken, next pc, bpu idx}.
    * Entries between the head (being fetched) and the tail are what a fetch-directed
    * prefetcher would scan.
    * FETCH: reads the I-cache for the head block (2 insns/cycle), pops it after its
    * last insn is in the fetch queue.  With the FTQ empty it follows the predictor
    * with no extra latency: it reads the I-cache with the predictor's lookup pc, and
    * uses the predictor's block as the head the cycle that block is pushed. */
   localparam N_FTQ = 1 << `LG_FTQ_ENTRIES;
   logic [`M_WIDTH-1:0]   r_ftq_pc[N_FTQ-1:0];
   logic [`M_WIDTH-1:0]   r_ftq_next[N_FTQ-1:0];
   logic [1:0] 		  r_ftq_end[N_FTQ-1:0];
   logic 		  r_ftq_taken[N_FTQ-1:0];
   logic [`LG_BPU_TBL_SZ-1:0] r_ftq_bpu[N_FTQ-1:0];
   logic [`LG_FTQ_ENTRIES:0] r_ftq_head, r_ftq_tail, t_ftq_cnt;
   logic 		  t_ftq_full, t_ftq_pop;
   logic [`LG_FTQ_ENTRIES-1:0] t_ftq_h0, t_ftq_h1;

   logic 		  r_bp_active, n_bp_active;
   logic 		  r_bp_req, n_bp_req;
   logic [`M_WIDTH-1:0]   r_bp_pc, n_bp_pc, r_bp_next_pc, n_bp_next_pc;
   logic 		  t_bp_kill, t_bp_push, t_bp_taken, t_bp_call, t_bp_ret;
   logic [3:0] 		  t_bp_tcb, t_bp_br;
   logic [1:0] 		  t_bp_slot, t_bp_end;
   logic [3:0] 		  t_bp_pd;
   logic [`M_WIDTH-1:0]   t_bp_target, t_bp_seq, t_bp_next, t_bp_call_pc;
   logic [`GBL_HIST_LEN-1:0] t_bp_hist;
   /* the history a lookup indexes TAGE / ITT with: the speculative history, except
    * that a lookup replayed behind a full FTQ reuses its first lookup's, so a
    * block's indices never depend on FTQ timing */
   logic 		  t_bp_replay;
   logic [`GBL_HIST_LEN-1:0] t_bp_lhist, r_bp_lhist;
   /* the fetch stage's head block (the FTQ head, or the predictor's block being
    * pushed when the FTQ is empty), and the start pcs of the next two blocks it can
    * read: FTQ entries, then the predictor's push, then its lookup */
   logic 		  t_h_valid, t_h_taken;
   logic [1:0] 		  t_h_end;
   logic [`M_WIDTH-1:0]   t_h_next;
   logic [`LG_BPU_TBL_SZ-1:0] t_h_bpu;
   logic 		  t_s0_valid, t_s1_valid;
   logic [`M_WIDTH-1:0]   t_s0_pc, t_s1_pc;

   logic 		  t_init_pht;
   logic [`LG_PHT_SZ-1:0] r_init_pht_idx, n_init_pht_idx;
   

   
   
   
   insn_fetch_t t_insn, t_insn2;

   
   logic [63:0] 	  r_cycle;
   always_ff@(posedge clk)
     begin
	r_cycle <= reset ? 'd0 : r_cycle + 'd1;
     end


   assign flush_complete = r_flush_complete;
   assign flush_line_complete = r_fline_complete;

   localparam BINV_CNT_BITS = LG_ALIAS_BITS + 3;   /* {colour, line in the block} */
   logic 		  r_binv_busy, n_binv_busy;
   logic [BINV_CNT_BITS-1:0] r_binv_cnt, n_binv_cnt;
   logic [`LG_PG_SZ-8:0]  r_binv_off, n_binv_off;   /* the block's offset in the page */
   logic 		  r_binv_done;
   logic 		  r_binv_line, n_binv_line;   /* one line, every colour */
   /* the last {colour, line} of the walk: every colour of a line, or the whole block */
   wire 		  w_binv_last = r_binv_line ? ((r_binv_cnt | BINV_CNT_BITS'(7)) == {BINV_CNT_BITS{1'b1}}) :
			  (r_binv_cnt == {BINV_CNT_BITS{1'b1}});
   logic 		  t_binv_fire;
   logic [31:0] 	  t_binv_va;
   assign blk_inv_done = r_binv_done;
   always_comb
     begin
	/* the set of {colour, block offset, line}: a VA with those bits, indexed as fetch does */
	t_binv_va = {{(32-`LG_PG_SZ){1'b0}}, r_binv_off, r_binv_cnt[2:0], 4'd0} |
		    (({{(32-BINV_CNT_BITS){1'b0}}, r_binv_cnt} >> 3) << `LG_PG_SZ);
	t_binv_fire = r_binv_busy && !mem_rsp_valid && (r_state != FLUSH_CACHE);
	n_binv_busy = r_binv_busy;
	n_binv_cnt = r_binv_cnt;
	n_binv_off = r_binv_off;
	n_binv_line = r_binv_line;
	if(blk_inv_req)
	  begin
	     n_binv_busy = 1'b1;
	     /* a line drop starts at colour 0 of its line; a block drop at line 0 */
	     n_binv_cnt = blk_inv_line ? BINV_CNT_BITS'(blk_inv_addr[6:4]) : 'd0;
	     n_binv_off = blk_inv_addr[`LG_PG_SZ-1:7];
	     n_binv_line = blk_inv_line;
	  end
	else if(t_binv_fire)
	  begin
	     /* a line drop steps the colour only (the line is cnt[2:0]) */
	     n_binv_cnt = r_binv_cnt + (r_binv_line ? BINV_CNT_BITS'(8) : BINV_CNT_BITS'(1));
	     n_binv_busy = !w_binv_last;
	  end
     end // always_comb
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_binv_busy <= 1'b0;
	     r_binv_cnt <= 'd0;
	     r_binv_off <= 'd0;
	     r_binv_done <= 1'b0;
	     r_binv_line <= 1'b0;
	  end
	else
	  begin
	     r_binv_busy <= n_binv_busy;
	     r_binv_cnt <= n_binv_cnt;
	     r_binv_off <= n_binv_off;
	     r_binv_line <= n_binv_line;
	     r_binv_done <= t_binv_fire && w_binv_last;
	  end
     end // always_ff
   
   assign insn_valid = !fq_empty;
   assign insn_valid_two = !(fq_next_empty || fq_empty);

   
   assign restart_ack = r_restart_ack;

   assign mem_req_valid = r_mem_req_valid;
   assign mem_req_addr = r_mem_req_addr;
   assign mem_req_opcode = MEM_LW;
   assign mem_req_cacheable = r_mem_req_cacheable;
   assign mem_req_mask = 16'hffff;
   
   assign cache_hits = r_cache_hits;
   assign cache_accesses = r_cache_accesses;
   
   always_comb
     begin
	n_fq_tail_ptr = r_fq_tail_ptr;
	n_fq_head_ptr = r_fq_head_ptr;
	n_fq_next_head_ptr = r_fq_next_head_ptr;
	n_fq_next_tail_ptr = r_fq_next_tail_ptr;
	
	fq_empty = (r_fq_head_ptr == r_fq_tail_ptr);
	fq_next_empty = (r_fq_next_head_ptr == r_fq_tail_ptr);
	
	fq_full = (r_fq_head_ptr != r_fq_tail_ptr) &&
		  (r_fq_head_ptr[`LG_FQ_ENTRIES-1:0] == r_fq_tail_ptr[`LG_FQ_ENTRIES-1:0]);
	
	fq_full2 = (r_fq_head_ptr != r_fq_next_tail_ptr) &&
		   (r_fq_head_ptr[`LG_FQ_ENTRIES-1:0] == r_fq_next_tail_ptr[`LG_FQ_ENTRIES-1:0]) || fq_full;
	
	/* head and next_head are consecutive entries, so they sit in opposite banks */
	insn = r_fq_head_ptr[0] ? r_fq_b1[r_fq_head_ptr[`LG_FQ_ENTRIES-1:1]] :
	       r_fq_b0[r_fq_head_ptr[`LG_FQ_ENTRIES-1:1]];
	insn_two = r_fq_next_head_ptr[0] ? r_fq_b1[r_fq_next_head_ptr[`LG_FQ_ENTRIES-1:1]] :
		   r_fq_b0[r_fq_next_head_ptr[`LG_FQ_ENTRIES-1:1]];

	if(t_push_insn2)
	  begin
	     n_fq_tail_ptr = r_fq_tail_ptr + 'd2;
	     n_fq_next_tail_ptr = r_fq_next_tail_ptr + 'd2;
	  end
	else if(t_push_insn)
	  begin
	     n_fq_tail_ptr = r_fq_tail_ptr + 'd1;
	     n_fq_next_tail_ptr = r_fq_next_tail_ptr + 'd1;
	  end
	
	if(insn_ack && !insn_ack_two)
	  begin
	     n_fq_head_ptr = r_fq_head_ptr + 'd1;
	     n_fq_next_head_ptr = r_fq_next_head_ptr + 'd1;
	  end
	else if(insn_ack && insn_ack_two)
	  begin
	     n_fq_head_ptr = r_fq_head_ptr + 'd2;
	     n_fq_next_head_ptr = r_fq_next_head_ptr + 'd2;
	  end
     end // always_comb

   /* bank write port: the tail entry goes to bank tail[0]; a second push goes to
    * the other bank at next_tail's row */
   logic 		  t_fq_wr0, t_fq_wr1;
   logic [`LG_FQ_ENTRIES-2:0] t_fq_wr_row0, t_fq_wr_row1;
   insn_fetch_t t_fq_wr_data0, t_fq_wr_data1;
   always_comb
     begin
	t_fq_wr0 = 1'b0;
	t_fq_wr1 = 1'b0;
	t_fq_wr_row0 = r_fq_tail_ptr[`LG_FQ_ENTRIES-1:1];
	t_fq_wr_row1 = r_fq_tail_ptr[`LG_FQ_ENTRIES-1:1];
	t_fq_wr_data0 = t_insn;
	t_fq_wr_data1 = t_insn;
	if(t_push_insn | t_push_insn2)
	  begin
	     if(r_fq_tail_ptr[0])
	       begin
		  t_fq_wr1 = 1'b1;
		  t_fq_wr_row1 = r_fq_tail_ptr[`LG_FQ_ENTRIES-1:1];
		  t_fq_wr_data1 = t_insn;
		  t_fq_wr0 = t_push_insn2;
		  t_fq_wr_row0 = r_fq_next_tail_ptr[`LG_FQ_ENTRIES-1:1];
		  t_fq_wr_data0 = t_insn2;
	       end
	     else
	       begin
		  t_fq_wr0 = 1'b1;
		  t_fq_wr_row0 = r_fq_tail_ptr[`LG_FQ_ENTRIES-1:1];
		  t_fq_wr_data0 = t_insn;
		  t_fq_wr1 = t_push_insn2;
		  t_fq_wr_row1 = r_fq_next_tail_ptr[`LG_FQ_ENTRIES-1:1];
		  t_fq_wr_data1 = t_insn2;
	       end
	  end
     end // always_comb

   always_ff@(posedge clk)
     begin
	if(t_fq_wr0)
	  begin
	     r_fq_b0[t_fq_wr_row0] <= t_fq_wr_data0;
	  end
	if(t_fq_wr1)
	  begin
	     r_fq_b1[t_fq_wr_row1] <= t_fq_wr_data1;
	  end
     end // always_ff@ (posedge clk)

   /* mini-ITTAGE lookup + retire update.  Entry layout: [ITT_W-1] valid,
    * [ITT_W-2 -: ITT_TAG_W] tag, [M_WIDTH+1:M_WIDTH] conf, [M_WIDTH-1:0] target. */
   always_comb
     begin
	t_itt_hit = r_itt_out[ITT_W-1] && (r_itt_out[ITT_W-2:`M_WIDTH+2] == r_itt_tag);
	t_ittu_idx = r_bpu_itt_idx[branch_bpu_idx];
	t_ittu_tag = r_bpu_itt_tag[branch_bpu_idx];
	t_ittu_hit = r_bpu_itt_hit[branch_bpu_idx];
	t_ittu_ent = r_bpu_itt_ent[branch_bpu_idx];
	t_ittu_conf = t_ittu_ent[`M_WIDTH+1:`M_WIDTH];
	t_itt_wr = 1'b0;
	t_itt_wr_data = {1'b1, t_ittu_tag, t_ittu_conf, branch_target};
	if(t_init_pht)
	  begin
	     t_itt_wr = 1'b1;
	     t_itt_wr_data = 'd0;
	  end
	else if(branch_pc_valid && branch_is_indirect)
	  begin
	     if(t_ittu_hit)
	       begin
		  /* the ITT provided: confirm, or weaken and finally replace the target */
		  t_itt_wr = 1'b1;
		  if(!branch_fault)
		    begin
		       t_itt_wr_data = {1'b1, t_ittu_tag, (t_ittu_conf == 2'd3) ? 2'd3 : t_ittu_conf + 2'd1, branch_target};
		    end
		  else if(t_ittu_conf != 2'd0)
		    begin
		       t_itt_wr_data = {t_ittu_ent[ITT_W-1:`M_WIDTH+2], t_ittu_conf - 2'd1, t_ittu_ent[`M_WIDTH-1:0]};
		    end
		  else
		    begin
		       t_itt_wr_data = {1'b1, t_ittu_tag, 2'd0, branch_target};
		    end
	       end
	     else if(branch_fault)
	       begin
		  /* the BTB provided and missed: allocate here (if the slot is free), else age it */
		  t_itt_wr = 1'b1;
		  t_itt_wr_data = (!t_ittu_ent[ITT_W-1] || (t_ittu_conf == 2'd0)) ?
				  {1'b1, t_ittu_tag, 2'd0, branch_target} :
				  {t_ittu_ent[ITT_W-1:`M_WIDTH+2], t_ittu_conf - 2'd1, t_ittu_ent[`M_WIDTH-1:0]};
	       end
	  end
     end

   ram1r1w #(.WIDTH(ITT_W), .LG_DEPTH(`LG_ITT_SZ)) itt
     (
      .clk(clk),
      .rd_addr(t_itt_n_idx),
      .wr_addr(t_init_pht ? r_init_pht_idx[`LG_ITT_SZ-1:0] : t_ittu_idx),
      .wr_data(t_itt_wr_data),
      .wr_en(t_itt_wr),
      .rd_data(r_itt_out)
      );

   /* BTB update, at retire, by the transfer's own pc.  A taken transfer writes its
    * entry (type and target; a last-target policy, the ITT handles polymorphic
    * indirects).  A not-taken one writes nothing: a conditional keeps its entry
    * and the PHT learns the direction, and one never taken never allocates.  A
    * false hit on a non-transfer (BT_NOTBR) clears the entry.  Cleared by the
    * INIT_PHT sweep. */
   always_comb
     begin
	t_btb_wr_idx = branch_pc[`LG_BTB_SZ+3:4];
	t_btb_wr_data = {1'b1, branch_pc[`LG_BTB_SZ+4 +: `BTB_TAG_W], branch_type, branch_target[`M_WIDTH-1:2]};
	t_btb_wr = 4'd0;
	if(t_init_pht)
	  begin
	     t_btb_wr_idx = r_init_pht_idx[`LG_BTB_SZ-1:0];
	     t_btb_wr_data = 'd0;
	     t_btb_wr = 4'b1111;
	  end
	else if(branch_pc_valid && (took_branch || (branch_type == BT_NOTBR)))
	  begin
	     if(branch_type == BT_NOTBR)
	       begin
		  t_btb_wr_data = 'd0;
	       end
	     t_btb_wr[branch_pc[3:2]] = 1'b1;
	  end
     end

   generate
      for(genvar b = 0; b < 4; b = b + 1)
	begin : btb_bank
	   ram1r1w #(.WIDTH(BTB_W), .LG_DEPTH(`LG_BTB_SZ)) btb
	     (
	      .clk(clk),
	      .rd_addr(t_btb_n_idx),
	      .wr_addr(t_btb_wr_idx),
	      .wr_data(t_btb_wr_data),
	      .wr_en(t_btb_wr[b]),
	      .rd_data(r_btb_out[b])
	      );
	end
   endgenerate

   /* the fetch steering code for an entry's type */
   function automatic logic [3:0] btb_type_pd(input logic [2:0] ty);
      begin
	 case(ty)
	   BT_COND: btb_type_pd = 4'd1;
	   BT_UNCOND: btb_type_pd = 4'd8;
	   BT_CALL: btb_type_pd = 4'd5;
	   BT_RET: btb_type_pd = 4'd7;
	   BT_IND: btb_type_pd = 4'd4;
	   default: btb_type_pd = 4'd0;
	 endcase
      end
   endfunction
   /* BTB lookup, lined up with r_bp_pc: a slot hits on a valid entry with its tag */
   always_comb
     begin
	for(integer b = 0; b < 4; b = b + 1)
	  begin
	     t_btb_hit[b] = r_btb_out[b][BTB_W-1] &&
			    (r_btb_out[b][BTB_W-2 -: `BTB_TAG_W] == r_bp_pc[`LG_BTB_SZ+4 +: `BTB_TAG_W]);
	     t_btb_tgt[b] = {r_btb_out[b][`M_WIDTH-3:0], 2'd0};
	     t_btb_pd[4*b +: 4] = t_btb_hit[b] ? btb_type_pd(r_btb_out[b][`M_WIDTH:`M_WIDTH-2]) : 4'd0;
	  end
     end

   always_ff@(posedge clk)
     begin
	r_itt_idx <= t_itt_n_idx;
	r_itt_tag <= t_itt_n_tag;
     end


   /* SRMMU itlb: looked up with the next fetch pc, so its (registered) outputs
    * line up with r_cache_pc.  MMU off: PA = VA, cached. */
   wire 		w_itlb_hit, w_itlb_m;
   wire [1:0] 		w_itlb_cm;   /* tlb.sv: the 68040 cache mode, cachable when cm[1] == 0 */
   wire [2:0] 		w_itlb_acc;
   wire [1:0] 		w_itlb_level;
   wire [`PA_WIDTH-1:0] w_itlb_pa;
   logic 		r_xlate;
   logic 		r_bmode;
   logic 		t_itlb_replace;
   tlb #(.N(`N_ITLB_ENTRIES), .ID(1)) itlb(
				   .clk(clk),
				   .reset(reset),
				   .clear(tlb_flush),
				   .active(mmu_ctrl_e),
				   .ctx(mmu_ctx),
				   .req(1'b1),
				   .va(n_cache_pc[31:0]),
				   .pa(w_itlb_pa),
				   .hit(w_itlb_hit),
				   .acc(w_itlb_acc),
				   .level(w_itlb_level),
				   .cm(w_itlb_cm),
				   .m(w_itlb_m),
				   .replace(t_itlb_replace),
				   .replace_va(r_iwalk_va),
				   .page_walk_rsp(page_walk_rsp),
				   .set_m(1'b0),
				   .set_m_va(32'd0)
				   );
   always_ff@(posedge clk)
     begin
	r_xlate <= reset ? 1'b0 : mmu_ctrl_e;
	r_bmode <= reset ? 1'b0 : (!mmu_ctrl_e & mmu_ctrl_bm);
     end
   /* boot mode (MCR.E = 0, BM = 1): the fetch reads the PROM, PROM_PA |
    * va[18:0] (the untranslated itlb pa is the va) */
   assign w_tlb_pc = r_bmode ? (`SUN4M_PROM_PA | `PA_WIDTH'(w_itlb_pa[18:0])) : w_itlb_pa;

   /* the fetch's verdict: an itlb miss walks; a hit needs execute permission
    * (interpret.cc mmu_xlate: user ACC 2-4, supervisor ACC 2-4 and 6-7) */
   wire 		w_ix = psr_s ? ((w_itlb_acc[2:1] == 2'b01) | (w_itlb_acc == 3'd4) | (w_itlb_acc[2:1] == 2'b11)) :
			((w_itlb_acc[2:1] == 2'b01) | (w_itlb_acc == 3'd4));
   wire 		w_itlb_miss1 = r_xlate & !w_itlb_hit;
   wire 		w_iperm_fault = r_xlate & w_itlb_hit & !w_ix;
   /* no fetch from device space but the PROM (machine.vh SUN4M_IFETCH_PA) */
   wire 		w_idev_fault = r_xlate & w_itlb_hit & w_ix & !`SUN4M_IFETCH_PA(w_tlb_pc);

   /* the walk, one at a time; a faulting walk leaves its verdict in a one-entry
    * fault cache the refetch consumes (single use, as in the l1d) */
   logic 		r_iwalk_busy, n_iwalk_busy;
   logic 		r_iwalk_req, n_iwalk_req;
   logic [31:0] 	r_iwalk_va, n_iwalk_va;
   logic 		r_ifc_valid, n_ifc_valid;
   /* a walk outstanding across a fetch restart: its fault is not cached (it may
    * have read a PTE the OS has since made valid -- an invalid PTE needs no TLB
    * flush on SRMMU, so nothing else would tell us) */
   logic 		r_iwalk_stale, n_iwalk_stale;
   logic [19:0] 	r_ifc_vpn;
   logic [2:0] 		r_ifc_ft;
   logic [1:0] 		r_ifc_level;
   logic 		t_iwalk_start, t_ifc_use;
   wire 		w_ifc_hit = r_ifc_valid & (r_ifc_vpn == r_cache_pc[31:12]);
   /* this fetch faults: a cached walk fault for its page, no execute permission,
    * or a device-space page */
   wire 		w_ifault = r_req & ((w_itlb_miss1 & w_ifc_hit) | w_iperm_fault | w_idev_fault);
   assign page_walk_req_valid = r_iwalk_req;
   assign page_walk_req_va = r_iwalk_va;

   always_comb
     begin
	n_iwalk_busy = r_iwalk_busy;
	n_iwalk_req = 1'b0;
	n_iwalk_va = r_iwalk_va;
	/* a cached walk fault is only for the fetch that caused the walk: any fetch
	 * restart (trap, rett, mispredict) drops it, else a fault seen on a
	 * speculative path -- e.g. fetching a trap handler's return target before
	 * the handler has fixed the PTE -- traps a later, correct fetch */
	n_ifc_valid = r_ifc_valid & !t_ifc_use & !restart_valid;
	n_iwalk_stale = (r_iwalk_stale | (r_iwalk_busy & restart_valid)) & r_iwalk_busy;
	t_itlb_replace = 1'b0;
	if(t_iwalk_start)
	  begin
	     n_iwalk_busy = 1'b1;
	     n_iwalk_req = 1'b1;
	     n_iwalk_va = r_miss_pc[31:0];
	     n_ifc_valid = 1'b0;
	     n_iwalk_stale = 1'b0;
	  end
	if(page_walk_rsp_valid)
	  begin
	     n_iwalk_busy = 1'b0;
	     t_itlb_replace = !page_walk_rsp.fault;
	     n_ifc_valid = page_walk_rsp.fault & !r_iwalk_stale & !restart_valid;
	     n_iwalk_stale = 1'b0;
	  end
     end // always_comb

   always_ff@(posedge clk)
     begin
	r_iwalk_busy <= reset ? 1'b0 : n_iwalk_busy;
	r_iwalk_req <= reset ? 1'b0 : n_iwalk_req;
	r_ifc_valid <= reset ? 1'b0 : n_ifc_valid;
	r_iwalk_stale <= reset ? 1'b0 : n_iwalk_stale;
	r_iwalk_va <= n_iwalk_va;
	r_iw_done <= reset ? 1'b0 : (page_walk_rsp_valid & r_iw_mine);
	if(page_walk_rsp_valid)
	  begin
	     r_ifc_vpn <= r_iwalk_va[31:12];
	     r_ifc_ft <= page_walk_rsp.ft;
	     r_ifc_level <= page_walk_rsp.level;
	  end
     end // always_ff@ (posedge clk)
   
   wire w_hit0 = r_valid_out0 & (r_tag_out0 == w_tlb_pc[(`PA_WIDTH-1):TAG_LSB]);
   wire w_hit1 = r_valid_out1 & (r_tag_out1 == w_tlb_pc[(`PA_WIDTH-1):TAG_LSB]);
   always_comb
     begin
	t_array_out = w_hit1 ? r_array_out1 : r_array_out0;
     end
   //always@(negedge clk)
   //begin
   //if(r_req)
   //begin
   //$display("w_tlb_pc %x, hit %b, r_cache_tag %x",
   //w_tlb_pc[31:IDX_STOP], w_hit, r_cache_tag);
   //
   //
   //end
   //end
   /* ---- predictor stage: the fetch block for r_bp_pc ---- */
   always_comb
     begin
	t_bp_slot = r_bp_pc[3:2];
	/* per slot from the block's start: a BTB hit (a control transfer), and a
	 * predicted-TAKEN one (a conditional predicted not taken does not end the block) */
	for(integer b = 0; b < 4; b = b + 1)
	  begin
	     t_bp_tcb[b] = (b[1:0] >= t_bp_slot) && (t_btb_pd[4*b +: 4] != 4'd0) &&
			   !((t_btb_pd[4*b +: 4] == 4'd1) && !t_pred_vec[b]);
	  end
	t_bp_taken = |t_bp_tcb;
	t_bp_end = 2'd3;
	for(integer b = 3; b >= 0; b = b - 1)
	  begin
	     if(t_bp_tcb[b])
	       begin
		  t_bp_end = b[1:0];
	       end
	  end
	for(integer b = 0; b < 4; b = b + 1)
	  begin
	     t_bp_br[b] = (b[1:0] >= t_bp_slot) && (b[1:0] <= t_bp_end) && t_btb_hit[b];
	  end
	t_bp_pd = select_pd(t_btb_pd, t_bp_end);
	t_bp_call_pc = {r_bp_pc[`M_WIDTH-1:4], t_bp_end, 2'b00};
	t_bp_call = t_bp_taken && (t_bp_pd == 4'd5);
	t_bp_ret = t_bp_taken && (t_bp_pd == 4'd7);
	/* targets: the BTB entry; a return the return stack; an indirect the ITT on a hit */
	t_bp_target = t_btb_tgt[t_bp_end];
	if(t_bp_pd == 4'd7)
	  begin
	     t_bp_target = r_spec_return_stack[r_spec_rs_tos + 'd1];
	  end
	else if((t_bp_pd == 4'd4) && t_itt_hit)
	  begin
	     t_bp_target = r_itt_out[`M_WIDTH-1:0];
	  end
	t_bp_seq = {r_bp_pc[`M_WIDTH-1:4] + (`M_WIDTH-4)'(1), 4'd0};
	t_bp_next = t_bp_taken ? t_bp_target : t_bp_seq;
	/* history: a 1 per predicted-taken block (taken-path history).  Measured
	 * against the old fetch-group history (a bit per group whose head was a BTB
	 * hit): a bit per transfer in the block, not-taken ones included, took bp_loops
	 * from 268 to 583 conditional mispredicts; taken-only is 305 there and level
	 * with the old elsewhere.  The retired history (n_arch_gbl_hist) is unchanged. */
	t_bp_hist = t_bp_taken ? {r_spec_gbl_hist[`GBL_HIST_LEN-2:0], 1'b1} : r_spec_gbl_hist;

	t_ftq_cnt = r_ftq_tail - r_ftq_head;
	t_ftq_full = (t_ftq_cnt == N_FTQ);
	/* a restart or flush is coming: the FTQ is about to be cleared */
	t_bp_kill = restart_valid | r_restart_req | flush_req | r_flush_req | flush_line_req | r_fline_req;
	t_bp_push = r_bp_active & r_bp_req & !t_ftq_full & !t_bp_kill;
	/* this cycle's lookup: the next line behind a not-taken block, the same pc again
	 * when the FTQ is full, nothing behind a taken block (its target is looked up
	 * next cycle, from r_bp_next_pc) */
	n_bp_req = 1'b0;
	n_bp_pc = r_bp_next_pc;
	t_bp_replay = r_bp_active & !t_bp_kill & r_bp_req & t_ftq_full;
	t_bp_lhist = t_bp_replay ? r_bp_lhist : r_spec_gbl_hist;
	if(r_bp_active & !t_bp_kill)
	  begin
	     if(!r_bp_req)
	       begin
		  n_bp_req = 1'b1;
	       end
	     else if(t_ftq_full)
	       begin
		  n_bp_req = 1'b1;
		  n_bp_pc = r_bp_pc;
	       end
	     else if(!t_bp_taken)
	       begin
		  n_bp_req = 1'b1;
		  n_bp_pc = t_bp_seq;
	       end
	  end
     end // always_comb

   always_comb
     begin
	n_bp_active = r_bp_active;
	n_bp_next_pc = r_bp_next_pc;
	if(n_restart_ack)
	  begin
	     n_bp_active = 1'b1;
	     n_bp_next_pc = restart_pc;
	  end
	else if(t_clear_fq)
	  begin
	     n_bp_active = 1'b0;
	  end
	else if(t_bp_push)
	  begin
	     n_bp_next_pc = t_bp_next;
	  end
     end

   /* ---- the FTQ, and the fetch stage's view of it ---- */
   always_comb
     begin
	t_ftq_h0 = r_ftq_head[`LG_FTQ_ENTRIES-1:0];
	t_ftq_h1 = r_ftq_head[`LG_FTQ_ENTRIES-1:0] + 'd1;
	t_h_valid = (t_ftq_cnt != 'd0) | t_bp_push;
	t_h_end = r_ftq_end[t_ftq_h0];
	t_h_taken = r_ftq_taken[t_ftq_h0];
	t_h_next = r_ftq_next[t_ftq_h0];
	t_h_bpu = r_ftq_bpu[t_ftq_h0];
	if(t_ftq_cnt == 'd0)
	  begin
	     /* bypass: the block the predictor pushes this cycle */
	     t_h_end = t_bp_end;
	     t_h_taken = t_bp_taken;
	     t_h_next = t_bp_next;
	     t_h_bpu = r_bpu_idx;
	  end
	/* the next block to start (no block being fetched), and the one after the head */
	t_s0_valid = 1'b1;
	t_s0_pc = r_ftq_pc[t_ftq_h0];
	t_s1_valid = 1'b1;
	t_s1_pc = r_ftq_pc[t_ftq_h1];
	if(t_ftq_cnt == 'd0)
	  begin
	     t_s0_valid = t_bp_push | n_bp_req;
	     t_s0_pc = t_bp_push ? r_bp_pc : n_bp_pc;
	     t_s1_valid = t_bp_push & n_bp_req;
	     t_s1_pc = n_bp_pc;
	  end
	else if(t_ftq_cnt == 'd1)
	  begin
	     t_s1_valid = t_bp_push | n_bp_req;
	     t_s1_pc = t_bp_push ? r_bp_pc : n_bp_pc;
	  end
     end // always_comb

   always_ff@(posedge clk)
     begin
	if(t_bp_push)
	  begin
	     r_ftq_pc[r_ftq_tail[`LG_FTQ_ENTRIES-1:0]] <= r_bp_pc;
	     r_ftq_end[r_ftq_tail[`LG_FTQ_ENTRIES-1:0]] <= t_bp_end;
	     r_ftq_taken[r_ftq_tail[`LG_FTQ_ENTRIES-1:0]] <= t_bp_taken;
	     r_ftq_next[r_ftq_tail[`LG_FTQ_ENTRIES-1:0]] <= t_bp_next;
	     r_ftq_bpu[r_ftq_tail[`LG_FTQ_ENTRIES-1:0]] <= r_bpu_idx;
	  end
     end

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_ftq_head <= 'd0;
	     r_ftq_tail <= 'd0;
	     r_bp_active <= 1'b0;
	     r_bp_req <= 1'b0;
	     r_bp_pc <= 'd0;
	     r_bp_next_pc <= 'd0;
	  end
	else
	  begin
	     r_ftq_head <= t_clear_fq ? 'd0 : (t_ftq_pop ? r_ftq_head + 'd1 : r_ftq_head);
	     r_ftq_tail <= t_clear_fq ? 'd0 : (t_bp_push ? r_ftq_tail + 'd1 : r_ftq_tail);
	     r_bp_active <= n_bp_active;
	     r_bp_req <= n_bp_req;
	     r_bp_pc <= n_bp_pc;
	     r_bp_next_pc <= n_bp_next_pc;
	  end
	r_bp_lhist <= t_bp_lhist;
     end // always_ff@ (posedge clk)

   /* ---- fetch stage ---- */
   always_comb
     begin
	n_miss_pc = r_miss_pc;
	n_fill_way = r_fill_way;
	n_cache_pc = 'd0;
	n_state = r_state;
	n_restart_ack = 1'b0;
	n_flush_req = r_flush_req | flush_req;
	n_fline_req = r_fline_req | flush_line_req;
	n_fline_idx = flush_line_req ? flush_line_idx : r_fline_idx;
	n_fline_one = r_fline_one;
	n_fline_complete = 1'b0;
	n_flush_complete = 1'b0;
	t_cache_idx = 'd0;
	t_cache_tag = 'd0;
	n_req = 1'b0;
	n_mem_req_valid = 1'b0;
	n_mem_req_addr = r_mem_req_addr;
	n_mem_req_cacheable = r_mem_req_cacheable;
	
	n_iw_mine = r_iw_mine;
	n_ihold = r_ihold;
	t_iwalk_start = 1'b0;
	t_ifc_use = 1'b0;
	n_restart_req = restart_valid | r_restart_req;

	/* an itlb miss or fault: no cache hit/miss (WAIT_FOR_TLB walks, or the
	 * fetch is pushed as an instruction_access_exception) */
	if(w_itlb_miss1 || w_iperm_fault)
	  begin
	     t_miss = 1'b0;
	     t_hit  = 1'b0;
	  end
	else
	  begin
	     t_miss = r_req & !(w_hit0 | w_hit1);
	     t_hit  = r_req & (w_hit0 | w_hit1);
	  end

	t_insn_idx = r_cache_pc[WORD_STOP-1:WORD_START];
	t_insn_data  = select_cl32(t_array_out, t_insn_idx);
	t_insn_data2 = select_cl32(t_array_out, t_insn_idx + 2'd1);

	/* r_cache_pc is the head block's next insn: push it and the one after while
	 * the block lasts, then start the next block */
	t_fe_have = r_req & t_h_valid;
	t_fe_rem = t_h_end - t_insn_idx;
	t_fe_two = (t_fe_rem != 2'd0) && !fq_full2 && (r_cache_pc[1:0] == 2'b00);
	t_fe_done = t_fe_two ? (t_fe_rem == 2'd1) : (t_fe_rem == 2'd0);
	
	t_clear_fq = 1'b0;
	t_push_insn = 1'b0;
	t_push_insn2 = 1'b0;
	t_ftq_pop = 1'b0;
	t_init_pht = 1'b0;
	n_init_pht_idx = r_init_pht_idx;
	
	case(r_state)
	  INITIALIZE:
	    begin
	       n_state = INIT_PHT;
	    end
	  INIT_PHT:
	    begin
	       t_init_pht = 1'b1;
	       n_init_pht_idx = r_init_pht_idx + 'd1;
	       if(r_init_pht_idx == (PHT_ENTRIES-1))
		 begin
		    n_state = FLUSH_CACHE;	       
		    t_cache_idx = 0;
		 end
	    end
	  IDLE:
	    begin
	       if(n_restart_req)
		 begin
		    n_restart_ack = 1'b1;
		    n_restart_req = 1'b0;
		    n_state = ACTIVE;
		    t_clear_fq = 1'b1;
		 end
	    end	  
	  ACTIVE:
	    begin
	       if(n_flush_req)
		 begin
		    n_flush_req = 1'b0;
		    t_clear_fq = 1'b1;
		    n_state = FLUSH_CACHE;
		    t_cache_idx = 0;
		 end
	       else if(n_fline_req)
		 begin
		    n_fline_req = 1'b0;
		    t_clear_fq = 1'b1;
		    n_state = FLUSH_CACHE;
		    t_cache_idx = n_fline_idx;
		    n_fline_one = 1'b1;
		 end
	       else if(n_restart_req)
		 begin
		    n_restart_ack = 1'b1;
		    n_restart_req = 1'b0;
		    n_state = ACTIVE;
		    t_clear_fq = 1'b1;
		 end // if (n_restart_req)
	       else if(!t_fe_have)
		 begin
		    /* nothing being fetched: start the next block */
		    n_cache_pc = t_s0_pc;
		    n_req = t_s0_valid;
		 end
	       else if(w_itlb_miss1 && !w_ifc_hit)
		 begin
		    /* itlb miss: walk in WAIT_FOR_TLB, then re-present the fetch */
		    n_miss_pc = r_cache_pc;
		    n_iw_mine = 1'b0;
		    n_state = WAIT_FOR_TLB;
		 end
	       else if((r_cache_pc[1:0] != 2'b00) || w_ifault)
		 begin
		    if(fq_full)
		      begin
			 n_miss_pc = r_cache_pc;
			 n_state = WAIT_FOR_NOT_FULL;
		      end
		    else if(r_cache_pc[1:0] != 2'b00)
		      begin
			 /* a misaligned pc is pushed (alone) to fault in the core */
			 t_push_insn = 1'b1;
			 t_ftq_pop = t_fe_done;
			 n_cache_pc = t_fe_done ? t_s1_pc : r_cache_pc + 'd4;
			 n_req = t_fe_done ? t_s1_valid : 1'b1;
		      end
		    else
		      begin
			 /* instruction_access_exception: push the faulting fetch alone and
			  * fetch nothing more until the trap restarts us */
			 t_push_insn = 1'b1;
			 t_ifc_use = w_itlb_miss1;
			 n_miss_pc = r_cache_pc;
			 n_ihold = 1'b1;
			 n_state = WAIT_FOR_TLB;
		      end
		 end
	       else if(t_miss)
		 begin
		    n_state = INJECT_RELOAD;
		    n_mem_req_addr = {w_tlb_pc[`PA_WIDTH-1:`LG_L1D_CL_LEN],
				      {`LG_L1D_CL_LEN{1'b0}}};
		    n_mem_req_cacheable = !w_itlb_cm[1];
		    n_mem_req_valid = 1'b1;
		    n_miss_pc = r_cache_pc;
		    /* victim: an invalid way first, else the set's LRU way */
		    n_fill_way = !r_valid_out0 ? 1'b0 : !r_valid_out1 ? 1'b1 : r_lru_out;
		 end
	       else if(fq_full)
		 begin
		    n_miss_pc = r_cache_pc;
		    n_state = WAIT_FOR_NOT_FULL;
		 end
	       else
		 begin
		    /* hit: one or two insns of the block; the next read is the rest of
		     * the block, else the next block */
		    t_push_insn = !t_fe_two;
		    t_push_insn2 = t_fe_two;
		    t_ftq_pop = t_fe_done;
		    n_cache_pc = t_fe_done ? t_s1_pc : (r_cache_pc + (t_fe_two ? 'd8 : 'd4));
		    n_req = t_fe_done ? t_s1_valid : 1'b1;
		 end
	       if(n_state == ACTIVE && !t_clear_fq)
		 begin
		    t_cache_idx = n_cache_pc[IDX_STOP-1:IDX_START];
		    t_cache_tag = N_TAG_BITS'(n_cache_pc[(`M_WIDTH-1):TAG_LSB]);
		 end
	    end
	  INJECT_RELOAD:
	    begin
	       if(mem_rsp_valid)
		 begin
		    n_state = RELOAD_TURNAROUND;
		 end
	    end
	  RELOAD_TURNAROUND:
	    begin
	       t_cache_idx = r_miss_pc[IDX_STOP-1:IDX_START];
	       t_cache_tag = N_TAG_BITS'(r_miss_pc[(`M_WIDTH-1):TAG_LSB]);
	       if(n_flush_req)
		 begin
		    n_flush_req = 1'b0;
		    t_clear_fq = 1'b1;
		    n_state = FLUSH_CACHE;
		    t_cache_idx = 0;
		 end
	       else if(n_fline_req)
		 begin
		    n_fline_req = 1'b0;
		    t_clear_fq = 1'b1;
		    n_state = FLUSH_CACHE;
		    t_cache_idx = n_fline_idx;
		    n_fline_one = 1'b1;
		 end
	       else if(n_restart_req)
		 begin
		    n_restart_ack = 1'b1;
		    n_restart_req = 1'b0;
		    n_state = ACTIVE;
		    t_clear_fq = 1'b1;
		 end // if (n_restart_req)
	       else if(!fq_full)
		 begin
		    /* accessed with this address */
		    n_cache_pc = r_miss_pc;
		    n_req = 1'b1;
		    n_state = ACTIVE;
		 end
	    end
	  FLUSH_CACHE:
	    begin
	       if(r_fline_one)
		 begin
		    /* per-line invalidate: this cycle cleared set r_cache_idx (both ways) */
		    n_fline_one = 1'b0;
		    n_fline_complete = 1'b1;
		    n_state = IDLE;
		 end
	       else if(r_cache_idx == (L1I_NUM_SETS-1))
		 begin
		    //$display("REQ FLUSHING COMPLETE at %d", r_cycle);
		    n_flush_complete = 1'b1;
		    n_state = IDLE;
		 end
	       t_cache_idx = r_cache_idx + 'd1;
	    end
	  WAIT_FOR_NOT_FULL:
	    begin
	       t_cache_idx = r_miss_pc[IDX_STOP-1:IDX_START];
	       t_cache_tag = N_TAG_BITS'(r_miss_pc[(`M_WIDTH-1):TAG_LSB]);
	       n_cache_pc = r_miss_pc;
	       if(!fq_full)
		 begin
		    n_req = 1'b1;
		    n_state = ACTIVE;
		 end
	       else if(n_flush_req)
		 begin
		    n_flush_req = 1'b0;
		    t_clear_fq = 1'b1;
		    n_state = FLUSH_CACHE;
		    t_cache_idx = 0;		    
		 end
	       else if(n_fline_req)
		 begin
		    n_fline_req = 1'b0;
		    t_clear_fq = 1'b1;
		    n_state = FLUSH_CACHE;
		    t_cache_idx = n_fline_idx;
		    n_fline_one = 1'b1;
		 end
	       else if(n_restart_req)
		 begin
		    n_restart_ack = 1'b1;
		    n_restart_req = 1'b0;
		    n_req = 1'b0;
		    n_state = ACTIVE;
		    t_clear_fq = 1'b1;
		 end // if (n_restart_req)
	    end
	  WAIT_FOR_TLB:
	    begin
	       /* an itlb miss: walk for r_miss_pc (after any walk left over from
		* before a restart has answered), then re-present it the cycle after
		* the response, when the itlb holds the entry.  Or (r_ihold) a faulting
		* fetch went out: wait for the restart. */
	       if(n_flush_req)
		 begin
		    n_flush_req = 1'b0;
		    t_clear_fq = 1'b1;
		    n_state = FLUSH_CACHE;
		    t_cache_idx = 0;
		    n_iw_mine = 1'b0;
		    n_ihold = 1'b0;
		 end
	       else if(n_fline_req)
		 begin
		    n_fline_req = 1'b0;
		    t_clear_fq = 1'b1;
		    n_state = FLUSH_CACHE;
		    t_cache_idx = n_fline_idx;
		    n_fline_one = 1'b1;
		    n_iw_mine = 1'b0;
		    n_ihold = 1'b0;
		 end
	       else if(n_restart_req)
		 begin
		    n_restart_ack = 1'b1;
		    n_restart_req = 1'b0;
		    n_state = ACTIVE;
		    t_clear_fq = 1'b1;
		    n_iw_mine = 1'b0;
		    n_ihold = 1'b0;
		 end
	       else if(r_ihold)
		 begin
		 end
	       else if(r_iw_done)
		 begin
		    t_cache_idx = r_miss_pc[IDX_STOP-1:IDX_START];
		    t_cache_tag = N_TAG_BITS'(r_miss_pc[(`M_WIDTH-1):TAG_LSB]);
		    n_cache_pc = r_miss_pc;
		    n_req = 1'b1;
		    n_iw_mine = 1'b0;
		    n_state = ACTIVE;
		 end
	       else if(!r_iw_mine && !r_iwalk_busy)
		 begin
		    t_iwalk_start = 1'b1;
		    n_iw_mine = 1'b1;
		 end
	    end
	  default:
	    begin
	    end
	endcase // case (r_state)
     end // always_comb

   always_comb
     begin
	n_cache_accesses = r_cache_accesses;
	n_cache_hits = r_cache_hits;	
	if(t_hit)
	  begin
	     n_cache_hits = r_cache_hits + 'd1;
	  end
	if(r_req)
	  begin
	     n_cache_accesses = r_cache_accesses + 'd1;
	  end
     end
   
   always_comb
     begin
	t_insn.data = t_insn_data;
	t_insn.misaligned  = r_req & (r_cache_pc[1:0] != 2'b00);
	t_insn.tlb_miss    = w_ifault & (r_cache_pc[1:0] == 2'b00);
	t_insn.bad_va      = 1'b0;
	t_insn.mmu.fault   = w_ifault;
	t_insn.mmu.ft      = w_itlb_miss1 ? r_ifc_ft :
			     (!psr_s && (w_itlb_acc[2:1] == 2'b11)) ? FT_PRIVILEGE : FT_PROTECTION;
	t_insn.mmu.level   = w_itlb_miss1 ? r_ifc_level : w_itlb_level;
	t_insn.mmu.at      = {1'b0, 1'b1, psr_s};
	t_insn.pc = r_cache_pc;
	/* the block's prediction: its last slot is the predicted-taken transfer */
	t_insn.pred_target = t_h_next;
	t_insn.pred = t_h_taken && (t_insn_idx == t_h_end);
	t_insn.bpu_idx = t_h_bpu;
`ifdef	ENABLE_CYCLE_ACCOUNTING
	t_insn.fetch_cycle = r_cycle;
`endif
	t_insn2.data = t_insn_data2;
	t_insn2.misaligned = 1'b0;
	t_insn2.tlb_miss = 1'b0;
	t_insn2.bad_va = 1'b0;
	t_insn2.mmu = '0;
	t_insn2.pc = r_cache_pc + 'd4;
	t_insn2.pred_target = t_h_next;
	t_insn2.pred = t_h_taken && ((t_insn_idx + 2'd1) == t_h_end);
	/* same block (16B line) as slot 0 -> SAME bpu entry (the slot is
	 * disambiguated at retire by branch_pc[3:2]) */
	t_insn2.bpu_idx = t_h_bpu;
`ifdef	ENABLE_CYCLE_ACCOUNTING
	t_insn2.fetch_cycle = r_cycle;
`endif
     end // always_comb
   
   logic t_wr_valid_ram_en0, t_wr_valid_ram_en1, t_valid_ram_value;
   logic [`LG_L1I_NUM_SETS-1:0] t_valid_ram_idx;

   
   compute_pht_idx cpi0 (.pc(n_bp_pc), .idx(n_pht_idx));

   always_comb
     begin
	t_pred_vec = {r_pht_out_vec[7], r_pht_out_vec[5], r_pht_out_vec[3], r_pht_out_vec[1]};
	/* tagged table: index/tag from the same pc + history the PHT index uses, so the
	 * registered read lines up with r_bp_pc.  Fold is written for 16b history,
	 * 10b index, 9b tag. */
	t_t1_n_idx = n_bp_pc[`LG_TAGE_SZ+3:4] ^ t_bp_lhist[9:0] ^ {4'd0, t_bp_lhist[15:10]};
	t_btb_n_idx = n_bp_pc[`LG_BTB_SZ+3:4];
	/* mini-ITTAGE: word pc ^ the newest 16 history bits (as T1), separate tag fold */
	t_itt_n_idx = n_bp_pc[`LG_ITT_SZ+1:2] ^ t_bp_lhist[7:0] ^ t_bp_lhist[15:8];
	t_itt_n_tag = n_bp_pc[`LG_ITT_SZ+`ITT_TAG_W+1:`LG_ITT_SZ+2] ^ t_bp_lhist[15:7] ^ {t_bp_lhist[6:0], 2'd0};
	t_t1_n_tag = n_bp_pc[`LG_TAGE_SZ+`TAGE_TAG_W+3:`LG_TAGE_SZ+4] ^ t_bp_lhist[15:7] ^
		     {t_bp_lhist[6:0], 2'd0};
	/* T2 folds all 48 history bits (5 index chunks, 6 tag chunks, offset) */
	t_t2_n_idx = n_bp_pc[`LG_TAGE_SZ+3:4] ^ t_bp_lhist[9:0] ^ t_bp_lhist[19:10] ^
		     t_bp_lhist[29:20] ^ t_bp_lhist[39:30] ^ {2'd0, t_bp_lhist[47:40]};
	t_t2_n_tag = n_bp_pc[`LG_TAGE_SZ+`TAGE_TAG_W+3:`LG_TAGE_SZ+4] ^ t_bp_lhist[47:39] ^
		     t_bp_lhist[38:30] ^ t_bp_lhist[29:21] ^ t_bp_lhist[20:12] ^
		     t_bp_lhist[11:3] ^ {t_bp_lhist[2:0], 6'd0};
	t_t1_hit = r_t1_out[16] && (r_t1_out[15:7] == r_t1_tag);
	t_t2_hit = r_t2_out[16] && (r_t2_out[15:7] == r_t2_tag);
	if(t_t1_hit)
	  begin
	     t_pred_vec[r_t1_out[6:5]] = r_t1_out[4];
	  end
	/* longest matching history wins its slot */
	if(t_t2_hit)
	  begin
	     t_pred_vec[r_t2_out[6:5]] = r_t2_out[4];
	  end
     end

   

   always_comb
     begin
	t_retire_pht_idx = r_bpu_tbl[branch_bpu_idx];
     end

   
   always_comb
     begin
	t_wr_valid_ram_en0 = (mem_rsp_valid && !r_fill_way) || r_state == FLUSH_CACHE || t_binv_fire;
	t_wr_valid_ram_en1 = (mem_rsp_valid && r_fill_way) || r_state == FLUSH_CACHE || t_binv_fire;
	t_valid_ram_value = (r_state != FLUSH_CACHE) && !t_binv_fire;
	t_valid_ram_idx = mem_rsp_valid ? r_miss_pc[IDX_STOP-1:IDX_START] :
			  t_binv_fire ? t_binv_va[IDX_STOP-1:IDX_START] : r_cache_idx;
     end

      
     // always_ff@(negedge clk)
     //   begin
     // 	  if((t_push_insn | t_push_insn2 | t_push_insn3 | t_push_insn4) && (t_pd != 'd0))
     // 	    begin
     // 	       $display("spec %x : cycle %d n_pht_idx = %d, hist = %b, pred = %b",
     // 			t_insn.pc, r_cycle, t_insn.pht_idx, r_last_spec_gbl_hist, t_insn.pred);
     // 	    end
     // 	  if(branch_pc_valid)
     // 	    begin
     // 	       $display("arch %x : cycle %d n_pht_idx = %d, hist = %b, took branch %b, mispred %b, comp_pht %d", 
     // 			branch_pc, r_cycle, branch_pht_idx, n_arch_gbl_hist, took_branch, branch_fault, t_retire_pht_idx);
     // 	    end
     //   end
   
   always_comb
     begin
	/* read-modify-write: the retiring branch updates only ITS 2-bit field and the
	 * other three counters in the entry are written back unchanged. */
	t_pht_old = (r_pht_update_slot == 2'd0) ? r_pht_update_out[1:0] :
		    (r_pht_update_slot == 2'd1) ? r_pht_update_out[3:2] :
		    (r_pht_update_slot == 2'd2) ? r_pht_update_out[5:4] :
		    r_pht_update_out[7:6];
	t_pht_val = t_pht_old;
	t_do_pht_wr = r_pht_update;

	case(t_pht_old)
	  2'd0:
	    begin
	       if(r_take_br)
		 begin
		    t_pht_val =  2'd1;
		 end
	       else
		 begin
		    t_do_pht_wr = 1'b0;
		 end
	    end
	  2'd1:
	    begin
	       t_pht_val = r_take_br ? 2'd2 : 2'd0;
	    end
	  2'd2:
	    begin
	       t_pht_val = r_take_br ? 2'd3 : 2'd1;
	    end
	  2'd3:
	    begin
	       if(!r_take_br)
		 begin
		    t_pht_val = 2'd2;
		 end
	       else
		 begin
		    t_do_pht_wr = 1'b0;
		 end
	    end
	endcase // case (t_pht_old)

	/* splice the updated counter back into its slot, leaving the other three */
	t_pht_val_vec = (r_pht_update_slot == 2'd0) ? {r_pht_update_out[7:2], t_pht_val} :
			(r_pht_update_slot == 2'd1) ? {r_pht_update_out[7:4], t_pht_val, r_pht_update_out[1:0]} :
			(r_pht_update_slot == 2'd2) ? {r_pht_update_out[7:6], t_pht_val, r_pht_update_out[3:0]} :
			{t_pht_val, r_pht_update_out[5:0]};
	/* tagged-table update, from the fetch-time copies of the entries (blind writes:
	 * no read at retire).  Provider = the longest table that hit for this branch's
	 * slot (T2, then T1), else the bimodal; alt = the next shorter one.  Only the
	 * provider trains.  A provider mispredict allocates in the first longer table
	 * whose entry is free (!valid || u == 0), else ages every longer candidate. */
	t_t2_provider = r_t2u_hit && (r_t2u_ent[6:5] == r_pht_update_slot);
	t_t1_provider = !t_t2_provider && r_t1u_hit && (r_t1u_ent[6:5] == r_pht_update_slot);
	t_t1_free = !r_t1u_ent[16] || (r_t1u_ent[1:0] == 2'd0);
	t_t2_free = !r_t2u_ent[16] || (r_t2u_ent[1:0] == 2'd0);
	t_prov_pred = t_t2_provider ? r_t2u_ent[4] : t_t1_provider ? r_t1u_ent[4] : t_pht_old[1];
	t_alt_pred = (t_t2_provider && r_t1u_hit && (r_t1u_ent[6:5] == r_pht_update_slot)) ? r_t1u_ent[4] :
		     t_pht_old[1];
	t_t1_ctr = r_t1u_ent[4:2];
	t_t1_u = r_t1u_ent[1:0];
	t_t2_ctr = r_t2u_ent[4:2];
	t_t2_u = r_t2u_ent[1:0];
	t_t1_wr = 1'b0;
	t_t2_wr = 1'b0;
	t_t1_wr_data = r_t1u_ent;
	t_t2_wr_data = r_t2u_ent;
	if(t_init_pht)
	  begin
	     t_t1_wr = 1'b1;
	     t_t1_wr_data = 'd0;
	     t_t2_wr = 1'b1;
	     t_t2_wr_data = 'd0;
	  end
	else if(r_pht_update)
	  begin
	     /* train the provider */
	     if(t_t2_provider)
	       begin
		  t_do_pht_wr = 1'b0;
		  t_t2_ctr = r_take_br ? ((t_t2_ctr == 3'd7) ? 3'd7 : t_t2_ctr + 3'd1) :
			     ((t_t2_ctr == 3'd0) ? 3'd0 : t_t2_ctr - 3'd1);
		  if((t_prov_pred == r_take_br) && (t_prov_pred != t_alt_pred) && (t_t2_u != 2'd3))
		    begin
		       t_t2_u = t_t2_u + 2'd1;
		    end
		  t_t2_wr = 1'b1;
		  t_t2_wr_data = {1'b1, r_t2u_ent[15:7], r_t2u_ent[6:5], t_t2_ctr, t_t2_u};
	       end
	     else if(t_t1_provider)
	       begin
		  t_do_pht_wr = 1'b0;
		  t_t1_ctr = r_take_br ? ((t_t1_ctr == 3'd7) ? 3'd7 : t_t1_ctr + 3'd1) :
			     ((t_t1_ctr == 3'd0) ? 3'd0 : t_t1_ctr - 3'd1);
		  if((t_prov_pred == r_take_br) && (t_prov_pred != t_alt_pred) && (t_t1_u != 2'd3))
		    begin
		       t_t1_u = t_t1_u + 2'd1;
		    end
		  t_t1_wr = 1'b1;
		  t_t1_wr_data = {1'b1, r_t1u_ent[15:7], r_t1u_ent[6:5], t_t1_ctr, t_t1_u};
	       end
	     /* provider mispredicted: allocate in a longer table */
	     if(t_prov_pred != r_take_br)
	       begin
		  if(!t_t2_provider && !t_t1_provider)
		    begin
		       /* bimodal provided: candidates T1 then T2 */
		       if(t_t1_free)
			 begin
			    t_t1_wr = 1'b1;
			    t_t1_wr_data = {1'b1, r_t1u_tag, r_pht_update_slot, r_take_br ? 3'd4 : 3'd3, 2'd0};
			 end
		       else if(t_t2_free)
			 begin
			    t_t2_wr = 1'b1;
			    t_t2_wr_data = {1'b1, r_t2u_tag, r_pht_update_slot, r_take_br ? 3'd4 : 3'd3, 2'd0};
			 end
		       else
			 begin
			    t_t1_wr = 1'b1;
			    t_t1_wr_data = {r_t1u_ent[16:2], r_t1u_ent[1:0] - 2'd1};
			    t_t2_wr = 1'b1;
			    t_t2_wr_data = {r_t2u_ent[16:2], r_t2u_ent[1:0] - 2'd1};
			 end
		    end
		  else if(t_t1_provider)
		    begin
		       /* T1 provided: the only longer candidate is T2 */
		       t_t2_wr = 1'b1;
		       if(t_t2_free)
			 begin
			    t_t2_wr_data = {1'b1, r_t2u_tag, r_pht_update_slot, r_take_br ? 3'd4 : 3'd3, 2'd0};
			 end
		       else
			 begin
			    t_t2_wr_data = {r_t2u_ent[16:2], r_t2u_ent[1:0] - 2'd1};
			 end
		    end
	       end
	  end
     end
   
   always_comb
     begin
	/* one bpu table entry per predicted block, at its FTQ push */
	t_bpu_alloc = t_bp_push;
     end

   always_ff@(posedge clk)
     begin
	if(t_bpu_alloc)
	  begin
	     r_bpu_tbl[r_bpu_idx] <= r_pht_idx;
	     r_bpu_itt_idx[r_bpu_idx] <= r_itt_idx;
	     r_bpu_itt_tag[r_bpu_idx] <= r_itt_tag;
	     r_bpu_itt_hit[r_bpu_idx] <= t_itt_hit;
	     r_bpu_itt_ent[r_bpu_idx] <= r_itt_out;
	     r_bpu_t1_idx[r_bpu_idx] <= r_t1_idx;
	     r_bpu_t1_tag[r_bpu_idx] <= r_t1_tag;
	     r_bpu_t1_hit[r_bpu_idx] <= t_t1_hit;
	     r_bpu_t1_ent[r_bpu_idx] <= r_t1_out;
	     r_bpu_t2_idx[r_bpu_idx] <= r_t2_idx;
	     r_bpu_t2_tag[r_bpu_idx] <= r_t2_tag;
	     r_bpu_t2_hit[r_bpu_idx] <= t_t2_hit;
	     r_bpu_t2_ent[r_bpu_idx] <= r_t2_out;
	  end
     end

   always_ff@(posedge clk)
     begin
	r_t1_idx <= t_t1_n_idx;
	r_t1_tag <= t_t1_n_tag;
	r_t1u_idx <= r_bpu_t1_idx[branch_bpu_idx];
	r_t1u_tag <= r_bpu_t1_tag[branch_bpu_idx];
	r_t1u_hit <= r_bpu_t1_hit[branch_bpu_idx];
	r_t1u_ent <= r_bpu_t1_ent[branch_bpu_idx];
	r_t2_idx <= t_t2_n_idx;
	r_t2_tag <= t_t2_n_tag;
	r_t2u_idx <= r_bpu_t2_idx[branch_bpu_idx];
	r_t2u_tag <= r_bpu_t2_tag[branch_bpu_idx];
	r_t2u_hit <= r_bpu_t2_hit[branch_bpu_idx];
	r_t2u_ent <= r_bpu_t2_ent[branch_bpu_idx];
     end

   ram1r1w #(.WIDTH(T1_W), .LG_DEPTH(`LG_TAGE_SZ)) t1
     (
      .clk(clk),
      .rd_addr(t_t1_n_idx),
      .wr_addr(t_init_pht ? r_init_pht_idx[`LG_TAGE_SZ-1:0] : r_t1u_idx),
      .wr_data(t_t1_wr_data),
      .wr_en(t_t1_wr),
      .rd_data(r_t1_out)
      );

   ram1r1w #(.WIDTH(T1_W), .LG_DEPTH(`LG_TAGE_SZ)) t2
     (
      .clk(clk),
      .rd_addr(t_t2_n_idx),
      .wr_addr(t_init_pht ? r_init_pht_idx[`LG_TAGE_SZ-1:0] : r_t2u_idx),
      .wr_data(t_t2_wr_data),
      .wr_en(t_t2_wr),
      .rd_data(r_t2_out)
      );

   always_ff@(posedge clk)
     begin
	r_bpu_idx <= reset ? 'd0 : (t_bpu_alloc ? r_bpu_idx + 'd1 : r_bpu_idx);
     end

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_pht_idx <= 'd0;
	     r_last_spec_gbl_hist <= 'd0;
	     r_pht_update <= 1'b0;
	     r_pht_update_idx <= 'd0;
	     r_pht_update_slot <= 2'd0;
	     r_take_br <= 1'b0;
	  end
	else
	  begin
	     r_pht_idx <= n_pht_idx;
	     r_last_spec_gbl_hist <= r_spec_gbl_hist;
	     r_pht_update <= branch_pc_valid;
	     r_pht_update_idx <= t_retire_pht_idx;
	     /* which of the 4 packed counters this retiring branch owns */
	     r_pht_update_slot <= branch_pc[3:2];
	     r_take_br <= took_branch;
	  end
     end // always_ff@

`ifdef TOPDOWN
   /* per-cycle fetch group size and why the group ended (top.cc topdown_fetch):
    * 0 full 2, 1 cut at the end of the FTQ block, 5 fetch queue full,
    * 6 FTQ empty (fetch waits on the predictor), 7 miss/tlb/other state,
    * 8 restart/flush redirect */
   import "DPI-C" function void topdown_fetch(input int npush, input int why, input int fq_cnt);
   logic [3:0] t_td_why;
   logic [2:0] t_td_n;
   always_comb
     begin
	t_td_n = t_push_insn2 ? 3'd2 : t_push_insn ? 3'd1 : 3'd0;
	t_td_why = 4'd7;
	if(r_state != ACTIVE)
	  begin
	     t_td_why = 4'd7;
	  end
	else if(t_clear_fq)
	  begin
	     t_td_why = 4'd8;
	  end
	else if(!t_fe_have)
	  begin
	     t_td_why = 4'd6;
	  end
	else if(!t_hit)
	  begin
	     t_td_why = 4'd7;
	  end
	else if(t_td_n == 3'd2)
	  begin
	     t_td_why = 4'd0;
	  end
	else if(fq_full | fq_full2)
	  begin
	     t_td_why = 4'd5;
	  end
	else
	  begin
	     t_td_why = 4'd1;
	  end
     end // always_comb
   always_ff@(negedge clk)
     begin
	if(!reset)
	  begin
	     topdown_fetch({29'd0, t_td_n}, {28'd0, t_td_why},
			   {{(31-`LG_FQ_ENTRIES){1'b0}}, r_fq_tail_ptr - r_fq_head_ptr});
	  end
     end
`endif

`ifdef VERILATOR
   /* BTB statistics, printed at the end of the run: per predicted block, its
    * instructions (lookups) and the BTB hits among them; predicted-taken blocks;
    * per retired control-transfer type, the count and the mispredicts */
   logic [63:0] r_btb_lookups, r_btb_hits, r_btb_redirects;
   logic [63:0] r_bt_retired[7:0];
   logic [63:0] r_bt_mispred[7:0];
   /* decoupled front end: FTQ occupancy per cycle the predictor is running, the
    * predictor blocked by a full FTQ, fetch (ACTIVE) with nothing to fetch, and
    * the I-cache miss cycles (INJECT_RELOAD) in which the predictor still pushed */
   logic [63:0] r_ftq_occ[N_FTQ:0];
   logic [63:0] r_ftq_cycles, r_ftq_blocks, r_ftq_insns, r_bp_full, r_fe_starve, r_fe_bypass;
   logic [63:0] r_miss_cycles, r_miss_bp_push;
   logic [2:0] 	t_bp_ninsn;
   always_comb
     begin
	t_bp_ninsn = {1'b0, t_bp_end} - {1'b0, t_bp_slot} + 3'd1;
     end
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_btb_lookups <= 'd0;
	     r_btb_hits <= 'd0;
	     r_btb_redirects <= 'd0;
	     for(integer i = 0; i < 8; i = i + 1)
	       begin
		  r_bt_retired[i] <= 'd0;
		  r_bt_mispred[i] <= 'd0;
	       end
	     for(integer i = 0; i <= N_FTQ; i = i + 1)
	       begin
		  r_ftq_occ[i] <= 'd0;
	       end
	     r_ftq_cycles <= 'd0;
	     r_ftq_blocks <= 'd0;
	     r_ftq_insns <= 'd0;
	     r_bp_full <= 'd0;
	     r_fe_starve <= 'd0;
	     r_fe_bypass <= 'd0;
	     r_miss_cycles <= 'd0;
	     r_miss_bp_push <= 'd0;
	  end
	else
	  begin
	     if(t_bp_push)
	       begin
		  r_btb_lookups <= r_btb_lookups + {61'd0, t_bp_ninsn};
		  r_btb_hits <= r_btb_hits + {63'd0, t_bp_br[0]} + {63'd0, t_bp_br[1]} +
				{63'd0, t_bp_br[2]} + {63'd0, t_bp_br[3]};
		  r_btb_redirects <= r_btb_redirects + {63'd0, t_bp_taken};
		  r_ftq_blocks <= r_ftq_blocks + 'd1;
		  r_ftq_insns <= r_ftq_insns + {61'd0, t_bp_ninsn};
	       end
	     if(r_bp_active)
	       begin
		  r_ftq_cycles <= r_ftq_cycles + 'd1;
		  r_ftq_occ[t_ftq_cnt] <= r_ftq_occ[t_ftq_cnt] + 'd1;
	       end
	     if(r_bp_active & r_bp_req & t_ftq_full & !t_bp_kill)
	       begin
		  r_bp_full <= r_bp_full + 'd1;
	       end
	     if((r_state == ACTIVE) & !t_fe_have & !t_clear_fq & !n_flush_req & !n_fline_req)
	       begin
		  r_fe_starve <= r_fe_starve + 'd1;
	       end
	     if((r_state == ACTIVE) & t_fe_have & (t_ftq_cnt == 'd0))
	       begin
		  r_fe_bypass <= r_fe_bypass + 'd1;
	       end
	     if(r_state == INJECT_RELOAD)
	       begin
		  r_miss_cycles <= r_miss_cycles + 'd1;
		  r_miss_bp_push <= r_miss_bp_push + {63'd0, t_bp_push};
	       end
	     if(branch_pc_valid)
	       begin
		  r_bt_retired[branch_type] <= r_bt_retired[branch_type] + 'd1;
		  r_bt_mispred[branch_type] <= r_bt_mispred[branch_type] + {63'd0, branch_fault};
	       end
	  end
     end // always_ff@ (posedge clk)
   final
     begin
	$display("[BTB] %0d entries (4 x %0d), %0d tag bits: lookups %0d hits %0d (%0.2f%%), predicted-taken redirects %0d",
		 4 << `LG_BTB_SZ, 1 << `LG_BTB_SZ, `BTB_TAG_W, r_btb_lookups, r_btb_hits,
		 (r_btb_lookups == 0) ? 0.0 : 100.0 * $itor(r_btb_hits) / $itor(r_btb_lookups), r_btb_redirects);
	$display("[BTB] retired cond %0d (mispred %0d), uncond %0d (mispred %0d), call %0d (mispred %0d), ret %0d (mispred %0d), indirect %0d (mispred %0d), false hits %0d",
		 r_bt_retired[BT_COND], r_bt_mispred[BT_COND], r_bt_retired[BT_UNCOND], r_bt_mispred[BT_UNCOND],
		 r_bt_retired[BT_CALL], r_bt_mispred[BT_CALL], r_bt_retired[BT_RET], r_bt_mispred[BT_RET],
		 r_bt_retired[BT_IND], r_bt_mispred[BT_IND],
		 r_bt_retired[BT_NOTBR]);
	$display("[FTQ] %0d entries: %0d blocks pushed (%0.2f insns/block), predictor active %0d cycles, avg occupancy %0.2f",
		 N_FTQ, r_ftq_blocks,
		 (r_ftq_blocks == 0) ? 0.0 : $itor(r_ftq_insns) / $itor(r_ftq_blocks), r_ftq_cycles,
		 (r_ftq_cycles == 0) ? 0.0 : ftq_occ_sum() / $itor(r_ftq_cycles));
	$write("[FTQ] occupancy histogram:");
	for(integer i = 0; i <= N_FTQ; i = i + 1)
	  begin
	     $write(" %0d:%0d", i, r_ftq_occ[i]);
	  end
	$write("\n");
	$display("[FTQ] predictor blocked by full FTQ %0d cycles; fetch starved (FTQ empty, nothing to fetch) %0d cycles; fetch on the FTQ bypass %0d cycles",
		 r_bp_full, r_fe_starve, r_fe_bypass);
	$display("[FTQ] I-cache miss cycles %0d, of which the predictor pushed a block in %0d",
		 r_miss_cycles, r_miss_bp_push);
     end
   function automatic real ftq_occ_sum();
      real acc;
      acc = 0.0;
      for(integer i = 0; i <= N_FTQ; i = i + 1)
	begin
	   acc = acc + $itor(i) * $itor(r_ftq_occ[i]);
	end
      return acc;
   endfunction

   localparam ZP = (64-`M_WIDTH);   
   always_ff@(negedge clk)
     begin
	//$display("%b %b %b %b", t_push_insn, t_push_insn2, t_push_insn3, t_push_insn4);
	record_fetch(t_push_insn ? 32'd1 : 32'd0,
		     t_push_insn2 ? 32'd1 : 32'd0,
		     32'd0,
		     32'd0,
		     {{ZP{1'b0}}, t_insn.pc},
		     {{ZP{1'b0}}, t_insn2.pc},
		     64'd0,
		     64'd0,
		     32'd0,
		     fq_full ? 32'd1 : 32'd0);
	
	
     end
`endif
	  

   ram2r1w #(.WIDTH(8), .LG_DEPTH(`LG_PHT_SZ) ) pht
     (
      .clk(clk),
      .rd_addr0(n_pht_idx),
      .rd_addr1(t_retire_pht_idx),
      .wr_addr(t_init_pht ? r_init_pht_idx : r_pht_update_idx),
      .wr_data(t_init_pht ? 8'b01010101 : t_pht_val_vec),
      .wr_en(t_init_pht || t_do_pht_wr),
      .rd_data0(r_pht_out_vec),
      .rd_data1(r_pht_update_out)
      );
         
   ram1r1w #(.WIDTH(1), .LG_DEPTH(`LG_L1I_NUM_SETS))
   valid_array0 (
	   .clk(clk),
	   .rd_addr(t_cache_idx),
	   .wr_addr(t_valid_ram_idx),
	   .wr_data(t_valid_ram_value),
	   .wr_en(t_wr_valid_ram_en0),
	   .rd_data(r_valid_out0)
	   );

   
   ram1r1w #(.WIDTH(N_TAG_BITS), .LG_DEPTH(`LG_L1I_NUM_SETS))
   tag_array0 (
	   .clk(clk),
	   .rd_addr(t_cache_idx),
	   .wr_addr(r_miss_pc[IDX_STOP-1:IDX_START]),
	   .wr_data(r_mem_req_addr[`PA_WIDTH-1:TAG_LSB]),
	   .wr_en(mem_rsp_valid && !r_fill_way),
	   .rd_data(r_tag_out0)
	   );
   
   ram1r1w #(.WIDTH(L1I_CL_LEN_BITS), .LG_DEPTH(`LG_L1I_NUM_SETS)) 
   insn_array0 (
	   .clk(clk),
	   .rd_addr(t_cache_idx),
	   .wr_addr(r_miss_pc[IDX_STOP-1:IDX_START]),
	   .wr_data({bswap32(mem_rsp_load_data[127:96]),
		     bswap32(mem_rsp_load_data[95:64]),
		     bswap32(mem_rsp_load_data[63:32]), 
		     bswap32(mem_rsp_load_data[31:0])}),
	   .wr_en(mem_rsp_valid && !r_fill_way),
	   .rd_data(r_array_out0)
	   );

   ram1r1w #(.WIDTH(1), .LG_DEPTH(`LG_L1I_NUM_SETS))
   valid_array1 (
	   .clk(clk),
	   .rd_addr(t_cache_idx),
	   .wr_addr(t_valid_ram_idx),
	   .wr_data(t_valid_ram_value),
	   .wr_en(t_wr_valid_ram_en1),
	   .rd_data(r_valid_out1)
	   );

   
   ram1r1w #(.WIDTH(N_TAG_BITS), .LG_DEPTH(`LG_L1I_NUM_SETS))
   tag_array1 (
	   .clk(clk),
	   .rd_addr(t_cache_idx),
	   .wr_addr(r_miss_pc[IDX_STOP-1:IDX_START]),
	   .wr_data(r_mem_req_addr[`PA_WIDTH-1:TAG_LSB]),
	   .wr_en(mem_rsp_valid && r_fill_way),
	   .rd_data(r_tag_out1)
	   );
   
   ram1r1w #(.WIDTH(L1I_CL_LEN_BITS), .LG_DEPTH(`LG_L1I_NUM_SETS)) 
   insn_array1 (
	   .clk(clk),
	   .rd_addr(t_cache_idx),
	   .wr_addr(r_miss_pc[IDX_STOP-1:IDX_START]),
	   .wr_data({bswap32(mem_rsp_load_data[127:96]),
		     bswap32(mem_rsp_load_data[95:64]),
		     bswap32(mem_rsp_load_data[63:32]), 
		     bswap32(mem_rsp_load_data[31:0])}),
	   .wr_en(mem_rsp_valid && r_fill_way),
	   .rd_data(r_array_out1)
	   );

   /* 1 bit/set LRU: the way NOT used most recently; a hit marks the other way, a fill
    * marks the way that was not filled */
   always_comb
     begin
	t_lru_wr = 1'b0;
	t_lru_val = 1'b0;
	t_lru_idx = r_cache_idx;
	if(mem_rsp_valid)
	  begin
	     t_lru_wr = 1'b1;
	     t_lru_val = !r_fill_way;
	     t_lru_idx = r_miss_pc[IDX_STOP-1:IDX_START];
	  end
	else if(t_hit)
	  begin
	     t_lru_wr = 1'b1;
	     t_lru_val = w_hit0;
	     t_lru_idx = r_cache_idx;
	  end
     end

   ram1r1w #(.WIDTH(1), .LG_DEPTH(`LG_L1I_NUM_SETS))
   lru_array (
	   .clk(clk),
	   .rd_addr(t_cache_idx),
	   .wr_addr(t_lru_idx),
	   .wr_data(t_lru_val),
	   .wr_en(t_lru_wr),
	   .rd_data(r_lru_out)
	   );
	    
	     
   /* the architectural return stack: a uisa call pushes pc + 4 and ret pops,
    * when it retires (the branch port).  A restart copies it into the
    * speculative one, n_arch so a push / pop arriving with the restart (a
    * mispredicted ret's, say) is included. */
   logic t_arch_rs_push, t_arch_rs_pop;
   always_comb
     begin
	t_arch_rs_push = branch_pc_valid & (branch_type == BT_CALL);
	t_arch_rs_pop = branch_pc_valid & (branch_type == BT_RET);
	n_arch_rs_tos = r_arch_rs_tos;
	if(t_arch_rs_push)
	  begin
	     n_arch_rs_tos = r_arch_rs_tos - 'd1;
	  end
	else if(t_arch_rs_pop)
	  begin
	     n_arch_rs_tos = r_arch_rs_tos + 'd1;
	  end
     end

   always_ff@(posedge clk)
     begin
	if(t_arch_rs_push)
	  begin
	     r_arch_return_stack[r_arch_rs_tos] <= branch_pc + 'd4;
	  end
     end

   always_comb
     begin
	n_spec_rs_tos = r_spec_rs_tos;
	if(n_restart_ack)
	  begin
	     n_spec_rs_tos = n_arch_rs_tos;
	  end
	else if(t_bp_push & t_bp_call)
	  begin
	     n_spec_rs_tos = r_spec_rs_tos - 'd1;
	  end
	else if(t_bp_push & t_bp_ret)
	  begin
	     n_spec_rs_tos = r_spec_rs_tos + 'd1;
	  end
     end

   always_ff@(posedge clk)
     begin
	if(t_bp_push & t_bp_call)
	  begin
	     r_spec_return_stack[r_spec_rs_tos] <= t_bp_call_pc + 'd4;
	  end
	else if(n_restart_ack)
	  begin
	     r_spec_return_stack <= r_arch_return_stack;
	     /* a retiring call's arch push lands this same cycle */
	     if(t_arch_rs_push)
	       begin
		  r_spec_return_stack[r_arch_rs_tos] <= branch_pc + 'd4;
	       end
	  end
     end // always_ff@ (posedge clk)

   always_comb
     begin
	n_spec_gbl_hist = r_spec_gbl_hist;
	if(n_restart_ack)
	  begin
	     n_spec_gbl_hist = n_arch_gbl_hist;
	  end
	else if(t_bp_push)
	  begin
	     n_spec_gbl_hist = t_bp_hist;
	  end
     end // always_comb

   // always_ff@(negedge clk)
   //   begin
   // 	if(n_restart_ack)
   // 	  begin
   // 	     $display("fix = %b, r_cycle %d", n_spec_gbl_hist, r_cycle);
   // 	  end
	
   // 	if(t_update_spec_hist)
   // 	  begin
   // 	     $display("take_br = %b, cycle %d", t_take_br, r_cycle);
   // 	     $display("old = %b", r_spec_gbl_hist);
   // 	     $display("new = %b", n_spec_gbl_hist);
	     
   // 	  end
   //   end
      


   always_comb
     begin
	n_arch_gbl_hist = r_arch_gbl_hist;
	if(branch_pc_valid)
	  begin
	     n_arch_gbl_hist = {r_arch_gbl_hist[`GBL_HIST_LEN-2:0], took_branch};
	  end
     end
   
   

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_state <= INITIALIZE;
	     r_init_pht_idx <= 'd0;
	     r_miss_pc <= 'd0;
	     r_fill_way <= 1'b0;
	     r_cache_pc <= 'd0;
	     r_restart_ack <= 1'b0;
	     r_cache_idx <= 'd0;
	     r_cache_tag <= 'd0;
	     r_req <= 1'b0;
	     r_mem_req_valid <= 1'b0;
	     r_mem_req_addr <= 'd0;
	     r_mem_req_cacheable <= 1'b0;	     
	     r_fq_head_ptr <= 'd0;
	     r_fq_next_head_ptr <= 'd1;
	     r_fq_next_tail_ptr <= 'd1;
	     r_fq_tail_ptr <= 'd0;
	     r_restart_req <= 1'b0;
	     r_flush_req <= 1'b0;
	     r_flush_complete <= 1'b0;
	     r_fline_req <= 1'b0;
	     r_fline_idx <= 'd0;
	     r_fline_one <= 1'b0;
	     r_fline_complete <= 1'b0;
	     r_spec_rs_tos <= RETURN_STACK_ENTRIES-1;
	     r_arch_rs_tos <= RETURN_STACK_ENTRIES-1;
	     r_arch_gbl_hist <= 'd0;
	     r_spec_gbl_hist <= 'd0;
	     r_cache_hits <= 'd0;
	     r_cache_accesses <= 'd0;
	     r_iw_mine <= 1'b0;
	     r_ihold <= 1'b0;
	  end
	else
	  begin
	     r_state <= n_state;
	     r_init_pht_idx <= n_init_pht_idx;
	     r_miss_pc <= n_miss_pc;
	     r_fill_way <= n_fill_way;
	     r_cache_pc <= n_cache_pc;
	     r_restart_ack <= n_restart_ack;
	     r_cache_idx <= t_cache_idx;
	     r_cache_tag <= t_cache_tag;	     
	     r_req <= n_req;
	     r_mem_req_valid <= n_mem_req_valid;
	     r_mem_req_addr <= n_mem_req_addr;
	     r_mem_req_cacheable <= n_mem_req_cacheable;
	     r_fq_head_ptr <= t_clear_fq ? 'd0 : n_fq_head_ptr;
	     r_fq_next_head_ptr <= t_clear_fq ? 'd1 : n_fq_next_head_ptr;
	     r_fq_next_tail_ptr <= t_clear_fq ? 'd1 : n_fq_next_tail_ptr;
	     r_fq_tail_ptr <= t_clear_fq ? 'd0 : n_fq_tail_ptr;
	     r_restart_req <= n_restart_req;
	     r_flush_req <= n_flush_req;
	     r_flush_complete <= n_flush_complete;
	     r_fline_req <= n_fline_req;
	     r_fline_idx <= n_fline_idx;
	     r_fline_one <= n_fline_one;
	     r_fline_complete <= n_fline_complete;
	     r_spec_rs_tos <= n_spec_rs_tos;
	     r_arch_rs_tos <= n_arch_rs_tos;
	     r_arch_gbl_hist <= n_arch_gbl_hist;
	     r_spec_gbl_hist <= n_spec_gbl_hist;
	     r_cache_hits <= n_cache_hits;
	     r_cache_accesses <= n_cache_accesses;
	     r_iw_mine <= n_iw_mine;
	     r_ihold <= n_ihold;	     
	  end
     end
   
`ifdef VERILATOR
   /* sim-only: every line the L1I fills checked against the checker's memory
    * (top.cc) -- a stale fill shows up where it enters, not later as a retire
    * mismatch */
   import "DPI-C" function void l1i_fill_chk(input longint pa, input int w0, input int w1, input int w2,
					      input int w3, input int way, input int idx);
   always_ff@(negedge clk)
     begin
	if(!reset && mem_rsp_valid)
	  begin
	     l1i_fill_chk({{(64-`PA_WIDTH){1'b0}}, r_mem_req_addr}, mem_rsp_load_data[31:0], mem_rsp_load_data[63:32],
			  mem_rsp_load_data[95:64], mem_rsp_load_data[127:96], {31'd0, r_fill_way},
			  {{(32-(IDX_STOP-IDX_START)){1'b0}}, r_miss_pc[IDX_STOP-1:IDX_START]});
	  end
     end // always_ff@ (negedge clk)
`endif


endmodule

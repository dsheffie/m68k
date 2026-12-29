`include "machine.vh"

/* Iterative 32-bit integer divide, one quotient bit a cycle on a restoring
 * recurrence, "shift first, then compare":
 *	bit  = (r_rem >= divisor);  sel = bit ? r_rem - divisor : r_rem
 *	r_rem <= {sel, the next dividend bit}
 *
 * Instead of an exact leading-zero skip, a coarse one: if the top 24 / 16 bits
 * of |A| are zero it runs only 8 / 16 steps (a mux, not a barrel shifter).  The
 * skipped steps would have given quotient bits 0.  A zero divisor never comes
 * here (exec.sv: it traps, or completes in the ALU).
 *
 * One op at a time, started while ready; complete waits for a free writeback
 * slot. */
module int_divider(clk,
		   reset,
		   flush,
		   wb_slot_used,
		   srcA,
		   srcB,
		   rob_ptr_in,
		   is_signed_div,
		   start_div,
		   y,
		   rob_ptr_out,
		   ready,
		   complete
		   );
   localparam W = 32;
   localparam LG_W = 5;

   input logic clk;
   input logic reset;
   /* machine clear with the faulting instruction retired: whatever is in the
    * unit is a squashed op.  Stop iterating and go straight to the writeback
    * wait -- the op must still complete so its ROB inflight bit clears, but its
    * value is dead. */
   input logic flush;
   input logic wb_slot_used;
   input logic [W-1:0] srcA;
   input logic [W-1:0] srcB;
   input logic [`LG_ROB_ENTRIES-1:0] rob_ptr_in;
   input logic 	      is_signed_div;
   input logic 	      start_div;
   output logic [2*W-1:0] y;	/* {remainder, quotient} */
   output logic [`LG_ROB_ENTRIES-1:0] rob_ptr_out;
   output logic        ready;
   output logic        complete;

   typedef enum logic [1:0] {IDLE, ITER, PACK, WAITWB} state_t;
   state_t r_state, n_state;

   logic [W:0] 	       r_rem, n_rem;	/* partial remainder (the step's lhs) */
   logic [W-1:0]       r_q, n_q;	/* quotient, MSB first from bit 0 */
   logic [W-1:0]       r_opb, n_opb;	/* |B| */
   logic [W-1:0]       r_src, n_src;	/* the dividend bits left */
   logic [LG_W-1:0]    r_cnt, n_cnt;
   logic [LG_W-1:0]    r_last, n_last;	/* index of the final step */
   logic [`LG_ROB_ENTRIES-1:0] r_rob_ptr, n_rob_ptr;
   logic 	       r_neg_q, n_neg_q;
   logic 	       r_neg_rem, n_neg_rem;

   wire 	       w_neg_a = is_signed_div & srcA[W-1];
   wire 	       w_neg_b = is_signed_div & srcB[W-1];
   wire [W-1:0]        w_abs_a = w_neg_a ? (32'd0 - srcA) : srcA;
   wire [W-1:0]        w_abs_b = w_neg_b ? (32'd0 - srcB) : srcB;
   wire 	       w_skip24 = (w_abs_a[31:8] == 24'd0);
   wire 	       w_skip16 = (w_abs_a[31:16] == 16'd0);
   wire [W-1:0]        w_int_src = w_skip24 ? {w_abs_a[7:0], 24'd0} :
		       w_skip16 ? {w_abs_a[15:0], 16'd0} : w_abs_a;
   wire [LG_W-1:0]     w_int_last = w_skip24 ? 5'd7 : w_skip16 ? 5'd15 : 5'd31;

   wire [W+1:0]        w_diff = {1'b0, r_rem} - {2'd0, r_opb};
   wire 	       w_bit = ~w_diff[W+1];
   wire [W:0] 	       w_sel = w_bit ? w_diff[W:0] : r_rem;

   always_ff@(posedge clk)
     begin
	r_state <= reset ? IDLE : n_state;
	r_rem <= n_rem;
	r_q <= n_q;
	r_opb <= n_opb;
	r_src <= n_src;
	r_cnt <= n_cnt;
	r_last <= n_last;
	r_rob_ptr <= n_rob_ptr;
	r_neg_q <= n_neg_q;
	r_neg_rem <= n_neg_rem;
     end // always_ff@ (posedge clk)

   always_comb
     begin
	n_state = r_state;
	n_rem = r_rem;
	n_q = r_q;
	n_opb = r_opb;
	n_src = r_src;
	n_cnt = r_cnt;
	n_last = r_last;
	n_rob_ptr = r_rob_ptr;
	n_neg_q = r_neg_q;
	n_neg_rem = r_neg_rem;
	ready = (r_state == IDLE) & !start_div;
	complete = 1'b0;
	rob_ptr_out = r_rob_ptr;
	y = {r_rem[W-1:0], r_q};
	case(r_state)
	  IDLE:
	    begin
	       n_cnt = 5'd0;
	       n_q = 32'd0;
	       if(start_div)
		 begin
		    n_state = ITER;
		    n_rob_ptr = rob_ptr_in;
		    n_neg_q = w_neg_a ^ w_neg_b;
		    n_neg_rem = w_neg_a;
		    n_opb = w_abs_b;
		    n_rem = {32'd0, w_int_src[W-1]};
		    n_src = {w_int_src[W-2:0], 1'b0};
		    n_last = w_int_last;
		 end
	    end // case: IDLE
	  ITER:
	    begin
	       n_q = {r_q[W-2:0], w_bit};
	       n_cnt = r_cnt + 5'd1;
	       n_src = {r_src[W-2:0], 1'b0};
	       /* the last step keeps the remainder unshifted */
	       n_rem = (r_cnt == r_last) ? w_sel : {w_sel[W-1:0], r_src[W-1]};
	       n_state = flush ? WAITWB : (r_cnt == r_last) ? PACK : ITER;
	    end // case: ITER
	  PACK:
	    begin
	       n_q = r_neg_q ? (32'd0 - r_q) : r_q;
	       n_rem = {1'b0, (r_neg_rem ? (32'd0 - r_rem[W-1:0]) : r_rem[W-1:0])};
	       n_state = WAITWB;
	    end
	  default:
	    begin
	       /* result ready; drain at the first free writeback slot */
	       if(!wb_slot_used)
		 begin
		    complete = 1'b1;
		    n_state = IDLE;
		 end
	    end
	endcase // case (r_state)
     end // always_comb
endmodule // int_divider

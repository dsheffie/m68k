/* G2b (FE68K.md "G2"): the 68k front end's aligner.  The byte queue is
 * fetch68k's block queue itself (no second copy of the bytes): this takes
 * the window of up to 22 bytes from the decode pc on, for the general
 * decoder (gdec68k.sv), the way the model's decode makes its run (fe68k.cc
 * make_run):
 *
 *   the head block's bytes from the decode pc (which is in it) to its end,
 *   then each following block's, while the one before ends at its line's end
 *   (not a predicted-taken branch) and the next is filled; an unfilled block
 *   ends the run, and one whose page faulted marks it (fault_end).
 *
 * A block after the head starts at its line's start (the one before ended at
 * the line's end), so the window is the head's line from the decode pc's
 * offset (an even byte, 0-14: an 8-way shift) followed by the next two lines,
 * cut at n bytes.  Blocks are fetch68k's blk_t (BLK_W bits, MSB first: frec, line,
 * start, fin, target, pa, taken, nc, fault, filled, w, ...); w holds the
 * line's bytes as 4 words, word k in w[32k +: 32], big-endian.  An odd decode
 * pc (only a wrong path has one: an address error, not an instruction) has
 * no window. */
module align68k #(parameter BLK_W = 543) (input logic [2:0] qn,
					 input logic [4*BLK_W-1:0] q,
					 input logic 	      pc_v,
					 input logic [31:0]   pc,
					 output logic [175:0] win,   /* big-endian: the first byte in [175:168] */
					 output logic [4:0]   n,
					 output logic [5:0]   n0,    /* its bytes from the first block ... */
					 output logic [5:0]   n1,    /* ... and the second */
					 output logic 	      taken_end,
					 output logic 	      fault_end);

   /* blk_t's fields, from its LSB (R1's frec is above line) */
   localparam O_LINE = 506, O_FIN = 442, O_TAKEN = 377, O_FAULT = 375, O_FILLED = 374, O_W = 246;

   function automatic logic [7:0] blk_byte(input logic [BLK_W-1:0] b, input int i);
      blk_byte = b[O_W + 32 * (i / 4) + 24 - 8 * (i % 4) +: 8];
   endfunction

   logic [BLK_W-1:0] t_b[3];
   logic [383:0]     t_cat;   /* the three lines, big-endian */
   logic [383:0]     t_sh;
   logic [2:0] 	     t_k;     /* the decode pc's parcel in the head's line */
   logic [5:0] 	     t_n, t_n0, t_n1, t_n2;
   logic 	     t_ok0, t_ok1, t_ok2;

   always_comb
     begin
	for(int i = 0; i < 3; i++)
	  begin
	     t_b[i] = q[BLK_W * i +: BLK_W];
	     for(int j = 0; j < 16; j++)
	       begin
		  t_cat[383 - 128 * i - 8 * j -: 8] = blk_byte(t_b[i], j);
	       end
	  end
	t_k = pc[3:1];
	t_sh = t_cat << (16 * t_k);
	win = t_sh[383 -: 176];
	/* the bytes each block gives: the head from pc to its end, the next
	 * from their line's start to their end */
	t_ok0 = pc_v && !pc[0] && (qn != 3'd0) && t_b[0][O_FILLED];
	t_n0 = 6'(t_b[0][O_FIN +: 32] - pc);
	t_ok1 = t_ok0 && !t_b[0][O_TAKEN] && (qn > 3'd1) && t_b[1][O_FILLED];
	t_n1 = 6'(t_b[1][O_FIN +: 32] - t_b[1][O_LINE +: 32]);
	t_ok2 = t_ok1 && !t_b[1][O_TAKEN] && (qn > 3'd2) && t_b[2][O_FILLED];
	t_n2 = 6'(t_b[2][O_FIN +: 32] - t_b[2][O_LINE +: 32]);
	t_n = (t_ok0 ? t_n0 : 6'd0) + (t_ok1 ? t_n1 : 6'd0) + (t_ok2 ? t_n2 : 6'd0);
	n = (t_n > 6'd22) ? 5'd22 : t_n[4:0];
	n0 = t_ok0 ? t_n0 : 6'd0;
	n1 = t_ok1 ? t_n1 : 6'd0;
	/* where the run stops (inside the window's reach) */
	taken_end = t_ok0 && ((t_b[0][O_TAKEN]) || (t_ok1 && t_b[1][O_TAKEN]) || (t_ok2 && t_b[2][O_TAKEN]));
	fault_end = (pc_v && !pc[0] && (qn != 3'd0) && !t_b[0][O_FILLED] && t_b[0][O_FAULT]) ||
		    (t_ok0 && !t_b[0][O_TAKEN] && (qn > 3'd1) && !t_b[1][O_FILLED] && t_b[1][O_FAULT]) ||
		    (t_ok1 && !t_b[1][O_TAKEN] && (qn > 3'd2) && !t_b[2][O_FILLED] && t_b[2][O_FAULT]);
     end
endmodule

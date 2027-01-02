`include "machine.vh"

module ff(q,d,clk);
   parameter N = 1;
   input logic [N-1:0] d;
   input logic 	       clk;
   output logic [N-1:0] q;
   always_ff@(posedge clk)
     begin
	q <= d;
     end // always_ff@ (posedge clk)
endmodule // dff

module mul(clk,
	   reset,
	   is_signed,
	   go,
	   src_A,
	   src_B,
	   rob_ptr_in,
	   dst_ptr_in,
	   dst_val_in,
	   cc_in,
	   icc_ptr_in,
	   hi_in,
	   gv_in,
	   bdst_ptr_in,
	   bdst_val_in,
	   y,
	   complete,
	   rob_ptr_out,
	   dst_ptr_out,
	   dst_val_out,
	   cc_out,
	   icc_ptr_out,
	   hi_out,
	   v_out,
	   bdst_ptr_out,
	   bdst_val_out,
	   bdst_next);
   
   parameter W = 32;   
   input logic clk;
   input logic reset;
   input logic is_signed;
   input logic go;
   
   input logic [W-1:0] src_A;
   input logic [W-1:0] src_B;
   input logic [`LG_ROB_ENTRIES-1:0] rob_ptr_in;
   /* rd (the low word) and whether icc is written, carried to the
    * writeback like the ROB pointer */
   input logic [`LG_PRF_ENTRIES-1:0] dst_ptr_in;
   input logic 			     dst_val_in;
   input logic 			     cc_in;
   input logic [`LG_ICC_PRF_ENTRIES-1:0] icc_ptr_in;   /* the icc version an *cc op writes */
   input logic 				 hi_in;        /* uisa mulh/mulhu: rd is the high word */
   /* uisa guest mulu.32 / muls.32: V is the 32-bit result's overflow,
    * gv_in[0] unsigned (high word nonzero), gv_in[1] signed (the product is
    * not the low word sign-extended); otherwise V = 0 */
   input logic [1:0] 			 gv_in;
   /* a multiply with two destinations (MULx.L #imm,Dh:Dl; uop.vh bdst): the
    * high word's register.  bdst_next: one completes next cycle */
   input logic [`LG_PRF_ENTRIES-1:0] 	 bdst_ptr_in;
   input logic 				 bdst_val_in;
   
   
   output logic [(2*W)-1:0]		  y;
   output logic 			  complete;
   output logic [`LG_ROB_ENTRIES-1:0] 	  rob_ptr_out;
   output logic [`LG_PRF_ENTRIES-1:0] 	  dst_ptr_out;
   output logic 			  dst_val_out;
   output logic 			  cc_out;
   output logic [`LG_ICC_PRF_ENTRIES-1:0] icc_ptr_out;
   output logic 			  hi_out;
   output logic 			  v_out;
   output logic [`LG_PRF_ENTRIES-1:0] 	  bdst_ptr_out;
   output logic 			  bdst_val_out;
   output logic 			  bdst_next;
   
   logic [`MUL_LAT:0] 			   r_complete;
   logic [`LG_ROB_ENTRIES-1:0] 		   r_rob_ptr[`MUL_LAT:0];
   logic [`LG_PRF_ENTRIES-1:0] 		   r_dst_ptr[`MUL_LAT:0];
   logic [`MUL_LAT:0] 			   r_dst_val;
   logic [`MUL_LAT:0] 			   r_cc;
   logic [`MUL_LAT:0] 			   r_hi;
   logic [`LG_PRF_ENTRIES-1:0] 		   r_bdst_ptr[`MUL_LAT:0];
   logic [`MUL_LAT:0] 			   r_bdst_val;
   logic [1:0] 				   r_gv[`MUL_LAT:0];
   logic [`LG_ICC_PRF_ENTRIES-1:0] 	   r_icc_ptr[`MUL_LAT:0];
  

   assign complete = r_complete[`MUL_LAT];
   assign rob_ptr_out = r_rob_ptr[`MUL_LAT];
   
   assign dst_ptr_out = r_dst_ptr[`MUL_LAT];
   assign dst_val_out = r_dst_val[`MUL_LAT];
   assign cc_out = r_cc[`MUL_LAT];
   assign icc_ptr_out = r_icc_ptr[`MUL_LAT];
   assign hi_out = r_hi[`MUL_LAT];
   assign bdst_ptr_out = r_bdst_ptr[`MUL_LAT];
   assign bdst_val_out = r_bdst_val[`MUL_LAT];
   assign bdst_next = r_bdst_val[`MUL_LAT-1];
   wire [W-1:0] w_hi = r_mul[`MUL_LAT][(2*W)-1:W];
   assign v_out = (r_gv[`MUL_LAT][0] & (w_hi != 'd0)) |
		  (r_gv[`MUL_LAT][1] & (w_hi != {W{r_mul[`MUL_LAT][W-1]}}));

   logic [(2*W)-1:0] 			   t_mul;
   logic [(2*W)-1:0]			   r_mul[`MUL_LAT:0];

   /* Sign/zero-extend inputs to 2W bits so the product is a full 2W-bit result.
    * Without this, SV truncates the W*W multiply to W bits and the HI half is wrong. */
   wire signed [(2*W)-1:0] w_signed_A = {{W{src_A[W-1]}}, src_A};
   wire signed [(2*W)-1:0] w_signed_B = {{W{src_B[W-1]}}, src_B};
   wire        [(2*W)-1:0] w_unsigned_A = {{W{1'b0}}, src_A};
   wire        [(2*W)-1:0] w_unsigned_B = {{W{1'b0}}, src_B};

   always_comb
     begin
	t_mul = is_signed ? (w_signed_A * w_signed_B) : (w_unsigned_A * w_unsigned_B);
     end

   // always_ff@(negedge clk)
   //   begin
   // 	if(go)
   // 	  begin
   // 	     $display("%x : %x * %x", t_mul, src_A, src_B);
   // 	  end
   // 	if(complete)
   // 	  begin
   // 	     $display("w_mul32b_lo = %x, w_mul32b_hi = %x, w_mul64 = %x", w_mul32b_lo, w_mul32b_hi, r_mul[`MUL_LAT][63:0]);
   // 	  end
   //   end

   assign y = r_mul[`MUL_LAT];
   

   always_ff@(posedge clk)
     begin
	r_mul[0] <= t_mul;
	for(integer i = 1; i <= `MUL_LAT; i=i+1)
	  begin
	     r_mul[i] <= r_mul[i-1];
	  end
     end
   
   // always_ff@(negedge clk)
   //   begin
   // 	if(go) $display("multiplying %d by %d, t_mul %d\n", 
   // 			src_A, src_B, t_mul);
   // 	if(r_complete[`MUL_LAT]) $display("result is %d", y);
   //   end
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     for(integer i = 0; i <= `MUL_LAT; i=i+1)
	       begin
		  r_rob_ptr[i] <= 'd0;
		  r_dst_ptr[i] <= 'd0;
		  r_icc_ptr[i] <= 'd0;
		  r_gv[i] <= 'd0;
		  r_bdst_ptr[i] <= 'd0;
	       end
	     r_complete <= 'd0;
	     r_dst_val <= 'd0;
	     r_cc <= 'd0;
	     r_hi <= 'd0;
	     r_bdst_val <= 'd0;
	  end
	else
	  begin
	     for(integer i = 0; i <= `MUL_LAT; i=i+1)
	       begin
		  if(i == 0)
		    begin
		       r_complete[0] <= go;
		       r_rob_ptr[0] <= rob_ptr_in;
		       r_dst_ptr[0] <= dst_ptr_in;
		       r_icc_ptr[0] <= icc_ptr_in;
		       r_dst_val[0] <= go & dst_val_in;
		       r_cc[0] <= cc_in;
		       r_hi[0] <= hi_in;
		       r_gv[0] <= gv_in;
		       r_bdst_ptr[0] <= bdst_ptr_in;
		       r_bdst_val[0] <= go & bdst_val_in;
		    end
		  else
		    begin
		       r_complete[i] <= r_complete[i-1];
		       r_rob_ptr[i] <= r_rob_ptr[i-1];
		       r_dst_ptr[i] <= r_dst_ptr[i-1];
		       r_icc_ptr[i] <= r_icc_ptr[i-1];
		       r_dst_val[i] <= r_dst_val[i-1];
		       r_cc[i] <= r_cc[i-1];
		       r_hi[i] <= r_hi[i-1];
		       r_gv[i] <= r_gv[i-1];
		       r_bdst_ptr[i] <= r_bdst_ptr[i-1];
		       r_bdst_val[i] <= r_bdst_val[i-1];
		    end
	       end
	  end
     end // always_ff@ (posedge clk)

   
endmodule

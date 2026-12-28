`include "machine.vh"

module rf4r2w(clk, reset,
	      rdptr0,rdptr1,rdptr2,rdptr3,rdptr4,
	      wrptr0,wrptr1,wen0,wen1,
	      wr0, wr1,
	      wrptr2, wen2, wr2,
`ifdef ENABLE_ALU1
	      rdptr5, rdptr6, rd5, rd6,
`endif
	      rd0, rd1, rd2, rd3, rd4);

   parameter WIDTH = 1;
   parameter LG_DEPTH = 1;
   input logic clk;
   input logic reset;
   input logic [LG_DEPTH-1:0] rdptr0;
   input logic [LG_DEPTH-1:0] rdptr1;
   input logic [LG_DEPTH-1:0] rdptr2;
   input logic [LG_DEPTH-1:0] rdptr3;
   input logic [LG_DEPTH-1:0] rdptr4;   /* the mem pipe's index (srcC) read */

   input logic [LG_DEPTH-1:0] wrptr0;
   input logic [LG_DEPTH-1:0] wrptr1;

   input logic 		      wen0;
   input logic 		      wen1;
   input logic [WIDTH-1:0]    wr0;
   input logic [WIDTH-1:0]    wr1;
   /* S7: the AGU's folded base update (exec.sv w_bwb_*), into the BASE bank.
    * S8: shared with ALU1's result (exec.sv w_p2_*; the base update wins),
    * which goes to the ALU bank: with ENABLE_ALU1 that bank is 2W */
   input logic [LG_DEPTH-1:0] wrptr2;
   input logic 		      wen2;
   input logic [WIDTH-1:0]    wr2;

   output logic [WIDTH-1:0]   rd0;
   output logic [WIDTH-1:0]   rd1;
   output logic [WIDTH-1:0]   rd2;
   output logic [WIDTH-1:0]   rd3;
   output logic [WIDTH-1:0]   rd4;
`ifdef ENABLE_ALU1
   /* S8: ALU1's operand reads (exec.sv t_picked1_uop srcA / srcB) */
   input logic [LG_DEPTH-1:0] rdptr5;
   input logic [LG_DEPTH-1:0] rdptr6;
   output logic [WIDTH-1:0]   rd5;
   output logic [WIDTH-1:0]   rd6;
`endif

   /* Clustered (banked) register file (Henry Wong clustered RF).
    * The pointer selects the bank: MSB 0 the ALU bank; MSB 1 the MEM bank,
    * but for the top eighth of the pointers (111...), the BASE bank.  Write
    * port 0 = ALU results -> ALU bank, port 1 = MEM (load) results -> MEM
    * bank, port 2 = folded base updates -> BASE bank, so each bank has a single
    * write port (two on one made it flip-flops, 9,600 LUTs more). */
   localparam HALF = 1 << (LG_DEPTH-1);
   localparam N_BASE = 1 << (LG_DEPTH-3);
   localparam N_MEM = HALF - N_BASE;
`ifdef VERILATOR
   /* checkpoint resume (Verilator only): at reset, seed every physical register
    * from the harness (loadprf: the value the reset rename map gives it) */
   import "DPI-C" function int have_checkpoint();
   import "DPI-C" function longint loadprf(input int preg, input int depth);
   /* one entry of each bank per reset cycle: the harness holds reset for at
    * least HALF cycles when it resumes a checkpoint */
   logic [LG_DEPTH-2:0] r_seed_idx;
   always_ff@(posedge clk)
     begin
	r_seed_idx <= reset ? (r_seed_idx + 'd1) : 'd0;
     end
`endif
   `RF_RAM_STYLE logic [WIDTH-1:0] 	    r_ram_alu[HALF-1:0];
   `RF_RAM_STYLE logic [WIDTH-1:0] 	    r_ram_mem[N_MEM-1:0];
   `RF_RAM_STYLE logic [WIDTH-1:0] 	    r_ram_base[N_BASE-1:0];
`ifdef FPGA
   /* the FPGA read path below has no rdptr==0 mux: phys reg 0 reads 0 only
    * because the RAM powers up to 0.  Say so, so that a 4-state simulator
    * (XSIM) does not read X from it.  No synthesis change: INIT is already 0. */
   initial r_ram_alu[0] = 'd0;
`endif

   wire [WIDTH-1:0] w_ram0 = (rdptr0[LG_DEPTH-1:LG_DEPTH-3] == 3'b111) ? r_ram_base[rdptr0[LG_DEPTH-4:0]] :
			   rdptr0[LG_DEPTH-1] ? r_ram_mem[rdptr0[LG_DEPTH-2:0]] : r_ram_alu[rdptr0[LG_DEPTH-2:0]];
   wire [WIDTH-1:0] w_ram1 = (rdptr1[LG_DEPTH-1:LG_DEPTH-3] == 3'b111) ? r_ram_base[rdptr1[LG_DEPTH-4:0]] :
			   rdptr1[LG_DEPTH-1] ? r_ram_mem[rdptr1[LG_DEPTH-2:0]] : r_ram_alu[rdptr1[LG_DEPTH-2:0]];
   wire [WIDTH-1:0] w_ram2 = (rdptr2[LG_DEPTH-1:LG_DEPTH-3] == 3'b111) ? r_ram_base[rdptr2[LG_DEPTH-4:0]] :
			   rdptr2[LG_DEPTH-1] ? r_ram_mem[rdptr2[LG_DEPTH-2:0]] : r_ram_alu[rdptr2[LG_DEPTH-2:0]];
   wire [WIDTH-1:0] w_ram3 = (rdptr3[LG_DEPTH-1:LG_DEPTH-3] == 3'b111) ? r_ram_base[rdptr3[LG_DEPTH-4:0]] :
			   rdptr3[LG_DEPTH-1] ? r_ram_mem[rdptr3[LG_DEPTH-2:0]] : r_ram_alu[rdptr3[LG_DEPTH-2:0]];
   wire [WIDTH-1:0] w_ram4 = (rdptr4[LG_DEPTH-1:LG_DEPTH-3] == 3'b111) ? r_ram_base[rdptr4[LG_DEPTH-4:0]] :
			   rdptr4[LG_DEPTH-1] ? r_ram_mem[rdptr4[LG_DEPTH-2:0]] : r_ram_alu[rdptr4[LG_DEPTH-2:0]];
`ifdef ENABLE_ALU1
   wire [WIDTH-1:0] w_ram5 = (rdptr5[LG_DEPTH-1:LG_DEPTH-3] == 3'b111) ? r_ram_base[rdptr5[LG_DEPTH-4:0]] :
			   rdptr5[LG_DEPTH-1] ? r_ram_mem[rdptr5[LG_DEPTH-2:0]] : r_ram_alu[rdptr5[LG_DEPTH-2:0]];
   wire [WIDTH-1:0] w_ram6 = (rdptr6[LG_DEPTH-1:LG_DEPTH-3] == 3'b111) ? r_ram_base[rdptr6[LG_DEPTH-4:0]] :
			   rdptr6[LG_DEPTH-1] ? r_ram_mem[rdptr6[LG_DEPTH-2:0]] : r_ram_alu[rdptr6[LG_DEPTH-2:0]];
`endif

   always_ff@(posedge clk)
     begin
`ifdef FPGA
	/* FPGA/sim: the RF powers up to 0 (BRAM/bitstream INIT; Verilator zeroes
	 * state) and phys reg 0 ($0) is provably never written (dst_valid=(rd!=0);
	 * phys 0 reserved in the free list + never freed), so reading it returns 0
	 * directly -- no rdptr==0 mux.  Dropping the conditional read removes a 2:1
	 * mux per port AND lets the banks infer block RAM. */
	rd0 <= w_ram0;
	rd1 <= w_ram1;
	rd2 <= w_ram2;
	rd3 <= w_ram3;
	rd4 <= w_ram4;
`ifdef ENABLE_ALU1
	rd5 <= w_ram5;
	rd6 <= w_ram6;
`endif
`else
	/* No power-up-zero guarantee (e.g. ASIC SRAM): the rdptr==0 -> 0 mux IS the
	 * mechanism that makes $0 read as 0.  Such a target must keep this (or add an
	 * explicit RF zero/clear sequence at reset). */
	rd0 <= rdptr0=='d0 ? 'd0 : w_ram0;
	rd1 <= rdptr1=='d0 ? 'd0 : w_ram1;
	rd2 <= rdptr2=='d0 ? 'd0 : w_ram2;
	rd3 <= rdptr3=='d0 ? 'd0 : w_ram3;
	rd4 <= rdptr4=='d0 ? 'd0 : w_ram4;
`ifdef ENABLE_ALU1
	rd5 <= rdptr5=='d0 ? 'd0 : w_ram5;
	rd6 <= rdptr6=='d0 ? 'd0 : w_ram6;
`endif
`endif
	/* NEVER write phys reg 0 ($0): the FPGA read path dropped the rdptr==0->0 mux
	 * on the invariant that $0 is never written, but an r0-dest op reaches here
	 * with wrptr0==0 & wen0.  This gate enforces it. */
`ifdef VERILATOR
	if(reset && (have_checkpoint() != 0))
	  begin
	     r_ram_alu[r_seed_idx] <= WIDTH'(loadprf(32'(r_seed_idx), 1 << LG_DEPTH));
	     if(32'(r_seed_idx) < N_MEM)
	       begin
		  r_ram_mem[r_seed_idx] <= WIDTH'(loadprf(32'(r_seed_idx) + HALF, 1 << LG_DEPTH));
	       end
	  end
	else
`endif
	  begin
	     if(wen0 & (wrptr0 != 'd0))
	       begin
		  r_ram_alu[wrptr0[LG_DEPTH-2:0]] <= wr0;
	       end
	     if(wen1)
	       begin
		  r_ram_mem[wrptr1[LG_DEPTH-2:0]] <= wr1;
	       end
	     if(wen2 & (wrptr2[LG_DEPTH-1:LG_DEPTH-3] == 3'b111))
	       begin
		  r_ram_base[wrptr2[LG_DEPTH-4:0]] <= wr2;
	       end
`ifdef ENABLE_ALU1
	     if(wen2 & (wrptr2 != 'd0) & !wrptr2[LG_DEPTH-1])
	       begin
		  r_ram_alu[wrptr2[LG_DEPTH-2:0]] <= wr2;
	       end
`endif
	  end
`ifdef VERILATOR
	/* BANK INVARIANT.  Writes choose the bank by PORT (port0->alu, port1->mem) and
	 * ignore the pointer MSB; reads choose it by the pointer MSB.  So an ALU result
	 * whose pdst has MSB=1, or a load result whose pdst has MSB=0, is written into
	 * one bank and read from the other -- the reader silently gets a STALE value.
	 * The allocator is supposed to guarantee this (core.sv steers the free list by
	 * t_uop.is_mem), but nothing checks that the steering and the completion port
	 * agree.  That disagreement would look exactly like the captured jr bug: correct
	 * value in the ROB, correct completion order, stale operand at the consumer. */
	if(wen0 & (wrptr0 != 'd0) & (wrptr0[LG_DEPTH-1] != 1'b0))
	  begin
	     $display("[RF-BANK] ALU-port write to MEM-bank pdst: wrptr0=%d", wrptr0);
	  end
	if(wen1 & (!wrptr1[LG_DEPTH-1] | (wrptr1[LG_DEPTH-1:LG_DEPTH-3] == 3'b111)))
	  begin
	     $display("[RF-BANK] MEM-port write to ALU- or BASE-bank pdst: wrptr1=%d", wrptr1);
	  end
`ifdef ENABLE_ALU1
	if(wen2 & wrptr2[LG_DEPTH-1] & (wrptr2[LG_DEPTH-1:LG_DEPTH-3] != 3'b111))
`else
	if(wen2 & (wrptr2[LG_DEPTH-1:LG_DEPTH-3] != 3'b111))
`endif
	  begin
	     $display("[RF-BANK] AGU base-update / ALU1 write to another bank's pdst: wrptr2=%d", wrptr2);
	  end
	if(wen0 & wen2 & (wrptr0 != 'd0) & (wrptr0 == wrptr2))
	  begin
	     $display("[RF-BANK] ALU0 and port 2 (AGU / ALU1) write p%0d in one cycle", wrptr0);
	  end
`endif
     end // always_ff@ (posedge clk)

endmodule // rf4r2w

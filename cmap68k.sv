/* The general decoder's opword table (pla_map_t: the PLA map, the millicode
 * entry and the length ROM's word), as two levels for area (gen_cmap68k.py;
 * FE68K.md "Decode ROM area"): L1, op[15:6] -> the entry for the whole block
 * of 64 opwords or a pointer to the block in L2, is an asynchronous (LUT)
 * ROM read with the opword; L2, {block, op[5:0]}, a block RAM read at the
 * edge.  The answer (q) is there the cycle after the read, as the full
 * table's (pla68k_map) was. */
`include "pla68k.vh"
`ifndef CMAP_L1_HEX
`define CMAP_L1_HEX "pla68k_cmap_l1.hex"
`endif
`ifndef CMAP_L2_HEX
`define CMAP_L2_HEX "pla68k_cmap_l2.hex"
`endif
module cmap68k #(parameter L2_STYLE = "block") (input logic clk, input logic en, input logic [15:0] op,
						output pla_map_t q);
   (* rom_style = "distributed" *) logic [40:0] l1 [0:1023];
   (* rom_style = L2_STYLE *) logic [39:0] l2 [0:16383];
   initial $readmemh(`CMAP_L1_HEX, l1);
   initial $readmemh(`CMAP_L2_HEX, l2);
   wire [40:0] w_l1 = l1[op[15:6]];
   logic       r_blk;
   logic [39:0] r_v, r_l2;
   always_ff@(posedge clk)
     begin
	if(en)
	  begin
	     r_blk <= w_l1[40];
	     r_v <= w_l1[39:0];
	     r_l2 <= l2[{w_l1[7:0], op[5:0]}];
	  end
     end
   assign q = r_blk ? r_l2 : r_v;
endmodule

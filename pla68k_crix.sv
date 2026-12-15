`include "machine.vh"
`include "rob.vh"
`include "uop.vh"
`include "fe_seq.vh"
`include "pla68k_cf.vh"
`include "pla68k_crows_x.vh"
`ifndef PLA_CRIX_HEX
`define PLA_CRIX_HEX "pla68k_crix.hex"
`endif
/* the core-row index ROM (pla68k_crix.hex, gen_crows68k.py): at row address
 * a, the dictionary indexes of rows a .. a+3 (row a's in the low CROW_DA
 * bits); two registered reads, the hand-over's two records */
module pla68k_crix #(parameter ROM_STYLE = "block") (input logic clk,
		      input logic [PLA_CROW_A-1:0] a0, input logic [PLA_CROW_A-1:0] a1,
		      output logic [4*CROW_DA-1:0] q0, output logic [4*CROW_DA-1:0] q1);
   (* rom_style = ROM_STYLE *) logic [4*CROW_DA-1:0] rom [0:(1 << PLA_CROW_A)-1];
   initial $readmemh(`PLA_CRIX_HEX, rom);
   logic [4*CROW_DA-1:0] r_q0, r_q1;
   assign q0 = r_q0;
   assign q1 = r_q1;
   always_ff@(posedge clk)
     begin
	r_q0 <= rom[a0];
	r_q1 <= rom[a1];
     end
endmodule

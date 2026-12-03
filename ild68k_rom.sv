/* F5a: the 68k instruction length decoder's ROM (ild68k.vh): each opword's
 * predecode (ild68k_map.hex, gen_ild68k), one read a cycle, registered */
`ifndef ILD_MAP_HEX
`define ILD_MAP_HEX "ild68k_map.hex"
`endif
module ild68k_rom #(parameter ROM_STYLE = "block") (input logic clk, input logic en, input logic [15:0] op,
						   output logic [13:0] q);
   (* rom_style = ROM_STYLE *) logic [13:0] rom [0:65535];
   initial $readmemh(`ILD_MAP_HEX, rom);
   logic [13:0] r_q;
   assign q = r_q;
   always_ff@(posedge clk)
     begin
	if(en)
	  begin
	     r_q <= rom[op];
	  end
     end
endmodule


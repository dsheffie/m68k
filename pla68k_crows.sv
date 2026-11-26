`include "machine.vh"
`include "rob.vh"
`include "uop.vh"
`include "fe_seq.vh"
`include "pla68k_cf.vh"

/* the core-row ROM (pla68k_cf.vh): two registered reads.  Its image is built
 * by pla_tests/gen_cf.cc for the uop_t of the build: the Verilator one
 * (raw_insn, clear_id and fetch_cycle, all zero in the ROM) or synthesis's */
`ifndef PLA_CROWS_HEX
`ifdef VERILATOR
`define PLA_CROWS_HEX "pla68k_crows.hex"
`else
`define PLA_CROWS_HEX "pla68k_crows_syn.hex"
`endif
`endif

module pla68k_crows #(parameter ROM_STYLE = "block") (input logic clk, input logic en,
                      input logic [PLA_ROW_A-1:0] a0, input logic [PLA_ROW_A-1:0] a1,
                      output pla_crow_t q0, output pla_crow_t q1);
   (* rom_style = ROM_STYLE *) logic [$bits(pla_crow_t)-1:0] rom [0:(1 << PLA_ROW_A)-1];
   initial $readmemh(`PLA_CROWS_HEX, rom);
   pla_crow_t r_q0, r_q1;
   assign q0 = r_q0;
   assign q1 = r_q1;
   always_ff@(posedge clk)
     begin
        if(en)
          begin
             r_q0 <= rom[a0];
             r_q1 <= rom[a1];
          end
     end
endmodule

`include "machine.vh"
`include "rob.vh"
`include "uop.vh"
`include "fe_seq.vh"
`include "pla68k_cf.vh"

/* the core-row ROM (pla68k_cf.vh): two registered reads.  Its image is built
 * by pla_tests/gen_cf.cc for the uop_t of the build: the Verilator one
 * (raw_insn, clear_id and fetch_cycle, all zero in the ROM) or synthesis's.
 * For area the ROM holds only the columns that vary across the rows the
 * templates use (gen_crows68k.py: pla68k_crows_v.hex / _syn_v.hex); the
 * constant ones are put back as wiring (pla68k_crows_x.vh crow_expand), and
 * it is a dictionary of the distinct rows (CROW_DA-bit addresses): dec68k
 * reads a row's index from pla68k_crix (row address -> the indexes of that
 * row and the three after it) when the record enters its queue */
`include "pla68k_crows_x.vh"
`ifndef PLA_CROWS_HEX
`ifdef VERILATOR
`define PLA_CROWS_HEX "pla68k_crows_v.hex"
`else
`define PLA_CROWS_HEX "pla68k_crows_syn_v.hex"
`endif
`endif

module pla68k_crows #(parameter ROM_STYLE = "block") (input logic clk, input logic en,
                      input logic [CROW_DA-1:0] a0, input logic [CROW_DA-1:0] a1,
                      output pla_crow_t q0, output pla_crow_t q1);
   (* rom_style = ROM_STYLE *) logic [CROW_VW-1:0] rom [0:(1 << CROW_DA)-1];
   initial $readmemh(`PLA_CROWS_HEX, rom);
   logic [CROW_VW-1:0] r_q0, r_q1;
   assign q0 = crow_expand(r_q0);
   assign q1 = crow_expand(r_q1);
   always_ff@(posedge clk)
     begin
        if(en)
          begin
             r_q0 <= rom[a0];
             r_q1 <= rom[a1];
          end
     end
endmodule


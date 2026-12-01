`ifndef __fe_seq_vh__
`define __fe_seq_vh__

/* One field uop of the 68k front end (docs/FE68K_RTL.md): what a flow slot of
 * the uop sequencer (uop_seq.sv) holds and what a lane offers.  The fields are
 * fe68k.cc's fuop (fe_cxx.sv FO_*): uisa_uop.sv expands them into core uops.
 * An idle lane is all zero but eoi. */
typedef struct packed {
   logic       valid;
   uisa_pkg::uisa_op_t op;
   logic [5:0] rd;
   logic [5:0] rs1;
   logic [5:0] rs2;
   logic [31:0] imm;
   logic [31:0] pc;
   logic [31:0] npc;
   logic       eoi;      /* the last uop of its ICQ instruction (flow) */
   logic       pred;
   logic [31:0] ptgt;
   logic [`LG_BPU_TBL_SZ-1:0] bpu;
   logic [5:0] frec;     /* R2: uop.vh frec (FO_BPU bits 11:6) */
   logic       mc;       /* uop.vh mc: pc / npc are millicode addresses */
   logic       iend;     /* uop.vh insn_end: the 68k instruction ends here */
   logic [63:0] tag;     /* the pipetrace tag (Verilator debug; raw_insn is its low half):
                          * 64 bits so it never wraps (2^32 uops is a day of a Linux boot) */
   logic       bwb;      /* S7: folded base update, by binc */
   logic [15:0] binc;
   logic [3:0] mis;      /* MA: a byte piece of a split misaligned access */
   logic       ifault;   /* W6: a fetch-fault uop, its FC's S */
   logic       isup;
   logic       stop;     /* B5: uop.vh m68k_stop (FO_BWB bit 23) */
} fe_lane_t;

/* a uop from decoded fields: the op's attributes (uisa_attrs) and the fields
 * (fe_cxx.sv's lanes; pla_tests/gen_cf.cc's core-row build) */
function automatic uisa_pkg::uisa_dec_t fe_fields_dec(input uisa_pkg::uisa_op_t op, input logic [5:0] rd,
						      input logic [5:0] rs1, input logic [5:0] rs2,
						      input logic [31:0] imm);
   uisa_pkg::uisa_dec_t d;
   begin
      d = uisa_pkg::uisa_attrs(op);
      d.rd = rd;
      d.rs1 = rs1;
      d.rs2 = rs2;
      d.imm = imm;
      d.tie_violation = d.tied & (rs1 != rd);
      fe_fields_dec = d;
   end
endfunction

`include "pla68k.vh"

/* PLA slice: an instruction the uop sequencer expands itself, from the PLA
 * ROM (pla68k_rows.sv): the decode output register's record of it.  base /
 * len are its PLA map entry (pla68k_map.hex); the prediction is its last
 * uop's; tag is its first uop's (the rest follow: tag + step) */
typedef struct packed {
   logic [15:0] op;
   logic [63:0] w;       /* the words at pc + 2 .. pc + 9: w[15:0] at pc + 2 */
   logic [31:0] pc;
   logic [31:0] npc;
   logic       pred;
   logic [31:0] ptgt;
   logic [`LG_BPU_TBL_SZ-1:0] bpu;
   logic [5:0] frec;     /* R2: uop.vh frec */
   logic [63:0] tag;
   logic [PLA_ROW_A-1:0] base;
   logic [2:0] len;
} pla_rec_t;

`endif

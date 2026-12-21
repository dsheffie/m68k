/* detect68k's timing harness: its inputs from flops (fetch68k's queue and
 * the restart are flops in the front end), so out of context every path
 * is register to register. */
`include "pla68k.vh"
module detect68k_syn #(parameter BLK_W = 543) (input logic clk, input logic reset,
		     input logic [2:0] qn, input logic [4*BLK_W-1:0] q,
		     input logic rs_v, input logic [31:0] rs_pc, input logic out_room,
		     output logic out_v, output logic [31:0] out_pc, output logic [4:0] out_len,
		     output logic [175:0] out_win, output logic out_slow, output logic out_rsvd,
		     output pla_map_t out_map, output logic [1:0] out_hb, output logic [1:0] pop);
   logic [2:0] r_qn;
   logic [4*BLK_W-1:0] r_q;
   logic r_rs_v, r_room;
   logic [31:0] r_rs_pc;
   always_ff@(posedge clk)
     begin
	r_qn <= qn; r_q <= q; r_rs_v <= rs_v; r_rs_pc <= rs_pc; r_room <= out_room;
     end
   detect68k #(.BLK_W(BLK_W)) d(.clk(clk), .reset(reset), .qn(r_qn), .q(r_q), .rs_v(r_rs_v), .rs_pc(r_rs_pc),
				.out_room(r_room), .out_v(out_v), .out_pc(out_pc), .out_len(out_len), .out_win(out_win),
				.out_slow(out_slow), .out_rsvd(out_rsvd), .out_map(out_map), .out_hb(out_hb), .pop(pop),
				.sh_pc(32'd0), .sh_win(176'd0), .sh_n(5'd0), .sh_map('0),
				.dbg_len(), .dbg_fast(), .dbg_rsvd(), .dbg_etk(), .dbg_npc(), .dbg_win(), .dbg_n());
endmodule

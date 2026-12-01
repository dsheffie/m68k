/* R2 (FE68K.md "fetch records"): the fetch records' contents, and the
 * retire-time training made from them.  fetch68k.sv gives a record when it
 * makes a block (al_*: its index, line and the history at its start, the one
 * its predictions used); decode notes each branch it takes in the record of
 * the block its prediction is in (the one holding its last byte), keyed by
 * its end's parcel (note_*: its class, the prediction it went with, whether
 * fetch predicted it -- a BTB hit after decode's class check -- and its
 * direction, whether it is indirect).  When the core reports the branch
 * retired (rep_*: its end, target, outcome and record), the record gives
 * bp68k.sv's training command (up_*), as the model's retire_branch makes it:
 *
 *   cond   a conditional: the TAGE counts the outcome on the history fetch
 *          predicted it with (the record's), or, if fetch did not, the
 *          retired history before it (ret_ghr)
 *   btb    taken: the BTB learns its end, class and target
 *   ind    an indirect: the indirect-target predictor learns the target on
 *          the record's history; mis, whether the prediction missed
 *
 * A millicode branch (rep_mc) and a gexit train the model's tables, not
 * these.  Records hold 8 branches (a 16-byte line's parcels) each.
 *
 * R3: the jump-return table (fe68k.cc jret_t): 256 2-bit counters by a
 * return's end; the verify stage (rec68k.sv) reads it (jr_idx / jr_jump: a
 * return it has learned is a jump is an indirect jump), and a retired return
 * (noted rts) trains it, when the retired return stack's top is a call's
 * (ret_top_v), on whether its target was not that top. */
module trn68k(input logic clk,
	      input logic 	  reset,
	      input logic 	  al_v,
	      input logic [4:0]   al_frec,
	      input logic [31:0]  al_line,
	      input logic [47:0]  al_ghr,
	      input logic 	  note_v,
	      input logic [4:0]   note_frec,
	      input logic [2:0]   note_slot,
	      input logic [2:0]   note_cls,
	      input logic 	  note_ppred,
	      input logic 	  note_btb,
	      input logic 	  note_pht,
	      input logic 	  note_ind,
	      input logic 	  note_rts,
	      input logic [31:0]  note_ptgt,
	      input logic 	  rep_v,
	      input logic [31:0]  rep_npc,
	      input logic [31:0]  rep_target,
	      input logic 	  rep_took,
	      input logic [5:0]   rep_frec,
	      input logic 	  rep_mc,
	      input logic [47:0]  ret_ghr,
	      input logic [31:0]  ret_top,
	      input logic 	  ret_top_v,
	      input logic [31:0]  jr_idx,
	      output logic 	  jr_jump,
	      output logic 	  up_v,
	      output logic 	  up_cond,
	      output logic 	  up_took,
	      output logic 	  up_btb,
	      output logic 	  up_ind,
	      output logic 	  up_mis,
	      output logic [2:0]  up_cls,
	      output logic [31:0] up_end,
	      output logic [31:0] up_target,
	      output logic [47:0] up_ghr);

   localparam NFR = 16;
   localparam BC_COND = 3'd1;

   logic [27:0]  r_line[NFR];
   logic [47:0]  r_ghr[NFR];
   logic [7:0] 	 r_sv[NFR];
   logic [2:0] 	 r_scls[NFR][8];
   logic 	 r_sppred[NFR][8];
   logic 	 r_sbtb[NFR][8];
   logic 	 r_spht[NFR][8];
   logic 	 r_sind[NFR][8];
   logic 	 r_srts[NFR][8];
   logic [1:0] 	 r_jr[256];
   logic [31:0]  r_sptgt[NFR][8];

   logic 	 t_jr_v;
   logic [7:0] 	 t_jr_i;
   logic [1:0] 	 t_jr_n;

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     for(int i = 0; i < NFR; i++)
	       begin
		  r_sv[i] <= 8'd0;
	       end
	     for(int i = 0; i < 256; i++)
	       begin
		  r_jr[i] <= 2'd0;
	       end
	  end
	else
	  begin
	     if(al_v)
	       begin
		  r_line[al_frec[3:0]] <= al_line[31:4];
		  r_ghr[al_frec[3:0]] <= al_ghr;
		  r_sv[al_frec[3:0]] <= 8'd0;
	       end
	     if(note_v)
	       begin
		  r_sv[note_frec[3:0]][note_slot] <= 1'b1;
		  r_scls[note_frec[3:0]][note_slot] <= note_cls;
		  r_sppred[note_frec[3:0]][note_slot] <= note_ppred;
		  r_sbtb[note_frec[3:0]][note_slot] <= note_btb;
		  r_spht[note_frec[3:0]][note_slot] <= note_pht;
		  r_sind[note_frec[3:0]][note_slot] <= note_ind;
		  r_srts[note_frec[3:0]][note_slot] <= note_rts;
		  r_sptgt[note_frec[3:0]][note_slot] <= note_ptgt;
	       end
	     if(t_jr_v)
	       begin
		  r_jr[t_jr_i] <= t_jr_n;
	       end
	  end
     end

   logic [3:0] 	 t_i;
   logic [31:0]  t_e, t_actual;
   logic [2:0] 	 t_s;
   logic 	 t_found;

   always_comb
     begin
	t_i = rep_frec[3:0];
	t_e = rep_npc - 32'd2;
	t_s = t_e[3:1];
	t_found = rep_v && rep_frec[5] && !rep_mc && (t_e[31:4] == r_line[t_i]) && r_sv[t_i][t_s];
	t_actual = rep_took ? rep_target : rep_npc;
	up_cls = r_scls[t_i][t_s];
	up_cond = t_found && (up_cls == BC_COND);
	up_btb = t_found && rep_took;
	up_ind = t_found && r_sind[t_i][t_s];
	up_took = rep_took;
	up_end = rep_npc;
	up_mis = up_ind && ((r_sppred[t_i][t_s] ? r_sptgt[t_i][t_s] : rep_npc) != t_actual);
	up_target = up_ind ? t_actual : rep_target;
	up_ghr = (up_ind || r_spht[t_i][t_s]) ? r_ghr[t_i] : ret_ghr;
	up_v = up_cond || up_btb || up_ind;
	/* the jump-return table: read for decode, trained by a retired return */
	jr_jump = r_jr[jr_idx[8:1]] >= 2'd2;
	t_jr_i = rep_npc[8:1];
	t_jr_v = t_found && r_srts[t_i][t_s] && ret_top_v;
	t_jr_n = (rep_target != ret_top) ? ((r_jr[t_jr_i] == 2'd3) ? 2'd3 : r_jr[t_jr_i] + 2'd1) :
		 ((r_jr[t_jr_i] == 2'd0) ? 2'd0 : r_jr[t_jr_i] - 2'd1);
     end
endmodule

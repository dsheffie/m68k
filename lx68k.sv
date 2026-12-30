`include "machine.vh"
`include "rob.vh"
`include "uop.vh"
`include "fe_seq.vh"

/* lx68k: three kinds of flow longer than low68k's (docs/FE68K.md "FMOVEM"),
 * on lf68k's hand port: one piece of at most 4 core uops a cycle.
 *
 * 1. FMOVEM.X of FP0-FP7 with a list in the instruction.  The registers go in
 * the order FP0 to FP7 at ascending addresses, 12 bytes each, the bits as
 * they are:
 *
 *   to memory, for each register:	fgetex, fgethi, fgetlo, a store
 *					two stores
 *   to registers, for each register:	three loads, fsethi f8+n
 *					fsetlo f8+n
 *     then				fmov.x fpn, f8+n, 4 a piece
 *   and last				the base update; fcond f (the FPU used)
 *
 * Each register is one ICQ instruction (chunk), each fmov.x piece one, and the
 * last piece one.  The rules for a flow of several (fe68k_scope.hh chunk_flow)
 * hold: no load follows a guest write (P1: hence f8-f15, and an access fault
 * leaves FP0-FP7 as they were), the base is written last (P2), and the stores'
 * data are registers nothing here writes (P3).
 *
 * The rest stays the routine's (fpd.c fmovem_data): an indexed address, the
 * list in a data register, an empty list, and an MA re-run.
 *
 * 2. FMOVE.X FPm,<ea>, not indexed: the flow of flows.yaml, fcvt.x.x, fgetex,
 * fgethi, fgetlo; the three stores and fexc; then the base update, an ICQ
 * instruction of its own (9 uops do not fit one).
 *
 * 3. A flow the row walker (lw68k) lowered to one ICQ instruction: its uops
 * as they are, in order.  Only the flows to be cut or split (an MA re-run)
 * need the long-flow engine (lfe68k). */
module lx68k(clk, reset, flush, take, take_wk, wk_u, wk_n, wk_busy, op, cmd, e16, e32, pc, npc, frec, tag, go, busy, busy_n, v, lanes, plen);
   input logic clk;
   input logic reset;
   input logic flush;                    /* a restart: the flow is dropped */
   input logic take;
   input logic take_wk;                  /* with take: the walker's flow */
   input lfe_u_t wk_u[16];               /* (held while wk_busy) */
   input logic [4:0] wk_n;
   output logic wk_busy;
   input logic [15:0] op, cmd, e16;
   input logic [31:0] e32, pc, npc;
   input logic [5:0] frec;
   input logic [63:0] tag;
   input logic go;                       /* the hand port takes the piece this cycle */
   output logic busy;
   output logic busy_n;                  /* busy after this cycle */
   output logic v;                       /* a piece is ready */
   output fe_lane_t lanes[4];
   output logic [2:0] plen;

   import uisa_pkg::*;

   typedef enum logic [2:0] {S_IDLE, S_SHAPE, S_REG0, S_REG1, S_MOV, S_END, S_WK} st_t;
   st_t r_st, n_st;

   logic [15:0] r_op, r_e16;
   logic [31:0] r_e32, r_pc, r_npc;
   logic [5:0] r_frec;
   logic [63:0] r_tag, n_tag;
   logic [7:0] r_list;                   /* bit n: FPn */
   logic r_to_mem;
   logic r_fmx;                          /* FMOVE.X, of r_fn */
   logic [2:0] r_fn;
   logic [3:0] r_wi, n_wi;               /* the walker's flow: the next uop, and how many */
   logic [4:0] r_wn;
   logic [7:0] r_rem, n_rem;             /* the registers left in this pass */
   logic [5:0] r_base;                   /* the address: a register and a displacement */
   logic [31:0] r_disp, n_disp;
   logic r_pv, n_pv;
   logic [2:0] r_plen, n_plen;
   fe_lane_t r_lanes[4], n_lanes[4];

   logic [7:0] t_list, t_mov_rem[5];
   logic [3:0] t_cnt;
   logic [31:0] t_bytes;
   logic [2:0] t_mode, t_reg, t_n, t_mn[4];
   logic [5:0] t_an, t_fr;
   logic t_adv, t_wb, t_fmx, t_go;
   lfe_u_t t_wu[4];
   logic [4:0] t_wx[5];
   logic [2:0] t_wc[5];

   function automatic logic [2:0] ffs8(input logic [7:0] m);
      ffs8 = m[0] ? 3'd0 : m[1] ? 3'd1 : m[2] ? 3'd2 : m[3] ? 3'd3 : m[4] ? 3'd4 : m[5] ? 3'd5 : m[6] ? 3'd6 : 3'd7;
   endfunction

   function automatic logic is_wb(input uisa_op_t o);   /* (two core uops: low68k_fn.vh) */
      is_wb = (o >= UISA_ST_8_PRE_H) && (o <= UISA_ST_32_POST_GA);
   endfunction

   assign wk_busy = (r_st == S_WK);
   assign busy = (r_st != S_IDLE) || r_pv;
   assign busy_n = !flush && ((n_st != S_IDLE) || n_pv);
   assign v = r_pv;
   assign lanes = r_lanes;
   assign plen = r_plen;

   always_comb
     begin
	/* the list's bit 7 is FP0, but FP7 for -(An) */
	for(int i = 0; i < 8; i++)
	  begin
	     t_list[i] = (op[5:3] == 3'd4) ? cmd[i] : cmd[7 - i];
	  end
	t_fmx = !cmd[15];
	if(t_fmx)
	  begin
	     t_list = 8'd1;   /* (one register's 12 bytes) */
	  end
	t_mode = r_op[5:3];
	t_reg = r_op[2:0];
	t_an = {3'b101, t_reg};
	t_wb = (t_mode == 3'd3) || (t_mode == 3'd4);
	t_cnt = 4'd0;
	for(int i = 0; i < 8; i++)
	  begin
	     t_cnt = t_cnt + {3'd0, r_list[i]};
	  end
	/* 12 bytes a register: 8 + 4 */
	t_bytes = {25'd0, t_cnt, 3'd0} + {26'd0, t_cnt, 2'd0};
     end

   always_comb
     begin
	n_st = r_st;
	n_rem = r_rem;
	n_disp = r_disp;
	n_tag = r_tag;
	n_wi = r_wi;
	n_pv = r_pv && !go;
	n_plen = r_plen;
	n_lanes = r_lanes;
	t_n = ffs8(r_rem);
	t_fr = {3'b000, t_n};
	t_mov_rem[0] = r_rem;
	for(int l = 0; l < 4; l++)
	  begin
	     t_mn[l] = ffs8(t_mov_rem[l]);
	     t_mov_rem[l + 1] = t_mov_rem[l] & (t_mov_rem[l] - 8'd1);
	  end
	/* the walker's next uops: as many as 4 core uops hold */
	t_wc[0] = 3'd0;
	t_wx[0] = {1'b0, r_wi};
	t_go = 1'b1;
	for(int l = 0; l < 4; l++)
	  begin
	     t_wx[l + 1] = t_wx[l] + 5'd1;
	     t_wu[l] = wk_u[{1'b0, t_wx[l][2:0]}];   /* (8 uops at most) */
	     t_wc[l + 1] = t_wc[l] + (is_wb(t_wu[l].op) ? 3'd2 : 3'd1);
	  end
	t_adv = (r_st != S_IDLE) && (r_st != S_SHAPE) && (!r_pv || go);
	if(t_adv)
	  begin
	     n_pv = 1'b1;
	     for(int l = 0; l < 4; l++)
	       begin
		  n_lanes[l] = '0;
		  n_lanes[l].pc = r_pc;
		  n_lanes[l].npc = r_npc;
		  n_lanes[l].ptgt = r_npc;
		  n_lanes[l].frec = r_frec;
		  n_lanes[l].tag = r_tag + 64'(l);
	       end
	  end
	case(r_st)
	  S_SHAPE:
	    begin
	       n_st = S_REG0;
	    end
	  S_REG0:
	    begin
	       if(t_adv)
		 begin
		    n_plen = 3'd4;
		    n_lanes[0].valid = 1'b1;
		    n_lanes[1].valid = 1'b1;
		    n_lanes[2].valid = 1'b1;
		    n_lanes[3].valid = 1'b1;
		    n_lanes[0].rd = 6'd1;
		    n_lanes[1].rd = 6'd2;
		    n_lanes[2].rd = 6'd3;
		    if(r_to_mem)
		      begin
			 n_lanes[0].op = UISA_FGETEX;
			 n_lanes[1].op = UISA_FGETHI;
			 n_lanes[2].op = UISA_FGETLO;
			 n_lanes[0].rs1 = t_fr;
			 n_lanes[1].rs1 = t_fr;
			 n_lanes[2].rs1 = t_fr;
			 n_lanes[3].op = UISA_ST_32_GD;
			 n_lanes[3].rd = 6'd1;
			 n_lanes[3].rs1 = r_base;
			 n_lanes[3].imm = r_disp;
			 if(r_fmx)
			   begin
			      n_lanes[0].op = UISA_FCVT_X_X;
			      n_lanes[1].op = UISA_FGETEX;
			      n_lanes[2].op = UISA_FGETHI;
			      n_lanes[3].op = UISA_FGETLO;
			      n_lanes[0].rd = 6'd10;
			      n_lanes[1].rd = 6'd1;
			      n_lanes[2].rd = 6'd2;
			      n_lanes[3].rd = 6'd3;
			      n_lanes[0].rs1 = {3'b000, r_fn};
			      n_lanes[1].rs1 = 6'd10;
			      n_lanes[2].rs1 = 6'd10;
			      n_lanes[3].rs1 = 6'd10;
			      n_lanes[3].imm = 32'd0;
			   end
		      end
		    else
		      begin
			 n_lanes[0].op = UISA_LD_32_GD;
			 n_lanes[1].op = UISA_LD_32_GD;
			 n_lanes[2].op = UISA_LD_32_GD;
			 n_lanes[0].rs1 = r_base;
			 n_lanes[1].rs1 = r_base;
			 n_lanes[2].rs1 = r_base;
			 n_lanes[0].imm = r_disp;
			 n_lanes[1].imm = r_disp + 32'd4;
			 n_lanes[2].imm = r_disp + 32'd8;
			 n_lanes[3].op = UISA_FSETHI;
			 n_lanes[3].rd = {3'b001, t_n};
			 n_lanes[3].rs1 = 6'd1;
			 n_lanes[3].rs2 = 6'd2;
		      end
		    n_st = S_REG1;
		 end
	    end
	  S_REG1:
	    begin
	       if(t_adv)
		 begin
		    n_lanes[0].valid = 1'b1;
		    if(r_to_mem)
		      begin
			 n_plen = 3'd2;
			 n_lanes[1].valid = 1'b1;
			 n_lanes[0].op = UISA_ST_32_GD;
			 n_lanes[1].op = UISA_ST_32_GD;
			 n_lanes[0].rd = 6'd2;
			 n_lanes[1].rd = 6'd3;
			 n_lanes[0].rs1 = r_base;
			 n_lanes[1].rs1 = r_base;
			 n_lanes[0].imm = r_disp + 32'd4;
			 n_lanes[1].imm = r_disp + 32'd8;
			 n_lanes[1].eoi = 1'b1;
			 if(r_fmx)
			   begin
			      n_plen = 3'd4;
			      n_lanes[2].valid = 1'b1;
			      n_lanes[3].valid = 1'b1;
			      n_lanes[2].op = UISA_ST_32_GD;
			      n_lanes[0].rd = 6'd1;
			      n_lanes[1].rd = 6'd2;
			      n_lanes[2].rd = 6'd3;
			      n_lanes[2].rs1 = r_base;
			      n_lanes[0].imm = r_disp;
			      n_lanes[1].imm = r_disp + 32'd4;
			      n_lanes[2].imm = r_disp + 32'd8;
			      n_lanes[3].op = UISA_FEXC;
			      n_lanes[1].eoi = 1'b0;
			      n_lanes[3].eoi = 1'b1;
			      n_lanes[3].iend = !t_wb;
			   end
		      end
		    else
		      begin
			 n_plen = 3'd1;
			 n_lanes[0].op = UISA_FSETLO;
			 n_lanes[0].rd = {3'b001, t_n};
			 n_lanes[0].rs1 = 6'd3;
			 n_lanes[0].eoi = 1'b1;
		      end
		    n_disp = r_disp + 32'd12;
		    n_rem = r_rem & (r_rem - 8'd1);
		    n_st = S_REG0;
		    if(n_rem == 8'd0)
		      begin
			 n_rem = r_list;
			 n_st = (r_fmx && !t_wb) ? S_IDLE : r_to_mem ? S_END : S_MOV;
		      end
		 end
	    end
	  S_MOV:
	    begin
	       if(t_adv)
		 begin
		    n_plen = 3'd0;
		    for(int l = 0; l < 4; l++)
		      begin
			 if(t_mov_rem[l] != 8'd0)
			   begin
			      n_plen = 3'(l + 1);
			      n_lanes[l].valid = 1'b1;
			      n_lanes[l].op = UISA_FMOV_X;
			      n_lanes[l].rd = {3'b000, t_mn[l]};
			      n_lanes[l].rs1 = {3'b001, t_mn[l]};
			      n_lanes[l].eoi = (l == 3) || (t_mov_rem[l + 1] == 8'd0);
			   end
		      end
		    n_rem = t_mov_rem[4];
		    if(t_mov_rem[4] == 8'd0)
		      begin
			 n_st = S_END;
		      end
		 end
	    end
	  S_END:
	    begin
	       if(t_adv)
		 begin
		    n_plen = t_wb ? 3'd2 : 3'd1;
		    n_lanes[0].valid = 1'b1;
		    n_lanes[0].op = UISA_FCOND;   /* (condition f, displacement 0) */
		    n_lanes[0].eoi = !t_wb;
		    n_lanes[0].iend = !t_wb;
		    if(t_wb)
		      begin
			 n_lanes[1].valid = 1'b1;
			 n_lanes[1].op = UISA_ADDI;
			 n_lanes[1].rd = t_an;
			 n_lanes[1].rs1 = t_an;
			 n_lanes[1].imm = (t_mode == 3'd4) ? 32'd0 - t_bytes : t_bytes;
			 n_lanes[1].eoi = 1'b1;
			 n_lanes[1].iend = 1'b1;
		      end
		    if(r_fmx)
		      begin
			 n_plen = 3'd1;   /* (the base update alone) */
			 n_lanes[0] = n_lanes[1];
			 n_lanes[0].tag = r_tag;
			 n_lanes[1].valid = 1'b0;
		      end
		    n_st = S_IDLE;
		 end
	    end
	  S_WK:
	    begin
	       if(t_adv)
		 begin
		    n_plen = 3'd0;
		    for(int l = 0; l < 4; l++)
		      begin
			 t_go = t_go && (t_wx[l] < r_wn) && (t_wc[l + 1] <= 3'd4);
			 if(t_go)
			   begin
			      n_plen = 3'(l + 1);
			      n_wi = t_wx[l + 1][3:0];
			      n_lanes[l].valid = 1'b1;
			      n_lanes[l].op = t_wu[l].op;
			      n_lanes[l].rd = t_wu[l].rd;
			      n_lanes[l].rs1 = t_wu[l].rs1;
			      n_lanes[l].rs2 = t_wu[l].rs2;
			      n_lanes[l].imm = t_wu[l].imm;
			      if(t_wx[l + 1] == r_wn)
				begin
				   n_lanes[l].eoi = 1'b1;
				   n_lanes[l].iend = 1'b1;
				   n_st = S_IDLE;
				end
			   end
		      end
		 end
	    end
	  default:
	    begin
	    end
	endcase
	if(t_adv)
	  begin
	     n_tag = r_tag + {61'd0, n_plen};
	  end
	if(take)
	  begin
	     n_st = take_wk ? S_WK : S_SHAPE;
	     n_wi = 4'd0;
	     n_rem = t_list;
	     n_tag = tag;
	  end
	else if(r_st == S_SHAPE)
	  begin
	     /* the first address */
	     n_disp = (t_mode == 3'd4) ? 32'd0 - t_bytes :
		      (t_mode == 3'd5) ? {{16{r_e16[15]}}, r_e16} :
		      (t_mode != 3'd7) ? 32'd0 :
		      (t_reg == 3'd0) ? {{16{r_e16[15]}}, r_e16} :
		      (t_reg == 3'd1) ? r_e32 : r_pc + 32'd4 + {{16{r_e16[15]}}, r_e16};
	  end
     end

   always_ff@(posedge clk)
     begin
	r_st <= (reset || flush) ? S_IDLE : n_st;
	r_pv <= !reset && !flush && n_pv;
	r_rem <= n_rem;
	r_disp <= n_disp;
	r_wi <= n_wi;
	r_tag <= n_tag;
	r_plen <= n_plen;
	r_lanes <= n_lanes;
	if(take)
	  begin
	     r_op <= op;
	     r_e16 <= e16;
	     r_e32 <= e32;
	     r_pc <= pc;
	     r_npc <= npc;
	     r_frec <= frec;
	     r_list <= t_list;
	     r_to_mem <= cmd[13];
	     r_fmx <= t_fmx;
	     r_fn <= cmd[9:7];
	     r_wn <= wk_n;
	     r_base <= (op[5:3] == 3'd7) ? 6'd0 : {3'b101, op[2:0]};
	  end
     end
endmodule // lx68k

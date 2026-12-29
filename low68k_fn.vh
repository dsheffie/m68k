/* low68k_fn.vh: N9 step 2 -- the lowering's types and helpers, shared by
 * low68k.sv (the one-cycle lowering) and lw68k.sv (the row walker).
 * Included inside the module, after uisa_pkg is imported. */
   typedef struct packed {
      logic       idx;
      logic [9:0] op;
      logic [7:0] ik;
      logic [2:0] ioff;
      logic [2:0] rd_sel;
      logic [5:0] rd_c;
      logic [2:0] rs1_sel;
      logic [5:0] rs1_c;
      logic [2:0] rs2_sel;
      logic [5:0] rs2_c;
      logic [3:0] imm_sel;
      logic [31:0] imm_c;
   } xrow_t;

   /* a writeback store (st.N.pre / .post: two core uops, fe68k_scope.hh core_uops) */
   function automatic logic is_wb(input uisa_op_t o);
      is_wb = (o >= UISA_ST_8_PRE_H) && (o <= UISA_ST_32_POST_GA);
   endfunction
   function automatic logic f_reads(input logic idx, input uisa_op_t o, input logic [5:0] rd, input logic [5:0] rs1,
				    input logic [5:0] rs2, input logic [5:0] x, input logic [5:0] r);
      uisa_dec_t a;
      a = uisa_attrs(o);
      f_reads = idx ? ((rs1 == r) || (x == r)) :
		((a.reads_rs1 && (rs1 == r)) || (a.reads_rs2 && (rs2 == r)) || (a.reads_rd && (rd == r)) ||
		 (is_wb(o) && (rs2 == r)));
   endfunction
   function automatic logic f_writes(input logic idx, input uisa_op_t o, input logic [5:0] rd, input logic [5:0] r);
      uisa_dec_t a;   /* (not uisa_attrs(o).writes_rd: low68k.sv t_at) */
      a = uisa_attrs(o);
      f_writes = idx ? (rd == r) : (a.writes_rd && (rd == r) && (r != 6'd0));
   endfunction
   function automatic logic is_temp(input logic [5:0] r);
      is_temp = (r >= 6'd27) && (r <= 6'd31);
   endfunction

   /* a lowered uop in a slot (valid, the fields, the base-update fold) */
   typedef struct packed {
      logic v;
      uisa_op_t op;
      logic [5:0] rd, rs1, rs2;
      logic [31:0] imm;
      logic bwb;
      logic [15:0] binc;
   } lslot_t;

   /* Machine::imm at the adjusted offset a (bytes from pc; the 11 words
    * from the opword: W[16 i +: 16] at pc + 2 i): pla_resolve's kinds, the
    * pc-relative ones from a */
   function automatic logic [31:0] resolve_at(input logic [7:0] ik, input logic [4:0] a, input logic [31:0] c,
					      input logic [175:0] W);
      logic [15:0] h, l;
      logic [31:0] s16, s8, l32, v;
      begin
	 h = (a[4:1] <= 4'd10) ? W[16 * a[4:1] +: 16] : 16'd0;
	 l = (a[4:1] + 4'd1 <= 4'd10) ? W[16 * (a[4:1] + 4'd1) +: 16] : 16'd0;
	 s16 = {{16{h[15]}}, h};
	 s8 = {{24{h[7]}}, h[7:0]};
	 l32 = {h, l};
	 case(ik[5:0])
	   6'd1, 6'd3, 6'd6: v = s16;
	   6'd2: v = s8;
	   6'd4, 6'd7: v = l32;
	   6'd5: v = {24'd0, h[7:0]};
	   6'd8: v = s16 + 32'd2;
	   6'd9: v = l32 + 32'd2;
	   6'd10: v = s16 + {27'd0, a};
	   6'd11: v = s8 + {27'd0, a};
	   /* the bitfield kinds (Machine::imm_at; BF_PACK(off, wid) = off | wid << 5) */
	   6'd12: v = {30'd0, h[10:9]};                                             /* bfb */
	   6'd13, 6'd14, 6'd15, 6'd16:                                              /* bfm1-4 */
	     v = {22'd0, h[4:0], 5'(6'd32 - {ik[2:0] - 3'd4, 3'd0} + {3'd0, h[8:6]})};
	   6'd17: v = {22'd0, h[4:0], h[10:6]};                                    /* bfr */
	   6'd18: v = {22'd0, h[4:0], 5'(6'd32 - ((h[4:0] == 5'd0) ? 6'd32 : {1'b0, h[4:0]}))};   /* bfi */
	   default: v = 32'd0;
	 endcase
	 if(ik[7])
	   begin
	      v = 32'd0 - v;
	   end
	 resolve_at = (ik[5:0] == 6'd0) ? c : v + c;
      end
   endfunction
   function automatic logic [15:0] word_at(input logic [4:0] a, input logic [175:0] W);
      word_at = (a[4:1] <= 4'd10) ? W[16 * a[4:1] +: 16] : 16'd0;
   endfunction
   /* Machine::full_disp_bytes: -1 a reserved word */
   function automatic int disp_bytes(input logic [15:0] x);
      int b;
      b = (x[5:4] == 2'd0) ? -1 : (x[5:4] == 2'd1) ? 0 : (x[5:4] == 2'd2) ? 2 : 4;
      if((b < 0) || x[3] || (x[2:0] == 3'd4) || (x[6] && (x[2:0] > 3'd3)))
	begin
	   disp_bytes = -1;
	end
      else
	begin
	   disp_bytes = b + ((x[1:0] == 2'd2) ? 2 : (x[1:0] == 2'd3) ? 4 : 0);
	end
   endfunction

   /* an XSEL row as pla_sub's uop: sel 5 / 6 the extension word's registers */
   function automatic logic [5:0] xreg_of(input logic [2:0] sel, input logic [5:0] c, input logic [15:0] o,
					  input logic [5:0] x1, input logic [5:0] x2);
      xreg_of = (sel == 3'd5) ? x1 : (sel == 3'd6) ? x2 : pla_reg(sel, c, o);
   endfunction

`include "pla68k_fpop.vh"
   /* an FPU variant's op for its row's fadd.r (f: {valid, one operand, op});
    * a one-operand op's source is the row's rs2 */
   function automatic pla_uop_t fpop_sub(input pla_uop_t u, input logic [11:0] f);
      pla_uop_t t;
      logic hit;
      hit = f[11] && !u.idx && (u.op == 10'(UISA_FADD_R));
      t = u;
      t.op = hit ? f[9:0] : u.op;
      t.rs1 = (hit && f[10]) ? u.rs2 : u.rs1;
      fpop_sub = t;
   endfunction // fpop_sub

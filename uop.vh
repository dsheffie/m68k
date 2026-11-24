`ifndef __uop_hdr__
`define __uop_hdr__

`include "machine.vh"

typedef enum logic [8:0]
  {
   MFC1 = 'd42,
   MTC1 = 'd43,
   LW = 'd44,
   LB = 'd45,
   LBU = 'd46,
   LH = 'd47,
   LHU = 'd48,
   SB = 'd49,
   SH = 'd50,
   SW = 'd51,
   MTC1_MERGE = 'd70,
   MFC1_MERGE = 'd71,
   NOP = 'd75,
   LD = 'd88,
   SD = 'd89,
   II = 'd118,
   IRQ = 'd119,
   CHWB = 'd122,      /* CACHE D Hit-Writeback -- mem uop, dtlb-translated (mapped K2SEG buffers) */
   CHWBINV = 'd123,   /* CACHE D Hit-Writeback-Invalidate -- mem uop */
   CHINV = 'd124,     /* CACHE D Hit-Invalidate -- mem uop */
   /* branch-and-link REGIMM variants (BGEZAL/BGEZALL already above) */
   /* register/immediate traps (the immediate forms reuse these ops with
    * srcB_valid=0 and compare against the sign-extended imm; TEQ/TNE reused) */
   /* FP loads/stores */
   LWC1,
   SWC1,
   LDC1,
   SDC1,
   CFC1,  /* move from FP control reg (FCR0=FIR / FCR31=FCSR) -> GPR */
   CTC1,  /* move GPR -> FP control reg (FCR31=FCSR) */
   DMTC1, /* 64-bit GPR -> FPR move (full reg, no sign-ext) */
   DMFC1, /* 64-bit FPR -> GPR move (full reg) */
   /* FP arithmetic (COP1) -- routed to the FP issue queue / fpu unit.
    * Names match mipscore's fpu.sv (which fpu.sv references). */
   SP_ADD,
   DP_ADD,
   SP_SUB,
   DP_SUB,
   SP_MUL,
   DP_MUL,
   /* FP divide / sqrt: NOT implemented in hardware -- the fpu just raises the
    * Unimplemented-Op (E) bit so they fault (FPE, ExcCode 15, FCSR.Cause.E) and
    * the OS soft-float emulator handles them. */
   SP_DIV,
   DP_DIV,
   SP_SQRT,
   DP_SQRT,
   /* FP compares: all 16 C.cond predicates, cond[3:0] carried in uop.imm[6:3]
    * (cc index in imm[2:0]); writes the FCR condition-code bit */
   SP_CMP,
   DP_CMP,
   /* FP sign ops (single-cycle, bit-twiddle): abs / neg / mov */
   SP_ABS,
   DP_ABS,
   SP_NEG,
   DP_NEG,
   SP_MOV,
   DP_MOV,
   /* FP branches (read the FCR condition-code bit; run in the int pipe) */
   BC1T,
   BC1F,
   BC1TL,
   BC1FL,
   /* FP converts -- single-cycle (fpu_f2i / fpu_i2f), share the FP writeback
    * port with the multi-cycle fpu via r_fp_wb_bitvec.  f2i = FP->int, i2f = int->FP. */
   TRUNC_W_S,  /* f2i, single src, W dst, RZ */
   TRUNC_W_D,  /* f2i, double src, W dst, RZ */
   CVT_S_W,    /* i2f, W src, single dst, FCSR.RM */
   CVT_D_W,    /* i2f, W src, double dst, FCSR.RM */
   CVT_S_D,    /* f2f, double src -> single dst (narrow, FCSR.RM, E-trap on underflow/denorm) */
   CVT_D_S,    /* f2f, single src -> double dst (widen, exact) */
   /* f2i->W with selectable rounding (ROUND/CEIL/FLOOR/CVT.W); rm carried in imm:
    * imm[2]=1 -> FCSR.RM (CVT.W); else imm[1:0] = fixed rm (RN/RP/RM). src fmt by op. */
   CVT_W_S,
   CVT_W_D,
   /* f2i->L (64-bit): ROUND/TRUNC/CEIL/FLOOR.L + CVT.L; same imm rm carrier
    * (imm[1:0]=RZ for TRUNC.L).  dst_long=1.  src fmt by op. */
   CVT_L_S,
   CVT_L_D,
   /* i2f from L (64-bit int -> float/double); src_long=1.  dst fmt by op. */
   CVT_S_L,
   CVT_D_L,
   /* catch-all: any COP1 op not implemented in HW -> raise Unimplemented (E) like
    * div/sqrt, so the OS soft-float emulator handles it instead of SIGILL. */
   FP_UNIMPL,
   /* Zero-compare branches decoded into their OWN uops so exec compares against a
    * literal 0 instead of reading $zero through the PRF/forwarding network.
    * `beqz rs' IS `beq rs,$zero' and `b lbl' IS `beq $0,$0', so today every one of
    * them reads physreg 0 (measured: 10240 physreg-0 port-B reads in one ds hammer
    * run).  These carry NO srcB, which removes that read, drops a source from the
    * ALU scheduler's O(N^2) wakeup, and makes the branch immune to $zero
    * corruption on the bypass.  BRA is `beq $0,$0' -- taken, no sources at all.
    * APPENDED AT THE END ON PURPOSE: this enum mixes explicit 'dN entries with
    * IMPLICIT ones, so inserting in the middle silently renumbers everything
    * downstream (it collided with BLTZAL/BLTZALL/TGE when tried). */
   /* Same treatment for the register-form traps.  GCC's divide-by-zero guard is
    * exactly `teq'/`tne' against $zero (and the `break 0x7' that the SIGFPE
    * signature fires), so these were reading physreg 0 on the operand that decides
    * whether the trap fires.  TEQZ/TNEZ carry only the non-zero operand.
    * teq $0,$0 / tne $0,$0 are degenerate and stay plain TEQ/TNE. */
   /* Single-source bitwise complement.  `nor rd,rs,$0' is the canonical MIPS
    * `not rd,rs'.  NOR(x,x) yields the same value without reading physreg 0,
    * but still occupies TWO register read ports -- which defeats the point if
    * we ever want to exploit single-reader uops to shrink the RF port count.
    * NOT reads exactly one source. */
   /* Overflow-CHECK forms of the trapping arithmetic: `add $0,rs,rt' and friends.
    * These are documented MIPS idioms -- the result is discarded but Integer
    * Overflow is STILL raised (the exception is independent of rd/rt; interpret.cc
    * raises it before the gpr[] write), so they cannot be folded to NOP the way
    * `addu $0,..' can -- that silently disarms the check.  Nor can they keep the
    * trapping opcode: ADD & co. assert t_wr_int_prf, and with dst_valid=0 the dst
    * field keeps its default of 0, which the (unguarded) bypass compares would then
    * match against every concurrent $zero read.  The CHK forms keep the trap and
    * have NO destination, so they are not int-PRF writers and can never present
    * dst==0 to the bypass.  One per {overflow signal, operand-mux group}: the csa
    * operand selects in exec.sv key off the opcode and MUST list these. */
   /* Branch-LIKELY zero compares.  `beqzl rs' IS `beql rs,$0' and `bnezl rs' IS
    * `bnel rs,$0', so they read physreg 0 exactly like the non-likely forms that
    * BEQZ/BNEZ already fixed -- these were simply missed.  They matter in a
    * workload the earlier measurements could not see: modern gcc emits NO
    * branch-likely (0 in wc/dhrystone/hello), but big-csmith has 7942 of them,
    * 514 with a $0 operand, and MIPSpro-built IRIX code uses them idiomatically
    * -- IRIX being where this bug was first observed.
    * Identical to BEQZ/BNEZ except t_mispred_br also asserts when NOT taken,
    * which is how the likely form nullifies its delay slot. */
   /* Zero-extended immediate load.  `ori rt,$0,imm' is how gas builds any constant
    * that does not fit a signed 16-bit `li' -- measured 1935 static occurrences
    * across wc+dhrystone+big-csmith+hello, the largest remaining physreg-0 reader
    * after `move' was fixed.  MOVI cannot be reused: it SIGN-extends, so it is
    * wrong whenever imm[15] is set.  Same uop serves `xori rt,$0,imm'. */
   /* Single-source compare-against-zero forms of slt/sltu.
    *   sltu rd,$0,rt  ==  (rt != 0)   -> SNEZ   (461 occurrences)
    *   slt  rd,$0,rt  ==  (rt >  0)   -> SGTZ   (16)
    *   slt  rd,rs,$0  ==  (rs <  0)   -> SLTZ   (0 measured; same arm, free)
    * (sltu rd,rs,$0 is unsigned `< 0' -- statically 0 -> MOVI, no uop needed.) */
   /* 32-bit negate, single source.  `subu rd,$0,rt' is `negu rd,rt' -- 6039 static
    * occurrences across wc+dhrystone+big-csmith+hello, the last large physreg-0
    * reader.  Result is sign-extended like SUBU. */
   /* TRAPPING negate: `sub rd,$0,rt' (gas/objdump spell it `neg rd,rt').  Unlike
    * NEG it can raise Integer Overflow -- but for exactly ONE input, rt ==
    * INT_MIN, because -INT_MIN is not representable in 32 bits.  It is NOT
    * "trap if negative": the overflow rule needs the result sign to differ from
    * the minuend's, and with a $0 minuend only 0x80000000 does that.  So the
    * whole overflow condition collapses to a single equality. */
   /* ARM-requested cache maintenance, injected by decode like an IRQ (see
    * core.sv ext_flush_req); the page's physical address rides in {jmp_imm, imm}.
    * Not architectural instructions: they never count as retired. */
   XFLUSH,       /* whole L1D then L2: write back + invalidate */
   XPG_WBINV,    /* one page, before a transfer: write back + invalidate (L1D, then L2) */
   XPG_INV,      /* one page, after a deposit: drop, no write back (L2, then L1D) */
   /* ENABLE_MIPS4 (MIPS IV): rd = (rt != 0 / == 0) ? rs : rd.  srcA = rs, srcB = rd
    * (renamed: the old rd), srcC = rt, read only as its physical register's zero flag */
   /* ENABLE_MIPS4 (MIPS IV movt/movf): rd = (FCC[cc] == tf) ? rs : rd.  srcA = rs,
    * srcB = rd (renamed: the old rd), the renamed FCC like BC1x (fcr_src_valid,
    * hilo_src), cc in srcC (not renamed), tf in imm[0] */
   MOVCI,
   /* ENABLE_MIPS4 (MIPS IV movt/movf/movz/movn.fmt): fd = cond ? fs : fd.  srcA = fs,
    * srcB = fd (renamed: the old fd); imm[5:4] = 0 FCC (imm[2:0] cc, imm[3] tf),
    * 1 movz / 2 movn on GPR rt = srcC (int-renamed, read as its zero flag) */
   FP_CMOV,
   /* ENABLE_MIPS4 (MIPS IV COP1X): fd = fs*ft + fr / fs*ft - fr / -(fs*ft + fr) /
    * -(fs*ft - fr).  NOT fused (R5000/R10000, IV ISA): the product is rounded first.
    * srcA = fs, srcB = ft, srcC = fr (FP).  fpu.sv: a mul pass, then the rounded
    * product goes round again through the adder FPU_LAT later. */
   SP_MADD,
   DP_MADD,
   SP_MSUB,
   DP_MSUB,
   SP_NMADD,
   DP_NMADD,
   SP_NMSUB,
   DP_NMSUB,
   /* ENABLE_MIPS4 (MIPS IV): fd = 1/fs and 1/sqrt(fs) on the divider (uni_divider):
    * recip is a divide of 1.0; rsqrt a square root, then 1.0 / the rounded root */
   SP_RECIP,
   DP_RECIP,
   SP_RSQRT,
   DP_RSQRT,
   /* R10000 secondary-cache CACHE ops (decode_mips.sv r10k_cache_act CA_BLK_*): one
    * mem uop each, carried to the L2 as MEM_BLK_* for the 128-byte block */
   CHBWBINV,   /* 0x17 Hit WB-Inv S */
   CHBINV,     /* 0x13 Hit Inv S */
   CHBIDX,     /* 0x03 Index WB-Inv S */
   /* ---- SPARC V8 (decode_sparc.sv).  Conventions shared by every S_* op:
    *   operand 2 = srcB_valid ? R[srcB] : the sign-extended 32-bit immediate in
    *   {jmp_imm[15:0], imm} (simm13 / sethi imm22<<10 / a branch or call byte
    *   displacement);
    *   icc lives in the integer PRF beside the value (as r_prf_zero does): an
    *   icc writer sets flags_dst_valid and writes NZVC into its own dst physical
    *   register, and always has dst_valid (rd = %g0, e.g. cmp, still allocates a
    *   register; rename just leaves %g0 unmapped).  A flags RAT names the youngest
    *   icc writer.  Every icc writer writes all of NZVC, so no writer reads the
    *   old icc to merge.  An icc reader sets flags_src_valid and srcC_valid: rename
    *   fills srcC from the flags RAT, not the GPR RAT, and exec reads its icc;
    *   fcc stays on the FCR rename (fcr_src_valid / fcr_dst_valid);
    *   Y is the HILO rename (hilo_src_valid / hilo_dst_valid);
    *   Bicc/FBfcc/Ticc carry their condition in uop.cond;
    *   memory ops use the LSU's layout: address = srcA + (srcC_valid ? R[srcC] :
    *   sext(imm)), and store (or swap) data in srcB (fp_srcB_valid for stf/stdf);
    *   every memory op carries its ASI in uop.asi;
    *   the plain integer loads and stores are the LSU's own ops (ld LW, ldub LBU,
    *   ldsb LB, lduh LHU, ldsh LH, st SW, stb SB, sth SH): exec.sv's mem pipe and
    *   the LSU classify by op, and these behave exactly as those (big-endian);
    *   ldd is the 64-bit LD with a second destination: dst = rd gets the word at
    *   the address, dst2 = rd+1 (flat index dst+1) the next one.  It allocates
    *   alone (core.sv: its second register takes the second slot's allocator);
    *   std is the 64-bit SD: data {R[srcB] = rd, R[srcD] = rd+1}, the two read
    *   through the one store-data port on consecutive cycles (exec.sv).
    * Register specifiers are the integer register numbers (no register windows). */
   S_ADD,
   S_ADDCC,
   S_ADDX,
   S_ADDXCC,
   S_SUB,
   S_SUBCC,
   S_SUBX,
   S_SUBXCC,
   S_AND,
   S_ANDCC,
   S_ANDN,
   S_ANDNCC,
   S_OR,
   S_ORCC,
   S_ORN,
   S_ORNCC,
   S_XOR,
   S_XORCC,
   S_XNOR,
   S_XNORCC,
   S_TADDCC,
   S_TSUBCC,
   S_TADDCCTV,
   S_TSUBCCTV,
   S_MULSCC,     /* serializing (reads and writes rd, Y, icc) */
   S_SLL,
   S_SRL,
   S_SRA,
   S_UMUL,       /* rd and Y */
   S_SMUL,
   S_UMULCC,
   S_SMULCC,
   S_UDIV,       /* reads Y (the dividend's high word) */
   S_SDIV,
   S_UDIVCC,
   S_SDIVCC,
   S_SETHI,      /* rd = {jmp_imm, imm} */
   /* state registers: all but RDY/WRY are serializing */
   S_RDY,
   S_WRY,
   S_RDPSR,
   S_WRPSR,
   S_RDTBR,
   S_WRTBR,
   /* control transfer */
   S_BICC,       /* target pc + {jmp_imm, imm} */
   S_FBFCC,
   S_CALL,       /* %o7 = pc, target pc + {jmp_imm, imm} */
   S_JMPL,       /* rd = pc, target rs1 + op2 (prediction in pred_target) */
   S_RETT,       /* serializing; ET=1, S=PS, target rs1 + op2 */
   S_TICC,       /* trap 0x80 + ((rs1 + op2) & 0x7f) if cond(icc) */
   S_FLUSH,      /* serializing: I-cache coherence at rs1 + op2 */
   /* memory: address rs1 + op2, ASI in uop.asi */
   S_LDSTUB,
   S_SWAP,
   S_LDFSR,
   S_STFSR,
   S_STDFQ,
   /* FP ops without a MIPS twin (the rest reuse SP_ADD, CVT_S_W, ...) */
   S_FSMULD,
   S_FCMPS,      /* imm[6] = fcmpe (signal on unordered) */
   S_FCMPD,
   /* SPARC trap entry (core.sv): injected ahead of the handler, they write the
    * trapped instruction's PC to %l1 and PC+4 to %l2, in place (the value
    * in {jmp_imm, imm}, executed as a sethi).  TRAP_L2 retires as the trapped
    * instruction (its pc); TRAP_L1 is not an architectural retirement. */
   TRAP_L1,
   TRAP_L2,
   /* rd %asr16-19, the PMU (user readable): imm[1:0] selects cycles [31:0],
    * cycles [63:32], retired instructions [31:0], retired instructions [63:32] */
   S_RDASR,
   /* casa [rs1] asi, rs2, rd (LEON3's V8 CASA): one l1d RMW like S_SWAP;
    * store-buffer data {rd = swap value, rs2 = compare value} (decode_sparc.sv) */
   S_CASA,
   /* ---- uisa (decode_uisa.sv).  The uop classes below route and schedule the
    * op; which uisa operation it is rides in uop.uisa_op (uisa_pkg's generated
    * enum), and exec.sv computes it from that.  Operand conventions:
    *   operand 2 = srcB_valid ? R[srcB] : the 32-bit immediate in {jmp_imm, imm};
    *   the immediate is also always available on its own (bfinsi's descriptor,
    *   a branch's displacement, bx's field, a csr number).
    * Loads and stores use the LSU's own ops (LB LBU LH LHU LW SB SH SW, as SPARC). */
   U_ALU,        /* single-cycle integer op (exec.sv uisa_alu) */
   U_MUL,        /* mul mulh mulhu: the multiplier, low or high word */
   U_DIV,        /* div divu rem remu: uni_divider (a zero divisor completes in the ALU) */
   U_BR,         /* jal jalr b.<cond> bx, and call (a jal) / ret (a jalr) on the
		  * renamed return stack (decode_uisa.sv): resolved in the ALU */
   U_CSR,        /* csrr (not serializing) / csrw csrs csrc (serializing, written at execute) */
   U_GIDX,       /* rdg/wrg first pass (serializing, not architectural): the guest register
		  * index rs1 & 31 to the ROB; the core then replays the instruction at its
		  * pc and decode renames it as a plain move (core.sv r_gidx) */
   U_GOP,        /* a guest op in the ALU (the 68k-semantic ops, uisa_gop.sv; uop.gfn /
		  * gsz / gform), or a base flag op: rdccr wrccr sel.<c> s.<c>.  Guest
		  * multiplies and divides are U_MUL / U_DIV with uop.gform set.  The
		  * flags: NZVC on the icc rename (flags_src_valid / flags_dst_valid,
		  * icc_src / icc_dst), X on its own (x_src_valid / x_dst_valid) */
   U_PROBE       /* probe.r / probe.w, all um forms (decode_uisa.sv): the 68040 MMUSR
		  * of rs1 + imm from the TTRs, in the ALU (exec.sv w_pr_*), no memory
		  * access; with TC.E set in the LSU instead (core.sv; exec.sv w_mp_*:
		  * a TTR match answered at once, else the l1d's 68040 walk, W3).
		  * .us / .ua write u (u_dst_valid), .ua reads it.  cond[0] is
		  * probe.w, usp the space */
   } opcode_t;

/* uisa stop codes: a uisa run ends at a fault at the ROB head (core.sv ARCH_FAULT;
 * PSR.ET stays 0, so every one halts), with the code in the ROB data, as SPARC's
 * trap types were.  top.cc reports which. */
`define UISA_TT_IACCESS   8'h01   /* fetch fault */
`define UISA_TT_ILLEGAL   8'h02   /* not a uisa encoding, or an op the core does not implement (decode_uisa.sv) */
`define UISA_TT_MISALIGN  8'h07   /* a misaligned load or store (exec.sv mem pipe) */
`define UISA_TT_GEXIT     8'he0   /* gexit: end of the program */
`define UISA_TT_HALT      8'he1   /* halt: end of the program */
`define UISA_TT_RS_OVF    8'he2   /* mfault: call with the return stack full */
`define UISA_TT_RS_UNF    8'he3   /* mfault: ret with the return stack empty */
`define UISA_TT_GREG      8'he4   /* mfault: rdg/wrg index 18-31 (not a guest register) */
`define UISA_TT_GTRAP     8'he5   /* a guest op's trap (gop_eval T: the divides' zero divisor) */
/* guest-space translation (exec.sv mem pipe, w_g_*): the 68040 MMU's transparent
 * translation registers and TC.E.  The L1D reports them as an mmu fault with
 * ft FT_GUEST (rob.vh), level = GFAULT_*; core.sv w_trap_tt names them */
`define UISA_TT_GACCESS   8'he6   /* guest access fault: a write to a write-protected (TTR W) region */
`define UISA_TT_GWALK     8'he7   /* guest MMU: TC.E set and no TTR matches -- the table walker is not built */
/* a uop of a multi-uop instruction made a guest access that translates uncached
 * (CM 10 / 11, or CACR.DE clear): no access is made and the instruction traps,
 * to be re-run by probe-guarded millicode -- not built: a stop (uop.vh eoi) */
`define UISA_TT_GFLOW     8'he8
/* the guest SR (system byte in 15:8, S in bit 13) is arch register 49: every uop
 * that writes it serializes (decode_uisa.sv), so core.sv's committed copy of S
 * (r_gsr_s) is the privilege of every guest access in flight */
`define UISA_GSR_REG      49
/* the millicode return stack's 4 entries are arch registers 50..53 (reserved
 * specifiers; decode_uisa.sv) */
`define UISA_RSTK_REG     50
/* the test-only cracking modes' temporary (decode_uisa.sv crack): a reserved
 * specifier no program names.  The co-sim does not compare it (top.cc --crack) */
`define UISA_CRACK_TMP    54
/* crack bits (decode_uisa.sv, top.cc --crack): test-only multi-uop flows, so a
 * fault can arrive on a uop that is not its instruction's first */
`define CRACK_WB3   0   /* writeback store: tmp = rs1 + imm; store; rd = tmp */
`define CRACK_LD    1   /* load: rd = rs1 + imm; rd = load (rd) */
`define CRACK_ST    2   /* store: tmp = rs1 + imm; store (tmp) */
`define CRACK_ALU   3   /* base ALU op: tmp = op; rd = tmp */
/* CRACK_CASRD -- cas: tmp = rs1 + imm; tmp = ld.32 (tmp); cas -- NOT exact
 * (the extra read is not architectural): a read ahead of a uop that can fault
 * (uisa_tests icq_dev_replay.s); serialized.  CRACK_CASEA -- cas: tmp = rs1 +
 * imm; [tmp = tmp + 0;] cas (tmp) -- the PLA's cas flow shape, cas at uop 3
 * when imm[2] is clear, else uop 2; serialized (the cas).  (Comments on their
 * own lines: sv2v takes a block comment begun on a `define line into it.) */
`define CRACK_CASRD 4
`define CRACK_CASEA 5
/* crack_mode bits [9:6] / [13:10] (fe_uisa.sv, top.cc --crack-pre / --crack-post):
 * long flows (FLOW_MAX, slice S3).  An instruction that decodes into one plain
 * ALU uop or one guest load (not serializing, not a branch) becomes
 * PRE pads, the uop, POST pads, each pad tmp = tmp + 0 (UISA_CRACK_TMP): a
 * flow of PRE + 1 + POST uops, pushed one a cycle */
`define CRACK_PRE_LO   6
`define CRACK_POST_LO 10
/* crack_mode bits 14 / 15 (S7, top.cc --fold-uisa / --no-fold): base-update
 * folding (uop.vh bdst) is on in m68k mode (fe_cxx.sv) unless bit 15, and off
 * in uisa mode (decode_uisa.sv) unless bit 14 */
`define CRACK_FOLD_UISA   14
`define CRACK_NOFOLD_M68K 15

function logic is_mult(opcode_t op);
   logic     x;
   case(op)
     U_MUL:
       x = 1'b1;
     S_UMUL:
       x = 1'b1;
     S_SMUL:
       x = 1'b1;
     S_UMULCC:
       x = 1'b1;
     S_SMULCC:
       x = 1'b1;
     default:
       x = 1'b0;
   endcase
   return x;
endfunction // is_mult

function logic is_xflush(logic [8:0] op); // the ROB keeps opcodes as logic [8:0]
   logic     x;
   case(op)
     XFLUSH:
       x = 1'b1;
     XPG_WBINV:
       x = 1'b1;
     XPG_INV:
       x = 1'b1;
     default:
       x = 1'b0;
   endcase
   return x;
endfunction // is_xflush

function logic is_div(opcode_t op);
   logic     x;
   case(op)
     U_DIV:
       x = 1'b1;
     S_UDIV:
       x = 1'b1;
     S_SDIV:
       x = 1'b1;
     S_UDIVCC:
       x = 1'b1;
     S_SDIVCC:
       x = 1'b1;
     default:
       x = 1'b0;
   endcase
   return x;
endfunction // is_div

/* the stores the LSU holds until retirement and drains itself: all of them but
 * the CACHE ops (serializing, answered when done) */
function logic is_lsu_store(opcode_t op);
   return (op == SB) | (op == SH) | (op == SW) | (op == SD) | (op == SWC1) | (op == SDC1) |
          (op == S_STFSR) | (op == S_STDFQ);
endfunction

function logic is_store(opcode_t op);
   logic     x;
   case(op)
     SB:
       x = 1'b1;
     SH:
       x = 1'b1;
     SW:
       x = 1'b1;
     SD:
       x = 1'b1;
     SWC1:   /* FP stores are stores too -- exec.sv remaps SWC1->MEM_SW / SDC1->MEM_SD,
              * but t_rob_tail.is_store and t_blocked_by_store use is_store() on the
              * ORIGINAL op, so without these an sdc1/swc1 was is_store=0 in the ROB and
              * did not block a younger load (FP interrupt-resume wedge suspect). */
       x = 1'b1;
     SDC1:
       x = 1'b1;
     S_STFSR:   /* stores of the FSR and the FP queue */
       x = 1'b1;
     S_STDFQ:
       x = 1'b1;
     default:
       x = 1'b0;
   endcase // case (op)
   return x;
endfunction // is_store

function logic is_load(opcode_t op);
   logic     x;
   case(op)
     LB:
       x = 1'b1;
     LBU:
       x = 1'b1;     
     LH:
       x = 1'b1;
     LHU:
       x = 1'b1;     
     LW:
       x = 1'b1;
     LD:
       x = 1'b1;
     LWC1:   /* FP loads are loads too (exec.sv remaps LWC1->MEM_LW / LDC1->MEM_LD) */
       x = 1'b1;
     LDC1:
       x = 1'b1;
     S_LDFSR:   /* a load into the FSR */
       x = 1'b1;
     default:
       x = 1'b0;
   endcase // case (op)
   return x;
endfunction // is_load


typedef struct packed {
   opcode_t op;
   uisa_pkg::uisa_op_t uisa_op;   /* the uisa operation (U_* classes; decode_uisa.sv) */
   
   logic [`LG_PRF_ENTRIES-1:0] srcA;
   logic 		       srcA_valid;
   logic 		       fp_srcA_valid;
   logic [`LG_PRF_ENTRIES-1:0] srcB;
   logic 		       srcB_valid;
   logic 		       fp_srcB_valid;
   logic [`LG_PRF_ENTRIES-1:0] srcC;
   logic 		       srcC_valid;
   logic 		       fp_srcC_valid;
   logic [`LG_PRF_ENTRIES-1:0] srcD;        /* SPARC std: rd+1 (the low data word) */
   logic 		       srcD_valid;
   logic [`LG_PRF_ENTRIES-1:0] dst;
   logic 		       dst_valid;
   logic [`LG_PRF_ENTRIES-1:0] dst2;        /* ldd: rd+1 */
   logic 		       dst2_valid;
   /* S7 (docs/FE68K.md): a memory uop's base update, folded in (68k (An)+ /
    * -(An), uisa st.N.pre / .post).  bdst = srcA's register (arch at decode,
    * physical after rename) gets srcA + sext(binc), written at address
    * generation (exec.sv w_bwb_*) into the ALU bank of the PRF, apart from
    * the access's own result (dst): its own arch name, its own PRF register
    * (core.sv: the ALU pool of the uop's lane parity), its own retire-RAT
    * port.  A uop that faults commits neither.  Never x0, never a uop's dst. */
   logic [`LG_PRF_ENTRIES-1:0] bdst;
   logic 		       bdst_valid;
   logic [15:0] 	       binc;
   logic 		       fp_dst_valid;
   logic 		       fcr_dst_valid;

   logic 		       hilo_dst_valid;
   logic [`LG_HILO_PRF_ENTRIES-1:0] hilo_dst;

   logic 			    hilo_src_valid;
   logic [`LG_HILO_PRF_ENTRIES-1:0] hilo_src;
   /* icc rename tags (flags_src_valid / flags_dst_valid; core.sv) */
   logic [`LG_ICC_PRF_ENTRIES-1:0] icc_src;
   logic [`LG_ICC_PRF_ENTRIES-1:0] icc_dst;
   logic 			    fcr_src_valid;
   logic 			    flags_src_valid;   /* SPARC: srcC is the icc (flags RAT) */
   logic 			    flags_dst_valid;   /* SPARC: dst also takes icc */
   /* uisa X, renamed apart from NZVC (machine.vh LG_X_PRF_ENTRIES) */
   logic [`LG_X_PRF_ENTRIES-1:0]   x_src;
   logic [`LG_X_PRF_ENTRIES-1:0]   x_dst;
   logic 			    x_src_valid;
   logic 			    x_dst_valid;
   /* uisa u, the millicode predicate (machine.vh LG_U_PRF_ENTRIES): written by
    * the probes .us/.ua (U_PROBE, in the ALU or the LSU's response: exec.sv
    * w_iwb_uwr / w_mwb_uwr), read by probe .ua, b.u/b.nu (the
    * ALU) and ld.c/st.c (the LSU: a false one makes no access, exec.sv) */
   logic [`LG_U_PRF_ENTRIES-1:0]   u_src;
   logic [`LG_U_PRF_ENTRIES-1:0]   u_dst;
   logic 			    u_src_valid;
   logic 			    u_dst_valid;
   /* uisa guest ops: the family, the size code (0 8, 1 16, 2 32) and the form
    * (uisa_pkg gform: 1 merge, 2 zero-fill, 3 full32, 4 compare, 5 full,
    * 6 tiedfull; 0 not a guest op) */
   logic [5:0] 		    gfn;
   logic [1:0] 		    gsz;
   logic [2:0] 		    gform;
   logic [3:0] 		    cond;              /* SPARC Bicc/FBfcc/Ticc condition */
   logic 			    is_call;           /* SPARC call / jmpl rd=%o7 (return stack push) */
   logic 			    is_ret;            /* SPARC ret / retl: jmpl %i7+4 / %o7+4, rd %g0 */
   br_type_t 			    br_type;           /* uisa: control-transfer type (machine.vh) */
     
   logic [15:0] 	       imm;
   logic [`M_WIDTH-17:0]       jmp_imm;
   logic [`M_WIDTH-1:0]        pc;
   /* the fall-through: the next instruction's pc (a uisa instruction's pc + 4,
    * a 68k one's pc + its length; every uop of a flow carries its
    * instruction's).  Not-taken targets, links and the restart after a
    * serializing op are npc, never pc + 4 */
   logic [`M_WIDTH-1:0]        npc;
   logic [`M_WIDTH-1:0]        pred_target;
   logic [`LG_ROB_ENTRIES-1:0] rob_ptr;
   logic 		       serializing_op;
   logic 		       must_restart;
   logic 		       oldest_first;
   /* instruction boundaries (flows): eoi (end of instruction) = 1 on an
    * instruction's last uop, 0 when more uops of it follow (decode_uisa.sv cracks a writeback store into store + add, and
    * its test-only crack modes make flows of up to three uops, plus pads (fe_uisa.sv
    * --crack-pre / --crack-post); the 68k front end's flows are up to FLOW_MAX; TRAP_L1 is
    * followed by TRAP_L2).  The uop with eoi = 1 ends its instruction:
    * it is the architectural retirement (the checker step, the PMU count, the
    * retire trace), and an instruction's uops are contiguous in program order
    * (decode pushes a flow whole; nothing, an interrupt included, is inserted
    * between its uops).  A one-uop instruction has eoi = 1, and every uop
    * producer sets it explicitly: a '0-initialized uop has eoi = 0, which
    * would read as an unfinished flow.
    *
    * An instruction has at most `FLOW_MAX uops (machine.vh).  That is a decode
    * rule: a longer sequence must be millicode, with the point-of-no-return
    * rule (decode_uisa.sv), never a longer flow; core.sv stops a simulation
    * that allocates one (FLOW LENGTH).
    *
    * Instructions commit atomically through the instruction completion queue
    * (core.sv ICQ), which is implicit in the ROB: no per-instruction storage.
    * Because a flow is contiguous and bounded, the head instruction lies in a
    * window of FLOW_MAX + 1 ROB entries from the head; each entry's eoi,
    * complete and architectural-fault bits, rotated so bit 0 is the head,
    * give the instruction's end (the first eoi = 1: none yet means not
    * fully allocated), whether all its uops up to the end have completed,
    * whether any faulted (the first such is the oldest faulting uop), and the
    * same for the next instruction (the second retire slot).  No uop of an
    * instruction retires before it is fully allocated and complete; then,
    * with no fault, all of them retire in consecutive cycles (the non-final
    * ones alone, a store-only first uop possibly second behind an older
    * one-uop instruction) with nothing between them.  With a fault NONE
    * retires: the instruction's uops up to the oldest faulting one leave the
    * ROB unretired and the fault is taken at the instruction's pc (the head
    * uop's: every uop of a flow carries it) with that uop's cause; recovery
    * restores the retired state.  A uop that restarts as it retires (a
    * mispredicted branch, a serializing op) must be its instruction's last
    * (checked in core.sv).
    *
    * The non-speculative point (core.sv head_of_rob_ptr) is the plain ROB
    * head, so an op that must wait for it (an uncached load, an atomic, a
    * fenced or cache-hit op, oldest_first) can be a flow's FIRST uop and
    * nothing later -- the head instruction's first uop does not retire before
    * its later uops complete, so a later uop waiting for the head would wait
    * forever.  Two rules keep that so (checked in l1d.sv, FLOW SPLIT):
    *   - a uop of a multi-uop instruction (in_flow) whose GUEST-space access
    *     translates uncached makes no access: it completes with a guest fault
    *     (GFAULT_FLOW, exec.sv w_g_fault) and the instruction traps at its pc
    *     (UISA_TT_GFLOW: in m68k mode the core re-runs it serialized, alone
    *     in the ROB, where the access is made: core.sv r_gflow_ser,
    *     docs/FE68K.md B0).
    *     Hidden-space accesses never trap; decode never puts a hidden-space
    *     load past a flow's first uop unless the flow is serialized.
    *   - a flow with an op that is always non-speculative (cas) is serialized
    *     whole: decode sets serializing_op on its FIRST uop, core.sv allocates
    *     the entire flow into an empty ROB (ALLOC_FOR_SERIALIZE) and nothing
    *     else, and while it is the only instruction in the ROB
    *     (WAIT_FOR_SERIALIZE_AND_RESTART, core.sv rob_one_insn) every one of
    *     its uops counts as non-speculative. */
   logic 		       eoi;
   /* this uop belongs to an instruction of more than one uop (any of its uops:
    * the uncached-guest-access trap above) */
   logic 		       in_flow;
   /* a non-first uop of a flow that is NOT serialized: it can never be at the
    * non-speculative point while its instruction is uncommitted (l1d.sv's
    * FLOW SPLIT check; debug only in effect) */
   logic 		       flow_nf;
   /* the 68k front end (fe_cxx.sv; docs/FE68K.md S4).  Both are 0 from the
    * uisa front end.
    *   mc        this uop's pc and npc are millicode-ROM addresses (decision 5:
    *             the 68k and millicode address spaces overlap).  A restart
    *             from the uop goes to a millicode address (restart_mc) unless
    *             the uop is the instruction's insn_end (gexit, the only
    *             millicode uop whose target is a 68k pc).
    *   insn_end  this uop ends its 68k instruction: the checker steps the
    *             68040 reference when it retires (top.cc).  A PLA flow's last
    *             uop (with eoi), or a millicode routine's gexit.  Distinct from
    *             eoi: millicode uops are each their own ICQ instruction (eoi =
    *             1, committed one by one and restartable under the
    *             point-of-no-return rule), and the millicode entry sequence is
    *             an ICQ flow whose last uop has eoi but not insn_end. */
   logic 		       mc;
   logic 		       insn_end;
   /* MA (docs/FE68K.md, misaligned accesses): a byte piece of a split
    * misaligned access (the 68k front end's re-run, fe68k_scope.hh
    * split_mis).  [3] piece, [2] not the access's first byte (q800sim's SSW
    * MA for a fault on it), [1:0] the whole access's SSW SIZE (W 10, L 00).
    * 0 for everything else.  core.sv builds the access fault's SSW from it */
   logic [3:0] 		       mis;
   logic 		       br_pred;
   logic 		       is_int;
   logic 		       is_br;
   logic 		       is_mem;
   logic 		       is_store;
   logic 		       is_cache;   /* MIPS CACHE op (serializing flush) */
   cache_act_t 	       cache_act;  /* the CACHE op's retire-time action (machine.vh) */
   ucache_t 	       ucache;     /* uisa cpush / cinv (cache_act CA_UISA) */
   logic 		       is_fp;   /* compute FP op (routes to the FP issue queue) */
   logic [`LG_BPU_TBL_SZ-1:0]      bpu_idx;
   logic [7:0] 	       asi;        /* SPARC memory ops: the address space identifier */
   logic [1:0] 	       usp;        /* uisa memory ops: the address space (uisa_pkg space: 0 h, 1 gd, 2 gp, 3 ga) */
   mmu_fault_t 	       mmu;        /* instruction_access_exception: the FSR fields */
`ifdef VERILATOR
   logic [31:0] 	       clear_id;
   logic [31:0] 	       raw_insn;   /* the fetched word, for the co-sim checker (stale-L1I fetches) */
`endif
`ifdef ENABLE_CYCLE_ACCOUNTING
   logic [63:0] 	    fetch_cycle;
`endif
`ifdef ENABLE_EXC_RING
   /* raw fetched instruction word, carried decode->alloc so the exception ring can
    * record what the core ACTUALLY decoded -- diff vs DRAM[pc] catches I-side fetch
    * corruption (fetched != memory). Debug-only; dropped when ENABLE_EXC_RING is off. */
   logic [31:0] 	    insn;
`endif
} uop_t;



`endif

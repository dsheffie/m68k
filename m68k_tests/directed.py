"""The directed --m68k tests: name -> (expected end, instructions[,
predictor counts]).  The expected end is "halt" (the end opword, every
instruction checked) or "not in slice" (the front end stops at an instruction
outside its slice).  The optional counts are the M68K BP line's (e.g. ret_mis:
returns mispredicted), each expected exactly."""
from m68kasm import *  # noqa: F401,F403
from m68kasm import _brief, _full  # noqa: F401

BUF = 0x80000      # a data buffer (the image fills it with a pattern)
LOW = 0x2000       # abs.W reaches it


def aregs():
    """a0-a7 into the buffer, 4-aligned (the core needs natural alignment: a
    byte (An)+ / -(An) leaves An odd, so each size group starts here)"""
    return [movea("l", imm(BUF + 0x400 * (i + 1), "l"), i) for i in range(8)]


def setup_regs():
    """every register a known value: d0-d7 a pattern, a0-a7 into the buffer"""
    c = []
    for i in range(8):
        c.append(move("l", imm(0x01234567 * (i + 1) ^ 0x80c0f00f, "l"), Dn(i)))
    return c + aregs()


def t_nop_moveq():
    c = []
    for i in range(40):
        c.append(nop() if i % 3 == 0 else moveq((i * 37) - 128, i % 8))
    return c


def t_alu_reg():
    c = setup_regs()
    for sz in "bwl":
        for i in range(8):
            j = (i + 3) % 8
            c += [add(sz, Dn(i), j), sub(sz, Dn(j), i), and_(sz, Dn(i), j), or_(sz, Dn(j), i),
                  eor(sz, i, Dn(j)), cmp(sz, Dn(i), j), add(sz, An(i), j) if sz != "b" else nop()]
    return c


def t_ea_modes():
    c = setup_regs()
    for sz, k in (("b", 1), ("w", 2), ("l", 4)):
        c += aregs()
        c += [move(sz, Dn(0), ind(0)), move(sz, ind(0), Dn(1)),
              move(sz, Dn(2), post(1)), move(sz, post(1), Dn(3)),
              move(sz, Dn(4), pre(2)), move(sz, pre(2), Dn(5)),
              move(sz, Dn(6), d16(0x40 * k, 3)), move(sz, d16(-0x20 * k, 4), Dn(7)),
              move(sz, Dn(1), absw(LOW + 0x10 * k)), move(sz, absw(LOW + 0x10 * k), Dn(2)),
              move(sz, Dn(3), absl(BUF + 0x100 * k)), move(sz, absl(BUF + 0x100 * k), Dn(4)),
              move(sz, imm(0x5a5aa5a5, sz), Dn(5)), move(sz, imm(0x13579bdf, sz), d16(8, 5)),
              move(sz, ind(5), pre(6)), move(sz, post(6), d16(0x10, 7)), move(sz, d16(4, 0), absw(LOW + 0x40)),
              add(sz, ind(0), 1), add_m(sz, 2, post(1)), sub_m(sz, 3, pre(1)), or_m(sz, 4, d16(12, 2)),
              and_m(sz, 5, absw(LOW + 0x80)), eor(sz, 6, absl(BUF + 0x40))]
    # (d16(PC): pcrel_data)
    c += aregs()
    c += [movea("w", Dn(3), 0), movea("l", ind(1), 1), movea("w", post(2), 2)]
    return c


def t_immediates():
    c = setup_regs()
    for sz in "bwl":
        c += aregs()
        c += [ori(sz, 0x11223344, Dn(0)), andi(sz, 0x7f7f7f7f, Dn(1)), subi(sz, 0x01020304, Dn(2)),
              addi(sz, 0x7fff8001, Dn(3)), eori(sz, 0xffff0000, Dn(4)), cmpi(sz, 0x12345678, Dn(5)),
              ori(sz, 0x80, ind(0)), andi(sz, 0xf0f0, post(1)), addi(sz, 3, pre(2)), subi(sz, 7, d16(8, 3)),
              eori(sz, 0x5555, absw(LOW)), cmpi(sz, 0, absl(BUF + 8)),
              addq(sz, 3, Dn(6)), subq(sz, 0, Dn(7)), addq(sz, 1, ind(4)), subq(sz, 5, post(5))]
    c += [addq("w", 7, An(0)), subq("l", 2, An(1)), adda("w", imm(-2, "w"), 2), suba("l", Dn(3), 3),
          cmpa("w", Dn(4), 4), cmpa("l", imm(BUF, "l"), 5)]
    return c


def t_shifts_bits():
    c = setup_regs()
    for kind in ("as", "ls", "rox", "ro"):
        for left in (False, True):
            for sz in "bwl":
                c += [shift_i(kind, left, sz, 3, 0), shift_i(kind, left, sz, 0, 1),
                      shift_r(kind, left, sz, 2, 3)]
            c += [shift_m(kind, left, ind(0)), shift_m(kind, left, d16(2, 1))]
        c += [moveq(37, 2), moveq(0, 4)]
    for op in ("btst", "bchg", "bclr", "bset"):
        c += [bit_d(op, 2, Dn(5)), bit_i(op, 17, Dn(6)), bit_d(op, 3, ind(2)), bit_i(op, 6, post(3)),
              bit_i(op, 1, absw(LOW + 3))]
    return c


def t_muldiv():
    c = setup_regs()
    c += [mulu(Dn(0), 1), muls(Dn(2), 3), mulu(imm(0xffff, "w"), 4), muls(ind(0), 5),
          moveq(7, 6), divu(Dn(6), 0), divs(Dn(6), 1), divs(imm(-3, "w"), 2),
          divu(imm(1, "w"), 3),          # overflow: V set, Dn unchanged
          moveq(-1, 7), divs(Dn(7), 4)]
    return c


def t_xflags():
    c = setup_regs()
    for sz in "bwl":
        c += [addx(sz, 0, 1), subx(sz, 2, 3), negx(sz, Dn(4)),
              shift_i("rox", True, sz, 1, 5), shift_i("rox", False, sz, 2, 6)]
    # addx / subx -(Ay),-(Ax): 6 core uops (FLOW_MAX 8, slice S3)
    for sz in "bwl":
        c += aregs() + [addx_m(sz, 0, 1), subx_m(sz, 2, 3), addx_m(sz, 4, 4), subx_m(sz, 5, 6)]
    c += aregs()
    for cond in CONDS:
        c += [scc(cond, Dn(7)), cmp("l", Dn(0), 1), scc(cond, ind(0))]
    return c


def t_misc():
    c = setup_regs()
    for sz in "bwl":
        c += aregs()
        c += [clr(sz, Dn(0)), neg(sz, Dn(1)), not_(sz, Dn(2)), tst(sz, Dn(3)), clr(sz, ind(0)),
              neg(sz, post(1)), not_(sz, pre(2)), tst(sz, d16(4, 3))]
    c += aregs()
    # (EXG is unmapped in the flow tables; lea d16(PC): jmp_pc)
    c += [ext_w(4), ext_l(5), extb_l(6), swap(7),
          lea(d16(0x100, 0), 6), lea(absw(LOW), 7), lea(absl(BUF + 0x800), 0),
          movea("l", imm(BUF + 0x1000, "l"), 7),
          move("l", Dn(0), pre(7)), move("w", Dn(1), pre(7)), move("b", Dn(2), pre(7)),
          move("b", post(7), Dn(3)), move("w", post(7), Dn(4)), move("l", post(7), Dn(5))]
    return c


def t_not_in_slice():
    c = setup_regs()
    # TAS with a reserved full-format index word is a brk (out; FSIN was until
    # it trapped); MOVE #imm,CCR (S4) and MOVEM (S5) are in
    # (TAS was the out-of-slice example until CAS put locked sequences in,
    # MOVE16 until the mov16 uop, CMP2 until its routine)
    return c + [moveq(1, 0), [0x44fc, 0x0004], [0x48e7, 0xc000], [0x4af0, 0x0114], moveq(2, 1)]


# ---- slice S2: guest control flow ----

def _flags(op, a, b):
    """68k NZVC of op.l (add: a + b, sub: a - b)"""
    m = 0xffffffff
    r = (a + b) & m if op == "add" else (a - b) & m
    n, z = r >> 31, int(r == 0)
    sa, sb, sr = a >> 31, b >> 31, r >> 31
    if op == "add":
        v, c = int(sa == sb and sr != sa), int(a + b > m)
    else:
        v, c = int(sa != sb and sr != sa), int(b > a)
    return (n << 3) | (z << 2) | (v << 1) | c


def flag_setups():
    """(nzvc, instructions setting it with add.l / sub.l d1,d0), every
    reachable combination"""
    vals = [0, 1, 2, 0x7fffffff, 0x80000000, 0x80000001, 0xffffffff, 0xfffffffe, 0x40000000]
    got = {}
    for op in ("add", "sub"):
        for a in vals:
            for b in vals:
                f = _flags(op, a, b)
                if f not in got:
                    got[f] = [move("l", imm(a, "l"), Dn(0)), move("l", imm(b, "l"), Dn(1)),
                              (add if op == "add" else sub)("l", Dn(1), 0)]
    return sorted(got.items())


def t_bcc_all():
    """every Bcc condition, .b and .w, taken and not, under every reachable
    NZVC (the checker's pc compare catches a wrong direction); a1 counts the
    fall-throughs (addq to an address register leaves the flags)"""
    c = setup_regs()
    n = 0
    for f, setup in flag_setups():
        c += setup
        for cond in CONDS[2:]:
            for sz in "bw":
                lab = "bcc%d" % n
                n += 1
                c += [bcc(cond, lab, sz), addq("w", 1, An(1)), Label(lab)]
        c += [bra_l("bra%d" % n), addq("w", 1, An(2)), Label("bra%d" % n)]
        c += [bra_l("braw%d" % n, "w"), addq("w", 1, An(2)), Label("braw%d" % n)]
    return c


def t_dbf():
    """DBF (DBRA) loops: the count, the exit at -1, a nonzero high word kept,
    nested loops and a long loop the predictor learns"""
    c = setup_regs()
    c += [moveq(5, 1), moveq(0, 2), Label("l1"), addq("l", 3, Dn(2)), dbcc("f", 1, "l1")]
    c += [move("l", imm(0x12340000, "l"), Dn(3)), Label("l2"), addq("l", 1, Dn(4)), dbcc("f", 3, "l2")]
    c += [moveq(3, 5), Label("outer"), moveq(2, 6), Label("inner"), addq("l", 1, Dn(7)),
          dbcc("f", 6, "inner"), addq("l", 2, Dn(7)), dbcc("f", 5, "outer")]
    c += [move("w", imm(200, "w"), Dn(1)), Label("long"), add("l", Dn(1), 2), dbcc("f", 1, "long")]
    return c


def t_bsr_rts():
    """nested BSR / RTS (depth 4, within the RAS), called from a loop"""
    c = setup_regs()
    c += [moveq(7, 6), Label("top"), bsr("f1"), addq("l", 1, Dn(0)), bsr("f4", "w"), dbcc("f", 6, "top"),
          bra_l("done", "w")]
    c += [Label("f1"), addq("l", 1, Dn(1)), bsr("f2"), addq("l", 1, Dn(1)), rts()]
    c += [Label("f2"), addq("l", 1, Dn(2)), bsr("f3", "w"), rts()]
    c += [Label("f3"), addq("l", 1, Dn(3)), bsr("f4"), addq("l", 1, Dn(3)), rts()]
    c += [Label("f4"), addq("l", 1, Dn(4)), rts()]
    c += [Label("done")]
    return c


def rtd(d): return [0x4e74, d & 0xffff]   # RTD #d16


def t_rtd():
    """RTD (callee pops, Pascal / the Mac Toolbox): a loop calls f8 with two
    longword arguments it frees with rtd #8, and f0, an rtd #0 (an RTS); f8
    calls g (RTS) first, so the RAS holds two returns.  Every return is the
    RAS's (ret_mis 0); a7 must come back to where it started"""
    c = setup_regs()
    c += [moveq(0, 2), moveq(7, 6), Label("top"), move("l", Dn(6), pre(7)), move("l", imm(0x1000, "l"), pre(7)),
          bsr("f8"), bsr("f0", "w"), dbcc("f", 6, "top"), bra_l("done", "w")]
    c += [Label("f8"), bsr("g"), move("l", d16(4, 7), Dn(1)), add("l", d16(8, 7), 1), add("l", Dn(1), 2), rtd(8)]
    c += [Label("g"), addq("l", 1, Dn(3)), rts()]
    c += [Label("f0"), addq("l", 1, Dn(4)), rtd(0)]
    c += [Label("done")]
    return c


def rtr(): return [0x4e77]                  # RTR


def t_rtr():
    """RTR: CCR from the stacked word, then the return address from 2(a7),
    a7 += 6.  A loop calls f with every CCR value (d6 = 31..0, X included);
    f calls g (RTS) first, so the RAS holds two returns, then stacks d6 with
    a system byte of 0xa7 (RTR must ignore it: SR's upper byte stays put),
    sets the flags to something else, and returns with RTR.  The caller reads
    CCR and SR back.  Every return is the RAS's (ret_mis 0)"""
    c = setup_regs()
    c += [moveq(0, 2), moveq(31, 6), Label("top"), bsr("f"), move_from_ccr(Dn(5)), move_from_sr(Dn(4)),
          add("l", Dn(5), 2), dbcc("f", 6, "top"), bra_l("done", "w")]
    c += [Label("f"), bsr("g"), move("w", Dn(6), Dn(1)), add("w", imm(0xa7e0, "w"), 1), move("w", Dn(1), pre(7)),
          move_to_ccr(imm(0x0a, "w")), rtr()]
    c += [Label("g"), addq("l", 1, Dn(3)), rts()]
    c += [Label("done")]
    return c


def t_jsr_an():
    """JSR through (An), d16(An), abs.L and d16(PC); an indirect JMP (An)
    alternating between two targets (the BTB holds one)"""
    c = setup_regs()
    c += [moveq(9, 7), Label("top"),
          movea_label("s1", 0), jsr(ind(0)),
          lea_pc("s2", 1, -8), jsr(d16(8, 1)),
          jsr_abs("s3"), jsr_pc("s1"),
          movea_label("ja", 2), bit_i("btst", 0, Dn(7)), bcc("eq", "even"), movea_label("jb", 2),
          Label("even"), jmp(ind(2)),
          Label("ja"), addq("l", 1, Dn(5)), bra_l("next"),
          Label("jb"), addq("l", 2, Dn(5)),
          Label("next"), dbcc("f", 7, "top"), bra_l("done", "w")]
    c += [Label("s1"), addq("l", 1, Dn(1)), rts()]
    c += [Label("s2"), addq("l", 1, Dn(2)), rts()]
    c += [Label("s3"), addq("l", 1, Dn(3)), rts()]
    c += [Label("done")]
    return c


def t_jmp_pc():
    """JMP d16(PC) forward and backward, JMP abs.L, LEA / PEA d16(PC)"""
    c = setup_regs()
    c += [moveq(4, 6), Label("back"), addq("l", 1, Dn(0)), subq("l", 1, Dn(6)), bcc("eq", "out"),
          jmp_pc("back"),
          Label("out"), jmp_pc("fwd"), moveq(-1, 1), moveq(-1, 2),
          Label("fwd"), jmp_abs("fwd2"), moveq(-1, 3),
          Label("fwd2"), lea_pc("fwd", 4), pea_pc("back"), move("l", post(7), Dn(5))]
    return c


def t_rts_corrupt():
    """RTS to an address the RAS did not predict: the return address on the
    stack replaced (move.l a0,(a7)) or bumped past a skipped word
    (addq.l #2,(a7))"""
    c = setup_regs()
    c += [moveq(3, 6), Label("top"),
          bsr("redir", "w"), moveq(-1, 1),     # never runs: redir returns to "there"
          Label("there"), addq("l", 1, Dn(2)),
          bsr("skip"), nop(), addq("l", 1, Dn(3)),     # the nop is skipped
          dbcc("f", 6, "top"), bra_l("done", "w")]
    c += [Label("redir"), lea_pc("there", 0), move("l", An(0), ind(7)), rts()]
    c += [Label("skip"), addq("l", 2, ind(7)), rts()]
    c += [Label("done")]
    return c


def t_recursion():
    """recursion 20 deep through three routines in a cycle (a calls b calls c
    calls a), so the return addresses repeat every 3 levels while the RAS
    wraps every 8: the returns past its depth mispredict.  Three times."""
    c = setup_regs()
    c += [moveq(2, 6), Label("top"), moveq(20, 0), bsr("rec_a"), dbcc("f", 6, "top"), bra_l("done", "w")]
    for me, nxt in (("a", "b"), ("b", "c"), ("c", "a")):
        c += [Label("rec_" + me), addq("l", 1, Dn(1)), subq("l", 1, Dn(0)), bcc("eq", "base_" + me),
              bsr("rec_" + nxt, "w"), addq("l", 1, Dn(2)), Label("base_" + me), rts()]
    c += [Label("done")]
    return c


def t_bp_sameline():
    """two data-dependent branches (bits of an xorshift sequence) in one
    16-byte line, back to back: the line-keyed TAGE predicts both from one
    lookup, on the same history, so they train the same T1 / T2 entries and
    base row in consecutive cycles (bp68k.sv's block RAMs: the second
    training reads the row the first writes, through the update bypass)"""
    c = setup_regs()
    c += [moveq(7, 6), Label("outer"), moveq(127, 5), Label("inner")] + xorshift(7, 4) + \
         [Align(16), move("l", Dn(7), Dn(3)), shift_i("ls", False, "l", 1, 3), bcc("cc", "sl_a"),
          addq("l", 1, Dn(1)), Label("sl_a"), shift_i("ls", False, "l", 1, 3), bcc("cc", "sl_b"),
          addq("l", 1, Dn(2)), Label("sl_b"), dbcc("f", 5, "inner"), dbcc("f", 6, "outer")]
    return c


def t_itp_dispatch():
    """an indirect call (JSR (A0)) to one of three handlers, chosen by two
    branches just before it on a counter's low bits (h0 h1 h2 h2, repeating):
    the BTB alone has the last target, the indirect-target predictor
    (bp68k.sv) the one the two branches' directions select.  The JSR starts
    a line of its own, behind a taken BRA: the predictor is looked up once a
    line, on the history at the block's start, which has the two branches
    only if they are in earlier blocks"""
    c = setup_regs()
    c += [moveq(0, 7), moveq(7, 6), Label("it_outer"), moveq(127, 5), Label("it_inner"), addq("l", 1, Dn(7)),
          move("l", Dn(7), Dn(3)), lea_pc("it_h0", 0), shift_i("ls", False, "l", 1, 3), bcc("cc", "it_s1"),
          lea_pc("it_h1", 0), Label("it_s1"), shift_i("ls", False, "l", 1, 3), bcc("cc", "it_s2"),
          lea_pc("it_h2", 0), Label("it_s2"), bra_l("it_call", "w"), Align(16), Label("it_call"), jsr(ind(0)),
          dbcc("f", 5, "it_inner"), dbcc("f", 6, "it_outer"),
          bra_l("it_done", "w"),
          Label("it_h0"), addq("l", 1, Dn(1)), rts(),
          Label("it_h1"), addq("l", 1, Dn(2)), rts(),
          Label("it_h2"), addq("l", 2, Dn(2)), rts(),
          Label("it_done")]
    return c


def t_pcrel_data():
    """d16(PC) loads from a constant pool in the code (a BRA over it)"""
    c = setup_regs()
    c += [bra_l("over", "w"), Label("pool"),
          [0x1234, 0x5678], [0x9abc, 0xdef0], [0x8000, 0x0001], [0x7fff, 0xfffe], Label("over"),
          move_pc("l", "pool", 0), move_pc("w", "pool", 1, 4), move_pc("b", "pool", 2, 9),
          alu_pc(0xd000, "l", "pool", 3, 8), alu_pc(0x9000, "w", "pool", 4, 2), alu_pc(0xb000, "l", "pool", 5, 12),
          alu_pc(0xc000, "b", "pool", 6, 1), alu_pc(0x8000, "w", "pool", 7, 6),
          lea_pc("pool", 0, 4), move("l", ind(0), Dn(1))]
    return c


def xorshift(r, t):
    """Dr = xorshift32(Dr) (13, 17, 5), Dt a temp"""
    return [move("l", Dn(r), Dn(t)), shift_i("ls", True, "l", 0, t), shift_i("ls", True, "l", 5, t), eor("l", t, Dn(r)),
            move("l", Dn(r), Dn(t)), shift_i("ls", False, "l", 0, t), shift_i("ls", False, "l", 0, t),
            shift_i("ls", False, "l", 1, t), eor("l", t, Dn(r)),
            move("l", Dn(r), Dn(t)), shift_i("ls", True, "l", 5, t), eor("l", t, Dn(r))]


def t_bcd():
    """ABCD / SBCD / NBCD as PLA flows.  Register forms on xorshift bytes
    (invalid BCD digits included) with a random X and Z from MOVE to CCR;
    an 8-byte multi-precision BCD add and subtract through -(Ay),-(Ax)
    with Z set first (it only clears); the -(A7) forms (a byte step of 2);
    NBCD on Dn, (An), (An)+, -(An), d16(An) and abs.L"""
    c = setup_regs()
    c += [move("l", imm(0x2545f491, "l"), Dn(7)), move("w", imm(99, "w"), Dn(5)), Label("bt")] + xorshift(7, 6)
    c += [move("l", Dn(7), Dn(0)), move("l", Dn(7), Dn(1)), swap(1), move("l", Dn(7), Dn(2)), shift_i("ls", False, "l", 3, 2),
          move_to_ccr(Dn(7)), abcd(1, 0), add("l", Dn(0), 3),
          move_to_ccr(Dn(2)), sbcd(0, 1), add("l", Dn(1), 3),
          move_to_ccr(Dn(1)), nbcd(Dn(2)), add("l", Dn(2), 3),
          move_to_ccr(Dn(0)), abcd(0, 0), sbcd(2, 2),
          dbcc("f", 5, "bt")]
    # 8-byte BCD numbers: (a0) += (a1), then (a0) -= (a2), low byte last in memory
    c += [lea(absl(BUF + 0x108), 0), lea(absl(BUF + 0x208), 1), move_to_ccr(imm(0x04, "w"))]
    c += [abcd_m(1, 0)] * 8
    c += [lea(absl(BUF + 0x108), 0), lea(absl(BUF + 0x308), 2), move_to_ccr(imm(0x14, "w"))]
    c += [sbcd_m(2, 0)] * 8
    # the -(A7) forms: a7 steps by 2 for a byte
    c += [movea("l", An(7), 5), lea(absl(BUF + 0x400), 7), lea(absl(BUF + 0x480), 4), move_to_ccr(imm(0x04, "w")),
          abcd_m(7, 4), abcd_m(4, 7), sbcd_m(7, 7), movea("l", An(5), 7)]
    # NBCD on memory
    c += [lea(absl(BUF + 0x500), 0), move_to_ccr(imm(0x04, "w")), nbcd(ind(0)), nbcd(post(0)), nbcd(post(0)),
          nbcd(pre(0)), nbcd(d16(0x10, 0)), nbcd(absl(BUF + 0x520)), move_to_ccr(imm(0x10, "w")), nbcd(Dn(4))]
    return c


def t_ras_repair():
    """a data-dependent branch (a bit of an xorshift sequence) in a
    subroutine, its two paths each ending in an RTS: each mispredict has a
    return on the wrong path, which pops the speculative RAS.  The restart
    must repair it, or the next return mispredicts (expected: none do)"""
    c = setup_regs()
    c += [move("l", imm(0x2545f491, "l"), Dn(7)), move("w", imm(99, "w"), Dn(5)),
          Label("top")] + xorshift(7, 6) + [bsr("f", "w"), bsr("g", "w"), dbcc("f", 5, "top"), bra_l("done", "w")]
    c += [Label("f"), bit_i("btst", 0, Dn(7)), bcc("eq", "L"), addq("l", 1, Dn(2)), rts(),
          Label("L"), addq("l", 1, Dn(3)), bsr("g"), rts()]
    c += [Label("g"), addq("l", 1, Dn(4)), rts()]
    c += [Label("done")]
    return c


def t_patterns():
    """a loop of 64 with a branch taken every other iteration and one taken
    every fourth (gshare learns both), and a counted down-loop (subq + bne)"""
    c = setup_regs()
    c += [move("w", imm(63, "w"), Dn(6)), moveq(0, 0),
          Label("top"), bit_i("btst", 0, Dn(6)), bcc("ne", "odd"), addq("l", 1, Dn(1)),
          Label("odd"), move("l", Dn(6), Dn(2)), and_("l", imm(3, "l"), 2), bcc("ne", "n4"), addq("l", 1, Dn(3)),
          Label("n4"), dbcc("f", 6, "top"),
          moveq(50, 4), Label("dn"), addq("l", 2, Dn(5)), subq("l", 1, Dn(4)), bcc("ne", "dn")]
    return c


# ---- slice S3: indexed addressing and flows of up to FLOW_MAX = 8 ----

PTR = 0x88000      # a table of pointers into BUF (data())


def idx_regs():
    """index registers: d1.L = 0x10, d2.W = 8 (junk in the high half), d3.W =
    -8 (junk), d4.L = -4, a4.W = 0x10 (junk), a5.L = 0x20; a0-a3 into BUF, a6
    the pointer table"""
    return [move("l", imm(0x10, "l"), Dn(1)), move("l", imm(0xabcd0008, "l"), Dn(2)),
            move("l", imm(0x1234fff8, "l"), Dn(3)), move("l", imm(0xfffffffc, "l"), Dn(4)),
            movea("l", imm(0x7fff0010, "l"), 4), movea("l", imm(0x20, "l"), 5),
            movea("l", imm(BUF + 0x1000, "l"), 0), movea("l", imm(BUF + 0x2000, "l"), 1),
            movea("l", imm(BUF + 0x3000, "l"), 2), movea("l", imm(BUF + 0x4000, "l"), 3),
            movea("l", imm(PTR, "l"), 6)]


IDX_X = [("d1", True), ("d2", False), ("d3", False), ("d4", True), ("a4", False), ("a5", True)]


def t_idx_brief():
    """(d8,An,Xn): every scale, .W (sign-extended past junk in the high half,
    negative too) and .L, Dn and An index, d8 negative / zero / positive, as a
    source, a destination, read-modify-write, LEA and PEA, both operands of a
    MOVE (7 core uops), and a7 as the base"""
    c = setup_regs() + idx_regs()
    n = 0
    for scale in (1, 2, 4, 8):
        for xn, xl in IDX_X:
            for d8 in (-128, -4, 0, 12, 124):
                a = n % 4
                sz = "bwl"[n % 3]
                n += 1
                e = idx(d8, a, xn, xl, scale)
                c += [move(sz, e, Dn(0)), add("l", Dn(0), 7), move(sz, Dn(7), idx(d8 ^ 4, a, xn, xl, scale))]
                if n % 5 == 0:
                    c += [add_m(sz, 7, e), lea(e, 7), move("l", An(7), Dn(6)), pea(e), move("l", post(7), Dn(5)),
                          movea("l", imm(BUF + 0x6000, "l"), 7)]
                if n % 7 == 0:
                    c += [move(sz, e, idx(min(-d8, 124), (a + 1) % 4, xn, xl, scale)), cmp(sz, e, 7),
                          tst(sz, e), not_(sz, e)]
    c += [movea("l", imm(BUF + 0x7000, "l"), 7), move("l", idx(8, 7, "d2", False, 2), Dn(0)),
          move("w", Dn(0), idx(-16, 7, "d1", True, 1))]
    return c


def _pcidx_at(word0, label, at, xn, xl, scale, xval):
    """an instruction with a brief (d8,PC,Xn) extension whose EA is label + at,
    rounded up to 4 (Xn = xval)"""
    return Insn(4, lambda pc, L: [word0, _brief(xn, xl, scale, ((L[label] + at + 3) & ~3) - xval * scale - (pc + 2))])


def t_idx_pc():
    """(d8,PC,Xn): loads from constant pools in the code, every scale, .W and
    .L, Dn and An index, d8 negative and positive; LEA (d8,PC,Xn)"""
    c = setup_regs() + idx_regs()
    vals = {"d1": 0x10, "d2": 8, "d3": -8, "d4": -4, "a4": 0x10, "a5": 0x20}
    k = 0
    for scale in (1, 2, 4, 8):
        pool = "pool%d" % scale
        c += [bra_l("over%d" % scale, "w"), Align(4), Label(pool)] + \
             [[(0x1111 * (i + 1)) & 0xffff, (0x2468 * (i + 3)) & 0xffff] for i in range(12)] + [Label("over%d" % scale)]
        for xn, xl in IDX_X:
            off = vals[xn] * scale
            if not (-40 <= off <= 40):
                continue
            j = k % 6
            k += 1
            sz = "bwl"[k % 3]
            dn = [0, 5, 6, 7][k % 4]
            c += [_pcidx_at((MOVE_SIZES[sz] << 12) | (dn << 9) | 0x3b, pool, 24 + 4 * j, xn, xl, scale, vals[xn]),
                  _pcidx_at(0x41fb, pool, 24 + 4 * j, xn, xl, scale, vals[xn]),
                  move("l", ind(0), Dn(7))]
    return c


def _fpc_insn(word0, label, xn, mode="none", od=0, xl=False, scale=1, extra=0, tail=()):
    """an instruction with a full-format (bd.L,PC,Xn) extension: base + bd =
    label + extra"""
    def f(pc, L):
        return [word0] + _full(xn, xl, scale, False, L[label] + extra - (pc + 2), mode, od, 32, None) + list(tail)
    n = 1 + len(_full(xn, xl, scale, False, 0x12345678, mode, od, 32, None)) + len(tail)
    return Insn(2 * n, f)


def t_idx_full():
    """the 68020 full format: (bd,An,Xn) with bd null / .W / .L, base or index
    suppressed; memory indirect pre-indexed ([bd,An,Xn],od) and post-indexed
    ([bd,An],Xn,od) with od null / .W / .L, through a pointer table; on PC as
    well (no indirection and pre-indexed); LEA and PEA of them, and MOVE with
    a full-format operand on both sides"""
    c = setup_regs() + idx_regs()
    # no indirection
    c += [move("l", fidx(0, "d1", 0x40, xl=True), Dn(0)),                   # bd.W
          move("l", fidx(0, "d2", 0x1234 & ~3, scale=4, bdsz=32), Dn(5)),   # bd.L
          move("w", fidx(1, "d3", 0, scale=2), Dn(6)),                      # bd null
          move("l", fidx(2, None, -0x100), Dn(7)),                          # index suppressed
          move("l", fidx(0, "d1", BUF + 0x200, xl=True, scale=8, bs=True), Dn(0)),   # base suppressed
          move("l", fidx(0, None, BUF + 0x300, bs=True), Dn(5)),            # both suppressed
          move("l", Dn(0), fidx(3, "a4", -0x20, scale=4)),
          add_m("w", 1, fidx(1, "d4", 0x20, xl=True, scale=2)),
          lea(fidx(2, "d2", 0x7000, scale=8), 7), move("l", An(7), Dn(6)),
          movea("l", imm(BUF + 0x6000, "l"), 7)]
    # memory indirect through the pointer table at a6 (PTR): PTR[i] = BUF + 0x40 * i
    for i, (xn, xl, sc, bd, od) in enumerate([("d1", True, 1, 0, 4), ("d2", False, 4, 0x10, 0),
                                              ("d3", False, 2, 0x40, -8), ("a5", True, 1, 0x100, 0x1230),
                                              ("a4", False, 2, 0, 0x3ff0)]):
        sz = "bwl"[i % 3]
        c += [move(sz, fidx(6, xn, bd, "pre", od, xl, sc), Dn([0, 5, 6, 7][i % 4])),
              move(sz, fidx(6, xn, bd + 0x80, "post", od, xl, sc), Dn([7, 6, 5, 0][i % 4])),
              add_m(sz, 0, fidx(6, xn, bd, "post", od + 0x20, xl, sc))]
    c += [move("l", fidx(0, None, PTR + 0x10, "pre", 8, bs=True), Dn(0)),          # ([PTR + 0x10],8)
          move("l", fidx(6, None, 0x18, "pre", 0), Dn(5)),                          # ([0x18,a6]), no index
          move("l", fidx(0, "d1", PTR, "post", 0x20, xl=True, scale=2, bs=True), Dn(6)),
          lea(fidx(6, "d2", 0, "pre", 0x10, scale=2), 0), move("l", ind(0), Dn(7)),
          pea(fidx(6, "d1", 0, "post", 0, xl=True)), move("l", post(7), Dn(0)),
          movea("l", imm(BUF + 0x6000, "l"), 7),
          move("l", fidx(6, "d1", 0, "pre", 0, xl=True), fidx(6, "d1", 0x20, "post", 0, xl=True)),   # 7 core uops
          movea("l", imm(BUF + 0x1000, "l"), 0)]
    # PC base, full format: a pool
    c += [bra_l("fpover", "w"), Align(4), Label("fpool")] + [[0x0f0f, (0x1357 * i) & 0xffff] for i in range(16)] + \
         [Label("fpover"),
          _fpc_insn(0x2000 | 0x3b, "fpool", "d1", xl=True, extra=-0x10 + 8),                 # move.l (bd,PC,d1.L),d0
          _fpc_insn(0x3e00 | 0x3b, "fpool", "d2", scale=2, extra=-16 + 2),                  # move.w (bd,PC,d2.W*2),d7
          _fpc_insn(0x41fb, "fpool", "d3", scale=4, extra=32 + 4),                          # lea (bd,PC,d3.W*4),a0
          # post-indexed with the index the destination: lea ([bd,PC],a0.L / .W*2,od),a0
          movea("l", imm(0x40, "l"), 0), _fpc_insn(0x41fb, "fptr", "a0", mode="post", od=4, xl=True),
          move("l", ind(0), Dn(0)),
          movea("l", imm(0x7fff0010, "l"), 0), _fpc_insn(0x41fb, "fptr", "a0", mode="post", od=-8, scale=2),
          move("l", ind(0), Dn(5)), bra_l("fpover2", "w"), Align(4), Label("fptr"),
          [BUF >> 16, 0x0100], [BUF >> 16, 0x0200], Label("fpover2")]
    return c


def t_jsr_full():
    """JSR with a full-format EA (extension words past the brief length):
    the pushed return address is past them all (the front end's GPUSHR
    immediate + full_extra; Linux's syscall dispatch, JSR ([table,d0.l*4]),
    pushed pc + 4 before).  Memory indirect through a table with bd.L and an
    index (Linux's form), with an od, index suppressed; and (bd.L,An) with
    no indirection.  Each subroutine counts and returns; the code after
    each JSR runs only if the return address was right"""
    TB = BUF + 0x5000
    c = setup_regs() + [moveq(0, 2), lea_pc("jfs0", 0), move("l", An(0), absl(TB + 0x10)),
                        lea_pc("jfs1", 0), move("l", An(0), absl(TB + 0x14)), moveq(4, 1)]
    for k in range(3):
        c += [jsr(fidx(0, "d1", TB + 0x10, "pre", 0, xl=True, bs=True, bdsz=32)), addq("l", 1, Dn(3)),   # ([TB+0x10,d1.l]) -> jfs1
              jsr(fidx(0, None, TB + 0x10, "pre", 2, bs=True, bdsz=32)), addq("l", 2, Dn(3)),           # ([TB+0x10],2) -> jfs0 + 2
              lea_pc("jfs0", 5), jsr(fidx(5, None, 0, bdsz=32)), addq("l", 3, Dn(3)),                   # (0.L,a5) -> jfs0
              moveq(0, 1), jsr(fidx(0, "d1", TB + 0x10, "pre", 0, xl=True, scale=4, bs=True, bdsz=32)), moveq(4, 1)]
    c += [bra_l("jfend", "w"), Label("jfs0"), nop(), addq("l", 1, Dn(2)), rts(), Label("jfs1"), addq("l", 4, Dn(2)), rts(),
          Label("jfend")]
    return c


def t_jsr_full_bs():
    """JSR / JMP memory indirect with the base suppressed and no bd:
    ([,Dn.W*4]), the Mac ROM's interrupt dispatch through a low-memory table
    of handlers (JSR at 0x40809a22, Mac OS 7.5.3).  The table is at LOW +
    0x100, so the index is (LOW + 0x100) / 4 + k; also with an od, and
    post-indexed ([bd],Dn.W*4) through a pointer to bs1 at LOW + 0x80"""
    T = LOW + 0x100
    c = setup_regs() + [moveq(0, 2), lea_pc("bs0", 0), move("l", An(0), absl(T)),
                        lea_pc("bs1", 0), move("l", An(0), absl(T + 4)), move("l", An(0), absl(LOW + 0x80))]
    for k in range(3):
        c += [move("w", imm(T // 4, "w"), Dn(1)), jsr(fidx(0, "d1", 0, "pre", 0, scale=4, bs=True)), addq("l", 1, Dn(3)),
              move("w", imm(T // 4 + 1, "w"), Dn(1)), jsr(fidx(0, "d1", 0, "pre", 0, scale=4, bs=True)), addq("l", 2, Dn(3)),
              move("w", imm(T // 4, "w"), Dn(1)), jsr(fidx(0, "d1", 0, "pre", 2, scale=4, bs=True)), addq("l", 3, Dn(3)),
              moveq(0, 1), jsr(fidx(0, "d1", LOW + 0x80, "post", 0, scale=4, bs=True)), addq("l", 4, Dn(3))]
    c += [bra_l("bsend", "w"), Label("bs0"), nop(), addq("l", 1, Dn(2)), rts(), Label("bs1"), addq("l", 4, Dn(2)), rts(),
          Label("bsend")]
    return c


def t_jtab():
    """jump tables: JMP (d8,PC,Dn.W*4) into a table of BRA.W; JSR
    (d8,An,Dn.L*8) and JSR (d8,PC,Dn.W*8) into a table of 8-byte routines;
    JMP ([bd,PC,Dn.W*4]) through a table of addresses (memory indirect).
    The index comes from an xorshift sequence, so the indirect jumps
    mispredict."""
    c = setup_regs()
    c += [move("l", imm(0x2545f491, "l"), Dn(7)), move("w", imm(80, "w"), Dn(5)), Label("top")] + xorshift(7, 6)
    c += [move("l", Dn(7), Dn(0)), and_("l", imm(7, "l"), 0),
          # jmp (d8,pc,d0.w*4): a table of bra.w
          jmp_pcidx("bt", "d0", False, 4),
          Label("bt")] + [bra_l("case%d" % i, "w") for i in range(8)]
    for i in range(8):
        c += [Label("case%d" % i), addq("l", 1 + (i % 7), Dn(1)), bra_l("j2", "w")]
    c += [Label("j2"), move("l", Dn(7), Dn(0)), shift_i("ls", False, "l", 3, 0), and_("l", imm(3, "l"), 0),
          lea_pc("rt", 2), jsr(idx(0, 2, "d0", True, 8)),
          jsr_pcidx("rt", "d0", False, 8), bra_l("after_rt", "w"),
          Label("rt")]
    for i in range(4):
        c += [addq("l", 1 + i, Dn(4)), rts(), nop(), nop()]   # 8 bytes each
    c += [Label("after_rt"),
          # jmp ([bd,pc,d0.w*4]): addresses
          move("l", Dn(7), Dn(0)), shift_i("ls", False, "l", 5, 0), and_("l", imm(3, "l"), 0),
          _fpc_insn(0x4efb, "at", "d0", mode="pre", scale=4),
          Align(4), Label("at")]
    for i in range(4):
        c += [Insn(4, (lambda i: lambda pc, L: [(L["ta%d" % i] >> 16) & 0xffff, L["ta%d" % i] & 0xffff])(i))]
    for i in range(4):
        c += [Label("ta%d" % i), addq("l", 1 + i, Dn(3)), bra_l("next", "w")]
    c += [Label("next"), dbcc("f", 5, "top")]
    return c


def t_long_flows():
    """flows of 5-8 core uops: MOVE (An)+ / -(An) to (An)+ / -(An) (the same
    register too, and a7 with bytes: by 2), CMPM, (d8,An,Xn) on both sides of a
    MOVE, and full-format operands"""
    c = setup_regs()
    for sz in "bwl":
        c += aregs()
        c += [move(sz, post(0), post(1)), move(sz, pre(2), pre(3)), move(sz, post(4), pre(5)),
              move(sz, pre(6), post(0)), move(sz, post(1), post(1)), move(sz, pre(2), pre(2)),
              move(sz, post(7), pre(7)), move(sz, pre(7), post(6)),
              cmpm(sz, 0, 1), cmpm(sz, 2, 2), cmpm(sz, 7, 3)]
    c += idx_regs()
    c += [move("l", idx(4, 0, "d2", False, 8), idx(-8, 1, "d3", False, 4)),
          add_m("l", 1, idx(-12, 2, "a4", False, 2)),
          move("w", fidx(0, "d1", 0x100, xl=True, scale=8), fidx(1, "d2", -0x100, scale=2))]
    return c


def t_movep():
    """MOVEP: both sizes, both ways, at even and odd addresses, with positive
    and negative displacements, over a line; the bytes between keep their values,
    and a word load keeps the register's high half"""
    c = setup_regs() + aregs()
    for k, (sz, d) in enumerate([("w", 0), ("l", 0), ("w", 1), ("l", 1), ("l", 13), ("w", -3), ("l", -8)]):
        dn, an = k % 7, k % 4
        c += [movep(sz, dn, d, an, True), move("l", d16(d & ~3, an), Dn(7)), movep(sz, (dn + 1) % 7, d, an, False),
              move("l", Dn((dn + 1) % 7), Dn(7)), movep("l" if sz == "w" else "w", (dn + 2) % 7, d, an, False),
              move("l", Dn((dn + 2) % 7), Dn(7))]
    return c


def t_pack():
    """PACK / UNPK: registers (y = x too) and -(Ay),-(Ax) (y = x, a7's bytes by
    2, operands over a line and a page, odd addresses), the flags kept"""
    c = setup_regs()
    for k, adj in enumerate([0, 0x3030, 0xffff, 0x0105, 0x8000]):
        c += [move_to_ccr(imm(0x1f if k & 1 else 0x00, "w")), move("l", imm(0x12343739 + k * 0x1111, "l"), Dn(0)),
              pack(0, 1, adj), unpk(0, 2, adj), unpk(1, 1, adj), pack(2, 2, adj),
              move("l", Dn(1), Dn(7)), move("l", Dn(2), Dn(7))]
    for off in (0x20, 0x21, 0x1010, 0x1001, 0x1002):
        c += [movea("l", imm(BUF + off, "l"), 0), movea("l", imm(BUF + 0x2000 + off, "l"), 1),
              move("l", imm(0x31323334, "l"), d16(-4, 0)),
              pack(0, 1, 0x0001, True), pack(0, 1, 0, True), move("l", d16(-2, 1), Dn(3)),
              movea("l", imm(BUF + off, "l"), 0), unpk(0, 1, 0x3030, True), unpk(0, 1, 0, True), move("l", ind(1), Dn(4)),
              movea("l", imm(BUF + off, "l"), 2), pack(2, 2, 0, True), unpk(2, 2, 0x30, True), move("l", ind(2), Dn(5)),
              move("l", An(2), Dn(6))]
    c += [move("l", An(7), Dn(0)), movea("l", imm(BUF + 0x40, "l"), 0), pack(0, 7, 0, True), unpk(7, 0, 0x3030, True),
          move("l", An(7), Dn(1)), move("l", ind(0), Dn(2)), movea("l", Dn(0), 7)]
    return c


def t_exc_chk():
    """CHK.W / CHK.L and CHK2 / CMP2: in bounds, on a bound, below and above,
    signed and wrapped bounds, Dn and An, through Dn, #imm, (An), (An)+ (the
    update stands in a trap), -(An), d16(An), an index, (d16,PC), bounds over a
    line and at odd addresses; format 2 frames (h_fmt2)"""
    CB = BUF + 0x5ff0
    c = []
    for sz in "wl":
        for k, (v, b) in enumerate([(5, 5), (0, 9), (6, 5), (-1, 5), (-1, -1), (3, -4), (0x7fff, 0x7ffe), (0x18000, 0x18001)]):
            c += [move("l", imm(v & 0xffffffff, "l"), Dn(1)), move("l", imm(b & 0xffffffff, "l"), Dn(0)),
                  move_to_ccr(imm(0x1f if k & 1 else 0x00, "w")), chk(sz, Dn(0), 1),
                  move_to_ccr(imm(0x00 if k & 1 else 0x1f, "w")), chk(sz, imm(b, sz), 1)]
            for ea, base in ((ind(0), 0), (post(0), 0), (pre(0), 4 if sz == "l" else 2), (d16(6, 0), -6), (idx(2, 0, "d5", True, 2), -2)):
                c += [movea("l", imm(CB + base, "l"), 0), moveq(0, 5), move(sz, imm(b, sz), absl(CB)), chk(sz, ea, 1),
                      move("l", An(0), Dn(4))]
    for sz, n in (("b", 1), ("w", 2), ("l", 4)):
        for off in (0, 15, 14, 1):
            for lo, hi in ((3, 9), (-5, 5), (9, 3), (7, 7), (-128, 127)):
                c += [movea("l", imm(CB + off, "l"), 0), move(sz, imm(lo, sz), ind(0)), move(sz, imm(hi, sz), d16(n, 0))]
                for v in (lo, hi, lo - 1, hi + 1):
                    c += [move("l", imm(v & 0xffffffff, "l"), Dn(1)), movea("l", Dn(1), 1), moveq(0, 5),
                          move_to_ccr(imm(0x1f if v & 1 else 0x00, "w")), chk2(sz, ind(0), 1, False), chk2(sz, ind(0), 8 + 1, True),
                          chk2(sz, d16(0, 0), 1, True), chk2(sz, idx(0, 0, "d5", True, 1), 8 + 1, False)]
    return exc_env(c)


def t_dbcc_all():
    """DBcc with every condition (6 core uops for cc other than F), each under
    several NZVC values: a true condition exits at once, a false one counts
    down (the count register's high word kept)"""
    c = setup_regs()
    n = 0
    for f, setup in flag_setups()[::3]:
        for cond in CONDS:
            lab = "db%d" % n
            n += 1
            c += [move("l", imm(0x55550002, "l"), Dn(3))] + setup + [Label(lab), addq("w", 1, An(1)),
                                                                     dbcc(cond, 3, lab), move("l", Dn(3), Dn(4))]
    return c


def t_bitfield_mem():
    """bitfield instructions on memory ((An), d16(An), (d8,An,Xn), full
    format): BFTST / BFEXTU / BFEXTS / BFCHG / BFCLR / BFSET / BFINS,
    offsets 0-7 (the field's longword stays aligned), fields ending in the
    first two bytes or the fourth"""
    c = setup_regs() + idx_regs()
    eas = [ind(0), d16(0x20, 1), idx(8, 2, "d2", False, 4), idx(-4, 3, "d1", True, 1),
           fidx(0, "d1", 0x40, xl=True, scale=2)]
    n = 0
    # (BFFFO on memory is millicode; a field ending in its third byte
    # (16 < offset + width <= 24) is a byte-wise flow of 9 or more core uops: out)
    for op in ["bftst", "bfextu", "bfchg", "bfexts", "bfclr", "bfset", "bfins"]:
        for e in eas:
            for o, w in ((n % 8, 1 + (n * 5) % (16 - n % 8)), (n % 4, 32 - n % 4), (7, 9)):
                n += 1
                c += [bf(op, e, o, w, [0, 5, 6, 7][n % 4])]
    return c


# ---- slice S4: millicode ----

def move_to_ccr(src): return [0x44c0 | ea6(src)] + src[2]
def move_from_ccr(dst): return [0x42c0 | ea6(dst)] + dst[2]
def move_to_sr(src): return [0x46c0 | ea6(src)] + src[2]
def move_from_sr(dst): return [0x40c0 | ea6(dst)] + dst[2]
def move_to_usp(an): return [0x4e60 | an]
def move_from_usp(an): return [0x4e68 | an]
def logic_ccr(op, v): return [{"or": 0x003c, "and": 0x023c, "eor": 0x0a3c}[op], v & 0xff]
def logic_sr(op, v): return [{"or": 0x007c, "and": 0x027c, "eor": 0x0a7c}[op], v & 0xffff]
CTL = {"sfc": 0x000, "dfc": 0x001, "cacr": 0x002, "tc": 0x003, "itt0": 0x004, "itt1": 0x005, "dtt0": 0x006,
       "dtt1": 0x007, "usp": 0x800, "vbr": 0x801, "msp": 0x803, "isp": 0x804, "mmusr": 0x805, "urp": 0x806,
       "srp": 0x807}
def _rn(r): return (8 if r[0] == "a" else 0) | int(r[1])
def movec_to(r, ctl): return [0x4e7b, (_rn(r) << 12) | CTL[ctl]]     # MOVEC Rn,Rc
def movec_from(ctl, r): return [0x4e7a, (_rn(r) << 12) | CTL[ctl]]   # MOVEC Rc,Rn
def divl(src, dq, dr, signed=False, wide=True):
    """DIVU.L / DIVS.L <ea>,Dr:Dq (wide: a 64-bit dividend, millicode)"""
    return [0x4c40 | ea6(src), (dq << 12) | (0x800 if signed else 0) | (0x400 if wide else 0) | dr] + src[2]
def bf_r(op, ea, do, dw, dn=0):
    """bitfield with the offset in Do and the width in Dw (millicode)"""
    k = ["bftst", "bfextu", "bfchg", "bfexts", "bfclr", "bfffo", "bfset", "bfins"].index(op)
    return [0xe8c0 | (k << 8) | ea6(ea), (dn << 12) | 0x800 | (do << 6) | 0x20 | dw] + ea[2]
def moves(size, ea, r, to_mem):
    return [0x0e00 | (SIZES[size] << 6) | ea6(ea), (_rn(r) << 12) | (0x800 if to_mem else 0)] + ea[2]
def trapv(): return [0x4e76]
def trapcc(cond, size=None):
    cc = CONDS.index(cond) << 8
    if size is None:
        return [0x50fc | cc]
    return [0x50fa | cc, 0x1234] if size == "w" else [0x50fb | cc, 0x1234, 0x5678]
def cpush(caches="bc", scope="all"):
    c = {"dc": 1, "ic": 2, "bc": 3}[caches]
    sc = {"line": 1, "page": 2, "all": 3}[scope]
    return [0xf420 | (c << 6) | (sc << 3) | 0]   # (A0 for line / page)
def cinv(caches="dc", scope="all"):
    c = {"dc": 1, "ic": 2, "bc": 3}[caches]
    sc = {"line": 1, "page": 2, "all": 3}[scope]
    return [0xf400 | (c << 6) | (sc << 3) | 0]   # (A0 for line / page)
def cinv_ic(scope="all"):
    sc = {"line": 1, "page": 2, "all": 3}[scope]
    return [0xf400 | (2 << 6) | (sc << 3) | 0]


def t_mc_ccr_sr():
    """MOVE to / from CCR and SR, ORI / ANDI / EORI to CCR and SR (the reset
    SR, 0x2700, is the core's gsr preload); every source form of MOVE to
    CCR / SR (Dn, #imm, memory through the EA helper); SR writes keep S = 1,
    M = 0, T = 0 and change the interrupt mask"""
    c = setup_regs()
    c += [move_from_sr(Dn(0)), move_from_ccr(Dn(1))]
    for v in (0x00, 0x1f, 0x15, 0x0a, 0x04):
        c += [move_to_ccr(imm(v, "w")), move_from_ccr(Dn(2)), move_from_sr(Dn(3))]
    c += [moveq(0x13, 4), move_to_ccr(Dn(4)), move_from_sr(Dn(5)),
          move("w", imm(0x0019, "w"), ind(0)), move_to_ccr(ind(0)), move_to_ccr(post(1)), move_to_ccr(pre(2)),
          move_to_ccr(d16(0x10, 3)), move_to_ccr(absw(LOW + 2)), move_to_ccr(absl(BUF + 0x20)),
          move_to_ccr(idx(4, 4, "d1", True, 1))]
    for v in (0x2000, 0x2300, 0x2711, 0x2500, 0x271f, 0x2700):
        c += [move_to_sr(imm(v, "w")), move_from_sr(Dn(6)), move_from_sr(ind(0)), move_from_sr(post(5))]
    c += [move("w", imm(0x2208, "w"), d16(6, 3)), move_to_sr(d16(6, 3)), move_from_sr(pre(4))]
    for op in ("or", "and", "eor"):
        for v in (0x00, 0x1f, 0x0a, 0x15):
            c += [logic_ccr(op, v), move_from_ccr(Dn(7))]
    for op, v in (("or", 0x0300), ("and", 0x271f), ("eor", 0x0400), ("or", 0x0015), ("and", 0xf8ff),
                  ("eor", 0x000f), ("or", 0x0700)):
        c += [logic_sr(op, v), move_from_sr(Dn(7))]
    return c


def t_mc_movec():
    """MOVEC to and from the plain control registers (SFC, DFC, USP, VBR,
    MSP, MMUSR), reads of all of them, MOVE USP both ways, through data and
    address registers (rdg / wrg with every index)"""
    c = setup_regs()
    vals = {"sfc": 5, "dfc": 1, "usp": BUF + 0x1230, "vbr": 0x00400000, "msp": BUF + 0x2000, "mmusr": 0x12345}
    k = 0
    for ctl, v in vals.items():
        r = ("d%d" % (k % 8)) if k % 2 == 0 else ("a%d" % (k % 7))
        c += [move("l", imm(v, "l"), Dn(k % 8)) if r[0] == "d" else movea("l", imm(v, "l"), k % 7),
              movec_to(r, ctl), movec_from(ctl, "d%d" % ((k + 3) % 8)), movec_from(ctl, "a%d" % ((k + 2) % 7))]
        k += 1
    for ctl in CTL:
        for r in ("d0", "d5", "a1", "a6"):
            c += [movec_from(ctl, r)]
    c += [movea("l", imm(BUF + 0x3330, "l"), 3), move_to_usp(3), move_from_usp(4), movec_from("usp", "d2"),
          movec_from("isp", "d3"), movec_to("a7", "isp"), movec_from("isp", "a6")]
    c += aregs()
    return c


def t_mc_divl():
    """DIVU.L / DIVS.L with a 64-bit dividend (millicode, udiv64 for the big
    quotients): signs, Dr = Dq, overflow (V set, registers unchanged), every
    source form; and the 32-bit forms (PLA) beside them"""
    c = setup_regs()
    cases = [(0x00000000, 0x12345678, 7), (0x00000001, 0x00000000, 3), (0x00000007, 0xfffffff0, 0x10),
             (0xffffffff, 0xfffffff0, 7), (0xffffffff, 0x80000000, 0xffffffff), (0x00000000, 0x80000000, 1),
             (0x12345678, 0x9abcdef0, 0x12345679), (0x12345678, 0x9abcdef0, 0x1234), (0x80000000, 0, 2),
             (0x7fffffff, 0xffffffff, 0x7fffffff), (0, 5, 0xfffffffb), (0xffffffff, 0xfffffffb, 5)]
    for hi, lo, d in cases:
        for signed in (False, True):
            c += [move("l", imm(hi, "l"), Dn(1)), move("l", imm(lo, "l"), Dn(0)), move("l", imm(d, "l"), Dn(2)),
                  divl(Dn(2), 0, 1, signed)]
    c += aregs()
    c += [move("l", imm(0x100, "l"), ind(0)), move("l", imm(3, "l"), Dn(4)), move("l", imm(0, "l"), Dn(5)),
          divl(ind(0), 4, 5), divl(imm(9, "l"), 4, 5, True), divl(post(0), 4, 5),
          move("l", imm(77, "l"), d16(8, 1)), divl(d16(8, 1), 4, 4), divl(imm(13, "l"), 6, 6, True, False),
          move("l", imm(-13, "l"), Dn(5)), divl(Dn(5), 6, 6, True, False), divl(absl(BUF + 0x44), 3, 5)]
    return c


def t_mc_bitfield():
    """bitfield instructions with the offset / width in data registers
    (millicode: bitfield, bfwrite), BFFFO on memory, on data registers and
    memory, offsets negative and past 32"""
    c = setup_regs() + idx_regs()
    c += [move("l", imm(0x00f0ff00, "l"), Dn(6)), move("l", imm(0x80000001, "l"), Dn(7))]
    n = 0
    for op in ["bftst", "bfextu", "bfexts", "bfffo", "bfchg", "bfclr", "bfset", "bfins"]:
        for ea in [Dn(6), ind(0), d16(0x20, 1), idx(8, 2, "d2", False, 4)]:
            # (the field's longword stays aligned: the core needs natural
            # alignment, so the offset's byte part is a multiple of 4)
            for o, w in ((0, 0), (5, 9), (-27, 12), (3, 29), (36, 31), (n % 7, 1 + n % 31)):
                n += 1
                c += [move("l", imm(o, "l"), Dn(4 if o < 0 else 1 if False else 4)), moveq(w, 5),
                      bf_r(op, ea, 4, 5, [0, 3, 7][n % 3])]
            c += [bf("bfffo", ea, n % 8, 1 + (n * 3) % 31, 3)] if ea[0] != 0 else []
        c += idx_regs()
    return c


def t_mc_misc():
    """TRAPV / TRAPcc not taken (every form), MOVES through SFC / DFC = 5
    and 1, CPUSH / CINV of the I-cache, PTEST: the other millicode routines
    in the slice"""
    c = setup_regs()
    c += [moveq(0, 0), add("l", Dn(0), 0), trapv()]
    def holds(cond, f):
        n, z, v, cc = (f >> 3) & 1, (f >> 2) & 1, (f >> 1) & 1, f & 1
        return {"t": 1, "f": 0, "hi": not cc and not z, "ls": cc or z, "cc": not cc, "cs": cc, "ne": not z,
                "eq": z, "vc": not v, "vs": v, "pl": not n, "mi": n, "ge": n == v, "lt": n != v,
                "gt": not z and n == v, "le": z or n != v}[cond]
    for cond in CONDS[1:]:
        f = [x for x in range(16) if not holds(cond, x)][(CONDS.index(cond) * 5) % 3 % len([x for x in range(16) if not holds(cond, x)])]
        for size in (None, "w", "l"):
            c += [move_to_ccr(imm(f, "w")), trapcc(cond, size)]
    c += [moveq(5, 3), movec_to("d3", "sfc"), movec_to("d3", "dfc")] + aregs()
    for sz in "bwl":
        c += aregs() + [moves(sz, ind(0), "d4", True), moves(sz, ind(0), "d5", False), moves(sz, d16(4, 1), "a2", True),
                        moves(sz, post(2), "d6", False), moves(sz, pre(3), "a5", False)]
    c += [moveq(1, 3), movec_to("d3", "sfc"), movec_to("d3", "dfc")] + aregs()
    for sz in "bwl":
        c += [moves(sz, ind(0), "d4", True), moves(sz, ind(0), "d7", False)]
    c += [cpush("bc", "all"), cpush("dc", "all"), cpush("ic", "all"), cinv_ic("all")]
    c += aregs() + [cpush("dc", "line"), cpush("bc", "page"), cinv_ic("line"), cinv_ic("page")]
    c += [[0xf548 | 1], [0xf568 | 2], movec_from("mmusr", "d0")]   # PTESTW (A1), PTESTR (A2)
    return c


def pflush(form, an=0):
    """PFLUSHN (An), PFLUSH (An), PFLUSHAN, PFLUSHA (millicode pflush: tlbflush)"""
    return [0xf500 | ({"n": 0, "page": 1, "an": 2, "a": 3}[form] << 3) | an]
def ptest(an, write): return [(0xf548 if write else 0xf568) | an]


def t_mc_mmu():
    """W2 (FE68K.md "Milestone 2"): MOVEC to / from TC, ITT0/1, DTT0/1, URP
    and SRP with TC.E = 0 (write masks: all-ones values, read back at once;
    every write pulses exec.sv's atc_flush), every PFLUSH form under DFC 1
    and 5 (millicode pflush: tlbflush, serializing), PTEST through enabled
    TTRs (MMUSR compared).  The checker compares all eight MMU CSRs after
    every instruction.  A TTR left enabled covers the program and its data
    (region 0x00, CM 00 / 01: cached) or an unused region (0x7f, W: never
    accessed), so no access faults or goes uncached"""
    c = setup_regs()
    # masks: a value with every bit set, read back before anything accesses memory
    # (TC.E stays clear: 0xffff7fff -> 0x4000, 8K pages, no translation)
    for ctl, v in (("tc", 0xffff7fff), ("urp", 0xffffffff), ("srp", 0xffffffff), ("itt0", 0xffff7fff),
                   ("itt1", 0x12345678), ("dtt0", 0xffff7fff), ("dtt1", 0x00ff7fff)):
        c += [move("l", imm(v, "l"), Dn(1)), movec_to("d1", ctl), movec_from(ctl, "d2"), movec_from(ctl, "a3")]
    for ctl in ("tc", "urp", "srp", "itt0", "itt1", "dtt0", "dtt1", "mmusr"):
        c += [movec_from(ctl, "d%d" % (len(c) % 8))]
    # URP / SRP through address registers, TC back to 0
    c += [movea("l", imm(0x12345e00, "l"), 4), movec_to("a4", "urp"), movea("l", imm(0x00ab0200, "l"), 5),
          movec_to("a5", "srp"), movec_from("urp", "d3"), movec_from("srp", "a6"), moveq(0, 0), movec_to("d0", "tc"),
          movec_from("tc", "d4")]
    for ctl in ("itt0", "itt1", "dtt0", "dtt1"):
        c += [movec_to("d0", ctl)]
    # enabled TTRs: DTT0 region 0x00, both S, CM 01 (write-through: cached here),
    # U 01; DTT1 region 0x7f, W; ITT0 region 0x00, CM 00 (pc-relative reads)
    c += [move("l", imm(0x0000c120, "l"), Dn(1)), movec_to("d1", "dtt0"),
          move("l", imm(0x7f00c204, "l"), Dn(1)), movec_to("d1", "dtt1"),
          move("l", imm(0x0000c000, "l"), Dn(1)), movec_to("d1", "itt0")]
    c += aregs()
    c += [move("l", Dn(3), ind(0)), move("l", ind(0), Dn(5)), add("l", d16(8, 1), 5), move("l", Dn(5), post(2)),
          move("w", pcd(4), Dn(6))]
    # PTEST under DFC 5 (supervisor data) and 1 (user data: DTT0 matches both)
    c += [moveq(5, 3), movec_to("d3", "dfc"), ptest(1, False), movec_from("mmusr", "d0"), ptest(2, True),
          movec_from("mmusr", "d1"), movea("l", imm(0x7f001234, "l"), 6), ptest(6, True), movec_from("mmusr", "d2"),
          ptest(6, False), movec_from("mmusr", "a3")]
    # every PFLUSH form, under DFC 5 and 1, with accesses between
    for dfc in (5, 1):
        c += [moveq(dfc, 3), movec_to("d3", "dfc")] + aregs()
        for an in (0, 3, 6):
            for form in ("n", "page"):
                c += [pflush(form, an), move("l", ind(an if an != 6 else 1), Dn(4)), add("l", Dn(4), 7)]
        c += [pflush("an"), move("l", Dn(7), ind(2)), pflush("a"), move("l", ind(2), Dn(6)),
              pflush("a"), pflush("an"), pflush("n", 7), pflush("page", 7)]
    c += [ptest(1, False), movec_from("mmusr", "d5"), move("l", imm(0x12340000, "l"), Dn(1)), movec_to("d1", "mmusr")]
    # MMU registers back to their reset values, a last flush
    c += [moveq(0, 0)] + [movec_to("d0", ctl) for ctl in ("dtt0", "dtt1", "itt0", "itt1", "urp", "srp", "tc")]
    c += [pflush("a"), ptest(1, False), movec_from("mmusr", "d6")] + aregs()
    return c


def _mmu_walk_tables():
    """W3: the 68040 tables t_mc_mmu_walk probes (physical address -> word):
    4K pages at 0xc0000 (URP) and 0xc4000 (SRP), 8K pages at 0xc8000 (URP and
    SRP for the TC.P part), all in TTR region 0x00 (the walker reads them
    physically).  The VAs probed are in regions 0x40-0x4b: no TTR"""
    I = 0xc3000
    w = {}
    def at(a, vs):
        for i, v in enumerate(vs):
            w[a + 4 * i] = v
    at(0xc0000 + 4 * 0x20, [0xc1003, 0xc1203, 0, 0xc1402, 0xc1401, 0xc1606])
    at(0xc1000, [0xc2003, 0xc2303])
    at(0xc1200, [0xc2107])
    at(0xc1600, [0xc2202])
    at(0xc2000, [0x345621, 0x346007, 0x347089, 0, I | 2, (I + 4) | 2, (I + 8) | 2, 0x34b0e5, (I + 0xc) | 2])
    at(I, [0x348019, 0x349064, (I + 0xc) | 2, 0x34c003])
    at(0xc2100, [0x34d001])
    at(0xc2200, [0x34e001])
    at(0xc2314, [0x34f001])
    at(0xc4000 + 4 * 0x20, [0xc5003])
    at(0xc5000, [0xc6003])
    at(0xc6000, [0x350081, 0, 0x347089])
    at(0xc8000 + 4 * 0x20, [0xc9003])
    at(0xc9000, [0xca083])
    at(0xca000, [0x359001])
    at(0xca080, [0x355621, 0x356007, 0, 0xcb002])
    at(0xcb000, [0x357001])
    return w


MMU_VAS_4K = ([0x40000000 + 0x1000 * k for k in range(9)] + [0x400001fc, 0x40045000, 0x42000000, 0x44000000,
                                                             0x46000000, 0x48000000, 0x4a000000])
MMU_VAS_8K = [0x40000000, 0x40001000, 0x40002000, 0x40004000, 0x40007ffc, 0x40020000]


def _ptests(vas, dfcs):
    """PTESTR and PTESTW of each va under each DFC, MMUSR read back"""
    c = []
    for dfc in dfcs:
        c += [moveq(dfc, 3), movec_to("d3", "dfc")]
        for i, va in enumerate(vas):
            c += [movea("l", imm(va, "l"), 2), ptest(2, False), movec_from("mmusr", "d%d" % (i % 3)),
                  ptest(2, True), movec_from("mmusr", "d%d" % (3 + i % 3))]
    return c


def t_mc_mmu_walk(readback=False):
    """W3: PTEST (millicode probe.r.ga / probe.w.ga) with TC.E = 1 of
    addresses no TTR matches, walked by the l1d's 68040 walker (mmu040.sv),
    MMUSR compared with q800sim's after each instruction: 4K pages (valid
    pages with CM / U1 / G / S / W, an invalid page, indirect descriptors to
    a valid page, an invalid one and another indirect one, W on the pointer
    and the root, invalid root / pointer descriptors) under DFC 1, 2, 5 and 6
    (URP / SRP); descriptors rewritten by MOVE.L just before a PTEST; 8K
    pages (TC.P), and 4K pages again on the 8K tables.  Code, stack and data
    stay in TTR region 0x00 (ITT0 / DTT0): accesses with TC.E set and no TTR
    still stop in W3.  readback (--walk-um): the descriptors read back after
    the probes set U / M, and the memory compare at the end"""
    tbl = _mmu_walk_tables()
    c = setup_regs()
    c += [move("l", imm(0x0000c000, "l"), Dn(1)), movec_to("d1", "dtt0"), movec_to("d1", "itt0")]
    for a, v in sorted(tbl.items()):
        c += [move("l", imm(v, "l"), absl(a))]
    c += [movea("l", imm(0xc0000, "l"), 4), movec_to("a4", "urp"), movea("l", imm(0xc4000, "l"), 5),
          movec_to("a5", "srp"), move("l", imm(0x8000, "l"), Dn(1)), movec_to("d1", "tc")]
    c += _ptests(MMU_VAS_4K, (1, 5, 2, 6))
    # a page descriptor rewritten just before each PTEST (the walk must see the store)
    c += [moveq(1, 3), movec_to("d3", "dfc"), movea("l", imm(0x40000000, "l"), 2), movea("l", imm(0xc2000, "l"), 3)]
    for k in range(8):
        c += [move("l", imm(0x00600001 + 0x1020 * k, "l"), ind(3)), ptest(2, k & 1), movec_from("mmusr", "d%d" % (k % 8))]
    c += [move("l", imm(0x345621, "l"), ind(3))]
    if readback:
        c += [move("l", absl(a), Dn(i % 8)) for i, a in enumerate(sorted(tbl))]
    # 8K pages
    c += [movea("l", imm(0xc8000, "l"), 4), movec_to("a4", "urp"), movec_to("a4", "srp"),
          move("l", imm(0xc000, "l"), Dn(1)), movec_to("d1", "tc")]
    c += _ptests(MMU_VAS_8K, (1, 5))
    c += [move("l", imm(0x8000, "l"), Dn(1)), movec_to("d1", "tc")]
    c += _ptests(MMU_VAS_8K, (1,))
    if readback:
        c += [move("l", absl(a), Dn(i % 8)) for i, a in enumerate(sorted(tbl))]
    # translation off, the TTRs and root pointers back to 0
    c += [moveq(0, 0)] + [movec_to("d0", ctl) for ctl in ("tc", "dtt0", "itt0", "urp", "srp")]
    c += [ptest(2, False), movec_from("mmusr", "d6")] + aregs()
    return c


def _ident_loop(table, n, step, attrs, lbl):
    """n identity page descriptors from PA 0 in steps of step (attrs: PDT,
    CM, W, S) into a table at table: a DBF loop"""
    return [movea("l", imm(table, "l"), 0), move("l", imm(attrs, "l"), Dn(0)), move("w", imm(n - 1, "w"), Dn(1)),
            Label(lbl), move("l", Dn(0), post(0)), add("l", imm(step, "l"), 0), dbcc("f", 1, lbl)]


def _stores(words):
    return [move("l", imm(v, "l"), absl(a)) for a, v in sorted(words.items())]


def _rd(vas, base=0):
    """a load from each va (move.l abs.L), into d0-d7 in turn"""
    return [move("l", absl(va), Dn((base + i) % 8)) for i, va in enumerate(vas)]


def t_mc_mmu_xlate(p8k=False):
    """W4: data accesses with TC.E = 1 that no TTR matches, translated by the
    l1d's guest D-ATC (atc040.sv) and filled by the 68040 walker (each fill
    checked against q800sim's translation, m68k_atc_fill).  Code is fetched
    through ITT0 (region 0x00; the I side is W6).  Region 0x00 (the program's
    data, stack and these tables) is identity-mapped, except page 0x87000
    (-> 0x80000): read with DTT0 on (the TTR wins: 0x87000) and off.  Region
    0x40 is remapped (VA != PA): 4K pages (or TC.P 8K pages, p8k, with the
    descriptor's bit 12 set where the VA's is 0: PA bit 12 is the VA's), an
    indirect page descriptor, a write-protected page and a page under a
    write-protecting pointer (read only), a supervisor-only page, two VAs
    aliasing one PA, a store-first page and a
    store after a load (M set by a second walk).  URP and SRP map
    0x40000000 to different pages: MOVES under SFC / DFC 1 against MOVE.L
    (the ATC is tagged by S).  MOVEM and add.l to memory straddle a page
    boundary into a differently mapped page.  More pages than the ATC holds
    are touched in a loop.  Page descriptors are rewritten, flushed (PFLUSH
    (An), PFLUSHN (An), PFLUSHA, PFLUSHAN; DFC 5) and accessed through the
    new mapping at once.  Every descriptor is read back (U / M), and the
    halt-time memory compare checks them too.  Not here: a noncachable page
    (CM 1x).  Every 68k load and store the PLA cracks is a flow (the flags),
    whose uncached guest access traps (GFAULT_FLOW, the D-ATC's as the
    TTRs'), and --m68k has no assist for that trap yet"""
    pg = 0x2000 if p8k else 0x1000
    tcv = 0xc000 if p8k else 0x8000
    R_S, R_U, PT0, PT40S, PT40U, PTW = 0xc0000, 0xc0200, 0xc0400, 0xc0a00, 0xc0e00, 0xc1400
    IDP = 0xc0600 if not p8k else 0xc1600            # 4 tables (256 B 4K / 128 B 8K)
    PG40S, PG40U, PGW, IND = 0xc0c00, 0xc1000, 0xc1200, 0xc1300
    npg = 0x40000 // pg                               # page descriptors per pointer entry
    tsz = npg * 4
    CB = 0x21                                         # PDT 1, CM 01 (copyback)
    V = 0x40000000
    w = {}
    for r in (R_S, R_U):
        w[r] = PT0 | 2
    w[R_S + 4 * 0x20] = PT40S | 2
    w[R_U + 4 * 0x20] = PT40U | 2
    for k in range(4):
        w[PT0 + 4 * k] = (IDP + tsz * k) | 2
    w[PT40S] = PG40S | 2
    w[PT40S + 4] = PGW | 6                            # W on the pointer
    w[PT40U] = PG40U | 2
    j8 = 1 if p8k else 0
    hi = 0x1000 if p8k else 0                         # 8K: a junk bit 12 in the descriptor
    pgs = {0: 0x84000 | hi | CB,                      # remapped
           1: (0x80000 if p8k else 0x83000) | CB,
           2: 0x82000 | CB | 4,                       # W: read only
           3: IND | 2,                                # indirect
           4: 0x86000 | CB,                           # straddle: 4 -> 5
           5: (0x84000 if p8k else 0x81000) | CB,
           6: 0x80000 | 0x80 | CB,                    # S-only (a supervisor access)
           7: 0x82000 | 0x61,                         # CM 11: never accessed (below)
           8: 0x84000 | CB,                           # aliases page 0
           9: 0x80000 | CB, 10: 0x82000 | CB, 11: 0x84000 | CB, 12: 0x80000 | CB}   # remapped before use
    for k, v in pgs.items():
        w[PG40S + 4 * k] = v
    w[IND] = 0x86000 | CB if p8k else 0x85000 | CB
    w[PG40U] = (0x80000 if p8k else 0x86000) | CB
    w[PG40U + 4] = 0x84000 | CB
    w[PGW] = 0x86000 | CB
    c = setup_regs()
    c += [move("l", imm(0x0000c020, "l"), Dn(1)), movec_to("d1", "dtt0"), move("l", imm(0x0000c000, "l"), Dn(1)),
          movec_to("d1", "itt0")]
    # identity map of region 0x00 (1 MB), but 0x87000 -> 0x80000
    c += _ident_loop(IDP, 4 * npg, pg, CB, "id%d" % j8)
    c += _stores(w)
    if not p8k:
        c += [move("l", imm(0x80000 | CB, "l"), absl(IDP + 4 * ((0x87000 >> 12) & 0xff)))]
    c += [movea("l", imm(R_U, "l"), 4), movec_to("a4", "urp"), movea("l", imm(R_S, "l"), 5),
          movec_to("a5", "srp"), move("l", imm(tcv, "l"), Dn(1)), movec_to("d1", "tc")]
    va = lambda k, off=0: V + pg * k + off
    # remapped / indirect / W (read) / W pointer / S-only / noncachable pages, DTT0 on
    c += _rd([va(0), va(1, 0x10), va(2, 0x20), va(3, 0x30), va(6, 0x40), V + 0x40000, va(0, pg // 2),
              0x87000, 0x87010])
    # a store after a load (M), a store-first page, the alias read back
    c += [move("l", Dn(3), absl(va(0, 4))), move("l", Dn(4), absl(va(4, 0x100))), move("l", Dn(5), absl(va(1, 8))),
          move("l", absl(va(8, 4)), Dn(6)), move("l", Dn(7), absl(va(8, 0xc))), move("l", absl(va(0, 0xc)), Dn(0))]
    # S vs user: MOVES with SFC / DFC 1 (URP), MOVE.L (SRP), both orders
    c += [moveq(1, 3), movec_to("d3", "sfc"), movec_to("d3", "dfc"), movea("l", imm(V, "l"), 2),
          movea("l", imm(V + pg, "l"), 6),
          moves("l", ind(2), "d0", False), move("l", ind(2), Dn(1)), move("l", ind(6), Dn(2)),
          moves("l", ind(6), "d3", False), moves("l", d16(0x18, 2), "d4", True), move("l", d16(0x18, 2), Dn(5)),
          moves("l", d16(0x18, 2), "d6", False)]
    # straddling a page boundary into a differently mapped page (4 -> 5)
    b = va(5)
    c += dpat() + [movea("l", imm(b - 8, "l"), 2), movem_st("l", "d0-d3", ind(2)), movem_ld("l", ind(2), "d4-d7"),
                   movea("l", imm(b - 4, "l"), 3), add_m("l", 1, ind(3)), movem_ld("w", d16(-4, 3), "d0-d3"),
                   move("w", Dn(2), absl(b - 2)), move("w", absl(b - 2), Dn(4)), movem_st("w", "d0-d7", pre(3)),
                   movem_ld("l", ind(3), "d0-d3")]
    # TTR off: the rest of the program runs translated (stack, data, tables)
    c += [moveq(0, 1), movec_to("d1", "dtt0")] + _rd([0x87000, 0x87010, 0x80000])
    c += aregs() + [bsr("sub%d" % j8, "w"), move("l", Dn(3), post(1)), move("l", ind(2), Dn(4))]
    # more pages than the ATC holds, twice
    c += [moveq(1, 5), Label("outer%d" % j8), movea("l", imm(0x80000, "l"), 0), moveq(23, 1), Label("pages%d" % j8),
          add("l", ind(0), 6), move("l", Dn(6), d16(0x40, 0)), adda("l", imm(0x1000, "l"), 0), dbcc("f", 1, "pages%d" % j8),
          dbcc("f", 5, "outer%d" % j8)]
    c += _rd([va(0), va(1, 0x10), va(3, 0x30), va(4, 0x100)])
    # rewrite, flush, use the new mapping at once (DFC 5 for the page forms)
    c += [moveq(5, 3), movec_to("d3", "dfc"), movea("l", imm(V, "l"), 2), movea("l", imm(va(1), "l"), 6)]
    for k, (form, an, newpa) in enumerate((("page", 2, 0x83000), ("n", 2, 0x80000), ("a", 0, 0x86000),
                                            ("an", 0, 0x84000))):
        c += [move("l", ind(2), Dn(k)), move("l", imm(newpa | CB, "l"), absl(PG40S)), pflush(form, an),
              move("l", ind(2), Dn(4 + k)), move("l", Dn(k), d16(0x20 + 4 * k, 2))]
    # remap page 1 to page 3's PA (both mapped at once) and the user page 0
    c += [move("l", ind(6), Dn(0)), move("l", imm(w[IND], "l"), absl(PG40S + 4)), pflush("page", 6),
          move("l", ind(6), Dn(1)), move("l", absl(va(3, 4)), Dn(2)), move("l", imm(0x85000 | CB, "l"), absl(PG40U)),
          moveq(1, 3), movec_to("d3", "dfc"), pflush("page", 2), moves("l", ind(2), "d3", False),
          moves("l", d16(4, 2), "d3", True), moves("l", d16(4, 2), "d4", False)]
    # a page never accessed is remapped by a store and used at once, no PFLUSH
    # (nothing to flush: no ATC holds it).  The load's address waits for a
    # divide older than the store, so the load issues as the ROB head just
    # after the store retired, while it still drains (its line is not in the
    # L1D: the walker's L2 read took it out): the fill walk must wait for it
    for k, newpa in ((9, 0x83000), (10, 0x85000), (11, 0x80000), (12, 0x86000)):
        c += [movea("l", imm(va(k), "l"), 2), move("l", imm(newpa | CB, "l"), Dn(7)), moveq(0, 5),
              divu(imm(7, "w"), 5), move("l", Dn(7), absl(PG40S + 4 * k)), move("l", idx(0x10, 2, "d5", True), Dn(k - 9))]
    # U / M read back
    c += [move("l", absl(a), Dn(i % 8)) for i, a in enumerate(sorted(w))]
    c += [move("l", absl(IDP + 4 * k), Dn(k % 8)) for k in range(0, 4 * npg, 7)]
    # translation off
    c += [move("l", imm(0x0000c020, "l"), Dn(1)), movec_to("d1", "dtt0"), moveq(0, 0)]
    c += [movec_to("d0", ctl) for ctl in ("tc", "dtt0", "itt0", "urp", "srp")] + aregs()
    c += [bra_l("end%d" % j8, "w"), Label("sub%d" % j8), move("l", Dn(2), pre(7)), move("l", ind(7), Dn(3)),
          addq("l", 4, An(7)), rts(), Label("end%d" % j8)]
    return c


def t_mc_full_ea():
    """millicode instructions whose EA is full-format (the EA helper's
    ea_full, get_ext past the entry's x2 / x3 from guest program space, x4
    corrected for the extra words): gexit's predicted fall-through (the
    brief-format length) is wrong, so each one's gexit mispredicts"""
    c = setup_regs() + idx_regs()
    c += [move("w", imm(0x2311, "w"), absl(BUF + 0x2010 + 0x40)), move("l", imm(BUF + 0x2010, "l"), absl(PTR + 0x20))]
    eas = [fidx(1, "d1", bd=0x40, xl=True, scale=1, bdsz=32),
           fidx(6, "d1", bd=0x10, mode="pre", od=0x40, bdsz=32, odsz=32),
           fidx(6, "d1", bd=0x10, mode="pre", od=0x40, bdsz=16, odsz=32),
           fidx(1, "d1", bd=0x40, xl=True, bs=False, bdsz=16)]
    for e in eas:
        c += [move_to_ccr(e), move_from_sr(Dn(5)), move_to_sr(e), move_from_sr(Dn(6)),
              move("l", imm(0x2700, "l"), Dn(7)), move_to_sr(Dn(7))]
    c += [divl(fidx(6, "d1", bd=0x10, mode="pre", od=0x40, bdsz=32, odsz=32), 6, 7)]
    return c


def t_mc_mispredict():
    """branches inside millicode on data that changes each iteration
    (DIVS.L's sign paths, MOVE to CCR / SR from a register, MOVEC through
    alternating registers), so millicode branches mispredict and restart
    into the routine (restart_mc)"""
    c = setup_regs()
    c += [move("l", imm(0x2545f491, "l"), Dn(7)), move("w", imm(150, "w"), Dn(5)), Label("top")] + xorshift(7, 6)
    c += [move("l", Dn(7), Dn(0)), move("l", Dn(7), Dn(1)), shift_i("as", False, "l", 4, 1), move("l", imm(7, "l"), Dn(2)),
          eor("l", 7, Dn(2)), or_("l", imm(1, "l"), 2), divl(Dn(2), 0, 1, True),
          move("l", Dn(7), Dn(3)), and_("l", imm(0x1f, "l"), 3), move_to_ccr(Dn(3)),
          move("l", Dn(7), Dn(3)), and_("l", imm(0x071f, "l"), 3), or_("l", imm(0x2000, "l"), 3), move_to_sr(Dn(3)),
          move_from_sr(Dn(4)), dbcc("f", 5, "top")]
    return c


# ---- slice S5: MOVEM and long flows ----

ALL16 = "d0-d7/a0-a7"
PRO = "d2-d7/a2-a6"


def dpat():
    """d0-d7 a pattern with negative words (the .W loads sign-extend)"""
    return [move("l", imm((0x8123f00f * (i + 3)) & 0xffffffff, "l"), Dn(i)) for i in range(8)]


def t_movem_forms():
    """every MOVEM form: registers to memory through (An), -(An), d16(An),
    (d8,An,Xn), full format, abs.W, abs.L; memory to registers through (An),
    (An)+, d16(An), (d8,An,Xn), full format (memory indirect too), abs.W,
    abs.L, d16(PC), (d8,PC,Xn) and full-format PC; .W and .L; masks: all 16,
    a prologue list, one register, empty, a scattered list (the address
    registers are set again after each load)"""
    masks = [ALL16, PRO, "d5", [], "d0/d3/a1/a6/a7", "d1-d2/a5"]
    c = setup_regs()
    for sz in "wl":
        k = 2 if sz == "w" else 4
        for m in masks:
            c += aregs() + idx_regs() + dpat()
            c += [movem_st(sz, m, ind(0)), movem_ld(sz, ind(0), m)] + aregs() + idx_regs()
            c += [movem_st(sz, m, pre(1)), movem_ld(sz, post(1), m)] + aregs() + idx_regs()
            c += [movem_st(sz, m, d16(-0x40 * k, 2)), movem_ld(sz, d16(-0x40 * k, 2), m)] + aregs() + idx_regs()
            c += [movem_st(sz, m, idx(8, 3, "d2", False, 4)), movem_ld(sz, idx(8, 3, "d1", True, 2), m)]
            c += aregs() + idx_regs()
            c += [movem_st(sz, m, fidx(0, "d1", 0x100, xl=True, scale=4)),
                  movem_ld(sz, fidx(0, "d1", 0x100, xl=True, scale=4), m)] + aregs() + idx_regs()
            c += [movem_ld(sz, fidx(6, "d1", bd=0x10, mode="pre", od=0x40), m)] + aregs() + idx_regs()
            c += [movem_ld(sz, fidx(6, None, bd=0x18, mode="pre", od=-0x20), m)] + aregs() + idx_regs()
            c += [movem_st(sz, m, absw(LOW + 0x80)), movem_ld(sz, absw(LOW + 0x80), m)] + aregs() + idx_regs()
            c += [movem_st(sz, m, absl(BUF + 0x6000)), movem_ld(sz, absl(BUF + 0x6000), m)] + aregs() + idx_regs()
            # a local pool for the PC-relative forms (d8 reaches it)
            n = len(c)
            c += [bra_l("over%d" % n, "w"), Align(4), Label("pool%d" % n)]
            c += [[(0x9876fedc * (i + n) >> 16) & 0xffff, (0x9876fedc * (i + n)) & 0xffff] for i in range(20)]
            c += [Label("over%d" % n), movem_pcidx(sz, "pool%d" % n, m, "d1", True, 1, -0x10)] + aregs() + idx_regs()
            c += [movem_pc(sz, "pool%d" % n, m)] + aregs() + idx_regs()
            c += [movem_fpcidx(sz, "pool%d" % n, m, "d1", extra=8, xl=True)] + aregs()
    return c


def t_movem_base():
    """the base register in the list: -(An) stores An - size (.W: its low
    word); (An)+ ignores the loaded value and An gets the address after the
    last; a control-mode base (and an index register) is loaded with the
    memory value, every address from its initial value; a7 as the base;
    lists short (one chunk) and long (several)"""
    c = setup_regs()
    for sz in "wl":
        for an in (0, 3, 7):
            a = "a%d" % an
            for m in (a, "d0/%s" % a, "d0-d7/a0-a7", "d1-d3/%s/a6" % a if an != 6 else "d1-d3/a6"):
                c += aregs() + dpat()
                c += [movem_st(sz, m, pre(an)), move("l", An(an), Dn(7)), movem_ld(sz, post(an), m),
                      move("l", An(an), Dn(6))]
                c += aregs() + [movem_st(sz, m, ind(an)), movem_ld(sz, ind(an), m)]
                c += aregs() + [movem_ld(sz, d16(0x20, an), m)]
                c += aregs() + idx_regs() + [movem_ld(sz, idx(4, an, "d1", True, 1), m + "/d1")]
                c += aregs() + idx_regs() + [movem_ld(sz, idx(-8, 2, a, False, 1), m)]
                c += aregs() + idx_regs() + [movem_ld(sz, fidx(an, "d1", 0x40, xl=True), m + "/d1")]
    return c + aregs()


def t_movem_wsext():
    """.W MOVEM to registers sign-extends into all 32 bits, data and address
    registers; .W from registers stores the low words (address registers too)"""
    c = setup_regs()
    c += [move("l", imm(v, "l"), absl(BUF + 0x7000 + 4 * i)) for i, v in
          enumerate([0x8001fffe, 0x7fff8000, 0xffff0001, 0x00ff8080, 0x80007fff, 0x12348765, 0xfedc0123, 0x00000000])]
    for regs in ("d0-d7/a0-a6", "a0-a6", "d0/a0/d1/a1", "d7"):
        c += [movem_ld("w", absl(BUF + 0x7000), regs), movem_st("w", regs, absl(BUF + 0x7100)),
              movem_ld("l", absl(BUF + 0x7100), regs)] + aregs()
        c += [movem_ld("w", absl(BUF + 0x7002), regs)] + aregs()
    return c


def t_movem_rob():
    """MOVEMs back to back, 16 registers each, as stores and loads: several
    long flows in the ROB at once"""
    c = setup_regs()
    c += [movea("l", imm(BUF + 0x5000, "l"), 0), movea("l", imm(BUF + 0x6000, "l"), 1)]
    for i in range(12):
        c += [movem_st("l", "d0-d7/a2-a7", d16(0x40 * (i % 4), 0)), movem_st("l", "d0-d7/a2-a7", d16(0x40 * (i % 4), 1)),
              movem_ld("l", d16(0x40 * ((i + 1) % 4), 0), "d0-d7/a2-a6"), movem_ld("w", ind(1), "d1-d7/a2-a5")]
    c += [movem_st("l", ALL16, pre(1)), movem_st("l", ALL16, pre(1)), movem_ld("l", post(1), "d0-d7/a2-a7"),
          movem_ld("l", post(1), "d0-d7/a2-a7")]
    return c


def _movem_loop(n):
    """a loop of n iterations whose branches follow xorshift data (they
    mispredict about half the time) around long flows: MOVEM in both
    directions (base in the list too), byte-wise bitfield and full-format
    read-modify-writes"""
    c = setup_regs() + idx_regs()
    c += [movea("l", imm(BUF + 0x5000, "l"), 5), move("l", imm(0x2545f491, "l"), Dn(7)),
          move("w", imm(n, "w"), Dn(6)), Label("top")] + xorshift(7, 0)
    c += [movea("l", imm(BUF + 0x5000, "l"), 5), move("l", Dn(7), Dn(1)), and_("l", imm(0x1c, "l"), 1),
          bit_i("btst", 3, Dn(7)), bcc("eq", "s1"),
          movem_st("l", "d0-d7/a0-a5", d16(0x80, 5)), Label("s1"),
          movem_ld("l", d16(0x80, 5), "d0-d5/a0-a5"), movea("l", imm(BUF + 0x5000, "l"), 5),
          movem_st("l", "d0-d5/a0-a5", pre(5)), bit_i("btst", 5, Dn(7)), bcc("ne", "s2"),
          movem_ld("l", post(5), "d0-d5/a0-a5"), Label("s2"), movea("l", imm(BUF + 0x5000, "l"), 5),
          movea("l", imm(BUF + 0x3000, "l"), 2), movea("l", imm(BUF + 0x1000, "l"), 0),
          bf("bfchg", ind(0), 5, 14, 1), bit_i("btst", 7, Dn(7)), bcc("eq", "s3"),
          bf("bfins", d16(4, 0), 6, 16, 3), Label("s3"),
          move("l", Dn(7), Dn(2)), and_("l", imm(0x3c, "l"), 2),
          movem_ld("l", idx(0, 5, "d2", True, 1), "d0-d4/a5"), movea("l", imm(BUF + 0x5000, "l"), 5),
          move("l", imm(PTR, "l"), Dn(3)), movea("l", imm(PTR, "l"), 6)]
    c += [Label("tail"), dbcc("f", 6, "top")]
    return c


def _pnr_loop(n):
    """the point-of-no-return cases in a loop: long MOVEMs to registers
    whose base (and index) register is in the list -- (An) and d16(An)
    loading the base, (An)+ ignoring it, (d8,An,Xn) loading both -- and a
    -(An) store of the base, each reset after; under --xflush-every the
    restarts land between their ICQ instructions"""
    c = setup_regs() + idx_regs()
    c += [move("w", imm(n, "w"), Dn(6)), Label("ptop")]
    for i in range(3):
        c += [movea("l", imm(BUF + 0x5000 + 0x100 * i, "l"), 5), movea("l", imm(BUF + 0x6000, "l"), 4),
              movem_ld("l", ind(5), "d0-d5/d7/a0-a5"), movea("l", imm(BUF + 0x5000, "l"), 5),
              movem_ld("l", d16(0x40, 5), "d0-d5/a1-a3/a5-a6"), movea("l", imm(BUF + 0x5000, "l"), 5),
              movem_ld("l", post(5), "d0-d5/d7/a0-a3/a5-a6"),
              move("l", imm(0x40 + 4 * i, "l"), Dn(1)), movea("l", imm(BUF + 0x5000, "l"), 4),
              movem_ld("l", idx(8, 4, "d1", True, 1), "d0-d5/d7/a0-a4"), movea("l", imm(BUF + 0x5000, "l"), 4),
              move("l", imm(0x40 + 4 * i, "l"), Dn(1)),
              movem_ld("w", fidx(4, "d1", 0x20, xl=True), "d0-d5/d7/a0-a5"),
              movea("l", imm(BUF + 0x5400, "l"), 5), movem_st("l", "d0-d5/d7/a0-a6", pre(5))]
    c += [dbcc("f", 6, "ptop")]
    return c


def t_long_bitfield():
    """byte-wise bitfield read-modify-writes and reads (the field ends in its
    third byte: 16 < offset + width <= 24): 9-13 core uops, two ICQ
    instructions, on (An), d16(An), (d8,An,Xn) and full format"""
    c = setup_regs() + idx_regs()
    eas = [ind(0), d16(0x20, 1), idx(8, 2, "d2", False, 4), fidx(0, "d1", 0x40, xl=True, scale=2)]
    n = 0
    for op in ["bftst", "bfextu", "bfexts", "bfchg", "bfclr", "bfset", "bfins"]:
        for e in eas:
            for o, w in ((0, 17), (3, 20), (7, 17), (5, 19), (1, 23), (6, 18)):
                n += 1
                c += [bf(op, e, o, w, [0, 5, 6, 7][n % 4])]
    return c


def t_long_idx():
    """full-format forms over FLOW_MAX: MOVE with memory-indirect operands
    on both sides, read-modify-writes through them, (An)+ / -(An) beside
    them; DIVU.L -(An) (its An update renamed into the last chunk)"""
    c = setup_regs() + idx_regs()
    pre_ = fidx(6, "d1", bd=0x10, mode="pre", od=0x40, xl=True, scale=1)
    post_ = fidx(6, "d2", bd=0x18, mode="post", od=-0x20, xl=False, scale=2)
    for sz in "bwl":
        c += [move(sz, pre_, post_), move(sz, post_, pre_), add_m(sz, 1, pre_), and_m(sz, 2, post_),
              move(sz, fidx(0, "d2", 0x100, scale=8), post_), move(sz, pre_, pre(3)), move(sz, post(2), post_),
              cmp(sz, pre_, 4)]
        c += idx_regs()
        for x, y in (("d3", "a4"), ("a4", "d2"), ("d2", "d3")):
            c += [move(sz, fidx(6, x, bd=0x40, mode="pre", od=0x10, scale=2),
                       fidx(6, y, bd=0x48, mode="post", od=0x30, scale=4)),
                  move(sz, fidx(0, x, 0x200, scale=2), fidx(6, y, bd=0x50, mode="pre", od=-0x10, scale=1))]
        c += idx_regs()
    for an in range(4):
        c += [move("l", imm(0x3456789, "l"), Dn(5)), move("l", imm(7 + an, "l"), absl(BUF + 0xffc + 0x1000 * an)),
              move("l", imm(0x10003 + an, "l"), absl(BUF + 0xff8 + 0x1000 * an))]
        c += [divl(pre(an), 5, 5, False, False), divl(pre(an), 6, 5, False, False)] + idx_regs()
    return c


def t_prologue():
    """C-style prologue / epilogue pairs around JSR / RTS: movem.l
    d2-d7/a2-a6,-(sp) on entry, movem.l (sp)+,d2-d7/a2-a6 before RTS, the
    body clobbering the saved registers; nested three deep, called from a
    loop (the restored registers are checked at each 68k instruction end)"""
    c = setup_regs()
    c += [movea("l", imm(BUF + 0x7f00, "l"), 7), move("w", imm(9, "w"), Dn(0)), Label("loop"),
          jsr_abs("f1"), bsr("f3", "w"), addq("l", 1, Dn(2)), dbcc("f", 0, "loop"), bra_l("done", "w")]
    body = lambda k: [moveq(k, 2), moveq(-k, 3), move("l", imm(0xdead0000 + k, "l"), Dn(7)),
                      movea("l", imm(BUF + 0x100 * k, "l"), 2), movea("l", imm(0x55aa0000 + k, "l"), 6),
                      move("l", Dn(1), ind(2))]
    c += [Label("f1"), movem_st("l", PRO, pre(7))] + body(1) + [jsr_abs("f2"), movem_ld("l", post(7), PRO), rts()]
    c += [Label("f2"), movem_st("l", "d2-d7/a2-a5", pre(7))] + body(2) + [bsr("f3", "w"),
                                                                           movem_ld("l", post(7), "d2-d7/a2-a5"), rts()]
    c += [Label("f3"), movem_st("l", "d3/a2", pre(7))] + body(3) + [movem_ld("l", post(7), "d3/a2"), rts()]
    c += [Label("done")]
    return c


# ---- slice S6: exceptions, interrupts, RTE, user state; the L1I ----

CNT = LOW + 0x200    # the handlers' counters (abs.W), one longword each
USTK = BUF + 0x7000  # the user stack
def trap(n): return [0x4e40 | (n & 15)]
def rte(): return [0x4e73]
def illegal(): return [0x4afc]
def lw_label(label):
    """a longword holding a label's address (a vector table entry)"""
    return Insn(4, lambda pc, L: [(L[label] >> 16) & 0xffff, L[label] & 0xffff])


def frame_regs(fmt2=False):
    """a handler's record of its frame in d4-d7 (and d2-d3 for format 2): SR,
    PC high / low, format / vector, the format 2 address; word loads only (a
    frame's longwords are at word offsets: the core needs natural alignment)"""
    c = [move("w", ind(7), Dn(4)), move("w", d16(2, 7), Dn(5)), move("w", d16(4, 7), Dn(6)),
         move("w", d16(6, 7), Dn(7))]
    if fmt2:
        c += [move("w", d16(8, 7), Dn(2)), move("w", d16(10, 7), Dn(3))]
    return c


HANDLERS = {
    # vector -> handler label (others: h_rec)
    4: "h_skip", 8: "h_skip", 10: "h_skip", 11: "h_skip", 14: "h_fmterr",
    5: "h_fmt2", 6: "h_fmt2", 7: "h_fmt2",
    25: "h_irq", 26: "h_irq", 27: "h_irq", 28: "h_irq", 29: "h_irq", 30: "h_irq", 31: "h_irq",
    46: "h_nest", 47: "h_super", 45: "h_branchy",
}


def exc_env(body, vbr_reg=0, handlers=None):
    """a program with a vector table (VBR set to it) and the handlers:
      h_rec      records the frame (frame_regs), counts, RTE
      h_fmt2     the same for a format 2 frame (zero divide, CHK, TRAPV / TRAPcc)
      h_skip     a fault whose stacked pc is the instruction's own (illegal,
                 line A / F, privilege): records, steps the stacked pc past a
                 2-byte opword, RTE
      h_fmterr   RTE's format error: as h_skip, then drops the bad frame
                 (8 bytes) under its own after the RTE (bad_frame_pop)
      h_super    TRAP #15: returns in supervisor state (S set in the stacked SR)
      h_nest     TRAP #14: takes TRAP #13 inside the handler, then RTE
      h_branchy  TRAP #13: an xorshift-driven branchy loop in the handler (its
                 branches mispredict while it runs)
      h_irq      an interrupt (autovectors 25-31): counts, RTE
    body: the test's code, run with VBR set and a7 on the supervisor stack"""
    hs = dict(HANDLERS)
    hs.update(handlers or {})
    c = [bra_l("start", "w"), Align(4), Label("vtab")]
    for v in range(256):
        c.append(lw_label(hs.get(v, "h_rec")))
    def cnt(k): return addq("l", 1, absw(CNT + 4 * k))
    c += [Label("h_rec")] + frame_regs() + [cnt(0), rte()]
    c += [Label("h_fmt2")] + frame_regs(True) + [cnt(1), rte()]
    c += [Label("h_skip")] + frame_regs() + [addq("w", 2, d16(4, 7)), cnt(2), rte()]
    c += [Label("h_fmterr")] + frame_regs() + [addq("w", 2, d16(4, 7)), cnt(3), rte()]
    c += [Label("h_super")] + frame_regs() + [ori("w", 0x2000, ind(7)), cnt(4), rte()]
    c += [Label("h_nest")] + frame_regs() + [trap(13), cnt(5), rte()]
    # (xorshift on d0 kept in memory: the handler leaves the interrupted registers alone but d0-d1)
    c += [Label("h_branchy"), move("l", absw(CNT + 0x40), Dn(0)), moveq(7, 1), Label("hb_top")] + xorshift(0, 2)
    c += [bit_i("btst", 2, Dn(0)), bcc("eq", "hb_s"), addq("l", 1, absw(CNT + 0x44)), Label("hb_s"),
          dbcc("f", 1, "hb_top"), move("l", Dn(0), absw(CNT + 0x40)), cnt(6), rte()]
    c += [Label("h_irq"), cnt(7), rte()]
    c += [Label("start"), lea_pc("vtab", vbr_reg), movec_to("a%d" % vbr_reg, "vbr")]
    c += setup_regs() + [move("l", imm(0x13579bdf, "l"), absw(CNT + 0x40))]
    return c + body


def t_exc_trap():
    """TRAP #0-#12 (format 0, the next pc), TRAPV and TRAPcc taken in every
    form (format 2), nested TRAP #14 -> #13, and the not-taken forms"""
    c = []
    for n in range(13):
        c += [moveq(n, 0), trap(n)]
    c += [move_to_ccr(imm(0x02, "w")), trapv(), move_to_ccr(imm(0x00, "w")), trapv()]
    for cond in ("t", "eq", "ne", "cs", "vs", "mi", "lt", "gt"):
        for size in (None, "w", "l"):
            for f in (0x00, 0x04, 0x01, 0x02, 0x08, 0x0a):
                c += [move_to_ccr(imm(f, "w")), trapcc(cond, size)]
    c += [trap(14), moveq(1, 1)]
    return exc_env(c)


def t_exc_zero_div():
    """the zero divide: DIVU.W / DIVS.W (a PLA flow: the back end traps, the
    front end re-runs it through divw), DIVU.L / DIVS.L with a 32-bit
    dividend (PLA: divl) and a 64-bit one (millicode), through Dn, #0, (An),
    (An)+ and -(An) (the update stands), d16(An); C cleared, the other
    flags kept (format 2: the next pc and the instruction's address)"""
    ZB = BUF + 0x6000
    c = [move("l", imm(0, "l"), absl(ZB)), move("l", imm(0, "l"), absl(ZB + 4)), move("l", imm(0, "l"), absl(ZB + 8)),
         movea("l", imm(ZB, "l"), 0), moveq(0, 2)]
    for f in (0x1f, 0x00, 0x0b):
        # (h_fmt2 records the frame's address in d2-d3: d2 is zeroed again before each use)
        c += [moveq(0, 2), move_to_ccr(imm(f, "w")), divu(Dn(2), 1), moveq(0, 2), move_to_ccr(imm(f, "w")), divs(Dn(2), 3),
              move_to_ccr(imm(f, "w")), divu(imm(0, "w"), 4), move_to_ccr(imm(f, "w")), divs(ind(0), 5)]
        c += [movea("l", imm(ZB, "l"), 0), move_to_ccr(imm(f, "w")), divu(post(0), 6),
              movea("l", imm(ZB + 8, "l"), 1), move_to_ccr(imm(f, "w")), divs(pre(1), 7),
              move_to_ccr(imm(f, "w")), divu(d16(4, 0), 1)]
        c += [movea("l", imm(ZB, "l"), 0), moveq(0, 2), move_to_ccr(imm(f, "w")), divl(Dn(2), 1, 1, False, False),
              move_to_ccr(imm(f, "w")), divl(post(0), 3, 4, False, False),
              moveq(0, 2), move_to_ccr(imm(f, "w")), divl(Dn(2), 5, 6, False, True),
              move_to_ccr(imm(f, "w")), divl(ind(0), 7, 1, True, True)]
    # a nonzero divisor after them all still divides
    c += [moveq(7, 2), move("l", imm(1000, "l"), Dn(3)), divu(Dn(2), 3)]
    return exc_env(c)


ILLEGAL_OPS = [0x0a3b, 0x15fa, 0x2bf4, 0x467a, 0x4bc8, 0x5eba, 0x843d, 0x9c7d, 0xb57f, 0xccfd, 0xe5ff]


def t_exc_illegal():
    """ILLEGAL, opwords the flow tables call illegal (raised at decode),
    line A (millicode line_a), unimplemented line F (cpid 0, 4-7: at decode),
    MOVEM with an illegal mode (its mask word a NOP: h_skip returns there)"""
    c = [illegal(), moveq(1, 0)]
    for op in ILLEGAL_OPS:
        c += [[op], moveq(op & 0x7f, 1)]
    for op in (0xa000, 0xa123, 0xaffe, 0xf000, 0xf0ac, 0xf817, 0xfa90, 0xfe00):
        c += [[op], addq("l", 1, Dn(0))]
    # (h_skip returns at a two-word one's second word: a NOP, or a code of the 68040's)
    c += [[0x4849], [0x484f], [0x4e7a, 0x4e71], [0x4e7b, 0x4e71], addq("l", 1, Dn(0))]   # bkpt, movec with no such register
    for dn, v in ((0, 0x01), (3, 0xa5), (7, 0x80)):
        c += [[0x013c | (dn << 9), v], move_from_sr(Dn(5))]                    # btst dn,#imm
    c += [[0x48d8, 0x4e71], [0x4ca0, 0x4e71], addq("l", 1, Dn(0))]   # movem.l <list>,(a0)+ / -(a0),<list>
    return exc_env(c)


def to_user(usp):
    """the user state: USP = usp (MOVE An,USP), then S cleared (ANDI to SR)"""
    return [movea("l", imm(usp, "l"), 6), move_to_usp(6), logic_sr("and", 0xdfff)]


def t_exc_user():
    """user / supervisor round trips with distinct USP and ISP: pushes and
    pops on the user stack, the privileged instructions in user state (each
    a privilege violation, its stacked pc the instruction; 4-byte ones carry
    a NOP as their second word), TRAP #n from user state (format 0 on the
    ISP), TRAP #15 back to supervisor, MOVE USP to read the user stack
    pointer back, RTE to user state through a hand-built frame"""
    c = []
    for k in range(3):
        c += to_user(USTK - 0x100 * k)
        c += [move("l", Dn(1), pre(7)), move("l", Dn(2), pre(7)), move("l", post(7), Dn(3)), addq("l", 4, An(7)),
              lea(d16(-0x20, 7), 7), move("l", An(7), Dn(5))]
        c += [move_from_usp(1), move_to_usp(2), move_from_sr(Dn(1)), move_to_sr(Dn(1)), rte(),
              logic_sr("and", 0x4e71), logic_sr("or", 0x4e71), movec_from("vbr", "d4") [:1] + [0x4e71],
              cpush("ic", "all"), cinv_ic("all"), trap(3), moveq(k, 0)]
        c += [trap(15), move_from_usp(3), move_from_sr(Dn(2)), move("l", An(7), Dn(6))]
    # RTE into user state through a hand-built format 0 frame
    c += [movea("l", imm(USTK - 0x400, "l"), 5), move_to_usp(5), lea_pc("ret_user", 0), move("l", An(0), Dn(0)),
          move("w", imm(0x0000, "w"), pre(7)), move("w", Dn(0), pre(7)), swap(0), move("w", Dn(0), pre(7)),
          move("w", imm(0x0015, "w"), pre(7)), rte(), Label("ret_user"), move("l", An(7), Dn(1)),
          move("l", Dn(1), pre(7)), trap(15), move_from_usp(4)]
    return exc_env(c)


def push_frame(fmt, vec, label, sr, addr=0):
    """a hand-built exception frame on a7 (format fmt, vector vec) returning
    to label with sr: word pushes only (natural alignment)"""
    c = []
    if fmt == 2:
        c += [move("l", imm(addr, "l"), Dn(0)), move("w", Dn(0), pre(7)), swap(0), move("w", Dn(0), pre(7))]
    c += [move("w", imm((fmt << 12) | (vec * 4), "w"), pre(7)), lea_pc(label, 0), move("l", An(0), Dn(0)),
          move("w", Dn(0), pre(7)), swap(0), move("w", Dn(0), pre(7)), move("w", imm(sr, "w"), pre(7))]
    return c


def t_exc_rte():
    """RTE through format 0 and format 2 frames (hand-built, and the
    exceptions' own), the stacked SR's flags and interrupt mask restored, a
    format error (vector 14: an unknown format), stack pointers checked"""
    c = []
    for i, (fmt, sr) in enumerate(((0, 0x2000), (0, 0x2715), (2, 0x2308), (2, 0x201f), (0, 0x2400))):
        c += push_frame(fmt, 9 + i, "rte_%d" % i, sr, 0x12340000 + i) + [rte(), Label("rte_%d" % i),
                                                                          move_from_sr(Dn(1)), move("l", An(7), Dn(2))]
    # format error: format 5 (h_fmterr skips the RTE; the bad frame stays: dropped here)
    c += push_frame(5, 0, "rte_bad", 0x2000) + [rte(), Label("rte_bad"), lea(d16(8, 7), 7), move("l", An(7), Dn(3))]
    c += [moveq(0, 2), divu(Dn(2), 1), trap(1), move("l", An(7), Dn(4))]
    return exc_env(c)


def show_stacks():
    """USP, ISP, MSP, SR and A7 through D7"""
    c = []
    for ctl in ("usp", "isp", "msp"):
        c += [movec_from(ctl, "d7")]
    return c + [move_from_sr(Dn(7)), move("l", An(7), Dn(7))]


def t_exc_master():
    """the master stack (M = 1): entered and left by every SR write (MOVE Dn /
    #imm / (An), ORI, ANDI, EORI), traps on it (one frame, M kept), from user
    state with M = 1 too, RTE to it, and RTE of hand-built throwaway frames
    (format 1) that lead to a frame on the master or the interrupt stack"""
    MSTK = BUF + 0x7000
    c = [move("l", imm(MSTK, "l"), Dn(0)), movec_to("d0", "msp")]
    for on, off in (([move("w", imm(0x3704, "w"), Dn(1)), move_to_sr(Dn(1))], [move("w", imm(0x2700, "w"), Dn(1)), move_to_sr(Dn(1))]),
                    ([move_to_sr(imm(0x3011, "w"))], [move_to_sr(imm(0x2010, "w"))]),
                    ([logic_sr("or", 0x1000)], [logic_sr("and", 0xefff)]),
                    ([logic_sr("eor", 0x1000)], [logic_sr("eor", 0x1000)]),
                    ([move("w", imm(0x3300, "w"), absw(CNT + 0x60)), move_to_sr(absw(CNT + 0x60))],
                     [move("w", imm(0x2300, "w"), absw(CNT + 0x60)), move_to_sr(absw(CNT + 0x60))])):
        c += on + [move("l", Dn(2), pre(7))] + show_stacks() + [trap(2), trapcc("t"), illegal(), move("l", post(7), Dn(3))]
        c += show_stacks() + off + [move("l", Dn(3), pre(7)), trap(3), move("l", post(7), Dn(4))] + show_stacks()
    # user state with M = 1: traps go to the master stack
    c += [movea("l", imm(USTK, "l"), 6), move_to_usp(6), move_to_sr(imm(0x1004, "w")), move("l", Dn(1), pre(7)), trap(4),
          move("l", post(7), Dn(2)), trap(15)] + show_stacks()
    # RTE from the interrupt stack to the master stack and back
    for i, (sr1, sr2, fmt) in enumerate(((0x3700, 0x2715, 0), (0x3300, 0x3000, 2), (0x2300, 0x3104, 0))):
        c += [move_to_sr(imm(0x2700 | (sr1 & 0x1000), "w"))] + push_frame(fmt, 9, "xm_%d" % i, sr2, 0x1234567)
        c += [move_to_sr(imm(0x2700, "w"))] + push_frame(1, 26, "xm_bad", sr1) + [rte(), Label("xm_%d" % i)] + show_stacks()
    c += [move_to_sr(imm(0x2700, "w")), bra_l("xm_end", "w"), Label("xm_bad"), illegal(), Label("xm_end")]
    return exc_env(c)


def t_irq_master():
    """interrupts with M = 1 (a frame on the master stack and a throwaway one
    on the interrupt stack), in supervisor and in user state"""
    def work(n, lab):
        return [move("w", imm(n, "w"), Dn(6)), Label(lab), add("l", Dn(0), 1), move("l", Dn(1), pre(7)),
                move("l", post(7), Dn(2)), dbcc("f", 6, lab)]
    c = [move("l", imm(BUF + 0x7000, "l"), Dn(0)), movec_to("d0", "msp"), movea("l", imm(USTK, "l"), 6), move_to_usp(6),
         move_to_sr(imm(0x3000, "w"))] + work(90, "ms") + show_stacks()
    c += [move_to_sr(imm(0x1000, "w"))] + work(90, "mu") + [trap(15)] + show_stacks()
    c += [move_to_sr(imm(0x2000, "w"))] + work(40, "is") + show_stacks()
    return exc_env(c)


def trace_body(p, user=False):
    """code to trace, labels prefixed p: flows, routines, traps, a zero
    divide, calls and returns, branches that mispredict"""
    TB = BUF + 0x6800
    c = [movea("l", imm(TB, "l"), 0), moveq(3, 1), move("l", Dn(1), post(0)), move("l", pre(0), Dn(2)), nop(),
         addq("l", 5, ind(0)), bcc("t", p + "a"), moveq(1, 3), Label(p + "a"), bcc("eq", p + "b", "w"), Label(p + "b"),
         bcc("ne", p + "c"), nop(), Label(p + "c")]
    # calls and returns, a jump to the next instruction
    c += [bsr(p + "s", "w"), jsr_pc(p + "s"), jmp_pc(p + "d"), Label(p + "s"), addq("l", 1, Dn(3)), rts(), Label(p + "d"),
          bcc("t", p + "e", "w"), Label(p + "e")]
    # traps (not traced), taken and not
    c += [trap(1), trap(14), move_to_ccr(imm(0x02, "w")), trapv(), move_to_ccr(imm(0x00, "w")), trapv(), trapcc("t"), trapcc("f"),
          illegal(), moveq(4, 1), moveq(9, 2), chk("w", Dn(1), 2), chk("w", Dn(2), 1),
          moveq(0, 2), divu(Dn(2), 1), divl(Dn(2), 1, 4, False, True), moveq(7, 2), divu(Dn(2), 1)]
    # routines: a bitfield on memory, CAS, an FPU branch taken and not
    c += [bf("bfins", ind(0), 3, 30, 1), chk2("w", ind(0), 1, False), nop(), [0xf280, 0x0000]]
    c += [cas("l", 1, 2, ind(0))]
    # a loop of branches on xorshift bits
    c += [move("l", imm(0x2545f491, "l"), Dn(0)), moveq(14, 4), Label(p + "l")] + xorshift(0, 5)
    c += [bit_i("btst", 3, Dn(0)), bcc("eq", p + "m"), addq("l", 1, Dn(3)), Label(p + "m"), bit_i("btst", 9, Dn(0)),
          bcc("ne", p + "n"), move_from_ccr(Dn(5)), Label(p + "n"), dbcc("f", 4, p + "l")]
    if not user:
        c += [move_to_usp(0), movec_from("usp", "d5"), movec_to("d5", "usp"), move_from_sr(Dn(5)), logic_sr("or", 0x0001),
              pflush("a")]
    return c


def t_trace(stop=True):
    """trace: T1 (every instruction), T0 (changes of flow and what
    synchronizes the pipeline), T1 in user state, both bits; an instruction
    that sets T is not traced, one that clears it is, one that took an
    exception is not; a traced STOP does not stop.  h_trc adds the frame's
    address and pc into d7, its SR in d6"""
    c = []
    for i, t in enumerate((0xa000, 0x6000, 0xe000)):
        c += [move_to_sr(imm(t, "w"))] + trace_body("t%d" % i) + [move_to_sr(imm(0x2000, "w")), nop(), move("l", Dn(7), Dn(5))]
        c += [logic_sr("or", t & 0xc000), moveq(1, 1), logic_sr("and", 0x3fff), moveq(2, 1)]
        c += [move("w", imm(t, "w"), Dn(1)), move_to_sr(Dn(1)), nop(), moveq(1, 1), logic_sr("eor", t & 0xc000), nop()]
    for i, t in enumerate((0x8000, 0x4000)):
        c += [movea("l", imm(USTK, "l"), 6), move_to_usp(6), move_to_sr(imm(t, "w"))] + trace_body("u%d" % i, True)
        c += [trap(15), move_to_sr(imm(0x2000, "w")), nop()]
    if stop:
        c += [move_to_sr(imm(0xa000, "w")), moveq(1, 1), [0x4e72, 0x2700], moveq(2, 1), move_to_sr(imm(0xa000, "w")),
              [0x4e72, 0xa700], moveq(3, 1), move_to_sr(imm(0x2700, "w")), moveq(4, 1)]
    # RTE of an access fault's frame with SSW.CT: a trace exception, the
    # frame's EA its address; to supervisor, user and traced state; without CT
    c += [movea("l", imm(USTK, "l"), 6), move_to_usp(6)]
    for i, (sr, ssw) in enumerate(((0x2700, 0x2000), (0x2015, 0x0000), (0x0004, 0x2000), (0x2700, 0x2505), (0xa000, 0x2000))):
        lab = "ct%d" % i
        c += push_frame(0, 0, lab, sr) + [lea(d16(-52, 7), 7), move("l", d16(52, 7), ind(7)), move("l", d16(56, 7), d16(4, 7)),
                                          move("w", imm(0x7008, "w"), d16(6, 7)), move("l", imm(0x12345678 + i, "l"), d16(8, 7)),
                                          move("w", imm(ssw, "w"), d16(12, 7)), rte(), Label(lab), moveq(i, 1), nop(), trap(15),
                                          move_to_sr(imm(0x2000, "w")), move("l", An(7), Dn(5))]
    env = exc_env([], handlers={9: "h_trc"})
    k = [i for i, x in enumerate(env) if isinstance(x, Label) and x.name == "start"][0]
    h = [Label("h_trc"), add("l", d16(8, 7), 7), add("l", d16(2, 7), 7), move("w", ind(7), Dn(6)),
         move("w", d16(6, 7), absw(CNT + 0x64)), addq("l", 1, absw(CNT + 0x68)), rte()]
    return env[:k] + h + env[k:] + c


def t_addr_error():
    """address errors: every jump to an odd pc (vector 3, format 2: the
    instruction's pc and the target less its low bit), conditional ones not
    taken too, with nothing of the instruction done (A7, Dn, CCR); twice
    each, and traced.  h_aerr returns to the address in a5"""
    ODD = CNT + 0x70                    # a longword that holds an odd address
    push = lambda v, sz: [move(sz, imm(v, sz), pre(7))]
    pop = lambda n: [lea(d16(n, 7), 7)]
    cases = [
        ("bra", [], [0x6000, 0x0101], []), ("bral", [], [0x60ff, 0x0000, 0x0101], []), ("bras", [], [0x6011], []),
        ("beq", [move_to_ccr(imm(0, "w"))], [0x6700, 0x0101], []), ("beqt", [move_to_ccr(imm(4, "w"))], [0x6700, 0xff01], []),
        ("bsr", [], [0x6100, 0x0101], []), ("dbf", [moveq(3, 0)], [0x51c8, 0x0101], []), ("dbf0", [moveq(0, 0)], [0x51c8, 0x0101], []),
        ("dbt", [moveq(3, 0)], [0x50c8, 0x0101], []), ("dbeq", [move_to_ccr(imm(4, "w"))], [0x57c8, 0x0101], []),
        ("jmp", [], [0x4ed0], []), ("jmpd", [], [0x4ee8, 0x0010], []), ("jmpl", [], [0x4ef9, 0x0008, 0x0013], []),
        ("jsr", [], [0x4e90], []), ("jsrd", [], [0x4ea8, 0xfff0], []),
        ("jmpi", [], [0x4ef1, 0x0151], []), ("jsri", [], [0x4eb1, 0x0151], []),
        ("rts", push(0x12345, "l"), [0x4e75], pop(4)), ("rtd", push(0x12347, "l"), [0x4e74, 0x0010], pop(4)),
        ("rtr", push(0x12349, "l") + push(0x001f, "w"), [0x4e77], pop(6)),
        ("rte0", push(0x0010, "w") + push(0x1234b, "l") + push(0x2015, "w"), [0x4e73], pop(8)),
        ("rte2", push(0, "l") + push(0x2010, "w") + push(0x1234d, "l") + push(0x0015, "w"), [0x4e73], pop(12)),
        ("fbt", [], [0xf28f, 0x0101], []), ("fbf", [], [0xf2c0, 0x0000, 0x0101], []),
        # a signaling condition on a NaN: the address error comes first, no BSUN
        ("fbsf", [fop_ea(FP_TST, "d", fpimm("d", 0x7ff8000000000000), 0)], [0xf290, 0x0101], [fmovem_ctl(["sr"], True, Dn(7))]),
        ("fbst", [], [0xf2df, 0x0000, 0x0101], [fmovem_ctl(["sr"], True, Dn(7))]),
        ("fdbf", [moveq(3, 0)], [0xf248, 0x0000, 0x0101], []), ("fdbt", [moveq(3, 0)], [0xf248, 0x000f, 0x0101], [])]
    c = [move("l", imm(0x81235, "l"), absl(ODD))]
    for sr in (0x2000, 0xa000, 0x2000):
        c += [move_to_sr(imm(sr, "w"))]
        for name, setup, insn, post_ in cases:
            lab = "ae_%s_%d" % (name, len(c))
            c += [movea("l", imm(0x81001, "l"), 0), movea("l", imm(ODD, "l"), 1), lea_pc(lab, 5)] + setup
            c += [insn, moveq(99, 3), Label(lab)] + post_ + [move_from_sr(Dn(4)), move("l", An(7), Dn(5)), move("l", Dn(0), Dn(6))]
    c += [move_to_sr(imm(0x2000, "w"))]
    env = exc_env([], handlers={3: "h_aerr", 9: "h_trc"})
    k = [i for i, x in enumerate(env) if isinstance(x, Label) and x.name == "start"][0]
    h = [Label("h_aerr"), move("l", d16(2, 7), Dn(1)), move("l", d16(8, 7), Dn(2)), move("w", d16(6, 7), Dn(3)),
         move("l", An(5), d16(2, 7)), addq("l", 1, absw(CNT + 0x6c)), rte(),
         Label("h_trc"), add("l", d16(8, 7), 7), add("l", d16(2, 7), 7), rte()]
    return env[:k] + h + env[k:] + c


def t_exc_mispredict():
    """TRAP #13's handler runs an xorshift-driven branchy loop: its branches
    mispredict while the exception is in flight (restarts inside a handler,
    and inside the exception routine's predicted exit)"""
    c = [move("w", imm(40, "w"), Dn(3)), Label("em_top"), trap(13), move("l", absw(CNT + 0x40), Dn(1)),
         bit_i("btst", 1, Dn(1)), bcc("eq", "em_s"), trap(2), Label("em_s"), dbcc("f", 3, "em_top")]
    return exc_env(c)


def t_irq_mask():
    """interrupts (--irq-every, level 3): taken with the mask at 0 and 2,
    held off with the mask at 3 and 7 (taken once it drops); a loop of ALU
    work and a few millicode instructions under each mask"""
    def work(n, lab):
        return [move("w", imm(n, "w"), Dn(6)), Label(lab), add("l", Dn(0), 1), eor("l", 1, Dn(2)),
                move_from_sr(Dn(3)), moveq(5, 4), dbcc("f", 6, lab)]
    c = []
    for k, m in enumerate((0x2700, 0x2000, 0x2300, 0x2200, 0x2700, 0x2000)):
        c += [move_to_sr(imm(m, "w"))] + work(60, "w%d" % k) + [move("l", absw(CNT + 4 * 7), Dn(7))]
    return exc_env(c)


def t_irq_long():
    """interrupts at a high rate (--irq-every 9, every level 1-6) over long
    flows (16-register MOVEMs, byte-wise bitfields) and millicode routines
    (DIVU.L 64-bit, bitfields with Dn offsets, MOVE to SR): never inside an
    instruction, and every long flow still completes"""
    c = [move_to_sr(imm(0x2000, "w")), move("w", imm(60, "w"), Dn(6)), Label("il_top"),
         movea("l", imm(BUF + 0x1000, "l"), 5), movem_st("l", "d0-d7/a0-a6", ind(5)), movem_ld("l", ind(5), "d0-d5/a0-a4"),
         movea("l", imm(BUF + 0x1000, "l"), 5), movea("l", imm(BUF + 0x1100, "l"), 0),
         bf("bfchg", ind(0), 5, 14, 1), moveq(3, 2), moveq(9, 3), bf_r("bfextu", Dn(1), 2, 3, 4),
         move("l", imm(0x12345, "l"), Dn(0)), moveq(0, 1), move("l", imm(77, "l"), Dn(2)),
         divl(Dn(2), 0, 1, False, True), move_to_sr(imm(0x2000, "w")), move_to_sr(imm(0x2000, "w")),
         movea("l", imm(BUF + 0x5000, "l"), 7), dbcc("f", 6, "il_top"), move("l", absw(CNT + 4 * 7), Dn(7))]
    return exc_env(c)


SMC_FORMS = [
    lambda k: [0x7e00 | (k & 0x7f), 0x4e71, 0x4e71, 0x4e75],   # moveq #k,d7 ; nop ; nop ; rts
    lambda k: [0x3e3c, k & 0xffff, 0x4e71, 0x4e75],             # move.w #k,d7 (4 bytes) ; nop ; rts
    lambda k: [0x6002, 0x4afc, 0x7e00 | (k & 0x7f), 0x4e75],   # bra.b +2 (over an ILLEGAL) ; moveq #k,d7 ; rts
]


def t_smc():
    """self-modifying code under the 68040's contract: a routine rewritten
    (word stores) into another of three forms -- a different first
    instruction's length and branch class each time, so its predecode
    changes too -- then the D-cache pushed and the I-cache invalidated
    (CPUSH of both, or CPUSH of the D-cache then CINV of the I-cache) by
    line, page and all, and the new code run.  Each way several times, so
    the old code is in the L1I (and its predecode) first"""
    c = [bra_l("smc_go", "w"), Align(16), Label("smc_fn"), [0x4e71, 0x4e71, 0x4e71, 0x4e75], Align(16),
         Label("smc_go")]
    k = 1
    for scope in ("line", "page", "all"):
        for how in ("cpush", "dc+cinv"):
            for rep in range(3):
                c += [bsr("smc_fn", "w"), move("l", Dn(7), absw(CNT + 0x80 + 4 * (k % 16))), lea_pc("smc_fn", 0)]
                for i, w in enumerate(SMC_FORMS[k % 3](k)):
                    c += [move("w", imm(w, "w"), d16(2 * i, 0))]
                if how == "cpush":
                    c += [cpush("bc", scope)]
                else:
                    c += [cpush("dc", scope), cinv_ic(scope)]
                c += [bsr("smc_fn", "w"), move("l", Dn(7), Dn(k % 7))]
                k += 1
    return exc_env(c)


def t_smc_l2(p8k=False):
    """FETCH-L2: code written by stores, then run, with fetch filling through
    the L2 (which takes a line dirty in the L1D from the L1D, at the colour it
    records): TC.E clear -- fresh lines written and called with no CPUSH (an
    L1I miss); lines rewritten after running, with CPUSH of both caches and
    with CPUSH of the D-cache then CINV of the I-cache (by line); lines in the
    L1I rewritten through a noncachable DTT1 with no CINV (the L2 drops the
    L1I line before an uncached store writes around it).  TC.E set: code in
    region 0x40 (VA page k -> ACC_PA + k * page: another L1D colour than the
    PA) written through its translated VA, pushed by PA (CPUSHL, the PA in
    an address register: it misses the L1D line, which is at the VA's colour;
    the fill still takes it), and called at the VA; then rewritten and
    pushed again"""
    pg = 0x2000 if p8k else 0x1000
    tcv = 0xc000 if p8k else 0x8000
    def routine(k): return moveq(k, 0) + add("l", Dn(0), 1) + rts()
    def write(base_an, ws): return [move("w", imm(w, "w"), d16(2 * i, base_an)) for i, w in enumerate(ws)]
    c = setup_regs() + [moveq(0, 1)]
    S = BUF + 0x4000
    # fresh lines, no CPUSH
    for k in range(4):
        c += [movea("l", imm(S + 0x40 * k, "l"), 2)] + write(2, routine(k + 1)) + [jsr(ind(2))]
    # rewritten after running: CPUSH of both caches; CPUSH D then CINV I
    for k, how in enumerate(("bc", "dc+ic", "bc", "dc+ic")):
        c += [movea("l", imm(S + 0x40 * k, "l"), 0)] + write(0, routine(10 + k))
        c += [cpush("bc", "line")] if how == "bc" else [cpush("dc", "line"), cinv_ic("line")]
        c += [jsr(ind(0))]
    # lines in the L1I rewritten through a noncachable DTT1 (region 0x00, CM
    # 10), no CINV
    c += [move("l", imm(0x0000c040, "l"), Dn(3)), movec_to("d3", "dtt1")]
    for k in range(2):
        c += [movea("l", imm(S + 0x40 * k, "l"), 2)] + write(2, routine(20 + k)) + [jsr(ind(2))]
    c += [moveq(0, 3), movec_to("d3", "dtt1")]
    # TC.E set: region 0x40 translated, another colour than its PA
    ROOT, PT40, PG40 = 0xc0000, 0xc0a00, 0xc0c00
    good = {ROOT + 4 * 0x20: PT40 | 2, PT40: PG40 | 2}
    for k in range(4):
        good[PG40 + 4 * k] = (ACC_PA + k * pg) | 0x21
    c += acc_mmu_on(good, tcv)
    for k in range(3):
        va, pa = ACC_V + k * pg + 0x100, ACC_PA + k * pg + 0x100
        c += [movea("l", imm(va, "l"), 2), movea("l", imm(pa, "l"), 0)] + write(2, routine(30 + k)) + [jsr(ind(2))]
        c += write(2, routine(40 + k)) + [cpush("bc", "line"), jsr(ind(2))]
    c += [moveq(0, 0)] + [movec_to("d0", ctl) for ctl in ("tc", "dtt0", "itt0", "urp", "srp")] + aregs()
    return c


def t_cpush_pa(p8k=False):
    """CPUSH / CINV of the D-cache by PA when the L1D holds the line at
    another colour (the VA-indexed L1D): region 0x40 translated (VA page k ->
    ACC_PA + k * page, another colour than the PA), a longword stored through
    the VA (copyback: dirty at the VA's colour), then CPUSHL, CINVL, CPUSHP or
    CINVP of the D-cache with the PA in A0 (which misses the L1D's own index
    for the PA).  Then DTT1 maps region 0x00 noncachable and each PA is read
    around the L1D: q800sim has no caches, so every value must be the stored
    one (the push must have reached the L2 / memory; a CINV that the L2
    probes out at the other colour writes the dirty copy back, as the same
    colour's never does -- the checker takes the RTL's memory for a dropped
    dirty line, so either agrees with the reference).  Also a second line at
    the PA's own colour (a clean line of another address there) is left
    alone.  With 8 KB pages (p8k) the page ops also store a line in the
    page's second 4 KB (+0x1130, read into d1 / d2): the 68040's page is
    TC.P's, so CPUSHP / CINVP must cover it too"""
    pg = 0x2000 if p8k else 0x1000
    tcv = 0xc000 if p8k else 0x8000
    c = setup_regs()
    ROOT, PT40, PG40 = 0xc0000, 0xc0a00, 0xc0c00
    good = {ROOT + 4 * 0x20: PT40 | 2, PT40: PG40 | 2}
    # (VA page k -> PA page k + 5: bits 15:12, the 64 KB L1D's colour, differ)
    for k in range(4):
        good[PG40 + 4 * k] = (ACC_PA + (k + 5) * pg) | 0x21
    c += acc_mmu_on(good, tcv)
    ops = (cpush("dc", "line"), cinv("dc", "line"), cpush("dc", "page"), cinv("dc", "page"))
    for k, op in enumerate(ops):
        va, pa = ACC_V + k * pg + 0x130, ACC_PA + (k + 5) * pg + 0x130
        c += [movea("l", imm(va, "l"), 2), movea("l", imm(pa, "l"), 0),
              move("l", imm(0x5a000000 + 0x1111 * (k + 1), "l"), ind(2))]
        if p8k and k >= 2:
            c += [move("l", imm(0x6b000000 + 0x1111 * (k + 1), "l"), d16(0x1000, 2))]
        c += [op]
    c += [move("l", imm(0x0000c040, "l"), Dn(3)), movec_to("d3", "dtt1")]
    for k in range(4):
        c += [movea("l", imm(ACC_PA + (k + 5) * pg + 0x130, "l"), 0), move("l", ind(0), Dn(4 + k))]
        if p8k and k >= 2:
            c += [move("l", d16(0x1000, 0), Dn(k - 1))]
    c += [moveq(0, 3), movec_to("d3", "dtt1")]
    c += [moveq(0, 0)] + [movec_to("d0", ctl) for ctl in ("tc", "dtt0", "itt0", "urp", "srp")] + aregs()
    return c


def t_line_cross():
    """instructions that straddle 16-byte L1I lines (abs.L / #imm.L and
    full-format operands at every parcel offset), in a loop: their predecode
    is incomplete where the length reaches the next line"""
    c = [move("w", imm(20, "w"), Dn(6)), Label("lc_top")]
    for k in range(8):
        c += [[0x4e71] * k, move("l", imm(0x01020304 * (k + 1), "l"), absl(BUF + 0x40 * k)),
              add("l", absl(BUF + 0x40 * k), k % 5), movea("l", imm(BUF, "l"), 0),
              move("l", fidx(0, "d0", bd=0x100, mode="none", xl=True), Dn(1))]
        c += [moveq(0, 0)]
    c += [dbcc("f", 6, "lc_top")]
    return c


def t_pd_incomplete():
    """full-format index operands whose bd / od words reach past the line:
    the predecoded length is incomplete there (the full decode finds it)"""
    c = setup_regs() + [move("w", imm(30, "w"), Dn(6)), Label("pi_top"), moveq(0, 0),
                        movea("l", imm(PTR, "l"), 2)]
    for k in range(8):
        c += [[0x4e71] * (k % 4), move("l", fidx(2, "d0", bd=0x10, mode="pre", od=4, bdsz=32, odsz=32), Dn(1)),
              lea(fidx(2, "d0", bd=0x12345, mode="none", bdsz=32), 3)]
    c += [dbcc("f", 6, "pi_top")]
    return c


def t_pd_move_full():
    """MOVEs whose source is a full-format indexed EA, the destination d16(An):
    a MOVE's source extension words come first, so the length decoder
    (ild68k.vh) must find the source's index word right after the opword,
    not in the last word (the destination's displacement).  At every parcel
    of a line"""
    c = setup_regs() + [move("w", imm(30, "w"), Dn(6)), Label("pm_top"), moveq(0, 0),
                        movea("l", imm(PTR, "l"), 2), movea("l", imm(PTR, "l"), 3)]
    for k in range(8):
        c += [[0x4e71] * (k % 4), move("b", fidx(2, "d0", bd=0x10, mode="none", bdsz=16), d16(8, 3)),
              move("w", fidx(2, "d0", bd=0x20, mode="none", bdsz=32), d16(-6, 3))]
    c += [dbcc("f", 6, "pm_top")]
    return c


def t_icache_thrash():
    """a loop over more code than the L1I holds (6 KB of straight-line code
    and branches, 4 KB 4-way): every line misses again on each pass"""
    c = setup_regs() + [move("w", imm(4, "w"), Dn(6)), Label("th_top")]
    for k in range(384):
        c += [add("l", Dn(k % 5), (k + 1) % 5), eor("l", (k + 3) % 5, Dn((k + 4) % 5)),
              bra_l("th_%d" % k), [0x4afc] * 3, Label("th_%d" % k)]
    c += [dbcc("f", 6, "th_top")]
    return c



# ---- W5: the access-fault assist ----

ACC_V = 0x40000000   # region 0x40: translated (no TTR), page k -> PA ACC_PA + k * page
ACC_PA = 0xa0000     # (data(): a pattern)
FIXL = LOW + 0x400   # the handler's fix list (abs.W): n - 1, then (descriptor address, good value) pairs


def acc_handler():
    """h_acc (vector 2, a format 7 frame): records the frame in registers --
    d5 = EA, d6 = format / vector << 16 | SSW, d7 = FA -- adds its 30 words
    into CNT + 0x50 and counts in CNT + 0x4c (so every slot, the zero ones
    included, reaches the checker's compares), rewrites every descriptor on
    the fix list with its good value, PFLUSHA, RTE: the faulting instruction
    restarts.  d0-d1 / a0-a1 are kept"""
    return [Label("h_acc"), movem_st("l", "d0-d1/a0-a1", pre(7)),
            move("l", d16(16 + 8, 7), Dn(5)), move("w", d16(16 + 6, 7), Dn(6)), swap(6), move("w", d16(16 + 12, 7), Dn(6)),
            move("l", d16(16 + 20, 7), Dn(7)),
            lea(d16(16, 7), 0), moveq(29, 0), moveq(0, 1), Label("ha_sum"), add("w", post(0), 1), dbcc("f", 0, "ha_sum"),
            add_m("l", 1, absw(CNT + 0x50)), addq("l", 1, absw(CNT + 0x4c)),
            movea("w", imm(FIXL + 4, "w"), 0), move("l", absw(FIXL), Dn(0)), Label("ha_fix"),
            movea("l", post(0), 1), move("l", post(0), ind(1)), dbcc("f", 0, "ha_fix"),
            pflush("a"), movem_ld("l", post(7), "d0-d1/a0-a1"), rte()]


def exc_env_acc(body):
    """exc_env with h_acc (acc_handler) at vector 2"""
    env = exc_env([], handlers={2: "h_acc"})
    for i, x in enumerate(env):
        if isinstance(x, Label) and x.name == "start":
            return env[:i] + acc_handler() + env[i:] + body
    raise ValueError("no start label")


def acc_mmu_on(good, tcv):
    """ITT0 / DTT0 over region 0x00, the descriptors in good (and the fix
    list from them), URP = SRP = 0xc0000, TC = tcv"""
    c = [move("l", imm(0x0000c020, "l"), Dn(1)), movec_to("d1", "dtt0"), move("l", imm(0x0000c000, "l"), Dn(1)),
         movec_to("d1", "itt0")]
    c += _stores(good)
    fl = sorted(good.items())
    c += [move("l", imm(len(fl) - 1, "l"), absw(FIXL))]
    for i, (a, v) in enumerate(fl):
        c += [move("l", imm(a, "l"), absw(FIXL + 4 + 8 * i)), move("l", imm(v, "l"), absw(FIXL + 8 + 8 * i))]
    return c + [movea("l", imm(0xc0000, "l"), 4), movec_to("a4", "urp"), movec_to("a4", "srp"),
                move("l", imm(tcv, "l"), Dn(1)), movec_to("d1", "tc")]


def t_acc_fault(p8k=False):
    """W5: guest access faults at the ROB head become the access-fault
    assist: the fault CSRs, then `exception` with vector 2 (format 7) at
    the faulting instruction's pc.  h_acc (acc_handler) records the frame
    (SSW, FA, EA, all 30 words), maps the page back (the fix list), PFLUSHA,
    RTE: the instruction restarts and completes.  Code, stack, vectors and
    the tables are under ITT0 / DTT0 (region 0x00); region 0x40 is
    translated: 4K pages (or TC.P 8K, p8k) at ACC_PA.  Each case breaks a
    descriptor (invalid, W on the page or the pointer, S on the page, an
    invalid pointer or root), PFLUSHA, then the access:
      - PLA flows: loads and stores .B / .W / .L, (An)+ / -(An), RMW (the
        load faults, or the store on a W page)
      - MOVEM: to memory faulting on its first page, on a later page in its
        first ICQ instruction, in its second ICQ instruction (the first
        retired), -(An); from memory on a later page (no register changes)
      - millicode: MOVES under SFC / DFC 1, 2, 3, 5, 6 (the SSW's TM), MOVE
        to CCR / SR from memory, a register-operand bitfield read across two
        pages, DIVU.L 64-bit, a memory-indirect pointer's load (a fault
        inside a call); immediate bitfields (byte-wise long flows) across two
        pages, reads and writes (BFSET, BFINS: the stores before the fault
        commit; BFCHG checks both pages first)
      - user state: an S-only page, a W page, an invalid page (TM 1)
    and the areas are read back at the end"""
    pg = 0x2000 if p8k else 0x1000
    tcv = 0xc000 if p8k else 0x8000
    ROOT, PT40, PG40, PG40B = 0xc0000, 0xc0a00, 0xc0c00, 0xc0e00
    CB = 0x21
    good = {ROOT + 4 * 0x20: PT40 | 2, PT40: PG40 | 2, PT40 + 4: PG40B | 2}
    for k in range(8):
        good[PG40 + 4 * k] = (ACC_PA + k * pg) | CB
    for k in range(2):
        good[PG40B + 4 * k] = (ACC_PA + k * pg) | CB
    va = lambda k, off=0: ACC_V + pg * k + off
    vb = lambda k, off=0: ACC_V + 0x40000 + pg * k + off
    def brk(addr, v):
        return [move("l", imm(v, "l"), absl(addr)), pflush("a")]
    def pgd(k): return PG40 + 4 * k
    a2 = [movea("l", imm(va(1), "l"), 2)]
    c = acc_mmu_on(good, tcv) + dpat()
    c += [movea("l", imm(va(3), "l"), 3)]
    # PLA loads from an invalid page
    c += a2
    for i, (sz, ea) in enumerate((("b", ind(2)), ("w", d16(2, 2)), ("l", d16(4, 2)), ("l", post(2)), ("w", pre(2)))):
        c += brk(pgd(1), 0) + [move(sz, ea, Dn(i % 5))]
    # PLA stores to an invalid page, then to a W page
    for bad in (0, good[pgd(1)] | 4):
        c += a2
        for i, (sz, ea) in enumerate((("b", d16(1, 2)), ("w", d16(6, 2)), ("l", d16(8, 2)), ("l", post(2)), ("w", pre(2)))):
            c += brk(pgd(1), bad) + [move(sz, Dn(i % 5), ea)]
    # read-modify-write: the load faults (invalid) / the store faults (W)
    c += a2
    for bad in (0, good[pgd(1)] | 4):
        c += brk(pgd(1), bad) + [add_m("l", 1, d16(0x10, 2))]
        c += brk(pgd(1), bad) + [addq("w", 3, d16(0x16, 2))]
        c += brk(pgd(1), bad) + [not_("b", d16(0x19, 2))]
        c += brk(pgd(1), bad) + [move("l", d16(0x20, 3), d16(0x24, 2))]
    # a W pointer (the page writable: the MMUSR's W would be 0), an invalid
    # pointer, an invalid root
    c += [movea("l", imm(vb(1), "l"), 4)]
    c += brk(PT40 + 4, good[PT40 + 4] | 4) + [move("l", Dn(1), d16(0x30, 4))]
    c += brk(PT40 + 4, 0) + [move("l", d16(0x30, 4), Dn(2))]
    c += brk(ROOT + 4 * 0x20, 0) + [move("w", d16(0x40, 2), Dn(3))]
    c += brk(ROOT + 4 * 0x20, 0) + [move("b", Dn(3), d16(0x41, 4))]
    # the supervisor reads an S page without a fault
    c += brk(pgd(1), good[pgd(1)] | 0x80) + [move("l", d16(0x50, 2), Dn(4))]
    # MOVEM to memory: first page, a later page in its first ICQ instruction,
    # in its second (6 stores an ICQ instruction), .W on a W page, -(An);
    # from memory: a later page (.L and .W)
    mv = "d0-d7/a4-a6"
    c += [movea("l", imm(vb(0), "l"), 4)]
    c += brk(pgd(3), 0) + [movea("l", imm(va(3), "l"), 3), movem_st("l", mv, ind(3))]
    c += brk(pgd(3), 0) + [movea("l", imm(va(3, -8), "l"), 3), movem_st("l", mv, ind(3))]
    c += brk(pgd(3), 0) + [movea("l", imm(va(3, -0x20), "l"), 3), movem_st("l", mv, ind(3))]
    c += brk(pgd(3), good[pgd(3)] | 4) + [movea("l", imm(va(3, -0xc), "l"), 3), movem_st("w", mv, ind(3))]
    c += brk(pgd(2), 0) + [movea("l", imm(va(3, 0xc), "l"), 3), movem_st("l", mv, pre(3))]
    c += brk(pgd(3), 0) + [movea("l", imm(va(3, -8), "l"), 3), movem_ld("l", ind(3), "d0-d4/a4-a6")]
    c += brk(pgd(3), 0) + [movea("l", imm(va(3, -6), "l"), 3), movem_ld("w", ind(3), "d0-d4/a4-a6")]
    c += [movea("l", imm(va(3, -0x20), "l"), 3), movem_ld("l", ind(3), "d0-d4/a4-a6")]
    # MOVES under SFC / DFC (the SSW's TM is the FC)
    c += [movea("l", imm(va(4), "l"), 2)]
    for i, fc in enumerate((1, 2, 3, 5, 6)):
        r = "d%d" % (1 + i % 4)
        c += [moveq(fc, 0), movec_to("d0", "sfc"), movec_to("d0", "dfc")]
        c += brk(pgd(4), 0) + [moves("l", d16(4 * i, 2), r, False)]
        c += brk(pgd(4), 0) + [moves("w", d16(0x40 + 2 * i, 2), r, True)]
        c += brk(pgd(4), good[pgd(4)] | 4) + [moves("b", d16(0x60 + i, 2), r, True)]
    # MOVE to CCR / SR from memory, DIVU.L 64-bit (millicode)
    c += [move("l", imm(0x00002700, "l"), d16(0x80, 2)), move("l", imm(7, "l"), d16(0x84, 2))]
    c += brk(pgd(4), 0) + [move_to_ccr(d16(0x80, 2))]
    c += brk(pgd(4), 0) + [move_to_sr(d16(0x82, 2))]
    c += [moveq(0, 1), move("l", imm(1000, "l"), Dn(2))]
    c += brk(pgd(4), 0) + [divl(d16(0x84, 2), 2, 1, False, True)]
    # a memory-indirect EA in millicode: the pointer's load is in a call
    # (ea_addr's ea_full_mem), so the fault comes with a return-stack depth
    # of 1, which the assist must empty (six in a row would overflow it);
    # then the pointer good and its target's page invalid (depth 0)
    c += [movea("l", imm(va(7), "l"), 5), move("l", imm(va(4), "l"), ind(5))]
    for k in range(6):
        c += brk(pgd(7), 0) + [move_to_ccr(fidx(5, None, 0, "pre", 0x80 + 2 * (k & 1)))]
    c += brk(pgd(4), 0) + [moves("l", fidx(5, None, 0, "pre", 0x84), "d6", False)]
    # (a bitfield whose memory-indirect pointer faults: a long read in
    # q800sim too, so no SIZE patch; then its field's page)
    c += brk(pgd(7), 0) + [bf("bfffo", fidx(5, None, 0, "pre", 0x40), 2, 24, 5)]
    c += brk(pgd(4), 0) + [bf("bfffo", fidx(5, None, 0, "pre", 0x40), 2, 24, 5)]
    # bitfields over two pages: a register offset / width read (millicode,
    # the field's longwords aligned) and immediate byte-wise long flows (a
    # field ending in its third byte: byte accesses), the field's last part
    # on the faulting page.  BFSET / BFINS on a W page write the first page's
    # bytes before the fault, as q800sim does.  BFCHG must not: the restart
    # would toggle them back
    c += [movea("l", imm(va(5, -4), "l"), 3), movea("l", imm(va(5, -2), "l"), 4), moveq(6, 1), moveq(30, 2)]
    c += brk(pgd(5), 0) + [bf_r("bfextu", ind(3), 1, 2, 3)]
    # register-operand BFCHG / BFCLR / BFSET / BFINS (uisa's bfwrite) over two
    # pages with the first or the second one bad, then inside one bad page:
    # the fault comes before the flags or any byte change
    for op in ("bfchg", "bfclr", "bfset", "bfins"):
        c += brk(pgd(4), good[pgd(4)] | 4) + [bf_r(op, ind(3), 1, 2, 3)]
        c += brk(pgd(4), 0) + [bf_r(op, ind(3), 1, 2, 3)]
        c += brk(pgd(5), good[pgd(5)] | 4) + [bf_r(op, d16(8, 3), 1, 2, 3)]
        c += brk(pgd(5), good[pgd(5)] | 4) + [bf_r(op, ind(3), 1, 2, 3)]
    c += brk(pgd(5), 0) + [bf("bfextu", ind(4), 3, 18, 0)]
    c += brk(pgd(5), good[pgd(5)] | 4) + [bf("bfset", ind(4), 1, 22)]
    c += brk(pgd(5), good[pgd(5)] | 4) + [bf("bfins", ind(4), 4, 17, 4)]
    c += brk(pgd(5), good[pgd(5)] | 4) + [bf("bfchg", ind(4), 2, 19)]
    c += brk(pgd(5), 0) + [bf("bfchg", ind(4), 5, 15)]
    # (bitfields whose flow or routine reads a word or a longword: q800sim
    # reads bytes, so its SSW says SIZE byte; decode fixes the core's up)
    c += [movea("l", imm(va(5), "l"), 4)]
    c += brk(pgd(5), 0) + [bf("bfextu", ind(4), 0, 16, 0)]
    c += brk(pgd(5), 0) + [bf("bftst", ind(4), 4, 28)]
    c += brk(pgd(5), 0) + [bf("bfffo", ind(4), 2, 24, 5)]
    c += brk(pgd(5), good[pgd(5)] | 4) + [bf("bfclr", ind(4), 0, 32)]
    c += [move("l", ind(3), Dn(0)), move("l", d16(4, 3), Dn(1))]
    # user state: an S page, a W page, an invalid page (TM 1); TRAP #15 back
    c += [movea("l", imm(va(6), "l"), 2)]
    c += brk(pgd(6), good[pgd(6)] | 0x80) + to_user(USTK) + [move("l", d16(0x10, 2), Dn(0)),
                                                              move("w", Dn(1), d16(0x14, 2)), trap(15)]
    c += brk(pgd(6), good[pgd(6)] | 0x04) + to_user(USTK - 0x40) + [move("l", Dn(2), d16(0x18, 2)),
                                                                     move("l", d16(0x18, 2), Dn(3)), trap(15)]
    c += brk(pgd(6), 0) + to_user(USTK - 0x80) + [add_m("w", 4, d16(0x1c, 2)), trap(15)]
    # read the areas back
    c += [move("l", absl(va(0, off)), Dn(i % 5)) for i, off in enumerate(range(0, 7 * pg, 0x2c0))]
    c += [movea("l", imm(vb(1), "l"), 4), move("l", d16(0x30, 4), Dn(1)), move("l", absw(CNT + 0x4c), Dn(2)),
          move("l", absw(CNT + 0x50), Dn(3))]
    c += [moveq(0, 0)] + [movec_to("d0", ctl) for ctl in ("tc", "dtt0", "itt0", "urp", "srp")] + aregs()
    return exc_env_acc(c)


def t_ifetch(p8k=False):
    """W6: instruction fetch through the front end's ITLB (its own ITT
    match, walks by the shared 68040 walker, the L1I tagged by PA).  Data
    stays under DTT0; region 0x40 holds code: VA page k -> PA page perm[k]
    (VA != PA; page 4 aliases page 0's PA), copied there at run time and
    pushed (CPUSHA) for the fetch port.  h_acc (acc_handler) records each
    fetch fault's format 7 frame (SSW: TM 6 / 2, SIZE word, RW, ATC; FA the
    faulting word) and maps the page back.  Cases: calls into every page;
    an instruction whose immediate crosses into the next page; RTS in a
    page's last word with the next page invalid (no fault: q800sim fetches
    no further); an opword fault by a call and by falling through into an
    invalid page; an extension-word fault (FA = the next page's start); an
    invalid pointer and an invalid root; a user-state fetch of an S page
    (TM 2); a privileged instruction with its extension word on the next
    page (supervisor: the fetch fault; user: q800sim's privilege check comes
    first -- the privilege violation, then a user fetch fault where h_skip
    resumes); a store mapping an invalid page and a call there at once;
    URP and SRP mapping a page to different code (supervisor, user, and an
    RTE straight into the user mapping); a page remapped to other code,
    PFLUSHA, called again; then ITT0
    off (all of region 0x00 fetched through identity tables: the handlers
    and vectors too), ITT0 user-only in supervisor state (an invalid
    identity page faults), and user state under ITT0.  4K pages, or TC.P 8K (p8k)"""
    pg = 0x2000 if p8k else 0x1000
    tcv = 0xc000 if p8k else 0x8000
    ROOT, PT0, PT40, PG40 = 0xc0000, 0xc0400, 0xc0a00, 0xc0c00
    ROOTU, PT40U, PG40U = 0xc0200, 0xc1000, 0xc1200      # URP's (512-B aligned pointer table): page 0 -> page 3's code
    IDP = 0xc0600 if not p8k else 0xc1600
    R0P = 0xb0000                                        # a region-0x00 code page (identity)
    npg = 0x40000 // pg
    tsz = npg * 4
    CB = 0x21
    CV, CODE_PA = 0x40000000, 0xb8000
    perm = [1, 0, 3, 2, 1]
    good = {ROOT: PT0 | 2, ROOT + 4 * 0x20: PT40 | 2, PT40: PG40 | 2}
    for k in range(4):
        good[PT0 + 4 * k] = (IDP + tsz * k) | 2
    for k in range(5):
        good[PG40 + 4 * k] = (CODE_PA + perm[k] * pg) | CB
    good[ROOTU] = PT0 | 2
    good[ROOTU + 4 * 0x20] = PT40U | 2
    good[PT40U] = PG40U | 2
    good[PG40U] = (CODE_PA + perm[3] * pg) | CB
    good[IDP + 4 * (R0P // pg)] = R0P | CB
    good[PG40 + 4 * 5] = (R0P + 0x2000) | CB             # page 5 and 6: a bitfield across them
    good[PG40 + 4 * 6] = (R0P + 0x4000) | CB
    good[PG40 + 4 * 7] = (R0P + 0x6000) | CB             # page 7: an FDBcc's displacement
    good[PG40 + 4 * 8] = 0xa0000 | CB                    # page 8: a full-format index word's bd
    va = lambda k, off=0: CV + pg * k + off
    pa = lambda k, off=0: CODE_PA + perm[k] * pg + off
    def pgd(k): return PG40 + 4 * k
    def brk(addr, v):
        return [move("l", imm(v, "l"), absl(addr)), pflush("a")]
    # the code, by physical address
    code = {}
    def put(a, ws):
        for i, w in enumerate(ws):
            code[a + 2 * i] = w
    for k in range(4):
        put(pa(k, 0x100), moveq(k + 1, 0) + add("l", Dn(0), 1) + rts())
    mv = move("l", imm(0x12345678, "l"), Dn(2))          # 3 words: page 1's last word, page 2's first two
    put(pa(1, pg - 2), mv[:1])
    put(pa(2, 0), mv[1:] + rts())
    put(pa(2, pg - 2), nop())                            # falls through into page 3
    put(pa(3, 0), add("l", Dn(2), 1) + rts())
    put(pa(3, pg - 2), rts())                            # the last word; page 4 after it
    put(pa(0, pg - 2), [0x40e8])                         # move.w sr,(d16,a0): d16 on page 1 ...
    put(pa(1, 0), moveq(0, 0) + rts())                   # ... 0x7000, which runs as moveq #0,d0
    put(R0P, moveq(9, 0) + add("l", Dn(0), 1) + rts())
    bfx = bf("bfextu", ind(0), 4, 12, 5)                 # its extension word on page 6
    put(R0P + 0x2000 + pg - 2, bfx[:1])
    put(R0P + 0x4000, bfx[1:] + rts())
    put(R0P + 0x4000 + pg - 4, [0xf24b, 0x0000])         # fdbf d3,* -- its displacement on page 7 ...
    put(R0P + 0x6000, [0x0002] + rts())                  # ... to the rts after it (taken or not)
    bff = bf("bfextu", fidx(0, None, 0x10, bdsz=16), 4, 12, 5)   # brief length 6 in page 7; bd on page 8
    put(R0P + 0x6000 + pg - 6, bff[:3])
    put(0xa0000, bff[3:] + rts())
    c = acc_mmu_on(good, tcv) + _ident_loop(IDP, 0x100000 // pg, pg, CB, "ifid")
    c += [move("w", imm(w, "w"), absl(a)) for a, w in sorted(code.items())] + [cpush("bc", "all")]
    # calls into every page (twice: ITLB hits), the alias, the crossing immediate
    c += [moveq(0, 1)]
    for rep in range(2):
        c += [jsr(absl(va(k, 0x100))) for k in range(5)]
    c += [jsr(absl(va(1, pg - 2))), jsr(absl(va(2, pg - 2)))]
    # RTS in page 3's last word, page 4 invalid: no fault
    c += brk(pgd(4), 0) + [jsr(absl(va(3, pg - 2)))] + brk(pgd(4), good[pgd(4)])
    # fetch faults: an opword by a call, an extension word, an opword by
    # falling through, an invalid pointer, an invalid root
    c += brk(pgd(2), 0) + [jsr(absl(va(2, 0x100)))]
    c += brk(pgd(2), 0) + [jsr(absl(va(1, pg - 2)))]
    c += brk(pgd(3), 0) + [jsr(absl(va(2, pg - 2)))]
    c += brk(PT40, 0) + [jsr(absl(va(0, 0x100)))]
    c += brk(ROOT + 4 * 0x20, 0) + [jsr(absl(va(3, 0x100)))]
    # user state: remapped code, then an S page (TM 2); TRAP #15 back
    c += to_user(USTK) + [jsr(absl(va(0, 0x100))), jsr(absl(va(1, pg - 2))), trap(15)]
    c += brk(pgd(1), good[pgd(1)] | 0x80) + to_user(USTK - 0x40) + [jsr(absl(va(1, 0x100))), trap(15)]
    # a privileged instruction whose extension word is on the next page:
    # supervisor, the page invalid -- the fetch fault, then it runs; user,
    # the page S-only -- q800sim checks the privilege first: the privilege
    # violation (h_skip resumes at the d16 word), then a user fetch fault
    c += [movea("l", imm(USTK - 0x200 - 0x7000, "l"), 0)]
    c += brk(pgd(1), 0) + [jsr(absl(va(0, pg - 2)))]
    c += brk(pgd(1), good[pgd(1)] | 0x80) + to_user(USTK - 0xc0) + [jsr(absl(va(0, pg - 2))), trap(15)]
    # a bitfield instruction whose extension word is on an invalid page: the
    # fetch fault's SSW is SIZE word (the bitfield data faults' byte patch
    # does not apply: it never ran)
    c += [movea("l", imm(USTK - 0x300, "l"), 0)] + brk(pgd(6), 0) + [jsr(absl(va(5, pg - 2)))]
    # an FPU instruction whose last word (FDBcc's displacement, which the
    # flow's length does not count) is on an invalid page: the fetch fault
    c += [moveq(5, 3)] + brk(pgd(7), 0) + [jsr(absl(va(6, pg - 4))), jsr(absl(va(6, pg - 4)))]
    # a millicode instruction (BFEXTU) whose full-format index word's bd is
    # on an invalid page (the brief length fits before it)
    c += brk(pgd(8), 0) + [jsr(absl(va(7, pg - 6)))]
    # a store maps the invalid page 2 (no PFLUSH: the 68040 needs none for a
    # page that was invalid) and a call runs there at once: the walk must
    # wait for the store (the empty-core / drain rule)
    # (the descriptor comes out of a 32-bit divide, so the store waits while
    # fetch reaches the call's target)
    c += brk(pgd(2), 0) + [move("l", imm(good[pgd(2)] * 7, "l"), Dn(6)), moveq(7, 5), divl(Dn(5), 6, 6, False, False),
                           move("l", Dn(6), absl(pgd(2))), jsr(absl(va(2, 0x100)))]
    # URP maps page 0 to page 3's code (moveq #4), SRP to page 0's (moveq
    # #1): supervisor, then user (the ITLB is tagged by S); then RTE
    # straight into user code there, the supervisor's entry in the ITLB (the
    # return's fetch must wait for the new S)
    c += [movea("l", imm(ROOTU, "l"), 4), movec_to("a4", "urp"), jsr(absl(va(0, 0x100)))]
    c += to_user(USTK - 0x100) + [jsr(absl(va(0, 0x100))), trap(15)]
    c += [jsr(absl(va(0, 0x100))), lea_pc("ifu_ret", 0), movea("l", imm(USTK - 0x140, "l"), 1), move("l", An(0), ind(1)),
          move_to_usp(1), move("w", imm(0, "w"), pre(7)), pea(absl(va(0, 0x100))), move("w", imm(0, "w"), pre(7)), rte(),
          Label("ifu_ret"), trap(15)]
    c += [movea("l", imm(ROOT, "l"), 4), movec_to("a4", "urp")]
    # page 0 remapped to page 3's code (moveq #4), PFLUSHA, called; back
    c += brk(pgd(0), pa(3) | CB) + [jsr(absl(va(0, 0x100)))]
    c += brk(pgd(0), good[pgd(0)]) + [jsr(absl(va(0, 0x100)))]
    # ITT0 off: region 0x00 fetched through the identity tables
    c += [moveq(0, 3), movec_to("d3", "itt0")]
    for k in range(3):
        c += [addq("l", 1, Dn(3)), add("l", Dn(3), 1), jsr(absl(va(k, 0x100)))]
    c += brk(pgd(2), 0) + [jsr(absl(va(2, 0x100)))]
    # ITT0 user-only: supervisor fetch translated (an invalid identity page
    # in region 0x00 faults), user fetch not
    c += [move("l", imm(0x00008000, "l"), Dn(3)), movec_to("d3", "itt0"), jsr(absl(va(3, 0x100)))]
    c += brk(IDP + 4 * (R0P // pg), 0) + [jsr(absl(R0P))]
    c += to_user(USTK - 0x80) + [jsr(absl(va(2, 0x100))), addq("l", 2, Dn(1)), trap(15)]
    c += [move("l", imm(0x0000c000, "l"), Dn(3)), movec_to("d3", "itt0")]
    c += [move("l", absw(CNT + 0x4c), Dn(2)), move("l", absw(CNT + 0x50), Dn(3))]
    c += [moveq(0, 0)] + [movec_to("d0", ctl) for ctl in ("tc", "dtt0", "itt0", "urp", "srp")] + aregs()
    return exc_env_acc(c)


def t_mis_fault(p8k=False):
    """MA: misaligned accesses that fault (acc_fault's environment: h_acc
    records EA, format / vector | SSW and FA, maps the page back, RTE).  The
    re-run splits each access into bytes; q800sim splits a page-crossing
    access into bytes too, so a fault on the second page has FA = the page
    start and SSW.MA set, SIZE the whole access's; a fault on the first page
    (or a misaligned access within a page) has FA = the address, MA clear.
    A store faulting on its second page leaves its first page's bytes
    written (q800sim's), and the restart writes them again (a read-modify-
    write reads them back first).  Cases:
      - PLA loads / stores .W / .L across a page, the second page invalid or
        W; the first page invalid; within a page (invalid); -(An), (An)+,
        d16(An), memory to memory
      - read-modify-writes across a page (ADD, SUB, NOT, ADDQ), the second
        page W: the restart reads the first page's new bytes
      - a load of bytes a faulted-and-restarted RMW stored (forwarding)
      - MOVEM .L / .W across a page from a misaligned base
      - millicode: MOVES across a page (SFC / DFC 1 and 5), MOVE to CCR from
        an odd address across a page, DIVU.L with a misaligned operand
      - a misaligned supervisor stack (2 mod 4): the fault's format 7 frame
        and TRAP's format 0 frame are stored as misaligned longwords (the
        exception routine's words re-run split)
      - user state: a W page across a page boundary (TM 1)"""
    pg = 0x2000 if p8k else 0x1000
    tcv = 0xc000 if p8k else 0x8000
    ROOT, PT40, PG40 = 0xc0000, 0xc0a00, 0xc0c00
    CB = 0x21
    good = {ROOT + 4 * 0x20: PT40 | 2, PT40: PG40 | 2}
    for k in range(8):
        good[PG40 + 4 * k] = (ACC_PA + k * pg) | CB
    va = lambda k, off=0: ACC_V + pg * k + off
    def brk(addr, v):
        return [move("l", imm(v, "l"), absl(addr)), pflush("a")]
    def pgd(k): return PG40 + 4 * k
    inv = lambda k: brk(pgd(k), 0)
    wp = lambda k: brk(pgd(k), good[pgd(k)] | 4)
    c = acc_mmu_on(good, tcv) + dpat()
    # loads across pages 1 / 2: page 2 invalid (MA), page 1 invalid (no MA)
    for off, sz in ((-1, "w"), (-1, "l"), (-2, "l"), (-3, "l")):
        c += [movea("l", imm(va(2, off), "l"), 2)]
        c += inv(2) + [move(sz, ind(2), Dn(1))]
        c += inv(1) + [move(sz, ind(2), Dn(2))]
        c += inv(2) + [move(sz, post(2), Dn(3))]
        c += [movea("l", imm(va(2, off) + (2 if sz == "w" else 4), "l"), 2)] + inv(2) + [move(sz, pre(2), Dn(4))]
    # stores across pages: page 2 invalid / W (the first page's bytes stay)
    for off, sz in ((-1, "w"), (-1, "l"), (-2, "l"), (-3, "l")):
        c += [movea("l", imm(va(2, off), "l"), 2)]
        c += inv(2) + [move(sz, Dn(5), ind(2))]
        c += wp(2) + [move(sz, Dn(6), ind(2))]
        c += wp(1) + [move(sz, Dn(7), ind(2))]
        c += [movea("l", imm(va(3, off - 0x40), "l"), 3)]
        c += wp(2) + [move(sz, d16(0x41, 3), d16(0, 2))]
    # a misaligned access inside one page that faults (FA = the address)
    c += [movea("l", imm(va(2, 0x101), "l"), 2)] + inv(2) + [move("l", ind(2), Dn(1))]
    c += wp(2) + [move("w", Dn(1), d16(2, 2))]
    # read-modify-writes across pages 3 / 4, page 4 W; then a load of what
    # the restarted RMW stored
    for i, (off, op) in enumerate(((-1, "add"), (-2, "sub"), (-3, "not"), (-1, "addq"))):
        a = va(4, off)
        c += [movea("l", imm(a, "l"), 2), movea("l", imm(a, "l"), 3), movea("l", imm(a + 2, "l"), 4),
              movea("l", imm(va(3, 0x81 + 8 * i), "l"), 5)]
        body = {"add": add_m("l", 1, ind(2)), "sub": sub_m("l", 6, post(3)), "not": not_("l", ind(2)),
                "addq": addq("l", 5, ind(2))}[op]
        c += wp(4) + [body, move("w", post(4), d16(-0x37, 5)), move("l", ind(5), Dn(2))]
    # MOVEM across a page, misaligned
    c += [movea("l", imm(va(5, -9), "l"), 3)] + inv(5) + [movem_st("l", "d0-d4", ind(3))]
    c += [movea("l", imm(va(5, -7), "l"), 3)] + wp(5) + [movem_st("w", "d0-d7", ind(3))]
    c += [movea("l", imm(va(5, -0xb), "l"), 3)] + inv(5) + [movem_ld("l", ind(3), "d0-d4")]
    # millicode: MOVES across a page, MOVE to CCR, DIVU.L
    c += [movea("l", imm(va(6, -1), "l"), 2)]
    for fc in (1, 5):
        c += [moveq(fc, 0), movec_to("d0", "sfc"), movec_to("d0", "dfc")]
        c += inv(6) + [moves("l", ind(2), "d1", False)]
        c += wp(6) + [moves("w", ind(2), "d2", True)]
    c += [move("l", imm(0x00000015, "l"), d16(0x101, 2)), move("l", imm(7, "l"), d16(0x105, 2))]
    c += [movea("l", imm(va(6, -1) - 0x100, "l"), 2)]
    c += inv(6) + [move_to_ccr(d16(0x100 - 1 + 1, 2))]
    c += [moveq(0, 1), move("l", imm(1000, "l"), Dn(2)), movea("l", imm(va(6, -2), "l"), 3),
          move("l", imm(9, "l"), ind(3))]
    c += inv(6) + [divl(ind(3), 2, 1, False, True)]
    # a supervisor stack at 2 mod 4: the faults' frames and a TRAP's
    c += [lea(d16(-0x202, 7), 7)]
    c += [movea("l", imm(va(7, -2), "l"), 2)] + inv(7) + [move("l", ind(2), Dn(1)), trap(1)]
    c += [lea(d16(0x202, 7), 7)]
    # user state: a W page across a boundary (TM 1)
    c += [movea("l", imm(va(7, -3), "l"), 2)]
    c += wp(7) + to_user(USTK) + [move("l", Dn(2), ind(2)), move("l", ind(2), Dn(3)), trap(15)]
    # read the areas back
    c += [move("l", absl(va(0, off)), Dn(i % 5)) for i, off in enumerate(range(0x7f9, 8 * pg, 0x3fd))]
    c += [move("l", absw(CNT + 0x4c), Dn(2)), move("l", absw(CNT + 0x50), Dn(3))]
    c += [moveq(0, 0)] + [movec_to("d0", ctl) for ctl in ("tc", "dtt0", "itt0", "urp", "srp")] + aregs()
    return exc_env_acc(c)


def link(an, d): return [0x4e50 | an, d & 0xffff]
def unlk(an): return [0x4e58 | an]
def cas(size, dc, du, ea): return [{"b": 0x0ac0, "w": 0x0cc0, "l": 0x0ec0}[size] | ea6(ea), (du << 6) | dc] + ea[2]
def cas2(size, dc1, dc2, du1, du2, rn1, rn2):
    """CAS2 Dc1:Dc2,Du1:Du2,(Rn1):(Rn2); rn 0-7 Dn, 8-15 An"""
    return [{"w": 0x0cfc, "l": 0x0efc}[size], (rn1 << 12) | (du1 << 6) | dc1, (rn2 << 12) | (du2 << 6) | dc2]
def tas(ea): return [0x4ac0 | ea6(ea)] + ea[2]


def mis_mc_body():
    """MA, millicode: MOVES under SFC / DFC 5 and 1 at odd and 2 mod 4
    addresses; MOVE to CCR / SR and from SR at odd addresses; DIVU.L /
    DIVS.L (64-bit: millicode) and DIVU.W (PLA) with a misaligned operand;
    register-operand bitfields (the routine's longword reads and writes) and
    BFFFO at odd bases; a supervisor stack at 2 mod 4: TRAP (format 0),
    TRAPV and a zero divide (format 2: the address longword), RTE from them;
    BSR / JSR / RTS, PEA, LINK / UNLK on it; MOVEM to and from it"""
    c = setup_regs() + mis_regs(1)
    for fc in (5, 1):
        c += [moveq(fc, 3), movec_to("d3", "sfc"), movec_to("d3", "dfc")]
        for sz in "wl":
            c += [moves(sz, ind(0), "d4", True), moves(sz, ind(0), "d5", False), moves(sz, d16(5, 1), "a2", True),
                  moves(sz, post(2), "d6", False), moves(sz, pre(3), "a5", False), moves(sz, d16(0xffd, 4), "d7", True)]
    c += [moveq(5, 3), movec_to("d3", "sfc"), movec_to("d3", "dfc")] + mis_regs(3)
    c += [move("w", imm(0x0013, "w"), ind(0)), move_to_ccr(ind(0)), move_from_sr(d16(9, 1)), move_from_ccr(post(2)),
          move("w", imm(0x2700, "w"), d16(2, 3)), move_to_sr(d16(2, 3))]
    c += [move("l", imm(0x12345, "l"), ind(4)), move("l", imm(77, "l"), d16(5, 4)), moveq(0, 1), moveq(9, 2),
          divl(ind(4), 2, 1, False, True), divl(d16(5, 4), 2, 1, True, True), divu(d16(5, 4), 3), divs(ind(4), 5)]
    c += mis_regs(1) + [moveq(5, 1), moveq(23, 2)]
    for op in ("bfextu", "bfexts", "bfins", "bfchg", "bfset", "bfclr"):
        c += [bf_r(op, ind(5), 1, 2, 3), bf_r(op, d16(0xffb, 6), 1, 2, 4)]
    c += [bf("bfffo", ind(6), 3, 24, 5), bf("bfextu", d16(0x0fff, 5), 2, 30, 6)]
    c += [lea(d16(-0x202, 7), 7), trap(1), move_to_ccr(imm(0x02, "w")), trapv(), moveq(0, 4), divu(Dn(4), 3),
          divl(Dn(4), 2, 1, False, True), bsr("mis_sub", "w"), pea(ind(5)), move("l", post(7), Dn(6)),
          link(6, -0x20), move("l", Dn(1), d16(-4, 6)), unlk(6),
          movem_st("l", "d0-d7/a0-a6", pre(7)), movem_ld("l", post(7), "d0-d7/a0-a6"), lea(d16(0x202, 7), 7),
          bra_l("mis_over", "w"), Label("mis_sub"), move("l", Dn(1), pre(7)), move("l", post(7), Dn(2)), rts(),
          Label("mis_over")]
    return c + aregs()


def t_mis_mc():
    return exc_env(mis_mc_body())


def t_mis_divl():
    """MA: DIVx.L / MULx.L with a misaligned memory operand (32- and 64-bit
    forms: PLA flows and millicode), d16(An) / (An)+ / -(An) at odd and
    2 mod 4 addresses"""
    c = setup_regs() + mis_regs(2)
    for i in range(8):
        c += [move("l", imm(0x1000 * (i + 3) + 7, "l"), d16(0x2c, i % 6)), moveq(-77 + i, 0), moveq(9, 1)]
        # (DIVxL.L <ea>,Dr:Dq, 32-bit with Dr != Dq: a 12-uop flow, in the
        # slice since flags_repair; overflow and zero divisor below)
        c += [divl(d16(0x2c, i % 6), 0, 1, i % 2 == 1, i % 4 >= 2)]
    c += [move("l", imm(0x80000000, "l"), Dn(0)), move("l", imm(-1, "l"), d16(0x2c, 1)), divl(d16(0x2c, 1), 0, 2, True, False),
          move("l", imm(0, "l"), d16(0x2c, 2)), divl(d16(0x2c, 2), 0, 3, True, False),
          divl(d16(0x2c, 2), 4, 5, False, False)]
    c += mis_regs(1)
    for i in range(4):
        c += [move("l", imm(13 + i, "l"), ind(i)), move("l", imm(0x12345 * (i + 1), "l"), Dn(0)),
              divl(post(i), 0, 0, i % 2 == 0, False), divl(pre(i), 0, 2, i % 2 == 1, True)]
    return exc_env(c + aregs())


def t_divl_reg():
    """DIVx.L Dn,Dq and Dn,Dr:Dq (32-bit) with a register source: Linux
    stopped on divs.l d0,d0:d1 (4c40 1800: the source is Dr, an 11-uop PLA
    flow reading the flags before the divide writes them); Dr / Dq pairings
    with the source apart, as Dr and as Dq, signed and unsigned, with
    overflow and a zero divisor"""
    c = setup_regs()
    for i in range(8):
        for dq, dr in ((1, 1), (1, 2), (2, 1), (0, 0)):
            c += [move("l", imm(0x12345 * (i + 3) - 0x40000 * (i % 3), "l"), Dn(dq)), moveq(-7 + i * 3, 3),
                  divl(Dn(3), dq, dr, i % 2 == 1, False)]
        # (the source is Dr or Dq: Linux's divs.l d0,d0:d1, 4c40 1800; the
        # signed form is the long one; divisors that leave a remainder, of
        # both signs, so a divide reading the remainder for the divisor is
        # seen in the flags)
        for dq, dr in ((1, 0), (0, 1)):
            k = (5 + 2 * i) * (1 if i % 3 == 0 else -1)
            c += [move("l", imm((0x7654321 - 0x111111 * i) * (1 if i % 4 < 2 else -1), "l"), Dn(dq)),
                  move("l", imm(k, "l"), Dn(0 if dr == 0 else 1)), divl(Dn(0), dq, dr, True, False)]
    c += [move("l", imm(0x80000000, "l"), Dn(1)), moveq(-1, 3), divl(Dn(3), 1, 1, True, False),
          moveq(0, 3), divl(Dn(3), 1, 1, True, False), divl(Dn(3), 1, 2, False, False)]
    return exc_env(c)


def t_mis_irq():
    """mis_basic's and mis_mc's accesses with interrupts on (run with
    --irq-every): none may land inside a re-run"""
    c = mis_mc_body()
    return exc_env([move_to_sr(imm(0x2000, "w"))] + t_mis_basic() + c[len(setup_regs()):] +
                   [move_to_sr(imm(0x2700, "w"))])


def cas_cases(a2, a3, ab):
    """CAS / CAS2 / TAS at a2 / a3 (absolute ab): each size succeeding and
    failing, in every memory EA mode; Dc's upper bits on a failed .B / .W;
    Dc = Du; flags from values that set N, V and C; CAS2 with both compares
    equal, the first or the second unequal, Rn a data and an address
    register, Dc1 = Dc2; TAS on values 00 / 80 / 7f and on a register.
    Each case reads the operands back"""
    c = [movea("l", imm(a2, "l"), 2), movea("l", imm(a3, "l"), 3), move("l", imm(4, "l"), Dn(7))]
    vals = [(0x12345678, 0x9abcdef0), (0x80000000, 0x7fffffff), (0x00000001, 0xffffffff), (0x7f7f7f80, 0x00000080)]
    for sz in "bwl":
        for i, (v, u) in enumerate(vals):
            # success: Dc = the operand; failure: Dc = the operand + 1 (or its flags' other side)
            for ok in (True, False):
                dcv = v if ok else (v ^ (0x80 if sz == "b" else 0x8000 if sz == "w" else 0x80000000)) + i
                c += [move("l", imm(v, "l"), ind(2)), move("l", imm(v ^ 0x5a5a5a5a, "l"), d16(4, 2)),
                      move("l", imm(dcv, "l"), Dn(0)), move("l", imm(u, "l"), Dn(1)),
                      cas(sz, 0, 1, ind(2)), move("l", ind(2), Dn(4)), move("l", Dn(0), Dn(5))]
        # every memory EA mode (the operand matches, then it does not)
        n = {"b": 1, "w": 2, "l": 4}[sz]
        for ok in (True, False):
            c += [move("l", imm(0x11223344, "l"), d16(0x20, 2)), move("l", imm(0x11223344, "l"), d16(0x24, 2)),
                  move("l", imm(0x11223344, "l"), absl(ab))]
            dc = {"b": 0x44, "w": 0x3344, "l": 0x11223344}[sz] if ok else 0
            c += [move("l", imm(dc, "l"), Dn(0)), move("l", imm(0xcafef00d, "l"), Dn(1)),
                  lea(d16(0x20, 2), 4), cas(sz, 0, 1, post(4)), move("l", Dn(0), Dn(5)),
                  lea(d16(0x24 + n, 2), 4), cas(sz, 0, 1, pre(4)), move("l", An(4), Dn(6)),
                  cas(sz, 0, 1, d16(0x20, 2)), cas(sz, 0, 1, idx(0x20, 2, "d7", True)),
                  cas(sz, 0, 1, absl(ab)), cas(sz, 0, 1, absw(ab & 0xffff) if ab < 0x8000 else absl(ab)),
                  move("l", d16(0x20, 2), Dn(4)), move("l", d16(0x24, 2), Dn(5)), move("l", absl(ab), Dn(6))]
        # Dc = Du
        c += [move("l", imm(0x55667788, "l"), ind(2)), move("l", imm(0x55667788, "l"), Dn(0)), cas(sz, 0, 0, ind(2)),
              move("l", imm(0x01020304, "l"), Dn(0)), cas(sz, 0, 0, ind(2)), move("l", ind(2), Dn(4))]
    for sz in "wl":
        for k, (e1, e2) in enumerate(((True, True), (False, True), (True, False), (False, False))):
            c += [move("l", imm(0xa1b2c3d4, "l"), ind(2)), move("l", imm(0x5e6f7081, "l"), ind(3)),
                  move("l", imm(0xa1b2c3d4 if e1 else 0x00b2c3d4, "l"), Dn(0)),
                  move("l", imm(0x5e6f7081 if e2 else 0x5e6f0000, "l"), Dn(1)),
                  move("l", imm(0x11111111 * (k + 1), "l"), Dn(2)), move("l", imm(0x22222222 * (k + 1), "l"), Dn(3)),
                  cas2(sz, 0, 1, 2, 3, 8 + 2, 8 + 3), move("l", ind(2), Dn(4)), move("l", ind(3), Dn(5))]
        # Rn a data register; Dc1 = Dc2 (a failure loads both, the second wins)
        c += [move("l", An(2), Dn(6)), move("l", imm(0xa1b2c3d4, "l"), ind(2)), move("l", imm(0xa1b2c3d4, "l"), Dn(0)),
              move("l", imm(0x5e6f7081, "l"), ind(3)), move("l", imm(0x5e6f7081, "l"), Dn(1)),
              cas2(sz, 0, 1, 2, 3, 6, 8 + 3), move("l", ind(2), Dn(4)),
              move("l", imm(0x13572468, "l"), Dn(0)), cas2(sz, 0, 0, 2, 3, 8 + 2, 8 + 3)]
    for v in (0x00, 0x80, 0x7f):
        c += [move("b", imm(v, "b"), ind(2)), tas(ind(2)), move("b", ind(2), Dn(4)), move("l", imm(v, "l"), Dn(5)),
              tas(Dn(5)), tas(d16(1, 2)), tas(post(2)), tas(pre(2))]
    return c


def t_cas():
    """CAS.B / .W / .L, CAS2.W / .L and TAS (cas_cases): CAS's PLA flows run
    as the `cas` routine (fe68k_scope.hh eff_flow), the locked sequences'
    ldl / stu / unlock are plain accesses and a NOP in the core"""
    return setup_regs() + cas_cases(BUF + 0x400, BUF + 0x800, BUF + 0xc00) + aregs()


def t_cas_fault(p8k=False):
    """CAS / CAS2 / TAS taking access faults (acc_fault's environment: h_acc
    records the frame, maps the page back, RTE): a read fault on an invalid
    page; a write fault on a W page when the compare succeeds (none when it
    fails: no store); CAS2 with its first operand's page invalid, its second
    operand's page invalid, and its first operand's page W; TAS read and
    write faults; user state on an S page.  (CAS2 whose second page alone
    is W is left out: the routine faults on (Rn2) before writing (Rn1), to
    keep uisa's faults-before-commits rule, where q800sim writes (Rn1)
    first: FE68K.md CAS)"""
    pg = 0x2000 if p8k else 0x1000
    tcv = 0xc000 if p8k else 0x8000
    ROOT, PT40, PG40 = 0xc0000, 0xc0a00, 0xc0c00
    good = {ROOT + 4 * 0x20: PT40 | 2, PT40: PG40 | 2}
    for k in range(4):
        good[PG40 + 4 * k] = (ACC_PA + k * pg) | 0x21
    va = lambda k, off=0: ACC_V + pg * k + off
    def brk(k, v):
        return [move("l", imm(v, "l"), absl(PG40 + 4 * k)), pflush("a")]
    def pgd(k): return good[PG40 + 4 * k]
    c = acc_mmu_on(good, tcv) + dpat() + [movea("l", imm(va(1, 0x40), "l"), 2), movea("l", imm(va(2, 0x80), "l"), 3)]
    for sz in "bwl":
        c += [move(sz, ind(2), Dn(0)), move("l", imm(0x0badcafe, "l"), Dn(1))]
        c += brk(1, 0) + [cas(sz, 0, 1, ind(2))]                       # read fault, then the compare succeeds
        c += [move(sz, ind(2), Dn(0))] + brk(1, pgd(1) | 4) + [cas(sz, 0, 1, ind(2))]   # write fault
        c += [moveq(0, 0)] + brk(1, pgd(1) | 4) + [cas(sz, 0, 1, ind(2))] + brk(1, pgd(1))   # fails: no fault
    for sz in "wl":
        c += [move(sz, ind(2), Dn(0)), move(sz, ind(3), Dn(1)), move("l", imm(0x13131313, "l"), Dn(2)),
              move("l", imm(0x24242424, "l"), Dn(3))]
        c += brk(1, 0) + [cas2(sz, 0, 1, 2, 3, 10, 11)]
        c += [move(sz, ind(2), Dn(0)), move(sz, ind(3), Dn(1))] + brk(2, 0) + [cas2(sz, 0, 1, 2, 3, 10, 11)]
        c += [move(sz, ind(2), Dn(0)), move(sz, ind(3), Dn(1))] + brk(1, pgd(1) | 4) + [cas2(sz, 0, 1, 2, 3, 10, 11)]
    c += brk(1, 0) + [tas(ind(2))] + brk(1, pgd(1) | 4) + [tas(ind(2))]
    c += brk(1, pgd(1) | 0x80) + to_user(USTK) + [move("l", ind(2), Dn(0)), trap(15)]
    c += brk(1, pgd(1) | 0x80) + to_user(USTK - 0x40) + [moveq(0, 0), cas("l", 0, 1, ind(2)), trap(15)]
    c += brk(1, pgd(1) | 0x80) + to_user(USTK - 0x80) + [tas(d16(1, 2)), trap(15)]
    c += [move("l", ind(2), Dn(4)), move("l", ind(3), Dn(5)), move("l", absw(CNT + 0x4c), Dn(6))]
    c += [moveq(0, 0)] + [movec_to("d0", ctl) for ctl in ("tc", "dtt0", "itt0", "urp", "srp")] + aregs()
    return exc_env_acc(c)


def t_mis_cas():
    """CAS / CAS2 at misaligned addresses (2 mod 4 and odd), a CAS.L across
    a page: the MA re-run splits ldl / stu into byte pieces, as q800sim
    splits a crossing access (and makes a misaligned one plainly)"""
    c = mis_regs(2) + [move("l", imm(0x01020304, "l"), Dn(7))]
    for off in (2, 1, 3):
        a = BUF + 0x2000 + off
        c += [movea("l", imm(a, "l"), 2), movea("l", imm(a + 0x101, "l"), 3), move("l", ind(2), Dn(0)),
              move("l", imm(0x77665544, "l"), Dn(1)), cas("l", 0, 1, ind(2)), cas("w", 0, 1, ind(2)),
              cas("l", 0, 1, ind(2)), move("l", ind(2), Dn(0)), move("l", ind(3), Dn(1)),
              cas2("l", 0, 1, 7, 7, 10, 11), cas2("w", 0, 1, 7, 7, 10, 11), move("l", ind(2), Dn(4))]
    c += [movea("l", imm(BUF + 0x2ffe, "l"), 2), move("l", ind(2), Dn(0)), cas("l", 0, 7, ind(2)), move("l", ind(2), Dn(5))]
    return c + aregs()


def t_cas_unc():
    """CAS / CAS2 / TAS on noncachable RAM (DTT1 CM 10): the routine's
    accesses are uncached (B0's serialized re-run for millicode)"""
    c = unc_ttr_on() + setup_regs() + cas_cases(UNC_RAM + 0x100, UNC_RAM + 0x200, UNC_RAM + 0x300)
    return c + [moveq(0, 0), movec_to("d0", "dtt1")] + aregs()


# ---- MOVE16 (the uisa mov16 uop: one l1d line copy, two passes) ----
def move16_pp(ax, ay):
    """MOVE16 (Ax)+,(Ay)+"""
    return [0xf620 | ax, 0x8000 | (ay << 12)]


def move16_abs(k, ay, a):
    """MOVE16 with an absolute address: k 0 (Ay)+,(xxx).L  1 (xxx).L,(Ay)+
    2 (Ay),(xxx).L  3 (xxx).L,(Ay)"""
    return [0xf600 | (k << 3) | ay, (a >> 16) & 0xffff, a & 0xffff]


def m16_read(a, an=6):
    """the 2 lines at a into d0-d7 (MOVEM), for the checker"""
    return [movea("l", imm(a, "l"), an), movem_ld("l", ind(an), "d0-d7")]


def m16_dirty(a, k):
    """the line at a written by plain stores (dirty in the L1D)"""
    return [move("l", imm((0x5a5a0000 + 0x111 * k + i) & 0xffffffff, "l"), absl(a + 4 * i)) for i in range(4)]


def t_move16():
    """MOVE16, every form (FE68K.md MOVE16): (Ax)+,(Ay)+ over 4 lines; the low
    4 address bits set (ignored); (Ax)+,(Ax)+ (the line over itself, one
    increment); source and destination in the same line; adjacent lines
    forward (a chain) and backward; the 4 absolute forms; a dirty source
    line, a dirty destination line, a cold source line; each area read back"""
    S, D = BUF + 0x2000, BUF + 0x5000
    c = setup_regs() + m16_dirty(S, 1) + m16_dirty(S + 0x20, 2)
    c += [movea("l", imm(S, "l"), 0), movea("l", imm(D, "l"), 1)] + [move16_pp(0, 1)] * 4
    c += [movea("l", imm(S + 0x43, "l"), 0), movea("l", imm(D + 0x4d, "l"), 1)] + [move16_pp(0, 1)] + [move16_pp(1, 0)]
    c += m16_dirty(S + 0x80, 3) + [movea("l", imm(S + 0x87, "l"), 2)] + [move16_pp(2, 2)] + [move16_pp(2, 2)]
    c += [movea("l", imm(S + 0xc0, "l"), 0), movea("l", imm(S + 0xc8, "l"), 1)] + [move16_pp(0, 1)]
    c += [movea("l", imm(D + 0x100, "l"), 0), movea("l", imm(D + 0x110, "l"), 1)] + [move16_pp(0, 1)] * 4
    c += [movea("l", imm(D + 0x230, "l"), 3), movea("l", imm(D + 0x220, "l"), 4)] + [move16_pp(3, 4)] * 2
    for k in range(4):
        c += [movea("l", imm(S + 0x300 + 0x20 * k + k, "l"), 3)] + [move16_abs(k, 3, D + 0x300 + 0x20 * k + 3 * k)]
    c += m16_dirty(D + 0x400, 4) + [movea("l", imm(D + 0x400, "l"), 3)] + [move16_abs(3, 3, S + 0x20)]
    c += [movea("l", imm(D + 0x440, "l"), 4)] + [move16_abs(1, 4, BUF + 0x7c00)] + [move16_abs(1, 4, BUF + 0x7c10)]
    for a in (D, D + 0x20, D + 0x40, S + 0x80, S + 0xc0, D + 0x100, D + 0x120, D + 0x200, D + 0x220, D + 0x300,
              D + 0x320, D + 0x340, D + 0x360, D + 0x400, D + 0x440):
        c += m16_read(a)
    return c + aregs()


def t_move16_exec():
    """code written by MOVE16, then run: routines stored into a staging area
    (dirty L1D lines), copied by MOVE16 to fresh lines (never fetched: an
    L1I miss whose fill takes the line from the L1D through the L2), called;
    then copied again over lines already run, with CPUSH of both caches"""
    def routine(k): return moveq(k, 0) + add("l", Dn(0), 1) + rts() + [0x4e71] * 4
    def write(a, ws): return [move("w", imm(w, "w"), absl(a + 2 * i)) for i, w in enumerate(ws)]
    S, T = BUF + 0x6000, BUF + 0x6400
    c = setup_regs() + [moveq(0, 1)]
    for k in range(4):
        c += write(S + 0x10 * k, routine(k + 1))
    c += [movea("l", imm(S, "l"), 2), movea("l", imm(T, "l"), 3)] + [move16_pp(2, 3)] * 4
    for k in range(4):
        c += [movea("l", imm(T + 0x10 * k, "l"), 4), jsr(ind(4))]
    for k in range(2):
        c += write(S + 0x100 + 0x10 * k, routine(20 + k))
        c += [movea("l", imm(T + 0x10 * k, "l"), 0)] + [move16_abs(3, 0, S + 0x100 + 0x10 * k)]
        c += [cpush("bc", "line"), jsr(ind(0))]
    return c + aregs()


def t_a7_unlk():
    """UNLK A7 (the z3 PLA proofs' counterexample): SP <- A7 + 4, then A7 <-
    the long at the old A7, so A7 ends as that long; the flow used to load
    first and add 4 after, leaving the long + 4"""
    F = BUF + 0x6c00
    c = setup_regs() + [movea("l", An(7), 5)]
    for k, v in enumerate([F + 0x100, F + 0x80, 0x00012344, 0x7ffffffc, 0xfffffffc]):
        p = F + 0x10 * k
        c += [move("l", imm(v, "l"), absl(p)), movea("l", imm(p, "l"), 7), unlk(7), move("l", An(7), Dn(k))]
    return c + [movea("l", An(5), 7)]


def _a7_routines(base, n):
    """n routines (addq.l #k+1,d1; rts) written into fresh buffer lines (never
    fetched: the L1I miss takes them from the L1D through the L2)"""
    c = []
    for k in range(n):
        ws = addq("l", k + 1, Dn(1)) + rts()
        c += [move("w", imm(w, "w"), absl(base + 0x40 * k + 2 * i)) for i, w in enumerate(ws)]
    return c


def t_a7_jsr_ind():
    """JSR (A7) (a z3 counterexample): the target is A7 before the push; the
    flow pushed first and jumped to A7 - 4, into the return address"""
    R = BUF + 0x7000
    c = setup_regs() + [movea("l", An(7), 5), moveq(0, 1)] + _a7_routines(R, 3)
    for k in range(3):
        c += [movea("l", imm(R + 0x40 * k, "l"), 7), jsr(ind(7))]
    return c + [movea("l", An(5), 7)]


def t_a7_jsr_d16():
    """JSR d16(A7), positive and negative d16 (a z3 counterexample): as
    JSR (A7), the flow jumped 4 bytes below the target"""
    R = BUF + 0x7400
    c = setup_regs() + [movea("l", An(7), 5), moveq(0, 1)] + _a7_routines(R, 3)
    for k, d in enumerate([8, -0x20, 0x7ffe]):
        c += [movea("l", imm(R + 0x40 * k - d, "l"), 7), jsr(d16(d, 7))]
    return c + [movea("l", An(5), 7)]


def t_a7_jsr_idx():
    """JSR (d8,A7,Xn) and JSR (d8,An,A7.L): the index forms compute the
    address before the push, so these were right; kept beside the fixed forms
    (each A7 is clear of the routines: the push lands 4 below it)"""
    R = BUF + 0x7800
    X = BUF + 0x7c00
    c = setup_regs() + [movea("l", An(7), 5), moveq(0, 1)] + _a7_routines(R, 3)
    c += [move("l", imm(4, "l"), Dn(2)), movea("l", imm(R - 0x10, "l"), 7), jsr(idx(0xc, 7, "d2", xl=True))]
    c += [move("l", imm(-2, "l"), Dn(2)), movea("l", imm(R + 0x40 + 0x16, "l"), 7), jsr(idx(-0x14, 7, "d2"))]
    c += [movea("l", imm(X, "l"), 7), movea("l", imm((R + 0x80 - X - 8) & 0xffffffff, "l"), 0),
          jsr(idx(8, 0, "a7", xl=True))]
    return c + [movea("l", An(5), 7)]


def t_move16_fault(p8k=False):
    """MOVE16 taking access faults (acc_fault's environment: h_acc records
    the frame -- SSW with TT 01 (MOVE16) and SIZE line, RW by the side, FA
    the side's address -- maps the page back, RTE: the instruction restarts
    with its registers untouched): the source page invalid (a read fault),
    the destination page W or invalid (a write fault), for (Ax)+,(Ay)+,
    (Ax)+,(Ax)+ and the absolute forms; user state on an S page"""
    pg = 0x2000 if p8k else 0x1000
    tcv = 0xc000 if p8k else 0x8000
    ROOT, PT40, PG40 = 0xc0000, 0xc0a00, 0xc0c00
    good = {ROOT + 4 * 0x20: PT40 | 2, PT40: PG40 | 2}
    for k in range(4):
        good[PG40 + 4 * k] = (ACC_PA + k * pg) | 0x21
    va = lambda k, off=0: ACC_V + pg * k + off
    def brk(k, v):
        return [move("l", imm(v, "l"), absl(PG40 + 4 * k)), pflush("a")]
    def pgd(k): return good[PG40 + 4 * k]
    def regs(): return [movea("l", imm(va(1, 0x43), "l"), 2), movea("l", imm(va(2, 0x8d), "l"), 3)]
    c = acc_mmu_on(good, tcv) + dpat()
    c += regs() + brk(1, 0) + [move16_pp(2, 3)]                       # read fault
    c += regs() + brk(2, pgd(2) | 4) + [move16_pp(2, 3)]              # write fault: W
    c += regs() + brk(2, 0) + [move16_pp(2, 3)]                       # write fault: invalid
    c += regs() + brk(2, pgd(2) | 4) + [move16_pp(2, 3)] * 3          # write faults, each followed by a MOVE16
    c += regs() + brk(2, 0) + [move16_pp(2, 3), move16_abs(1, 2, va(1, 0x300))]   # (whose read pass issues early)
    c += regs() + brk(1, 0) + [move16_pp(2, 2)]                       # (Ax)+,(Ax)+, read fault
    c += regs() + brk(1, pgd(1) | 4) + [move16_pp(2, 2)]              # ... write fault
    c += regs() + brk(1, 0) + [move16_abs(0, 2, va(3, 0x105))]        # (Ay)+,(xxx).L: read
    c += regs() + brk(3, pgd(3) | 4) + [move16_abs(2, 2, va(3, 0x105))]   # (Ay),(xxx).L: write
    c += regs() + brk(1, 0) + [move16_abs(1, 3, va(1, 0x207))]        # (xxx).L,(Ay)+: read
    c += regs() + brk(2, 0) + [move16_abs(3, 3, va(1, 0x207))]        # (xxx).L,(Ay): write
    c += regs() + brk(1, pgd(1) | 0x80) + to_user(USTK) + [move16_pp(2, 3)] + [trap(15)]
    c += regs() + brk(2, pgd(2) | 0x80) + to_user(USTK - 0x40) + [move16_pp(2, 3)] + [trap(15)]
    c += [movem_ld("l", ind(3), "d0-d3"), move("l", d16(-16, 3), Dn(4)), move("l", absw(CNT + 0x4c), Dn(6))]
    c += [moveq(0, 0)] + [movec_to("d0", ctl) for ctl in ("tc", "dtt0", "itt0", "urp", "srp")] + aregs()
    return exc_env_acc(c)


def t_move16_unc():
    """MOVE16 with noncachable RAM (DTT1 CM 10): uncached to cached, cached
    to uncached and uncached to uncached, (Ax)+,(Ay)+ (a flow: the serialized
    re-run) and (xxx).L,(Ay) (one uop); a line of the destination cached
    before (the alias is pushed out first); read back through both"""
    U, C = UNC_RAM + 0x800, BUF + 0x3000
    c = unc_ttr_on() + setup_regs() + m16_dirty(C, 7) + m16_dirty(C + 0x10, 8)
    c += [movea("l", imm(C, "l"), 0), movea("l", imm(U, "l"), 1)] + [move16_pp(0, 1)] * 2
    c += [movea("l", imm(U, "l"), 0), movea("l", imm(C + 0x40, "l"), 1)] + [move16_pp(0, 1)] * 2
    c += [movea("l", imm(U, "l"), 0), movea("l", imm(U + 0x100, "l"), 1)] + [move16_pp(0, 1)] * 2
    c += [movea("l", imm(U + 0x200, "l"), 2)] + [move16_abs(3, 2, C + 0x10)]
    c += [movea("l", imm(C + 0x80, "l"), 2)] + [move16_abs(3, 2, U + 0x200)]
    # the low address bits set (ignored): uncached reads and writes of the whole line
    c += [movea("l", imm(U + 0x305, "l"), 0), movea("l", imm(C + 0xcb, "l"), 1)] + [move16_pp(0, 1)] + [move16_pp(1, 0)]
    c += [movea("l", imm(U + 0x40e, "l"), 3)] + [move16_abs(1, 3, C + 0x27)] + [move16_abs(2, 3, U + 0x503)]
    for a in (U, C + 0x40, U + 0x100, U + 0x200, C + 0x80, U + 0x300, C + 0xc0, U + 0x400, U + 0x500):
        c += m16_read(a)
    return c + [moveq(0, 0), movec_to("d0", "dtt1")] + aregs()


def t_move16_wrongpath():
    """MOVE16 on the wrong path only: 48 distinct BNE.S, always taken, each
    run once (a cold predictor guesses some not taken), each behind a divide
    (it reaches the ROB head late); the fall-through is a MOVE16 of a marked
    line over a target line ((Ax)+,(Ay)+ and the absolute forms by turns).
    No MOVE16 may be made: it waits for the ROB head, which it never
    reaches; the targets are read back"""
    M, T = BUF + 0x1000, BUF + 0x1800
    c = setup_regs() + m16_dirty(M, 9) + [moveq(1, 3), moveq(9, 4), movea("l", imm(T, "l"), 1)]
    for k in range(48):
        c += [movea("l", imm(M, "l"), 0), divu(imm(1, "w"), 4), tst("l", Dn(3)), bcc("ne", "mw%d" % k)]
        c += [[move16_pp(0, 1), move16_abs(1, 1, M), move16_abs(3, 1, M), move16_abs(0, 0, T + 0x10 * k)][k % 4]]
        c += [Label("mw%d" % k), addq("l", 1, Dn(2)), lea(d16(16, 1), 1)]
    for k in range(0, 48, 2):
        c += m16_read(T + 0x10 * k)
    return c + aregs()


def t_mis_unc():
    """MA under B0: misaligned accesses to noncachable RAM (DTT1 CM 10): the
    byte pieces are uncached accesses in a flow, made in program order by
    the serialized re-run"""
    c = unc_ttr_on() + setup_regs()
    for off in (1, 2, 3, 0xd, 0xe, 0xf):
        c += [movea("l", imm(UNC_RAM + 0x400 * (i + 1) + off, "l"), i) for i in range(6)]
        c += [move("l", Dn(0), ind(0)), move("l", ind(0), Dn(1)), move("w", Dn(2), post(1)), move("w", pre(1), Dn(3)),
              add_m("l", 4, d16(0x11, 2)), move("l", post(3), post(4)), movem_st("l", "d0-d3", ind(5)),
              movem_ld("w", ind(5), "d4-d7"), cmpm("l", 3, 4)]
    c += [moveq(0, 0), movec_to("d0", "dtt1")] + aregs()
    return exc_env(c)


def t_mis_unc_one():
    """a misaligned uncached access splits itself only: MOVE.L with one side
    misaligned makes four byte pieces, and its aligned side stays one
    longword access (a 32-bit device register written from a halfword-aligned
    longword: the NeXT ROM's DMA set-up); both sides misaligned make eight"""
    c = unc_ttr_on() + setup_regs()
    c += [movea("l", imm(UNC_RAM + 2, "l"), 0), movea("l", imm(UNC_RAM + 0x400, "l"), 1)]
    c += [move("l", Dn(1), d16(0x100, 1)), move("l", d16(0x100, 1), Dn(2))]
    for k in range(4):
        c += [move("l", ind(0), d16(4 * k, 1)), move("l", d16(4 * k, 1), d16(4 * k + 4, 0))]
    c += [move("l", ind(0), d16(0x40, 0)), movea("l", imm(TDEV, "l"), 2)]
    c += [move("l", ind(0), d16(0xc, 2)) for k in range(4)]
    c += [moveq(0, 0), movec_to("d0", "dtt1")] + aregs()
    return exc_env(c)


def t_acc_wrongpath():
    """faults on the wrong path only: 48 distinct BNE.S, always taken, each
    run once (a cold predictor guesses some not taken), each behind a
    divide (it reaches the ROB head late); the fall-through is a store to a
    DTT1 region with W (MOVEM: the store is its first uop; its fault
    completes at address generation, and it is the ROB entry after the
    mispredicted branch) and a
    load from an invalid page (it waits for the store: no walk); 24 more
    with only the load (it walks at once; the walk's fault is provisional,
    so the load waits for the ROB head, which it never reaches).  No fault
    may be taken; the cold predictor mispredicts most of the 72 branches"""
    good = {0xc0000 + 4 * 0x20: 0xc0a00 | 2, 0xc0a00: 0xc0c00 | 2, 0xc0c00: 0}
    c = acc_mmu_on(good, 0x8000)
    c += [move("l", imm(0x7f00c204, "l"), Dn(1)), movec_to("d1", "dtt1"), movea("l", imm(0x7f001000, "l"), 6),
          movea("l", imm(ACC_V + 0x40, "l"), 5), moveq(1, 3), moveq(9, 4)]
    for k in range(48):
        c += [divu(imm(1, "w"), 4), tst("l", Dn(3)), bcc("ne", "wp%d" % k), movem_st("l", "d0", ind(6)),
              move("l", ind(5), Dn(1)), Label("wp%d" % k), addq("l", 1, Dn(2))]
    # (and 24 with only the load: it walks at once, as no older store waits)
    for k in range(24):
        c += [divu(imm(1, "w"), 4), tst("l", Dn(3)), bcc("ne", "wl%d" % k), move("l", d16(4 * k, 5), Dn(1)),
              Label("wl%d" % k), addq("l", 1, Dn(2))]
    c += [moveq(0, 0)] + [movec_to("d0", ctl) for ctl in ("tc", "dtt0", "dtt1", "itt0", "urp", "srp")] + aregs()
    return exc_env_acc(c)


def t_acc_double():
    """a fault in the exception routine itself (TRAP #0 with the supervisor
    stack on an invalid page): q800sim halts (a double fault); the front
    end stops there"""
    c = acc_mmu_on({0xc0000 + 4 * 0x20: 0}, 0x8000) + [movea("l", imm(ACC_V + 0x100, "l"), 7), trap(0)]
    return exc_env_acc(c)


# ---- B0: uncached accesses inside flows (the serialized re-run) ----
TDEV = 0x50f00000      # the side-effect test device (uisa_iss.hh testdev): TICK, COUNT, FIFO, ID
UNC_RAM = 0x50001000   # noncachable RAM (region 0x50 under DTT1 CM 10)


def unc_body(a_nc, a_dev, a_c):
    """the B0 cases on noncachable RAM at a_nc, the test device at a_dev and
    cachable RAM at a_c (the address registers set here: a0 = a_nc, a1 = a_c,
    a2 = a_dev):
      - PLA stores and loads .B / .W / .L through (An), (An)+, -(An), d16,
        (d8,An,Xn), abs.L; read-modify-writes; memory to memory both ways
      - MOVEM to and from noncachable RAM (.L long flows, .W), -(An)
      - millicode: MOVES, MOVE to CCR / SR from memory, DIVU.L, a register-
        operand BFEXTU / BFINS, an immediate (byte-wise) BFCHG
      - the test device inside flows: TICK through PLA loads, tests and
        compares, MOVEM.L of TICK / COUNT / FIFO (program order: COUNT is
        read after the TICK in the same instruction), CMPM of TICK against
        COUNT, ADD to a register, DIVU.L by TICK (millicode), MOVES, the
        reset (a store to ID, in a flow and by MOVEM)
    Every value read lands in a register or in cachable memory the checker
    compares; the device's counts are compared at the end."""
    c = [movea("l", imm(a_nc, "l"), 0), movea("l", imm(a_c, "l"), 1), movea("l", imm(a_dev, "l"), 2),
         moveq(4, 5)]
    # stores to noncachable RAM: a pattern
    c += [move("l", Dn(i), post(0)) for i in range(8)]
    c += [move("w", Dn(3), post(0)), move("b", Dn(4), post(0)), move("b", Dn(5), post(0)), move("l", Dn(6), absl(a_nc + 0x40))]
    c += [movea("l", imm(a_nc + 0x60, "l"), 0), move("l", Dn(7), pre(0)), move("w", Dn(1), pre(0)),
          movea("l", imm(a_nc + 0x60, "l"), 0), move("w", Dn(2), d16(0x22, 0)),
          move("l", Dn(3), idx(0x10, 0, "d5", True)), move("b", Dn(6), idx(0x29, 0, "d5", True))]
    # loads
    c += [movea("l", imm(a_nc, "l"), 0)]
    c += [move("l", post(0), Dn(i)) for i in range(4)]
    c += [move("w", ind(0), Dn(4)), move("b", d16(3, 0), Dn(5)), move("l", d16(0x40, 0), Dn(6)),
          moveq(4, 5), move("l", idx(0x8, 0, "d5", True), Dn(7)), move("l", absl(a_nc + 0x18), Dn(0)), movea("l", d16(4, 0), 3),
          add("l", ind(0), 1), sub("w", d16(6, 0), 2), cmp("l", d16(8, 0), 3), tst("l", d16(0xc, 0)), tst("b", absl(a_nc + 1))]
    # read-modify-writes on noncachable RAM
    c += [add_m("l", 1, ind(0)), addq("w", 3, d16(6, 0)), not_("b", d16(9, 0)), eor("l", 2, d16(0x10, 0)),
          addi("l", 0x1234567, d16(0x14, 0)), bit_i("bset", 3, d16(0x15, 0)), neg("l", d16(0x18, 0)), clr("w", d16(0x1c, 0))]
    # memory to memory: noncachable to cachable and back
    c += [movea("l", imm(a_nc, "l"), 3), movea("l", imm(a_c, "l"), 4)]
    c += [move("l", post(3), post(4)) for _ in range(4)]
    c += [move("w", post(4), post(3)), movea("l", imm(a_nc + 0x10, "l"), 3), movea("l", imm(a_c + 0x10, "l"), 4),
          move("l", d16(0x20, 4), d16(0x30, 3)), move("l", d16(0x24, 3), d16(0x34, 4))]
    c += [addx_m("l", 3, 4), subx_m("w", 4, 3), movea("l", imm(a_nc + 0x10, "l"), 3), movea("l", imm(a_c + 0x10, "l"), 4),
          cmpm("l", 3, 4), cmpm("w", 4, 3)]
    # MOVEM to and from noncachable RAM (long flows: 12 and 14 registers)
    c += [movea("l", imm(a_nc + 0x100, "l"), 3), movem_st("l", "d0-d7/a4-a7", ind(3)),
          movem_ld("l", ind(3), "d0-d7/a4-a6"), movem_st("w", "d0-d7/a4-a6", d16(0x40, 3)),
          movem_ld("w", d16(0x40, 3), "d0-d4"), movea("l", imm(a_nc + 0x200, "l"), 5), movem_st("l", "d0-d7/a0-a4", pre(5)),
          movea("l", imm(a_nc + 0x100, "l"), 3), movem_ld("l", post(3), "d0-d7/a4-a6"),
          movem_ld("l", d16(-0x40, 3), "d0-d1")]
    # millicode on noncachable RAM: MOVES (SFC / DFC 5), MOVE to CCR / SR,
    # DIVU.L 64-bit, register-operand bitfields, a byte-wise BFCHG
    c += [moveq(5, 0), movec_to("d0", "sfc"), movec_to("d0", "dfc"), movea("l", imm(a_nc, "l"), 0)]
    c += [moves("l", d16(4, 0), "d3", False), moves("w", d16(8, 0), "d4", True), moves("b", d16(0xb, 0), "d4", False),
          move("w", imm(0x2000, "w"), d16(0x50, 0)), move("w", imm(0x0015, "w"), d16(0x52, 0)),
          move_to_sr(d16(0x50, 0)), move_to_ccr(d16(0x52, 0)),
          move("l", imm(77, "l"), d16(0x54, 0)), moveq(0, 1), move("l", imm(100000, "l"), Dn(2)),
          divl(d16(0x54, 0), 2, 1, False, True), moveq(6, 1), moveq(20, 2),
          bf_r("bfextu", d16(0x20, 0), 1, 2, 3), bf_r("bfins", d16(0x28, 0), 1, 2, 3),
          bf("bfchg", d16(0x32, 0), 2, 19), bf("bfextu", d16(0x32, 0), 3, 18, 4)]
    # the test device in flows (a2 = TICK; COUNT at 4, FIFO at 8, ID at 12)
    c += [move("l", imm(0, "l"), d16(12, 2))]                    # reset (a store in a flow)
    c += [move("l", ind(2), Dn(0)), move("l", d16(8, 2), Dn(1)), move("l", absl(a_dev), Dn(2)),
          move("w", d16(2, 2), Dn(3)), move("b", d16(11, 2), Dn(4)), tst("l", ind(2)), tst("l", d16(8, 2)),
          add("l", ind(2), 0), cmp("l", d16(4, 2), 0), moveq(4, 5), move("l", idx(4, 2, "d5", True), Dn(6))]
    c += [move("l", ind(2), ind(1)), move("l", d16(8, 2), d16(4, 1)), move("l", d16(4, 2), d16(8, 1))]
    c += [movem_ld("l", ind(2), "d0-d2"), movem_ld("l", ind(2), "d3-d4"), movem_ld("w", d16(8, 2), "d5-d6"),
          movem_ld("l", ind(2), "d0-d3/a4-a6"), movem_ld("l", ind(2), "d0-d7/a4-a6")]
    c += [movea("l", imm(a_dev, "l"), 3), movea("l", imm(a_dev + 4, "l"), 4), cmpm("l", 3, 4),
          movea("l", imm(a_dev + 8, "l"), 3), movea("l", imm(a_dev + 4, "l"), 4), cmpm("l", 3, 4)]
    c += [moveq(0, 1), move("l", imm(1000000, "l"), Dn(2)), divl(ind(2), 2, 1, False, True),
          moves("l", ind(2), "d6", False), moves("l", d16(8, 2), "d7", False), move_to_ccr(d16(2, 2))]
    c += [move("l", d16(4, 2), Dn(0)), move("l", Dn(0), absl(a_c + 0x80)), moveq(9, 0),
          movem_st("l", "d0-d1", d16(8, 2)), move("l", d16(4, 2), Dn(1))]  # FIFO and ID: a reset
    c += [move("l", ind(2), Dn(2)), move("l", d16(8, 2), Dn(3)), move("l", d16(4, 2), Dn(4))]
    # exceptions with the supervisor stack on noncachable memory: the
    # exception routine's frame stores, RTE's frame loads (millicode), the
    # handlers' frame reads (PLA), the zero-divide assist
    c += [move("l", An(7), absl(a_c + 0xc0)), movea("l", imm(a_nc + 0x3f0, "l"), 7)]
    c += [trap(1), trap(3), move_to_ccr(imm(0x02, "w")), trapv(), moveq(0, 4), divu(Dn(4), 3), divl(Dn(4), 2, 1, False, True),
          pea(d16(0x10, 0)), move("l", post(7), Dn(4)), jsr_pc("unc_sub%x" % a_nc), bcc("t", "unc_skip%x" % a_nc),
          Label("unc_sub%x" % a_nc), move("l", ind(7), Dn(5)), rts(), Label("unc_skip%x" % a_nc)]
    c += [movea("l", absl(a_c + 0xc0), 7)]
    # read the areas back (cachable copies) and leave the registers in the buffer
    c += [movea("l", imm(a_nc, "l"), 0)] + [move("l", d16(4 * k, 0), d16(0x100 + 4 * k, 1)) for k in range(24)]
    return c


def unc_ttr_on():
    """DTT1 over region 0x50 for data, noncachable (CM 10): RAM at 0x50000000
    and the test device; everything else cachable (TC.E = 0)"""
    return [move("l", imm(0x5000c040, "l"), Dn(0)), movec_to("d0", "dtt1")]


def t_unc_ttr():
    """B0: uncached accesses inside flows through a noncachable TTR
    (unc_body); each flow traps (GFAULT_FLOW), then runs again alone in the
    ROB, its uncached accesses in program order"""
    c = unc_ttr_on() + unc_body(UNC_RAM, TDEV, BUF + 0x3000)
    c += [moveq(0, 0), movec_to("d0", "dtt1")] + aregs()
    return exc_env(c)


def t_unc_irq():
    """t_unc_ttr with interrupts enabled (run with --irq-every): an interrupt
    may be taken at a re-run's restart, before the instruction is decoded
    again; none lands inside one"""
    c = [move_to_sr(imm(0x2000, "w"))] + unc_ttr_on() + unc_body(UNC_RAM, TDEV, BUF + 0x3000)
    c += [move_to_sr(imm(0x2700, "w")), moveq(0, 0), movec_to("d0", "dtt1")] + aregs()
    return exc_env(c)


def t_unc_page(p8k=False):
    """B0 under TC.E: noncachable pages (CM 10 and CM 11) in region 0x40, one
    of them mapping the test device's page, the rest of memory under DTT0 /
    ITT0 (cachable).  unc_body on them, then MOVEMs crossing from a cachable
    page into a noncachable one (the first ICQ instruction's accesses
    cached, a later one's uncached)"""
    pg = 0x2000 if p8k else 0x1000
    tcv = 0xc000 if p8k else 0x8000
    ROOT, PT40, PG40 = 0xc0000, 0xc0a00, 0xc0c00
    good = {ROOT + 4 * 0x20: PT40 | 2, PT40: PG40 | 2}
    # page 0, 1: cachable; 2: CM 10 RAM; 3: CM 11 RAM; 4: the device (CM 10)
    for k, d in enumerate([(ACC_PA) | 0x21, (ACC_PA + pg) | 0x21, (ACC_PA + 2 * pg) | 0x41, (ACC_PA + 3 * pg) | 0x61,
                           (TDEV & ~(pg - 1)) | 0x41]):
        good[PG40 + 4 * k] = d
    va = lambda k, off=0: ACC_V + pg * k + off
    c = acc_mmu_on(good, tcv)
    c += unc_body(va(2, 0x100), va(4, TDEV & (pg - 1)), va(1, 0x100))
    c += unc_body(va(3, 0x80), va(4, TDEV & (pg - 1)), va(0, 0x200))
    # MOVEM over the boundary of a cachable page and a noncachable one
    mv = "d0-d7/a4-a6"
    for k, off in ((2, -8), (2, -0x24), (3, -0x20)):
        c += [movea("l", imm(va(k, off), "l"), 3), movem_st("l", mv, ind(3)), movem_ld("l", ind(3), "d0-d7/a4-a6"),
              movem_ld("w", ind(3), "d0-d4")]
    c += [moveq(0, 0)] + [movec_to("d0", ctl) for ctl in ("tc", "dtt0", "itt0", "urp", "srp")] + aregs()
    return exc_env_acc(c)


def t_unc_fault():
    """B0 with access faults: a re-run whose instruction faults after its
    uncached access (q800sim reads the device, faults, and reads it again on
    the restart: so must the core), and faults before it (the access is not
    made).  Region 0x40 page 1 is broken and fixed by h_acc; the device and
    noncachable RAM are under DTT1 (CM 10)"""
    pg = 0x1000
    ROOT, PT40, PG40 = 0xc0000, 0xc0a00, 0xc0c00
    good = {ROOT + 4 * 0x20: PT40 | 2, PT40: PG40 | 2}
    for k in range(4):
        good[PG40 + 4 * k] = (ACC_PA + k * pg) | (0x41 if k == 0 else 0x21)   # page 0 noncachable
    va = lambda k, off=0: ACC_V + pg * k + off
    def brk(addr, v):
        return [move("l", imm(v, "l"), absl(addr)), pflush("a")]
    pgd = PG40 + 4
    c = acc_mmu_on(good, 0x8000) + unc_ttr_on()
    c += [movea("l", imm(TDEV, "l"), 2), movea("l", imm(va(1, 0x10), "l"), 3), movea("l", imm(UNC_RAM, "l"), 0)]
    for bad in (0, good[pgd] | 4):
        # the device read, then the faulting store (a write fault: invalid or W)
        c += brk(pgd, bad) + [move("l", ind(2), ind(3))]
        c += brk(pgd, bad) + [move("l", d16(8, 2), d16(4, 3))]
        c += brk(pgd, bad) + [move("l", ind(0), d16(8, 3))]
        # MOVEM from the device into registers, then a store
        c += [movem_ld("l", ind(2), "d0-d2")] + brk(pgd, bad) + [move("l", Dn(1), d16(12, 3))]
    # the faulting load first, then the device (CMPM: (a3)+ first) -- the
    # device must not be read before the fault
    for k in range(3):
        c += brk(pgd, 0) + [movea("l", imm(va(1, 0x40 + 8 * k), "l"), 3), movea("l", imm(TDEV + 4 * (k & 1), "l"), 4),
                            cmpm("l", 3, 4)]
        c += brk(pgd, 0) + [move("l", d16(0x60, 3), ind(2))]   # a load fault, then a device store (no reset: TICK)
        c += brk(pgd, 0) + [movea("l", imm(va(1, 0x80), "l"), 3), add_m("l", 0, ind(3)), move("l", ind(2), Dn(5))]
    # a MOVEM from a noncachable page over into the broken page (a later ICQ
    # instruction faults after the uncached ones ran; the restart re-runs it all)
    c += [movea("l", imm(va(1, -0x20), "l"), 4), movem_st("l", "d0-d7/a0-a3", ind(4))]
    c += brk(pgd, 0) + [movem_ld("l", ind(4), "d0-d7/a0-a2")]
    c += [move("l", d16(4, 2), Dn(6)), moveq(0, 0)] + [movec_to("d0", ctl) for ctl in ("tc", "dtt0", "dtt1", "itt0", "urp", "srp")] + aregs()
    return exc_env_acc(c)


def t_unc_irqfault():
    """interrupts whose handler (h_brk, armed once per CMPM) breaks the page
    the next CMPM.L (a3)+,(a4)+ reads first ((a3): region 0x40, page 1; (a4)
    the test device's TICK): the CMPM faults on (a3) before any device read
    (h_acc maps the page back, RTE), then traps on (a4) and re-runs.  (It was
    meant to put the break between a GFAULT_FLOW and its re-run, where the
    re-run's program order -- ser_order -- keeps the device read behind the
    faulting (a3); but the front end takes no interrupt at a restart pc
    (fe68k.cc irq_hold), so none lands there: FE68K.md B0)"""
    ROOT, PT40, PG40 = 0xc0000, 0xc0a00, 0xc0c00
    good = {ROOT + 4 * 0x20: PT40 | 2, PT40: PG40 | 2}
    for k in range(4):
        good[PG40 + 4 * k] = (ACC_PA + k * 0x1000) | 0x21
    pgd = PG40 + 4
    env = exc_env([], handlers=dict([(2, "h_acc")] + [(v, "h_brk") for v in range(25, 32)]))
    # (one break per armed CMPM: the body arms CNT + 0x44 before each, h_brk
    # breaks the page only while armed and disarms; without that an
    # interrupt at every restart would break the page forever)
    brk = [Label("h_brk"), tst("l", absw(CNT + 0x44)), bcc("eq", "hb_out"), move("l", imm(0, "l"), absw(CNT + 0x44)),
           move("l", imm(0, "l"), absl(pgd)), pflush("a"), addq("l", 1, absw(CNT + 0x48)), Label("hb_out"), rte()]
    for i, x in enumerate(env):
        if isinstance(x, Label) and x.name == "start":
            env = env[:i] + acc_handler() + brk + env[i:]
            break
    c = acc_mmu_on(good, 0x8000) + unc_ttr_on() + [move_to_sr(imm(0x2000, "w")), moveq(0, 6)]
    for k in range(64):
        c += [move("l", imm(1, "l"), absw(CNT + 0x44)),
              movea("l", imm(ACC_V + 0x1000 + 8 * (k & 15), "l"), 3), movea("l", imm(TDEV, "l"), 4), cmpm("l", 3, 4),
              scc("eq", Dn(5)), add("b", Dn(5), 6)]
    c += [move_to_sr(imm(0x2700, "w")), move("l", absl(TDEV + 4), Dn(7)), move("l", absw(CNT + 0x48), Dn(5)),
          moveq(0, 0)] + [movec_to("d0", ctl) for ctl in ("tc", "dtt0", "dtt1", "itt0", "urp", "srp")] + aregs()
    return env + c


def t_unc_wrongpath():
    """uncached accesses on the wrong path only: 48 cold BNE.S, always taken,
    each behind a divide; the fall-through reads the test device inside a
    flow (TICK into a register, a TST, a MOVEM) and through a one-uop load
    (MOVEA: no flags), and stores to its ID (a reset).  No device access may
    be made: the device's counts must stay 0.  The closing MOVE.L d16(An),Dn
    is one uop (ld.32.f), so its device read runs at the head with no re-run"""
    c = unc_ttr_on() + [movea("l", imm(TDEV, "l"), 5), moveq(1, 3), moveq(9, 4)]
    for k in range(48):
        wrong = [[move("l", ind(5), Dn(1))], [tst("l", d16(8, 5))], [movem_ld("l", ind(5), "d0-d1")],
                 [movea("l", d16(8, 5), 6)], [move("l", Dn(3), d16(12, 5))], [moves("l", ind(5), "d6", False)]][k % 6]
        c += [divu(imm(1, "w"), 4), tst("l", Dn(3)), bcc("ne", "uw%d" % k)] + wrong + [Label("uw%d" % k), addq("l", 1, Dn(2))]
    c += [move("l", d16(4, 5), Dn(7)), moveq(0, 0), movec_to("d0", "dtt1")] + aregs()
    return exc_env(c)


def t_fe_cut():
    """a predicted-taken block that ends inside an instruction (ptr68k's cut
    stop): MOVE.L #imm,D7 whose immediate's first word is a BRA.S, entered in
    turn at that word -- so the predictor has a taken branch there -- and at
    its opword, from each parcel of a line (the last ones cross into the
    next).  The way to the opword is a divide chain, which holds up the takes
    behind it, then 6-37 NOPs: where the takes have stopped just short of the
    opword, the detector is ahead and meets the cut before the front end
    drops the prediction"""
    c = setup_regs() + [moveq(9, 4)]
    for k in range(32):
        c += [move("w", imm(15, "w"), Dn(5)), bra_l("ct%d" % k, "w"), Align(16), Label("ct%d" % k),
              bit_i("btst", 0, Dn(5)), bcc("ne", "cm%d" % k, "w")]
        c += [divu(imm(1, "w"), 4)] * 6 + [nop()] * (6 + k)
        c += [[0x2e3c], Label("cm%d" % k), [0x6004, 0x1234], addq("l", 1, Dn(3)),
              addq("l", 1, Dn(2)), dbcc("f", 5, "ct%d" % k)]
    return c


# opwords whose flow the next word selects (gdec68k's inc): each with operands
# in d1, d2, fp0, fp1 or at a0
INC_OPS = [
    [0xf200, 0x00a2], [0xf200, 0x0018], [0xf201, 0x6080], [0xf201, 0x4080],   # FADD.X, FABS.X, FMOVE.L FP1,D1, FMOVE.L D1,FP1
    [0xf210, 0x44a2], [0xf228, 0x44a2, 0x0010], [0xf228, 0x6480, 0x0010],     # FADD.S (a0) and d16(a0), FMOVE.S FP1,d16(a0)
    [0x4c01, 0x2000], [0x4c01, 0x2c03], [0x4c28, 0x2000, 0x0010],             # MULU.L, MULS.L (64 bits), MULU.L d16(a0)
    [0x4c41, 0x2002], [0x4c41, 0x2003],                                       # DIVU.L
    [0xe9c1, 0x2108], [0xefc1, 0x2108], [0xe9e8, 0x2108, 0x0010], [0xefe8, 0x2108, 0x0010],   # BFEXTU, BFINS
    [0x04d0, 0x2000], [0x0e90, 0x2000], [0xf620, 0x9000],                     # CMP2.L, MOVES.L, MOVE16
    [0xf210, 0xd081], [0xf228, 0xf081, 0x0010], [0xf210, 0xd810], [0xf210, 0xa800],   # FMOVEM.X both ways, list in D1, FPSR
    [0xf210, 0x6880], [0xf210, 0x4880], [0xf230, 0x4880, 0x1010],             # FMOVE.X FP1,(a0), (a0),FP1, 16(a0,d1.w),FP1
    [0xf23c, 0x4480, 0x3f80, 0x0000], [0xf23c, 0x5480, 0x3ff0, 0x0000, 0x0000, 0x0000],   # FMOVE.S, .D immediate
]


def t_fe_cut_inc():
    """t_fe_cut for the opwords whose flow the next word selects: that word is
    a BRA.S, entered in turn there and at the opword"""
    c = setup_regs()
    ops = [0x4c28, 0x4c68, 0xe9e8, 0xefe8, 0xf228]   # MULU.L, DIVU.L, BFEXTU, BFINS, FMOVE.L FP0 with d16(a0)
    for k in range(40):
        c += [move("w", imm(15, "w"), Dn(5)), move("l", imm(0x12345, "l"), d16(16, 0)),   # (no divide by 0)
              bra_l("ci%d" % k, "w"), Align(16), Label("ci%d" % k), bit_i("btst", 0, Dn(5)), bcc("ne", "cn%d" % k, "w")]
        c += [divu(imm(1, "w"), 4)] * 6 + [nop()] * (6 + k // 5)
        c += [[ops[k % 5]], Label("cn%d" % k), [0x6004, 0x0010], addq("l", 1, Dn(3)),
              addq("l", 1, Dn(2)), dbcc("f", 5, "ci%d" % k)]
    return c


def t_fe_cut_smc():
    """code rewritten in place (t_smc's contract) where the predictor still has
    the old code's RTS: at each word but the last of each INC_OPS instruction,
    from several parcels of a line.  The fetched block ends inside the new
    instruction, and the front end must drop the prediction"""
    c = setup_regs()
    n = 0
    for op in INC_OPS:
        for j in range(len(op) - 1):
            for k in range(3):
                f = "cs%d" % n
                c += [moveq(9, 1), bra_l(f + "go", "w"), Align(16)] + [nop()] * ((3 * n) % 8) + [Label(f)]
                c += [op, nop(), rts(), Label(f + "go"), lea_pc(f, 3)]
                c += [move("w", imm(0x4e75, "w"), d16(2 * j, 3)), cpush("bc", "all")]
                c += [jsr(d16(2 * j, 3))] * 3
                c += [move("w", imm(op[j], "w"), d16(2 * j, 3)), cpush("bc", "all"), jsr(ind(3)), jsr(ind(3))]
                n += 1
    return c


def t_fe_odd():
    """fetch at an odd address, on the wrong path only (ptr68k's odd stop):
    48 cold BNE.S, always taken, each behind a divide; the fall-through is a
    BRA.S, a BRA.W or a JMP abs.L to an odd address"""
    c = setup_regs() + [moveq(1, 3), moveq(9, 4)]
    for k in range(48):
        wrong = [[0x6001], [0x6000, 0x0021], [0x4ef9, 0x0001, 0x0101]][k % 3]
        c += [divu(imm(1, "w"), 4), tst("l", Dn(3)), bcc("ne", "ow%d" % k), wrong, Label("ow%d" % k), addq("l", 1, Dn(2))]
    return c


# ---- B1 / B2: the Quadra 800 board (ooo_core --q800: an ELF through q800sim's
# load_linux; directed.TESTS entries with "_q800": the ELF's code, the
# options) ----
Q8_RAM_MB = 128
Q8_APPEND = "root=/dev/sda5 console=ttyS0 b1=bootinfo"
Q8_INITRD = bytes((0x5a + 7 * i) & 0xff for i in range(0x1234))


def _rol(v, n):
    return ((v << n) | (v >> (32 - n))) & 0xffffffff


def q8_bootinfo(ram_mb=Q8_RAM_MB, append=Q8_APPEND, initrd=Q8_INITRD):
    """q800sim's load_linux records (q800.cc), in order: (tag, data bytes);
    the RNG seed's data as None (its bytes come from std::mt19937)"""
    def w(*xs):
        return b"".join(x.to_bytes(4, "big") for x in xs)
    ram = ram_mb << 20
    recs = [(0x0001, w(3)), (0x0003, w(4)), (0x0004, w(4)), (0x0002, w(4)), (0x800a, w(2)), (0x8000, w(35)),
            (0x8009, w(ram_mb)), (0x0005, w(0, ram)), (0x8001, w(0xf9000e00)), (0x8002, w(8)),
            (0x8004, w((600 << 16) | 800)), (0x8003, w(0x340)), (0x8006, w(0x5000c020))]
    if append:
        sz = (4 + len(append) + 1 + 3) & ~3
        recs.append((0x0007, append.encode() + b"\0" * (sz - 4 - len(append))))
    recs.append((0x0008, None))
    if initrd:
        recs.append((0x0006, w((ram - len(initrd)) & ~0xfff, len(initrd))))
    recs.append((0x0000, b""))
    return recs


def q8_bootinfo_sum(recs):
    """the checksum t_q8_bootinfo computes: per record d7 = rol(d7, 5) ^ tag
    ^ size << 16, then per data word (not the RNG seed's) d7 = rol(d7, 5) ^ word"""
    d7 = 0
    for tag, data in recs:
        size = 4 + (36 if data is None else len(data))
        d7 = _rol(d7, 5) ^ tag ^ (size << 16)
        if data is not None:
            for i in range(0, len(data), 2):
                d7 = _rol(d7, 5) ^ int.from_bytes(data[i:i + 2], "big")
    return d7


def t_q8_bootinfo(bi=0):
    """B1: a bare-metal "kernel" walks the bootinfo records q800sim's
    load_linux put past its end (bi): each record's tag, size and data words
    (the RNG seed's skipped) into a checksum, copied to RAM at 0x3000; the
    command line copied to 0x2000; the initrd's first and last longwords
    (RAMDISK's base and size); then the record count and the checksum against
    the expected ones (else TAS: out of the slice, so the run fails).  The
    checker compares every register and memory with the reference, which reads
    the same records from its image."""
    recs = q8_bootinfo()
    c = [movea("l", imm(0x8000, "l"), 7), movea("l", imm(bi, "l"), 0), movea("l", imm(0x3000, "l"), 1),
         moveq(0, 6), moveq(0, 7)]
    c += [Label("bi_rec"), moveq(0, 0), moveq(0, 1), move("w", post(0), Dn(0)), move("w", post(0), Dn(1)),
          addq("l", 1, Dn(6)), move("w", Dn(0), post(1)), move("w", Dn(1), post(1)),
          move("l", Dn(1), Dn(2)), swap(2), clr("w", Dn(2)), shift_i("ro", True, "l", 5, 7), eor("l", 0, Dn(7)), eor("l", 2, Dn(7)),
          move("l", Dn(1), Dn(2)), subq("l", 4, Dn(2)), shift_i("ls", False, "l", 1, 2),
          cmpi("w", 0x0008, Dn(0)), bcc("ne", "bi_words"), adda("l", Dn(2), 0), adda("l", Dn(2), 0), bcc("t", "bi_next"),
          Label("bi_words"), cmpi("w", 0x0007, Dn(0)), bcc("ne", "bi_w0"), move("l", An(0), absl(0x2ffc)),
          Label("bi_w0"), bcc("t", "bi_wtst"),
          Label("bi_wl"), move("w", post(0), Dn(3)), move("w", Dn(3), post(1)), shift_i("ro", True, "l", 5, 7), eor("l", 3, Dn(7)),
          Label("bi_wtst"), dbcc("f", 2, "bi_wl"),
          Label("bi_next"), cmpi("w", 0x0006, Dn(0)), bcc("ne", "bi_nrd"),
          move("l", d16(-8, 0), Dn(4)), move("l", d16(-4, 0), Dn(5)), Label("bi_nrd"),
          tst("w", Dn(0)), bcc("ne", "bi_rec", "w")]
    # the initrd: its first and last longwords, from RAMDISK's base / size (d4, d5)
    c += [movea("l", Dn(4), 2), move("l", ind(2), Dn(3)), adda("l", Dn(5), 2), move("l", d16(-4, 2), Dn(2))]
    # the command line, from its record (its address at 0x2ffc), into 0x2000
    c += [movea("l", absl(0x2ffc), 3), movea("l", imm(0x2000, "l"), 4), Label("bi_cl"), move("b", post(3), post(4)),
          bcc("ne", "bi_cl")]
    rd = Q8_INITRD
    c += [cmpi("l", len(recs), Dn(6)), bcc("ne", "bi_fail", "w"), cmpi("l", q8_bootinfo_sum(recs), Dn(7)),
          bcc("ne", "bi_fail", "w"), cmpi("l", int.from_bytes(rd[:4], "big"), Dn(3)), bcc("ne", "bi_fail", "w"),
          cmpi("l", int.from_bytes(rd[-4:], "big"), Dn(2)), bcc("ne", "bi_fail", "w"), bcc("t", "bi_done", "w"), Label("bi_fail"), [0x4ad0], Label("bi_done")]
    return c


def q8_elf(fn):
    """the ELF of a --q800 test whose code depends on where its bootinfo
    starts: built twice (the code's size does not depend on the address)"""
    bi = elf_end(fn(0))
    return elf(fn(bi))


VIA1, VIA2 = 0x50000000, 0x50002000


def t_q8_via(bi=0):
    """B2: bare-metal device accesses under a DTT (DTT1 over 0x50-0x5f,
    noncachable; DTT0 over 0xf9, noncachable: VRAM and the DAFB): VIA1 and
    VIA2 registers read and written (data direction, output, the interrupt
    enable and flag registers, timer 1 loaded and its counter read as it
    counts: values from the board's clock, the reference's instruction
    count), byte reads through PLA flows (serialized re-runs) and MOVEM, the
    I/O window's mirror, the SCC's status, the machine ID, a DAFB register,
    VRAM (the image), 0x50f00000 (the I/O mirror: no test device in board
    mode).  The reference replays every device read the RTL made and compares
    every device write"""
    c = [movea("l", imm(0x8000, "l"), 7), move("l", imm(0x500fc040, "l"), Dn(0)), movec_to("d0", "dtt1"),
         move("l", imm(0xf900c040, "l"), Dn(0)), movec_to("d0", "dtt0"),
         movea("l", imm(VIA1, "l"), 0), movea("l", imm(VIA2, "l"), 1), movea("l", imm(0x3000, "l"), 2)]
    R = lambda n: n * 0x200      # VIA register n
    # VIA1: DDRB (2) / ORB (0), DDRA (3) / ORA (15); IER (14), IFR (13)
    c += [move("b", d16(R(2), 0), Dn(1)), move("b", d16(R(0), 0), Dn(2)), move("b", d16(R(14), 0), Dn(3)),
          move("b", d16(R(13), 0), Dn(4)), move("b", Dn(1), post(2)), move("b", Dn(2), post(2)), move("b", Dn(3), post(2)),
          move("b", Dn(4), post(2))]
    c += [move("b", imm(0x7f, "b"), d16(R(14), 0)), move("b", imm(0x7f, "b"), d16(R(13), 0)),
          move("b", d16(R(14), 0), Dn(5)), move("b", imm(0xf7, "b"), d16(R(2), 1)), move("b", d16(R(2), 1), Dn(6))]
    # timer 1: latch 0x0400, start it (T1C-H), read the counter as it runs
    c += [move("b", imm(0x00, "b"), d16(R(6), 0)), move("b", imm(0x04, "b"), d16(R(5), 0))]
    for k in range(8):
        c += [move("b", d16(R(4), 0), Dn(k % 8)), move("b", d16(R(5), 0), post(2))] + [nop()] * (k * 3)
    c += [movem_ld("w", d16(R(4), 0), "d0-d1"), move("b", d16(R(13), 0), Dn(2)), tst("b", d16(R(13), 0)),
          move("b", d16(R(4), 0), Dn(3)), move("b", d16(R(13), 0), Dn(4))]
    # the I/O window's mirror (0x50040000 is VIA1 again), the SCC's RR0, the machine ID
    c += [move("b", absl(0x50040000 + R(2)), Dn(5)), move("b", absl(0x5000c020), Dn(6)), move("l", absl(0x5ffffffc), Dn(7))]
    # (0x50f00000, the side-effect test device's address without a board, is
    # the I/O window's mirror here: VIA1's ORB, a word read is two byte reads)
    c += [move("w", absl(0x50f00000), Dn(3)), move("l", Dn(3), post(2))]
    c += [move("l", Dn(5), post(2)), move("l", Dn(6), post(2)), move("l", Dn(7), post(2))]
    # the DAFB, VRAM
    c += [move("l", imm(0x12345678, "l"), absl(0xf9800010)), move("l", absl(0xf9800010), Dn(1)),
          move("l", imm(0xcafef00d, "l"), absl(0xf9000e00)), move("l", absl(0xf9000e00), Dn(2)),
          move("l", Dn(1), post(2)), move("l", Dn(2), post(2))]
    c += [moveq(0, 0), movec_to("d0", "dtt0"), movec_to("d0", "dtt1")]
    return c


def t_q8_mis(bi=0):
    """MA on the board: misaligned device accesses (DTT1, noncachable) in
    regions the board composes from bytes -- VIA1 / VIA2 registers (a word or
    longword at an odd or 2 mod 4 address is the byte registers in turn),
    the SCC's status -- each the re-run's byte pieces, which the reference's
    one access (q800sim's) replays from; misaligned writes to VIA2's DDRB
    pair; aligned device reads and writes inside an instruction whose other
    access is misaligned (they are split too); VRAM (the image) across a
    16-byte line and RAM across a page"""
    c = [movea("l", imm(0x8000, "l"), 7), move("l", imm(0x500fc040, "l"), Dn(0)), movec_to("d0", "dtt1"),
         move("l", imm(0xf900c040, "l"), Dn(0)), movec_to("d0", "dtt0"),
         movea("l", imm(VIA1, "l"), 0), movea("l", imm(VIA2, "l"), 1), movea("l", imm(0x3001, "l"), 2)]
    R = lambda n: n * 0x200
    c += [move("w", d16(R(2) - 1, 0), Dn(1)), move("l", d16(R(13) - 3, 0), Dn(2)), move("w", d16(R(14) - 1, 0), Dn(3)),
          move("l", d16(R(3) - 2, 0), Dn(4)), move("b", Dn(1), post(2)), move("l", Dn(2), post(2)),
          move("l", Dn(3), post(2)), move("l", Dn(4), post(2))]
    c += [move("w", imm(0xf7f7, "w"), d16(R(2) - 1, 1)), move("w", d16(R(2) - 1, 1), Dn(5)),
          move("l", absl(0x5000c01f), Dn(6)), move("l", Dn(5), post(2)), move("l", Dn(6), post(2))]
    # an aligned device write in an instruction whose read is misaligned
    # (the re-run splits it too: VIA2's DDRB, then DDRA, as bytes)
    c += [movea("l", imm(0x3101, "l"), 3), move("w", imm(0x3f5a, "w"), ind(3)), move("w", post(3), d16(R(2), 1)),
          move("b", d16(R(2), 1), Dn(0)), move("l", Dn(0), post(2))]
    # VRAM across a line, RAM across a page
    c += [move("l", imm(0xcafef00d, "l"), absl(0xf9000e0e)), move("l", absl(0xf9000e0d), Dn(1)),
          movea("l", imm(0x4ffe, "l"), 3), move("l", Dn(1), ind(3)), move("l", d16(1, 3), Dn(2)),
          move("l", Dn(1), post(2)), move("l", Dn(2), post(2))]
    c += [moveq(0, 0), movec_to("d0", "dtt0"), movec_to("d0", "dtt1")]
    return c


def t_q8_mis_devfirst(bi=0):
    """MA: a device read ahead of a misaligned access in one instruction.
    Before U2 the first attempt (a B0 re-run) read the device and the
    misaligned store re-ran the instruction split, reading it again (q800sim
    reads it once): out of the slice.  U2: the B0 re-run is the uncached
    MOVE routine, whose store word alone re-runs split (a millicode-word MA
    re-run): the device is read once"""
    c = [movea("l", imm(0x8000, "l"), 7), move("l", imm(0x500fc040, "l"), Dn(0)), movec_to("d0", "dtt1"),
         movea("l", imm(VIA1, "l"), 0), movea("l", imm(0x3001, "l"), 2), move("l", d16(0, 0), d16(1, 2))]
    return c


def t_q8_mis_devfirst8k(bi=0):
    """MA with 8K pages (TC.P): a 4K boundary inside an 8K page is not a page
    crossing (one translation), so an access across it is an in-line l1d
    access, not a re-run -- and a device read ahead of it in one instruction
    is made once (Mac OS's SCSI driver: move.l from the ESP's pseudo-DMA
    port to a buffer at 2 mod 4).  VA 0x40000000's 8K pages 0 / 1 map to PA
    0xa0000 / 0xa4000 (not contiguous): a VIA1 longword stored across VA
    0x40001000 (page 0's middle) and read back by VA and by PA (DTT0,
    transparent) across 0xa1000; then a store across VA 0x40002000 (pages 0
    / 1: two translations, the MA re-run) read back from both pages' PAs"""
    ROOT, PT, PG = 0xc0000, 0xc0a00, 0xc0c00
    c = [movea("l", imm(0x8000, "l"), 7), move("l", imm(0x500fc040, "l"), Dn(0)), movec_to("d0", "dtt1"),
         move("l", imm(0x0000c020, "l"), Dn(0)), movec_to("d0", "dtt0"), move("l", imm(0x0000c000, "l"), Dn(0)),
         movec_to("d0", "itt0")]
    for a, v in ((ROOT + 4 * 0x20, PT | 2), (PT, PG | 2), (PG, 0xa0000 | 0x21), (PG + 4, 0xa4000 | 0x21)):
        c += [move("l", imm(v, "l"), absl(a))]
    c += [movea("l", imm(ROOT, "l"), 4), movec_to("a4", "urp"), movec_to("a4", "srp"), pflush("a"),
          move("l", imm(0xc000, "l"), Dn(0)), movec_to("d0", "tc"),
          move("l", imm(0x80008000, "l"), Dn(0)), movec_to("d0", "cacr")]   # (DE: cached pages, as Mac OS)
    # the device read, then the store across the 4K boundary in page 0
    c += [movea("l", imm(VIA1, "l"), 0), movea("l", imm(0x40000ffe, "l"), 2), move("l", d16(0, 0), ind(2)),
          move("l", ind(2), Dn(1)), move("l", absl(0xa0ffe), Dn(2)), move("w", absl(0xa1000), Dn(3))]
    # a load across it, and a store across the 8K boundary (the re-run)
    c += [move("l", imm(0x13572468, "l"), absl(0xa1ffc)), move("l", absl(0x40000ffd), Dn(4)),
          movea("l", imm(0x40001ffe, "l"), 3), move("l", imm(0xcafef00d, "l"), ind(3)),
          move("w", absl(0xa1ffe), Dn(5)), move("w", absl(0xa4000), Dn(6)), move("l", ind(3), Dn(7))]
    c += [moveq(0, 0), movec_to("d0", "cacr"), movec_to("d0", "tc"), pflush("a"), movec_to("d0", "dtt0"),
          movec_to("d0", "itt0"), movec_to("d0", "dtt1")]
    return c


def t_q8_unc_span(bi=0):
    """U2 (FE68K.md "Uncached instructions in millicode"): a device read and
    then a store across a true 8K page boundary in one MOVE -- Mac OS's SCSI
    driver at va 0xd3ffe.  The B0 re-run is the uncached MOVE routine: the
    read is one word, the store another, whose MA re-run splits it alone, so
    the device is read once.  The 8K pages as t_q8_mis_devfirst8k's (VA
    0x40000000 / 0x40002000 -> PA 0xa0000 / 0xa4000, not contiguous); the
    halves are read back by PA (DTT0).  Then the forms: (An)+ destination
    across the boundary, an (An)+ device source into Dn (VIA1's register 0,
    a byte), and an abs.L device source"""
    ROOT, PT, PG = 0xc0000, 0xc0a00, 0xc0c00
    c = [movea("l", imm(0x8000, "l"), 7), move("l", imm(0x500fc040, "l"), Dn(0)), movec_to("d0", "dtt1"),
         move("l", imm(0x0000c020, "l"), Dn(0)), movec_to("d0", "dtt0"), move("l", imm(0x0000c000, "l"), Dn(0)),
         movec_to("d0", "itt0")]
    for a, v in ((ROOT + 4 * 0x20, PT | 2), (PT, PG | 2), (PG, 0xa0000 | 0x21), (PG + 4, 0xa4000 | 0x21)):
        c += [move("l", imm(v, "l"), absl(a))]
    c += [movea("l", imm(ROOT, "l"), 4), movec_to("a4", "urp"), movec_to("a4", "srp"), pflush("a"),
          move("l", imm(0xc000, "l"), Dn(0)), movec_to("d0", "tc"),
          move("l", imm(0x80008000, "l"), Dn(0)), movec_to("d0", "cacr")]   # (DE: cached pages, as Mac OS)
    # the device read, then the store across the 8K boundary (two translations)
    c += [movea("l", imm(VIA1, "l"), 0), movea("l", imm(0x40001ffe, "l"), 3), move("l", d16(0, 0), ind(3)),
          move("w", absl(0xa1ffe), Dn(5)), move("w", absl(0xa4000), Dn(6)), move("l", ind(3), Dn(7))]
    # (An)+ destination across the boundary; an (An)+ device source; abs.L
    c += [movea("l", imm(0x40001ffd, "l"), 3), move("l", d16(0, 0), post(3)), move("l", absl(0xa1ffd), Dn(1)),
          movea("l", imm(VIA1, "l"), 1), move("b", post(1), Dn(2)), move("l", absl(VIA1), Dn(4))]
    c += [moveq(0, 0), movec_to("d0", "cacr"), movec_to("d0", "tc"), pflush("a"), movec_to("d0", "dtt0"),
          movec_to("d0", "itt0"), movec_to("d0", "dtt1")]
    return c


BE_LOG, BE_CNT = 0x3000, 0x2ff0


def t_q8_buserr(bi=0):
    """Bus errors: device reads the board answers with a bus error (the
    empty NuBus slot space, DTT0 over 0xf8-0xff noncachable; pa f9ffffff is
    Linux's NuBus probe) become access faults: vector 2, a format 7 frame
    with SSW.ATC clear (q800sim's access1).  h_be logs the SSW, FA, EA,
    format / vector and stacked pc at BE_LOG, counts, and resumes at the
    probe's recovery label (a5: as Linux's hwreg_present).  Probes: PLA
    loads .B / .W / .L (absolute, (An), d16(An)), TST, a read-modify-write
    ADD (the read faults), MOVEM.L (a long flow), MOVE to CCR (millicode),
    MOVES under SFC 1 and 5 (the SSW's TM), each followed by a good VIA1 read
    and a RAM store; then two loads through a 4K page mapping VA 0x40000000
    to pa 0xfa000000 (FA is the VA).  The log is compared with the
    reference's memory"""
    h = {2: ["h_be", [move("w", d16(12, 7), post(4)), move("l", d16(20, 7), post(4)), move("l", d16(8, 7), post(4)),
                      move("w", d16(6, 7), post(4)), move("l", d16(2, 7), post(4)), move("l", An(5), d16(2, 7)),
                      addq("l", 1, absw(BE_CNT)), rte()]]}
    c = [move("l", imm(0xf807c040, "l"), Dn(0)), movec_to("d0", "dtt0"), clr("l", absw(BE_CNT)),
         movea("l", imm(BE_LOG, "l"), 4), movea("l", imm(VIA1, "l"), 2), movea("l", imm(0x3800, "l"), 3),
         movea("l", imm(0xfa000000, "l"), 0), movea("l", imm(0xfc000100, "l"), 1)]
    probes = [([], x) for x in (move("b", absl(0xf9ffffff), Dn(0)), move("w", absl(0xfa000000), Dn(1)),
                                move("l", absl(0xfb000010), Dn(2)), move("b", ind(0), Dn(3)), move("l", d16(0x40, 1), Dn(4)),
                                tst("b", absl(0xfe0000ff)), add_m("l", 1, absl(0xfd000020)),
                                movem_ld("l", ind(1), "d0-d3"), move_to_ccr(absl(0xff000000)))]
    probes += [([moveq(1, 6), movec_to("d6", "sfc")], moves("l", absl(0xfb000000), "d5", False)),
               ([moveq(5, 6), movec_to("d6", "sfc")], moves("w", d16(2, 0), "d6", False))]
    for k, (pre, last) in enumerate(probes):
        c += pre + [lea_pc("be_r%d" % k, 5), last, Label("be_r%d" % k),
                    move("b", d16(VR(2), 2), Dn(7)), move("l", imm(0x1000 + k, "l"), post(3))]
    # through the MMU (VA != PA: FA is the VA): region 0 under ITT0 / DTT0
    # (acc_mmu_on), VA 0x40000000's page -> PA 0xfa000000, noncachable (CM 10)
    ROOT, PT, PG = 0xc0000, 0xc0a00, 0xc0c00
    c += acc_mmu_on({ROOT + 4 * 0x20: PT | 2, PT: PG | 2, PG: 0xfa000000 | 0x41}, 0x8000)
    mmu = [([], move("l", absl(0x40000010), Dn(0))), ([], move("b", absl(0x40000fff), Dn(1)))]
    for k, (pre, last) in enumerate(mmu, len(probes)):
        c += pre + [lea_pc("be_r%d" % k, 5), last, Label("be_r%d" % k),
                    move("b", d16(VR(2), 2), Dn(7)), move("l", imm(0x1000 + k, "l"), post(3))]
    c += [moveq(0, 0), movec_to("d0", "tc"), pflush("a"), movec_to("d0", "dtt0"), movec_to("d0", "itt0"),
          cmpi("l", len(probes) + len(mmu), absw(BE_CNT)), bcc("eq", "be_ok"), [0x4ad0], Label("be_ok")]
    return q8_prog(c, h)

# ---- B3: the SCC console (the board's escc_t, channel A: Linux's ttyS0) ----
SCC_A_CTL, SCC_A_DATA = 0x5000c022, 0x5000c026
GETC_POLLS = 4000


def q8_io_on():
    """DTT1 over 0x50-0x5f (the I/O window), noncachable"""
    return [move("l", imm(0x500fc040, "l"), Dn(0)), movec_to("d0", "dtt1")]


def scc_wr(reg, v):
    """write SCC channel A register reg (a0: its control port): the pointer
    in WR0, then the value"""
    return [move("b", imm(reg, "b"), ind(0)), move("b", imm(v, "b"), ind(0))]


def scc_init(rx_int=False):
    """a0 / a1: channel A's control / data ports; a hard reset (WR9), 8 bits
    x16 (WR4), the receiver on (WR3), the transmitter on (WR5), local loopback
    off (WR14: the reset value has it on), interrupts on every received
    character or none (WR1)"""
    return ([movea("l", imm(SCC_A_CTL, "l"), 0), movea("l", imm(SCC_A_DATA, "l"), 1)] + scc_wr(9, 0xc0) +
            scc_wr(4, 0x44) + scc_wr(3, 0xc1) + scc_wr(5, 0xe8) + scc_wr(14, 0x00) + scc_wr(1, 0x10 if rx_int else 0x00))


def scc_subs():
    """the console subroutines (a0 / a1 the SCC's ports): putc (d0, polled on
    RR0's Tx empty), getc (into d0, polled on RR0's Rx available; after
    GETC_POLLS polls with nothing, TAS: out of the slice, the run fails),
    puthex
    (d3: 8 hex digits, d0-d2 clobbered)"""
    return [Label("putc"), bit_i("btst", 2, ind(0)), bcc("eq", "putc"), move("b", Dn(0), ind(1)), rts(),
            Label("getc"), move("l", imm(GETC_POLLS, "l"), Dn(5)),
            Label("gc_l"), bit_i("btst", 0, ind(0)), bcc("ne", "gc_got"), subq("l", 1, Dn(5)), bcc("ne", "gc_l"),
            [0x4ad0],
            Label("gc_got"), move("b", ind(1), Dn(0)), rts(),
            Label("puthex"), moveq(7, 2),
            Label("ph_l"), shift_i("ro", True, "l", 4, 3), move("l", Dn(3), Dn(0)), andi("l", 15, Dn(0)),
            cmpi("l", 10, Dn(0)), bcc("lt", "ph_d"), addq("l", 7, Dn(0)), Label("ph_d"), addi("l", 0x30, Dn(0)),
            bsr("putc", "w"), dbcc("f", 2, "ph_l"), rts()]


def puts(text):
    c = []
    for ch in text:
        c += [moveq(ord(ch), 0), bsr("putc", "w")]
    return c


def q8_prog(body, handlers=None):
    """a --q800 program: the stack, the I/O window under DTT1, the console,
    body, then DTT1 off (the end opword).  handlers ({vector: [label, code]}):
    a vector table (VBR) whose other entries go to TAS (out of the slice:
    an unexpected exception fails the run)"""
    c = [bra_l("start", "w")] + scc_subs()
    if handlers is not None:
        c += [Align(4), Label("vtab")] + [lw_label(handlers[v][0] if v in handlers else "h_bad") for v in range(256)]
        c += [Label("h_bad"), [0x4ad0]]
        for v in sorted(handlers):
            c += [Label(handlers[v][0])] + handlers[v][1]
    c += [Label("start"), movea("l", imm(0x8000, "l"), 7)] + q8_io_on()
    if handlers is not None:
        c += [lea_pc("vtab", 3), movec_to("a3", "vbr")]
    return c + body + [moveq(0, 0), movec_to("d0", "dtt1")]


def t_q8_hello(bi=0):
    """B3: polled console output: "hello, q800" on the SCC's channel A (the
    board prints it; --console-out has it)"""
    return q8_prog(scc_init() + puts("hello, q800\r\n"))


def t_q8_echo(bi=0):
    """B3: polled console input: the program prints a prompt and echoes what
    it reads (RR0's Rx available, then the data port) until a CR, each
    character also kept at 0x3000; the console script (q800sim's syntax)
    waits for the prompt and types "abc\r".  The keys reach the RTL only
    through device reads, which the reference replays"""
    c = scc_init() + puts("ready> ") + [movea("l", imm(0x3000, "l"), 2), moveq(0, 4)]
    c += [Label("e_l"), bsr("getc", "w"), move("b", Dn(0), post(2)), addq("l", 1, Dn(4)), bsr("putc", "w"),
          cmpi("b", 13, Dn(0)), bcc("ne", "e_l")]
    return q8_prog(c + puts("\r\nok\r\n"))


# ---- B4: the board's interrupts (VIA1 level 6, the SCC level 4: the A/UX
# table, VIA1 port B bit 6 low) ----
VR = lambda n: n * 0x200      # VIA register n
T1_CNT, RX_CNT, RX_FLAG, RX_BUF = 0x3000, 0x3004, 0x3008, 0x3100
T1_LATCH, T1_LOOPS = 0x60, 50000


def t_q8_via_t1(bi=0):
    """B4: VIA1 timer 1 free-running (ACR 0x40, latch T1_LATCH: an interrupt
    every T1_LATCH + 2 VIA cycles, ~3100 instructions at q800sim's 40 ns per
    instruction), its interrupt enabled (IER), the SR mask 0, a loop of
    2 * T1_LOOPS instructions; the level 6 handler counts and clears the flag
    (a read of T1C-L).  Then the mask back to 7 and the count printed: it
    must be q800sim's for the same ELF (run_m68k.py runs q800sim)"""
    h = {30: ["h_t1", [move("b", d16(VR(4), 2), Dn(7)), addq("l", 1, absw(T1_CNT)), rte()]]}
    c = scc_init() + [clr("l", absw(T1_CNT)), movea("l", imm(VIA1, "l"), 2),
                      move("b", imm(0x7f, "b"), d16(VR(14), 2)), move("b", imm(0x7f, "b"), d16(VR(13), 2)),
                      move("b", imm(0x40, "b"), d16(VR(11), 2)), move("b", imm(T1_LATCH & 0xff, "b"), d16(VR(6), 2)),
                      move("b", imm(T1_LATCH >> 8, "b"), d16(VR(5), 2)), move("b", imm(0xc0, "b"), d16(VR(14), 2)),
                      move_to_sr(imm(0x2000, "w")), move("l", imm(T1_LOOPS, "l"), Dn(1)),
                      Label("t1_l"), subq("l", 1, Dn(1)), bcc("ne", "t1_l"),
                      move_to_sr(imm(0x2700, "w")), move("b", imm(0x7f, "b"), d16(VR(14), 2))]
    c += puts("T1 ticks=") + [move("l", absw(T1_CNT), Dn(3)), bsr("puthex", "w")] + puts("\r\nDONE\r\n")
    return q8_prog(c, h)


def t_q8_scc_rx(bi=0):
    """B4: the SCC's receive interrupt (WR1: on every character; level 4):
    the program prints a prompt and waits with the mask at 0; the console
    script types "xyz\r"; the handler reads each character (which drops the
    request), keeps it at RX_BUF, echoes it, counts, resets the highest IUS
    (WR0 0x38) and sets RX_FLAG on the CR.  Then the count is printed: it and
    the echo must be q800sim's"""
    h = {28: ["h_rx", [move("b", ind(1), Dn(6)), move("b", Dn(6), post(4)), move("b", Dn(6), ind(1)),
                       addq("l", 1, absw(RX_CNT)), move("b", imm(0x38, "b"), ind(0)), cmpi("b", 13, Dn(6)),
                       bcc("ne", "h_rx_r"), move("l", imm(1, "l"), absw(RX_FLAG)), Label("h_rx_r"), rte()]]}
    c = scc_init(rx_int=True) + [clr("l", absw(RX_CNT)), clr("l", absw(RX_FLAG)), movea("l", imm(RX_BUF, "l"), 4)]
    c += puts("ready> ") + [move_to_sr(imm(0x2000, "w")), move("l", imm(20000, "l"), Dn(5)),
                            Label("rx_w"), tst("l", absw(RX_FLAG)), bcc("ne", "rx_done"), subq("l", 1, Dn(5)),
                            bcc("ne", "rx_w"), [0x4ad0], Label("rx_done"), move_to_sr(imm(0x2700, "w"))]
    c += puts("\r\ngot ") + [move("l", absw(RX_CNT), Dn(3)), bsr("puthex", "w")] + puts("\r\nDONE\r\n")
    return q8_prog(c, h)


def t_q8_via_race(bi=0):
    """B4: a level that drops before the core takes it.  VIA1 timer 1 as in
    q8_via_t1 (a shorter latch), while the loop itself reads T1C-L (a one-uop
    MOVEA word load, which clears the T1 flag when it reaches the ROB head)
    with the mask at 0.  The front end decides to take level 6 ahead of
    retirement; when an older read has dropped it by then, the core and the
    reference still take it there (q800sim, which looks at every boundary,
    would not).  The handler counts its entries and those that found no T1
    flag in the IFR"""
    h = {30: ["h_t1", [move("b", d16(VR(13), 2), Dn(7)), addq("l", 1, absw(T1_CNT)), bit_i("btst", 6, Dn(7)),
                       bcc("ne", "h_t1_r"), addq("l", 1, absw(RX_CNT)), Label("h_t1_r"),
                       move("b", d16(VR(4), 2), Dn(7)), rte()]]}
    c = scc_init() + [clr("l", absw(T1_CNT)), clr("l", absw(RX_CNT)), movea("l", imm(VIA1, "l"), 2),
                      move("b", imm(0x7f, "b"), d16(VR(14), 2)), move("b", imm(0x7f, "b"), d16(VR(13), 2)),
                      move("b", imm(0x40, "b"), d16(VR(11), 2)), move("b", imm(0x18, "b"), d16(VR(6), 2)),
                      move("b", imm(0x00, "b"), d16(VR(5), 2)), move("b", imm(0xc0, "b"), d16(VR(14), 2)),
                      move_to_sr(imm(0x2000, "w")), move("l", imm(8000, "l"), Dn(1)),
                      Label("tr_l"), movea("w", d16(VR(4), 2), 5), nop(), nop(), subq("l", 1, Dn(1)), bcc("ne", "tr_l"),
                      move_to_sr(imm(0x2700, "w")), move("b", imm(0x7f, "b"), d16(VR(14), 2))]
    c += puts("T1 entries=") + [move("l", absw(T1_CNT), Dn(3)), bsr("puthex", "w")]
    c += puts(" without the flag=") + [move("l", absw(RX_CNT), Dn(3)), bsr("puthex", "w")] + puts("\r\nDONE\r\n")
    return q8_prog(c, h)


# ---- B5: STOP ----
PV_CNT, T2_VAL, STOP_LOOPS = 0x300c, 0x3010, 40


def stop_i(sr): return [0x4e72, sr & 0xffff]


def t_q8_stop(bi=0):
    """B5: STOP #$2000 woken by VIA1 T1 (the q8_via_t1 setup), STOP_LOOPS
    times, the mask back to 7 after each; then a STOP with the level already
    pending (the T1 flag polled with the mask at 7: q800sim still warps to the
    next event first); then the timer's interrupt off and a STOP in user mode
    (a privilege violation, whose handler steps the stacked pc past it; TRAP
    #0 back to supervisor).  The tick and violation counts, T1's counter and
    VIA1 T2's (one-shot from $ffff across the STOPs, so it counts the
    elapsed board time, where T1's free-running counter repeats every period:
    the idle warps must be q800sim's) are printed and must be q800sim's"""
    h = {30: ["h_t1", [move("b", d16(VR(4), 2), Dn(7)), addq("l", 1, absw(T1_CNT)), rte()]],
         8: ["h_pv", [addq("l", 1, absw(PV_CNT)), addq("l", 4, d16(2, 7)), rte()]],
         32: ["h_tr0", [move("w", imm(0x2700, "w"), ind(7)), rte()]]}
    c = scc_init() + [clr("l", absw(T1_CNT)), clr("l", absw(PV_CNT)), movea("l", imm(VIA1, "l"), 2),
                      move("b", imm(0x7f, "b"), d16(VR(14), 2)), move("b", imm(0x7f, "b"), d16(VR(13), 2)),
                      move("b", imm(0x40, "b"), d16(VR(11), 2)), move("b", imm(T1_LATCH & 0xff, "b"), d16(VR(6), 2)),
                      move("b", imm(T1_LATCH >> 8, "b"), d16(VR(5), 2)), move("b", imm(0xc0, "b"), d16(VR(14), 2)),
                      move("b", imm(0xff, "b"), d16(VR(8), 2)), move("b", imm(0xff, "b"), d16(VR(9), 2)),
                      move("l", imm(STOP_LOOPS, "l"), Dn(1)),
                      Label("st_l"), stop_i(0x2000), move_to_sr(imm(0x2700, "w")), subq("l", 1, Dn(1)),
                      bcc("ne", "st_l"),
                      Label("st_p"), move("b", d16(VR(13), 2), Dn(7)), bit_i("btst", 6, Dn(7)), bcc("eq", "st_p"),
                      stop_i(0x2000), move_to_sr(imm(0x2700, "w")),
                      clr("l", absw(T2_VAL)), move("b", d16(VR(9), 2), absw(T2_VAL + 2)),
                      move("b", d16(VR(8), 2), absw(T2_VAL + 3)),
                      move("b", imm(0x7f, "b"), d16(VR(14), 2)),
                      movea("l", imm(0x6000, "l"), 3), move_to_usp(3), move_to_sr(imm(0x0000, "w")),
                      stop_i(0x2000), trap(0)]
    c += puts("T1 ticks=") + [move("l", absw(T1_CNT), Dn(3)), bsr("puthex", "w")]
    c += puts(" pv=") + [move("l", absw(PV_CNT), Dn(3)), bsr("puthex", "w")]
    c += puts(" t1c=") + [moveq(0, 3), move("b", d16(VR(5), 2), Dn(3)), bsr("puthex", "w"), moveq(0, 3),
                          move("b", d16(VR(4), 2), Dn(3)), bsr("puthex", "w")]
    c += puts(" t2=") + [move("l", absw(T2_VAL), Dn(3)), bsr("puthex", "w")] + puts("\r\nDONE\r\n")
    return q8_prog(c, h)



RST_W = 0x3020


def t_q8_reset(bi=0):
    """RESET: the reset output high for 512 cycles or more, twice, and nothing in
    the processor changed (the checker compares every register, the flags and
    the stores around it); then one in user state: a privilege violation with
    no pulse, whose handler steps the stacked pc past it"""
    h = {8: ["h_pv", [addq("l", 1, absw(PV_CNT)), addq("l", 2, d16(2, 7)), rte()]],
         32: ["h_tr0", [move("w", imm(0x2700, "w"), ind(7)), rte()]]}
    c = scc_init() + [clr("l", absw(PV_CNT)), move("l", imm(0x12345678, "l"), Dn(4)),
                      move("l", Dn(4), absw(RST_W)), move_to_sr(imm(0x271f, "w")), [0x4e70],
                      bcc("cc", "rs_bad"), move("l", absw(RST_W), Dn(5)), cmp("l", Dn(4), 5), bcc("ne", "rs_bad"),
                      [0x4e70], movea("l", imm(0x6000, "l"), 3), move_to_usp(3), move_to_sr(imm(0x0000, "w")),
                      [0x4e70], trap(0), bra_l("rs_ok", "w"), Label("rs_bad"), [0x4ad0], Label("rs_ok")]
    c += puts("pv=") + [move("l", absw(PV_CNT), Dn(3)), bsr("puthex", "w")] + puts("\r\nDONE\r\n")
    return q8_prog(c, h)


def t_q8_stop_call(bi=0):
    """B5: Linux's idle loop (arch_cpu_idle: STOP #$2000; RTS, called with
    the mask at 7) woken by VIA1 T1, STOP_LOOPS times: the STOP's next
    instruction is a return (the first STOP's line and return cold), and the
    interrupt's RTE and the RTS after it must leave the stack where q800sim's
    does (the stack pointer printed)"""
    h = {30: ["h_t1", [move("b", d16(VR(4), 2), Dn(7)), addq("l", 1, absw(T1_CNT)), rte()]]}
    c = scc_init() + [clr("l", absw(T1_CNT)), movea("l", imm(VIA1, "l"), 2),
                      move("b", imm(0x7f, "b"), d16(VR(14), 2)), move("b", imm(0x7f, "b"), d16(VR(13), 2)),
                      move("b", imm(0x40, "b"), d16(VR(11), 2)), move("b", imm(T1_LATCH & 0xff, "b"), d16(VR(6), 2)),
                      move("b", imm(T1_LATCH >> 8, "b"), d16(VR(5), 2)), move("b", imm(0xc0, "b"), d16(VR(14), 2)),
                      move("l", imm(STOP_LOOPS, "l"), Dn(1)),
                      Label("sc_l"), bsr("sc_idle", "w"), move_to_sr(imm(0x2700, "w")), subq("l", 1, Dn(1)),
                      bcc("ne", "sc_l"),
                      move("b", imm(0x7f, "b"), d16(VR(14), 2)), bra_l("sc_done", "w"),
                      Align(16), Label("sc_idle"), stop_i(0x2000), rts(),
                      Label("sc_done"), move("l", An(7), Dn(6))]
    c += puts("T1 ticks=") + [move("l", absw(T1_CNT), Dn(3)), bsr("puthex", "w")]
    c += puts(" sp=") + [move("l", Dn(6), Dn(3)), bsr("puthex", "w")] + puts("\r\nDONE\r\n")
    return q8_prog(c, h)


# ---- ROM: the board's ROM as cacheable, read-only memory (Mac OS runs from it) ----
ROM_BASE, ROM_ALIAS = 0x40800000, 0x40000000
ROM_WORDS = 64


def rom_word(k): return (0x13579bdf * (k + 1) + (k << 20)) & 0xffffffff


def rom_code():
    """the test ROM, laid out at ROM_BASE: rom_sum (d3 = the sum of the
    ROM_WORDS longwords at rom_data; a4, d1 used: a0 / a1 are the console's), rom_t1 (VIA1 T1's handler,
    as q8_stop's h_t1: a2 = VIA1), rom_data"""
    return [Label("rom_sum"), lea_pc("rom_data", 4), moveq(0, 3), move("w", imm(ROM_WORDS - 1, "w"), Dn(1)),
            Label("rom_l"), add("l", post(4), 3), dbcc("f", 1, "rom_l"), rts(),
            Label("rom_t1"), move("b", d16(VR(4), 2), Dn(7)), addq("l", 1, absw(T1_CNT)), rte(),
            Align(16), Label("rom_data"), [w for k in range(ROM_WORDS) for w in (rom_word(k) >> 16, rom_word(k) & 0xffff)]]


def rom_labels():
    """rom_code's label addresses (resolve's first pass)"""
    L, pc = {}, ROM_BASE
    for it in rom_code():
        if isinstance(it, Label):
            L[it.name] = pc
        elif isinstance(it, Align):
            pc = (pc + it.n - 1) & ~(it.n - 1)
        elif isinstance(it, Insn):
            pc += it.size
        else:
            pc += 2 * len(it)
    return L


def rom_image():
    import struct
    words = [w for insn in resolve(rom_code(), ROM_BASE) for w in insn]
    return b"".join(struct.pack(">H", w & 0xffff) for w in words)


def t_q8_rom(bi=0):
    """the board's ROM (--q800-rom: rom_image) as memory, with the caches on
    (CACR DE / IE): rom_sum called at ROM_BASE and at its alias (fetched from
    ROM, its data read from ROM), a longword read across a ROM line, and VIA1
    T1's interrupt (vector 30) handled by rom_t1 in ROM until 3 ticks"""
    L = rom_labels()
    h = {30: ["h_t1", [jmp(absl(L["rom_t1"]))]]}
    c = scc_init() + [move("l", imm(0x80008000, "l"), Dn(0)), movec_to("d0", "cacr"), clr("l", absw(T1_CNT)),
                      jsr(absl(L["rom_sum"]))]
    c += puts("sum=") + [bsr("puthex", "w"), jsr(absl(L["rom_sum"] - ROM_BASE + ROM_ALIAS))]
    c += puts(" alias=") + [bsr("puthex", "w"), move("l", absl(L["rom_data"] + 14), Dn(3))]
    c += puts(" cross=") + [bsr("puthex", "w"), movea("l", imm(VIA1, "l"), 2),
                            move("b", imm(0x7f, "b"), d16(VR(14), 2)), move("b", imm(0x7f, "b"), d16(VR(13), 2)),
                            move("b", imm(0x40, "b"), d16(VR(11), 2)), move("b", imm(T1_LATCH & 0xff, "b"), d16(VR(6), 2)),
                            move("b", imm(T1_LATCH >> 8, "b"), d16(VR(5), 2)), move("b", imm(0xc0, "b"), d16(VR(14), 2)),
                            move_to_sr(imm(0x2000, "w")),
                            Label("rom_w"), cmpi("l", 3, absw(T1_CNT)), bcc("lt", "rom_w"),
                            move_to_sr(imm(0x2700, "w")), move("b", imm(0x7f, "b"), d16(VR(14), 2)),
                            move("l", absw(T1_CNT), Dn(3))]
    c += puts(" ticks>=") + [bsr("puthex", "w")] + puts("\r\nDONE\r\n")
    return q8_prog(c, h)


def t_q8_rom_store(bi=0):
    """a store to the ROM: q800sim drops it, the core would cache it -- out
    of the slice (the checker stops there)"""
    return q8_prog(scc_init() + [move("l", imm(0x80008000, "l"), Dn(0)), movec_to("d0", "cacr"),
                                 move("l", imm(0x12345678, "l"), absl(ROM_BASE + 0x100))])


def t_q8_rom_cb(bi=0):
    """stores to ROM on a copyback page (DTT0 over 0x40xxxxxx, CM 01; data
    cache on), as Mac OS's ROM does: the 68040 keeps each store in its cache
    and the bus drops it when the line goes.  Line X: store, read back (the
    stored value), CPUSH the line (written back: dropped), read (the ROM's).
    Line Y: store, read back, CINV the line (discarded), read (the ROM's)"""
    L = rom_labels()
    X, Y = L["rom_data"] + 0x20, L["rom_data"] + 0x40
    c = scc_init() + [move("l", imm(0x4000c020, "l"), Dn(0)), movec_to("d0", "dtt0"),
                      move("l", imm(0x80008000, "l"), Dn(0)), movec_to("d0", "cacr"), movea("l", An(0), 2),
                      movea("l", imm(X, "l"), 0), move("l", imm(0x12345678, "l"), ind(0)), move("l", ind(0), Dn(4)),
                      cpush("dc", "line"), move("l", ind(0), Dn(5)),
                      movea("l", imm(Y, "l"), 0), move("l", imm(0x0bad0bad, "l"), ind(0)), move("l", ind(0), Dn(6)),
                      cinv("dc", "line"), move("l", ind(0), Dn(7)), movea("l", An(2), 0)]
    for name, d in (("cached=", 4), (" pushed=", 5), (" cached=", 6), (" invalidated=", 7)):
        c += puts(name) + [move("l", Dn(d), Dn(3)), bsr("puthex", "w")]
    c += puts("\r\nDONE\r\n")
    return q8_prog(c)


def t_q8_nc_smc(bi=0):
    """instruction fetch through a cache-inhibited ITT (ITT0 over region 0x00,
    CM 10; the caches on): every line is fetched uncached and used once
    (fe68k.cc fblock nc), never kept in the L1I.  A subroutine's moveq is
    patched through the data side between calls, then pushed to memory with
    CPUSHL of the D-cache only (the 68040's rule for code it writes; the L1I
    is untouched, so a model that kept the uncached line would run it
    stale): each call must run the code as it now is"""
    c = scc_init() + [move("l", imm(0x0000c040, "l"), Dn(0)), movec_to("d0", "itt0"),
                      move("l", imm(0x80008000, "l"), Dn(0)), movec_to("d0", "cacr")]
    c += [bsr("ncs_f", "w"), move("l", Dn(3), Dn(4)),
          lea_pc("ncs_f", 2), movea("l", An(0), 3), movea("l", An(2), 0),
          move("w", imm(0x7605, "w"), ind(2)), cpush("dc", "line"), movea("l", An(3), 0),
          bsr("ncs_f", "w"), move("l", Dn(3), Dn(5)), movea("l", An(2), 0),
          move("w", imm(0x7609, "w"), ind(2)), cpush("dc", "line"), movea("l", An(3), 0),
          bsr("ncs_f", "w"), move("l", Dn(3), Dn(6))]
    for name, d in (("a=", 4), (" b=", 5), (" c=", 6)):
        c += puts(name) + [move("l", Dn(d), Dn(3)), bsr("puthex", "w")]
    c += puts("\r\nDONE\r\n") + [moveq(0, 0), movec_to("d0", "itt0"), bra_l("ncs_end", "w"),
                                    Align(16), Label("ncs_f"), moveq(1, 3), rts(), Label("ncs_end")]
    return q8_prog(c)


NCP_PA, NCP_EMPTY = 0x38000, 0x60000000   # the routine's page; the next VA page's PA (empty space)


def t_q8_nc_prefetch(bi=0):
    """Mac OS's ITT1-over-NuBus case: a routine at the last word of a
    translated page (VA ACC_V -> PA NCP_PA), whose next VA page maps empty
    space (PA 0x60000000) cache-inhibited (CM 10).  Fetch runs on past its
    rts into that page: an uncached line read that the board answers with a
    bus error (top.cc), which faults a block decode never reaches.  Before,
    the fetch was a cached read of device space: the run failed"""
    ROOT, PT40, PG40 = 0xc0000, 0xc0a00, 0xc0c00
    good = {ROOT + 4 * 0x20: PT40 | 2, PT40: PG40 | 2, PG40: NCP_PA | 0x21, PG40 + 4: NCP_EMPTY | 0x41}
    c = scc_init() + [move("l", imm(0x80008000, "l"), Dn(0)), movec_to("d0", "cacr"),
                      movea("l", imm(NCP_PA + 0xffc, "l"), 2), move("l", imm(0x76074e75, "l"), ind(2)),
                      cpush("bc", "all")]
    c += acc_mmu_on(good, 0x8000)
    c += [moveq(0, 3), moveq(2, 4), Label("ncp_l"), jsr(absl(ACC_V + 0xffc)), add("l", Dn(3), 5),
          dbcc("f", 4, "ncp_l"), moveq(0, 0)] + [movec_to("d0", ctl) for ctl in ("tc", "dtt0", "itt0", "urp", "srp")]
    c += puts("nc=") + [move("l", Dn(5), Dn(3)), bsr("puthex", "w")] + puts("\r\nDONE\r\n")
    return q8_prog(c)


def rom_expect():
    s = sum(rom_word(k) for k in range(ROM_WORDS)) & 0xffffffff
    img = rom_image()
    off = rom_labels()["rom_data"] + 14 - ROM_BASE
    return s, int.from_bytes(img[off:off + 4], "big")

# ---- B6: SCSI through the ESP, data by pseudo-DMA ----
ESP, ESP_PDMA = 0x50010000, 0x50010100     # registers at ESP + 16 * reg; the PDMA window
SCSI_BUF, SCSI_ST = 0x4000, 0x3020         # the data buffer; the status bytes
DISK_BLOCKS = 128


def scsi_disk():
    """the test disk: DISK_BLOCKS 512-byte blocks, byte i = 7i + 13 * (i >> 9)"""
    return bytes((7 * i + 13 * (i >> 9)) & 0xff for i in range(512 * DISK_BLOCKS))


def scsi_sum(data):
    """the program's checksum of 512 bytes: s = rol(s, 1) + each big-endian
    longword"""
    s = 0
    for k in range(0, 512, 4):
        s = (((s << 1) | (s >> 31)) & 0xffffffff)
        s = (s + int.from_bytes(data[k:k + 4], "big")) & 0xffffffff
    return s


def scsi_wpat():
    """the block the program writes: longword k = 0xdeadbeef + k * 0x9e3779b9"""
    return b"".join(((0xdeadbeef + k * 0x9e3779b9) & 0xffffffff).to_bytes(4, "big") for k in range(128))


def esp_r(reg, dn): return move("b", d16(reg * 16, 4), Dn(dn))
def esp_w(reg, v): return move("b", imm(v, "b"), d16(reg * 16, 4))


def esp_cmd(tag, cdb, write, wide, st, buf=SCSI_BUF):
    """one SCSI command to target 0 through the ESP (a4: its registers, a5:
    the PDMA window, a3: the buffer; a0 / a1 are the console's), as q800sim's model takes it: IDENTIFY and the CDB into
    the FIFO, SELECT WITH ATN (one interrupt: data in ready / data out
    phase), the count (512), TRANSFER INFORMATION with DMA, the 512 bytes
    through the PDMA window (word moves, or Linux's longword moves when wide),
    the transfer's interrupt (write None: no data phase), INITIATOR COMMAND COMPLETE (status and message
    from the FIFO, stored at st / st + 1), MESSAGE ACCEPTED"""
    c = [esp_w(3, 0x01), esp_w(2, 0x80)] + [esp_w(2, b) for b in cdb]
    c += [esp_w(4, 0), esp_w(3, 0x42), bsr("esp_wait", "w")]
    if write is not None:
        c += [esp_w(0, 0x00), esp_w(1, 0x02), esp_w(14, 0x00), esp_w(3, 0x90), movea("l", imm(buf, "l"), 3)]
        n = (128 if wide else 256) - 1
        sz = "l" if wide else "w"
        mv = move(sz, post(3), ind(5)) if write else move(sz, ind(5), post(3))
        c += [move("l", imm(n, "l"), Dn(2)), Label(tag), mv, dbcc("f", 2, tag), bsr("esp_wait", "w")]
    c += [esp_w(3, 0x11), bsr("esp_wait", "w"), esp_r(2, 6), move("b", Dn(6), absw(st)), esp_r(2, 6),
          move("b", Dn(6), absw(st + 1)), esp_w(3, 0x12), bsr("esp_wait", "w")]
    return c


def rw10(op, lba): return [op, 0, (lba >> 24) & 0xff, (lba >> 16) & 0xff, (lba >> 8) & 0xff, lba & 0xff, 0, 0, 1, 0]


def t_q8_scsi(bi=0):
    """B6: TEST UNIT READY (the power-on unit attention: CHECK CONDITION),
    READ(10) of block 3 (word PDMA reads), WRITE(10) of a pattern to
    block 5 (word writes), READ(10) of block 5 (Linux's longword
    move.l (pdma),(a0)+), each checksummed (scsi_sum) and printed with its
    status and message bytes: the checksums are the disk's and the pattern's,
    and the console must be q800sim's (on its own copy of the disk)"""
    subs = [Label("esp_wait"), esp_r(4, 7), bcc("pl", "esp_wait"), esp_r(5, 7), rts(),
            Label("bsum"), movea("l", imm(SCSI_BUF, "l"), 3), moveq(0, 4), move("l", imm(127, "l"), Dn(2)),
            Label("bs_l"), shift_i("ro", True, "l", 1, 4), add("l", post(3), 4), dbcc("f", 2, "bs_l"),
            move("l", Dn(4), Dn(3)), bsr("puthex", "w"), rts(),
            Label("pst"), moveq(0, 3), move("w", absw(SCSI_ST), Dn(3)), bsr("puthex", "w"), rts()]
    c = scc_init() + [bra_l("sc_go", "w")] + subs + [Label("sc_go"), movea("l", imm(ESP, "l"), 4),
                                                    movea("l", imm(ESP_PDMA, "l"), 5), esp_w(3, 0x02)]
    c += esp_cmd("sc_t", [0] * 6, None, False, SCSI_ST) + puts("tur st=") + [bsr("pst", "w")]
    c += esp_cmd("sc_r3", rw10(0x28, 3), False, False, SCSI_ST)
    c += puts(" rd3=") + [bsr("bsum", "w")] + puts(" st=") + [bsr("pst", "w")]
    c += [movea("l", imm(SCSI_BUF, "l"), 3), move("l", imm(0xdeadbeef, "l"), Dn(6)), move("l", imm(127, "l"), Dn(2)),
          Label("sc_f"), move("l", Dn(6), post(3)), addi("l", 0x9e3779b9, Dn(6)), dbcc("f", 2, "sc_f")]
    c += esp_cmd("sc_w5", rw10(0x2a, 5), True, False, SCSI_ST)
    c += puts(" wr5 st=") + [bsr("pst", "w")]
    c += [movea("l", imm(SCSI_BUF, "l"), 3), move("l", imm(127, "l"), Dn(2)),
          Label("sc_z"), clr("l", post(3)), dbcc("f", 2, "sc_z")]
    c += esp_cmd("sc_r5", rw10(0x28, 5), False, True, SCSI_ST)
    c += puts(" rd5=") + [bsr("bsum", "w")] + puts(" st=") + [bsr("pst", "w")] + puts("\r\nDONE\r\n")
    return q8_prog(c)


def t_q8_scsi_odd(bi=0):
    """B6 with MA's in-line unaligned accesses: READ(10) of block 3 by
    Linux's longword move.l (pdma),(a3)+ into an odd buffer (SCSI_BUF + 1:
    every store misaligned, 32 of them line crossers), so the device read
    stays one aligned access and the store is the L1D's (no re-run, no byte
    pieces at the PDMA window); the checksum of the 512 bytes there.  CACR's
    DE is set first, as Linux sets it: at reset (DE = 0) every data access is
    noncachable, and an uncached unaligned store takes the MA re-run, which
    would read the PDMA window twice (out of the slice)"""
    subs = [Label("esp_wait"), esp_r(4, 7), bcc("pl", "esp_wait"), esp_r(5, 7), rts(),
            Label("pst"), moveq(0, 3), move("w", absw(SCSI_ST), Dn(3)), bsr("puthex", "w"), rts()]
    c = scc_init() + [bra_l("sc_go", "w")] + subs + [Label("sc_go"), movea("l", imm(ESP, "l"), 4),
                                                    movea("l", imm(ESP_PDMA, "l"), 5), esp_w(3, 0x02)]
    c += [move("l", imm(0x80008000, "l"), Dn(0)), movec_to("d0", "cacr")]   # DE / IE: RAM cachable, as Linux's
    c += esp_cmd("sc_t", [0] * 6, None, False, SCSI_ST)
    c += esp_cmd("sc_r3", rw10(0x28, 3), False, True, SCSI_ST, SCSI_BUF + 1)
    c += [movea("l", imm(SCSI_BUF + 1, "l"), 3), moveq(0, 4), move("l", imm(127, "l"), Dn(2)),
          Label("bs_l"), shift_i("ro", True, "l", 1, 4), add("l", post(3), 4), dbcc("f", 2, "bs_l"),
          move("l", Dn(4), Dn(3))]
    c += puts("odd rd3=") + [bsr("puthex", "w")] + puts(" st=") + [bsr("pst", "w")] + puts("\r\nDONE\r\n")
    return q8_prog(c)


def t_q8_scsi_odd1(bi=0):
    """the Mac ROM's read into an odd address: READ(10) of block 3, its first byte by
    a TRANSFER INFORMATION without DMA, then a DMA of 511 bytes: 510 through the
    window, the interrupt, and only then the last byte, from the FIFO"""
    subs = [Label("esp_wait"), esp_r(4, 7), bcc("pl", "esp_wait"), esp_r(5, 7), rts(),
            Label("pst"), moveq(0, 3), move("w", absw(SCSI_ST), Dn(3)), bsr("puthex", "w"), rts()]
    c = scc_init() + [bra_l("sc_go", "w")] + subs + [Label("sc_go"), movea("l", imm(ESP, "l"), 4),
                                                    movea("l", imm(ESP_PDMA, "l"), 5), esp_w(3, 0x02)]
    c += esp_cmd("sc_t", [0] * 6, None, False, SCSI_ST)
    c += [esp_w(3, 0x01), esp_w(2, 0x80)] + [esp_w(2, b) for b in rw10(0x28, 3)]
    c += [esp_w(4, 0), esp_w(3, 0x42), bsr("esp_wait", "w"), movea("l", imm(SCSI_BUF + 3, "l"), 3),
          esp_w(3, 0x01), esp_w(3, 0x10), bsr("esp_wait", "w"), move("b", d16(2 * 16, 4), post(3)),
          esp_w(0, 0xff), esp_w(1, 0x01), esp_w(3, 0x90), move("l", imm(126, "l"), Dn(2)),
          Label("sc_o"), move("l", ind(5), post(3)), dbcc("f", 2, "sc_o"), move("w", ind(5), post(3)),
          bsr("esp_wait", "w"), esp_r(7, 5), move("b", d16(2 * 16, 4), post(3))]
    c += [esp_w(3, 0x11), bsr("esp_wait", "w"), esp_r(2, 6), move("b", Dn(6), absw(SCSI_ST)), esp_r(2, 6),
          move("b", Dn(6), absw(SCSI_ST + 1)), esp_w(3, 0x12), bsr("esp_wait", "w")]
    c += [movea("l", imm(SCSI_BUF + 3, "l"), 3), moveq(0, 4), move("l", imm(127, "l"), Dn(2)),
          Label("bs_l"), shift_i("ro", True, "l", 1, 4), add("l", post(3), 4), dbcc("f", 2, "bs_l"),
          move("l", Dn(4), Dn(3))]
    c += puts("odd1 rd3=") + [bsr("puthex", "w")] + puts(" st=") + [bsr("pst", "w")] + puts("\r\nDONE\r\n")
    return q8_prog(c)


# ---- B7: the SONIC's DMA (loopback: no network) ----
SONIC = 0x5000a000                          # registers at SONIC + 4 * reg (the low half of a longword)
SN_RRA, SN_RDA, SN_TDA, SN_TXB, SN_RXB = 0x5000, 0x5100, 0x5200, 0x5400, 0x6000


def sn_w(reg, v): return move("l", imm(v & 0xffff, "l"), absw_l(SONIC + 4 * reg))
def sn_r(reg, dn): return move("l", absw_l(SONIC + 4 * reg), Dn(dn))
def absw_l(a): return (7, 1, [(a >> 16) & 0xffff, a & 0xffff])   # (xxx).L
def dw(a, off, v): return move("l", imm(v & 0xffff, "l"), absw(a + 4 * off))   # a 32-bit descriptor word


def sonic_sum(data):
    """the program's checksum of the received bytes: s = rol(s, 1) + each byte"""
    s = 0
    for b in data:
        s = (((s << 1) | (s >> 31)) & 0xffffffff)
        s = (s + b) & 0xffffffff
    return s


def sn_frame(n):
    """an n-byte frame: unicast to 02:00:00:00:00:01, type 0x0800, a pattern"""
    return bytes([2, 0, 0, 0, 0, 1, 2, 0, 0, 0, 0, 2, 8, 0]) + bytes((5 * i + 3) & 0xff for i in range(n - 14))


def t_q8_sonic(bi=0, warm=False, n=60):
    """B7: the SONIC in MAC loopback (RCR LB0, promiscuous), 32-bit
    descriptors (DCR.DW, as Linux's macsonic): one receive resource (RRA: a
    2 KB buffer at SN_RXB, read by RRRA), two receive descriptors, one
    transmit descriptor for the 60-byte frame at SN_TXB.  TXP sends it: the
    SONIC reads the descriptor and the frame (DMA reads), loops it to its
    receiver, which writes the frame and its FCS into the buffer and the
    descriptor's status, count, pointer and in-use word, then the transmit
    status (DMA writes).  The program polls ISR for PKTRX, serializes (a
    MOVE to SR: no younger load ran early), and prints the receive status,
    the byte count, the in-use word, the transmit status and a checksum of
    the 64 received bytes: q800sim's.  warm: the buffer's lines are read
    into the cache first (the --dma-skip test: a snoop skipped leaves them
    stale).  n: the frame's length (1514: about 95 lines written, so the
    snoops are still running when the ISR poll reads)"""
    fr = sn_frame(n)
    c = scc_init() + [move("l", imm(0x80008000, "l"), Dn(0)), movec_to("d0", "cacr")]
    # the frame, the descriptors and the resource area in RAM
    c += [movea("l", imm(SN_TXB, "l"), 3)]
    for k in range(0, len(fr), 4):
        c += [move("l", imm(int.from_bytes(fr[k:k + 4].ljust(4, b"\0"), "big"), "l"), post(3))]
    c += [dw(SN_RRA, 0, SN_RXB), dw(SN_RRA, 1, 0), dw(SN_RRA, 2, 0x400), dw(SN_RRA, 3, 0)]
    for base, link in ((SN_RDA, SN_RDA + 0x20), (SN_RDA + 0x20, SN_RDA | 1)):
        c += [dw(base, k, 0) for k in range(5)] + [dw(base, 5, link), dw(base, 6, 0xffff)]
    c += [dw(SN_TDA, 0, 0), dw(SN_TDA, 1, 0), dw(SN_TDA, 2, n), dw(SN_TDA, 3, 1), dw(SN_TDA, 4, SN_TXB),
          dw(SN_TDA, 5, 0), dw(SN_TDA, 6, n), dw(SN_TDA, 7, 1)]
    if warm:
        c += [movea("l", imm(SN_RXB, "l"), 3), move("l", imm(15, "l"), Dn(2)), Label("sn_w"),
              move("l", post(3), Dn(5)), dbcc("f", 2, "sn_w")]
    # the chip: out of reset with DW, the areas, loopback, receive on, transmit
    c += [sn_w(0, 0x80), sn_w(1, 0x20), sn_w(0, 0x00), sn_w(4, 0), sn_w(2, 0x1200),
          sn_w(0x14, 0), sn_w(0x15, SN_RRA), sn_w(0x16, SN_RRA + 0x10), sn_w(0x17, SN_RRA), sn_w(0x18, SN_RRA + 0x10),
          sn_w(0, 0x100), sn_w(0x0d, 0), sn_w(0x0e, SN_RDA), sn_w(0x06, 0), sn_w(0x07, SN_TDA),
          sn_w(0, 0x08), sn_w(0, 0x02),
          Label("sn_p"), sn_r(5, 7), andi("l", 0x0400, Dn(7)), bcc("eq", "sn_p"),
          move_to_sr(imm(0x2700, "w"))]
    c += puts("rx st=") + [moveq(0, 3), move("w", absw(SN_RDA + 2), Dn(3)), bsr("puthex", "w")]
    c += puts(" n=") + [moveq(0, 3), move("w", absw(SN_RDA + 6), Dn(3)), bsr("puthex", "w")]
    c += puts(" use=") + [moveq(0, 3), move("w", absw(SN_RDA + 26), Dn(3)), bsr("puthex", "w")]
    c += puts(" tx st=") + [moveq(0, 3), move("w", absw(SN_TDA + 2), Dn(3)), bsr("puthex", "w")]
    c += [movea("l", imm(SN_RXB, "l"), 3), moveq(0, 4), move("l", imm(n + 4 - 1, "l"), Dn(2)),
          Label("sn_s"), shift_i("ro", True, "l", 1, 4), moveq(0, 5), move("b", post(3), Dn(5)), add("l", Dn(5), 4),
          dbcc("f", 2, "sn_s"), move("l", Dn(4), Dn(3))]
    c += puts(" sum=") + [bsr("puthex", "w")] + puts("\r\nDONE\r\n")
    return q8_prog(c)


def sonic_rx(n=60):
    """the bytes the SONIC writes: the frame and its FCS (little-endian)"""
    import zlib
    fr = sn_frame(n)
    return fr + (zlib.crc32(fr) & 0xffffffff).to_bytes(4, "little")


# ---- B8: --q800-restore (a q800sim checkpoint of the same ELF) ----
RS_CKPT = 150000   # q800sim's instruction count at the checkpoint (in the loop)


def t_q8_restore(bi=0):
    """B8: state that must survive a checkpoint: the MMU on (TC.E with ITT0 /
    DTT0 over RAM and DTT1 over the I/O window, so nothing is walked; URP /
    SRP set), the USP, SFC / DFC, the VBR, the SCC set up, VIA1 T1 running
    with its interrupt on, and the SR at 0x2010: the mask 0 and X set.  The
    loop (EOR, ROL, EOR with the counter, DBF: none of them touches X) runs across q800sim's
    checkpoint at RS_CKPT; ooo_core --q800-restore starts there.  Then ADDX
    reads X, and the T1 ticks and X are printed: they must be q800sim's (its
    run from the ELF, no checkpoint).  (The checker compares every register,
    the CCR and the control registers after each instruction)"""
    h = {30: ["h_t1", [move("b", d16(VR(4), 2), Dn(7)), addq("l", 1, absw(T1_CNT)), rte()]]}
    c = scc_init() + [clr("l", absw(T1_CNT)),
                      move("l", imm(0x000fc020, "l"), Dn(0)), movec_to("d0", "dtt0"),
                      move("l", imm(0x000fc000, "l"), Dn(0)), movec_to("d0", "itt0"),
                      movea("l", imm(0x80000, "l"), 4), movec_to("a4", "urp"), movec_to("a4", "srp"),
                      move("l", imm(0x8000, "l"), Dn(0)), movec_to("d0", "tc"),
                      movea("l", imm(0x7000, "l"), 4), move_to_usp(4), moveq(5, 0), movec_to("d0", "sfc"),
                      moveq(1, 0), movec_to("d0", "dfc"),
                      movea("l", imm(VIA1, "l"), 2),
                      move("b", imm(0x7f, "b"), d16(VR(14), 2)), move("b", imm(0x7f, "b"), d16(VR(13), 2)),
                      move("b", imm(0x40, "b"), d16(VR(11), 2)), move("b", imm(T1_LATCH & 0xff, "b"), d16(VR(6), 2)),
                      move("b", imm(T1_LATCH >> 8, "b"), d16(VR(5), 2)), move("b", imm(0xc0, "b"), d16(VR(14), 2)),
                      move("l", imm(0x9e3779b9, "l"), Dn(2)), move("l", imm(0x12345678, "l"), Dn(3)),
                      moveq(0, 4), moveq(0, 5), move("l", imm(0x7fff, "l"), Dn(1)), moveq(3, 6),
                      move_to_sr(imm(0x2010, "w")),
                      Label("rs_l"), eor("l", 2, Dn(3)), shift_i("ro", True, "l", 1, 3), eor("l", 1, Dn(3)),
                      dbcc("f", 1, "rs_l"),
                      dbcc("f", 6, "rs_l"), addx("l", 4, 5), move_to_sr(imm(0x2700, "w")),
                      move("b", imm(0x7f, "b"), d16(VR(14), 2)),
                      moveq(0, 0), movec_to("d0", "tc"), movec_to("d0", "itt0"), movec_to("d0", "dtt0")]
    c += puts("T1 ticks=") + [move("l", absw(T1_CNT), Dn(3)), bsr("puthex", "w")]
    c += puts(" X=") + [move("l", Dn(5), Dn(3)), bsr("puthex", "w")]
    c += puts("\r\nDONE\r\n")
    return q8_prog(c, h)


def t_q8_fp_restore(bi=0):
    """FP1: the FPU across q800sim's checkpoint (--q800-restore loads FP0-FP7,
    FPCR, FPSR, FPIAR and the used state into the core): the registers set
    to doubles (a denormal, a NaN, an infinity, -0, ...), FPCR toward -inf
    with single precision, FPSR's accrued bits; a loop of integer
    instructions runs across RS_CKPT; then FP arithmetic on every register,
    FSAVE (an idle frame) and FMOVEM of everything to memory, printed"""
    vals = [0x400921fb54442d18, 0x0000000000000003, 0x7ff8000000000000, 0xfff0000000000000,
            0x8000000000000000, 0x47efffffe0000000, 0x3fb999999999999a, 0xc1dfffffffc00000]
    c = scc_init()
    c += [fop_ea(FP_MOVE, "d", fpimm("d", v), k) for k, v in enumerate(vals)]
    c += [fop_ea(FP_DIV, "l", fpimm("l", 0), 6),                     # DZ: accrued bits
          fmovem_ctl(["cr"], False, imm(0x0000a060, "l")),           # toward -inf, single, two enables
          move("l", imm(0x9e3779b9, "l"), Dn(2)), move("l", imm(0x12345678, "l"), Dn(3)),
          move("l", imm(0x7fff, "l"), Dn(1)), moveq(3, 6),
          Label("fr_l"), eor("l", 2, Dn(3)), shift_i("ro", True, "l", 1, 3), eor("l", 1, Dn(3)),
          dbcc("f", 1, "fr_l"), dbcc("f", 6, "fr_l")]
    for k in range(8):
        c += [fop_r(FP_ADD, k, (k + 1) % 8), fop_r(FP_MUL, (k + 3) % 8, k)]
    # (a4: a0 / a1 are the console's SCC ports)
    c += [movea("l", imm(0x7800, "l"), 4), fsave(pre(4)), fmovem_x(0xff, True, pre(4)),
          fmovem_ctl(["cr", "sr", "iar"], True, pre(4))]
    # (printed: a checksum of the 28 longwords, and FPSR / FPCR: the console is slow)
    c += [moveq(0, 3)] + [add("l", d16(off, 4), 3) for off in range(0, 0x70, 4)]
    c += puts(" ") + [bsr("puthex", "w"), move("l", ind(4), Dn(3))] + puts(" ") + [bsr("puthex", "w"),
          move("l", d16(4, 4), Dn(3))] + puts(" ") + [bsr("puthex", "w")]
    c += puts("\r\nDONE\r\n")
    return q8_prog(c, {})


# ---- MA: misaligned data accesses ----

def mis_regs(off):
    """a0-a7 into the buffer at 0x400 * (i + 1) + off (misaligned for off odd
    or 2)"""
    return [movea("l", imm(BUF + 0x400 * (i + 1) + off, "l"), i) for i in range(8)]


def t_mis_basic():
    """word and longword loads and stores at every misalignment: (An), (An)+,
    -(An), d16(An), (d8,An,Xn), abs.W / abs.L; memory to memory (both sides
    misaligned, one side); read-modify-writes; CMPM; MOVEA; accesses across a
    16-byte line"""
    c = setup_regs() + idx_regs()
    for off in (1, 2, 3, 0xd, 0xe, 0xf):
        c += mis_regs(off)
        for sz in "wl":
            if sz == "w" and off % 2 == 0:
                continue
            c += [move(sz, Dn(0), ind(0)), move(sz, ind(0), Dn(1)),
                  move(sz, Dn(2), post(1)), move(sz, post(1), Dn(3)),
                  move(sz, Dn(4), pre(2)), move(sz, pre(2), Dn(5)),
                  move(sz, Dn(6), d16(0x41, 3)), move(sz, d16(-0x1f, 4), Dn(7)),
                  move(sz, Dn(1), absw(LOW + 0x11 + off)), move(sz, absw(LOW + 0x11 + off), Dn(2)),
                  move(sz, Dn(3), absl(BUF + 0x101 + off)), move(sz, absl(BUF + 0x101 + off), Dn(4)),
                  move(sz, post(5), post(6)), move(sz, pre(6), pre(5)), move(sz, ind(7), d16(2, 0)),
                  add(sz, ind(0), 1), add_m(sz, 2, post(1)), sub_m(sz, 3, pre(1)), or_m(sz, 4, d16(13, 2)),
                  cmpm(sz, 3, 4), movea(sz, ind(5), 6), movea(sz, post(5), 7),
                  move(sz, idx(5, 6, "d1", True, 1), Dn(5)), move(sz, Dn(5), idx(-3, 7, "d2", False, 2))]
    return c


def t_mis_cross():
    """line crossers (an access across two 16-byte lines of a page: the l1d's
    two port-1 passes): a crossing store, then loads of its bytes in the first
    line only, the second line only, and both; a crossing load over older
    plain stores to either line; back-to-back crossers into the same and the
    next lines; cold lines (each pass a miss, the second a dirty victim's set
    too); read-modify-writes, CMPM, MOVEM; word, longword and every crossing
    offset; a crosser at the end of a page's last-but-one line"""
    c = setup_regs()
    for k, off in enumerate((0xd, 0xe, 0xf, 0x1d, 0x2e, 0x3f)):
        base = BUF + 0x2000 + 0x100 * k + off          # (cold lines: nothing touched them)
        c += [movea("l", imm(base, "l"), 0), movea("l", imm(base - 0x40, "l"), 1),
              movea("l", imm(BUF + 0x3000 + 0x40 * k + off, "l"), 2)]
        for sz in "wl":
            if sz == "w" and off % 16 != 15:
                continue
            c += [move(sz, Dn(1), ind(0)), move("b", ind(0), Dn(2)), move("b", d16(16 - off % 16, 0), Dn(3)),
                  move(sz, ind(0), Dn(4)),
                  move("b", Dn(5), d16(16 - off % 16, 0)), move(sz, ind(0), Dn(6)),
                  move("b", Dn(7), ind(0)), move(sz, ind(0), Dn(2)),
                  move(sz, Dn(3), ind(0)), move(sz, Dn(4), d16(0x10, 0)), move(sz, d16(0x10, 0), Dn(5)),
                  move(sz, ind(0), ind(1)), move(sz, ind(1), d16(0x20, 0)),
                  add_m(sz, 6, ind(0)), not_(sz, d16(0x10, 0)), add_m(sz, 7, ind(1)),
                  move(sz, ind(0), Dn(1)), move(sz, d16(0x10, 0), Dn(3)), move(sz, ind(1), Dn(5)),
                  cmpm(sz, 0, 1), cmpm(sz, 2, 2),
                  move(sz, Dn(1), post(2)), move(sz, Dn(2), post(2)), move(sz, pre(2), Dn(3))]
        if off % 16 == 0xe:
            c += [movem_st("l", "d0-d3", ind(0)), movem_ld("l", ind(0), "d4-d7"),
                  movem_st("w", "d0-d7", d16(0x20, 0)), movem_ld("w", d16(0x20, 0), "d0-d7")]
    c += [movea("l", imm(BUF + 0x4fee, "l"), 3), move("l", Dn(1), ind(3)), move("l", ind(3), Dn(2)),
          move("w", d16(2, 3), Dn(4))]
    c += aregs()
    return c


def t_mis_fwd():
    """a misaligned read-modify-write across a page (each re-run split into
    bytes), then a misaligned word load of bytes it stored (forwarding from
    the split stores of the instruction just before)"""
    c = setup_regs()
    for k in range(24):
        base = BUF + 0x1000 * (1 + k % 4) - 1 - (k % 3)
        c += [movea("l", imm(base, "l"), 7), movea("l", imm(base + 2, "l"), 4),
              movea("l", imm(BUF + 0x200 + 0x10 * k + 1, "l"), 5),
              sub_m("l", 7, post(7)), move("w", post(4), d16(-0x37, 5)),
              add_m("l", 6, pre(7)), move("l", ind(7), Dn(1)), move("w", pre(4), Dn(2))]
    c += aregs()
    return c




# ---------------------------------------------------------------------------
# FP1: the FPU (millicode/fpd.c on the FP ops)

FP_ADD, FP_SUB, FP_MUL, FP_DIV, FP_SQRT = 0x22, 0x28, 0x23, 0x20, 0x04
FP_MOVE, FP_INT, FP_INTRZ, FP_ABS, FP_NEG = 0x00, 0x01, 0x03, 0x18, 0x1a
FP_GETEXP, FP_GETMAN, FP_SCALE, FP_SGLDIV, FP_SGLMUL = 0x1e, 0x1f, 0x26, 0x24, 0x27
FP_CMP, FP_TST = 0x38, 0x3a
FP_ARITH = [FP_ADD, FP_SUB, FP_MUL, FP_DIV, FP_SGLDIV, FP_SGLMUL, FP_SCALE, FP_CMP]
FP_MONO = [FP_MOVE, FP_INT, FP_INTRZ, FP_SQRT, FP_ABS, FP_NEG, FP_GETEXP, FP_GETMAN, FP_TST,
           0x40, 0x44, 0x41, 0x45, 0x58, 0x5c, 0x5a, 0x5e]
FP_ARITH_SD = [0x60, 0x64, 0x62, 0x66, 0x63, 0x67, 0x68, 0x6c]
# doubles: ordinary, denormal, the limits, infinities, zeros, NaNs (quiet,
# signaling, negative), integers and halves
FP_VALS = [0x3ff0000000000000, 0x400921fb54442d18, 0xc00921fb54442d18, 0x0000000000000001, 0x000fffffffffffff,
           0x8008000000000000, 0x0010000000000000, 0x7fefffffffffffff, 0xffefffffffffffff, 0x7ff0000000000000,
           0xfff0000000000000, 0x0000000000000000, 0x8000000000000000, 0x7ff8000000000000, 0x7ff0000000000001,
           0xfff8000000000123, 0x4004000000000000, 0xc00c000000000000, 0x3fe0000000000000, 0x41dfffffffc00000,
           0x47efffffe0000000, 0x3810000000000000, 0x36a0000000000000, 0x3fb999999999999a, 0x4202a05f20000000]


def fp_setup():
    """the FPU used, FP0-FP7 from FP_VALS"""
    c = []
    for k in range(8):
        c.append(fop_ea(FP_MOVE, "d", fpimm("d", FP_VALS[k * 3 % len(FP_VALS)]), k))
    return c


def t_fp_basic():
    """every implemented opmode on registers and immediates, every rounding
    mode and precision (FPCR), FS* / FD* forms, FMOVECR, FPSR / FPCR / FPIAR
    moves"""
    c = setup_regs() + fp_setup()
    for fpcr in (0x00, 0x10, 0x20, 0x30, 0x40, 0x50, 0x60, 0x70, 0x80):
        c += [fmovem_ctl(["cr"], False, imm(fpcr, "l"))]
        for i, opm in enumerate(FP_ARITH + FP_MONO + FP_ARITH_SD):
            src = FP_VALS[(i * 7 + fpcr) % len(FP_VALS)]
            c += [fop_ea(opm, "d", fpimm("d", src), (i + 1) % 8)]
            c += [fop_r(opm, i % 8, (i + 3) % 8)]
        c += [fmovem_ctl(["sr"], True, Dn(0)), fmovem_ctl(["cr", "sr", "iar"], True, pre(7)),
              fmovem_ctl(["sr"], False, imm(0x0f000ff8, "l"))]
        for off in (0x00, 0x0b, 0x0c, 0x0d, 0x0e, 0x0f, 0x30, 0x31, 0x32, 0x37, 0x38, 0x3b, 0x3c, 0x3f, 0x10):
            c += [fmovecr(off, off % 8)]
    return c



def t_fp_fullext():
    """the FPU's memory forms with full-format index words: a base
    displacement (word, long, null), base and index suppressed, memory
    indirect pre- and post-indexed with outer displacements, An and PC
    bases, long and scaled indexes: every format in and out, FMOVEM of data
    and control registers, FScc, FSAVE / FRESTORE.  The longest are 14 bytes,
    past the extension words an entry delivers"""
    P, T = BUF + 0x700, BUF + 0x400                 # a pointer table; the operands
    b = BUF + 0x100
    eas = [fidx(2, 3, bd=T - b, xl=True), fidx(2, 3, bd=T - b, bdsz=32, scale=4), fidx(2, 3, bd=0),
           fidx(2, None, bd=T - b + 8), fidx(0, 3, bd=T, bs=True, xl=True, scale=2), fidx(0, None, bd=T, bs=True),
           fidx(2, 3, bd=P - b, mode="pre", od=0, scale=4), fidx(2, 3, bd=P - b, mode="pre", od=16, scale=4),
           fidx(2, 3, bd=P - b, mode="post", od=-8, scale=8), fidx(2, 3, bd=P - b, mode="post", od=0x10, odsz=32, bdsz=32),
           fidx(0, 3, bd=P, bs=True, mode="post", od=4, xl=True), fidx(0, None, bd=P + 4, bs=True, mode="pre", od=12, odsz=32)]
    c = setup_regs() + fp_setup() + [movea("l", imm(b, "l"), 2), move("l", imm(0xffff0004, "l"), Dn(4))]
    for k in range(6):
        c += [move("l", imm(T + 16 * k, "l"), absl(P + 4 * k))]
    for k in range(32):
        c += [move("l", imm(0x3ff01234 + 0x00310007 * k, "l"), absl(T + 4 * k))]
    for i, ea in enumerate(eas):
        c += [moveq(4 if i % 2 else 8, 3), fmove_out("d", i % 8, ea), fmove_out("x", (i + 1) % 8, ea)]
        for f in ("l", "s", "w", "d", "b", "x"):
            c += [fmove_out(f, (i + 2) % 8, ea), fop_ea(FP_ADD, f, ea, (i + 3) % 8), fop_ea(FP_MOVE, f, ea, (i + 4) % 8)]
        c += [fmovem_x(0xa1, True, ea), fmovem_x(0x46, False, ea), fmovem_ctl(["sr", "iar"], True, ea),
              fmovem_ctl(["iar"], False, ea), fscc(2 + i, ea), fsave(ea), frestore(ea), addq("l", 1, Dn(5))]
    # PC-relative sources: a table in the program, reached with bd and through a pointer
    for i in range(4):
        c += [moveq(4, 3), fop_ea(FP_MOVE, "d", fpcidx(3, bd=0x20 + 8 * i, bdsz=32 if i & 1 else 16), i),
              fop_ea(FP_ADD, "s", fpcidx(None, bd=6 + i * 4, bdsz=32), i), addq("l", 1, Dn(6))]
    return c


def d2x(d):
    """a double's 80-bit image (q800sim from_d: a NaN keeps its payload)"""
    sg = 0x8000 if d >> 63 else 0
    e, f = (d >> 52) & 0x7ff, d & 0xfffffffffffff
    if e == 0x7ff:
        return sg | 0x7fff, ((1 << 63) | (f << 11)) if f else 0
    if e == 0:
        if f == 0:
            return sg, 0
        lz = 64 - f.bit_length()
        return sg | (16383 - 1011 - lz), f << lz
    return sg | (e - 1023 + 16383), (1 << 63) | (f << 11)


def t_fp_nan():
    """the 68881's rules (FE68K.md FP1): NaN operands
    (quiet and signalling, both signs, payloads; loaded raw with FMOVEM.X so a
    signalling one stays signalling) through every opmode, two NaNs (the
    destination's wins), SNAN without OPERR; the default NaN (all ones) from
    every invalid operation; FMOVE out of NaNs to L W B S D X (an integer gets
    the significand's top bits); NaNs under single precision (not rounded);
    UNFL on exact tiny results (FMUL, FADD x + 0, FDIV, FSCALE, FSGLMUL, FMOVE
    .S out, single precision); FINT / FINTRZ INEX2; no single-precision flags
    unless rounding to single; FSSQRT / FDSQRT; FCMP's flags (none but SNAN,
    never I); FSGLMUL / FSGLDIV truncating their operands; FMOVEM.X loads
    rounded toward -inf of negative values; FRESTORE's reset NaNs"""
    IMG = BUF + 0x600
    QA, QB, SA, SB = 0x7ff8000000000123, 0xfff8000000000456, 0x7ff4000000000789, 0xfff0000000000abc
    ONE, TWO, M1, INF, NINF, ZERO = 0x3ff0000000000000, 0x4000000000000000, 0xbff0000000000000, \
        0x7ff0000000000000, 0xfff0000000000000, 0
    imgs = []

    def img(se_m):
        if se_m not in imgs:
            imgs.append(se_m)
        return IMG + 12 * imgs.index(se_m)

    def ld(k, d=None, x=None):
        """FPk = the double d (or the 80-bit image x), raw"""
        return fmovem_x(0x80 >> k, False, absl(img(x if x is not None else d2x(d))))
    body = [movea("l", imm(BUF + 0x900, "l"), 5)]
    nans = [QA, QB, SA, SB]
    others = [ONE, ZERO, INF]
    for fpcr in (0x00, 0x20, 0x40):
        body += [fmovem_ctl(["cr"], False, imm(fpcr, "l"))]
        # dyadic: NaN / NaN, NaN / number, number / NaN, register and memory sources
        for dst in nans + [ONE]:
            for src in nans + others:
                if dst not in nans and src not in nans:
                    continue
                for opm in FP_ARITH + [0x62, 0x67]:
                    body += [ld(1, dst), ld(2, src), fop_r(opm, 2, 1)]
                body += [ld(1, dst), fop_ea(FP_ADD, "d", fpimm("d", src), 1),
                         ld(1, dst), fop_ea(FP_MUL, "x", absl(img(d2x(src))), 1)]
        # monadic, from a register, and the FS* / FD* forms
        for src in nans:
            for opm in FP_MONO:
                body += [ld(3, src), fop_r(opm, 3, 4)]
            body += [fop_ea(FP_MOVE, "x", absl(img(d2x(src))), 5), fop_ea(FP_MOVE, "d", fpimm("d", src), 6)]
        # signalling NaNs from single and extended memory operands; extended
        # payloads below the top 52 bits; a NaN with the integer bit clear
        for x in ((0x7fff, 0xa000000000000000), (0xffff, 0x8000000000000400), (0x7fff, 0x4000000000001000),
                  (0x7fff, 0xc000000000000801)):
            body += [fop_ea(FP_ADD, "x", absl(img(x)), 0), ld(7, x=x), fop_r(FP_MOVE, 7, 6)]
        body += [move("l", imm(0x7f800123, "l"), Dn(0)), fop_ea(FP_MOVE, "s", Dn(0), 0),
                 move("l", imm(0xffc00456, "l"), Dn(0)), fop_ea(FP_SUB, "s", Dn(0), 1)]
        # FMOVE out of NaNs and of the default NaN
        for v in nans:
            body += [ld(2, v)]
            for f in ("l", "w", "b", "s"):
                body += [fmove_out(f, 2, Dn(1)), fmove_out(f, 2, post(5))]
            body += [fmove_out("d", 2, post(5)), fmove_out("x", 2, post(5))]
        # invalid operations: the default NaN
        for dst, src, opm in ((INF, INF, FP_SUB), (INF, NINF, FP_ADD), (ZERO, INF, FP_MUL), (ZERO, ZERO, FP_DIV),
                              (INF, INF, FP_DIV), (ONE, M1, FP_SQRT), (ZERO, INF, FP_SGLMUL), (INF, ZERO, FP_SGLMUL),
                              (ZERO, ZERO, FP_SGLDIV), (INF, NINF, FP_SGLDIV), (ONE, INF, FP_SCALE),
                              (ONE, NINF, FP_SCALE), (ONE, INF, FP_GETEXP), (ONE, NINF, FP_GETMAN), (TWO, ZERO, FP_SGLDIV)):
            body += [ld(1, dst), ld(2, src), fop_r(opm, 2, 1), fmove_out("x", 1, post(5)),
                     fmove_out("s", 1, post(5)), fmove_out("l", 1, post(5))]
    # UNFL on exact tiny results; FINT INEX2; single precision's flags
    tiny = 0x0010000000000000            # 2^-1022
    for fpcr in (0x00, 0x10, 0x20, 0x30):
        body += [fmovem_ctl(["cr"], False, imm(fpcr, "l"))]
        body += [ld(1, tiny), fop_ea(FP_MUL, "d", fpimm("d", 0x3fd0000000000000), 1),       # 2^-1024 exactly
                 ld(1, 0x0000000000000003), fop_ea(FP_ADD, "d", fpimm("d", 0), 1),          # x + 0
                 ld(1, 0x0000000000000006), fop_ea(FP_DIV, "d", fpimm("d", TWO), 1),
                 ld(1, ONE), fop_ea(FP_SCALE, "l", imm(-1030, "l"), 1),
                 ld(1, 0x3810000000000000), fop_ea(FP_SGLMUL, "d", fpimm("d", 0x3fe0000000000000), 1),
                 ld(1, 0x36a0000000000000), fmove_out("s", 1, post(5)),                     # 2^-149: exact
                 ld(1, 0x3f60000000000001), fop_ea(FP_SCALE, "l", imm(-1100, "l"), 1),      # inexact tiny
                 ld(1, 0x4004000000000000), fop_r(FP_INT, 1, 2), fop_r(FP_INTRZ, 1, 3),
                 ld(1, 0xbff8000000000000), fop_r(FP_INT, 1, 2), fop_r(FP_INTRZ, 1, 3),
                 fop_ea(FP_MOVE, "d", fpimm("d", 0x3fb999999999999a), 4),                    # 0.1: no flag
                 fop_ea(FP_ADD, "d", fpimm("d", 0x3d70000000000000), 4),
                 fop_ea(0x40, "d", fpimm("d", 0x3fb999999999999a), 5),                       # FSMOVE 0.1: INEX2
                 fop_ea(0x41, "d", fpimm("d", TWO), 6), fop_ea(0x45, "d", fpimm("d", 0x4008000000000000), 7),
                 fop_ea(FP_SQRT, "d", fpimm("d", 0x0000000000000004), 6)]
        # FCMP: like infinities, a huge difference, an infinity (never I)
        body += [ld(1, INF), fop_ea(FP_CMP, "d", fpimm("d", INF), 1), ld(1, NINF),
                 fop_ea(FP_CMP, "d", fpimm("d", NINF), 1), ld(1, 0x7fefffffffffffff),
                 fop_ea(FP_CMP, "d", fpimm("d", 0xffefffffffffffff), 1), fop_ea(FP_CMP, "d", fpimm("d", NINF), 1),
                 ld(1, 0x0000000000000001), fop_ea(FP_CMP, "d", fpimm("d", 0x0000000000000003), 1),
                 fop_ea(FP_TST, "d", fpimm("d", 0x0000000000000001), 1)]
        # FSGLMUL / FSGLDIV: the operands' low bits are truncated away
        for a, b in ((0x3ff0000010000000, 0x4008000018000000), (0x3ff000001fffffff, 0x3ff000001fffffff),
                     (0xbff7ffffe0000001, 0x3fe5555555555555), (0x7fe0000000000000, 0x4010000000000000),
                     (0x0018000000000000, 0x3fd0000000000000)):
            body += [ld(1, a), fop_ea(FP_SGLMUL, "d", fpimm("d", b), 1), ld(2, a), fop_ea(FP_SGLDIV, "d", fpimm("d", b), 2),
                     fmove_out("x", 1, post(5)), fmove_out("x", 2, post(5))]
        # FMOVEM.X loads rounded (toward -inf: of the signed value)
        for x in ((0xbfff, 0x8000000000000401), (0xbfff, 0xc000000000000c00), (0xbc00, 0x8000000000000001)):
            body += [ld(3, x=x), fmove_out("d", 3, post(5))]
    # FRESTORE of a null frame: every register the default NaN
    body += [move("l", imm(0, "l"), pre(7)), frestore(post(7)), fmovem_x(0xff, True, post(5)),
             fop_r(FP_ADD, 0, 1), fmove_out("x", 1, post(5))]
    c = setup_regs()
    for k, (se, m) in enumerate(imgs):
        a = IMG + 12 * k
        c += [move("l", imm(se << 16, "l"), absl(a)), move("l", imm(m >> 32, "l"), absl(a + 4)),
              move("l", imm(m & 0xffffffff, "l"), absl(a + 8))]
    return c + body

def t_fp_formats():
    """the source and destination formats: L S X W D B from Dn, memory and
    immediates, and FMOVE FPn,<ea> in every format (to_int's saturation and
    inexact, single overflow / underflow)"""
    c = setup_regs() + fp_setup()
    xs = [(0x3fff, 0x8000000000000000), (0xbffe, 0xc000000000000001), (0x0000, 0x0000000000000001),
          (0x3c00, 0x8000000000000c00), (0x7fff, 0x0000000000000000), (0xffff, 0x4000000000000000),
          (0x43fe, 0xffffffffffffffff), (0x3bcd, 0xfffffffffffffc00), (0x3c00, 0xfffffffffffff800)]
    for fpcr in (0x00, 0x10, 0x20, 0x30, 0x40):
        c += [fmovem_ctl(["cr"], False, imm(fpcr, "l"))]
        for i, x in enumerate(xs):
            c += [fop_ea(FP_MOVE, "x", fpimm("x", x), i % 8), fop_ea(FP_ADD, "x", fpimm("x", x), (i + 1) % 8)]
        c += [fop_ea(FP_MOVE, "l", fpimm("l", 0x7fffffff), 0), fop_ea(FP_MUL, "w", fpimm("w", 0x8001), 0),
              fop_ea(FP_ADD, "b", fpimm("b", 0x81), 1), fop_ea(FP_MOVE, "s", fpimm("s", 0x00000001), 2),
              fop_ea(FP_MOVE, "s", fpimm("s", 0x7f800001), 3), fop_ea(FP_SUB, "s", fpimm("s", 0xff7fffff), 4)]
        for k in range(8):
            c += [move("l", imm(0x12345678 + k * 0x1111, "l"), Dn(k % 4)),
                  fop_ea(FP_MOVE, "l", Dn(k % 4), k), fop_ea(FP_ADD, "w", Dn(k % 4), k),
                  fop_ea(FP_SUB, "b", Dn(k % 4), k), fop_ea(FP_MUL, "s", Dn(k % 4), k)]
        c += aregs()
        for k in range(8):
            v = FP_VALS[(k * 5 + fpcr) % len(FP_VALS)]
            c += [fop_ea(FP_MOVE, "d", fpimm("d", v), k)]
            for f in ("l", "w", "b", "s"):
                c += [fmove_out(f, k, Dn(k % 8)), fmove_out(f, k, post(0)), fmove_out(f, k, ind(1))]
            c += [fmove_out("d", k, post(2)), fmove_out("x", k, post(3)), fmove_out("d", k, d16(16, 4)),
                  fmove_out("x", k, pre(5))]
            c += [fop_ea(FP_MOVE, "d", pre(2), (k + 1) % 8), fop_ea(FP_ADD, "x", pre(3), (k + 2) % 8),
                  fop_ea(FP_MOVE, "l", ind(1), (k + 3) % 8), fop_ea(FP_MOVE, "s", d16(-4, 0), (k + 4) % 8)]
    return c


def t_fp_movem():
    """FMOVEM.X both ways, static and dynamic lists, -(An), (An)+ and control
    modes; FMOVEM of the control registers to and from memory; FSAVE /
    FRESTORE of null and idle frames (the reset state from a null frame)"""
    c = setup_regs()
    c += [fsave(pre(7)), frestore(post(7)),                 # a null frame
          fop_ea(FP_MOVE, "l", imm(5, "l"), 0),              # used: an idle frame now
          fsave(pre(7)), move("l", ind(7), Dn(6)), frestore(post(7))]
    c += fp_setup()
    def rev(x): return int("{:08b}".format(x)[::-1], 2)   # a -(An) list (bit 7 FP7) as a normal one
    for lst in (0xff, 0x81, 0x3c, 0x01, 0x80, 0x5a):
        c += aregs()
        c += [fmovem_x(lst, True, pre(0)), fmovem_x(rev(lst), False, post(0)),
              fmovem_x(lst, True, d16(0x40, 1)), fmovem_x(lst, False, d16(0x40, 1)),
              moveq(lst & 0x7f, 2), moveq(rev(lst & 0x7f), 6), fmovem_x(0, True, pre(3), dyn=2),
              fmovem_x(0, False, post(3), dyn=6),
              fmovem_ctl(["cr", "sr", "iar"], True, pre(4)), fmovem_ctl(["cr", "sr", "iar"], False, post(4)),
              fmovem_ctl(["iar"], True, An(5)), fmovem_ctl(["iar"], False, An(5)),
              fmovem_ctl(["sr", "iar"], True, absl(BUF + 0x200)), fmovem_ctl(["sr", "iar"], False, absl(BUF + 0x200))]
    # a null frame resets the FPU; FSAVE of it, used again
    c += [move("l", imm(0, "l"), pre(7)), frestore(post(7)), fsave(pre(7)), move("l", post(7), Dn(7)),
          fmovem_x(0xff, True, pre(6)), fop_r(FP_ADD, 0, 1), fsave(pre(7)), frestore(post(7))]
    return c


def t_fp_cond():
    """FBcc, FScc, FDBcc and FTRAPcc (not taken) for all 32 predicates under
    the FPSR's condition codes of a positive, a negative, a zero, an
    infinity and a NaN (the signalling predicates set BSUN on a NaN)"""
    c = setup_regs() + fp_setup()
    for v in (0x3ff0000000000000, 0xbff0000000000000, 0, 0x7ff0000000000000, 0x7ff8000000000000):
        c += [fop_ea(FP_TST, "d", fpimm("d", v), 0)]
        for cond in range(32):
            c += [fscc(cond, Dn(cond % 8)), fbcc(cond, 4), nop(), fbcc(cond, 6, "l"), nop(), fscc(cond, post(1)),
                  ftrapcc(0, "w"), ftrapcc(0x10, "l"), ftrapcc(0), moveq(1, 3), fdbcc(cond, 3, -4)]
    return c


def t_fp_movem_hw():
    """FMOVEM.X with its list in the instruction (lx68k.sv), every mode it
    takes and those left to the routine (indexed, a list in Dn, an empty
    list), lists of 0 to 8 registers, FP ops in flight before and dependent
    ones right after; FMOVE.D and .X to and from (An), (An)+, -(An) and
    indexed; and short FP instructions just before a taken branch (the
    branch's prediction must be kept while the FP one waits for its words)"""
    c = setup_regs() + fp_setup()
    def rev(x): return int("{:08b}".format(x)[::-1], 2)
    for i, lst in enumerate((0xff, 0x01, 0x80, 0x03, 0x07, 0x0f, 0x1f, 0x3f, 0x7f, 0xaa, 0x55, 0x00, 0xfe, 0x18)):
        c += aregs() + [moveq(8, 3)]
        c += [fop_r(FP_DIV, 1, 2), fop_r(FP_ADD, 2, 3), fmovem_x(lst, True, pre(0)), fop_r(FP_MUL, 3, 4),
              fmovem_x(rev(lst), False, post(0)), fop_r(FP_ADD, 4, 5), fmovem_x(lst, True, absl(BUF + 0x300)),
              fmovem_x(lst, True, ind(1)), fmovem_x(rev(lst), False, d16(0, 1)),
              fmovem_x(lst, True, d16(0x40, 1)), fop_r(FP_SUB, 0, 7), fmovem_x(lst, False, absl(BUF + 0x300)),
              fmovem_x(lst, True, idx(4, 1, 3, True)), fmovem_x(lst, False, idx(4, 1, 3, True)),
              fmovem_x(lst, False, (7, 2, [0x0010])),     # (d16,pc): the code itself, as data
              fmovem_x(lst, True, pre(7)), fmovem_ctl(["sr"], True, Dn(4)), fmovem_x(rev(lst), False, post(7))]
        c += [fmove_out("d", i % 8, pre(2)), fmove_out("d", (i + 1) % 8, post(2)), fmove_out("d", (i + 2) % 8, idx(8, 2, 3, True)),
              fmove_out("x", (i + 3) % 8, pre(3)), fop_ea(FP_ADD, "x", post(3), i % 8), fmove_out("x", (i + 5) % 8, idx(0x20, 2, 3, True)),
              fop_ea(FP_MOVE, "x", idx(0x20, 2, 3, True), (i + 6) % 8), fop_ea(FP_MOVE, "d", idx(8, 2, 3, True), (i + 7) % 8)]
    # odd and word-aligned addresses, across lines and pages
    for off in (0x1ffd, 0x1ffe, 0x2ff1, 0x2ffa, 0x105, 0x20e):
        A = lambda x: movea("l", imm(BUF + off + x, "l"), 6)
        c += [A(0), fmovem_x(0xe1, True, ind(6)), fmovem_x(0x87, False, post(6)), A(48), fmovem_x(0x87, True, pre(6)),
              fmovem_x(0xe1, False, ind(6)), fmove_out("x", 1, post(6)), fmove_out("x", 2, ind(6)), fmove_out("x", 3, pre(6)),
              fmove_out("d", 4, pre(6)), fmove_out("d", 5, post(6)), fmove_out("x", 6, idx(-4, 6, 3, True)),
              fop_ea(FP_MOVE, "x", post(6), 7), fmovem_x(0x03, False, d16(-12, 6))]
    # each short FP instruction, a dbf after it, at each alignment
    c += aregs()
    ins = (lambda: fop_ea(FP_MOVE, "l", ind(1), 0), lambda: fop_ea(FP_ADD, "x", ind(1), 1), lambda: fmove_out("d", 2, ind(2)),
           lambda: fmovem_x(0x81, True, ind(2)), lambda: fmovem_x(0x81, False, ind(2)), lambda: fmovem_ctl(["sr"], True, ind(2)),
           lambda: fscc(4, ind(2)), lambda: fmovem_x(0, True, ind(2), dyn=0))
    for k, f in enumerate(ins):
        for pad in range(4):
            c += [moveq(6, 5), moveq(0x42, 0)] + [nop()] * pad + [Label("mh%d_%d" % (k, pad)), f(), dbcc("f", 5, "mh%d_%d" % (k, pad))]
    c += [fmovem_x(0xff, True, absl(BUF + 0x300))]
    c += [move("l", absl(BUF + 0x300 + 4 * i), Dn(i % 7)) for i in range(24)]
    return c


def t_fp_bcc():
    """FBcc's condition codes ahead of retirement (exec.sv r_fpcc): behind a
    divide or a square root still in flight, behind a younger compare that
    finishes before an older divide, just after a write of the FPSR, after
    ops that leave the codes alone (FMOVE out, FMOVEM), and in a loop whose
    FBcc and Bcc mispredict with FP ops in flight (the codes then come back
    from the retired FPSR); signaling conditions on a NaN set BSUN"""
    ONE, TWO, NAN = 0x3ff0000000000000, 0x4000000000000000, 0x7ff8000000000000
    n = [0]
    def br(cond, size="w"):
        """FBcc over an addq: d0 counts the ones not taken"""
        n[0] += 1
        return [fbcc(cond, 4 if size == "w" else 6, size), addq("l", 1, Dn(0))]
    c = setup_regs() + [moveq(0, 0), fop_ea(FP_MOVE, "d", fpimm("d", ONE), 0), fop_ea(FP_MOVE, "d", fpimm("d", TWO), 1),
                        fop_ea(FP_MOVE, "d", fpimm("d", NAN), 2), fop_ea(FP_MOVE, "d", fpimm("d", 0xc008000000000000), 3)]
    for cond in (0x01, 0x0e, 0x02, 0x04, 0x05, 0x0c, 0x12, 0x14, 0x1b, 0x1e, 0x08, 0x18):
        # the codes of the divide / square root itself
        c += [fop_r(FP_MOVE, 3, 4), fop_r(FP_DIV, 1, 4)] + br(cond)
        c += [fop_r(FP_SQRT, 1, 5)] + br(cond, "l")
        # an older divide (negative), younger ops done before it
        c += [fop_r(FP_MOVE, 3, 4), fop_r(FP_DIV, 1, 4), fop_r(FP_CMP, 0, 1)] + br(cond)
        c += [fop_r(FP_MOVE, 0, 4), fop_r(FP_DIV, 1, 4), fop_r(FP_TST, 2, 0)] + br(cond, "l") + br(cond ^ 0x10)
        c += [fop_r(FP_DIV, 1, 4), fop_r(FP_DIV, 3, 5), fop_r(FP_ADD, 0, 6), fop_r(FP_CMP, 1, 0)] + br(cond) + br(cond)
        # written by FMOVE to the FPSR
        for sr in (0, 0x04000000, 0x08000000, 0x01000000, 0x0f000000):
            c += [fmovem_ctl(["sr"], False, imm(sr, "l"))] + br(cond)
        # a store and FMOVEM between the compare and the branch
        c += [fop_r(FP_CMP, 0, 1), fmove_out("s", 1, absl(BUF + 0x40)), fmovem_x(0x18, True, absl(BUF + 0x80))] + br(cond)
        c += [fmovem_ctl(["sr"], True, Dn(4))]
    # an xorshift decides each compare's outcome; the Bcc on another of its bits
    c += [move("l", imm(0x1d872b41, "l"), Dn(6)), move("w", imm(300, "w"), Dn(5)), Label("fb_top"),
          move("l", Dn(6), Dn(1)), shift_i("ls", True, "l", 5, 1), eor("l", 1, Dn(6)),
          move("l", Dn(6), Dn(1)), shift_i("ls", False, "l", 7, 1), eor("l", 1, Dn(6)),
          fop_ea(FP_MOVE, "l", Dn(6), 5), fop_r(FP_DIV, 1, 5), bit_i("btst", 3, Dn(6)), bcc("ne", "fb_a"),
          fop_r(FP_TST, 2, 0), fop_r(FP_DIV, 3, 5), addq("l", 1, Dn(2)), Label("fb_a")]
    c += br(0x04) + [fop_ea(FP_CMP, "l", Dn(6), 0)] + br(0x12) + br(0x0a) + [fop_r(FP_TST, 5, 0)] + br(0x1d)
    c += [dbcc("f", 5, "fb_top"), fmovem_ctl(["sr", "iar"], True, absl(BUF + 0x200)), move("l", absl(BUF + 0x200), Dn(3))]
    return c


def t_fp_fault(p8k=False):
    """FP1: access faults in the FPU routines (W5's assist; acc_fault's
    environment): operand loads from an invalid page (FMOVE.D / .X, FADD.S,
    FMOVEM.X, FMOVEM of the control registers, FRESTORE), stores to a W page
    (FMOVE.X / .D / .L out, FMOVEM.X, FSAVE, FScc), and accesses that cross
    into the broken page (the stores before the fault stay written, as in
    q800sim).  The FPSR / FPIAR / registers the faulting instruction would
    change must be unchanged when it restarts; the areas are read back"""
    pg = 0x2000 if p8k else 0x1000
    tcv = 0xc000 if p8k else 0x8000
    ROOT, PT40, PG40, PG40B = 0xc0000, 0xc0a00, 0xc0c00, 0xc0e00
    CB = 0x21
    good = {ROOT + 4 * 0x20: PT40 | 2, PT40: PG40 | 2, PT40 + 4: PG40B | 2}
    for k in range(8):
        good[PG40 + 4 * k] = (ACC_PA + k * pg) | CB
    for k in range(2):
        good[PG40B + 4 * k] = (ACC_PA + k * pg) | CB
    va = lambda k, off=0: ACC_V + pg * k + off
    def brk(addr, v):
        return [move("l", imm(v, "l"), absl(addr)), pflush("a")]
    def pgd(k): return PG40 + 4 * k
    W = lambda k: good[pgd(k)] | 4
    c = acc_mmu_on(good, tcv) + dpat()
    c += fp_setup() + [fmovem_ctl(["cr"], False, imm(0x30, "l")), fmovem_ctl(["sr"], False, imm(0x0f00f0f8, "l"))]
    c += [movea("l", imm(va(1), "l"), 2), movea("l", imm(va(2, -4), "l"), 3), movea("l", imm(va(2, -8), "l"), 4)]
    # loads from an invalid page, and across into it
    for k, ins in enumerate((fop_ea(FP_MOVE, "d", ind(2), 1), fop_ea(FP_ADD, "x", post(2), 2),
                             fop_ea(FP_MUL, "s", d16(8, 2), 3), fop_ea(FP_SUB, "d", ind(3), 4),
                             fop_ea(FP_MOVE, "x", ind(4), 5), fop_ea(FP_DIV, "l", d16(4, 3), 6))):
        c += brk(pgd(1 if k < 3 else 2), 0) + [ins]
    c += [fmovem_x(0xff, True, ind(3))] + brk(pgd(2), 0) + [fmovem_x(0xff, False, ind(3))]
    c += brk(pgd(1), 0) + [fmovem_ctl(["cr", "sr", "iar"], False, ind(2))]
    c += brk(pgd(2), 0) + [frestore(ind(3))]
    # stores to a W page, and across into it (the first page's part stays)
    c += [movea("l", imm(va(1), "l"), 2)]
    for k, ins in enumerate((fmove_out("x", 1, ind(2)), fmove_out("d", 2, d16(0x10, 2)), fmove_out("l", 3, post(2)),
                             fmove_out("s", 4, d16(0x20, 2)), fmove_out("x", 5, ind(4)), fmove_out("d", 6, ind(3)),
                             fmove_out("w", 7, pre(2)))):
        c += brk(pgd(1 if k < 4 or k == 6 else 2), W(1 if k < 4 or k == 6 else 2)) + [ins]
    c += brk(pgd(2), W(2)) + [movea("l", imm(va(2, -0x18), "l"), 5), fmovem_x(0xff, True, ind(5))]
    c += brk(pgd(2), W(2)) + [movea("l", imm(va(2, 0x30), "l"), 5), fmovem_x(0xff, True, pre(5))]
    for off, f in ((4, lambda: fmove_out("x", 3, pre(5))), (4, lambda: fmove_out("d", 4, pre(5))), (-4, lambda: fmove_out("x", 5, post(5))),
                   (-4, lambda: fmove_out("d", 6, post(5))), (-8, lambda: fmovem_x(0x18, True, ind(5)))):
        c += brk(pgd(2), W(2)) + [movea("l", imm(va(2, off), "l"), 5), f(), move("l", An(5), Dn(3))]
    c += brk(pgd(2), 0) + [movea("l", imm(va(2, -0x18), "l"), 5), fmovem_x(0x3c, False, post(5)), move("l", An(5), Dn(3))]
    c += brk(pgd(1), W(1)) + [fmovem_ctl(["cr", "sr", "iar"], True, d16(0x40, 2))]
    c += brk(pgd(1), W(1)) + [fsave(d16(0x60, 2))]
    c += brk(pgd(1), W(1)) + [fscc(0x0f, d16(0x70, 2))]
    # read the areas back (doubles' images: loaded into the FP registers too)
    c += [move("l", absl(va(1, off)), Dn(i % 5)) for i, off in enumerate(range(0, 0x80, 4))]
    c += [move("l", absl(va(2, off - 0x40)), Dn(i % 5)) for i, off in enumerate(range(0, 0x80, 4))]
    c += [movea("l", imm(va(2, -0x18), "l"), 5), fmovem_x(0xff, False, ind(5))]
    c += [moveq(0, 0)] + [movec_to("d0", ctl) for ctl in ("tc", "dtt0", "itt0", "urp", "srp")] + aregs()
    return exc_env_acc(c)


def t_fp_movem_round():
    """FMOVEM.X loads of extended values that are not doubles: q800sim rounds
    each to a double with the FPCR's rounding mode (to_d under it), the FPSR
    untouched; every mode, values with ties, sticky bits, unnormals,
    denormals below the double range, overflows, NaNs with a sign and a
    payload, pseudo-infinities.  (Before the user's 2026-11-20 change q800sim
    kept the raw image: FP1's known gap, a stop then)"""
    xs = [(0x3fff, 0x8000000000000001), (0x3fff, 0x8000000000000400), (0x3fff, 0x8000000000000c00),
          (0xbfff, 0x80000000000007ff), (0x4000, 0xfffffffffffffc00), (0x3c00, 0x8000000000000c00),
          (0x3bcd, 0xfffffffffffffc00), (0xbbcc, 0x8000000000000001), (0x43fe, 0xfffffffffffffc00),
          (0xc3fe, 0xffffffffffffffff), (0x5000, 0x8000000000000000), (0x0000, 0x0000000000000001),
          (0x3fff, 0x4000000000000001), (0xffff, 0x4000000000000123), (0x7fff, 0x8000000000000000),
          (0x7fff, 0x0000000000000000)]
    c = setup_regs() + fp_setup() + aregs()
    for fpcr in (0x00, 0x10, 0x20, 0x30, 0x60):
        c += [fmovem_ctl(["cr"], False, imm(fpcr, "l")), fmovem_ctl(["sr"], False, imm(0x0f00f0f8, "l"))]
        for i in range(0, len(xs), 4):
            for j, (se, m) in enumerate(xs[i:i + 4]):
                o = 12 * j
                c += [move("l", imm(se << 16, "l"), d16(o, 0)), move("l", imm(m >> 32, "l"), d16(o + 4, 0)),
                      move("l", imm(m & 0xffffffff, "l"), d16(o + 8, 0))]
            c += [fmovem_x(0xf0 >> (i // 4 % 2 * 4), False, ind(0)), fmovem_x(0xff, True, d16(0x100, 0)),
                  fop_r(FP_ADD, 0, 1), fop_r(FP_MOVE, 4, 2)]
    return c


FP_UNIMP = [0x02, 0x06, 0x08, 0x09, 0x0a, 0x0c, 0x0d, 0x0e, 0x0f, 0x10, 0x11, 0x12, 0x14, 0x15, 0x16, 0x19, 0x1c, 0x1d,
            0x21, 0x25] + list(range(0x30, 0x38))   # the 68040 leaves these to software
FP_UNDEF = [0x05, 0x07, 0x0b, 0x13, 0x17, 0x1b, 0x29, 0x2f, 0x39, 0x3b, 0x3f, 0x42, 0x46, 0x4e, 0x5f, 0x61, 0x65, 0x70, 0x7f]


def fp_env(body):
    """exc_env with the FPU's traps:
      h_fp11   vector 11: a format 0 frame (an undefined form) as h_skip, past
               the 4 bytes of a register form; format 2 (an unimplemented
               operation): records the frame, saves the FPU's state as an OS's
               switch would (FSAVE, FRESTORE), then as the handler does:
               FSAVE, FMOVEM.X, an FP instruction, FSAVE (idle), its frame
               dropped by FRESTORE of the idle one
      h_fp55   vector 55, packed decimal: for a source the operand 1.5 goes in
               the busy frame, marked $FE: FRESTORE computes; for a destination
               (format 3) FSAVE's frame is dropped"""
    env = exc_env([], handlers={11: "h_fp11", 55: "h_fp55"})
    at = [i for i, x in enumerate(env) if isinstance(x, Label) and x.name == "start"][0]
    h = [Label("h_fp11")] + frame_regs() + [btst_fmt(), bcc("ne", "h11_fmt2"), addq("w", 4, d16(4, 7)), rte()]
    h += [Label("h11_fmt2")] + frame_regs(True)
    h += [fsave(pre(7)), frestore(post(7)), fsave(pre(7)), fmovem_ctl(["sr", "iar"], True, absl(BUF + 0x7800)),
          fmovem_x(0xff, True, absl(BUF + 0x7810)), fop_r(FP_MOVE, 7, 7), fsave(absl(BUF + 0x7900)), lea(d16(52, 7), 7),
          fmovem_x(0xff, False, absl(BUF + 0x7810)), frestore(absl(BUF + 0x7900)), rte()]
    h += [Label("h_fp55")] + frame_regs(True) + [btst_fmt(), bcc("ne", "h55_out")]
    h += [fsave(pre(7)), frestore(post(7)), fsave(pre(7)), move("l", imm(0x3fff0000, "l"), d16(88, 7)),
          move("l", imm(0xc0000000, "l"), d16(92, 7)), move("l", imm(0, "l"), d16(96, 7)),
          move("b", imm(0xfe, "b"), d16(8, 7)), frestore(post(7)), rte()]
    h += [Label("h55_out"), fsave(pre(7)), lea(d16(100, 7), 7), rte()]
    return env[:at] + h + env[at:] + body


def btst_fmt():
    """Z clear for a frame of format 2 or 3 (its format / vector word)"""
    return bit_i("btst", 5, d16(6, 7))


def fp_state(k):
    """the FPU's results where the checker's stores see them"""
    return [fmovem_ctl(["cr", "sr", "iar"], True, absl(BUF + 0x7a00)), fmovem_x(0x80 >> (k % 8), True, absl(BUF + 0x7a10)),
            fsave(absl(BUF + 0x7b00))]


def t_fp_unimp(pre0=[]):
    """the operations a 68040 leaves to software (vector 11, format 2): every
    one from a register, and through every format and address mode; the
    frame's PC, address and FPIAR, (An)+ / -(An) done, FSAVE's 52-byte frame
    (tags, both operands, the command words), kept over FRESTORE and cleared by
    the next FP instruction"""
    b = BUF + 0x100
    imgs = [(0x3fff, 1 << 63), (0, 0), (0x8000, 0), (0x7fff, 0), (0xffff, 0), (0x7fff, 0xc000000000000000), (0x4000, 0xc90fdaa22168c235),
            (0x3c01, 0x8000000000000000), (0x0001, 0x8000000000000000), (0xbffe, 0xa000000000000000)]
    c = pre0 + fp_setup()
    for i, op in enumerate(FP_UNIMP):
        c += [fop_r(op, i % 8, (i * 3 + 1) % 8)] + fp_state(i) + [fop_ea(op, "x", fpimm("x", imgs[i % len(imgs)]), i % 8)]
    eas = [ind(1), post(1), pre(1), d16(0x20, 1), idx(4, 1, "d2", True, 4), absl(b + 0x30), fidx(1, 2, bd=0x40, xl=True),
           fidx(1, None, bd=0x44, bdsz=32)]
    for i, f in enumerate(("l", "s", "x", "w", "d", "b")):
        for k, ea in enumerate(eas):
            op = FP_UNIMP[(i * 8 + k) % len(FP_UNIMP)]
            c += [movea("l", imm(b, "l"), 1), moveq(4, 2), fop_ea(op, f, ea, k), move("l", An(1), Dn(0))]
        if f in "lswb":
            c += [fop_ea(FP_UNIMP[i], f, Dn(i), i)]
        c += [fop_ea(FP_UNIMP[i + 9], f, fpimm(f, {"x": (0x4002, 0xa << 60), "d": 0x4024000000000000, "s": 0x41200000}.get(f, 10)), i)]
    return fp_env(c)


def t_q8_fptrap(bi=0):
    """the FPU's traps where only the console shows the result: every operation a
    68040 leaves to software from a register and from memory, large trig
    operands, packed sources and destinations; a sum over each exception
    frame, FSAVE's frame and the FP registers, and the number of traps"""
    def add_up(nl, tag):   # d6: nl longs at (a7)
        return [movea("l", An(7), 3), moveq(nl - 1, 5), Label("s_" + tag), move("l", post(3), Dn(0)),
                shift_i("ro", True, "l", 1, 6), add("l", Dn(0), 6), dbcc("f", 5, "s_" + tag)]
    h = {11: ["h_u", [addq("l", 1, Dn(7)), fsave(pre(7))] + add_up((52 + 12) // 4, "u") + [lea(d16(52, 7), 7), rte()]],
         55: ["h_p", [addq("l", 1, Dn(7)), btst_fmt(), bcc("ne", "h_pd"), fsave(pre(7))] + add_up((100 + 8) // 4, "p") +
              [move("l", imm(0x3fff0000, "l"), d16(88, 7)), move("l", imm(0xc0000000, "l"), d16(92, 7)),
               move("l", imm(0, "l"), d16(96, 7)), move("b", imm(0xfe, "b"), d16(8, 7)), frestore(post(7)), rte(),
               Label("h_pd"), fsave(pre(7))] + add_up((100 + 12) // 4, "d") + [lea(d16(100, 7), 7), rte()]]}
    c = scc_init() + [moveq(0, 6), moveq(0, 7), movea("l", imm(0x3000, "l"), 2)]
    c += [fop_ea(FP_MOVE, "x", fpimm("x", (0x3ffe + k, 0x9249249249249249)), k) for k in range(8)]
    c += [fmove_out("x", 5, ind(2))]
    for i, op in enumerate(FP_UNIMP):
        c += [fop_r(op, i % 8, (i * 3 + 1) % 8), fop_ea(op, "x", ind(2), i % 8)]
    for e in (5, 20, 33, 63, 64, 65, 100, 1000):
        c += [fop_ea(0x0e, "x", fpimm("x", (16383 + e, 0xc90fdaa22168c235)), 1)]
    P = (7, 4, [0x4001, 0x0001, 0x2345, 0x6789, 0x0123, 0x4567])
    c += [fop_ea(FP_MOVE, "p", P, 1), fop_ea(FP_ADD, "p", P, 2), fop_ea(FP_MUL, "p", P, 3), fmove_out("p", 4, ind(2), 5)]
    c += [lea(d16(-96, 7), 7), fmovem_x(0xff, True, ind(7))] + add_up(96 // 4, "r") + [lea(d16(96, 7), 7)]
    c += puts("traps=") + [move("l", Dn(7), Dn(3)), bsr("puthex", "w")]
    c += puts(" sum=") + [move("l", Dn(6), Dn(3)), bsr("puthex", "w")] + puts("\r\nDONE\r\n")
    return q8_prog(c, h)


def t_fp_trig():
    """FSIN, FCOS, FTAN, FSINCOS of large operands: FSAVE's frame has them
    reduced modulo 2 pi (|x| >= 32), other operations' unchanged"""
    ms = [0x8000000000000000, 0xffffffffffffffff, 0xc90fdaa22168c235, 0xfb53d14aa9c2f2c4, 0x9a3b1f2c4d5e6f70]
    c = fp_setup()
    n = 0
    for e in (4, 5, 6, 7, 10, 20, 31, 32, 33, 62, 63, 64, 65, 100, 126, 127, 128, 1000, 1023):
        for m in ms:
            op = (0x0e, 0x1d, 0x0f, 0x30, 0x37)[n % 5]
            c += [fop_ea(op, "x", fpimm("x", ((0x8000 if n & 1 else 0) | (16383 + e), m)), n % 8)]
            n += 1
    for op in (0x10, 0x21, 0x0a):
        c += [fop_ea(op, "x", fpimm("x", (16383 + 70, ms[2])), 1)]
    return fp_env(c)


def t_fp_packed(pre0=[]):
    """packed decimal (vector 55): sources in memory and immediate with every
    native operation (format 0, FSAVE's 100-byte frame, FRESTORE of the frame
    with a converted operand computes), with an unimplemented one (vector 11);
    destinations (format 3, its address)"""
    P = (7, 4, [0x4001, 0x0001, 0x2345, 0x6789, 0x0123, 0x4567])
    b = BUF + 0x100
    c = pre0 + fp_setup()
    for i, op in enumerate(FP_ARITH + FP_MONO + FP_ARITH_SD):
        c += [fop_ea(op, "p", P, i % 8)] + fp_state(i)
    eas = [ind(1), post(1), pre(1), d16(0x20, 1), idx(4, 1, "d2", True, 4), absl(b + 0x30), fidx(1, 2, bd=0x40, xl=True)]
    for k, ea in enumerate(eas):
        c += [movea("l", imm(b, "l"), 1), moveq(4, 2), fop_ea(FP_ADD, "p", ea, k), move("l", An(1), Dn(0)),
              fop_ea(FP_UNIMP[k], "p", ea, k), move("l", An(1), Dn(0)), fmove_out("p", k, ea, 5), move("l", An(1), Dn(0)),
              fmove_out(7, k, ea, 0x30), move("l", An(1), Dn(0))] + fp_state(k)
    return fp_env(c)


def t_fp_undef():
    """undefined opmodes and forms are line F (format 0, the instruction's
    PC) and leave the FPU as it was: a null state stays null; FRESTORE of a bad
    frame is a format error; FPSR's quotient stands through native operations"""
    b = BUF + 0x7c00
    c = [move("l", imm(0, "l"), absl(b)), frestore(absl(b))]
    for op in FP_UNDEF:
        c += [fop_r(op, 1, 2), fsave(absl(b + 0x10))]
    c += [fmove_out("d", 1, An(1)), fop_ea(FP_ADD, "l", An(2), 3), fsave(absl(b + 0x10))] + fp_setup()
    for op in FP_UNDEF:
        c += [fop_r(op, 1, 2)] + fp_state(2)
    for i, op in enumerate(FP_ARITH + FP_MONO + FP_ARITH_SD):
        c += [fmovem_ctl(["sr"], False, imm(0x0fa50000 ^ (i << 16), "l")), fop_r(op, i % 8, (i + 1) % 8)] + fp_state(i)
    for w in (0x40000000, 0x41180000, 0x41610000, 0x01000000, 0xff600000):
        c += [move("l", imm(w, "l"), absl(b)), movea("l", imm(b, "l"), 1)]
        # (h_fmterr steps 2 bytes past the opword)
        c += [frestore(ind(1)), lea(d16(0, 7), 7)] + [fsave(absl(b + 0x10))]
    return fp_env(c)


def t_fp_denorm():
    """gradual underflow (FP1: the units compute denormals in full): products,
    quotients, sums and narrowings whose results are denormal or round to the
    smallest normal, double and single, in every rounding mode; denormal
    operands to every unit; FSCALE / FGETEXP / FGETMAN / FINT of denormals"""
    tiny = [0x0010000000000000, 0x000fffffffffffff, 0x0000000000000001, 0x0008000000000001, 0x001fffffffffffff,
            0x3810000000000000, 0x380fffffffffffff, 0x36a0000000000000, 0x3690000000000001, 0x369fffffffffffff]
    fac = [0x3fe0000000000000, 0x3fefffffffffffff, 0x3fd5555555555555, 0x3ff8000000000000, 0x4000000000000000,
           0x3cb0000000000000, 0x3fe0000000000001, 0x3ff0000000000001]
    c = setup_regs() + fp_setup()
    for fpcr in (0x00, 0x10, 0x20, 0x30, 0x40, 0x60):
        c += [fmovem_ctl(["cr"], False, imm(fpcr, "l"))]
        for i, t in enumerate(tiny):
            f = fac[i % len(fac)]
            sg = 0x8000000000000000 if (i + fpcr // 16) & 1 else 0
            c += [fop_ea(FP_MOVE, "d", fpimm("d", t | sg), 1), fop_ea(FP_MOVE, "d", fpimm("d", f), 2)]
            c += [fop_r(FP_MUL, 2, 1), fop_ea(FP_DIV, "d", fpimm("d", fac[(i + 3) % len(fac)]), 1),
                  fop_ea(FP_MOVE, "d", fpimm("d", t), 3), fop_ea(FP_SUB, "d", fpimm("d", t ^ 0x8000000000000001), 3),
                  fop_ea(FP_ADD, "d", fpimm("d", (t + 1) | 0x8000000000000000), 3),
                  fop_ea(0x63, "d", fpimm("d", f), 3), fop_ea(0x67, "d", fpimm("d", f), 3),   # FSMUL / FDMUL
                  fop_ea(0x60, "d", fpimm("d", 0x4000000000000000), 3),                      # FSDIV
                  fop_ea(FP_SGLMUL, "d", fpimm("d", f), 3), fop_ea(FP_SGLDIV, "d", fpimm("d", 0x4010000000000000), 3),
                  fop_ea(FP_MOVE, "d", fpimm("d", t), 4), fop_r(FP_SQRT, 4, 5), fop_r(FP_GETEXP, 4, 5),
                  fop_r(FP_GETMAN, 4, 5), fop_r(FP_INT, 4, 5), fop_ea(FP_SCALE, "l", fpimm("l", (i * 37) - 200), 4),
                  fop_ea(FP_DIV, "d", fpimm("d", t), 2), fop_ea(FP_MUL, "d", fpimm("d", t), 4),
                  fmove_out("s", 4, Dn(0)), fop_ea(FP_MOVE, "s", Dn(0), 6),
                  fop_ea(FP_MOVE, "s", fpimm("s", 0x00400001 + i), 7), fop_ea(FP_MUL, "s", fpimm("s", 0x00000003), 7),
                  fop_ea(FP_CMP, "d", fpimm("d", t ^ 1), 4)]
    return c


def t_mul64i(seed):
    """MULx.L #imm,Dh:Dl (one uop with two destinations, fe68k_scope.hh
    fold_mul64) among (An)+ / -(An) accesses, which share its second write
    port, with its results used at once, stored, tested and branched on
    (mispredicts: the values change every pass); Dh = Dl too"""
    import random
    r = random.Random(seed)
    edge = [0, 1, 2, 10, 0xffffffff, 0x80000000, 0x7fffffff, 0xcccccccd, 0x66666667]
    c = setup_regs() + [move("l", imm(60, "l"), absw(LOW)), Label("top")] + aregs()[:6]
    for k in range(150):
        l, h, x = r.randrange(8), r.randrange(8), r.randrange(8)
        p = r.randrange(12)
        if p < 4:
            v = r.choice(edge) if r.random() < 0.4 else r.getrandbits(32)
            c.append([0x4c3c, (l << 12) | (r.randrange(2) << 11) | 0x400 | h, v >> 16, v & 0xffff])
            q = r.randrange(4)
            if q == 0:      # its flags
                c += [bcc(r.choice(["eq", "ne", "mi", "pl", "cs", "vs"]), "s%d" % k), addq("l", 3, Dn(x)), Label("s%d" % k)]
            elif q == 1:    # the high word at once
                c.append(add("l", Dn(h), x))
            elif q == 2:    # as an address's index, kept in the buffer
                c += [andi("l", 0x3c, Dn(h)), move("l", idx(8, 6, h, True), Dn(x))]
        elif p < 7:
            a = r.randrange(6)
            c.append(move("l", post(a), Dn(l)) if p < 6 else move("l", Dn(h), post(a)))
        elif p < 9:
            c.append(move("l", pre(r.randrange(6)), Dn(l)))
        elif p == 9:
            c.append([0x4c00 | x, (l << 12) | (r.randrange(2) << 11) | (r.randrange(2) << 10) | h])
        elif p == 10:
            c += [lsr_bit(x), bcc("cs", "b%d" % k), eor("l", l, Dn(h)), Label("b%d" % k)]
        else:
            c.append(add("l", Dn(x), l))
    return c + [subq("l", 1, absw(LOW)), bcc("ne", "top", "w")]


def lsr_bit(dn): return [0xe248 | 0x40 | dn]   # LSR.W #1,Dn: C the low bit


TESTS = {
    "mul64i_1": ("halt", lambda: t_mul64i(1)),
    "mul64i_2": ("halt", lambda: t_mul64i(2)),
    "mul64i_3": ("halt", lambda: t_mul64i(3)),
    "nop_moveq": ("halt", t_nop_moveq),
    "mis_basic": ("halt", t_mis_basic),
    # FP1: the FPU
    "fp_nan": ("halt", t_fp_nan),
    "fp_basic": ("halt", t_fp_basic),
    "fp_fullext": ("halt", t_fp_fullext),
    "fp_formats": ("halt", t_fp_formats),
    "fp_movem": ("halt", t_fp_movem),
    "fp_cond": ("halt", t_fp_cond),
    "fp_bcc": ("halt", t_fp_bcc),
    "fp_movem_hw": ("halt", t_fp_movem_hw),
    "fp_denorm": ("halt", t_fp_denorm),
    "fp_fault": ("halt", t_fp_fault, {"acc_faults": (">=", 20), "acc_faults_mc": (">=", 20)}),
    "fp_fault8k": ("halt", lambda: t_fp_fault(True), {"acc_faults": (">=", 20)}),
    "fp_movem_round": ("halt", t_fp_movem_round),
    "fp_unimp": ("halt", t_fp_unimp, {"exc_gfault": (">=", 100)}),
    "fp_trig": ("halt", t_fp_trig, {"exc_gfault": (">=", 98)}),
    "fp_packed": ("halt", t_fp_packed, {"exc_gfault": (">=", 50)}),
    "fp_unimp_irq": ("halt", lambda: t_fp_unimp([move_to_sr(imm(0x2000, "w"))]), {"_args": "--irq-every 41 --irq-level 0", "irqs_taken": (">=", 30)}),
    "fp_packed_irq": ("halt", lambda: t_fp_packed([move_to_sr(imm(0x2000, "w"))]), {"_args": "--irq-every 41 --irq-level 0", "irqs_taken": (">=", 30)}),
    "fp_undef": ("halt", t_fp_undef, {"exc_gfault": (">=", 40)}),
    "mis_fwd": ("halt", t_mis_fwd),
    "mis_cross": ("halt", t_mis_cross, {"mis_xpass": (">=", 120), "mis_reruns": 0}),
    "mis_mc": ("halt", t_mis_mc, {"mis_reruns_mc": (">=", 2), "mis_xpass": (">=", 2)}),   # (only page crossers re-run)
    "divl_reg": ("halt", t_divl_reg),
    "smc_l2": ("halt", t_smc_l2),
    "smc_l2_8k": ("halt", lambda: t_smc_l2(True)),
    "cpush_pa": ("halt", t_cpush_pa),
    "cpush_pa_8k": ("halt", lambda: t_cpush_pa(True)),
    "jsr_full": ("halt", t_jsr_full),
    "jsr_full_bs": ("halt", t_jsr_full_bs),
    "ifetch": ("halt", t_ifetch, {"ifetch_faults": (">=", 13), "itlb_walks": (">=", 10)}),
    "ifetch8k": ("halt", lambda: t_ifetch(True), {"ifetch_faults": (">=", 13)}),
    "mis_divl": ("halt", t_mis_divl, {"mis_xpass": (">=", 16)}),
    "mis_mc_crack": ("halt", t_mis_mc, {"_args": "--crack 6", "mis_reruns_mc": (">=", 2), "mis_xpass": (">=", 2)}),
    "mis_irq": ("halt", t_mis_irq, {"_args": "--irq-every 5 --irq-level 0", "irqs_taken": (">=", 30),
                                    "mis_reruns": (">=", 25), "mis_xpass": (">=", 60)}),
    "mis_xflush": ("halt", t_mis_basic, {"_args": "--xflush-every 13", "mis_xpass": (">=", 50)}),
    "mis_unc": ("halt", t_mis_unc, {"mis_reruns": (">=", 30), "reruns": (">=", 0)}),
    "mis_unc_one": ("halt", t_mis_unc_one, {"dev_writes": 4, "mis_reruns": 14, "mis_pieces": 56}),
    "mis_cas": ("halt", t_mis_cas, {"mis_reruns": (">=", 3)}),
    "cas": ("halt", t_cas),
    "cas_fault": ("halt", t_cas_fault, {"acc_faults": (">=", 17)}),
    "cas_fault8k": ("halt", lambda: t_cas_fault(True), {"acc_faults": (">=", 17)}),
    "cas_unc": ("halt", t_cas_unc),
    "move16": ("halt", t_move16),
    "move16_exec": ("halt", t_move16_exec),
    "a7_unlk": ("halt", t_a7_unlk),
    "a7_jsr_ind": ("halt", t_a7_jsr_ind),
    "a7_jsr_d16": ("halt", t_a7_jsr_d16),
    "a7_jsr_idx": ("halt", t_a7_jsr_idx),
    "move16_fault": ("halt", t_move16_fault, {"acc_faults": (">=", 13)}),
    "move16_fault8k": ("halt", lambda: t_move16_fault(True), {"acc_faults": (">=", 13)}),
    "move16_unc": ("halt", t_move16_unc),
    "move16_wrongpath": ("halt", t_move16_wrongpath),
    "mis_fault": ("halt", t_mis_fault, {"acc_faults": (">=", 45), "mis_reruns": (">=", 60), "mis_reruns_mc": (">=", 8)}),
    "mis_fault8k": ("halt", lambda: t_mis_fault(True), {"acc_faults": (">=", 45)}),
    "alu_reg": ("halt", t_alu_reg),
    "ea_modes": ("halt", t_ea_modes),
    "immediates": ("halt", t_immediates),
    "shifts_bits": ("halt", t_shifts_bits),
    "muldiv": ("halt", t_muldiv),
    "xflags": ("halt", t_xflags),
    "misc": ("halt", t_misc),
    "not_in_slice": ("not in slice", t_not_in_slice),
    "bcc_all": ("halt", t_bcc_all),
    "dbf": ("halt", t_dbf),
    "bsr_rts": ("halt", t_bsr_rts, {"ret_mis": 0}),
    "rtd": ("halt", t_rtd, {"ret_mis": 0}),
    "rtr": ("halt", t_rtr, {"ret_mis": 0}),
    "bcd": ("halt", t_bcd),
    "jsr_an": ("halt", t_jsr_an),
    "jmp_pc": ("halt", t_jmp_pc),
    "rts_corrupt": ("halt", t_rts_corrupt),
    "recursion": ("halt", t_recursion, {"ret_mis": 36}),
    "bp_sameline": ("halt", t_bp_sameline, {}),
    "pd_move_full": ("halt", t_pd_move_full, {}),
    "itp_dispatch": ("halt", t_itp_dispatch, {"call_mis": ("<=", 250)}),
    "ras_repair": ("halt", t_ras_repair, {"ret_mis": 0}),
    "pcrel_data": ("halt", t_pcrel_data),
    "patterns": ("halt", t_patterns),
    "idx_brief": ("halt", t_idx_brief),
    "idx_pc": ("halt", t_idx_pc),
    "idx_full": ("halt", t_idx_full),
    "jtab": ("halt", t_jtab),
    "long_flows": ("halt", t_long_flows),
    "movep": ("halt", t_movep),
    "pack": ("halt", t_pack),
    "dbcc_all": ("halt", t_dbcc_all),
    "bitfield_mem": ("halt", t_bitfield_mem),
    "mc_ccr_sr": ("halt", t_mc_ccr_sr, {"mc_insns": (">=", 80)}),
    "mc_movec": ("halt", t_mc_movec),
    "mc_divl": ("halt", t_mc_divl),
    "mc_bitfield": ("halt", t_mc_bitfield),
    "mc_misc": ("halt", t_mc_misc),
    "mc_mmu": ("halt", t_mc_mmu),
    "mc_mmu_walk": ("halt", t_mc_mmu_walk),
    "mc_mmu_walk_um": ("halt", lambda: t_mc_mmu_walk(True), {"_args": "--walk-um 1"}),
    "mc_mmu_xlate": ("halt", t_mc_mmu_xlate, {"atc_fills": (">=", 40), "atc_bad": 0}),
    "mc_mmu_xlate8k": ("halt", lambda: t_mc_mmu_xlate(True), {"atc_fills": (">=", 30), "atc_bad": 0}),
    "mc_full_ea": ("halt", t_mc_full_ea, {"mc_exit_mis": (">=", 8)}),
    "mc_mispredict": ("halt", t_mc_mispredict, {"mc_mis": (">=", 20), "mc_restarts": (">=", 20)}),
    "mc_xflush": ("halt", t_mc_mispredict, {"_args": "--xflush-every 7", "mc_restarts": (">=", 20)}),
    "movem_forms": ("halt", t_movem_forms),
    "movem_base": ("halt", t_movem_base),
    "movem_wsext": ("halt", t_movem_wsext),
    "movem_rob": ("halt", t_movem_rob),
    "movem_mispredict": ("halt", lambda: _movem_loop(120), {"mis": (">=", 60), "long_insns": (">=", 600)}),
    # (a restart more often than a long flow takes to retire starves it: at
    # --xflush-every 17 this loop makes no progress; see FE68K.md S5)
    "movem_xflush": ("halt", lambda: _movem_loop(120), {"_args": "--xflush-every 23", "long_restarts": (">=", 100)}),
    "movem_pnr": ("halt", lambda: _pnr_loop(40), {"_args": "--xflush-every 29", "long_restarts": (">=", 50),
                                                  "pnr_probes": (">=", 1000)}),
    "movem_pnr_noflush": ("halt", lambda: _pnr_loop(10), {"pnr_probes": (">=", 400)}),
    "prologue": ("halt", t_prologue, {"ret_mis": 0}),
    "long_bitfield": ("halt", t_long_bitfield, {"long_insns": (">=", 100)}),
    "long_idx": ("halt", t_long_idx, {"long_insns": (">=", 25)}),
    # (S6: a zero divide is an exception now; mc_div_zero ended at it, "not in slice", through S5)
    "exc_trap": ("halt", t_exc_trap, {"exc_gfault": (">=", 40)}),
    "exc_chk": ("halt", t_exc_chk, {"exc_gfault": (">=", 100)}),
    "exc_zero_div": ("halt", t_exc_zero_div, {"assists": (">=", 3 * 9), "exc_gfault": (">=", 3 * 11)}),
    "exc_illegal": ("halt", t_exc_illegal, {"exc_decode": (">=", len(ILLEGAL_OPS) + 5 + 2)}),
    "exc_user": ("halt", t_exc_user),
    "exc_rte": ("halt", t_exc_rte),
    "exc_master": ("halt", t_exc_master),
    "addr_error": ("halt", t_addr_error),
    "addr_error_irq": ("halt", t_addr_error, {"_args": "--irq-every 29 --irq-level 0"}),
    "nmi_mask": ("halt", t_irq_mask, {"_args": "--irq-every 13 --irq-level 7"}),
    "nmi_master": ("halt", t_irq_master, {"_args": "--irq-every 17 --irq-level 7"}),
    "nmi_trace": ("halt", lambda: t_trace(False), {"_args": "--irq-every 19 --irq-level 7"}),
    "nmi_addr_error": ("halt", t_addr_error, {"_args": "--irq-every 31 --irq-level 7"}),
    "trace": ("halt", t_trace),
    "trace_irq": ("halt", lambda: t_trace(False), {"_args": "--irq-every 23 --irq-level 0"}),
    "irq_master": ("halt", t_irq_master, {"_args": "--irq-every 11 --irq-level 0"}),
    "exc_mispredict": ("halt", t_exc_mispredict, {"mc_restarts": (">=", 1), "mis": (">=", 20)}),
    "exc_xflush": ("halt", t_exc_mispredict, {"_args": "--xflush-every 31"}),
    "irq_mask": ("halt", t_irq_mask, {"_args": "--irq-every 20 --irq-level 3", "irqs_taken": (">=", 30)}),
    "irq_long": ("halt", t_irq_long, {"_args": "--irq-every 9 --irq-level 0", "irqs_taken": (">=", 90),
                                      "long_insns": (">=", 120), "irq_waits": (">=", 50)}),
    # _movem_loop (S5's restart-starvation probe) under interrupts every 5 instructions
    "irq_movem": ("halt", lambda: exc_env([move_to_sr(imm(0x2000, "w"))] + _movem_loop(120)),
                  {"_args": "--irq-every 5 --irq-level 0", "irqs_taken": (">=", 300), "long_insns": (">=", 600),
                   "irq_waits": (">=", 100)}),
    # the same with xflushes landing between a MOVEM's ICQ instructions: the
    # restart at its pc must run it whole before an interrupt is taken there
    "irq_movem_xflush": ("halt", lambda: exc_env([move_to_sr(imm(0x2000, "w"))] + _movem_loop(120)),
                         {"_args": "--irq-every 5 --irq-level 0 --xflush-every 23", "irqs_taken": (">=", 300),
                          "long_restarts": (">=", 50)}),
    "irq_xflush": ("halt", t_irq_long, {"_args": "--irq-every 23 --irq-level 0 --xflush-every 97",
                                        "irqs_taken": (">=", 20)}),
    # (F1: l1i_inv_lines, the RTL L1I's lines that CPUSH / CINV cleared; the L2's drops keep the
    #  L1I coherent anyway, so the count is what shows the invalidate reached the arrays)
    "smc": ("halt", t_smc, {"ic_invals": (">=", 18), "l1i_inv_lines": (">=", 18)}),
    "line_cross": ("halt", t_line_cross, {}),
    "pd_incomplete": ("halt", t_pd_incomplete, {}),
    "icache_thrash": ("halt", t_icache_thrash, {"l1i_evictions": (">=", 600)}),
    # W5: access faults (the counts are the front end's access-fault assists)
    "acc_fault": ("halt", t_acc_fault, {"acc_faults": (">=", 60), "acc_faults_mc": (">=", 15)}),
    "acc_fault8k": ("halt", lambda: t_acc_fault(True), {"acc_faults": (">=", 60), "acc_faults_mc": (">=", 15)}),
    # (xflushes landing on an assist's entry sequence: it must be entered
    # again, not the faulting instruction run twice)
    "acc_fault_xflush": ("halt", t_acc_fault, {"_args": "--xflush-every 13", "acc_faults": (">=", 60)}),
    "acc_double": ("not in slice", t_acc_double, {"acc_double": 1}),
    "acc_wrongpath": ("halt", t_acc_wrongpath, {"acc_faults": 0, "mis": (">=", 8)}),
    # B0: uncached accesses inside flows (serialized re-runs; the device's
    # reads and writes are compared with q800sim's at the end)
    "unc_ttr": ("halt", t_unc_ttr, {"reruns": (">=", 100), "dev_reads": (">=", 40)}),
    # (--crack 6, test-only: millicode words' guest loads and stores are two
    # uops (fe.sv mc_crack), so the routines' accesses to noncachable
    # memory -- the stack, MOVES, bitfields -- are flows: re-runs at a
    # millicode pc, serialized to the routine's end)
    "unc_ttr_mc": ("halt", t_unc_ttr, {"_args": "--crack 6", "reruns": (">=", 100), "reruns_mc": (">=", 20)}),
    "unc_page_mc": ("halt", t_unc_page, {"_args": "--crack 6", "reruns": (">=", 200), "reruns_mc": (">=", 20)}),
    "unc_irq_mc": ("halt", t_unc_irq, {"_args": "--crack 6 --irq-every 5 --irq-level 0", "reruns_mc": (">=", 20),
                                       "irqs_taken": (">=", 30)}),
    "unc_ttr_xflush": ("halt", t_unc_ttr, {"_args": "--xflush-every 13", "reruns": (">=", 100)}),
    "unc_irq": ("halt", t_unc_irq, {"_args": "--irq-every 5 --irq-level 0", "reruns": (">=", 100),
                                    "irqs_taken": (">=", 30)}),
    "unc_page": ("halt", t_unc_page, {"reruns": (">=", 200), "dev_reads": (">=", 80), "atc_bad": 0}),
    "unc_page8k": ("halt", lambda: t_unc_page(True), {"reruns": (">=", 200), "atc_bad": 0}),
    "unc_fault": ("halt", t_unc_fault, {"reruns": (">=", 20), "acc_faults": (">=", 15)}),
    "unc_fault_xflush": ("halt", t_unc_fault, {"_args": "--xflush-every 11", "acc_faults": (">=", 15)}),
    # (--irq-every 4: longer than h_brk's disarmed path, TST / BEQ / RTE; at 2
    # a request is always pending at the RTE, and once decode reaches the
    # CMPM only after that request -- the millicode switch latency's head
    # wait -- the interrupt is taken before every CMPM and the test never ends)
    "unc_irqfault": ("halt", t_unc_irqfault, {"_args": "--irq-every 4 --irq-level 0", "irqs_taken": (">=", 30),
                                              "acc_faults": (">=", 10)}),
    # B1 / B2: the Quadra 800 board (--q800)
    "q8_bootinfo": ("halt", t_q8_bootinfo, {"_q800": "bootinfo"}),
    "q8_via": ("halt", t_q8_via, {"_q800": "via", "q8_reads": (">=", 30), "q8_writes": (">=", 6)}),
    "q8_mis": ("halt", t_q8_mis, {"_q800": "mis", "mis_dev_split": (">=", 8), "mis_reruns": (">=", 8)}),
    "q8_mis_devfirst": ("halt", t_q8_mis_devfirst, {"_q800": "misdev", "unc_routines": (">=", 1),
                                                    "mis_reruns_mc": (">=", 1)}),
    "q8_unc_span": ("halt", t_q8_unc_span, {"_q800": "uncspan", "unc_routines": (">=", 2),
                                            "mis_reruns_mc": (">=", 2)}),
    "q8_mis_devfirst8k": ("halt", t_q8_mis_devfirst8k, {"_q800": "misdev8k", "mis_xpass": (">=", 2),
                                                         "mis_reruns": (">=", 1)}),
    "q8_buserr": ("halt", t_q8_buserr, {"_q800": "buserr", "q8_buserrs": (">=", 13), "acc_faults": (">=", 13)}),
    # (the checker must catch a device read the reference never replays)
    "q8_via_skip": ("desync", t_q8_via, {"_q800": "via", "_args": "--replay-skip 5"}),
    # B3: the console (_console: the --console-out text must match; _script:
    # a --console-script)
    "q8_fptrap": ("halt", t_q8_fptrap, {"_q800": "fptrap", "_console": "traps=%08X sum=" % (2 * len(FP_UNIMP) + 12)}),
    "q8_hello": ("halt", t_q8_hello, {"_q800": "hello", "_console": r"hello, q800\r\n"}),
    "q8_echo": ("halt", t_q8_echo, {"_q800": "echo", "_console": r"ready> abc\r\r\nok\r\n",
                                    "_script": "expect ready>\nsend abc\\r\n"}),
    # B4: the board's interrupts; _q800sim: the same ELF on q800sim, whose
    # console must give the same groups of "re"
    "q8_via_t1": ("halt", t_q8_via_t1, {"_q800": "t1", "_console": r"T1 ticks=0000", "irqs_taken": (">=", 25),
                                        "_q800sim": {"re": r"T1 ticks=(\w+)", "until": "DONE"}}),
    "q8_scc_rx": ("halt", t_q8_scc_rx, {"_q800": "rx", "_console": r"ready> xyz\r\r\ngot 00000004",
                                        "_script": "expect ready>\nsend xyz\\r\n", "irqs_taken": 4,
                                        "_q800sim": {"re": r"ready> (xyz\r)\r\ngot (\w+)", "until": "DONE"}}),
    # B5: STOP woken by the board's interrupts, against q800sim (the ticks
    # and T1's counter: the idle warps)
    "q8_stop": ("halt", t_q8_stop, {"_q800": "stop", "_console": r"T1 ticks=00000029 pv=00000001 t1c=",
                                    "irqs_taken": STOP_LOOPS + 1, "q8_stops": STOP_LOOPS + 1,
                                    "stop_wakes": STOP_LOOPS + 1,
                                    "_q800sim": {"re": r"T1 ticks=(\w+) pv=(\w+) t1c=(\w+) t2=(\w+)", "until": "DONE"}}),
    # B5 + B8: q800sim's checkpoint taken during the 21st STOP (its
    # instruction count after it: 33 + 7 * 20; an interrupt is no
    # instruction): the core starts stopped and the board warps first
    "q8_stop_restore": ("halt", t_q8_stop, {"_q800": "stoprs", "_restore": 173,
                                            "_console": r"T1 ticks=00000029 pv=00000001 t1c=",
                                            "irqs_taken": STOP_LOOPS + 1 - 20, "q8_stops": STOP_LOOPS + 1 - 20,
                                            "stop_wakes": STOP_LOOPS + 1 - 20, "stop_resets": 1,
                                            "_q800sim": {"re": r"T1 ticks=(\w+) pv=(\w+) t1c=(\w+) t2=(\w+)",
                                                         "until": "DONE"}}),
    "q8_reset": ("halt", t_q8_reset, {"_q800": "reset", "_console": r"pv=00000001", "rsto_n": 2, "rsto_short": 0,
                                      "_q800sim": {"re": r"pv=(\w+)", "until": "DONE"}}),
    # B5: the idle loop's STOP; RTS (Linux's arch_cpu_idle), against q800sim
    "q8_stop_call": ("halt", t_q8_stop_call, {"_q800": "stopc", "_console": r"T1 ticks=00000028 sp=00008000",
                                              "irqs_taken": STOP_LOOPS, "stop_wakes": STOP_LOOPS,
                                              "_q800sim": {"re": r"T1 ticks=(\w+) sp=(\w+)", "until": "DONE"}}),
    # B5: the same with each idle warp's level 30 cycles late (--stop-delay):
    # the core waits in STOPPED with no level above its mask before the wake
    "q8_stop_slow": ("halt", t_q8_stop, {"_q800": "stops", "_args": "--stop-delay 30",
                                         "_console": r"T1 ticks=00000029 pv=00000001 t1c=",
                                         "irqs_taken": STOP_LOOPS + 1, "q8_stops": STOP_LOOPS + 1,
                                         "stop_wakes": STOP_LOOPS + 1,
                                         "_q800sim": {"re": r"T1 ticks=(\w+) pv=(\w+) t1c=(\w+) t2=(\w+)", "until": "DONE"}}),
    "q8_stop_call_slow": ("halt", t_q8_stop_call, {"_q800": "stopcs", "_args": "--stop-delay 30",
                                                   "_console": r"T1 ticks=00000028 sp=00008000",
                                                   "irqs_taken": STOP_LOOPS, "stop_wakes": STOP_LOOPS,
                                                   "_q800sim": {"re": r"T1 ticks=(\w+) sp=(\w+)", "until": "DONE"}}),
    # the ROM as cacheable, read-only memory (--q800-rom), as Mac OS needs it
    "q8_rom": ("halt", t_q8_rom, {"_q800": "rom", "_rom": rom_image(),
                                  "_console": r"sum=%08X alias=%08X cross=%08X ticks>=0000000[3-9]\r" % (rom_expect()[0], rom_expect()[0], rom_expect()[1]),
                                  "irqs_taken": (">=", 3)}),
    "q8_rom_store": ("not in slice", t_q8_rom_store, {"_q800": "romst", "_rom": rom_image()}),
    # instruction fetch from cache-inhibited memory: uncached, used once; a prefetch into empty space
    "q8_nc_smc": ("halt", t_q8_nc_smc, {"_q800": "ncsmc", "_console": r"a=00000001 b=00000005 c=00000009\r"}),
    "q8_nc_prefetch": ("halt", t_q8_nc_prefetch, {"_q800": "ncpf", "_console": r"nc=00000015\r"}),
    # a 68040 caches a store to copyback ROM until the line goes (q800sim drops it at once: no _q800sim run)
    "q8_rom_cb": ("halt", t_q8_rom_cb, {"_q800": "romcb", "_rom": rom_image(),
                                        "_console": r"cached=12345678 pushed=%08X cached=0BAD0BAD invalidated=%08X\r" % (
                                            rom_word(8), rom_word(16))}),
    # B6: SCSI READ(10) / WRITE(10) through the ESP's pseudo-DMA window
    "q8_scsi": ("halt", t_q8_scsi, {"_q800": "scsi", "_disk": scsi_disk(),
                                    "_console": r"tur st=00000200 rd3=%08X st=00000000 wr5 st=00000000 rd5=%08X st=00000000\r" % (
                                        scsi_sum(scsi_disk()[3 * 512:4 * 512]), scsi_sum(scsi_wpat())),
                                    "_q800sim": {"re": r"tur st=(\w+) rd3=(\w+) st=(\w+) wr5 st=(\w+) rd5=(\w+) st=(\w+)",
                                                 "until": "DONE"}}),
    "q8_scsi_odd": ("halt", t_q8_scsi_odd, {"_q800": "scsiodd", "_disk": scsi_disk(),
                                            "_console": r"odd rd3=%08X st=00000000\r" % scsi_sum(scsi_disk()[3 * 512:4 * 512]),
                                            "mis_reruns": 0, "mis_xpass": (">=", 32),
                                            "_q800sim": {"re": r"odd rd3=(\w+) st=(\w+)", "until": "DONE"}}),
    "q8_scsi_odd1": ("halt", t_q8_scsi_odd1, {"_q800": "scsiodd1", "_disk": scsi_disk(),
                                              "_console": r"odd1 rd3=%08X st=00000000\r" % scsi_sum(scsi_disk()[3 * 512:4 * 512]),
                                              "_q800sim": {"re": r"odd1 rd3=(\w+) st=(\w+)", "until": "DONE"}}),
    # B7: the SONIC's DMA in loopback, against q800sim; with a snoop of the
    # RTL's caches skipped (--dma-skip 1: the first received line, cached
    # beforehand), the checker must catch the stale copy
    "q8_sonic": ("halt", t_q8_sonic, {"_q800": "sonic",
                                      "_console": r"rx st=0000\w+ n=00000040 use=00000000 tx st=0000\w+ sum=%08X\r" % sonic_sum(sonic_rx()),
                                      "_q800sim": {"re": r"rx st=(\w+) n=(\w+) use=(\w+) tx st=(\w+) sum=(\w+)",
                                                   "until": "DONE"}}),
    "q8_sonic_big": ("halt", lambda bi=0: t_q8_sonic(bi, n=1514), {"_q800": "sonicbig",
                     "_console": r"rx st=0000\w+ n=000005EE use=00000000 tx st=0000\w+ sum=%08X\r" % sonic_sum(sonic_rx(1514)),
                     "_q800sim": {"re": r"rx st=(\w+) n=(\w+) use=(\w+) tx st=(\w+) sum=(\w+)", "until": "DONE"}}),
    # (--dma-slow: the snoops run late, so the ISR poll's read waits for them)
    "q8_sonic_slow": ("halt", lambda bi=0: t_q8_sonic(bi, n=1514), {"_q800": "sonicslow", "_args": "--dma-slow 40",
                      "_console": r"rx st=0000\w+ n=000005EE use=00000000 tx st=0000\w+ sum=%08X\r" % sonic_sum(sonic_rx(1514))}),
    "q8_sonic_skip": ("desync", lambda bi=0: t_q8_sonic(bi, warm=True), {"_q800": "sonicskip", "_args": "--dma-skip 1"}),
    "q8_via_race": ("halt", t_q8_via_race, {"_q800": "race", "_console": r"T1 entries=", "irqs_taken": (">=", 10)}),
    # B8: started from q800sim's checkpoint of the same ELF (_restore: its
    # instruction count) and compared with q800sim's run without one
    "q8_restore": ("halt", t_q8_restore, {"_q800": "restore", "_restore": RS_CKPT,
                                          "_console": r"T1 ticks=\w+ X=00000001\r", "irqs_taken": (">=", 40),
                                          "_q800sim": {"re": r"T1 ticks=(\w+) X=(\w+)", "until": "DONE"}}),
    "q8_fp_restore": ("halt", t_q8_fp_restore, {"_q800": "fprestore", "_restore": RS_CKPT, "_console": r"DONE",
                                                  "_q800sim": {"re": r"((?: \w+)+)\r\nDONE", "until": "DONE"}}),
    "fe_cut": ("halt", t_fe_cut, {"det_cut": (">=", 8)}),
    "fe_cut_inc": ("halt", t_fe_cut_inc, {}),
    "fe_cut_smc": ("halt", t_fe_cut_smc, {}),
    "fe_odd": ("halt", t_fe_odd, {"det_odd": (">=", 8)}),
    "unc_wrongpath": ("halt", t_unc_wrongpath, {"reruns": 0, "dev_reads": 1, "dev_writes": 0, "mis": (">=", 8)}),
}


def data():
    return {BUF: [(0x9e3779b9 * (i + 1)) & 0xffffffff for i in range(0x2000)],
            PTR: [BUF + 0x40 * i for i in range(0x100)],
            LOW: [(0x7f4a7c15 * (i + 3)) & 0xffffffff for i in range(0x100)],
            ACC_PA: [(0x6b43a9b5 * (i + 7)) & 0xffffffff for i in range(0x4000)]}

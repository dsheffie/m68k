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
    # TAS is a locked sequence (out); MOVE #imm,CCR (S4) and MOVEM (S5) are in
    return c + [moveq(1, 0), [0x44fc, 0x0004], [0x48e7, 0xc000], [0x4ad0], moveq(2, 1)]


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
    hs = dict(HANDLERS, **(handlers or {}))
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


def t_icache_thrash():
    """a loop over more code than the L1I holds (6 KB of straight-line code
    and branches, 4 KB 4-way): every line misses again on each pass"""
    c = setup_regs() + [move("w", imm(4, "w"), Dn(6)), Label("th_top")]
    for k in range(384):
        c += [add("l", Dn(k % 5), (k + 1) % 5), eor("l", (k + 3) % 5, Dn((k + 4) % 5)),
              bra_l("th_%d" % k), [0x4afc] * 3, Label("th_%d" % k)]
    c += [dbcc("f", 6, "th_top")]
    return c


TESTS = {
    "nop_moveq": ("halt", t_nop_moveq),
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
    "jsr_an": ("halt", t_jsr_an),
    "jmp_pc": ("halt", t_jmp_pc),
    "rts_corrupt": ("halt", t_rts_corrupt),
    "recursion": ("halt", t_recursion, {"ret_mis": 36}),
    "ras_repair": ("halt", t_ras_repair, {"ret_mis": 0}),
    "pcrel_data": ("halt", t_pcrel_data),
    "patterns": ("halt", t_patterns),
    "idx_brief": ("halt", t_idx_brief),
    "idx_pc": ("halt", t_idx_pc),
    "idx_full": ("halt", t_idx_full),
    "jtab": ("halt", t_jtab),
    "long_flows": ("halt", t_long_flows),
    "dbcc_all": ("halt", t_dbcc_all),
    "bitfield_mem": ("halt", t_bitfield_mem),
    "mc_ccr_sr": ("halt", t_mc_ccr_sr, {"mc_insns": (">=", 80)}),
    "mc_movec": ("halt", t_mc_movec),
    "mc_divl": ("halt", t_mc_divl),
    "mc_bitfield": ("halt", t_mc_bitfield),
    "mc_misc": ("halt", t_mc_misc),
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
    "exc_zero_div": ("halt", t_exc_zero_div, {"assists": (">=", 3 * 9), "exc_gfault": (">=", 3 * 11)}),
    "exc_illegal": ("halt", t_exc_illegal, {"exc_decode": (">=", len(ILLEGAL_OPS) + 5 + 2)}),
    "exc_user": ("halt", t_exc_user),
    "exc_rte": ("halt", t_exc_rte),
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
    "smc": ("halt", t_smc, {"pd_mismatch": 0, "ic_invals": (">=", 18)}),
    "line_cross": ("halt", t_line_cross, {"pd_mismatch": 0, "pd_dec_inc": (">=", 100)}),
    "pd_incomplete": ("halt", t_pd_incomplete, {"pd_mismatch": 0, "pd_dec_inc": (">=", 200)}),
    "icache_thrash": ("halt", t_icache_thrash, {"l1i_evictions": (">=", 600)}),
}


def data():
    return {BUF: [(0x9e3779b9 * (i + 1)) & 0xffffffff for i in range(0x2000)],
            PTR: [BUF + 0x40 * i for i in range(0x100)],
            LOW: [(0x7f4a7c15 * (i + 3)) & 0xffffffff for i in range(0x100)]}

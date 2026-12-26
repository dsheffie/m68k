"""A small 68k encoder for the directed --m68k tests (no m68k assembler is
installed): the instructions of the front end's first slices, by opword
formula (M68000 Family Programmer's Reference Manual), with labels for the
control flow (resolve()).  An effective address
is (mode, reg, extension words); an instruction is a list of 16-bit words."""

SIZES = {"b": 0, "w": 1, "l": 2}
MOVE_SIZES = {"b": 1, "w": 3, "l": 2}


def Dn(n): return (0, n, [])
def An(n): return (1, n, [])
def ind(n): return (2, n, [])
def post(n): return (3, n, [])
def pre(n): return (4, n, [])
def d16(d, n): return (5, n, [d & 0xffff])
def absw(a): return (7, 0, [a & 0xffff])
def absl(a): return (7, 1, [(a >> 16) & 0xffff, a & 0xffff])
def pcd(d): return (7, 2, [d & 0xffff])   # d16(PC): relative to the extension word


# ---- indexed modes (slice S3) ----
# xn: "d0".."d7" / "a0".."a7" (or 0-15); xl: Xn.L (else .W); scale 1 2 4 8


def _xn(xn):
    if isinstance(xn, str):
        return (8 if xn[0] == "a" else 0) + int(xn[1])
    return xn


def _brief(xn, xl, scale, d8):
    assert -128 <= d8 <= 127
    return (_xn(xn) << 12) | (0x800 if xl else 0) | ({1: 0, 2: 1, 4: 2, 8: 3}[scale] << 9) | (d8 & 0xff)


def idx(d8, an, xn, xl=False, scale=1):
    """(d8,An,Xn.size*scale): brief format"""
    return (6, an, [_brief(xn, xl, scale, d8)])


def pcidx(d8, xn, xl=False, scale=1):
    """(d8,PC,Xn.size*scale): d8 relative to the extension word"""
    return (7, 3, [_brief(xn, xl, scale, d8)])


def _full(xn, xl, scale, bs, bd, mode, od, bdsz=None, odsz=None):
    """a full-format extension word and its bd / od words.  xn None: index
    suppressed; bs: base suppressed; mode "none" / "pre" / "post"; bd / od
    sizes 0 (null), 16, 32 (default: the smallest that holds it)"""
    def sz(v, s):
        if s is None:
            s = 0 if v == 0 else (16 if -32768 <= v <= 32767 else 32)
        return s
    bdsz, odsz = sz(bd, bdsz), sz(od, odsz)
    code = {0: 1, 16: 2, 32: 3}
    iis = 0 if mode == "none" else (code[odsz] + (4 if mode == "post" else 0))
    w = 0x100 | (0x80 if bs else 0) | (0x40 if xn is None else 0) | (code[bdsz] << 4) | iis
    if xn is not None:
        w |= _brief(xn, xl, scale, 0) & 0xfe00
    out = [w]
    if bdsz == 16:
        out.append(bd & 0xffff)
    if bdsz == 32:
        out += [(bd >> 16) & 0xffff, bd & 0xffff]
    if mode != "none":
        if odsz == 16:
            out.append(od & 0xffff)
        if odsz == 32:
            out += [(od >> 16) & 0xffff, od & 0xffff]
    return out


def fidx(an, xn, bd=0, mode="none", od=0, xl=False, scale=1, bs=False, bdsz=None, odsz=None):
    """the 68020 full format on An: (bd,An,Xn), ([bd,An,Xn],od), ([bd,An],Xn,od)"""
    return (6, an, _full(xn, xl, scale, bs, bd, mode, od, bdsz, odsz))


def fpcidx(xn, bd=0, mode="none", od=0, xl=False, scale=1, bs=False, bdsz=None, odsz=None):
    """the full format on PC (bd relative to the extension word)"""
    return (7, 3, _full(xn, xl, scale, bs, bd, mode, od, bdsz, odsz))


def imm(v, size):
    if size == "l":
        return (7, 4, [(v >> 16) & 0xffff, v & 0xffff])
    return (7, 4, [v & (0xff if size == "b" else 0xffff)])


def ea6(e): return (e[0] << 3) | e[1]


def move(size, src, dst):
    return [(MOVE_SIZES[size] << 12) | (dst[1] << 9) | (dst[0] << 6) | ea6(src)] + src[2] + dst[2]


def movea(size, src, an): return move(size, src, An(an))
def moveq(v, dn): return [0x7000 | (dn << 9) | (v & 0xff)]


def _alu(base, size, src, dn):     # <ea>,Dn -> Dn
    return [base | (dn << 9) | (SIZES[size] << 6) | ea6(src)] + src[2]


def _alu_m(base, size, dn, dst):   # Dn,<ea> -> <ea>
    return [base | (dn << 9) | ((4 + SIZES[size]) << 6) | ea6(dst)] + dst[2]


def add(size, src, dn): return _alu(0xd000, size, src, dn)
def sub(size, src, dn): return _alu(0x9000, size, src, dn)
def and_(size, src, dn): return _alu(0xc000, size, src, dn)
def or_(size, src, dn): return _alu(0x8000, size, src, dn)
def cmp(size, src, dn): return _alu(0xb000, size, src, dn)
def add_m(size, dn, dst): return _alu_m(0xd000, size, dn, dst)
def sub_m(size, dn, dst): return _alu_m(0x9000, size, dn, dst)
def and_m(size, dn, dst): return _alu_m(0xc000, size, dn, dst)
def or_m(size, dn, dst): return _alu_m(0x8000, size, dn, dst)
def eor(size, dn, dst): return _alu_m(0xb000, size, dn, dst)


def _a(base, size, src, an):
    return [base | (an << 9) | ((3 if size == "w" else 7) << 6) | ea6(src)] + src[2]


def adda(size, src, an): return _a(0xd000, size, src, an)
def suba(size, src, an): return _a(0x9000, size, src, an)
def cmpa(size, src, an): return _a(0xb000, size, src, an)


def _imm_op(base, size, v, dst):
    return [base | (SIZES[size] << 6) | ea6(dst)] + imm(v, size)[2] + dst[2]


def ori(size, v, dst): return _imm_op(0x0000, size, v, dst)
def andi(size, v, dst): return _imm_op(0x0200, size, v, dst)
def subi(size, v, dst): return _imm_op(0x0400, size, v, dst)
def addi(size, v, dst): return _imm_op(0x0600, size, v, dst)
def eori(size, v, dst): return _imm_op(0x0a00, size, v, dst)
def cmpi(size, v, dst): return _imm_op(0x0c00, size, v, dst)


def addq(size, k, dst): return [0x5000 | ((k & 7) << 9) | (SIZES[size] << 6) | ea6(dst)] + dst[2]
def subq(size, k, dst): return [0x5100 | ((k & 7) << 9) | (SIZES[size] << 6) | ea6(dst)] + dst[2]


SHIFTS = {"as": 0, "ls": 1, "rox": 2, "ro": 3}


def shift_i(kind, left, size, count, dn):
    return [0xe000 | ((count & 7) << 9) | (int(left) << 8) | (SIZES[size] << 6) | (SHIFTS[kind] << 3) | dn]


def shift_r(kind, left, size, cnt_dn, dn):
    return [0xe000 | (cnt_dn << 9) | (int(left) << 8) | (SIZES[size] << 6) | 0x20 | (SHIFTS[kind] << 3) | dn]


def shift_m(kind, left, dst):   # memory, by one (word)
    return [0xe0c0 | (SHIFTS[kind] << 9) | (int(left) << 8) | ea6(dst)] + dst[2]


def _unary(base, size, dst): return [base | (SIZES[size] << 6) | ea6(dst)] + dst[2]
def clr(size, dst): return _unary(0x4200, size, dst)
def neg(size, dst): return _unary(0x4400, size, dst)
def negx(size, dst): return _unary(0x4000, size, dst)
def not_(size, dst): return _unary(0x4600, size, dst)
def tst(size, dst): return _unary(0x4a00, size, dst)
def ext_w(dn): return [0x4880 | dn]
def ext_l(dn): return [0x48c0 | dn]
def extb_l(dn): return [0x49c0 | dn]
def swap(dn): return [0x4840 | dn]
def lea(src, an): return [0x41c0 | (an << 9) | ea6(src)] + src[2]
def exg_dd(x, y): return [0xc140 | (x << 9) | y]
def exg_aa(x, y): return [0xc148 | (x << 9) | y]
def exg_da(x, y): return [0xc188 | (x << 9) | y]
def mulu(src, dn): return [0xc0c0 | (dn << 9) | ea6(src)] + src[2]
def muls(src, dn): return [0xc1c0 | (dn << 9) | ea6(src)] + src[2]
def divu(src, dn): return [0x80c0 | (dn << 9) | ea6(src)] + src[2]
def divs(src, dn): return [0x81c0 | (dn << 9) | ea6(src)] + src[2]


BITOPS = {"btst": 0, "bchg": 1, "bclr": 2, "bset": 3}


def bit_d(op, dn, dst): return [0x0100 | (dn << 9) | (BITOPS[op] << 6) | ea6(dst)] + dst[2]
def bit_i(op, bit, dst): return [0x0800 | (BITOPS[op] << 6) | ea6(dst), bit & 0xff] + dst[2]
def addx(size, ry, rx): return [0xd100 | (rx << 9) | (SIZES[size] << 6) | ry]
def subx(size, ry, rx): return [0x9100 | (rx << 9) | (SIZES[size] << 6) | ry]
def addx_m(size, ay, ax): return [0xd108 | (ax << 9) | (SIZES[size] << 6) | ay]
def subx_m(size, ay, ax): return [0x9108 | (ax << 9) | (SIZES[size] << 6) | ay]
def abcd(ry, rx): return [0xc100 | (rx << 9) | ry]          # ABCD Dy,Dx
def abcd_m(ay, ax): return [0xc108 | (ax << 9) | ay]        # ABCD -(Ay),-(Ax)
def sbcd(ry, rx): return [0x8100 | (rx << 9) | ry]          # SBCD Dy,Dx
def sbcd_m(ay, ax): return [0x8108 | (ax << 9) | ay]        # SBCD -(Ay),-(Ax)
def nbcd(dst): return [0x4800 | ea6(dst)] + dst[2]          # NBCD <ea>
def movep(size, dn, d, ay, to_mem):                          # MOVEP d(Ay),Dn / Dn,d(Ay)
    return [0x0108 | (dn << 9) | (0x80 if to_mem else 0) | (0x40 if size == "l" else 0) | ay, d & 0xffff]
def chk(size, src, dn): return [0x4100 | (dn << 9) | (0x80 if size == "w" else 0) | ea6(src)] + src[2]
def chk2(size, src, rn, trap):                               # CHK2 / CMP2 <ea>,Rn; rn 0-7 Dn, 8-15 An
    return [0x00c0 | ({"b": 0, "w": 1, "l": 2}[size] << 9) | ea6(src), (rn << 12) | (0x800 if trap else 0)] + src[2]
def pack(ry, rx, adj, mem=False): return [0x8140 | (rx << 9) | (8 if mem else 0) | ry, adj & 0xffff]   # -(Ay),-(Ax)
def unpk(ry, rx, adj, mem=False): return [0x8180 | (rx << 9) | (8 if mem else 0) | ry, adj & 0xffff]
def cmpm(size, ay, ax): return [0xb108 | (ax << 9) | (SIZES[size] << 6) | ay]
def bf(op, ea, offset, width, dn=0):
    """bftst / bfextu / bfchg / bfexts / bfclr / bfffo / bfset / bfins <ea>{#offset:#width}
    (Dn: bfext*/bfffo's destination, bfins's source)"""
    k = ["bftst", "bfextu", "bfchg", "bfexts", "bfclr", "bfffo", "bfset", "bfins"].index(op)
    return [0xe8c0 | (k << 8) | ea6(ea), (dn << 12) | ((offset & 31) << 6) | (width & 31)] + ea[2]


CONDS = ["t", "f", "hi", "ls", "cc", "cs", "ne", "eq", "vc", "vs", "pl", "mi", "ge", "lt", "gt", "le"]


def scc(cond, dst): return [0x50c0 | (CONDS.index(cond) << 8) | ea6(dst)] + dst[2]
def nop(): return [0x4e71]
def bra(d8): return [0x6000 | (d8 & 0xff)]
def halt(): return [0x4848]   # BKPT #0: the end opword (fe68k_scope.hh)


# ---- control flow (slice S2): labels and pc-relative operands ----
#
# A program is a list of items: an instruction (a list of 16-bit words), a
# Label, or an Insn (a fixed size in bytes and a function of its own address
# and the labels giving its words).  image() lays it out in two passes.

class Label:
    def __init__(self, name):
        self.name = name


class Insn:
    def __init__(self, size, fn):
        self.size = size
        self.fn = fn


class Align:
    """padding (NOP words) to a multiple of n bytes: only where it is not run
    (after an unconditional branch), e.g. before a pool of longwords"""
    def __init__(self, n=4):
        self.n = n


def _d8(disp):
    assert -128 <= disp <= 127 and disp not in (0, -1), "bcc.b displacement %d" % disp
    return disp & 0xff


def bcc(cond, label, size="b"):
    """Bcc / BRA (cond "t") / BSR (cond "bsr") to a label: .b or .w"""
    cc = 1 if cond == "bsr" else CONDS.index(cond)
    if size == "b":
        return Insn(2, lambda pc, L: [0x6000 | (cc << 8) | _d8(L[label] - (pc + 2))])
    return Insn(4, lambda pc, L: [0x6000 | (cc << 8), (L[label] - (pc + 2)) & 0xffff])


def bra_l(label, size="b"): return bcc("t", label, size)
def bsr(label, size="b"): return bcc("bsr", label, size)


def dbcc(cond, dn, label):
    return Insn(4, lambda pc, L: [0x50c8 | (CONDS.index(cond) << 8) | dn, (L[label] - (pc + 2)) & 0xffff])


def rts(): return [0x4e75]
def jsr(ea): return [0x4e80 | ea6(ea)] + ea[2]
def jmp(ea): return [0x4ec0 | ea6(ea)] + ea[2]
def pea(ea): return [0x4840 | ea6(ea)] + ea[2]


def _pcrel(word0, label, extra=0):
    """an instruction whose only extension word is a d16(PC) to label (+ extra)"""
    return Insn(4, lambda pc, L: [word0, (L[label] + extra - (pc + 2)) & 0xffff])


def _pcidx_label(word0, label, xn, xl=False, scale=1, extra=0):
    """an instruction whose only extension word is a brief (d8,PC,Xn) to label"""
    return Insn(4, lambda pc, L: [word0, _brief(xn, xl, scale, L[label] + extra - (pc + 2))])


def jmp_pcidx(label, xn, xl=False, scale=1): return _pcidx_label(0x4efb, label, xn, xl, scale)
def jsr_pcidx(label, xn, xl=False, scale=1): return _pcidx_label(0x4ebb, label, xn, xl, scale)
def lea_pcidx(label, an, xn, xl=False, scale=1, extra=0): return _pcidx_label(0x41fb | (an << 9), label, xn, xl, scale, extra)


def move_pcidx(size, label, dn, xn, xl=False, scale=1, extra=0):
    """move.<size> label(PC,Xn), Dn"""
    return _pcidx_label((MOVE_SIZES[size] << 12) | (dn << 9) | 0x3b, label, xn, xl, scale, extra)


def jsr_pc(label): return _pcrel(0x4eba, label)
def jmp_pc(label): return _pcrel(0x4efa, label)
def lea_pc(label, an, extra=0): return _pcrel(0x41fa | (an << 9), label, extra)
def pea_pc(label): return _pcrel(0x487a, label)


def move_pc(size, label, dn, extra=0):
    """move.<size> label(PC), Dn"""
    return _pcrel((MOVE_SIZES[size] << 12) | (dn << 9) | 0x3a, label, extra)


def alu_pc(base, size, label, dn, extra=0):
    """add / sub / and / or / cmp.<size> label(PC), Dn (base as _alu's)"""
    return _pcrel(base | (dn << 9) | (SIZES[size] << 6) | 0x3a, label, extra)


def abs_label(word0, label):
    """an instruction whose only extension is an abs.L of label"""
    return Insn(6, lambda pc, L: [word0, (L[label] >> 16) & 0xffff, L[label] & 0xffff])


def jsr_abs(label): return abs_label(0x4eb9, label)
def jmp_abs(label): return abs_label(0x4ef9, label)
def movea_label(label, an): return abs_label(0x207c | (an << 9), label)   # movea.l #label, An


def resolve(code, entry):
    """the instruction words of a program with labels, laid out at entry"""
    L = {}
    pc = entry
    for it in code:
        if isinstance(it, Label):
            L[it.name] = pc
        elif isinstance(it, Align):
            pc = (pc + it.n - 1) & ~(it.n - 1)
        elif isinstance(it, Insn):
            pc += it.size
        else:
            pc += 2 * len(it)
    out = []
    pc = entry
    for it in code:
        if isinstance(it, Label):
            continue
        if isinstance(it, Align):
            pad = ((pc + it.n - 1) & ~(it.n - 1)) - pc
            if pad:
                out.append([0x4e71] * (pad // 2))
                pc += pad
            continue
        if isinstance(it, Insn):
            w = it.fn(pc, L)
            assert 2 * len(w) == it.size
            pc += it.size
        else:
            w = it
            pc += 2 * len(w)
        out.append(w)
    return out


def image(code, entry=0x10000, data=None):
    """the ooo_core image text: code (a list of instructions) at entry, then
    the end opword; data: {address: [32-bit words]}"""
    words = [w for insn in resolve(code, entry) for w in insn] + halt() + halt()
    if len(words) % 2:
        words += halt()
    out = []
    for addr, ws in sorted((data or {}).items()):
        out.append("@%x" % addr)
        out.append(" ".join("%08x" % (w & 0xffffffff) for w in ws))
    out.append("@%x" % entry)
    out.append(" ".join("%04x%04x" % (words[i], words[i + 1]) for i in range(0, len(words), 2)))
    out.append("entry %x" % entry)
    return "\n".join(out) + "\n"


def elf(code, entry=0x10000):
    """B1: code (and the end opword) as a big-endian 68k ELF32 executable,
    one PT_LOAD segment at entry (p_paddr = p_vaddr = entry), for ooo_core
    --q800 --kernel (q800sim's load_linux, which puts the bootinfo records at
    the segment's end, rounded up to even: elf_end(code, entry))"""
    import struct
    words = [w for insn in resolve(code, entry) for w in insn] + halt() + halt()
    if len(words) % 2:
        words += halt()
    body = b"".join(struct.pack(">H", w & 0xffff) for w in words)
    ehsize, phsize = 52, 32
    off = ehsize + phsize
    eh = struct.pack(">4sBBBB8sHHIIIIIHHHHHH", b"\x7fELF", 1, 2, 1, 0, b"\0" * 8, 2, 4, 1, entry, ehsize, 0, 0,
                     ehsize, phsize, 1, 40, 0, 0)
    ph = struct.pack(">IIIIIIII", 1, off, entry, entry, len(body), len(body), 7, 2)
    return eh + ph + body


def elf_end(code, entry=0x10000):
    """where load_linux puts the first bootinfo record for elf(code, entry)"""
    n = sum(len(insn) for insn in resolve(code, entry)) + 2
    return entry + 2 * (n + (n % 2))


# ---- MOVEM (slice S5) ----

def reglist(s):
    """"d2-d7/a2-a6" (or a list of names) -> register numbers 0-15"""
    if not isinstance(s, str):
        return [_xn(r) for r in s]
    out = []
    for part in filter(None, s.split("/")):
        if "-" in part:
            a, b = part.split("-")
            out += list(range(_xn(a), _xn(b) + 1))
        else:
            out.append(_xn(part))
    return out


def movem_mask(regs, predec):
    """the mask word: bit i = D0..A7, or for -(An) A7..D0"""
    m = 0
    for r in reglist(regs):
        m |= 1 << ((15 - r) if predec else r)
    return m


def movem(size, ea, regs, to_regs):
    """MOVEM.<size> regs,<ea> (to_regs False) or <ea>,regs; the mask word
    comes before the EA's extension words"""
    return [0x4880 | (0x400 if to_regs else 0) | (0x40 if size == "l" else 0) | ea6(ea),
            movem_mask(regs, ea[0] == 4)] + ea[2]


def movem_st(size, regs, ea): return movem(size, ea, regs, False)
def movem_ld(size, ea, regs): return movem(size, ea, regs, True)


def movem_pc(size, label, regs, extra=0):
    """MOVEM.<size> label(PC),regs: d16 relative to the EA word (after the mask)"""
    w0 = 0x4c80 | (0x40 if size == "l" else 0) | 0x3a
    return Insn(6, lambda pc, L: [w0, movem_mask(regs, False), (L[label] + extra - (pc + 4)) & 0xffff])


def movem_pcidx(size, label, regs, xn, xl=False, scale=1, extra=0):
    """MOVEM.<size> label(PC,Xn),regs: brief, d8 relative to the EA word"""
    w0 = 0x4c80 | (0x40 if size == "l" else 0) | 0x3b
    return Insn(6, lambda pc, L: [w0, movem_mask(regs, False), _brief(xn, xl, scale, L[label] + extra - (pc + 4))])


def movem_fpcidx(size, label, regs, xn, extra=0, xl=False, scale=1):
    """MOVEM.<size> (bd.L,PC,Xn),regs: full format, bd to label (+ extra) from the EA word"""
    w0 = 0x4c80 | (0x40 if size == "l" else 0) | 0x3b
    def fn(pc, L):
        return [w0, movem_mask(regs, False)] + _full(xn, xl, scale, False, L[label] + extra - (pc + 4), "none", 0, 32)
    return Insn(10, fn)


# ---- the FPU (FP1): coprocessor 1, opword F200 + the extension word ----
# formats (the 68881's): L S X P W D B
FP_FMT = {"l": 0, "s": 1, "x": 2, "p": 3, "w": 4, "d": 5, "b": 6}


def fpimm(fmt, v):
    """an FP immediate operand: v is an int (L W B), the bits (S: 32, D: 64),
    or (se, m) for X"""
    if fmt == "x":
        se, m = v
        return (7, 4, [se & 0xffff, 0, (m >> 48) & 0xffff, (m >> 32) & 0xffff, (m >> 16) & 0xffff, m & 0xffff])
    if fmt == "d":
        return (7, 4, [(v >> 48) & 0xffff, (v >> 32) & 0xffff, (v >> 16) & 0xffff, v & 0xffff])
    if fmt in ("l", "s"):
        return (7, 4, [(v >> 16) & 0xffff, v & 0xffff])
    return (7, 4, [v & (0xff if fmt == "b" else 0xffff)])


def fop_r(opm, fpm, fpn):
    """FPm,FPn (opclass 000): opmode opm (0x22 FADD, ...)"""
    return [0xf200, (fpm << 10) | (fpn << 7) | (opm & 0x7f)]


def fop_ea(opm, fmt, ea, fpn):
    """<ea>.fmt,FPn (opclass 010)"""
    return [0xf200 | ea6(ea), 0x4000 | (FP_FMT[fmt] << 10) | (fpn << 7) | (opm & 0x7f)] + ea[2]


def fmove_out(fmt, fpn, ea, k=0):
    """FMOVE FPn,<ea>.fmt (opclass 011; fmt 7: packed, the k-factor in Dn)"""
    return [0xf200 | ea6(ea), 0x6000 | (FP_FMT.get(fmt, fmt) << 10) | (fpn << 7) | (k & 0x7f)] + ea[2]


def fmovecr(off, fpn): return [0xf200, 0x5c00 | (fpn << 7) | (off & 0x7f)]


def fmovem_ctl(regs, to_mem, ea):
    """FMOVE(M) of control registers: regs a subset of "cr" "sr" "iar"
    (FPCR 4, FPSR 2, FPIAR 1)"""
    lst = sum({"cr": 4, "sr": 2, "iar": 1}[r] for r in regs)
    return [0xf200 | ea6(ea), 0x8000 | (0x2000 if to_mem else 0) | (lst << 10)] + ea[2]


def fmovem_x(lst, to_mem, ea, dyn=None):
    """FMOVEM.X: lst the 8-bit list (bit 7 FP0 for control / (An)+ modes,
    bit 7 FP7 for -(An)), or the list in Dn dyn"""
    pre = ea[0] == 4
    lmode = (0 if pre else 2) | (1 if dyn is not None else 0)
    low = (dyn << 4) if dyn is not None else (lst & 0xff)
    return [0xf200 | ea6(ea), 0xc000 | (0x2000 if to_mem else 0) | (lmode << 11) | low] + ea[2]


def fbcc(cond, disp, size="w"):
    """FBcc to pc + 2 + disp (FNOP is fbcc(0, 0))"""
    if size == "l":
        return [0xf2c0 | cond, (disp >> 16) & 0xffff, disp & 0xffff]
    return [0xf280 | cond, disp & 0xffff]


def fscc(cond, ea): return [0xf240 | ea6(ea), cond & 0x3f] + ea[2]
def fdbcc(cond, dn, disp): return [0xf248 | dn, cond & 0x3f, disp & 0xffff]   # to pc + 4 + disp


def ftrapcc(cond, size=None):
    if size == "w":
        return [0xf27a, cond & 0x3f, 0x1234]
    if size == "l":
        return [0xf27b, cond & 0x3f, 0x1234, 0x5678]
    return [0xf27c, cond & 0x3f]


def fsave(ea): return [0xf300 | ea6(ea)] + ea[2]
def frestore(ea): return [0xf340 | ea6(ea)] + ea[2]

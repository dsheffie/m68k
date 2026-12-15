#!/usr/bin/env python3
"""gen_xpla68k.py: T3 (docs/FE68K.md "T") -- XSEL variants as PLA records: the
field rows of a second-level PLA lookup, for pla_tests/gen_cf.cc.

An XSEL opword's flow is picked by its first extension word (uisa model
select_flow; low68k.sv's t_xv).  For MULx.L, DIVx.L and the eight bitfield
instructions the variant and the opword's class and EA fix the flow up to the
registers the opword and the extension word name, so the key

  xkey = {cls[3:0], ea[3:0], xv[2:0]}   (pla68k_cf.vh pla_xkey: 2,048 keys)
    cls  0-7 a bitfield (opword bits 10:8), 8 MULx.L, 9 DIVx.L
    ea   the EA mode, or 7 + the register for mode 7 (abs.W, abs.L, d16(PC),
         d8(PC,Xn), #imm)
    xv   the variant (low68k.sv t_xv)

names a template of field rows (pla68k.vh pla_row_t) with two more register
selects: 5 the extension word's bits 14:12 (G_XREG), 6 its bits 2:0
(G_XREG2), as Dn (pla68k_cf.vh pla_xsub).  This writes:
  pla68k_xfrows.hex  the templates' field rows
  pla68k_xfmap.hex   xkey -> {kind 1 [25:23], len [18:16], ilen [15:12],
                     base [11:0]} (the field map's format; 0: none)
after checking every opword of every key against the table.  gen_cf makes
the core rows and keeps a key only when its flow is at most 4 core uops.
Usage: gen_xpla68k.py <uisa build dir> <out dir>"""
import collections
import os
import re
import sys

import gen_pla68k as G

XSEL_NV = 16
G_XREG, G_XREG2 = 60, 61


def xce(op):
    """the key's {cls, ea} for an opword, or None"""
    if (op >> 11) == 0x1D and ((op >> 6) & 3) == 3:
        cls = (op >> 8) & 7
    elif (op & 0xFFC0) == 0x4C00:
        cls = 8
    elif (op & 0xFFC0) == 0x4C40:
        cls = 9
    else:
        return None
    m, r = (op >> 3) & 7, op & 7
    if m < 7:
        return cls, m
    if r <= 4:
        return cls, 7 + r
    return None


def main():
    bdir, odir = sys.argv[1], sys.argv[2]
    path = os.path.join(bdir, "uisa_flows.inc")
    F = G.load(path)
    t = open(path).read()

    def arr(name):
        m = re.search(r"%s\[\d+\] = \{(.*?)\};" % name, t, re.S)
        return [int(x) for x in re.findall(r"-?\d+", m.group(1))]
    xi, xs, xl = arr("XSEL_INDEX"), arr("XSEL_START"), arr("XSEL_LEN")
    opnum = G.op_numbers(os.path.join(bdir, "uisa.h"))
    U = F["uops"]
    lo = G.lowerer(opnum)

    def reg_ex(vals):
        vs = set(vals.values())
        if vs == {G_XREG}:
            return (5,)
        if vs == {G_XREG2}:
            return (6,)
        if G_XREG in vs or G_XREG2 in vs:
            return None
        return G.explain(vals, G.REG_FN)

    # key -> the opwords, each with its variant's uops
    groups = collections.defaultdict(list)
    for op in range(65536):
        ce = xce(op)
        if ce is None or xi[op] < 0:
            continue
        for v in range(8):
            x = xi[op] * XSEL_NV + v
            if xl[x]:
                groups[(ce[0] << 7) | (ce[1] << 3) | v].append((op, U[xs[x]:xs[x] + xl[x]]))
    rows, base, xfmap = [], {}, [0] * 2048
    nk = nsplit = 0
    for key in sorted(groups):
        g = groups[key]
        shapes = {tuple((u[0], u[4], u[5]) for u in us) for _, us in g}
        ilens = {F["ilen"][op] for op, _ in g}
        if len(shapes) != 1 or len(ilens) != 1:
            nsplit += 1
            continue
        n = len(g[0][1])
        if n > 7:
            continue
        tmpl, ok = [], True
        for k in range(n):
            name, _, _, _, ik, ioff, _ = g[0][1][k]
            f = [reg_ex({op: us[k][fi] for op, us in g}) for fi in (1, 2, 3)]
            f.append(G.explain({op: us[k][6] for op, us in g}, G.IMM_FN))
            if any(e is None for e in f):
                ok = False
                break
            c = f[3]
            if c[0] == "c":
                v = c[1] - (1 << 32) if c[1] >> 31 else c[1]
                if not -128 <= v < 128:
                    ok = False
                    break
            tmpl.append((opnum[name], ik, ioff) + tuple(f))
        if not ok:
            nsplit += 1
            continue
        # the check: each opword's variant is the template's
        for op, us in g:
            for k, r in enumerate(tmpl):
                o, ik, ioff, rd, rs1, rs2, imm = r

                def reg(e):
                    return (e[1] if e[0] == "c" else G_XREG if e[0] == 5 else G_XREG2 if e[0] == 6 else
                            G.REG_FN[e[0] - 1][1](op))
                im = imm[1] & 0xFFFFFFFF if imm[0] == "c" else G.IMM_FN[imm[0] - 1][1](op)
                want = us[k]
                want = (opnum[want[0]], want[1], want[2], want[3], want[4], want[5], want[6] & 0xFFFFFFFF)
                if (o, reg(rd), reg(rs1), reg(rs2), ik, ioff, im) != want:
                    sys.exit("gen_xpla68k: key %03x opword %04x uop %d: the template is not the table's" % (key, op, k))
        tt = tuple((lo(r[0]),) + tuple(r[1:]) for r in tmpl)
        if tt not in base:
            base[tt] = len(rows)
            rows.extend(tt)
        assert base[tt] < 4096
        xfmap[key] = (1 << 23) | (n << 16) | (ilens.pop() << 12) | base[tt]
        nk += 1

    def enc(row):
        o, ik, ioff, rd, rs1, rs2, imm = row
        idx = 1 if o == G.PSEUDO_IDX else 0
        f = [(idx, 1), (0 if idx else o, 10), (ik, 8), (ioff, 3)]
        for e in (rd, rs1, rs2):
            f += [(0, 3), (e[1], 6)] if e[0] == "c" else [(e[0], 3), (0, 6)]
        if imm[0] == "c":
            f += [(0, 4), (imm[1] & 0xFF, 8)]
        else:
            f += [(imm[0], 4), (0, 8)]
        v = 0
        for x, nb in f:
            assert 0 <= x < (1 << nb), (x, nb, row)
            v = (v << nb) | x
        return v
    with open(os.path.join(odir, "pla68k_xfrows.hex"), "w") as o:
        o.write("// Generated by gen_xpla68k.py: the XSEL PLA templates' field rows (pla68k.vh pla_row_t). Do not edit.\n")
        for r in rows:
            o.write("%016x\n" % enc(r))
    with open(os.path.join(odir, "pla68k_xfmap.hex"), "w") as o:
        o.write("// Generated by gen_xpla68k.py: xkey -> {kind, len, ilen, base} (the field map's format). Do not edit.\n")
        for m in xfmap:
            o.write("%07x\n" % m)
    print("gen_xpla68k: %d keys of %d (%d not one template), %d templates of %d field rows; checked against the table" %
          (nk, len(groups), nsplit, len(base), len(rows)))


if __name__ == "__main__":
    main()

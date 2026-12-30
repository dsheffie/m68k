#!/usr/bin/env python3
"""gen_xsel68k.py: N6 (docs/FE68K.md "Milestone 4") -- the second-level (XSEL)
flows as PLA-format rows, for the slow path (low68k.sv).

An XSEL opword (uisa tools/gen_model.py: bitfields, MULx.L, DIVx.L, CAS,
MOVE16, MOVES, MOVEC, the SR moves, the FPU) runs one of up to XSEL_NV flows chosen by
its first extension word (uisa model select_flow); G_XREG / G_XREG2 (60 / 61)
name registers the extension word gives.  This writes:
  pla68k_xidx.hex   opword -> its XSEL index + 1 (0: not an XSEL opword)
  pla68k_xdir.hex   index * 16 + variant -> {len[15:12], base[11:0]} (len 0: none)
  pla68k_xrows.hex  the variants' rows: pla68k.vh pla_row_t with a 32-bit
                    constant (86 bits: low68k.sv xrow_t), as gen_pla68k's
                    (REG_FN / IMM_FN of the opword; sel 5 / 6: G_XREG / G_XREG2),
                    guest branches renamed (gen_pla68k.py lowerer)
  pla68k_fpop.vh    fp_opmode: the op an FPU variant's fadd.r stands for, by
                    the command word's bits 6:0 (flows.yaml fpu opmodes)
after checking every variant's expansion against the table.
Usage: gen_xsel68k.py <uisa build dir> <out dir>"""
import collections
import os
import re
import sys

from rowbanks68k import write_rom_module

import gen_pla68k as G

XSEL_NV = 16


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
    REG = G.REG_FN + [("x", None), ("x2", None)]   # sel 5 / 6

    def reg_ex(vals):
        vs = set(vals.values())
        if vs == {60}:
            return (5,)
        if vs == {61}:
            return (6,)
        return G.explain(vals, G.REG_FN)
    ops = [op for op in range(65536) if xi[op] >= 0]
    # classes: (opword masked, variant, op / ik / ioff shape)
    cls = collections.defaultdict(list)
    for op in ops:
        for v in range(XSEL_NV):
            x = xi[op] * XSEL_NV + v
            if xl[x]:
                cls[(op & G.MASK, v, tuple((u[0], u[4], u[5]) for u in U[xs[x]:xs[x] + xl[x]]))].append(op)
    tmpl = {}
    for (_, v, shape), group in cls.items():
        n = len(shape)
        ex = {}
        for k in range(n):
            for fi in (1, 2, 3):
                ex[(k, fi)] = reg_ex({op: U[xs[xi[op] * XSEL_NV + v] + k][fi] for op in group})
            ex[(k, 6)] = G.explain({op: U[xs[xi[op] * XSEL_NV + v] + k][6] for op in group}, G.IMM_FN)
        for op in group:
            s = xs[xi[op] * XSEL_NV + v]
            row = []
            for k in range(n):
                name, _, _, _, ik, ioff, _ = U[s + k]
                f = []
                for fi in (1, 2, 3, 6):
                    e = ex[(k, fi)]
                    f.append(e if e is not None else ("c", U[s + k][fi] & 0xFFFFFFFF))
                row.append((opnum[name], ik, ioff) + tuple(f))
            tmpl[(op, v)] = tuple(row)
    base, rows = {}, []
    for key in sorted(tmpl):
        tt = tmpl[key]
        if tt not in base:
            base[tt] = len(rows)
            rows.extend(tt)
    assert len(rows) <= 4096, len(rows)

    # the check: each variant's expansion is the table's (60 / 61 kept)
    def sub(row, op):
        o, ik, ioff, rd, rs1, rs2, imm = row

        def reg(e):
            return e[1] if e[0] == "c" else 60 if e[0] == 5 else 61 if e[0] == 6 else G.REG_FN[e[0] - 1][1](op)

        def im(e):
            return e[1] & 0xFFFFFFFF if e[0] == "c" else G.IMM_FN[e[0] - 1][1](op)
        return (o, reg(rd), reg(rs1), reg(rs2), ik, ioff, im(imm))
    for (op, v), tt in tmpl.items():
        s = xs[xi[op] * XSEL_NV + v]
        for k, r in enumerate(tt):
            want = U[s + k]
            want = (opnum[want[0]], want[1], want[2], want[3], want[4], want[5], want[6] & 0xFFFFFFFF)
            got = sub(r, op)
            if got != want:
                sys.exit("gen_xsel68k: opword %04x variant %d uop %d: %s, the table has %s" % (op, v, k, got, want))
    lo = G.lowerer(opnum)
    rows = [(lo(r[0]),) + tuple(r[1:]) for r in rows]
    for r in rows:
        assert r[0] not in (opnum["UISA_CALL"], opnum["UISA_RET"]), r

    def enc_reg(e):
        if e[0] == "c":
            assert 0 <= e[1] < 64, e
            return 0, e[1]
        return e[0], 0

    def row_bits(row):
        o, ik, ioff, rd, rs1, rs2, imm = row
        idx = 1 if o == G.PSEUDO_IDX else 0
        assert 0 <= ik < 256 and 0 <= ioff < 16, row
        f = [(idx, 1), (0 if idx else o, 10), (ik, 8), (ioff, 4)]
        for e in (rd, rs1, rs2):
            s_, c = enc_reg(e)
            f += [(s_, 3), (c, 6)]
        if imm[0] == "c":
            s_, c = 0, imm[1] & 0xFFFFFFFF
        else:
            s_, c = imm[0], 0
        f += [(s_, 4), (c, 32)]
        v = 0
        for x, nb in f:
            assert 0 <= x < (1 << nb), (x, nb, row)
            v = (v << nb) | x
        return v
    with open(os.path.join(odir, "pla68k_xrows.hex"), "w") as o:
        o.write("// Generated by gen_xsel68k.py: the XSEL variants' rows (pla68k.vh pla_row_t). Do not edit.\n")
        for r in rows:
            o.write("%022x\n" % row_bits(r))
    write_rom_module(os.path.join(odir, "pla68k_xrows_rom.sv"), "pla68k_xrows_rom", [row_bits(r) for r in rows], 22,
                     "gen_xsel68k.py", "pla68k_xrows.hex")
    om = re.search(r"FP_OPMODE\[128\] = \{(.*?)\};", t, re.S).group(1).split(",")
    with open(os.path.join(odir, "pla68k_fpop.vh"), "w") as o:
        o.write("// Generated by gen_xsel68k.py: an FPU command word's op, by its bits 6:0: {valid, op}. Do not edit.\n"
                "function automatic logic [10:0] fp_opmode(input logic [6:0] m);\n   case(m)\n")
        for m, name in enumerate(om):
            name = name.strip().replace("uisa::", "")
            if name != "0":
                o.write("     7'h%02x: fp_opmode = {1'b1, 10'(%s)};\n" % (m, name))
        o.write("     default: fp_opmode = 11'd0;\n   endcase\nendfunction // fp_opmode\n")
    nidx = max(xi) + 1
    with open(os.path.join(odir, "pla68k_xdir.hex"), "w") as o:
        o.write("// Generated by gen_xsel68k.py: XSEL index * 16 + variant -> {len[15:12], base[11:0]}. Do not edit.\n")
        for i in range(nidx):
            op = xi.index(i)
            for v in range(XSEL_NV):
                n = xl[i * XSEL_NV + v]
                assert n < 16
                o.write("%04x\n" % (((n << 12) | base[tmpl[(op, v)]]) if n else 0))
    with open(os.path.join(odir, "pla68k_xidx.hex"), "w") as o:
        o.write("// Generated by gen_xsel68k.py: opword -> XSEL index + 1 (0: none). Do not edit.\n")
        for op in range(65536):
            o.write("%03x\n" % (xi[op] + 1 if xi[op] >= 0 else 0))
    print("gen_xsel68k: %d XSEL opwords, %d variants, %d templates of %d rows; checked against the table" %
          (len(ops), len(tmpl), len(base), len(rows)))


if __name__ == "__main__":
    main()

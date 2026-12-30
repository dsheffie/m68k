#!/usr/bin/env python3
"""gen_pla68k.py: the 68k PLA flows as RTL (pla68k.sv), from the uisa tree's
generated flow tables (build/uisa_flows.inc, tools/gen_model.py).

docs/FE68K_RTL.md "The three flow sources": the C++ model's table is fully
expanded (FLOW_UOPS: every uop of every opword, behind 64K-entry per-opword
tables), which is not a hardware shape.  This factors it:

  map ROM       opword -> {kind, clen, len, ilen, base}: base is the template's
                first row in the row ROM (len rows from it)
  row ROM       template rows.  A row is a uop whose register and immediate
                fields are either constants or functions of the opword
                (REG_FN / IMM_FN below): the same template serves every
                opword that differs only in its register fields
  substitution  pla_sub(row, opword): the uop, as FLOW_UOPS has it
                {op, rd, rs1, rs2, ik, ioff, imm}, with UISA_PSEUDO_IDX as
                idx = 1

Templates are found per class (the opword with its two 3-bit register fields
masked, and the flow's op / ik / ioff sequence): a field the candidate
functions explain across the class is abstracted, one they do not splits the
class by its value.  The generator checks every PLA opword's expansion
against the table before writing anything.

Usage: gen_pla68k.py <uisa build dir> <out dir>
  writes pla68k.vh (the types, pla_sub), pla68k_map.sv / pla68k_rows.sv (the
  ROMs, read from pla68k_map.hex / pla68k_rows.hex by $readmemh); the uops of the second-level
  (XSEL) decode are not here: those opwords stay with the C++ model.
"""

import collections
import os
import re
import sys

KINDS = ["illegal", "pla", "sequencer", "millicode", "unmapped"]
PSEUDO_IDX = 0xFFFF
MASK = 0xF1F8                 # the opword without bits 11:9 and 2:0


def b(op, hi, lo):
    return (op >> lo) & ((1 << (hi - lo + 1)) - 1)


def quick(op):
    v = b(op, 11, 9)
    return 8 if v == 0 else v


def s8(op):
    return ((b(op, 7, 0) ^ 0x80) - 0x80) & 0xFFFFFFFF


# register functions of the opword (rd / rs1 / rs2): uisa register numbers,
# d0-d7 = 32-39, a0-a7 = 40-47 (uisa_machine.h G_D / G_A).  Index = sel - 1
REG_FN = [
    ("r2", lambda op: 32 + b(op, 2, 0)),      # Dn, bits 2:0
    ("a2", lambda op: 40 + b(op, 2, 0)),      # An, bits 2:0
    ("r9", lambda op: 32 + b(op, 11, 9)),     # Dn, bits 11:9
    ("a9", lambda op: 40 + b(op, 11, 9)),     # An, bits 11:9
]
# rs1 only: an FBcc's condition (fcond's cc).  5 and 6 are gen_xsel68k.py's
RS1_CC = 7
# immediate functions (32-bit).  Index = sel - 1
IMM_FN = [
    ("q", quick),                                                   # ADDQ / SUBQ / shift count: 1-8
    ("nq", lambda op: (-quick(op)) & 0xFFFFFFFF),
    ("s8", s8),                                                     # MOVEQ
    ("u8", lambda op: b(op, 7, 0)),
    ("r9v", lambda op: b(op, 11, 9)),
    ("b8", lambda op: (s8(op) + 2) & 0xFFFFFFFF),                  # Bcc / BSR .B: the target from the pc
    ("i2", lambda op: 2 if b(op, 2, 0) == 7 else 1),                # byte (a7)+ / -(a7): a7 moves by 2
    ("ni2", lambda op: (-(2 if b(op, 2, 0) == 7 else 1)) & 0xFFFFFFFF),
    ("i9", lambda op: 2 if b(op, 11, 9) == 7 else 1),
    ("ni9", lambda op: (-(2 if b(op, 11, 9) == 7 else 1)) & 0xFFFFFFFF),
]
REG_C_BITS = 6
IMM_C_BITS = 8
ROW_ADDR_BITS = 12


def load(path):
    t = open(path).read()

    def arr(name):
        m = re.search(r"%s\[\d+\] = \{(.*?)\};" % name, t, re.S)
        return [int(x) for x in re.findall(r"-?\d+", m.group(1))]
    m = re.search(r"FLOW_UOPS\[\d+\] = \{(.*?)\n\};", t, re.S)
    uops = [(mm.group(1),) + tuple(int(x) for x in mm.groups()[1:]) for mm in
            re.finditer(r"\{(?:uisa::)?(\w+), (-?\d+), (-?\d+), (-?\d+), (-?\d+), (-?\d+), (-?\d+)\}", m.group(1))]
    return dict(uops=uops, kind=arr("FLOW_KIND"), start=arr("FLOW_START"), len=arr("FLOW_LEN"), ilen=arr("FLOW_ILEN"))


def op_numbers(path):
    """uisa.h: the uisa op enum (the same numbering as uisa_pkg.sv's uisa_op_t)"""
    nums = {name: int(v) for name, v in re.findall(r"\b(UISA_\w+) = (\d+),", open(path).read())}
    nums["UISA_PSEUDO_IDX"] = PSEUDO_IDX
    return nums


def lowerer(opnum):
    """lowering's opcode renames (fe68k_scope.hh lower), applied in the ROM so
    decode has no rename logic: the guest branches become core branches"""
    gt, gle, bt = opnum["UISA_GBCC_T"], opnum["UISA_GBCC_LE"], opnum["UISA_BCC_T"]
    ren = {gt: opnum["UISA_JAL"], opnum["UISA_GBZ"]: opnum["UISA_B_EQ"], opnum["UISA_GBNZ"]: opnum["UISA_B_NE"],
           opnum["UISA_GB_U"]: opnum["UISA_B_U"]}
    for o in range(gt + 1, gle + 1):
        ren[o] = bt + (o - gt)
    return lambda o: ren.get(o, o)


def explain(vals, fns):
    """the field's function over a class: ("c", v), (sel,), or None"""
    vs = set(v & 0xFFFFFFFF for v in vals.values())
    if len(vs) == 1:
        return ("c", vs.pop())
    for i, (_, f) in enumerate(fns):
        if all(f(op) == (v & 0xFFFFFFFF) for op, v in vals.items()):
            return (i + 1,)
    return None


def build(F, opnum):
    U = F["uops"]
    pla = [op for op in range(65536) if F["kind"][op] == KINDS.index("pla")]
    cls = collections.defaultdict(list)
    for op in pla:
        s, n = F["start"][op], F["len"][op]
        cls[(op & MASK, tuple((u[0], u[4], u[5]) for u in U[s:s + n]))].append(op)
    FIELDS = ((1, REG_FN), (2, REG_FN), (3, REG_FN), (6, IMM_FN))
    tmpl_of = {}             # opword -> template key
    for (_, shape), ops in cls.items():
        n = len(shape)
        ex = {}
        for k in range(n):
            for fi, fns in FIELDS:
                ex[(k, fi)] = explain({op: U[F["start"][op] + k][fi] for op in ops}, fns)
                if fi == 2 and U[F["start"][ops[0]] + k][0] == "UISA_FCOND":
                    assert all(U[F["start"][op] + k][2] == b(op, 4, 0) for op in ops)
                    ex[(k, fi)] = (RS1_CC,)
        split = [kf for kf, e in ex.items() if e is None]
        for op in ops:
            row = []
            for k in range(n):
                name, _, _, _, ik, ioff, _ = U[F["start"][op] + k]
                f = []
                for fi, _ in FIELDS:
                    e = ex[(k, fi)]
                    f.append(e if e is not None else ("c", U[F["start"][op] + k][fi] & 0xFFFFFFFF))
                row.append((opnum[name], ik, ioff) + tuple(f))
            tmpl_of[op] = tuple(row)
    # the row ROM: each distinct template once
    base, rows = {}, []
    for op in pla:
        t = tmpl_of[op]
        if t not in base:
            base[t] = len(rows)
            rows.extend(t)
    return pla, tmpl_of, base, rows


def sub(row, op):
    """the uop a row gives for opword op: (op, rd, rs1, rs2, ik, ioff, imm), FLOW_UOPS's form"""
    o, ik, ioff, rd, rs1, rs2, imm = row

    def reg(e):
        return e[1] if e[0] == "c" else b(op, 4, 0) if e[0] == RS1_CC else REG_FN[e[0] - 1][1](op)

    def im(e):
        return e[1] & 0xFFFFFFFF if e[0] == "c" else IMM_FN[e[0] - 1][1](op)
    return (o, reg(rd), reg(rs1), reg(rs2), ik, ioff, im(imm))


def enc_reg(e):
    if e[0] == "c":
        assert 0 <= e[1] < (1 << REG_C_BITS), e
        return 0, e[1]
    return e[0], 0


def enc_imm(e):
    if e[0] == "c":
        v = e[1] - (1 << 32) if e[1] >> 31 else e[1]
        assert -(1 << (IMM_C_BITS - 1)) <= v < (1 << (IMM_C_BITS - 1)), e
        return 0, v & ((1 << IMM_C_BITS) - 1)
    return e[0], 0


def row_bits(row):
    o, ik, ioff, rd, rs1, rs2, imm = row
    idx = 1 if o == PSEUDO_IDX else 0
    assert 0 <= ik < 256 and 0 <= ioff < 8, row
    f = [(idx, 1), (0 if idx else o, 10), (ik, 8), (ioff, 3)]
    for e in (rd, rs1, rs2):
        s, c = enc_reg(e)
        f += [(s, 3), (c, REG_C_BITS)]
    s, c = enc_imm(imm)
    f += [(s, 4), (c, IMM_C_BITS)]
    v, w = 0, 0
    for x, n in f:
        assert 0 <= x < (1 << n), (x, n, row)
        v = (v << n) | x
        w += n
    return v, w


def main():
    bdir, odir = sys.argv[1], sys.argv[2]
    F = load(os.path.join(bdir, "uisa_flows.inc"))
    opnum = op_numbers(os.path.join(bdir, "uisa.h"))
    pla, tmpl_of, base, rows = build(F, opnum)
    assert len(rows) <= (1 << ROW_ADDR_BITS), len(rows)
    # the check: every PLA opword's expansion is the table's
    U = F["uops"]
    for op in pla:
        s, n = F["start"][op], F["len"][op]
        for k in range(n):
            want = U[s + k]
            want = (opnum[want[0]], want[1], want[2], want[3], want[4], want[5], want[6] & 0xFFFFFFFF)
            got = sub(rows[base[tmpl_of[op]] + k], op)
            if got != want:
                sys.exit("gen_pla68k: opword %04x uop %d: %s, the table has %s" % (op, k, got, want))
    # the ROM holds the lowered opcode (lowerer: the guest branches renamed),
    # checked against the table above before the rename
    lo = lowerer(opnum)
    rows = [(lo(r[0]),) + tuple(r[1:]) for r in rows]
    # pla68k_imm.vh resolves IK 0-11 and the negate: no bitfield kind or offset
    for r in rows:
        assert (r[1] & 0x40) == 0 and (r[1] & 0x3F) <= 11, r
    # no millicode call / ret (the decode-time return stack depth, fe.sv
    # csp_fdelta, counts none in a core-form row)
    for r in rows:
        assert r[0] not in (opnum["UISA_CALL"], opnum["UISA_RET"]), r
    row_w = row_bits(rows[0])[1]
    lens = [F["len"][op] if F["kind"][op] == 1 else 0 for op in range(65536)]
    assert max(lens) <= 7 and max(F["ilen"]) < 16
    o = ["// Generated by gen_pla68k.py from the uisa tree's build/uisa_flows.inc. Do not edit.",
         "//",
         "// The 68k PLA (docs/FE68K_RTL.md): %d PLA opwords as %d templates of %d rows." % (len(pla), len(base), len(rows)),
         "// pla68k_map: opword -> {kind, clen, len, ilen, base}, a registered ROM read;",
         "// pla68k_rows: two registered row reads (two lanes); pla_sub: a row and",
         "// the opword -> the uop (gen_pla68k.py REG_FN / IMM_FN).",
         "",
         "`ifndef __pla68k_sv__",
         "`define __pla68k_sv__",
         "",
         "// the ROM images ($readmemh): the build gives their paths (Makefile)",
         "`ifndef PLA_MAP_HEX",
         "`define PLA_MAP_HEX \"pla68k_map.hex\"",
         "`endif",
         "`ifndef PLA_ROWS_HEX",
         "`define PLA_ROWS_HEX \"pla68k_rows.hex\"",
         "`endif",
         "",
         "localparam PLA_ROW_W = %d;" % row_w,
         "localparam PLA_ROW_A = %d;" % ROW_ADDR_BITS,
         "",
         "typedef struct packed {",
         "   logic [13:0] ild;   // the length ROM's word (gen_ild68k: [13] pla, [12] ix, [11:7] len, [6] inc, [5:2] cls, [1:0] route): pla_tests/gen_cf.cc fills it",
         "   logic [2:0] kind;   // 0 illegal, 1 pla, 2 sequencer, 3 millicode, 4 unmapped",
         "   logic [3:0] clen;   // core uops (a writeback store is two: uisa_uop wb_op)",
         "   logic [2:0] len;    // PLA uops (0 unless pla)",
         "   logic [3:0] ilen;   // instruction length in bytes (brief formats)",
         "   logic [PLA_ROW_A-1:0] base;",
         "} pla_map_t;",
         "",
         "typedef struct packed {",
         "   logic       idx;    // UISA_PSEUDO_IDX (op is 0)",
         "   logic [9:0] op;",
         "   logic [7:0] ik;",
         "   logic [2:0] ioff;",
         "   logic [2:0] rd_sel;",
         "   logic [%d:0] rd_c;" % (REG_C_BITS - 1),
         "   logic [2:0] rs1_sel;",
         "   logic [%d:0] rs1_c;" % (REG_C_BITS - 1),
         "   logic [2:0] rs2_sel;",
         "   logic [%d:0] rs2_c;" % (REG_C_BITS - 1),
         "   logic [3:0] imm_sel;",
         "   logic [%d:0] imm_c;" % (IMM_C_BITS - 1),
         "} pla_row_t;",
         "",
         "// the uop, as the C++ model's table has it (uisa_machine.h uisa_fuop)",
         "typedef struct packed {",
         "   logic       idx;",
         "   logic [9:0] op;",
         "   logic [5:0] rd;",
         "   logic [5:0] rs1;",
         "   logic [5:0] rs2;",
         "   logic [7:0] ik;",
         "   logic [3:0] ioff;    // (8: an FPU .D immediate's second long, an XSEL row's only)",
         "   logic [31:0] imm;",
         "} pla_uop_t;",
         "",
         "function automatic logic [5:0] pla_reg(input logic [2:0] sel, input logic [5:0] c, input logic [15:0] op);",
         "   case(sel)"]
    for i, (n, _) in enumerate(REG_FN):
        expr = {"r2": "6'd32 + {3'd0, op[2:0]}", "a2": "6'd40 + {3'd0, op[2:0]}",
                "r9": "6'd32 + {3'd0, op[11:9]}", "a9": "6'd40 + {3'd0, op[11:9]}"}[n]
        o.append("     3'd%d: pla_reg = %s;   // %s" % (i + 1, expr, n))
    o += ["     default: pla_reg = c;",
          "   endcase",
          "endfunction",
          "",
          "function automatic logic [31:0] pla_imm(input logic [3:0] sel, input logic [%d:0] c, input logic [15:0] op);" % (IMM_C_BITS - 1),
          "   logic [31:0] q, s8, i2, i9;",
          "   q = (op[11:9] == 3'd0) ? 32'd8 : {29'd0, op[11:9]};",
          "   s8 = {{24{op[7]}}, op[7:0]};",
          "   i2 = (op[2:0] == 3'd7) ? 32'd2 : 32'd1;",
          "   i9 = (op[11:9] == 3'd7) ? 32'd2 : 32'd1;",
          "   case(sel)"]
    for i, (n, _) in enumerate(IMM_FN):
        expr = {"q": "q", "nq": "-q", "s8": "s8", "u8": "{24'd0, op[7:0]}", "r9v": "{29'd0, op[11:9]}",
                "b8": "s8 + 32'd2", "i2": "i2", "ni2": "-i2", "i9": "i9", "ni9": "-i9"}[n]
        o.append("     4'd%d: pla_imm = %s;   // %s" % (i + 1, expr, n))
    o += ["     default: pla_imm = {{%d{c[%d]}}, c};" % (32 - IMM_C_BITS, IMM_C_BITS - 1),
          "   endcase",
          "endfunction",
          "",
          "function automatic pla_uop_t pla_sub(input pla_row_t r, input logic [15:0] op);",
          "   pla_uop_t u;",
          "   u.idx = r.idx;",
          "   u.op = r.op;",
          "   u.rd = pla_reg(r.rd_sel, r.rd_c, op);",
          "   u.rs1 = (r.rs1_sel == 3'd%d) ? {1'b0, op[4:0]} : pla_reg(r.rs1_sel, r.rs1_c, op);   // (fcond's cc)" % RS1_CC,
          "   u.rs2 = pla_reg(r.rs2_sel, r.rs2_c, op);",
          "   u.ik = r.ik;",
          "   u.ioff = {1'b0, r.ioff};",
          "   u.imm = pla_imm(r.imm_sel, r.imm_c, op);",
          "   pla_sub = u;",
          "endfunction",
          "",
          "`endif",
          ""]
    hdr = "\n".join(o)
    # the map ROM and the row ROM: case statements in registered reads (ROM
    # inference: block or distributed by ROM_STYLE)
    m = ["module pla68k_map #(parameter ROM_STYLE = \"block\") (input logic clk, input logic en,",
         "                    input logic [15:0] op, output pla_map_t q);",
         "   (* rom_style = ROM_STYLE *) logic [$bits(pla_map_t)-1:0] rom [0:65535];",
         "   initial $readmemh(`PLA_MAP_HEX, rom);",
         "   pla_map_t r_q;",
         "   assign q = r_q;",
         "   always_ff@(posedge clk)",
         "     begin",
         "        if(en)",
         "          r_q <= rom[op];",
         "     end",
         "endmodule",
         ""]
    # the core uops of a PLA flow: a writeback store (uisa_uop.sv wb_op) is two
    wb = set(v for n, v in opnum.items() if re.match(r"UISA_ST_(8|16|32)_(PRE|POST)_(H|GD|GP|GA)$", n))
    assert len(wb) == 24, len(wb)
    mhex = []
    for op in range(65536):
        k, ln = F["kind"][op], lens[op]
        bs = base[tmpl_of[op]] if k == 1 else 0
        cl = sum(2 if rows[bs + j][0] in wb else 1 for j in range(ln)) if k == 1 else 0
        assert cl < 16
        mhex.append("%07x" % ((k << 23) | (cl << 19) | (ln << 16) | (F["ilen"][op] << 12) | bs))
    r = ["module pla68k_rows #(parameter ROM_STYLE = \"block\") (input logic clk, input logic en,",
         "                     input logic [PLA_ROW_A-1:0] a0, input logic [PLA_ROW_A-1:0] a1,",
         "                     output pla_row_t q0, output pla_row_t q1);",
         "   (* rom_style = ROM_STYLE *) logic [PLA_ROW_W-1:0] rom [0:%d];" % ((1 << ROW_ADDR_BITS) - 1),
         "   initial $readmemh(`PLA_ROWS_HEX, rom);",
         "   pla_row_t r_q0, r_q1;",
         "   assign q0 = r_q0;",
         "   assign q1 = r_q1;",
         "   always_ff@(posedge clk)",
         "     begin",
         "        if(en)",
         "          begin",
         "             r_q0 <= rom[a0];",
         "             r_q1 <= rom[a1];",
         "          end",
         "     end",
         "endmodule",
         ""]
    rhex = ["%016x" % (row_bits(rows[i])[0] if i < len(rows) else 0) for i in range(1 << ROW_ADDR_BITS)]
    with open(os.path.join(odir, "pla68k.vh"), "w") as f:
        f.write(hdr)
    with open(os.path.join(odir, "pla68k_map.sv"), "w") as f:
        f.write("// Generated by gen_pla68k.py. Do not edit.\n`include \"pla68k.vh\"\n\n" + "\n".join(m))
    # (the field rows' map: pla_tests/gen_cf.cc builds the core-row ROM and
    # pla68k_map.hex, the map the RTL reads, from it)
    with open(os.path.join(odir, "pla68k_fmap.hex"), "w") as f:
        f.write("\n".join(mhex) + "\n")
    with open(os.path.join(odir, "pla68k_rows.hex"), "w") as f:
        f.write("\n".join(rhex) + "\n")
    with open(os.path.join(odir, "pla68k_rows.sv"), "w") as f:
        f.write("// Generated by gen_pla68k.py. Do not edit.\n`include \"pla68k.vh\"\n\n" + "\n".join(r))
    print("gen_pla68k: %d PLA opwords, %d templates, %d rows of %d bits; checked against the table" %
          (len(pla), len(base), len(rows), row_w))


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""Build a uisa program image for ooo_core (-f) from assembly.

usage: mkimg.py prog.s out.hex [--base 0x1000]

The assembly is tools/uisa.py's (one instruction per line, `label:`, `;`
comments) plus:
  li rd, value      two instructions: lui rd, value >> 12; ori rd, rd, value & 0xfff
  la rd, label      li with a label's address
  .data ADDR        the following .word lines go at ADDR (hex or decimal)
  .word V [V ...]   32-bit words (big-endian in memory)
  .text             back to code
Code starts at --base; the entry is the label _start if there is one, else
the base.  The image format is documented at the top of top.cc.
"""
import os
import re
import sys

UISA_DIR = os.environ.get("UISA_DIR", os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "uisa"))
sys.path.insert(0, os.path.join(UISA_DIR, "tools"))
import uisa  # noqa: E402


def build(text, base):
    spec = uisa.load()
    code, data = [], []          # code lines; data: [(addr, [words])]
    section = "text"
    for raw in text.splitlines():
        line = raw.split(";")[0].rstrip()
        s = line.strip()
        if not s:
            continue
        if s.startswith(".data"):
            section = "data"
            data.append((int(s.split()[1], 0), []))
            continue
        if s == ".text":
            section = "text"
            continue
        if section == "data":
            if not s.startswith(".word"):
                sys.exit("data section: only .word: %r" % raw)
            data[-1][1].extend(int(v, 0) & 0xffffffff for v in s[5:].replace(",", " ").split())
            continue
        m = re.match(r"^((?:\s*[A-Za-z_.$][\w.$]*:)*)\s*(.*)$", line)
        lab, ins = m.group(1), m.group(2).strip()
        mm = re.match(r"^(li|la)\s+([^,]+),\s*(\S+)$", ins)
        if mm:
            code.append((lab, ("LI", mm.group(1), mm.group(2).strip(), mm.group(3))))
            code.append(("", ("LO",)))
        else:
            code.append((lab, ins))
    # first pass: label addresses (li/la take two words)
    labels, pc, lines = {}, base, []
    for lab, ins in code:
        for l in [x.strip() for x in lab.split(":") if x.strip()]:
            labels[l] = pc
        if ins:
            lines.append((pc, ins))
            pc += 4
    # second pass: expand li/la, assemble with the labels
    text_out, pend = [], None
    for pc, ins in lines:
        if isinstance(ins, tuple) and ins[0] == "LI":
            _, kind, rd, val = ins
            v = labels[val] if kind == "la" else int(val, 0)
            v &= 0xffffffff
            text_out.append("lui %s, %d" % (rd, v >> 12))
            pend = "ori %s, %s, %d" % (rd, rd, v & 0xfff)
        elif isinstance(ins, tuple) and ins[0] == "LO":
            text_out.append(pend)
        else:
            text_out.append(ins)
    # the assembler resolves labels relative to the first line; give it ours
    src = []
    addr_of = {}
    for (pc, _), t in zip(lines, text_out):
        addr_of[pc] = t
    words = []
    for pc, _ in lines:
        t = addr_of[pc]
        words.append(spec.assemble_line(t, pc - base, {k: v - base for k, v in labels.items()}))
    entry = labels.get("_start", base)
    return words, data, entry, labels


def main():
    args = sys.argv[1:]
    base = 0x1000
    if "--base" in args:
        i = args.index("--base")
        base = int(args[i + 1], 0)
        del args[i:i + 2]
    src, out = args
    words, data, entry, _ = build(open(src).read(), base)
    with open(out, "w") as f:
        f.write("# %s\n@%x\n" % (os.path.basename(src), base))
        for i in range(0, len(words), 8):
            f.write(" ".join("%08x" % w for w in words[i:i + 8]) + "\n")
        for addr, ws in data:
            f.write("@%x\n" % addr)
            for i in range(0, len(ws), 8):
                f.write(" ".join("%08x" % w for w in ws[i:i + 8]) + "\n")
        f.write("entry %x\n" % entry)


if __name__ == "__main__":
    main()

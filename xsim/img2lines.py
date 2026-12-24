#!/usr/bin/env python3
"""img2lines.py IN.hex OUT: an m68k_tests image (big-endian words at @addr) as
tb_core.sv's memory lines; prints its entry pc."""
import sys

mem, addr, entry = {}, 0, None
toks = iter(" ".join(ln.split("#")[0] for ln in open(sys.argv[1])).split())
for t in toks:
    if t[0] == "@":
        addr = int(t[1:], 16)
    elif t == "entry":
        entry = int(next(toks), 16)
    else:
        for i, b in enumerate(int(t, 16).to_bytes(4, "big")):
            mem[addr + i] = b
        addr += 4
with open(sys.argv[2], "w") as f:
    for ln in sorted({a >> 4 for a in mem}):
        f.write("@%x %s\n" % (ln, "".join("%02x" % mem.get(ln * 16 + i, 0) for i in range(15, -1, -1))))
print("%x" % entry)

#!/usr/bin/env python3
"""gen_cmap68k.py: the general decoder's opword table (pla68k_map.hex, 64K x 40:
pla_map_t, gen_cf's) as two levels, for area (FE68K.md "Decode ROM area").

  L1  op[15:6] -> 1,024 entries of 41 bits: [40] the block is not uniform,
      then [39:0] the entry for all 64 opwords, or [7:0] its block in L2.
      An asynchronous (LUT) ROM, read with the opword.
  L2  {block, op[5:0]} -> 40 bits: the blocks whose 64 entries differ, each
      stored once (identical blocks share it).  A block RAM read at the edge
      the full table was read, so the answer is there in the same cycle.

Checks the reconstruction of every opword against the full table before writing.
Usage: gen_cmap68k.py [dir]  (reads pla68k_map.hex, writes pla68k_cmap_l1.hex and
pla68k_cmap_l2.hex there)"""
import os
import sys

d = sys.argv[1] if len(sys.argv) > 1 else "."
m = [int(l, 16) for l in open(os.path.join(d, "pla68k_map.hex")) if l.strip() and not l.startswith("/")]
if len(m) != 65536:
    sys.exit("gen_cmap68k: pla68k_map.hex has %d entries" % len(m))
if max(m) >> 40:
    sys.exit("gen_cmap68k: an entry wider than 40 bits")
l1, blocks = [], {}
for p in range(1024):
    b = tuple(m[(p << 6) + i] for i in range(64))
    if len(set(b)) == 1:
        l1.append(b[0])
    else:
        k = blocks.setdefault(b, len(blocks))
        l1.append((1 << 40) | k)
if len(blocks) > 256:
    sys.exit("gen_cmap68k: %d blocks, more than an 8-bit pointer" % len(blocks))
l2 = [0] * (256 * 64)
for b, k in blocks.items():
    for i in range(64):
        l2[(k << 6) + i] = b[i]
for op in range(65536):
    e = l1[op >> 6]
    v = l2[((e & 0xff) << 6) + (op & 63)] if e >> 40 else e
    if v != m[op]:
        sys.exit("gen_cmap68k: opword %04x reconstructs as %010x, the table has %010x" % (op, v, m[op]))
with open(os.path.join(d, "pla68k_cmap_l1.hex"), "w") as f:
    f.write("".join("%011x\n" % e for e in l1))
with open(os.path.join(d, "pla68k_cmap_l2.hex"), "w") as f:
    f.write("".join("%010x\n" % e for e in l2))
print("gen_cmap68k: %d of 1024 blocks uniform, %d distinct others: L1 %d bits, L2 %d bits used (%d allocated);"
      " the full table %d bits; every opword checked" %
      (1024 - sum(1 for e in l1 if e >> 40), len(blocks), 1024 * 41, len(blocks) * 64 * 40, 256 * 64 * 40,
       65536 * 40))

#!/usr/bin/env python3
"""The millicode routines an ooo_core --m68k run retired most, by entry: the
log's MCENT lines (fe68k.cc, at exit), named from fe68k_mcsym.inc.

  mcent.py LOG [N]   (the top N, default 10)
"""
import os, re, sys
sym = {}
for l in open(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'fe68k_mcsym.inc')):
    m = re.match(r'static const uint32_t MC_SYM_(\w+) = 0x([0-9a-f]+);', l)
    if m: sym.setdefault(int(m.group(2), 16), []).append(m.group(1))
c = {}
for l in open(sys.argv[1], errors='replace'):
    m = re.search(r'MCENT (-?\d+) (\d+)', l)   # (anywhere: an older log glued its first one onto a stderr line)
    if m: c[int(m.group(1))] = int(m.group(2))
tot = sum(c.values()); n = int(sys.argv[2]) if len(sys.argv) > 2 else 10
for e, k in sorted(c.items(), key=lambda kv: -kv[1])[:n]:
    print("%9d %5.1f%%  %-30s (entry %#x)" % (k, 100.0 * k / tot, '/'.join(sym.get(e, ['?'])), e))
print("%9d total" % tot)

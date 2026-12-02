#!/usr/bin/env python3
"""The m68k CPI breakdown of an ooo_core --m68k run (top.cc writes cpi.txt,
cpi68k.txt and cpimc.txt in the run's directory).

usage: cpi_report.py RUN_DIR [N]

  IPC (68k instructions per cycle) and UPC (uops per cycle: the 68k flows'
  and millicode's); every cycle in one category (top.cc CPI_NAME), split
  into the 68k side and millicode; the millicode routines by cycles (each
  millicode pc under the nearest label at or before it in the uisa tree's
  build/uisa_millicode.map, UISA_DIR as the Makefile's) with their entries;
  and the N (default 25) costliest 68k instructions, a routine's cycles
  charged to the instruction that entered it.
"""

import bisect
import collections
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
UISA = os.environ.get("UISA_DIR", os.path.join(HERE, "..", "..", "uisa"))


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        sys.exit(2)
    d = sys.argv[1]
    n = int(sys.argv[2]) if len(sys.argv) > 2 else 25
    kv, cats = {}, []
    for line in open(os.path.join(d, "cpi.txt")):
        w = line.split()
        if w[0] == "cat":
            cats.append((w[1], float(w[2]), float(w[3])))
        else:
            kv[w[0]] = float(w[1])
    cyc = kv["cycles"]
    insns = kv["insns68k"]
    u68, umc = kv["uops68k"], kv["uopsmc"]
    print("cycles %d, 68k instructions %d, uops %d (68k flows %d, millicode %d)" % (cyc, insns, u68 + umc, u68, umc))
    print("IPC %.4f  UPC %.4f  (68k flows %.4f, millicode %.4f)  uops per 68k instruction %.2f" %
          (insns / cyc, (u68 + umc) / cyc, u68 / cyc, umc / cyc, (u68 + umc) / max(insns, 1)))
    tot68 = sum(c[1] for c in cats)
    totmc = sum(c[2] for c in cats)
    print("\ncycles by category (%% of all cycles): 68k side %.1f%%, millicode %.1f%%" %
          (100 * tot68 / cyc, 100 * totmc / cyc))
    print("  %-10s %7s %7s %7s" % ("", "68k", "mc", "all"))
    for name, a, b in cats:
        print("  %-10s %6.1f%% %6.1f%% %6.1f%%" % (name, 100 * a / cyc, 100 * b / cyc, 100 * (a + b) / cyc))

    mp = os.path.join(UISA, "build", "uisa_millicode.map")
    labs = []
    if os.path.exists(mp):
        labs = sorted((int(a, 16), name) for a, name in (l.split() for l in open(mp)))
    addrs = [a for a, _ in labs]
    rc = collections.Counter()
    ent = collections.Counter()
    for line in open(os.path.join(d, "cpimc.txt")):
        pc, c, e = line.split()
        pc = int(pc, 16)
        i = bisect.bisect_right(addrs, pc) - 1
        name = labs[i][1] if i >= 0 else "%x" % pc
        rc[name] += float(c)
        ent[name] += int(e)
    print("\nmillicode by label (cycles % of all, entries, cycles per entry where entered there):")
    for name, c in rc.most_common(n):
        e = ent[name]
        print("  %5.1f%%  %8d  %8s  %s" % (100 * c / cyc, e, ("%.0f" % (c / e)) if e else "", name))

    print("\nthe costliest 68k instructions (cycles % of all; their largest categories):")
    names = [c[0] for c in cats]
    k = 0
    for line in open(os.path.join(d, "cpi68k.txt")):
        head, dis = line.rstrip("\n").split(" ; ", 1)
        w = head.split()
        c = float(w[1])
        per = [float(x) for x in w[2:]]
        top = sorted(zip(names, per), key=lambda t: -t[1])[:3]
        print("  %5.1f%%  %8s  %-40s %s" % (100 * c / cyc, w[0], dis[:40],
                                          " ".join("%s %.0f%%" % (nm, 100 * x / c) for nm, x in top if x > 0)))
        k += 1
        if k >= n:
            break


if __name__ == "__main__":
    main()

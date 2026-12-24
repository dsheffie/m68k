#!/usr/bin/env python3
"""vcddiff.py [-x] A.vcd B.vcd [PERIOD FIRST]: the signals that differ between two
simulators' waves, the earliest first, sampled just before each PERIOD (the
clock's; FIRST the first sample).  An X against a value is a difference, marked."""
import re, sys

def load(fn, per, first, unit):
    ids, scope, out, cur, t, nxt = {}, [], {}, {}, 0, first
    names = {}
    f = open(fn)
    for l in f:
        w = l.split()
        if not w:
            continue
        if w[0] == "$timescale":
            s = " ".join(w[1:]) if len(w) > 2 else next(f)
            unit *= {"ps": 1, "ns": 1000}[re.search(r"(ps|ns)", s).group(1)] * int(re.search(r"\d+", s).group(0))
        elif w[0] == "$scope":
            scope.append(w[2])
        elif w[0] == "$upscope":
            scope.pop()
        elif w[0] == "$var":
            n = ".".join(scope + [re.sub(r"\[.*", "", w[4])])
            m = re.search(r"((?:\[\d+\])+)", "".join(w[4:-1]))
            names.setdefault(w[3], []).append((n, int(w[2]), m.group(1) if m else ""))
        elif w[0] == "$enddefinitions":
            break
    snap = []
    for l in f:
        c = l[0]
        if c == "#":
            t = int(l[1:]) * unit
            while t > nxt:
                snap.append((nxt, dict(cur)))
                nxt += per
        elif c in "01xXzZ":
            cur[l[1:].strip()] = c.lower()
        elif c in "bB":
            v, i = l[1:].split()
            cur[i] = v.lower()
    return names, snap

SHOWX = "-x" in sys.argv   # and an X that only might differ
sys.argv = [a for a in sys.argv if a != "-x"]
per = int(sys.argv[3]) if len(sys.argv) > 3 else 10000
# Verilator without --timescale counts the bench's ns as ps
A, B = [load(f, per, int(sys.argv[4]) if len(sys.argv) > 4 else 4000, u) for f, u in zip(sys.argv[1:3], (1000, 1))]
def idx(names):
    d = {}
    for i, ns in names.items():
        for n, w, _ in ns:
            n = re.sub(r"^.*?dut\.", "", n)
            d[n] = None if n in d else (i, w)      # an array's elements share a name: skip
    return {k: v for k, v in d.items() if v}
ia, ib = idx(A[0]), idx(B[0])
both = sorted(set(ia) & set(ib))
def ext(v, w):
    p = "0" if v[0] in "01" else v[0]
    return p * (w - len(v)) + v
bt = dict(B[1])
seen = set()
print("%d signals in both" % len(both))
for t, sa in A[1]:
    sb = bt.get(t)
    if sb is None:
        continue
    for n in both:
        if n in seen:
            continue
        va, vb = sa.get(ia[n][0]), sb.get(ib[n][0])
        if va is None or vb is None:
            continue
        w = max(ia[n][1], ib[n][1])
        va, vb = ext(va, w), ext(vb, w)
        if va != vb:
            k = "x" if re.search("[xz]", va + vb) and all(p == q or p in "xz" or q in "xz" for p, q in zip(va, vb)) else "DIFF"
            if (k == "DIFF") or SHOWX:
                seen.add(n)
                h = lambda v: v if re.search("[xz]", v) else "%x" % int(v, 2)
                print("%d %s %s %s" % (t // per, n, h(va)[-140:], h(vb)[-140:]))

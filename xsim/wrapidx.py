#!/usr/bin/env python3
"""wrapidx.py NETLIST.v: the places sv2v lost an index's wrap.

arr[p + 1'b1] wraps at p's width (an index is self-determined).  When arr is
packed (or sv2v packs it), sv2v writes v[((p + 1'b1) * W) +: W]: the sum is now
done in 32 bits and runs past the end.  Prints every scaled index with a + or -
of a variable that no mask, cast or concatenation closes; each is to be read:
does the source rely on the wrap?"""
import re, sys

seen = {}
for n, l in enumerate(open(sys.argv[1]), 1):
    for m in re.finditer(r"\*\s*\d+\)", l):
        # back to the ( that opens the product
        i, d = m.start() - 1, 0
        while i >= 0:
            c = l[i]
            if c == ")":
                d += 1
            elif c == "(":
                if d == 0:
                    break
                d -= 1
            i -= 1
        e = l[i + 1:m.start()].strip()
        if not re.search(r"[A-Za-z_]", e) or not re.search(r"[+-]", e):
            continue
        # a loop's index, reversed (N - k): not a wrap
        if re.fullmatch(r"\(?\d+ - \(?[a-z]{1,2}\)?\)?", e):
            continue
        seen.setdefault((e, m.group(0)), []).append((n, l.strip()[:110]))
for (e, w), v in sorted(seen.items(), key=lambda kv: kv[1][0][0]):
    print("%6d x%-3d %s %s   | %s" % (v[0][0], len(v), e, w, v[0][1]))
print("%d distinct" % len(seen), file=sys.stderr)

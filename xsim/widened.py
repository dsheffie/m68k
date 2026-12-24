#!/usr/bin/env python3
"""widened.py TREE.json...: sums and differences whose wrap is easy to misread.

The house rule is neither of these; give the narrow result its own variable, of
the width it wraps at, then widen that:
  wraps    a + 3'(x - y), 12'(3'(x - y)): it wraps, then is widened.  sv2v (the
           FPGA's netlist) and XSIM 2025.1 can lose the wrap
  no wrap  int'(x + y), 12'(x + y): the cast widens x and y before the sum
TREE.json is Verilator's --json-only output, which has every width.  Exits 1 if
there are any."""
import json, os, re, sys

ARITH = {"ADD", "SUB", "NEGATE"}
found = set()
wide = set()    # the sums with an operand that was widened for them

def place(n, files):
    f, a, _ = n["loc"].split(",")
    return (files[f], int(a.split(":")[0]), int(a.split(":")[1]))

def cast_sums(text):
    """the (line, column) of each + and - at the top of a size cast"""
    s = re.sub(r"/\*.*?\*/|//[^\n]*", lambda m: re.sub(r"[^\n]", " ", m.group(0)), text, flags=re.S)
    r = {}
    for m in re.finditer(r"(\w+|\))'\(", s):
        if m.group(1) in ("signed", "unsigned"):
            continue
        i, d = m.end(), 1
        while d > 0:
            d += (s[i] in "([{") - (s[i] in ")]}")
            # 64'(64'(x) + 64'(y)), int'(n) - 1: widened by hand, so clear
            if (d == 1) and (s[i] in "+-") and not re.search(r"\b(int|%s)'\($" % re.escape(m.group(1)), s[m.end():i + 1].split("(")[0] + "("):
                r[(s.count("\n", 0, i) + 1, i - s.rfind("\n", 0, i))] = 1
            i += 1
    return r

def walk(n, files, index=False):
    if isinstance(n, list):
        for v in n:
            walk(v, files, index)
        return
    if not isinstance(n, dict):
        return
    if (n.get("type") in ("EXTEND", "EXTENDS")) and not index:
        k = n["lhsp"][0]
        while (k["type"] == "SEL") and (k["lsbp"][0]["type"] == "CONST") and k["lsbp"][0]["name"].endswith("h0"):
            k = k["fromp"][0]   # a cast's truncation
        # {9'd0, x + y} is folded to an extension too, and is fine: its place is the brace's
        if (k["type"] in ARITH) and (n["loc"] == n["lhsp"][0]["loc"]):
            found.add(place(k, files) + ("wraps",))
    if n.get("type") in ("ADD", "SUB"):
        ops = [o[0] for o in (n["lhsp"], n["rhsp"]) if o[0]["type"] != "CONST"]
        if ops and all(o["type"] in ("EXTEND", "EXTENDS") for o in ops):
            wide.add(place(n, files))
    # an index has the width Verilator gave it (a struct's member adds a constant)
    member = index and (n.get("type") == "ADD") and ("CONST" in (n["lhsp"][0]["type"], n["rhsp"][0]["type"]))
    for a, v in n.items():
        if isinstance(v, (list, dict)):
            walk(v, files, (a == "lsbp") or member)

for t in sys.argv[1:]:
    meta = json.load(open(t.replace(".tree.json", ".tree.meta.json")))
    files = {k: v["filename"] for k, v in meta["files"].items()}
    sys.setrecursionlimit(100000)
    walk(json.load(open(t)), files)
src = {}
for f in {w[0] for w in wide}:
    at = cast_sums(open(f).read())
    found |= {w + ("no wrap",) for w in wide if (w[0] == f) and (w[1:] in at)}
for f, l, c, k in sorted(found):
    if f not in src:
        src[f] = open(f).read().split("\n")
    print("%s:%d:%d: %s: %s" % (os.path.basename(f), l, c, k, src[f][l - 1].strip()[:150]))
print("%d sums or differences to give a variable" % len(found))
sys.exit(1 if found else 0)

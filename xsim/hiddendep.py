#!/usr/bin/env python3
"""hiddendep.py FILE.v...: functions that read a module signal that is not an
argument, called from a continuous assignment.

assign w = f(a) is evaluated when a changes, not when f's hidden input does (the
language's rule: an event-driven simulator holds the old value; Verilator and
synthesis see plain logic).  always_comb is fine: it looks into functions."""
import re, sys

for fn in sys.argv[1:]:
    s = re.sub(r"/\*.*?\*/", lambda m: re.sub(r"[^\n]", " ", m.group(0)), open(fn).read(), flags=re.S)
    s = re.sub(r"//[^\n]*", "", s)
    for mod in re.finditer(r"\bmodule\s+(\w+).*?\bendmodule", s, re.S):
        m, at = mod.group(0), mod.start()
        bare = re.sub(r"\bfunction\b.*?\bendfunction", "", m, flags=re.S)
        decl = set()
        for d in re.finditer(r"\b(?:logic|reg|wire|input|output|\w+_t)\b\s*(?:reg|wire|logic|signed)?\s*(?:\[[^;]*?\]\s*)*([A-Za-z_]\w*(?:\s*(?:\[[^\]]*\])*\s*,\s*[A-Za-z_]\w*)*)", bare):
            decl |= set(re.findall(r"[A-Za-z_]\w*", re.sub(r"\[[^\]]*\]", "", d.group(1))))
        hid = {}
        for f in re.finditer(r"\bfunction\b(.*?)\bendfunction", m, re.S):
            b = f.group(1)
            h = re.match(r"[^;(]*?(\w+)\s*[;(]", b)
            if not h:
                continue
            local = set()
            for d in re.finditer(r"\b(?:input|reg|integer|logic|int|bit|\w+_t)\b[^;)]*", b):
                local |= set(re.findall(r"[A-Za-z_]\w*", d.group(0)))
            use = set(re.findall(r"(?<![\w.'`])[A-Za-z_]\w*", b)) & decl
            use -= local | {h.group(1)}
            if use:
                hid[h.group(1)] = use
        for a in re.finditer(r"\b(?:assign\b|wire\b[^;=]*=)[^;]*;", bare):
            for name, use in hid.items():
                if re.search(r"\b%s\s*\(" % name, a.group(0)):
                    lost = {u for u in use if not re.search(r"\b%s\b" % u, a.group(0))}
                    if lost:
                        t = " ".join(a.group(0).split())
                        print("%s %s: %s() hides %s | %s" % (fn, mod.group(1), name, ",".join(sorted(lost)), t[:130]))

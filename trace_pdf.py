#!/usr/bin/env python3
"""Render a gen_html pipetrace (the tableData in an HTML trace) as a vector PDF.

  trace_pdf.py dhry_trace.html dhry_trace.pdf [--dark]

One tall, wide page on a single cycle axis, so time only moves forward as you
scroll down. Each row's label sits just left of its first event and follows
the diagonal of the trace. Cycle numbers repeat every 40 rows. Event letters
and colors match traceTemplate.html.
"""
import argparse, json, re, sys
import matplotlib
matplotlib.use("pdf")
import matplotlib.pyplot as plt
plt.rcParams["text.parse_math"] = False
from matplotlib.patches import Rectangle

EV = {"F": "#4c8dff", "A": "#c678dd", "C": "#e5c07b", "R": "#57c98a", "T": "#56b6c2"}
OTHER = "#7f8aa3"

def load(path):
    s = open(path).read()
    m = re.search(r"var tableData = (\[.*?\])\s*\n;\(function", s, re.S)
    if not m:
        sys.exit("no tableData in " + path)
    return json.loads(re.sub(r"([{,])uops:", r'\1"uops":', m.group(1)))

def render(data, out, dark):
    bg, fg, dim, grid, span = (("#12141a", "#e6e8ee", "#8b93a7", "#232734", "#2c3140") if dark else
                               ("#ffffff", "#1b1f27", "#6b7385", "#e3e6ec", "#c9ced8"))
    macro, mc = ("#ff7b72", "#7fb4ff") if dark else ("#c4302b", "#2f6fd6")
    cyc = [int(c) for m in data for u in m["uops"] for c in u["events"]]
    c0, c1 = min(cyc), max(cyc)
    nrow = sum(1 + len(m["uops"]) for m in data)
    pad = 34.0                          # room for the first rows' labels, in cells
    top = 3                             # legend + title rows
    W, H = pad + (c1 - c0 + 1) + 1, top + nrow + 1
    scale = 0.16                        # inches per cell
    fw, fh = W * scale, H * scale
    fig = plt.figure(figsize=(fw, fh), facecolor=bg)
    ax = fig.add_axes([0, 0, 1, 1])
    ax.set_xlim(0, W); ax.set_ylim(H, 0); ax.axis("off"); ax.set_facecolor(bg)
    fs = 6.5
    X = lambda c: pad + (c - c0)
    ax.text(0.3, 0.6, f"m68k pipeline trace — {len(data)} instructions — cycles {c0}–{c1}",
            color=fg, fontsize=9, va="center", family="monospace")
    lx = 0.3
    for e, name in [("A", "Alloc"), ("C", "Complete"), ("R", "Retire"), ("T", "issue ALU1"),
                    ("S", "other (S issue, Q LSU, H hit, Z stdata, K wake)"), ("F", "Fetch")]:
        ax.add_patch(Rectangle((lx, 1.2), 0.88, 0.84, color=EV.get(e, OTHER), lw=0))
        ax.text(lx + 1.3, 1.65, name, color=dim, fontsize=fs, va="center", family="monospace")
        lx += 3 + len(name) * 0.62
    # gridlines every 10 cycles over the whole page; numbers every 40 rows
    for c in range(c0, c1 + 1, 10):
        ax.plot([X(c), X(c)], [top, H], color=grid, lw=0.3, zorder=0)
    y = top
    for i, m in enumerate(data):
        if i % 12 == 0:
            mcyc = [int(c) for u in m["uops"] for c in u["events"]]
            lo = max(c0, min(mcyc) - 15)
            for c in range(c0 + ((lo - c0 + 9) // 10) * 10, min(c1, lo + 80) + 1, 10):
                ax.text(X(c), y + 0.5, str(c), color=dim, fontsize=fs - 1.5, ha="center",
                        va="center", family="monospace", alpha=0.8,
                        bbox=dict(fc=bg, ec="none", pad=0.5))
            y += 1
        mcyc = [int(c) for u in m["uops"] for c in u["events"]]
        f, l = min(mcyc), max(mcyc)
        ax.plot([X(f) - 26, X(l) + 1], [y, y], color=grid, lw=0.4)
        ax.text(X(f) - 0.4, y + 0.5, f"{m['pc'][-8:]}  {m['str']}", color=macro, fontsize=fs,
                ha="right", va="center", family="monospace", fontweight="bold",
                style="italic" if m.get("faulted") else "normal")
        ax.add_patch(Rectangle((X(f), y + 0.35), l - f + 1, 0.3, color=macro, alpha=0.45, lw=0))
        y += 1
        for u in m["uops"]:
            ev = {int(c): e for c, e in u["events"].items()}
            uf, ul = min(ev), max(ev)
            lab = (f"{u['pc'][-8:]} " if u.get("mc") else "") + u["str"]
            ax.text(X(uf) - 0.4, y + 0.5, lab, color=mc if u.get("mc") else fg, fontsize=fs,
                    ha="right", va="center", family="monospace")
            if ul > uf:
                ax.add_patch(Rectangle((X(uf) + 0.5, y + 0.45), ul - uf, 0.1, color=span, lw=0))
            for c, e in ev.items():
                ax.add_patch(Rectangle((X(c) + 0.06, y + 0.08), 0.88, 0.84,
                                       color=EV.get(e, OTHER), lw=0))
                ax.text(X(c) + 0.5, y + 0.52, e, color="#12141a", fontsize=fs - 1,
                        ha="center", va="center", family="monospace", fontweight="bold")
            if u.get("faulted"):
                ax.plot([X(uf) - 20, X(uf) - 0.4], [y + 0.85, y + 0.85], color=macro, lw=0.6, ls=":")
            y += 1
    # trim the unused bottom (the ruler rows were not in the initial count)
    ax.set_ylim(y + 1, 0)
    fig.set_size_inches(fw, (y + 1) * scale)
    fig.savefig(out, facecolor=bg)
    plt.close(fig)

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("html"); ap.add_argument("pdf")
    ap.add_argument("--dark", action="store_true")
    a = ap.parse_args()
    data = load(a.html)
    render(data, a.pdf, a.dark)
    print(f"{len(data)} instructions -> {a.pdf}")

if __name__ == "__main__":
    main()

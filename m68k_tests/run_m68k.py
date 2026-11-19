#!/usr/bin/env python3
"""Run the --m68k tests on ooo_core: the C++ 68k front end (fe_cxx.sv,
fe68k.cc) feeding the core, checked against q800sim's 68040 (top.cc).

usage: run_m68k.py [-j N] [--seeds A:B] [--n N] [--cf] [--no-mc] [--s4] [--s5] [--no-directed] [--no-random]
                   [--args "ooo_core options"] [directed test names: only these]

  directed   m68k_tests/directed.py (hand-encoded with m68kasm.py), and
             fe68k_unit (the front end alone: make m68k_tests/fe68k_unit)
  random     m68k_gen (make m68k_gen): seeds A..B-1, N random straight-line
             instructions each (default 0:16, 5000); with --cf, programs with
             control flow (m68k_gen --cf: N instructions executed), named
             cf_<seed>; --no-mc: no millicode instructions (m68k_gen
             --no-mc: the S3 programs); --s4: the S4 programs (m68k_gen
             --s4: no MOVEM, no long flow; byte-identical to S4's); --s5:
             the S5 programs (m68k_gen --s5: no exceptions, no user state;
             byte-identical to S5's).  The default (S6) programs take
             exceptions (a vector table at 0, handlers, user-state
             segments) and stay safe under --args "--irq-every N"

A test passes when the run ends as expected with a clean co-sim: "M68K END:
halt" (every instruction checked, the reference at the end opword, memory
equal), or for a test expecting it "M68K NOT IN SLICE".  --args adds ooo_core
options to every run (e.g. --xflush-every 97: external flushes, each a
restart of the front end).  Logs are in
m68k_tests/out/<test>/log.  The random programs' coverage (mnemonics,
operand classes) and the generator's rejections and flow-vs-68040
disagreements are summed at the end.
"""
import collections
import concurrent.futures
import os
import re
import subprocess
import sys

EXTRA_ARGS = []
HERE = os.path.dirname(os.path.abspath(__file__))
TOP = os.path.join(HERE, "..")
CORE = os.path.join(TOP, "ooo_core")
GEN = os.path.join(TOP, "m68k_gen")
OUT = os.environ.get("M68K_OUT", os.path.join(HERE, "out"))   # (M68K_OUT: a campaign of its own)
sys.path.insert(0, HERE)
import directed  # noqa: E402
import m68kasm  # noqa: E402


BP_RE = (r"^M68K BP: (\d+) branches retired, (\d+) mispredicted.*?: cond (\d+)/(\d+) .*?"
         r"uncond (\d+)/(\d+) .*?call (\d+)/(\d+) .*?ret (\d+)/(\d+) .*?ind (\d+)/(\d+)")
BP_KEYS = ["n", "mis", "cond_mis", "cond", "uncond_mis", "uncond", "call_mis", "call", "ret_mis", "ret",
           "ind_mis", "ind"]


MC_RE = (r"millicode: (\d+) instructions entered, (\d+) uops, (\d+) restarts into a routine, (\d+) branches retired, "
         r"(\d+) mispredicted: mc_cond (\d+)/(\d+) mc_uncond (\d+)/(\d+) mc_call (\d+)/(\d+) mc_ret (\d+)/(\d+) "
         r"mc_ind (\d+)/(\d+) mc_exit (\d+)/(\d+)")
MC_KEYS = ["mc_insns", "mc_uops", "mc_restarts", "mc_n", "mc_mis", "mc_cond_mis", "mc_cond", "mc_uncond_mis",
           "mc_uncond", "mc_call_mis", "mc_call", "mc_ret_mis", "mc_ret", "mc_ind_mis", "mc_ind", "mc_exit_mis",
           "mc_exit"]


LONG_RE = (r"^M68K LONG: (\d+) long-flow instructions retired, (\d+) restarted after part of one retired, "
           r"(\d+) point-of-no-return probes")
LONG_KEYS = ["long_insns", "long_restarts", "pnr_probes"]
FE_LONG_RE = r"long flows: (\d+) instructions as (\d+) ICQ instructions, (\d+) movem"
FE_LONG_KEYS = ["fe_long", "fe_long_icq", "fe_movem"]
# S6: the front end's exceptions and L1I / predecode counts (M68K BP line), and
# top.cc's interrupt line
EXC_RE = (r"exceptions: (\d+) at decode, (\d+) gfault, (\d+) assists, (\d+) interrupts entered, (\d+) acknowledged, "
          r"(\d+) I-cache invalidates(?:, (\d+) cycles an interrupt waited)?")
EXC_KEYS = ["exc_decode", "exc_gfault", "assists", "irqs_entered", "irq_acks", "ic_invals", "irq_waits"]
L1I_RE = (r"l1i: (\d+) hits, (\d+) misses, (\d+) fills, (\d+) evictions, (\d+) lines invalidated; predecode: (\d+) agreed, "
          r"(\d+) incomplete, (\d+) mismatched, (\d+) fetch predictions")
L1I_KEYS = ["l1i_hits", "l1i_misses", "l1i_fills", "l1i_evictions", "l1i_inv_lines", "pd_dec_ok", "pd_dec_inc",
            "pd_mismatch", "pd_fetch_preds"]
IRQ_RE = r"^M68K IRQ: (\d+) interrupt requests raised, (\d+) taken, (\d+) acknowledged"
IRQ_KEYS = ["irqs_raised", "irqs_taken", "irqs_acked"]


def bp_counts(text):
    """the M68K BP line's counts (the 68k branches, then millicode's: S4; the
    front end's long flows: S5), and the M68K LONG line's (S5), or {}"""
    m = re.search(BP_RE, text, re.M)
    out = dict(zip(BP_KEYS, map(int, m.groups()))) if m else {}
    m = re.search(MC_RE, text, re.M)
    if m:
        out.update(zip(MC_KEYS, map(int, m.groups())))
    m = re.search(FE_LONG_RE, text, re.M)
    if m:
        out.update(zip(FE_LONG_KEYS, map(int, m.groups())))
    m = re.search(LONG_RE, text, re.M)
    if m:
        out.update(zip(LONG_KEYS, map(int, m.groups())))
    for rx, keys in ((EXC_RE, EXC_KEYS), (L1I_RE, L1I_KEYS), (IRQ_RE, IRQ_KEYS)):
        m = re.search(rx, text, re.M)
        if m:
            out.update(zip(keys, (int(g or 0) for g in m.groups())))
    return out


def expect_ok(got, v):
    """an expected count: exact, or (">=", k)"""
    if isinstance(v, tuple):
        return got is not None and got >= v[1]
    return got == v


def check(name, img, want, maxcycle=50000000, expect=None):
    wd = os.path.dirname(img)
    log = os.path.join(wd, "log")
    expect = dict(expect or {})
    args = expect.pop("_args", "").split()
    # a test's own options win over --args's (ooo_core takes each once)
    extra, i = [], 0
    while i < len(EXTRA_ARGS):
        if EXTRA_ARGS[i] in args:
            i += 2 if i + 1 < len(EXTRA_ARGS) and not EXTRA_ARGS[i + 1].startswith("-") else 1
            continue
        extra.append(EXTRA_ARGS[i])
        i += 1
    with open(log, "w") as f:
        rc = subprocess.call([CORE, "--m68k", "-f", img, "--maxcycle", str(maxcycle)] + extra + args, cwd=wd,
                             stdout=f, stderr=subprocess.STDOUT)
    text = open(log, errors="replace").read()
    end = re.search(r"^M68K END: halt at pc ([0-9a-f]+), (\d+) instructions checked", text, re.M)
    nis = re.search(r"^M68K NOT IN SLICE: (.*), (\d+) instructions checked", text, re.M)
    cyc = re.search(r"^total_cycle\s*=\s*(\d+)", text, re.M)
    # (S7: the core's debug invariants -- free list, allocation, PRF banks, the
    # folded base updates -- count as failures too)
    bad = [l for l in text.splitlines()
           if re.search(r"FAIL|MISMATCH|DESYNC|no retire|FLOW|Assertion|\[FREEQ\]|\[DBLALLOC\]|\[DBLFREE\]|"
                        r"\[RF-BANK\]|BWB CHECK", l)]
    if bad:
        return name, False, "rc %d: %s" % (rc, bad[0]), 0
    if want == "halt" and end and expect:
        got = bp_counts(text)
        off = ["%s %s (expected %s)" % (k, got.get(k), v) for k, v in expect.items() if not expect_ok(got.get(k), v)]
        if off:
            return name, False, "predictor: " + ", ".join(off), 0
    if want == "halt" and end:
        return name, True, "halt at %s, %s instructions checked, %s cycles" % (
            end.group(1), end.group(2), cyc.group(1) if cyc else "?"), int(end.group(2))
    if want == "not in slice" and nis:
        return name, True, "not in slice: %s, %s instructions checked" % (nis.group(1), nis.group(2)), int(nis.group(2))
    if nis:
        return name, False, "not in slice: " + nis.group(1), 0
    return name, False, "rc %d: no clean end" % rc, 0


def run_unit():
    """fe68k_unit (make m68k_tests/fe68k_unit): the front end alone, for the
    paths the core does not reach (a queue clear with no restart)"""
    exe = os.path.join(HERE, "fe68k_unit")
    if not os.path.exists(exe):
        return "fe68k_unit", False, "not built (make m68k_tests/fe68k_unit)", 0
    r = subprocess.run([exe], capture_output=True, text=True)
    bad = [l for l in r.stdout.splitlines() if l.startswith("FAIL")]
    return "fe68k_unit", r.returncode == 0, (bad[0] if bad else r.stdout.strip().splitlines()[-1]), 0


def run_directed(name):
    want, fn = directed.TESTS[name][:2]
    expect = directed.TESTS[name][2] if len(directed.TESTS[name]) > 2 else None
    wd = os.path.join(OUT, name)
    os.makedirs(wd, exist_ok=True)
    img = os.path.join(wd, name + ".hex")
    with open(img, "w") as f:
        f.write(m68kasm.image(fn(), data=directed.data()))
    return check(name, img, want, expect=expect)


CF = False
NO_MC = False
S4 = False
S5 = False


def rand_name(seed):
    return ("cf_%d" if CF else "rand_%d") % seed


def run_random(seed, n):
    name = rand_name(seed)
    wd = os.path.join(OUT, name)
    os.makedirs(wd, exist_ok=True)
    img = os.path.join(wd, name + ".hex")
    st = os.path.join(wd, "stats")
    r = subprocess.run([GEN] + (["--cf"] if CF else []) + (["--no-mc"] if NO_MC else []) + (["--s4"] if S4 else []) + (["--s5"] if S5 else []) +
                       ["--seed", str(seed), "--n", str(n), "-o", img, "--stats", st],
                       capture_output=True, text=True)
    if r.returncode != 0:
        return name, False, "m68k_gen failed: " + (r.stderr or r.stdout).strip()[-200:], 0
    return check(name, img, "halt")


def mc_names():
    """millicode routine names by entry offset, from the uisa tree's map
    (UISA_DIR, as the Makefile's)"""
    p = os.path.join(os.environ.get("UISA_DIR", os.path.join(TOP, "..", "uisa")), "build", "uisa_millicode.map")
    out = {}
    if os.path.exists(p):
        for line in open(p):
            w = line.split()
            if len(w) == 2 and int(w[0], 16) not in out:
                out[int(w[0], 16)] = w[1]
    return out


def main():
    global CF, NO_MC, S4, S5
    args = sys.argv[1:]
    jobs = os.cpu_count() or 4
    seeds = (0, 16)
    n = 5000
    do_dir = do_rand = True
    only = []
    while args:
        a = args.pop(0)
        if a == "-j":
            jobs = int(args.pop(0))
        elif a == "--seeds":
            lo, hi = args.pop(0).split(":")
            seeds = (int(lo), int(hi))
        elif a == "--n":
            n = int(args.pop(0))
        elif a == "--cf":
            CF = True
        elif a == "--no-mc":
            NO_MC = True
        elif a == "--s4":
            S4 = True
        elif a == "--s5":
            S5 = True
        elif a == "--no-directed":
            do_dir = False
        elif a == "--no-random":
            do_rand = False
        elif a == "--args":
            EXTRA_ARGS.extend(args.pop(0).split())
        elif not a.startswith("-"):
            only.append(a)
        else:
            print(__doc__)
            sys.exit(2)
    fails = 0
    results = []
    with concurrent.futures.ThreadPoolExecutor(max_workers=jobs) as ex:
        futs = []
        if do_dir:
            futs += [ex.submit(run_directed, t) for t in directed.TESTS if not only or t in only]
            futs += [ex.submit(run_unit)] if not only else []
        if do_rand:
            futs += [ex.submit(run_random, s, n) for s in range(*seeds)]
        for fu in futs:
            name, ok, why, ninsn = fu.result()
            results.append((name, ok, ninsn))
            print("%-4s %-14s %s" % ("PASS" if ok else "FAIL", name, why), flush=True)
            fails += not ok
    if do_rand:
        mn, ea, rej, dis, br, con, mcg, mvm, lng, exc = (collections.Counter() for _ in range(10))
        total = 0
        for s in range(*seeds):
            p = os.path.join(OUT, rand_name(s), "stats")
            if not os.path.exists(p):
                continue
            for line in open(p):
                w = line.split()
                if w[0] == "instructions":
                    total += int(w[1])
                elif w[0] == "mnem":
                    # "(bad:xxxx)": capstone cannot disassemble it (a static bit op
                    # whose bit-number word has a nonzero high byte)
                    mn["(bad)" if w[1].startswith("(bad") else w[1]] += int(w[2])
                elif w[0] == "ea":
                    ea[w[1]] += int(w[2])
                elif w[0] == "reject":
                    rej[" ".join(w[2:])] += int(w[1])
                elif w[0] == "branch":
                    br[" ".join(w[2:])] += int(w[1])
                elif w[0] == "construct":
                    con[" ".join(w[2:])] += int(w[1])
                elif w[0] == "millicode":
                    mcg[w[2]] += int(w[1])
                elif w[0] == "movem":
                    mvm[" ".join(w[2:])] += int(w[1])
                elif w[0] == "longflow":
                    lng[" ".join(w[2:])] += int(w[1])
                elif w[0] == "exception":
                    exc[" ".join(w[2:])] += int(w[1])
                elif w[0] == "disagree":
                    dis[" ".join(w[2:]).split(" e.g. ")[0]] += int(w[1])
        pre = rand_name(0)[:-1]
        okr = sum(1 for (nm, ok, _) in results if nm.startswith(pre) and ok)
        nr = sum(1 for (nm, _, _) in results if nm.startswith(pre))
        print("random: %d of %d seeds clean, %d random instructions generated (%d checked in clean runs)" %
              (okr, nr, total, sum(k for (nm, ok, k) in results if nm.startswith(pre) and ok)))
        if br:
            print("branches executed: %s" % " ".join("%s:%d" % kv for kv in sorted(br.items())))
            print("constructs: %s" % " ".join("%s:%d" % (k.replace(" ", "_"), v) for k, v in sorted(con.items())))
        bp = collections.Counter()
        mci, mcu = collections.Counter(), collections.Counter()
        for (nm, ok, _) in results:
            # a seed whose generation failed has no log: its FAIL line says why
            lp = os.path.join(OUT, nm, "log")
            if not nm.startswith(pre) or not os.path.exists(lp):
                continue
            text = open(lp, errors="replace").read()
            for k, v in bp_counts(text).items():
                bp[k] += v
            if ok:
                for m in re.finditer(r"^M68K MC: entry ([0-9a-f]+) instructions (\d+) uops (\d+)", text, re.M):
                    mci[m.group(1)] += int(m.group(2))
                    mcu[m.group(1)] += int(m.group(3))
        if bp["n"]:
            print("predictor: %d branches retired, %d mispredicted (%.2f%% right); %s" % (
                bp["n"], bp["mis"], 100.0 * (bp["n"] - bp["mis"]) / bp["n"],
                " ".join("%s %d/%d (%.1f%%)" % (c, bp[c + "_mis"], bp[c], 100.0 * (bp[c] - bp[c + "_mis"]) / max(1, bp[c]))
                         for c in ("cond", "uncond", "call", "ret", "ind"))))
        if mci or mcg:
            names = mc_names()
            print("millicode retired (clean runs): %d instructions, %d millicode uops" % (sum(mci.values()), sum(mcu.values())))
            for e in sorted(set(mci) | set(mcg), key=lambda x: int(x, 16)):
                print("  %-12s entry %4s: generated %6d, retired %6d instructions, %8d uops" % (
                    names.get(int(e, 16), "?"), e, mcg[e], mci[e], mcu[e]))
        if mvm:
            # S5: MOVEM coverage (generated: --cf counts rolled-back attempts too)
            tot = sum(mvm.values())
            by = collections.defaultdict(collections.Counter)
            for k, v in mvm.items():
                f = k.split()
                by["direction.size"][f[0]] += v
                by["mode"][f[1]] += v
                by["mask"][f[2]] += v
                by["base in list"]["yes" if "base-in-list" in f else "no"] += v
                by["direction.size mode"][f[0] + " " + f[1]] += v
            print("movem generated: %d" % tot)
            for t in ("direction.size", "mode", "mask", "base in list"):
                print("  %-15s %s" % (t, " ".join("%s:%d" % kv for kv in sorted(by[t].items()))))
            print("  forms (%d): %s" % (len(by["direction.size mode"]),
                                              " ".join("%s:%d" % (k.replace(" ", "_"), v)
                                                       for k, v in sorted(by["direction.size mode"].items()))))
        if exc:
            print("exceptions generated (%d): %s" % (sum(exc.values()), "; ".join("%s %d" % kv for kv in sorted(exc.items()))))
        if lng:
            print("long flows (instructions of more than one ICQ instruction): %s" % "; ".join(
                "%s %d" % kv for kv in sorted(lng.items())))
        lr = collections.Counter()
        for (nm, ok, _) in results:
            lp = os.path.join(OUT, nm, "log")
            if nm.startswith(pre) and ok and os.path.exists(lp):
                for k, v in bp_counts(open(lp, errors="replace").read()).items():
                    if k in LONG_KEYS or k in FE_LONG_KEYS:
                        lr[k] += v
        s6r = collections.Counter()
        for (nm, ok, _) in results:
            lp = os.path.join(OUT, nm, "log")
            if nm.startswith(pre) and ok and os.path.exists(lp):
                for k, v in bp_counts(open(lp, errors="replace").read()).items():
                    if k in EXC_KEYS or k in IRQ_KEYS or k in L1I_KEYS:
                        s6r[k] += v
        if s6r:
            print("S6 (clean runs): %s" % " ".join("%s:%d" % kv for kv in sorted(s6r.items())))
        if lr:
            print("long flows retired (clean runs): %d instructions (%d restarted after part retired), %d PNR probes; "
                  "front end: %d long instructions as %d ICQ instructions, %d MOVEM decoded" % (
                      lr["long_insns"], lr["long_restarts"], lr["pnr_probes"], lr["fe_long"], lr["fe_long_icq"],
                      lr["fe_movem"]))
        print("mnemonics (%d): %s" % (len(mn), " ".join("%s:%d" % kv for kv in sorted(mn.items()))))
        print("operands: %s" % " ".join("%s:%d" % kv for kv in sorted(ea.items())))
        print("generator rejections: %s" % "; ".join("%s %d" % (k, v) for k, v in rej.most_common()))
        if dis:
            print("flow vs 68040 disagreements (excluded): %s" % "; ".join("%s %d" % (k, v) for k, v in dis.most_common()))
    print("%d tests, %d failed" % (len(results), fails))
    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()

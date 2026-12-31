#!/usr/bin/env python3
"""Run the --m68k tests on ooo_core: the C++ 68k front end (fe.sv,
fe68k.cc) feeding the core, checked against q800sim's 68040 (top.cc).

usage: run_m68k.py [-j N] [--seeds A:B] [--n N] [--cf] [--no-mc] [--s4] [--s5] [--mmu] [--afault] [--itlb] [--no-directed] [--no-random]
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
             segments) and stay safe under --args "--irq-every N"; --mmu
             (W4): m68k_gen --mmu, an MMU prologue (identity-mapped tables,
             4K or 8K pages by seed, TC.E = 1): the data accesses run
             translated (named mmu_<seed> / mmucf_<seed>); --afault (W5):
             m68k_gen --afault, --mmu with pages broken now and then and an
             access-fault handler that maps them back (named afault_<seed> /
             afaultcf_<seed>); --unc (B0): m68k_gen --unc (with --mmu or
             --afault): one page in four noncachable (CM 1x), so flows make
             uncached accesses and run serialized (named uncmmu_<seed>,
             uncafault_<seed>, ...); --misalign (MA): m68k_gen
             --misalign (with any of the above): misaligned addresses
             (odd, 2 mod 4, at a line's or a page's end), each access re-run
             with byte pieces (named mis<...>_<seed>, e.g. misrand_1,
             miscf_1, misafault_1)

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
CORE = os.environ.get("OOO_CORE", os.path.join(TOP, "ooo_core"))   # (OOO_CORE / M68K_GEN: other binaries)
GEN = os.environ.get("M68K_GEN", os.path.join(TOP, "m68k_gen"))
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
# S6: the front end's exceptions and L1I counts (M68K BP line), and
# top.cc's interrupt line
EXC_RE = (r"exceptions: (\d+) at decode, (\d+) gfault, (\d+) assists, (\d+) interrupts entered, (\d+) acknowledged, "
          r"(\d+) I-cache invalidates(?:, (\d+) cycles an interrupt waited)?")
EXC_KEYS = ["exc_decode", "exc_gfault", "assists", "irqs_entered", "irq_acks", "ic_invals", "irq_waits"]
L1I_RE = r"l1i: (\d+) hits, (\d+) misses, (\d+) fills, (\d+) evictions, (\d+) lines invalidated"
L1I_KEYS = ["l1i_hits", "l1i_misses", "l1i_fills", "l1i_evictions", "l1i_inv_lines"]
IRQ_RE = r"^M68K IRQ: (\d+) interrupt requests raised, (\d+) taken, (\d+) acknowledged"
IRQ_KEYS = ["irqs_raised", "irqs_taken", "irqs_acked"]
# W5: the front end's access-fault assists (M68K BP line)
ACC_RE = r"access faults: (\d+) entered, (\d+) in millicode, (\d+) double"
ACC_KEYS = ["acc_faults", "acc_faults_mc", "acc_double"]
# W1-W4: the 68040 MMU's counts (top.cc's M68K MMU line)
MMU_RE = (r"^M68K MMU: (\d+) reference table-walk writes, (\d+) walker U/M mirrors, (\d+) ATC fills checked, "
          r"(\d+) mismatched, (\d+) ATC flushes, (\d+) walks, \d+ ISS walk writes"
          r"(?:, (\d+) fill walks' U/M checked, (\d+) mismatched)?(?:, (\d+) stale)?")
# B0: the serialized re-runs of flows with uncached accesses and the test
# device's bus accesses (top.cc's M68K UNCACHED line)
UNC_RE = (r"^M68K UNCACHED: (\d+) serialized re-runs \((\d+) in millicode\), test device (\d+) bus reads / (\d+) writes "
          r"\(reference (\d+) reads / (\d+) writes\)")
# B2: the Quadra 800 board's device accesses (top.cc's M68K Q800 line)
Q8_RE = r"^M68K Q800: (\d+) device reads replayed, (\d+) device writes compared, reference at instruction \d+, (\d+) read bus errors"
Q8_KEYS = ["q8_reads", "q8_writes", "q8_buserrs"]
UNC_KEYS = ["reruns", "reruns_mc", "dev_reads", "dev_writes", "ref_dev_reads", "ref_dev_writes"]
DEV_KEYS = ["dev_reads", "dev_writes"]
# MA: misaligned-access re-runs (top.cc's M68K MISALIGN line)
MIS_RE = (r"^M68K MISALIGN: (\d+) misaligned re-runs \((\d+) in millicode, (\d+) across a line, (\d+) across a page\), "
          r"(\d+) instructions split, (\d+) millicode words split, (\d+) byte pieces, (\d+) stops, (\d+) device accesses"
          r" as byte pieces, (\d+) line crossers")
MIS_KEYS = ["mis_reruns", "mis_reruns_mc", "mis_line", "mis_page", "mis_insns", "mis_mc_words", "mis_pieces", "mis_stops",
            "mis_dev_split", "mis_xpass"]
# W6: the front end's ITLB (top.cc's M68K ITLB line)
# B5: the Q800 RUN line's STOPs (reference steps left stopped) and idle warps
STOP_RE = r"^M68K Q800 RUN: .*, (\d+) stops \((\d+) idle warps\)"
STOP_KEYS = ["q8_stops", "q8_warps"]
# RESET: the reset output's pulses (top.cc's M68K RSTO line)
RSTO_RE = r"^M68K RSTO: (\d+) pulses, (\d+) short of 512, (\d+) to (\d+) cycles"
RSTO_KEYS = ["rsto_n", "rsto_short", "rsto_min", "rsto_max"]
FE_STOP_RE = r"stop: (\d+) decoded, (\d+) woken by an interrupt, (\d+) started stopped"
FE_STOP_KEYS = ["stops_dec", "stop_wakes", "stop_resets"]
# U1 / U2 (FE68K.md "Uncached instructions in millicode"): the front end's B0
# re-runs, uncached-predictor writes and uncached routines entered
FE_UNC_RE = r"uncached: (\d+) re-runs, (\d+) predictor writes, (\d+) routines"
FE_UNC_KEYS = ["unc_reruns", "unc_trains", "unc_routines"]
ITLB_RE = (r"^M68K ITLB: (\d+) block translations hit, (\d+) untranslated \(ITT / TC.E clear\), (\d+) misses, "
           r"(\d+) walks \((\d+) faulted\), (\d+) fills, (\d+) flushes, (\d+) fetch cycles held for a gsr write, "
           r"(\d+) fetch faults")
ITLB_KEYS = ["itlb_hits", "itlb_untranslated", "itlb_misses", "itlb_walks", "itlb_walk_faults", "itlb_fills",
             "itlb_flushes", "ifetch_holds", "ifetch_faults"]
# the read-ahead windows' line (fe.sv): the takes that had one, and the
# length loop's stops (a wrong window is an "FE WINDOW FAIL")
DET_RE = r"^FE WINDOW: takes (\d+) read ahead, .*stops: (\d+) cut, (\d+) fault, (\d+) odd"
DET_KEYS = ["det_n", "det_cut", "det_fault", "det_odd"]
MMU_KEYS = ["ref_walk_writes", "walk_sets", "atc_fills", "atc_bad", "atc_flushes", "walks", "um_checked", "um_bad",
            "um_stale"]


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
    for rx, keys in ((EXC_RE, EXC_KEYS), (L1I_RE, L1I_KEYS), (IRQ_RE, IRQ_KEYS), (MMU_RE, MMU_KEYS),
                     (ACC_RE, ACC_KEYS), (UNC_RE, UNC_KEYS), (Q8_RE, Q8_KEYS), (MIS_RE, MIS_KEYS),
                     (ITLB_RE, ITLB_KEYS), (STOP_RE, STOP_KEYS), (RSTO_RE, RSTO_KEYS), (FE_STOP_RE, FE_STOP_KEYS),
                     (FE_UNC_RE, FE_UNC_KEYS)):
        m = re.search(rx, text, re.M)
        if m:
            out.update(zip(keys, (int(g or 0) for g in m.groups())))
    return out


def expect_ok(got, v):
    """an expected count: exact, or (">=", k), or ("<=", k)"""
    if isinstance(v, tuple):
        if v[0] == "<=":
            return got is not None and got <= v[1]
        return got is not None and got >= v[1]
    return got == v


def check(name, img, want, maxcycle=50000000, expect=None):
    wd = os.path.dirname(img)
    log = os.path.join(wd, "log")
    expect = dict(expect or {})
    args = [a.replace("\x00", " ") for a in expect.pop("_args", "").split()]
    # (B3: the console output (--console-out) must match this regex)
    console_re = expect.pop("_console", None)
    q8sim = expect.pop("_q800sim", None)
    # a test's own options win over --args's (ooo_core takes each once)
    # (options are compared by name, never their values: --args "--mc-start 3"
    # with a test's --irq-level 3 keeps the 3; a value may be negative, -1)
    def is_opt(a):
        return a.startswith("-") and not re.match(r"-\d", a)
    own = {a for a in args if is_opt(a)}
    extra, i = [], 0
    while i < len(EXTRA_ARGS):
        n = 2 if is_opt(EXTRA_ARGS[i]) and i + 1 < len(EXTRA_ARGS) and not is_opt(EXTRA_ARGS[i + 1]) else 1
        if EXTRA_ARGS[i] not in own:
            extra += EXTRA_ARGS[i:i + n]
        i += n
    # (B1: an ELF is a --q800 kernel: the board's direct boot, no -f; B8:
    # _load, a --q800-restore)
    load = expect.pop("_load", None) or (["--q800", "--kernel", img] if img.endswith(".elf") else ["-f", img])
    with open(log, "w") as f:
        rc = subprocess.call([CORE, "--m68k"] + load + ["--maxcycle", str(maxcycle)] + extra + args, cwd=wd,
                             stdout=f, stderr=subprocess.STDOUT)
    text = open(log, errors="replace").read()
    if want == "desync":
        # (a test the checker must fail: a device desync, e.g. --replay-skip)
        ok = re.search(r"^M68K DEVICE DESYNC|^M68K MISMATCH", text, re.M) is not None
        return name, ok, "caught: %s" % (re.search(r"^M68K (DEVICE DESYNC|MISMATCH).*$", text, re.M).group(0)[:150]
                                         if ok else "not caught (rc %d)" % rc), 0
    end = re.search(r"^M68K END: halt at pc ([0-9a-f]+), (\d+) instructions checked", text, re.M)
    nis = re.search(r"^M68K NOT IN SLICE: (.*), (\d+) instructions checked", text, re.M)
    cyc = re.search(r"^total_cycle\s*=\s*(\d+)", text, re.M)
    # (S7: the core's debug invariants -- free list, allocation, PRF banks, the
    # folded base updates -- count as failures too; S8: the operand checks and
    # ALU1's: [ALU1SEL] [ALU1PORT] [ALU1ICC] [ALU1CHK] [ALU1CMPL])
    bad = [l for l in text.splitlines()
           if re.search(r"FAIL|MISMATCH|DESYNC|no retire|FLOW|Assertion|\[FREEQ\]|\[DBLALLOC\]|\[DBLFREE\]|"
                        r"\[RF-BANK\]|BWB CHECK|\[VALCHK\]|\[RDAGREE\]|\[ALU1[A-Z]+\]|^M68K CPUSH:", l)]
    if bad:
        return name, False, "rc %d: %s" % (rc, bad[0]), 0
    # (the detector's counts and the test device's are the RTL's: checked in
    # every build)
    det = {k: v for k, v in expect.items() if k in DET_KEYS + DEV_KEYS}
    expect = {k: v for k, v in expect.items() if k not in det}
    m = re.search(DET_RE, text, re.M)
    got = dict(zip(DET_KEYS, map(int, m.groups()))) if m else {}
    m = re.search(UNC_RE, text, re.M)
    got.update(zip(UNC_KEYS, map(int, m.groups())) if m else {})
    off = ["%s %s (expected %s)" % (k, got.get(k), v) for k, v in det.items() if not expect_ok(got.get(k), v)]
    if off:
        return name, False, "RTL counts: " + ", ".join(off), 0
    # (W0: an RTL-only build has no C++ model, so none of its counts: the
    # retire check and the halt are the test)
    rtl_only = re.search(r"^M68K FE RTL-ONLY", text, re.M) is not None
    if want == "halt" and end and expect and not rtl_only:
        got = bp_counts(text)
        off = ["%s %s (expected %s)" % (k, got.get(k), v) for k, v in expect.items() if not expect_ok(got.get(k), v)]
        if off:
            return name, False, "predictor: " + ", ".join(off), 0
    if want == "halt" and end and console_re is not None:
        con = open(os.path.join(wd, "console.txt"), "rb").read().decode("latin-1")
        if re.search(console_re, con) is None:
            return name, False, "console: %r does not match %r" % (con[-80:], console_re), 0
        if q8sim is not None:
            # B4: the same ELF (and script) on q800sim: the regex's groups
            # must be q800sim's
            ok, why = q800sim_compare(name, img, wd, q8sim, con)
            if not ok:
                return name, False, why, 0
    if want == "halt" and end:
        return name, True, "halt at %s, %s instructions checked, %s cycles" % (
            end.group(1), end.group(2), cyc.group(1) if cyc else "?"), int(end.group(2))
    if want == "not in slice" and nis:
        return name, True, "not in slice: %s, %s instructions checked" % (nis.group(1), nis.group(2)), int(nis.group(2))
    if nis:
        return name, False, "not in slice: " + nis.group(1), 0
    return name, False, "rc %d: no clean end" % rc, 0


Q800SIM = os.environ.get("Q800SIM", os.path.join(TOP, "..", "q800sim", "q800sim"))


def q800sim_compare(name, img, wd, spec, con):
    """B4: run the test's ELF on q800sim (its direct boot, the same
    --console-script with 'quit' appended, -m spec["max"]) and compare the
    groups of spec["re"] in both consoles"""
    script = os.path.join(wd, "q800sim.script")
    with open(script, "w") as f:
        if os.path.exists(os.path.join(wd, "script")):
            f.write(open(os.path.join(wd, "script")).read())
        f.write("expect %s\nquit\n" % spec["until"])
    rd = os.path.join(wd, "initrd")
    cmd = [Q800SIM, "--kernel", img, "--ram", str(directed.Q8_RAM_MB), "--rtc", str(0xd8000000), "--quiet-buserr",
           "--console-script", script, "-m", str(spec.get("max", 50000000))]
    if os.path.exists(rd):
        cmd += ["--initrd", rd, "--append", directed.Q8_APPEND]
    if os.path.exists(os.path.join(wd, "disk_q8.img")):
        cmd += ["--scsi-disk", "0:" + os.path.join(wd, "disk_q8.img")]
    r = subprocess.run(cmd, capture_output=True, cwd=wd)
    q8 = r.stdout.decode("latin-1")
    with open(os.path.join(wd, "q800sim.out"), "w") as f:
        f.write(q8 + "\n---- stderr\n" + r.stderr.decode("latin-1"))
    a, b = re.search(spec["re"], con), re.search(spec["re"], q8)
    if a is None or b is None:
        return False, "q800sim: %r not in %s" % (spec["re"], "ooo_core's console" if a is None else "q800sim's")
    if a.groups() != b.groups():
        return False, "q800sim: %s, ooo_core: %s" % (b.groups(), a.groups())
    return True, ""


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
    if expect and "_q800" in expect:
        # B1 / B2: an ELF for the board's direct boot (q800sim's load_linux),
        # with the initrd and command line the bootinfo test expects
        expect = dict(expect)
        expect.pop("_q800")
        img = os.path.join(wd, name + ".elf")
        with open(img, "wb") as f:
            f.write(directed.q8_elf(fn))
        rd = os.path.join(wd, "initrd")
        with open(rd, "wb") as f:
            f.write(directed.Q8_INITRD)
        # B6: _disk, a SCSI disk image at target 0 (bytes), written fresh for
        # each run: disk.img for ooo_core, disk_q8.img for q800sim
        # (q800sim_compare), since both write to theirs
        disk = expect.pop("_disk", None)
        for dn in ("disk.img", "disk_q8.img"):
            dp = os.path.join(wd, dn)
            if disk is not None:
                with open(dp, "wb") as f:
                    f.write(disk)
            elif os.path.exists(dp):
                os.remove(dp)
        if disk is not None:
            expect["_args"] = ("--scsi-disk 0:" + os.path.join(wd, "disk.img") + " " + expect.get("_args", "")).strip()
        # _rom: the board's ROM image (bytes), --q800-rom (ooo_core only:
        # q800sim takes a ROM only for a ROM boot)
        rom = expect.pop("_rom", None)
        if rom is not None:
            rp = os.path.join(wd, "rom.bin")
            with open(rp, "wb") as f:
                f.write(rom)
            expect["_args"] = ("--q800-rom " + rp + " " + expect.get("_args", "")).strip()
        expect["_args"] = ("--initrd %s --append %s --ram %d " % (rd, directed.Q8_APPEND.replace(" ", "\x00"),
                                                                   directed.Q8_RAM_MB) + expect.get("_args", "")).strip()
        if "_restore" in expect:
            # B8: q800sim's checkpoint of the same ELF at instruction N; the
            # run starts there
            n = expect.pop("_restore")
            ck = os.path.join(wd, "ck")
            r = subprocess.run([Q800SIM, "--kernel", img, "--initrd", rd, "--append", directed.Q8_APPEND, "--ram",
                                str(directed.Q8_RAM_MB), "--rtc", str(0xd8000000), "--quiet-buserr", "--checkpoint-at",
                                str(n), "--checkpoint-out", ck, "-m", str(n + 1)], capture_output=True, cwd=wd)
            if r.returncode != 0 or not os.path.exists("%s.%d" % (ck, n)):
                return name, False, "q800sim made no checkpoint: " + r.stderr.decode("latin-1")[-200:], 0
            expect["_load"] = ["--q800-restore", "%s.%d" % (ck, n)]
            expect["_args"] = "--ram %d" % directed.Q8_RAM_MB
        if "_console" in expect:
            # B3: the console's output to a file; the console script
            sc = os.path.join(wd, "script")
            if "_script" in expect:
                with open(sc, "w") as f:
                    f.write(expect.pop("_script"))
                expect["_args"] += " --console-script " + sc
            elif os.path.exists(sc):
                os.remove(sc)
            expect["_args"] += " --console-out " + os.path.join(wd, "console.txt")
        return check(name, img, want, expect=expect)
    img = os.path.join(wd, name + ".hex")
    with open(img, "w") as f:
        f.write(m68kasm.image(fn(), data=directed.data()))
    return check(name, img, want, expect=expect)


CF = False
NO_MC = False
S4 = False
S5 = False
MMU = False
AFAULT = False
UNC = False
ITLB = False   # W6: m68k_gen --itlb (instruction fetch translated; implies --mmu)
MISALIGN = False
FP = False


def rand_name(seed):
    pre = ("fp" if FP else "") + ("mis" if MISALIGN else "") + ("unc" if UNC else "") + ("itlb" if ITLB else "") + ("afault" if AFAULT else "mmu" if MMU else "")
    # (FP1: --fp alone is fprand_ / fpcf_, not fp_: the directed fp_ tests)
    return pre + (("cf_%d" if CF else ("_%d" if pre and pre != "fp" else "rand_%d")) % seed)


def run_random(seed, n):
    name = rand_name(seed)
    wd = os.path.join(OUT, name)
    os.makedirs(wd, exist_ok=True)
    img = os.path.join(wd, name + ".hex")
    st = os.path.join(wd, "stats")
    r = subprocess.run([GEN] + (["--cf"] if CF else []) + (["--no-mc"] if NO_MC else []) + (["--s4"] if S4 else []) + (["--s5"] if S5 else []) + (["--mmu"] if MMU and not AFAULT else []) + (["--afault"] if AFAULT else []) + (["--unc"] if UNC else []) +
                       (["--itlb"] if ITLB else []) + (["--misalign"] if MISALIGN else []) + (["--fp"] if FP else []) +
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
    global CF, NO_MC, S4, S5, MMU, AFAULT, UNC, ITLB, MISALIGN, FP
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
        elif a == "--mmu":
            MMU = True
        elif a == "--afault":
            MMU = AFAULT = True
        elif a == "--unc":
            MMU = UNC = True
        elif a == "--itlb":
            MMU = ITLB = True
        elif a == "--misalign":
            MISALIGN = True
        elif a == "--fp":
            FP = True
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
        mn, ea, rej, dis, br, con, mcg, mvm, lng, exc, fpm = (collections.Counter() for _ in range(11))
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
                elif w[0] == "fp":
                    fpm[" ".join(w[2:])] += int(w[1])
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
        if fpm:
            # FP1: the FPU instructions made (--fp), and those retired in clean runs (top.cc M68K FPU)
            fpr = 0
            for (nm, ok, _) in results:
                lp = os.path.join(OUT, nm, "log")
                if nm.startswith(pre) and ok and os.path.exists(lp):
                    m = re.search(r"^M68K FPU: (\d+) FPU instructions retired", open(lp, errors="replace").read(), re.M)
                    fpr += int(m.group(1)) if m else 0
            print("fpu generated (%d): %s" % (sum(fpm.values()), "; ".join("%s %d" % kv for kv in sorted(fpm.items()))))
            print("fpu retired (clean runs): %d" % fpr)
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
                    if k in EXC_KEYS or k in IRQ_KEYS or k in L1I_KEYS or k in ACC_KEYS or k in UNC_KEYS or k in MIS_KEYS or k in FE_UNC_KEYS:
                        s6r[k] += v
        if s6r:
            print("S6 (clean runs): %s" % " ".join("%s:%d" % kv for kv in sorted(s6r.items())))
        mmr = collections.Counter()
        for (nm, ok, _) in results:
            lp = os.path.join(OUT, nm, "log")
            if nm.startswith(pre) and ok and os.path.exists(lp):
                for k, v in bp_counts(open(lp, errors="replace").read()).items():
                    if k in MMU_KEYS:
                        mmr[k] += v
        if mmr["walks"] or mmr["atc_flushes"]:
            print("MMU (clean runs): %s" % " ".join("%s:%d" % kv for kv in sorted(mmr.items())))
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

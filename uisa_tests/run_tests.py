#!/usr/bin/env python3
"""Build and run the uisa tests on ooo_core under co-simulation.

usage: run_tests.py [-j N] [--args "ooo_core options"] [name-substring ...]

  tests/*.s      directed assembly (gen_tests.py writes the g_*.s ones), built
                 with mkimg.py
  ucc/*.c        C programs compiled by the uisa compiler (ucc), see ucc_prog.py,
                 and the uisa tree's compiler tests (ucc_prog.UPSTREAM)

A test passes when ooo_core's co-sim is clean (no register, flags, pc or
memory mismatch) and the run ends the way the test expects: the first line may say
`; expect: <stop>` (`// expect:` in C), where <stop> is how top.cc names it
(gexit, halt, illegal instruction, misaligned access, mfault: return stack
overflow, ...); the default is gexit.  A `; args: <ooo_core options>` line among
the header comments adds options for that test (e.g. --crack, top.cc), and
--args adds options to every test (a whole-suite run under --crack 15).  A ucc program's guest registers are
also checked against the program compiled natively (ucc_prog.py).
Each run's log is in out/<test>/log.
"""
import concurrent.futures
import glob
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
CORE = os.path.join(HERE, "..", "ooo_core")
OUT = os.path.join(HERE, "out")
sys.path.insert(0, HERE)
import ucc_prog  # noqa: E402


def expect_of(path):
    with open(path) as f:
        first = f.readline()
    m = re.match(r"\s*(?:;|//)\s*expect:\s*(.*)", first)
    return m.group(1).strip() if m else "gexit"


def args_of(path):
    """the `; args:` line in the leading comment block"""
    with open(path) as f:
        for line in f:
            if not re.match(r"\s*(?:;|//)", line):
                break
            m = re.match(r"\s*(?:;|//)\s*args:\s*(.*)", line)
            if m:
                return m.group(1).split()
    return []


EXTRA_ARGS = []


def run_one(path):
    name = os.path.splitext(os.path.basename(path.replace("#O2", "")))[0] + ("_O2" if path.endswith("#O2") else "")
    wd = os.path.join(OUT, name)
    os.makedirs(wd, exist_ok=True)
    img = os.path.join(wd, name + ".hex")
    native = None
    try:
        if path.endswith(".c") or path.endswith("#O2"):
            native = ucc_prog.build(path, img, wd)
        else:
            subprocess.run([sys.executable, os.path.join(HERE, "mkimg.py"), path, img],
                           check=True, capture_output=True, text=True)
    except subprocess.CalledProcessError as e:
        return name, False, "build failed: " + (e.stderr or e.stdout or "").strip().splitlines()[-1]
    except Exception as e:  # noqa: BLE001
        return name, False, "build failed: %s" % e
    log = os.path.join(wd, "log")
    with open(log, "w") as f:
        targs = args_of(path.replace("#O2", ""))
        # an option --args also gives replaces the test's own (options take one value)
        targs = [w for i in range(0, len(targs), 2) if targs[i] not in EXTRA_ARGS for w in targs[i:i + 2]]
        rc = subprocess.call([CORE, "-f", img, "--maxcycle", "20000000"] + targs + EXTRA_ARGS,
                             cwd=wd, stdout=f, stderr=subprocess.STDOUT)
    text = open(log, errors="replace").read()
    m = re.search(r"^UISA END: (.*) at pc ([0-9a-f]+), (\d+) instructions checked", text, re.M)
    want = expect_of(path.replace("#O2", ""))
    if not m:
        bad = [l for l in text.splitlines() if re.search(r"FAIL|does not match|DESYNC|BAD FETCH|no retire", l)]
        return name, False, "rc %d: %s" % (rc, bad[0] if bad else "no clean end")
    stop, pc, n = m.group(1), m.group(2), int(m.group(3))
    if stop != want:
        return name, False, "ended with %s at %s, expected %s" % (stop, pc, want)
    if rc not in (0, 3):
        return name, False, "rc %d" % rc
    if native is not None:
        ok, why = ucc_prog.check(text, native)
        if not ok:
            return name, False, why
    return name, True, "%s at %s, %d instructions" % (stop, pc, n)


def main():
    args = sys.argv[1:]
    jobs = os.cpu_count() or 4
    while args[:1] in (["-j"], ["--args"]):
        if args[0] == "-j":
            jobs = int(args[1])
        else:
            EXTRA_ARGS.extend(args[1].split())
        args = args[2:]
    subprocess.run([sys.executable, os.path.join(HERE, "gen_tests.py")], check=True)
    tests = (sorted(glob.glob(os.path.join(HERE, "tests", "*.s"))) + ucc_prog.upstream_tests() +
             sorted(glob.glob(os.path.join(HERE, "ucc", "*.c"))))
    if args:
        tests = [t for t in tests if any(a in os.path.basename(t).replace(".c#O2", "_O2") for a in args)]
    fails = 0
    with concurrent.futures.ThreadPoolExecutor(max_workers=jobs) as ex:
        for name, ok, why in ex.map(run_one, tests):
            print("%-4s %-16s %s" % ("PASS" if ok else "FAIL", name, why), flush=True)
            fails += not ok
    print("%d tests, %d failed" % (len(tests), fails))
    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()

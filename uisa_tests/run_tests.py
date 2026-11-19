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
overflow, ...); the default is gexit.  `; expect: assert <text>` instead expects
the core's own checker to stop the run with a line starting <text> (FLOW LENGTH:
a test of that checker).  A `; args: <ooo_core options>` line among
the header comments adds options for that test (e.g. --crack, top.cc), and
--args adds options to every test (a whole-suite run under --crack 15),
replacing a test's own value of the same option -- except the options a
`; pin: <option> ...` line names, where the test's own value (or the default,
if it gives none) stands: a test whose expected stop depends on exactly which
instructions are flows pins --crack.  A
`; xfail: <reason>` header line marks a test that demonstrates a known open
problem: its failure is reported as XFAIL (not counted), a pass as XPASS (not
counted either: an --args override may remove what makes it fail).  A ucc program's guest registers are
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
CORE = os.environ.get("OOO_CORE", os.path.join(HERE, "..", "ooo_core"))   # OOO_CORE: another binary (a baseline)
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


def pin_of(path):
    """the options a `; pin:` line in the leading comment block keeps from --args"""
    with open(path) as f:
        for line in f:
            if not re.match(r"\s*(?:;|//)", line):
                break
            m = re.match(r"\s*(?:;|//)\s*pin:\s*(.*)", line)
            if m:
                return m.group(1).split()
    return []


def xfail_of(path):
    """the `; xfail:` line in the leading comment block (None: none)"""
    with open(path) as f:
        for line in f:
            if not re.match(r"\s*(?:;|//)", line):
                break
            m = re.match(r"\s*(?:;|//)\s*xfail:\s*(.*)", line)
            if m:
                return m.group(1).strip()
    return None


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
        # ... except the options the test pins (its own value, or the default)
        pins = pin_of(path.replace("#O2", ""))
        own = args_of(path.replace("#O2", ""))
        targs += [w for i in range(0, len(own), 2) if own[i] in pins and own[i] in EXTRA_ARGS for w in own[i:i + 2]]
        extra = [w for i in range(0, len(EXTRA_ARGS), 2) if EXTRA_ARGS[i] not in pins for w in EXTRA_ARGS[i:i + 2]]
        rc = subprocess.call([CORE, "-f", img, "--maxcycle", "20000000"] + targs + extra,
                             cwd=wd, stdout=f, stderr=subprocess.STDOUT)
    text = open(log, errors="replace").read()
    m = re.search(r"^UISA END: (.*) at pc ([0-9a-f]+), (\d+) instructions checked", text, re.M)
    want = expect_of(path.replace("#O2", ""))
    if want.startswith("assert "):
        # the run must stop at one of the core's own checkers (a $stop, e.g. FLOW
        # LENGTH), which prints this text: a test of the checker itself
        hit = re.search(r"^" + re.escape(want[len("assert "):]), text, re.M)
        if hit and not m:
            return name, True, "stopped by the checker: %s" % hit.group(0)
        return name, False, "expected the checker's '%s', got %s" % (
            want[len("assert "):], ("a clean end: " + m.group(1)) if m else "neither")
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
    fails = xfails = 0
    with concurrent.futures.ThreadPoolExecutor(max_workers=jobs) as ex:
        for path, (name, ok, why) in zip(tests, ex.map(run_one, tests)):
            xf = xfail_of(path.replace("#O2", ""))
            if xf is not None:
                print("%-5s %-16s %s (known: %s)" % ("XPASS" if ok else "XFAIL", name, why, xf), flush=True)
                xfails += 1
                continue
            print("%-4s %-16s %s" % ("PASS" if ok else "FAIL", name, why), flush=True)
            fails += not ok
    print("%d tests, %d failed%s" % (len(tests), fails, (", %d expected-fail (XFAIL/XPASS)" % xfails) if xfails else ""))
    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()

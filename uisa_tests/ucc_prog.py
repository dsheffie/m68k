#!/usr/bin/env python3
"""ucc programs on ooo_core.

A program is a ucc C file whose entry function is named after the file (the
uisa tree's compiler/tests convention: it reads its inputs from the guest
registers and the entry-ABI registers x1-x4, writes its results to guest
registers, and ends in __gexit).  build() compiles it with ucc, prefixes a
prologue that loads fixed inputs into d0-a7/gpc/gsr and x1-x4 and jumps to
the entry, and writes the image; memory the program reads (__ld_*) is filled
with host.h's membyte() pattern around the addresses it uses.  It also
compiles the same file natively against the uisa tree's compiler/tests/host.h
(and ucc/host_gop.h for the guest-op intrinsics) and runs it on the same inputs; check() compares the guest registers ooo_core
ends with (its `UISA REGS:` line) with the native ones.
"""
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
UISA_DIR = os.environ.get("UISA_DIR", os.path.join(HERE, "..", "..", "uisa"))
UCC = os.path.join(UISA_DIR, "build", "compiler", "ucc")
HOST_INC = os.path.join(UISA_DIR, "compiler", "tests")
sys.path.insert(0, HERE)
import mkimg  # noqa: E402

GNAMES = ["d%d" % i for i in range(8)] + ["a%d" % i for i in range(8)] + ["gpc", "gsr"]
# inputs: edge values and arbitrary ones; a0-a2 point at the filled memory windows
G_IN = [0x12345678, 0x9abcdef0, 7, 0xfffffff9, 0x80000000, 0x7fffffff, 0x00010001, 0xdeadbeef,
        0x00200000, 0x00300001, 0x00400003, 0x31, 0xffff0000, 5, 0x100, 0xcafef00d, 0x1000, 0x2700]
E_IN = [0, 0x4e71, 0x00080010, 0x12345678, 0x00002002]   # x1..x4 (x0 unused)


# the uisa tree's ucc tests.  t_intrin reads and writes the guest flags
# (rdccr / wrccr); its gfault and brk are out of scope (illegal) but its
# inputs here never reach them
UPSTREAM = ["t_arith", "t_calls", "t_control", "t_inline", "t_intrin", "t_mem", "t_pressure", "t_switch",
            "t_u64", "t_u64call", "t_u64div", "t_u64div2"]


# and these again compiled at -O2 (z3 allocation, a small budget), as test_ucc.py does
UPSTREAM_O2 = ["t_calls", "t_u64call", "t_control"]
O2_FLAGS = ["-O2", "--rlimit", "30000000"]


def upstream_tests():
    """Paths; a `#O2` suffix asks for the -O2 build."""
    return ([os.path.join(HOST_INC, n + ".c") for n in UPSTREAM] +
            [os.path.join(HOST_INC, n + ".c#O2") for n in UPSTREAM_O2])


def membyte(a):
    a &= 0xffffffff
    return (((a * 2654435761) & 0xffffffff) >> 24) ^ (a & 0xff)


def mem_windows():
    a0, a1, a2 = G_IN[8], G_IN[9], G_IN[10]
    return [(a0 - 2048, 2048 + 5016), (0x12345678, 8), (1000, 8), (0xfffffff0, 12), (a1, 16), (a2 & ~3, 8)]


def native(src, wd):
    """The program compiled for the host: its guest registers and exit."""
    name = os.path.splitext(os.path.basename(src))[0]
    drv = os.path.join(wd, "native.cc")
    with open(drv, "w") as f:
        f.write('#include <cstdio>\n#include "host.h"\n#include "host_gop.h"\n'
                'namespace host { uint32_t G[18], E[5], CCR; }\n')
        f.write('namespace h_%s {\n#include "%s"\n}\n' % (name, os.path.abspath(src)))
        f.write("int main() {\n")
        f.write("  const uint32_t g[18] = {%s};\n" % ", ".join("0x%xu" % v for v in G_IN))
        f.write("  const uint32_t e[5] = {%s};\n" % ", ".join("0x%xu" % v for v in E_IN))
        f.write("  for (int i = 0; i < 18; i++) host::G[i] = g[i];\n")
        f.write("  for (int i = 0; i < 5; i++) host::E[i] = e[i];\n")
        f.write("  int ex = -2;\n  try { h_%s::%s(); } catch (host::Exit &x) { ex = x.vector; }\n" % (name, name))
        f.write('  printf("exit %d\\n", ex);\n  for (int i = 0; i < 18; i++) printf("%08x\\n", host::G[i]);\n}\n')
    exe = os.path.join(wd, "native")
    subprocess.run(["c++", "-std=c++17", "-O1", "-fwrapv", "-w", "-I" + HOST_INC, "-I" + os.path.join(HERE, "ucc"),
                    "-I" + os.path.join(HERE, ".."), "-o", exe, drv],
                   check=True, capture_output=True, text=True)
    out = subprocess.run([exe], check=True, capture_output=True, text=True).stdout.split()
    return int(out[1]), [int(x, 16) for x in out[2:]]


def build(src, img, wd):
    flags = ["-O0"]
    if src.endswith("#O2"):
        src = src[:-3]
        flags = O2_FLAGS
    name = os.path.splitext(os.path.basename(src))[0]
    asm = os.path.join(wd, name + ".s")
    subprocess.run([UCC] + flags + [src, "-o", asm], check=True, capture_output=True, text=True)
    pro = ["_start:"]
    for r, v in zip(GNAMES, G_IN):
        pro.append("        li %s, 0x%x" % (r, v))
    for k in range(1, 5):
        pro.append("        li x%d, 0x%x" % (k, E_IN[k]))
    pro.append("        jal x0, %s" % name)
    text = "\n".join(pro) + "\n" + open(asm).read()
    if "__ld_" in open(src).read():
        text += "\n"
        for base, n in mem_windows():
            base &= ~3
            words = []
            for a in range(base, base + n + 4, 4):
                words.append(sum(membyte(a + i) << (24 - 8 * i) for i in range(4)))
            text += ".data 0x%x\n.word %s\n" % (base & 0xffffffff, " ".join("0x%x" % w for w in words))
    with open(os.path.join(wd, name + "_full.s"), "w") as f:
        f.write(text)
    words, data, entry, _ = mkimg.build(text, 0x1000)
    with open(img, "w") as f:
        f.write("# %s (ucc)\n@1000\n" % name)
        for i in range(0, len(words), 8):
            f.write(" ".join("%08x" % w for w in words[i:i + 8]) + "\n")
        for addr, ws in data:
            f.write("@%x\n" % addr)
            for i in range(0, len(ws), 8):
                f.write(" ".join("%08x" % w for w in ws[i:i + 8]) + "\n")
        f.write("entry %x\n" % entry)
    return native(src, wd)


def check(log, nat):
    ex, g = nat
    if ex != -1:
        return False, "native run did not gexit (%d)" % ex
    m = re.search(r"^UISA REGS:(.*)$", log, re.M)
    if not m:
        return False, "no final registers"
    r = [int(x, 16) for x in m.group(1).split()]
    for k in range(18):
        if r[32 + k] != g[k]:
            return False, "%s: core %08x native %08x" % (GNAMES[k], r[32 + k], g[k])
    return True, ""

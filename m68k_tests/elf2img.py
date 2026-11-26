#!/usr/bin/env python3
"""elf2img.py: a bare-metal 68k ELF (big-endian ELF32, e.g. the PLA-only
toolchain's newlib programs) as an ooo_core --m68k image (the text format at
the top of top.cc: @address, 32-bit words, entry).

Every PT_LOAD segment's file bytes go in (the rest of memory, .bss included,
starts zero).  The run ends where the program does: the word at --end-sym
(default bm_done, the toolchain's crt0 end marker, an ILLEGAL) becomes BKPT #0,
the front end's end opword (m68kasm.halt), so the run ends there as a directed
test does instead of raising the illegal-instruction exception.

  elf2img.py prog.elf prog.img [--end-sym bm_done] [--entry-sym _start]
then: ooo_core --m68k -f prog.img [--pla-only 1]
"""

import argparse
import struct
import sys

BKPT0 = 0x4848


def symbols(b):
    """name -> value from .symtab (ELF32 big-endian)"""
    shoff, = struct.unpack_from(">I", b, 0x20)
    shentsize, shnum, shstrndx = struct.unpack_from(">HHH", b, 0x2e)
    secs = [struct.unpack_from(">IIIIIIIIII", b, shoff + i * shentsize) for i in range(shnum)]
    out = {}
    for s in secs:
        if s[1] != 2:   # SHT_SYMTAB
            continue
        strtab = secs[s[6]]
        for i in range(s[5] // 16):
            name, value = struct.unpack_from(">II", b, s[4] + i * 16)
            if name:
                nm = b[strtab[4] + name:b.index(b"\0", strtab[4] + name)].decode()
                out[nm] = value
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("elf")
    ap.add_argument("img")
    ap.add_argument("--end-sym", default="bm_done")
    ap.add_argument("--entry-sym", default=None, help="the entry (default: the ELF's e_entry)")
    a = ap.parse_args()
    b = open(a.elf, "rb").read()
    if b[:4] != b"\x7fELF" or b[4] != 1 or b[5] != 2:
        sys.exit("elf2img: %s is not a big-endian ELF32" % a.elf)
    entry, phoff = struct.unpack_from(">II", b, 0x18)
    phentsize, phnum = struct.unpack_from(">HH", b, 0x2a)
    syms = symbols(b)
    if a.entry_sym:
        entry = syms[a.entry_sym]
    mem = {}
    for i in range(phnum):
        ptype, off, vaddr, paddr, filesz, memsz = struct.unpack_from(">IIIIII", b, phoff + i * phentsize)
        if ptype != 1 or filesz == 0:
            continue
        for k in range(filesz):
            mem[paddr + k] = b[off + k]
    if a.end_sym not in syms:
        sys.exit("elf2img: no symbol %s" % a.end_sym)
    end = syms[a.end_sym]
    mem[end], mem[end + 1] = BKPT0 >> 8, BKPT0 & 0xff
    mem[end + 2], mem[end + 3] = BKPT0 >> 8, BKPT0 & 0xff
    # 32-bit words, in runs of consecutive words
    words = sorted(set(a_ & ~3 for a_ in mem))
    out, run = [], []
    for w in words:
        if run and w != run[-1][0] + 4:
            out.append("@%x" % run[0][0])
            out.append(" ".join("%08x" % v for _, v in run))
            run = []
        v = 0
        for k in range(4):
            v = (v << 8) | mem.get(w + k, 0)
        run.append((w, v))
    if run:
        out.append("@%x" % run[0][0])
        out.append(" ".join("%08x" % v for _, v in run))
    out.append("entry %x" % entry)
    open(a.img, "w").write("\n".join(out) + "\n")
    print("elf2img: %s -> %s, %d bytes, entry %x, end (BKPT #0) at %x" % (a.elf, a.img, len(mem), entry, end))


if __name__ == "__main__":
    main()

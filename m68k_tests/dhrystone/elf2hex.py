#!/usr/bin/env python3
"""Convert a big-endian m68k ELF executable to an ooo_core image (`-f`).

The image format is what top.cc's load_uisa_image reads:
  - `@<hex addr>` lines;
  - big-endian 32-bit words, in hex;
  - `entry <hex addr>`.

Each PT_LOAD segment's file bytes go at its physical address.  .bss needs no
words: memory starts zero.  The script also prints the symbols a run is read
by (__console, __console_len, __exit_code) when the ELF has a symbol table.

usage: elf2hex.py prog.elf prog.hex
"""
import struct
import sys


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    data = open(sys.argv[1], "rb").read()
    if data[:4] != b"\x7fELF" or data[4] != 1 or data[5] != 2:
        sys.exit("%s: not a 32-bit big-endian ELF" % sys.argv[1])
    (e_type, e_machine, _, e_entry, e_phoff, e_shoff, _, _, e_phentsize, e_phnum,
     e_shentsize, e_shnum, e_shstrndx) = struct.unpack(">HHIIIIIHHHHHH", data[16:52])
    if e_machine != 4:
        sys.exit("%s: e_machine %d, not m68k (4)" % (sys.argv[1], e_machine))
    out = ["# %s" % sys.argv[1]]
    total = 0
    for i in range(e_phnum):
        p_type, p_offset, _, p_paddr, p_filesz, p_memsz, _, _ = struct.unpack(
            ">IIIIIIII", data[e_phoff + i * e_phentsize:e_phoff + i * e_phentsize + 32])
        if p_type != 1 or p_filesz == 0:
            continue
        seg = data[p_offset:p_offset + p_filesz]
        lead = p_paddr & 3
        seg = b"\0" * lead + seg
        seg += b"\0" * (-len(seg) % 4)
        out.append("@%x" % (p_paddr - lead))
        words = ["%08x" % w for w in struct.unpack(">%dI" % (len(seg) // 4), seg)]
        for k in range(0, len(words), 8):
            out.append(" ".join(words[k:k + 8]))
        total += p_filesz
    out.append("entry %x" % e_entry)
    open(sys.argv[2], "w").write("\n".join(out) + "\n")
    print("%s: %d bytes loaded, entry %#x" % (sys.argv[2], total, e_entry))

    # symbols worth knowing when reading a run
    want = {"__console", "__console_len", "__exit_code", "main"}
    secs = [struct.unpack(">IIIIIIIIII", data[e_shoff + i * e_shentsize:e_shoff + i * e_shentsize + 40])
            for i in range(e_shnum)]
    for s in secs:
        if s[1] != 2:   # SHT_SYMTAB
            continue
        strtab = secs[s[6]]
        for k in range(s[5] // 16):
            st_name, st_value, st_size, _, _, _ = struct.unpack(">IIIBBH", data[s[4] + 16 * k:s[4] + 16 * k + 16])
            nm = data[strtab[4] + st_name:data.index(b"\0", strtab[4] + st_name)].decode()
            if nm in want:
                print("  %-14s %#x (%d bytes)" % (nm, st_value, st_size))


if __name__ == "__main__":
    main()

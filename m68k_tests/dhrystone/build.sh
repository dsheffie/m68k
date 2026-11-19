#!/bin/sh
# Build the freestanding m68k Dhrystone image for ooo_core --m68k.
#
# Needs an m68k cross gcc (Debian/Ubuntu: apt install gcc-m68k-linux-gnu) and
# the Dhrystone 2.1 sources (dhry.h, dhry_1.c, dhry_2.c) in this directory;
# e.g. unpack the shar from https://www.netlib.org/benchmark/dhry-c with sh.
#
#   ./build.sh                 # 100 runs
#   RUNS=2000 ./build.sh
#   CC=m68k-linux-gnu-gcc-14 ./build.sh
#
# Then, on the machine with the simulator:
#   python3 elf2hex.py dhry.elf dhry.hex      (build.sh already does this
#                                              when python3 is available)
#   ./ooo_core --m68k -f m68k_tests/dhrystone/dhry.hex --maxcycle 200000000
set -e
cd "$(dirname "$0")"
CC=${CC:-m68k-linux-gnu-gcc}
RUNS=${RUNS:-100}
for f in dhry.h dhry_1.c dhry_2.c; do
  [ -f "$f" ] || { echo "missing $f: put the Dhrystone 2.1 sources here (see the header)"; exit 1; }
done

# -malign-int: ints and pointers 4-aligned in structs.  The core stops on a
#   misaligned guest access, and the m68k default ABI aligns them to 2.
# -msoft-float: no FPU instructions.  Dhrystone's float report never runs
#   (time() is 0), but its code is still compiled; libgcc supplies the routines.
# -std=gnu89: Dhrystone is K&R C (implicit int, old-style definitions).
# -DTIME: time() instead of times().  -DREG=register is Dhrystone's REG option.
CFLAGS="-m68040 -O2 -malign-int -msoft-float -std=gnu89 -fno-pic -fno-pie
  -fno-asynchronous-unwind-tables -fno-stack-protector -ffreestanding
  -fno-builtin -Wno-implicit-int -Wno-implicit-function-declaration
  -Wno-return-type -Wno-int-conversion -DTIME -DREG=register -DRUNS=$RUNS"

$CC $CFLAGS -c crt0.S -o crt0.o
$CC $CFLAGS -c mini.c -o mini.o
$CC $CFLAGS -c dhry_1.c -o dhry_1.o
$CC $CFLAGS -c dhry_2.c -o dhry_2.o
$CC -m68040 -nostdlib -static -no-pie -Wl,--no-warn-rwx-segments -T link.ld crt0.o dhry_1.o dhry_2.o mini.o -lgcc -o dhry.elf
${CC%gcc}objdump -d dhry.elf > dhry.dis
echo "dhry.elf built ($RUNS runs); disassembly in dhry.dis"

# Opcode census: which front-end slice the image needs (docs/FE68K.md)
awk -F'\t' 'NF >= 3 { split($3, m, /[ .]/); n[m[1]]++ } END { for (k in n) printf "%6d %s\n", n[k], k }' dhry.dis | sort -rn > dhry.ops
echo "opcode census in dhry.ops"

if command -v python3 >/dev/null; then
  python3 elf2hex.py dhry.elf dhry.hex
fi

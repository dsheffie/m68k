#!/bin/bash
# run.sh OUTDIR [SRCDIR | tb]: the core's four-state check.  Converts the synthesis
# netlist as the FPGA flow does (sv2v; low68k and lw68k read natively, behind
# their wrappers), builds tb_core.sv on it in XSIM and in Verilator, and leaves
# OUTDIR/one.sh, which runs one program in both and compares the retire streams.
#   XSIM_FIX   xsim_begin_end.py (kansas/f2): sv2v drops begin/end around
#              single statements and XSIM 2025.1 miscompiles some bare ifs
#   SYN        a synthesis directory with svs.txt, low68k_wrap.sv, lw68k_wrap.sv
set -e
O=$1; H=$(cd "$(dirname "$0")" && pwd); R=${2:-$(dirname "$H")}
XSIM_FIX=${XSIM_FIX:-$HOME/code/kansas/f2/xsim_begin_end.py}
SYN=${SYN:?a synthesis directory}
VIVADO=${VIVADO:?the Vivado install, e.g. /opt/Xilinx/2025.1/Vivado}
# (at the end: widened.py's list, sums whose wrap sv2v or XSIM may lose)
V=${VERILATOR:-$HOME/local/verilator-5.052/bin/verilator}
if [ "$2" = tb ]; then
  # only the bench changed: the netlist (and Verilator's objects) stay
  [ -f "$O/net/core.v" ] || { echo "no netlist in $O/net"; exit 1; }
  cd "$O/net"
else
rm -rf "$O/net"; mkdir -p "$O/net/v"; cd "$O/net"
cp "$R"/*.sv "$R"/*.vh "$R"/*.hex "$R"/len68k.v .
cp "$SYN"/{svs.txt,low68k_wrap.sv,lw68k_wrap.sv} .
grep -v '^//' mc68k_rom.hex | awk 'NR % 2 { print > "mc68k_rom_e.hex"; next } { print > "mc68k_rom_o.hex" }'
sed "s/^module low68k(/module low68k_core(/" low68k.sv > low68k_core.sv
sed "s/^module lw68k(/module lw68k_core(/" lw68k.sv > lw68k_core.sv
for f in $(cat svs.txt); do
  case $f in low68k.sv|uisa_gop.sv) continue ;; esac
  # (up to 0.7 GB each)
  while [ $(jobs -rp | wc -l) -ge 6 ]; do wait -n; done
  sv2v -D=FPGA -I. uisa_pkg.sv uisa_gop.sv "$f" > "v/${f%.sv}.v" &
done
wait
cat v/*.v > core.v
python3 "$XSIM_FIX" core.v
# sv2v writes some always_comb blocks as always @(list), naming whole arrays,
# which xvlog rejects (VRFC 10-634): always_comb again
python3 - <<'P'
import re
s = open("core.v").read()
s, n = re.subn(r"always @\((?:[^()]|\([^()]*\))*?\bor _sv2v_0\)", "always_comb", s)
open("core.v", "w").write(s)
print("%d sensitivity lists -> always_comb" % n)
P
fi
F="uisa_pkg.sv core.v len68k.v pla68k_frows_rom.sv pla68k_xrows_rom.sv low68k_core.sv low68k_wrap.sv lw68k_core.sv lw68k_wrap.sv $H/tb_core.sv"
($V --binary --timing -j 20 --output-split 8000 --output-split-cfuncs 2000 -MAKEFLAGS "OPT_FAST=-O0 OPT_SLOW=-O0 OPT_GLOBAL=-O0" -Wno-fatal -Wno-lint -Wno-style -Wno-MULTIDRIVEN -DFPGA -I. --top tb_core --Mdir obj_v $F > verilate.log 2>&1; echo "verilator rc=$?") &
source $VIVADO/settings64.sh > /dev/null
xvlog --nolog -sv -d FPGA -i . $F > xvlog.log 2>&1 && xelab --nolog --timescale 1ns/1ps --debug typical tb_core -s tb > xelab.log 2>&1 && echo "xsim built" || echo "xsim build FAILED"
wait
grep -hE "^(ERROR|WARNING): " xvlog.log xelab.log | grep -oE "^[A-Z]+: \[[A-Z]+ [0-9-]+\]" | sort | uniq -c
cat > ../one.sh <<P
#!/bin/bash
# one.sh IMG.hex [maxcycle [plusarg]]: one program in both simulators.  A
# directory a run: xsim keeps its arguments in xsim.dir/tb/xsim_script.tcl
N=\$(basename \$1 .hex)\$3; M=\${2:-200000}; I=\$(realpath \$1); D=$PWD/../runs/\$N
mkdir -p \$D/xsim.dir; cd \$D; ln -sf $PWD/*.hex .; cp -r $PWD/xsim.dir/tb xsim.dir/; cp $PWD/xsim.dir/*.* xsim.dir/ 2> /dev/null
source $VIVADO/settings64.sh > /dev/null
E=\$(python3 $H/img2lines.py \$I img.mem)
A="img=img.mem entry=\$E maxcycle=\$M \$3"; V=; X=
for a in \$A; do V="\$V +\$a"; X="\$X --testplusarg \$a"; done
$PWD/obj_v/Vtb_core \$V +out=v.txt > v.log 2>&1 &
timeout 600 xsim --nolog tb -R \$X --testplusarg out=x.txt > x.log 2>&1 || echo "TB: xsim HUNG or failed" >> x.log
wait
rm -rf xsim.dir img.mem
cmp -s v.txt x.txt && C=same || C="DIFFER: \$(cmp v.txt x.txt 2>&1 | tail -1)"
echo "\$N: streams \$C | verilator \$(grep ^TB: v.log | tail -1) | xsim \$(grep ^TB: x.log | tail -1)"
P
chmod +x ../one.sh
[ "$2" = tb ] && exit 0
mkdir -p "$O/widened"
(cd "$R" && $V --json-only --Mdir "$O/widened" -Wno-fatal -Wno-lint -Wno-style -Wno-MULTIDRIVEN -DFPGA -I. --top-module core_l1d_l1i uisa_pkg.sv uisa_gop.sv core_l1d_l1i.sv) > "$O/widened/log" 2>&1
python3 "$H/widened.py" "$O"/widened/*.tree.json

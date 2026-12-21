#!/bin/sh
# Elaborates the PC-1500 board behind the bridge ports with GHDL and runs the ROM.
#   tools/test.sh [RUN_MS [KEYS]]     e.g. tools/test.sh 100 "04"
# Needs GHDL (GHDL=), and the cpu5801 sources (CPU5801_DIR, default ../cpu5801).
set -eu
HERE=$(cd "$(dirname "$0")/.." && pwd)
ROOT=$(cd "$HERE/.." && pwd)
GHDL=${GHDL:-$(command -v ghdl || echo /Users/lionel/ghdl/bin/ghdl)}
CPU5801_DIR=${CPU5801_DIR:-$ROOT/cpu5801}
P=$ROOT/pc1500
C=$P/components
B=${BUILD:-$HERE/build}
mkdir -p "$B/cpu5801"
ghdl_a() { "$GHDL" -a --std=08 -frelaxed --workdir="$B" -P"$B/cpu5801" "$@"; }
for f in lh5801_Pack lh5801_ISA_pkg lh5801_Reg lh5801_ALU lh5801_MCode lh5801; do
    "$GHDL" -a --std=08 -frelaxed --work=cpu5801 --workdir="$B/cpu5801" "$CPU5801_DIR/src/$f.vhd"
done
R=$C/rtl
ghdl_a $R/SC618128F_pkg.vhd $R/LH5810_pkg.vhd $R/LH5810.vhd $R/TC40H000F.vhd $R/TC50H001F.vhd \
       $R/TC40H138.vhd $R/TC40H139.vhd $R/HM6116.vhd $R/TC5514.vhd $R/SC882G.vhd $R/SC618128F.vhd \
       $R/LF8082GE.vhd $R/uPD4990AC_core.vhd $R/uPD4990AC.vhd $R/LH5801_core.vhd $R/LH5801.vhd \
       $P/devices/pc1500/rtl/PC1500_core.vhd \
       $ROOT/kvm1500/vhdl/rtl/kvm_keymatrix.vhd $HERE/rtl/nano_dbg.vhd $HERE/rtl/pc1500_emu.vhd $HERE/sim/tb_pc1500_emu.vhd
"$GHDL" -e --std=08 -frelaxed --workdir="$B" -P"$B/cpu5801" -o "$B/tb_pc1500_emu" tb_pc1500_emu 2>&1 | grep -v "ld: warning" || true
RUN=${1:-100}; KEYS=${2:-}; SKIP=${SKIP:-0}
[ -n "$KEYS" ] && set -- -gTAPS="$KEYS" || set --
"$B/tb_pc1500_emu" -gRUN_MS="$RUN" -gSKIP="$SKIP" "$@" --ieee-asserts=disable | tee "$B/run.log" | grep -v "^TRACE:\|^CHK:" | python3 "$HERE/tools/show.py"
grep -q PASS "$B/run.log"

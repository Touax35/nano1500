#!/bin/sh
# Synthesises nano_top for the Tang Nano 20K: GHDL --synth to Verilog, then Yosys synth_gowin.
# XRAM_INIT=FILE preloads that RAM (hex file from pc1500/tools/xram_img.py, absolute path).
# XRAM=1 adds the 42 KB extended RAM (pc1500_xram_emu). Writes build/nano_top.json, or $BUILD/nano_top.json (for nextpnr-himbaechel, see board/Makefile) and prints the cell counts.
# CE158=0 leaves out the CE-158 (default: in, but never with XRAM=1).
# VC1541=1 adds two disk drives on the microSD card (never with XRAM=1). VC1541_UC=FILE: another microprogram.
# CE155=0 leaves out the CE-155 (default: in, but never with XRAM=1).
# CE150=0 leaves out the CE-150 (default: in, but never with XRAM=1).
# Needs GHDL (GHDL=), Yosys, and the cpu5801 sources (CPU5801_DIR, default ../cpu5801).
set -eu
HERE=$(cd "$(dirname "$0")/.." && pwd)
ROOT=$(cd "$HERE/.." && pwd)
GHDL=${GHDL:-$(command -v ghdl || echo /Users/lionel/ghdl/bin/ghdl)}
CPU5801_DIR=${CPU5801_DIR:-$ROOT/cpu5801}
R=$ROOT/pc1500/components/rtl
K=$ROOT/kvm1500/vhdl/rtl
B=${BUILD:-$HERE/build}/syn
mkdir -p "$B/cpu5801"
V=$ROOT/pc1500/devices/vc1541
CE150="$ROOT/pc1500/devices/ce150/rtl/CE150_rom_pkg.vhd $ROOT/pc1500/devices/ce150/rtl/CE150_rom.vhd $ROOT/pc1500/devices/ce150/rtl/CE150_plotter.vhd $ROOT/pc1500/devices/ce150/rtl/CE150_link.vhd $ROOT/pc1500/devices/ce150/rtl/CE150_cmt.vhd $ROOT/pc1500/devices/ce150/rtl/CE150.vhd"
python3 "$V/tools/vcasm.py" "${VC1541_UC:-$V/ucode/dos.uc}" --vhdl "$B/vc_ucode_pkg.vhd"
for f in lh5801_Pack lh5801_ISA_pkg lh5801_Reg lh5801_ALU lh5801_MCode lh5801; do
    "$GHDL" -a --std=08 -frelaxed --work=cpu5801 --workdir="$B/cpu5801" "$CPU5801_DIR/src/$f.vhd"
done
"$GHDL" -a --std=08 -frelaxed --workdir="$B" -P"$B/cpu5801" \
    $R/SC613128F_pkg.vhd $R/LH5810_pkg.vhd $R/LH5810.vhd $R/TC40H000F.vhd $R/TC50H001F.vhd \
    $R/TC40H138.vhd $R/TC40H139.vhd $R/HM6116.vhd $R/TC5514.vhd $R/SC882G.vhd $R/SC613128F.vhd \
    $R/LF8082GE.vhd $R/uPD4990AC_core.vhd $R/uPD4990AC.vhd $R/LH5801_core.vhd $R/LH5801.vhd \
    $ROOT/pc1500/devices/pc1500/rtl/PC1500_core.vhd \
    $R/CDP1854A.vhd $R/HD14569B.vhd $R/../sim/SC613128A07_pkg.vhd $R/SC613128A07.vhd \
    $ROOT/pc1500/devices/ce158/rtl/CE158_clk.vhd $ROOT/pc1500/devices/ce158/rtl/CE158.vhd $ROOT/pc1500/devices/ce158/rtl/RS232_STREAM.vhd $ROOT/pc1500/devices/ce155/rtl/CE155_core.vhd \
    $CE150 \
    $K/kvm_pkg.vhd $K/uart_rx.vhd $K/uart_tx.vhd $K/sync_fifo.vhd $K/frame_rx.vhd $K/frame_tx.vhd \
    $K/kvm_keymatrix.vhd $K/kvm_bridge.vhd \
    "$B/vc_ucode_pkg.vhd" $V/rtl/vc_iec.vhd $V/rtl/vc_sd.vhd $V/rtl/vc_seq.vhd $V/rtl/VC1541.vhd $V/rtl/iec_host.vhd $V/rtl/vc_port.vhd \
    $HERE/rtl/nano_dbg.vhd $HERE/rtl/pc1500_emu.vhd $ROOT/pc1500/devices/pc1500_xram/rtl/pc1500_xram.vhd $HERE/rtl/pc1500_xram_emu.vhd $HERE/rtl/nano_top.vhd
XG=; [ "${XRAM:-0}" = 1 ] && XG="-gXRAM=true ${XRAM_INIT:+-gXRAM_INIT=$XRAM_INIT}"   # XRAM=1: extended RAM of Sail XRAM=1
[ "${CE158:-1}" = 0 ] && XG="$XG -gCE158=false"
[ "${VC1541:-0}" = 1 ] && XG="$XG -gVC1541=true"
[ "${CE155:-1}" = 0 ] && XG="$XG -gCE155=false"
[ "${CE150:-1}" = 0 ] && XG="$XG -gCE150=false"
"$GHDL" --synth --std=08 -frelaxed --workdir="$B" -P"$B/cpu5801" $XG --out=verilog nano_top > "$B/nano_top.v"
yosys -q -l "$B/yosys.log" -p "read_verilog $B/nano_top.v; synth_gowin -top nano_top -json ${BUILD:-$HERE/build}/nano_top.json"
grep -E "^ +[0-9]+ +(LUT|ALU|DFF|RAM|BSRAM|SP|DP|MUX)|Number of cells|LUT4|DFF|ALU|BSRAM|RAM16|SP |DPB" "$B/yosys.log" | tail -25

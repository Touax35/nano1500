#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Elaborates the PC-1500 board behind the bridge ports with GHDL and runs the ROM.
#   tools/test.sh [RUN_MS [KEYS]]     e.g. tools/test.sh 100 "04"
#   TOP=1 tools/test.sh               the top level over its UART (sim/tb_nano_top.vhd). DBG=0: without nano_dbg
#   IWS=1 tools/test.sh ...           with the IWS video interface (tools/test_iws.py)
#   XRAM=1 tools/test.sh ...          with the extended RAM of Sail XRAM=1 (pc1500_xram_emu)
# Needs GHDL (GHDL=), and the cpu5801 sources (CPU5801_DIR, default ../cpu5801).
set -eu
HERE=$(cd "$(dirname "$0")/.." && pwd)
ROOT=$(cd "$HERE/.." && pwd)
GHDL=${GHDL:-$(command -v ghdl || echo "$HOME/ghdl/bin/ghdl")}
CPU5801_DIR=${CPU5801_DIR:-$ROOT/cpu5801}
P=$ROOT/pc1500
C=$P/components
B=${BUILD:-$HERE/build}
mkdir -p "$B/cpu5801"
ghdl_a() { "$GHDL" -a -O2 --std=08 -frelaxed --workdir="$B" -P"$B/cpu5801" "$@"; }
for f in lh5801_Pack lh5801_ISA_pkg lh5801_Reg lh5801_ALU lh5801_MCode lh5801; do
    "$GHDL" -a -O2 --std=08 -frelaxed --work=cpu5801 --workdir="$B/cpu5801" "$CPU5801_DIR/src/$f.vhd"
done
R=$C/rtl
K=$HERE/rtl/bridge
ghdl_a $R/SC613128F_pkg.vhd $R/LH5810_pkg.vhd $R/LH5810.vhd $R/TC40H000F.vhd $R/TC50H001F.vhd \
       $R/TC40H138.vhd $R/TC40H139.vhd $R/HM6116.vhd $R/TC5514.vhd $R/SC882G.vhd $R/SC613128F.vhd \
       $R/LF8082GE.vhd $R/uPD4990AC_core.vhd $R/uPD4990AC.vhd $R/LH5801_core.vhd $R/LH5801.vhd \
       $P/devices/pc1500/rtl/PC1500_core.vhd \
    $R/CDP1854A.vhd $R/HD14569B.vhd $R/../sim/SC613128A07_pkg.vhd $R/SC613128A07.vhd \
    $ROOT/pc1500/devices/ce158/rtl/CE158_clk.vhd $ROOT/pc1500/devices/ce158/rtl/CE158.vhd $ROOT/pc1500/devices/ce158/rtl/RS232_STREAM.vhd $ROOT/pc1500/devices/ce155/rtl/CE155_core.vhd \
    $ROOT/pc1500/devices/ce150/rtl/CE150_rom_pkg.vhd $ROOT/pc1500/devices/ce150/rtl/CE150_rom.vhd $ROOT/pc1500/devices/ce150/rtl/CE150_plotter.vhd $ROOT/pc1500/devices/ce150/rtl/CE150_link.vhd $ROOT/pc1500/devices/ce150/rtl/CE150_cmt.vhd $ROOT/pc1500/devices/ce150/rtl/CE150.vhd \
    $ROOT/pc1500/devices/microsd1500/rtl/microsd1500_rom_pkg.vhd $ROOT/pc1500/devices/microsd1500/rtl/microsd1500_rom.vhd $ROOT/pc1500/devices/microsd1500/rtl/sd_spi_port.vhd $ROOT/pc1500/devices/microsd1500/rtl/sd_image_port.vhd $ROOT/pc1500/devices/microsd1500/rtl/microsd1500.vhd \
    $R/MC6845.vhd $ROOT/pc1500/devices/iws/rtl/iws_rom_pkg.vhd $ROOT/pc1500/devices/iws/rtl/iws_video.vhd \
    $K/kvm_pkg.vhd $K/uart_rx.vhd $K/uart_tx.vhd $K/sync_fifo.vhd $K/frame_rx.vhd $K/frame_tx.vhd $K/kvm_keymatrix.vhd $K/kvm_bridge.vhd $HERE/rtl/nano_dbg.vhd $HERE/rtl/pc1500_emu.vhd $ROOT/pc1500/devices/pc1500_xram/rtl/pc1500_xram.vhd $HERE/rtl/pc1500_xram_emu.vhd $ROOT/pc1500/devices/microsd1500/rtl/sd_pkg.vhd $ROOT/pc1500/devices/microsd1500/tb/sd_card_model.vhd $HERE/sim/tb_pc1500_emu.vhd
# TOP=1: the top level over its UART (sim/tb_nano_top.vhd) instead of the ROM run
if [ "${TOP:-0}" = 1 ]; then
    ghdl_a $HERE/rtl/nano_sys.vhd $HERE/rtl/nano_top.vhd $HERE/sim/bridge/uart_host_pkg.vhd $HERE/sim/tb_nano_top.vhd
    "$GHDL" -e --std=08 -frelaxed --workdir="$B" -P"$B/cpu5801" -o "$B/tb_nano_top" tb_nano_top 2>&1 | grep -v "ld: warning" || true
    DG=true; [ "${DBG:-1}" = 0 ] && DG=false
    "$B/tb_nano_top" -gDBG=$DG --ieee-asserts=disable > "$B/top.log" 2>&1 || true
    grep -E "FAIL|PASS|ok:|TIMEOUT" "$B/top.log" || true
    grep -q PASS "$B/top.log" && ! grep -q FAIL "$B/top.log"
    exit
fi
"$GHDL" -e --std=08 -frelaxed --workdir="$B" -P"$B/cpu5801" -o "$B/tb_pc1500_emu" tb_pc1500_emu 2>&1 | grep -v "ld: warning" || true
RUN=${1:-100}; KEYS=${2:-}; SKIP=${SKIP:-0}
XR=false; [ "${XRAM:-0}" = 1 ] && XR=true
WL=; [ -n "${PLTLOG:-}" ] && [ "$PLTLOG" != 0 ] && WL=-gPLTLOG=true
[ "${TAPE_LOOP:-0}" = 1 ] && WL="$WL -gTAPE_LOOP=true"
[ -n "${TAPE_PRE:-}" ] && WL="$WL -gTAPE_LOOP=true -gTAPE_PRE=$TAPE_PRE"   # TAPE_PRE=HEX: bytes already on the tape
[ -n "${WRLOG:-}" ] && [ "$WRLOG" != 0 ] && WL="$WL -gWRLOG=true"
# WRLOG=1: log the CPU writes to 7000H-77FFH (the display). WRLOG=LO-HI (hex): another window. "WR:" lines of build/run.log.
case "${WRLOG:-}" in *-*) WL="$WL -gWR_LO=$((16#${WRLOG%-*})) -gWR_HI=$((16#${WRLOG#*-}))";; esac
# BUS=T0-T1 (microseconds): log every bus cycle in that time ("BUS:" lines of build/run.log)
case "${BUS:-}" in *-*) WL="$WL -gBUS_T0=${BUS%-*} -gBUS_T1=${BUS#*-}";; esac
# LONG=FROM,MS: taps from index FROM (0 = first) hold the key MS milliseconds (default 40)
case "${LONG:-}" in *,*) WL="$WL -gLONG_FROM=${LONG%,*} -gLONG_MS=${LONG#*,}";; esac
# FEED=MS,LEN: the host presses the CE-150 paper feed key at MS ms for LEN ms (default 100)
case "${FEED:-}" in *,*) WL="$WL -gFEED_MS=${FEED%,*} -gFEED_LEN=${FEED#*,}";; ?*) WL="$WL -gFEED_MS=$FEED";; esac
# TAP_MS=N: each tap holds the key N ms and releases it N ms (default 40)
[ -n "${TAP_MS:-}" ] && WL="$WL -gTAP_MS=$TAP_MS"
[ "${IWS:-0}" = 1 ] && WL="$WL -gIWS=true"       # IWS=1: with the IWS video interface, "IWS..." lines in build/run.log
[ "${CE155:-1}" = 0 ] && WL="$WL -gCE155=false"   # CE155=0: without the CE-155
[ "${CE150:-1}" = 0 ] && WL="$WL -gCE150=false"   # CE150=0: without the CE-150
[ "${MICROSD:-1}" = 0 ] && WL="$WL -gMICROSD=false"   # MICROSD=0: without the microSD interface
# CARD=FILE: a microSD card (sectors as text, from fatcard.py --hex). CARD_DUMP=FILE: the card after the run
[ -n "${CARD:-}" ] && WL="$WL -gCARD=$CARD -gCARD_DUMP=${CARD_DUMP:-}"
XI=; [ -n "${XRAM_INIT:-}" ] && XI="-gXRAM_INIT=$XRAM_INIT"   # preload file of the extended RAM, absolute path
# CLK_HZ: clock of the simulation. Default 27000000, as the board. A lower one is faster (10400000: 8 clocks per pOS)
WL="$WL -gCLK_HZ=${CLK_HZ:-27000000}"
# SER_IN=HEX, SER_AT=N: the host sends these bytes to the CE-158 after tap N. GAPS=DIGITS: extra 500 ms steps after each tap
[ -n "${SER_IN:-}" ] && WL="$WL -gSER_IN=$SER_IN -gSER_AT=${SER_AT:-0}"
[ -n "${GAPS:-}" ] && WL="$WL -gGAPS=$GAPS"
[ -n "$KEYS" ] && set -- -gTAPS="$KEYS" -gXRAM=$XR $XI $WL || set -- -gXRAM=$XR $XI $WL
"$B/tb_pc1500_emu" -gRUN_MS="$RUN" -gSKIP="$SKIP" "$@" --ieee-asserts=disable | tee "$B/run.log" | grep -v "^IWS\|^TRACE:\|^SER:\|^CHK:\|^WR:\|^BUS:\|^AUX:\|^PLT:\|^CMT:\|^TAPE:" | python3 "$HERE/tools/show.py"
grep -q PASS "$B/run.log"

#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# GHDL testbenches of the KVM1500 bridge (rtl/bridge, sim/bridge).
#   tools/test_bridge.sh          all clocks
#   QUICK=1 tools/test_bridge.sh  without the slow and fast clock runs
# WAVES=1 writes build/bridge/<name>.ghw. Needs GHDL (GHDL=). Exit status 1 if a bench fails.
set -eu
HERE=$(cd "$(dirname "$0")/.." && pwd)
GHDL=${GHDL:-$(command -v ghdl || echo "$HOME/ghdl/bin/ghdl")}
[ -x "$GHDL" ] || { echo "ghdl not found: set GHDL=" >&2; exit 1; }
W=${BUILD:-$HERE/build}/bridge
mkdir -p "$W"
R=$HERE/rtl/bridge
S=$HERE/sim/bridge
"$GHDL" -a --std=08 --workdir="$W" \
    "$R/kvm_pkg.vhd" "$R/uart_rx.vhd" "$R/uart_tx.vhd" "$R/sync_fifo.vhd" \
    "$R/frame_rx.vhd" "$R/frame_tx.vhd" "$R/kvm_keymatrix.vhd" "$R/kvm_bridge.vhd" \
    "$S/emu_stub.vhd" "$S/uart_host_pkg.vhd" "$S/tb_uart.vhd" "$S/tb_sync_fifo.vhd" "$S/tb_keymatrix.vhd" "$S/tb_kvm_bridge.vhd" "$S/tb_bridge_uart.vhd"
# run NAME TB [generic options]: one simulation, log in $W/NAME.log
run() {
    name=$1; tb=$2; shift 2
    [ -z "${WAVES:-}" ] || set -- "$@" "--wave=$W/$name.ghw"
    "$W/$tb" "$@" > "$W/$name.log" 2>&1 || true
    grep -E "FAIL|PASS|error|TIMEOUT" "$W/$name.log" || true
    if ! grep -q PASS "$W/$name.log" || grep -q FAIL "$W/$name.log"; then
        echo "$name FAILED (see $W/$name.log)" >&2; exit 1
    fi
}
for tb in tb_uart tb_sync_fifo tb_keymatrix tb_kvm_bridge tb_bridge_uart; do
    "$GHDL" -e --std=08 --workdir="$W" -o "$W/$tb" "$tb" 2>&1 | grep -v "^ld: warning" || true
    run "$tb" "$tb"
done
# The buffers in block RAM (nano_sys without nano_dbg)
run tb_kvm_bridge_block tb_kvm_bridge -gBLOCK_RAM=true
run tb_bridge_uart_block tb_bridge_uart -gBLOCK_RAM=true
# Other clocks. Slow: 1.35 MHz bridge bench, 1.8432 MHz (16 clocks a bit) at 115200 baud.
# Fast: 270 MHz, where CLK_HZ * 10 does not fit 31 bits.
if [ -z "${QUICK:-}" ]; then
    run tb_kvm_bridge_slow tb_kvm_bridge -gCLK_HZ=1350000
    run tb_kvm_bridge_fast tb_kvm_bridge -gCLK_HZ=270000000
    run tb_bridge_uart_slow tb_bridge_uart -gCLK_HZ=1843200
    run tb_bridge_uart_fast tb_bridge_uart -gCLK_HZ=270000000
fi
echo "all bridge testbenches passed"

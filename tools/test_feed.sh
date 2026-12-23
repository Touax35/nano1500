#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Full paper feed on the board: the host presses the CE-150 feed key (byte A1 on the aux channel) at 1000 ms
# and releases it (A0) at 1200 ms. PB7 rises, IF1 of the LH5811 is set, INT goes to the IRQ pin of the LH5810,
# MI runs the CE-150 ROM, and the plotter must feed the paper. Without the key, the paper does not move.
# About 3 minutes. Needs GHDL.
set -eu
HERE=$(cd "$(dirname "$0")/.." && pwd)
last_y() { grep '^PLT' "$1" | tail -1 | awk '{print $4}'; }
PLTLOG=1 "$HERE/tools/test.sh" 1600 >/dev/null 2>&1 || true
Y0=$(last_y "$HERE/build/run.log")
PLTLOG=1 FEED=1000,200 "$HERE/tools/test.sh" 1600 >/dev/null 2>&1 || true
Y1=$(last_y "$HERE/build/run.log")
echo "paper position without the key: $Y0, with the key held 200 ms: $Y1"
D=$((Y0 - Y1))
if [ "$D" -ge 100 ]; then echo "PASS: the feed key moved the paper by $D steps"; else echo "FAIL: the paper did not feed"; exit 1; fi

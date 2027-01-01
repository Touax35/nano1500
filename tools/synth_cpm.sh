#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# CP/M-5801 on the Tang Nano 20K: synthesis, place and route, bitstream.
#   tools/synth_cpm.sh           build/cpm/nano_cpm.fs, with the IWS Video Interface
#   tools/synth_cpm.sh terminal  build/cpm/nano_cpm_terminal.fs, with the terminal
#   tools/synth_cpm.sh video     build/cpm/video_test.fs, the screen of the terminal alone
# VIDEO_MODE=0 (800x480, default) or 1 (1280x720), for the terminal. SEED= the seed of nextpnr.
# PNR=0: netlist only. BUILD= sets the directory (default build/cpm).
# Needs GHDL (GHDL=), Yosys, nextpnr and gowin_pack (.venv), and for the machine ../cpu5801,
# ../pc1500 and ../cpm5801 (the boot ROM, made with ../as5801).
set -eu
HERE=$(cd "$(dirname "$0")/.." && pwd)
ROOT=$(cd "$HERE/.." && pwd)
GHDL=${GHDL:-$(command -v ghdl || echo "$HOME/ghdl/bin/ghdl")}
WHAT=${1:-iws}
OUT=${BUILD:-$HERE/build/cpm}
B=$OUT/$WHAT
XG=
mkdir -p "$B/cpu5801"
V="$HERE/rtl/video/common/gowin_prims.vhd $HERE/rtl/video/common/tmds_encoder.vhd $HERE/rtl/video/common/hdmi_out.vhd $HERE/rtl/video/cpm/font_pkg.vhd $HERE/rtl/video/cpm/text_display.vhd $HERE/rtl/video/cpm/text_hdmi.vhd $HERE/rtl/video/cpm/terminal.vhd"
ghdl_a() { "$GHDL" -a --std=08 -frelaxed --workdir="$B" -P"$B/cpu5801" "$@"; }
if [ "$WHAT" = video ]; then
    TOP=video_test_top; CST=$HERE/board/video_test.cst; FS=$OUT/video_test.fs
    XG=-gVIDEO_MODE=${VIDEO_MODE:-0}
    ghdl_a $V $HERE/rtl/video/cpm/video_test_top.vhd
else
    TOP=cpm_top
    case $WHAT in
        iws) CST=$HERE/board/cpm_iws.cst; FS=$OUT/nano_cpm.fs ;;
        terminal) CST=$HERE/board/cpm.cst; FS=$OUT/nano_cpm_terminal.fs
                  XG="-gIWS=false -gVIDEO_MODE=${VIDEO_MODE:-0}" ;;
        *) echo "unknown build $WHAT" >&2; exit 2 ;;
    esac
    "$HERE/tools/cpm_files.sh" "$B"
    for f in $(cat "$B/cpu5801.files"); do
        "$GHDL" -a --std=08 -frelaxed --work=cpu5801 --workdir="$B/cpu5801" "$f"
    done
    ghdl_a $(cat "$B/rtl.files")
fi
"$GHDL" --synth --std=08 -frelaxed --workdir="$B" -P"$B/cpu5801" $XG --out=verilog $TOP > "$B/$TOP.v" 2> "$B/ghdl.log" || { cat "$B/ghdl.log"; exit 1; }
yosys -q -l "$B/yosys.log" -p "read_verilog $B/$TOP.v; synth_gowin -top $TOP -json $B/$TOP.json"
[ "${PNR:-1}" = 0 ] && exit 0
PATH=$HERE/.venv/bin:$PATH
NEXTPNR=${NEXTPNR:-$(command -v nextpnr-himbaechel || echo yowasp-nextpnr-himbaechel-gowin)}
rm -f "$B/pnr.json" "$FS"
$NEXTPNR -q -l "$B/pnr.log" --json "$B/$TOP.json" --write "$B/pnr.json" --device GW2AR-LV18QN88C8/I7 \
    --vopt family=GW2A-18C --vopt cst="$CST" --freq 27 --seed ${SEED:-1}
gowin_pack -d GW2A-18C -o "$FS" "$B/pnr.json"
grep -E "Max frequency|LUT4:|BSRAM:|DFF:" "$B/pnr.log" || true
echo "$FS"

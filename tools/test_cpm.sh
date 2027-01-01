#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Tests of the CP/M machine of the nano board in GHDL:
#   1. the terminal (sim/tb_terminal.vhd);
#   2. CP/M on cpm_core (sim/tb_cpm.vhd): boot from the SD card model, commands on the serial line
#      and on the PC-1500 keyboard, a write to the card. Then the card is checked with cpmtools.
#   3. the screen: the text that the console got must be in the picture (tools/cpm_screen.py).
# CARD=fat32 (default): a FAT32 card with a.img. CARD=raw: an old card, without a file system.
# CARD=DIR: the card after tools/test_microsd.py in DIR (its BUILD), with the same a.img. So CP/M runs from a card that
# the PC-1500 wrote to. Give it an a.img of cpm5801 with hello.txt (the a.img of a CARD=fat32 run).
# VIDEO=terminal tests the machine without the IWS Video Interface (cpm_top with IWS => false).
# BUILD= sets the directory (default build/cpm). STOP=TIME limits the simulation. Needs GHDL (GHDL=), cpmtools, ../cpu5801, ../pc1500,
# ../cpm5801, ../as5801.
set -eu
HERE=$(cd "$(dirname "$0")/.." && pwd)
ROOT=$(cd "$HERE/.." && pwd)
GHDL=${GHDL:-$(command -v ghdl || echo "$HOME/ghdl/bin/ghdl")}
VIDEO=${VIDEO:-iws}
CARD=${CARD:-fat32}
case $VIDEO in
    iws) IWS=true; B=${BUILD:-$HERE/build/cpm}/sim ;;
    terminal) IWS=false; B=${BUILD:-$HERE/build/cpm}/sim_terminal ;;
    *) echo "VIDEO is iws or terminal" >&2; exit 2 ;;
esac
rm -rf "$B"; mkdir -p "$B/cpu5801" "$B/term"

"$GHDL" -a --std=08 --workdir="$B/term" "$HERE/rtl/video/cpm/terminal.vhd" "$HERE/sim/tb_terminal.vhd"
(cd "$B/term" && "$GHDL" --elab-run --std=08 --workdir="$B/term" -o tb_terminal tb_terminal 2>&1) > "$B/terminal.log" || true
if ! grep -q "done" "$B/terminal.log" || grep -q "FAILED" "$B/terminal.log"; then cat "$B/terminal.log"; exit 1; fi
echo "PASS: terminal"

"$HERE/tools/cpm_files.sh" "$B"
make -s -C "$ROOT/cpm5801" nano >/dev/null
printf 'Hello from the card.\r\n\032' > "$B/hello.txt"
cp "$ROOT/cpm5801/build/nano/a.img" "$B/a.img"
cp "$ROOT/cpm5801/os/diskdefs" "$B/diskdefs"
(cd "$B" && cpmcp -f cpm5801 a.img hello.txt 0:hello.txt)
case $CARD in
    fat32)
        python3 "$ROOT/pc1500/devices/microsd1500/tb/fatcard.py" --hex --list "$B/card.lst" "$B/card.hex" "$B/a.img" ;;
    raw)
        # the first 64 KB of A: as the card model wants them: "<block> <1024 hex digits>" (A: starts at block 0)
        echo "a.img 0 501" > "$B/card.lst"
        python3 - "$B/a.img" "$B/card.hex" <<'EOF'
import sys
img = open(sys.argv[1], 'rb').read()
with open(sys.argv[2], 'w') as f:
    for n in range(128):
        f.write('%d %s\n' % (n, img[n * 512:n * 512 + 512].hex().upper()))
EOF
        ;;
    */*)
        cp "$CARD/a.img" "$B/a.img"; cp "$CARD/card.lst" "$B/card.lst"; cp "$CARD/after.hex" "$B/card.hex" ;;
    *) echo "CARD is fat32, raw or a directory" >&2; exit 2 ;;
esac
ghdl_a() { "$GHDL" -a -O2 --std=08 -frelaxed --workdir="$B" -P"$B/cpu5801" "$@"; }
for f in $(cat "$B/cpu5801.files"); do
    "$GHDL" -a -O2 --std=08 -frelaxed --work=cpu5801 --workdir="$B/cpu5801" "$f"
done
# the machine without the bridge frames, the HDMI output, the terminal and the top level
ghdl_a $(grep -vE '/(gowin|font|tmds|hdmi|iws_hdmi|text_|terminal|cpm_top|kvm_bridge|frame_|uart_|sync_fifo|kvm_pkg)[^/]*$' "$B/rtl.files") \
    "$ROOT/pc1500/devices/microsd1500/rtl/sd_pkg.vhd" "$ROOT/pc1500/devices/microsd1500/tb/sd_card_model.vhd" \
    "$HERE/sim/tb_cpm.vhd"
"$GHDL" -e -O2 --std=08 -frelaxed --workdir="$B" -P"$B/cpu5801" -o "$B/tb_cpm" tb_cpm 2>&1 | grep -v "ld: warning" || true
(cd "$B" && ./tb_cpm -gIWS=$IWS --ieee-asserts=disable ${STOP:+--stop-time=$STOP} 2>&1) > "$B/run.log" || true
grep -v "ld: warning" "$B/run.log" || true
cat "$B/console.log"
grep -q "PASS" "$B/run.log"
if grep -qE "FAILED|MODEL:" "$B/run.log"; then exit 1; fi
# the card after the run: the new file must be there, and nothing may change outside a.img
python3 - "$B/dump.hex" "$B/a.img" "$B/after.img" "$B/card.lst" "$B/card.hex" <<'EOF'
import sys
img = bytearray(open(sys.argv[2], 'rb').read())
where, pos = {}, 0
for line in open(sys.argv[4]):                  # "a.img <first sector> <sectors>", in the order of the file
    name, first, count = line.split()
    if name == "a.img":
        for n in range(int(count)):
            where[int(first) + n] = pos + n
        pos += int(count)
size = len(img)
old = dict(line.split() for line in open(sys.argv[5]))
for line in open(sys.argv[1]):
    n, data = line.split()
    if int(n) in where:
        k = where[int(n)] * 512
        img[k:k + 512] = bytes.fromhex(data)
    elif old.get(n) != data:
        sys.exit("FAILED: the sector %s, outside a.img, changed" % n)
open(sys.argv[3], 'wb').write(img[:size])
EOF
(cd "$B" && cpmls -f cpm5801 after.img) | tee "$B/ls.txt"
grep -qi "t.com" "$B/ls.txt"
[ "$IWS" = false ] || python3 "$HERE/tools/cpm_screen.py" "$B/console.raw" "$B/screen.txt"
echo "PASS: CP/M on the nano machine, video: $VIDEO, card: $CARD"

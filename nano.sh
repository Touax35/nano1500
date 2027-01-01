#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Launcher: loads the bitstream into the Tang Nano 20K, starts the KVM1500 daemon, and opens the
# PC-1500 window. Closing the window stops the daemon that this script started.
#
#   ./nano.sh [options] [-- nano_view options]
#     --no-load       do not load the bitstream (the board already runs it)
#     --flash         write the bitstream to the flash (kept at power off) and not to the SRAM
#     --bitstream F   the bitstream (default board/nano.fs)
#     --cpm           the board runs CP/M: show its key table in the window. This is the default when the
#                     name of the bitstream holds "cpm". Give it with --no-load
#     --port P        serial port of the BL616 (default: the daemon finds it)
#     --dir D         folder of the daemon socket (default build/run)
#     --paper         also open the CE-150 paper window (host/nano_paper)
#     --tape-record F  CSAVE: write the tape to F (.bin raw bytes, or .wav sound) when the relay goes off
#     --tape-play F    CLOAD: play the tape F (.bin or .wav) when the relay comes on
#                     (--paper and the tape options start tools/ce150tape.py on D/aux, nano_paper reads D/paper)
#     --serial-link P one more link to the serial port of the CE-158, for example /dev/cu.ce158
#                     (a link in /dev needs root). The port is always at D/console
#   Options after -- go to nano_view, e.g.  ./nano.sh -- --headless --bmp shot.bmp --seconds 5
# Needs openFPGALoader, the .venv of this folder (pyserial, see requirements.txt) and SDL3
# (host/nano_view is built if it is missing).
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
LOAD=1; CPM=0; PAPER=0; TREC=; TPLAY=; FLASH=; BIT=$HERE/board/nano.fs; PORT=; SLINK=; DIR=$HERE/build/run
while [ $# -gt 0 ]; do
    case $1 in
        --no-load) LOAD=0 ;;
        --cpm) CPM=1 ;;
        --paper) PAPER=1 ;;
        --tape-record) TREC=$2; shift ;;
        --tape-play) TPLAY=$2; shift ;;
        --flash) FLASH=-f ;;
        --bitstream) BIT=$2; shift ;;
        --port) PORT=$2; shift ;;
        --dir) DIR=$2; shift ;;
        --serial-link) SLINK=$2; shift ;;
        --) shift; break ;;
        -h|--help) sed -n 3,20p "$0"; exit 0 ;;
        *) echo "unknown option $1 (see --help)" >&2; exit 2 ;;
    esac
    shift
done

PY=$HERE/.venv/bin/python
[ -x "$PY" ] || { echo "no $PY: run  python3 -m venv .venv && .venv/bin/pip install -r requirements.txt" >&2; exit 2; }
"$PY" -c "import serial" 2>/dev/null || { echo "pyserial is missing in .venv: .venv/bin/pip install -r requirements.txt" >&2; exit 2; }
[ -x "$HERE/host/nano_view" ] && { [ "$PAPER" = 0 ] || [ -x "$HERE/host/nano_paper" ]; } || make -C "$HERE/host" >/dev/null || { echo "cannot build host/nano_view (needs SDL3)" >&2; exit 2; }

if [ "$LOAD" = 1 ]; then
    case ${BIT##*/} in *cpm*) CPM=1 ;; esac
    [ -f "$BIT" ] || { echo "no bitstream $BIT: run  PATH=\$PWD/.venv/bin:\$PATH make -C board" >&2; exit 2; }
    command -v openFPGALoader >/dev/null || { echo "openFPGALoader not found" >&2; exit 2; }
    # a daemon of an earlier run holds the serial port, and the load resets the board
    echo "loading $BIT"
    openFPGALoader -b tangnano20k $FLASH "$BIT" >/dev/null || { echo "load failed (is the board plugged in?)" >&2; exit 1; }
fi

mkdir -p "$DIR"
SOCK=$DIR/control.sock
rm -f "$SOCK"
set --  "$@"
DPORT=; [ -n "$PORT" ] && DPORT="--port $PORT"
# shellcheck disable=SC2086
"$PY" "$HERE/host/kvm1500d.py" $DPORT ${SLINK:+--serial-link "$SLINK"} --dir "$DIR" > "$DIR/kvm1500d.log" 2>&1 &
DAEMON=$!
PAPERPID=
HUBPID=
trap 'kill $DAEMON $PAPERPID $HUBPID 2>/dev/null || true' EXIT INT TERM

n=0
while [ ! -S "$SOCK" ]; do
    kill -0 $DAEMON 2>/dev/null || { echo "the daemon stopped:" >&2; tail -3 "$DIR/kvm1500d.log" >&2; exit 1; }
    n=$((n + 1)); [ $n -gt 100 ] && { echo "no socket $SOCK" >&2; exit 1; }
    sleep 0.1
done
sleep 1
"$PY" "$HERE/host/kvm1500ctl.py" --sock "$SOCK" read 0x0000 4 | grep -q "^4b 56 15 02" \
    || { echo "the board does not answer (wrong bitstream?)" >&2; exit 1; }
if [ "$CPM" = 1 ]; then
    SERIAL="Serial console"
    cat <<'KEYS'
board ready, CP/M. Close the window to stop.
  Ctrl-C       Ctrl+C or F12             ESC          F8
  Ctrl-letter  Ctrl+letter               TAB          right arrow
  Erase        Backspace                 [ ] _        F9, then ( ) -
  Erase line   F7                        abc / ABC    F10
KEYS
else
    SERIAL="CE-158 serial port"
    echo "board ready. Keys: F12 ON, Delete DEL, then type NEW0 and Enter. Close the window to stop."
fi
echo "$SERIAL: ${SLINK:-$DIR/console} -> $(readlink "$DIR/console")"
if [ "$PAPER" = 1 ] || [ -n "$TREC" ] || [ -n "$TPLAY" ]; then
    # one process owns the aux PTY: the hub passes the plot packets on to the paper window
    "$PY" "$HERE/tools/ce150tape.py" --aux "$DIR/aux" --paper "$DIR/paper" ${TREC:+--record "$TREC"} ${TPLAY:+--play "$TPLAY"} &
    HUBPID=$!
    sleep 1
    # The board runs from the load on, so the paper misses the first move of the carriage: the ROM
    # has parked it at X 45 before the hub reads.
    [ "$PAPER" = 1 ] && { "$HERE/host/nano_paper" --in "$DIR/paper" --x 45 & PAPERPID=$!; }
fi
[ "$CPM" = 1 ] && set -- --cpm "$@"
"$HERE/host/nano_view" --socket "$SOCK" "$@"

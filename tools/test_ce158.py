#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Runs the PC-1500 board with its CE-158 in GHDL, and compares two BASIC sessions with the Sail emulator.

  tools/test_ce158.py            both sessions at 10.4 MHz (8 clocks per pOS), at the same time
  tools/test_ce158.py --clk 27000000     at the clock of the board (20 clocks per pOS, about 3 times slower)

  print     SETCOM 2400,8,N,1, SETDEV PO, LPRINT 123: the CE-158 sends the text
  terminal  TERMINAL, F4, H: the CE-158 sends XON and H, and the LCD shows the bytes of the host

The expected bytes and the LCD text are those of sail5801 (cpu_sail --ce158) for the same keys.
Environment: GHDL, CPU5801_DIR, as tools/test.sh.
"""
import argparse, os, subprocess, sys
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "host"))
import pc1500keys as K
import pc1500display as D

km = K.KeyMap.load()
ON, DEL, ENTER = [(0, 8)], [km.pos("SHIFT"), km.pos("LEFT")], [km.pos("ENTER")]


def text(t):
    """Taps of a text, as (column, row)."""
    return [tuple(e[-3:-1]) for e in km.type_text(t) if e[-1]]


def session(steps):
    """steps: (taps, extra 500 ms steps after the last one) -> TAPS and GAPS strings."""
    taps, gaps = "", ""
    for keys, gap in steps:
        taps += "".join("%d%d" % k for k in keys)
        gaps += "0" * (len(keys) - 1) + str(gap)
    return taps, gaps


START = [(ON, 0), (DEL, 0), (text("NEW0") + ENTER, 1)]
SESSIONS = {
    "print": dict(steps=START + [(text("SETCOM 2400,8,N,1") + ENTER, 1), (text("SETDEV PO") + ENTER, 1),
                                 (text("LPRINT 123") + ENTER, 1)],
                  ser_in=b"", expect=b" 123\r", lcd=None),
    "terminal": dict(steps=START + [(text("TERMINAL") + ENTER, 9), ([km.pos("F4")], 1), (text("H"), 2)],
                     ser_in=b"OK42\r", expect=b"\x11H", lcd="OK42"),
}


def glyphs(s):
    """The columns that Sail shows for the text (the ROM font, 5 columns and a space)."""
    font = {"O": (0x3E, 0x41, 0x41, 0x41, 0x3E), "K": (0x7F, 0x08, 0x14, 0x22, 0x41),
            "4": (0x18, 0x14, 0x12, 0x7F, 0x10), "2": (0x42, 0x61, 0x51, 0x49, 0x46)}
    return [c for ch in s for c in font[ch] + (0,)]


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--clk", type=int, default=10400000)
    ap.add_argument("sessions", nargs="*", default=list(SESSIONS))
    a = ap.parse_args()
    runs = {}
    for name in a.sessions:
        s = SESSIONS[name]
        taps, gaps = session(s["steps"])
        b = os.path.join(HERE, "..", "build", "ce158_" + name)
        os.makedirs(b, exist_ok=True)
        env = dict(os.environ, BUILD=os.path.abspath(b), GAPS=gaps, CLK_HZ=str(a.clk),
                   SER_IN=s["ser_in"].hex().upper(), SER_AT=str(len(taps) // 2 - 1))
        out = open(os.path.join(b, "out.txt"), "w")
        runs[name] = b, subprocess.Popen([os.path.join(HERE, "test.sh"), "1300", taps], env=env,
                                         stdout=out, stderr=subprocess.STDOUT, cwd=b)
    fails = 0
    for name, (b, p) in runs.items():
        rc = p.wait()
        lines = open(os.path.join(b, "run.log"), errors="replace").read().splitlines()
        got = bytes(int(l.split()[1], 16) for l in lines if l.startswith("SER:"))
        pic = [l for l in lines if l.startswith("DISP:")]
        cols = D.decode(bytes(int(x, 16) for x in pic[-1].split()[1:])) if pic else []
        s = SESSIONS[name]
        ok = rc == 0 and got == s["expect"]
        if s["lcd"]:
            g = glyphs(s["lcd"])
            ok = ok and list(cols[:len(g)]) == g
        print("%s: %s, CE-158 sent %r (expect %r)" % ("PASS" if ok else "FAIL", name, got, s["expect"]))
        if s["lcd"] or not ok:
            print("\n".join(D.render_text(cols)) if cols else "no picture")
        fails += not ok
    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()

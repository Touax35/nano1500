#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Runs the PC-1500 board with the IWS video interface in GHDL: the unmodified ROM of the
card, BASIC commands typed on the keyboard, and the screen read through the display port
of the card after each command.

  tools/test_iws.py                  the session of SESSION, with its checks
  tools/test_iws.py --type 'CLS'     only these lines after NEW0, print the screens
  tools/test_iws.py --clk 27000000   at the clock of the board (default 10.4 MHz)

Environment: GHDL, CPU5801_DIR, as tools/test.sh. BUILD: where to put iws_session (default build).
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


def screens(lines):
    """One (lcd text, mode, columns, cursor, rows, colors) for each picture of the run."""
    out, lcd = [], ""
    for i, l in enumerate(lines):
        if l.startswith("DISP:"):
            lcd = "".join(D.render_text(D.decode(bytes(int(x, 16) for x in l.split()[1:]))) or [])
        if l.startswith("IWSR:"):
            mode, cols, r10, cursor = map(int, l.split()[1:])
            vram = bytes.fromhex(lines[i + 1].split()[1])
            color = bytes.fromhex(lines[i + 2].split()[1])
            cols = cols or 80
            rows = ["".join(chr(c) if 32 <= c < 127 else (" " if c in (0, 13) else "?")
                            for c in vram[r * cols:(r + 1) * cols]).rstrip() for r in range(25)]
            out.append(dict(mode=mode, cols=cols, cursor=cursor, r10=r10, rows=rows, color=color, lcd=lcd))
    return out


def show(s):
    print("mode %d, %d columns, cursor %d, R10 %d, colors %s" % (
        s["mode"], s["cols"], s["cursor"], s["r10"], sorted(set(s["color"]))))
    for n, r in enumerate(s["rows"]):
        if r:
            print("%2d |%s" % (n, r))


def at(s, text, row=None, col=None):
    """True when text is on the screen, at that row and column when given."""
    rows = s["rows"] if row is None else [s["rows"][row]]
    if col is None:
        return any(text in r for r in rows)
    return any(r[col:col + len(text)] == text for r in rows)


# (line to type, extra 500 ms steps after it, what the screen must show then)
SESSION = [
    ("CLS", 2, "the screen is clear",
     lambda s: not at(s, "NEW0") and not at(s, "CLS")),
    ('CURSOR 10,5:PRINT "AB"', 2, "AB at row 5, column 10",
     lambda s: at(s, "AB", 5, 10)),
    ("BACKGR 1,6", 4, "color RAM holds 16H: blue background, yellow characters",
     lambda s: set(s["color"]) == {0x16}),
    ("CONSOLE 40", 4, "40 columns",
     lambda s: s["cols"] == 40 and s["mode"] & 1),
    ("CONSOLE I", 2, "inverse picture",
     lambda s: s["mode"] & 2),
    ("CONSOLE 2", 2, "second character set",
     lambda s: s["mode"] & 4),
    ("CONSOLE 80", 4, "80 columns",
     lambda s: s["cols"] == 80 and not s["mode"] & 1),
    ("10 REM IWS", 2, "the program line is entered",
     lambda s: at(s, "REM")),
    ("LIST", 6, "the program line is listed",
     lambda s: at(s, "10") and at(s, "REM")),
]


def run(commands, clk, name):
    """Cold start, NEW0, then each command and ENTER. Returns the screen after each ENTER."""
    steps = [(ON, 0), (DEL, 0), (text("NEW0") + ENTER, 1)] + [(text(c) + ENTER, g) for c, g in commands]
    taps, gaps, ends = "", "", []
    for keys, gap in steps:
        taps += "".join("%d%d" % k for k in keys)
        gaps += "0" * (len(keys) - 1) + str(gap)
        ends.append(len(taps) // 2)
    b = os.path.join(os.path.abspath(os.environ.get("BUILD") or os.path.join(HERE, "..", "build")), "iws_" + name)
    os.makedirs(b, exist_ok=True)
    # With the card the ROM also writes each key to the video screen. A key that comes while it
    # does that is lost, so the taps are slower than those of the other tests.
    env = dict(os.environ, BUILD=b, GAPS=gaps, CLK_HZ=str(clk), IWS="1", TAP_MS="80")
    with open(os.path.join(b, "out.txt"), "w") as out:
        rc = subprocess.call([os.path.join(HERE, "test.sh"), "1300", taps], env=env,
                             stdout=out, stderr=subprocess.STDOUT, cwd=b)
    all_screens = screens(open(os.path.join(b, "run.log"), errors="replace").read().splitlines())
    if rc or len(all_screens) != ends[-1] + 1:
        sys.exit("FAIL: the run did not complete, see %s" % os.path.join(b, "out.txt"))
    return [all_screens[0]] + [all_screens[e] for e in ends]


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--clk", type=int, default=10400000)
    ap.add_argument("--type", action="append", default=[], help="a line to type after NEW0")
    a = ap.parse_args()
    if a.type:
        for n, s in zip(["start", "ON", "DEL", "NEW0"] + a.type,
                        run([(c, 2) for c in a.type], a.clk, "explore")):
            print("--- after %s, LCD: %s" % (n, s["lcd"]))
            show(s)
        return
    got = run([(c, g) for c, g, _, _ in SESSION], a.clk, "session")
    checks = [("start", "the ROM of the card shows the start message", got[0],
               lambda s: at(s, "NEW0? :CHECK", 0, 0) and s["cols"] == 80 and s["mode"] == 0)]
    checks += [(c, what, s, f) for (c, _, what, f), s in zip(SESSION, got[4:])]
    failed = 0
    for name, what, s, f in checks:
        ok = bool(f(s))
        failed += not ok
        print("%s: %-24s %s" % ("ok  " if ok else "FAIL", name, what))
        if not ok:
            show(s)
    print("FAIL: %d of %d checks" % (failed, len(checks)) if failed else "PASS: %d checks" % len(checks))
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Tests host/nano_paper with made-up packets of CE150_link (no board, no window).

It draws a square in black, a diagonal in red, moves with the pen up, and checks the packet count,
the pen position that nano_paper prints, the SVG paths and the PNG file.
Needs host/nano_paper (make -C host nano_paper).
"""
import os, re, subprocess, sys, tempfile
HERE = os.path.dirname(os.path.abspath(__file__))
EXE = os.path.join(HERE, "..", "host", "nano_paper")


def pkt(color, pen, dx, dy):
    dy = -dy                                        # the paper feed counts down: the host draws down
    return bytes([0x80 | color << 5 | pen << 4, dx & 0x7F, dy & 0x7F])


def main():
    data = b""
    data += pkt(0, 0, 10, 10)                       # pen up: move to 10,10
    data += pkt(0, 1, 40, 0) + pkt(0, 1, 0, 40) + pkt(0, 1, -40, 0) + pkt(0, 1, 0, -40)   # black square
    data += pkt(3, 0, 50, 0)                        # pen up
    data += pkt(3, 1, 30, 30)                       # red diagonal
    data += b"\x05\x06"                             # stray payload bytes: ignored
    data += bytes([0x81, 0x25, 0x01]) + bytes([0x82, 0x01, 0x03])   # tape packets: the paper skips them
    data += pkt(1, 1, -64, 63)                      # extremes of the 7 bit range, blue
    for _ in range(12):                              # a reverse feed: the paper goes back, at most 500 steps
        data += pkt(0, 0, 0, -63)
    with tempfile.TemporaryDirectory() as d:
        f, svg, png = (os.path.join(d, n) for n in ("aux.bin", "p.svg", "p.png"))
        open(f, "wb").write(data)
        r = subprocess.run([EXE, "--in", f, "--headless", "--svg", svg, "--png", png],
                           capture_output=True, text=True, timeout=30)
        err = r.stderr
        ok = True

        def check(name, cond):
            nonlocal ok
            print(("PASS: " if cond else "FAIL: ") + name)
            ok &= bool(cond)
        m = re.search(r"(\d+) packets, (\d+) segments, pen at (-?\d+),(-?\d+)", err)
        check("nano_paper ran", r.returncode == 0 and m)
        if m:
            n, s, x, y = map(int, m.groups())
            check("20 packets", n == 20)
            check("6 segments (4 square, 1 diagonal, 1 blue)", s == 6)
            # x: 10+0 =10 ... 10+50=60, +30=90, -64 -> 26; y: 10, +30 = 40, +63 = 103, then 12 steps back of 63 stop at -500
            check("pen at 26,-500: the reverse feed stops 500 steps above the start", (x, y) == (26, -500))
        text = open(svg).read() if os.path.exists(svg) else ""
        check("svg has black, red and blue paths",
              all(c in text for c in ("#34343e", "#ae4652", "#3a4c8c")) and "#2c7358" not in text)
        check("svg has the first square side M10 10L50 10", "M10 10L50 10" in text)
        check("png is a PNG file", open(png, "rb").read(8) == b"\x89PNG\r\n\x1a\n" if os.path.exists(png) else False)
    print("ALL CHECKS PASSED" if ok else "CHECKS FAILED")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())

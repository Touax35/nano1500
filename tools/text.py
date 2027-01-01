#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Decode the "DISP:" lines of tb_pc1500_emu into text, one line of 26 characters for each picture.

usage: tools/text.py [run.log]      (default build/run.log; "-" reads stdin)

The glyphs are the 5x7 character table of the system ROM (lhconf/rom/pc1500/PC-1500.ROM, 5 columns
for each code from 3C00H in the file). A cell that matches no glyph is shown as ? and its columns
are listed after the line. A cell is 6 columns wide.
"""
import os, sys
here = os.path.dirname(os.path.abspath(__file__))
root = os.path.join(here, "..", "..")
sys.path.insert(0, os.path.join(root, "nano1500", "host"))
import pc1500display as D

rom = open(os.path.join(root, "lhconf", "rom", "pc1500", "PC-1500.ROM"), "rb").read()
glyph = {}
for c in range(0x20, 0x7F):
    glyph.setdefault(bytes(rom[0x3C00 + c * 5:0x3C00 + c * 5 + 5]), chr(c))

src = sys.argv[1] if len(sys.argv) > 1 else os.path.join(here, "..", "build", "run.log")
f = sys.stdin if src == "-" else open(src)
n = 0
for line in f:
    if not line.startswith("DISP:") or len(line.split()) < 161:   # a cut last line: the run is still going
        continue
    n += 1
    cols = D.decode(bytes(int(x, 16) for x in line.split()[1:]))
    out, bad = "", []
    for k in range(26):
        g = bytes(cols[6 * k:6 * k + 5])
        ch = glyph.get(g)
        if ch is None:
            bad.append("%d:%s" % (k, g.hex()))
            ch = "?"
        out += ch
    print("%2d |%s|%s" % (n, out, ("  unknown " + " ".join(bad)) if bad else ""))

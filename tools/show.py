#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Decode the "DISP:" lines of tb_pc1500_emu into pictures (uses host/pc1500display.py)."""
import os, sys
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "host"))
import pc1500display as D

n = 0
for line in sys.stdin:
    if not line.startswith("DISP:"):
        continue
    ram = bytes(int(x, 16) for x in line.split()[1:])
    n += 1
    print("--- picture %d" % n)
    print("\n".join(D.render_text(D.decode(ram))))
    print("annunciators:", D.annunciators(ram))
if n == 0:
    sys.exit("no picture")

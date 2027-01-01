#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""cpm_screen.py CONSOLE.RAW SCREEN.TXT: check the picture of the CP/M machine with the IWS card.

CONSOLE.RAW has the bytes of the console, one number a line. A model of the screen driver
(cpm5801/os/nano_vid.inc) makes the 80 x 25 characters from them. SCREEN.TXT is one frame of
1280 x 720 pixels, # or . for each. It must show these characters in the font of the card, and nothing
else but the cursor. tools/test_cpm.sh makes both files.
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
COLS, ROWS, Y0 = 80, 25, 85
# the shapes that iws_video.vhd puts in the font with ASCII => true, scan lines 1 to 7
ASCII = {0x27: '04040800000000', 0x5B: '1C10101010101C', 0x5C: '00201008040200',
         0x5D: '1C04040404041C', 0x60: '10100800000000'}


def font():
    t = (ROOT / 'pc1500/devices/iws/rtl/iws_rom_pkg.vhd').read_text()
    f = [int(x, 16) for x in re.findall(r'x"(..)"', t[t.index('IWS_FONT'):], re.I)]
    for code, shape in ASCII.items():
        f[code * 16:code * 16 + 16] = [0, *bytes.fromhex(shape), *[0] * 8]
    return f


def screen(data):
    """The codes that CP/M sends here: characters, CR, LF, BS, TAB."""
    s, row, col = [[32] * COLS for _ in range(ROWS)], 0, 0
    for b in data:
        down = b == 10
        if b >= 32 and b != 127:
            s[row][col] = b
            col += 1
            if col == COLS:
                col, down = 0, True
        elif b == 13:
            col = 0
        elif b == 8:
            col = max(0, col - 1)
        elif b == 9:
            col = min(COLS - 1, (col | 7) + 1)
        elif b not in (7, 10):
            sys.exit(f'FAILED: no model for the control code {b}')
        if down and row < ROWS - 1:
            row += 1
        elif down:
            s = s[1:] + [[32] * COLS]
    return s, row, col


def main():
    data = [int(x) for x in Path(sys.argv[1]).read_text().split()]
    pic = Path(sys.argv[2]).read_text().split()
    if len(pic) != 720 or any(len(line) != 1280 for line in pic):
        sys.exit('FAILED: the picture is not 1280 x 720')
    f = font()
    s, row, col = screen(data)
    wrong = 0
    for y, line in enumerate(pic):
        r, scan = divmod((y - Y0) // 2, 11)
        if not 0 <= r < ROWS:
            wrong += line.count('#')
            continue
        for c in range(COLS):
            bits = f[s[r][c] * 16 + scan]
            if (r, c) == (row, col) and scan in (8, 9):      # the cursor, on or off
                shown = line[c * 16:c * 16 + 16]
                wrong += shown not in ('#' * 16, '.' * 16)
                continue
            want = ''.join('##' if bits >> (7 - d) & 1 else '..' for d in range(8))
            wrong += line[c * 16:c * 16 + 16] != want
    print('\n'.join('|' + bytes(x).decode().rstrip() for x in s).rstrip('|\n'))
    if wrong:
        sys.exit(f'FAILED: {wrong} wrong pieces in the picture')
    print('PASS: the picture shows the console text')


main()

#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Make the VHDL package font_pkg from font8x8_basic.h.

usage: mkfont.py font8x8_basic.h OUT.vhd
The font is public domain (Daniel Hepper, from the public domain VGA fonts):
https://github.com/dhepper/font8x8. Characters 00H-7FH, 8 rows each. Bit 0 of a row is the
left pixel.
"""
import re
import sys


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    rows = re.findall(r'\{\s*((?:0x[0-9A-Fa-f]{2},\s*){7}0x[0-9A-Fa-f]{2})\s*\}', open(sys.argv[1]).read())
    if len(rows) != 128:
        sys.exit(f'128 characters expected, {len(rows)} found')
    data = [int(b, 16) for r in rows for b in r.split(',')]
    with open(sys.argv[2], 'w') as f:
        f.write('-- Made by tools/mkfont.py from font8x8_basic.h (public domain). Do not edit.\n')
        f.write('library ieee;\nuse ieee.std_logic_1164.all;\n\npackage font_pkg is\n')
        f.write('    type font_t is array (0 to 1023) of std_logic_vector(7 downto 0);\n')
        f.write('    constant font_image : font_t := (\n')
        for i in range(0, 1024, 8):
            f.write('        ' + ', '.join('x"%02X"' % b for b in data[i:i + 8]) + (',\n' if i < 1016 else '\n'))
        f.write('    );\nend package;\n')


main()

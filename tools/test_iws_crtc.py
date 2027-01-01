#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""What a program can do with the CRT controller of the IWS card: hardware scrolling, windows, row
heights and cursor shapes. Each scenario writes registers and memories over the bus of the card
(pc1500/devices/iws/tb/tb_iws_crtc.vhd), and every pixel is compared with a model of the picture.

  tools/test_iws_crtc.py             all scenarios, in parallel (-j N: N at a time)
  tools/test_iws_crtc.py NAME ...    only these
  tools/test_iws_crtc.py --list      their names

Writes PNG copies of the frames in build/iws_crtc/NAME/, or in BUILD=, which it empties first.
Needs GHDL (GHDL=)."""
import argparse, os, random, shutil, subprocess, sys
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_iws_display import DEF_BG, DEF_FG, GHDL, H, HERE, ROOT, W, Y0, irgb, png

B = Path(os.environ.get('BUILD') or HERE / 'build/iws_crtc')
IWS = ROOT / 'pc1500/devices/iws'
FONT = (ROOT / 'lhconf/rom/iws/IWS-Video_EPROM_FONT_V1.0_785.bin').read_bytes()


class Card:
    """The memories and registers of the card, and the script that sets them."""

    def __init__(self):
        self.ram = {0x5000: [0] * 4096, 0x6000: [0] * 2048, 0x6800: [0] * 2048, 0x7000: [0] * 2048}
        self.regs, self.idx, self.mode = [0] * 32, 0, 0
        self.script, self.want = [], []
        rnd = random.Random(6845)
        # every cell of the 2 KB has its own text, so that a wrong address shows
        for a in range(2048):
            row, col = divmod(a, 80)
            self.poke(0x7000 + a, ord(('ROW %02d COLUMN 10' % row)[col]) if col < 16 else rnd.randrange(32, 256))
            self.poke(0x6000 + a, rnd.choice((0, 0, 0x17, 0x4E, rnd.randrange(256))))
            self.poke(0x6800 + a, rnd.choice((0, 0, 0, rnd.randrange(1, 256))))
        for a in range(16, 4096):
            self.poke(0x5000 + a, rnd.randrange(256) & rnd.randrange(256))
        # as the ROM of the card sets it for 80 columns, with a steady cursor
        self.crtc({1: 80, 6: 25, 9: 10, 10: 0, 11: 7})
        self.start(0x3000)
        self.cursor(0x3000 + 5 * 80 + 20)

    def poke(self, a, d):
        self.script.append('W %d %d' % (a, d))
        if a == 0xD400:
            self.mode = d & 7
        elif 0x7800 <= a < 0x8000:
            if a & 1:
                self.regs[self.idx] = d
            else:
                self.idx = d & 31
        else:
            base = 0x5000 if a < 0x6000 else a & 0xF800
            self.ram[base][a - base] = d

    def crtc(self, values):
        for n, d in values.items():
            self.poke(0x7800, n)
            self.poke(0x7801, d)

    def start(self, a):
        self.crtc({12: a >> 8, 13: a & 255})

    def cursor(self, a):
        self.crtc({14: a >> 8, 15: a & 255})

    def frame(self, change=None, line=0):
        """Record a frame. change: writes to do when the record is at that line of the picture."""
        self.want.append(self.picture())
        self.script.append('F %d' % (len(self.want) - 1))
        if change:
            self.script.append('Y %d' % line)
            change()
        self.script.append('E')

    def picture(self):
        """The rows of pixels that the registers and the memories ask for, as bytes."""
        r = self.regs
        cols, rows, lines = r[1], r[6] & 127, (r[9] & 31) + 1
        start, cursor = (r[12] & 63) << 8 | r[13], (r[14] & 63) << 8 | r[15]
        c0, c1, blink = r[10] & 31, r[11] & 31, r[10] >> 5 & 3
        assert blink < 2, 'a blinking cursor depends on the frame number'
        dot_w = 4 if self.mode & 1 else 2
        empty = bytes(DEF_BG) * W
        img = [empty] * H
        for y in range(Y0, H):
            row, ra = divmod((y - Y0) // 2, lines)
            if row >= rows:
                break
            if (y - Y0) % 2:                               # each scan line is shown twice
                img[y] = img[y - 1]
                continue
            out = bytearray()
            for col in range(min(cols, W // (8 * dot_w))):
                ma = (start + row * cols + col) & 0x3FFF   # the address of the chip has 14 bits
                a = ma & 0x7FF                             # the memories have 2 KB
                color = self.ram[0x6000][a]
                fg, bg = (irgb(color & 15), irgb(color >> 4)) if color else (DEF_FG, DEF_BG)
                bits = 0
                if ra < 16:
                    bits = FONT[(self.mode >> 2 & 1) << 12 | self.ram[0x7000][a] << 4 | ra]
                if ra < 10:
                    bits |= self.ram[0x5000][self.ram[0x6800][a] << 4 | ra]
                if self.mode & 2:
                    bits ^= 255
                if ma == cursor and c0 <= ra <= c1 and blink == 0:
                    bits ^= 255
                for d in range(7, -1, -1):
                    out += bytes(fg if bits >> d & 1 else bg) * dot_w
            img[y] = bytes(out) + empty[len(out):]
        return img


# The scenarios. BASIC can do each of them with POKE#, see pc1500/devices/iws/doc/CRTC.md.
def scroll_rows(c):
    """scroll up by 3 rows: R12, R13 = start + 240. The cursor stays on its character"""
    c.start(0x3000 + 240)
    c.frame()


def scroll_columns(c):
    """move by 7 characters: the start of the next row comes in at the right"""
    c.start(0x3000 + 7)
    c.frame()


def scroll_wrap(c):
    """scroll over the end of the 2 KB: the picture goes on with the first cell"""
    c.start(0x3000 + 20 * 80)
    c.cursor(0x3800 + 100)
    c.frame()
    c.cursor(0x3000 + 100)                                 # the same cell of the memory, but the cursor
    c.frame()                                              # compares all 14 bits: not shown


def address_wrap(c):
    """the 14-bit address goes from 3FFFH to 0"""
    c.start(0x3FE0)
    c.cursor(5)
    c.frame()


def window(c):
    """40 x 12 cells: a row is then 40 cells in the memory too"""
    c.crtc({1: 40, 6: 12, 10: 9, 11: 9})
    c.cursor(0x3000 + 11 * 40 + 39)
    c.frame()


def too_big(c):
    """more columns and rows than the screen has: the picture is cut off"""
    c.crtc({1: 100, 6: 127})
    c.frame()


def rows_8_lines(c):
    """R9 = 7: 8 scan lines a row, the lower part of the characters is cut off"""
    c.crtc({9: 7, 10: 7, 11: 31})
    c.frame()


def rows_20_lines(c):
    """R9 = 19: the characters have 16 scan lines, the rest is empty. Cursor over the gap"""
    c.crtc({9: 19, 6: 15, 10: 14, 11: 18})
    c.frame()


def cursor_shapes(c):
    """a line, then no cursor: off by R10, and with the end before the start"""
    c.crtc({1: 20, 6: 6, 10: 10, 11: 10})
    c.cursor(0x3000 + 45)
    c.frame()
    c.crtc({10: 0x20, 11: 10})
    c.frame()
    c.crtc({10: 6, 11: 5})
    c.frame()


def columns_40(c):
    """40 columns, inverse, character set 2, scrolled by one row and 3 characters"""
    c.poke(0xD400, 7)
    c.crtc({1: 40})
    c.start(0x3000 + 43)
    c.frame()


def no_split(c):
    """new values in the middle of a frame wait for the next frame: no split screen"""
    c.frame(lambda: c.start(0x3000 + 800), 300)
    c.frame(lambda: c.crtc({1: 60, 6: 20, 9: 7, 10: 3}), 300)
    c.frame()


def sync_ignored(c):
    """R0, R2 to R5, R7 and R8 change nothing: the HDMI mode fixes the timing"""
    c.crtc({0: 63, 2: 50, 3: 0x8E, 4: 38, 5: 7, 7: 30, 8: 3})
    c.frame()


SCENARIOS = [scroll_rows, scroll_columns, scroll_wrap, address_wrap, window, too_big, rows_8_lines,
             rows_20_lines, cursor_shapes, columns_40, no_split, sync_ignored]


def run(name):
    """One scenario in its own directory. Returns its errors."""
    f = next(s for s in SCENARIOS if s.__name__ == name)
    d = B / name
    d.mkdir()
    c = Card()
    f(c)
    (d / 'script.txt').write_text('\n'.join(c.script) + '\n')
    with open(d / 'run.log', 'w') as log:
        rc = subprocess.call([str(B / 'tb_iws_crtc'), '--ieee-asserts=disable'], cwd=d, stdout=log, stderr=log)
    if rc or 'SCRIPT DONE' not in (d / 'run.log').read_text():
        return ['the simulation failed, see %s' % (d / 'run.log')]
    errors = []
    for n, want in enumerate(c.want):
        data = (d / ('frame%d.ppm' % n)).read_bytes()
        data = data[data.index(b'255\n') + 4:]
        got = [data[y * W * 3:(y + 1) * W * 3] for y in range(H)]
        png(d / ('frame%d.png' % n), [[r[x:x + 3] for x in range(0, W * 3, 3)] for r in got])
        (d / ('frame%d.ppm' % n)).unlink()
        bad = [y for y in range(H) if got[y] != want[y]]
        if bad or len(data) != W * H * 3:
            y = bad[0] if bad else H
            x = next((x for x in range(W) if got[y][x * 3:x * 3 + 3] != want[y][x * 3:x * 3 + 3]), 0) if bad else 0
            errors.append('frame %d: %d lines differ, first at %d,%d' % (n, len(bad), x, y))
    return errors


def build():
    shutil.rmtree(B, ignore_errors=True)
    B.mkdir(parents=True)
    std = ['--std=08', '-frelaxed', f'--workdir={B}']
    files = [ROOT / 'pc1500/components/rtl/MC6845.vhd', IWS / 'rtl/iws_rom_pkg.vhd', IWS / 'rtl/iws_video.vhd',
             IWS / 'rtl/iws_display.vhd', IWS / 'tb/tb_iws_crtc.vhd']
    subprocess.run([GHDL, '-a', '-O2', *std, *map(str, files)], check=True)
    subprocess.run([GHDL, '-e', *std, '-o', str(B / 'tb_iws_crtc'), 'tb_iws_crtc'], cwd=B, check=True,
                   stderr=subprocess.DEVNULL)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('names', nargs='*', metavar='NAME')
    ap.add_argument('--list', action='store_true')
    ap.add_argument('-j', type=int, default=max(1, (os.cpu_count() or 2) // 2))
    a = ap.parse_args()
    if a.list:
        for s in SCENARIOS:
            print('%-15s %s' % (s.__name__, s.__doc__))
        return 0
    todo = [s for s in SCENARIOS if not a.names or s.__name__ in a.names]
    unknown = set(a.names) - {s.__name__ for s in todo}
    if unknown:
        ap.error('no such scenario: ' + ' '.join(sorted(unknown)))
    build()
    failed = 0
    with ProcessPoolExecutor(a.j) as pool:
        for s, errors in zip(todo, pool.map(run, [s.__name__ for s in todo])):
            failed += bool(errors)
            print('%s: %-15s %s' % ('FAIL' if errors else 'PASS', s.__name__, s.__doc__))
            for e in errors:
                print('      ' + e)
    print('FAIL: %d of %d scenarios' % (failed, len(todo)) if failed else 'PASS: %d scenarios' % len(todo))
    return 1 if failed else 0


if __name__ == '__main__':
    sys.exit(main())

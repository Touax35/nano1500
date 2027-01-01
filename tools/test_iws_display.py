#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Run pc1500/devices/iws/tb/tb_iws_display.vhd in GHDL and compare every pixel of its two frames with a
model of the picture, made from the font EPROM and the same memory contents.
Writes PNG copies in build/iws_display/, or in BUILD=, which it empties first. Needs GHDL (GHDL=)."""
import os, shutil, struct, subprocess, sys, zlib
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent
ROOT = HERE.parent
GHDL = os.environ.get('GHDL') or shutil.which('ghdl') or str(Path.home() / 'ghdl/bin/ghdl')
B = Path(os.environ.get('BUILD') or HERE / 'build/iws_display')
W, H, Y0 = 1280, 720, 85
DEF_FG, DEF_BG = (0xE0, 0xE0, 0xE0), (0, 0, 0)


def irgb(c):
    hi = 0x55 if c & 8 else 0
    return tuple(min((0xAA if c & bit else 0) + hi, 255) for bit in (4, 2, 1))


def model(font, cols, mode, cursor):
    text, color, graph = [0] * 2048, [0] * 2048, [0] * 2048
    user = [0] * 4096
    user[0x10:0x1A] = [255] + [128] * 8 + [255]

    def put(row, col, s, attr):
        for i, ch in enumerate(s):
            text[row * 80 + col + i] = ord(ch)
            color[row * 80 + col + i] = attr

    put(0, 0, 'SHARP PC-1500 (A) VIDEO-INTERFACE', 0)
    put(0, 70, 'TOP RIGHT!', 0)
    put(2, 0, 'BLUE BACKGROUND', 0x17)
    put(3, 0, 'RED ON BLACK', 0x04)
    put(4, 0, 'BRIGHT', 0x0F)
    put(24, 0, 'LAST ROW', 0)
    put(24, 79, 'Z', 0)
    graph[480] = graph[482] = 1
    text[482] = 65
    for i in range(256):
        text[800 + i] = i

    dot_w = 4 if mode & 1 else 2
    img = [[DEF_BG] * W for _ in range(H)]
    for row in range(25):
        for col in range(cols):
            a = row * cols + col
            fg, bg = (DEF_FG, DEF_BG) if color[a] == 0 else (irgb(color[a] & 15), irgb(color[a] >> 4))
            for ra in range(11):
                bits = font[((mode >> 2) & 1) * 4096 + text[a] * 16 + ra]
                if ra < 10:
                    bits |= user[graph[a] * 16 + ra]
                for d in range(8):
                    on = (bits >> (7 - d)) & 1
                    on ^= (mode >> 1) & 1
                    if a == cursor and ra <= 7:
                        on ^= 1
                    px = fg if on else bg
                    for yy in range(2):
                        y = Y0 + (row * 11 + ra) * 2 + yy
                        x = col * 8 * dot_w + d * dot_w
                        img[y][x:x + dot_w] = [px] * dot_w
    return img


def png(path, img):
    raw = b''.join(b'\0' + bytes(v for p in line for v in p) for line in img)

    def chunk(t, d):
        return struct.pack('>I', len(d)) + t + d + struct.pack('>I', zlib.crc32(t + d))

    path.write_bytes(b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', W, H, 8, 2, 0, 0, 0))
                     + chunk(b'IDAT', zlib.compress(raw)) + chunk(b'IEND', b''))


def main():
    shutil.rmtree(B, ignore_errors=True)
    B.mkdir(parents=True)
    iws = ROOT / 'pc1500/devices/iws/rtl'
    files = [ROOT / 'pc1500/components/rtl/MC6845.vhd', iws / 'iws_rom_pkg.vhd', iws / 'iws_video.vhd', iws / 'iws_display.vhd',
             iws.parent / 'tb/tb_iws_display.vhd']
    std = ['--std=08', '-frelaxed', f'--workdir={B}']
    subprocess.run([GHDL, '-a', *std, *map(str, files)], check=True)
    subprocess.run([GHDL, '--elab-run', *std, 'tb_iws_display', '--ieee-asserts=disable'], cwd=B, check=True)

    font = (ROOT / 'lhconf/rom/iws/IWS-Video_EPROM_FONT_V1.0_785.bin').read_bytes()
    failed = 0
    for name, cols, mode in (('iws_80', 80, 0), ('iws_40', 40, 7)):
        data = (B / f'{name}.ppm').read_bytes()
        data = data[data.index(b'255\n') + 4:]
        got = [[tuple(data[(y * W + x) * 3:(y * W + x) * 3 + 3]) for x in range(W)] for y in range(H)]
        png(B / f'{name}.png', got)
        want = model(font, cols, mode, 40)
        bad = [(x, y) for y in range(H) for x in range(W) if got[y][x] != want[y][x]]
        if bad:
            failed = 1
            x, y = bad[0]
            print(f'FAIL: {name}: {len(bad)} pixels differ, first at {x},{y}: got {got[y][x]}, want {want[y][x]}')
        else:
            print(f'PASS: {name}: all {W * H} pixels as the model')
    return failed


if __name__ == '__main__':
    sys.exit(main())

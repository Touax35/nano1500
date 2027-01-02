#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""BASIC saves and loads a program on a FAT32 card, on the whole PC-1500 board in GHDL.

  tools/test_microsd.py [A.IMG]
  DATA=1 tools/test_microsd.py [A.IMG]     a program writes a data file with PRINT #-15, then reads it back

The board has the microSD interface with sd_image_port, as in the CP/M machine, and the CE-150, CE-155
and CE-158. The card is a FAT32 card as macOS makes it, with the CP/M disk a.img. The keys type a
program, DSAVE, NEW, DLOAD and RUN. Then:
  - the LCD shows the result of the program;
  - fsck.fat finds no error on the card, and the file is in the root folder;
  - a.img and the other files have not changed.
BUILD= sets the directory (default build/microsd, with DATA=1 build/microsd_data). It holds the card after the run: after.img (sparse, 4 GB),
and after.hex for tools/test_cpm.sh. Needs dosfstools and mtools. Environment: GHDL, CPU5801_DIR, as tools/test.sh.
"""
import os, subprocess, sys
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.join(HERE, "..", "..")
sys.path.insert(0, os.path.join(HERE, "..", "host"))
import pc1500keys as K
import pc1500display as D

km = K.KeyMap.load()
DEL, ENTER, MODE = ([km.pos(n) for n in names] for names in (["SHIFT", "LEFT"], ["ENTER"], ["MODE"]))
ON = [(0, 8)]
FATCARD = os.path.join(ROOT, "pc1500/devices/microsd1500/tb/fatcard.py")
PART = 8192 * 512                                # where fatcard.py starts the partition


def text(t):
    return [tuple(e[-3:-1]) for e in km.type_text(t) if e[-1]]


# (keys, extra 500 ms steps after the last one). The PC-1500 starts in PRO mode: MODE changes to RUN.
STEPS = [(ON, 0), (DEL, 0), (text("NEW0") + ENTER, 1), (text("1PRINT 6*7") + ENTER, 1),
         (text('DSAVE "T"') + ENTER, 3), (text("NEW") + ENTER, 1), (text('DLOAD "T"') + ENTER, 2),
         (MODE, 0), (text("RUN") + ENTER, 1)]
DATA = os.environ.get("DATA") == "1"
if DATA:
    STEPS = [(ON, 0), (DEL, 0), (text("NEW0") + ENTER, 1),
             (text('1OPEN 1,5,"D,S,W":PRINT #-15,1,6*7:CLOSE 1') + ENTER, 1),
             (text('2OPEN 1,5,"D,S,R":INPUT #-15,1,A:CLOSE 1:PRINT A') + ENTER, 1),
             (MODE, 0), (text("RUN") + ENTER, 9)]


def font(ch):
    return {"4": (0x18, 0x14, 0x12, 0x7F, 0x10), "2": (0x42, 0x61, 0x51, 0x49, 0x46)}[ch]


def sh(*cmd, **kw):
    return subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                          env=dict(os.environ, MTOOLS_SKIP_CHECK="1"), **kw)


def read_file(img, name):
    r = sh("mcopy", "-n", "-i", "%s@@%d" % (img, PART), "::" + name, "-")
    return r.stdout if r.returncode == 0 else None


def main():
    b = os.path.abspath(os.environ.get("BUILD", os.path.join(HERE, "../build/microsd_data" if DATA else "../build/microsd")))
    os.makedirs(b, exist_ok=True)
    if len(sys.argv) > 1:
        aimg = open(sys.argv[1], "rb").read()
    else:
        aimg = bytes(range(256)) * 16 + bytes(256256 - 4096)
    a = os.path.join(b, "a.img")
    open(a, "wb").write(aimg)
    card, after = os.path.join(b, "card.hex"), os.path.join(b, "after.hex")
    img = os.path.join(b, "after.img")
    for opt, out in ((["--hex", "--list", os.path.join(b, "card.lst")], card), ([], img)):
        subprocess.run([sys.executable, FATCARD, *opt, out, a], check=True)
    note = read_file(img, "note.txt")

    taps = "".join("%d%d" % k for keys, _ in STEPS for k in keys)
    gaps = "".join("0" * (len(keys) - 1) + str(g) for keys, g in STEPS)
    env = dict(os.environ, BUILD=b, GAPS=gaps, CLK_HZ="10400000", CARD=card, CARD_DUMP=after,
               TAP_MS=os.environ.get("TAP_MS", "40"))
    with open(os.path.join(b, "out.txt"), "w") as out:
        rc = subprocess.call(["bash", os.path.join(HERE, "test.sh"), "1300", taps], env=env, stdout=out,
                             stderr=subprocess.STDOUT, cwd=b)
    log = open(os.path.join(b, "run.log"), errors="replace").read()
    pics = [l for l in log.splitlines() if l.startswith("DISP:")]
    cols = list(D.decode(bytes(int(x, 16) for x in pics[-1].split()[1:]))) if pics else []

    with open(img, "r+b") as f:                  # the card after the run, as an image
        for line in open(after):
            n, data = line.split()
            f.seek(int(n) * 512)
            f.write(bytes.fromhex(data))
    vol = os.path.join(b, "volume.img")          # fsck.fat has no offset option
    subprocess.run(["dd", "if=" + img, "of=" + vol, "bs=4M", "iflag=skip_bytes", "skip=%d" % PART,
                    "conv=sparse", "status=none"], check=True)
    fsck = sh("fsck.fat", "-n", vol)
    saved = read_file(img, "D" if DATA else "T")

    fails = 0
    def check(ok, what, more=""):
        nonlocal fails
        print("%s: %s" % ("PASS" if ok else "FAIL", what) + ("" if ok else "\n" + str(more)))
        fails += not ok
    want = [c for ch in "42" for c in font(ch)]
    got = [c for i in range(0, len(cols), 6) if any(cols[i:i + 5]) for c in cols[i:i + 5]]
    check(rc == 0 and "MODEL:" not in log, "the run ends, and the card model has no complaint", log[-500:])
    check(got == want, "RUN shows 42 from the data file" if DATA else "RUN shows 42 after DSAVE, NEW and DLOAD", "\n".join(D.render_text(cols)) if cols else "no picture")
    if DATA:
        check(saved == b"42\r", "the file D is in the root folder", saved)
    else:
        check((saved or b'')[:6] == b'\x01\x40COMT', "the file T is in the root folder, with the header of the CE-158", sh("mdir", "-i", "%s@@%d" % (img, PART)).stdout.decode())
    check(fsck.returncode == 0, "fsck.fat", fsck.stdout.decode())
    check(read_file(img, "a.img") == aimg and read_file(img, "note.txt") == note, "a.img and note.txt are unchanged")
    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()

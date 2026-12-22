#!/usr/bin/env python3
"""Tests the two VC 1541 drives on the board through the test port (pc1500/devices/vc1541/rtl/vc_port.vhd).

  .venv/bin/python tools/hw_vc1541.py --no-card               without a card: V-1, V-2, V-8 and status 74
  .venv/bin/python tools/hw_vc1541.py --image N [--image2 M]  all tests. IMAGES N AND M OF THE CARD ARE ERASED
  add --sim to run against the simulator of the microprogram instead of the board

Needs a bitstream with VC1541=1 and kvm1500d.py (or nano.sh) running (--dir build/run). The card must have
the mark and the images (vcsd.py format and put). Test names V-1 to V-8: VC 1541 specification, section 10.
After the test, "vcsd.py get" and "d64.py" check the image on the Mac.
"""
import argparse, os, random, socket, sys, time
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "..", "kvm1500", "host"))
sys.path.insert(0, os.path.join(HERE, "..", "..", "pc1500", "devices", "vc1541", "tools"))
import kvm1500proto as P
import test_dos as T
from test_dos import READY, eq, pat, st

MAX_OPS = 1000


class Port:
    """Memory of the board at 8000H and up, through the daemon."""

    def __init__(self, sock):
        self.s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.s.connect(sock)
        self.s.settimeout(5)
        self.buf = bytearray()

    def ask(self, msgs, kind):
        for m in msgs:
            self.s.sendall(m)
        out = []
        while len(out) < len(msgs):
            self.buf += self.s.recv(65536)
            out += [m for m in P.split_daemon_msgs(self.buf) if m[0] == kind]
        for m in out:
            if m[2] & (P.ST_UNMAPPED | P.ST_MALFORMED):
                raise IOError(f"bridge status {m[2]:02X}")
        return b"".join(m[3] for m in out)

    def write(self, a, d):
        self.ask([bytes((ord("W"), 1, a + i >> 8, a + i & 255, len(d[i:i + 200]))) + d[i:i + 200]
                  for i in range(0, len(d), 200)], "w")

    def read(self, a, n):
        return self.ask([bytes((ord("R"), 1, a + i >> 8, a + i & 255, min(200, n - i)))
                         for i in range(0, n, 200)], "r")


class SimPort:
    """The same memory, with the simulated drives of test_dos.py behind it."""

    def __init__(self, card):
        self.h, self.m = T.Host(card), bytearray(65536)

    def write(self, a, d):
        self.m[a:a + len(d)] = d
        if a <= 0x8208 < a + len(d):
            self.h.images(self.m[0x8207], self.m[0x8208])
        if a == 0x8200 and d[0] & 1:
            self.run()

    def read(self, a, n):
        if a >= 0xD000:                                 # here the ring never has to wait for the host
            r = bytes(self.rx[self.done:self.done + n]); self.done += n
            return r
        return bytes(self.m[a:a + n])

    def run(self):
        h, rx, err, last = self.h, bytearray(), 0, 0
        k = 0
        n = self.m[0x8201] << 8 | self.m[0x8202]
        while k < n and not err:
            op, d = self.m[0xC000 + 2 * k:0xC002 + 2 * k]
            if op == 1:
                err = int(h.atn and h.ignore)
                h.atnbyte(d)
            elif op in (2, 3):
                err = 3 * (h.data(bytes([d]), op == 3) != 1)
            elif op == 4:
                h.release()
            elif op == 5:
                r = h.get(d); rx += r; last = int(h.last); err = 0 if r else 4
            elif op == 6:
                h.reset()
            k += 1
        if err and h.atn:
            h.release()
        h.cur = None
        self.rx, self.done = rx, 0
        self.m[0x8200], self.m[0x8203], self.m[0x8204] = err << 4 | last << 7, len(rx) >> 8, len(rx) & 255
        self.m[0x8209] = h.lamps


class Hw(T.Host):
    """The sequences of test_dos.Host, collected into lists for the test port."""

    def __init__(self, port):
        self.p, self.ops, self.err = port, [], 0

    def atnbyte(self, b): self.ops.append((1, b)); return True
    def release(self): self.ops.append((4, 0)); self.run()
    def idle(self): pass
    def reset(self): self.ops = [(6, 2), (7, 40)]; self.run()

    def data(self, d, last=True):
        self.ops += [(3 if last and i == len(d) - 1 else 2, b) for i, b in enumerate(d)]
        return len(d)

    def write(self, ch, d, dev=8):
        for i in range(0, len(d), MAX_OPS):            # a pause between two parts does not matter to the drive
            self.listen(dev, 0x60 + ch); self.data(d[i:i + MAX_OPS]); self.unlisten()
        return len(d)

    def talk(self, dev, ch, n=0):
        self.ops += [(1, 0x40 + dev), (1, 0x60 + ch), (5, n), (1, 0x5F), (4, 0)]
        return self.run()

    def run(self):
        ops, self.ops, r = self.ops, [], bytearray()
        self.p.write(0xC000, bytes(x for o in ops for x in o))
        self.p.write(0x8201, bytes((len(ops) >> 8, len(ops) & 255)))
        self.p.write(0x8200, b"\1")
        t = time.monotonic()
        while True:
            c = self.p.read(0x8200, 5)
            c = self.p.read(0x8200, 5) if not c[0] & 1 else c              # the count after the end
            n = (c[3] << 8 | c[4]) - len(r)
            while n > 0:
                o = len(r) & 2047
                k = min(n, 2048 - o)
                r += self.p.read(0xD000 + o, k); n -= k; t = time.monotonic()
            if not c[0] & 1:
                break
            self.p.write(0x8205, bytes((len(r) >> 8 & 255, len(r) & 255)))
            if time.monotonic() - t > 120:
                self.p.write(0x8200, b"\2")
                raise AssertionError("the drive does not answer for 120 s")
        self.err = c[0] >> 4 & 7
        return bytes(r)

    def images(self, a, b): self.p.write(0x8207, bytes((a, b))); time.sleep(0.1)


def present(h, dev):
    h.ops = [(1, 0x20 + dev), (1, 0x6F), (1, 0x3F), (4, 0)]
    h.run()
    return h.err == 0


def t_v1_present(h):
    eq([d for d in range(8, 16) if present(h, d)], [8, 9])


def t_v2_status(h):
    h.reset()
    for d in (8, 9):
        eq(h.status(d), st(73, "CBM DOS V2.6 1541")); eq(h.status(d), READY)
    eq(h.cmd(b"X"), st(31, "SYNTAX ERROR"))


def t_v8_number(h):
    h.reset()
    h.write(15, b"M-W\x77\0\2\x2A\x4A")
    eq([d for d in range(8, 16) if present(h, d)], [9, 10])
    h.reset()
    eq([d for d in range(8, 16) if present(h, d)], [8, 9])


def t_no_card(h):
    h.status(); h.status(9)
    for d in (8, 9):
        eq(h.cmd(b"I", d), st(74, "DRIVE NOT READY")); eq(h.load(b"$", d), b"")
        eq(h.status(d), st(74, "DRIVE NOT READY"))


def t_v3_new(h):
    h.status(); t = time.monotonic()
    eq(h.cmd(b"N:TESTDISK,TS"), READY)
    print(f"   NEW with an ID takes {time.monotonic() - t:.1f} s")
    h.open(2, b"#"); eq(h.cmd(b"U1:2 0 18 0"), READY); b = h.talk(8, 2); h.close(2)
    eq(len(b), 256); eq(b[:8].hex(), "1201410015ffff1f"); eq(b[0x90:0x98], b"TESTDISK"); eq(b[0xA2:0xA4], b"TS")


def t_v4_directory(h):
    eq(h.load(b"$"), b"\1\4\1\1\0\0\x12\"TESTDISK        \" TS 2A  \0\1\1\x98\2BLOCKS FREE." + b" " * 15 + b"\0\0\0")


def t_v5_files(h):
    for n in (3, 253, 254, 255, 508, 5000):
        eq(h.save(b"F%d" % n, pat(n)), READY); t = time.monotonic(); eq(h.load(b"F%d" % n), pat(n), n)
    print(f"   reading 5000 bytes takes {time.monotonic() - t:.1f} s")
    d = h.load(b"$")
    eq([d[i + 2] for i in range(34, 34 + 6 * 32, 32)], [1, 1, 1, 2, 2, 20])


def t_v6_missing(h):
    h.open(2, b"NOFILE"); eq((h.talk(8, 2), h.err), (b"", 4)); eq(h.status(), st(62, "FILE NOT FOUND"))


def t_v7_relative(h):
    p = lambda n: h.cmd(b"P" + bytes((0x62, n & 255, n >> 8, 1)))
    h.open(2, b"REL,L," + bytes((80,))); eq(h.status(), READY)
    eq(p(20)[:2], b"50"); h.write(2, b"RECORD 20"); eq(h.status(), READY)
    eq(p(19), READY); eq(h.talk(8, 2), b"\xff"); eq(h.talk(8, 2), b"RECORD 20")
    eq(p(150)[:2], b"50"); h.write(2, b"RECORD 150"); eq(h.status(), READY)
    eq(p(150), READY); eq(h.talk(8, 2), b"RECORD 150"); h.close(2)


def t_commands(h):
    eq(h.cmd(b"C:COPY=F3,F255"), READY); eq(h.load(b"COPY"), pat(3) + pat(255))
    eq(h.cmd(b"R:NAME=COPY"), READY); eq(h.cmd(b"S:NAME,F508"), st(1, "FILES SCRATCHED", 2))
    eq(h.save(b"@:F254", pat(700, 5)), READY); eq(h.load(b"F254"), pat(700, 5))
    eq(h.cmd(b"V"), READY); eq(h.load(b"F5000"), pat(5000))


def t_two_drives(h):
    h.status(9); eq(h.cmd(b"N:SECOND,22", 9), READY)
    h.open(2, b"X,S,W", 9); h.open(3, b"F5000,P")
    for i in range(3):
        x = h.talk(8, 3, 200); eq(x, pat(5000)[i * 200:][:200]); h.write(2, x, 9)
    h.close(2, 9); h.close(3)
    eq(h.load(b"X", 9, 2), pat(600)); eq((h.status(8), h.status(9)), (READY, READY))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--dir", default=os.path.join(HERE, "..", "build", "run"))
    ap.add_argument("--no-card", action="store_true")
    ap.add_argument("--image", type=int)
    ap.add_argument("--image2", type=int)
    ap.add_argument("--sim", action="store_true")
    a = ap.parse_args()
    if a.no_card == (a.image is not None):
        ap.error("give --no-card or --image N")
    h = Hw(SimPort(None if a.no_card else T.card(8, (255, 255))) if a.sim else Port(os.path.join(a.dir, "control.sock")))
    tests = [t_v1_present, t_v2_status, t_v8_number]
    if a.no_card:
        tests += [t_no_card]
    else:
        h.images(a.image, 255 if a.image2 is None else a.image2)
        tests += [t_v3_new, t_v4_directory, t_v5_files, t_v6_missing, t_v7_relative, t_commands]
        tests += [t_two_drives] if a.image2 is not None else []
    bad = 0
    for t in tests:
        try:
            t(h); print("PASS:", t.__name__[2:], flush=True)
        except AssertionError as e:
            bad += 1; print("FAIL:", t.__name__[2:], e, flush=True)
    h.images(254, 254)                                  # the choice of the card again
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()

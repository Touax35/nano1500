#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Software stand-in for the FPGA side of the KVM1500 bridge (protocol v2), for
testing the daemon, viewer and tools without a board. Creates a PTY, prints its
path, and executes REQUEST frames on a model of the FPGA address map.
The fake computer:
  - console: echoes every byte back, paced at the console baud (default 2400)
  - aux: loops bytes back unchanged
  - display: a moving bar, plus one lit column per pressed key
  - sideband: 256-byte scratch RAM at 0x8000
Run:  python3 fake_fpga.py   then   python3 kvm1500d.py --port <printed path>
"""
import argparse, os, select, sys, time, tty
from collections import deque

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import kvm1500proto as P
import pc1500display as D

FIFO = 256


class FakeFpga:
    def __init__(self):
        self.master, self.slave = os.openpty()
        tty.setraw(self.slave)
        tty.setraw(self.master)
        self.path = os.ttyname(self.slave)
        self.parser = P.Parser(maxlen=P.MAXLEN)
        self.keys = [0] * P.COLS
        self.kq = deque()
        self.key_gap_ms = 25
        self.pic, self.pic_key = bytes(P.DISP_RAM), None
        self.next_key_t = 0.0
        self.c_to_emu, self.c_from_emu = deque(), deque()
        self.a_to_emu, self.a_from_emu = deque(), deque()
        self.baud = 0
        self.pace_t = time.monotonic()
        self.bad = 0
        self.scratch = bytearray(256)
        self.last_tag, self.cache = 0, None
        self.t0 = time.monotonic()
        self.status_bits = 0

    def console_baud(self):
        return 2400 if self.baud == 0 else min(self.baud, 4000)

    # ------------------------------------------------------------ emulator
    def tick(self):
        now = time.monotonic()
        per = 10.0 / self.console_baud()
        while self.c_to_emu and now - self.pace_t >= per:
            b = self.c_to_emu.popleft()
            if len(self.c_from_emu) < FIFO:
                self.c_from_emu.append(b)
            self.pace_t += per
        if not self.c_to_emu:
            self.pace_t = now
        while self.a_to_emu and len(self.a_from_emu) < FIFO:
            self.a_from_emu.append(self.a_to_emu.popleft())
        if self.kq and now >= self.next_key_t:
            ev = self.kq.popleft()
            col, row = ev >> 4 & 7, ev & 0x0F
            if row <= 10:
                if ev & 0x80:
                    self.keys[col] |= 1 << row
                else:
                    self.keys[col] &= ~(1 << row)
            self.next_key_t = now + self.key_gap_ms / 1000.0

    def display_ram(self, a):
        """The stub picture in the real display RAM layout (pc1500display.py): a bar that moves
        right, one lit column x = col*11 + row (rows 1..6) for each pressed key, and the SHIFT
        annunciator while the SHIFT key is down. The same picture as emu_stub."""
        x = int((time.monotonic() - self.t0) * 10) % P.DISP_COLS
        key = tuple(self.keys)
        if self.pic_key != (x, key):
            cols = [0x7F if c == x else 0 for c in range(D.COLS)]
            for k in range(88):
                if key[k // 11] >> (k % 11) & 1:
                    cols[k] ^= 0x7E
            shift = key[0] >> 4 & 1                       # column 0, row 4 = SHIFT
            self.pic, self.pic_key = D.encode(cols, 0x02 if shift else 0), (x, key)
        return self.pic[a]

    # ----------------------------------------------------------------- bus
    def mapped(self, a):
        return a >= 0x8000 or 0x1000 <= a < 0x1000 + P.DISP_RAM or 0x0100 <= a < 0x0110 or a in (
            0, 1, 2, 3, 4, 5, 8, 0xA, 0xB, 0xC, 0x10, 0x11, 0x12, 0x20, 0x21, 0x22, 0x28, 0x29, 0x2A)

    def ok_w(self, a):
        return {P.A_KEY_EVENT: len(self.kq) < 32, P.A_CON_DATA: len(self.c_to_emu) < FIFO,
                P.A_AUX_DATA: len(self.a_to_emu) < FIFO}.get(a, True)

    def ok_r(self, a):
        return {P.A_CON_DATA: bool(self.c_from_emu), P.A_AUX_DATA: bool(self.a_from_emu)}.get(a, True)

    def bus_write(self, a, v):
        if a >= 0x8000:
            if a < 0x8100:
                self.scratch[a - 0x8000] = v
        elif 0x0100 <= a < 0x0110:
            c = (a - 0x100) >> 1
            if a & 1:
                self.keys[c] = (self.keys[c] & 0xFF) | (v & 7) << 8
            else:
                self.keys[c] = (self.keys[c] & 0x700) | v
        elif a == P.A_STATUS:
            self.status_bits &= ~(v & 0x0E)
        elif a == P.A_BAUD:
            self.baud = (self.baud & 0xFF00) | v
        elif a == P.A_BAUD + 1:
            self.baud = (self.baud & 0xFF) | v << 8
        elif a == P.A_KEY_GAP:
            self.key_gap_ms = v
        elif a == P.A_KEY_EVENT and len(self.kq) < 32:
            self.kq.append(v)
        elif a == P.A_KEY_CLEAR:
            self.kq.clear(); self.keys = [0] * P.COLS
        elif a == P.A_CON_DATA and len(self.c_to_emu) < FIFO:
            self.c_to_emu.append(v)
        elif a == P.A_AUX_DATA and len(self.a_to_emu) < FIFO:
            self.a_to_emu.append(v)

    def bus_read(self, a):
        if a >= 0x8000:
            return self.scratch[a - 0x8000] if a < 0x8100 else 0
        if 0x1000 <= a < 0x1000 + P.DISP_RAM:
            return self.display_ram(a - 0x1000)
        if 0x0100 <= a < 0x0110:
            c = (a - 0x100) >> 1
            return (self.keys[c] >> 8) & 7 if a & 1 else self.keys[c] & 0xFF
        if a < 4:
            return P.ID_BYTES[a]
        if a == P.A_CON_DATA:
            return self.c_from_emu.popleft() if self.c_from_emu else 0
        if a == P.A_AUX_DATA:
            return self.a_from_emu.popleft() if self.a_from_emu else 0
        cap = lambda n: min(255, n)
        return {
            P.A_STATUS: 1 | self.status_bits, P.A_BADCNT: self.bad & 0xFF,
            P.A_BAUD: self.baud & 0xFF, P.A_BAUD + 1: self.baud >> 8, P.A_KEY_GAP: self.key_gap_ms,
            P.A_KEY_FREE: 32 - len(self.kq),
            P.A_CON_FREE: cap(FIFO - len(self.c_to_emu)), P.A_CON_AVAIL: cap(len(self.c_from_emu)),
            P.A_AUX_FREE: cap(FIFO - len(self.a_to_emu)), P.A_AUX_AVAIL: cap(len(self.a_from_emu)),
        }.get(a, 0)

    # ------------------------------------------------------------ executor
    def execute(self, req):
        tag = req[0]
        if tag and tag == self.last_tag and self.cache is not None:
            self.cache[1] |= P.ST_RETRY
            return bytes(self.cache)
        self.last_tag = tag
        out, status, ip = bytearray([tag, 0]), 0, 1
        while ip < len(req):
            if ip + 4 > len(req):
                status |= P.ST_MALFORMED; break
            op, a, cnt = req[ip], req[ip + 1] << 8 | req[ip + 2], req[ip + 3]
            ip += 4
            kind, fixed = op & 0xC0, bool(op & 0xA0)
            if kind in (P.OP_WRITE, P.OP_WSTREAM):
                if ip + cnt > len(req):
                    status |= P.ST_MALFORMED; break
                n, stopped = 0, False
                for k in range(cnt):
                    if not self.mapped(a): status |= P.ST_UNMAPPED
                    if kind == P.OP_WRITE:
                        self.bus_write(a, req[ip + k])
                    elif not stopped and self.ok_w(a):
                        self.bus_write(a, req[ip + k]); n += 1
                    else:
                        stopped = True
                    if not fixed: a += 1
                ip += cnt
                if kind == P.OP_WSTREAM:
                    out.append(n)
            else:
                if kind == P.OP_READ:
                    for k in range(cnt):
                        if not self.mapped(a): status |= P.ST_UNMAPPED
                        out.append(self.bus_read(a))
                        if not fixed: a += 1
                else:
                    data = bytearray()
                    while len(data) < cnt and self.ok_r(a):
                        data.append(self.bus_read(a))
                    out += bytes([len(data)]) + data
            if len(out) > P.MAXLEN:
                status |= P.ST_OVERFLOW; out = out[:P.MAXLEN]; break
        out[1] = status
        self.cache = out
        return bytes(out)

    def run(self, reply_delay=0.0):
        """reply_delay: seconds between a request and its reply, as a slow simulation would."""
        print(self.path, flush=True)
        due = deque()                       # (time to send, frame)
        while True:
            r, _, _ = select.select([self.master], [], [], 0.002)
            while due and time.monotonic() >= due[0][0]:
                os.write(self.master, due.popleft()[1])
            if r:
                before = self.parser.bad
                for t, p in self.parser.feed(os.read(self.master, 4096)):
                    if t == P.T_REQ and p:
                        rep = self.execute(p)
                        due.append((time.monotonic() + max(reply_delay, 0.001), P.build(P.T_REP, rep)))
                if self.parser.bad != before:
                    self.bad += self.parser.bad - before
                    self.status_bits |= 0x08
            self.tick()


if __name__ == "__main__":
    try:
        ap = argparse.ArgumentParser()
        ap.add_argument("--reply-delay", type=float, default=0.0, help="seconds before each reply")
        FakeFpga().run(ap.parse_args().reply_delay)
    except KeyboardInterrupt:
        pass

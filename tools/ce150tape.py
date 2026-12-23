#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""The host end of the CE-150 on the aux stream of kvm1500d.py: cassette, and the hub for the paper.

Only one process can read the aux PTY. So this tool reads it, passes the plot packets on to
nano_paper (a second PTY, --paper), and does the tape:

  CSAVE   the bytes of the tape recorder output are collected. When the relay goes off (or at exit)
          they are written to FILE.bin (raw bytes) or FILE.wav (the FSK sound of the CE-152).
  CLOAD   when the relay of the player comes on, the bytes of FILE.bin or FILE.wav go to the board
          (a few at a time: the board holds 16). The board sends the leader tone first.

usage:
  ce150tape.py [--aux PATH] [--paper PATH] [--record FILE] [--play FILE] [--seconds N]
  ce150tape.py --bin2wav IN.bin OUT.wav      convert, no board
  ce150tape.py --wav2bin IN.wav OUT.bin
  ce150tape.py --ghdl-log LOG --record FILE  read the "AUX:" lines of tools/test.sh, no board

Packets (pc1500/devices/ce150/doc/CE150_link.md): 3 bytes, the first has bit 7 set.
  81 lo hi   a recorded byte        82 relay fill   state of the relays and of the play queue
  C1 lo hi   (to the board) a byte for the player
The format on the tape: start bit 0, 8 data bits LSB first, 2 stop bits 1. Bit time 4096 pOS periods
(pOS = 1.3 MHz): a 1 is FX, 2.54 kHz, a 0 is FY, 1.27 kHz.
"""
import argparse, array, os, pty, select, struct, sys, termios, time, tty, wave

POS_HZ = 1_300_000
BIT_POS = 4096
FX_POS, FY_POS = 512, 1024           # periods in pOS
SHORT_MAX = 384                      # pOS: a half period of this or more is FY (0)


# ---------------------------------------------------------------- the wave
def synth(data, rate=22050, lead=2.5, tail=0.5, amp=12000):
    """FSK sound of the bytes: samples (int16) of a mono file."""
    bits = [1] * 0
    for b in data:
        bits += [0] + [(b >> i) & 1 for i in range(8)] + [1, 1]
    bit_s = BIT_POS / POS_HZ
    fx, fy = POS_HZ / FX_POS, POS_HZ / FY_POS
    n_lead, n_tail = int(lead * rate), int(tail * rate)
    total = n_lead + int(len(bits) * bit_s * rate) + n_tail
    out = array.array("h")
    for n in range(total):
        t = n / rate
        k = int((t - lead) / bit_s) if t >= lead else -1
        bit = bits[k] if 0 <= k < len(bits) else 1
        f = fx if bit else fy
        out.append(amp if int(t * f * 2) % 2 == 0 else -amp)
    return out


def write_wav(path, samples, rate=22050):
    with wave.open(path, "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(rate)
        w.writeframes(samples.tobytes() if sys.byteorder == "little" else bytes(samples))


def read_wav_edges(path):
    """Edge times of the sound in pOS periods. A zero crossing with some hysteresis."""
    with wave.open(path, "rb") as w:
        rate, ch, width = w.getframerate(), w.getnchannels(), w.getsampwidth()
        raw = w.readframes(w.getnframes())
    if width == 1:
        s = [b - 128 for b in raw[::ch]]
    elif width == 2:
        s = list(struct.unpack("<%dh" % (len(raw) // (2 * ch) * ch), raw))[::ch]
    else:
        raise SystemExit("only 8 and 16 bit wave files")
    peak = max(1, max(abs(v) for v in s))
    hi, lo = peak * 0.1, -peak * 0.1
    edges, state = [], None
    for n, v in enumerate(s):
        if v > hi and state != 1:
            if state is not None:
                edges.append((n / rate) * POS_HZ)
            state = 1
        elif v < lo and state != 0:
            if state is not None:
                edges.append((n / rate) * POS_HZ)
            state = 0
    return edges


def demod(edges):
    """Bytes from edge times (pOS periods). The same method as CE150_cmt.vhd: a long interval starts a frame,
    each bit is read at its middle from the interval that holds that moment."""
    out, i = [], 1
    while i < len(edges):
        iv = edges[i] - edges[i - 1]
        if iv < SHORT_MAX:
            i += 1
            continue
        t0 = edges[i - 1]                  # the start bit begins with this interval
        bits, k, j, ok = [], 0, i, True
        while k <= 10 and j < len(edges):
            s = t0 + (k + 0.5) * BIT_POS
            while j < len(edges) and edges[j] < s:
                j += 1
            if j >= len(edges):
                ok = False
                break
            long_ = edges[j] - edges[j - 1] >= SHORT_MAX
            bits.append(0 if long_ else 1)
            k += 1
        if ok and len(bits) == 11 and bits[0] == 0 and bits[9] == bits[10] == 1:
            out.append(sum(b << n for n, b in enumerate(bits[1:9])))
            i = j + 1
            while i < len(edges) and edges[i] < t0 + 10.6 * BIT_POS:
                i += 1
        else:
            i += 1
    return out


def load_bytes(path):
    if path.endswith(".wav"):
        return demod(read_wav_edges(path))
    return list(open(path, "rb").read())


def save_bytes(path, data):
    if path.endswith(".wav"):
        write_wav(path, synth(data))
    else:
        open(path, "wb").write(bytes(data))


# ---------------------------------------------------------------- the stream
class Hub:
    def __init__(self, a):
        self.a = a
        self.buf = bytearray()
        self.recorded = []
        self.relay = 0
        self.fill = 0
        self.play = load_bytes(a.play) if a.play else []
        self.pos = 0
        self.sent_at = []                  # times of recent sends
        self.paper = None

    def packet(self, p):
        b0, b1, b2 = p
        if b0 == 0x81:
            self.recorded.append(b1 | (b2 & 1) << 7)
        elif b0 == 0x82:
            was = self.relay
            self.relay, self.fill = b1 & 3, b2 & 0x1F
            if was and not self.relay and self.recorded:
                self.flush_record()
        elif self.paper is not None and not (b0 & 0x0F):
            os.write(self.paper, bytes(p))

    def feed(self, data):
        for b in data:
            if b & 0x80:
                self.buf = bytearray([b])
            elif self.buf:
                self.buf.append(b)
                if len(self.buf) == 3:
                    self.packet(bytes(self.buf))
                    self.buf = bytearray()

    def flush_record(self):
        if self.a.record and self.recorded:
            save_bytes(self.a.record, self.recorded)
            print("recorded %d bytes to %s" % (len(self.recorded), self.a.record), file=sys.stderr)
        self.recorded = []

    def to_send(self):
        """Bytes for the player, as packets. The board holds 16: keep its queue under 10."""
        now = time.time()
        self.sent_at = [t for t in self.sent_at if now - t < 0.25]
        if not self.relay or self.pos >= len(self.play):
            return b""
        n = min(10 - self.fill - len(self.sent_at), len(self.play) - self.pos)
        out = bytearray()
        for _ in range(max(n, 0)):
            v = self.play[self.pos]
            self.pos += 1
            self.sent_at.append(now)
            out += bytes([0xC1, v & 0x7F, v >> 7])
        return bytes(out)


def raw(fd):
    try:
        tty.setraw(fd)
    except termios.error:
        pass


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[1], formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--aux", default="build/run/aux")
    ap.add_argument("--paper", help="path of a PTY that this tool creates for nano_paper")
    ap.add_argument("--record")
    ap.add_argument("--play")
    ap.add_argument("--seconds", type=float, default=0)
    ap.add_argument("--ghdl-log")
    ap.add_argument("--bin2wav", nargs=2, metavar=("IN", "OUT"))
    ap.add_argument("--wav2bin", nargs=2, metavar=("IN", "OUT"))
    a = ap.parse_args()

    if a.bin2wav:
        save_bytes(a.bin2wav[1] if a.bin2wav[1].endswith(".wav") else a.bin2wav[1] + ".wav", load_bytes(a.bin2wav[0]))
        return 0
    if a.wav2bin:
        data = load_bytes(a.wav2bin[0])
        open(a.wav2bin[1], "wb").write(bytes(data))
        print("%d bytes" % len(data), file=sys.stderr)
        return 0

    hub = Hub(a)
    if a.ghdl_log:
        for line in open(a.ghdl_log):
            if line.startswith("AUX:"):
                hub.feed(bytes([int(line.split()[2], 16)]))
        hub.flush_record()
        return 0

    if a.paper:
        m, s = pty.openpty()
        raw(s); raw(m)
        try:
            os.unlink(a.paper)
        except FileNotFoundError:
            pass
        os.symlink(os.ttyname(s), a.paper)
        hub.paper = m
    fd = os.open(a.aux, os.O_RDWR | os.O_NONBLOCK)
    raw(fd)
    t0 = time.time()
    try:
        while not a.seconds or time.time() - t0 < a.seconds:
            watch = [fd] + ([hub.paper] if hub.paper is not None else [])
            r, _, _ = select.select(watch, [], [], 0.05)
            if fd in r:
                try:
                    hub.feed(os.read(fd, 512))
                except BlockingIOError:
                    pass
            if hub.paper is not None and hub.paper in r:
                # bytes from nano_paper (FEED A1 and A0, PRINT A2 and A3) go to the board
                try:
                    os.write(fd, os.read(hub.paper, 64))
                except (BlockingIOError, OSError):
                    pass
            out = hub.to_send()
            if out:
                os.write(fd, out)
    except KeyboardInterrupt:
        pass
    hub.flush_record()
    return 0


if __name__ == "__main__":
    sys.exit(main())

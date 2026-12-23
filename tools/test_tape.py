#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Tests tools/ce150tape.py without a board: bytes to .wav and back, the packets, the play feed."""
import os, random, sys, tempfile, types
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import ce150tape as T

ok = True


def check(name, cond):
    global ok
    print(("PASS: " if cond else "FAIL: ") + name)
    ok &= bool(cond)


def main():
    random.seed(1)
    data = [0x55] * 4 + [random.randrange(256) for _ in range(60)] + [0x00, 0xFF]
    with tempfile.TemporaryDirectory() as d:
        wav, binf = os.path.join(d, "t.wav"), os.path.join(d, "t.bin")
        T.save_bytes(wav, data)
        check("wav is written", os.path.getsize(wav) > 44)
        check("bytes -> wav -> bytes, 22 kHz", T.load_bytes(wav) == data)
        # sound with a start in the middle of a tone and a gain of 0.2 (a weak tape)
        edges = T.read_wav_edges(wav)
        check("edges are found", len(edges) > 1000)
        T.write_wav(wav, T.array.array("h", [v // 5 for v in T.synth(data[:20], rate=44100)]), rate=44100)
        check("weak sound at 44 kHz", T.load_bytes(wav) == data[:20])

        # packets
        a = types.SimpleNamespace(play=None, record=binf)
        h = T.Hub(a)
        h.feed(bytes([0x82, 0x01, 0x00]))                 # relay on
        for v in (0xA5, 0x12, 0x80):
            h.feed(bytes([0x81, v & 0x7F, v >> 7]))
        h.feed(bytes([0x88, 0x03]))                       # half a packet, then a start byte: resync
        h.feed(bytes([0x82, 0x00, 0x00]))                 # relay off: file is written
        check("recorded bytes written at relay off", open(binf, "rb").read() == bytes([0xA5, 0x12, 0x80]))

        # play feed
        a = types.SimpleNamespace(play=binf, record=None)
        h = T.Hub(a)
        check("nothing is sent while the relay is off", h.to_send() == b"")
        h.feed(bytes([0x82, 0x01, 0x00]))
        out = h.to_send()
        check("3 bytes sent as C1 packets", out == bytes([0xC1, 0x25, 0x01, 0xC1, 0x12, 0x00, 0xC1, 0x00, 0x01]))
        check("then nothing more", h.to_send() == b"")
    print("ALL CHECKS PASSED" if ok else "CHECKS FAILED")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())

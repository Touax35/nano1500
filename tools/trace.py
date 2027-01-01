#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Read the bus trace of the board from the FPGA (nano_dbg) and compare it with the simulation.

  tools/trace.py chk   [--sim build/run.log]     find the first 1024-sample window that differs
  tools/trace.py trace [--sim build/run.log] [--window I] [--show N]
                                                    compare the samples of window I (default 0)
  tools/trace.py trig --at ADDR [--wait S] [--show N]
                                                    print the samples from the next read of ADDR (hex)

The simulation side is the "TRACE:" and "CHK:" lines that tools/test.sh writes to build/run.log.
For "trace --window I" run the simulation with SKIP=$((I*1024)) tools/test.sh 1600 first. The
script sets SKIP in the FPGA and gives an ALL RESET, so that the board starts again and the
trace is comparable with the simulation.
"""
import argparse, os, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "host"))
import kvm1500ctl as C


def read(sock, addr, n):
    out = bytearray()
    while n:
        k = min(n, 128)
        m = C.transact(sock, bytes([ord("R"), 1, addr >> 8, addr & 0xFF, k]), "r")
        out += m[3]
        addr += k
        n -= k
    return bytes(out)


def write(sock, addr, data):
    C.transact(sock, bytes([ord("W"), 1, addr >> 8, addr & 0xFF, len(data)]) + bytes(data), "w")


def sim_lines(path, tag, cols):
    out = []
    if os.path.exists(path):
        for line in open(path):
            if line.startswith(tag):
                f = line.split()
                out.append(tuple(int(x, 16) if i < cols - 1 else int(x) for i, x in enumerate(f[1:])) if tag == "TRACE:" else int(f[1], 16))
    return out


def do_chk(a):
    raw = read(a.sock, 0xA000, 8192)
    hw = [int.from_bytes(raw[i:i + 4], "big") for i in range(0, 8192, 4)]
    sim = sim_lines(a.sim, "CHK:", 1)
    st = read(a.sock, 0x8100, 12)
    n = int.from_bytes(st[4:8], "big")
    done = min(len(hw), n // 1024)
    print("board: %d pOS periods since the reset, %d checksums" % (n, done))
    for i in range(min(done, len(sim))):
        if hw[i] != sim[i]:
            print("first difference: entry %d, samples %d to %d (board %08X, sim %08X)" % (i, i * 1024, i * 1024 + 1023, hw[i], sim[i]))
            print("next: SKIP=%d tools/test.sh 1600, then tools/trace.py trace --window %d" % (i * 1024, i))
            return
    print("no difference in %d checksums" % min(done, len(sim)))


def do_trace(a):
    write(a.sock, 0x8110, (a.window * 1024).to_bytes(4, "big"))
    C.transact(a.sock, bytes([ord("W"), 1, 0x00, 0x08, 1, 0x01]), "w")   # ALL RESET
    for _ in range(100):
        time.sleep(0.2)
        if read(a.sock, 0x8100, 1)[0] & 2:
            break
    main_trace(a)


def do_trig(a):
    """Arm the trigger, wait for it, print the samples with the PV, PU and DISP pins, turn it off."""
    write(a.sock, 0x8114, [a.at >> 8, a.at & 0xFF, 1])
    write(a.sock, 0x8100, [0])
    end = time.time() + a.wait
    n = 0
    while time.time() < end and n < min(a.show, 1024):
        st = read(a.sock, 0x8100, 4)
        n = st[2] << 8 | st[3]
        time.sleep(0.05)
    write(a.sock, 0x8116, [0])
    n = min(n, a.show, 1024)
    if not n:
        sys.exit("no read of %04X in %g s" % (a.at, a.wait))
    raw = read(a.sock, 0x9000, 4 * n)
    print("sample  AD   DO  RW PV PU DISP")
    for i in range(n):
        h, l, d, f = raw[4 * i:4 * i + 4]
        print("%6d  %04X %02X  %d  %d  %d  %d" % (i, h << 8 | l, d, f & 1, f >> 1 & 1, f >> 2 & 1, f >> 3 & 1))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("mode", nargs="?", default="trace", choices=["chk", "trace", "trig"])
    ap.add_argument("--window", type=int, default=0)
    ap.add_argument("--sock", default=os.path.join(HERE, "..", "build", "run", "control.sock"))
    ap.add_argument("--sim", default=os.path.join(HERE, "..", "build", "run.log"))
    ap.add_argument("--show", type=int, default=24)
    ap.add_argument("--at", type=lambda x: int(x, 16), help="trig: trigger address, hex")
    ap.add_argument("--wait", type=float, default=10, help="trig: seconds to wait")
    a = ap.parse_args()
    if read(a.sock, 0x8100, 1)[0] & 3 == 0:          # STATUS is 1 or 2 when nano_dbg is there
        sys.exit("this bitstream has no debug unit: build it with DBG=1 tools/synth.sh")
    if a.mode == "trig":
        if a.at is None:
            ap.error("trig needs --at ADDR")
        return do_trig(a)
    if a.mode == "chk":
        return do_chk(a)
    if a.window:
        return do_trace(a)
    main_trace(a)


def main_trace(a):
    st = read(a.sock, 0x8100, 12)
    print("status %02x  samples %d  pOS periods %d  live AD %02x%02x DO %02x RW %d" % (
        st[0], st[2] << 8 | st[3], int.from_bytes(st[4:8], "big"), st[8], st[9], st[10], st[11] & 1))
    raw = read(a.sock, 0x9000, 4096)
    hw = [(raw[i] << 8 | raw[i + 1], raw[i + 2], raw[i + 3] & 1) for i in range(0, 4096, 4)]
    sim = []
    if os.path.exists(a.sim):
        for line in open(a.sim):
            if line.startswith("TRACE:"):
                f = line.split()
                sim.append((int(f[1], 16), int(f[2], 16), int(f[3])))
    print("sample   board          sim")
    first = None
    for n, h in enumerate(hw):
        s = sim[n] if n < len(sim) else None
        if first is None and s is not None and h != s:
            first = n
        if n < a.show or (first is not None and first - 4 <= n <= first + 8):
            fmt = lambda t: "%04X %02X %s" % t if t else "-"
            print("%6d   %-13s  %-13s %s" % (n + a.window * 1024, fmt(h), fmt(s), "<-- differs" if n == first else ""))
    print("first difference: sample %s" % (first + a.window * 1024 if first is not None else None) if first is not None else "no difference in %d samples" % min(len(hw), len(sim)))


if __name__ == "__main__":
    main()

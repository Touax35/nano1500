#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Checks the CE-158 on the board: types BASIC commands, and reads and writes the serial port of the host.

  .venv/bin/python tools/hw_ce158.py [--dir build/run]     needs kvm1500d.py (or nano.sh) running

It presses ALL RESET and types NEW0, so the BASIC program in the board is lost. About 40 seconds.
"""
import argparse, os, socket, sys, time
import serial
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "host"))
sys.path.insert(0, HERE)
import kvm1500proto as P
import pc1500display as D
import test_ce158 as T

ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
ap.add_argument("--dir", default=os.path.join(HERE, "..", "build", "run"))
a = ap.parse_args()
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.connect(os.path.join(a.dir, "control.sock"))
s.settimeout(1.0)
buf, ram = bytearray(), bytes(P.DISP_RAM)


def run(seconds):
    """Let time pass, and keep the last picture."""
    global ram
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        buf.extend(s.recv(4096))
        for m in P.split_daemon_msgs(buf):
            if m[0] == "D":
                ram = m[1][:P.DISP_RAM]


def press(taps, wait=0.6):
    for c, r in taps:
        for down in (True, False):
            s.sendall(bytes([ord("E"), P.key_event(c, r, down)]))
            run(0.06)
    run(wait)


def line(t, wait=0.6):
    press(T.text(t) + T.ENTER, wait)


fails = 0


def check(ok, msg):
    global fails
    fails += not ok
    print(("PASS: " if ok else "FAIL: ") + msg)


def lprint(port, text, setcom=None):
    if setcom:
        line("SETCOM " + setcom)
    line("SETDEV PO")
    port.reset_input_buffer()
    line("LPRINT " + text, 1.5)
    got = port.read(200)
    check(got == b" " + text.encode() + b"\r", "%s: LPRINT %s gives %r" % (setcom or "default format", text, got))


with serial.Serial(os.path.join(a.dir, "console"), 1200, timeout=0.3) as port:
    s.sendall(bytes([ord("W"), 1, P.A_CTRL >> 8, P.A_CTRL & 255, 1, 1]))      # ALL RESET
    run(2.5)
    press(T.ON); press(T.DEL); line("NEW0", 1.5)
    lprint(port, "123")
    lprint(port, "456", "2400,8,N,1")
    lprint(port, "789", "300,7,E,1")
    line("SETCOM 1200,8,N,1")
    port.reset_input_buffer()
    line("TERMINAL", 6.0)          # the ROM ignores keys until its menu is up
    press([T.km.pos("F4")], 1.0)
    press(T.text("HI"), 0.5)
    got = port.read(200)
    check(got == b"\x11HI", "TERMINAL sends XON and the keys: %r" % got)
    port.write(b"OK42\r")
    run(1.5)
    g = T.glyphs("OK42")
    cols = list(D.decode(ram))
    check(any(cols[i:i + len(g)] == g for i in range(len(cols))), "TERMINAL shows OK42 from the host")
    print("\n".join(D.render_text(cols)))
s.sendall(bytes([ord("R"), 2, 0, P.A_STATUS, 2]))
end = time.monotonic() + 2
while time.monotonic() < end:
    buf.extend(s.recv(4096))
    r = [m for m in P.split_daemon_msgs(buf) if m[0] == "r"]
    if r:
        check(r[0][-1][0] & 0x02 == 0, "no console overrun, STATUS %02x" % r[0][-1][0])
        break
sys.exit(1 if fails else 0)

#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""End-to-end test: fake FPGA <-> kvm1500d <-> PTYs, control socket, kvm1500ctl."""
import os, socket, subprocess, sys, tempfile, time, tty

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import kvm1500proto as P
import pc1500keys as K
import pc1500display as D

fails = 0
def check(cond, msg):
    global fails
    print(("ok:   " if cond else "FAIL: ") + msg)
    fails += 0 if cond else 1

def pump(fd, n, timeout):
    got, t0 = b"", time.monotonic()
    os.set_blocking(fd, False)
    while len(got) < n and time.monotonic() - t0 < timeout:
        try:
            got += os.read(fd, 4096)
        except BlockingIOError:
            time.sleep(0.01)
    return got, time.monotonic() - t0

# protocol unit checks
check(P.crc16(b"123456789") == 0x29B1, "CRC-16/CCITT-FALSE check value")
r = P.Request(); r.read(0, 4); r.wstream(0x20, b"ab"); r.rstream(0x20, 5)
check(r.decode(bytes([7, 0]) + b"KV\x15\x02" + bytes([2, 3]) + b"xyz") == (7, 0, [b"KV\x15\x02", 2, b"xyz"]),
      "Request encode/decode round trip")

# PC-1500 display: RAM layout of the Sail emulator (pc1500_view.c)
import random
random.seed(5)
rt = all(D.decode(D.encode(c := [random.getrandbits(7) for _ in range(D.COLS)], 0x55, 0xAA)) == c for _ in range(50))
check(rt, "display decode(encode(picture)) round trip")
def dot(col, row):
    c = [0] * D.COLS; c[col] = 1 << row
    return [(i, v) for i, v in enumerate(D.encode(c)) if v]
check(dot(0, 0) == [(0, 0x01)] and dot(78, 0) == [(0, 0x10)] and dot(0, 4) == [(1, 0x01)],
      "display: column 0 and 78 share byte 0 (low and high nibble), rows 4..6 are in byte 1")
check(dot(38, 3) == [(76, 0x08)] and dot(39, 3) == [(80, 0x08)] and dot(155, 6) == [(157, 0x40)],
      "display: column 39 starts page 7700H (offset 80), column 155 row 6 is offset 157 bit 6")
ann = bytearray(P.DISP_RAM); ann[0x4E], ann[0x4F] = 0x02 | 0x80, 0x01 | 0x02 | 0x40
check(D.legend(ann) == "SHIFT DEG RUN DEF", f"display annunciators 764EH/764FH -> '{D.legend(ann)}'")
check(D.decode(D.encode([0x7F] * D.COLS)) == [0x7F] * D.COLS and max(D.encode([0x7F] * D.COLS)[:78]) == 0xFF,
      "display: a full screen sets rows 0..6 only (row 7 is not on the glass)")

# PC-1500 keyboard: layout and translation of host keys (as the Sail emulator does it)
km = K.KeyMap.load()
check(len(km.matrix) == 64 and len(set(km.matrix.values())) == 64, "keymap: 64 distinct matrix positions")
check(all(0 <= c < 8 and 0 <= r < 8 for c, r in km.matrix.values()), "keymap: columns and rows are 0..7")
check([km.pos(n) for n in ("2", "1", "SHIFT", "SPACE", "ENTER", "DOWN")] ==
      [(0, 0), (2, 0), (0, 4), (5, 7), (3, 7), (7, 7)], "keymap: PA/IN of 2 1 SHIFT SPACE ENTER DOWN (pc1500_keys.h)")
check(km.on_pos == (0, 8) and km.on_pos not in km.matrix.values(), "ON/BREAK is outside the matrix (column 0, row 8)")
hk = K.HostKeys(km)
check(hk.key_down(10, "a", "a") == [("key", 6, 3, True)] and hk.key_up(10) == [("key", 6, 3, False)],
      "letter is a held key")
check(hk.key_down(10, "A", "A", shift=True) == [("key", 6, 3, True)] and hk.key_down(10, "A", "A") == [],
      "host Shift is not sent, auto-repeat ignored")
hk.key_up(10)
check(hk.key_down(11, "1", "!", shift=True) ==
      [("key", 0, 4, True), ("key", 0, 4, False), ("key", 1, 4, True), ("key", 1, 4, False)],
      "typed ! is SHIFT then F1")
check(hk.key_down(12, "9", "(") == [("key", 3, 6, True), ("key", 3, 6, False)],
      "key is chosen by the character made (host layout), not by the key")
check(hk.key_down(13, "F12") == [("key", 0, 8, True)] and hk.key_up(13) == [("key", 0, 8, False)], "F12 holds ON/BREAK")
check(hk.key_down(14, "F12", ctrl=True) == [("reset",)], "Ctrl+F12 is ALL RESET")
check(hk.key_down(15, "F10", shift=True) == [("key", 1, 7, True)] and hk.key_up(15) == [("key", 1, 7, False)],
      "Shift+F10 holds UP/DOWN")
check(len(km.type_text("PRINT A$\\n")) == 2 * (5 + 1 + 1 + 2 + 1), "type_text: PRINT A$ + ENTER")
check(km.type_text("~") == [], "type_text skips characters without a key")

d = tempfile.mkdtemp(prefix="kvm1500-")
sock = os.path.join(d, "control.sock")
fake = subprocess.Popen([sys.executable, os.path.join(HERE, "fake_fpga.py")], stdout=subprocess.PIPE, text=True)
port = fake.stdout.readline().strip()
daemon = subprocess.Popen([sys.executable, os.path.join(HERE, "kvm1500d.py"), "--port", port,
                           "--dir", d, "--console-baud", "4000", "--key-gap", "60",
                           "--serial-link", os.path.join(d, "cu.ce158")])
ctl = lambda *a: subprocess.run([sys.executable, os.path.join(HERE, "kvm1500ctl.py"), "--sock", sock, *a],
                                capture_output=True, text=True, timeout=10)
try:
    for _ in range(50):
        if os.path.exists(sock):
            break
        time.sleep(0.1)
    check(os.path.islink(os.path.join(d, "console")) and os.path.islink(os.path.join(d, "aux")),
          "console and aux symlinks created")

    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.connect(sock); s.settimeout(1.0)
    buf = bytearray()
    last_ram = [bytes(P.DISP_RAM)]
    def next_display():
        """Next screen from the daemon, decoded to 156 column masks (the RAM is in last_ram)."""
        while True:
            for m in P.split_daemon_msgs(buf):
                if m[0] == "D":
                    last_ram[0] = m[1][:P.DISP_RAM]
                    return D.decode(last_ram[0])
            buf.extend(s.recv(4096))
    t0 = time.monotonic(); n = 0
    while time.monotonic() - t0 < 1.0:
        next_display(); n += 1
    check(18 <= n <= 22, f"about 20 screens per second (got {n})")

    # read semantic: ID and display through kvm1500ctl
    out = ctl("read", "0x0000", "4")
    check(out.stdout.strip() == "4b 56 15 02", f"ctl read ID -> {out.stdout.strip()}")
    # write semantic: sideband scratch RAM
    ctl("write", "0x8010", "de", "ad", "be", "ef")
    out = ctl("read", "0x8010", "4")
    check(out.stdout.strip() == "de ad be ef", "ctl sideband write then read back")
    out = ctl("read", "0x000A", "2")
    check(out.stdout.strip() == "a0 0f", "console baud 4000 written at start")

    # key events: a quick tap must still be seen, and a press must stay
    s.sendall(bytes([ord("E"), P.key_event(0, 3, True), ord("E"), P.key_event(0, 3, False),
                     ord("E"), P.key_event(1, 2, True)]))
    seen_tap = False
    t0 = time.monotonic()
    while time.monotonic() - t0 < 0.6:
        cols = next_display()
        if cols[3] & 0x7E == 0x7E:
            seen_tap = True
    check(seen_tap, "short key tap (press+release in one burst) reaches the emulator")
    out = ctl("read", "0x0100", "4")
    check(out.stdout.strip() == "00 00 04 00", f"KEY_MATRIX after events -> {out.stdout.strip()}")
    ctl("key", "1", "2", "release")
    time.sleep(0.3)
    check(ctl("read", "0x0102", "2").stdout.strip() == "00 00", "ctl key release")

    # typed text: A, then ( and ! (SHIFT then F1), seen as lit keys on the stub display
    ctl("type", "A(!")
    want = {6 * 11 + 3: "A", 3 * 11 + 6: "(", 0 * 11 + 4: "SHIFT", 1 * 11 + 4: "F1"}
    seen, shift_legend = set(), False
    t0 = time.monotonic()
    while time.monotonic() - t0 < 2.5 and (len(seen) < len(want) or not shift_legend):
        cols = next_display()
        shift_legend |= "SHIFT" in D.annunciators(last_ram[0])
        for a_, nm in want.items():
            if cols[a_] & 0x7E == 0x7E:
                seen.add(nm)
    check(seen == set(want.values()), f"ctl type 'A(!' presses A, (, SHIFT, F1 (seen {sorted(seen)})")
    check(shift_legend, "the SHIFT annunciator is lit while the SHIFT key is down")
    time.sleep(0.3)
    check(ctl("read", "0x0100", "16").stdout.split() == ["00"] * 16, "all keys released after the typed text")
    check(ctl("on", "press").returncode == 0, "ctl on press")
    time.sleep(0.3)
    check(ctl("read", "0x0100", "2").stdout.split() == ["00", "01"], "ON/BREAK is column 0 row 8")
    ctl("on", "release")
    check(ctl("reset").returncode == 0, "ctl reset (ALL RESET)")

    # console round trip through the 4000 baud emulated port
    fd = os.open(os.path.join(d, "console"), os.O_RDWR | os.O_NOCTTY); tty.setraw(fd)
    msg = bytes(range(32, 127)) * 2 + b"0123456789"
    os.write(fd, msg)
    got, dt = pump(fd, len(msg), 5)
    check(got == msg, f"console echo of {len(msg)} bytes intact")
    check(dt > len(msg) * 10 / 4000 * 0.9, f"console paced at about 4000 baud ({len(msg)*10/dt:.0f} baud seen)")
    os.close(fd)

    # the same port as a program sees it: opened with pyserial, by the second link
    import fcntl, serial, termios
    p = os.path.join(d, "cu.ce158")
    check(os.path.realpath(p) == os.path.realpath(os.path.join(d, "console")), "--serial-link is the same port")
    for baud in (1200, 4800):
        with serial.Serial(p, baud, timeout=3) as ser:
            ser.write(b"serial %d\r\n" % baud)
            check(ser.read(13) == b"serial %d\r\n" % baud, f"pyserial at {baud} baud: open, write, read, close")
    # XOFF from the computer stops a host program that has IXON set, after the bytes on the way
    fd = os.open(p, os.O_RDWR | os.O_NOCTTY); tty.setraw(fd)
    at = termios.tcgetattr(fd); at[0] |= termios.IXON; termios.tcsetattr(fd, termios.TCSANOW, at)
    os.write(fd, b"\x13" + b"x" * 600)
    got, _ = pump(fd, 600, 3)
    check(len(got) < 200, f"XOFF stops the host after {len(got)} of 600 bytes")
    os.set_blocking(fd, True)
    termios.tcflow(fd, termios.TCOON)
    rest, _ = pump(fd, 600 - len(got), 6)
    check(len(got) + len(rest) == 600, "XON lets the rest go, nothing is lost")
    os.close(fd)

    # aux round trip, larger than the FPGA FIFOs
    fd = os.open(os.path.join(d, "aux"), os.O_RDWR | os.O_NOCTTY); tty.setraw(fd)
    blob = os.urandom(2000)
    os.write(fd, blob)
    got, dt = pump(fd, len(blob), 10)
    check(got == blob, f"aux loopback of 2000 random bytes intact ({len(blob)/dt:.0f} B/s)")
    os.close(fd)
finally:
    daemon.terminate(); daemon.wait(3)
    fake.terminate(); fake.wait(3)
check(not os.path.lexists(os.path.join(d, "console")) and not os.path.lexists(sock)
      and not os.path.lexists(os.path.join(d, "cu.ce158")),
      "symlinks and socket removed on exit")

# Slow simulation: every reply takes 0.4 s, 20 times the normal 20 ms round trip. With
# --time-scale 20 the daemon must wait, not resend: no retry, and data still arrives intact.
def slow_scenario(extra, delay, label, max_retries):
    d2 = tempfile.mkdtemp(prefix="kvm1500-slow-")
    sock2 = os.path.join(d2, "control.sock")
    f2 = subprocess.Popen([sys.executable, os.path.join(HERE, "fake_fpga.py"), "--reply-delay", str(delay)],
                          stdout=subprocess.PIPE, text=True)
    port2 = f2.stdout.readline().strip()
    d_ = subprocess.Popen([sys.executable, os.path.join(HERE, "kvm1500d.py"), "--port", port2, "--dir", d2,
                           "--console-baud", "4000", *extra], stderr=subprocess.PIPE, text=True)
    err = ""
    try:
        for _ in range(50):
            if os.path.exists(sock2):
                break
            time.sleep(0.1)
        c2 = lambda *a: subprocess.run([sys.executable, os.path.join(HERE, "kvm1500ctl.py"), "--sock", sock2, *a],
                                       capture_output=True, text=True, timeout=30)
        ok_id = c2("read", "0x0000", "4").stdout.strip() == "4b 56 15 02"
        check(ok_id, f"{label}: ctl read ID")
        fd = os.open(os.path.join(d2, "console"), os.O_RDWR | os.O_NOCTTY); tty.setraw(fd)
        msg = bytes(range(48, 112))
        os.write(fd, msg)
        got, dt = pump(fd, len(msg), 40)
        os.close(fd)
        check(got == msg, f"{label}: console echo of {len(msg)} bytes intact ({dt:.1f} s)")
    finally:
        d_.terminate()
        try:
            err = d_.communicate(timeout=5)[1]
        except subprocess.TimeoutExpired:
            d_.kill()
        f2.terminate(); f2.wait(3)
    m = [l for l in err.splitlines() if "retries" in l]
    retries = int(m[-1].split("retries")[1].split()[0]) if m else -1
    check(0 <= retries <= max_retries, f"{label}: {retries} retries (allowed {max_retries})")

slow_scenario(["--time-scale", "20"], 0.4, "time-scale 20, reply 0.4 s", 0)
# No flag: the measured round trip must stop the resends after the first few cycles.
slow_scenario([], 0.2, "adaptive, reply 0.2 s", 6)

print("PASS" if fails == 0 else f"FAIL ({fails})")
sys.exit(1 if fails else 0)

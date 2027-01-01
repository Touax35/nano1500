#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Types short and long lines on the board at a fixed key rate, and records the HDMI dropouts you see.

  .venv/bin/python tools/hdmi_typing.py          needs nano.sh (or kvm1500d.py) running, one minute

Look at the monitor and press Enter in this terminal at each dropout. Ctrl-C stops the test early
and still prints the result. The window of nano.sh can stay open, but do not type in it.

The blocks are S (short lines), L (long lines), K (SHIFT only), H (a long line stays on the screen,
no keys) and I (empty line, no keys). S, L and K have the same key rate. A pause of 3 seconds
follows each block, so that a late mark does not count for the next one.
Each line is cleared with CL and never entered, so the BASIC program in the board stays. The
result gives the dropouts per minute of each block type, and of each part of the long lines.
For a rare fault use longer blocks, for example --blocks SLILSI --minutes 5. The PC-1500 goes off
after about 7 minutes with no key: keep I blocks shorter than that, and apart.
"""
import argparse, os, select, socket, sys, time
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "host"))
import kvm1500proto as P
import pc1500display as D
import pc1500keys as K

LCD = 26                                    # characters of the PC-1500 display
NAMES = {"S": "short lines", "L": "long lines", "K": "SHIFT only", "H": "line held, no keys",
         "I": "empty line, no keys", "P": "preparation"}

ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
ap.add_argument("--dir", default=os.path.join(HERE, "..", "build", "run"))
ap.add_argument("--blocks", default="SLSL", help="order of the blocks (default %(default)s)")
ap.add_argument("--minutes", type=float, default=0.25, help="length of a block (default %(default)s)")
ap.add_argument("--short", type=int, default=20, help="characters of a short line (default %(default)s)")
ap.add_argument("--long", type=int, default=60, help="characters of a long line (default %(default)s)")
ap.add_argument("--rate", type=float, default=4, help="keys per second (default %(default)s)")
ap.add_argument("--reaction", type=float, default=0.7,
                help="seconds from a dropout to your key press (default %(default)s)")
ap.add_argument("--log", default=None, help="log file (default build/run/hdmi_typing-DATE.log)")
a = ap.parse_args()
if not a.blocks or set(a.blocks) - set("SLKHI"):
    ap.error("--blocks takes the letters S, L, K, H and I")
if not (1 <= a.short <= LCD < a.long <= 79):
    ap.error("--short must be 1 to 26, --long 27 to 79")
if not 0 < a.rate <= 6:
    ap.error("--rate must be above 0 and at most 6")

km = K.KeyMap.load()
sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
sock.connect(os.path.join(a.dir, "control.sock"))
buf, picture = bytearray(), None
stdin_open = True
log = open(a.log or os.path.join(a.dir, time.strftime("hdmi_typing-%Y%m%d-%H%M%S.log")), "w", buffering=1)

spans = []                                  # (start, end, block type, characters in the line)
marks = []                                  # time of each dropout
keys = {"S": 0, "L": 0}                     # letters sent
lost = {"S": 0, "L": 0}                     # letters that did not change the LCD


def say(msg):
    line = time.strftime("%H:%M:%S ") + msg
    print(line, flush=True)
    log.write(line + "\n")


def run(until):
    """Let time pass: keep the last LCD picture and take the marks of the user."""
    global picture, stdin_open
    while (left := until - time.monotonic()) > 0:
        ready = select.select([sock] + ([sys.stdin] if stdin_open else []), [], [], left)[0]
        if sock in ready:
            data = sock.recv(4096)
            if not data:
                raise ConnectionError("the daemon closed the connection (is the board still on USB?)")
            buf.extend(data)
            for m in P.split_daemon_msgs(buf):
                if m[0] == "D":
                    picture = D.decode(m[1][:P.DISP_RAM])
        if sys.stdin in ready:
            if not os.read(sys.stdin.fileno(), 1024):
                stdin_open = False
            else:
                marks.append(time.monotonic() - a.reaction)
                kind, n = state_at(marks[-1])
                say("DROPOUT %d: %s, %d characters in the line" % (len(marks), NAMES.get(kind, "?"), n))


def state_at(t):
    for start, end, kind, n in reversed(spans + [current]):
        if start <= t < end:
            return kind, n
    return "", 0


def step(kind, n, seconds, name=None):
    """One key (or none), then the wait that keeps the rate."""
    global current
    start = time.monotonic()
    current = (start, float("inf"), kind, n)
    log.write("key %.3f %s %d %s\n" % (time.time(), kind or "-", n, name or "-"))
    try:
        if name:
            c, r = km.pos(name)
            sock.sendall(bytes([ord("E"), P.key_event(c, r, True)]))
            try:
                run(start + 0.06)
            finally:
                sock.sendall(bytes([ord("E"), P.key_event(c, r, False)]))
        run(start + seconds)
    finally:
        spans.append((start, time.monotonic(), kind, n))


def block(kind):
    if kind == "H":
        for i in range(a.long):
            step("P", i + 1, 1 / a.rate, chr(65 + i % 26))
        step("P", a.long, 3.0)
    end = time.monotonic() + a.minutes * 60
    if kind in "HI":
        while time.monotonic() < end:
            step(kind, a.long if kind == "H" else 0, min(1.0, max(0.01, end - time.monotonic())))
        return
    if kind == "K":
        while time.monotonic() < end:       # two taps: SHIFT on, then off
            step("K", 0, 1 / a.rate, "SHIFT")
            step("K", 0, 1 / a.rate, "SHIFT")
        return
    size = a.short if kind == "S" else a.long
    while time.monotonic() < end:
        for i in range(size):
            before = picture
            step(kind, i + 1, 1 / a.rate, chr(65 + i % 26))
            keys[kind] += 1
            lost[kind] += picture == before
        step(kind, 0, 1 / a.rate, "CL")


def result():
    def row(label, test):
        secs = sum(e - s for s, e, k, n in spans if test(k, n))
        hits = sum(1 for t in marks if any(s <= t < e and test(k, n) for s, e, k, n in spans))
        if secs:
            say("%-36s %5.1f min  %3d dropouts  %5.2f per minute" % (label, secs / 60, hits, hits * 60 / secs))
    say("--- result")
    for k in "SLKHIP":
        row(NAMES[k], lambda kind, n, k=k: kind == k)
    row("long lines, characters 0 to %d" % LCD, lambda k, n: k == "L" and n <= LCD)
    row("long lines, characters %d to %d" % (LCD + 1, a.long), lambda k, n: k == "L" and n > LCD)
    for k in "SL":
        if keys[k]:
            say("%s: %d letters sent, %d did not change the LCD" % (NAMES[k], keys[k], lost[k]))
    print("log:", log.name)


current = (time.monotonic(), float("inf"), "", 0)
say("blocks %s of %g minutes, lines of %d and %d characters, %g keys per second"
    % (a.blocks, a.minutes, a.short, a.long, a.rate))
say("press Enter here at each dropout")
try:
    step("", 0, 1.0, "CL")
    for number, kind in enumerate(a.blocks, 1):
        say("block %d of %d: %s" % (number, len(a.blocks), NAMES[kind]))
        block(kind)
        step("", 0, 2.75)                   # time for a late mark
        step("", 0, 0.25, "CL")
except KeyboardInterrupt:
    say("stopped")
except OSError as e:
    say("stopped: %s" % e)
finally:
    result()

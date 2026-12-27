#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""kvm1500-view: shows the 156x7 screen with its annunciators and sends host key presses as key events.

  python3 kvm1500_view.py                 Tk window (needs tkinter)
  python3 kvm1500_view.py --text          display only, in the terminal

Keys follow the PC-1500 keyboard of the Sail emulator (see pc1500keys.py and
keymap.json): letters, arrows, F1-F11, Enter, Space and keypad digits are held
keys; digits and punctuation are typed from the character the host keyboard
makes, with SHIFT added where the PC-1500 needs it. The host Shift key is not
sent. F12 is ON/BREAK, Shift+F12 is OFF, Ctrl+F12 is ALL RESET (CTRL, 0x0008).
Each press or release is sent as one KEY_EVENT (written to FPGA address 0x0010).
"""
import argparse, os, socket, sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import kvm1500proto as P
import pc1500keys as K
import pc1500display as D

W, H = D.COLS, D.ROWS


class Link:
    def __init__(self, path):
        self.s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.s.connect(path)
        self.buf = bytearray()

    def poll(self, block=False):
        """Return (display RAM, status, bad_frames) of the newest screen, or None."""
        self.s.setblocking(block)
        try:
            while True:
                data = self.s.recv(65536)
                if not data:
                    raise ConnectionError("daemon closed the socket")
                self.buf += data
                if block:
                    break
        except BlockingIOError:
            pass
        latest = None
        for m in P.split_daemon_msgs(self.buf):
            if m[0] == "D":
                latest = (m[1][:P.DISP_RAM], m[1][P.DISP_RAM], m[1][P.DISP_RAM + 1])
        return latest

    def key(self, col, row, pressed):
        self.s.sendall(bytes([ord("E"), P.key_event(col, row, pressed)]))

    def write(self, addr, data):
        self.s.sendall(bytes([ord("W"), 0, addr >> 8, addr & 0xFF, len(data)]) + bytes(data))


def run_text(link):
    sys.stdout.write("\x1b[2J")
    while True:
        d = link.poll(block=True)
        if d is None:
            continue
        ram, status, bad = d
        lines = D.render_text(D.decode(ram))
        sys.stdout.write("\x1b[H" + "\n".join(lines) +
                         f"\n{D.legend(ram):<{W}}\nstatus {status:02x}  bad frames {bad:3d}\x1b[K\n")
        sys.stdout.flush()


def run_tk(link, keymap, scale):
    import tkinter as tk

    root = tk.Tk()
    root.title("KVM1500")
    pad = scale
    off, on = "#9aa58a", "#1d2418"
    cv = tk.Canvas(root, width=W * scale + 2 * pad, height=H * scale + 2 * pad,
                   bg=off, highlightthickness=0)
    cv.pack()
    legend = tk.Label(root, anchor="w", font=("TkFixedFont", 10, "bold"))
    legend.pack(fill="x")
    status = tk.Label(root, anchor="w", font=("TkFixedFont", 9))
    status.pack(fill="x")
    rects = [[cv.create_rectangle(pad + x * scale, pad + y * scale,
                                  pad + (x + 1) * scale - 1, pad + (y + 1) * scale - 1,
                                  width=0, fill=off) for y in range(H)] for x in range(W)]
    shown = [bytes(W)]
    host = K.HostKeys(keymap)
    release_timer = {}

    def run(actions):
        for a in actions:
            if a[0] == "key":
                link.key(a[1], a[2], a[3])
            else:
                link.write(P.A_CTRL, [1])

    def down(ev):
        if ev.keycode in release_timer:              # X11 auto-repeat: ignore
            root.after_cancel(release_timer.pop(ev.keycode)); return
        run(host.key_down(ev.keycode, ev.keysym, ev.char,
                          shift=bool(ev.state & 0x1), ctrl=bool(ev.state & 0x4)))

    def really_up(kc):
        release_timer.pop(kc, None)
        run(host.key_up(kc))

    def up(ev):
        if ev.keycode in host.down:
            release_timer[ev.keycode] = root.after(30, really_up, ev.keycode)

    def unfocus(_):
        for kc in list(host.down):
            really_up(kc)

    root.bind("<KeyPress>", down)
    root.bind("<KeyRelease>", up)
    root.bind("<FocusOut>", unfocus)

    def tick():
        d = link.poll()
        if d is not None:
            ram, st, bad = d
            cols = D.decode(ram)
            legend.config(text=D.legend(ram))
            for x in range(W):
                if cols[x] != shown[0][x]:
                    for y in range(H):
                        cv.itemconfigure(rects[x][y], fill=on if cols[x] >> y & 1 else off)
            shown[0] = cols
            status.config(text=f"status {st:02x}  bad frames {bad:3d}  keys down {len(host.down)}")
        root.after(10, tick)

    tick()
    root.mainloop()


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--sock", default="/tmp/kvm1500/control.sock")
    ap.add_argument("--keymap", default=K.DEFAULT_KEYMAP)
    ap.add_argument("--scale", type=int, default=6, help="pixels per LCD dot")
    ap.add_argument("--text", action="store_true", help="terminal display only")
    a = ap.parse_args()
    link = Link(a.sock)
    if a.text:
        run_text(link)
    else:
        run_tk(link, K.KeyMap.load(a.keymap), a.scale)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        pass

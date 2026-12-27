#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""kvm1500ctl: read or write any FPGA address through the running kvm1500d.

  kvm1500ctl.py read  0x0000 4            -> 4b 56 15 02
  kvm1500ctl.py write 0x8000 de ad be ef
  kvm1500ctl.py key   3 5 press|release   (column, row)
  kvm1500ctl.py type  'PRINT 1+2\\n'        type text on the PC-1500 keyboard (\\n = ENTER)
  kvm1500ctl.py tap   SHIFT F1 ENTER      tap the named keys in turn (names: keymap.json)
  kvm1500ctl.py on    press|release       ON/BREAK key
  kvm1500ctl.py reset                     ALL RESET (CTRL bit 0)
Addresses and bytes accept hex (0x.. or bare hex for bytes).
"""
import argparse, os, socket, sys, time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import kvm1500proto as P
import pc1500keys as K


def transact(sock_path, msg, want, timeout=2.0):
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.connect(sock_path)
    s.sendall(msg)
    if want is None:
        return None
    buf, end = bytearray(), time.monotonic() + timeout
    s.settimeout(0.2)
    while time.monotonic() < end:
        try:
            data = s.recv(65536)
        except socket.timeout:
            continue
        if not data:
            break
        buf += data
        for m in P.split_daemon_msgs(buf):
            if m[0] == want:
                return m
    raise TimeoutError("no answer from kvm1500d")


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--sock", default="/tmp/kvm1500/control.sock")
    sub = ap.add_subparsers(dest="cmd", required=True)
    r = sub.add_parser("read"); r.add_argument("addr"); r.add_argument("count", type=int)
    w = sub.add_parser("write"); w.add_argument("addr"); w.add_argument("data", nargs="+")
    k = sub.add_parser("key"); k.add_argument("col", type=int); k.add_argument("row", type=int)
    k.add_argument("action", choices=["press", "release"])
    t = sub.add_parser("type"); t.add_argument("text")
    tp = sub.add_parser("tap"); tp.add_argument("names", nargs="+")
    o = sub.add_parser("on"); o.add_argument("action", choices=["press", "release"])
    sub.add_parser("reset")
    ap.add_argument("--keymap", default=K.DEFAULT_KEYMAP)
    a = ap.parse_args()

    if a.cmd == "read":
        addr = int(a.addr, 0)
        _, _, st, data = transact(a.sock, bytes([ord("R"), 1, addr >> 8, addr & 0xFF, a.count]), "r")
        print(" ".join(f"{b:02x}" for b in data))
    elif a.cmd == "write":
        addr = int(a.addr, 0)
        data = bytes(int(x, 16) for x in a.data)
        _, _, st, _ = transact(a.sock, bytes([ord("W"), 1, addr >> 8, addr & 0xFF, len(data)]) + data, "w")
    elif a.cmd == "reset":
        _, _, st, _ = transact(a.sock, bytes([ord("W"), 1, P.A_CTRL >> 8, P.A_CTRL & 0xFF, 1, 1]), "w")
    elif a.cmd in ("type", "tap", "on"):
        km = K.KeyMap.load(a.keymap)
        if a.cmd == "type":
            events = km.type_text(a.text)
        elif a.cmd == "tap":
            events = km.tap(a.names)
        else:
            events = [(*km.on_pos, a.action == "press")]
        data = b"".join(bytes([ord("E"), P.key_event(*e)]) for e in events)
        transact(a.sock, data, None)
        return
    else:
        transact(a.sock, bytes([ord("E"), P.key_event(a.col, a.row, a.action == "press")]), None)
        return
    if st & P.ST_UNMAPPED:
        print("warning: unmapped address", file=sys.stderr)
    sys.exit(1 if st & (P.ST_MALFORMED | P.ST_OVERFLOW) else 0)


if __name__ == "__main__":
    main()

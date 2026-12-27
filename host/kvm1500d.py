#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""kvm1500d: host daemon for the KVM1500 UART bridge (protocol v2).

The host is the master. Every 50 ms the daemon sends one REQUEST with:
  key events (WSTREAM 0x0010), console and aux bytes (WSTREAM 0x0020/0x0028),
  console and aux reads (RSTREAM), any queued sideband reads/writes from
  clients, a READ of the display RAM (0x1000, 160 bytes) and of STATUS/BAD_FRAMES.
If the REPLY does not come back it resends the same request (same TAG), so
every operation runs exactly once.

Timing. All times below are FPGA time. --time-scale S says how many real
seconds one FPGA second takes: 1 for a board, 50 for a simulation that runs
50 times slower than real time. The cycle (--cycle-ms, default 50) and the
reply timeout are multiplied by S. The reply timeout is not fixed: it is the
time to send the request and receive the longest possible reply at the link
baud rate, plus 20 ms, or 3 times the slowest round trip seen lately, if that
is longer. Each resend waits one more timeout than the one before. The daemon never sends a new request while one is in flight, and
it resends only after the timeout, so a slow simulation is not flooded.

Endpoints in --dir (default /tmp/kvm1500):
  console       symlink to a PTY: the emulated computer's serial port. On the nano board it is
                the RS-232 port of the CE-158. --serial-link PATH adds a second symlink to it.
  aux           symlink to a PTY: aux channel
  control.sock  Unix socket for the viewer and kvm1500ctl (see kvm1500proto)
"""
import argparse, errno, logging, os, select, signal, socket, sys, time, tty
from collections import deque

import serial

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import kvm1500proto as P

PTY_BUF_MAX = 64 * 1024
CON_CHUNK = 32        # console bytes per cycle each way: 640 bytes/s at 50 ms, more than 4800 baud
log = logging.getLogger("kvm1500d")


class Pty:
    """A PTY whose slave side is published through a stable symlink."""

    def __init__(self, link, extra=(), buf_max=PTY_BUF_MAX):
        """extra: more symlinks. buf_max: how much to take from the program that writes. The rest
        waits in the kernel, where XOFF from the other side can still hold it (IXON)."""
        self.buf_max = buf_max
        self.master, self.slave = os.openpty()
        tty.setraw(self.slave)
        os.set_blocking(self.master, False)
        self.name = os.ttyname(self.slave)
        self.links = []
        for path in (link, *extra):
            if os.path.lexists(path) and not os.path.islink(path):
                sys.exit(f"{path} exists and is not a symbolic link: not replaced")
            try:
                if os.path.islink(path):
                    os.unlink(path)
                os.symlink(self.name, path)
            except OSError as e:
                sys.exit(f"cannot make the link {path}: {e.strerror}")
            self.links.append(path)
        self.to_fpga = bytearray()
        self.to_user = bytearray()
        log.info("%s -> %s", ", ".join(self.links), self.name)

    def want_read(self):
        return len(self.to_fpga) < self.buf_max

    def on_readable(self):
        try:
            self.to_fpga += os.read(self.master, min(4096, self.buf_max - len(self.to_fpga)))
        except OSError as e:
            if e.errno not in (errno.EAGAIN, errno.EIO):
                raise

    def flush(self):
        try:
            n = os.write(self.master, self.to_user)
            del self.to_user[:n]
        except OSError as e:
            if e.errno not in (errno.EAGAIN, errno.EIO):
                raise

    def close(self):
        for path in self.links:
            try:
                if os.path.islink(path) and os.readlink(path) == self.name:
                    os.unlink(path)
            except OSError:
                pass
        os.close(self.master)
        os.close(self.slave)


class Pending:
    """The request in flight and what it took from each queue."""

    def __init__(self, tag, req, frame):
        self.tag, self.req, self.frame = tag, req, frame
        self.idx = {}          # name -> op index
        self.client_ops = []   # (op index, client socket, id, kind)
        self.tries = 0


class Daemon:
    def __init__(self, args):
        self.args = args
        self.scale = args.time_scale
        self.cycle_s = args.cycle_ms / 1000.0 * self.scale
        self.rtt = 0.0                    # slowest recent round trip, seconds
        self.sent_at = self.first_sent_at = 0.0
        os.makedirs(args.dir, exist_ok=True)
        self.ser = serial.Serial(args.port, args.baud, timeout=0)
        self.ser.reset_input_buffer()
        self.console = Pty(os.path.join(args.dir, "console"), args.serial_link, 2 * CON_CHUNK)
        self.con_queued = 0               # console bytes that wait in the FPGA, at the last reply
        self.aux = Pty(os.path.join(args.dir, "aux"))
        self.sock_path = os.path.join(args.dir, "control.sock")
        try:
            os.unlink(self.sock_path)
        except FileNotFoundError:
            pass
        self.lsock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.lsock.bind(self.sock_path)
        self.lsock.listen(8)
        self.lsock.setblocking(False)
        self.clients = {}                 # socket -> rx bytearray
        self.key_events = deque()
        self.side_ops = deque()           # (client, id, 'W'|'R', addr, data|count)
        self.tag = 0
        self.pending = None
        self.parser = P.Parser()
        self.stats = dict(cycles=0, retries=0, errors=0)
        # first request: console baud and key gap, if given
        if args.console_baud:
            self.side_ops.append((None, 0, "W", P.A_BAUD,
                                  bytes([args.console_baud & 0xFF, args.console_baud >> 8])))
        if args.key_gap is not None:
            self.side_ops.append((None, 0, "W", P.A_KEY_GAP, bytes([args.key_gap])))
        log.info("serial %s at %d baud, control socket %s", args.port, args.baud, self.sock_path)

    # --------------------------------------------------------------- cycle
    def build_request(self):
        r = P.Request()
        self.tag = 1 if self.tag == 255 else self.tag + 1
        pend = Pending(self.tag, r, None)
        if self.key_events:
            pend.idx["kev"] = r.wstream(P.A_KEY_EVENT, list(self.key_events)[:32])
        room = min(CON_CHUNK, self.args.console_queue - self.con_queued)
        if self.console.to_fpga and room > 0:
            pend.idx["cw"] = r.wstream(P.A_CON_DATA, self.console.to_fpga[:room])
        pend.idx["cf"] = r.read(P.A_CON_FREE, 1)
        if len(self.console.to_user) < PTY_BUF_MAX:
            pend.idx["cr"] = r.rstream(P.A_CON_DATA, CON_CHUNK)
        if self.aux.to_fpga:
            pend.idx["aw"] = r.wstream(P.A_AUX_DATA, self.aux.to_fpga[:self.args.aux_chunk])
        if len(self.aux.to_user) < PTY_BUF_MAX:
            pend.idx["ar"] = r.rstream(P.A_AUX_DATA, self.args.aux_chunk)
        pend.idx["disp"] = r.read(P.A_DISPLAY, P.DISP_RAM)
        pend.idx["stat"] = r.read(P.A_STATUS, 2)
        while self.side_ops:
            c, cid, kind, addr, arg = self.side_ops[0]
            extra = 4 + (len(arg) if kind == "W" else 0)
            rextra = arg if kind == "R" else 0
            if r.payload_len() + extra > P.MAXLEN or r.reply_len() + rextra > P.MAXLEN:
                break
            self.side_ops.popleft()
            i = r.write(addr, arg) if kind == "W" else r.read(addr, arg)
            pend.client_ops.append((i, c, cid, kind))
        pend.frame = P.build(P.T_REQ, r.encode(self.tag))
        return pend

    def reply_timeout(self):
        """Seconds to wait for the reply before resending (real time)."""
        if self.args.reply_timeout_ms is not None:
            return self.args.reply_timeout_ms / 1000.0 * self.scale
        p = self.pending
        nbytes = len(p.frame) + p.req.reply_len() + P.FRAME_OVERHEAD
        link = nbytes * 10.0 / self.args.baud            # request + reply on the wire
        base = max(self.scale * (0.020 + 1.5 * link), 3.0 * self.rtt)
        return base * (1 + min(p.tries, 8))              # back off on each resend

    def send(self):
        now = time.monotonic()
        if self.pending is None:
            self.pending = self.build_request()
            self.first_sent_at = now
        else:
            self.pending.tries += 1
            self.stats["retries"] += 1
        self.parser.reset()
        self.ser.write(self.pending.frame)
        self.sent_at = now
        self.stats["cycles"] += 1

    def on_serial(self):
        data = self.ser.read(4096)
        if not data or self.pending is None:
            return
        for ftype, payload in self.parser.feed(data):
            if ftype != P.T_REP or not payload or payload[0] != self.pending.tag:
                continue
            try:
                tag, status, res = self.pending.req.decode(payload)
            except ValueError:
                self.stats["errors"] += 1
                continue
            self.complete(status, res)

    def complete(self, status, res):
        p, self.pending = self.pending, None
        # time since the first send: an upper bound of the round trip, safe after resends
        self.rtt = max(time.monotonic() - self.first_sent_at, 0.9 * self.rtt)
        if status & (P.ST_MALFORMED | P.ST_OVERFLOW):
            log.warning("FPGA reported status %02x", status)
            self.stats["errors"] += 1
        g = lambda k: res[p.idx[k]] if k in p.idx else None
        if g("kev") is not None:
            for _ in range(g("kev")):
                self.key_events.popleft()
        free = g("cf")[0]                 # of 256, capped at 255
        self.con_queued = 0 if free == 255 else 256 - free
        if g("cw") is not None:
            del self.console.to_fpga[:g("cw")]
        if g("aw") is not None:
            del self.aux.to_fpga[:g("aw")]
        if g("cr"):
            self.console.to_user += g("cr")
        if g("ar"):
            self.aux.to_user += g("ar")
        msg = b"D" + g("disp") + g("stat")
        for i, c, cid, kind in p.client_ops:
            if c is None or c not in self.clients:
                continue
            reply = bytes([ord("w"), cid, status]) if kind == "W" else \
                bytes([ord("r"), cid, status, len(res[i])]) + res[i]
            self.send_to(c, reply)
        self.broadcast(msg)

    # ------------------------------------------------------------ clients
    def send_to(self, s, msg):
        try:
            s.sendall(msg)
        except OSError:
            self.drop(s)

    def broadcast(self, msg):
        for s in list(self.clients):
            self.send_to(s, msg)

    def drop(self, s):
        self.clients.pop(s, None)
        s.close()

    def on_client(self, s):
        try:
            data = s.recv(4096)
        except OSError:
            data = b""
        if not data:
            self.drop(s)
            return
        buf = self.clients[s]
        buf += data
        while buf:
            t = buf[0]
            if t == ord("E"):
                if len(buf) < 2:
                    break
                self.key_events.append(buf[1]); del buf[:2]
            elif t == ord("W"):
                if len(buf) < 5 or len(buf) < 5 + buf[4]:
                    break
                n = buf[4]
                if n:
                    self.side_ops.append((s, buf[1], "W", buf[2] << 8 | buf[3], bytes(buf[5:5 + n])))
                del buf[:5 + n]
            elif t == ord("R"):
                if len(buf) < 5:
                    break
                if buf[4]:
                    self.side_ops.append((s, buf[1], "R", buf[2] << 8 | buf[3], buf[4]))
                del buf[:5]
            else:
                log.warning("bad client message tag %r", t)
                self.drop(s)
                return

    # --------------------------------------------------------------- loop
    def run(self):
        next_cycle = time.monotonic()
        last_stats = next_cycle
        while True:
            now = time.monotonic()
            if self.pending is None:
                if now >= next_cycle:
                    self.send()       # a new request
                    next_cycle += self.cycle_s
                    if next_cycle < now:
                        next_cycle = now + self.cycle_s
            elif now - self.sent_at >= self.reply_timeout():
                self.send()           # the same request again
            if now - last_stats > 10:
                log.info("cycles %(cycles)d retries %(retries)d errors %(errors)d", self.stats)
                last_stats = now
            rl = [self.ser.fileno(), self.lsock] + list(self.clients)
            rl += [p.master for p in (self.console, self.aux) if p.want_read()]
            wl = [p.master for p in (self.console, self.aux) if p.to_user]
            r, w, _ = select.select(rl, wl, [], max(0.0, min(next_cycle - time.monotonic(), 0.005)))
            for fd in r:
                if fd == self.ser.fileno():
                    self.on_serial()
                elif fd is self.lsock:
                    c, _ = self.lsock.accept()
                    c.setblocking(False)
                    # A window can stop reading for a while (a drag resize). Do not drop it.
                    try:
                        c.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 1 << 20)
                    except OSError:
                        pass
                    self.clients[c] = bytearray()
                elif fd == self.console.master:
                    self.console.on_readable()
                elif fd == self.aux.master:
                    self.aux.on_readable()
                else:
                    self.on_client(fd)
            for fd in w:
                (self.console if fd == self.console.master else self.aux).flush()

    def close(self):
        log.info("cycles %(cycles)d retries %(retries)d errors %(errors)d", self.stats)
        for p in (self.console, self.aux):
            p.close()
        try:
            os.unlink(self.sock_path)
        except OSError:
            pass
        self.ser.close()


def default_port():
    """The UART of the BL616 is its second serial port (the first one is the JTAG)."""
    import glob
    if os.path.exists("/dev/ttyUSB1"):
        return "/dev/ttyUSB1"
    mac = sorted(glob.glob("/dev/cu.usbserial-*"))
    if len(mac) >= 2:
        return mac[1]
    sys.exit("no board serial port found (looked for /dev/ttyUSB1 and the second /dev/cu.usbserial-*): "
             "is the board plugged in? Give --port.")


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--port", default=None,
                    help="board serial port (default: /dev/ttyUSB1 on Linux, the second /dev/cu.usbserial-* on macOS)")
    ap.add_argument("--baud", type=int, default=115200, help="link baud rate (default %(default)s)")
    ap.add_argument("--dir", default="/tmp/kvm1500", help="where symlinks and the socket go")
    ap.add_argument("--serial-link", action="append", default=[], metavar="PATH",
                    help="one more symlink to the console serial port, for example /dev/cu.ce158 "
                         "(a link in /dev needs root). Can be repeated")
    ap.add_argument("--console-queue", type=int, default=48,
                    help="most console bytes that wait in the FPGA (default %(default)s, up to 256). A small queue "
                         "lets XOFF stop the host soon, a large one hides slow cycles")
    ap.add_argument("--console-baud", type=int, default=0, help="emulated serial port baud (<= 4000)")
    ap.add_argument("--key-gap", type=int, default=None, help="ms between applied key events")
    ap.add_argument("--time-scale", type=float, default=1.0,
                    help="real seconds per FPGA second (1 = board, 50 = simulation 50 times slower)")
    ap.add_argument("--cycle-ms", type=float, default=50.0, help="FPGA ms between requests (default %(default)s)")
    ap.add_argument("--reply-timeout-ms", type=float, default=None,
                    help="FPGA ms to wait for a reply before resending (default: from baud and measured round trip)")
    ap.add_argument("--aux-chunk", type=int, default=32, help="aux bytes per cycle each way")
    ap.add_argument("-v", "--verbose", action="store_true")
    args = ap.parse_args()
    if args.port is None:
        args.port = default_port()
    logging.basicConfig(level=logging.DEBUG if args.verbose else logging.INFO,
                        format="%(asctime)s %(levelname)s %(message)s")
    signal.signal(signal.SIGTERM, lambda *_: (_ for _ in ()).throw(KeyboardInterrupt))
    d = Daemon(args)
    try:
        d.run()
    except KeyboardInterrupt:
        pass
    finally:
        d.close()


if __name__ == "__main__":
    main()

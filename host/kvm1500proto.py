# SPDX-License-Identifier: GPL-3.0-or-later
"""KVM1500 UART bridge protocol, version 2 (host master, FPGA slave).

Frame:   0x7E | TYPE | LEN_HI | LEN_LO | PAYLOAD[LEN] | CRC_HI | CRC_LO
CRC-16/CCITT-FALSE over TYPE, LEN and PAYLOAD.
TYPE 0x01 REQUEST (host -> FPGA), 0x81 REPLY (FPGA -> host).

REQUEST payload: TAG, then operations, each OP | ADDR_HI | ADDR_LO | COUNT [| DATA]
  OP 0x00 WRITE    COUNT data bytes to ADDR, ADDR+1, ...      reply: nothing
  OP 0x40 READ     COUNT bytes from ADDR, ADDR+1, ...         reply: COUNT bytes
  OP 0x80 WSTREAM  up to COUNT bytes to the port at ADDR      reply: N accepted
  OP 0xC0 RSTREAM  up to COUNT bytes from the port at ADDR    reply: N, N bytes
  OP bit 5 (0x20) on WRITE/READ: keep ADDR fixed (no increment)
REPLY payload: TAG, STATUS, then the reply bytes of every op in order.
  STATUS b0 unmapped address, b1 malformed request, b2 retry (cached reply),
         b3 reply would overflow (execution stopped)
A request whose TAG (1..255) equals the previous one is not executed again: the
FPGA resends its cached reply. TAG 0 always executes.
"""

SYNC = 0x7E
T_REQ, T_REP = 0x01, 0x81
OP_WRITE, OP_READ, OP_WSTREAM, OP_RSTREAM, OP_FIXED = 0x00, 0x40, 0x80, 0xC0, 0x20
ST_UNMAPPED, ST_MALFORMED, ST_RETRY, ST_OVERFLOW = 0x01, 0x02, 0x04, 0x08
MAXLEN = 512

# address map
A_ID, A_STATUS, A_BADCNT, A_CTRL = 0x0000, 0x0004, 0x0005, 0x0008
A_BAUD, A_KEY_GAP = 0x000A, 0x000C
A_KEY_EVENT, A_KEY_CLEAR, A_KEY_FREE = 0x0010, 0x0011, 0x0012
A_CON_DATA, A_CON_FREE, A_CON_AVAIL = 0x0020, 0x0021, 0x0022
A_AUX_DATA, A_AUX_FREE, A_AUX_AVAIL = 0x0028, 0x0029, 0x002A
A_KEY_MATRIX, A_DISPLAY, A_SIDEBAND = 0x0100, 0x1000, 0x8000
DISP_COLS, DISP_ROWS, DISP_RAM = 156, 7, 160   # glass columns and rows, display RAM bytes (see pc1500display.py)
COLS, ROWS = 8, 11
FRAME_OVERHEAD = 6      # SYNC, TYPE, LEN (2), CRC (2)
ID_BYTES = b"KV\x15\x02"


def key_event(col, row, pressed):
    return (0x80 if pressed else 0) | (col & 7) << 4 | (row & 0x0F)


def _table():
    t = []
    for i in range(256):
        c = i << 8
        for _ in range(8):
            c = ((c << 1) ^ 0x1021) if c & 0x8000 else (c << 1)
        t.append(c & 0xFFFF)
    return t


_T = _table()


def crc16(data, crc=0xFFFF):
    for b in data:
        crc = ((crc << 8) & 0xFFFF) ^ _T[((crc >> 8) ^ b) & 0xFF]
    return crc


def build(ftype, payload=b""):
    payload = bytes(payload)
    if len(payload) > 0xFFFF:
        raise ValueError("payload too long")
    body = bytes([ftype, len(payload) >> 8, len(payload) & 0xFF]) + payload
    c = crc16(body)
    return bytes([SYNC]) + body + bytes([c >> 8, c & 0xFF])


class Request:
    """A list of operations, encoded into one REQUEST payload."""

    def __init__(self):
        self.ops = []          # (op, addr, count, data)

    def write(self, addr, data, fixed=False):
        data = bytes(data)
        assert 1 <= len(data) <= 255
        self.ops.append((OP_WRITE | (OP_FIXED if fixed else 0), addr, len(data), data))
        return len(self.ops) - 1

    def read(self, addr, count, fixed=False):
        assert 1 <= count <= 255
        self.ops.append((OP_READ | (OP_FIXED if fixed else 0), addr, count, b""))
        return len(self.ops) - 1

    def wstream(self, addr, data):
        data = bytes(data)
        assert 1 <= len(data) <= 255
        self.ops.append((OP_WSTREAM, addr, len(data), data))
        return len(self.ops) - 1

    def rstream(self, addr, maxcount):
        assert 1 <= maxcount <= 255
        self.ops.append((OP_RSTREAM, addr, maxcount, b""))
        return len(self.ops) - 1

    def payload_len(self):
        return 1 + sum(4 + len(d) for _, _, _, d in self.ops)

    def reply_len(self):
        n = 2
        for op, _, c, _ in self.ops:
            kind = op & 0xC0
            n += {OP_WRITE: 0, OP_READ: c, OP_WSTREAM: 1, OP_RSTREAM: 1 + c}[kind]
        return n

    def encode(self, tag):
        out = bytearray([tag & 0xFF])
        for op, addr, count, data in self.ops:
            out += bytes([op, addr >> 8, addr & 0xFF, count]) + data
        return bytes(out)

    def decode(self, payload):
        """Return (tag, status, results); results[i] is None for WRITE, bytes for
        READ/RSTREAM, int accepted for WSTREAM. Raises ValueError if short."""
        tag, status = payload[0], payload[1]
        pos, res = 2, []
        for op, _, count, _ in self.ops:
            kind = op & 0xC0
            if kind == OP_WRITE:
                res.append(None)
            elif kind == OP_READ:
                if pos + count > len(payload):
                    raise ValueError("short reply")
                res.append(bytes(payload[pos:pos + count])); pos += count
            elif kind == OP_WSTREAM:
                if pos >= len(payload):
                    raise ValueError("short reply")
                res.append(payload[pos]); pos += 1
            else:
                if pos >= len(payload) or pos + 1 + payload[pos] > len(payload):
                    raise ValueError("short reply")
                n = payload[pos]
                res.append(bytes(payload[pos + 1:pos + 1 + n])); pos += 1 + n
        return tag, status, res


class Parser:
    """Feed bytes, get (type, payload) for every frame with a good CRC."""

    def __init__(self, maxlen=0xFFFF):
        self.maxlen = maxlen
        self.bad = 0
        self.reset()

    def reset(self):
        self.state = 0
        self.buf = bytearray()

    def feed(self, data):
        frames = []
        for b in data:
            if self.state == 0:
                if b == SYNC:
                    self.buf = bytearray()
                    self.state = 1
            elif self.state == 1:            # TYPE, LEN_HI, LEN_LO
                self.buf.append(b)
                if len(self.buf) == 3:
                    n = self.buf[1] << 8 | self.buf[2]
                    if n > self.maxlen:
                        self.bad += 1
                        self.state = 0
                    else:
                        self.need = 3 + n + 2
                        self.state = 2
            else:
                self.buf.append(b)
                if len(self.buf) == self.need:
                    body, rx = self.buf[:-2], (self.buf[-2] << 8) | self.buf[-1]
                    if crc16(body) == rx:
                        frames.append((body[0], bytes(body[3:])))
                    else:
                        self.bad += 1
                    self.state = 0
        return frames


# ---- control socket messages between kvm1500d and its clients -------------
# daemon -> client:  b'D' + 160 display RAM bytes (raw, see pc1500display.py) + STATUS reg + BAD_FRAMES reg
#                    b'w' + id + status
#                    b'r' + id + status + n + n bytes
# client -> daemon:  b'E' + key event byte
#                    b'W' + id + addr_hi + addr_lo + n + n bytes
#                    b'R' + id + addr_hi + addr_lo + n
DISP_MSG_LEN = 1 + DISP_RAM + 2


def split_daemon_msgs(buf):
    """Pop complete daemon->client messages off a bytearray."""
    out = []
    while buf:
        t = buf[0]
        if t == ord("D"):
            if len(buf) < DISP_MSG_LEN:
                break
            out.append(("D", bytes(buf[1:DISP_MSG_LEN]))); del buf[:DISP_MSG_LEN]
        elif t == ord("w"):
            if len(buf) < 3:
                break
            out.append(("w", buf[1], buf[2], b"")); del buf[:3]
        elif t == ord("r"):
            if len(buf) < 4 or len(buf) < 4 + buf[3]:
                break
            n = buf[3]
            out.append(("r", buf[1], buf[2], bytes(buf[4:4 + n]))); del buf[:4 + n]
        else:
            raise ValueError("bad message from daemon: %r" % t)
    return out

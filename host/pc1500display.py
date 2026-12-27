# SPDX-License-Identifier: GPL-3.0-or-later
"""PC-1500 display for the KVM1500 host tools (no Tk, no serial port).

The FPGA display region (0x1000-0x109F) is the display RAM of the PC-1500 as
the Sail emulator keeps it (sail5801/src/c/cpu_rts.c, pc1500_view.c): 160 bytes,
page 7600H at offsets 0x00-0x4F and page 7700H at offsets 0x50-0x9F. Bytes are
not columns. The glass has 156 columns x 7 rows. Column j and column j+78 share
the byte pair (base, base+1), for j = 0..77:

    base = 2*j            for j < 39      (page 7600H)
    base = 2*(j-39) + 80  for j >= 39     (page 7700H)

Low nibble = left column j, high nibble = right column j+78. Byte base has the
rows 0..3 of its nibble (bit 0 = row 0), byte base+1 the rows 4..7. Row 7 is not
on the glass. Offsets 0x4E and 0x4F (764EH, 764FH) are the annunciators, offsets
0x9E and 0x9F are not used.

A picture is a list of 156 integers, bit r of item c = the dot at row r (0 = top).
"""

COLS, ROWS, RAM_BYTES = 156, 7, 160
ANN0, ANN1 = 0x4E, 0x4F

# (name, byte, mask) of the annunciators in the order of the glass, left to right
# (lcd_legends() of pc1500_view.c)
ANNUNCIATORS = [
    ("BUSY", ANN0, 0x01), ("SHIFT", ANN0, 0x02), ("KANA", ANN0, 0x04), ("SMALL", ANN0, 0x08),
    ("DE", ANN1, 0x01), ("G", ANN1, 0x02), ("RAD", ANN1, 0x04),
    ("RUN", ANN1, 0x40), ("PRO", ANN1, 0x20), ("RESERVE", ANN1, 0x10),
    ("DEF", ANN0, 0x80), ("I", ANN0, 0x40), ("II", ANN0, 0x20), ("III", ANN0, 0x10),
]


def pair_base(j):
    """Offset of the first byte of the pair of columns j and j+78 (j = 0..77)."""
    return 2 * j if j < 39 else 2 * (j - 39) + 80


def decode(ram):
    """Display RAM (160 bytes, or at least 158) -> list of 156 column bit masks."""
    if len(ram) < 158:
        raise ValueError(f"display RAM needs at least 158 bytes, got {len(ram)}")
    cols = [0] * COLS
    for j in range(78):
        base = pair_base(j)
        for bit in range(8):
            col = j if bit < 4 else j + 78
            for b in range(2):
                row = (bit % 4) + 4 * b
                if row < ROWS and ram[base + b] >> bit & 1:
                    cols[col] |= 1 << row
    return cols


def encode(cols, ann0=0, ann1=0):
    """Inverse of decode(): 156 column masks and the two annunciator bytes -> 160 bytes."""
    if len(cols) != COLS:
        raise ValueError("a picture has 156 columns")
    ram = bytearray(RAM_BYTES)
    for j in range(78):
        base = pair_base(j)
        for bit in range(8):
            col = j if bit < 4 else j + 78
            for b in range(2):
                row = (bit % 4) + 4 * b
                if row < ROWS and cols[col] >> row & 1:
                    ram[base + b] |= 1 << bit
    ram[ANN0], ram[ANN1] = ann0, ann1
    return bytes(ram)


def annunciators(ram):
    """Names of the lit annunciators, in the order of the glass."""
    return [n for n, off, mask in ANNUNCIATORS if ram[off] & mask]


def legend(ram):
    """The annunciators as one text, in the order of the glass. DE and G make DEG, G and RAD
    make GRAD."""
    out, angle = [], []
    for name in annunciators(ram):
        if name in ("DE", "G", "RAD"):
            angle.append(name)
            continue
        if angle and name not in ("DE", "G", "RAD"):
            out.append(_angle(angle)); angle = []
        out.append(name)
    if angle:
        out.append(_angle(angle))
    return " ".join(out)


def _angle(parts):
    return {("DE", "G"): "DEG", ("G", "RAD"): "GRAD", ("RAD",): "RAD"}.get(tuple(parts), "".join(parts))


def render_text(cols):
    """Picture -> text lines, two dot rows per line with half blocks (4 lines for 7 rows)."""
    lines = []
    for y in range(0, ROWS, 2):
        lines.append("".join(" ▀▄█"[(c >> y & 1) | (c >> (y + 1) & 1) << 1] for c in cols))
    return lines

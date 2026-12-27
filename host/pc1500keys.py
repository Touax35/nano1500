# SPDX-License-Identifier: GPL-3.0-or-later
"""PC-1500 keyboard for the KVM1500 host tools (no Tk, no serial port).

Layout, as in sail5801/src/c/pc1500_keys.h: the matrix has 8 columns (LH5810
PA0..PA7, the strobes) and 8 rows (CPU IN0..IN7, the returns). A KEY_EVENT
(column, row) is one key. The extra lines of the bridge are:
  column 0, row 8   ON/BREAK, a level that the real machine feeds to LH5810 PB7
  other rows 8..10  reserved, not used
ALL RESET is not a key. It is bit 0 of the CTRL register (address 0x0008).

Host keys are translated like the Sail emulator does it (cpu_main.c):
  - keys with a fixed place (letters, arrows, F1..F11, Enter, Space, keypad
    digits) are held keys: down while the host key is down;
  - digits and punctuation follow the character that the host keyboard makes,
    and become a tap sequence (SHIFT first where the PC-1500 needs it);
  - the host Shift key is never sent as the PC-1500 SHIFT key.
All names and tables are in keymap.json.
"""
import json
import os

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_KEYMAP = os.path.join(HERE, "keymap.json")


class KeyMap:
    def __init__(self, data):
        self.matrix = {n: (c, r) for n, (c, r) in data["matrix"].items()}
        self.on_pos = tuple(data["on_break"])
        self.held = dict(data["held"])
        self.shift_held = dict(data.get("shift_held", {}))
        self.taps = {k: list(v) for k, v in data.get("taps", {}).items()}
        self.shift_taps = {k: list(v) for k, v in data.get("shift_taps", {}).items()}
        self.on_key = data.get("on_key", "F12")
        self.reset_key = data.get("reset_key", "F12")
        self.chars = {k: list(v) for k, v in data["chars"].items()}
        for names in [*self.held.values(), *self.shift_held.values(), *self.taps.values(),
                      *self.shift_taps.values(), *self.chars.values()]:
            for n in ([names] if isinstance(names, str) else names):
                if n not in self.matrix:
                    raise ValueError(f"keymap: unknown key name {n!r}")

    @classmethod
    def load(cls, path=None):
        with open(path or DEFAULT_KEYMAP) as f:
            return cls(json.load(f))

    def pos(self, name):
        return self.matrix[name]

    def tap(self, names):
        """Key events for a tap sequence: press and release of each key in turn."""
        ev = []
        for n in names:
            c, r = self.matrix[n]
            ev += [(c, r, True), (c, r, False)]
        return ev

    def type_text(self, text):
        """Key events that type the text. Characters the PC-1500 has no key for are skipped.
        A newline is ENTER. The backslash sequences are \\n only."""
        ev = []
        i = 0
        while i < len(text):
            ch = text[i]
            if ch == "\\" and text[i + 1:i + 2] == "n":
                ch, i = "\n", i + 1
            i += 1
            if ch in self.chars:
                ev += self.tap(self.chars[ch])
        return ev


class HostKeys:
    """Turns host key presses and releases into KEY_EVENT actions.

    key_down() and key_up() return a list of actions:
      ("key", column, row, pressed)   one KEY_EVENT
      ("reset",)                      ALL RESET: write 1 to CTRL
    A key is identified by its hardware keycode, so a release undoes the press
    whatever the modifiers are by then. A repeated key_down of a key that is
    already down (auto-repeat) does nothing."""

    def __init__(self, keymap):
        self.km = keymap
        self.down = {}          # keycode -> list of (column, row) to release

    def _lookup(self, table, keysym):
        if keysym in table:
            return table[keysym]
        if len(keysym) == 1 and keysym.lower() in table:
            return table[keysym.lower()]
        return None

    def key_down(self, keycode, keysym, char="", shift=False, ctrl=False):
        km = self.km
        if keycode in self.down:
            return []
        if keysym == km.reset_key and ctrl:
            return [("reset",)]
        if keysym in km.shift_taps and shift:
            self.down[keycode] = []
            return [("key", *e) for e in km.tap(km.shift_taps[keysym])]
        if keysym == km.on_key:
            self.down[keycode] = [km.on_pos]
            return [("key", *km.on_pos, True)]
        name = self._lookup(km.shift_held, keysym) if shift else None
        if name is None:
            name = self._lookup(km.held, keysym)
        if name is not None:
            pos = km.pos(name)
            self.down[keycode] = [pos]
            return [("key", *pos, True)]
        if keysym in km.taps:
            self.down[keycode] = []
            return [("key", *e) for e in km.tap(km.taps[keysym])]
        if char and char in km.chars:
            self.down[keycode] = []
            return [("key", *e) for e in km.tap(km.chars[char])]
        return []

    def key_up(self, keycode):
        return [("key", c, r, False) for c, r in self.down.pop(keycode, [])]

    def release_all(self):
        acts = []
        for kc in list(self.down):
            acts += self.key_up(kc)
        return acts

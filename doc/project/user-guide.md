# User guide

SPDX-License-Identifier: GPL-3.0-or-later
Copyright (C) 2026 Lionel Tchernatinsky (lionel@tchernatins.ky)

## Build and start

Install the programs of [PREREQUISITES.md](../../PREREQUISITES.md). Then, in the repository:

```sh
tools/synth.sh                                          # netlist
PATH=$PWD/.venv/bin:$PATH make -C board                  # place, route, bitstream (about 10 minutes)
./nano.sh                                               # load, start the daemon, open the window
```

`./nano.sh --flash` keeps the bitstream at power off.

## Use

After a cold start the display shows `NEW0?:CHECK`. Press F12 (ON), then Delete, then type `NEW0` and Enter.

| Key | PC-1500 |
|---|---|
| Letters, arrows, F1 to F11, Enter, Space | The same keys, held |
| Digits and punctuation | Typed, with SHIFT added when necessary |
| F12, Shift+F12 | ON/BREAK, OFF |
| Ctrl+F12 | ALL RESET |
| Delete, Backspace | DEL |

The README has the sections for the [serial port](../../README.md#serial-port-ce-158), the [RAM module](../../README.md#ram-module-ce-155), the [microSD card](../../README.md#microsd-card) and the [extended RAM](../../README.md#run).

## Problems

| Symptom | Cause and action |
|---|---|
| `no board serial port found` | The board is not plugged in, or its port has another name. Give `--port` |
| `No module named 'serial'` | `pyserial` is missing. `.venv/bin/pip install -r requirements.txt` |
| `the board does not answer (wrong bitstream?)` | Load again without `--no-load` |
| A key is lost | The ROM does not read the keyboard while it prints or changes the pen. Wait, then type |
| Place and route fails with a hold violation | `rm -f board/nano_pnr.json board/nano.fs`, then `make -C board SEED=2` or another number |

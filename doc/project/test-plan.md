# Test plan

SPDX-License-Identifier: GPL-3.0-or-later
Copyright (C) 2026 Lionel Tchernatinsky (lionel@tchernatins.ky)

| Id | Command | What it checks | Time |
|---|---|---|---|
| T1 | `tools/test_bridge.sh` | UART, key matrix, frames and register map, bridge with the stub, at four clocks | 1 minute |
| T2 | `.venv/bin/python host/test_host.py` | Daemon, pseudo-terminals, socket and tools against `host/fake_fpga.py` | 1 minute |
| T3 | `tools/test.sh 1500` | The board boots. The picture must show `NEW0?:CHECK` | 1 minute |
| T4 | `.venv/bin/python tools/test_ce158.py` | Two BASIC sessions with the CE-158, compared with the Sail emulator | several minutes |
| T5 | `.venv/bin/python tools/test_tape.py` | Cassette files and packets of `ce150tape.py` | seconds |
| T6 | `.venv/bin/python tools/test_paper.py` | `nano_paper` with made-up packets | seconds |
| T7 | `tools/synth.sh`, then `make -C board` | The design fits and meets 27 MHz | 15 minutes |
| T8 | `TOP=1 tools/test.sh` | `nano_top` over its UART: ID, LEDs, keys, loopbacks, sideband RAM | 1 minute |
| T9 | `tools/test_feed.sh` | The paper feed key moves the paper through the CE-150 ROM | 3 minutes |

On a board, with the daemon running: `.venv/bin/python tools/hw_ce158.py` repeats the sessions of T4 through the real link.

## Not covered

- A microSD card on the board.
- The CE-150 on a board, apart from the manual check in the test report.
- The extended RAM build on a board.
- The window programs have no automatic test of their drawing.

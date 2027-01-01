# Prerequisites

SPDX-License-Identifier: GPL-3.0-or-later
Copyright (C) 2026 Lionel Tchernatinsky (lionel@tchernatins.ky)

Tested on macOS 27.2 (Apple silicon).

| Program | Tested version | Use |
|---|---|---|
| GHDL | 6.0.0 | Synthesis and simulation |
| Yosys | 0.71 | `synth_gowin` |
| yowasp-nextpnr-himbaechel-gowin | 0.11.1 | Place and route (`.venv`) |
| Apycula (`gowin_pack`) | 0.32 | Bitstream (`.venv`) |
| openFPGALoader | 1.2.0 | Load the board |
| Python | 3.15 | Host tools |
| pyserial | 3.5 | Serial port of the daemon (`.venv`) |
| SDL3 | 3.4.20 | `nano_view`, `nano_paper` |
| librsvg, cairo | 2.63.4, 1.18.6 | `nano_paper` |
| Tk | with Python | Only for `host/kvm1500_view.py` without `--text` |

Make the Python environment once:

```sh
python3 -m venv .venv && .venv/bin/pip install -r requirements.txt
```

These repositories must be next to `nano1500`: `cpu5801` (CPU sources), `pc1500` (board and modules), `lhconf` (ROM images, for `tools/text.py`). `tools/test_ce158.py` compares with results of `sail5801` that are written in the script.

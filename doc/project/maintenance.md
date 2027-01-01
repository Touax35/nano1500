# Maintenance

SPDX-License-Identifier: GPL-3.0-or-later
Copyright (C) 2026 Lionel Tchernatinsky (lionel@tchernatins.ky)

## After a change

| Change | Run |
|---|---|
| `rtl/bridge/` | T1, T8, T7 |
| Protocol or address map | T1, T2, and update [protocol.md](../protocol.md) and `host/kvm1500proto.py` together |
| `rtl/` board side, or `PC1500_core`, `SC882G` in `pc1500` | T3, T4, T8, T7 |
| `rtl/nano_dbg.vhd` | `tools/test.sh 1600`, then `tools/trace.py chk` on a board must report no difference. The `IWS=1` build does not have this block: use `DBG=1` |
| `host/` | T2, T5, T6 |

The test ids are in [test-plan.md](test-plan.md). Before a release, run all of them and write [test-report.md](test-report.md).

## Other repositories that use nano1500

| Repository | What it uses |
|---|---|
| `ver5801` | `tools/synth.sh`, `board/nano.cst`, `host/kvm1500d.py`, `host/kvm1500proto.py`, `.venv` |
| `forth5801` | `host/kvm1500proto.py`, `host/pc1500keys.py`, `host/pc1500display.py` for `make nanotest` |

Keep these paths, or change the users in the same delivery.

## Third-party code and ROM images

No source file of another author is in this repository. `host/Makefile` compiles the drawing and key files of `pc1500/devices/pc1500/sdl` (see `pc1500/NOTICE.md`).

The bitstream holds the ROMs of the PC-1500, the CE-158 and the CE-150, taken from the VHDL packages of `pc1500`. The ROMs are Sharp's. The GPL does not cover them. Do not distribute a bitstream.

## History

The bridge was the repository `kvm1500` until 2026-12. Its history stays in that repository, with a Verilog version of the bridge that `nano1500` does not have.

## Known problems

| Problem | State |
|---|---|
| Place and route can fail a hold check on the pOS clock | Try another `SEED` |
| Nobody measured if 25 ms down and up are enough for the key scan of a real PC-1500 | Open. The Sail model needs 24 scans each |
| Link speeds above 115200 were not tried on the BL616 | Open |

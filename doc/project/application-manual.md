# Application manual

SPDX-License-Identifier: GPL-3.0-or-later
Copyright (C) 2026 Lionel Tchernatinsky (lionel@tchernatins.ky)

## Script the board

Start `host/kvm1500d.py`. Then use `host/kvm1500ctl.py`, or the control socket from Python with `host/kvm1500proto.py`. The socket messages are in [protocol.md](../protocol.md).

```sh
python3 host/kvm1500ctl.py read 0x0000 4       # 4b 56 15 02
python3 host/kvm1500ctl.py type 'PRINT 1\n'
```

The serial port of the CE-158 is `<dir>/console`. `ver5801` and `forth5801` (`make nanotest`) use these interfaces to run tests on the board.

## Add registers or memory

Host addresses 8000H-FFFFH go to the sideband bus (`sb_*`) of `kvm_bridge`. `nano_top` decodes it: scratch RAM at 8000H, debug block from 8100H. Decode `sb_addr` for your own registers. `sb_rdata` is due one clock after `sb_re`. Drive `sb_ok_w` and `sb_ok_r` for stream operations.

## Put another computer behind the bridge

Use `rtl/bridge/` and replace `pc1500_emu`. `sim/bridge/emu_stub.vhd` is the smallest example of the ports:

- `keys(col*11 + row)`, 1 = pressed. `kvm_keymatrix` turns them into an IN port.
- `disp_addr` and `disp_data`: a 160-byte display, one clock of latency.
- Console and aux: byte streams with valid and ready. `emu_reset` is a pulse, `c1_baud` the console speed.

The host tools decode the display and the keys of the PC-1500. Another computer needs its own `pc1500display.py` and `pc1500keys.py`.

# Design

SPDX-License-Identifier: GPL-3.0-or-later
Copyright (C) 2026 Lionel Tchernatinsky (lionel@tchernatins.ky)

## Structure

```
nano_top
  kvm_bridge        rtl/bridge   UART, frames, register map, FIFOs, key queue
  pc1500_emu        rtl          PC1500_core and the modules on its 60-pin connector
    kvm_keymatrix   rtl/bridge   key bits to the IN port
  pc1500_xram_emu   rtl          the same board with the extended RAM (XRAM=1)
  nano_dbg          rtl          bus trace and checksum log on the sideband
```

The bridge knows the key matrix and the display RAM of the PC-1500, and nothing of the board behind it. The board side gives it: 88 key bits, a display read port with one clock of latency, two byte streams with valid and ready, and a reset. `sim/bridge/emu_stub.vhd` has the same ports, so the bridge can be tested without the PC-1500.

## Decisions

| Decision | Reason |
|---|---|
| The host is the master and the FPGA only answers | One direction at a time on the link, and a retry is safe: a repeated TAG returns the cached reply |
| One clock domain of 27 MHz, the emulated clocks are enables or derived from it | No clock domain crossing between bridge and board. The asynchronous inputs are `uart_rx` and the button, and both go through synchronizers |
| `PC1500_core` with `REG_DIN` | It puts a register on the CPU data bus. Without it the M1 cycle of `cpu5801` has a logic loop that a simulation does not show and an FPGA does |
| `REG_READ` on the board memories | A registered read maps the arrays to block RAM |
| The display is read from the RAM of the four SC882G drivers | The PC-1500 has no other copy of the picture |
| A key event queue with a minimum gap (25 ms) | The system ROM needs a key down for 24 scans |
| The bridge sends all 160 display bytes unchanged | The host decodes them, and the same layout serves the Sail emulator |

## Clocks and timing

The LH5810 of the board runs from pOS, a derived clock. This can give a hold violation that depends on the placement. `board/Makefile` sets a seed (`SEED`) that passes for the present design. After a change of the design, another seed can be necessary.

## Debug block

`rtl/nano_dbg.vhd` samples the CPU address bus, R/W and data bus at each pOS period. Its header lists the registers. The testbench records the same samples, so `tools/trace.py` can find the first difference between the board and the simulation.

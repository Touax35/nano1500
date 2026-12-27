# Requirements

SPDX-License-Identifier: GPL-3.0-or-later
Copyright (C) 2026 Lionel Tchernatinsky (lionel@tchernatins.ky)

Evidence names a test of [test-plan.md](test-plan.md). "none" means that no test covers the requirement.

| No. | Requirement | Evidence |
|---|---|---|
| R1 | The FPGA runs the PC-1500 board of `pc1500` and boots its system ROM to the `NEW0?:CHECK` prompt | T3 |
| R2 | The host reads the 160-byte display RAM and writes key events over one UART link at 115200 baud | T1, T2 |
| R3 | A frame with a wrong CRC is dropped and counted, and a resent request runs only once | T1 |
| R4 | If no request arrives for 500 ms, all keys are released | T1 |
| R5 | The bridge works with any clock from 16 times the baud rate to 1 GHz | T1 (1.35, 1.8432, 27 and 270 MHz) |
| R6 | The CE-158 serial port reaches the host as a pseudo-terminal, with the bytes of the Sail emulator | T4, hardware (see test-report.md) |
| R7 | The CE-150 plotter and cassette packets reach the host on the aux channel | T5 and T6 cover the host tools. None for the link in the board |
| R8 | The CE-155 gives 8 KB of RAM at 3800H-3FFFH and 4800H-5FFFH | `pc1500/tools/ce155_rtl.sh` for the module. None in this repository |
| R9 | The microSD interface is in the default build | T7 checks that it fits. None for a card on the board |
| R10 | With `XRAM=1` the board has 42 KB of extended RAM and can preload it | `pc1500/tools/xram_rtl.sh` for the module |
| R11 | The default build meets the 27 MHz clock on the GW2AR-18 | T7 |

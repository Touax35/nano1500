# Changelog

SPDX-License-Identifier: GPL-3.0-or-later
Copyright (C) 2026 Lionel Tchernatinsky (lionel@tchernatins.ky)

## Unreleased

First release.

- The PC-1500 board of `pc1500` on the Tang Nano 20K, with a host window that types and shows the screen.
- CE-158 (serial port on the host), CE-155 (8 KB of RAM), CE-150 (paper and cassette on the host) and the microSD interface.
- A build with 42 KB of extended RAM and a preload.
- Debug block: bus trace and checksum log, compared with the simulation.
- The UART bridge and its host tools moved here from the repository `kvm1500`. The Verilog version of the bridge did not move.
- New testbench of the top level (`sim/tb_nano_top.vhd`) and script of the bridge testbenches (`tools/test_bridge.sh`).
- CP/M: the disks are files on a FAT32 card (`a.img` to `d.img`), found by the FPGA (`sd_image_port`). The boot ROM and the BIOS do not change. Old cards still work.

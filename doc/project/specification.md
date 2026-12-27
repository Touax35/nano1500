# Specification

SPDX-License-Identifier: GPL-3.0-or-later
Copyright (C) 2026 Lionel Tchernatinsky (lionel@tchernatins.ky)

## Board

The target is the Sipeed Tang Nano 20K (GW2AR-LV18QN88C8/I7). The pins are in `board/nano.cst`.

| Signal | Pin | Use |
|---|---|---|
| `clk` | 4 | 27 MHz |
| `btn_rst` | 88 | Button S1: reset of the bridge and of the board |
| `uart_rx`, `uart_tx` | 70, 69 | Link to the BL616 USB bridge, 115200 8N1 |
| `led` 0 to 5 | 15 to 20 | Active low: link up, key held, console in, console out, aux, heartbeat |
| `sd_clk`, `sd_mosi`, `sd_miso`, `sd_cs_n` | 83, 82, 84, 81 | microSD card in SPI mode |

The emulated CPU clock pOS is the 27 MHz clock divided by 20 (1.35 MHz).

## Options

Generics of `rtl/nano_top.vhd`. `tools/synth.sh` and `tools/test.sh` set them from variables of the environment.

| Variable | Default | Effect |
|---|---|---|
| `CE158=0` | in | Leave out the CE-158. The console is then an echo |
| `CE155=0` | in | Leave out the 8 KB RAM module |
| `CE150=0` | in | Leave out the CE-150. The aux channel is then an echo |
| `MICROSD=0` | in | Leave out the microSD interface |
| `XRAM=1` | off | 42 KB of extended RAM. It replaces all four devices above, because the addresses overlap |
| `XRAM_INIT=FILE` | empty | Preload of the extended RAM, an absolute path (format in `pc1500/devices/pc1500_xram`) |

## Host link

The protocol, the address map, the display layout and the keyboard matrix are in [protocol.md](../protocol.md).

## Host programs

| Program | Use | Main options |
|---|---|---|
| `nano.sh` | Load the bitstream, start the daemon, open the window | `./nano.sh --help` |
| `host/kvm1500d.py` | Daemon that owns the serial port. It makes `console`, `aux` and `control.sock` in `--dir` (default `/tmp/kvm1500`) | `--port`, `--dir`, `--serial-link`, `--time-scale` |
| `host/nano_view` | PC-1500 window (SDL3) | `--socket`, `--headless`, `--type`, `--bmp`, `--text`, `--seconds` |
| `host/nano_paper` | CE-150 paper window (SDL3, librsvg) | `--in`, `--x`, `--svg`, `--png`, `--headless` |
| `host/kvm1500ctl.py` | Read and write any address, type keys | `read`, `write`, `type`, `tap`, `on`, `reset` |
| `host/kvm1500_view.py` | Simple viewer (Tk, or `--text` in a terminal) | `--text` |
| `tools/ce150tape.py` | Hub of the aux stream: paper and cassette files | `--record`, `--play`, `--bin2wav`, `--wav2bin` |

## Limits

- The console carries at most 640 bytes per second each way. The fastest CE-158 line (4800 baud) needs 480.
- A pseudo-terminal has no modem lines and no break. The CE-158 sees CTS, DSR and CD on.
- The CE-150 REMOTE switch is not in the RTL.
- `board/nano.fs` holds Sharp ROM images. Do not distribute it (see [maintenance.md](maintenance.md)).

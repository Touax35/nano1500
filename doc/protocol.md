# KVM1500 UART bridge protocol, version 2

SPDX-License-Identifier: GPL-3.0-or-later
Copyright (C) 2026 Lionel Tchernatinsky (lionel@tchernatins.ky)

This page specifies the link between the host and the FPGA of `nano1500`. The RTL is in `rtl/bridge/`, the host side in `host/`.

## Overview

The host is the master and the FPGA a slave: the host writes and reads bytes in one 16-bit FPGA address space, and the FPGA only speaks to answer a request. Version 2 of the protocol, replacing the earlier fixed keys/display frames.

- The emulated computer runs inside the FPGA. Its display is the 160-byte display RAM of the PC-1500 (see "Display") that the host reads. The host writes keyboard events.
- Every 50 ms the host sends one REQUEST frame holding a list of operations and the FPGA answers with one REPLY frame. One turnaround per cycle keeps the link half-duplex.
- The console (the emulated serial port, 4000 baud at most) and the aux channel are FIFO ports in the address space. On the host each gets its own PTY.
- Addresses 0x8000..0xFFFF go to a sideband bus on the FPGA, so extra registers and memories can be added without changing the protocol.

## Physical link and bandwidth budget

At 115200 baud 8N1 the link moves 576 bytes per 50 ms cycle. A full cycle needs about 350, leaving about 225 bytes (19 ms) for USB turnaround latency.

- Physical: BL616 USB serial bridge. FPGA pins (from Sipeed’s [UART example](https://github.com/sipeed/TangNano-20K-example)): `uart_tx` = 69, `uart_rx` = 70, 27 MHz clock = 4, LVCMOS33.
- Format: 8N1, LSB first, idle high. Baud is an RTL parameter, 115200 by default. Sipeed’s [wiki](https://wiki.sipeed.com/hardware/en/tang/tang-nano-20k/nano-20k.html) gives no BL616 maximum.

| Typical cycle content | Request bytes | Reply bytes |
| --- | --- | --- |
| Frame overhead, TAG, STATUS | 7 | 8 |
| Key events, WSTREAM up to 8 events | 12 | 1 |
| Console out, WSTREAM up to 32 bytes (4800 baud = 24 B per 50 ms) | 36 | 1 |
| Console in, RSTREAM up to 32 | 4 | 33 |
| CONSOLE\_FREE, READ 1 | 4 | 1 |
| Aux out, WSTREAM 32 bytes | 36 | 1 |
| Aux in, RSTREAM up to 32 | 4 | 33 |
| Display, READ 160 bytes at 0x1000 | 4 | 160 |
| STATUS and BAD\_FRAMES, READ 2 | 4 | 2 |
| Total | 111 | 240 |

Sideband operations ride in the same request when there is room. At higher link rates the daemon’s aux chunk (`--aux-chunk`) can be raised.

## Frame format

Every frame is SYNC, TYPE, a 16-bit LEN, the payload and a CRC-16: 6 bytes of overhead, payload up to 512 bytes on the FPGA, no byte stuffing.

| Offset | Field | Size | Value |
| --- | --- | --- | --- |
| 0 | SYNC | 1 | `0x7E` |
| 1 | TYPE | 1 | `0x01` REQUEST (host to FPGA), `0x81` REPLY (FPGA to host) |
| 2 | LEN | 2 | payload length, high byte first, 1..512 |
| 4 | PAYLOAD | LEN | see Operations |
| 4+LEN | CRC | 2 | CRC-16/CCITT-FALSE over TYPE, LEN and PAYLOAD, high byte first |

CRC-16/CCITT-FALSE: polynomial 0x1021, initial value 0xFFFF, no reflection, no final XOR. Check value for ASCII 123456789 is 0x29B1.

Receiver rules:

1. Hunt for 0x7E, read TYPE and LEN, then the payload and CRC. A LEN over 512 drops the frame at once.
2. A frame with a bad CRC is dropped and counted in BAD\_FRAMES. Hunting restarts with the next byte.
3. An inter-byte gap over 2 ms inside a frame drops it.
4. The FPGA never answers a dropped frame. The host notices the missing reply and resends (see Cycle).

## Operations

A REQUEST payload is a TAG byte followed by operations, each a 4-byte header OP, ADDR (high, low), COUNT, plus COUNT data bytes for writes. The FPGA executes them in order and the REPLY carries TAG, STATUS and each operation’s result in the same order.

| OP | Name | Request after the header | Reply bytes | Use |
| --- | --- | --- | --- | --- |
| `0x00` | WRITE | COUNT data bytes | none | registers, key matrix, sideband memory |
| `0x40` | READ | nothing | COUNT bytes | display, status, sideband |
| `0x80` | WSTREAM | up to COUNT data bytes | 1 byte N = bytes accepted | key events, console and aux out |
| `0xC0` | RSTREAM | nothing (COUNT = max) | N, then N bytes | console and aux in |

- WRITE and READ step the address after each byte. With bit 5 set (OP `0x20` or `0x60`) the address stays fixed. Stream operations always use a fixed address.
- WSTREAM stops accepting at the first byte the port cannot take and still consumes the rest of its data. The host keeps the bytes after N and sends them later. RSTREAM stops when the port is empty. This is the flow control: no separate credits.
- COUNT is 1..255. A request is limited to 512 bytes and so is its reply.
- Reply STATUS bits: 0 an unmapped address was touched (reads give 0), 1 malformed request (execution stopped at the bad operation), 2 this is a cached reply to a retried TAG, 3 the reply would exceed 512 bytes (execution stopped).
- TAG 1..255: if a request arrives with the same TAG as the previous one, the FPGA does not execute it again and resends its stored reply. TAG 0 always executes and is never cached.

## Address map

All addresses are bytes. Multi-byte values are little-endian.

| Address | Name | Access | Meaning |
| --- | --- | --- | --- |
| `0x0000`-`0x0003` | ID | R | `K` `V` `0x15` `0x02` (protocol version 2) |
| `0x0004` | STATUS | R/W | b0 link up, b1 console overrun, b2 aux overrun, b3 bad frame seen. Write 1 to clear b1..b3 |
| `0x0005` | BAD\_FRAMES | R | count of dropped frames, wraps at 255 |
| `0x0008` | CTRL | W | b0 = 1 pulses the emulator reset |
| `0x000A`-`0x000B` | CONSOLE\_BAUD | R/W | 0 = default 2400, capped at 4000. These are the generics `C1_BAUD_DEF` and `C1_BAUD_MAX` of the bridge. The `nano1500` board sets both to 19200, because its CE-158 paces the line |
| `0x000C` | KEY\_GAP\_MS | R/W | minimum time between two applied key events, default 25 ms (a tap must stay down and up longer than the 24 ROM key scans that the Sail model needs) |
| `0x0010` | KEY\_EVENT | W stream | one byte per event: b7 1 = press, 0 = release. B6..4 column 0..7. B3..0 row 0..10 (rows above 10 are ignored). 32-entry queue |
| `0x0011` | KEY\_CLEAR | W | any write releases all keys and empties the queue |
| `0x0012` | KEY\_FREE | R | free entries in the key queue |
| `0x0020` | CONSOLE\_DATA | R/W stream | write: to the emulated serial port (256-byte FIFO, paced at CONSOLE\_BAUD). Read: from it (256-byte FIFO) |
| `0x0021` / `0x0022` | CONSOLE\_FREE / CONSOLE\_AVAIL | R | free bytes towards the emulator / bytes waiting from it, capped at 255 |
| `0x0028`-`0x002A` | AUX\_DATA / AUX\_FREE / AUX\_AVAIL | as console | aux channel, not paced |
| `0x0100`-`0x010F` | KEY\_MATRIX | R/W | 8 columns x 16 bits, bit r = row r, 1 = pressed. Direct writes override the queue. See "Keyboard" |
| `0x1000`-`0x109F` | DISPLAY | R | the display RAM of the PC-1500, 160 bytes, in the layout of the Sail emulator. See "Display" |
| `0x8000`-`0xFFFF` | SIDEBAND | R/W | passed to the `sb_*` bus of `kvm_bridge`. `nano_top` has a 256-byte scratch RAM at `0x8000` and the debug registers of `rtl/nano_dbg.vhd` from `0x8100`. In a build without that block (`DBG=0`, and the `IWS=1` build) they read 0 |

Key events are applied one at a time, at least KEY\_GAP\_MS apart, so a press and release sent in the same request still shows up as a tap to the emulator. If no request arrives for 500 ms, the FPGA releases all keys and empties the queue.

## Display

The display region is the display RAM of the PC-1500, as the Sail emulator keeps it (`sail5801/src/c/cpu_rts.c`, `pc1500_view.c`) and as the LCD chips of the board model hold it (`pc1500/devices/pc1500/doc/LCD.md`). The FPGA does not rearrange it. The host decodes it (`pc1500display.py`).

- 160 bytes. Offsets 0x00-0x4F are page 7600H, offsets 0x50-0x9F are page 7700H. (The ROM also writes the pages at 7400H and 7100H. The emulator keeps one copy.)
- The glass has 156 columns and 7 rows. A byte is not a column. Column `j` and column `j+78` (for `j` = 0..77) share a pair of bytes at `base`, `base+1`, with `base = 2j` for `j < 39` and `base = 2(j-39)+80` otherwise.
- In a byte, the low nibble is the left column `j` and the high nibble is the right column `j+78`. Byte `base` holds the rows 0..3 (bit 0 = row 0, the top row), byte `base+1` holds the rows 4..6 in its bits 0..2. Row 7 (bit 3) is not on the glass.
- Offsets 0x4E and 0x4F (764EH and 764FH) are the annunciators: BUSY, SHIFT, KANA, SMALL, DEF, I, II, III, DE, G, RAD, RUN, PRO and RESERVE. Offsets 0x9E and 0x9F are not used. The viewer shows the lit annunciators as a text line. The SHIFT annunciator shows what the keyboard did: SHIFT then a key is the way a shifted character is typed.
- The host reads all 160 bytes in every cycle. The daemon passes them unchanged to its clients (`D` message), and the viewer calls `pc1500display.decode()`. A picture is 156 column masks, bit r = row r.
- The testbench stand-in `sim/bridge/emu_stub.vhd` and `host/fake_fpga.py` make the same test picture in this layout: a bar that moves right, one lit column (rows 1..6) at index `col*11 + row` for each pressed key, and the SHIFT annunciator while the SHIFT key (column 0, row 4) is down.

## Timing and clocks

Nothing in the design depends on 27 MHz. Every time constant of the RTL follows `CLK_HZ`, and the host follows the link speed and the speed of the simulation.

FPGA side (`kvm_bridge`, `nano_top`):

- `CLK_HZ` can be any value from `16 x BAUD` (the UART receiver needs 16 clocks per bit) up to 1 GHz. The design checks this at elaboration and stops with a message if it does not hold.
- The reply guard (1 ms), the byte timeout in a frame (2 ms) and the key watchdog (500 ms) default to `CLK_HZ/1000`, `CLK_HZ/500` and `CLK_HZ/2`. A testbench can set them as small cycle counts. The byte timeout must be at least two byte times.
- The console pacer counts bit times against `CLK_HZ`, ten for a byte. The earlier form compared with `CLK_HZ x 10` and overflowed 32 bits above 429 MHz (31 bits, 214 MHz, in VHDL).
- The key gap and the other ms timers use `CLK_HZ/1000` clocks, at least 1. The power-on reset lasts 16 clocks plus 1 us. The LED timers follow `CLK_HZ` too.
- The console baud register has 16 bits, so the console is limited to 65535 baud at any clock.
- The testbenches run at three clocks: `tb_kvm_bridge` at 1.35 MHz, 27 MHz and 270 MHz, `tb_bridge_uart` at 1.8432 MHz (16 clocks per bit at 115200), 27 MHz and 270 MHz. The timers and the console baud are scaled with the clock, so the same checks hold. `tools/test_bridge.sh` runs them all, `QUICK=1` runs only the 27 MHz cases.

Host side (`kvm1500d.py`):

- All times are FPGA time. `--time-scale S` is the number of real seconds that one FPGA second takes: 1 for a board, 50 for a simulation that runs 50 times slower than real time. The request cycle (`--cycle-ms`, default 50) and the reply timeout are multiplied by S.
- The reply timeout is computed from the link: the time to send the request and receive the longest possible reply at `--baud`, times 1.5, plus 20 ms. It grows to 3 times the slowest round trip seen lately, and each resend waits one more timeout than the one before. `--reply-timeout-ms` sets it by hand.
- The daemon sends a new request only when the previous one is answered, and resends only after the timeout. A slow simulation is not flooded with copies of the same request.
- For a fast FPGA, raise `--baud` (the board and the BL616 decide the limit) and lower `--cycle-ms` to poll the display more often.
- `fake_fpga.py --reply-delay SECONDS` plays a slow simulation. `test_host.py` runs the daemon against it with and without `--time-scale`.

## Keyboard

The layout follows the PC-1500 of the Sail emulator (`sail5801/src/c/pc1500_keys.h`) and the board model (`pc1500/devices/pc1500`).

- The matrix has 8 columns and 8 rows, 64 keys. Column = LH5810 PA strobe 0..7. Row = CPU IN line 0..7. The key code of the Sail emulator is `(PA << 4) | IN`.
- Inside the FPGA a pressed key is 1 (bit `col*11 + row` of `keys`). At the CPU a pressed key pulls its IN line low when the LH5810 drives its column (DDA bit set). Several driven columns are ORed. The module `kvm_keymatrix` does this and is tested against the same rule as `keys_matrix_value()` in Sail.
- Column 0, row 8 is the ON/BREAK level. The real machine feeds it to LH5810 PB7, not to the matrix. `kvm_keymatrix` gives it as `on_key`. Other rows 8..10 are reserved and not used.
- ALL RESET is not a key. It is bit 0 of CTRL (`0x0008`), the `emu_reset` pulse.
- Host side (`pc1500keys.py`, `keymap.json`), as in the Sail emulator: letters, arrows, F1..F11, Enter, Space and keypad digits are held keys. Digits and punctuation follow the character that the host keyboard makes and are sent as taps, with SHIFT first where the PC-1500 needs it (for example `!` is SHIFT then F1). The host Shift key is never sent. F12 is ON/BREAK, Shift+F12 is OFF, Ctrl+F12 is ALL RESET.
- A tap is two key events (press, release), so a shifted character is four. With a 25 ms gap that is 50 ms and 100 ms per character. The FPGA queue holds 32 events. The daemon keeps the rest and sends it in the next requests.

Sideband bus signals: `sb_addr[14:0]`, `sb_wdata`, `sb_we` and `sb_re` (1-cycle strobes), `sb_rdata` (due the cycle after `sb_re`), `sb_ok_w` and `sb_ok_r` (for stream use. Tie to 1 for plain registers).

## Cycle, retries and timeouts

The host sends one request every 50 ms and resends it unchanged, with the same TAG, until its reply arrives, so every operation runs exactly once.

1. At t = 0 the host sends the REQUEST. The FPGA checks the CRC, executes the operations (a few microseconds, so the display is read as one snapshot), waits a 1 ms turnaround guard and sends the REPLY.
2. The host accepts only a REPLY whose TAG matches. Stream results tell it how many queued bytes and key events were taken. The rest stay queued for the next request.
3. No matching reply within the reply timeout (see "Timing and clocks"): the host sends the same request again. If the FPGA had already executed it, it sends its stored reply (STATUS bit 2) instead of executing twice.
4. The FPGA never transmits without a request. After 500 ms without one it releases all keys and clears STATUS b0 (link up).

## Host daemon, socket and tools

`kvm1500d` owns the serial port, builds each cycle’s request and exposes the channels under `/tmp/kvm1500/`.

| Endpoint | Kind | What goes through it |
| --- | --- | --- |
| `console` | symlink to a PTY | the emulated serial port. Its termios baud is ignored because the FPGA paces the real rate. `--serial-link PATH` makes one more symlink. The daemon keeps at most `--console-queue` bytes (default 48) in the FPGA, from CONSOLE\_FREE, so that XOFF stops the host soon |
| `aux` | symlink to a PTY | aux channel |
| `control.sock` | Unix socket | screens to clients. Key events and sideband reads/writes from clients |

Socket messages, one tag byte then fixed fields:

- Daemon to client: `D` + 160 display RAM bytes + STATUS + BAD\_FRAMES, every cycle. `w` + id + status after a write. `r` + id + status + n + n bytes after a read.
- Client to daemon: `E` + one KEY\_EVENT byte. `W` + id + address (2 bytes) + n + n bytes. `R` + id + address (2 bytes) + n.

Tools: `kvm1500_view.py` draws the screen and turns key presses and releases into KEY\_EVENTs using `keymap.json` (see Keyboard). `kvm1500ctl.py type TEXT`, `tap NAMES`, `on press|release` and `reset` drive the keyboard from a script. `kvm1500ctl.py read ADDR N` and `kvm1500ctl.py write ADDR BYTES...` reach any address, sideband included. `fake_fpga.py` plays the FPGA side for testing without a board.

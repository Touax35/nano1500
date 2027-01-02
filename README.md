# nano1500: a PC-1500 on the Tang Nano 20K, shown and typed through the KVM1500 bridge

This folder puts the VHDL PC-1500 board in the FPGA of the Tang Nano 20K. The board sits behind
the KVM1500 UART bridge ([doc/protocol.md](doc/protocol.md)). A host window sends the keys and shows the screen. The window is the
window of the Sail emulator.

```
host window (nano_view)  --unix socket-->  kvm1500d.py  --USB serial-->  Tang Nano 20K
   keys and picture                          50 ms cycle                 kvm_bridge + PC1500_core
```

## What is here

| Path | Contents |
|---|---|
| `rtl/bridge/` | The KVM1500 bridge: UART, frames, address map, FIFOs, key queue and key matrix. |
| `rtl/pc1500_emu.vhd` | The computer behind the bridge. It holds the CE-158 (`../pc1500/devices/ce158/rtl`), the CE-155 (`../pc1500/devices/ce155/rtl`), `PC1500_core` (`../pc1500`), the key matrix (`rtl/bridge/kvm_keymatrix.vhd`), the 32.768 kHz clock of the clock chip and the display read port. |
| `rtl/pc1500_xram_emu.vhd` | The same board plus `pc1500_xram` (`../pc1500/devices/pc1500_xram`) on the module connector: the VHDL equivalent of `XRAM=1` in Sail. 42 KB of RAM at 0000H-3FFFH, 4800H-6FFFH and 8000H-BFFFH. `forth5801/forthsh` needs it. It has the ports of `pc1500_emu`. |
| `rtl/nano_sys.vhd` | The bridge, the board and the debug block. |
| `rtl/nano_top.vhd` | Top level of the PC-1500 build: `nano_sys`. |
| `rtl/nano_iws_top.vhd`, `rtl/video/iws/` | Top level with the IWS Video Interface on HDMI. See [doc/iws.md](doc/iws.md). |
| `rtl/video/common/` | HDMI output for both video units: PLL, TMDS encoder, serializers. |
| `rtl/video/cpm/` | Video of the `terminal` build of the CP/M computer: terminal and text picture. See [doc/cpm.md](doc/cpm.md). |
| `sim/tb_pc1500_emu.vhd` | GHDL testbench: runs the ROM, taps keys, prints the display RAM. |
| `sim/tb_nano_top.vhd`, `sim/bridge/`, `tools/test_bridge.sh` | Testbenches of the top level and of the bridge. |
| `host/kvm1500d.py` | The daemon: serial port, 50 ms cycle, pseudo-terminals, control socket. |
| `host/kvm1500ctl.py`, `host/kvm1500_view.py` | Command-line control and a simple viewer. |
| `host/kvm1500proto.py`, `host/pc1500display.py`, `host/pc1500keys.py`, `host/keymap.json` | Protocol, display and keyboard libraries. |
| `host/fake_fpga.py`, `host/test_host.py` | A software FPGA and the end-to-end test of the host side. |
| `doc/` | [Documents](doc/project/README.md). |
| `host/nano_view.c` | The SDL3 window. It reads the control socket of `kvm1500d.py`. |
| `host/nano_paper.c` | The paper of the CE-150. It reads the aux stream `<dir>/aux`, draws the CE-150 as in the emulator of `sail5801` (same colors and layout, the print area with a margin of one character on each side, pen fixed on the pen line while the paper moves), saves SVG and PNG (key S, or `--svg` and `--png`). The paper is an SVG drawing that librsvg renders (`brew install librsvg`). Hold the mouse on FEED to feed the paper and click PRINT to move that switch. REMOTE is drawn but the RTL has no REMOTE yet. The packets are steps, not positions, and the ROM parks the carriage at X 45 as soon as the board runs, so give `--x 45`. Start it with `nano.sh --paper`, which does this. Format: `pc1500/devices/ce150/doc/CE150_link.md`. |
| `tools/test_paper.py` | Test of `nano_paper` with made-up packets |
| `tools/ce150tape.py` | Hub of the aux stream. It passes plot packets to `nano_paper`, and the FEED and PRINT bytes of `nano_paper` to the board, records the cassette to a `.wav` file (`--record`) and plays a `.wav` file back (`--play`). Start it with `nano.sh --tape-record F` or `--tape-play F`. It also converts `.wav` and byte files (`--bin2wav`, `--wav2bin`). |
| `tools/test_tape.py` | Test of `ce150tape.py`: wav round trip, packets, play feed |
| `nano.sh` | The launcher: loads the bitstream, starts `kvm1500d.py`, opens the window. |
| `tools/test.sh`, `tools/show.py` | Run the testbench and draw the pictures as text. |
| `tools/test_microsd.py` | `DSAVE`, `NEW`, `DLOAD` and `RUN` with a FAT32 card in GHDL. Then it checks the card. About 20 minutes. With `DATA=1`, a program writes and reads a data file (`OPEN`, `PRINT #-15`, `INPUT #-15`, `CLOSE`) This test also passes, in less time, with `CE150=0 CE155=0`. |
| `tools/test_ce158.py` | Two BASIC sessions with the CE-158 in GHDL, compared with the Sail emulator. |
| `tools/hw_ce158.py` | The same sessions on the board, through the serial port of the host. |
| `tools/synth.sh`, `board/Makefile` | Synthesis for the GW2AR-18, place and route, load. |
| `board/nano.cst`, `board/nano_iws.cst` | The pins. |

## How the pieces connect

- Keys. The bridge gives 88 key bits (column * 11 + row). `kvm_keymatrix` turns them into the CPU IN port from the PA lines that the LH5810 drives. Column 0, row 8 is ON/BREAK and goes to LH5810 PB7. ALL RESET is CTRL bit 0 of the bridge. It resets the board, and BFI is high during the reset, as the power-on pulse of the SDL simulation.
- Screen. The PC-1500 has no separate display memory. The picture is in the RAM of the four SC882G LCD drivers. `SC882G` has a second read-only port (`RD_B`, `RD_Q`), and `PC1500_core` has `DISP_A` and `DISP_D` over it. The bridge reads the 160 bytes in the layout of the Sail emulator (0x00-0x4F is 7600H, 0x50-0x9F is 7700H), which is the layout that `kvm1500d.py` sends to the window.
- Speed. `pc1500_emu` sets `CLK_PER_POS` so that pOS runs at 1.3 MHz from the 27 MHz clock (20 clocks, 1.35 MHz). The ROM delays and the key scans then run at about the speed of a real PC-1500.
- CE-158. The board has a CE-158 on its 60-pin connector. Its RS-232 port is the console port of the bridge. See "Serial port" below. The aux port carries the CE-150.

## Run

Test in simulation (GHDL, cpu5801 sources in `../cpu5801`). About 50 s of host time per 1.5 s of PC-1500 time:

```sh
tools/test.sh 1500            # cold start: the picture shows NEW0?:CHECK
tools/test.sh 1500 "08"       # then tap ON (col 0, row 8)
tools/test.sh 1500 "0804510645152737"   # ON, DEL, N, E, W, 0, ENTER (col and row digits)
```

With the extended RAM (the `XRAM=1` of Sail), set `XRAM=1`. The simulation then runs `pc1500_xram_emu`, and the synthesis sets the generic `XRAM` of `nano_top`:

```sh
XRAM=1 tools/test.sh 1500
XRAM=1 tools/synth.sh        # uses 21 more block RAMs than the plain board
```

To preload the RAM, make a hex file and give it as `XRAM_INIT` (an absolute path). Both scripts take it. The synthesis puts the bytes in the block RAM. For forthsh:

```sh
../pc1500/tools/xram_img.py $PWD/build/forthsh.hex 0000:../forth5801/forthsh/forthsh.img 8000:../forth5801/forthsh/forthsh.boot
XRAM=1 XRAM_INIT=$PWD/build/forthsh.hex tools/synth.sh
```

Do not type `NEW` or `NEW0` before `CALL &0`. `NEW0` measures the memory and changes a byte of the image (00C5H in forthsh), and `NEW` writes on 0000H. The preload also holds the 4000H-47FFH part of the image, which is in the user RAM of the board and not in the XRAM. `pc1500_xram_emu` turns on `S0_SHADOW` for this when a file is given.

Then the board starts with forthsh in memory. Press ON, then DEL, then type `CALL &0`. The display shows the banner and then the RUN line `0      ok>_`. `2 3 + .` and Enter then give `0      5 ok>_`, as in Sail. The default key hold of 40 ms is long enough. `LONG=FROM,MS` holds the taps from index FROM longer. forthsh does not read the keyboard while it evaluates a line, about 0.3 s for `2 3 + .`, so add idle taps (`18`) after Enter before you type more. Use an image built from the current `forth5801`: older images lose the first key (see `FORTHSH_REPORT.md`, finding 3). The file is a text file of hex bytes, one on each line, line n for address n. See `../pc1500/devices/pc1500_xram/README.md` for the format and its limits.

Load the board and open the window with one command (needs `board/nano.fs` and the `.venv`, see below):

```sh
./nano.sh                    # load the bitstream, start kvm1500d, open the window
./nano.sh --no-load          # the board already runs it
./nano.sh --flash            # write to the flash, kept at power off
```

`./nano.sh --help` lists the options. Closing the window stops the daemon that the script started. The steps by hand:

Build and load the board:

```sh
tools/synth.sh                       # netlist, build/nano_top.json (about 1 minute)
python3 -m venv .venv && .venv/bin/pip install -r requirements.txt   # once: pyserial, nextpnr, gowin_pack
PATH=$PWD/.venv/bin:$PATH make -C board load   # also needs openFPGALoader
python3 host/kvm1500d.py                 # finds the port; --port to choose (needs pyserial)
make -C host && host/nano_view       # the window; --headless --bmp FILE --type TEXT for tests
```

After a cold start the PC-1500 shows `NEW0?:CHECK`. Press F12 (ON), then Delete (DEL), then type `NEW0` and Enter.

The ROM does not read the keyboard while it prints or changes the pen, so a key typed during that time is lost. With `nano_view --type`, wait until the printer is idle before the next command. A `COLOR 2` that is typed too early is dropped and the next `LPRINT` is black.

The PC-1500 window opens at the top left of the screen and the CE-150 window opens to its right, or below it when the screen is too narrow.

The window keys are those of `pc1500/devices/pc1500/sdl/lcd_view.c`: letters, F1-F11, arrows, Enter, Space, F12 for ON/BREAK, Shift+F12 for OFF, Ctrl+F12 for ALL RESET. Ctrl and a letter is DEF, then the letter (only in `nano_view`). Delete is DEL (SHIFT, then ◀), which deletes the character under the cursor and does nothing at the end of a line. Backspace (the Mac "delete" key) is ◀, then DEL, so it erases the character before the cursor, and it repeats when you hold it. At the start of a line it deletes the first character. Each key is a tap of 60 ms down and 60 ms up, because the ROM needs a key to be down for 24 scans. A mouse click presses a key.

## Firmware bitstream with a program in the RAM

A bitstream can hold a program in the extended RAM, so that the board starts with it. The steps for the bare CamelForth kernel (`../forth5801/cam5801/camel58px.bin`) are these. They write to `build/` and leave `board/nano.fs` alone.

```sh
../pc1500/tools/xram_img.py $PWD/build/cam5801.hex 0000:../forth5801/cam5801/camel58px.bin
XRAM=1 XRAM_INIT=$PWD/build/cam5801.hex tools/synth.sh
rm -f build/nano_cam5801_pnr.json build/nano_cam5801.fs
PATH=$PWD/.venv/bin:$PATH yowasp-nextpnr-himbaechel-gowin --json build/nano_top.json --write build/nano_cam5801_pnr.json \
    --device GW2AR-LV18QN88C8/I7 --vopt family=GW2A-18C --vopt cst=board/nano.cst --freq 27 --seed 3 &&
PATH=$PWD/.venv/bin:$PATH gowin_pack -d GW2A-18C -o build/nano_cam5801.fs build/nano_cam5801_pnr.json
./nano.sh --bitstream $PWD/build/nano_cam5801.fs
```

Delete the old `build/nano_cam5801_pnr.json` before place and route, and pack only when place and route succeeds (`&&`). When place and route fails, it can still leave a `_pnr.json`, and `gowin_pack` packs a stale or failed design without an error. A failed run ends with `ERROR:` in its output. Seed 1 fails a hold check with this design, as for the CE-158 build (see `board/Makefile`). If seed 3 fails too, try another seed.

Do not use `--fill FF` for this kernel. It reads the length cell at 8000H and interprets that text when the cell is not 0, so the RAM there must be 00. In the window press ON, then DEL, then type `CALL &0`. Do not type `NEW` or `NEW0` before it. The system RAM of the board is 0 after power-up, so `NEW` writes its end mark (FFH) to 0000H, on the first instruction of Forth. Then `BYE` cannot return to BASIC, and you must load the bitstream again. `BYE` gives BASIC an empty program at 40C5H, so `NEW` is safe after it.

The kernel prints its banner. The first key you type clears the line.

## Serial port (CE-158)

The FPGA holds the CE-158 RTL with its 16 KB ROM. The bytes of its RS-232 port share the USB link with the keys and the screen: each 50 ms request carries up to 32 bytes each way. This is 640 bytes per second, and the fastest CE-158 line (4800 baud) needs 480.

On the host, `kvm1500d.py` makes a pseudo-terminal. `nano.sh` prints its name. The link `build/run/console` always points to it. Programs open it as a serial port:

```sh
screen build/run/console
```

On the PC-1500, use the CE-158 commands. `TERMINAL` is a terminal session: wait for the menu, then press F4 ("Ent").

```
SETDEV PO
LPRINT 123
```

- Speed and format. The FPGA follows `SETCOM`. The setting of the host program has no effect.
- Name in `/dev`. `--serial-link PATH` of `nano.sh` and `kvm1500d.py` adds a second link. A link in `/dev` needs root. The link is to `build/run/console`, so one command after each start of the computer is enough (not tested on macOS):

```sh
sudo ln -sf "$PWD/build/run/console" /dev/cu.ce158
```

- Limits. A pseudo-terminal has no modem lines and no break. The CE-158 sees CTS, DSR and CD on. A program that lists the USB serial ports does not list this port. Give it the name.
- Flow control. XON/XOFF works when the host program sets it (`IXON`). At most 48 bytes wait in the FPGA, and `--console-queue` changes this.
- ALL RESET does not reset the CE-158, as on the real machine.
- With `XRAM=1` there is no CE-158: the extended RAM is at the addresses of its ROM (8000H-9FFFH). The console is then an echo. `CE158=0 tools/synth.sh` also leaves it out.

Build a bitstream with the CE-158 in `build/`, and leave `board/nano.fs` alone. If place and route fails, use another seed:

```sh
BUILD=$PWD/build/ce158 tools/synth.sh          # run "mkdir -p build/ce158" first
PATH=$PWD/.venv/bin:$PATH yowasp-nextpnr-himbaechel-gowin --json build/ce158/nano_top.json --write build/ce158/pnr.json \
    --device GW2AR-LV18QN88C8/I7 --vopt family=GW2A-18C --vopt cst=board/nano.cst --freq 27 --seed 4
PATH=$PWD/.venv/bin:$PATH gowin_pack -d GW2A-18C -o build/ce158/nano_ce158.fs build/ce158/pnr.json
./nano.sh --bitstream $PWD/build/ce158/nano_ce158.fs
```

`make -C board` also builds the CE-158, into `board/nano.fs`.

Test in simulation:

```sh
tools/test_ce158.py          # LPRINT and TERMINAL, compared with Sail
```

Test on the board. It presses ALL RESET and types `NEW0`, so the BASIC program is lost. `nano.sh` or `kvm1500d.py` must run:

```sh
.venv/bin/python tools/hw_ce158.py
```

## RAM module (CE-155)

The FPGA holds the CE-155: 8 KB of RAM at 3800H-3FFFH and 4800H-5FFFH, in 4 block RAMs. It is in every build except with `XRAM=1`, because the addresses overlap. `CE155=0 tools/synth.sh` and `CE155=0 tools/test.sh` leave it out. Type `NEW0` after a cold start, so that the ROM measures the memory. `board/nano.fs` can be older than this change. Build a new bitstream to have the module.

## microSD card

The FPGA holds the microSD interface of `pc1500/devices/microsd1500`: a ROM at 8000H-9FFFH (ME0, PV low), and an LH5810 and 2 KB of RAM at 9000H-9FFFH (ME1). The card goes in the slot of the board (pins 81 to 85). It needs a FAT32 volume. The BASIC commands are in `pc1500/devices/microsd1500/doc/SPECIFICATION.md`. It is in every build except with `XRAM=1`. `MICROSD=0 tools/synth.sh` and `MICROSD=0 tools/test.sh` leave it out.

The hardware is the same as in the CP/M computer: `microsd1500` with `sd_image_port`. The same FAT32 card works in both. CP/M uses `a.img` to `d.img` through the state machine. The BASIC ROM sets PC4, which turns the state machine off, and keeps each program as a normal file in the root folder, next to the disk images. `tools/test_microsd.py` saves and loads a program on the whole board, and with `DATA=1` it writes and reads a data file. Close a data file with `CLOSE` before you take the card out or switch off.

It takes 9 block RAMs. With it, the default build places and routes with 72% of the LUT4 and 44 of 46 BSRAM, and meets the 27 MHz clock (seeds 1, 2 and 5). The generic `IMAGES => false` of `pc1500_emu` leaves `sd_image_port` out (62%). Nobody has tried it with a card on a board yet.

## IWS Video Interface

`IWS=1 tools/synth.sh` and `make -C board iws` build a bitstream with the IWS Video Interface and HDMI, with the original ROM of the card. It has no CE-158 and no microSD interface, because they use the same addresses. See [doc/iws.md](doc/iws.md).

## Debug block on the sideband

`rtl/nano_dbg.vhd` keeps a sample of the CPU address bus, R/W and data bus at each pOS period. The registers are on the sideband bus (host addresses 0x8100 and up, the trace at 0x9000, a checksum log at 0xA000). The header of the file lists them. The simulation makes the same samples (`TRACE:` and `CHK:` lines of `build/run.log`), so `tools/trace.py` can compare the board with it:

```sh
tools/test.sh 1600                     # the reference run (writes build/run.log)
tools/trace.py chk                     # first 1024-sample window where the board differs, or none
SKIP=392192 tools/test.sh 400          # then the detail of that window
tools/trace.py trace --window 383
```

The block can also wait for an address. The trace then starts at the first read of that address. Each sample also has the PV, PU and DISP pins of the CPU:

```sh
tools/trace.py trig --at E22C --show 40      # the timer interrupt handler
```

The block takes 6 block RAMs. It is in the default build and not in the `IWS=1` build. `DBG=0 tools/synth.sh` leaves it out, and `IWS=1 DBG=1 tools/synth.sh` puts it in. Without it, the FIFOs and the frame buffers of the bridge use that block RAM in place of LUT RAM. The bridge behaves the same in both cases, clock for clock. `tools/trace.py` says so when the bitstream has no debug block.

This found the first board problem. The board followed the simulation for 392,000 samples and then read a wrong byte from RAM. The cause was the logic loop in the cpu5801 M1 cycle (see `../pc1500/devices/pc1500/rtl/README.md`). It does not glitch in a simulation, but it does in an FPGA. The generic `REG_DIN` of `PC1500_core` puts one register on the data bus to the CPU and removes the loop. `pc1500_emu` sets it.

## Status

- Checked in GHDL: the board boots behind these ports and shows `NEW0?:CHECK`. ON clears the screen to the prompt. `NEW0` types.
- Checked on a Tang Nano 20K: the board follows the simulation for all 2048 checksums (2.1 million pOS periods, 1.5 s). The window shows `NEW0?:CHECK`. ON, DEL, `NEW0`, ENTER and `1+2` type and show on the board.
- Place and route (nextpnr, `make -C board` with `.venv`) makes `board/nano.fs`: about 58% of the LUT4, 40% of the LUT RAM, 12 to 20 of 46 BSRAM, timing met at 27 MHz. It takes about 10 minutes. The board memories HM6116 and TC5514 have a registered read (generic `REG_READ`) so that they map to block RAM.
- Place and route can fail with a hold violation on a derived clock inside the board (the LH5810 runs from pOS). It depends on the placement. Run `make -C board SEED=2` (or another number). Delete `board/nano_pnr.json` and `board/nano.fs` first, because make reuses them.
- Four files of `../pc1500` changed: `components/rtl/SC882G.vhd` (read port), `components/rtl/HM6116.vhd` and `TC5514.vhd` (generic `REG_READ`), and `devices/pc1500/rtl/PC1500_core.vhd` (generics `CLK_PER_POS`, `HA_DIV`, `REG_READ` and `REG_DIN`, display port). All new ports and generics have defaults, so the other users are unchanged.
- With `XRAM=1` and forthsh preloaded, the design places and routes: 71% of the LUT4, 40 of 46 BSRAM, 38 MHz for the 27 MHz clock (seed 1). This bitstream was not run on a board.
- The aux port of the bridge carries the CE-150 packets. Without the CE-150 it is a loopback.
- Checked on a Tang Nano 20K with the CE-158 (`tools/hw_ce158.py`): `LPRINT` in the default format, at 2400 8N1 and at 300 7E1, and `TERMINAL` in both directions. The design uses 78% of the LUT4 and 26 of 46 BSRAM. Of the seeds 1 to 3 of the build before, seed 1 failed place and route.
- The clock chip drives PB5 (TP) and PB6 of the LH5810 on this board. Bitstreams made before the CE-158 was added do not have this, and ROM delays that count TP never end in them.

## CP/M

A second design makes the board a CP/M computer: LH5801, 64 KB of RAM, the disks on the microSD card, the screen on HDMI with the IWS Video Interface, and the PC-1500 keyboard or a serial keyboard. It is not a PC-1500. See [doc/cpm.md](doc/cpm.md).

## Test

```sh
tools/test_cpm.sh                         # CP/M: terminal, boot and screen
tools/test_bridge.sh                      # bridge testbenches
.venv/bin/python host/test_host.py        # host side against a software FPGA
tools/test.sh 1500                        # the board boots
TOP=1 tools/test.sh                       # the top level over its UART
```

The full list is in [doc/project/test-plan.md](doc/project/test-plan.md), the last results in [doc/project/test-report.md](doc/project/test-report.md).

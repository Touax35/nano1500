# nano: a PC-1500 on the Tang Nano 20K, shown and typed through the KVM1500 bridge

This folder puts the VHDL PC-1500 board in the FPGA of the Tang Nano 20K. The board sits behind
the KVM1500 UART bridge. A host window sends the keys and shows the screen. The window is the
window of the Sail emulator.

```
host window (nano_view)  --unix socket-->  kvm1500d.py  --USB serial-->  Tang Nano 20K
   keys and picture                          50 ms cycle                 kvm_bridge + PC1500_core
```

## What is here

| Path | Contents |
|---|---|
| `rtl/pc1500_emu.vhd` | Replaces `emu_stub` of the bridge. It holds `PC1500_core` (`../pc1500`), the key matrix (`kvm_keymatrix`), the 32.768 kHz clock of the clock chip and the display read port. |
| `rtl/nano_top.vhd` | Top level. A copy of `kvm1500_top.vhd` with `pc1500_emu` in place of `emu_stub`. |
| `sim/tb_pc1500_emu.vhd` | GHDL testbench: runs the ROM, taps keys, prints the display RAM. |
| `host/nano_view.c` | The SDL3 window. It reads the control socket of `kvm1500d.py`. |
| `tools/test.sh`, `tools/show.py` | Run the testbench and draw the pictures as text. |
| `tools/synth.sh`, `board/Makefile` | Synthesis for the GW2AR-18, place and route, load. |

## How the pieces connect

- Keys. The bridge gives 88 key bits (column * 11 + row). `kvm_keymatrix` turns them into the CPU IN port from the PA lines that the LH5810 drives. Column 0, row 8 is ON/BREAK and goes to LH5810 PB7. ALL RESET is CTRL bit 0 of the bridge. It resets the board, and BFI is high during the reset, as the power-on pulse of the SDL simulation.
- Screen. The PC-1500 has no separate display memory. The picture is in the RAM of the four SC882G LCD drivers. `SC882G` has a second read-only port (`RD_B`, `RD_Q`), and `PC1500_core` has `DISP_A` and `DISP_D` over it. The bridge reads the 160 bytes in the layout of the Sail emulator (0x00-0x4F is 7600H, 0x50-0x9F is 7700H), which is the layout that `kvm1500d.py` sends to the window.
- Speed. `pc1500_emu` sets `CLK_PER_POS` so that pOS runs at 1.3 MHz from the 27 MHz clock (20 clocks, 1.35 MHz). The ROM delays and the key scans then run at about the speed of a real PC-1500.
- Console and aux ports of the bridge are loopbacks. The CE-158 is not connected.

## Run

Test in simulation (GHDL, cpu5801 sources in `../cpu5801`). About 50 s of host time per 1.5 s of PC-1500 time:

```sh
tools/test.sh 1500            # cold start: the picture shows NEW0?:CHECK
tools/test.sh 1500 "08"       # then tap ON (col 0, row 8)
tools/test.sh 1500 "0804510645152737"   # ON, DEL, N, E, W, 0, ENTER (col and row digits)
```

Build and load the board:

```sh
tools/synth.sh                       # netlist, build/nano_top.json (about 1 minute)
python3 -m venv .venv && .venv/bin/pip install -r requirements.txt   # once: pyserial, nextpnr, gowin_pack
PATH=$PWD/.venv/bin:$PATH make -C board load   # also needs openFPGALoader
python3 ../kvm1500/host/kvm1500d.py       # finds the port; --port to choose
make -C host && host/nano_view       # the window; --headless --bmp FILE --type TEXT for tests
```

After a cold start the PC-1500 shows `NEW0?:CHECK`. Press F12 (ON), then Delete (DEL), then type `NEW0` and Enter.

The window keys are those of `pc1500/devices/pc1500/sdl/lcd_view.c`: letters, F1-F11, arrows, Enter, Space, Backspace, F12 for ON/BREAK, Shift+F12 for OFF, Ctrl+F12 for ALL RESET. Each key is a tap of 60 ms down and 60 ms up, because the ROM needs a key to be down for 24 scans. A mouse click presses a key.

## Status

- Checked: the board boots in GHDL behind these ports and shows `NEW0?:CHECK`. ON clears the screen to the prompt. `NEW0` types. `nano_view` runs against `kvm1500/host/fake_fpga.py` and draws its picture.
- Place and route (nextpnr, `make -C board` with `.venv`) works and makes `board/nano.fs`. It uses 12229 of 20736 LUT4 (58%), 260 of 648 RAM16SDP4 and 12 of 46 BSRAM. The timing check passes at 27 MHz (the slowest clock reaches about 50 MHz). It takes about 8 minutes. The board memories HM6116 and TC5514 have a registered read (generic `REG_READ`, set in `pc1500_emu`) so that they map to block RAM. The simulation uses the same setting. The cpu5801 core has logic loops (see `../pc1500/devices/pc1500/rtl/README.md`), and the timing tool does not report a problem with them.
- Not checked on a real board. The window with the real FPGA is not tried either, because there is no board here.
- Four files of `../pc1500` changed: `components/rtl/SC882G.vhd` (read port), `components/rtl/HM6116.vhd` and `TC5514.vhd` (generic `REG_READ`), and `devices/pc1500/rtl/PC1500_core.vhd` (generics `CLK_PER_POS`, `HA_DIV` and `REG_READ`, display port). All new ports and generics have defaults, so the other users are unchanged.

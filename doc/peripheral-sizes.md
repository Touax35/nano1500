# Size of the peripherals in the FPGA

This report estimates how much of the Tang Nano 20K (GW2AR-18C) each peripheral of the PC-1500 uses. It helps you to decide which devices can go in one bitstream.

State of the sources: 1 January 2027, `nano1500` 535d8ca and `pc1500` 84c4b72, with the three changes of "Space that was saved" on top.

## Result

| Peripheral | Logic (LUT4) | Flip-flops | Block RAM | What the block RAM holds |
|---|---|---|---|---|
| CE-150, printer and cassette | 1,372 (6.6%) | 452 (2.9%) | 5 (11%) | ROM 8 KB, packet buffer |
| CE-158, serial | 697 (3.4%) | 288 (1.9%) | 8 (17%) | ROM 16 KB |
| IWS Video Interface with HDMI | 654 (3.2%) | 434 (2.8%) | 13 (28%) | ROM 8 KB, font 8 KB, RAM 10 KB |
| microSD interface | 323 (1.6%) | 138 (0.9%) | 9 (20%) | ROM 16 KB, RAM 2 KB |
| Extended RAM (`XRAM=1`) | 174 (0.8%) | 3 | 21 (46%) | RAM 42 KB |
| CE-155, RAM | 154 (0.7%) | 0 | 4 (9%) | RAM 8 KB |
| The FPGA has | 20,736 | 15,552 | 46 | 2 KB each |

- Block RAM is the first limit, not logic. The numbers for block RAM and flip-flops are reliable.
- The LUT numbers are estimates. In a full build the logic is about 2% to 8% smaller than the sum of the parts. Small changes in the sources can also move a full build by several hundred LUTs, because Yosys maps the logic differently.

## Parts of the larger peripherals

| Peripheral | Part | LUT4 | Flip-flops | Block RAM |
|---|---|---|---|---|
| CE-150 | `CE150`: ROM, LH5811, plotter model | 630 | 168 | 4 |
| | of which `CE150_plotter` | 244 | 71 | 0 |
| | `CE150_cmt`: cassette | 375 | 145 | 0 |
| | `CE150_link`: packets to the host | 367 | 139 | 1 |
| CE-158 | `CE158`: ROM, LH5811, UART, baud rate | 583 | 241 | 8 |
| | `RS232_STREAM`: bytes to the console port | 114 | 47 | 0 |
| IWS | `iws_video`: the card | 387 | 334 | 13 |
| | of which `MC6845` | 370 | 325 | 0 |
| | `iws_hdmi`: pixels and HDMI output | 267 | 100 | 0 |

The IWS Video Interface also uses a PLL, a clock divider, four serializers and the HDMI pins.

## The computer without peripherals

| Part | LUT4 | Flip-flops | Block RAM |
|---|---|---|---|
| `PC1500_core`: CPU, LH5810, ROM, RAM, display RAM | 4,097 | 480 | 11 |
| `kvm_bridge` with its buffers in block RAM (`DBG=0`) | 2,871 | 966 | 6 |
| `kvm_bridge` with its buffers in LUT RAM (`DBG=1`) | 5,403 | 796 | 0 |
| `nano_dbg`: debug registers and bus trace (`DBG=1` only) | 825 | 284 | 6 |
| `kvm_keymatrix`: keyboard | 56 | 0 | 0 |
| Scratch RAM in `nano_sys` | not measured | not measured | 1 |
| Sum with `DBG=0` | 7,024 (34%) | 1,446 (9%) | 18 (39%) |
| Sum with `DBG=1` | 10,381 (50%) | 1,560 (10%) | 18 (39%) |

The block RAM is the same with and without the debug unit, because the buffers of the bridge take the six blocks that `nano_dbg` frees.

## Inside the computer

The tables of this section show the state before the three changes. The CPU, the clock chip and the LH5810 are the same today. The `SC882G` chips and the buffers of the bridge are now smaller.

These tables split the parts above. Here each module was synthesized with its borders kept (`synth_gowin -noflatten`). Yosys then cannot share logic between modules, so the sums are higher than in the table above. The flip-flops and the block RAM are reliable. Use the LUT numbers to compare the modules.

### `PC1500_core`

| Module | LUT4 | Flip-flops | Block RAM | Remark |
|---|---|---|---|---|
| `SC882G`, four LCD chips | 3,872 (968 each) | 1,296 (324 each) | 0 | The display RAM is in flip-flops |
| `LH5801`, CPU | 2,213 | 208 | 0 | See below |
| `uPD4990AC_core`, clock chip | 1,036 | 159 | 0 | Half of the cells are carry chains |
| `LH5810_core`, I/O port | 525 | 148 | 0 | |
| Board logic: data bus multiplexer, decoders, wait states | 255 | 14 | 0 | |
| `SC613128F`, ROM 16 KB | 1 | 0 | 8 | |
| `HM6116` and two `TC5514`, RAM 3 KB | 6 | 0 | 3 | Each `TC5514` uses a quarter of its block |
| Sum with the borders kept | 7,908 | 1,825 | 11 | 6,362 LUT4 and 1,760 flip-flops without borders |

Without the borders, the four LCD chips share their address decoders, and the build has 1,546 LUT4 less in total. So the LCD chips take between about 2,500 and 3,900 LUT4 in a real build. In both cases they are larger than the CPU, or near its size.

| Part of the CPU | LUT4 | Flip-flops |
|---|---|---|
| `lh5801_MCode`, microcode | 1,027 | 0 |
| `lh5801`, sequencer and address logic | 656 | 108 |
| `lh5801_Reg`, registers | 272 | 64 |
| `lh5801_ALU` | 184 | 0 |
| `LH5801_core`, pins, bus timing, timer, LCD phases | 74 | 36 |

### `kvm_bridge`

| Module | LUT4 | of which LUT RAM | Flip-flops | Remark |
|---|---|---|---|---|
| Commands, registers, reply buffer of 512 bytes | 2,160 | 512 | 414 | The code of `kvm_bridge.vhd` itself |
| Four `sync_fifo` of 256 bytes | 2,064 (516 each) | 1,024 | 100 | Console and aux channel, in and out |
| `frame_rx`, with a buffer of 512 bytes | 1,000 | 512 | 100 | |
| `frame_tx` | 488 | 0 | 86 | |
| `uart_rx` and `uart_tx` | 191 | 0 | 94 | |
| `sync_fifo` of 32 key events | 95 | 32 | 16 | |
| Sum with the borders kept | 5,998 | 2,080 | 810 | 5,566 LUT4 and 796 flip-flops without borders |

### `nano_dbg`

It is one module: 825 LUT4 and 284 flip-flops. The log of checksums takes 4 block RAMs and the bus trace takes 2.

## Space that was saved

| Change | Where | Alone, before | Alone, after |
|---|---|---|---|
| The `SC882G` has no segment outputs on this board, so its display RAM is in LUT RAM | All builds | `PC1500_core`: 6,362 LUT4, 1,760 flip-flops | 4,097 LUT4, 480 flip-flops |
| The buffers of the bridge are in block RAM | `DBG=0` | `kvm_bridge`: 5,566 LUT4, no block RAM | 2,871 LUT4, 6 block RAMs |
| `nano_dbg` is left out | `DBG=0` | 825 LUT4, 6 block RAMs | 0 |

`DBG=0` is the default of the `IWS=1` build only. The other builds keep the debug unit, and `tools/trace.py` needs it.

## Full builds

| Build | Peripherals | LUT4, sum of the parts | LUT4 before the changes | LUT4, full synthesis | Block RAM |
|---|---|---|---|---|---|
| Default | CE-155, CE-150, CE-158, microSD | 12,927 | 17,885 (86%) | 12,668 (61%) | 44 of 46 |
| Default with `DBG=0` | The same | 9,570 | not built | 8,994 (43%) | 44 of 46 |
| `IWS=1` | CE-155, CE-150, IWS | 9,204 | 17,746 (86%) | 8,451 (41%) | 40 of 46 |
| `XRAM=1` | Extended RAM | 10,555 | 13,784 (66%) | 10,371 (50%) | 39 of 46 |

The sum of the block RAM of the parts is the same as in each full build. After placement, the `IWS=1` build uses 8,811 LUT4 (42%), because nextpnr adds some for the carry chains. It was 18,116 (87%) before the changes.

These numbers are without `sd_image_port` in the microSD interface. With it, the default build uses 15,124 LUT4 after placement (72%) and the same 44 block RAMs.

## What can go together

- All the peripherals except the extended RAM need 57 block RAMs with the computer. The FPGA has 46, so they do not fit in one bitstream.
- The IWS Video Interface cannot be with the CE-158 or the microSD interface, because they use the same addresses. The `IWS=1` build with the CE-158 would also need 48 block RAMs.
- To make room in a build, `CE150=0` frees the most logic: about 1,400 LUT4 and 5 block RAMs. `CE155=0` frees 4 block RAMs and little logic.
- `DBG=0` leaves out `nano_dbg`. It frees about 3,700 LUT4 in the default build, but no block RAM, because the buffers of the bridge take its blocks.
- The block RAM for the ROMs cannot shrink, because the ROM images are fixed.

## How the sizes were measured

Each unit was synthesized alone with GHDL and Yosys (`synth_gowin -noiopads`), with the generics that the board uses. This is an estimate: nextpnr did not place the units one by one.

- LUT4 is the sum of the LUT cells, the carry cells (`ALU`) and eight for each `RAM16SDP4`. This is how nextpnr fills the LUT sites.
- Flip-flops do not include the registers that nextpnr needs for the LUT RAMs.
- The sizes of `MC6845` and `CE150_plotter` are already in the units that contain them. Do not add them again.
- The small multiplexer of the module data bus in `pc1500_emu` is not in any part.

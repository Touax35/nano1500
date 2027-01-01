# IWS build: the HDMI picture drops out

State on 1 January 2027. The cause is not known. The smaller build of 1 January 2027 shows no dropout in the standard test, with three different layouts. The fault repeats in one minute with the earlier build.

This report is for the person who continues the investigation. It gives the symptom, the tests done, the items that are not the cause or are unlikely, the items that are still open, and the next tests. The aim is to find the cause, not to work around it.

## Summary

- The monitor loses the sync while letters are typed. The user saw no dropout while the board was idle or while only `SHIFT` was pressed.
- The length of the line is not the condition. Dropouts also come before character 27.
- With the same scripted typing, the 37.125 MHz build has 8 to 10 dropouts in a minute. A diagnostic build from almost the same sources has none, with three different layouts.
- The smaller build (`nano1500` 2851609, `pc1500` 8e01405) also has none, with three different layouts. Its pixel clock is 37.8 MHz, so this clock alone does not cause the dropouts.
- Two differences between the earlier build and the diagnostic build can explain the result: the diagnostic build has less logic, and its registers are farther from the HDMI serializers. The smaller build has both differences too, so the tests so far do not separate the two.

## The symptom

The IWS build of the PC-1500 board (`nano_iws_top`) on a Tang Nano 20K shows the picture of the IWS card on HDMI. While the user types, the monitor goes black for a short time, then the picture comes back. The user is sure that the monitor loses the sync, and that this is linked to the typing of long strings of characters.

An earlier observation said that the dropouts come only when a line is longer than the 26 characters of the PC-1500 display. The scripted test does not agree. In a run with lines of 20 and 60 characters, 5 of 8 dropouts came with 26 characters or fewer in the line. So the scroll of the LCD is not necessary.

Another early observation was a dropout about every 45 seconds with no relation to the typing, after an HDMI cable change. The later tests did not repeat it.

Not yet recorded:

- How long one dropout lasts.
- If the monitor shows a message of its own, such as "no signal", during a dropout.

## Test equipment

| Item | Value |
|---|---|
| Board | Tang Nano 20K, GW2AR-18C |
| Monitor | Samsung, 3840 x 2160, model not recorded |
| Host | Mac, USB to the BL616 of the board |
| Video | 1280 x 720 at 30 Hz, DVI signal on the HDMI connector, no sound |
| Text | 80 or 40 columns, 25 rows, 1280 x 550 pixels in the middle |

## Builds that were tried

"Earlier build" in this report is the 30 Hz build `build/iws_fix/nano_iws_prev.fs`. In this report, "committed sources" means the sources of 31 December 2026, `nano1500` 9070261. A new build of the committed sources with seed 5 gives the same file, byte for byte. So the netlist and the layout in `build/iws_head/` are those of the earlier build.

| Build | Pixel clock | PLL | Result |
|---|---|---|---|
| 60 Hz | 74.25 MHz | 27 MHz x 55 / 4, compare rate 6.75 MHz | The monitor lost the picture again and again. One time it showed "Not Optimum Mode". A loose HDMI plug also disturbed the first tests |
| Earlier build, 30 Hz (committed) | 37.125 MHz | 27 MHz x 55 / 8, compare rate 3.375 MHz | Much better than 60 Hz. Dropouts remain, 8 to 10 in a minute of typing |
| Third build, 30 Hz, new PLL setting and fault LED | 37.8 MHz, 1680 pixels a line | 27 MHz x 7, compare rate 27 MHz | The user saw many more dropouts |
| Diagnostic build, 30 Hz | 37.125 MHz | Same as the earlier build | No dropout in the typing test, with seeds 2, 5 and 6 |
| Smaller build, 30 Hz, of 1 January 2027 | 37.8 MHz, 1680 pixels a line | Same as the third build | No dropout in the typing test, with seeds 4, 5 and 6 |
| CP/M build with the IWS card, 30 Hz, of 1 January 2027 | 37.8 MHz, 1680 pixels a line | Same as the third build | No dropout in the typing test and with scrolling text, with seed 1 |

The third build keeps the line rate (22.5 kHz) and the frame rate (30 Hz). Its pixel clock is 1.8% above 37.125 MHz. HDMI usually allows 0.5%. This was a possible reason why it was worse, but the smaller build has the same clock and no dropouts. The comparison was short and rests on the observation of the user only.

The builds that were loaded pass place and route with no hold error. Seed 4 of the diagnostic build fails with a hold error and was not loaded.

### The diagnostic build

The diagnostic build is in `build/iws_diag/`. It uses the committed sources with these changes:

- Button S2 changes between the picture of the card and a fixed picture. LED 4 shows that the fixed picture is on.
- `sync_check.vhd` measures the line and the frame of the sync signals. LED 5 comes on and stays on if a length is wrong. S1 or S2 clears it. In simulation it accepts a correct signal for 80 ms and finds a stopped clock.
- LEDs 4 and 5 have these new functions, so LED 5 does not blink as heartbeat.

The fixed picture was not tested on the monitor, because this build has no dropouts to compare with.

## Results of the scripted typing

`tools/hdmi_typing.py` types letters at a fixed rate of 4 keys a second through the daemon. It clears each line with `CL` and never enters it. The user looked at the monitor and reported each dropout. The counts are therefore those of the user.

| Test | Build | Dropouts |
|---|---|---|
| Lines of 20 and 60 letters, then no keys, 15 s each | Earlier | 4: one in the short lines and about 3 in the long line |
| Lines of 20 and 60 letters, four blocks of 15 s | Earlier | 8 |
| Lines of 40 letters, 20 s | Earlier | 2 |
| `SHIFT` only, 20 s | Earlier | 0 |
| Long line on the screen, no keys, 20 s | Earlier | 0 |
| Empty line, no keys, 20 s | Earlier | 0 |
| Standard test, 1 minute | Diagnostic, seed 5 | 0 |
| Standard test, 1 minute | Earlier | 8 |
| Standard test, after a full power-off | Diagnostic, seed 5 | 0, LED 5 off |
| Standard test | Diagnostic, seed 2 | 0, LED 5 off |
| Standard test | Diagnostic, seed 6 | 0, LED 5 off |
| Standard test, after a second full power-off | Earlier | 10 |
| Standard test, 1 January 2027 | Smaller, seed 5 | 0 |
| Standard test, 1 January 2027 | Smaller, seed 4 | 0 |
| Standard test, 1 January 2027 | Smaller, seed 6 | 0 |
| Scrolling text (`DUMP` of three programs, 905 lines), 78 s, 1 January 2027 | CP/M, seed 1 | 0 |
| Standard test, 1 January 2027 | CP/M, seed 1 | 0 |

The standard test types 240 letters in lines of 40, in about one minute. The tests with the earlier and the diagnostic build were done in turn, so a slow change of the board, the cable or the monitor does not explain the result. Every letter reached the PC-1500 in all tests.

The CP/M build is another computer with the same card and the same HDMI output (`cpm.md`). Its color registers are 7 tiles or more from the serializers. It agrees with the two main suspects below, but it does not separate them.

The smaller build was tested on another day, one minute for each seed, and the earlier build was not tested again in that session. A rare dropout can still be missed in one minute.

## Differences between the builds

| Item | Earlier | Third | Diagnostic | Smaller |
|---|---|---|---|---|
| Dropouts while typing | Yes | Yes | No | No |
| LUT | 12330 | 12556 | 9917 | 6025 |
| MUX2 | 5247 | 5174 | 2336 | 1718 |
| ALU | 2144 | 2144 | 2243 | 2058 |
| Flip-flops | 3797 | 3799 | 3850 | 2405 |
| Smallest distance from a register to its serializer, for the three color channels | 1, 1, 1 tiles | 1, 1, 2 tiles | 5, 4, 5 (seed 5), 5, 3, 3 (seed 2), 4, 3, 4 (seed 6) | 9, 5, 4 (seed 5), 3, 3, 5 (seed 4), 7, 4, 4 (seed 6) |

The PLL, the clock divider and the serializers are at the same places in the first three, so their position does not explain the difference. The smaller build has the display RAM of the LCD in LUT RAM, the bridge buffers in block RAM and no `nano_dbg` (see `peripheral-sizes.md`). In the diagnostic build, the lower number of LUTs comes mostly from the way Yosys mapped the CPU and I/O logic. It does not come from a missing function.

## Items that are not the cause, or unlikely

"Strength" says how much you can trust the item.

| Item | Evidence | Strength |
|---|---|---|
| The computer changes the sync timing | In `rtl/video/iws/iws_display.vhd` (now in `pc1500/components/rtl/MC6845.vhd`) the line and pixel counters run alone. Only the reset of the video side clears them. The card registers change only the text area inside the frame | Strong (source review) |
| A reset of the computer resets the video | Only the S1 button and the video PLL reset the HDMI side | Strong (source review) |
| The CPU and the display compete for memory | Video, color, graphics and user character RAM are true dual-port block RAMs in the netlist. The display port is read only, its clock enable is always on, and the card gives no wait signal to the CPU | Strong (netlist check) |
| A write to memory while the display reads it | It can spoil the byte that is read, so a few pixels for one frame. It cannot change the sync signals | Strong |
| Clock routing inside the FPGA | The serial clock and the pixel clock use global networks only. The PLL input comes from a global branch, but nextpnr does not report the whole 27 MHz net as global only | Medium |
| Logic timing inside one clock | No error from nextpnr. The pixel clock logic reaches more than 100 MHz. nextpnr checks every clock against 27 MHz and does not check the paths into the serializers, which are open item 2 | Medium |
| The PLL loses its lock | In the third build LED 5 comes on and stays on if the video side goes into reset after its start. It stayed off while dropouts occurred | Medium. One build only. It does not show clock jitter |
| The HDMI cable | A second cable gave dropouts too | Medium |
| The USB port of the Mac | Dropouts on two ports | Medium |
| A busy CPU alone | `10 GOTO 10` ran for about 6 minutes with no dropout | Medium |
| The scroll of the LCD | 5 of 8 dropouts came with 26 characters or fewer in the line | Medium. It depends on the reaction time of the user, but the count stays the same for a delay of 0 to 3 seconds |
| Lost keys or errors of the host link | All letters arrived and the daemon reported no error in the typing tests | Strong |
| Screen writes and scrolling with no keys | A loop that prints a 36-character line ran for about 2 minutes in 40 columns with no dropout | Weak. The run was short |
| Keys with no screen change | 600 presses of `SHIFT` in 2.2 minutes with no dropout | Medium. The scripted test with `SHIFT` for 20 s agrees |
| The host link alone | The daemon reads the board about 20 times a second all the time, also when the picture is stable | Medium |
| The display logic draws wrong pictures | The demo screens agree with the program on the monitor (80 and 40 columns, colors, user characters). `tools/test_iws_display.py` passes | Strong for the picture |
| A blue tint in a photo of the monitor | The user sees color 7 as grey. The tint comes from the camera | Not a fault |

The dropouts come at irregular times. In the earlier build, one minute of scripted typing gives 8 to 10 of them, so a minute with none is a clear result. For a test with no typing, or for a build with a lower rate, a longer run is necessary.

An earlier idea was that the position of the clock divider (`INS_LOC "hdmi.tx.div5"` in `board/nano_iws.cst`) caused black screens. This was never shown. The loose plug was the known fault at that time.

## Open items

Items 1 and 2 are the main suspects. Both agree with all the results, and they can also act together. Neither is shown to be the cause.

### 1. Switching noise from the logic

Each letter starts a burst of work in the CPU, the card and the display. More logic that switches at the same time makes more noise on the supply, and this can disturb the PLL, the clocks or the HDMI outputs. The builds with dropouts have about 2400 more LUTs and about 2900 more MUX2 than the diagnostic build.

The HDMI pins of this board (33 to 40) take `TLVDS_OBUF` outputs, not real TMDS drivers, and `ELVDS` outputs cannot go on these pins. So the signal can have little margin at the monitor. Neither the noise nor the signal was measured.

### 2. Short paths into the serializers

The registers of the color encoders feed the serializers (`OSER10`). If a register is too near, its new value can arrive before the serializer has taken the old one. This is a hold violation. nextpnr does not check these paths, so it gives no error.

In the two builds with dropouts, the nearest registers are 1 tile away. In the diagnostic build, they are 3 to 5 tiles away, and in the smaller build 3 to 9. A path at its limit can work while the board is idle and fail when the activity of the CPU changes the supply a little. The distance in tiles is only a guide, because the real delay depends on the route.

### 3. The monitor

The monitor is not the only cause, because it shows the diagnostic build with no dropout. It can still be less tolerant than others. No other screen or TV was tried. 1280 x 720 at 30 Hz is an unusual mode for a computer monitor. The monitor has two HDMI inputs, and both were not compared in a controlled test.

### 4. PLL jitter

The committed build compares the clocks at 3.375 MHz, close to the 3 MHz minimum. The loop current that apycula sets for it is low. This can give jitter without a loss of lock. The diagnostic build has the same PLL setting and no dropouts, so the setting alone is not enough to cause the fault. The third build and the smaller build compare at 27 MHz. The third build has dropouts and the smaller build has none, so this setting does not decide the result either. A test with a high compare rate and an exact 37.125 MHz clock is not possible from 27 MHz with one PLL.

### 5. The card blanks its own picture

This is now unlikely. The user sees a loss of sync, and the card cannot change the sync signals. The three routines of the card ROM that were not read before (`$852C`, `$8663` and `$8721`) write only the cursor registers of the CRT controller (R10, R11, R14, R15). Only `CRTC_INIT` writes R1, R6, R12 and R13, at the start and for `CONSOLE`. A wrong write through a pointer is not excluded.

### 6. Faults of the USB link

After the third build was loaded, the serial port disappeared two times (`read failed: [Errno 6] Device not configured`) within a few minutes. The user plugged the board into another port, and it did not happen again.

Later, the serial link stopped two times just after a bitstream was loaded while the daemon was sending requests. Other loads of this type worked. A new daemon, a new load, another bitstream and a new USB connection alone did not help. The link came back when both USB and HDMI were unplugged for about 20 seconds. The HDMI cable can probably keep a part of the board powered. The cause is not known, and no relation to the video problem was shown.

## Next tests

The smaller build avoids the fault but does not show its cause. Each test below changes one suspect. The two builds do not exist yet. Use the standard test and compare with the earlier build in the same session.

1. Earlier netlist, not changed, with the registers of the encoders placed 5 tiles or more from the serializers.
2. Diagnostic build with an added switching load that S2 turns on and off. Keep the distance to the serializers at 3 tiles or more.

| Build 1 | Build 2 with the load on | Conclusion |
|---|---|---|
| No dropout | No dropout | The short paths are the probable cause |
| Dropouts | Dropouts | The switching noise is the probable cause |
| No dropout | Dropouts | Each of the two can cause the fault |
| Dropouts | No dropout | Neither explains it alone. Look at the other differences between the builds |

If build 2 has no dropout, the load can also be too small or of the wrong type. Make sure that its size is near the difference between the two netlists.

These tests can add information later:

- Place the encoder registers of the smaller build 1 tile from the serializers. Dropouts then point to the short paths.
- Run the typing test for 5 minutes on the smaller build, to find a rare dropout.
- Record the message of the monitor and the length of a dropout.
- Connect a TV or a second screen and repeat the standard test with the earlier build.
- Load `build/iws_pat/iws_pat_30hz.fs`, which shows a fixed picture at 37.125 MHz with no computer. No long run of it is recorded.

A lower pixel rate is a possible way around the fault, but it does not show the cause. 640 x 480 cannot hold the text, which is 550 lines high.

## How to reproduce

Work from `nano1500/`. If a daemon runs, stop it before you load a bitstream, because the serial link can stop (open item 6).

```sh
./nano.sh --bitstream $PWD/build/iws_fix/nano_iws_prev.fs   # load, start the daemon, open the window
```

In the window, press `ON`, then `CL`, type `NEW0` and press Enter. Do this after each load, or the program memory starts at address 0. `NEW0` clears the program in the PC-1500. Then start the standard test in a second terminal:

```sh
.venv/bin/python tools/hdmi_typing.py --blocks LL --long 40 --minutes 0.5
```

Look at the monitor and press Enter in this terminal at each dropout. Do not type in the window during the test. The log goes to `build/run/`. `--blocks` also takes `S` (short lines), `K` (`SHIFT` only), `H` (a line on the screen, no keys) and `I` (empty line, no keys).

You can also type long program lines by hand. `doc/iws_demo.bas` has such lines, for example line 110.

To test a busy CPU and screen writes with no keys, run `10 GOTO 10`, or:

```
10 WAIT 0
20 PRINT "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
30 GOTO 20
```

The `ON` key (F12 in the window) stops a program.

`./nano.sh --no-load` opens the window again and keeps the board as it is.

## State of the workspace

| Item | State |
|---|---|
| Board | Runs the CP/M build, `build/cpm_iws/nano_cpm_s1.fs` (37.8 MHz). It is in SRAM, so a power-off removes it. LED 0 shows the link to the host. This build has no fault LED |
| `build/small_iws/` | The smaller build: netlist, and bitstream and layout of seeds 4, 5 and 6 |
| `board/nano_iws.fs` | The third build (37.8 MHz, fault LED). It is not the build on the board |
| `tools/hdmi_typing.py` | The scripted typing test |
| `build/iws_diag/` | Diagnostic build: sources in `ws/`, `diag2.fs`, `diag5.fs`, `diag6.fs`, `pnr.sh SEED`. `typing_logs/` has the logs of the typing tests and `place.py`, which prints the distances to the serializers. The logs do not have the dropouts, because the user reported them in the chat |
| `build/iws_head/` | New build of the committed sources, with the netlist and the layout of the earlier build |
| `rtl/video/iws/iws_hdmi.vhd` | Has the 37.8 MHz change and the port `vid_rst` |
| `rtl/nano_iws_top.vhd` | Has the fault LED on LED 5 |

To go back to the PLL setting of the earlier build and keep the fault LED, set `IDIV_SEL => 7`, `FBDIV_SEL => 54`, `ODIV_SEL => 4` in `iws_hdmi.vhd`, remove `IWS_H_BACK => 250` in `nano_iws_top.vhd` (it was `H_BACK` in `iws_hdmi.vhd` before the CRT controller became `MC6845.vhd`), and correct the header comment.

The files under `build/` are not in git, and a clean can remove them. You can build the 37.125 MHz bitstream again. First check out `nano1500` 9070261 and `pc1500` ba74283 in a separate copy of the workspace, because the build takes the files of the working tree:

```sh
IWS=1 tools/synth.sh
PATH=$PWD/.venv/bin:$PATH make -C board iws
```

Seed 5 passed for the committed sources and gives the earlier build again. After a source change, another seed can be necessary. A run of four seeds in parallel took about half an hour.

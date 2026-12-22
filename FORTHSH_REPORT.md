# forthsh on the VHDL board with extended RAM: report

This report is for the maintainers of the PC-1500 workspace. It says what we built, what we found, and what is still open.

## Summary

We added a VHDL version of the extended RAM of the Sail emulator (`XRAM=1`). We put it on the PC-1500 board of `nano`, and we preloaded the forthsh image into it. In simulation, forthsh now starts and runs. The board shows the CamelForth banner, then the RUN line `0      ok>_`. Typing `2 3 + .` and Enter gives `0      5 ok>_`, the same as Sail.

Four problems blocked this. All are fixed or avoided.

| Problem | Cause | State |
|---|---|---|
| `CALL &0` stops at the banner | `NEW0` changes one byte of the image | Avoided: use `NEW`, or no `NEW` |
| Garbage on the display, then a reset | The preload skipped 4000H-47FFH | Fixed: `S0_SHADOW` |
| The first typed key is lost | `KEY?` did not tell the ROM that the last key was up | Fixed in `forth5801` |
| Keys held 40 ms are lost | The same | Fixed in `forth5801` |

Nothing was tested on real hardware. All results come from GHDL simulation, and from the Sail emulator for comparison. The design with forthsh preloaded was placed and routed, and it meets the timing.

## What we built

- `pc1500/devices/pc1500_xram/`: the device. It holds 42 KB of RAM in ME0, at 0000H-3FFFH, 4800H-6FFFH and 8000H-BFFFH. It plugs into the module connector of `PC1500_core`, as the CE-155 does.
- Preload: the generic `INIT_FILE` reads a text file of hex bytes when the design is elaborated. A synthesis puts the bytes into the block RAM. The format is one byte as two hex digits on each line, and line n is address n. Blank lines, comments and `0x` prefixes are not accepted and give wrong contents without an error.
- `pc1500/tools/xram_img.py`: writes the preload file from binary images. Bytes that no image covers are 00.
- `S0_SHADOW`: a generic that holds a copy of 4000H-47FFH. See finding 2.
- `nano/rtl/pc1500_xram_emu.vhd`: the board of `pc1500_emu` plus the device. It has the same ports. `nano_top` and the testbench select it with the generic `XRAM`.
- `pc1500/tools/xram_rtl.sh`: tests the device (41, 57 and 59 checks in three configurations) and runs a Gowin synthesis check. The device uses 22 block RAMs. The whole design, with `S0_SHADOW` and the forthsh preload, uses 40 of the 46 block RAMs and 71% of the LUT4 of the GW2AR-18. It reaches 38 MHz, and the clock is 27 MHz.

Debug tools added along the way:

- `nano/tools/text.py` decodes the display RAM lines of `build/run.log` into text, with the character table of the system ROM.
- `nano/tools/test.sh` takes these options: `XRAM`, `XRAM_INIT`, `WRLOG=LO-HI` (log CPU writes in a window, with the time in microseconds), `BUS=T0-T1` (log every bus cycle in a time window), and `LONG=FROM,MS` (hold some keys longer).
- `sail5801/src/c/cpu_mem.c` had a small write trace for the comparison with Sail. It is reverted.

## Findings

### 1. `NEW0` corrupts the image, `NEW` does not

`NEW0` measures the memory. On Sail it changes one byte of the forthsh image, at 00C5H (1F becomes FF). With that byte changed, `CALL &0` stops at the banner and never shows the RUN line. We checked this by dumping RAM before `CALL &0` and comparing it with `forthsh.img`.

| Typed before `CALL &0` | Image bytes changed | Result |
|---|---|---|
| nothing (ON and DEL only) | 0 | RUN line |
| `NEW` | 0 | RUN line |
| `NEW0` | 1 | banner only |

So `NEW` is not needed, and it does no harm. `NEW0` must not be used. This held for Sail. We did not repeat the byte-level check on the board.

### 2. The preload missed the user RAM at 4000H-47FFH

The forthsh image spans 0000H-638AH. The range 4000H-47FFH is the user RAM of the board, not part of the extended RAM. The first version of the preload skipped it. 1,854 of its 2,048 bytes are not zero, so the dictionary had a hole.

We found it by comparing write traces. The stack writes of the board and of Sail matched for 741 writes (1,611 in a later run). Then the board pushed 00 where Sail pushed 47. The reads before that point were in the part of the dictionary that was missing.

The fix is `S0_SHADOW`. The device keeps a copy of 4000H-47FFH, loaded from the file, and answers in parallel with the board RAM. Both get every write, so they agree after the first write of a byte. Before that, the bus is the OR of the preload byte and the 00 of the board RAM. This works only while the board RAM powers up at 00.

### 3. The first key after the RUN line was lost

The first key that we typed into forthsh did not arrive. It did not matter which key it was.

The cause is the key state of the system ROM. Bit 0 of 7B0EH means "a key is still down". Key scan II (E243H), which `KEY` calls, sets the bit when it returns a key. It is also the routine that clears the bit, after it has seen the key go up. While the bit is set, a different key is taken as a part of the old key press, and it is dropped.

forthsh does not wait in `KEY`. It polls `KEY?`, which calls key scan I (E42CH), to blink the cursor. Key scan I does not touch the bit. So the sequence was:

1. BASIC reads the ENTER of `CALL &0`. The bit is set.
2. ENTER goes up while forthsh starts. Nothing clears the bit.
3. The first key goes down. `KEY?` is true, so forthsh calls `KEY`. Key scan II drops the key.

A log of the writes to 7B0EH shows this. The bit stayed at 1 from the ENTER (1.78 s) until the first key went up (2.65 s). The next key was then read.

The fix is in `KEY?` (`forth5801/cam5801/camel58p.asm`). After 8 polls in a row without a key, it clears the bit. The count is there so that contact bounce is not taken as a release. With the fix, the board shows `2 3 + .` with no key lost, and ENTER gives 5.

Sail did not show the problem. It holds a key until the ROM has scanned it 24 times, so ENTER is probably still down at the RUN line, and key scan II sees it go up. We did not trace this in Sail.

An earlier version of this report suspected the ON flag (PB7 of the LH5810 register IF at F00BH). That was wrong. The log of F000H-F00FH shows that the ROM clears the flag 4 ms after ON goes down, and that `KEY` never has to clear it.

### 4. Key hold time in the simulation

The testbench holds each key for 40 ms. Before the fix of finding 3, forthsh lost these keys, and we used 200 ms. The cause was the same: the key went up during the redraw, and the bit stayed set. With the fix, 40 ms works for a full session.

One limit stays. forthsh does not read the keyboard while it evaluates a line. A key that goes down in that time can be lost, because key scan II has not seen ENTER go up. `2 3 + .` takes about 0.3 s. In one run a key pressed 40 ms after ENTER went up was lost.

## Mistakes in earlier notes

- Early results used `NEW0`. Those runs were broken, and the board and Sail agreed only because both were broken. The READMEs now say to use `NEW`.
- We first blamed the power-up value of the extended RAM (00 against FF). That was wrong. The real cause was the missing 4000H-47FFH preload and `NEW0`. Five Sail sessions with the free RAM at 00 and at FF gave the same screens, and the board works with 00. We removed the two options that set the start value (`--fill` of `xram_img.py` and `RAMFF` of `test.sh`).

## How to reproduce

```sh
cd nano
make -C ../forth5801/forthsh image      # builds the image with the KEY? fix
../pc1500/tools/xram_img.py $PWD/build/forthsh.hex \
    0000:../forth5801/forthsh/forthsh.img 8000:../forth5801/forthsh/forthsh.boot
# keys: ON, DEL, CALL &0, ENTER, 7 idle taps, 2 3 + . and ENTER, 7 idle taps
XRAM=1 XRAM_INIT=$PWD/build/forthsh.hex tools/test.sh 900 \
    "080451466331315704342737181818181818180057705740571037""18181818181818"
tools/text.py build/run.log
```

This run takes a few minutes of host time. `nano/README.md` and `pc1500/devices/pc1500_xram/README.md` have the details and the key pair format.

## Open points

1. Test the design on the Tang Nano 20K. The bitstream with forthsh is `nano/build/nano_forthsh.fs`. It is not committed.
2. No automatic test covers the `KEY?` fix. The fake ROM of `cam5801` has no key state, so only a run on the board shows it.

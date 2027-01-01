# CP/M-5801 on the Tang Nano 20K

This bitstream makes the Tang Nano 20K a CP/M computer: an LH5801 CPU, 64 KB of RAM, a boot ROM, a microSD card for the disks and an 80 x 24 screen on HDMI. It is not a PC-1500. It has no PC-1500 ROM, no LCD and no CE-150, CE-155 or CE-158.

```
 nano_view window  --\                      /-- kvm_keymatrix --> LH5810 PA / CPU IN --\
                      kvm1500d.py == USB == kvm_bridge                                  cpm_core
 serial terminal   --/                      \-- console bytes <-> F000H, F001H --------/
                                                                      |
                                            terminal --> text_hdmi --> HDMI
```

## Memory map

| Space | Address | Content |
|---|---|---|
| ME0 | 0000H-FFFFH | 64 KB of RAM |
| ME0 | F800H-FFFFH | Boot ROM for reads while PV = 0 |
| ME1 | 9000H-97FFH | LH5810 and SPI byte port of the card |
| ME1 | 9800H-9FFFH | 2 KB of RAM of the card interface |
| ME1 | F000H-F003H | Console registers |
| ME1 | F004H-F00FH | LH5810 of the keyboard |

PV is 0 after reset, so the CPU starts in the boot ROM. The BIOS runs `SPV` to hide the ROM. Writes always go to the RAM. A program that runs `RPV` puts the ROM over the BIOS, so it must not do that.

## Keyboards

The two keyboards work at the same time. `kvm1500d.py` must run for both.

| Keyboard | How to use it |
|---|---|
| PC-1500 | Type in the `nano_view` window. The BIOS scans the matrix as the PC-1500 does. |
| Serial | Open `build/run/console` with a terminal program, for example `screen build/run/console`. |

The LCD part of the `nano_view` window stays blank. The screen is on HDMI. The console pseudo-terminal also gets every character that the machine prints.

### PC-1500 keys

| Key | Result |
|---|---|
| SHIFT, then a key | The second character of the key. SHIFT is a prefix: press it, then release it. |
| DEF (F9), then a letter | Control character |
| DEF, then `(` `)` `-` SPACE | `[` `]` `_` ESC |
| SML (F10) | Changes between capital and small letters |
| F12 (ON) | Ctrl-C |
| CL (F7) | Ctrl-X: delete the line |
| MODE (F8) | ESC |
| Delete | DEL |
| Left, Right, Up, Down | 08H, TAB, 0BH, 0AH |

The BIOS takes a key when it sees it for the first time. It does not look for keys while a program computes, so a key that is pressed and released in that time is lost.

## Screen

The terminal understands these codes of the ADM-3A: BS (08H), TAB (09H), LF (0AH), up (0BH), right (0CH), CR (0DH), clear (1AH), home (1EH) and `ESC =` row column, each plus 20H.

`VIDEO_MODE=0` gives 800 x 480, `VIDEO_MODE=1` gives 1280 x 720 with the same text in the center.

## Disks

The card has no file system for CP/M. The disks are fixed areas, as in `cpm5801/machine/doc/io.md`. The card must be an SDHC card. All data on it is lost.

```sh
make -C ../cpm5801 nano          # build/nano/card.img: system and utilities on A:
diskutil list                    # macOS: find the card
diskutil unmountDisk /dev/diskN
sudo dd if=../cpm5801/build/nano/card.img of=/dev/rdiskN bs=1m
```

Be careful with `diskN`: `dd` overwrites the disk that you name.

To put your own images on the card, run `cpm5801/machine/tools/mknano.py`.

## Build and run

```sh
tools/synth_cpm.sh video         # the screen alone: build/cpm/video_test.fs
tools/synth_cpm.sh               # CP/M: build/cpm/nano_cpm.fs
VIDEO_MODE=1 tools/synth_cpm.sh  # for a monitor that does not take 800 x 480
./nano.sh --bitstream $PWD/build/cpm/nano_cpm.fs
```

When place and route fails, set another `SEED`. `board/nano.fs` of the PC-1500 does not change.

## Test

```sh
tools/test_cpm.sh
```

It runs the terminal testbench, then boots CP/M in GHDL from a model of the card, types commands on both keyboards, writes a file and checks the card with cpmtools.

## Limits

- `LST:` and `PUN:` output is lost. `RDR:` gives 1AH.
- A change of the card needs a reset.
- The keyboard driver has no debounce. The key bits of the bridge do not bounce. A real keyboard matrix needs one.
- `cpu5801` is not cycle accurate, so the speed of this machine is not the speed of a real LH5801.

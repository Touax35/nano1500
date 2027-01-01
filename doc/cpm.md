# CP/M-5801 on the Tang Nano 20K

This bitstream makes the Tang Nano 20K a CP/M computer: an LH5801 CPU, 64 KB of RAM, a boot ROM, a microSD card for the disks and an 80 x 25 color screen on HDMI, made by the IWS Video Interface (`pc1500/devices/iws`). It is not a PC-1500. It has no PC-1500 ROM, no LCD and no CE-150, CE-155 or CE-158.

```
 nano_view window  --\                      /-- kvm_keymatrix --> LH5810 PA / CPU IN --\
                      kvm1500d.py == USB == kvm_bridge                                  cpm_core
 serial terminal   --/                      \-- console bytes <-> F000H, F001H --------/
                                                                      |
                                       iws_video (on the bus) --> iws_hdmi --> HDMI
```

There are two builds. They take the same microSD card, because the boot ROM looks for the video card at the start.

| Build | Screen | Made by |
|---|---|---|
| Main | 80 x 25, 16 colors, 1280 x 720 at 30 Hz | The IWS Video Interface on the bus of the CPU. The BIOS writes the screen |
| `terminal` | 80 x 24, one color, 800 x 480 or 1280 x 720 at 60 Hz | A terminal in the FPGA (`rtl/video/cpm`). It shows the console bytes. The CPU has no access to the screen |

## Memory map

| Space | Address | Content |
|---|---|---|
| ME0 | 0000H-FFFFH | 64 KB of RAM |
| ME0 | F800H-FFFFH | Boot ROM for reads while PV = 0 |
| ME1 | 5000H-7FFFH | IWS card: user characters, color, graphics and video RAM, CRT controller. Main build only |
| ME1 | D400H | IWS card: mode register. Main build only |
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

`nano.sh` shows these keys in a panel under the keyboard of the window, and in the terminal. It does this when the name of the bitstream holds `cpm`, or with `--cpm`. With `--no-load`, give `--cpm`.

To type Ctrl-S, hold Ctrl and press S, as on any computer. The window then sends DEF and S. You can also press F9, release it, then press S. On a Mac, hold `fn` for the F keys, or click the key in the window. The Mac "delete" key is Backspace, and `fn` with it is Delete.

| Key | Result |
|---|---|
| SHIFT, then a key | The second character of the key. SHIFT is a prefix: press it, then release it. |
| Ctrl and a letter, or DEF (F9), then a letter | Control character |
| DEF, then `(` `)` `-` SPACE | `[` `]` `_` ESC |
| SML (F10) | Changes between capital and small letters |
| F12 (ON) | Ctrl-C |
| CL (F7) | Ctrl-X: delete the line |
| MODE (F8) | ESC |
| Backspace, or Left | Ctrl-H: erases the last character. Backspace repeats when you hold it. |
| Delete | DEL (7FH): erases the last character and shows it again, as on a printing terminal |
| Right, Up, Down | TAB, Ctrl-K, Ctrl-J |

The BIOS takes a key when it sees it for the first time. It does not look for keys while a program computes, so a key that is pressed and released in that time is lost.

## Screen

The two builds understand these codes of the ADM-3A: BS (08H), TAB (09H), LF (0AH), up (0BH), right (0CH), CR (0DH), clear (1AH), home (1EH) and `ESC =` row column, each plus 20H. A character with bit 7 set is in reverse video.

The main build has four more:

| Code | Result |
|---|---|
| 18H (^X) | Erases to the end of the line |
| 17H (^W) | Erases to the end of the screen |
| `ESC b` n | Character color |
| `ESC c` n | Background color |

For the colors, n is a character from `0` to `9` or from `@` to `O`. Its low 4 bits are the color: 1 blue, 2 green, 4 red, 8 bright. Color 0 on 0 is the default, white on black.

### IWS card

- The card is that of the PC-1500 build, without its ROM. That ROM is made for the BASIC of the PC-1500. The driver is `cpm5801/os/nano_vid.inc`. The boot ROM and the BIOS use it.
- The font of the card has PC-1500 characters in place of `'`, `[`, `\`, `]` and has no `` ` ``. This build corrects these five characters in the FPGA (generic `ASCII` of `iws_video`). The font file does not change.
- The video RAM is a ring of 2048 cells. A scroll moves the start address of the CRT controller (R12 and R13) by 80 and clears one line. The address of the first cell is in 9C24H and 9C25H of ME1, high byte first. A program that writes to the card must add it, and keep 11 bits.
- A program can use 40 columns (D400H), the user characters and the graphics RAM, but the driver does not. It expects 80 columns. It clears the graphics RAM with the screen.
- The bitstream uses 44 of the 46 block RAMs.

Other CP/M machines did the same. The Kaypro computers of 1984 have a chip of the 6845 family, a ring of 2 KB and a second RAM for the attributes, and `^W` and `^X` come from them. The driver `vdu.asm` of RomWBW scrolls with R12 and R13 in the same way. These machines also have `ESC E` (insert a line) and `ESC R` (delete a line). This driver does not.

### Terminal build

`VIDEO_MODE=0` gives 800 x 480, `VIDEO_MODE=1` gives 1280 x 720 with the same text in the center.

## Disks

The card has a normal FAT32 volume. Each disk is a file in its root folder, as large as the disk:

| Drive | File | Size in bytes | Format |
|---|---|---|---|
| A: | `a.img` | 256,256 | 8" floppy with the system on the first 3 tracks |
| B: | `b.img` | 256,256 | 8" floppy |
| C: | `c.img` | 8,388,608 | Hard disk |
| D: | `d.img` | 256,256 | 8" floppy |

The name can be in capital or small letters. `a.img` must be there. A drive whose file is not there, or has another size, gives `Bdos Err On B: Select`.

### Prepare a card

The card must be an SDHC card (4 to 32 GB) with an MBR partition table, as cards are sold. An SDXC card must be formatted with FAT32 instead of exFAT. To format a card on macOS, which erases it:

```sh
diskutil list                    # find the card
diskutil eraseDisk FAT32 CPM MBRFormat /dev/diskN
```

Be careful with `diskN`: the command erases the disk that you name.

```sh
make -C ../cpm5801 nano          # build/nano/card: a.img with the system and the utilities, blank b.img, c.img, d.img
cp ../cpm5801/build/nano/card/*.img /Volumes/CPM/
diskutil eject /Volumes/CPM
```

`make nano` makes the four files again. To update the system and the utilities, copy only `a.img`. That replaces all the files of A:. The card can have other files too, for example those of the PC-1500 build.

### Exchange files with macOS

Put the card in the computer. cpmtools reads and writes the image files on the card. Run it in a directory with the file `cpm5801/os/diskdefs`:

```sh
cd ../cpm5801/os
cpmls -f cpm5801 /Volumes/CPM/b.img
cpmcp -f cpm5801 /Volumes/CPM/b.img 0:notes.txt ~/notes.txt
cpmcp -f cpm5801 /Volumes/CPM/b.img ~/notes.txt 0:notes.txt
```

For `c.img`, use `-T raw -f cpm5801-hd`. Eject the card before you take it out. The emulator takes the same files (`--drive B=b.img`).

### How it works

The boot ROM finds the partition and the files, and has the code that reads and writes a block of a file (`cpm5801/os/fatdisk.inc`). The BIOS calls this code. It writes only inside the image files. It never changes the FAT or the folder, so CP/M cannot damage the other files. The date of an image file does not change either.

A file can be in several pieces on the card, but then C: is slower, because the code must follow the FAT. Files that you copy to a card with enough free space are normally in one piece.

## Build and run

```sh
tools/synth_cpm.sh               # main build: build/cpm/nano_cpm.fs
tools/synth_cpm.sh terminal      # terminal build: build/cpm/nano_cpm_terminal.fs
VIDEO_MODE=1 tools/synth_cpm.sh terminal  # for a monitor that does not take 800 x 480
tools/synth_cpm.sh video         # the screen of the terminal alone: build/cpm/video_test.fs
./nano.sh --bitstream $PWD/build/cpm/nano_cpm.fs
```

When place and route fails, set another `SEED`. `board/nano.fs` of the PC-1500 does not change.

## Test

```sh
tools/test_cpm.sh                   # main build
VIDEO=terminal tools/test_cpm.sh    # terminal build
```

It runs the terminal testbench, then boots CP/M in GHDL from a model of a FAT32 card, types commands on both keyboards, writes a file and checks `a.img` with cpmtools. No sector outside `a.img` may change. For the main build it also takes one frame of the picture and reads the text from the pixels (`tools/cpm_screen.py`).

`make test` in `cpm5801` has a test of the screen driver (`nanovid`). `make test-nano` copies files between the drives on several FAT32 cards in the emulator.

The disks as FAT32 files were not tried on the board yet.

On the Tang Nano 20K, the main build with seed 1 was checked on 1 January 2027, with the older disks in fixed areas of the card. It starts from the microSD card, reads A:, B: and C:, and writes, compares and deletes files on B:. The picture had no dropout in one minute of typing and 78 seconds of scrolling text. Writes to C: and D: were not tested on the board.

## Limits

- `LST:` and `PUN:` output is lost. `RDR:` gives 1AH.
- A change of the card needs a reset.
- Cards with a GUID partition table, exFAT cards and SDSC cards (2 GB or less) do not work.
- The boot ROM and `a.img` must come from the same version of `cpm5801`.
- The keyboard driver has no debounce. The key bits of the bridge do not bounce. A real keyboard matrix needs one.
- `cpu5801` is not cycle accurate, so the speed of this machine is not the speed of a real LH5801.

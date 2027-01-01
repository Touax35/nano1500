# The IWS Video Interface on the Tang Nano 20K

This bitstream gives the PC-1500 of the board the IWS Video Interface: 80 x 25 or 40 x 25 characters on HDMI. The ROM of the card is the original one, without a change. What the hardware does is in [../../pc1500/devices/iws/doc/SPECIFICATION.md](../../pc1500/devices/iws/doc/SPECIFICATION.md).

```
nano_iws_top --- nano_sys --- pc1500_emu --- iws_video (ROM, RAMs, mode register)
        |                                         |   `--- MC6845 (CRT controller)
        |                                         |  addresses, cursor and sync,
        |                                         |  second port of the memories
        `------- iws_hdmi --- iws_display <-------'
                     `------- hdmi_out ---> HDMI
```

`MC6845` (`pc1500/components/rtl/MC6845.vhd`) gives the address of each cell, the cursor and the sync of the HDMI mode. `iws_display` (`pc1500/devices/iws/rtl/iws_display.vhd`) makes the pixels, and `hdmi_out` sends them.

## Build and load

```sh
python3 -m venv .venv && .venv/bin/pip install -r requirements.txt   # once
IWS=1 tools/synth.sh                                # netlist, build/nano_iws_top.json
PATH=$PWD/.venv/bin:$PATH make -C board iws         # board/nano_iws.fs
./nano.sh --bitstream $PWD/board/nano_iws.fs        # load it, start the daemon, open the window
```

The picture is 1280 x 720 at 30 Hz, without sound. At 60 Hz the monitor of the test board lost its synchronization again and again. At 30 Hz this is much rarer, but it still happens from time to time, also with another HDMI cable. The cause is not known. The text is 1280 x 550 pixels in the middle.

## What is in the build

| Part | State |
|---|---|
| PC-1500 with LCD and keyboard through the bridge | in |
| CE-155 and CE-150 | in. `CE155=0` and `CE150=0` leave them out |
| IWS Video Interface | in |
| Debug block `nano_dbg` (`tools/trace.py`) | out, to save space. `DBG=1` puts it in |
| CE-158 and microSD interface | out. They use the addresses of the IWS card |
| `XRAM=1` | not possible with `IWS=1` |

The console port of the bridge is then an echo, because there is no CE-158.

## Use

After a cold start, the screen shows `NEW0? :CHECK`. Press F12 (ON), then Delete (DEL), then type `NEW0` and Enter. The screen then shows the `>PRO` prompt.

| Command | Effect |
|---|---|
| `CLS` | Clears the text |
| `CURSOR x,y` | Sets the cursor: x 0 to 79 (or 39), y 0 to 24 |
| `PRINT` | Prints on the screen |
| `LIST` | Lists the program. Space holds the scroll |
| `CONSOLE 80`, `CONSOLE 40` | Characters a row |
| `CONSOLE I`, `CONSOLE N` | Inverse or normal picture |
| `CONSOLE 1`, `CONSOLE 2` | Character set |
| `BACKGR b,c` | Background and character color: 0 black, 1 blue, 2 green, 3 light blue, 4 red, 5 violet, 6 yellow, 7 white |

The ROM writes each key to the video screen too, and a key that comes during that time can be lost. Type at a moderate speed. After an error such as `ERROR 1`, press F7 (CL).

The PC-1500 has its own `CURSOR`, `CLS`, `LIST` and `PRINT`. The card takes them over: the address `&79D1` then holds 64. `CURSOR x,y` works alone and in a program line. A direct line such as `CURSOR 10,5:PRINT "AB"` gives `ERROR 1`. The cause is not known. Use a program.

Type `NEW0` after each load of the bitstream. Without it, the start of the program is 0000H, and `LIST` shows empty lines `0:` without an end. ON stops it.

The manual of the card has all commands. See the specification for the source.

## Test

| Command | What it does |
|---|---|
| `../pc1500/tools/iws_rtl.sh` | Bus test of the card and synthesis checks |
| `tools/test_iws_display.py` | One picture of the display unit for 80 and 40 columns, compared pixel by pixel with a model |
| `tools/test_iws_crtc.py` | Scrolling, windows, row heights and cursor shapes through the CRT controller, compared with a model (about a minute). See `../pc1500/devices/iws/doc/CRTC.md` |
| `tools/test_iws.py` | A BASIC session on the board in GHDL, with the ROM of the card. It can take more than an hour |
| `tools/test_iws.py --type 'PRINT 123'` | Types your lines and prints each screen |

Nobody has tried this bitstream on a board with a monitor yet.

## Limits

The specification lists the limits of the hardware and of the ROM. The main ones: there is no light pen, `GVPRINT` and `COLORV` do nothing, and graphics need `POKE#`.

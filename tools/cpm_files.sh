#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# cpm_files.sh DIR: build the boot ROM package in DIR and write the VHDL file lists of the CP/M
# machine: DIR/cpu5801.files (library cpu5801) and DIR/rtl.files (library work). For synth_cpm.sh
# and test_cpm.sh. The sources of cpm_top with both screens, without the testbench.
set -eu
B=$1
HERE=$(cd "$(dirname "$0")/.." && pwd)
ROOT=$(cd "$HERE/.." && pwd)
CPU5801_DIR=${CPU5801_DIR:-$ROOT/cpu5801}
P=$ROOT/pc1500
K=$HERE/rtl/bridge
M=$ROOT/cpm5801/machine
make -s -C "$ROOT/cpm5801" build/os/boot_nano.hex >/dev/null
python3 "$M/tools/mkbootrom.py" "$ROOT/cpm5801/build/os/boot_nano.hex" "$B/bootrom_pkg.vhd" >/dev/null
for f in lh5801_Pack lh5801_ISA_pkg lh5801_Reg lh5801_ALU lh5801_MCode lh5801; do
    echo "$CPU5801_DIR/src/$f.vhd"
done > "$B/cpu5801.files"
for f in "$P/components/rtl/LH5801_core.vhd" "$P/components/rtl/LH5801.vhd" "$P/components/rtl/LH5810_pkg.vhd" \
    "$P/components/rtl/LH5810.vhd" "$B/bootrom_pkg.vhd" "$M/rtl/bootrom.vhd" \
    "$P/devices/microsd1500/rtl/sd_spi_port.vhd" "$P/devices/microsd1500/rtl/sd_image_port.vhd" \
    "$P/devices/microsd1500/rtl/microsd1500_rom_pkg.vhd" "$P/devices/microsd1500/rtl/microsd1500_rom.vhd" "$P/devices/microsd1500/rtl/microsd1500.vhd" \
    "$P/components/rtl/MC6845.vhd" "$P/devices/iws/rtl/iws_rom_pkg.vhd" "$P/devices/iws/rtl/iws_video.vhd" "$P/devices/iws/rtl/iws_display.vhd" \
    "$K/kvm_pkg.vhd" "$K/uart_rx.vhd" "$K/uart_tx.vhd" "$K/sync_fifo.vhd" "$K/frame_rx.vhd" "$K/frame_tx.vhd" \
    "$K/kvm_keymatrix.vhd" "$K/kvm_bridge.vhd" \
    "$HERE/rtl/video/common/gowin_prims.vhd" "$HERE/rtl/video/common/tmds_encoder.vhd" "$HERE/rtl/video/common/hdmi_out.vhd" \
    "$HERE/rtl/video/iws/iws_hdmi.vhd" \
    "$HERE/rtl/video/cpm/font_pkg.vhd" "$HERE/rtl/video/cpm/text_display.vhd" "$HERE/rtl/video/cpm/text_hdmi.vhd" "$HERE/rtl/video/cpm/terminal.vhd" \
    "$HERE/rtl/cpm/cpm_core.vhd" "$HERE/rtl/cpm/cpm_top.vhd"; do
    echo "$f"
done > "$B/rtl.files"

# SPDX-License-Identifier: GPL-3.0-or-later
# Place and route, bitstream and load for the Tang Nano 20K. The pins are in nano.cst.
# Install: pip install yowasp-nextpnr-himbaechel-gowin apycula     (or native nextpnr-himbaechel)
# The netlist comes from tools/synth.sh (GHDL --synth, then Yosys synth_gowin).
NEXTPNR ?= $(shell command -v nextpnr-himbaechel || echo yowasp-nextpnr-himbaechel-gowin)
DEVICE  = GW2AR-LV18QN88C8/I7
FAMILY  = GW2A-18C
CST     = nano.cst
# Seed 6: the default build with the cassette fixes passes with seeds 2 and 6, and fails a hold
# check with seed 3 (2026-12-23). When the design changes, another seed can be necessary.
SEED   ?= 6

all: nano.fs

../build/nano_top.json:
	cd .. && tools/synth.sh

nano_pnr.json: ../build/nano_top.json $(CST)
	$(NEXTPNR) -l nextpnr.log --json $< --write $@ --device $(DEVICE) \
	    --vopt family=$(FAMILY) --vopt cst=$(CST) --freq 27 --seed $(SEED)

nano.fs: nano_pnr.json
	gowin_pack -d $(FAMILY) -o $@ $<

load: nano.fs
	openFPGALoader -b tangnano20k $<

flash: nano.fs
	openFPGALoader -b tangnano20k -f $<

clean:
	rm -f nano_pnr.json nano.fs nextpnr.log
.PHONY: all load flash clean

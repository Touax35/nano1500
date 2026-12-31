# SPDX-License-Identifier: GPL-3.0-or-later
# Place and route, bitstream and load for the Tang Nano 20K. The pins are in nano.cst.
# Install: pip install yowasp-nextpnr-himbaechel-gowin apycula     (or native nextpnr-himbaechel)
# The netlist comes from tools/synth.sh (GHDL --synth, then Yosys synth_gowin).
NEXTPNR ?= $(shell command -v nextpnr-himbaechel || echo yowasp-nextpnr-himbaechel-gowin)
DEVICE  = GW2AR-LV18QN88C8/I7
FAMILY  = GW2A-18C
CST     = nano.cst
# Seed 5: with the IWS changes in the sources, seed 5 passes and seeds 1 to 4 and 6 to 8 fail a
# hold check. When the design changes, another seed can be necessary.
SEED   ?= 5
# The IWS build (make iws) has its own seed: 4, 5 and 6 pass there, 1, 3 and 7 fail a hold check.
IWS_SEED ?= 5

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

# With the IWS video interface and HDMI (make iws, make load-iws). See ../doc/iws.md.
iws: nano_iws.fs

../build/nano_iws_top.json:
	cd .. && IWS=1 tools/synth.sh

nano_iws_pnr.json: ../build/nano_iws_top.json nano_iws.cst
	$(NEXTPNR) -l nextpnr_iws.log --json $< --write $@ --device $(DEVICE) \
	    --vopt family=$(FAMILY) --vopt cst=nano_iws.cst --freq 27 --seed $(IWS_SEED)

nano_iws.fs: nano_iws_pnr.json
	gowin_pack -d $(FAMILY) -o $@ $<

load-iws: nano_iws.fs
	openFPGALoader -b tangnano20k $<

clean:
	rm -f nano_pnr.json nano.fs nextpnr.log nano_iws_pnr.json nano_iws.fs nextpnr_iws.log
.PHONY: all load flash iws load-iws clean

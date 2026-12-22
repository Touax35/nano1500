# Place and route, bitstream and load for the Tang Nano 20K. The pins are in nano.cst.
# Install: pip install yowasp-nextpnr-himbaechel-gowin apycula     (or native nextpnr-himbaechel)
# The netlist comes from tools/synth.sh (GHDL --synth, then Yosys synth_gowin).
NEXTPNR ?= $(shell command -v nextpnr-himbaechel || echo yowasp-nextpnr-himbaechel-gowin)
DEVICE  = GW2AR-LV18QN88C8/I7
FAMILY  = GW2A-18C
CST     = nano.cst
# Seed 3: the CE-158 build fails a hold check with seeds 1, 4, 5 and 7 (2026-12-22).
SEED   ?= 3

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

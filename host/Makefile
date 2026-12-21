# nano_view: the PC-1500 window on the KVM1500 bridge. Needs SDL3 (pkg-config sdl3).
# The drawing and the key state are the files of pc1500/devices/pc1500/sdl (copied from Sail).
S   = ../../pc1500/devices/pc1500/sdl
CC ?= cc
CFLAGS ?= -O2
SDL_CFLAGS = $(shell pkg-config --cflags sdl3)
SDL_LIBS   = $(shell pkg-config --libs sdl3)

nano_view: nano_view.c $(S)/pc1500_view.c $(S)/pc1500_keys.c $(S)/pc1500_font.c
	$(CC) $(CFLAGS) -I$(S) $(SDL_CFLAGS) nano_view.c $(S)/pc1500_view.c $(S)/pc1500_keys.c \
	    $(S)/pc1500_font.c -o $@ $(SDL_LIBS)

clean:
	rm -f nano_view
.PHONY: clean

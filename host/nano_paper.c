/*
SPDX-License-Identifier: GPL-3.0-or-later

nano_paper: the paper of the CE-150 printer in the FPGA of the nano board.

It reads the aux stream of kvm1500d.py (the file <dir>/aux, a pseudo-terminal), decodes the plotter
packets of CE150_link (pc1500/devices/ce150/doc/CE150_link.md), and draws what the pen does. One unit is
one motor step. X goes right. Y is the count of motor B with the sign changed: the paper feed makes the count go down, and the window draws down the paper. The window shows the end of the paper and
follows the pen. The pen has four colors: black, blue, green, red.

Usage: nano_paper [--in PATH] [--ghdl-log FILE] [--width W] [--scale S] [--svg FILE] [--png FILE]
                  [--headless] [--seconds N] [--send HEX]
  --in         the aux stream: a PTY, a file or - for the standard input (default build/run/aux)
  --ghdl-log   read the "AUX: us hh" lines of tools/test.sh instead (a log of a GHDL run)
  --width      paper width in steps (default 1024). A step beyond it is not drawn.
  --scale      pixels for each step in the window (default 1)
  --svg, --png write the paper to FILE at exit, and on the S key
  --headless   no window. It reads until the end of the input, or N seconds
  --send       with a PTY: send these bytes (hex) to the board first, for example A1 for the feed key
Keys: S saves paper.svg and paper.png, C clears the paper, Q quits, up and down or the wheel scroll.
*/

#include <errno.h>
#include <fcntl.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>
#include <SDL3/SDL.h>

typedef struct { int x0, y0, x1, y1; uint8_t color; } seg_t;

static const uint32_t COLORS[4] = { 0xFF000000u, 0xFF1030D0u, 0xFF109030u, 0xFFD02020u };
static const char *CNAME[4] = { "#000000", "#1030d0", "#109030", "#d02020" };

static seg_t *segs;
static size_t nseg, capseg;
static int px, py, pen, color;      /* pen position and state */
static int width = 1024;
static SDL_Surface *paper;          /* ARGB8888, grows downward */
static int paper_h;
static bool dirty;

/* ---- the paper bitmap ---- */
static void grow(int h) {
    if (paper && h <= paper_h) return;
    int nh = ((h + 511) / 512) * 512;
    SDL_Surface *n = SDL_CreateSurface(width, nh, SDL_PIXELFORMAT_ARGB8888);
    if (!n) { fprintf(stderr, "surface: %s\n", SDL_GetError()); exit(1); }
    SDL_FillSurfaceRect(n, NULL, 0xFFFFFFF0u);
    if (paper) { SDL_BlitSurface(paper, NULL, n, NULL); SDL_DestroySurface(paper); }
    paper = n; paper_h = nh;
}

static void plot(int x, int y, uint32_t c) {
    if (x < 0 || x >= width || y < 0) return;
    grow(y + 1);
    ((uint32_t *)((uint8_t *)paper->pixels + y * paper->pitch))[x] = c;
}

static void line(int x0, int y0, int x1, int y1, uint32_t c) {
    int dx = abs(x1 - x0), sx = x0 < x1 ? 1 : -1;
    int dy = -abs(y1 - y0), sy = y0 < y1 ? 1 : -1, err = dx + dy;
    for (;;) {
        plot(x0, y0, c);
        if (x0 == x1 && y0 == y1) break;
        int e2 = 2 * err;
        if (e2 >= dy) { err += dy; x0 += sx; }
        if (e2 <= dx) { err += dx; y0 += sy; }
    }
}

static void clear_paper(void) {
    nseg = 0; px = py = 0; pen = 0; color = 0;
    if (paper) SDL_FillSurfaceRect(paper, NULL, 0xFFFFFFF0u);
    dirty = true;
}

/* ---- packets ---- */
static int sext7(int b) { return (b & 0x40) ? (b & 0x7F) - 128 : (b & 0x7F); }

static void move(int dx, int dy) {
    int nx = px + dx, ny = py - dy;     /* the paper feed counts motor B down */
    if (nx < 0) nx = 0;                 /* the left stop */
    if (ny < 0) ny = 0;                 /* the top of the paper */
    if (pen && (nx != px || ny != py)) {
        if (nseg == capseg) { capseg = capseg ? capseg * 2 : 4096; segs = realloc(segs, capseg * sizeof *segs); }
        segs[nseg++] = (seg_t){ px, py, nx, ny, (uint8_t)color };
        line(px, py, nx, ny, COLORS[color]);
        dirty = true;
    }
    px = nx; py = ny;
}

static int cur, nb = -1;                /* start byte, payload bytes seen (-1: none) */
static int pdx;
static unsigned long npackets;

static void feed(uint8_t b) {
    if (b & 0x80) { cur = b; nb = 0; return; }       /* a start byte, also inside a packet: resync */
    if (nb < 0) return;
    if (nb == 0) { pdx = sext7(b); nb = 1; return; }
    if (cur & 0x0F) { nb = -1; return; }             /* a tape packet (81, 82): not for the paper */
    pen = (cur >> 4) & 1; color = (cur >> 5) & 3;
    move(pdx, sext7(b));
    nb = -1; npackets++;
}

/* ---- files ---- */
static void save_png(const char *f) {
    if (!paper) grow(1);
    int h = py + 16; if (h > paper_h) h = paper_h;
    SDL_Surface *c = SDL_CreateSurface(width, h, SDL_PIXELFORMAT_ARGB8888);
    SDL_BlitSurface(paper, &(SDL_Rect){ 0, 0, width, h }, c, NULL);
    if (!SDL_SavePNG(c, f)) fprintf(stderr, "png %s: %s\n", f, SDL_GetError());
    SDL_DestroySurface(c);
}

static void save_svg(const char *f) {
    FILE *o = fopen(f, "w");
    if (!o) { perror(f); return; }
    int h = py + 16;
    fprintf(o, "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"%d\" height=\"%d\" viewBox=\"0 0 %d %d\">\n"
               "<rect width=\"100%%\" height=\"100%%\" fill=\"#fffff0\"/>\n", width, h, width, h);
    for (int c = 0; c < 4; c++) {
        bool any = false;
        for (size_t i = 0; i < nseg; i++) {
            if (segs[i].color != c) continue;
            if (!any) { fprintf(o, "<path fill=\"none\" stroke=\"%s\" stroke-width=\"1\" stroke-linecap=\"round\" d=\"", CNAME[c]); any = true; }
            fprintf(o, "M%d %dL%d %d", segs[i].x0, segs[i].y0, segs[i].x1, segs[i].y1);
        }
        if (any) fprintf(o, "\"/>\n");
    }
    fprintf(o, "</svg>\n");
    fclose(o);
}

static void save_all(const char *svg, const char *png) {
    if (svg) save_svg(svg);
    if (png) save_png(png);
}

static int hexval(int c) { return c <= '9' ? c - '0' : (c | 32) - 'a' + 10; }

int main(int argc, char **argv) {
    const char *in = "build/run/aux", *glog = NULL, *svg = NULL, *png = NULL, *send = NULL;
    bool headless = false; int scale = 1; double seconds = 0;
    for (int i = 1; i < argc; i++) {
        const char *a = argv[i];
        if (!strcmp(a, "--in") && i + 1 < argc) in = argv[++i];
        else if (!strcmp(a, "--ghdl-log") && i + 1 < argc) glog = argv[++i];
        else if (!strcmp(a, "--width") && i + 1 < argc) width = atoi(argv[++i]);
        else if (!strcmp(a, "--scale") && i + 1 < argc) scale = atoi(argv[++i]);
        else if (!strcmp(a, "--svg") && i + 1 < argc) svg = argv[++i];
        else if (!strcmp(a, "--png") && i + 1 < argc) png = argv[++i];
        else if (!strcmp(a, "--seconds") && i + 1 < argc) seconds = atof(argv[++i]);
        else if (!strcmp(a, "--send") && i + 1 < argc) send = argv[++i];
        else if (!strcmp(a, "--headless")) headless = true;
        else { fprintf(stderr, "unknown option %s (see the head of nano_paper.c)\n", a); return 2; }
    }
    if (width < 64 || scale < 1) { fprintf(stderr, "bad --width or --scale\n"); return 2; }
    grow(512);

    FILE *gf = glog ? fopen(glog, "r") : NULL;
    if (glog && !gf) { perror(glog); return 1; }
    int fd = -1;
    if (!glog) {
        fd = !strcmp(in, "-") ? 0 : open(in, O_RDWR | O_NONBLOCK);
        if (fd < 0) fd = open(in, O_RDONLY | O_NONBLOCK);
        if (fd < 0) { perror(in); return 1; }
        if (isatty(fd)) {                         /* a PTY: raw, no echo */
            struct termios t;
            if (tcgetattr(fd, &t) == 0) { cfmakeraw(&t); tcsetattr(fd, TCSANOW, &t); }
        }
        if (send) {
            uint8_t buf[64]; int n = 0;
            for (const char *p = send; p[0] && p[1] && n < 64; p += 2) buf[n++] = hexval(p[0]) * 16 + hexval(p[1]);
            if (write(fd, buf, n) < 0) perror("send");
        }
    }

    SDL_Window *win = NULL; SDL_Renderer *ren = NULL; SDL_Texture *tex = NULL;
    if (!headless) {
        if (!SDL_Init(SDL_INIT_VIDEO)) { fprintf(stderr, "SDL: %s\n", SDL_GetError()); return 1; }
        if (!SDL_CreateWindowAndRenderer("CE-150 paper", width * scale > 1000 ? 1000 : width * scale, 640, SDL_WINDOW_RESIZABLE, &win, &ren)) {
            fprintf(stderr, "window: %s\n", SDL_GetError()); return 1;
        }
    }

    if (gf) {                                      /* a GHDL log: all of it, then finish */
        char l[256];
        while (fgets(l, sizeof l, gf)) {
            unsigned long us; unsigned v;
            if (sscanf(l, "AUX: %lu %x", &us, &v) == 2) feed((uint8_t)v);
        }
        fclose(gf);
        if (headless) { save_all(svg, png); fprintf(stderr, "%lu packets, %zu segments, pen at %d,%d\n", npackets, nseg, px, py); return 0; }
    }

    time_t t0 = time(NULL);
    int scroll = 0; bool follow = true, quit = false;
    while (!quit) {
        if (fd >= 0) {
            uint8_t buf[512]; ssize_t n = read(fd, buf, sizeof buf);
            for (ssize_t i = 0; i < n; i++) feed(buf[i]);
            if (n == 0 && headless && fd != 0 && !isatty(fd)) quit = true;   /* the end of a file */
            if (n == 0 && fd == 0) quit = true;
        }
        if (seconds > 0 && difftime(time(NULL), t0) >= seconds) quit = true;
        if (!headless) {
            SDL_Event e;
            while (SDL_PollEvent(&e)) {
                if (e.type == SDL_EVENT_QUIT) quit = true;
                else if (e.type == SDL_EVENT_MOUSE_WHEEL) { scroll -= (int)(e.wheel.y * 40); follow = false; }
                else if (e.type == SDL_EVENT_KEY_DOWN) {
                    switch (e.key.key) {
                    case SDLK_Q: quit = true; break;
                    case SDLK_C: clear_paper(); break;
                    case SDLK_S: save_svg("paper.svg"); save_png("paper.png"); fprintf(stderr, "saved paper.svg and paper.png\n"); break;
                    case SDLK_UP: scroll -= 40; follow = false; break;
                    case SDLK_DOWN: scroll += 40; follow = false; break;
                    case SDLK_END: follow = true; break;
                    }
                }
            }
            int ww, wh; SDL_GetWindowSize(win, &ww, &wh);
            int rows = wh / scale;
            if (follow) scroll = py + 20 - rows;
            if (scroll < 0) scroll = 0;
            if (dirty || !tex) {
                if (tex) SDL_DestroyTexture(tex);
                tex = SDL_CreateTextureFromSurface(ren, paper);
                SDL_SetTextureScaleMode(tex, SDL_SCALEMODE_NEAREST);
                dirty = false;
            }
            SDL_SetRenderDrawColor(ren, 70, 70, 70, 255);
            SDL_RenderClear(ren);
            SDL_FRect src = { 0, (float)scroll, (float)width, (float)rows };
            SDL_FRect dst = { 0, 0, (float)(width * scale), (float)(rows * scale) };
            SDL_RenderTexture(ren, tex, &src, &dst);
            /* the pen */
            SDL_SetRenderDrawColor(ren, 255, 0, 255, 255);
            SDL_FRect pr = { (float)(px * scale - 2), (float)((py - scroll) * scale - 2), 5, 5 };
            SDL_RenderRect(ren, &pr);
            SDL_RenderPresent(ren);
        }
        struct timespec ts = { 0, 10 * 1000 * 1000 }; nanosleep(&ts, NULL);
    }
    save_all(svg, png);
    fprintf(stderr, "%lu packets, %zu segments, pen at %d,%d\n", npackets, nseg, px, py);
    return 0;
}

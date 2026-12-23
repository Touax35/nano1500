/*
SPDX-License-Identifier: GPL-3.0-or-later

nano_paper: the paper of the CE-150 printer in the FPGA of the nano board.

It reads the aux stream of kvm1500d.py (the file <dir>/aux, a pseudo-terminal), decodes the plotter
packets of CE150_link (pc1500/devices/ce150/doc/CE150_link.md), and draws what the pen does. One unit is
one motor step (0.2 mm). The paper is an SVG
drawing that librsvg renders, on the screen at its pixel size and for the PNG file. The ink colors and
the line width follow printouts of a real CE-150. X goes right. Y is the count of motor B with the sign changed: the paper feed
makes the count go up. The window is the top of a CE-150, as in the emulator of sail5801 (the same
colors and layout, sail5801/src/c/ce150_view.c): the pen stays on the pen line at the slot, the paper
moves under it. The paper shown is 240 steps wide: the 216 steps of the print
area (18 characters) and a margin of one character (12 steps) on each side. The pen has four colors: black, blue, green, red.
The mouse works the controls: hold the button on FEED to feed the paper (host bytes A1 and A0), click the
PRINT switch to move it (A2 and A3). The REMOTE switch is drawn, but the RTL has no REMOTE yet.

Usage: nano_paper [--in PATH] [--ghdl-log FILE] [--svg FILE] [--png FILE]
                  [--headless] [--seconds N] [--send HEX]
  --in         the aux stream: a PTY, a file or - for the standard input (default build/run/aux)
  --ghdl-log   read the "AUX: us hh" lines of tools/test.sh instead (a log of a GHDL run)
  --svg, --png write the paper to FILE at exit, and on the S key
  --headless   no window. It reads until the end of the input, or N seconds
  --x          the carriage X when the stream starts (default 0). The packets
               are steps, not positions. The ROM parks the carriage at X 45 as soon as the
               board runs, so start with --x 45 (nano.sh does).
  --send       with a PTY: send these bytes (hex) to the board first, for example A1 for the feed key
Keys: S saves paper.svg and paper.png, C clears the paper, Q quits, up and down or the wheel scroll.
*/

#include <errno.h>
#include <stdarg.h>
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
#include <cairo.h>
#include <librsvg/rsvg.h>
#include "pc1500_font.h"

typedef struct { int x0, y0, x1, y1; uint8_t color; } seg_t;

/* The ball pens on paper: the ink is lighter and grayer than the pure color. */
static const uint32_t COLORS[4] = { 0x34343E, 0x3A4C8C, 0x2C7358, 0xAE4652 };
#define PAPER_RGB 0xEFEEEA
#define LINE_W    1.2       /* width of a pen line in steps: 0.24 mm */

static seg_t *segs;
static size_t nseg, capseg;
static int px, py, pen, color;      /* pen position and state */
/* The paper: the print area (carriage X 45 to 260) with a margin of one character on each side.
   The paper can go back 500 steps (10 cm). */
#define PAPER_W  240
#define PAPER_X0 33
#define REVERSE  500
static bool dirty;

/* ---- the SVG drawing ---- */
typedef struct { char *s; size_t n, cap; } str_t;

static void add(str_t *t, const char *fmt, ...) {
    for (;;) {
        va_list ap;
        va_start(ap, fmt);
        int k = vsnprintf(t->s + t->n, t->cap - t->n, fmt, ap);
        va_end(ap);
        if ((size_t)k < t->cap - t->n) { t->n += k; return; }
        t->cap = t->cap * 2 + k + 1;
        t->s = realloc(t->s, t->cap);
        if (!t->s) { perror("realloc"); exit(1); }
    }
}

/* The paper from row ymin, h rows high, as an SVG document of wpx x hpx pixels. The caller frees it. */
static str_t svg_paper(int ymin, int h, int wpx, int hpx) {
    str_t t = { malloc(4096), 0, 4096 };
    add(&t, "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"%d\" height=\"%d\" viewBox=\"%d %d %d %d\" preserveAspectRatio=\"none\">\n"
            "<rect x=\"%d\" y=\"%d\" width=\"%d\" height=\"%d\" fill=\"#%06x\"/>\n"
            "<!-- pen %d %d, %s -->\n", wpx, hpx, PAPER_X0, ymin, PAPER_W, h, PAPER_X0, ymin, PAPER_W, h,
            PAPER_RGB, px, py, pen ? "down" : "up");
    for (int c = 0; c < 4; c++) {
        bool any = false;
        int ex = 0, ey = 0;                     /* end of the last line of the path */
        for (size_t i = 0; i < nseg; i++) {
            seg_t g = segs[i];
            if (g.color != c || (g.y0 < ymin - 2 && g.y1 < ymin - 2) || (g.y0 > ymin + h + 2 && g.y1 > ymin + h + 2)) continue;
            bool join = any && g.x0 == ex && g.y0 == ey;
            if (!any) add(&t, "<path fill=\"none\" stroke=\"#%06x\" stroke-width=\"%g\" stroke-linecap=\"round\" "
                              "stroke-linejoin=\"round\" d=\"", COLORS[c], LINE_W);
            if (!join) add(&t, "M%d %d", g.x0, g.y0);
            add(&t, "L%d %d", g.x1, g.y1);
            any = true; ex = g.x1; ey = g.y1;
        }
        if (any) add(&t, "\"/>\n");
    }
    add(&t, "</svg>\n");
    return t;
}

/* librsvg draws the SVG document into a new cairo surface of wpx x hpx pixels. */
static cairo_surface_t *render_paper(int ymin, int h, int wpx, int hpx) {
    str_t t = svg_paper(ymin, h, wpx, hpx);
    GError *err = NULL;
    RsvgHandle *svg = rsvg_handle_new_from_data((const guint8 *)t.s, t.n, &err);
    free(t.s);
    if (!svg) { fprintf(stderr, "svg: %s\n", err->message); g_error_free(err); return NULL; }
    cairo_surface_t *out = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, wpx, hpx);
    cairo_t *cr = cairo_create(out);
    RsvgRectangle all = { 0, 0, wpx, hpx };
    if (!rsvg_handle_render_document(svg, cr, &all, &err)) { fprintf(stderr, "svg: %s\n", err->message); g_error_free(err); }
    cairo_destroy(cr);
    g_object_unref(svg);
    cairo_surface_flush(out);
    return out;
}

static void clear_paper(void) {
    nseg = 0; py = 0; dirty = true;     /* the carriage does not move: px stays */
}

/* ---- packets ---- */
static int sext7(int b) { return (b & 0x40) ? (b & 0x7F) - 128 : (b & 0x7F); }

static void move(int dx, int dy) {
    int nx = px + dx, ny = py - dy;     /* the paper feed counts motor B down */
    if (nx < 0) nx = 0;                 /* the left stop */
    if (ny < -REVERSE) ny = -REVERSE;   /* the paper goes back 10 cm at most */
    if (pen && (nx != px || ny != py)) {
        seg_t *l = nseg ? &segs[nseg - 1] : NULL;
        long ax = l ? l->x1 - l->x0 : 0, ay = l ? l->y1 - l->y0 : 0, bx = nx - px, by = ny - py;
        if (l && l->color == color && l->x1 == px && l->y1 == py && ax * by == ay * bx && ax * bx + ay * by > 0) {
            l->x1 = nx; l->y1 = ny;
        } else {
            if (nseg == capseg) { capseg = capseg ? capseg * 2 : 4096; segs = realloc(segs, capseg * sizeof *segs); }
            segs[nseg++] = (seg_t){ px, py, nx, ny, (uint8_t)color };
        }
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
    dirty = true;
    nb = -1; npackets++;
}

/* ---- files ---- */
/* The rows of the paper that have ink, and where the pen is. */
static void extent(int *ymin, int *ymax) {
    *ymin = *ymax = py;
    for (size_t i = 0; i < nseg; i++) {
        int lo = segs[i].y0 < segs[i].y1 ? segs[i].y0 : segs[i].y1, hi = segs[i].y0 + segs[i].y1 - lo;
        if (lo < *ymin) *ymin = lo;
        if (hi > *ymax) *ymax = hi;
    }
}

static void save_png(const char *f) {
    int ymin, ymax; extent(&ymin, &ymax);
    int h = ymax - ymin + 24, k = 4;                    /* 4 pixels for each step */
    cairo_surface_t *c = render_paper(ymin - 8, h, PAPER_W * k, h * k);
    if (c && cairo_surface_write_to_png(c, f) != CAIRO_STATUS_SUCCESS) fprintf(stderr, "png %s: cannot write\n", f);
    if (c) cairo_surface_destroy(c);
}

static void save_svg(const char *f) {
    FILE *o = fopen(f, "w");
    if (!o) { perror(f); return; }
    int ymin, ymax; extent(&ymin, &ymax);
    int h = ymax - ymin + 24;
    str_t t = svg_paper(ymin - 8, h, PAPER_W * 4, h * 4);
    fwrite(t.s, 1, t.n, o);
    free(t.s);
    fclose(o);
}

static void save_all(const char *svg, const char *png) {
    if (svg) save_svg(svg);
    if (png) save_png(png);
}

/* ---- the window: the top of a CE-150, as in sail5801/src/c/ce150_view.c ---- */
#define VIEW_W   640
#define VIEW_H   600
#define PAPER_PX 576                    /* width of the paper in logical units */
#define SCALE    ((float)PAPER_PX / PAPER_W)   /* logical units per plotter step (0.2 mm) */
#define PAPER_X  ((VIEW_W - PAPER_PX) / 2)
#define SLOT_Y   330                    /* the pen line, where the paper leaves the printer */
#define FEED_X     (PAPER_X + 440)
#define FEED_Y     (SLOT_Y + 96)
#define FEED_S     70
#define SW_Y       (SLOT_Y + 208)
#define SW_W       36
#define SW_H       24
#define SW_REMOTE_X (PAPER_X + 190)
#define SW_PRINT_X  (PAPER_X + 250)

static const SDL_Color kBackdrop  = {  36,  36,  36, 255 };
static const SDL_Color kCase      = { 200, 200, 196, 255 };
static const SDL_Color kCaseEdge  = {  64,  64,  62, 255 };
static const SDL_Color kPanel     = { 122, 110,  98, 255 };
static const SDL_Color kPanelTop  = { 184, 168, 140, 255 };
static const SDL_Color kNameText  = { 226, 220, 210, 255 };
static const SDL_Color kDivider   = { 150, 148, 142, 255 };
static const SDL_Color kLegend    = {  34,  34,  34, 255 };
static const SDL_Color kGlass     = { 148, 146, 120, 255 };

static bool key_feed;                   /* the FEED button is held */
static bool sw_print = true;            /* PRINT switch: true = P side (PA5 high) */

static bool inside(float x, float y, float rx, float ry, float rw, float rh) {
    return x >= rx && x < rx + rw && y >= ry && y < ry + rh;
}

/* A byte for the board: FEED A1 and A0, PRINT A2 and A3. Through the hub, or direct on the aux PTY. */
static void host_byte(int fd, uint8_t b) {
    if (fd >= 0 && write(fd, &b, 1) < 0) perror("host byte");
}

static void fill(SDL_Renderer *r, float x, float y, float w, float h, SDL_Color c) {
    SDL_FRect f = { x, y, w, h };
    SDL_SetRenderDrawColor(r, c.r, c.g, c.b, c.a);
    SDL_RenderFillRect(r, &f);
}

static void housing(SDL_Renderer *r) {
    float cx = PAPER_X + (px - PAPER_X0) * SCALE;
    fill(r, 0, SLOT_Y, VIEW_W, VIEW_H - SLOT_Y, kPanel);
    fill(r, 0, SLOT_Y, VIEW_W, 4, kCaseEdge);
    fill(r, 0, SLOT_Y + 4, VIEW_W, 2, kPanelTop);
    fill(r, 8, SLOT_Y + 14, VIEW_W - 16, 62, kCaseEdge);
    fill(r, 8, SLOT_Y + 20, VIEW_W - 16, 10, kGlass);
    fill(r, 8, SLOT_Y + 44, VIEW_W - 16, 3, kDivider);
    fill(r, cx - 12, SLOT_Y + 32, 24, 36, kDivider);
    fill(r, cx - 8, SLOT_Y + 36, 16, 28, kCase);
    uint32_t pc = COLORS[color & 3];                 /* the pen: its tip is on the pen line */
    SDL_SetRenderDrawColor(r, (pc >> 16) & 0xFF, (pc >> 8) & 0xFF, pc & 0xFF, 0xFF);
    SDL_FRect pr = { cx - 2, SLOT_Y + (pen ? 0 : 3), 5, 34 };
    SDL_RenderFillRect(r, &pr);
    fill(r, PAPER_X, SLOT_Y + 96, 400, 70, kCaseEdge);
    fill(r, PAPER_X + 4, SLOT_Y + 100, 392, 62, kLegend);
    fill(r, FEED_X, FEED_Y, FEED_S, FEED_S, kPanelTop);
    fill(r, FEED_X + 10, FEED_Y + 10, FEED_S - 20, FEED_S - 20, kCaseEdge);
    if (key_feed) fill(r, FEED_X + 14, FEED_Y + 14, FEED_S - 28, FEED_S - 28, kPanel);
    font_draw_centred(r, FONT_KEY, FEED_X + FEED_S / 2, FEED_Y + FEED_S / 2, 14, "FEED", kNameText);
    fill(r, 0, SLOT_Y + 190, VIEW_W, VIEW_H - SLOT_Y - 190, kCase);
    fill(r, 0, SLOT_Y + 190, VIEW_W, 3, kCaseEdge);
    fill(r, PAPER_X + 20, SLOT_Y + 214, 150, 14, kCaseEdge);
    fill(r, PAPER_X + 20, SLOT_Y + 214, 70, 14, kLegend);
    font_draw_centred(r, FONT_PLAIN, PAPER_X + 95, SLOT_Y + 246, 7, "OPEN", kLegend);
    /* REMOTE: drawn ON. The RTL has no REMOTE yet, so it does not move. */
    fill(r, SW_REMOTE_X, SW_Y, SW_W, SW_H, kDivider);
    fill(r, SW_REMOTE_X + SW_W - 20, SW_Y + 4, 18, SW_H - 8, kLegend);
    font_draw_centred(r, FONT_PLAIN, SW_REMOTE_X + 8, SW_Y - 7, 6, "OFF", kLegend);
    font_draw_centred(r, FONT_PLAIN, SW_REMOTE_X + SW_W - 8, SW_Y - 7, 6, "ON", kLegend);
    font_draw_centred(r, FONT_PLAIN, SW_REMOTE_X + SW_W / 2, SW_Y + SW_H + 14, 7, "REMOTE", kLegend);
    fill(r, SW_PRINT_X, SW_Y, SW_W, SW_H, kDivider);
    fill(r, SW_PRINT_X + (sw_print ? SW_W - 20 : 2), SW_Y + 4, 18, SW_H - 8, kLegend);
    font_draw_centred(r, FONT_PLAIN, SW_PRINT_X + 8, SW_Y - 7, 6, ".", kLegend);
    font_draw_centred(r, FONT_PLAIN, SW_PRINT_X + SW_W - 8, SW_Y - 7, 6, "P", kLegend);
    font_draw_centred(r, FONT_PLAIN, SW_PRINT_X + SW_W / 2, SW_Y + SW_H + 14, 7, "PRINT", kLegend);
    font_draw(r, FONT_BOLD, PAPER_X + PAPER_W * SCALE - 20, SLOT_Y + 208, 11, ALIGN_RIGHT, "CE-150", kLegend);
    font_draw(r, FONT_PLAIN, PAPER_X + PAPER_W * SCALE - 20, SLOT_Y + 232, 7, ALIGN_RIGHT,
              "PRINTER AND CASSETTE INTERFACE", kLegend);
}

static void draw_view(SDL_Renderer *r, SDL_Texture *tex) {
    SDL_SetRenderDrawColor(r, kBackdrop.r, kBackdrop.g, kBackdrop.b, 0xFF);
    SDL_RenderClear(r);
    SDL_FRect dst = { PAPER_X, 0, PAPER_PX, SLOT_Y };
    if (tex) SDL_RenderTexture(r, tex, NULL, &dst);
    housing(r);
    SDL_RenderPresent(r);
}

/* The paper that the window shows, at the pixel size of the window: the row of the pen is on the pen
   line, the rows that were fed before are above it. */
static SDL_Texture *paper_texture(SDL_Renderer *r, float zoom) {
    int wpx = (int)(PAPER_PX * zoom + 0.5f), hpx = (int)(SLOT_Y * zoom + 0.5f);
    float rows = SLOT_Y / SCALE;
    int h = (int)rows + 1;                      /* whole rows: draw h of them, keep the lower part */
    int full = (int)(h * SCALE * zoom + 0.5f);
    cairo_surface_t *c = render_paper(py + 2 - h, h, wpx, full);
    if (!c) return NULL;
    SDL_Texture *t = SDL_CreateTexture(r, SDL_PIXELFORMAT_ARGB8888, SDL_TEXTUREACCESS_STATIC, wpx, hpx);
    if (t) {
        int stride = cairo_image_surface_get_stride(c);
        SDL_UpdateTexture(t, NULL, cairo_image_surface_get_data(c) + (size_t)(full - hpx) * stride, stride);
    }
    cairo_surface_destroy(c);
    return t;
}

static int hexval(int c) { return c <= '9' ? c - '0' : (c | 32) - 'a' + 10; }

int main(int argc, char **argv) {
    const char *in = "build/run/aux", *glog = NULL, *svg = NULL, *png = NULL, *send = NULL;
    bool headless = false; double seconds = 0;
    for (int i = 1; i < argc; i++) {
        const char *a = argv[i];
        if (!strcmp(a, "--in") && i + 1 < argc) in = argv[++i];
        else if (!strcmp(a, "--ghdl-log") && i + 1 < argc) glog = argv[++i];
        else if (!strcmp(a, "--svg") && i + 1 < argc) svg = argv[++i];
        else if (!strcmp(a, "--png") && i + 1 < argc) png = argv[++i];
        else if (!strcmp(a, "--seconds") && i + 1 < argc) seconds = atof(argv[++i]);
        else if (!strcmp(a, "--send") && i + 1 < argc) send = argv[++i];
        else if (!strcmp(a, "--x") && i + 1 < argc) px = atoi(argv[++i]);
        else if (!strcmp(a, "--headless")) headless = true;
        else { fprintf(stderr, "unknown option %s (see the head of nano_paper.c)\n", a); return 2; }
    }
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
        /* Place the window next to the PC-1500 window of nano_view (top left, 1400 x 617 points at
           the default scale): to its right if the screen has room, else below it. Shrink it to fit. */
        SDL_Rect u = { 0, 0, 1920, 1080 };
        SDL_GetDisplayUsableBounds(SDL_GetPrimaryDisplay(), &u);
        const int PCW = (int)(2000 * 0.7f), PCH = (int)(881 * 0.7f), TITLE = 32, GAP = 10;
        float s = (float)(u.w - PCW - 3 * GAP) / VIEW_W, sh = (float)(u.h - 2 * GAP - TITLE) / (VIEW_H + 32);
        int wx, wy;
        if (s >= 0.5f) {
            if (sh < s) s = sh;
            wx = u.x + PCW + 2 * GAP; wy = u.y + GAP;
        } else {
            s = (float)(u.h - PCH - 3 * GAP - 2 * TITLE) / VIEW_H;
            wx = u.x + GAP; wy = u.y + PCH + 2 * GAP + TITLE;
        }
        if (s > 1) s = 1;
        if (s < 0.4f) s = 0.4f;
        if (!SDL_CreateWindowAndRenderer("CE-150", (int)(VIEW_W * s), (int)(VIEW_H * s), SDL_WINDOW_RESIZABLE | SDL_WINDOW_HIGH_PIXEL_DENSITY, &win, &ren)) {
            fprintf(stderr, "window: %s\n", SDL_GetError()); return 1;
        }
        SDL_SetWindowPosition(win, wx, wy);
        fprintf(stderr, "nano_paper: window %dx%d at %d,%d (screen %dx%d)\n", (int)(VIEW_W * s), (int)(VIEW_H * s), wx, wy, u.w, u.h);
        SDL_SetRenderLogicalPresentation(ren, VIEW_W, VIEW_H, SDL_LOGICAL_PRESENTATION_LETTERBOX);
        font_init();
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
    bool quit = false;
    float shown = 0;                              /* zoom of the paper texture */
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
                else if (e.type == SDL_EVENT_KEY_DOWN) {
                    switch (e.key.key) {
                    case SDLK_Q: quit = true; break;
                    case SDLK_C: clear_paper(); break;
                    case SDLK_S: save_svg("paper.svg"); save_png("paper.png"); fprintf(stderr, "saved paper.svg and paper.png\n"); break;
                    }
                } else if ((e.type == SDL_EVENT_MOUSE_BUTTON_DOWN || e.type == SDL_EVENT_MOUSE_BUTTON_UP)
                           && e.button.button == SDL_BUTTON_LEFT) {
                    bool down = e.type == SDL_EVENT_MOUSE_BUTTON_DOWN;
                    if (!down) {
                        if (key_feed) { key_feed = false; host_byte(fd, 0xA0); }
                    } else {
                        SDL_ConvertEventToRenderCoordinates(ren, &e);
                        float x = e.button.x, y = e.button.y;
                        if (inside(x, y, FEED_X, FEED_Y, FEED_S, FEED_S)) { key_feed = true; host_byte(fd, 0xA1); }
                        else if (inside(x, y, SW_PRINT_X, SW_Y, SW_W, SW_H)) { sw_print = !sw_print; host_byte(fd, sw_print ? 0xA3 : 0xA2); }
                    }
                }
            }
            int ow = VIEW_W, oh = VIEW_H;
            SDL_GetRenderOutputSize(ren, &ow, &oh);
            float zoom = (float)ow / VIEW_W < (float)oh / VIEW_H ? (float)ow / VIEW_W : (float)oh / VIEW_H;
            if (dirty || !tex || zoom != shown) {
                if (tex) SDL_DestroyTexture(tex);
                tex = paper_texture(ren, zoom);
                shown = zoom;
                dirty = false;
            }
            draw_view(ren, tex);
        }
        struct timespec ts = { 0, 10 * 1000 * 1000 }; nanosleep(&ts, NULL);
    }
    save_all(svg, png);
    fprintf(stderr, "%lu packets, %zu segments, pen at %d,%d\n", npackets, nseg, px, py);
    return 0;
}

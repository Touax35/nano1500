/*
SPDX-License-Identifier: GPL-3.0-or-later

nano_view: the PC-1500 window of the Sail emulator, on the KVM1500 bridge.

It connects to the control socket of kvm1500d.py, shows the display RAM that the daemon
sends (message 'D', 160 bytes) and sends the keys as key events (message 'E', one byte).
The drawing is pc1500_view.c, the key state is pc1500_keys.c, the host key map is the one of
pc1500/devices/pc1500/sdl/lcd_view.c, so the window looks and types like the one of Sail.

Keys: letters, keypad digits, arrows, F1-F11, Enter, Space are PC-1500 keys. Delete and
Backspace are DEL (SHIFT, then LEFT).
F12 is ON/BREAK. Shift+F12 is OFF. Ctrl+F12 is the ALL RESET switch (CTRL, address 0x0008).
Other characters type their PC-1500 keys. A mouse click presses the key under it.
Each key is a tap: down for TAP_DOWN_MS, up for TAP_UP_MS, in order (the ROM needs a key
to be down for 24 scans). ON/BREAK is down as long as F12 or the mouse button is.

Usage: nano_view [--socket PATH] [--scale S] [--headless] [--bmp FILE] [--text FILE]
                 [--type TEXT] [--seconds N]
  --socket   control socket of kvm1500d (default /tmp/kvm1500/control.sock)
  --headless no window: draw into memory (use with --bmp)
  --bmp      save the picture to FILE at exit and once a second
  --text     write the dots to FILE as text at exit
  --type     type TEXT after the first picture ({ON} presses ON/BREAK, {DEL}, {RESET})
  --seconds  quit after N seconds
*/

#include <errno.h>
#include <fcntl.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>
#include <SDL3/SDL.h>
#include "pc1500_keycodes.h"
#include "pc1500_keys.h"
#include "pc1500_view.h"

#define DISP_RAM 160
#define DISP_MSG_LEN (1 + DISP_RAM + 2)
#define TAP_DOWN_MS 60
#define TAP_UP_MS   60
#define ON_MIN_MS   60

/* ---- the link to kvm1500d ---- */

static int sock = -1;
static uint8_t rxbuf[4096];
static size_t rxlen;
static uint8_t display[DISP_RAM];
static bool have_display;

static bool link_open(const char *path)
{
    struct sockaddr_un a;
    memset(&a, 0, sizeof a);
    a.sun_family = AF_UNIX;
    snprintf(a.sun_path, sizeof a.sun_path, "%s", path);
    sock = socket(AF_UNIX, SOCK_STREAM, 0);
    if (sock < 0 || connect(sock, (struct sockaddr *)&a, sizeof a) < 0) {
        fprintf(stderr, "nano_view: cannot connect to %s: %s\n(start kvm1500d.py first)\n", path, strerror(errno));
        return false;
    }
    fcntl(sock, F_SETFL, fcntl(sock, F_GETFL) | O_NONBLOCK);
    int rb = 1 << 20;
    setsockopt(sock, SOL_SOCKET, SO_RCVBUF, &rb, sizeof rb);
    return true;
}

/* Read what the daemon sent. Returns false when the daemon closed the socket. */
static bool link_poll(void)
{
    for (;;) {
        ssize_t n = recv(sock, rxbuf + rxlen, sizeof rxbuf - rxlen, 0);
        if (n == 0)
            return false;
        if (n < 0)
            break;
        rxlen += (size_t)n;
        if (rxlen == sizeof rxbuf)
            break;
    }
    size_t at = 0;
    while (at < rxlen) {
        uint8_t t = rxbuf[at];
        if (t == 'D') {
            if (rxlen - at < DISP_MSG_LEN)
                break;
            memcpy(display, rxbuf + at + 1, DISP_RAM);
            have_display = true;
            at += DISP_MSG_LEN;
        } else if (t == 'w') {
            if (rxlen - at < 3)
                break;
            at += 3;
        } else if (t == 'r') {
            if (rxlen - at < 4 || rxlen - at < (size_t)4 + rxbuf[at + 3])
                break;
            at += 4 + rxbuf[at + 3];
        } else {
            fprintf(stderr, "nano_view: bad message %02x from the daemon\n", t);
            return false;
        }
    }
    memmove(rxbuf, rxbuf + at, rxlen - at);
    rxlen -= at;
    return true;
}

static void send_bytes(const uint8_t *b, size_t n)
{
    while (n) {
        ssize_t w = send(sock, b, n, 0);
        if (w < 0 && (errno == EAGAIN || errno == EINTR)) {
            SDL_Delay(1);
            continue;
        }
        if (w <= 0)
            return;
        b += w;
        n -= (size_t)w;
    }
}

/* A key event: bit 7 pressed, bits 6-4 column (PA strobe), bits 3-0 row (IN line). */
static void send_key(int col, int row, bool pressed)
{
    uint8_t m[2] = { 'E', (uint8_t)((pressed ? 0x80 : 0) | (col & 7) << 4 | (row & 0x0F)) };
    send_bytes(m, 2);
}

/* ALL RESET: write 01 to CTRL (0x0008) through the sideband writer of the daemon: 'W' id addr len data. */
static void send_reset(void)
{
    uint8_t m[6] = { 'W', 1, 0x00, 0x08, 1, 0x01 };   /* as kvm1500ctl.py reset */
    send_bytes(m, sizeof m);
}

/* ---- keys: taps in order, and ON/BREAK ---- */

static int tapq[KEYS_QUEUE_SIZE];
static unsigned tap_head, tap_tail;
static int tap_cur = -1;          /* code down now */
static Uint64 tap_next;           /* time of the next step */
static bool tap_in_gap;

static void tap_queue(const int *codes, int n)
{
    for (int i = 0; i < n; i++)
        if (tap_tail - tap_head < KEYS_QUEUE_SIZE)
            tapq[tap_tail++ % KEYS_QUEUE_SIZE] = codes[i];
}

static void tap_step(Uint64 now)
{
    if (tap_cur >= 0) {
        if (now < tap_next)
            return;
        send_key((tap_cur >> 4) & 7, tap_cur & 15, false);
        keys_release(tap_cur);
        tap_cur = -1;
        tap_next = now + TAP_UP_MS;
        return;
    }
    if (now < tap_next || tap_head == tap_tail)
        return;
    tap_cur = tapq[tap_head++ % KEYS_QUEUE_SIZE];
    send_key((tap_cur >> 4) & 7, tap_cur & 15, true);
    keys_press(tap_cur);
    tap_next = now + TAP_DOWN_MS;
}

static bool on_down;
static Uint64 on_since;
static bool on_release_wanted;

static void on_press(void)
{
    if (!on_down) {
        on_down = true;
        send_key(0, 8, true);       /* ON/BREAK is column 0, row 8 */
        keys_set_on(1);
    }
    on_since = SDL_GetTicks();
    on_release_wanted = false;
}

static void on_release(void)
{
    on_release_wanted = true;
}

static void on_step(Uint64 now)
{
    if (on_down && on_release_wanted && now - on_since >= ON_MIN_MS) {
        on_down = false;
        on_release_wanted = false;
        send_key(0, 8, false);
        keys_set_on(0);
    }
}

/* ---- host keys: the map of lcd_view.c ---- */

enum key_action { KA_HELD, KA_TAP, KA_ON, KA_RESET };

typedef struct {
    SDL_Keycode key;
    SDL_Keymod mods;
    enum key_action action;
    int codes[2];
    int n;
} KeyMapEntry;

#define HELD(k, c)       { k, 0, KA_HELD, { c, 0 }, 1 }
#define HELD_M(k, m, c)  { k, m, KA_HELD, { c, 0 }, 1 }
#define TAP1(k, m, a)    { k, m, KA_TAP, { a, 0 }, 1 }
#define TAP2(k, m, a, b) { k, m, KA_TAP, { a, b }, 2 }

static const KeyMapEntry kKeyMap[] = {
    { SDLK_F12, SDL_KMOD_CTRL, KA_RESET, { 0, 0 }, 0 },
    TAP1(SDLK_F12, SDL_KMOD_SHIFT, PC1500_OFF),
    { SDLK_F12, 0, KA_ON, { 0, 0 }, 0 },
    HELD_M(SDLK_F10, SDL_KMOD_SHIFT, PC1500_UPDOWN),
    HELD(SDLK_F1, PC1500_F1), HELD(SDLK_F2, PC1500_F2), HELD(SDLK_F3, PC1500_F3),
    HELD(SDLK_F4, PC1500_F4), HELD(SDLK_F5, PC1500_F5), HELD(SDLK_F6, PC1500_F6),
    HELD(SDLK_F7, PC1500_CL), HELD(SDLK_F8, PC1500_MODE), HELD(SDLK_F9, PC1500_DEF),
    HELD(SDLK_F10, PC1500_SML), HELD(SDLK_F11, PC1500_RCL),
    HELD(SDLK_UP, PC1500_UP), HELD(SDLK_DOWN, PC1500_DOWN),
    HELD(SDLK_LEFT, PC1500_LEFT), HELD(SDLK_RIGHT, PC1500_RIGHT),
    HELD(SDLK_RETURN, PC1500_ENTER), HELD(SDLK_KP_ENTER, PC1500_ENTER),
    HELD(SDLK_SPACE, PC1500_SPACE),
    HELD(SDLK_KP_0, PC1500_0), HELD(SDLK_KP_1, PC1500_1), HELD(SDLK_KP_2, PC1500_2),
    HELD(SDLK_KP_3, PC1500_3), HELD(SDLK_KP_4, PC1500_4), HELD(SDLK_KP_5, PC1500_5),
    HELD(SDLK_KP_6, PC1500_6), HELD(SDLK_KP_7, PC1500_7), HELD(SDLK_KP_8, PC1500_8),
    HELD(SDLK_KP_9, PC1500_9),
    TAP1(SDLK_TAB, 0, PC1500_SHIFT),
    TAP2(SDLK_INSERT, 0, PC1500_SHIFT, PC1500_RIGHT),
    TAP2(SDLK_DELETE, 0, PC1500_SHIFT, PC1500_LEFT),
    TAP2(SDLK_BACKSPACE, 0, PC1500_SHIFT, PC1500_LEFT),  /* the Mac "delete" key is DEL too */
};

static const int kLetter[26] = {
    PC1500_A, PC1500_B, PC1500_C, PC1500_D, PC1500_E, PC1500_F, PC1500_G,
    PC1500_H, PC1500_I, PC1500_J, PC1500_K, PC1500_L, PC1500_M, PC1500_N,
    PC1500_O, PC1500_P, PC1500_Q, PC1500_R, PC1500_S, PC1500_T, PC1500_U,
    PC1500_V, PC1500_W, PC1500_X, PC1500_Y, PC1500_Z,
};

static const int kDigit[10] = {
    PC1500_0, PC1500_1, PC1500_2, PC1500_3, PC1500_4,
    PC1500_5, PC1500_6, PC1500_7, PC1500_8, PC1500_9,
};

/* The key presses that type c (a shifted legend needs SHIFT first). 0 if no key types c. */
static int char_to_taps(unsigned char c, int out[2])
{
    if (c >= 'a' && c <= 'z') { out[0] = kLetter[c - 'a']; return 1; }
    if (c >= 'A' && c <= 'Z') { out[0] = kLetter[c - 'A']; return 1; }
    if (c >= '0' && c <= '9') { out[0] = kDigit[c - '0']; return 1; }
    switch (c) {
        case '.': out[0] = PC1500_PERIOD; return 1;
        case '-': out[0] = PC1500_MINUS; return 1;
        case '*': out[0] = PC1500_ASTERISK; return 1;
        case '/': out[0] = PC1500_SLASH; return 1;
        case '+': out[0] = PC1500_PLUS; return 1;
        case '=': out[0] = PC1500_EQUALS; return 1;
        case '(': out[0] = PC1500_LEFTPAREN; return 1;
        case ')': out[0] = PC1500_RIGHTPAREN; return 1;
        case ' ': out[0] = PC1500_SPACE; return 1;
        case '\n': out[0] = PC1500_ENTER; return 1;
    }
    out[0] = PC1500_SHIFT;
    switch (c) {
        case '!': out[1] = PC1500_F1; return 2;
        case '"': out[1] = PC1500_F2; return 2;
        case '#': out[1] = PC1500_F3; return 2;
        case '$': out[1] = PC1500_F4; return 2;
        case '%': out[1] = PC1500_F5; return 2;
        case '&': out[1] = PC1500_F6; return 2;
        case '>': out[1] = PC1500_RIGHTPAREN; return 2;
        case '<': out[1] = PC1500_LEFTPAREN; return 2;
        case '?': out[1] = PC1500_SLASH; return 2;
        case ':': out[1] = PC1500_ASTERISK; return 2;
        case ',': out[1] = PC1500_MINUS; return 2;
        case ';': out[1] = PC1500_PLUS; return 2;
        case '@': out[1] = PC1500_EQUALS; return 2;
        case '^': out[1] = PC1500_SPACE; return 2;
    }
    return 0;
}

static bool text_consumed, f12_is_on;
static int mouse_key = VIEW_KEY_NONE;

static void tap_code(int code) { tap_queue(&code, 1); }

static const KeyMapEntry *find_key(SDL_Keycode key, SDL_Keymod mod)
{
    SDL_Keymod have = 0;
    if (mod & SDL_KMOD_SHIFT) have |= SDL_KMOD_SHIFT;
    if (mod & SDL_KMOD_CTRL) have |= SDL_KMOD_CTRL;
    for (size_t i = 0; i < SDL_arraysize(kKeyMap); i++) {
        const KeyMapEntry *e = &kKeyMap[i];
        if (e->key == key && (e->mods == 0 || (have & e->mods)))
            return e;
    }
    return NULL;
}

static void handle_key_down(const SDL_KeyboardEvent *ev)
{
    text_consumed = false;
    if (ev->key >= SDLK_A && ev->key <= SDLK_Z) {
        if (!ev->repeat)
            tap_code(kLetter[ev->key - SDLK_A]);
        text_consumed = true;
        return;
    }
    const KeyMapEntry *e = find_key(ev->key, ev->mod);
    if (!e)
        return;
    text_consumed = true;
    if (ev->repeat)
        return;
    switch (e->action) {
        case KA_HELD: tap_code(e->codes[0]); break;
        case KA_TAP:  tap_queue(e->codes, e->n); break;
        case KA_ON:   f12_is_on = true; on_press(); break;
        case KA_RESET: send_reset(); break;
    }
}

static void handle_key_up(const SDL_KeyboardEvent *ev)
{
    if (ev->key == SDLK_F12 && f12_is_on) {
        f12_is_on = false;
        on_release();
    }
}

static void handle_text(const char *text)
{
    if (text_consumed) {
        text_consumed = false;
        return;
    }
    for (const unsigned char *p = (const unsigned char *)text; *p; p++) {
        int codes[2];
        int n = char_to_taps(*p, codes);
        if (n > 0)
            tap_queue(codes, n);
    }
}

/* --type: queue the text. {ON}, {DEL}, {RESET} and {SHIFT} are keys. */
static void type_text(const char *s)
{
    while (*s) {
        if (*s == '{') {
            const char *e = strchr(s, '}');
            if (e) {
                size_t n = (size_t)(e - s) - 1;
                if (n == 2 && !strncmp(s + 1, "ON", 2)) { on_press(); on_release(); }
                else if (n == 3 && !strncmp(s + 1, "DEL", 3)) { int c[2] = { PC1500_SHIFT, PC1500_LEFT }; tap_queue(c, 2); }
                else if (n == 5 && !strncmp(s + 1, "SHIFT", 5)) tap_code(PC1500_SHIFT);
                else if (n == 5 && !strncmp(s + 1, "RESET", 5)) send_reset();
                s = e + 1;
                continue;
            }
        }
        int codes[2];
        int n = char_to_taps((unsigned char)*s, codes);
        if (n > 0)
            tap_queue(codes, n);
        s++;
    }
}

/* ---- window ---- */

static SDL_Window *window;
static SDL_Surface *surface;
static SDL_Renderer *renderer;

static void draw(void)
{
    uint64_t buf[DISP_RAM];
    for (int i = 0; i < DISP_RAM; i++)
        buf[i] = display[i];
    view_draw(renderer, buf);
}

static void save_bmp(const char *path)
{
    SDL_Surface *s = SDL_RenderReadPixels(renderer, NULL);
    if (!s)
        return;
    if (!SDL_SaveBMP(s, path))
        fprintf(stderr, "nano_view: cannot save %s: %s\n", path, SDL_GetError());
    SDL_DestroySurface(s);
}

/* The dots as text, two dot rows per line, from the 160 bytes (see kvm1500/host/pc1500display.py). */
static void write_text(const char *path)
{
    FILE *f = fopen(path, "w");
    if (!f)
        return;
    uint8_t cols[156] = { 0 };
    for (int j = 0; j < 78; j++) {
        int base = j < 39 ? 2 * j : 2 * (j - 39) + 80;
        for (int bit = 0; bit < 8; bit++) {
            int col = bit < 4 ? j : j + 78;
            for (int b = 0; b < 2; b++) {
                int row = (bit % 4) + 4 * b;
                if (row < 7 && (display[base + b] >> bit & 1))
                    cols[col] |= (uint8_t)(1 << row);
            }
        }
    }
    for (int y = 0; y < 7; y += 2) {
        for (int c = 0; c < 156; c++)
            fputc(cols[c] >> y & 1 ? '#' : '.', f);
        fputc('\n', f);
    }
    fclose(f);
}

/* Redraw at once when the window is exposed or resized. On macOS the main loop does not run
   during a live resize, so this runs from the event watch and keeps the window painted. */
static bool redraw_now;
static bool SDLCALL resize_watch(void *ud, SDL_Event *ev)
{
    (void)ud;
    if (ev->type == SDL_EVENT_WINDOW_EXPOSED || ev->type == SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED ||
        ev->type == SDL_EVENT_WINDOW_RESIZED) {
        static Uint64 last;
        Uint64 t = SDL_GetTicks();
        redraw_now = true;
        link_poll();    /* keep reading: the daemon drops a client that does not */
        if (renderer && SDL_IsMainThread() && t - last >= 30) {
            last = t;
            draw();
            SDL_RenderPresent(renderer);
        }
    }
    return true;
}

int main(int argc, char **argv)
{
    const char *path = "/tmp/kvm1500/control.sock", *bmp = NULL, *txt = NULL, *type = NULL;
    float scale = VIEW_SCALE;
    bool headless = false;
    int seconds = 0;
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "--socket") && i + 1 < argc) path = argv[++i];
        else if (!strcmp(argv[i], "--scale") && i + 1 < argc) scale = (float)atof(argv[++i]);
        else if (!strcmp(argv[i], "--headless")) headless = true;
        else if (!strcmp(argv[i], "--bmp") && i + 1 < argc) bmp = argv[++i];
        else if (!strcmp(argv[i], "--text") && i + 1 < argc) txt = argv[++i];
        else if (!strcmp(argv[i], "--type") && i + 1 < argc) type = argv[++i];
        else if (!strcmp(argv[i], "--seconds") && i + 1 < argc) seconds = atoi(argv[++i]);
        else {
            fprintf(stderr, "usage: nano_view [--socket PATH] [--scale S] [--headless] [--bmp FILE] [--text FILE] [--type TEXT] [--seconds N]\n");
            return 2;
        }
    }
    if (!link_open(path))
        return 1;
    keys_reset();
    if (headless) {
        surface = SDL_CreateSurface(VIEW_W, VIEW_H, SDL_PIXELFORMAT_XRGB8888);
        if (surface)
            renderer = SDL_CreateSoftwareRenderer(surface);
    } else {
        if (!SDL_Init(SDL_INIT_VIDEO)) {
            fprintf(stderr, "nano_view: SDL_Init failed: %s\n", SDL_GetError());
            return 1;
        }
        window = SDL_CreateWindow("PC-1500", (int)(VIEW_W * scale), (int)(VIEW_H * scale), SDL_WINDOW_RESIZABLE);
        if (window) {
            /* top left of the screen, the CE-150 window of nano_paper goes to its right (or below it) */
            SDL_Rect u;
            if (SDL_GetDisplayUsableBounds(SDL_GetPrimaryDisplay(), &u))
                SDL_SetWindowPosition(window, u.x + 10, u.y + 10);
            renderer = SDL_CreateRenderer(window, NULL);
        }
        if (renderer) {
            SDL_SetRenderLogicalPresentation(renderer, VIEW_W, VIEW_H, SDL_LOGICAL_PRESENTATION_LETTERBOX);
            SDL_SetTextInputArea(window, NULL, 0);
            SDL_StartTextInput(window);
            SDL_AddEventWatch(resize_watch, NULL);
        }
    }
    if (!renderer) {
        fprintf(stderr, "nano_view: no window: %s\n", SDL_GetError());
        return 1;
    }

    bool quit = false, typed = false, dirty = true;
    Uint64 start = SDL_GetTicks(), last_bmp = 0;
    uint8_t shown[DISP_RAM];
    uint64_t keys_shown = ~0ULL;
    int on_shown = -1;
    memset(shown, 0, sizeof shown);
    while (!quit) {
        Uint64 now = SDL_GetTicks();
        if (!link_poll()) {
            fprintf(stderr, "nano_view: the daemon closed the socket\n");
            break;
        }
        if (have_display && type && !typed) {
            typed = true;
            type_text(type);
        }
        SDL_Event ev;
        while (SDL_PollEvent(&ev)) {
            switch (ev.type) {
                case SDL_EVENT_QUIT:
                case SDL_EVENT_WINDOW_CLOSE_REQUESTED: quit = true; break;
                case SDL_EVENT_TEXT_INPUT: handle_text(ev.text.text); break;
                case SDL_EVENT_KEY_DOWN: handle_key_down(&ev.key); break;
                case SDL_EVENT_KEY_UP: handle_key_up(&ev.key); break;
                case SDL_EVENT_MOUSE_BUTTON_DOWN:
                    if (ev.button.button == SDL_BUTTON_LEFT) {
                        SDL_ConvertEventToRenderCoordinates(renderer, &ev);
                        mouse_key = view_key_at(ev.button.x, ev.button.y);
                        if (mouse_key == VIEW_KEY_ON) on_press();
                        else if (mouse_key >= 0) tap_code(mouse_key);
                    }
                    break;
                case SDL_EVENT_MOUSE_BUTTON_UP:
                    if (ev.button.button == SDL_BUTTON_LEFT) {
                        if (mouse_key == VIEW_KEY_ON && !f12_is_on) on_release();
                        mouse_key = VIEW_KEY_NONE;
                    }
                    break;
                default: break;
            }
        }
        tap_step(now);
        on_step(now);
        uint64_t held = keys_held();
        int on = keys_on();
        if (memcmp(shown, display, DISP_RAM) || held != keys_shown || on != on_shown)
            dirty = true;
        if (redraw_now) {
            redraw_now = false;
            dirty = true;
        }
        if (dirty) {
            draw();
            SDL_RenderPresent(renderer);
            memcpy(shown, display, DISP_RAM);
            keys_shown = held;
            on_shown = on;
            dirty = false;
        }
        if (bmp && now - last_bmp >= 1000) {
            last_bmp = now;
            save_bmp(bmp);
        }
        if (seconds && now - start >= (Uint64)seconds * 1000)
            quit = true;
        SDL_Delay(5);
    }
    draw();
    if (bmp)
        save_bmp(bmp);
    if (txt)
        write_text(txt);
    return 0;
}

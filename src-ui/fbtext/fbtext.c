#include <fcntl.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <linux/fb.h>
#include <linux/input.h>
#include <sys/sysmacros.h>
#include <sys/utsname.h>
#include <dirent.h>
#include <strings.h>
#include <signal.h>
#include <sys/wait.h>
#include <sys/resource.h>
#include <sys/syscall.h>
#ifdef FB_HOST
#include "fbhost.h"   /* host render harness (test/): path redirection, fake fb, stubs */
#endif
#include "font8x16.h"
#define STBTT_STATIC
#define STB_TRUETYPE_IMPLEMENTATION
#include "stb_truetype.h"
#include "inter.h"
#define NPAGES 3
#define TOUCH_DEV "/dev/input/event1"          /* 3.18 only; mainline finds the touch screen by name */
#define TOUCH_NAME "Goodix Capacitive TouchScreen"
/* Kernel flavour (M6): 3.18 (downstream) vs mainline 7.x. Paths and pixel format differ. */
static int g_mainline;                          /* 0 = 3.x, 1 = mainline */
static const char *ps_dir = "/sys/class/power_supply/battery";
static const char *bl_path = "/sys/class/leds/lcd-backlight/brightness";
static int bl_min = 0;                          /* mainline: lowest non-zero level that still looks lit */
static unsigned sh_r = 0, sh_g = 8, sh_b = 16;  /* channel shifts; mainline takes them from the fb */
/* 3.18 panel shows R and B swapped: pass colours as RGB. Mainline (msmdrmfb, XRGB8888) uses the fb's offsets. */
static inline uint32_t col_rgb(unsigned r, unsigned g, unsigned b) {
    if (!g_mainline) return b << 16 | g << 8 | r;
    return r << sh_r | g << sh_g | b << sh_b;
}
#define COL(r,g,b) col_rgb((r),(g),(b))
#define BLACK COL(0,0,0)
/* v3.2 design tokens (ux/v3.2-serfraedingur.txt 1.1) */
#define CARD_BG    COL(14,17,21)
#define BTN_BG     COL(22,27,35)
#define BTN_EDGE   COL(54,64,76)
#define BAR_TRACK  COL(30,36,43)
#define CARD_EDGE  COL(34,40,48)
#define T_PRIMARY  COL(244,241,234)
#define T_SECOND   COL(140,194,240)
#define ACC_AMBER  COL(232,168,56)
#define ST_OK      COL(52,199,89)
#define ST_ERR     COL(255,69,58)
#define TXT   COL(235,225,205)
#define DIM   COL(126,182,230)   /* secondary text: soft light blue */
#define TEL   COL(122,162,200)   /* telemetry lines when fine */
#define AMB   COL(255,176,0)
#define GRN   COL(0,200,64)
#define RED   COL(255,48,48)
#define GRY   COL(120,120,120)
#define EDGE  COL(51,51,51)
#define EDGE_AMB COL(85,68,34)
#define TILE_W 336
#define TILE_H 150
static const int TX[2] = {12, 372};
static const int TY[3] = {314, 476, 638};   /* v3.2 2c: room for the uplink strip */
#define BTNS_Y 800
static int portal_state(void);
static int qr_visible(void);
static int wrap_text(int x, int y, const char *t, int w, uint32_t fg, uint32_t bg);
static void draw_arrive(void); static void arrive_tap(int x, int y); static void draw_webqr(void);   /* arrive.h, webqr */
static int doom_available(void); static void launch_doom(void); static int duke_available(void); static void launch_duke(void); static int cpc_available(void); static void cpc_scan(void); static void launch_cpc(int i);
static char cpc_names[8][96]; static int cpc_n;   /* cpc game list (below) */
static int dream_available(void); static void launch_dream(void); static int dream_auto_on(void); static void dream_auto_toggle(void);   /* Draumahamur (below) */
 static const char *game_msg; static long long game_msg_until;   /* doom (below) */
/* Icelandic accusative of a network name ("tengdur við Brekkuhjalla"), from /etc/fall.sh; cached, since
   screens redraw often and the name rarely changes */
static const char *fall_acc(const char *n) {
    static char in[96], out[128];
    if (!strcmp(n, in) && out[0]) return out;
    snprintf(in, sizeof in, "%s", n); snprintf(out, sizeof out, "%s", n);
    char safe[96], cmd[160]; int j = 0;
    for (const char *p = n; *p && j < 94; p++) if (*p != '\'' && *p != '\\') safe[j++] = *p;
    safe[j] = 0;
    snprintf(cmd, sizeof cmd, "/bin/sh /etc/fall.sh acc '%s'", safe);
    FILE *f = popen(cmd, "r");
    if (f) { if (fgets(out, sizeof out, f)) out[strcspn(out, "\n")] = 0; else snprintf(out, sizeof out, "%s", n); pclose(f); }
    return out;
}
static int vpn_error(void);
static int vpn_block(void);
static void button(int x, int y, int w, int h, const char *label, int scale, int hl);
static void enter_night(void);
static void kb_done(void);
#define BTN_H 120
static uint8_t *p; static uint8_t *pb; static struct fb_fix_screeninfo f; static struct fb_var_screeninfo v;
static int cur_page = 0;
static int detail = -1;
static int flash_idx = -1;
static long long awake_until = 0;
static long long last_touch = 0;
static int forced_off = 0;          /* three presses of volume up: screen off until the next touch */   /* screen goes dark after 25 min without a touch (any time of day) */
#define IDLE_OFF_MS (25LL * 60 * 1000)
static int screen_off = 0;
static long long pw_hold_at;   /* 9 Dec: power key down since (0 = up); the confirm screen opens WHILE it is held */
static int pw_hold_fired;     /* the hold already opened the confirm screen: its release does nothing */
#define PW_HOLD_MS 2000
static void pw_confirm_open(long long t);
static long long pw_confirm_until;   /* "Strjúktu til að slökkva" is showing (hold power 2 s) */
/* lock screen (v3.2 1.4 / 3.2): no PIN, only against pocket and bedside touches */
#define LOCK_IDLE_MS (2LL * 60 * 1000)
#define LK_X 64
#define LK_Y 1140
#define LK_W 592
#define LK_H 84
static int locked = 0, lock_drag = 0, lock_track = 0;
static long long lock_hint_until = 0;
/* nightstand (v3.2 3.3): very dim, big grey clock; only a warning brightens itself */
#define NIGHT_IDLE_MS (10LL * 60 * 1000)
#define NIGHT_BL 12
static int night_mode = 0;
static int swallow = 0;     /* rest of a touch that woke the screen */
/* night: 00:30-07:00 local time (offset from /run/localtz.txt, else Iceland = UTC) */
static int is_night(void) {
    long off = 0; FILE *fp = fopen("/run/localtz.txt", "r");
    if (fp) { char z[64]; if (fscanf(fp, "%63s %ld", z, &off) != 2) off = 0; fclose(fp); }
    time_t t = time(NULL);
    if (t < 1700000000) return 0;            /* clock not set yet */
    long m = (long)(((t + off) % 86400 + 86400) % 86400) / 60;
    return m >= 30 && m < 7 * 60;
}
/* 29 Nov: the nightstand comes on by itself only in the evening and night (22-08 local), not by day */
static int is_evening(void) {
    long off = 0; FILE *fp = fopen("/run/localtz.txt", "r");
    if (fp) { char z[64]; if (fscanf(fp, "%63s %ld", z, &off) != 2) off = 0; fclose(fp); }
    time_t t = time(NULL); if (t < 1700000000) return 0;
    long m = (long)(((t + off) % 86400 + 86400) % 86400) / 60;
    return m >= 22 * 60 || m < 8 * 60;
}
static long long flash_until = 0;
static int page = 0, dim = 0, fbfd = -1;
static int cur_x, cur_y, start_x, start_y, down, redraw_flag;
static long long start_ms, last_tap_ms = -10000;
static long last_sec = -1;
static long long now_ms(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1000LL + t.tv_nsec / 1000000; }

/* decode one UTF-8 codepoint; codepoints above 0xFF become '?' (font is Latin-1) */
static int next_cp(const unsigned char **s) {
    const unsigned char *q = *s; int cp;
    if (!*q) return 0;
    if (*q < 0x80) { cp = *q; *s = q + 1; }
    else if ((*q & 0xE0) == 0xC0 && q[1]) { cp = ((q[0] & 0x1F) << 6) | (q[1] & 0x3F); *s = q + 2; }
    else if ((*q & 0xF0) == 0xE0 && q[1] && q[2]) { cp = ((q[0] & 0x0F) << 12) | ((q[1] & 0x3F) << 6) | (q[2] & 0x3F); *s = q + 3; }
    else { cp = '?'; *s = q + 1; }
    if (cp == 0x2026) return 0x85;              /* … has its own glyph in the C1 slot 0x85 */
    return cp > 0xFF ? '?' : cp;
}
static void glyph_bm(int x, int y, int cp, int scale, uint32_t fg, uint32_t bg) {
    for (int r = 0; r < 16; r++) {
        unsigned char bits = font8x16[cp * 16 + r];
        for (int sy = 0; sy < scale; sy++) {
            uint32_t *row = (uint32_t *)(pb + (y + r * scale + sy) * f.line_length);
            for (int col = 0; col < 8; col++) {
                uint32_t px = (bits & (0x80 >> col)) ? fg : bg;
                for (int sx = 0; sx < scale; sx++) row[x + col * scale + sx] = px;
            }
        }
    }
}
/* count how many glyphs fit in maxpx; returns codepoints array length; truncates with ".." if needed */
static int fit_text_bm(const char *str, int scale, int maxpx, int *out, int outmax) {
    int cps[256], n = 0;
    const unsigned char *s = (const unsigned char *)str;
    while (n < 255) { int cp = next_cp(&s); if (!cp) break; cps[n++] = cp; }
    int cw = 8 * scale, maxc = maxpx / cw;
    int m = 0;
    if (n <= maxc) { for (int i = 0; i < n && m < outmax; i++) out[m++] = cps[i]; return m; }
    int keep = maxc - 1; if (keep < 0) keep = 0;
    for (int i = keep; i > keep - 6 && i > 0; i--) if (cps[i] == ' ') { keep = i; break; }   /* prefer a word break */
    while (keep > 0 && (cps[keep - 1] == ' ' || cps[keep - 1] == 0xB7)) keep--;            /* no dangling space or · */
    for (int i = 0; i < keep && m < outmax; i++) out[m++] = cps[i];
    if (m < outmax) out[m++] = 0x85;
    return m;
}
static void rect(int x, int y, int w, int h, uint32_t c) {
    for (int yy = y; yy < y + h; yy++) {
        uint32_t *row = (uint32_t *)(pb + yy * f.line_length);
        for (int xx = x; xx < x + w; xx++) row[xx] = c;
    }
}
/* ---- anti-aliased TrueType text (26 Nov): Inter Regular/SemiBold via stb_truetype, Latin-1 subset ----
 * Same interface as the old 8x16 bitmap font: "scale" picks the size (scale 2 = 28 px em, about the old
 * 16x32 cell), y is the top of a 16*scale cell and the capitals are centred in it, so button labels
 * sit on a centred baseline. Kerning from a table made from Inter's GPOS, digits all as wide as the
 * widest (tabular, numbers do not jump), "..." placed by measured width. Bitmap font is the fallback. */
static stbtt_fontinfo ttf[2];
static int ttf_ok = -1, text_bold;
typedef struct { unsigned char *bm; short w, h, xo, yo; float adv; char done; } TG;
static TG tg[2][6][256];
static float dig_adv[2][6];
static int ttf_init(void) {
    if (ttf_ok < 0) ttf_ok = stbtt_InitFont(&ttf[0], inter_regular_ttf, 0) && stbtt_InitFont(&ttf[1], inter_semibold_ttf, 0);
    return ttf_ok;
}
static int em_px(int si) { return si <= 1 ? 15 : si == 5 ? 150 : si * 14; }   /* 5: the lock screen clock only (scale 10) */
static int sidx(int scale) { return scale >= 10 ? 5 : scale < 1 ? 1 : scale > 4 ? 4 : scale; }
static int wsel(int scale) { return text_bold || scale >= 3; }
static float tsc(int b, int si) { return stbtt_ScaleForMappingEmToPixels(&ttf[b], (float)em_px(si)); }
static TG *tglyph(int b, int si, int cp) {
    TG *g = &tg[b][si][cp & 255];
    if (!g->done) {
        float sc = tsc(b, si); int adv, lsb, w, h, xo, yo, u = (cp == 0x85) ? 0x2026 : cp;
        stbtt_GetCodepointHMetrics(&ttf[b], u, &adv, &lsb);
        g->bm = stbtt_GetCodepointBitmap(&ttf[b], sc, sc, u, &w, &h, &xo, &yo);
        g->w = w; g->h = h; g->xo = xo; g->yo = yo; g->adv = adv * sc; g->done = 1;
    }
    return g;
}
static float digit_adv(int b, int si) {
    if (dig_adv[b][si] == 0) for (int c = '0'; c <= '9'; c++) { float a = tglyph(b, si, c)->adv; if (a > dig_adv[b][si]) dig_adv[b][si] = a; }
    return dig_adv[b][si];
}
static float cp_adv(int b, int si, int cp) { return (cp >= '0' && cp <= '9') ? digit_adv(b, si) : tglyph(b, si, cp)->adv; }
static float kern_px(int b, int si, int a, int c) {
    if (a == 0x85 || c == 0x85 || (a >= '0' && a <= '9') || (c >= '0' && c <= '9')) return 0;
    const short (*k)[3] = b ? inter_semibold_kern : inter_regular_kern;
    int lo = 0, hi = (b ? INTER_SEMIBOLD_NKERN : INTER_REGULAR_NKERN) - 1;
    while (lo <= hi) { int m = (lo + hi) / 2; int d = k[m][0] != a ? k[m][0] - a : k[m][1] - c;
        if (!d) return k[m][2] * tsc(b, si); if (d < 0) lo = m + 1; else hi = m - 1; }
    return 0;
}
static float run_w(int b, int si, const int *cps, int n) {
    float w = 0; for (int i = 0; i < n; i++) w += cp_adv(b, si, cps[i]) + (i + 1 < n ? kern_px(b, si, cps[i], cps[i + 1]) : 0);
    return w;
}
static int fit_text(const char *str, int scale, int maxpx, int *out, int outmax) {
    if (!ttf_init()) return fit_text_bm(str, scale, maxpx, out, outmax);
    int cps[256], n = 0, b = wsel(scale), si = sidx(scale);
    const unsigned char *s = (const unsigned char *)str;
    while (n < 255) { int cp = next_cp(&s); if (!cp) break; cps[n++] = cp; }
    int m = 0;
    if (run_w(b, si, cps, n) <= maxpx) { for (int i = 0; i < n && m < outmax; i++) out[m++] = cps[i]; return m; }
    float ell = cp_adv(b, si, 0x85); int keep = n;
    while (keep > 0 && run_w(b, si, cps, keep) + ell > maxpx) keep--;
    for (int i = keep; i > keep - 6 && i > 0; i--) if (cps[i] == ' ') { keep = i; break; }   /* prefer a word break */
    while (keep > 0 && (cps[keep - 1] == ' ' || cps[keep - 1] == 0xB7)) keep--;            /* no dangling space or · */
    for (int i = 0; i < keep && m < outmax; i++) out[m++] = cps[i];
    if (m < outmax) out[m++] = 0x85;
    return m;
}
static void blend_glyph(TG *g, int gx, int gy, uint32_t fg) {
    for (int r = 0; r < g->h; r++) {
        int yy = gy + r; if (yy < 0 || yy >= (int)v.yres) continue;
        uint32_t *row = (uint32_t *)(pb + yy * f.line_length);
        for (int c = 0; c < g->w; c++) {
            int xx = gx + c, a = g->bm[r * g->w + c]; if (!a || xx < 0 || xx >= (int)v.xres) continue;
            if (a == 255) { row[xx] = fg; continue; }
            uint32_t d = row[xx], o = 0;
            for (int sh = 0; sh < 32; sh += 8) { int fc = (fg >> sh) & 255, dc = (d >> sh) & 255; o |= (uint32_t)((fc * a + dc * (255 - a) + 127) / 255) << sh; }
            row[xx] = o;
        }
    }
}
static void draw_cps(int x, int y, const int *cps, int m, int scale, uint32_t fg, uint32_t bg) {
    int b = wsel(scale), si = sidx(scale), H = 16 * scale;
    int w = (int)(run_w(b, si, cps, m) + 1.5f); if (x + w > (int)v.xres) w = (int)v.xres - x;
    if (w > 0) rect(x, y, w, H, bg);
    int base = y + H / 2 + (int)(em_px(si) * 0.727f / 2 + 0.5f);   /* Inter cap height = 0.727 em */
    float pen = x;
    for (int i = 0; i < m; i++) {
        TG *g = tglyph(b, si, cps[i]); float a = cp_adv(b, si, cps[i]);
        int gx = (int)(pen + (a - g->adv) / 2 + 0.5f) + g->xo;   /* digits centred in their tabular cell */
        if (g->bm) blend_glyph(g, gx, base + g->yo, fg);
        pen += a + (i + 1 < m ? kern_px(b, si, cps[i], cps[i + 1]) : 0);
    }
}
static int text_w(const char *str, int scale) {
    int cps[256], m = fit_text(str, scale, 1 << 30, cps, 256);
    if (!ttf_init()) return m * 8 * scale;
    return (int)(run_w(wsel(scale), sidx(scale), cps, m) + 0.999f);
}
static void text_fit(int x, int y, const char *str, int scale, int maxpx, uint32_t fg, uint32_t bg) {
    int cps[256]; int m = fit_text(str, scale, maxpx, cps, 256);
    if (!ttf_init()) { for (int i = 0; i < m; i++) glyph_bm(x + i * 8 * scale, y, cps[i], scale, fg, bg); return; }
    draw_cps(x, y, cps, m, scale, fg, bg);
}
static void text_trans(int x, int y, const char *str, int scale, int maxpx, uint32_t fg) {
    int cps[256]; int m = fit_text(str, scale, maxpx, cps, 256);
    if (!ttf_init()) { for (int i = 0; i < m; i++) glyph_bm(x + i * 8 * scale, y, cps[i], scale, fg, BLACK); return; }
    int b = wsel(scale), si = sidx(scale), H = 16 * scale;
    int base = y + H / 2 + (int)(em_px(si) * 0.727f / 2 + 0.5f);
    float pen = (float)x;
    for (int i = 0; i < m; i++) {
        TG *g = tglyph(b, si, cps[i]); float a = cp_adv(b, si, cps[i]);
        int gx = (int)(pen + (a - g->adv) / 2 + 0.5f) + g->xo;
        if (g->bm) blend_glyph(g, gx, base + g->yo, fg);
        pen += a + (i + 1 < m ? kern_px(b, si, cps[i], cps[i + 1]) : 0);
    }
}
/* one character centred in the old 8*scale x 16*scale cell (keyboard keys, password dots) */
static void glyph(int x, int y, int cp, int scale, uint32_t fg, uint32_t bg) {
    if (!ttf_init()) { glyph_bm(x, y, cp, scale, fg, bg); return; }
    int b = wsel(scale), si = sidx(scale);
    rect(x, y, 8 * scale, 16 * scale, bg);
    float a = cp_adv(b, si, cp);
    draw_cps(x + (int)((8 * scale - a) / 2), y, &cp, 1, scale, fg, bg);
}
static void frame(int x, int y, int w, int h, uint32_t c) {
    rect(x, y, w, 1, c); rect(x, y + h - 1, w, 1, c); rect(x, y, 1, h, c); rect(x + w - 1, y, 1, h, c);
}
/* ---- anti-aliased rounded shapes, circles and strokes ---- */
static inline void px_blend(int x, int y, uint32_t fg, int a) {
    if (a <= 0 || x < 0 || y < 0 || x >= (int)v.xres || y >= (int)v.yres) return;
    uint32_t *p0 = (uint32_t *)(pb + y * f.line_length) + x;
    if (a >= 255) { *p0 = fg; return; }
    uint32_t d = *p0, o = 0;
    for (int sh = 0; sh < 32; sh += 8) {
        int fc = (fg >> sh) & 255, dc = (d >> sh) & 255;
        o |= (uint32_t)((fc * a + dc * (255 - a) + 127) / 255) << sh;
    }
    *p0 = o;
}
static inline void px_blend2(int x, int y, uint32_t fill, float af, uint32_t edge, float ae) {
    if ((af <= 0.0f && ae <= 0.0f) || x < 0 || y < 0 || x >= (int)v.xres || y >= (int)v.yres) return;
    uint32_t *p0 = (uint32_t *)(pb + y * f.line_length) + x;
    if (af >= 1.0f) { *p0 = fill; return; }
    float ab = 1.0f - af - ae; if (ab < 0.0f) ab = 0.0f;
    uint32_t d = *p0, o = 0;
    for (int sh = 0; sh < 32; sh += 8) {
        int fc = (fill >> sh) & 255, ec = (edge >> sh) & 255, dc = (d >> sh) & 255;
        int c = (int)(fc * af + ec * ae + dc * ab + 0.5f);
        if (c > 255) c = 255;
        o |= (uint32_t)c << sh;
    }
    *p0 = o;
}
static void circle_aaf(float cx, float cy, float r, uint32_t col) {
    int x0 = (int)floorf(cx - r - 1.0f), x1 = (int)ceilf(cx + r + 1.0f);
    int y0 = (int)floorf(cy - r - 1.0f), y1 = (int)ceilf(cy + r + 1.0f);
    for (int py = y0; py <= y1; py++) {
        float dy = (float)py - cy;
        for (int px = x0; px <= x1; px++) {
            float dx = (float)px - cx;
            float cov = r + 0.5f - sqrtf(dx * dx + dy * dy);
            if (cov > 0.0f) px_blend(px, py, col, cov >= 1.0f ? 255 : (int)(cov * 255.0f + 0.5f));
        }
    }
}
static void circle_aa(int cx, int cy, int r, uint32_t col) { circle_aaf((float)cx, (float)cy, (float)r, col); }
static void dot_aa(int x, int y, int d, uint32_t col) { circle_aaf(x + (d - 1) * 0.5f, y + (d - 1) * 0.5f, d * 0.5f, col); }
static void ellipse_aa(float cx, float cy, float rx, float ry, uint32_t col) {
    if (rx <= 0.5f || ry <= 0.5f) return;
    int x0 = (int)floorf(cx - rx - 1.0f), x1 = (int)ceilf(cx + rx + 1.0f);
    int y0 = (int)floorf(cy - ry - 1.0f), y1 = (int)ceilf(cy + ry + 1.0f);
    float s = rx < ry ? rx : ry;
    for (int py = y0; py <= y1; py++) {
        float ny = ((float)py - cy) / ry;
        for (int px = x0; px <= x1; px++) {
            float nx = ((float)px - cx) / rx;
            float cov = (1.0f - sqrtf(nx * nx + ny * ny)) * s + 0.5f;
            if (cov > 0.0f) px_blend(px, py, col, cov >= 1.0f ? 255 : (int)(cov * 255.0f + 0.5f));
        }
    }
}
static void ring_aa(float cx, float cy, float rx, float ry, float thick, uint32_t col) {
    if (rx <= 0.5f || ry <= 0.5f) return;
    float hr = thick * 0.5f;
    int x0 = (int)floorf(cx - rx - hr - 1.0f), x1 = (int)ceilf(cx + rx + hr + 1.0f);
    int y0 = (int)floorf(cy - ry - hr - 1.0f), y1 = (int)ceilf(cy + ry + hr + 1.0f);
    for (int py = y0; py <= y1; py++) {
        float dy = (float)py - cy, ny = dy / ry;
        for (int px = x0; px <= x1; px++) {
            float dx = (float)px - cx, nx = dx / rx;
            float k = sqrtf(nx * nx + ny * ny);
            if (k < 0.001f) continue;
            float gx = nx / rx, gy = ny / ry, gn = sqrtf(gx * gx + gy * gy);
            float dist = fabsf(k - 1.0f) / (gn > 0.0001f ? gn : 1.0f);
            float cov = hr + 0.5f - dist;
            if (cov > 0.0f) px_blend(px, py, col, cov >= 1.0f ? 255 : (int)(cov * 255.0f + 0.5f));
        }
    }
}
static void line_aa(float x0, float y0, float x1, float y1, float thick, uint32_t col) {
    float vx = x1 - x0, vy = y1 - y0, l2 = vx * vx + vy * vy, hr = thick * 0.5f;
    int bx0 = (int)floorf((x0 < x1 ? x0 : x1) - hr - 1.0f), bx1 = (int)ceilf((x0 > x1 ? x0 : x1) + hr + 1.0f);
    int by0 = (int)floorf((y0 < y1 ? y0 : y1) - hr - 1.0f), by1 = (int)ceilf((y0 > y1 ? y0 : y1) + hr + 1.0f);
    for (int py = by0; py <= by1; py++) {
        for (int px = bx0; px <= bx1; px++) {
            float t = l2 > 0.0001f ? (((float)px - x0) * vx + ((float)py - y0) * vy) / l2 : 0.0f;
            if (t < 0.0f) t = 0.0f; else if (t > 1.0f) t = 1.0f;
            float dx = (float)px - (x0 + t * vx), dy = (float)py - (y0 + t * vy);
            float cov = hr + 0.5f - sqrtf(dx * dx + dy * dy);
            if (cov > 0.0f) px_blend(px, py, col, cov >= 1.0f ? 255 : (int)(cov * 255.0f + 0.5f));
        }
    }
}
static void draw_chevron(int cx, int cy, int sz, int dir, uint32_t col) {
    float dx = (float)sz * 0.62f * (dir >= 0 ? 1.0f : -1.0f), dy = (float)sz;
    float x0 = (float)cx - dx * 0.5f, x1 = (float)cx + dx * 0.5f;
    line_aa(x0, (float)cy - dy, x1, (float)cy, 2.4f, col);
    line_aa(x1, (float)cy, x0, (float)cy + dy, 2.4f, col);
}
static void rrect(int x, int y, int w, int h, int r, uint32_t fill, uint32_t edge, int bw) {
    if (w <= 0 || h <= 0) return;
    if (r < 0) r = 0;
    if (r > w / 2) r = w / 2;
    if (r > h / 2) r = h / 2;
    if (r == 0) {
        rect(x, y, w, h, fill);
        for (int i = 0; i < bw; i++) frame(x + i, y + i, w - 2 * i, h - 2 * i, edge);
        return;
    }
    int cw = w - 2 * r, ch = h - 2 * r;
    if (ch > 0 && w - 2 * bw > 0) rect(x + bw, y + r, w - 2 * bw, ch, fill);
    if (cw > 0 && r - bw > 0) {
        rect(x + r, y + bw, cw, r - bw, fill);
        rect(x + r, y + h - r, cw, r - bw, fill);
    }
    if (bw > 0) {
        if (cw > 0) { rect(x + r, y, cw, bw, edge); rect(x + r, y + h - bw, cw, bw, edge); }
        if (ch > 0) { rect(x, y + r, bw, ch, edge); rect(x + w - bw, y + r, bw, ch, edge); }
    }
    float ro = (float)r, ri = bw > 0 ? ro - (float)bw : ro;
    float cx[2] = { (float)(x + r) - 0.5f, (float)(x + w - r) - 0.5f };
    float cy[2] = { (float)(y + r) - 0.5f, (float)(y + h - r) - 0.5f };
    int sx[2] = { x, x + w - r };
    int sy[2] = { y, y + h - r };
    for (int ci = 0; ci < 2; ci++) for (int cj = 0; cj < 2; cj++) {
        for (int py = sy[cj]; py < sy[cj] + r; py++) {
            float dy = (float)py - cy[cj];
            for (int px = sx[ci]; px < sx[ci] + r; px++) {
                float dx = (float)px - cx[ci];
                float d = sqrtf(dx * dx + dy * dy);
                float a_out = ro + 0.5f - d;
                if (a_out <= 0.0f) continue;
                if (a_out > 1.0f) a_out = 1.0f;
                if (bw <= 0) { px_blend(px, py, fill, (int)(a_out * 255.0f + 0.5f)); continue; }
                float a_in = ri + 0.5f - d;
                if (a_in < 0.0f) a_in = 0.0f; else if (a_in > 1.0f) a_in = 1.0f;
                px_blend2(px, py, fill, a_in, edge, a_out - a_in);
            }
        }
    }
}
static void clear_screen(void) { rect(0, 0, v.xres, v.yres, BLACK); }
static int read_int(const char *path, int dflt) {
    FILE *fp = fopen(path, "r"); int n = dflt;
    if (fp) { if (fscanf(fp, "%d", &n) != 1) n = dflt; fclose(fp); }
    return n;
}
static void read_str(const char *path, char *out, int outmax) {
    FILE *fp = fopen(path, "r"); out[0] = 0;
    if (fp) { if (fgets(out, outmax, fp)) out[strcspn(out, "\r\n")] = 0; fclose(fp); }
}
/* shared data file written by status.sh every 5 s; the web page reads the same file */
static int env_get(const char *key, char *out, int outmax) {
    FILE *fp = fopen("/run/status.env", "r"); char line[160]; size_t kl = strlen(key); int ok = 0;
    out[0] = 0;
    if (!fp) return 0;
    while (!ok && fgets(line, sizeof line, fp))
        if (strncmp(line, key, kl) == 0 && line[kl] == '=') { snprintf(out, outmax, "%s", line + kl + 1); out[strcspn(out, "\r\n")] = 0; ok = 1; }
    fclose(fp); return ok;
}
static void draw_battery(void) {
    char cs[16], st[32]; int cap;
    if (env_get("BATT_CAP", cs, sizeof cs) && cs[0] != '?' && env_get("BATT_ST", st, sizeof st)) cap = atoi(cs);
    else { char pp[160]; snprintf(pp, sizeof pp, "%s/capacity", ps_dir); cap = read_int(pp, -1); snprintf(pp, sizeof pp, "%s/status", ps_dir); read_str(pp, st, sizeof st); }
    int charging = strcmp(st, "Charging") == 0;
    /* 65 % is the charge ceiling (charge control), so 65 % shows as a full icon */
    int x = 642, y = 28, w = 56, h = 28;
    uint32_t col = cap < 0 ? T_SECOND : (cap <= 10) ? ST_ERR : (cap <= 20) ? ACC_AMBER : ST_OK;   /* 8 Dec: unknown = grey */
    rect(520, 20, 200, 118, BLACK);
    rrect(x, y, w, h, 5, BLACK, col, 2);
    rrect(x + w, y + h / 4, 4, h / 2, 2, col, col, 0);
    if (cap >= 0) {
        int lvl = cap >= 65 ? 100 : cap * 100 / 65;
        int fill = (w - 8) * lvl / 100;
        if (fill > 0) rrect(x + 4, y + 4, fill, h - 8, 2, col, col, 0);
    }
    if (charging) text_fit(x + w / 2 - 8, y + h / 2 - 8, "+", 1, 16, BLACK, col);
    char lbl[32];
    if (cap < 0) snprintf(lbl, sizeof lbl, "--%%");
    else if (charging) snprintf(lbl, sizeof lbl, "%d%% hleðst", cap);
    else snprintf(lbl, sizeof lbl, "%d%%", cap);
    int tw = text_w(lbl, 2); if (tw > 190) tw = 190;
    text_fit(704 - tw, y + h + 6, lbl, 2, 190, col, BLACK);
    const char *cap_t = access("/etc/charge-full", F_OK) == 0 ? "Ferð: 100%" : "Hámark 65%";
    tw = text_w(cap_t, 2); if (tw > 190) tw = 190;
    text_fit(704 - tw, y + h + 40, cap_t, 2, 190, T_SECOND, BLACK);
}
/* dual time (v3.2 1.3): local offset from /run/localtz.txt ("Zone seconds", set by the web page's browser);
 * Iceland is UTC all year, so any other offset means we are abroad */
static long tz_off(char *city, int max) {
    long off = 0; char z[64] = ""; FILE *fp = fopen("/run/localtz.txt", "r");
    if (fp) { if (fscanf(fp, "%63s %ld", z, &off) != 2) off = 0; fclose(fp); }
    if (city) { const char *c = strrchr(z, '/'); snprintf(city, max, "%s", c ? c + 1 : z); for (char *q = city; *q; q++) if (*q == '_') *q = ' '; }
    return off;
}
static struct tm *local_tm(void) { time_t t = time(NULL) + tz_off(NULL, 0); return gmtime(&t); }
static void draw_clock(void) {
    char line[128], city[48];
    long off = tz_off(city, sizeof city); time_t tt = time(NULL), lt = tt + off; struct tm u = *gmtime(&lt);
    rect(16, 16, 688, 116, BLACK);
    snprintf(line, sizeof line, "%02d:%02d:%02d", u.tm_hour, u.tm_min, u.tm_sec);
    text_fit(24, 24, line, 5, 520, TXT, BLACK);
    if (off) {   /* abroad: Iceland time as a pill next to the local clock */
        struct tm *ic = gmtime(&tt); snprintf(line, sizeof line, "Ísland %02d:%02d", ic->tm_hour, ic->tm_min);
        int w = text_w(line, 2); rrect(330, 36, w + 28, 44, 22, CARD_BG, CARD_EDGE, 1);
        text_fit(344, 42, line, 2, 180, T_SECOND, CARD_BG);
    }
    draw_battery();
}
static int cams_found(void) {
    FILE *fp = fopen("/run/netvakt.txt", "r"); int n = 0; char b[256];
    if (!fp) return 0;
    while (fgets(b, sizeof b, fp)) if (strncmp(b, "KAMERA", 6) == 0) n++;
    fclose(fp); return n;
}
static int ack_value(void) {
    FILE *fp = fopen("/run/netvakt.ack", "r"); int n = -1;
    if (fp) { if (fscanf(fp, "%d", &n) != 1) n = -1; fclose(fp); }
    return n;
}
/* 2 Dec: /run/flight-internal marks the router's own Wi-Fi restart (flight.sh on quiet): it is NOT the owner's airplane
   mode. flight_on() = the owner's airplane mode only; restart_on() = the router is restarting Wi-Fi right now. */
static int flight_on(void) { return access("/run/flight", F_OK) == 0 && access("/run/flight-internal", F_OK) != 0; }
static int restart_on(void) { return access("/run/flight", F_OK) == 0 && access("/run/flight-internal", F_OK) == 0; }
/* Ferdanet really on air: hostapd runs, ap0 is up and the LAST state line of /var/log/hostapd.log is AP-ENABLED (a failed
   start, e.g. a radar channel, leaves an older AP-ENABLED line above AP-DISABLED / "Failed to set beacon"). Same rule as
   status.sh and wifiwatch.sh. Cached for 2 s (draws are frequent). */
static int hostapd_running(void) {
    DIR *d = opendir("/proc"); struct dirent *e; char p[300], c[32]; int found = 0;
    while (d && !found && (e = readdir(d))) {
        if (e->d_name[0] < '1' || e->d_name[0] > '9') continue;
        snprintf(p, sizeof p, "/proc/%s/comm", e->d_name); read_str(p, c, sizeof c);
        if (!strcmp(c, "hostapd")) found = 1;
    }
    if (d) closedir(d);
    return found;
}
static int log_last_ap_state(void) {   /* 1 = last state line is AP-ENABLED, 0 = another or none */
    FILE *fp = fopen("/var/log/hostapd.log", "r"); static char b[262144]; int res = 0;   /* tail only: station lines can push the state line far from the end */
    if (!fp) return 0;
    if (fseek(fp, 0, SEEK_END) == 0) { long sz = ftell(fp); fseek(fp, sz > (long)sizeof b - 1 ? sz - ((long)sizeof b - 1) : 0, SEEK_SET); }
    size_t n = fread(b, 1, sizeof b - 1, fp); fclose(fp); b[n] = 0;
    static const char *key[] = { "AP-ENABLED", "AP-DISABLED", "nitialization failed", "Failed to set beacon" };
    const char *best = NULL; int bi = -1;
    for (int i = 0; i < 4; i++) { const char *q = b, *last = NULL; while ((q = strstr(q, key[i]))) { last = q; q++; }
                                  if (last && (!best || last > best)) { best = last; bi = i; } }
    res = bi == 0;
    return res;
}
static int ap_on_air(void) {
    static long long at; static int last;
    long long t = now_ms(); if (at && t - at < 2000) return last;
    char os[16] = ""; read_str("/sys/class/net/ap0/operstate", os, sizeof os);
    last = !strcmp(os, "up") && log_last_ap_state() && hostapd_running(); at = t;
    return last;
}
/* Ferdanet is down and the owner did not ask for it: not in the owner's airplane mode, not mid-restart, not during the
   first minutes after boot or a network change, and down for 20 s in a row (no alarm for a blip) */
static int ap_alarm(void) {
    static long long since; char bs[16] = "";
    if (ap_on_air() || flight_on() || restart_on()) { since = 0; return 0; }
    read_str("/run/wifi-state.txt", bs, sizeof bs);
    if (!strncmp(bs, "busy", 4)) { since = 0; return 0; }
    { double up = 0; FILE *fp = fopen("/proc/uptime", "r"); if (fp) { if (fscanf(fp, "%lf", &up) != 1) up = 0; fclose(fp); } if (up < 150) { since = 0; return 0; } }
    if (!since) since = now_ms();
    return now_ms() - since >= 20000;
}
static int ap_dfs_blocked(void) { return access("/run/ap-dfs-blocked", F_OK) == 0; }
/* what wifiwatch.sh really has planned for a Ferdanet that is down (/run/wifiwatch-ap.txt "kind|epoch") */
static void ap_plan_text(char *out, int max) {
    char b[64]; read_str("/run/wifiwatch-ap.txt", b, sizeof b); char *bar = strchr(b, '|');
    long left = bar ? atol(bar + 1) - (long)time(NULL) : 0;
    if (!strncmp(b, "reboot|", 7)) snprintf(out, max, "Síminn endurræsir sig núna");
    else if (!strncmp(b, "postponed|", 10)) snprintf(out, max, "Síminn endurræsir sig þegar leik eða vafra lýkur");
    else if (!strncmp(b, "retry|", 6)) { if (left > 30) snprintf(out, max, "Wi-Fi-vaktin reynir aftur eftir um %ld mín.", (left + 59) / 60);
                                          else snprintf(out, max, "Wi-Fi-vaktin er að reyna aftur"); }
    else if (access("/run/uplink-paused", F_OK) == 0) snprintf(out, max, "Ytra net í hvíld: ýttu á Endurræsa Wi-Fi");
    else snprintf(out, max, "Wi-Fi-vaktin endurræsir Wi-Fi innan nokkurra mínútna");
}
/* the self-test (selfcheck.sh) has a failed Ferdanet item: the Tengivakt page then offers "Endurræsa Wi-Fi" */
static int selfcheck_ap_failed(void) {
    FILE *fp = fopen("/run/selfcheck.txt", "r"); char l[160]; int hit = 0;
    while (fp && fgets(l, sizeof l, fp)) if (!strncmp(l, "fail|Ferdanet", 13) || !strncmp(l, "fail|DHCP", 9) || !strncmp(l, "fail|Forgangsr", 14)) hit = 1;
    if (fp) fclose(fp);
    return hit;
}
static int wifi_restart_offered(void) { return !flight_on() && !restart_on() && !ap_dfs_blocked() && (ap_alarm() || (selfcheck_ap_failed() && !ap_on_air())); }
static long long det_rst_armed;   /* second tap on "Endurræsa Wi-Fi" (Tengivakt page) within 5 s */
static void wifi_restart_now(void) { if (system("(/bin/sh /etc/ap-restart.sh 'Wi-Fi endurræst að beiðni eiganda' >/dev/null 2>&1 &)") == -1) {} }
static int banner_y(void) { return flight_on() ? 210 : 190; }
static int banner_visible(void) { int c = cams_found(); return c > 0 && ack_value() != c; }
static void draw_banner(void) {
    int c = cams_found(); char msg[96];
    snprintf(msg, sizeof msg, "Myndavél á netinu: %d (snerta til að fela)", c);
    int by = banner_y();
    rect(12, by, 696, 38, BLACK);
    frame(12, by, 696, 38, COL(255,48,48));
    text_fit(24, by + 3, msg, 2, 672, COL(255,48,48), BLACK);
}
static void set_ack(void) {
    FILE *fp = fopen("/run/netvakt.ack", "w"); int c = cams_found();
    if (fp) { fprintf(fp, "%d\n", c); fclose(fp); }
}
/* v2 (8 Dec): ONE connection state for every part of the screen (/run/fb-state.env by /etc/fb/state.sh) */
#include "ui_model.h"
static struct fbstate FS; static struct ui_view UV;
static void fs_refresh(void) { fbstate_load(&FS); ui_view_of(&FS, &UV); }
static uint32_t tone_col(int t) { return t == UI_OK ? ST_OK : t == UI_BAD ? ST_ERR : t == UI_WARN ? ACC_AMBER : T_SECOND; }
static void ui_do_action(int a);
#include "dashboard.h"
static void draw_dashboard(void) {
    char line[128];
    time_t tt = time(NULL); struct tm *u = gmtime(&tt);
    draw_clock();
    char gw[32]; if (!env_get("GW", gw, sizeof gw) || !gw[0]) snprintf(gw, sizeof gw, "192.168.43.1");
    static const char *wd[7] = { "Sun", "Mán", "Þri", "Mið", "Fim", "Fös", "Lau" };
    static const char *mo[12] = { "jan", "feb", "mar", "apr", "maí", "jún", "júl", "ágú", "sep", "okt", "nóv", "des" };
    { char city[48]; long off = tz_off(city, sizeof city); u = local_tm();
      if (off) snprintf(line, sizeof line, "%s %d. %s · Staðartími %s", wd[u->tm_wday], u->tm_mday, mo[u->tm_mon], city);
      else snprintf(line, sizeof line, "%s %d. %s · Ísland · %s", wd[u->tm_wday], u->tm_mday, mo[u->tm_mon], gw); }
    rect(16, 100, 500, 40, BLACK);
    text_fit(24, 104, line, 2, 490, T_SECOND, BLACK);
    draw_strip();
    draw_uplink();
    draw_tiles4();
    draw_bottom_bar();
    draw_vitals(VIT_Y);

}
static void set_bl_level(int lvl) {
    if (lvl > 0 && lvl < bl_min) lvl = bl_min;   /* mainline: below ~10 the panel looks off */
    FILE *fp = fopen(bl_path, "w");
    if (fp) { fprintf(fp, "%d\n", lvl); fclose(fp); }
}
/* 3 Dec: owner settings written under /etc must survive a power cut: keepalive.sh now runs the global sync only every 10 min,
   so fsync the file (if it still exists) and its directory right after the change. */
static void persist(const char *path) {
    int fd = open(path, O_RDONLY);
    if (fd >= 0) { fsync(fd); close(fd); }
    fd = open("/etc", O_RDONLY | O_DIRECTORY);
    if (fd >= 0) { fsync(fd); close(fd); }
}
static void set_backlight(int on) { set_bl_level(on ? 200 : 30); }   /* dim = 30; 200 not 255 saves power (28 Nov) */
/* text page with word wrap by measured width (688 px at scale 2), continuation lines indented */
static void text_page_wrap(const char *path, int maxy) {
    FILE *fp = fopen(path, "r");
    if (!fp) return;
    char line[512]; int y = 30;
    const int W = 688;
    while (fgets(line, sizeof line, fp) && y < maxy) {
        line[strcspn(line, "\r\n")] = 0;
        if (!line[0]) { y += 18; continue; }
        int lead = (int)strspn(line, " "); if (lead > 8) lead = 8;   /* keep the line's own indent */
        char out[256]; snprintf(out, sizeof out, "%.*s", lead, "        ");
        int nw = 0;   /* words on the current screen line */
        char *save = NULL, *w = strtok_r(line, " ", &save);
        while (w) {
            char cand[300]; snprintf(cand, sizeof cand, "%s%s%s", out, nw ? " " : "", w);
            if (nw && text_w(cand, 2) > W) {
                text_fit(16, y, out, 2, W, TXT, BLACK); y += 36;
                if (y >= maxy) { nw = 0; break; }
                snprintf(out, sizeof out, "%.*s%s", lead + 2, "          ", w);   /* continuation: 2 more */
            } else snprintf(out, sizeof out, "%s", cand);
            nw++;
            w = strtok_r(NULL, " ", &save);
        }
        if (nw && y < maxy) { text_fit(16, y, out, 2, W, TXT, BLACK); y += 36; }
    }
    fclose(fp);
}

/* detail page (28 Nov review): first line = title, "## x" or a short line ending in ":" = section heading,
 * the rest wrapped body text; the caller draws its buttons and the fixed "Til baka" */
static void detail_page(const char *path, int maxy) {
    FILE *fp = fopen(path, "r"); if (!fp) return;
    rrect(12, 84, 696, maxy - 84, 16, CARD_BG, CARD_EDGE, 1);
    char line[512]; int y = 102, first = 1; const int W = 656;
    while (fgets(line, sizeof line, fp) && y < maxy - 16) {
        line[strcspn(line, "\r\n")] = 0;
        if (first) { first = 0; text_bold = 1; text_fit(24, 20, line, 3, 672, T_PRIMARY, BLACK); text_bold = 0; continue; }
        if (!line[0]) { y += 12; continue; }
        size_t L = strlen(line);
        int head = !strncmp(line, "## ", 3) || (L < 40 && line[L - 1] == ':');
        if (head) { const char *h = !strncmp(line, "## ", 3) ? line + 3 : line; y += 10;
                    text_bold = 1; text_fit(32, y, h, 2, W, T_SECOND, CARD_BG); text_bold = 0; y += 40; continue; }
        char out[300] = ""; int nw = 0; char *save = NULL, *w = strtok_r(line, " ", &save);
        while (w) {
            char cand[340]; snprintf(cand, sizeof cand, "%s%s%s", out, nw ? " " : "", w);
            if (nw && text_w(cand, 2) > W) { text_fit(32, y, out, 2, W, T_PRIMARY, CARD_BG); y += 34; if (y >= maxy - 16) { nw = 0; break; } snprintf(out, sizeof out, "  %s", w); }
            else snprintf(out, sizeof out, "%s", cand);
            nw++; w = strtok_r(NULL, " ", &save);
        }
        if (nw && y < maxy - 16) { text_fit(32, y, out, 2, W, T_PRIMARY, CARD_BG); y += 34; }
    }
    fclose(fp);
}

/* ---------- Wi-Fi chooser and on-screen keyboard ---------- */
/* screens (28 Nov: names instead of numbers) */
enum { M_HOME = 0, M_WIFI = 1, M_KEYBOARD = 2, M_FLIGHT = 3, M_QR = 4, M_BT = 5, M_UPDATE = 6, M_BEINIR = 7, M_BEINIR_PAGE = 8,
       M_NEWSESSION = 9, M_TREND = 10, M_DEVICES = 13, M_FERDANET = 14, M_FN_DEVICE = 15, M_ALLOWANCE = 16, M_PLACE = 17, M_BACKUP = 18, M_VPN = 19, M_DIAG = 20, M_ABOUT = 21, M_HISTORY = 22, M_JOURNAL = 23, M_ARRIVE = 24, M_WEBQR = 25, M_BATHIST = 26 };
static int mode = M_HOME;            /* 0 dashboard, 1 network list, 2 keyboard, 3 flight-mode confirmation, 4 QR code, 5 Bluetooth, 6 update confirmation */
static long long upd_until = 0;
static long long vpn_armed = 0;
static int qr_back = 1;
static long long ns_armed = 0;      /* "Ný lota" page: the restart needs a second tap within 5 s */             /* where the QR page returns: 1 = network list, 0 = dashboard */     /* VPN on/off needs a second tap within 5 s */
static int pet_return;       /* go back to the creature after the network list / Netöryggi page */
static long long forget_armed = 0;
static long long wforget_until = 0; static char wforget_ssid[96];   /* Wi-Fi list "Gleyma": second tap within 5 s */
static long long wdisc_until = 0;                                   /* "Aftengja" (current network): same */
static long long qr_until = 0;
static long long confirm_until = 0;
static char sel_ssid[96];
static int psk_cp[64], psk_n = 0, kb_shift = 0, kb_sym = 0, kb_show = 0;
static int kb_eap = 0, kb_stage = 0;
static int kb_purpose = 0;   /* 0 Wi-Fi password, 1 rename a Ferdanet device, 2 new Ferdanet password */   /* 802.1X network: stage 0 = username, 1 = password */
static char kb_user[130];
enum { K_CHAR, K_SHIFT, K_BKSP, K_SYM, K_SPACE, K_CANCEL, K_CONNECT, K_SHOW, K_PHONE };
struct key { int x, y, w, h, type, cp; };
static struct key keys[80]; static int nkeys = 0;
#define MAXNETS 30   /* 3 Dec: was 8, so 15 seen networks showed as 8 even with paging */
static char nets[MAXNETS][96]; static char sigs[MAXNETS][16]; static char secs[MAXNETS][8]; static int freqs[MAXNETS]; static int nnets = 0;
static int hexd(int c) { return c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : -1; }
static int is_current(const char *ssid);
static void load_nets(void) {
    nnets = 0; FILE *fp = fopen("/run/wifi-scan.txt", "r"); char line[256];
    if (!fp) return;
    while (nnets < MAXNETS && fgets(line, sizeof line, fp)) {
        line[strcspn(line, "\r\n")] = 0;
        char *tab = strchr(line, '\t'); if (!tab) continue; *tab = 0;
        snprintf(sigs[nnets], sizeof sigs[0], "%s", line);
        char *t2 = strchr(tab + 1, '\t'); secs[nnets][0] = 0;   /* third column: open, psk, sae, eap, wep */
        freqs[nnets] = 0;
        if (t2) { char *t3 = strchr(t2 + 1, '\t'); if (t3) { *t3 = 0; freqs[nnets] = atoi(t3 + 1); }
                  *t2 = 0; snprintf(secs[nnets], sizeof secs[0], "%s", t2 + 1); }
        const char *in = tab + 1; int n = 0;
        while (*in && n < 95) {
            if (in[0] == '\\' && in[1] == 'x' && hexd(in[2]) >= 0 && hexd(in[3]) >= 0) { nets[nnets][n++] = (char)(hexd(in[2]) * 16 + hexd(in[3])); in += 4; }
            else nets[nnets][n++] = *in++;
        }
        nets[nnets][n] = 0; nnets++;
    }
    fclose(fp);
    for (int i = 1; i < nnets; i++) if (is_current(nets[i])) {   /* connected network first */
        char tn[96], ts[16], tc[8];
        memcpy(tn, nets[i], sizeof tn); memcpy(ts, sigs[i], sizeof ts); memcpy(tc, secs[i], sizeof tc); int tf = freqs[i];
        for (int j = i; j > 0; j--) { memcpy(nets[j], nets[j - 1], sizeof tn); memcpy(sigs[j], sigs[j - 1], sizeof ts); memcpy(secs[j], secs[j - 1], sizeof tc); freqs[j] = freqs[j - 1]; }
        memcpy(nets[0], tn, sizeof tn); memcpy(sigs[0], ts, sizeof ts); memcpy(secs[0], tc, sizeof tc); freqs[0] = tf;
        break;
    }
}
/* the network the router is on now (written by wifi-sta.sh after it connects) */
/* 9 Dec: /run/uplink-ssid outlives a lost link (only replaced on the next connect), so the list showed
 * "Aftengja"/"Gleyma" for a network the home page already called not connected: also require that wlan0 is
 * associated (iw link, cached 2 s so a list redraw does not fork once per row) */
static int wlan_linked(void) {
    static long long at; static int up;
#ifdef FB_HOST
    if (getenv("FB_HOST_NOLINK")) return 0;
#endif
    if (at && now_ms() - at < 2000) return up;
    FILE *fp = popen("/usr/sbin/iw dev wlan0 link 2>/dev/null", "r"); char b[160]; up = 0;
    while (fp && fgets(b, sizeof b, fp)) if (!strncmp(b, "Connected to", 12)) up = 1;
#ifdef FB_HOST
    up = 1;
#endif
    if (fp) pclose(fp); at = now_ms(); return up;
}
static int is_current(const char *ssid) {
    char cur[128]; FILE *fp = fopen("/run/uplink-ssid", "r"); int hit = 0;
    if (!fp) return 0;
    if (!wlan_linked()) { fclose(fp); return 0; }
    if (fgets(cur, sizeof cur, fp)) { cur[strcspn(cur, "\r\n")] = 0; hit = cur[0] && !strcmp(cur, ssid); }
    fclose(fp); return hit;
}
static int is_saved(const char *ssid) {
    FILE *fp = fopen("/run/wifi-saved.txt", "r"); char line[128]; int hit = 0;
    if (!fp) return 0;
    while (!hit && fgets(line, sizeof line, fp)) { line[strcspn(line, "\r\n")] = 0; if (strcmp(line, ssid) == 0) hit = 1; }
    fclose(fp); return hit;
}
/* 30 Nov (Neon UI #5): every button drawn in the last frame is remembered, so a finger on it lights it up at
 * once (before the tap is even decided); the redraw after the tap or release puts it back. */
#define BREG_MAX 48
static struct { int x, y, w, h, scale; char label[64]; } breg[BREG_MAX];
static int breg_n;
static void button(int x, int y, int w, int h, const char *label, int scale, int hl) {
    if (breg_n < BREG_MAX) { breg[breg_n].x = x; breg[breg_n].y = y; breg[breg_n].w = w; breg[breg_n].h = h; breg[breg_n].scale = scale;
                             snprintf(breg[breg_n].label, sizeof breg[0].label, "%s", label); breg_n++; }
    /* v3.2: neutral buttons are elevated dark slate; amber only when armed or active */
    uint32_t bg = hl ? ACC_AMBER : BTN_BG;
    rrect(x, y, w, h, 14, bg, hl ? ACC_AMBER : BTN_EDGE, 1);
    text_bold = 1;
    int tw = text_w(label, scale); if (tw > w - 8) tw = w - 8;
    text_fit(x + (w - tw) / 2, y + h / 2 - 8 * scale, label, scale, w - 8, hl ? BLACK : COL(242, 239, 233), bg);
    text_bold = 0;
}
/* VPN switched on but not working (vpn.sh status wrote "error|...") */
static int vpn_error(void) {
    char st[16] = ""; FILE *fp = fopen("/run/vpn-status.txt", "r");
    if (fp) { if (!fgets(st, sizeof st, fp)) st[0] = 0; fclose(fp); }
    return access("/etc/vpn-on", F_OK) == 0 && !strncmp(st, "error|", 6);
}
/* 3 Dec: strict VPN guard (vpnguard.sh) is shutting the uplink while the tunnel is down or not up yet: Ferdanet's data and the
   router's own DNS (dnsmasq/dotfwd). vpn.sh / vpnguard.sh keep /run/vpn-block; only meaningful while the VPN is switched on.
   (tailscaled itself always runs now; "daemon up, no exit node" is plain VPN off and never counts as an error.) */
static int vpn_block(void) { return access("/etc/vpn-on", F_OK) == 0 && access("/run/vpn-block", F_OK) == 0; }
/* 3 Dec: a network seen ONLY on radar (DFS) 5 GHz channels, 5250-5730 MHz, and not on 2.4 GHz or non-DFS 5 GHz in
   the same scan: Ferdanet shares the uplink's channel and cannot start on a radar channel. wifi-net.sh keeps every
   sighting of the last 3 min in /run/wifi-scan.all ("signal TAB ssid TAB sec TAB time TAB freq MHz"; ssid in \xNN form,
   freq empty on very old lines); /run/wifi-scan.txt only has the bands. */
static int wifi_dfs_only(const char *ssid) {
    FILE *fp = fopen("/run/wifi-scan.all", "r"); char line[256]; int dfs = 0, other = 0;
    while (fp && fgets(line, sizeof line, fp)) {
        line[strcspn(line, "\r\n")] = 0;
        char *f[5]; int n = 0; char *p = line;
        while (n < 5) { f[n++] = p; char *t = strchr(p, '\t'); if (!t) break; *t = 0; p = t + 1; }
        if (n < 5) continue;
        char dec[96]; int d = 0; const char *in = f[1];
        while (*in && d < 95) {
            if (in[0] == '\\' && in[1] == 'x' && hexd(in[2]) >= 0 && hexd(in[3]) >= 0) { dec[d++] = (char)(hexd(in[2]) * 16 + hexd(in[3])); in += 4; }
            else dec[d++] = *in++;
        }
        dec[d] = 0;
        if (strcmp(dec, ssid)) continue;
        int fq = atoi(f[4]); if (fq <= 0) continue;
        if (fq >= 5250 && fq <= 5730) dfs = 1; else other = 1;
    }
    if (fp) fclose(fp);
    return dfs && !other;
}
/* 3 Dec (owner: 15 networks seen, only 7 shown, no way to scroll): pages of 6 when there are more than 7 */
static int wl_page;
static int wl_rpp(void) { return nnets > 7 ? 6 : 7; }
static int wl_pages(void) { int r = wl_rpp(); return nnets <= 7 ? 1 : (nnets + r - 1) / r; }
static void draw_wifi_list(void) {
    load_nets();
    text_fit(24, 30, "Veldu net", 3, 672, TXT, BLACK);
    char st[160] = ""; FILE *fp = fopen("/run/wifi-state.txt", "r"); struct stat sb;
    if (fp) { if (fgets(st, sizeof st, fp)) st[strcspn(st, "\r\n")] = 0; fclose(fp); }
    if (stat("/run/wifi-state.txt", &sb) == 0 && time(NULL) - sb.st_mtime > 180) st[0] = 0;   /* only recent news */
    if (st[0]) { char *bar = strchr(st, '|'); text_fit(24, 90, bar ? bar + 1 : st, 2, 672, DIM, BLACK); }
    if (wl_page >= wl_pages()) wl_page = wl_pages() - 1;
    if (wl_page < 0) wl_page = 0;
    for (int i = 0; i < wl_rpp() && wl_page * wl_rpp() + i < nnets; i++) {
        int k = wl_page * wl_rpp() + i;
        int y = 140 + i * 110;
        int cur = is_current(nets[k]);
        rrect(12, y, 696, 100, 14, CARD_BG, cur ? ST_OK : CARD_EDGE, cur ? 2 : 1);
        int saved = is_saved(nets[k]);
        text_fit(28, y + 20, nets[k], 2, saved ? 520 : 660, TXT, CARD_BG);
        if (!cur && wifi_dfs_only(nets[k])) text_fit(28, y + 3, "radarrás – Ferdanet virkar ekki", 1, 520, AMB, CARD_BG);   /* 3 Dec: DFS-only network */
        {   /* what this network was like last time (pingtest.sh -> /etc/net-quality) */
            FILE *qf = fopen("/etc/net-quality", "r"); char qb[200]; int qp = -1, ql = 0;
            while (qf && fgets(qb, sizeof qb, qf)) { char *t = strchr(qb, '\t'); if (!t) continue; *t = 0;
                if (!strcmp(qb, nets[k])) { qp = atoi(t + 1); char *t2 = strchr(t + 1, '\t'); ql = t2 ? atoi(t2 + 1) : 0; } }
            if (qf) fclose(qf);
            int lim = cur ? 400 : saved ? 520 : 660;   /* buttons start at x 410 on the current row */
            int nw = text_w(nets[k], 2), room = lim - 48 - nw;
            if (qp >= 0 && room > 90) { char qt[48]; const char *w = (qp < 60 && ql < 2) ? "gott" : (qp < 150 && ql < 5) ? "sæmilegt" : "slakt";
                snprintf(qt, sizeof qt, "síðast: %s · %d ms", w, qp);
                if (text_w(qt, 2) > room) snprintf(qt, sizeof qt, "%s · %d ms", w, qp);
                if (text_w(qt, 2) > room) snprintf(qt, sizeof qt, "%s", w);
                text_fit(28 + nw + 20, y + 20, qt, 2, room, (qp < 60 && ql < 2) ? ST_OK : (qp < 150 && ql < 5) ? ACC_AMBER : ST_ERR, CARD_BG); }
        }
        /* 30 Nov (Neon UI #6, plain words first): a word for the signal instead of "-67 dBm · 2,4+5G"; the
           numbers stay on the "Finna besta staðinn" page for those who want them */
        int dbm = (int)atof(sigs[k]);
        char sg[40]; snprintf(sg, sizeof sg, "Merki: %s", dbm >= -64 ? "sterkt" : dbm >= -72 ? "gott" : dbm >= -80 ? "sæmilegt" : "veikt");
        text_fit(28, y + 58, sg, 2, 250, DIM, CARD_BG);
        const char *sc = secs[k];
        int twin = 0; { FILE *tf = fopen("/run/wifi-twins", "r"); char tb[128];   /* same name open + locked */
            while (tf && fgets(tb, sizeof tb, tf)) { tb[strcspn(tb, "\n")] = 0; if (!strcmp(tb, nets[k])) twin = 1; } if (tf) fclose(tf); }
        const char *sl = twin ? "tvífari!" : !strcmp(sc, "open") ? "opið" : !strcmp(sc, "eap") ? "notandanafn" : !strcmp(sc, "wep") ? "WEP (óöruggt)" : sc[0] ? "lykilorð" : "";
        text_fit(284, y + 58, sl, 2, cur ? 124 : 150, twin ? RED : !strcmp(sc, "open") ? AMB : !strcmp(sc, "wep") ? RED : TXT, CARD_BG);
        if (cur) {   /* connected: green frame and "Aftengja" (leave it, Ferdanet stays up) */
            int armed = wdisc_until && now_ms() < wdisc_until;
            button(412, y + 14, 140, 72, armed ? armtxt(wdisc_until, "#Aftur?") : "Aftengja", 2, armed);
        }
        else if (saved) text_fit(440, y + 58, "vistað", 2, 110, TXT, CARD_BG);
        if (saved) {   /* forget: removes the password and the recipe */
            int armed = wforget_until && now_ms() < wforget_until && !strcmp(wforget_ssid, nets[k]);
            button(560, y + 14, 136, 72, armed ? armtxt(wforget_until, "#Aftur?") : "Gleyma", 2, armed);
        }
    }
    if (wl_pages() > 1) {   /* page bar above "Ný lota" */
        char pg[64]; snprintf(pg, sizeof pg, "Síða %d/%d · %d net", wl_page + 1, wl_pages(), nnets);
        button(12, 810, 200, 100, "< Fyrri", 2, 0);
        text_fit(232, 845, pg, 2, 256, DIM, BLACK);
        button(508, 810, 200, 100, "Fleiri >", 2, 0);
    }
    if (nnets == 0) text_fit(24, 160, "Engin net fundin. Ýttu á Skanna.", 2, 672, DIM, BLACK);
    button(12, 930, 696, 120, access("/etc/wifi-mac", F_OK) == 0 ? "Ný lota (nýtt auðkenni í notkun)" : "Ný lota (nýtt auðkenni)", 2, 0);
    button(12, 1080, 165, 120, "Skanna", 2, 0);
    button(189, 1080, 165, 120, "Varanet", 2, 0);
    { int von = access("/etc/vpn-on", F_OK) == 0, armed = vpn_armed && now_ms() < vpn_armed;
      button(366, 1080, 165, 120, von ? ((vpn_error() || vpn_block()) ? "VPN: villa" : "VPN: Á") : "VPN", 2, von); (void)armed; }
    button(543, 1080, 165, 120, "Til baka", 2, 0);
}
static int up_cp(int cp) {
    if (cp >= 'a' && cp <= 'z') return cp - 32;
    if (cp >= 0xE0 && cp <= 0xFE && cp != 0xF7) return cp - 0x20;
    return cp;
}
static void add_key(int x, int y, int w, int h, int type, int cp) {
    if (nkeys < 80) { keys[nkeys].x = x; keys[nkeys].y = y; keys[nkeys].w = w; keys[nkeys].h = h; keys[nkeys].type = type; keys[nkeys].cp = cp; nkeys++; }
}
static void draw_keyboard(void) {
    char line[160];
    if (kb_purpose == 1) snprintf(line, sizeof line, "Nýtt nafn á tækið");
    else if (kb_purpose == 2) snprintf(line, sizeof line, "Nýtt lykilorð Ferdanet (8+ stafir) · öll tæki aftengjast");
    else if (kb_eap) snprintf(line, sizeof line, "%s fyrir %s", kb_stage == 0 ? "Notandanafn" : "Lykilorð", sel_ssid);
    else snprintf(line, sizeof line, "Net: %s", sel_ssid);
    text_fit(24, 24, line, 2, 672, TXT, BLACK);
    rrect(12, 70, 560, 80, 12, CARD_BG, EDGE_AMB, 1);
    int plain = kb_show || (kb_eap && kb_stage == 0) || kb_purpose;   /* names (and the owner's new password) shown */
    int show[64]; for (int i = 0; i < psk_n; i++) show[i] = plain ? psk_cp[i] : '*';
    /* the typed text as one string with the font's own spacing (28 Nov: fixed 24 px cells squeezed the
     * letters together); when it does not fit, the end is shown */
    { char u[200]; int st = 0;
      for (;;) { int n = 0; for (int i = st; i < psk_n && n < 190; i++) { int cp = show[i];
                     if (cp < 0x80) u[n++] = (char)cp; else { u[n++] = (char)(0xC0 | (cp >> 6)); u[n++] = (char)(0x80 | (cp & 0x3F)); } }
                 u[n] = 0; if (text_w(u, 3) <= 530 || st >= psk_n) break; st++; }
      text_fit(28, 90, u, 3, 536, TXT, CARD_BG); }
    if (kb_eap && kb_stage == 0) text_fit(24, 160, "Skírteini netsins er ekki staðfest", 2, 560, AMB, BLACK);
    else { snprintf(line, sizeof line, "%d stafir", psk_n); text_fit(24, 160, line, 2, 300, DIM, BLACK); }
    {   /* what to type, in the space above the keys */
        const char *h1 = kb_purpose == 1 ? "Nafn sem þú þekkir tækið á." : kb_purpose == 2 ? "Minnst 8 stafir. Öll tæki þurfa nýja lykilorðið." :
                         kb_eap && kb_stage == 0 ? "Notandanafn frá hótelinu eða vinnustaðnum." : kb_eap ? "Lykilorðið sem fylgir notandanafninu." :
                         "Lykilorð netsins. Hástafir skipta máli.";
        const char *h2 = (!kb_purpose && !kb_eap) ? "Ekkert lykilorð? Ýttu beint á Tengjast." : "";
        text_fit(24, 230, h1, 2, 672, DIM, BLACK); if (h2[0]) text_fit(24, 266, h2, 2, 672, DIM, BLACK); }
    nkeys = 0;
    if (!kb_purpose && !kb_eap && qr_visible()) {   /* 30 Nov (Neon UI #7): long passwords are easier on your own phone */
        add_key(12, 320, 696, 90, K_PHONE, 0); button(12, 320, 696, 90, "Slá frekar inn í símanum þínum", 2, 0); }
    add_key(584, 70, 124, 80, K_SHOW, 0);
    button(584, 70, 124, 80, kb_show ? "Fela" : "Sýna", 2, 0);
    static const int row_a[][11] = {
        {'1','2','3','4','5','6','7','8','9','0',0},
        {'q','w','e','r','t','y','u','i','o','p',0xF0},
        {'a','s','d','f','g','h','j','k','l',0xE6,0xF6},
        {'z','x','c','v','b','n','m',0xFE,0,0,0},
    };
    static const int row_s[][11] = {
        {'1','2','3','4','5','6','7','8','9','0',0},
        {'!','@','#','$','%','&','*','(',')','+','='},
        {'/',':',';','\'',',','?','~','<','>','_','^'},
        {'[',']','{','}','|','`',0xA7,0xB0,0,0,0},
    };
    const int (*rows)[11] = kb_sym ? row_s : row_a;
    /* 29 Nov (user: the keys "squeeze together"): taller keys, more space between rows, the whole keyboard at
       the bottom where the thumb is, so the empty lower third of the screen is used */
    int kw = 60, kh = 116, gap = 4, rs = kh + 10, y0 = 1150 - 16 - kh - 4 * rs;
    for (int r = 0; r < 4; r++) {
        int count = 0; while (count < 11 && rows[r][count]) count++;
        int x0 = (720 - (count * (kw + gap) - gap)) / 2;
        if (r == 3) x0 = 12 + 80 + gap;
        for (int i = 0; i < count; i++) {
            int cp = rows[r][i]; if (kb_shift && !kb_sym) cp = up_cp(cp);
            int x = x0 + i * (kw + gap), y = y0 + r * rs;
            rrect(x, y, kw, kh, 10, BTN_BG, BTN_EDGE, 1);
            glyph(x + (kw - 24) / 2, y + (kh - 48) / 2, cp, 3, TXT, BTN_BG);
            add_key(x, y, kw, kh, K_CHAR, cp);
        }
    }
    int y3 = y0 + 3 * rs;
    add_key(12, y3, 80, kh, K_SHIFT, 0); button(12, y3, 80, kh, kb_shift ? "ABC" : "abc", 2, kb_shift);
    add_key(720 - 12 - 90, y3, 90, kh, K_BKSP, 0); button(720 - 12 - 90, y3, 90, kh, "<-", 3, 0);
    int y4 = y0 + 4 * rs;
    add_key(12, y4, 120, kh, K_SYM, 0); button(12, y4, 120, kh, kb_sym ? "abc" : "?123", 2, 0);
    add_key(135, y4, 62, kh, K_CHAR, '.'); button(135, y4, 62, kh, ".", 3, 0);
    add_key(200, y4, 62, kh, K_CHAR, '-'); button(200, y4, 62, kh, "-", 3, 0);
    add_key(265, y4, 443, kh, K_SPACE, ' '); button(265, y4, 443, kh, "bil", 2, 0);
    int y5 = 1150;
    add_key(12, y5, 340, 110, K_CANCEL, 0); button(12, y5, 340, 110, "Hætta", 3, 0);
    add_key(368, y5, 340, 110, K_CONNECT, 0); button(368, y5, 340, 110, kb_purpose ? "Vista" : kb_eap && kb_stage == 0 ? "Áfram" : "Tengjast", 3, 0);
}
static void write_file600(const char *path, const char *val) {
    FILE *fp = fopen(path, "w");
    if (fp) { chmod(path, 0600); fputs(val, fp); fclose(fp); }
}
static void do_connect(void) {
    char buf[200]; int n = 0;
    for (int i = 0; i < psk_n && n < 190; i++) {
        int cp = psk_cp[i];
        if (cp < 0x80) buf[n++] = (char)cp;
        else { buf[n++] = (char)(0xC0 | (cp >> 6)); buf[n++] = (char)(0x80 | (cp & 0x3F)); }
    }
    buf[n] = 0;
    write_file600("/run/wifi-req.ssid", sel_ssid);
    write_file600("/run/wifi-req.psk", buf);
    if (kb_eap && kb_user[0]) write_file600("/run/wifi-req.user", kb_user);
    memset(kb_user, 0, sizeof kb_user); kb_eap = 0; kb_stage = 0;
    memset(buf, 0, sizeof buf); memset(psk_cp, 0, sizeof psk_cp); psk_n = 0;
    if (system("(/bin/sh /etc/wifi-net.sh connect >/dev/null 2>&1 &)") == -1) {}
}
#include "qr.h"
/* QR code for joining Ferdanet: WIFI:T:WPA;S:<ssid>;P:<pass>;; read from the running AP config */
static void wifi_escape(const char *in, char *out, int max) {
    int n = 0;
    for (; *in && n < max - 2; in++) { if (strchr("\\;,\":", *in)) out[n++] = '\\'; out[n++] = *in; }
    out[n] = 0;
}
static void draw_qr(void) {
    char ssid[64] = "", pass[80] = "", line[160];
    FILE *fp = fopen("/run/hostapd-ap.conf", "r");
    if (fp) {
        while (fgets(line, sizeof line, fp)) {
            line[strcspn(line, "\r\n")] = 0;
            if (!strncmp(line, "ssid=", 5)) snprintf(ssid, sizeof ssid, "%s", line + 5);
            else if (!strncmp(line, "wpa_passphrase=", 15)) snprintf(pass, sizeof pass, "%s", line + 15);
        }
        fclose(fp);
    }
    char wan[32] = ""; env_get("WAN", wan, sizeof wan);
    text_fit(24, 30, "Tengjast Ferdanet", 3, 672, TXT, BLACK);
    if (!ap_on_air() || flight_on() || restart_on()) {   /* 2 Dec: no code for a network that is not on air */
        int fl = flight_on(), rs = restart_on(), dfs = ap_dfs_blocked(); char plan[96] = "";
        text_bold = 1;
        text_fit(24, 120, fl ? "Slökkt í flugvélarham." : rs ? "Endurræsi Wi-Fi..." : dfs ? "Ytra netið er á radarrás." : "Ferdanet er ekki í loftinu.", 2, 672, AMB, BLACK);
        text_bold = 0;
        if (rs) text_fit(24, 170, "QR-kóðinn birtist þegar Ferdanet er komið upp.", 2, 672, DIM, BLACK);
        else if (fl) text_fit(24, 170, "Slökktu á flugvélarham til að nota Ferdanet.", 2, 672, DIM, BLACK);
        else if (dfs) wrap_text(24, 170, "Ferdanet getur ekki farið í loftið á radarrás. Veldu annað net eða rás undir Ytra net.", 672, DIM, BLACK);
        else { ap_plan_text(plan, sizeof plan); text_fit(24, 170, plan, 2, 672, DIM, BLACK);
               wrap_text(24, 214, "QR-kóðinn birtist þegar Ferdanet er komið upp. Þú getur ýtt á Endurræsa Wi-Fi á Ferdanet-síðunni.", 672, DIM, BLACK); }
        text_fit(24, 1100, "Snertu til að loka", 2, 672, DIM, BLACK);
        return;
    }
    if (!ssid[0] || !wan[0] || !strcmp(wan, "engin")) {
        text_fit(24, 120, "Ferðabeinir er ekki tengdur neti.", 2, 672, AMB, BLACK);
        text_fit(24, 1100, "Snertu til að loka", 2, 672, DIM, BLACK);
        return;
    }
    char es[140], ep[170], msg[340];
    wifi_escape(ssid, es, sizeof es); wifi_escape(pass, ep, sizeof ep);
    snprintf(msg, sizeof msg, "WIFI:T:WPA;S:%s;P:%s;;", es, ep);
    int n = qr_encode((const uint8_t *)msg, (int)strlen(msg));
    memset(msg, 0, sizeof msg); memset(ep, 0, sizeof ep);
    if (!n) { text_fit(24, 120, "Of langt fyrir QR-kóða.", 2, 672, AMB, BLACK); return; }
    int mod = 600 / (n + 8), side = mod * (n + 8), x0 = (720 - side) / 2, y0 = 110;
    rect(x0, y0, side, side, COL(255,255,255));
    for (int y = 0; y < n; y++) for (int x = 0; x < n; x++)
        if (qr_mod[y][x]) rect(x0 + (x + 4) * mod, y0 + (y + 4) * mod, mod, mod, BLACK);
    char t[160];
    snprintf(t, sizeof t, "Net: %s", ssid);
    text_fit(24, y0 + side + 30, t, 3, 672, TXT, BLACK);
    snprintf(t, sizeof t, "Lykilorð: %s", pass);
    text_fit(24, y0 + side + 90, t, 3, 672, TXT, BLACK);
    memset(pass, 0, sizeof pass); memset(t, 0, sizeof t);
    text_fit(24, 1180, "Skannaðu með myndavél símans. Snertu til að loka.", 2, 672, DIM, BLACK);
}
static void draw_confirm(void) {
    int on = flight_on();
    rect(30, 420, 660, 400, BLACK);
    frame(30, 420, 660, 400, AMB); frame(32, 422, 656, 396, AMB);
    const char *q = on ? "Slökkva á flugvélarham?" : "Kveikja á flugvélarham?";
    int w = text_w(q, 3); if (w > 620) w = 620;
    text_fit(30 + (660 - w) / 2, 470, q, 3, 620, TXT, BLACK);
    const char *sub = on ? "Wi-Fi og Ferdanet kveikjast aftur." : "Wi-Fi og Ferdanet slokkna.";
    int w2 = text_w(sub, 2); if (w2 > 620) w2 = 620;
    text_fit(30 + (660 - w2) / 2, 540, sub, 2, 620, DIM, BLACK);
    button(60, 650, 280, 130, "Já", 4, 0);
    button(380, 650, 280, 130, "Nei", 4, 0);
}
static void draw_update_confirm(void) {
    char u[200]; read_str("/run/update-status.txt", u, sizeof u); char *bar = strchr(u, '|');
    rect(30, 380, 660, 480, BLACK); frame(30, 380, 660, 480, AMB); frame(32, 382, 656, 476, AMB);
    { char k[16]; read_str("/run/update-kind", k, sizeof k);
      if (!strcmp(k, "kernel")) {   /* the router never flashes itself: say what to do */
          const char *q = "Kjarnauppfærsla"; int w = text_w(q, 3);
          text_fit(30 + (660 - w) / 2, 420, q, 3, 620, TXT, BLACK);
          text_fit(60, 490, "Hana þarf að setja upp úr tölvu:", 2, 600, TXT, BLACK);
          text_fit(60, 536, "1. Tengdu beininn við tölvu með USB.", 2, 600, DIM, BLACK);
          text_fit(60, 572, "2. Fylgdu leiðbeiningum á GitHub:", 2, 600, DIM, BLACK);
          text_fit(60, 608, "   haraldurs-boop/ferdabeinir", 2, 600, AMB, BLACK);
          text_fit(60, 644, "   (kaflinn Updating the kernel).", 2, 600, DIM, BLACK);
          button(200, 700, 320, 120, "Loka", 4, 0);
          return;
      } }
    const char *q = "Setja upp uppfærslu?"; int w = text_w(q, 3);
    text_fit(30 + (660 - w) / 2, 420, q, 3, 620, TXT, BLACK);
    text_fit(60, 490, bar ? bar + 1 : "", 2, 600, AMB, BLACK);
    text_fit(60, 540, "Ferdanet dettur út í 1-2 mín. Ef eitthvað", 2, 600, DIM, BLACK);
    text_fit(60, 576, "bregst er fyrri útgáfa sett aftur inn.", 2, 600, DIM, BLACK);
    button(60, 690, 280, 130, "Já", 4, 0);
    button(380, 690, 280, 130, "Nei", 4, 0);
}
static void update_tap(int x, int y) {
    { char k[16]; read_str("/run/update-kind", k, sizeof k);
      if (!strcmp(k, "kernel")) { if (y >= 700 && y < 820) mode = M_HOME; redraw_flag = 1; return; } }
    if (y >= 690 && y < 820) {
        if (x >= 60 && x < 340) { FILE *fp = fopen("/run/update-cmd", "w"); if (fp) { fputs("apply\n", fp); fclose(fp); } mode = M_HOME; }
        else if (x >= 380 && x < 660) mode = M_HOME;
    }
    redraw_flag = 1;
}
static void confirm_tap(int x, int y) {
    if (y >= 650 && y < 780) {
        if (x >= 60 && x < 340) {
            int on = flight_on();
            if (system(on ? "(/bin/sh /etc/flight.sh off >/dev/null 2>&1 &)" : "(/bin/sh /etc/flight.sh on >/dev/null 2>&1 &)") == -1) {}
            mode = M_HOME;
        } else if (x >= 380 && x < 660) mode = M_HOME;
    }
    redraw_flag = 1;
}
static void wifi_tap(int x, int y) {
    if (mode == M_WIFI) {
        if (y >= 1080) {
            if (x < 183) { if (system("(/bin/sh /etc/wifi-net.sh scan >/dev/null 2>&1 &)") == -1) {} }
            else if (x < 360) mode = M_BACKUP;
            else if (x < 537) mode = M_VPN;   /* VPN page (29 Nov) */
            else { mode = pet_return ? M_BEINIR : M_HOME; pet_return = 0; }
            redraw_flag = 1; return;
        }
        if (y >= 930 && y < 1050) { mode = M_NEWSESSION; ns_armed = 0; redraw_flag = 1; return; }
        if (wl_pages() > 1 && y >= 810 && y < 910) {
            if (x < 212 && wl_page > 0) wl_page--;
            else if (x >= 508 && wl_page < wl_pages() - 1) wl_page++;
            redraw_flag = 1; return;
        }
        for (int i = 0; i < wl_rpp() && wl_page * wl_rpp() + i < nnets; i++) {
            int k = wl_page * wl_rpp() + i;
            int yy = 140 + i * 110;
            if (y >= yy && y < yy + 100 && x >= 412 && x < 552 && is_current(nets[k])) {
                if (wdisc_until && now_ms() < wdisc_until) {
                    if (system("(/bin/sh /etc/wifi-net.sh disconnect >/dev/null 2>&1 &)") == -1) {}
                    wdisc_until = 0;
                } else wdisc_until = now_ms() + 5000;
                break;
            }
            if (y >= yy && y < yy + 100 && x >= 560 && is_saved(nets[k])) {
                if (wforget_until && now_ms() < wforget_until && !strcmp(wforget_ssid, nets[k])) {
                    write_file600("/run/wifi-req.forget", nets[k]);
                    if (system("(/bin/sh /etc/wifi-net.sh forget >/dev/null 2>&1 &)") == -1) {}
                    wforget_until = 0;
                } else { snprintf(wforget_ssid, sizeof wforget_ssid, "%s", nets[k]); wforget_until = now_ms() + 5000; }
                break;
            }
            if (y >= yy && y < yy + 100) {
                snprintf(sel_ssid, sizeof sel_ssid, "%s", nets[k]); psk_n = 0; kb_shift = kb_sym = kb_show = 0;
                kb_eap = 0; kb_stage = 0;
                if (is_current(sel_ssid)) {   /* already on it: do not drop Ferdanet for nothing */
                    /* 8 Dec (trip, airport): connected but no internet (session ran out, login page back): the
                       old "already connected" left no way out. Then re-join instead (wifi-net.sh rejoin). */
                    fs_refresh();
                    if (strcmp(FS.up, "OK") != 0) {
                        if (system("(/bin/sh /etc/wifi-net.sh rejoin >/dev/null 2>&1 &)") == -1) {}
                        mode = M_HOME;
                    } else {
                        FILE *wf = fopen("/run/wifi-state.txt", "w");
                        if (wf) { fprintf(wf, "ok|Þegar tengt við %s og netið virkar\n", fall_acc(sel_ssid)); fclose(wf); }
                    }
                } else if (!strcmp(secs[k], "wep")) {   /* not supported: say so */
                    FILE *wf = fopen("/run/wifi-state.txt", "w");
                    if (wf) { fprintf(wf, "fail|%s: WEP er óöruggt og ekki stutt\n", sel_ssid); fclose(wf); }
                } else if (is_saved(sel_ssid) || !strcmp(secs[k], "open")) { do_connect(); mode = M_HOME; }   /* open: no keyboard */
                else { kb_eap = !strcmp(secs[k], "eap"); mode = M_KEYBOARD; }
                break;
            }
        }
        redraw_flag = 1; return;
    }
    for (int i = 0; i < nkeys; i++) {
        struct key *k = &keys[i];
        if (x < k->x || x >= k->x + k->w || y < k->y || y >= k->y + k->h) continue;
        switch (k->type) {
            case K_CHAR: case K_SPACE: if (psk_n < 63) psk_cp[psk_n++] = k->cp; if (kb_shift == 1) kb_shift = 0; break;
            case K_SHIFT: kb_shift = !kb_shift; break;
            case K_BKSP: if (psk_n > 0) psk_n--; break;
            case K_SYM: kb_sym = !kb_sym; break;
            case K_SHOW: kb_show = !kb_show; break;
            case K_PHONE: mode = M_WEBQR; break;
            case K_CANCEL: psk_n = 0; mode = kb_purpose == 1 ? M_FN_DEVICE : kb_purpose == 2 ? M_FERDANET : M_WIFI; kb_purpose = 0; kb_eap = 0; kb_stage = 0; memset(kb_user, 0, sizeof kb_user); break;
            case K_CONNECT:
                if (kb_purpose) { kb_done(); break; }
                if (kb_eap && kb_stage == 0) {   /* keep the username, then ask for the password */
                    int n = 0;
                    for (int j = 0; j < psk_n && n < 126; j++) { int cp = psk_cp[j];
                        if (cp < 0x80) kb_user[n++] = (char)cp; else { kb_user[n++] = (char)(0xC0 | (cp >> 6)); kb_user[n++] = (char)(0x80 | (cp & 0x3F)); } }
                    kb_user[n] = 0; psk_n = 0; kb_stage = 1; kb_show = 0;
                    break;
                }
                do_connect(); mode = M_HOME; break;
        }
        redraw_flag = 1; return;
    }
}

/* ---------- Bluetooth: status page (mode 5) and pairing confirmation (any mode) ---------- */
static int bt_field(int n, char *out, int max) {
    char line[300]; char *p0, *p1; out[0] = 0;
    read_str("/run/bt-status.txt", line, sizeof line);
    p0 = line;
    for (int i = 0; i < n && p0; i++) { p0 = strchr(p0, '|'); if (p0) p0++; }
    if (!p0) return 0;
    p1 = strchr(p0, '|'); if (p1) *p1 = 0;
    snprintf(out, max, "%s", p0); return out[0] != 0;
}
static void draw_bt(void) {
    char st[32], txt[200], ip[64], l[160];
    text_fit(24, 30, "Bluetooth", 3, 672, TXT, BLACK);
    if (!bt_field(0, st, sizeof st)) { snprintf(st, sizeof st, "off"); snprintf(txt, sizeof txt, "Bluetooth er ekki í gangi"); }
    else bt_field(1, txt, sizeof txt);
    uint32_t c = !strcmp(st, "pan") ? GRN : !strcmp(st, "pairing") ? AMB : !strcmp(st, "ready") ? TXT : DIM;
    rect(24, 128, 14, 14, c);
    text_fit(50, 120, txt, 2, 650, c, BLACK);
    if (!strcmp(st, "pan") && bt_field(2, ip, sizeof ip)) {
        text_fit(24, 166, "Vefsíða í símanum:", 2, 672, TXT, BLACK);
        snprintf(l, sizeof l, "http://%s:8080", ip);
        text_fit(24, 200, l, 2, 672, TXT, BLACK);
    }
    int bton = access("/etc/bt-on", F_OK) == 0;
    if (!bton) {   /* 28 Nov: off by default (shares the radio with Wi-Fi, costs battery) */
        text_fit(24, 180, "Bluetooth er slökkt. Það deilir útvarpi", 2, 672, T_SECOND, BLACK);
        text_fit(24, 214, "með Wi-Fi, svo Wi-Fi er betra án þess.", 2, 672, T_SECOND, BLACK);
        text_fit(24, 270, "Kveiktu ef þú vilt fá net úr símanum þínum.", 2, 672, T_SECOND, BLACK);
        button(12, 380, 696, 130, "Kveikja á Bluetooth", 3, 0);
        button(12, 1080, 696, 130, "Til baka", 3, 0);
        return;
    }
    text_fit(24, 244, "Netdeiling úr símanum: kveiktu á", 2, 672, DIM, BLACK);
    text_fit(24, 276, "Bluetooth-tjóðrun í símanum og ýttu á", 2, 672, DIM, BLACK);
    text_fit(24, 308, "Nota síma núna.", 2, 672, DIM, BLACK);
    text_fit(24, 340, "Síminn má ekki vera á Ferdanet á meðan.", 2, 672, AMB, BLACK);
    int forced = access("/run/bt-force", F_OK) == 0;
    button(12, 380, 696, 130, "Para síma", 3, 0);
    button(12, 530, 696, 130, forced ? "Hætta að nota síma" : "Nota síma núna", 3, 0);
    int armed = forget_armed && now_ms() < forget_armed;
    button(12, 680, 696, 130, armed ? armtxt(forget_armed, "Eyðir pörun · ýttu aftur") : "Gleyma pörun", armed ? 2 : 3, armed);
    button(12, 830, 696, 110, "Slökkva á Bluetooth", 2, 0);
    button(12, 1080, 696, 130, "Til baka", 3, 0);
}
static void bt_cmd(const char *c) {
    FILE *fp = fopen("/run/bt-cmd", "w"); if (fp) { fprintf(fp, "%s\n", c); fclose(fp); }
}
static void bt_tap(int x, int y) {
    (void)x;
    if (access("/etc/bt-on", F_OK) != 0) {
        if (y >= 380 && y < 510) { if (system("(/bin/sh /etc/bt.sh on >/dev/null 2>&1 &)") == -1) {} }
        else if (y >= 1080) mode = M_HOME;
        redraw_flag = 1; return;
    }
    if (y >= 830 && y < 940) { if (system("(/bin/sh /etc/bt.sh off >/dev/null 2>&1 &)") == -1) {} redraw_flag = 1; return; }
    if (y >= 380 && y < 510) bt_cmd("discoverable");
    else if (y >= 530 && y < 660) bt_cmd(access("/run/bt-force", F_OK) == 0 ? "pan-off" : "pan-on");
    else if (y >= 680 && y < 810) {
        if (forget_armed && now_ms() < forget_armed) { bt_cmd("forget"); forget_armed = 0; }
        else forget_armed = now_ms() + 5000;
    } else if (y >= 1080) mode = M_HOME;
    redraw_flag = 1;
}
static int pair_active(void) { return access("/run/bt-pair.txt", F_OK) == 0 && access("/run/bt-pair.ans", F_OK) != 0; }
static void draw_pair(void) {
    char line[200], code[16] = "", *bar; read_str("/run/bt-pair.txt", line, sizeof line);
    bar = strchr(line, '|'); if (bar) { *bar = 0; snprintf(code, sizeof code, "%s", line); }
    rect(30, 300, 660, 640, BLACK);
    frame(30, 300, 660, 640, AMB); frame(32, 302, 656, 636, AMB);
    const char *q = "Para við síma?";
    int w = text_w(q, 3); text_fit(30 + (660 - w) / 2, 340, q, 3, 620, TXT, BLACK);
    const char *nm = bar ? bar + 1 : "";
    w = text_w(nm, 2); if (w > 620) w = 620; text_fit(30 + (660 - w) / 2, 410, nm, 2, 620, DIM, BLACK);
    w = text_w(code, 8); text_fit(30 + (660 - w) / 2, 480, code, 8, 640, AMB, BLACK);
    if (strstr(nm, "Sláðu")) {   /* LE passkey: the phone types it, nothing to answer here */
        button(200, 760, 320, 130, "Loka", 4, 0);
        return;
    }
    const char *sub = "Er sama tala á símanum?";
    w = text_w(sub, 2); text_fit(30 + (660 - w) / 2, 650, sub, 2, 620, TXT, BLACK);
    button(60, 760, 280, 130, "Já", 4, 0);
    button(380, 760, 280, 130, "Nei", 4, 0);
}
static void pair_tap(int x, int y) {
    char line[200]; read_str("/run/bt-pair.txt", line, sizeof line);
    if (strstr(line, "Sláðu")) {   /* passkey shown: "Loka" only hides it (answer file is never read for this) */
        if (y >= 760 && y < 890 && x >= 200 && x < 520) { FILE *fp = fopen("/run/bt-pair.ans", "w"); if (fp) { fputs("x\n", fp); fclose(fp); } }
        redraw_flag = 1; return;
    }
    if (y >= 760 && y < 890 && ((x >= 60 && x < 340) || (x >= 380 && x < 660))) {
        FILE *fp = fopen("/run/bt-pair.ans", "w");
        if (fp) { fprintf(fp, "%d\n", x < 340 ? 1 : 0); fclose(fp); }
    }
    redraw_flag = 1;
}

/* "Ný lota" (mode 9): what it does, when to use it, what happens; restart needs a second tap */
static long long ns_armed2;
static void draw_newsession(void) {
    int on = access("/etc/wifi-mac", F_OK) == 0, armed = ns_armed && now_ms() < ns_armed;
    char mac[32] = ""; read_str("/sys/class/net/wlan0/address", mac, sizeof mac);
    text_fit(24, 30, "Ný lota", 3, 672, TXT, BLACK);
    static const char *t[] = {
        "Beinirinn fær nýtt, tilviljanakennt",
        "auðkenni (MAC-vistfang) á Wi-Fi.",
        "Netið sér hann þá sem nýtt tæki.",
        "",
        "Gagnlegt þegar:",
        "· ókeypis Wi-Fi er tímatakmarkað",
        "· netið á ekki að þekkja beininn",
        "  frá fyrri heimsókn",
        "",
        "Hvað gerist:",
        "· beinirinn endurræsir sig (um 2 mín.)",
        "· Ferdanet dettur út á meðan",
        "· oft þarf að skrá sig inn aftur",
        "· vistuð net og lykilorð haldast" };
    for (int i = 0; i < 14; i++) text_fit(24, 100 + i * 38, t[i], 2, 672, (t[i][0] == 'G' || t[i][0] == 'H') ? AMB : DIM, BLACK);
    int apple = access("/etc/wifi-mac-kind", F_OK) == 0, armed2 = ns_armed2 && now_ms() < ns_armed2;
    char l[96]; snprintf(l, sizeof l, "Núna: %s (%s)", !on ? "upprunalegt" : apple ? "eins og Apple-tæki" : "tilviljanakennt", mac);
    text_fit(24, 650, l, 2, 672, on ? GRN : TXT, BLACK);
    button(12, 720, 696, 120, armed ? armtxt(ns_armed, "Rýfur net allra · ýttu aftur") : "Ný lota núna", armed ? 2 : 3, armed);
    if (on) button(12, 860, 696, 110, "Upprunalegt auðkenni", 2, 0);
    button(12, 980, 696, 86, armed2 ? armtxt(ns_armed2, "Rýfur net allra · ýttu aftur") : "Ný lota sem Apple-tæki (ef netið hafnar mér)", 2, armed2);
    button(12, 1080, 696, 120, "Hætta við", 3, 0);
}
static void newsession_tap(int x, int y) {
    (void)x;
    if (y >= 980 && y < 1066) {
        if (ns_armed2 && now_ms() < ns_armed2) { if (system("(/bin/sh /etc/newsession.sh apple >/dev/null 2>&1 &)") == -1) {} ns_armed2 = 0; }
        else ns_armed2 = now_ms() + 5000;
        redraw_flag = 1; return; }
    if (y >= 720 && y < 840) {
        if (ns_armed && now_ms() < ns_armed) { if (system("(/bin/sh /etc/newsession.sh new >/dev/null 2>&1 &)") == -1) {} ns_armed = 0; }
        else ns_armed = now_ms() + 5000;
    } else if (y >= 860 && y < 970 && access("/etc/wifi-mac", F_OK) == 0) {
        if (system("(/bin/sh /etc/newsession.sh reset >/dev/null 2>&1 &)") == -1) {}
    } else if (y >= 1080) mode = M_WIFI;
    redraw_flag = 1;
}

#include "pet.h"

/* Step-by-step progress (30 Nov, Neon UI idea 1): /run/ui-progress, written by /etc/progress.sh, is one line
 * "T0|MAX|STEP|N|OWNER|TITLE|STEPTEXT|CANCEL". While it is live the screen shows the title, N step boxes (the
 * current one blinks once a second, so it is visibly still working), the step text, elapsed time against the usual
 * maximum, and a two-tap "Hætta við" button when CANCEL is set. Stale lines (T0 + MAX + 60 s) are ignored. */
static int progress_shown = 0;
static long long prog_cancel_armed = 0;
struct uiprog { long t0; int max, step, n; char title[128], text[128], cancel[24]; };
static int progress_read(struct uiprog *g) {
    char l[420] = ""; FILE *fp = fopen("/run/ui-progress", "r");
    if (!fp) return 0;
    if (!fgets(l, sizeof l, fp)) l[0] = 0;
    fclose(fp); l[strcspn(l, "\r\n")] = 0;
    char *f[8] = { 0 }; int k = 0; char *s = l;
    while (k < 8) { f[k++] = s; char *b = strchr(s, '|'); if (!b) break; *b = 0; s = b + 1; }
    if (k < 7) return 0;
    g->t0 = atol(f[0]); g->max = atoi(f[1]); g->step = atoi(f[2]); g->n = atoi(f[3]);
    snprintf(g->title, sizeof g->title, "%s", f[5]); snprintf(g->text, sizeof g->text, "%s", f[6]);
    snprintf(g->cancel, sizeof g->cancel, "%s", k >= 8 ? f[7] : "");
    long now = (long)time(NULL);
    if (g->t0 <= 0 || g->max <= 0 || now > g->t0 + g->max + 60) return 0;
    if (g->n < 1) g->n = 1; if (g->n > 6) g->n = 6;
    if (g->step < 1) g->step = 1; if (g->step > g->n) g->step = g->n;
    return 1;
}
static int progress_live(void) { struct uiprog g; return progress_read(&g); }
#define PG_X 30
#define PG_Y 430
#define PG_W 660
#define PG_H 470
static void draw_progress_card(const struct uiprog *g) {
    long now = (long)time(NULL), el = now - g->t0; if (el < 0) el = 0;
    int blink = (int)(now & 1);
    rect(PG_X, PG_Y, PG_W, PG_H, BLACK);
    frame(PG_X, PG_Y, PG_W, PG_H, AMB); frame(PG_X + 2, PG_Y + 2, PG_W - 4, PG_H - 4, AMB);
    int w = text_w(g->title, 3); if (w > PG_W - 40) w = PG_W - 40;
    text_fit(PG_X + (PG_W - w) / 2, PG_Y + 24, g->title, 3, PG_W - 40, TXT, BLACK);
    /* step boxes: done green, current amber (blinks: the heartbeat), the rest dim outlines */
    int gap = 14, bw = (PG_W - 60 - gap * (g->n - 1)) / g->n, by = PG_Y + 100;
    for (int i = 1; i <= g->n; i++) {
        int x = PG_X + 30 + (i - 1) * (bw + gap);
        if (i < g->step) rect(x, by, bw, 34, GRN);
        else if (i == g->step) { if (blink) rect(x, by, bw, 34, AMB); else { rect(x, by, bw, 34, BLACK); frame(x, by, bw, 34, AMB); frame(x + 1, by + 1, bw - 2, 32, AMB); } }
        else frame(x, by, bw, 34, DIM);
    }
    char sl[64]; snprintf(sl, sizeof sl, "Skref %d af %d", g->step, g->n);
    text_fit(PG_X + 30, by + 52, sl, 2, PG_W - 60, DIM, BLACK);
    text_fit(PG_X + 30, by + 96, g->text, 3, PG_W - 60, AMB, BLACK);
    char tl[96];
    if (el <= g->max) snprintf(tl, sizeof tl, "%ld:%02ld liðnar  (tekur allt að %d:%02d)", el / 60, el % 60, g->max / 60, g->max % 60);
    else snprintf(tl, sizeof tl, "%ld:%02ld liðnar: tekur lengur en venjulega", el / 60, el % 60);
    text_fit(PG_X + 30, by + 160, tl, 2, PG_W - 60, TXT, BLACK);
    int tb = (int)(el >= g->max ? PG_W - 60 : (PG_W - 60) * el / g->max);   /* time bar */
    rect(PG_X + 30, by + 204, PG_W - 60, 8, COL(40, 40, 40)); rect(PG_X + 30, by + 204, tb, 8, el > g->max ? RED : DIM);
    if (g->cancel[0]) {
        int armed = prog_cancel_armed && now_ms() < prog_cancel_armed;
        button(PG_X + 30, PG_Y + PG_H - 130, PG_W - 60, 100, armed ? "Ýttu aftur til að hætta við" : "Hætta við", 2, armed);
    } else
        text_fit(PG_X + 30, PG_Y + PG_H - 70, "Þú þarft ekkert að gera á meðan", 2, PG_W - 60, DIM, BLACK);
}
static int draw_progress(void) { struct uiprog g; if (!progress_read(&g)) return 0; draw_progress_card(&g); progress_shown = 1; return 1; }
/* a tap while the card is shown: the card takes it (two taps on "Hætta við" cancel) */
static int progress_tap(int x, int y) {
    if (!progress_shown) return 0;
    struct uiprog g; if (!progress_read(&g)) { progress_shown = 0; return 0; }
    if (x < PG_X || x >= PG_X + PG_W || y < PG_Y || y >= PG_Y + PG_H) return 0;
    if (g.cancel[0] && y >= PG_Y + PG_H - 130 && y < PG_Y + PG_H - 30) {
        if (prog_cancel_armed && now_ms() < prog_cancel_armed) {
            FILE *cf = fopen("/run/progress-cancel", "w"); if (cf) { fprintf(cf, "%s\n", g.cancel); fclose(cf); }
            prog_cancel_armed = 0;
        } else prog_cancel_armed = now_ms() + 4000;
    }
    redraw_flag = 1; return 1;
}

/* big centred message from /run/wifi-state.txt: busy (amber, while busy), ok/fail (8 s) */
static char last_state[160] = "";
static long long toast_until = 0;
static void draw_toast(void) {
    char st[160] = ""; FILE *fp = fopen("/run/wifi-state.txt", "r");
    if (fp) { if (fgets(st, sizeof st, fp)) st[strcspn(st, "\r\n")] = 0; fclose(fp); }
    static int seen = 0;
    if (!seen) { seen = 1; snprintf(last_state, sizeof last_state, "%s", st); return; }
    if (strcmp(st, last_state) != 0) {
        toast_until = now_ms() + 8000;
        snprintf(last_state, sizeof last_state, "%s", st);
    }
    if (draw_progress()) return;   /* the step card replaces the "Tengist..." box while it is live */
    if (!st[0] || strncmp(st, "busy|Skanna", 11) == 0 || strncmp(st, "ok|Skönnun", 10) == 0) return;
    int busy = strncmp(st, "busy|", 5) == 0, ok = strncmp(st, "ok|", 3) == 0, done = strncmp(st, "done|", 5) == 0;
    if (!busy && now_ms() > toast_until) return;
    uint32_t col = busy ? AMB : ok ? GRN : done ? DIM : RED;
    const char *big = busy ? "Tengist..." : ok ? "Tengt!" : "Mistókst";
    char *bar = strchr(st, '|'); const char *small = bar ? bar + 1 : "";
    if (ok) {   /* 8 Dec (Neon): "Tengt!" in green only when the internet really answers; same state as the uplink card */
        fs_refresh();
        if (FS.valid && !strcmp(FS.up, "PORTAL")) { col = AMB; big = "Tengt"; small = "Netið vill innskráningu: ýttu á Skrá inn"; }
        else if (FS.valid && !strcmp(FS.up, "NO_INTERNET")) { col = AMB; big = "Tengt"; small = "en netið svarar ekki út á internetið"; }
        else if (!(FS.valid && !strcmp(FS.up, "OK"))) { col = TXT; big = "Tengt"; small = "Athuga hvort internetið svari..."; }
    }
    char dbig[24];   /* "done": finished, but not connected (Aftengt, Gleymt): the first word is the big text */
    if (done) { snprintf(dbig, sizeof dbig, "%.*s", (int)strcspn(small, " :."), small); big = dbig; }
    rect(30, 520, 660, 220, BLACK);
    frame(30, 520, 660, 220, col); frame(32, 522, 656, 216, col);
    int w = text_w(big, 6);
    text_fit(30 + (660 - w) / 2, 545, big, 6, 640, col, BLACK);
    int w2 = text_w(small, 2); if (w2 > 620) w2 = 620;
    text_fit(30 + (660 - w2) / 2, 670, small, 2, 620, TXT, BLACK);
}
/* Mainline fbdev emulation (msmdrmfb) may offer only one screen's worth of memory (yres_virtual == yres):
 * then there is nothing to pan to. Draw into a RAM buffer and copy it over the visible screen instead. */
static int dbl_buf = 1;
static uint8_t *shadow;
static void flip(void (*fn)(void)) {
    if (!dbl_buf) {
        size_t sz = (size_t)v.yres * f.line_length;
        pb = shadow;
        clear_screen();
        fn();
        memcpy(p, shadow, sz);
        pb = p;                     /* later partial redraws go straight to the visible screen */
        return;
    }
    int back = 1 - cur_page;
    pb = p + (size_t)back * v.yres * f.line_length;
    clear_screen();
    fn();
    v.yoffset = back * v.yres;
    ioctl(fbfd, FBIOPAN_DISPLAY, &v);
    cur_page = back;
    pb = p + (size_t)cur_page * v.yres * f.line_length;
}
#include "lockscreens.h"
#include "ferdanet.h"
/* "Finna besta staðinn" (28 Nov): the uplink signal once a second, big, with the last minute as a line, so the
 * router can be carried around the room to where the hotel's Wi-Fi is strongest */
static int place_hist[60], place_n;
static long long place_next;
static int place_read(void) {
    FILE *fp = popen("/usr/sbin/iw dev wlan0 link 2>/dev/null", "r"); char b[160]; int sig = 0;
    while (fp && fgets(b, sizeof b, fp)) { char *q = strstr(b, "signal:"); if (q) sig = atoi(q + 7); }
    if (fp) pclose(fp); return sig;
}
static void draw_place(void) {
    if (now_ms() >= place_next) { place_next = now_ms() + 1000; int v = place_read();
        if (place_n < 60) place_hist[place_n++] = v; else { memmove(place_hist, place_hist + 1, 59 * sizeof(int)); place_hist[59] = v; } }
    int cur = place_n ? place_hist[place_n - 1] : 0; char l[96];
    text_bold = 1; text_fit(24, 20, "Finna besta staðinn", 3, 672, T_PRIMARY, BLACK); text_bold = 0;
    text_fit(24, 82, "Færðu mig hægt um. Hæsta talan vinnur.", 2, 672, T_SECOND, BLACK);
    if (!cur) { text_fit(24, 300, "Ekki tengt ytra neti.", 3, 672, ACC_AMBER, BLACK);
        { struct stat ls; if (stat("/etc/wifi-locks", &ls) == 0 && ls.st_size > 0) {   /* a locked transmitter that is gone: let go */
            text_fit(24, 380, "Ég er læstur á sendi sem sést ekki lengur.", 2, 672, T_SECOND, BLACK);
            button(12, 1020, 696, 110, "Opna sendilás", 2, 1); } }
        button(12, 1150, 696, 100, "Til baka", 2, 0); return; }
    int score = cur < -80 ? 1 : cur < -72 ? 2 : cur < -64 ? 3 : 4; uint32_t c = score >= 3 ? ST_OK : score == 2 ? ACC_AMBER : ST_ERR;
    for (int i = 0; i < 4; i++) { int bh = 40 + i * 40; rect(60 + i * 60, 380 - bh, 44, bh, i < score ? c : BAR_TRACK); }
    snprintf(l, sizeof l, "%d dBm", cur); text_bold = 1; text_fit(330, 250, l, 5, 380, c, BLACK); text_bold = 0;
    text_fit(330, 340, score >= 4 ? "Mjög gott" : score == 3 ? "Gott" : score == 2 ? "Sæmilegt" : "Veikt", 3, 380, c, BLACK);
    if (place_n >= 6) { int d = cur - place_hist[place_n - 6];   /* compared with 5 s ago */
        const char *t = d >= 3 ? "Betra en áðan" : d <= -3 ? "Verra en áðan" : "Svipað og áðan";
        text_fit(24, 430, t, 3, 672, d >= 3 ? ST_OK : d <= -3 ? ACC_AMBER : T_SECOND, BLACK); }
    int best = -200; for (int i = 0; i < place_n; i++) if (place_hist[i] > best) best = place_hist[i];
    snprintf(l, sizeof l, "Besta síðustu mínútu: %d dBm", best); text_fit(24, 500, l, 2, 672, T_SECOND, BLACK);
    /* last minute as a line: -90 at the bottom, -30 at the top */
    const int gx = 24, gy = 560, gw = 672, gh = 360;
    rect(gx, gy, gw, gh, CARD_BG); frame(gx, gy, gw, gh, CARD_EDGE);
    for (int i = 0; i < place_n; i++) { int v = place_hist[i]; if (v < -90) v = -90; if (v > -30) v = -30;
        int x = gx + 4 + (i + 60 - place_n) * (gw - 12) / 59,   /* newest at the right */ y = gy + gh - 6 - (v + 90) * (gh - 12) / 60;
        rect(x, y, 8, 8, v >= -64 ? ST_OK : v >= -72 ? ACC_AMBER : ST_ERR); }
    text_fit(gx + 8, gy + gh + 8, "fyrir mínútu", 2, 300, T_SECOND, BLACK); { int w = text_w("núna", 2); text_fit(gx + gw - w, gy + gh + 8, "núna", 2, 200, T_SECOND, BLACK); }
    text_fit(24, 960, "Gott: yfir -64 dBm. Undir -80 dBm er netið veikt.", 2, 672, T_SECOND, BLACK);
    {   /* lock to this transmitter (wifi-net.sh lock): no hopping between the hotel's access points */
        char ss[96] = "", lk[1024] = ""; read_str("/run/uplink-ssid", ss, sizeof ss); ss[strcspn(ss, "\n")] = 0;
        FILE *f = fopen("/etc/wifi-locks", "r"); int on = 0; char b[128];
        while (f && fgets(b, sizeof b, f)) { b[strcspn(b, "\n")] = 0; if (ss[0] && !strcmp(b, ss)) on = 1; }
        if (f) fclose(f); (void)lk;
        button(12, 1020, 696, 110, on ? "Læst á þennan sendi · opna lás" : "Læsa á þennan sendi", 2, on);
    }
    button(12, 1150, 696, 100, "Til baka", 2, 0);
}
/* backup network (28 Nov): which saved network to fall back to when the current one has no internet */
static char bk_list[7][96]; static int bk_n;
static void draw_backup(void) {
    char cur[96] = ""; read_str("/etc/backup-ssid", cur, sizeof cur); bk_n = 0;
    FILE *fp = fopen("/run/wifi-saved.txt", "r"); char b[128];
    while (fp && bk_n < 6 && fgets(b, sizeof b, fp)) { b[strcspn(b, "\r\n")] = 0; if (b[0]) snprintf(bk_list[bk_n++], sizeof bk_list[0], "%s", b); }
    if (fp) fclose(fp);
    text_bold = 1; text_fit(24, 20, "Varanet", 3, 672, T_PRIMARY, BLACK); text_bold = 0;
    text_fit(24, 82, "Ef netið hefur ekkert internet í 3 mín. skipti ég", 2, 672, T_SECOND, BLACK);
    text_fit(24, 116, "yfir á varanetið, t.d. heita reitinn í símanum þínum.", 2, 672, T_SECOND, BLACK);
    text_fit(24, 150, "Það notar gögn símans.", 2, 672, ACC_AMBER, BLACK);
    text_fit(24, 184, "Ég reyni aðalnetið aftur á 30 mín. fresti.", 2, 672, T_SECOND, BLACK);
    for (int i = 0; i < bk_n; i++) { int y = 240 + i * 100, on = !strcmp(cur, bk_list[i]);
    rrect(12, y, 696, 88, 14, on ? ACC_AMBER : CARD_BG, on ? ACC_AMBER : CARD_EDGE, 1);
        text_fit(32, y + 26, bk_list[i], 2, 560, on ? BLACK : T_PRIMARY, on ? ACC_AMBER : CARD_BG);
        if (on) text_fit(560, y + 26, "Varanet", 2, 140, BLACK, ACC_AMBER); }
    if (!bk_n) text_fit(24, 260, "Engin vistuð net. Tengstu heita reitnum einu sinni fyrst.", 2, 672, T_SECOND, BLACK);
    { int save = access("/etc/backup-nosave", F_OK) != 0;
      rrect(12, 920, 696, 92, 14, CARD_BG, save ? ST_OK : CARD_EDGE, 1);
      text_fit(32, 930, save ? "Spara gögn á varaneti: Á" : "Spara gögn á varaneti: Af", 2, 640, save ? ST_OK : T_PRIMARY, CARD_BG);
      text_fit(32, 966, save ? "Ferdanet takmarkað við 5 Mbit/s á varaneti" : "Fullur hraði á varaneti (getur kostað mikið)", 2, 640, T_SECOND, CARD_BG); }
    button(12, 1030, 696, 100, cur[0] ? "Ekkert varanet" : "Ekkert varanet valið", 2, 0);
    button(12, 1150, 696, 100, "Til baka", 2, 0);
}
static void backup_tap(int x, int y) {
    (void)x;
    if (y >= 1150) mode = M_WIFI;
    else if (y >= 920 && y < 1012) { if (access("/etc/backup-nosave", F_OK) == 0) unlink("/etc/backup-nosave"); else { FILE *fp = fopen("/etc/backup-nosave", "w"); if (fp) fclose(fp); }
        persist("/etc/backup-nosave");
        if (access("/run/on-backup", F_OK) == 0) { if (system("(/bin/sh /etc/qos.sh apply &)") == -1) {} } }
    else if (y >= 1030) { unlink("/etc/backup-ssid"); persist("/etc/backup-ssid"); if (system("(/bin/sh /etc/ev.sh 'Varanet: ekkert valið' &)") == -1) {} }
    else if (y >= 240) { int i = (y - 240) / 100; if (i < bk_n) { FILE *fp = fopen("/etc/backup-ssid", "w"); if (fp) { fprintf(fp, "%s\n", bk_list[i]); fclose(fp); persist("/etc/backup-ssid"); }
        char nm[96], cmd[200]; snprintf(nm, sizeof nm, "%s", bk_list[i]); for (char *q = nm; *q; q++) if (*q == '\'' || *q == '\\') *q = ' ';
        snprintf(cmd, sizeof cmd, "(/bin/sh /etc/ev.sh 'Varanet: %.80s' &)", nm); if (system(cmd) == -1) {} } }
    redraw_flag = 1;
}
/* VPN page (29 Nov): set up by logging in (QR to approve on the owner's phone), then Af / Á ótraustum netum / Alltaf */
static void draw_vpn(void) {
    char st[160] = "", mode_s[16] = ""; read_str("/run/vpn-status.txt", st, sizeof st); read_str("/etc/vpn-mode", mode_s, sizeof mode_s);
    int setup = access("/etc/tailscale/tailscaled.state", F_OK) == 0, m = !strcmp(mode_s, "off") ? 0 : !strcmp(mode_s, "always") ? 2 : 1;
    text_bold = 1; text_fit(24, 20, "VPN", 3, 672, T_PRIMARY, BLACK); text_bold = 0;
    text_fit(24, 82, "Dulkóðuð göng heim: enginn á netinu sér umferðina.", 2, 672, T_SECOND, BLACK);
    if (!setup) {
        char url[200] = ""; read_str("/run/vpn-login.txt", url, sizeof url);
        if (url[0] && !strncmp(url, "https://", 8)) {
            int n = qr_encode((const uint8_t *)url, (int)strlen(url));
            if (n) { int mod = 480 / (n + 8), side = mod * (n + 8), x0 = (720 - side) / 2, y0 = 150;
                rect(x0, y0, side, side, COL(255, 255, 255));
                for (int y = 0; y < n; y++) for (int x = 0; x < n; x++) if (qr_mod[y][x]) rect(x0 + (x + 4) * mod, y0 + (y + 4) * mod, mod, mod, BLACK);
                text_fit(24, y0 + side + 24, "Skannaðu með símanum og samþykktu.", 2, 672, T_PRIMARY, BLACK); }
        } else {
            text_fit(24, 160, "VPN er ekki uppsett.", 3, 672, ACC_AMBER, BLACK);
            text_fit(24, 230, "Ýttu á Skrá inn: þá birtist QR-kóði sem þú", 2, 672, T_SECOND, BLACK);
            text_fit(24, 264, "skannar og samþykkir á eigin reikningi.", 2, 672, T_SECOND, BLACK);
            button(12, 340, 696, 110, "Skrá inn í VPN", 2, 0);
        }
        button(12, 1150, 696, 100, "Til baka", 2, 0); return;
    }
    char *bar = strchr(st, '|'); text_fit(24, 130, bar ? bar + 1 : "VPN af", 2, 672, !strncmp(st, "on", 2) ? ST_OK : !strncmp(st, "error", 5) || vpn_block() ? ST_ERR : T_SECOND, BLACK);
    static const char *lab[3] = { "Af", "Ef Árásarvakt varar við", "Alltaf" };
    static const char *sub[3] = { "Beint út á netið", "Falsaður beinir eða falsað skírteini", "Öll umferð um göngin heim" };
    for (int i = 0; i < 3; i++) { int y = 200 + i * 150, on = i == m;
        rrect(12, y, 696, 132, 14, on ? ACC_AMBER : CARD_BG, on ? ACC_AMBER : CARD_EDGE, 1);
        text_bold = 1; text_fit(32, y + 22, lab[i], 3, 640, on ? BLACK : T_PRIMARY, on ? ACC_AMBER : CARD_BG); text_bold = 0;
        text_fit(32, y + 80, sub[i], 2, 640, on ? BLACK : T_SECOND, on ? ACC_AMBER : CARD_BG); }
    text_fit(24, 660, "Sjálfgefið. Vefur og öpp eru dulkóðuð hvort sem er;", 2, 672, T_SECOND, BLACK);
    text_fit(24, 694, "VPN felur líka hvert þú tengist, en hægir á.", 2, 672, T_SECOND, BLACK);
    { int strict = access("/etc/vpn-strict", F_OK) == 0;   /* strict switch (vpnguard.sh) */
      rrect(12, 760, 696, 132, 14, CARD_BG, strict ? ST_OK : CARD_EDGE, 1);
      text_bold = 1; text_fit(32, 776, strict ? "Loka á net ef VPN dettur: Á" : "Loka á net ef VPN dettur: Af", 2, 640, strict ? ST_OK : T_PRIMARY, CARD_BG); text_bold = 0;
      text_fit(32, 816, strict ? "Ekkert fer óvarið út. Innskráning á hótelið" : "Ef göngin detta fer umferðin beint út", 2, 640, T_SECOND, CARD_BG);
      text_fit(32, 850, strict ? "virkar samt (lokunin bíður á meðan)." : "á netið þar til þau koma aftur.", 2, 640, T_SECOND, CARD_BG); }
    if (vpn_block()) {   /* 3 Dec: strict guard is blocking: say what it does and what to do */
      rrect(12, 900, 696, 242, 14, CARD_BG, ST_ERR, 1);
      text_bold = 1; text_fit(32, 910, "VPN niðri: strangur hamur lokar á netið", 2, 660, ST_ERR, CARD_BG); text_bold = 0;
      text_fit(32, 944, "Ekkert fer út á hótelnetið, ekki heldur nafnaþjónn.", 2, 660, T_SECOND, CARD_BG);
      button(24, 986, 672, 72, "Bíða (tengist sjálft aftur)", 2, 0);
      button(24, 1064, 672, 72, "Slökkva á ströngum ham", 2, 1);
    }
    button(12, 1150, 696, 100, "Til baka", 2, 0);
}
static void vpn_tap(int x, int y) {
    (void)x; int setup = access("/etc/tailscale/tailscaled.state", F_OK) == 0;
    if (y >= 1150) { mode = M_HOME; detail = 5; }
    else if (!setup) { if (y >= 340 && y < 450) { if (system("(/bin/sh /etc/vpn.sh login >/dev/null 2>&1 &)") == -1) {} } }
    else if (vpn_block() && y >= 986 && y < 1058) { mode = M_HOME; detail = -1; }   /* "Bíða": the tunnel reconnects by itself (keepalive) */
    else if (vpn_block() && y >= 1064 && y < 1136) { unlink("/etc/vpn-strict"); persist("/etc/vpn-strict");
        if (system("(/bin/sh /etc/vpnguard.sh apply &)") == -1) {} }
    else if (y >= 760 && y < 892) { if (access("/etc/vpn-strict", F_OK) == 0) unlink("/etc/vpn-strict"); else { FILE *fp = fopen("/etc/vpn-strict", "w"); if (fp) fclose(fp); }
        persist("/etc/vpn-strict");
        if (system("(/bin/sh /etc/vpnguard.sh apply &)") == -1) {} }
    else if (y >= 200 && y < 650) { int i = (y - 200) / 150; static const char *mv[3] = { "off", "untrusted", "always" };
        FILE *fp = fopen("/etc/vpn-mode", "w"); if (fp) { fprintf(fp, "%s\n", mv[i]); fclose(fp); persist("/etc/vpn-mode"); }
        if (system(i == 0 ? "(/bin/sh /etc/vpn.sh off >/dev/null 2>&1; rm -f /run/vpn-auto-on) &" : i == 2 ? "(/bin/sh /etc/vpn.sh on >/dev/null 2>&1 &)" : "(/bin/sh /etc/vpn-auto.sh apply >/dev/null 2>&1 &)") == -1) {} }
    redraw_flag = 1;
}
/* Vandamálagreining (29 Nov): runs /etc/diag.sh, shows each check and then the verdict in plain words */
static int wrap_text(int x, int y, const char *t, int w, uint32_t fg, uint32_t bg) {   /* returns y after */
    char buf[600]; snprintf(buf, sizeof buf, "%s", t); char out[300] = ""; int nw = 0; char *sv = NULL;
    for (char *wd = strtok_r(buf, " ", &sv); wd; wd = strtok_r(NULL, " ", &sv)) {
        char cand[340]; snprintf(cand, sizeof cand, "%s%s%s", out, nw ? " " : "", wd);
        if (nw && text_w(cand, 2) > w) { text_fit(x, y, out, 2, w, fg, bg); y += 34; snprintf(out, sizeof out, "%s", wd); }
        else snprintf(out, sizeof out, "%s", cand);
        nw++; }
    if (nw) { text_fit(x, y, out, 2, w, fg, bg); y += 34; }
    return y;
}
static long long diag_restore_armed;
/* fault report (8 Dec): fb-ctl report-now with a summary; exec'd directly (no shell): the diagnosis verdict can hold an
 * SSID, which strangers choose */
static long long report_ms; static int report_queued;
static void send_fault_report(void) {
    char sum[300] = "Bilunarskýrsla af skjánum", ln[400]; FILE *f = fopen("/run/diag.txt", "r");
    if (f) { while (fgets(ln, sizeof ln, f)) if (!strncmp(ln, "V|", 2)) { ln[strcspn(ln, "\n")] = 0;
                 snprintf(sum, sizeof sum, "Bilunarskýrsla af skjánum. Greining: %.240s", ln + 2); break; }
             fclose(f); }
    fs_refresh(); report_queued = !(FS.valid && !strcmp(FS.up, "OK"));
    report_ms = now_ms();
#ifndef FB_HOST
    pid_t p = fork();   /* double fork: the grandchild is adopted by init, no zombie in fbtext */
    if (p == 0) { if (fork() != 0) _exit(0);
        setsid(); int dn = open("/dev/null", O_RDWR); if (dn >= 0) { dup2(dn, 0); dup2(dn, 1); dup2(dn, 2); }
        execl("/usr/sbin/fb-ctl", "fb-ctl", "report-now", sum, (char *)NULL); _exit(127); }
    if (p > 0) waitpid(p, NULL, 0);
#else
    fprintf(stderr, "[fbhost] report-now: %s\n", sum);
#endif
}
static void draw_diag(void) {
    text_bold = 1; text_fit(24, 20, "Vandamálagreining", 3, 672, T_PRIMARY, BLACK); text_bold = 0;
    FILE *f = fopen("/run/diag.txt", "r"); char ln[400], verdict[3][300]; int nv = 0, y = 128, running = access("/run/diag.lock", F_OK) == 0, any = 0;
    if (!f) {
        text_fit(24, 82, "Er netið hægt eða hikstar? Ég finn hvar vandinn", 2, 672, T_SECOND, BLACK);
        text_fit(24, 116, "liggur: merkið, netið hér, internetið eða ég.", 2, 672, T_SECOND, BLACK);
        text_fit(24, 170, "Tekur um hálfa mínútu og notar um 20 MB.", 2, 672, T_SECOND, BLACK);
        button(12, 240, 696, 130, running ? "Greini..." : "Byrja greiningu", 3, running);
    } else {
        while (fgets(ln, sizeof ln, f)) { ln[strcspn(ln, "\n")] = 0;
            char *p1 = strchr(ln, '|'); if (!p1) continue; *p1++ = 0;
            if (!strcmp(ln, "S")) { char *p2 = strchr(p1, '|'); if (p2 && !strncmp(p1, "running", 7)) text_fit(24, 82, p2 + 1, 2, 672, ACC_AMBER, BLACK);
                                    else if (p2) { char t[64]; snprintf(t, sizeof t, "Greint kl. %s UTC", p2 + 1); text_fit(24, 82, t, 2, 672, T_SECOND, BLACK); } }
            else if (!strcmp(ln, "R")) { char *p2 = strchr(p1, '|'), *p3 = p2 ? strchr(p2 + 1, '|') : NULL; if (!p3) continue; *p2 = 0; *p3 = 0;
                uint32_t c = !strcmp(p1, "ok") ? ST_OK : !strcmp(p1, "warn") ? ACC_AMBER : ST_ERR;
                if (y < 700) { rect(24, y + 10, 14, 14, c); text_fit(50, y, p2 + 1, 2, 300, T_PRIMARY, BLACK); text_fit(360, y, p3 + 1, 2, 350, T_SECOND, BLACK); y += 40; any = 1; } }
            else if (!strcmp(ln, "V") && nv < 3) snprintf(verdict[nv++], 300, "%s", p1);
        }
        fclose(f); (void)any;
        if (nv && !running) { int vy = y + 14; rect(12, vy, 696, 4, ACC_AMBER); vy += 18;
            text_bold = 1; text_fit(24, vy, "Niðurstaða", 2, 672, ACC_AMBER, BLACK); text_bold = 0; vy += 40;
            for (int i = 0; i < nv && vy < 880; i++) vy = wrap_text(24, vy, verdict[i], 672, T_PRIMARY, BLACK) + 10; }
    }
    {   /* 8 Dec (Neon): one tap sends a fault report (state + recent logs, redacted) to the cloud; the analysis comes
         * back as an ntfy message. Offline it waits in the queue and goes when the internet is back. */
        int recent = report_ms && now_ms() - report_ms < 60000;
        button(12, 910, 696, 100, recent ? (report_queued ? "Í biðröð · fer þegar netið kemur" : "Sent · svarið kemur í símann") : "Senda bilunarskýrslu", 2, recent);
    }
    if (f || running) button(12, 1030, 342, 100, running ? "Greini..." : "Greina aftur", 2, running);
    button(366, 1030, 342, 100, "Saga netsins", 2, 0);
    button(12, 1150, 696, 100, "Til baka", 2, 0);
}
static void diag_tap(int x, int y) {
    int running = access("/run/diag.lock", F_OK) == 0, have = access("/run/diag.txt", F_OK) == 0;
    if (y >= 1150) { mode = M_HOME; detail = 5; }
    else if (y >= 910 && y < 1010) { if (!report_ms || now_ms() - report_ms >= 60000) send_fault_report(); }
    else if (!running && ((!have && y >= 240 && y < 370) || (have && y >= 1030 && y < 1130 && x < 360))) {
        unlink("/run/diag.txt"); if (system("(/bin/sh /etc/diag.sh >/dev/null 2>&1 &)") == -1) {} }
    else if (y >= 1030 && y < 1130 && x >= 366) { mode = M_HISTORY; detail = -1; }
    redraw_flag = 1;
}
/* Kerfi og uppfærslur (29 Nov): versions, when updates were last checked, check now */
static long long about_check_ms;
static void draw_about(void) {
    char l[160], v[64] = "", u2[200] = ""; struct utsname un; uname(&un);
    text_bold = 1; text_fit(24, 20, "Kerfi og uppfærslur", 3, 672, T_PRIMARY, BLACK); text_bold = 0;
    read_str("/etc/update/version", v, sizeof v); v[strcspn(v, "\n")] = 0;
    rrect(12, 100, 696, 230, 14, CARD_BG, CARD_EDGE, 1);
    text_fit(32, 114, "Ferðabeinir", 2, 300, T_SECOND, CARD_BG);
    snprintf(l, sizeof l, "Útgáfa %s", v[0] ? v : "?");
    text_bold = 1; text_fit(32, 150, l, 3, 640, T_PRIMARY, CARD_BG); int vw = text_w(l, 3); text_bold = 0;
    if (strlen(v) >= 10) { snprintf(l, sizeof l, "frá %d.%d.", atoi((char[]){ v[6], v[7], 0 }), atoi((char[]){ v[4], v[5], 0 })); text_fit(32 + vw + 16, 164, l, 2, 640 - vw - 16, T_SECOND, CARD_BG); }
    text_fit(32, 214, "Linux-kjarni", 2, 300, T_SECOND, CARD_BG);
    snprintf(l, sizeof l, "%s", un.release); text_fit(32, 250, l, 2, 640, T_PRIMARY, CARD_BG);
    snprintf(l, sizeof l, "%s · %s", g_mainline ? "nýr kjarni (mainline)" : "gamli kjarninn (3.18, varaleið)", un.machine); text_fit(32, 286, l, 2, 640, T_SECOND, CARD_BG);
    /* updates */
    read_str("/run/update-status.txt", u2, sizeof u2); char *bar = strchr(u2, '|');
    int avail = !strncmp(u2, "sec", 3) || !strncmp(u2, "opt", 3), busy = about_check_ms && now_ms() - about_check_ms < 30000 && access("/run/update-cmd", F_OK) == 0;
    rrect(12, 360, 696, 300, 14, CARD_BG, avail ? ACC_AMBER : CARD_EDGE, 1);
    text_fit(32, 374, "Uppfærslur", 2, 300, T_SECOND, CARD_BG);
    text_bold = 1; text_fit(32, 410, avail ? "Uppfærsla í boði" : bar && !strncmp(u2, "fail", 4) ? "Villa í síðustu athugun" : "Engin uppfærsla bíður", 3, 640, avail ? ACC_AMBER : T_PRIMARY, CARD_BG); text_bold = 0;
    if (bar) text_fit(32, 474, bar + 1, 2, 640, T_SECOND, CARD_BG);
    { long t = 0; int r = -1; FILE *f = fopen("/run/update-last-check", "r"); if (f) { if (fscanf(f, "%ld %d", &t, &r) < 1) t = 0; fclose(f); }
      if (t) { time_t tt = t; struct tm *lt = gmtime(&tt); long ago = (long)(time(NULL) - t) / 60;
          if (ago < 2) snprintf(l, sizeof l, "Síðast athugað: rétt í þessu%s", r == 0 ? "" : " (náðist ekki í)");
          else if (ago < 120) snprintf(l, sizeof l, "Síðast athugað: fyrir %ld mín.%s", ago, r == 0 ? "" : " (náðist ekki í)");
          else snprintf(l, sizeof l, "Síðast athugað: %d.%d. kl. %02d:%02d UTC%s", lt->tm_mday, lt->tm_mon + 1, lt->tm_hour, lt->tm_min, r == 0 ? "" : " (náðist ekki í)");
      } else snprintf(l, sizeof l, "Ekki athugað síðan ég ræsti mig");
      text_fit(32, 516, l, 2, 640, r > 0 ? ACC_AMBER : T_SECOND, CARD_BG); }
    text_fit(32, 556, "Ég athuga sjálfur einu sinni á sólarhring.", 2, 640, T_SECOND, CARD_BG);
    text_fit(32, 590, "Ég set aðeins upp undirritaðar uppfærslur.", 2, 640, T_SECOND, CARD_BG);
    button(12, 690, 696, 110, busy ? "Leita..." : "Leita að uppfærslum núna", 2, busy);
    if (avail) button(12, 820, 696, 110, "Skoða og setja upp", 2, 1);
    {   /* undo settings: back to a daily snapshot (two taps), moved here from Greina */
        char sn[40] = ""; FILE *pp = popen("/bin/sh /etc/snapshot.sh info", "r"); if (pp) { if (fgets(sn, sizeof sn, pp)) sn[strcspn(sn, "\n")] = 0; pclose(pp); }
        if (sn[0]) { int armed = diag_restore_armed && now_ms() < diag_restore_armed; char bl[96];
            snprintf(bl, sizeof bl, armed ? "Ýttu aftur: Wi-Fi endurræsist" : "Setja stillingar eins og %s", sn);
            button(12, 960, 696, 100, bl, 2, armed); }
        else text_fit(24, 980, "Afrit af stillingum verður tilbúið eftir 12 klst.", 2, 672, T_SECOND, BLACK); }
    button(12, 1150, 696, 100, "Til baka", 2, 0);
}
static void about_tap(int x, int y) {
    (void)x; char u2[200] = ""; read_str("/run/update-status.txt", u2, sizeof u2); int avail = !strncmp(u2, "sec", 3) || !strncmp(u2, "opt", 3);
    if (y >= 1150) { mode = M_BEINIR_PAGE; pet_sub = 2; }
    else if (y >= 690 && y < 800) { FILE *f = fopen("/run/update-cmd", "w"); if (f) { fputs("check\n", f); fclose(f); } about_check_ms = now_ms(); }
    else if (avail && y >= 820 && y < 930) { mode = M_UPDATE; upd_until = now_ms() + 20000; }
    else if (y >= 960 && y < 1060) {
        if (diag_restore_armed && now_ms() < diag_restore_armed) { diag_restore_armed = 0; if (system("(/bin/sh /etc/snapshot.sh restore >/dev/null 2>&1 &)") == -1) {} }
        else diag_restore_armed = now_ms() + 5000; }
    redraw_flag = 1;
}
/* Saga netsins (29 Nov): how the current network behaved by hour of day (/etc/net-hours, nethist.sh) */
static void draw_history(void) {
    char ss[96] = "", ln[256], l[160]; read_str("/run/uplink-ssid", ss, sizeof ss); ss[strcspn(ss, "\n")] = 0;
    long m[24] = { 0 }, bd[24] = { 0 }, ps[24] = { 0 }, pn[24] = { 0 }, tot = 0;
    FILE *f = fopen("/run/net-hours", "r"); if (!f) f = fopen("/etc/net-hours", "r");   /* 30 Nov: RAM working copy first */
    while (f && fgets(ln, sizeof ln, f)) { char *c[8]; int k = 0; c[k++] = ln;
        for (char *q = ln; *q && k < 8; q++) if (*q == '\t') { *q = 0; c[k++] = q + 1; }
        if (k < 7 || strcmp(c[0], ss)) continue; int h = atoi(c[1]); if (h < 0 || h > 23) continue;
        m[h] += atol(c[2]); bd[h] += atol(c[3]); ps[h] += atol(c[4]); pn[h] += atol(c[5]); tot += atol(c[2]); }
    if (f) fclose(f);
    text_bold = 1; text_fit(24, 20, "Saga netsins", 3, 672, T_PRIMARY, BLACK); text_bold = 0;
    { char sn[96]; snprintf(sn, sizeof sn, "%s", ss); int L = (int)strlen(sn); while (L && sn[L - 1] == ' ') sn[--L] = 0;
      snprintf(l, sizeof l, "%s · eftir klukkustund sólarhringsins", sn[0] ? sn : "Ekkert net"); text_fit(24, 82, l, 2, 672, T_SECOND, BLACK); }
    /* 24 bars: height = minutes recorded (data), colour = share of bad minutes */
    long mx = 1; for (int i = 0; i < 24; i++) if (m[i] > mx) mx = m[i];
    const int gx = 24, gy = 160, gh = 320, bw = 26;
    rect(gx, gy, 672, gh, CARD_BG); frame(gx, gy, 672, gh, CARD_EDGE);
    for (int i = 0; i < 24; i++) { if (!m[i]) continue;
        int bh = (int)(m[i] * (gh - 20) / mx); if (bh < 6) bh = 6; double r = (double)bd[i] / m[i];
        rect(gx + 8 + i * 27, gy + gh - 10 - bh, bw - 4, bh, r > 0.10 ? ST_ERR : r > 0.02 ? ACC_AMBER : ST_OK); }
    for (int i = 0; i < 24; i += 6) { snprintf(l, sizeof l, "%02d", i); text_fit(gx + 8 + i * 27, gy + gh + 8, l, 2, 60, T_SECOND, BLACK); }
    text_fit(24, 530, "Hæð: hve mikið ég hef mælt. Litur: grænt gott,", 2, 672, T_SECOND, BLACK);
    text_fit(24, 564, "gult stundum ótengt, rautt oft ótengt.", 2, 672, T_SECOND, BLACK);
    int y = 630;
    if (tot < 60) { wrap_text(24, y, "Of lítið mælt enn. Ég skrái á mínútu fresti; eftir nokkrar klukkustundir sést mynstrið.", 672, T_PRIMARY, BLACK); }
    else {
        long b = 0; for (int i = 0; i < 24; i++) b += bd[i];
        snprintf(l, sizeof l, "Mælt: %ld klst. · ótengt %ld %% tímans", tot / 60, tot ? b * 100 / tot : 0); text_fit(24, y, l, 2, 672, T_PRIMARY, BLACK); y += 44;
        int wh = -1; long wp = -1; for (int i = 0; i < 24; i++) if (pn[i] && ps[i] / pn[i] > wp) { wp = ps[i] / pn[i]; wh = i; }
        if (wh >= 0) { snprintf(l, sizeof l, "Hægast kl. %02d-%02d: %ld ms að meðaltali", wh, (wh + 1) % 24, wp); text_fit(24, y, l, 2, 672, T_SECOND, BLACK); y += 44; }
        char pat[64] = ""; FILE *pp = popen("/bin/sh /etc/nethist.sh pattern", "r"); if (pp) { if (fgets(pat, sizeof pat, pp)) pat[strcspn(pat, "\n")] = 0; pclose(pp); }
        if (pat[0]) { snprintf(l, sizeof l, "Netið dettur oftast út kl. %s. Þá getur varanet hjálpað (Ytra net > Varanet).", pat); wrap_text(24, y + 10, l, 672, ACC_AMBER, BLACK); }
        else wrap_text(24, y + 10, "Ekkert mynstur: netið hefur ekki verið verra á neinum tíma sólarhrings.", 672, T_SECOND, BLACK);
    }
    button(12, 1150, 342, 100, "Til baka", 2, 0);
    button(366, 1150, 342, 100, "Ferðadagbók", 2, 0);
}
static void history_tap(int x, int y) { if (y >= 1150) mode = x < 360 ? M_DIAG : M_JOURNAL; redraw_flag = 1; }
/* Ferðadagbók (29 Nov): stays on networks over the last 48 h, newest first (/etc/ferdalog, nethist.sh) */
static long long jr_clear_armed;
static void jr_row(int y, long st, long en, const char *ss, long mins, long bad, long ping, const char *fl, int open) {
    char city[48], l[200], a[16], b[16]; long off = tz_off(city, sizeof city); time_t t1 = st + off, t2 = en + off;
    struct tm m1 = *gmtime(&t1), m2 = *gmtime(&t2);
    snprintf(a, sizeof a, "%02d:%02d", m1.tm_hour, m1.tm_min); snprintf(b, sizeof b, "%02d:%02d", m2.tm_hour, m2.tm_min);
    rrect(12, y, 696, 104, 14, CARD_BG, open ? ST_OK : CARD_EDGE, 1);
    char sn[96]; snprintf(sn, sizeof sn, "%s", ss); { int L = (int)strlen(sn); while (L && sn[L - 1] == ' ') sn[--L] = 0; }
    text_bold = 1; text_fit(28, y + 8, sn, 2, 400, T_PRIMARY, CARD_BG); text_bold = 0;
    snprintf(l, sizeof l, "%d.%d. %s-%s", m1.tm_mday, m1.tm_mon + 1, a, open ? "núna" : b);
    { int w = text_w(l, 2); text_fit(690 - w, y + 8, l, 2, 280, T_SECOND, CARD_BG); }
    double r = mins ? (double)bad / mins : 0; const char *q = r > 0.10 ? "slæmt" : r > 0.02 ? "stundum ótengt" : "gott";
    char ex[80] = ""; if (strchr(fl, 'p')) strcat(ex, " · innskráning"); if (strchr(fl, 'b')) strcat(ex, " · varanet"); if (strchr(fl, 'a')) strcat(ex, " · ÁRÁS");
    if (ping >= 0) snprintf(l, sizeof l, "%ld klst. %ld mín. · %s · %ld ms%s", mins / 60, mins % 60, q, ping, ex);
    else snprintf(l, sizeof l, "%ld klst. %ld mín. · %s%s", mins / 60, mins % 60, q, ex);
    text_fit(28, y + 56, l, 2, 660, strchr(fl, 'a') ? ST_ERR : r > 0.10 ? ACC_AMBER : T_SECOND, CARD_BG);
}
static void draw_journal(void) {
    text_bold = 1; text_fit(24, 20, "Ferðadagbók", 3, 672, T_PRIMARY, BLACK); text_bold = 0;
    int off = access("/etc/ferdalog-off", F_OK) == 0;
    text_fit(24, 82, off ? "Slökkt: ég skrái ekkert." : "Net sem ég hef verið á, nýjast efst. Geymt á mér í eitt ár.", 2, 672, T_SECOND, BLACK);
    char ln[300]; int y = 130, n = 0; char rows[24][300];
    FILE *f = fopen("/run/ferdalog", "r"); if (!f) f = fopen("/etc/ferdalog", "r"); { int tot = 0;   /* 30 Nov: a year of history now: keep the newest 24 (ring buffer, rows in file order) */
      while (f && fgets(ln, sizeof ln, f)) { ln[strcspn(ln, "\n")] = 0; snprintf(rows[tot % 24], 300, "%s", ln); tot++; }
      if (f) fclose(f);
      if (tot > 24) { char tmp[24][300]; for (int i = 0; i < 24; i++) memcpy(tmp[i], rows[(tot + i) % 24], 300); memcpy(rows, tmp, sizeof tmp); }
      n = tot < 24 ? tot : 24; }
    { FILE *c = fopen("/run/journal.cur", "r");   /* the open stay first */
      if (c && fgets(ln, sizeof ln, c)) { char *v[7] = { 0 }; int k = 0; v[k++] = ln; ln[strcspn(ln, "\n")] = 0;
          for (char *q = ln; *q && k < 7; q++) if (*q == '\t') { *q = 0; v[k++] = q + 1; }
          if (k >= 6) { long pn = atol(v[5]); jr_row(y, atol(v[0]), (long)time(NULL), v[1], atol(v[2]), atol(v[3]), pn ? atol(v[4]) / pn : -1, k > 6 ? v[6] : "", 1); y += 116; } }
      if (c) fclose(c); }
    for (int i = n - 1; i >= 0 && y < 960; i--) { char *v[8] = { 0 }; int k = 0; char *r = rows[i]; v[k++] = r;
        for (char *q = r; *q && k < 8; q++) if (*q == '\t') { *q = 0; v[k++] = q + 1; }
        if (k >= 7) { jr_row(y, atol(v[0]), atol(v[1]), v[2], atol(v[3]), atol(v[4]), atol(v[5]), v[6], 0); y += 116; } }
    if (y == 130) text_fit(24, 150, "Ekkert skráð enn.", 2, 672, T_SECOND, BLACK);
    int armed = jr_clear_armed && now_ms() < jr_clear_armed;
    button(12, 1030, 342, 100, armed ? "Ýttu aftur: eyða" : "Eyða dagbók", 2, armed);
    button(366, 1030, 342, 100, off ? "Kveikja á skráningu" : "Slökkva á skráningu", 2, 0);
    button(12, 1150, 696, 100, "Til baka", 2, 0);
}
static void journal_tap(int x, int y) {
    if (y >= 1150) mode = M_HISTORY;
    else if (y >= 1030 && y < 1130 && x < 360) {
        if (jr_clear_armed && now_ms() < jr_clear_armed) { jr_clear_armed = 0; if (system("/bin/sh /etc/nethist.sh clear") == -1) {} }
        else jr_clear_armed = now_ms() + 5000; }
    else if (y >= 1030 && y < 1130) { if (access("/etc/ferdalog-off", F_OK) == 0) unlink("/etc/ferdalog-off");
        else { FILE *f = fopen("/etc/ferdalog-off", "w"); if (f) fclose(f); persist("/etc/ferdalog-off"); if (system("/bin/sh /etc/nethist.sh clear") == -1) {} } }
    redraw_flag = 1;
}
static void enter_night(void) { night_mode = 1; locked = 1; lock_drag = 0; mode = M_HOME; detail = -1; page = 0; set_bl_level(NIGHT_BL); redraw_flag = 1; }
/* web page login code (28 Nov): shown over everything while it is valid (webvakt writes /run/web-code.txt) */
static int web_code(char *out, int max) {
    FILE *fp = fopen("/run/web-code.txt", "r"); char c[16] = ""; long until = 0; int ok = 0;
    if (fp) { if (fscanf(fp, "%15s %ld", c, &until) == 2 && time(NULL) < until) { snprintf(out, max, "%s", c); ok = 1; } fclose(fp); }
    return ok;
}
static void draw_web_code(const char *c) {
    rrect(30, 380, 660, 420, 20, CARD_BG, ACC_AMBER, 2);
    { const char *t = "Kóði fyrir vefsíðuna"; int w = text_w(t, 3); text_fit(360 - w / 2, 410, t, 3, 620, T_PRIMARY, CARD_BG); }
    char sp[16]; snprintf(sp, sizeof sp, "%.3s %.3s", c, c + 3);
    text_bold = 1; { int w = text_w(sp, 5); text_fit(360 - w / 2, 520, sp, 5, 620, ACC_AMBER, CARD_BG); } text_bold = 0;
    { const char *t = "Sláðu hann inn á vefsíðunni. Gildir í 2 mín."; int w = text_w(t, 2); if (w > 620) w = 620; text_fit(360 - w / 2, 700, t, 2, 620, T_SECOND, CARD_BG); }
}
static void draw(void) {
    progress_shown = 0;   /* set again if this frame draws the progress card */
    breg_n = 0;           /* buttons register themselves again as they are drawn */
    clear_screen();
    { char wc[16]; if (web_code(wc, sizeof wc)) { if (locked) draw_lock(); draw_web_code(wc); return; } }
    if (pw_confirm_until && now_ms() < pw_confirm_until) { draw_poweroff(); return; }   /* 9 Dec: its own screen */
    if (locked && !pair_active()) { if (night_mode) draw_night(); else draw_lock(); return; }
    if (mode == M_FLIGHT && now_ms() > confirm_until) mode = M_HOME;
    if (mode == M_UPDATE && now_ms() > upd_until) mode = M_HOME;
    if (mode == M_UPDATE) { draw_update_confirm(); return; }
    if (mode == M_QR && now_ms() > qr_until) mode = qr_back == 3 ? M_ARRIVE : qr_back == 2 ? M_FERDANET : qr_back ? M_WIFI : M_HOME;
    if (pair_active()) { draw_pair(); return; }
    if (mode == M_NEWSESSION) { draw_newsession(); return; }
    if (mode == M_TREND) { draw_trend(); return; }
    if (mode == M_BATHIST) { draw_bathist(); return; }
    if (mode == M_DEVICES) { draw_devices(); return; }
    if (mode == M_FERDANET) { draw_ferdanet(); return; }
    if (mode == M_FN_DEVICE) { draw_fn_device(); return; }
    if (mode == M_ALLOWANCE) { draw_cap(); return; }
    if (mode == M_PLACE) { draw_place(); return; }
    if (mode == M_BACKUP) { draw_backup(); return; }
    if (mode == M_VPN) { draw_vpn(); return; }
    if (mode == M_DIAG) { draw_diag(); return; }
    if (mode == M_ABOUT) { draw_about(); return; }
    if (mode == M_HISTORY) { draw_history(); return; }
    if (mode == M_JOURNAL) { draw_journal(); return; }
    if (mode == M_ARRIVE) { draw_arrive(); return; }
    if (mode == M_WEBQR) { draw_webqr(); return; }
    if (mode == M_BEINIR) { draw_pet(); return; }
    if (mode == M_BEINIR_PAGE) { draw_pet_page(); return; }
    if (mode == M_BT) { draw_bt(); return; }
    if (mode == M_QR) { draw_qr(); return; }
    if (mode == M_FLIGHT) { draw_confirm(); return; }
    if (mode == M_WIFI) { draw_wifi_list(); draw_toast(); return; }
    if (mode == M_KEYBOARD) { draw_keyboard(); return; }
    if (page == 0 && detail >= 0) {
        char path[64]; snprintf(path, sizeof path, "/run/detail-%d.txt", detail);
        int rb = detail == 5;   /* 8 Dec (Neon): always offered on Tengivakt (was: only when the self-test agreed); two taps */
        detail_page(path, rb ? 930 : (detail == 2 || detail == 3) ? 920 : detail == 5 ? 1010 : 1130);
        if (detail == 2) {   /* 8 Dec (Neon): pause ad blocking 15 min when a site breaks; it comes back by itself */
            long st = read_int("/run/adblock-paused", -1); char pl[64];
            if (st >= 0) { long left = 900 - (ui_mono_now() - st); if (left < 0) left = 0;
                snprintf(pl, sizeof pl, "Hlé: %ld mín. eftir · snertu til að kveikja", (left + 59) / 60); }
            else snprintf(pl, sizeof pl, "Gera hlé á auglýsingavörn í 15 mín.");
            button(12, 930, 696, 80, pl, 2, st >= 0);
        }
        if (rb) { int armed = det_rst_armed && now_ms() < det_rst_armed;
                  button(12, 940, 696, 80, armed ? "Aftur? (Wi-Fi fer af í hálfa mín.)" : "Endurræsa Wi-Fi", 2, armed || wifi_restart_offered()); }   /* amber only when advised */
        if (detail == 2) {   /* 1 Dec: strong ad and tracker blocking for everything (HaGeZi PRO), optional */
            int on = access("/etc/adblock-strong", F_OK) == 0, busy = access("/run/adblock-strong-busy", F_OK) == 0;
            button(12, 1030, 696, 100, busy ? "Augnablik..." : on ? "Öflug vörn: Á (snertu til að slökkva)" : "Öflug vörn: AF (snertu til að kveikja)", 2, on && !busy);
        }
        if (detail == 3) {
            button(12, 930, 696, 80, "Ferðadagbók", 2, 0);
            button(12, 1030, 224, 100, "Tæki", 2, 0); button(248, 1030, 224, 100, "Atburðaskrá", 2, 0); button(484, 1030, 224, 100, "Árásarvakt", 2, 0);
        }
        if (detail == 5) {
            int von = access("/etc/vpn-on", F_OK) == 0, armed = vpn_armed && now_ms() < vpn_armed;
            button(12, 1030, 168, 100, portal_state() ? "Opna vafra" : "Innskrá", 2, 0);
            button(188, 1030, 168, 100, von ? ((vpn_error() || vpn_block()) ? "VPN: villa" : "VPN: á") : "VPN", 2, 0); (void)armed;
            button(364, 1030, 168, 100, access("/run/diag.lock", F_OK) == 0 ? "Greini..." : "Greina", 2, 0);
            button(540, 1030, 168, 100, "Staður", 2, 0);
        }
        button(12, 1150, 696, 100, "Til baka", 2, 0);
        return;
    }
    if (page == 0) draw_dashboard();
    else if (page == 1) text_page_wrap("/run/screen1.txt", 1240);
    else text_page_wrap("/run/screen2.txt", 1240);
    { char cp[8]; int on = env_get("CAPTIVE", cp, sizeof cp) ? cp[0] == '1' : access("/run/captive", F_OK) == 0;
      if (on && page != 0) text_fit(16, (int)v.yres - 40, "INNSKRÁNING", 2, 300, AMB, BLACK); }   /* 8 Dec: on home it overlapped the dock; the uplink card says it */
    draw_toast();
}
static int qr_visible(void) { char ns[8]; read_str("/run/netstate.txt", ns, sizeof ns); return !flight_on() && !restart_on() && ap_on_air() && strncmp(ns, "ok|", 3) == 0; }
static int portal_state(void) { char ns[16]; read_str("/run/netstate.txt", ns, sizeof ns); return strncmp(ns, "portal|", 7) == 0; }
static void open_browser(void) { if (system("(/bin/sh /etc/browser.sh start >/dev/null 2>&1 &)") == -1) {} }
#include "arrive.h"
/* ---- 30 Nov (owner's spec "beinir-doom"): Doom as a separate process. fbtext stops drawing and reading input,
 * starts it with oom_score_adj 800 and nice 15 (the router's services always win), and watches battery and heat once a
 * second. Exit 0 = back to Beinir, 42 = power key (lock and screen off at once), 2 = no WAD. ---- */
#define DOOM_BIN "/opt/play/doom/beinir-doom"
#define DOOM_DIR "/data/play/doom"
static pid_t game_pid; static long long game_term_at, game_msg_until; static const char *game_msg;
static const char *game_label = "Doom";   /* name of the running game, for messages */
static const char *doom_wad(void) {
    static const char *w[] = { DOOM_DIR "/wads/freedoom1.wad", DOOM_DIR "/wads/doom1.wad", "/opt/play/doom/wads/freedoom1.wad" };
    for (unsigned i = 0; i < sizeof w / sizeof w[0]; i++) if (access(w[i], R_OK) == 0) return w[i];
    return NULL;
}
static int doom_available(void) { return access(DOOM_BIN, X_OK) == 0; }
/* 1 Dec: Amstrad CPC emulator: /opt/play/cpc/beinir-cpc <file>, games added by hand to CPC_DIR/games. */
#define CPC_BIN "/opt/play/cpc/beinir-cpc"
#define CPC_DIR "/data/play/cpc"
static int cpc_available(void) { return access(CPC_BIN, X_OK) == 0; }
static int cpc_ext(const char *n) {
    size_t l = strlen(n); static const char *x[] = { ".dsk", ".cdt", ".sna", ".cpr" };
    for (int i = 0; i < 4; i++) if (l > 4 && strcasecmp(n + l - 4, x[i]) == 0) return 1;
    return 0;
}
static int cpc_cmp(const void *a, const void *b) { return strcasecmp((const char *)a, (const char *)b); }
static void cpc_scan(void) {
    DIR *d = opendir(CPC_DIR "/games"); struct dirent *e; static char all[64][96]; int n = 0;
    while (d && (e = readdir(d)) && n < 64) if (e->d_name[0] != '.' && cpc_ext(e->d_name) && strlen(e->d_name) < 96) strcpy(all[n++], e->d_name);
    if (d) closedir(d);
    qsort(all, n, sizeof all[0], cpc_cmp);
    cpc_n = n > 8 ? 8 : n; for (int i = 0; i < cpc_n; i++) strcpy(cpc_names[i], all[i]);
}
/* Start a game as a separate process: fbtext stops drawing and reading input. Same rules for every game: oom_score_adj
 * 800, nice 15, CPUs 5-7 only (CPU0 takes the Wi-Fi interrupts), CPU cap lifted until it ends. */
static int game_lowpower;   /* the running "game" is the dream screensaver: no audio, no cpu-boost, no CPU pinning */
static void launch_game(const char *bin, char *const argv[], const char *workdir, const char *label, int lowpower) {
    char cmd[128]; snprintf(cmd, sizeof cmd, "(/bin/sh /etc/ev.sh 'Beinir: %s ræstur' &)", label); if (system(cmd) == -1) {}
    game_lowpower = lowpower;
    if (!lowpower) {
        if (system("(/bin/sh /etc/audio.sh on >/dev/null 2>&1 &)") == -1) {}   /* sound in the background; the game opens
                                                                                  the device when it is ready */
        if (system("(/bin/sh /etc/cpu-boost.sh on >/dev/null 2>&1 &)") == -1) {}
    }
    pid_t p = fork();
    if (p == 0) {
        for (int fd = 3; fd < 1024; fd++) close(fd);
        FILE *o = fopen("/proc/self/oom_score_adj", "w"); if (o) { fputs("800", o); fclose(o); }
        setpriority(PRIO_PROCESS, 0, 15);
        if (!lowpower) { unsigned long mask = 0xE0; syscall(SYS_sched_setaffinity, 0, sizeof mask, &mask); }   /* CPUs 5,6,7 */
        mkdir(workdir, 0755); if (chdir(workdir) != 0) { mkdir("/tmp/game", 0755); if (chdir("/tmp/game") != 0) {} }
        setenv("HOME", workdir, 1);
        execv(bin, argv); _exit(127);
    }
    if (p > 0) { game_pid = p; game_term_at = 0; game_label = label; }
}
static void launch_doom(void) {
    const char *wad = doom_wad();
    if (!wad) { game_msg = "Vantar freedoom1.wad í " DOOM_DIR "/wads/"; game_msg_until = now_ms() + 6000; redraw_flag = 1; return; }
    char *const av[] = { "beinir-doom", "-iwad", (char *)wad, NULL };
    launch_game(DOOM_BIN, av, DOOM_DIR, "Doom", 0);
}
static void launch_cpc(int i) {
    if (i < 0 || i >= cpc_n) return;
    static char path[160]; snprintf(path, sizeof path, CPC_DIR "/games/%s", cpc_names[i]);
    char *const av[] = { "beinir-cpc", path, NULL };
    launch_game(CPC_BIN, av, CPC_DIR, "CPC", 0);
}
/* 1 Dec: Duke Nukem 3D (EDuke32, shareware data in DUKE_DIR/grp); the binary picks its own paths with no arguments */
#define DUKE_BIN "/opt/play/duke3d/beinir-duke3d"
#define DUKE_DIR "/data/play/duke3d"
static int duke_available(void) { return access(DUKE_BIN, X_OK) == 0 && (access(DUKE_DIR "/grp/DUKE3D.GRP", R_OK) == 0 || access(DUKE_DIR "/grp/duke3d.grp", R_OK) == 0); }
static void launch_duke(void) { char *const av[] = { "beinir-duke3d", NULL }; launch_game(DUKE_BIN, av, DUKE_DIR, "Duke", 0); }
/* 2 Dec: Draumahamur: "beinir-dream", the nightstand screensaver. Same supervision as the games (exit 0 = back, 42 = power key,
 * battery/heat guard in game_watch) but low power: no cpu-boost, no audio, no CPU pinning. It reads the backlight itself and
 * restores it on exit; fbtext writes the level the UI would have into /run/dream-bl-orig first (the real level can be 0 when the
 * screen was off) and restores it once more after waitpid, whatever way the child ended. Auto-start: /etc/dream-auto exists
 * (toggle on the Sofa page), UI on the home or Beinir screen, on the charger, no touch for 2 minutes. */
#define DREAM_BIN "/opt/play/dream/beinir-dream"
#define DREAM_DIR "/data/play/dream"
#define DREAM_IDLE_MS (2LL * 60 * 1000)
#define DREAM_ORIG "/run/dream-bl-orig"
static int dream_available(void) { return access(DREAM_BIN, X_OK) == 0; }
static int dream_auto_on(void) { return access("/etc/dream-auto", F_OK) == 0; }
static void dream_auto_toggle(void) {
    if (dream_auto_on()) unlink("/etc/dream-auto"); else { FILE *f = fopen("/etc/dream-auto", "w"); if (f) { fclose(f); } }
    sync();
}
static int dream_bl_saved = -1;   /* what launch_dream wrote: the child unlinks the file when it ends cleanly */
static void launch_dream(void) {
    dream_bl_saved = night_mode ? NIGHT_BL : dim ? 30 : 200;
    FILE *f = fopen(DREAM_ORIG, "w"); if (f) { fprintf(f, "%d\n", dream_bl_saved); fclose(f); }
    char *const av[] = { "beinir-dream", NULL };
    launch_game(DREAM_BIN, av, DREAM_DIR, "Draumur", 1);
}
static int dream_restore_bl(void) {   /* 1 = the level was put back */
    int v = read_int(DREAM_ORIG, -1); unlink(DREAM_ORIG);
    if (v < 0) { v = dream_bl_saved; } dream_bl_saved = -1;
    if (v < 0) return 0;
    set_bl_level(v); return 1;
}
static void game_ended(int status) {
    int code = WIFEXITED(status) ? WEXITSTATUS(status) : -1;
    game_pid = 0; redraw_flag = 1; last_touch = now_ms();
    int was_dream = game_lowpower, bl_back = 0; game_lowpower = 0;
    if (was_dream) bl_back = dream_restore_bl();   /* whatever way it ended: the screen gets its light back */
    else if (system("(/bin/sh /etc/cpu-boost.sh off >/dev/null 2>&1 &)") == -1) {}
    if (code == 43) { pw_confirm_open(now_ms()); }   /* 9 Dec: power key held 2 s in the dream: power-off screen */
    if (code == 42) { locked = 1; lock_drag = 0; mode = M_HOME; detail = -1; page = 0; forced_off = 1; }   /* power key: pocket safe */
    else { screen_off = 0; forced_off = 0; if (!bl_back) set_backlight(1); if (!was_dream) dim = 0; if (was_dream) awake_until = now_ms() + 30000;
           if (code == 2) { game_msg = !strcmp(game_label, "CPC") ? "Leikjaskrá fannst ekki eða er ólesanleg" : !strcmp(game_label, "Duke") ? "Vantar DUKE3D.GRP í " DUKE_DIR "/grp/" : "Vantar freedoom1.wad í " DOOM_DIR "/wads/"; game_msg_until = now_ms() + 6000; } }
    char cmd[96]; snprintf(cmd, sizeof cmd, "(/bin/sh /etc/ev.sh 'Beinir: %s lokað (%d)' &)", game_label, code); if (system(cmd) == -1) {}
}
static int game_adopted;   /* a game left running by an earlier fbtext (restarted while playing): not our child */
static void game_adopt(void) {
    DIR *d = opendir("/proc"); struct dirent *e; char p[64], c[32];
    while (d && (e = readdir(d))) {
        if (e->d_name[0] < '1' || e->d_name[0] > '9') continue;
        snprintf(p, sizeof p, "/proc/%s/comm", e->d_name); read_str(p, c, sizeof c); c[strcspn(c, "\n")] = 0;
        int doom = !strcmp(c, "beinir-doom"), cpc = !strcmp(c, "beinir-cpc"), duke = !strcmp(c, "beinir-duke3d"), dream = !strcmp(c, "beinir-dream");
        if (doom || cpc || duke || dream) { game_pid = atoi(e->d_name); game_adopted = 1; game_term_at = 0; game_label = doom ? "Doom" : cpc ? "CPC" : dream ? "Draumur" : "Duke";
                           game_lowpower = dream;
                           if (!dream && system("(/bin/sh /etc/cpu-boost.sh on >/dev/null 2>&1 &)") == -1) {}   /* no-op if still boosted */
                           break; }
    }
    if (d) closedir(d);
}
/* 9 Dec: a weak USB source (SDP: a PC or car port, 500 mA) cannot carry the dream screen: status stays "Charging" while the
 * battery drains, so the dream ran on until battery-guard powered off at 6 %. On SDP below DREAM_SDP_START % no auto-start,
 * below DREAM_SDP_STOP % a running dream ends. The charger supply is the smbchg node, never the fuel gauge (cannot hang). */
#define DREAM_SDP_START 40
#define DREAM_SDP_STOP 35
static int weak_usb(void) {
    char u[64] = ""; read_str("/sys/class/power_supply/qcom-smbchg-usb/usb_type", u, sizeof u);
    if (!strstr(u, "[SDP]")) return 0;
    return read_int("/sys/class/power_supply/qcom-smbchg-usb/input_current_limit", 500000) < 900000;
}
/* Auto-start of Draumahamur, called every pass of the main loop (throttled to once per 3 s): instead of letting the screen time out */
static void dream_auto_check(void) {
    static long long next; long long t = now_ms(); if (t < next) return; next = t + 3000;
    if (game_pid > 0 || forced_off || !dream_auto_on() || !dream_available()) return;
    if (mode != M_HOME && mode != M_BEINIR) return;
    if (t - last_touch < DREAM_IDLE_MS) return;
    if (pair_active() || pw_confirm_until || access("/run/web-code.txt", F_OK) == 0 || access("/run/browser-active", F_OK) == 0) return;
    char pp[160], st[32]; snprintf(pp, sizeof pp, "%s/status", ps_dir); read_str(pp, st, sizeof st);
    if (!st[0] || !strcmp(st, "Discharging") || !strcmp(st, "Unknown")) return;   /* only on the charger (Charging, Full, Not charging) */
    snprintf(pp, sizeof pp, "%s/capacity", ps_dir);
    if (weak_usb() && read_int(pp, 0) < DREAM_SDP_START) return;
    launch_dream();
}
static void game_watch(void) {
    int st = 0;
    if (game_adopted) { if (kill(game_pid, 0) != 0) { game_adopted = 0; game_ended(0); } }
    else { pid_t r = waitpid(game_pid, &st, WNOHANG); if (r == game_pid) { game_ended(st); return; } }
    if (game_pid <= 0) return;
    if (game_term_at) { if (now_ms() - game_term_at > 1500) kill(game_pid, SIGKILL); return; }
    char pp[160], s[24] = ""; snprintf(pp, sizeof pp, "%s/capacity", ps_dir); int cap = read_int(pp, 100);
    snprintf(pp, sizeof pp, "%s/status", ps_dir); read_str(pp, s, sizeof s);
    char t[16] = ""; int hot = env_get("TEMP_BATT", t, sizeof t) && atoi(t) >= 45;
    int weak = game_lowpower && cap < DREAM_SDP_STOP && weak_usb();   /* dream on a weak USB source */
    if ((cap < 15 && strcmp(s, "Charging") != 0) || hot || weak) {
        static char gm[80]; snprintf(gm, sizeof gm, hot ? "%s lokað: síminn var orðinn heitur" : weak ? "%s lokað: hleðslutækið er of veikt" : "%s lokað: rafhlaðan er að tæmast", game_label);
        game_msg = gm;
        game_msg_until = now_ms() + 8000; kill(game_pid, SIGTERM); game_term_at = now_ms();
    }
}

/* 30 Nov (Neon UI #7): type a long Wi-Fi password on your own phone instead of the on-screen keys. The QR opens the
 * router's web page (/wifi, port 8080) on Ferdanet; it asks for the 6-digit code, which then shows on this screen. */
static void draw_webqr(void) {
    char pf[24] = "192.168.43"; read_str("/run/fn-prefix", pf, sizeof pf); pf[strcspn(pf, "\n")] = 0;
    char url[80]; snprintf(url, sizeof url, "http://%s.1:8080/wifi", pf);
    text_bold = 1; text_fit(24, 24, "Slá inn í símanum þínum", 3, 672, T_PRIMARY, BLACK); text_bold = 0;
    text_fit(24, 96, "1. Tengdu símann við Ferdanet.", 2, 672, T_SECOND, BLACK);
    text_fit(24, 132, "2. Skannaðu kóðann með myndavélinni.", 2, 672, T_SECOND, BLACK);
    text_fit(24, 168, "3. Sláðu inn kóðann sem birtist hér á skjánum.", 2, 672, T_SECOND, BLACK);
    text_fit(24, 204, "4. Veldu netið og sláðu inn lykilorðið þar.", 2, 672, T_SECOND, BLACK);
    int n = qr_encode((const uint8_t *)url, (int)strlen(url));
    if (n) { int mod = 520 / (n + 8), side = mod * (n + 8), x0 = (720 - side) / 2, y0 = 270;
        rect(x0, y0, side, side, COL(255, 255, 255));
        for (int y = 0; y < n; y++) for (int x = 0; x < n; x++) if (qr_mod[y][x]) rect(x0 + (x + 4) * mod, y0 + (y + 4) * mod, mod, mod, BLACK);
        int w = text_w(url, 2); text_fit((720 - w) / 2, y0 + side + 20, url, 2, 680, T_SECOND, BLACK); }
    button(12, 1150, 696, 100, "Til baka í lyklaborðið", 2, 0);
}
/* the hero's primary action (uplink card and strip): one place, so the strip and the card always do the same */
static void ui_do_action(int a) {
    switch (a) {
    case ACT_PICK_NET: if (system("(/bin/sh /etc/wifi-net.sh scan >/dev/null 2>&1 &)") == -1) {} mode = M_WIFI; break;
    case ACT_LOGIN: mode = M_ARRIVE; break;
    case ACT_REJOIN: if (system("(/usr/sbin/fb-ctl rejoin >/dev/null 2>&1 &)") == -1) {} break;
    case ACT_RESUME: if (system("(/usr/sbin/fb-ctl rejoin >/dev/null 2>&1 &)") == -1) {} break;
    case ACT_FLIGHT_OFF: if (system("(/bin/sh /etc/flight.sh off >/dev/null 2>&1 &)") == -1) {} break;
    case ACT_RESTART_WIFI: if (system("(/usr/sbin/fb-ctl restart-wifi >/dev/null 2>&1 &)") == -1) {} break;
    default: break;
    }
}
static void strip_tap(void) {
    char upd[200] = ""; int k = strip_kind(upd, sizeof upd);
    if (k == S_CAM) { set_ack(); mode = M_DEVICES; }
    else if ((k == S_PORTAL || k == S_NOLINK || k == S_PAUSED || k == S_NOINET) && FS.valid && UV.action) ui_do_action(UV.action);   /* v2: same action as the uplink card */
    else if (k == S_PORTAL || k == S_NOLINK || k == S_PAUSED) mode = M_ARRIVE;   /* 30 Nov: the arrival guide */
    else if (k == S_VPN && vpn_block()) mode = M_VPN;   /* 3 Dec: the page explains the strict guard and offers the way out */
    else if (k == S_VPN) { detail = 5; if (system("(/bin/sh /etc/pingtest.sh >/dev/null 2>&1 &)") == -1) {} }
    else if (k == S_NOINET) { if (system("(/bin/sh /etc/wifi-net.sh scan >/dev/null 2>&1 &)") == -1) {} mode = M_WIFI; }
    else if (k == S_UPDATE) { mode = M_UPDATE; upd_until = now_ms() + 20000; }
    else if (k == S_CAP) mode = M_FERDANET;
    else if (k == S_APDOWN) { if (ap_dfs_blocked()) { if (system("(/bin/sh /etc/wifi-net.sh scan >/dev/null 2>&1 &)") == -1) {} mode = M_WIFI; } else mode = M_FERDANET; }   /* radar channel: pick another network; else the Ferdanet page has the restart button */
    else if (k == S_AUTO) { detail = 5; unlink("/run/auto-note"); }
    redraw_flag = 1;
}
static void handle_tap(int x, int y) {
    if (pair_active()) { pair_tap(x, y); return; }
    if (locked) { lock_hint_until = now_ms() + 2500; redraw_flag = 1; return; }
    if (progress_tap(x, y)) return;
    if (mode == M_NEWSESSION) { newsession_tap(x, y); return; }
    if (mode == M_TREND) { if (y >= 1150) { mode = M_HOME; } redraw_flag = 1; return; }
    if (mode == M_BATHIST) { if (y >= 1150) mode = M_HOME; redraw_flag = 1; return; }
    if (mode == M_DEVICES) { devices_tap(x, y); return; }
    if (mode == M_FERDANET) { ferdanet_tap(x, y); return; }
    if (mode == M_FN_DEVICE) { fn_device_tap(x, y); return; }
    if (mode == M_ALLOWANCE) { cap_tap(x, y); return; }
    if (mode == M_BACKUP) { backup_tap(x, y); return; }
    if (mode == M_VPN) { vpn_tap(x, y); return; }
    if (mode == M_DIAG) { diag_tap(x, y); return; }
    if (mode == M_ABOUT) { about_tap(x, y); return; }
    if (mode == M_HISTORY) { history_tap(x, y); return; }
    if (mode == M_JOURNAL) { journal_tap(x, y); return; }
    if (mode == M_ARRIVE) { arrive_tap(x, y); return; }
    if (mode == M_WEBQR) { if (y >= 1150) mode = M_KEYBOARD; redraw_flag = 1; return; }
    if (mode == M_PLACE) {
        if (y >= 1020 && y < 1130) {   /* lock / unlock this transmitter */
            char ss[96] = ""; read_str("/run/uplink-ssid", ss, sizeof ss); ss[strcspn(ss, "\n")] = 0;
            FILE *f = fopen("/etc/wifi-locks", "r"); int on = 0; char b[128];
            while (f && fgets(b, sizeof b, f)) { b[strcspn(b, "\n")] = 0; if (ss[0] && !strcmp(b, ss)) on = 1; }
            if (f) fclose(f);
            if (!place_n || !place_hist[place_n - 1]) on = 1;   /* not connected: the button means "unlock" */
            if (system(on ? "/bin/sh /etc/wifi-net.sh unlock >/dev/null 2>&1" : "/bin/sh /etc/wifi-net.sh lock >/dev/null 2>&1") == -1) {}
        }
        else if (y >= 1150) { mode = pet_return ? M_BEINIR_PAGE : M_HOME; pet_return = 0; }
        redraw_flag = 1; return; }
    if (mode == M_BEINIR || mode == M_BEINIR_PAGE) { pet_tap(x, y); return; }
    if (mode == M_BT) { bt_tap(x, y); return; }
    if (mode == M_QR) { mode = qr_back == 3 ? M_ARRIVE : qr_back == 2 ? M_FERDANET : qr_back ? M_WIFI : M_HOME; redraw_flag = 1; return; }
    if (mode == M_FLIGHT) { confirm_tap(x, y); return; }
    if (mode == M_UPDATE) { update_tap(x, y); return; }
    if (mode != M_HOME) { wifi_tap(x, y); return; }
    if (detail >= 0 && y >= 1150) {   /* "Til baka": Netöryggi sub-pages return to Netöryggi, the rest to where they came from */
        if (detail == 6 || detail == 4 || detail == 9) detail = 3; else { detail = -1; if (pet_return) { mode = M_BEINIR; pet_return = 0; } }
        redraw_flag = 1; return; }
    if (detail == 3 && y >= 930 && y < 1010) { detail = 9; redraw_flag = 1; return; }
    if (detail == 3 && y >= 1030 && y < 1130) {
        if (x < 240) { detail = -1; mode = M_DEVICES; }
        else if (x < 478) detail = 6;
        else detail = 4;
        redraw_flag = 1; return; }
    if (detail == 2 && y >= 1030 && y < 1130) {
        if (access("/run/adblock-strong-busy", F_OK) != 0) {
            int on = access("/etc/adblock-strong", F_OK) == 0;
            if (system(on ? "(: > /run/adblock-strong-busy; /bin/sh /etc/adblock-strong.sh off; rm -f /run/adblock-strong-busy) >/dev/null 2>&1 &"
                          : "(: > /run/adblock-strong-busy; /bin/sh /etc/adblock-strong.sh on; rm -f /run/adblock-strong-busy) >/dev/null 2>&1 &") == -1) {}
        }
        redraw_flag = 1; return; }
    if (detail == 2 && y >= 930 && y < 1010) {   /* ad-block pause on/off (fb/adpause.sh) */
        if (system(access("/run/adblock-paused", F_OK) == 0 ? "(/bin/sh /etc/fb/adpause.sh off >/dev/null 2>&1 &)"
                                                             : "(/bin/sh /etc/fb/adpause.sh on >/dev/null 2>&1 &)") == -1) {}
        redraw_flag = 1; return; }
    if (detail == 5 && y >= 940 && y < 1020) {   /* restart Wi-Fi (always offered, 8 Dec), same path as wifiwatch.sh */
        if (det_rst_armed && now_ms() < det_rst_armed) { det_rst_armed = 0; wifi_restart_now(); detail = -1; }
        else det_rst_armed = now_ms() + 5000;
        redraw_flag = 1; return; }
    if (detail == 5 && y >= 1030 && y < 1130) {
        if (x < 184) { if (portal_state()) open_browser(); else if (system("(/bin/sh /etc/captive.sh on >/dev/null 2>&1 &)") == -1) {} detail = -1; }
        else if (x >= 536) { detail = -1; mode = M_PLACE; place_n = 0; }                                 /* find the best spot */
        else if (x >= 360) { detail = -1; mode = M_DIAG; }   /* 29 Nov: troubleshooting (includes the speed test) */
        else { detail = -1; mode = M_VPN; }   /* 29 Nov: VPN page (modes) instead of a toggle */
        redraw_flag = 1; return; }
    if (detail >= 0) return;   /* other taps on a detail page do nothing (no more closing by accident) */
    if (page == 0 && detail < 0 && y >= STRIP_Y && y < STRIP_Y + STRIP_H) { strip_tap(); return; }
    if (page == 0 && detail < 0 && y >= UPL_Y && y < UPL_Y + UPL_H && FS.valid && strcmp(FS.up, "OK") && UV.action && y >= UPL_Y + 152) {
        ui_do_action(UV.action); redraw_flag = 1; return; }   /* v2: the hero's primary button */
    if (page == 0 && detail < 0 && y >= UPL_Y && y < UPL_Y + UPL_H) {   /* uplink strip -> Tengivakt */
        detail = 5; if (system("(/bin/sh /etc/pingtest.sh >/dev/null 2>&1 &)") == -1) {} redraw_flag = 1; return; }
    if (page == 0 && y >= T4_Y && y < T4Y[1] + T4_H) {      /* four core tiles */
        int c = x < 360 ? 0 : 1, r = y < T4Y[1] ? 0 : 1, low = (y - T4Y[r]) > 120;   /* low: the "›" line */
        if (r == 0 && c == 0) { mode = M_FERDANET; fn_showpw = 0; }                             /* Ferdanet page */
        else if (r == 0 && c == 1) { if (low) { mode = M_BT; forget_armed = 0; }           /* Ytra net: Bluetooth */
                                     else { if (system("(/bin/sh /etc/wifi-net.sh scan >/dev/null 2>&1 &)") == -1) {} mode = M_WIFI; } }
        else if (r == 1 && c == 0) detail = low ? 2 : 3;                                /* Netöryggi (› = auglýsingavörn) */
        else if (low) { detail = -1; mode = M_DIAG; }   /* v3 "Hjálp" tile: › = diagnosis + fault report */
        else { detail = 5; if (system("(/bin/sh /etc/pingtest.sh >/dev/null 2>&1 &)") == -1) {} }
        redraw_flag = 1; return;
    }
    if (page == 0 && detail < 0 && y >= VIT_Y && y < VIT_Y + 130) {   /* a vital card -> its 6 h trend */
        trend_var = x < 240 ? 0 : x < 476 ? 1 : 2; mode = M_TREND; redraw_flag = 1; return; }
    if (page == 0 && y >= BB_Y && y < BB_Y + BB_H) {
        int idx = x < bb_x[1] - 6 ? 0 : x < bb_x[2] - 6 ? 1 : x < bb_x[3] - 6 ? 2 : 3;
        if (idx == 1 && !qr_visible()) return;
        flash_idx = idx; flash_until = now_ms() + 350;
        if (idx == 0) { mode = M_FLIGHT; confirm_until = now_ms() + 10000; }
        else if (idx == 1) { mode = M_QR; qr_until = now_ms() + 60000; qr_back = 0; }
        else if (idx == 2) { if (system("(/bin/sh /etc/browser.sh start pv:start >/dev/null 2>&1 &)") == -1) {} }   /* 30 Nov: light browsing; 2 Dec: opens the browser's start page (frequent sites + search) */
        else { mode = M_BEINIR; detail = -1; pet_last_mood = 0; }
        redraw_flag = 1; return;
    }
    long long t = now_ms();
    if (page == 0 && detail < 0 && x < 500 && y < 100) { enter_night(); return; }   /* the clock: nightstand */
    if (page == 0 && detail < 0 && x >= 600 && y < 140) { mode = M_BATHIST; redraw_flag = 1; return; }   /* 1 Dec: the battery: 48 h history */
    if (x >= 500 && x < 600 && y < 140) { dim = !dim; set_backlight(!dim); redraw_flag = 1; return; }
    if (t - last_tap_ms < 500) { page = (page + 1) % NPAGES; last_tap_ms = -10000; redraw_flag = 1; }
    else last_tap_ms = t;
}
static int pressed_idx = -1;
static void press_feedback(int x, int y) {   /* light the touched button now, straight on the visible screen */
    if (mode == M_BEINIR || mode == M_KEYBOARD) return;   /* these draw their own feedback */
    for (int i = breg_n - 1; i >= 0; i--)
        if (x >= breg[i].x && x < breg[i].x + breg[i].w && y >= breg[i].y && y < breg[i].y + breg[i].h) {
            int n = breg_n; uint32_t lt = COL(242, 239, 233);
            rect(breg[i].x, breg[i].y, breg[i].w, breg[i].h, lt);
            text_bold = 1; int tw = text_w(breg[i].label, breg[i].scale); if (tw > breg[i].w - 8) tw = breg[i].w - 8;
            text_fit(breg[i].x + (breg[i].w - tw) / 2, breg[i].y + breg[i].h / 2 - 8 * breg[i].scale, breg[i].label, breg[i].scale, breg[i].w - 8, BLACK, lt);
            text_bold = 0; breg_n = n; pressed_idx = i; return;
        }
}
static void touch_event_core(struct input_event *e) {
    if (e->type == EV_KEY && e->code == BTN_TOUCH && e->value == 1) {
        if (screen_off) { swallow = 1; return; }   /* 29 Nov (pocket): only the power key wakes a dark screen */
        awake_until = now_ms() + 30000; last_touch = now_ms(); forced_off = 0;
    }
    if (swallow) { if (e->type == EV_KEY && e->code == BTN_TOUCH && e->value == 0) swallow = 0; return; }
    if (e->type == EV_ABS && e->code == ABS_MT_POSITION_X) { cur_x = e->value; if (locked && down && lock_track) { lock_drag = cur_x - start_x; redraw_flag = 1; } }
    else if (e->type == EV_ABS && e->code == ABS_MT_POSITION_Y) cur_y = e->value;
    else if (e->type == EV_KEY && e->code == BTN_TOUCH) {
        if (e->value == 1 && night_mode && !(cur_y >= LK_Y - 30 && cur_y < LK_Y + LK_H + 30)) {   /* touch wakes the dim nightstand, still locked */
            night_mode = 0; set_backlight(!dim); redraw_flag = 1; swallow = 1; return; }
        if (e->value == 1 && !locked) press_feedback(cur_x, cur_y);
        if (e->value == 1) { down = 1; start_x = cur_x; start_y = cur_y; start_ms = now_ms();
            lock_track = locked && cur_y >= LK_Y - 30 && cur_y < LK_Y + LK_H + 30 && cur_x >= LK_X - 20 && cur_x < LK_X + LK_W; lock_drag = 0; }
        else if (down && locked && lock_track) {
            down = 0; lock_track = 0;
            int dx = cur_x - start_x, dy = cur_y - start_y; long long dur = now_ms() - start_ms;
            int on_handle = start_x < LK_X + LK_H + 20;
            if (pw_confirm_until && now_ms() < pw_confirm_until && dx * 100 >= (LK_W - LK_H) * 65) {
                FILE *ef = fopen("/run/poweroff-by-user", "w"); if (ef) fclose(ef);
                if (system("/bin/sh /etc/ev.sh 'Slökkt á mér af notanda (strokið)'; /bin/sh /etc/flush.sh; sync; echo o > /proc/sysrq-trigger") == -1) {} }
            if (pw_confirm_until) { pw_confirm_until = 0; lock_drag = 0; redraw_flag = 1; }
            else if (dx * 100 >= (LK_W - LK_H) * 65 || (on_handle && dur >= 1000 && dx * dx + dy * dy < 40 * 40)) { locked = 0; mode = M_HOME; detail = -1; if (night_mode) { night_mode = 0; set_backlight(!dim); } }
            lock_drag = 0; redraw_flag = 1;
        }
        else if (down) {
            down = 0;
            int dx = cur_x - start_x, dy = cur_y - start_y;
            long long dur = now_ms() - start_ms;
            if (mode == M_BEINIR_PAGE && (pet_sub == 3 || pet_sub == 6) && how_npg > 1 && dx * dx > 120 * 120 && dx * dx > 4 * dy * dy) {
                how_pg = (how_pg + (dx < 0 ? 1 : how_npg - 1)) % how_npg; redraw_flag = 1;   /* swipe: left = next page */
            } else if (dur < 800 && dx * dx + dy * dy < 60 * 60) handle_tap(start_x, start_y);   /* 30 Nov: was 350 ms, too quick for slow taps */
            if (pressed_idx >= 0) { pressed_idx = -1; redraw_flag = 1; }   /* take the press highlight away */
        }
    }
}
/* volume keys (gpio-keys): three presses within 2 s. Up: screen off. Down: the creature on/off. */
static int open_keys_named(const char *want) {
    DIR *d = opendir("/sys/class/input"); struct dirent *e; char p2[160], nm[64], dv[32]; int fd = -1;
    if (!d) return -1;
    while ((e = readdir(d))) {
        if (strncmp(e->d_name, "event", 5)) continue;
        snprintf(p2, sizeof p2, "/sys/class/input/%s/device/name", e->d_name); read_str(p2, nm, sizeof nm);
        if (strcmp(nm, want)) continue;
        snprintf(p2, sizeof p2, "/sys/class/input/%s/dev", e->d_name); read_str(p2, dv, sizeof dv);
        unsigned ma, mi; if (sscanf(dv, "%u:%u", &ma, &mi) != 2) break;
        snprintf(p2, sizeof p2, "/dev/input/%s", e->d_name);
        if (access(p2, F_OK) != 0) mknod(p2, S_IFCHR | 0600, makedev(ma, mi));
        fd = open(p2, O_RDONLY | O_NONBLOCK); break;
    }
    closedir(d); return fd;
}
/* touch screen: 3.18 has it at a fixed node; mainline numbers inputs differently, so look it up by name */
static int open_touch(void) {
    if (!g_mainline) return open(TOUCH_DEV, O_RDONLY | O_NONBLOCK);
    return open_keys_named(TOUCH_NAME);
}
/* Some touch drivers report only ABS_MT_TRACKING_ID and no BTN_TOUCH: derive BTN_TOUCH from it, but only
 * while no real BTN_TOUCH has ever been seen, so devices that send both are not counted twice. */
static void touch_event_core(struct input_event *e);
/* 29 Nov: the three touch keys under the screen (the touchscreen reports them as KEY_LEFTMETA, KEY_F1, KEY_F2, left to right; measured):
   left = back one step, middle = home (hold: lock the screen), right = Tengivakt (hold: Greina).
   On the lock screen they do nothing, except that middle wakes the dim nightstand. */
#define TK_BACK KEY_LEFTMETA
#define TK_HOME KEY_F1
#define TK_INFO KEY_F2
#define NAVH 16
static int nav_m[NAVH], nav_d[NAVH], nav_s[NAVH], nav_n, nav_last_m = -1, nav_last_d, nav_last_s, nav_skip;
static void nav_track(void) {   /* called each loop: remember where we came from */
    if (locked) { nav_n = 0; nav_last_m = -1; return; }
    if (mode == M_HOME && detail < 0) nav_n = 0;   /* home is the root */
    if (mode != nav_last_m || detail != nav_last_d || pet_sub != nav_last_s) {
        if (!nav_skip && nav_last_m >= 0 && !(nav_last_m == M_HOME && nav_last_d < 0 && mode == M_HOME && detail < 0)) {
            if (nav_n == NAVH) { memmove(nav_m, nav_m + 1, (NAVH - 1) * sizeof(int)); memmove(nav_d, nav_d + 1, (NAVH - 1) * sizeof(int)); memmove(nav_s, nav_s + 1, (NAVH - 1) * sizeof(int)); nav_n--; }
            nav_m[nav_n] = nav_last_m; nav_d[nav_n] = nav_last_d; nav_s[nav_n] = nav_last_s; nav_n++; }
        nav_skip = 0; nav_last_m = mode; nav_last_d = detail; nav_last_s = pet_sub; }
}
static void go_home(void) { mode = M_HOME; detail = -1; page = 0; nav_n = 0; nav_skip = 1; redraw_flag = 1; }
static void touchkey(int code, int held) {
    if (screen_off) return;                                        /* pocket: the keys never wake a dark screen */
    awake_until = now_ms() + 30000; last_touch = now_ms(); forced_off = 0;
    if (locked) { if (code == TK_HOME && night_mode) { night_mode = 0; set_backlight(!dim); redraw_flag = 1; } return; }
    if (mode == M_KEYBOARD) { if (code == TK_HOME && !held) go_home(); return; }
    if (code == TK_BACK) {                                         /* back */
        if (nav_n) { nav_n--; mode = nav_m[nav_n]; detail = nav_d[nav_n]; pet_sub = nav_s[nav_n]; nav_skip = 1; redraw_flag = 1; }
        else go_home();
    } else if (code == TK_HOME) {                                  /* home; hold: lock */
        if (held) { go_home(); locked = 1; lock_drag = 0; } else go_home();
    } else if (code == TK_INFO) {                                  /* Tengivakt; hold: Greina */
        if (held) { mode = M_DIAG; detail = -1; } else { mode = M_HOME; detail = 5; }
        redraw_flag = 1;
    }
}
static void touchkey_event(struct input_event *e) {
    static long long down_at[3]; int i = e->code == TK_BACK ? 0 : e->code == TK_HOME ? 1 : 2;
    if (e->value == 1) down_at[i] = now_ms();
    else if (e->value == 0 && down_at[i]) { touchkey(e->code, now_ms() - down_at[i] >= 700); down_at[i] = 0; }
}
static void touch_event(struct input_event *e) {
    static int saw_btn;

    if (e->type == EV_KEY && (e->code == TK_BACK || e->code == TK_HOME || e->code == TK_INFO)) { touchkey_event(e); return; }
    if (e->type == EV_KEY && e->code == BTN_TOUCH) saw_btn = 1;
    if (g_mainline && !saw_btn && e->type == EV_ABS && e->code == ABS_MT_TRACKING_ID) {
        static int tracking;
        int dn = e->value >= 0;
        if (dn == tracking) return;
        tracking = dn;
        struct input_event s = *e; s.type = EV_KEY; s.code = BTN_TOUCH; s.value = dn;
        touch_event_core(&s); return;
    }
    touch_event_core(e);
}
static void pw_confirm_open(long long t) {
    screen_off = 0; forced_off = 0; last_touch = t; awake_until = t + 30000;
    locked = 1; lock_drag = 0; night_mode = 0; set_backlight(1); pw_confirm_until = t + 15000; redraw_flag = 1;
}
static void pw_hold_check(void) {   /* main loop: power key still held for PW_HOLD_MS -> confirm screen now */
    if (pw_hold_at && !pw_hold_fired && now_ms() - pw_hold_at >= PW_HOLD_MS) { pw_hold_fired = 1; pw_confirm_open(now_ms()); }
    if (pw_confirm_until) {   /* countdown once a second; back to the lock screen when it runs out */
        static long long shown; long long sec = now_ms() / 1000;
        if (now_ms() >= pw_confirm_until) { pw_confirm_until = 0; lock_drag = 0; redraw_flag = 1; }
        else if (sec != shown) { shown = sec; redraw_flag = 1; }
    }
}
static void key_event(struct input_event *e) {
    static long long t_up[3], t_dn[3]; static int i_up, i_dn;
    if (e->type != EV_KEY) return;
    long long t = now_ms();
    /* 29 Nov (pocket): hold the power key 2 s -> a swipe-to-power-off screen; a short press acts on release.
       9 Dec (owner): the screen opens as soon as the 2 s are up, still held (pw_hold_check() in the main loop). */
    if (e->code == KEY_POWER && e->value == 1) { pw_hold_at = t; pw_hold_fired = 0; return; }
    if (e->code == KEY_POWER && e->value == 0) {
        long long held = pw_hold_at ? t - pw_hold_at : 0; int fired = pw_hold_fired;
        pw_hold_at = 0; pw_hold_fired = 0;
        if (fired) return;                                   /* the confirm screen is already up */
        if (held >= PW_HOLD_MS) { pw_confirm_open(t); return; }   /* the loop was late: open it now */
        if (!held) return;                                   /* a release without our press (e.g. after a game) */
    }
    else if (e->value != 1) return;
    if (e->code == KEY_POWER) {   /* short press (28 Nov): lock; on the lock screen: screen off; screen off: wake to the lock */
        if (screen_off || forced_off) { forced_off = 0; last_touch = t; awake_until = t + 30000; locked = 1; lock_drag = 0; }
        else if (!locked && !pair_active()) { locked = 1; lock_drag = 0; mode = M_HOME; detail = -1; page = 0; }
        else if (locked && !pair_active()) forced_off = 1;
        redraw_flag = 1; return;
    }
    if (e->code == KEY_VOLUMEUP) {
        t_up[i_up % 3] = t; i_up++;
        if (i_up >= 3 && t - t_up[(i_up - 3) % 3] < 2000) { forced_off = 1; i_up = 0; }
    } else if (e->code == KEY_VOLUMEDOWN) {
        t_dn[i_dn % 3] = t; i_dn++;
        if (i_dn >= 3 && t - t_dn[(i_dn - 3) % 3] < 2000) {
            i_dn = 0; forced_off = 0; last_touch = t; awake_until = t + 30000;
            if (mode == M_BEINIR || mode == M_BEINIR_PAGE) mode = M_HOME; else { mode = M_BEINIR; detail = -1; pet_last_mood = 0; }
            redraw_flag = 1;
        }
    }
}
static void init_hw(void) {
    struct utsname u;
    g_mainline = !(uname(&u) == 0 && strncmp(u.release, "3.", 2) == 0);
    if (g_mainline) {
        ps_dir = "/run/batt";   /* 8 Dec: battd mirror; the driver itself can hang (pmi8994_fg) and freeze the screen */
        bl_path = "/sys/class/backlight/backlight/brightness";
        bl_min = 10;
    }
}
int main(void) {
    init_hw();
    set_backlight(1);   /* a restart never leaves the screen at the nightstand level (29 Nov) */
    fbfd = open("/dev/fb0", O_RDWR);
    if (fbfd < 0) { perror("open fb0"); return 1; }
    if (ioctl(fbfd, FBIOGET_VSCREENINFO, &v) || ioctl(fbfd, FBIOGET_FSCREENINFO, &f)) { perror("ioctl"); return 1; }
    p = mmap(0, f.smem_len, PROT_READ | PROT_WRITE, MAP_SHARED, fbfd, 0);
    if (p == MAP_FAILED) { perror("mmap"); return 1; }
    if (g_mainline) {
        sh_r = v.red.offset; sh_g = v.green.offset; sh_b = v.blue.offset;
        if (v.yres_virtual < 2 * v.yres || f.smem_len < 2 * (size_t)v.yres * f.line_length) {
            dbl_buf = 0; shadow = malloc((size_t)v.yres * f.line_length);
            if (!shadow) { perror("malloc"); return 1; }
        }
        fprintf(stderr, "fbtext: mainline, fb %ux%u bpp %u r/g/b shifts %u/%u/%u, %s buffer\n", v.xres, v.yres, v.bits_per_pixel, sh_r, sh_g, sh_b, dbl_buf ? "double" : "single (shadow)");
    }
    int tfd = open_touch();
    int kfd = open_keys_named("gpio-keys");     /* volume up */
    int pfd = open_keys_named(g_mainline ? "pm8941_resin" : "qpnp_pon");   /* volume down (PMIC RESIN) [3.18: and power] */
    int wfd = g_mainline ? open_keys_named("pm8941_pwrkey") : -1;   /* power key (3.18: in qpnp_pon above) */
    long long next_open = now_ms() + 2000;
    last_touch = now_ms();
#ifdef FB_HOST
    if (getenv("FB_HOST_PWCONFIRM")) { locked = 1; pw_confirm_until = now_ms() + 45000; }   /* render the power-off screen (a warm frame = +30 s) */
#endif
    pb = p; flip(draw);
    long long next = now_ms() + 5000;
    game_adopt();   /* 30 Nov: Doom still running from before a restart: leave the screen to it */
    for (;;) {
        nav_track();   /* every pass, also on the Beinir screen (it skips the normal redraw path) */
        struct pollfd pf[4] = { { .fd = tfd, .events = POLLIN }, { .fd = kfd, .events = POLLIN }, { .fd = pfd, .events = POLLIN }, { .fd = wfd, .events = POLLIN } };
        int r = poll(pf, 4, pw_hold_at ? 100 : pw_confirm_until ? 250 : (mode == M_BEINIR && !screen_off) ? 120 : 500);   /* negative fds are skipped */
        if (game_pid > 0) {   /* 30 Nov: Doom owns screen and touch; check on it once a second (router first) */
            struct input_event ev[64];
            for (int i = 0; i < 4; i++) if (pf[i].fd >= 0) while (read(pf[i].fd, ev, sizeof ev) > 0) {}
            down = 0; last_touch = now_ms(); screen_off = 0;
            static long long gnext; if (now_ms() >= gnext) { gnext = now_ms() + 1000; game_watch(); }
            usleep(200000); continue;
        }
        { static int browsing = 0;   /* the login browser (browser.sh) owns screen and touch: draw nothing, drop input */
          if (access("/run/browser-active", F_OK) == 0) {
              struct input_event ev[64];
              for (int i = 0; i < 4; i++) if (pf[i].fd >= 0) while (read(pf[i].fd, ev, sizeof ev) > 0) {}
              if (!browsing) { browsing = 1; screen_off = 0; forced_off = 0; set_backlight(1); dim = 0; }
              down = 0; last_touch = now_ms(); usleep(250000); continue;
          }
          if (browsing) { browsing = 0; detail = -1; mode = M_HOME; redraw_flag = 1; last_touch = now_ms(); } }
        dream_auto_check();
        pw_hold_check();
        if (pfd >= 0 && r > 0 && (pf[2].revents & POLLIN)) {
            struct input_event ev[16]; ssize_t n;
            while ((n = read(pfd, ev, sizeof ev)) > 0)
                for (size_t i = 0; i < (size_t)n / sizeof(ev[0]); i++) key_event(&ev[i]);
        }
        if (wfd >= 0 && r > 0 && (pf[3].revents & POLLIN)) {
            struct input_event ev[16]; ssize_t n;
            while ((n = read(wfd, ev, sizeof ev)) > 0)
                for (size_t i = 0; i < (size_t)n / sizeof(ev[0]); i++) key_event(&ev[i]);
        }
        if (tfd >= 0 && r > 0 && (pf[0].revents & POLLIN)) {
            struct input_event ev[64]; ssize_t n;
            while ((n = read(tfd, ev, sizeof ev)) > 0)
                for (size_t i = 0; i < (size_t)n / sizeof(ev[0]); i++) touch_event(&ev[i]);
        }
        if (kfd >= 0 && r > 0 && (pf[1].revents & POLLIN)) {
            struct input_event ev[16]; ssize_t n;
            while ((n = read(kfd, ev, sizeof ev)) > 0)
                for (size_t i = 0; i < (size_t)n / sizeof(ev[0]); i++) key_event(&ev[i]);
        }
        {
            char pp[160]; snprintf(pp, sizeof pp, "%s/capacity", ps_dir);
            int cap = read_int(pp, 100);
            char st[32]; snprintf(pp, sizeof pp, "%s/status", ps_dir); read_str(pp, st, sizeof st);
            int low_on_battery = cap <= 15 && strcmp(st, "Charging") != 0 && strcmp(st, "Full") != 0;
            int want_off = forced_off || (locked && !night_mode && !pair_active() && access("/run/web-code.txt", F_OK) != 0 && now_ms() - last_touch > 60000) || ((low_on_battery || is_night()) && now_ms() > awake_until) || now_ms() - last_touch > (access("/run/power-save", F_OK) == 0 ? 5LL * 60 * 1000 : IDLE_OFF_MS);
            if (night_mode) want_off = forced_off || low_on_battery;   /* the bedside clock stays on (very dim) */
            if (want_off && !screen_off) { locked = 1; lock_drag = 0; mode = M_HOME; detail = -1; page = 0; }   /* waking shows the lock screen */
            if (locked && !night_mode && !screen_off && !want_off && !pair_active() && now_ms() - last_touch > NIGHT_IDLE_MS && is_evening()) enter_night();
            if (!locked && !pair_active() && mode != M_KEYBOARD && mode != M_BEINIR && now_ms() - last_touch > LOCK_IDLE_MS) { locked = 1; lock_drag = 0; mode = M_HOME; detail = -1; page = 0; redraw_flag = 1; }
            if (want_off != screen_off) {
                screen_off = want_off;
                if (want_off) set_bl_level(0); else if (night_mode) set_bl_level(NIGHT_BL); else set_backlight(!dim);
                if (!want_off) redraw_flag = 1;
            }
        }
        { static int was_code = 0; char wc[16]; int on = web_code(wc, sizeof wc);   /* wake the screen for a web login code */
          if (on) { awake_until = now_ms() + 30000; last_touch = now_ms(); forced_off = 0; }
          if (on != was_code) { was_code = on; redraw_flag = 1; if (on) { screen_off = 0; if (night_mode) set_bl_level(NIGHT_BL); else set_backlight(1); dim = 0; } } }
        { static int was_pair = 0; int pa = pair_active();
          if (pa) { awake_until = now_ms() + 30000; last_touch = now_ms(); }
          if (pa != was_pair) { was_pair = pa; redraw_flag = 1; if (pa) { screen_off = 0; set_backlight(1); dim = 0; } } }
        { static int was_dscan = 0; int ds = mode == M_DEVICES && dev_scanning();   /* "Leita…" ends by itself */
          if ((ds || was_dscan) && !redraw_flag && now_ms() >= next - 3000) redraw_flag = 1; was_dscan = ds; }
        if (mode == M_BT && !redraw_flag && now_ms() >= next - 3000) redraw_flag = 1;   /* BT page refreshes every 2 s */
        if ((mode == M_DIAG || mode == M_ABOUT) && !redraw_flag && now_ms() >= next - 4000) redraw_flag = 1;   /* diagnosis progress every 1 s */
        if (screen_off && (access("/run/fbtext-goto", F_OK) == 0 || access("/run/fbtext-key", F_OK) == 0)) {   /* test hooks wake the screen */
            screen_off = 0; forced_off = 0; last_touch = now_ms(); awake_until = now_ms() + 30000; set_backlight(1); redraw_flag = 1; }
        if (screen_off) { usleep(500000); continue; }
        { FILE *kf = fopen("/run/fbtext-key", "r");   /* test hook: "code held" presses a touch key */
          if (kf) { int c = 0, h = 0; if (fscanf(kf, "%d %d", &c, &h) >= 1) touchkey(c, h); fclose(kf); unlink("/run/fbtext-key");
                    FILE *lf = fopen("/run/fbtext-nav", "w"); if (lf) { fprintf(lf, "mode %d detail %d sub %d hist %d\n", mode, detail, pet_sub, nav_n); fclose(lf); } } }
        { FILE *tf = fopen("/run/fbtext-tap", "r");   /* test hook (3 Dec): "x y" taps the screen (paging test over ssh) */
          if (tf) { int x = -1, y = -1; if (fscanf(tf, "%d %d", &x, &y) == 2 && x >= 0 && y >= 0) { handle_tap(x, y); awake_until = now_ms() + 30000; last_touch = now_ms(); redraw_flag = 1; }
                    fclose(tf); unlink("/run/fbtext-tap"); } }
        { FILE *gf = fopen("/run/fbtext-goto", "r");   /* test hook: "mode sub detail" opens a page (screenshots over ssh) */
          if (gf) { int m = 0, sb = 0, d = -1; if (fscanf(gf, "%d %d %d", &m, &sb, &d) >= 1) { mode = m; pet_sub = sb; detail = d; page = 0; if (m == 10) trend_var = sb; if (m == 8) how_file = sb == 6 ? "/etc/hjalp.txt" : "/etc/hvernig.txt";
                    if (m != 11 && m != 12) { locked = 0; if (night_mode) { night_mode = 0; set_backlight(!dim); } } if (m == 11) { mode = M_HOME; locked = 1; } if (m == 12) enter_night(); if (m == 13) { mode = M_DEVICES; locked = 0; } if (m == 14) { mode = M_FERDANET; locked = 0; } if (m == 15) { fn_load(); fn_sel = sb; mode = M_FN_DEVICE; locked = 0; } if (m == 17) { mode = M_PLACE; place_n = 0; locked = 0; }
                    awake_until = now_ms() + 30000; last_touch = now_ms(); redraw_flag = 1; } fclose(gf); unlink("/run/fbtext-goto"); } }
        if (mode == M_BEINIR) { flip(draw); redraw_flag = 0;
#ifdef FB_HOST
            FBH_FRAME();
#endif
            continue; }   /* the creature moves: redraw every frame */
        { static long long last_arm = 0; static int was_armed = 0; long long nw = now_ms();
          long long a[10] = { wdisc_until, wforget_until, vpn_armed, forget_armed, ns_armed, full_armed, devall_armed, fn_pause_armed, fn_rst_armed, det_rst_armed };
          int on = 0; for (int i = 0; i < 10; i++) if (a[i] && nw < a[i]) on = 1;
          if ((on && nw - last_arm >= 1000) || (was_armed && !on)) { redraw_flag = 1; last_arm = nw; }
          was_armed = on; }
        { static long last_pg = 0; long tt = (long)time(NULL);   /* the progress card ticks once a second on every page */
          if (tt != last_pg && progress_live()) { last_pg = tt; redraw_flag = 1; } }
        if (redraw_flag || now_ms() >= next || (flash_until && now_ms() >= flash_until && flash_idx >= 0)) {
            if (flash_idx >= 0 && now_ms() >= flash_until) flash_idx = -1;
            flip(draw);
            redraw_flag = 0; next = now_ms() + 5000; last_sec = -1;
#ifdef FB_HOST
            FBH_FRAME();
#endif
        } else if (page == 0) {
            time_t tt = time(NULL);
            if ((long)tt != last_sec) { last_sec = (long)tt; flip(draw); }
        }
        if (tfd < 0 && now_ms() >= next_open) {
            tfd = open_touch();
            next_open = now_ms() + 2000;
        }
        if (tfd < 0) usleep(500000);
    }
    return 0;
}

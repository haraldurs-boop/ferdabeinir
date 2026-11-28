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
static int vpn_error(void);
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
static TG tg[2][5][256];
static float dig_adv[2][5];
static int ttf_init(void) {
    if (ttf_ok < 0) ttf_ok = stbtt_InitFont(&ttf[0], inter_regular_ttf, 0) && stbtt_InitFont(&ttf[1], inter_semibold_ttf, 0);
    return ttf_ok;
}
static int em_px(int si) { return si <= 1 ? 15 : si * 14; }
static int sidx(int scale) { return scale < 1 ? 1 : scale > 4 ? 4 : scale; }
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
    uint32_t col = (cap >= 0 && cap <= 10) ? COL(255,48,48) : (cap >= 0 && cap <= 20) ? AMB : COL(0,200,64);
    rect(520, 20, 200, 118, BLACK);
    frame(x, y, w, h, col);
    rect(x + w, y + h / 4, 4, h / 2, col);
    if (cap >= 0) {
        int lvl = cap >= 65 ? 100 : cap * 100 / 65;
        int fill = (w - 6) * lvl / 100;
        if (fill > 0) rect(x + 3, y + 3, fill, h - 6, col);
    }
    if (charging) text_fit(x + w / 2 - 8, y + h / 2 - 8, "+", 1, 16, BLACK, col);
    char lbl[32];
    if (cap < 0) snprintf(lbl, sizeof lbl, "--%%");
    else snprintf(lbl, sizeof lbl, "%d%% %s", cap, charging ? "hleðst" : "");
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
        int w = text_w(line, 2); rect(330, 36, w + 24, 44, CARD_BG); frame(330, 36, w + 24, 44, CARD_EDGE);
        text_fit(342, 42, line, 2, 180, T_SECOND, CARD_BG);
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
static int flight_on(void) { return access("/run/flight", F_OK) == 0; }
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
/* ---- v3.2 design tokens and plain-language interpretations (ux/v3.2-serfraedingur.txt 1.1, 2) ---- */
enum { H_OK, H_WARN, H_CRIT };
static uint32_t h_col(int h) { return h == H_CRIT ? ST_ERR : h == H_WARN ? ACC_AMBER : ST_OK; }
static int eval_load(int p, const char **l) {
    if (p >= 90) { *l = "Yfirálag"; return H_CRIT; } if (p >= 70) { *l = "Mikið álag"; return H_WARN; }
    if (p >= 45) { *l = "Hóflegt"; return H_OK; } if (p >= 20) { *l = "Lítið álag"; return H_OK; }
    *l = "Rólegt"; return H_OK;
}
static int eval_batt_temp(int c, const char **l) {
    if (c >= 45) { *l = "Of heitt!"; return H_CRIT; } if (c >= 39) { *l = "Heitt"; return H_WARN; }
    if (c <= 0) { *l = "Alltof kalt"; return H_CRIT; } if (c <= 5) { *l = "Kalt"; return H_WARN; }
    if (c >= 35) { *l = "Hlýtt"; return H_OK; } *l = "Eðlilegt"; return H_OK;
}
static int eval_cpu_temp(int c, const char **l) {
    if (c >= 75) { *l = "Of heitt!"; return H_CRIT; } if (c >= 60) { *l = "Hlýtt"; return H_WARN; }
    *l = "Eðlilegt"; return H_OK;   /* 28 Nov: one word for normal (was "Svalt" under 45 °C) */
}
static int eval_pct(int p) { return p >= 90 ? H_CRIT : p >= 70 ? H_WARN : H_OK; }
/* one vital: own card with a health dot, the number and its meaning (no bars for temperatures/load) */
static void vital_card(int x, int y, int w, int h, const char *name, const char *val, const char *meaning, int hl) {
    uint32_t c = h_col(hl);
    rect(x, y, w, h, CARD_BG);
    frame(x, y, w, h, hl == H_OK ? CARD_EDGE : c);
    rect(x + 12, y + 16, 12, 12, c);
    text_fit(x + 32, y + 6, name, 2, w - 40, T_SECOND, CARD_BG);
    text_bold = 1; text_fit(x + 12, y + 40, val, 3, w - 24, T_PRIMARY, CARD_BG); text_bold = 0;
    text_fit(x + 12, y + 92, meaning, 2, w - 24, hl == H_OK ? T_SECOND : c, CARD_BG);
}
/* memory or storage: label, exact amounts and a bar coloured by health */
static void vital_bar(int x, int y, int w, const char *name, int pct, const char *used, const char *tot) {
    char l[64]; int hl = eval_pct(pct);
    snprintf(l, sizeof l, "%s %d %%", name, pct);
    int lw = text_w(l, 2); if (lw > w - 120) lw = w - 120;
    text_fit(x, y, l, 2, lw, T_PRIMARY, BLACK);
    snprintf(l, sizeof l, "%s/%s MB", used, tot);
    int room = w - lw - 14, tw = text_w(l, 2);
    if (tw > room) { snprintf(l, sizeof l, "%s/%s", used, tot); tw = text_w(l, 2); }   /* "MB" only when it fits */
    if (tw > room) tw = room;
    text_fit(x + w - tw, y, l, 2, room, T_SECOND, BLACK);
    rect(x, y + 34, w, 10, BAR_TRACK);
    int f = w * (pct < 0 ? 0 : pct > 100 ? 100 : pct) / 100;
    if (f > 0) rect(x, y + 34, f, 10, h_col(hl));
}
/* hardware vitals: 3 cards (load, battery temp, CPU temp) and the memory/storage bars */
static void draw_vitals(int y0) {
    char tb[8], tc[8], a[8], r[8], rm[12], rt[12], d[8], dm[12], dt[12], val[24]; const char *m;
    rect(0, y0, 720, 270, BLACK);
    int cw = 224, ch = 130;
    if (env_get("LOAD", a, sizeof a)) { int p = atoi(a); int hl = eval_load(p, &m); snprintf(val, sizeof val, "%d %%", p); vital_card(12, y0, cw, ch, "Örgjörvaálag", val, m, hl); }
    if (env_get("TEMP_BATT", tb, sizeof tb)) { int t = atoi(tb); int hl = eval_batt_temp(t, &m); snprintf(val, sizeof val, "%d °C", t); vital_card(248, y0, cw, ch, "Rafhlöðuhiti", val, m, hl); }
    if (env_get("TEMP_CPU", tc, sizeof tc)) { int t = atoi(tc); int hl = eval_cpu_temp(t, &m); snprintf(val, sizeof val, "%d °C", t); vital_card(484, y0, cw, ch, "Örgjörvahiti", val, m, hl); }
    if (env_get("RAM", r, sizeof r) && env_get("DISK", d, sizeof d)) {
        env_get("RAM_MB", rm, sizeof rm); env_get("RAM_TOT", rt, sizeof rt);
        env_get("DISK_MB", dm, sizeof dm); env_get("DISK_TOT", dt, sizeof dt);
        vital_bar(12, y0 + ch + 18, 696, "Minni", atoi(r), rm, rt);
        vital_bar(12, y0 + ch + 82, 696, "Geymsla", atoi(d), dm, dt);
    }
}
/* priority strip under the clock: the single most important thing now, with its next step (v3.2 3.1) */
enum { S_NONE, S_CAM, S_FLIGHT, S_PORTAL, S_VPN, S_NOLINK, S_NOINET, S_PAUSED, S_UPDATE, S_CAP };
static int strip_kind(char *upd, int updmax) {
    char ns[16]; read_str("/run/netstate.txt", ns, sizeof ns);
    if (banner_visible()) return S_CAM;
    if (flight_on()) return S_FLIGHT;
    if (!strncmp(ns, "portal|", 7)) return S_PORTAL;
    if (vpn_error()) return S_VPN;
    if (!strncmp(ns, "nolink|", 7)) return S_NOLINK;
    if (!strncmp(ns, "noinet|", 7)) return S_NOINET;
    if (!strncmp(ns, "paused|", 7)) return S_PAUSED;
    read_str("/run/update-status.txt", upd, updmax);
    if (!strncmp(upd, "sec|", 4) || !strncmp(upd, "opt|", 4)) return S_UPDATE;
    { char c[16]; if (env_get("CAP_PCT", c, sizeof c) && atoi(c) >= 80) { char m[16]; if (env_get("CAP_MB", m, sizeof m) && atoi(m) > 0) return S_CAP; } }
    return S_NONE;
}
#define STRIP_Y 150
#define STRIP_H 58
static void draw_strip(void) {
    char upd[200] = "", msg[200]; int k = strip_kind(upd, sizeof upd);
    uint32_t edge = CARD_EDGE, fg = T_PRIMARY, bg = CARD_BG;
    switch (k) {
    case S_CAM: { int c = cams_found(); snprintf(msg, sizeof msg, "VIÐVÖRUN: %d %s á netinu · snertu hér", c, c == 1 ? "myndavél" : "myndavélar"); edge = ST_ERR; fg = ST_ERR; break; }
    case S_FLIGHT: snprintf(msg, sizeof msg, "Flugvélarhamur: þráðlaust net og Bluetooth slökkt"); edge = ACC_AMBER; fg = ACC_AMBER; break;
    case S_PORTAL: snprintf(msg, sizeof msg, "Netið krefst innskráningar · opna vafra"); edge = ACC_AMBER; bg = ACC_AMBER; fg = BLACK; break;
    case S_VPN: snprintf(msg, sizeof msg, "VPN tengist ekki · athugaðu ytra net eða slökktu á VPN"); edge = ST_ERR; fg = ST_ERR; break;
    case S_NOLINK: snprintf(msg, sizeof msg, "Ekki tengt ytra neti · veldu Wi-Fi eða Bluetooth"); edge = ST_ERR; fg = ST_ERR; break;
    case S_NOINET: snprintf(msg, sizeof msg, "Netið svarar ekki · snertu og veldu annað net"); edge = ST_ERR; fg = ST_ERR; break;
    case S_PAUSED: snprintf(msg, sizeof msg, "Aftengt ytra neti · snertu og veldu net"); edge = ACC_AMBER; fg = ACC_AMBER; break;
    case S_UPDATE: { char *bar = strchr(upd, '|'); snprintf(msg, sizeof msg, "%s · snertu", bar ? bar + 1 : "Uppfærsla í boði"); edge = ACC_AMBER; fg = ACC_AMBER; break; }
    case S_CAP: { char c[16], u[16], m[16]; env_get("CAP_PCT", c, sizeof c); env_get("CAP_USED", u, sizeof u); env_get("CAP_MB", m, sizeof m);
        int left = atoi(m) - atoi(u); if (left < 0) left = 0;
        snprintf(msg, sizeof msg, "Gagnapoki %s %% notaður · %d MB eftir", c, left); edge = atoi(c) >= 95 ? ST_ERR : ACC_AMBER; fg = edge; break; }
    default: snprintf(msg, sizeof msg, "Engar viðvaranir");
    }
    rect(12, STRIP_Y, 696, STRIP_H, bg); frame(12, STRIP_Y, 696, STRIP_H, edge);
    int tx = 28;
    if (k == S_NONE) { rect(28, STRIP_Y + 23, 12, 12, ST_OK); tx = 50; fg = T_SECOND; }
    text_fit(tx, STRIP_Y + 13, msg, 2, 700 - tx - 12, fg, bg);
}
/* uplink quality strip (v3.2 3.1 / eval_uplink): bars, plain word, speed and latency, details */
#define UPL_Y 216
#define UPL_H 86
static int eval_uplink(int *bars, const char **l) {
    char v[96], ns[16]; read_str("/run/netstate.txt", ns, sizeof ns);
    if (!env_get("UPL_IF", v, sizeof v) || !v[0] || flight_on()) { *bars = 0; *l = "Ótengt"; return H_WARN; }
    int bt = !strcmp(v, "bnep0"), score = 4;
    if (!bt && env_get("UPL_RSSI", v, sizeof v) && v[0]) { int r = atoi(v); score = r < -80 ? 1 : r < -72 ? 2 : r < -64 ? 3 : 4; }
    if (bt) score = 2;                                    /* Bluetooth: about 1 Mbit/s at best */
    int ping = env_get("PING_MS", v, sizeof v) && v[0] ? atoi(v) : -1, loss = env_get("LOSS_PCT", v, sizeof v) && v[0] ? atoi(v) : 0;
    if (loss >= 5 || ping > 200) score = 1; else if ((loss >= 2 || ping > 100) && score > 2) score = 2;
    if (env_get("UPL_MBPS", v, sizeof v) && v[0]) { int m = atoi(v); if (m < 3) score = 1; else if (m < 12 && score > 2) score = 2; else if (m < 35 && score > 3) score = 3; }
    if (strncmp(ns, "ok|", 3) != 0) score = 1;
    *bars = score;
    if (score >= 4) { *l = "Mjög gott"; return H_OK; } if (score == 3) { *l = "Gott"; return H_OK; }
    if (score == 2) { *l = "Sæmilegt"; return H_WARN; }
    *l = "Veikt / hægt"; return loss >= 5 ? H_CRIT : H_WARN;
}
static void draw_uplink(void) {
    rect(12, UPL_Y, 696, UPL_H, CARD_BG); frame(12, UPL_Y, 696, UPL_H, CARD_EDGE);
    int bars; const char *l; int hl = eval_uplink(&bars, &l); uint32_t c = h_col(hl);
    if (!bars) { text_fit(28, UPL_Y + 26, "Ótengt ytra neti · veldu net á Ferðabeinir-flísinni", 2, 664, ACC_AMBER, CARD_BG); return; }
    for (int i = 0; i < 4; i++) { int bh = 10 + i * 9; rect(28 + i * 14, UPL_Y + 46 - bh, 10, bh, i < bars ? c : BAR_TRACK); }
    char t[128], v[64], v2[16];
    snprintf(t, sizeof t, "Ytra net: %s", l);
    text_bold = 1; text_fit(96, UPL_Y + 8, t, 2, 340, hl == H_OK ? T_PRIMARY : c, CARD_BG); text_bold = 0;
    /* right: last measured speed and latency (tabular digits) */
    t[0] = 0;
    if (env_get("UPL_MBPS", v, sizeof v) && v[0]) snprintf(t, sizeof t, "%s Mbit/s", v);
    if (env_get("PING_MS", v2, sizeof v2) && v2[0] && atoi(v2) >= 0) { size_t n = strlen(t); snprintf(t + n, sizeof t - n, "%s%s ms", n ? " · " : "", v2); }
    if (t[0]) { text_bold = 1; int w = text_w(t, 2); if (w > 300) w = 300; text_fit(696 - w, UPL_Y + 8, t, 2, 300, T_PRIMARY, CARD_BG); text_bold = 0; }
    /* bottom line: where the internet comes from */
    char ifc[16] = "", ss[64] = "", rs[16] = "", fq[16] = "", ls[16] = "";
    env_get("UPL_IF", ifc, sizeof ifc); env_get("UPL_SSID", ss, sizeof ss); env_get("UPL_RSSI", rs, sizeof rs);
    env_get("UPL_FREQ", fq, sizeof fq); env_get("LOSS_PCT", ls, sizeof ls);
    if (!strcmp(ifc, "bnep0")) snprintf(t, sizeof t, "Bluetooth-netdeiling úr síma");
    else snprintf(t, sizeof t, "%s · %s dBm · %s GHz%s%s%s", ss[0] ? ss : "Wi-Fi", rs[0] ? rs : "?", atoi(fq) >= 4900 ? "5" : "2,4", ls[0] ? " · tap " : "", ls, ls[0] ? " %" : "");
    text_fit(28, UPL_Y + 48, t, 2, 664, T_SECOND, CARD_BG);
}
/* four core tiles (v3.2 3.1): Ferdanet, Ytra net, Netöryggi, Tengivakt; /run/tiles4.txt from status.sh */
#define T4_Y 314
#define T4_H 206
#define T4_W 340
static const int T4X[2] = {12, 368}, T4Y[2] = {T4_Y, T4_Y + T4_H + 16};
static void draw_tiles4(void) {
    FILE *fp = fopen("/run/tiles4.txt", "r");
    for (int i = 0; i < 4; i++) {
        int x = T4X[i % 2], y = T4Y[i / 2];
        char buf[256], lv = 'x', *f[4] = { "", "", "", "" };
        if (fp && fgets(buf, sizeof buf, fp)) {
            buf[strcspn(buf, "\r\n")] = 0; int n = 0; char *p = buf;
            while (n < 4) { f[n++] = p; char *b = strchr(p, '|'); if (!b) break; *b = 0; p = b + 1; }
            lv = f[0][0];
        }
        uint32_t dot = lv == 'g' ? ST_OK : lv == 'a' ? ACC_AMBER : lv == 'r' ? ST_ERR : GRY;
        rect(x, y, T4_W, T4_H, CARD_BG);
        frame(x, y, T4_W, T4_H, lv == 'r' ? ST_ERR : lv == 'a' ? ACC_AMBER : CARD_EDGE);
        rect(x + T4_W - 30, y + 20, 14, 14, dot);
        text_bold = 1; text_fit(x + 18, y + 12, f[1], 3, T4_W - 60, T_PRIMARY, CARD_BG); text_bold = 0;
        text_fit(x + 18, y + 80, f[2], 2, T4_W - 36, T_PRIMARY, CARD_BG);
        char l2[160]; snprintf(l2, sizeof l2, "%s%s", f[3], (i == 1 || i == 2) ? "  >" : "");
        text_fit(x + 18, y + 136, l2, 2, T4_W - 36, T_SECOND, CARD_BG);
    }
    if (fp) fclose(fp);
}
/* bottom bar: three neutral buttons (QR in the middle, dimmed when there is no internet) */
#define BB_Y 1150
#define BB_H 100
/* two-tap guard (v3.2 1.5): the armed button says what happens and counts down the 5 s */
static const char *armtxt(long long until, const char *what) {
    static char b[4][96]; static int k; k = (k + 1) & 3;
    long long ms = until - now_ms(); int n = ms <= 0 ? 0 : (int)((ms + 999) / 1000);
    if (what[0] == '#') snprintf(b[k], sizeof b[k], "%s %d", what + 1, n);   /* narrow button: "Aftur? 4" */
    else snprintf(b[k], sizeof b[k], "%s (%d s)", what, n);
    return b[k];
}
static void draw_bottom_bar(void) {
    const char *lab[3] = { "Flugvélarhamur", "QR-kóði", "Beinir" };
    for (int i = 0; i < 3; i++) {
        int x = 12 + i * 236, on = (i == flash_idx && now_ms() < flash_until), dis = (i == 1 && !qr_visible());
        rect(x, BB_Y, 224, BB_H, on ? ACC_AMBER : BLACK);
        frame(x, BB_Y, 224, BB_H, dis ? CARD_EDGE : COL(59, 68, 79));
        const char *lb = lab[i];
        text_bold = 1; if (text_w(lb, 2) > 208) text_bold = 0;          /* long label: regular weight */
        if (text_w(lb, 2) > 208) lb = "Flughamur";
        int w = text_w(lb, 2); if (w > 208) w = 208;
        text_fit(x + (224 - w) / 2, BB_Y + BB_H / 2 - 16, lb, 2, 208, on ? BLACK : dis ? GRY : COL(242, 239, 233), on ? ACC_AMBER : BLACK);
        text_bold = 0;
    }
}
/* ---- trend page (user's idea, 28 Nov): last 6 h of one vital, yellow/red zones, time spent in them ---- */
static int trend_var;   /* 0 load, 1 battery temperature, 2 CPU temperature */
static int trend_eval(int v, int x) { const char *l; return v == 0 ? eval_load(x, &l) : v == 1 ? eval_batt_temp(x, &l) : eval_cpu_temp(x, &l); }
static void draw_trend(void) {
    static const char *nm[3] = { "Örgjörvaálag", "Rafhlöðuhiti", "Örgjörvahiti" };
    static const char *un[3] = { "%", "°C", "°C" };
    static long tt[360]; static int vv[360]; int n = 0;
    FILE *fp = fopen("/run/vitals.log", "r"); char line[96];
    while (fp && n < 360 && fgets(line, sizeof line, fp)) { long t; int a, b, c;
        if (sscanf(line, "%ld %d %d %d", &t, &a, &b, &c) == 4) { tt[n] = t; vv[n] = trend_var == 0 ? a : trend_var == 1 ? b : c; n++; } }
    if (fp) fclose(fp);
    char l[128];
    snprintf(l, sizeof l, "%s · síðustu 6 klst", nm[trend_var]); text_bold = 1; text_fit(24, 24, l, 3, 672, T_PRIMARY, BLACK); text_bold = 0;
    /* value range: always show the yellow and red limits */
    int lo, hi, y1, y2, cold1 = -100, cold2 = -100;
    if (trend_var == 0) { lo = 0; hi = 100; y1 = 70; y2 = 90; }
    else if (trend_var == 1) { lo = 0; hi = 50; y1 = 39; y2 = 45; cold1 = 5; cold2 = 0; }
    else { lo = 20; hi = 80; y1 = 60; y2 = 75; }
    for (int i = 0; i < n; i++) { if (vv[i] < lo) lo = vv[i] - 2; if (vv[i] > hi) hi = vv[i] + 2; }
    const int gx = 84, gy = 120, gw = 612, gh = 560;
    #define VY(val) (gy + gh - (int)((long)((val) - lo) * gh / (hi - lo)))
    rect(gx, gy, gw, gh, CARD_BG);
    rect(gx, VY(hi), gw, VY(y2) - VY(hi), COL(70, 22, 20));                        /* red zone */
    rect(gx, VY(y2), gw, VY(y1) - VY(y2), COL(70, 50, 15));                        /* yellow zone */
    if (cold1 > -100) { rect(gx, VY(cold1), gw, VY(lo) - VY(cold1), COL(70, 50, 15)); if (cold2 >= lo) rect(gx, VY(cold2), gw, VY(lo) - VY(cold2), COL(70, 22, 20)); }
    frame(gx, gy, gw, gh, CARD_EDGE);
    for (int k = 0; k <= 4; k++) { int val = lo + (hi - lo) * k / 4; snprintf(l, sizeof l, "%d", val); text_fit(12, VY(val) - 16, l, 2, 66, T_SECOND, BLACK); }
    text_fit(gx, gy + gh + 8, "-6 klst", 2, 140, T_SECOND, BLACK);
    { int w = text_w("-3 klst", 2); text_fit(gx + gw / 2 - w / 2, gy + gh + 8, "-3 klst", 2, 140, T_SECOND, BLACK); }
    { int w = text_w("núna", 2); text_fit(gx + gw - w, gy + gh + 8, "núna", 2, 140, T_SECOND, BLACK); }
    long now = (long)time(NULL); int inY = 0, inR = 0, mn = 1000, mx = -1000; long sum = 0;
    int px = -1, py = -1;
    for (int i = 0; i < n; i++) {
        long age = now - tt[i]; if (age < 0 || age > 21600) continue;
        int x = gx + gw - 1 - (int)(age * (gw - 1) / 21600), y = VY(vv[i]); if (y < gy) y = gy; if (y > gy + gh - 3) y = gy + gh - 3;
        int h = trend_eval(trend_var, vv[i]); if (h == H_CRIT) inR++; else if (h == H_WARN) inY++;
        if (vv[i] < mn) mn = vv[i]; if (vv[i] > mx) mx = vv[i]; sum += vv[i];
        if (px >= 0 && x - px <= 12) {            /* join neighbouring minutes */
            int ya = py < y ? py : y, yb = py < y ? y : py; rect(px, ya, 3, yb - ya + 3, h_col(h)); rect(px, y, x - px + 3, 3, h_col(h));
        } else rect(x, y, 3, 3, h_col(h));
        px = x; py = y;
    }
    int m = inY + inR, tot = 0; for (int i = 0; i < n; i++) if (now - tt[i] <= 21600) tot++;
    int y0 = gy + gh + 60;
    if (!tot) text_fit(24, y0, "Engar mælingar enn. Saga safnast á mínútu fresti.", 2, 672, T_SECOND, BLACK);
    else {
        snprintf(l, sizeof l, "Lægst %d %s · hæst %d %s · meðaltal %ld %s", mn, un[trend_var], mx, un[trend_var], sum / tot, un[trend_var]);
        text_fit(24, y0, l, 2, 672, T_PRIMARY, BLACK);
        snprintf(l, sizeof l, "Innan marka %d %% · gult %d %% · rautt %d %%", (tot - m) * 100 / tot, inY * 100 / tot, inR * 100 / tot);
        text_fit(24, y0 + 44, l, 2, 672, inR ? ST_ERR : inY ? ACC_AMBER : ST_OK, BLACK);
        snprintf(l, sizeof l, "Saga: %d mín. af 360 (mæling á mínútu)", tot); text_fit(24, y0 + 88, l, 2, 672, T_SECOND, BLACK);
    }
    snprintf(l, sizeof l, "Gult frá %d %s, rautt frá %d %s%s", y1, un[trend_var], y2, un[trend_var], trend_var == 1 ? "; kalt undir 5 °C" : "");
    text_fit(24, y0 + 132, l, 2, 672, T_SECOND, BLACK);
    button(12, 1150, 696, 100, "Til baka", 2, 0);
    #undef VY
}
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
    draw_vitals(752);

}
static void set_bl_level(int lvl) {
    if (lvl > 0 && lvl < bl_min) lvl = bl_min;   /* mainline: below ~10 the panel looks off */
    FILE *fp = fopen(bl_path, "w");
    if (fp) { fprintf(fp, "%d\n", lvl); fclose(fp); }
}
static void set_backlight(int on) { set_bl_level(on ? 255 : 30); }   /* dim = 30 */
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
    char line[512]; int y = 96, first = 1; const int W = 672;
    while (fgets(line, sizeof line, fp) && y < maxy) {
        line[strcspn(line, "\r\n")] = 0;
        if (first) { first = 0; text_bold = 1; text_fit(24, 20, line, 3, 672, T_PRIMARY, BLACK); text_bold = 0; continue; }
        if (!line[0]) { y += 12; continue; }
        size_t L = strlen(line);
        int head = !strncmp(line, "## ", 3) || (L < 40 && line[L - 1] == ':');
        if (head) { const char *h = !strncmp(line, "## ", 3) ? line + 3 : line; y += 10;
                    text_bold = 1; text_fit(24, y, h, 2, W, T_SECOND, BLACK); text_bold = 0; y += 40; continue; }
        char out[300] = ""; int nw = 0; char *save = NULL, *w = strtok_r(line, " ", &save);
        while (w) {
            char cand[340]; snprintf(cand, sizeof cand, "%s%s%s", out, nw ? " " : "", w);
            if (nw && text_w(cand, 2) > W) { text_fit(24, y, out, 2, W, T_PRIMARY, BLACK); y += 34; if (y >= maxy) { nw = 0; break; } snprintf(out, sizeof out, "  %s", w); }
            else snprintf(out, sizeof out, "%s", cand);
            nw++; w = strtok_r(NULL, " ", &save);
        }
        if (nw && y < maxy) { text_fit(24, y, out, 2, W, T_PRIMARY, BLACK); y += 34; }
    }
    fclose(fp);
}

/* ---------- Wi-Fi chooser and on-screen keyboard ---------- */
static int mode = 0;            /* 0 dashboard, 1 network list, 2 keyboard, 3 flight-mode confirmation, 4 QR code, 5 Bluetooth, 6 update confirmation */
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
enum { K_CHAR, K_SHIFT, K_BKSP, K_SYM, K_SPACE, K_CANCEL, K_CONNECT, K_SHOW };
struct key { int x, y, w, h, type, cp; };
static struct key keys[80]; static int nkeys = 0;
static char nets[8][96]; static char sigs[8][16]; static char secs[8][8]; static int freqs[8]; static int nnets = 0;
static int hexd(int c) { return c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : -1; }
static int is_current(const char *ssid);
static void load_nets(void) {
    nnets = 0; FILE *fp = fopen("/run/wifi-scan.txt", "r"); char line[256];
    if (!fp) return;
    while (nnets < 8 && fgets(line, sizeof line, fp)) {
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
        memcpy(tn, nets[i], sizeof tn); memcpy(ts, sigs[i], sizeof ts); memcpy(tc, secs[i], sizeof tc);
        for (int j = i; j > 0; j--) { memcpy(nets[j], nets[j - 1], sizeof tn); memcpy(sigs[j], sigs[j - 1], sizeof ts); memcpy(secs[j], secs[j - 1], sizeof tc); }
        memcpy(nets[0], tn, sizeof tn); memcpy(sigs[0], ts, sizeof ts); memcpy(secs[0], tc, sizeof tc);
        break;
    }
}
/* the network the router is on now (written by wifi-sta.sh after it connects) */
static int is_current(const char *ssid) {
    char cur[128]; FILE *fp = fopen("/run/uplink-ssid", "r"); int hit = 0;
    if (!fp) return 0;
    if (fgets(cur, sizeof cur, fp)) { cur[strcspn(cur, "\r\n")] = 0; hit = cur[0] && !strcmp(cur, ssid); }
    fclose(fp); return hit;
}
static int is_saved(const char *ssid) {
    FILE *fp = fopen("/run/wifi-saved.txt", "r"); char line[128]; int hit = 0;
    if (!fp) return 0;
    while (!hit && fgets(line, sizeof line, fp)) { line[strcspn(line, "\r\n")] = 0; if (strcmp(line, ssid) == 0) hit = 1; }
    fclose(fp); return hit;
}
static void button(int x, int y, int w, int h, const char *label, int scale, int hl) {
    /* v3.2: neutral buttons are grey/warm white; amber only when armed or active */
    rect(x, y, w, h, hl ? ACC_AMBER : BLACK);
    frame(x, y, w, h, hl ? ACC_AMBER : COL(59, 68, 79));
    text_bold = 1;
    int tw = text_w(label, scale); if (tw > w - 8) tw = w - 8;
    text_fit(x + (w - tw) / 2, y + h / 2 - 8 * scale, label, scale, w - 8, hl ? BLACK : COL(242, 239, 233), hl ? ACC_AMBER : BLACK);
    text_bold = 0;
}
/* VPN switched on but not working (vpn.sh status wrote "error|...") */
static int vpn_error(void) {
    char st[16] = ""; FILE *fp = fopen("/run/vpn-status.txt", "r");
    if (fp) { if (!fgets(st, sizeof st, fp)) st[0] = 0; fclose(fp); }
    return access("/etc/vpn-on", F_OK) == 0 && !strncmp(st, "error|", 6);
}
static void draw_wifi_list(void) {
    load_nets();
    text_fit(24, 30, "Veldu net", 3, 672, TXT, BLACK);
    char st[160] = ""; FILE *fp = fopen("/run/wifi-state.txt", "r"); struct stat sb;
    if (fp) { if (fgets(st, sizeof st, fp)) st[strcspn(st, "\r\n")] = 0; fclose(fp); }
    if (stat("/run/wifi-state.txt", &sb) == 0 && time(NULL) - sb.st_mtime > 180) st[0] = 0;   /* only recent news */
    if (st[0]) { char *bar = strchr(st, '|'); text_fit(24, 90, bar ? bar + 1 : st, 2, 672, DIM, BLACK); }
    for (int i = 0; i < nnets && i < 7; i++) {
        int y = 140 + i * 110;
        rect(12, y, 696, 100, BLACK); frame(12, y, 696, 100, EDGE);
        int saved = is_saved(nets[i]);
        text_fit(28, y + 20, nets[i], 2, saved ? 520 : 660, TXT, BLACK);
        char sg[40]; snprintf(sg, sizeof sg, "%.0f dBm%s", atof(sigs[i]), freqs[i] == 25 ? " · 2,4+5G" : freqs[i] == 5 ? " · 5G" : freqs[i] == 2 ? " · 2,4G" : "");
        text_fit(28, y + 58, sg, 2, 250, DIM, BLACK);
        const char *sc = secs[i];
        const char *sl = !strcmp(sc, "open") ? "opið" : !strcmp(sc, "eap") ? "notandanafn" : !strcmp(sc, "wep") ? "WEP (óöruggt)" : sc[0] ? "lykilorð" : "";
        text_fit(284, y + 58, sl, 2, is_current(nets[i]) ? 124 : 150, !strcmp(sc, "open") ? AMB : !strcmp(sc, "wep") ? RED : TXT, BLACK);
        if (is_current(nets[i])) {   /* connected: green frame and "Aftengja" (leave it, Ferdanet stays up) */
            frame(13, y + 1, 694, 98, GRN);
            int armed = wdisc_until && now_ms() < wdisc_until;
            button(412, y + 14, 140, 72, armed ? armtxt(wdisc_until, "#Aftur?") : "Aftengja", 2, armed);
        }
        else if (saved) text_fit(440, y + 58, "vistað", 2, 110, TXT, BLACK);
        if (saved) {   /* forget: removes the password and the recipe */
            int armed = wforget_until && now_ms() < wforget_until && !strcmp(wforget_ssid, nets[i]);
            button(560, y + 14, 136, 72, armed ? armtxt(wforget_until, "#Aftur?") : "Gleyma", 2, armed);
        }
    }
    if (nnets == 0) text_fit(24, 160, "Engin net fundin. Ýttu á Skanna.", 2, 672, DIM, BLACK);
    button(12, 930, 696, 120, access("/etc/wifi-mac", F_OK) == 0 ? "Ný lota (nýtt auðkenni í notkun)" : "Ný lota (nýtt auðkenni)", 2, 0);
    button(12, 1080, 165, 120, "Skanna", 2, 0);
    button(189, 1080, 165, 120, "Tengivakt", 2, 0);
    { int von = access("/etc/vpn-on", F_OK) == 0, armed = vpn_armed && now_ms() < vpn_armed;
      button(366, 1080, 165, 120, armed ? armtxt(vpn_armed, "#Aftur?") : von ? (vpn_error() ? "VPN: villa" : "VPN: Á") : "VPN: Af", 2, armed || von); }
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
    rect(12, 70, 560, 80, BLACK); frame(12, 70, 560, 80, EDGE_AMB);
    int plain = kb_show || (kb_eap && kb_stage == 0) || kb_purpose;   /* names (and the owner's new password) shown */
    int show[64]; for (int i = 0; i < psk_n; i++) show[i] = plain ? psk_cp[i] : '*';
    /* the typed text as one string with the font's own spacing (28 Nov: fixed 24 px cells squeezed the
     * letters together); when it does not fit, the end is shown */
    { char u[200]; int st = 0;
      for (;;) { int n = 0; for (int i = st; i < psk_n && n < 190; i++) { int cp = show[i];
                     if (cp < 0x80) u[n++] = (char)cp; else { u[n++] = (char)(0xC0 | (cp >> 6)); u[n++] = (char)(0x80 | (cp & 0x3F)); } }
                 u[n] = 0; if (text_w(u, 3) <= 530 || st >= psk_n) break; st++; }
      text_fit(28, 90, u, 3, 536, TXT, BLACK); }
    if (kb_eap && kb_stage == 0) text_fit(24, 160, "Skírteini netsins er ekki staðfest", 2, 560, AMB, BLACK);
    else { snprintf(line, sizeof line, "%d stafir", psk_n); text_fit(24, 160, line, 2, 300, DIM, BLACK); }
    nkeys = 0;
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
    int kw = 62, kh = 96, gap = 3, y0 = 240;
    for (int r = 0; r < 4; r++) {
        int count = 0; while (count < 11 && rows[r][count]) count++;
        int x0 = (720 - (count * (kw + gap) - gap)) / 2;
        if (r == 3) x0 = 12 + 80 + gap;
        for (int i = 0; i < count; i++) {
            int cp = rows[r][i]; if (kb_shift && !kb_sym) cp = up_cp(cp);
            int x = x0 + i * (kw + gap), y = y0 + r * (kh + 8);
            rect(x, y, kw, kh, BLACK); frame(x, y, kw, kh, EDGE);
            glyph(x + (kw - 24) / 2, y + (kh - 48) / 2, cp, 3, TXT, BLACK);
            add_key(x, y, kw, kh, K_CHAR, cp);
        }
    }
    int y3 = y0 + 3 * (kh + 8);
    add_key(12, y3, 80, kh, K_SHIFT, 0); button(12, y3, 80, kh, kb_shift ? "ABC" : "abc", 2, kb_shift);
    add_key(720 - 12 - 90, y3, 90, kh, K_BKSP, 0); button(720 - 12 - 90, y3, 90, kh, "<-", 3, 0);
    int y4 = y0 + 4 * (kh + 8);
    add_key(12, y4, 120, kh, K_SYM, 0); button(12, y4, 120, kh, kb_sym ? "abc" : "?123", 2, 0);
    add_key(135, y4, 62, kh, K_CHAR, '.'); button(135, y4, 62, kh, ".", 3, 0);
    add_key(200, y4, 62, kh, K_CHAR, '-'); button(200, y4, 62, kh, "-", 3, 0);
    add_key(265, y4, 443, kh, K_SPACE, ' '); button(265, y4, 443, kh, "bil", 2, 0);
    int y5 = y4 + kh + 16;
    add_key(12, y5, 340, 120, K_CANCEL, 0); button(12, y5, 340, 120, "Hætta", 3, 0);
    add_key(368, y5, 340, 120, K_CONNECT, 0); button(368, y5, 340, 120, kb_purpose ? "Vista" : kb_eap && kb_stage == 0 ? "Áfram" : "Tengjast", 3, 0);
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
    int on = access("/run/flight", F_OK) == 0;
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
      if (!strcmp(k, "kernel")) { if (y >= 700 && y < 820) mode = 0; redraw_flag = 1; return; } }
    if (y >= 690 && y < 820) {
        if (x >= 60 && x < 340) { FILE *fp = fopen("/run/update-cmd", "w"); if (fp) { fputs("apply\n", fp); fclose(fp); } mode = 0; }
        else if (x >= 380 && x < 660) mode = 0;
    }
    redraw_flag = 1;
}
static void confirm_tap(int x, int y) {
    if (y >= 650 && y < 780) {
        if (x >= 60 && x < 340) {
            int on = access("/run/flight", F_OK) == 0;
            if (system(on ? "(/bin/sh /etc/flight.sh off >/dev/null 2>&1 &)" : "(/bin/sh /etc/flight.sh on >/dev/null 2>&1 &)") == -1) {}
            mode = 0;
        } else if (x >= 380 && x < 660) mode = 0;
    }
    redraw_flag = 1;
}
static void wifi_tap(int x, int y) {
    if (mode == 1) {
        if (y >= 1080) {
            if (x < 183) { if (system("(/bin/sh /etc/wifi-net.sh scan >/dev/null 2>&1 &)") == -1) {} }
            else if (x < 360) { mode = 0; page = 0; detail = 5; if (system("(/bin/sh /etc/pingtest.sh >/dev/null 2>&1 &)") == -1) {} }
            else if (x < 537) {   /* VPN on/off: second tap within 5 s */
                if (vpn_armed && now_ms() < vpn_armed) {
                    int von = access("/etc/vpn-on", F_OK) == 0;
                    if (system(von ? "(/bin/sh /etc/vpn.sh off >/dev/null 2>&1 &)" : "(/bin/sh /etc/vpn.sh on >/dev/null 2>&1 &)") == -1) {}
                    vpn_armed = 0;
                } else vpn_armed = now_ms() + 5000;
            }
            else { mode = pet_return ? 7 : 0; pet_return = 0; }
            redraw_flag = 1; return;
        }
        if (y >= 930 && y < 1050) { mode = 9; ns_armed = 0; redraw_flag = 1; return; }
        for (int i = 0; i < nnets && i < 7; i++) {
            int yy = 140 + i * 110;
            if (y >= yy && y < yy + 100 && x >= 412 && x < 552 && is_current(nets[i])) {
                if (wdisc_until && now_ms() < wdisc_until) {
                    if (system("(/bin/sh /etc/wifi-net.sh disconnect >/dev/null 2>&1 &)") == -1) {}
                    wdisc_until = 0;
                } else wdisc_until = now_ms() + 5000;
                break;
            }
            if (y >= yy && y < yy + 100 && x >= 560 && is_saved(nets[i])) {
                if (wforget_until && now_ms() < wforget_until && !strcmp(wforget_ssid, nets[i])) {
                    write_file600("/run/wifi-req.forget", nets[i]);
                    if (system("(/bin/sh /etc/wifi-net.sh forget >/dev/null 2>&1 &)") == -1) {}
                    wforget_until = 0;
                } else { snprintf(wforget_ssid, sizeof wforget_ssid, "%s", nets[i]); wforget_until = now_ms() + 5000; }
                break;
            }
            if (y >= yy && y < yy + 100) {
                snprintf(sel_ssid, sizeof sel_ssid, "%s", nets[i]); psk_n = 0; kb_shift = kb_sym = kb_show = 0;
                kb_eap = 0; kb_stage = 0;
                if (is_current(sel_ssid)) {   /* already on it: do not drop Ferdanet for nothing */
                    FILE *wf = fopen("/run/wifi-state.txt", "w");
                    if (wf) { fprintf(wf, "ok|Þegar tengt við %s\n", sel_ssid); fclose(wf); }
                } else if (!strcmp(secs[i], "wep")) {   /* not supported: say so */
                    FILE *wf = fopen("/run/wifi-state.txt", "w");
                    if (wf) { fprintf(wf, "fail|%s: WEP er óöruggt og ekki stutt\n", sel_ssid); fclose(wf); }
                } else if (is_saved(sel_ssid) || !strcmp(secs[i], "open")) { do_connect(); mode = 0; }   /* open: no keyboard */
                else { kb_eap = !strcmp(secs[i], "eap"); mode = 2; }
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
            case K_CANCEL: psk_n = 0; mode = kb_purpose == 1 ? 15 : kb_purpose == 2 ? 14 : 1; kb_purpose = 0; kb_eap = 0; kb_stage = 0; memset(kb_user, 0, sizeof kb_user); break;
            case K_CONNECT:
                if (kb_purpose) { kb_done(); break; }
                if (kb_eap && kb_stage == 0) {   /* keep the username, then ask for the password */
                    int n = 0;
                    for (int j = 0; j < psk_n && n < 126; j++) { int cp = psk_cp[j];
                        if (cp < 0x80) kb_user[n++] = (char)cp; else { kb_user[n++] = (char)(0xC0 | (cp >> 6)); kb_user[n++] = (char)(0x80 | (cp & 0x3F)); } }
                    kb_user[n] = 0; psk_n = 0; kb_stage = 1; kb_show = 0;
                    break;
                }
                do_connect(); mode = 0; break;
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
    text_fit(24, 244, "Ef Wi-Fi vantar notar Ferdanet netdeilingu", 2, 672, DIM, BLACK);
    text_fit(24, 276, "símans þíns yfir Bluetooth. Kveiktu á", 2, 672, DIM, BLACK);
    text_fit(24, 308, "Bluetooth-netdeilingu í símanum.", 2, 672, DIM, BLACK);
    text_fit(24, 340, "Síminn má ekki vera á Ferdanet á meðan.", 2, 672, AMB, BLACK);
    int forced = access("/run/bt-force", F_OK) == 0;
    button(12, 380, 696, 130, "Para síma", 3, 0);
    button(12, 530, 696, 130, forced ? "Hætta að nota síma" : "Nota síma núna", 3, 0);
    int armed = forget_armed && now_ms() < forget_armed;
    button(12, 680, 696, 130, armed ? armtxt(forget_armed, "Eyðir pörun · ýttu aftur") : "Gleyma pörun", armed ? 2 : 3, armed);
    button(12, 1080, 696, 130, "Til baka", 3, 0);
}
static void bt_cmd(const char *c) {
    FILE *fp = fopen("/run/bt-cmd", "w"); if (fp) { fprintf(fp, "%s\n", c); fclose(fp); }
}
static void bt_tap(int x, int y) {
    (void)x;
    if (y >= 380 && y < 510) bt_cmd("discoverable");
    else if (y >= 530 && y < 660) bt_cmd(access("/run/bt-force", F_OK) == 0 ? "pan-off" : "pan-on");
    else if (y >= 680 && y < 810) {
        if (forget_armed && now_ms() < forget_armed) { bt_cmd("forget"); forget_armed = 0; }
        else forget_armed = now_ms() + 5000;
    } else if (y >= 1080) mode = 0;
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
    char l[96]; snprintf(l, sizeof l, "Núna: %s (%s)", on ? "tilviljanakennt" : "upprunalegt", mac);
    text_fit(24, 650, l, 2, 672, on ? GRN : TXT, BLACK);
    button(12, 720, 696, 120, armed ? armtxt(ns_armed, "Rýfur net allra · ýttu aftur") : "Ný lota núna", armed ? 2 : 3, armed);
    if (on) button(12, 860, 696, 110, "Upprunalegt auðkenni", 2, 0);
    button(12, 1080, 696, 120, "Hætta við", 3, 0);
}
static void newsession_tap(int x, int y) {
    (void)x;
    if (y >= 720 && y < 840) {
        if (ns_armed && now_ms() < ns_armed) { if (system("(/bin/sh /etc/newsession.sh new >/dev/null 2>&1 &)") == -1) {} ns_armed = 0; }
        else ns_armed = now_ms() + 5000;
    } else if (y >= 860 && y < 970 && access("/etc/wifi-mac", F_OK) == 0) {
        if (system("(/bin/sh /etc/newsession.sh reset >/dev/null 2>&1 &)") == -1) {}
    } else if (y >= 1080) mode = 1;
    redraw_flag = 1;
}

#include "pet.h"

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
    if (!st[0] || strncmp(st, "busy|Skanna", 11) == 0 || strncmp(st, "ok|Skönnun", 10) == 0) return;
    int busy = strncmp(st, "busy|", 5) == 0, ok = strncmp(st, "ok|", 3) == 0, done = strncmp(st, "done|", 5) == 0;
    if (!busy && now_ms() > toast_until) return;
    uint32_t col = busy ? AMB : ok ? GRN : done ? DIM : RED;
    const char *big = busy ? "Tengist..." : ok ? "Tengt!" : "Mistókst";
    char *bar = strchr(st, '|'); const char *small = bar ? bar + 1 : "";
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
static void draw_lock(void) {
    char line[96]; time_t tt = time(NULL); struct tm *u = gmtime(&tt);
    static const char *wd[7] = { "Sun", "Mán", "Þri", "Mið", "Fim", "Fös", "Lau" };
    static const char *mo[12] = { "jan", "feb", "mar", "apr", "maí", "jún", "júl", "ágú", "sep", "okt", "nóv", "des" };
    draw_clock();
    { char city[48]; long off = tz_off(city, sizeof city); u = local_tm();
      snprintf(line, sizeof line, "%s %d. %s · %s", wd[u->tm_wday], u->tm_mday, mo[u->tm_mon], off ? city : "Ísland"); }
    text_fit(24, 104, line, 2, 490, T_SECOND, BLACK);
    draw_strip(); draw_uplink();
    { const char *t = "Skjárinn er læstur"; int w = text_w(t, 2); text_fit(360 - w / 2, 330, t, 2, 600, T_SECOND, BLACK); }
    draw_vitals(390);
    if (now_ms() < lock_hint_until) { const char *t = "Strjúktu neðst til að opna"; text_bold = 1; int w = text_w(t, 2); text_fit(360 - w / 2, 1080, t, 2, 640, ACC_AMBER, BLACK); text_bold = 0; }
    /* unlock track: drag the handle at least 65 % to the right, or hold it for 1 s */
    int maxd = LK_W - LK_H, d = lock_drag < 0 ? 0 : lock_drag > maxd ? maxd : lock_drag;
    rect(LK_X, LK_Y, LK_W, LK_H, CARD_BG); frame(LK_X, LK_Y, LK_W, LK_H, COL(59, 68, 79));
    { const char *t = "Strjúktu til að opna"; int w = text_w(t, 2); text_fit(LK_X + LK_H + (LK_W - LK_H - w) / 2, LK_Y + LK_H / 2 - 16, t, 2, LK_W - LK_H - 16, T_SECOND, CARD_BG); }
    rect(LK_X + d, LK_Y, LK_H, LK_H, d * 100 >= maxd * 65 ? ST_OK : COL(242, 239, 233));
    text_bold = 1; { int w = text_w(">>", 3); text_fit(LK_X + d + (LK_H - w) / 2, LK_Y + LK_H / 2 - 24, ">>", 3, LK_H, BLACK, d * 100 >= maxd * 65 ? ST_OK : COL(242, 239, 233)); } text_bold = 0;
}
#define NT_CLOCK COL(122, 125, 130)
#define NT_SUB   COL(74, 81, 89)
#define NT_CARD  COL(7, 9, 11)
#define NT_EDGE  COL(29, 34, 41)
static uint32_t nt_col(int h) { return h == H_CRIT ? COL(199, 56, 48) : h == H_WARN ? COL(232, 168, 56) : COL(27, 102, 46); }
static void night_chip(int x, int y, const char *name, const char *val, const char *m, int h) {
    uint32_t c = nt_col(h), tx = h == H_OK ? NT_CLOCK : c;
    rect(x, y, 200, 110, NT_CARD); frame(x, y, 200, 110, h == H_OK ? NT_EDGE : c);
    rect(x + 12, y + 16, 10, 10, c); text_fit(x + 30, y + 6, name, 2, 162, NT_SUB, NT_CARD);
    char l[48]; snprintf(l, sizeof l, "%s · %s", val, m); text_fit(x + 12, y + 56, l, 2, 180, tx, NT_CARD);
}
static void night_bar(int y, const char *name, int pct, const char *mb) {
    int h = eval_pct(pct); char l[64];
    text_fit(48, y, name, 2, 160, NT_SUB, BLACK);
    rect(200, y + 14, 380, 8, NT_CARD); rect(200, y + 14, 380 * (pct > 100 ? 100 : pct < 0 ? 0 : pct) / 100, 8, nt_col(h));
    (void)mb; snprintf(l, sizeof l, "%d%%", pct); text_fit(600, y, l, 2, 110, h == H_OK ? NT_SUB : nt_col(h), BLACK);
}
static void draw_night(void) {
    char l[128], v[32], city[48]; time_t tt = time(NULL); long off = tz_off(city, sizeof city); struct tm *u = local_tm(); const char *m;
    static const char *wd[7] = { "Sunnudagur", "Mánudagur", "Þriðjudagur", "Miðvikudagur", "Fimmtudagur", "Föstudagur", "Laugardagur" };
    static const char *mo[12] = { "jan", "feb", "mar", "apr", "maí", "jún", "júl", "ágú", "sep", "okt", "nóv", "des" };
    snprintf(l, sizeof l, "%02d:%02d", u->tm_hour, u->tm_min);
    text_bold = 1; { int w = text_w(l, 5); text_fit(360 - w / 2, 150, l, 5, 600, NT_CLOCK, BLACK); } text_bold = 0;
    if (off) { struct tm *ic = gmtime(&tt); static const char *ws[7] = { "Sun", "Mán", "Þri", "Mið", "Fim", "Fös", "Lau" };
               snprintf(l, sizeof l, "Staðartími · Ísland %02d:%02d · %s %d. %s", ic->tm_hour, ic->tm_min, ws[u->tm_wday], u->tm_mday, mo[u->tm_mon]); }
    else snprintf(l, sizeof l, "%s %d. %s · Ísland", wd[u->tm_wday], u->tm_mday, mo[u->tm_mon]);
    { int w = text_w(l, 2); text_fit(360 - w / 2, 250, l, 2, 640, NT_SUB, BLACK); }
    /* calm status line; an alert brightens it */
    { char upd[200] = ""; int k = strip_kind(upd, sizeof upd), bars; const char *q; int hu = eval_uplink(&bars, &q);
      char cl[8] = "0"; env_get("CLIENTS", cl, sizeof cl);
      if (k == S_CAM) { int c = cams_found(); snprintf(l, sizeof l, "%d %s á netinu", c, c == 1 ? "myndavél" : "myndavélar"); }
      else if (k != S_NONE && k != S_UPDATE) snprintf(l, sizeof l, "%s", k == S_FLIGHT ? "Flugvélarhamur" : k == S_PORTAL ? "Netið krefst innskráningar" :
          k == S_VPN ? "VPN tengist ekki" : k == S_NOLINK ? "Ekki tengt ytra neti" : k == S_NOINET ? "Netið svarar ekki" : k == S_CAP ? "Gagnapokinn er að klárast" : "Aftengt ytra neti");
      else snprintf(l, sizeof l, "Ferdanet virkt · %s tæki · Ytra net: %s", cl, q);
      int h = k != S_NONE && k != S_UPDATE ? H_WARN : hu; uint32_t c = nt_col(h);
      int w = text_w(l, 2); if (w > 620) w = 620; rect(360 - w / 2 - 22, 360, 10, 10, c);
      text_fit(360 - w / 2, 345, l, 2, 620, h == H_OK ? NT_SUB : c, BLACK);
      if (k == S_UPDATE) { const char *t = "Uppfærsla bíður til morguns"; int w2 = text_w(t, 1); text_fit(360 - w2 / 2, 385, t, 1, 600, NT_SUB, BLACK); } }
    /* battery */
    { char cs[8] = "?", st[24] = ""; env_get("BATT_CAP", cs, sizeof cs); env_get("BATT_ST", st, sizeof st);
      int cap = atoi(cs), h = cap < 15 ? H_CRIT : cap < 25 ? H_WARN : H_OK;
      int lvl = cap >= 65 ? 100 : cap * 100 / 65; frame(48, 470, 60, 28, nt_col(h)); rect(51, 473, 54 * lvl / 100, 22, nt_col(h));
      snprintf(l, sizeof l, "Rafhlaða: %d%%%s · %s", cap, !strcmp(st, "Charging") ? " hleðst" : "", h == H_OK ? "Í lagi" : "Lítil");
      text_fit(124, 468, l, 2, 560, h == H_OK ? NT_CLOCK : nt_col(h), BLACK); }
    /* load and temperatures: three chips, no bars */
    if (env_get("LOAD", v, sizeof v)) { int p = atoi(v); int h = eval_load(p, &m); snprintf(l, sizeof l, "%d%%", p); night_chip(48, 540, "Örgj.álag", l, m, h); }
    if (env_get("TEMP_BATT", v, sizeof v)) { int t = atoi(v); int h = eval_batt_temp(t, &m); snprintf(l, sizeof l, "%d°C", t); night_chip(260, 540, "Rafhl.hiti", l, m, h); }
    if (env_get("TEMP_CPU", v, sizeof v)) { int t = atoi(v); int h = eval_cpu_temp(t, &m); snprintf(l, sizeof l, "%d°C", t); night_chip(472, 540, "Örgj.hiti", l, m, h); }
    /* memory and storage: slim bars */
    { char r[8], rm[12], d[8], dm[12];
      if (env_get("RAM", r, sizeof r) && env_get("DISK", d, sizeof d)) { env_get("RAM_MB", rm, sizeof rm); env_get("DISK_MB", dm, sizeof dm);
          night_bar(700, "Minni", atoi(r), rm); night_bar(760, "Geymsla", atoi(d), dm); } }
    /* exit: the same slide as the lock screen, dimmed */
    int maxd = LK_W - LK_H, dd = lock_drag < 0 ? 0 : lock_drag > maxd ? maxd : lock_drag;
    rect(LK_X, LK_Y, LK_W, LK_H, NT_CARD); frame(LK_X, LK_Y, LK_W, LK_H, NT_EDGE);
    { const char *t = "Strjúktu til að opna stjórnborð"; int w = text_w(t, 2); if (w > LK_W - LK_H - 16) w = LK_W - LK_H - 16;
      text_fit(LK_X + LK_H + (LK_W - LK_H - w) / 2, LK_Y + LK_H / 2 - 16, t, 2, LK_W - LK_H - 16, NT_SUB, NT_CARD); }
    rect(LK_X + dd, LK_Y, LK_H, LK_H, dd * 100 >= maxd * 65 ? COL(27, 102, 46) : NT_CLOCK);
    text_bold = 1; { int w = text_w(">>", 3); text_fit(LK_X + dd + (LK_H - w) / 2, LK_Y + LK_H / 2 - 24, ">>", 3, LK_H, BLACK, dd * 100 >= maxd * 65 ? COL(27, 102, 46) : NT_CLOCK); } text_bold = 0;
}
/* ---- devices on the uplink network: accept ("Í lagi") or withdraw, per network (28 Nov) ---- */
#define DEV_MAX 8
static char dev_line[DEV_MAX][200], dev_mac[DEV_MAX][20]; static int dev_ok[DEV_MAX], ndev;
static long long devall_armed;
static void dev_load(void) {
    ndev = 0; FILE *fp = fopen("/run/netvakt.txt", "r"); char b[300];
    if (!fp) return;
    if (!fgets(b, sizeof b, fp)) { fclose(fp); return; }   /* header */
    while (ndev < DEV_MAX && fgets(b, sizeof b, fp)) {
        b[strcspn(b, "\r\n")] = 0; char *f[6]; int n = 0; char *p = b;
        while (n < 6) { f[n++] = p; char *t = strchr(p, '\t'); if (!t) break; *t = 0; p = t + 1; }
        if (n < 6) continue;
        int ok = !strncmp(f[0], "OK:", 3); const char *cat = ok ? f[0] + 3 : f[0];
        int worth = !strcmp(cat, "KAMERA") || !strcmp(cat, "OTHEKKT") || strstr(f[1], "óstaðfest") || strcmp(f[5], "porta: engin");
        if (!worth) continue;
        const char *ip = strrchr(f[3], '.');
        snprintf(dev_line[ndev], sizeof dev_line[0], "%s%s%s (%s)", !strcmp(cat, "KAMERA") ? "Myndavél" : f[1], f[2][0] ? " · " : "", f[2], ip ? ip : "");
        snprintf(dev_mac[ndev], sizeof dev_mac[0], "%s", f[4]); dev_ok[ndev] = ok; ndev++;
    }
    fclose(fp);
}
static void dev_set(int i, int ok) {   /* rewrite /etc/netvakt-ok.txt with or without this network+MAC */
    char net[128] = ""; read_str("/run/uplink-ssid", net, sizeof net); if (!net[0]) return;
    FILE *in = fopen("/etc/netvakt-ok.txt", "r"), *out = fopen("/etc/netvakt-ok.tmp", "w"); char b[256], want[200];
    if (!out) { if (in) fclose(in); return; }
    snprintf(want, sizeof want, "%s\t%s", net, dev_mac[i]);
    while (in && fgets(b, sizeof b, in)) { b[strcspn(b, "\r\n")] = 0; if (strcasecmp(b, want)) fprintf(out, "%s\n", b); }
    if (ok) fprintf(out, "%s\n", want);
    if (in) fclose(in); fclose(out); chmod("/etc/netvakt-ok.tmp", 0600); rename("/etc/netvakt-ok.tmp", "/etc/netvakt-ok.txt");
}
static void dev_apply(void) { if (system("(/bin/sh /etc/netvakt.sh mark >/dev/null 2>&1 &)") == -1) {} }
static void draw_devices(void) {
    char net[96] = "", l[128]; read_str("/run/uplink-ssid", net, sizeof net); dev_load();
    text_bold = 1; text_fit(24, 24, "Tæki og myndavélar", 3, 672, T_PRIMARY, BLACK); text_bold = 0;
    snprintf(l, sizeof l, "Á neti: %s · samþykkt gildir aðeins hér", net[0] ? net : "?"); text_fit(24, 84, l, 2, 672, T_SECOND, BLACK);
    if (!ndev) text_fit(24, 160, "Ekkert sem þarf að skoða á þessu neti.", 2, 672, ST_OK, BLACK);
    for (int i = 0; i < ndev; i++) {
        int y = 140 + i * 108;
        rect(12, y, 696, 98, CARD_BG); frame(12, y, 696, 98, dev_ok[i] ? CARD_EDGE : ACC_AMBER);
        rect(28, y + 20, 12, 12, dev_ok[i] ? ST_OK : ACC_AMBER);
        text_fit(50, y + 8, dev_line[i], 2, 470, T_PRIMARY, CARD_BG);
        text_fit(50, y + 52, dev_ok[i] ? "Samþykkt: ekki varað við" : "Vert að skoða", 2, 470, dev_ok[i] ? ST_OK : ACC_AMBER, CARD_BG);
        button(540, y + 14, 156, 70, dev_ok[i] ? "Afturkalla" : "Í lagi", 2, 0);
    }
    int armed = devall_armed && now_ms() < devall_armed;
    button(12, 1150, 224, 100, "Skanna núna", 2, 0);
    button(248, 1150, 224, 100, armed ? armtxt(devall_armed, "#Öll?") : "Samþykkja öll", 2, armed);
    button(484, 1150, 224, 100, "Til baka", 2, 0);
}
static void devices_tap(int x, int y) {
    if (y >= 1150) {
        if (x < 240) { if (system("(/bin/sh /etc/netvakt.sh >/dev/null 2>&1 &)") == -1) {} }
        else if (x < 478) { if (devall_armed && now_ms() < devall_armed) { for (int i = 0; i < ndev; i++) if (!dev_ok[i]) dev_set(i, 1); dev_apply(); devall_armed = 0; }
                            else devall_armed = now_ms() + 5000; }
        else mode = 0;
    } else for (int i = 0; i < ndev; i++) {
        int yy = 140 + i * 108;
        if (y >= yy && y < yy + 98 && x >= 530) { dev_set(i, !dev_ok[i]); dev_apply(); break; }
    }
    redraw_flag = 1;
}
/* ---- Ferdanet page (28 Nov, F1): name, password, QR, devices with speed and use, today's total ---- */
#define FN_MAX 6
static char fn_mac[FN_MAX][20], fn_name[FN_MAX][48], fn_maker[FN_MAX][48]; static int fn_sig[FN_MAX], fn_mb[FN_MAX], fn_n; static float fn_rate[FN_MAX];
static int fn_showpw; static int fn_sel = -1;
static void conf_val(const char *key, char *out, int max) {   /* value from /run/hostapd-ap.conf */
    FILE *fp = fopen("/run/hostapd-ap.conf", "r"); char b[200]; size_t k = strlen(key); out[0] = 0;
    while (fp && fgets(b, sizeof b, fp)) if (!strncmp(b, key, k) && b[k] == '=') { snprintf(out, max, "%s", b + k + 1); out[strcspn(out, "\r\n")] = 0; break; }
    if (fp) fclose(fp);
}
static void fn_load(void) {
    fn_n = 0; FILE *fp = fopen("/run/ferdanet.txt", "r"); char b[300];
    while (fp && fn_n < FN_MAX && fgets(b, sizeof b, fp)) {
        b[strcspn(b, "\r\n")] = 0; char *f[8] = { "", "", "", "", "", "", "", "" }; int n = 0; char *p = b;
        while (n < 8) { f[n++] = p; char *t = strchr(p, '\t'); if (!t) break; *t = 0; p = t + 1; }
        snprintf(fn_mac[fn_n], sizeof fn_mac[0], "%s", f[0]);
        snprintf(fn_name[fn_n], sizeof fn_name[0], "%s", f[2][0] ? f[2] : f[7][0] ? f[7] : "Óþekkt tæki");
        snprintf(fn_maker[fn_n], sizeof fn_maker[0], "%s", f[7]);
        fn_sig[fn_n] = atoi(f[3]); fn_mb[fn_n] = atoi(f[4]); fn_rate[fn_n] = (float)atof(f[5]); fn_n++;
    }
    if (fp) fclose(fp);
}
static void fmt_mb(char *o, int max, long mb) { if (mb >= 1024) snprintf(o, max, "%ld,%ld GB", mb / 1024, mb % 1024 * 10 / 1024); else snprintf(o, max, "%ld MB", mb); }
static void draw_ferdanet(void) {
    char l[160], ssid[64], pw[80], v[16]; fn_load();
    int up = 0; { char os[16] = ""; read_str("/sys/class/net/ap0/operstate", os, sizeof os); up = !strcmp(os, "up") && !flight_on(); }
    text_bold = 1; text_fit(24, 20, "Ferdanet", 3, 400, T_PRIMARY, BLACK); text_bold = 0;
    rect(560, 40, 14, 14, up ? ST_OK : ST_ERR); text_fit(584, 28, up ? "Virkt" : "Óvirkt", 2, 130, up ? ST_OK : ST_ERR, BLACK);
    int ch = env_get("AP_CH", v, sizeof v) ? atoi(v) : 0;
    if (up) snprintf(l, sizeof l, "%s · rás %d · %s · %d %s", ch > 14 ? "5 GHz" : "2,4 GHz", ch, ch > 14 ? "80 MHz" : "20 MHz", fn_n, fn_n == 1 ? "tæki" : "tæki");
    else snprintf(l, sizeof l, flight_on() ? "Slökkt í flugvélarham" : "Ekki í loftinu: Wi-Fi-vaktin reynir aftur");
    text_fit(24, 82, l, 2, 672, T_SECOND, BLACK);
    /* how to join */
    conf_val("ssid", ssid, sizeof ssid); conf_val("wpa_passphrase", pw, sizeof pw);
    rect(12, 126, 696, 112, CARD_BG); frame(12, 126, 696, 112, CARD_EDGE);
    snprintf(l, sizeof l, "Nafn:  %s", ssid); text_fit(28, 136, l, 2, 660, T_PRIMARY, CARD_BG);
    if (fn_showpw) snprintf(l, sizeof l, "Lykilorð:  %s", pw); else snprintf(l, sizeof l, "Lykilorð:  ********");
    text_fit(28, 186, l, 2, 520, T_PRIMARY, CARD_BG);
    button(560, 178, 136, 52, fn_showpw ? "Fela" : "Sýna", 2, 0);
    button(12, 250, 696, 86, "QR-kóði til að tengjast", 2, 0);
    /* devices */
    snprintf(l, sizeof l, "TENGD TÆKI (%d)", fn_n); text_fit(24, 356, l, 2, 400, T_SECOND, BLACK);
    { const char *h = "núna · samtals"; int w = text_w(h, 2); text_fit(696 - w, 356, h, 2, 300, T_SECOND, BLACK); }
    if (!fn_n) text_fit(24, 404, "Ekkert tæki tengt enn.", 2, 672, T_SECOND, BLACK);
    for (int i = 0; i < fn_n; i++) {
        int y = 396 + i * 96; uint32_t sc = fn_sig[i] >= -67 ? ST_OK : fn_sig[i] >= -77 ? ACC_AMBER : ST_ERR;
        rect(12, y, 696, 88, CARD_BG); frame(12, y, 696, 88, CARD_EDGE); rect(28, y + 18, 12, 12, sc);
        text_fit(50, y + 6, fn_name[i], 2, 400, T_PRIMARY, CARD_BG);
        snprintf(l, sizeof l, "%s · %d dBm", fn_maker[i], fn_sig[i]); text_fit(50, y + 46, l, 2, 400, T_SECOND, CARD_BG);
        char mb[24]; fmt_mb(mb, sizeof mb, fn_mb[i]);
        if (fn_rate[i] >= 0.1f) snprintf(l, sizeof l, "%.1f Mbit/s", fn_rate[i]); else snprintf(l, sizeof l, "·");
        for (char *q = l; *q; q++) if (*q == '.') *q = ',';
        int w = text_w(l, 2); text_fit(660 - w, y + 6, l, 2, 260, T_PRIMARY, CARD_BG);
        w = text_w(mb, 2); text_fit(660 - w, y + 46, mb, 2, 260, T_SECOND, CARD_BG);
        text_fit(676, y + 26, ">", 2, 24, T_SECOND, CARD_BG);
    }
    /* today's use */
    { FILE *uf = fopen("/run/ferdanet-usage", "r"); long d = 0; long long a = 0;
      if (uf) { if (fscanf(uf, "%ld %lld", &d, &a) != 2) a = 0; fclose(uf); }
      char mb[24]; fmt_mb(mb, sizeof mb, (long)(a / 1048576)); snprintf(l, sizeof l, "Notkun í dag: %s", mb);
      text_fit(24, 990, l, 2, 672, T_PRIMARY, BLACK);
      char c1[16], c2[16], c3[16]; int cap = env_get("CAP_MB", c1, sizeof c1) ? atoi(c1) : 0;
      if (cap > 0) { int used = env_get("CAP_USED", c2, sizeof c2) ? atoi(c2) : 0, pct = env_get("CAP_PCT", c3, sizeof c3) ? atoi(c3) : 0;
          char cs[24], us[24]; fmt_mb(cs, sizeof cs, cap); fmt_mb(us, sizeof us, used);
          snprintf(l, sizeof l, "Gagnapoki: %s af %s (%d %%)", us, cs, pct);
          uint32_t cc = pct >= 95 ? ST_ERR : pct >= 80 ? ACC_AMBER : ST_OK;
          text_fit(24, 1036, l, 2, 672, pct >= 80 ? cc : T_PRIMARY, BLACK);
          rect(24, 1080, 672, 14, BAR_TRACK); rect(24, 1080, 672 * (pct > 100 ? 100 : pct) / 100, 14, cc); }
      else text_fit(24, 1036, "Enginn gagnapoki (ótakmarkað)", 2, 672, T_SECOND, BLACK); }
    button(12, 1150, 224, 100, "Lykilorð", 2, 0);
    button(248, 1150, 224, 100, "Gagnapoki", 2, 0);
    button(484, 1150, 224, 100, "Til baka", 2, 0);
}
static void fn_pw_save(const char *pw) {   /* F4: ap-pass.sh checks it, writes the template and reloads hostapd */
    if (!pw[0]) return;
    write_file600("/run/ap-newpass", pw);
    if (system("(/bin/sh /etc/ap-pass.sh >/dev/null 2>&1 &)") == -1) {}
}
/* data allowance (F3) */
static const int cap_mb[5] = { 500, 1024, 2048, 5120, 0 };
static void draw_cap(void) {
    char c1[16]; int cap = env_get("CAP_MB", c1, sizeof c1) ? atoi(c1) : 0;
    text_bold = 1; text_fit(24, 20, "Gagnapoki", 3, 672, T_PRIMARY, BLACK); text_bold = 0;
    text_fit(24, 82, "Hve mikið mega tækin á Ferdanet nota samtals?", 2, 672, T_SECOND, BLACK);
    text_fit(24, 118, "Ég vara við á 80 % og 95 %. Netið lokast ekki.", 2, 672, T_SECOND, BLACK);
    static const char *lab[5] = { "500 MB", "1 GB", "2 GB", "5 GB", "Ótakmarkað" };
    for (int i = 0; i < 5; i++) button(12, 180 + i * 120, 696, 104, lab[i], 2, cap == cap_mb[i]);
    button(12, 800, 696, 104, "Byrja nýjan poka (núllstilla)", 2, 0);
    button(12, 1150, 696, 100, "Til baka", 2, 0);
}
static void cap_set(int mb, int keep_start) {
    long long day = 0, acc = 0, tot = 0; FILE *u = fopen("/run/ferdanet-usage", "r");
    if (u) { if (fscanf(u, "%lld %lld %lld", &day, &acc, &tot) < 3) tot = 0; fclose(u); }
    long long start = tot; FILE *c = fopen("/etc/fn-cap", "r"); int om = 0; long long os = 0;
    if (c) { if (fscanf(c, "%d %lld", &om, &os) == 2 && keep_start && om > 0) start = os; fclose(c); }
    c = fopen("/etc/fn-cap", "w"); if (c) { fprintf(c, "%d %lld\n", mb, start); fclose(c); }
    unlink("/run/fn-cap-warned");
}
static void cap_tap(int x, int y) {
    (void)x; char c1[16]; int cap = env_get("CAP_MB", c1, sizeof c1) ? atoi(c1) : 0;
    if (y >= 1150) mode = 14;
    else if (y >= 180 && y < 780) { int i = (y - 180) / 120; if (i >= 0 && i < 5) cap_set(cap_mb[i], cap > 0 && cap_mb[i] > 0); }
    else if (y >= 800 && y < 904) cap_set(cap, 0);
    redraw_flag = 1;
}
static void ferdanet_tap(int x, int y) {
    if (y >= 1150) { if (x < 240) { kb_purpose = 2; psk_n = 0; kb_shift = 0; kb_sym = 0; mode = 2; } else if (x < 478) mode = 16; else mode = 0; }
    else if (y >= 170 && y < 240 && x >= 550) fn_showpw = !fn_showpw;
    else if (y >= 250 && y < 336) { if (qr_visible()) { mode = 4; qr_until = now_ms() + 60000; qr_back = 2; } }
    else if (y >= 396 && y < 396 + FN_MAX * 96) { int i = (y - 396) / 96; if (i < fn_n) { fn_sel = i; mode = 15; } }
    redraw_flag = 1;
}
static void kb_text(char *buf, int max) {   /* keyboard code points -> UTF-8 */
    int n = 0; for (int i = 0; i < psk_n && n < max - 3; i++) { int cp = psk_cp[i];
        if (cp < 0x80) buf[n++] = (char)cp; else { buf[n++] = (char)(0xC0 | (cp >> 6)); buf[n++] = (char)(0x80 | (cp & 0x3F)); } }
    buf[n] = 0;
}
static void fn_pw_save(const char *pw);
static void kb_done(void) {
    char t[160]; kb_text(t, sizeof t);
    if (kb_purpose == 1 && fn_sel >= 0 && fn_sel < fn_n) {   /* rename: /etc/dev-names "mac<TAB>name" */
        for (char *q = t; *q; q++) if (*q == '\t' || *q == '|') *q = ' ';
        FILE *in = fopen("/etc/dev-names", "r"), *out = fopen("/etc/dev-names.tmp", "w"); char b[200];
        if (out) { while (in && fgets(b, sizeof b, in)) if (strncasecmp(b, fn_mac[fn_sel], strlen(fn_mac[fn_sel]))) fputs(b, out);
                   if (t[0]) fprintf(out, "%s\t%s\n", fn_mac[fn_sel], t); fclose(out); rename("/etc/dev-names.tmp", "/etc/dev-names"); }
        if (in) fclose(in);
        if (t[0]) snprintf(fn_name[fn_sel], sizeof fn_name[0], "%s", t);
        mode = 15;
    } else if (kb_purpose == 2) { fn_pw_save(t); mode = 14; }
    memset(t, 0, sizeof t); memset(psk_cp, 0, sizeof psk_cp); psk_n = 0; kb_purpose = 0;
}
static long long fn_pause_armed;
static int fn_state(int i, const char *what) {   /* is this device paused / limited (/etc/fn-ctl)? */
    FILE *fp = fopen("/etc/fn-ctl", "r"); char b[200], key[40]; int hit = 0; snprintf(key, sizeof key, "\t%s\t", what);
    while (fp && fgets(b, sizeof b, fp)) if (!strncasecmp(b, fn_mac[i], strlen(fn_mac[i])) && strstr(b, key)) hit = 1;
    if (fp) fclose(fp); return hit;
}
static void draw_fn_device(void) {
    char l[160], mb[24]; if (fn_sel < 0 || fn_sel >= fn_n) { mode = 14; draw_ferdanet(); return; }
    int i = fn_sel, paused = fn_state(i, "pause"), limited = fn_state(i, "limit");
    text_bold = 1; text_fit(24, 20, fn_name[i], 3, 672, T_PRIMARY, BLACK); text_bold = 0;
    text_fit(24, 82, fn_maker[i], 2, 672, T_SECOND, BLACK);
    rect(12, 130, 696, 300, CARD_BG); frame(12, 130, 696, 300, CARD_EDGE);
    uint32_t sc = fn_sig[i] >= -67 ? ST_OK : fn_sig[i] >= -77 ? ACC_AMBER : ST_ERR;
    snprintf(l, sizeof l, "Merki: %d dBm (%s)", fn_sig[i], fn_sig[i] >= -67 ? "gott" : fn_sig[i] >= -77 ? "sæmilegt" : "veikt"); text_fit(28, 144, l, 2, 660, sc, CARD_BG);
    snprintf(l, sizeof l, "Hraði núna: %.1f Mbit/s", fn_rate[i]); for (char *q = l; *q; q++) if (*q == '.') *q = ','; text_fit(28, 200, l, 2, 660, T_PRIMARY, CARD_BG);
    fmt_mb(mb, sizeof mb, fn_mb[i]); snprintf(l, sizeof l, "Notkun frá tengingu: %s", mb); text_fit(28, 256, l, 2, 660, T_PRIMARY, CARD_BG);
    snprintf(l, sizeof l, "Auðkenni (MAC): %s", fn_mac[i]); text_fit(28, 312, l, 2, 660, T_SECOND, CARD_BG);
    text_fit(28, 368, paused ? "Í PÁSU: tækið hefur ekki netsamband" : limited ? "Hægt á: mest 5 Mbit/s hvora leið" : "Hefur netsamband á fullum hraða", 2, 660, paused || limited ? ACC_AMBER : ST_OK, CARD_BG);
    int armed = fn_pause_armed && now_ms() < fn_pause_armed;
    button(12, 460, 696, 110, paused ? "Opna netið aftur" : armed ? armtxt(fn_pause_armed, "Rýfur netið hjá tækinu · ýttu aftur") : "Pása (rjúfa netið)", 2, armed);
    button(12, 590, 696, 110, limited ? "Fullur hraði aftur" : "Hægja á (5 Mbit/s)", 2, 0);
    button(12, 720, 696, 110, "Endurnefna", 2, 0);
    text_fit(24, 860, "Pása og hægagangur gilda þar til þú breytir,", 2, 672, T_SECOND, BLACK);
    text_fit(24, 894, "líka eftir endurræsingu.", 2, 672, T_SECOND, BLACK);
    button(12, 1150, 696, 100, "Til baka", 2, 0);
}
static void fn_device_tap(int x, int y) {
    (void)x; if (fn_sel < 0 || fn_sel >= fn_n) { mode = 14; redraw_flag = 1; return; }
    char cmd[160]; int paused = fn_state(fn_sel, "pause"), limited = fn_state(fn_sel, "limit");
    if (y >= 1150) mode = 14;
    else if (y >= 460 && y < 570) {
        if (paused) { snprintf(cmd, sizeof cmd, "/bin/sh /etc/fn-ctl.sh resume '%s' >/dev/null 2>&1", fn_mac[fn_sel]); if (system(cmd) == -1) {} }
        else if (fn_pause_armed && now_ms() < fn_pause_armed) { snprintf(cmd, sizeof cmd, "/bin/sh /etc/fn-ctl.sh pause '%s' >/dev/null 2>&1", fn_mac[fn_sel]); if (system(cmd) == -1) {} fn_pause_armed = 0; }
        else fn_pause_armed = now_ms() + 5000;
    } else if (y >= 590 && y < 700) { snprintf(cmd, sizeof cmd, "/bin/sh /etc/fn-ctl.sh %s '%s' >/dev/null 2>&1", limited ? "unlimit" : "limit", fn_mac[fn_sel]); if (system(cmd) == -1) {} }
    else if (y >= 720 && y < 830) { kb_purpose = 1; psk_n = 0; kb_shift = 1; kb_sym = 0; mode = 2; }
    redraw_flag = 1;
}
static void enter_night(void) { night_mode = 1; locked = 1; lock_drag = 0; mode = 0; detail = -1; page = 0; set_bl_level(NIGHT_BL); redraw_flag = 1; }
static void draw(void) {
    clear_screen();
    if (locked && !pair_active()) { if (night_mode) draw_night(); else draw_lock(); return; }
    if (mode == 3 && now_ms() > confirm_until) mode = 0;
    if (mode == 6 && now_ms() > upd_until) mode = 0;
    if (mode == 6) { draw_update_confirm(); return; }
    if (mode == 4 && now_ms() > qr_until) mode = qr_back == 2 ? 14 : qr_back ? 1 : 0;
    if (pair_active()) { draw_pair(); return; }
    if (mode == 9) { draw_newsession(); return; }
    if (mode == 10) { draw_trend(); return; }
    if (mode == 13) { draw_devices(); return; }
    if (mode == 14) { draw_ferdanet(); return; }
    if (mode == 15) { draw_fn_device(); return; }
    if (mode == 16) { draw_cap(); return; }
    if (mode == 7) { draw_pet(); return; }
    if (mode == 8) { draw_pet_page(); return; }
    if (mode == 5) { draw_bt(); return; }
    if (mode == 4) { draw_qr(); return; }
    if (mode == 3) { draw_confirm(); return; }
    if (mode == 1) { draw_wifi_list(); draw_toast(); return; }
    if (mode == 2) { draw_keyboard(); return; }
    if (page == 0 && detail >= 0) {
        char path[64]; snprintf(path, sizeof path, "/run/detail-%d.txt", detail);
        detail_page(path, (detail == 3 || detail == 5) ? 1010 : 1130);
        if (detail == 3) { button(12, 1030, 224, 100, "Tæki", 2, 0); button(248, 1030, 224, 100, "Atburðaskrá", 2, 0); button(484, 1030, 224, 100, "Árásarvakt", 2, 0); }
        if (detail == 5) {
            int von = access("/etc/vpn-on", F_OK) == 0, armed = vpn_armed && now_ms() < vpn_armed;
            button(12, 1030, 224, 100, portal_state() ? "Opna vafra" : "Innskráning", 2, 0);
            button(248, 1030, 224, 100, armed ? armtxt(vpn_armed, "Ýttu aftur") : von ? (vpn_error() ? "VPN: villa" : "Slökkva á VPN") : "Kveikja á VPN", 2, armed);
            button(484, 1030, 224, 100, access("/run/speedtest.lock", F_OK) == 0 ? "Mæli..." : "Prófa hraða", 2, 0);
        }
        button(12, 1150, 696, 100, "Til baka", 2, 0);
        return;
    }
    if (page == 0) draw_dashboard();
    else if (page == 1) text_page_wrap("/run/screen1.txt", 1240);
    else text_page_wrap("/run/screen2.txt", 1240);
    { char cp[8]; int on = env_get("CAPTIVE", cp, sizeof cp) ? cp[0] == '1' : access("/run/captive", F_OK) == 0;
      if (on) text_fit(16, (int)v.yres - 40, "INNSKRÁNING", 2, 300, AMB, BLACK); }
    draw_toast();
}
static int qr_visible(void) { char ns[8]; read_str("/run/netstate.txt", ns, sizeof ns); return !flight_on() && strncmp(ns, "ok|", 3) == 0; }
static int portal_state(void) { char ns[16]; read_str("/run/netstate.txt", ns, sizeof ns); return strncmp(ns, "portal|", 7) == 0; }
static void open_browser(void) { if (system("(/bin/sh /etc/browser.sh start >/dev/null 2>&1 &)") == -1) {} }
static void strip_tap(void) {
    char upd[200] = ""; int k = strip_kind(upd, sizeof upd);
    if (k == S_CAM) { set_ack(); mode = 13; }
    else if (k == S_PORTAL) open_browser();
    else if (k == S_VPN) { detail = 5; if (system("(/bin/sh /etc/pingtest.sh >/dev/null 2>&1 &)") == -1) {} }
    else if (k == S_NOLINK || k == S_NOINET || k == S_PAUSED) { if (system("(/bin/sh /etc/wifi-net.sh scan >/dev/null 2>&1 &)") == -1) {} mode = 1; }
    else if (k == S_UPDATE) { mode = 6; upd_until = now_ms() + 20000; }
    else if (k == S_CAP) mode = 14;
    redraw_flag = 1;
}
static void handle_tap(int x, int y) {
    if (pair_active()) { pair_tap(x, y); return; }
    if (locked) { lock_hint_until = now_ms() + 2500; redraw_flag = 1; return; }
    if (mode == 9) { newsession_tap(x, y); return; }
    if (mode == 10) { if (y >= 1150) { mode = 0; } redraw_flag = 1; return; }
    if (mode == 13) { devices_tap(x, y); return; }
    if (mode == 14) { ferdanet_tap(x, y); return; }
    if (mode == 15) { fn_device_tap(x, y); return; }
    if (mode == 16) { cap_tap(x, y); return; }
    if (mode == 7 || mode == 8) { pet_tap(x, y); return; }
    if (mode == 5) { bt_tap(x, y); return; }
    if (mode == 4) { mode = qr_back == 2 ? 14 : qr_back ? 1 : 0; redraw_flag = 1; return; }
    if (mode == 3) { confirm_tap(x, y); return; }
    if (mode == 6) { update_tap(x, y); return; }
    if (mode != 0) { wifi_tap(x, y); return; }
    if (detail >= 0 && y >= 1150) {   /* "Til baka": the event log returns to Netöryggi, the rest to where they came from */
        if (detail == 6 || detail == 4) detail = 3; else { detail = -1; if (pet_return) { mode = 7; pet_return = 0; } }
        redraw_flag = 1; return; }
    if (detail == 3 && y >= 1030 && y < 1130) {
        if (x < 240) { detail = -1; mode = 13; }
        else if (x < 478) detail = 6;
        else detail = 4;
        redraw_flag = 1; return; }
    if (detail == 5 && y >= 1030 && y < 1130) {
        if (x < 242) { if (portal_state()) open_browser(); else if (system("(/bin/sh /etc/captive.sh on >/dev/null 2>&1 &)") == -1) {} detail = -1; }
        else if (x >= 478) { if (system("(/bin/sh /etc/speedtest.sh >/dev/null 2>&1 &)") == -1) {} }   /* 10 MB, only on request */
        else if (vpn_armed && now_ms() < vpn_armed) {   /* second tap within 5 s: do it */
            int von = access("/etc/vpn-on", F_OK) == 0;
            if (system(von ? "(/bin/sh /etc/vpn.sh off >/dev/null 2>&1 &)" : "(/bin/sh /etc/vpn.sh on >/dev/null 2>&1 &)") == -1) {}
            vpn_armed = 0;
        } else vpn_armed = now_ms() + 5000;
        redraw_flag = 1; return; }
    if (detail >= 0) return;   /* other taps on a detail page do nothing (no more closing by accident) */
    if (page == 0 && detail < 0 && y >= STRIP_Y && y < STRIP_Y + STRIP_H) { strip_tap(); return; }
    if (page == 0 && detail < 0 && y >= UPL_Y && y < UPL_Y + UPL_H) {   /* uplink strip -> Tengivakt */
        detail = 5; if (system("(/bin/sh /etc/pingtest.sh >/dev/null 2>&1 &)") == -1) {} redraw_flag = 1; return; }
    if (page == 0 && y >= T4_Y && y < T4Y[1] + T4_H) {      /* four core tiles */
        int c = x < 360 ? 0 : 1, r = y < T4Y[1] ? 0 : 1, low = (y - T4Y[r]) > 120;   /* low: the "›" line */
        if (r == 0 && c == 0) { mode = 14; fn_showpw = 0; }                             /* Ferdanet page */
        else if (r == 0 && c == 1) { if (low) { mode = 5; forget_armed = 0; }           /* Ytra net: Bluetooth */
                                     else { if (system("(/bin/sh /etc/wifi-net.sh scan >/dev/null 2>&1 &)") == -1) {} mode = 1; } }
        else if (r == 1 && c == 0) detail = low ? 2 : 3;                                /* Netöryggi (› = auglýsingavörn) */
        else { detail = 5; if (system("(/bin/sh /etc/pingtest.sh >/dev/null 2>&1 &)") == -1) {} }
        redraw_flag = 1; return;
    }
    if (page == 0 && detail < 0 && y >= 752 && y < 882) {   /* a vital card -> its 6 h trend */
        trend_var = x < 240 ? 0 : x < 476 ? 1 : 2; mode = 10; redraw_flag = 1; return; }
    if (page == 0 && y >= BB_Y && y < BB_Y + BB_H) {
        int idx = (x - 12) / 236; if (idx < 0) idx = 0; if (idx > 2) idx = 2;
        if (idx == 1 && !qr_visible()) return;
        flash_idx = idx; flash_until = now_ms() + 350;
        if (idx == 0) { mode = 3; confirm_until = now_ms() + 10000; }
        else if (idx == 1) { mode = 4; qr_until = now_ms() + 60000; qr_back = 0; }
        else { mode = 7; detail = -1; pet_last_mood = 0; }
        redraw_flag = 1; return;
    }
    long long t = now_ms();
    if (page == 0 && detail < 0 && x < 500 && y < 100) { enter_night(); return; }   /* the clock: nightstand */
    if (x > 520 && y < 140) { dim = !dim; set_backlight(!dim); redraw_flag = 1; return; }
    if (t - last_tap_ms < 500) { page = (page + 1) % NPAGES; last_tap_ms = -10000; redraw_flag = 1; }
    else last_tap_ms = t;
}
static void touch_event_core(struct input_event *e) {
    if (e->type == EV_KEY && e->code == BTN_TOUCH && e->value == 1) {
        awake_until = now_ms() + 30000; last_touch = now_ms(); forced_off = 0;
        if (screen_off) { swallow = 1; return; }
    }
    if (swallow) { if (e->type == EV_KEY && e->code == BTN_TOUCH && e->value == 0) swallow = 0; return; }
    if (e->type == EV_ABS && e->code == ABS_MT_POSITION_X) { cur_x = e->value; if (locked && down && lock_track) { lock_drag = cur_x - start_x; redraw_flag = 1; } }
    else if (e->type == EV_ABS && e->code == ABS_MT_POSITION_Y) cur_y = e->value;
    else if (e->type == EV_KEY && e->code == BTN_TOUCH) {
        if (e->value == 1) { down = 1; start_x = cur_x; start_y = cur_y; start_ms = now_ms();
            lock_track = locked && cur_y >= LK_Y - 30 && cur_y < LK_Y + LK_H + 30 && cur_x >= LK_X - 20 && cur_x < LK_X + LK_W; lock_drag = 0; }
        else if (down && locked && lock_track) {
            down = 0; lock_track = 0;
            int dx = cur_x - start_x, dy = cur_y - start_y; long long dur = now_ms() - start_ms;
            int on_handle = start_x < LK_X + LK_H + 20;
            if (dx * 100 >= (LK_W - LK_H) * 65 || (on_handle && dur >= 1000 && dx * dx + dy * dy < 40 * 40)) { locked = 0; mode = 0; detail = -1; if (night_mode) { night_mode = 0; set_backlight(!dim); } }
            lock_drag = 0; redraw_flag = 1;
        }
        else if (down) {
            down = 0;
            int dx = cur_x - start_x, dy = cur_y - start_y;
            long long dur = now_ms() - start_ms;
            if (0) {
            } else if (dur < 350 && dx * dx + dy * dy < 60 * 60) handle_tap(start_x, start_y);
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
static void touch_event(struct input_event *e) {
    static int saw_btn;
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
static void key_event(struct input_event *e) {
    static long long t_up[3], t_dn[3]; static int i_up, i_dn;
    if (e->type != EV_KEY) return;
    if (e->value != 1) return;
    long long t = now_ms();
    if (e->code == KEY_POWER) {   /* short press (28 Nov): lock; on the lock screen: screen off; screen off: wake to the lock */
        if (screen_off || forced_off) { forced_off = 0; last_touch = t; awake_until = t + 30000; locked = 1; lock_drag = 0; }
        else if (!locked && !pair_active()) { locked = 1; lock_drag = 0; mode = 0; detail = -1; page = 0; }
        else if (locked && !pair_active()) forced_off = 1;
        redraw_flag = 1; return;   /* three presses still power off (init's handler reads the same key) */
    }
    if (e->code == KEY_VOLUMEUP) {
        t_up[i_up % 3] = t; i_up++;
        if (i_up >= 3 && t - t_up[(i_up - 3) % 3] < 2000) { forced_off = 1; i_up = 0; }
    } else if (e->code == KEY_VOLUMEDOWN) {
        t_dn[i_dn % 3] = t; i_dn++;
        if (i_dn >= 3 && t - t_dn[(i_dn - 3) % 3] < 2000) {
            i_dn = 0; forced_off = 0; last_touch = t; awake_until = t + 30000;
            if (mode == 7 || mode == 8) mode = 0; else { mode = 7; detail = -1; pet_last_mood = 0; }
            redraw_flag = 1;
        }
    }
}
static void init_hw(void) {
    struct utsname u;
    g_mainline = !(uname(&u) == 0 && strncmp(u.release, "3.", 2) == 0);
    if (g_mainline) {
        ps_dir = "/sys/class/power_supply/qcom-battery";
        bl_path = "/sys/class/backlight/backlight/brightness";
        bl_min = 10;
    }
}
int main(void) {
    init_hw();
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
    pb = p; flip(draw);
    long long next = now_ms() + 5000;
    for (;;) {
        struct pollfd pf[4] = { { .fd = tfd, .events = POLLIN }, { .fd = kfd, .events = POLLIN }, { .fd = pfd, .events = POLLIN }, { .fd = wfd, .events = POLLIN } };
        int r = poll(pf, 4, (mode == 7 && !screen_off) ? 120 : 500);   /* negative fds are skipped */
        { static int browsing = 0;   /* the login browser (browser.sh) owns screen and touch: draw nothing, drop input */
          if (access("/run/browser-active", F_OK) == 0) {
              struct input_event ev[64];
              for (int i = 0; i < 4; i++) if (pf[i].fd >= 0) while (read(pf[i].fd, ev, sizeof ev) > 0) {}
              if (!browsing) { browsing = 1; screen_off = 0; forced_off = 0; set_backlight(1); dim = 0; }
              down = 0; last_touch = now_ms(); usleep(250000); continue;
          }
          if (browsing) { browsing = 0; detail = -1; mode = 0; redraw_flag = 1; last_touch = now_ms(); } }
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
            int want_off = forced_off || ((low_on_battery || is_night()) && now_ms() > awake_until) || now_ms() - last_touch > IDLE_OFF_MS;
            if (night_mode) want_off = forced_off || low_on_battery;   /* the bedside clock stays on (very dim) */
            if (want_off && !screen_off) { locked = 1; lock_drag = 0; mode = 0; detail = -1; page = 0; }   /* waking shows the lock screen */
            if (locked && !night_mode && !screen_off && !want_off && !pair_active() && now_ms() - last_touch > NIGHT_IDLE_MS) enter_night();
            if (!locked && !pair_active() && mode != 2 && mode != 7 && now_ms() - last_touch > LOCK_IDLE_MS) { locked = 1; lock_drag = 0; mode = 0; detail = -1; page = 0; redraw_flag = 1; }
            if (want_off != screen_off) {
                screen_off = want_off;
                if (want_off) set_bl_level(0); else if (night_mode) set_bl_level(NIGHT_BL); else set_backlight(!dim);
                if (!want_off) redraw_flag = 1;
            }
        }
        { static int was_pair = 0; int pa = pair_active();
          if (pa) { awake_until = now_ms() + 30000; last_touch = now_ms(); }
          if (pa != was_pair) { was_pair = pa; redraw_flag = 1; if (pa) { screen_off = 0; set_backlight(1); dim = 0; } } }
        if (mode == 5 && !redraw_flag && now_ms() >= next - 3000) redraw_flag = 1;   /* BT page refreshes every 2 s */
        if (screen_off) { usleep(500000); continue; }
        { FILE *gf = fopen("/run/fbtext-goto", "r");   /* test hook: "mode sub detail" opens a page (screenshots over ssh) */
          if (gf) { int m = 0, sb = 0, d = -1; if (fscanf(gf, "%d %d %d", &m, &sb, &d) >= 1) { mode = m; pet_sub = sb; detail = d; page = 0; if (m == 10) trend_var = sb;
                    if (m != 11 && m != 12) { locked = 0; if (night_mode) { night_mode = 0; set_backlight(!dim); } } if (m == 11) { mode = 0; locked = 1; } if (m == 12) enter_night(); if (m == 13) { mode = 13; locked = 0; } if (m == 14) { mode = 14; locked = 0; } if (m == 15) { fn_load(); fn_sel = sb; mode = 15; locked = 0; }
                    awake_until = now_ms() + 30000; redraw_flag = 1; } fclose(gf); unlink("/run/fbtext-goto"); } }
        if (mode == 7) { flip(draw); redraw_flag = 0; continue; }   /* the creature moves: redraw every frame */
        { static long long last_arm = 0; static int was_armed = 0; long long nw = now_ms();
          long long a[8] = { wdisc_until, wforget_until, vpn_armed, forget_armed, ns_armed, full_armed, devall_armed, fn_pause_armed };
          int on = 0; for (int i = 0; i < 8; i++) if (a[i] && nw < a[i]) on = 1;
          if ((on && nw - last_arm >= 1000) || (was_armed && !on)) { redraw_flag = 1; last_arm = nw; }
          was_armed = on; }
        if (redraw_flag || now_ms() >= next || (flash_until && now_ms() >= flash_until && flash_idx >= 0)) {
            if (flash_idx >= 0 && now_ms() >= flash_until) flash_idx = -1;
            flip(draw);
            redraw_flag = 0; next = now_ms() + 5000; last_sec = -1;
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

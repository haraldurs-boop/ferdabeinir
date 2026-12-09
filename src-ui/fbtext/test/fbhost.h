/* fbhost.h: host-side (x86_64 PC) render harness for fbtext. Only ever included under -DFB_HOST.
 * Included from fbtext.c right after the system headers. Everything fbtext does to the outside world is
 * redirected to a scratch copy of a fixture directory ($root/run, /etc, /var/log, /data, /proc, /sys ...), system()/popen()
 * are stubbed, the framebuffer is a memfd with the phone's geometry, there are no input devices and time is fixed.
 * The real main() loop of fbtext runs unchanged: the CLI (parsed in a constructor) writes the same /run/fbtext-goto and
 * /run/fbtext-tap test hooks the phone supports; fbhost_frame_done() (called after each frame) feeds taps and ends the run.
 *   fbtext-host --root DIR --mode N [--sub S] [--detail D] [--tap X,Y ...] [--now EPOCH] [--warm N] [--keep] --out page.png */
#ifndef FBHOST_H
#define FBHOST_H
#include <math.h>
#include <assert.h>
#include <ctype.h>
#include <errno.h>
#include <stdarg.h>
#include <zlib.h>

#define FBH_W 720
#define FBH_H 1280
#define FBH_STRIDE 2944
#define FBH_DEFAULT_NOW 1796826727L   /* 2026-12-09 14:32:07 UTC: a plain afternoon, so the night/evening logic stays out of the way */

static char fbh_root[512], fbh_orig_root[512], fbh_out[512];
static int fbh_keep, fbh_warm = 1, fbh_ntap, fbh_tapi, fbh_frames, fbh_fbfd = -1, fbh_polls;
static int fbh_tap[32][2];
static long fbh_now = FBH_DEFAULT_NOW; static long long fbh_skew_ms;

static const char *fbh_map(const char *p, char *buf, size_t n) {
    static const char *pre[] = { "/run", "/etc", "/var", "/data", "/proc", "/sys", "/usr", "/bin", "/tmp", 0 };
    if (!p || p[0] != '/') return p;
    for (int i = 0; pre[i]; i++) { size_t l = strlen(pre[i]);
        if (!strncmp(p, pre[i], l) && (p[l] == '/' || p[l] == 0)) { snprintf(buf, n, "%s%s", fbh_root, p); return buf; } }
    return p;
}
#define FBH_MAP(p) char fbh_b[1024]; p = fbh_map(p, fbh_b, sizeof fbh_b)

static FILE *fbh_fopen(const char *p, const char *m) { FBH_MAP(p); return fopen(p, m); }
static int fbh_open(const char *p, int fl, ...) {
    mode_t mode = 0; if (fl & O_CREAT) { va_list a; va_start(a, fl); mode = va_arg(a, int); va_end(a); }
    if (p && !strcmp(p, "/dev/fb0")) {
        if (fbh_fbfd < 0) { fbh_fbfd = (int)syscall(SYS_memfd_create, "fbhost-fb", 0);
                            if (fbh_fbfd < 0 || ftruncate(fbh_fbfd, (off_t)FBH_STRIDE * FBH_H)) { perror("memfd"); exit(1); } }
        return fbh_fbfd; }
    if (p && !strncmp(p, "/dev/", 5)) { errno = ENOENT; return -1; }   /* no input devices */
    FBH_MAP(p); return open(p, fl, mode);
}
static int fbh_access(const char *p, int m) { FBH_MAP(p); return access(p, m); }
static int fbh_stat(const char *p, struct stat *s) { FBH_MAP(p); return stat(p, s); }
static DIR *fbh_opendir(const char *p) { FBH_MAP(p); return opendir(p); }
static ssize_t fbh_readlink(const char *p, char *b, size_t n) { FBH_MAP(p); return readlink(p, b, n); }
static int fbh_unlink(const char *p) { FBH_MAP(p); return unlink(p); }
static int fbh_chmod(const char *p, mode_t m) { FBH_MAP(p); return chmod(p, m); }
static int fbh_mkdir(const char *p, mode_t m) { FBH_MAP(p); return mkdir(p, m); }
static int fbh_rename(const char *a, const char *b) { char x[1024], y[1024]; return rename(fbh_map(a, x, sizeof x), fbh_map(b, y, sizeof y)); }
static int fbh_system(const char *c) { fprintf(stderr, "[fbhost] system: %s\n", c); return 0; }
static FILE *fbh_popen(const char *c, const char *m) { fprintf(stderr, "[fbhost] popen(%s): %s\n", m, c); return NULL; }
static int fbh_ioctl(int fd, unsigned long rq, ...) {
    va_list a; va_start(a, rq); void *arg = va_arg(a, void *); va_end(a);
    if (fd != fbh_fbfd || fd < 0) { errno = ENOTTY; return -1; }
    if (rq == FBIOGET_VSCREENINFO) { struct fb_var_screeninfo *v = arg; memset(v, 0, sizeof *v);
        v->xres = v->xres_virtual = FBH_W; v->yres = v->yres_virtual = FBH_H; v->bits_per_pixel = 32;
        v->red.offset = 16; v->green.offset = 8; v->blue.offset = 0; v->red.length = v->green.length = v->blue.length = 8; return 0; }
    if (rq == FBIOGET_FSCREENINFO) { struct fb_fix_screeninfo *f = arg; memset(f, 0, sizeof *f);
        f->line_length = FBH_STRIDE; f->smem_len = FBH_STRIDE * FBH_H; return 0; }
    return 0;   /* FBIOPAN_DISPLAY and the rest: nothing to do */
}
static int fbh_uname(struct utsname *u) { memset(u, 0, sizeof *u); snprintf(u->release, sizeof u->release, "7.0.0-fbhost"); snprintf(u->sysname, sizeof u->sysname, "Linux"); return 0; }
static int fbh_poll(struct pollfd *f, nfds_t n, int t) {   /* nothing to wait for: the harness only needs the loop to turn */
    (void)f; (void)n; (void)t;
    if (++fbh_polls > 400) { fprintf(stderr, "[fbhost] no frame after 400 loop passes (screen off or stuck); giving up\n"); exit(2); }
    return 0; }
static int fbh_clock(clockid_t c, struct timespec *t) { int r = clock_gettime(c, t); t->tv_sec += fbh_skew_ms / 1000; t->tv_nsec += (fbh_skew_ms % 1000) * 1000000L;
    if (t->tv_nsec >= 1000000000L) { t->tv_sec++; t->tv_nsec -= 1000000000L; } return r; }
static time_t fbh_time(time_t *o) { time_t t = fbh_now + fbh_skew_ms / 1000; if (o) *o = t; return t; }

static void fbh_cleanup(void) {
    if (!fbh_keep && fbh_root[0]) { char c[640]; snprintf(c, sizeof c, "rm -rf '%s'", fbh_root); if (system(c)) {} }
}
static void fbh_usage(void) {
    fprintf(stderr, "usage: fbtext-host --root DIR --mode N [--sub S] [--detail D] [--tap X,Y ...] [--now EPOCH] [--warm N] [--keep] --out page.png\n"
                    "  DIR holds the phone's files under run/ etc/ var/log/ data/ proc/ sys/ (copied to a scratch dir; {{NOW-120}} etc. in files expands to epoch seconds)\n");
    exit(2);
}
__attribute__((constructor)) static void fbh_ctor(int argc, char **argv) {
    int mode = 0, sub = 0, detail = -1; const char *root = NULL;
    for (int i = 1; i < argc; i++) {
        const char *a = argv[i], *v = i + 1 < argc ? argv[i + 1] : NULL;
        if (!strcmp(a, "--root") && v) { root = v; i++; }
        else if (!strcmp(a, "--mode") && v) { mode = atoi(v); i++; }
        else if (!strcmp(a, "--sub") && v) { sub = atoi(v); i++; }
        else if (!strcmp(a, "--detail") && v) { detail = atoi(v); i++; }
        else if (!strcmp(a, "--now") && v) { fbh_now = atol(v); i++; }
        else if (!strcmp(a, "--warm") && v) { fbh_warm = atoi(v); i++; }
        else if (!strcmp(a, "--out") && v) { snprintf(fbh_out, sizeof fbh_out, "%s", v); i++; }
        else if (!strcmp(a, "--tap") && v) { if (fbh_ntap < 32 && sscanf(v, "%d,%d", &fbh_tap[fbh_ntap][0], &fbh_tap[fbh_ntap][1]) == 2) fbh_ntap++; i++; }
        else if (!strcmp(a, "--keep")) fbh_keep = 1;
        else fbh_usage();
    }
    if (!root || !fbh_out[0]) fbh_usage();
    snprintf(fbh_orig_root, sizeof fbh_orig_root, "%s", root);
    const char *td = getenv("TMPDIR"); char tmpl[600]; snprintf(tmpl, sizeof tmpl, "%s/fbhost.XXXXXX", td ? td : "/tmp"); if (!mkdtemp(tmpl)) { perror("mkdtemp"); exit(1); }
    snprintf(fbh_root, sizeof fbh_root, "%s", tmpl); atexit(fbh_cleanup);
    char c[2048];
    /* copy (new mtimes), make the usual directories, expand {{NOW}} / {{NOW-N}} / {{NOW+N}}, pin every mtime to "now" */
    snprintf(c, sizeof c, "cp -r '%s'/. '%s'/ && mkdir -p '%s'/run '%s'/etc '%s'/var/log '%s'/data '%s'/tmp && "
        "find '%s' -type f -exec perl -pi -e 's/\\{\\{NOW([-+]\\d+)?\\}\\}/%ld+($1||0)/ge' {} + && find '%s' -exec touch -h -d @%ld {} +",
        root, fbh_root, fbh_root, fbh_root, fbh_root, fbh_root, fbh_root, fbh_root, fbh_now, fbh_root, fbh_now);
    if (system(c)) { fprintf(stderr, "fbhost: preparing scratch root failed\n"); exit(1); }
    snprintf(c, sizeof c, "%s/run/fbtext-goto", fbh_root);
    FILE *g = fopen(c, "w"); if (!g) { perror("goto"); exit(1); }
    fprintf(g, "%d %d %d\n", mode, sub, detail); fclose(g);
}
/* PNG (RGB8, zlib) from the BGRX framebuffer */
static void fbh_write_png(const uint8_t *px, unsigned w, unsigned h, unsigned stride, const char *path) {
    size_t rl = 1 + (size_t)w * 3, rawn = rl * h; uint8_t *raw = malloc(rawn);
    for (unsigned y = 0; y < h; y++) { uint8_t *o = raw + y * rl; *o++ = 0;
        for (unsigned x = 0; x < w; x++) { const uint8_t *s = px + (size_t)y * stride + x * 4; *o++ = s[2]; *o++ = s[1]; *o++ = s[0]; } }
    uLongf zn = compressBound(rawn); uint8_t *z = malloc(zn);
    if (compress2(z, &zn, raw, rawn, 6) != Z_OK) { fprintf(stderr, "fbhost: zlib failed\n"); exit(1); }
    FILE *o = fopen(path, "wb"); if (!o) { perror(path); exit(1); }
    static const uint8_t sig[8] = { 137, 80, 78, 71, 13, 10, 26, 10 }; fwrite(sig, 1, 8, o);
    #define CHUNK(type, data, len) do { uint8_t l4[4] = { (uint8_t)((len) >> 24), (uint8_t)((len) >> 16), (uint8_t)((len) >> 8), (uint8_t)(len) }; \
        fwrite(l4, 1, 4, o); fwrite(type, 1, 4, o); if (len) fwrite(data, 1, len, o); \
        uLong cr = crc32(crc32(0, (const Bytef *)type, 4), (const Bytef *)(len ? (const void *)data : (const void *)""), len); \
        uint8_t c4[4] = { (uint8_t)(cr >> 24), (uint8_t)(cr >> 16), (uint8_t)(cr >> 8), (uint8_t)cr }; fwrite(c4, 1, 4, o); } while (0)
    uint8_t ih[13] = { (uint8_t)(w >> 24), (uint8_t)(w >> 16), (uint8_t)(w >> 8), (uint8_t)w, (uint8_t)(h >> 24), (uint8_t)(h >> 16), (uint8_t)(h >> 8), (uint8_t)h, 8, 2, 0, 0, 0 };
    uint32_t zl = (uint32_t)zn;
    CHUNK("IHDR", ih, 13); CHUNK("IDAT", z, zl); CHUNK("IEND", "", 0);
    fclose(o); free(raw); free(z);
}
/* called by fbtext's main loop after every frame; returns 1 when another frame is wanted, else writes the PNG and exits */
static int fbh_frame_done(const uint8_t *px, unsigned w, unsigned h, unsigned stride) {
    fbh_frames++;
    if (fbh_frames <= fbh_warm) { fbh_skew_ms += 30000; return 1; }   /* warm-up frames: time-based states (restart after 8 s, AP down 20 s) settle */
    if (fbh_tapi < fbh_ntap) { char c[640]; snprintf(c, sizeof c, "%s/run/fbtext-tap", fbh_root);
        FILE *t = fopen(c, "w"); if (t) { fprintf(t, "%d %d\n", fbh_tap[fbh_tapi][0], fbh_tap[fbh_tapi][1]); fclose(t); } fbh_tapi++; return 1; }
    fbh_write_png(px, w, h, stride, fbh_out);
    fprintf(stderr, "[fbhost] wrote %s (%d frames)\n", fbh_out, fbh_frames);
    exit(0);
}

#define fopen(p, m) fbh_fopen(p, m)
#define open(...) fbh_open(__VA_ARGS__)
#define access(p, m) fbh_access(p, m)
#define stat(p, s) fbh_stat(p, s)
#define opendir(p) fbh_opendir(p)
#define readlink(p, b, n) fbh_readlink(p, b, n)
#define unlink(p) fbh_unlink(p)
#define chmod(p, m) fbh_chmod(p, m)
#define mkdir(p, m) fbh_mkdir(p, m)
#define rename(a, b) fbh_rename(a, b)
#define system(c) fbh_system(c)
#define popen(c, m) fbh_popen(c, m)
#define ioctl(fd, ...) fbh_ioctl(fd, __VA_ARGS__)
#define uname(u) fbh_uname(u)
#define poll(f, n, t) fbh_poll(f, n, t)
#define usleep(x) ((void)(x))
#define clock_gettime(c, t) fbh_clock(c, t)
#define time(t) fbh_time(t)

#define FBH_FRAME() do { if (fbh_frame_done(p, v.xres, v.yres, f.line_length)) redraw_flag = 1; } while (0)
#endif

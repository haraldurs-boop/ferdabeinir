/*
 * btvakt: Bluetooth for the travel router, without BlueZ/dbus (static, kernel APIs only).
 *
 *  - mgmt API (HCI_CHANNEL_CONTROL): power, SSP, bondable, name, IO capability DisplayYesNo,
 *    stored link keys (/etc/bt/keys), pairing confirmation shown on the screen
 *    (/run/bt-pair.txt; the screen answers in /run/bt-pair.ans).
 *  - PAN user (PANU) to the paired phone's tethering (NAP): L2CAP PSM 15, BNEP setup, then the
 *    kernel BNEP driver makes bnep0; udhcpc with /etc/bt-dhcp.sh adds a default route.
 *      auto:   (only with /etc/bt-auto-pan) when the Wi-Fi uplink has had no IPv4 for ~1 min, retry every 2 min;
 *              dropped again after the Wi-Fi uplink has been fine for 3 min.
 *      forced: /run/bt-cmd "pan-on" (route preferred over Wi-Fi) until "pan-off".
 *  - commands in /run/bt-cmd: discoverable | pan-on | pan-off | forget
 *  - status in /run/bt-status.txt: "state|text|ip" for the screen and the web page.
 */
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <poll.h>
#include <errno.h>
#include <time.h>
#include <signal.h>
#include <sys/socket.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/sysinfo.h>

#define AF_BT 31
#define BTPROTO_L2CAP 0
#define BTPROTO_HCI 1
#define BTPROTO_BNEP 4
#define SOL_BLUETOOTH 274
#define BT_SECURITY 4
#define HCI_CHANNEL_CONTROL 3
#define NODEV 0xffff
#define BNEPCONNADD _IOW('B', 200, int)

struct sockaddr_hci { sa_family_t f; uint16_t dev, chan; };
struct sockaddr_l2 { sa_family_t f; uint16_t psm; uint8_t bdaddr[6]; uint16_t cid; uint8_t type; } __attribute__((packed));
struct bt_security { uint8_t level, key_size; };
struct bnep_connadd_req { int sock; uint32_t flags; uint16_t role; char device[16]; };
struct link_key { uint8_t addr[6], type, key_type, val[16], pin_len; } __attribute__((packed));

#define KEYS "/etc/bt/keys"
#define NAMES "/etc/bt/names"
#define PANDEV "/etc/bt/pan"

static int ms;                 /* mgmt socket */
static struct link_key keys[16]; static int nkeys;
static uint8_t pair_addr[6]; static int pair_type, pair_pending; static time_t pair_deadline;
/* 26 Nov: with a stale key, forced mode re-paired every 2 min forever and the phone got a pairing request
 * each time. After 3 failed pairings in a row, stop trying (forced and auto) until the user asks again. */
static int auth_fails;
static time_t pan_up_at; static int quick_drops;   /* 28 Nov field trip: phone dropped every new PAN within a minute */
static int pan_up, pan_forced, pan_fail_logged; static time_t next_pan_try, wifi_ok_since, wifi_bad_since;
static char status_extra[64];
static int need_setup;
static int pan_sock = -1;          /* controller (re)appeared, e.g. after the bridge restarted */

static void ev(const char *msg)
{
    char cmd[300];
    snprintf(cmd, sizeof cmd, "/bin/sh /etc/ev.sh '%s'", msg);
    if (system(cmd) == -1) {}
}
static void kmsg(const char *m) { int fd = open("/dev/kmsg", O_WRONLY); if (fd >= 0) { if (write(fd, m, strlen(m))) {} close(fd); } }
static void fmt_addr(char *o, const uint8_t a[6]) { sprintf(o, "%02X:%02X:%02X:%02X:%02X:%02X", a[5], a[4], a[3], a[2], a[1], a[0]); }
static int parse_addr(const char *s, uint8_t a[6])
{
    unsigned v[6]; int i;
    if (sscanf(s, "%x:%x:%x:%x:%x:%x", &v[0], &v[1], &v[2], &v[3], &v[4], &v[5]) != 6) return -1;
    for (i = 0; i < 6; i++) a[5 - i] = v[i];
    return 0;
}
static void write_file(const char *p, const char *s)
{
    char tmp[128]; FILE *f;
    snprintf(tmp, sizeof tmp, "%s.tmp", p);
    f = fopen(tmp, "w"); if (!f) return;
    fputs(s, f); fclose(f); rename(tmp, p);
}

/* ---------- device names (from the connect event's EIR) ---------- */
static void name_of(const uint8_t a[6], char *out, int max)
{
    char as[20], line[160]; FILE *f = fopen(NAMES, "r");
    fmt_addr(as, a); snprintf(out, max, "%s", as);
    if (!f) return;
    while (fgets(line, sizeof line, f))
        if (!strncmp(line, as, 17) && line[17] == ' ') { line[strcspn(line, "\n")] = 0; snprintf(out, max, "%.60s", line + 18); }
    fclose(f);
}
static void save_name(const uint8_t a[6], const char *name)
{
    char as[20], line[160], cur[100]; FILE *f, *o;
    name_of(a, cur, sizeof cur);
    if (!strcmp(cur, name)) return;
    fmt_addr(as, a);
    o = fopen(NAMES ".tmp", "w"); if (!o) return;
    if ((f = fopen(NAMES, "r"))) { while (fgets(line, sizeof line, f)) if (strncmp(line, as, 17)) fputs(line, o); fclose(f); }
    fprintf(o, "%s %s\n", as, name); fclose(o); rename(NAMES ".tmp", NAMES);
}

/* ---------- mgmt ---------- */
static void handle_event(uint16_t code, const uint8_t *d, int len);

static int mgmt(uint16_t op, const void *p, uint16_t len)
{
    uint8_t b[600]; struct pollfd pf = { 0, POLLIN, 0 };
    b[0] = op; b[1] = op >> 8; b[2] = 0; b[3] = 0; b[4] = len; b[5] = len >> 8;
    memcpy(b + 6, p, len);
    if (write(ms, b, 6 + len) < 0) return -1;
    pf.fd = ms;
    while (poll(&pf, 1, 5000) > 0) {
        int n = read(ms, b, sizeof b); uint16_t code;
        if (n < 6) continue;
        code = b[0] | b[1] << 8;
        if ((code == 1 || code == 2) && n >= 9 && (b[6] | b[7] << 8) == op) return b[8];
        handle_event(code, b + 6, n - 6);
    }
    return -2;
}
static int set1(uint16_t op, uint8_t v) { return mgmt(op, &v, 1); }

static void load_keys(void)
{
    uint8_t b[3 + sizeof keys]; int fd = open(KEYS, O_RDONLY), n = 0;
    if (fd >= 0) { n = read(fd, keys, sizeof keys); close(fd); }
    nkeys = n > 0 ? n / (int)sizeof(struct link_key) : 0;
    b[0] = 0; b[1] = nkeys; b[2] = 0;
    memcpy(b + 3, keys, nkeys * sizeof(struct link_key));
    printf("load %d link keys: st=%d\n", nkeys, mgmt(0x0012, b, 3 + nkeys * sizeof(struct link_key)));
}
static void store_key(const struct link_key *k)
{
    int i, fd;
    for (i = 0; i < nkeys; i++) if (!memcmp(keys[i].addr, k->addr, 6)) break;
    if (i == nkeys) { if (nkeys == 16) { memmove(keys, keys + 1, 15 * sizeof *keys); i = 15; } else nkeys++; }
    keys[i] = *k;
    fd = open(KEYS ".tmp", O_WRONLY | O_CREAT | O_TRUNC, 0600);
    if (fd < 0) return;
    if (write(fd, keys, nkeys * sizeof *keys)) {}
    close(fd); rename(KEYS ".tmp", KEYS);
}

/* LE keys: long-term keys (36 bytes each) and identity resolving keys (23 bytes each), appended
 * per device and loaded at start, so a bonded phone is known again after a reboot even though it
 * uses changing random addresses. Files are root-only. */
#define LTKS "/etc/bt/ltks"
#define IRKS "/etc/bt/irks"
static void store_blob(const char *path, const uint8_t *rec, int len, int addr_off)
{
    uint8_t buf[36 * 32]; int n = 0, fd, i, keep = 0;
    fd = open(path, O_RDONLY);
    if (fd >= 0) { n = read(fd, buf, sizeof buf - len); close(fd); if (n < 0) n = 0; }
    /* drop older records of the same device (same identity address + type, and for LTKs same master flag) */
    for (i = 0; i + len <= n; i += len) {
        int same = !memcmp(buf + i + addr_off, rec + addr_off, 7) && (len != 36 || buf[i + 8] == rec[8]);
        if (!same) { memmove(buf + keep, buf + i, len); keep += len; }
    }
    if (keep + len > (int)sizeof buf) { memmove(buf, buf + len, keep - len); keep -= len; }
    memcpy(buf + keep, rec, len); keep += len;
    fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0600);
    if (fd < 0) return;
    if (write(fd, buf, keep)) {}
    close(fd);
}
static void load_blob(const char *path, uint16_t op, int len)
{
    uint8_t buf[2 + 36 * 32]; int n = 0, fd = open(path, O_RDONLY);
    if (fd >= 0) { n = read(fd, buf + 2, sizeof buf - 2); close(fd); if (n < 0) n = 0; }
    n -= n % len;
    buf[0] = (n / len) & 0xff; buf[1] = (n / len) >> 8;
    printf("load %d records from %s: st=%d\n", n / len, path, mgmt(op, buf, 2 + n));
}

static void controller_setup(void)
{
    uint8_t name[260] = {0}, cls[2] = { 0x03, 0x00 };   /* major class: LAN / network access point */
    printf("power off: %d\n", set1(0x0005, 0));
    printf("ssp: %d\n", set1(0x000B, 1));
    printf("le: %d\n", set1(0x000D, 1));
    printf("bondable: %d\n", set1(0x0009, 1));
    printf("connectable: %d\n", set1(0x0007, 1));
    printf("io cap: %d\n", set1(0x0018, 1));                /* DisplayYesNo */
    strcpy((char *)name, "Ferdabeinir");
    printf("name: %d\n", mgmt(0x000F, name, 260));
    printf("class: %d\n", mgmt(0x000E, cls, 2));
    load_keys();
    load_blob(IRKS, 0x0030, 23);
    load_blob(LTKS, 0x0013, 36);
    printf("power on: %d\n", set1(0x0005, 1));
    fflush(stdout);
}

static void handle_event(uint16_t code, const uint8_t *d, int len)
{
    char as[20], nm[100], msg[200];
    switch (code) {
    case 0x0004:                                   /* index added */
        need_setup = 1; break;
    case 0x0005:                                   /* index removed */
        pan_up = 0; break;
    case 0x0009:                                   /* new link key */
        if (len >= 26) {
            const struct link_key *k = (const void *)(d + 1);
            fmt_addr(as, k->addr);
            if (d[0]) { store_key(k); write_file(PANDEV, as); }
            name_of(k->addr, nm, sizeof nm);
            snprintf(msg, sizeof msg, "Bluetooth: paraður við %s", nm); ev(msg);
            { uint8_t nd[3] = { 0, 0, 0 }; status_extra[0] = 0; mgmt(0x0006, nd, 3); }   /* paired: stop being discoverable */
        }
        break;
    case 0x000B:                                   /* device connected: pick the name out of EIR */
        if (len >= 13) {
            int el = d[11] | d[12] << 8, i = 13;
            while (i + 1 < 13 + el && i < len) {
                int l = d[i], t = d[i + 1];
                if (!l) break;
                if ((t == 0x09 || t == 0x08) && l > 1 && l < 100) {
                    char n[100]; int j, o = 0;
                    for (j = 0; j < l - 1; j++) { char c = d[i + 2 + j]; if (c != '\'' && c != '|' && c != '\n') n[o++] = c; }
                    n[o] = 0; save_name(d, n);
                }
                i += l + 1;
            }
        }
        break;
    case 0x000A:                                   /* new LE long-term key */
        if (len >= 37 && d[0]) store_blob(LTKS, d + 1, 36, 0);
        if (!pair_pending) unlink("/run/bt-pair.txt");   /* a passkey shown for LE pairing is done */
        break;
    case 0x0018:                                   /* new identity resolving key */
        if (len >= 30 && d[0]) store_blob(IRKS, d + 7, 23, 0);
        unlink("/run/bt-pair.txt");
        break;
    case 0x0017:                                   /* passkey to type on the phone (LE legacy pairing) */
        if (len >= 12) {
            uint32_t v = d[7] | d[8] << 8 | d[9] << 16 | (uint32_t)d[10] << 24;
            snprintf(msg, sizeof msg, "%06u|Sláðu þessa tölu inn í símanum\n", v % 1000000);
            unlink("/run/bt-pair.ans"); write_file("/run/bt-pair.txt", msg);
        }
        break;
    case 0x000E:                                   /* legacy PIN request: we have no keypad */
        mgmt(0x0016, d, 7); break;
    case 0x0010:                                   /* passkey entry request: no keypad either */
        mgmt(0x001F, d, 7); break;
    case 0x000F:                                   /* numeric comparison: ask on the screen */
        if (len >= 12) {
            uint32_t v = d[8] | d[9] << 8 | d[10] << 16 | (uint32_t)d[11] << 24;
            memcpy(pair_addr, d, 6); pair_type = d[6]; pair_pending = 1; pair_deadline = time(NULL) + 30;
            name_of(d, nm, sizeof nm);
            snprintf(msg, sizeof msg, "%06u|%s\n", v % 1000000, nm);
            unlink("/run/bt-pair.ans");
            write_file("/run/bt-pair.txt", msg);
        }
        break;
    case 0x0011:                                   /* auth failed */
        if (len >= 8) { name_of(d, nm, sizeof nm); snprintf(msg, sizeof msg, "Bluetooth: pörun við %s mistókst", nm); ev(msg); }
        pair_pending = 0; unlink("/run/bt-pair.txt");
        if (++auth_fails == 3) {
            pan_forced = 0; unlink("/run/bt-force");
            ev("Bluetooth: hætti eftir 3 misheppnaðar paranir. Gleymdu pöruninni í báðum símum og paraðu aftur");
        }
        break;
    }
}

static void pair_answer(int yes)
{
    uint8_t b[7]; memcpy(b, pair_addr, 6); b[6] = pair_type;
    mgmt(yes ? 0x001C : 0x001D, b, 7);
    pair_pending = 0; unlink("/run/bt-pair.txt"); unlink("/run/bt-pair.ans");
}

/* ---------- PAN ---------- */
static int iface_exists(const char *n) { char p[64]; snprintf(p, sizeof p, "/sys/class/net/%s", n); return access(p, F_OK) == 0; }
static int has_ipv4(const char *n)
{
    char cmd[96], buf[64] = ""; FILE *f;
    snprintf(cmd, sizeof cmd, "ip -4 addr show %s 2>/dev/null | grep -c 'inet '", n);
    f = popen(cmd, "r"); if (!f) return 0;
    if (!fgets(buf, sizeof buf, f)) buf[0] = 0;
    pclose(f); return atoi(buf) > 0;
}

static void drop_bredr_key(const uint8_t a[6])
{
    uint8_t b[8]; int i, j = 0, fd;
    memcpy(b, a, 6); b[6] = 0; b[7] = 1;               /* BR/EDR address type, disconnect */
    printf("unpair bredr: %d\n", mgmt(0x001B, b, 8)); fflush(stdout);
    for (i = 0; i < nkeys; i++) if (memcmp(keys[i].addr, a, 6)) keys[j++] = keys[i];
    nkeys = j;
    fd = open(KEYS ".tmp", O_WRONLY | O_CREAT | O_TRUNC, 0600);
    if (fd >= 0) { if (write(fd, keys, nkeys * sizeof *keys)) {} close(fd); rename(KEYS ".tmp", KEYS); }
}
static int pan_repaired;   /* one automatic re-pair per connect request */

static int pan_connect(const char *why)
{
    char as[20], nm[100], msg[200]; int n = 0; uint8_t a[6], req[7] = { 0x01, 0x01, 0x02, 0x11, 0x16, 0x11, 0x15 }, rsp[16];
    struct sockaddr_l2 sa = { AF_BT, 0, {0}, 0, 0 };
    struct bt_security sec = { 2, 0 };
    struct bnep_connadd_req cr; struct pollfd pf; int s, c;
    FILE *f = fopen(PANDEV, "r");
    if (!f) return -1;
    if (!fgets(as, sizeof as, f)) as[0] = 0;
    fclose(f);
    if (parse_addr(as, a)) return -1;
    name_of(a, nm, sizeof nm);
    s = socket(AF_BT, SOCK_SEQPACKET, BTPROTO_L2CAP);
    if (s < 0) return -1;
    setsockopt(s, SOL_BLUETOOTH, BT_SECURITY, &sec, sizeof sec);
    {   /* BNEP needs an L2CAP MTU of at least 1691 or Android drops the channel during configuration */
        struct { uint16_t omtu, imtu, flush_to; uint8_t mode, fcs, max_tx; uint16_t txwin; } o;
        socklen_t ol = sizeof o;
        if (getsockopt(s, 6 /* SOL_L2CAP */, 1 /* L2CAP_OPTIONS */, &o, &ol) == 0) {
            o.imtu = o.omtu = 1691;
            if (setsockopt(s, 6, 1, &o, ol) < 0) printf("pan: set mtu failed: %s\n", strerror(errno));
        } else printf("pan: get l2cap options failed: %s\n", strerror(errno));
    }
    sa.psm = 15; memcpy(sa.bdaddr, a, 6);
    printf("pan: l2cap connect to %s\n", as); fflush(stdout);
    if (connect(s, (void *)&sa, sizeof sa) < 0) {
        n = errno; printf("pan: connect failed: %s\n", strerror(n)); fflush(stdout); close(s);
        if ((n == EBADE || n == EACCES) && !pan_repaired) {
            /* the phone no longer has our link key (e.g. after it re-bonded over BLE for the app):
             * forget only that key and connect again, which starts a fresh pairing with the code on screen */
            pan_repaired = 1;
            ev("Bluetooth: lykillinn passaði ekki lengur, para aftur. Staðfestu kóðann á símanum og skjánum");
            drop_bredr_key(a);
            {   /* pair in the background: the main loop shows the code and passes the answer on */
                uint8_t pr[8]; memcpy(pr, a, 6); pr[6] = 0; pr[7] = 1;   /* BR/EDR, DisplayYesNo */
                printf("pair device: %d\n", mgmt(0x0019, pr, 8)); fflush(stdout);
            }
            next_pan_try = time(NULL) + 45;                    /* then connect again (forced mode loop) */
            return -1;
        }
        goto fail_errno;
    }
    printf("pan: l2cap connected, sending BNEP setup\n"); fflush(stdout);
    if (write(s, req, 7) != 7) { n = errno; close(s); goto fail_errno; }
    pf.fd = s; pf.events = POLLIN;
    if (poll(&pf, 1, 10000) <= 0 || (n = read(s, rsp, sizeof rsp)) < 4) { printf("pan: no BNEP setup response (n=%d errno=%s)\n", n, strerror(errno)); fflush(stdout); close(s); n = ETIMEDOUT; goto fail_errno; }
    printf("pan: BNEP rsp %02x %02x %02x %02x\n", rsp[0], rsp[1], rsp[2], rsp[3]); fflush(stdout);
    if (rsp[0] != 0x01 || rsp[1] != 0x02 || rsp[2] || rsp[3]) {
        close(s);
        snprintf(msg, sizeof msg, "Bluetooth: %s hafnaði netdeilingu (kóði %d)", nm, rsp[2] << 8 | rsp[3]);
        if (!pan_fail_logged) { ev(msg); pan_fail_logged = 1; }
        return -1;
    }
    c = socket(AF_BT, SOCK_RAW, BTPROTO_BNEP);
    memset(&cr, 0, sizeof cr); cr.sock = s; cr.role = 0x1115; strcpy(cr.device, "bnep0");
    if (c < 0 || ioctl(c, BNEPCONNADD, &cr) < 0) { n = errno; printf("pan: BNEPCONNADD failed: %s\n", strerror(n)); fflush(stdout); if (c >= 0) close(c); close(s); goto fail_errno; }
    close(c);
    if (pan_sock >= 0) close(pan_sock);
    pan_sock = s;                              /* kept open while the BNEP session lives, as BlueZ does */
    printf("pan: bnep device %s\n", cr.device); fflush(stdout);
    if (system("ip link set bnep0 up; /bin/busybox udhcpc -i bnep0 -s /etc/bt-dhcp.sh -t 8 -T 2 -b -p /run/udhcpc.bnep0.pid </dev/null >/var/log/bt-dhcp.log 2>&1") == -1) {}
    pan_up = 1; pan_fail_logged = 0; auth_fails = 0; pan_up_at = time(NULL);
    snprintf(msg, sizeof msg, "Bluetooth: netdeiling um %s tengd (%s)", nm, why); ev(msg);
    kmsg("BTVAKT pan up\n");
    return 0;
fail_errno:
    if (!pan_fail_logged) {
        snprintf(msg, sizeof msg, "Bluetooth: náði ekki netdeilingu um %s (%s). Er kveikt á Bluetooth-netdeilingu í símanum?",
                 nm, n == EHOSTDOWN || n == ETIMEDOUT ? "svarar ekki" : n == ECONNREFUSED ? "hafnað" : strerror(n));
        ev(msg); pan_fail_logged = 1;
    }
    return -1;
}

static void pan_down(const char *why)
{
    uint8_t a[6], b[7]; char as[20], msg[160]; FILE *f;
    if (system("kill $(cat /run/udhcpc.bnep0.pid 2>/dev/null) 2>/dev/null; rm -f /run/udhcpc.bnep0.pid") == -1) {}
    if ((f = fopen(PANDEV, "r"))) {
        if (fgets(as, sizeof as, f) && !parse_addr(as, a)) { memcpy(b, a, 6); b[6] = 0; mgmt(0x0014, b, 7); }
        fclose(f);
    }
    if (pan_up) { snprintf(msg, sizeof msg, "Bluetooth: netdeiling aftengd (%s)", why); ev(msg); }
    if (pan_sock >= 0) { close(pan_sock); pan_sock = -1; }
    pan_up = 0;
}

static void update_status(void)
{
    char line[300], nm[100] = "", ip[64] = ""; uint8_t a[6]; char as[20]; FILE *f = fopen(PANDEV, "r");
    if (f) { if (fgets(as, sizeof as, f) && !parse_addr(as, a)) name_of(a, nm, sizeof nm); fclose(f); }
    if (pan_up) {
        FILE *p = popen("ip -4 addr show bnep0 2>/dev/null | sed -n 's/.*inet \\([0-9.]*\\).*/\\1/p'", "r");
        if (p) { if (!fgets(ip, sizeof ip, p)) ip[0] = 0; ip[strcspn(ip, "\n")] = 0; pclose(p); }
        snprintf(line, sizeof line, "pan|Netdeiling um %s%s|%s\n", nm, pan_forced ? " (valið)" : "", ip);
    } else if (status_extra[0]) snprintf(line, sizeof line, "%s\n", status_extra);
    else if (nm[0]) snprintf(line, sizeof line, "ready|Paraður: %s|\n", nm);
    else snprintf(line, sizeof line, "none|Enginn sími paraður|\n");
    write_file("/run/bt-status.txt", line);
}

static void do_command(void)
{
    char c[64] = ""; FILE *f = fopen("/run/bt-cmd", "r");
    if (!f) return;
    if (!fgets(c, sizeof c, f)) c[0] = 0;
    fclose(f); unlink("/run/bt-cmd");
    c[strcspn(c, "\r\n")] = 0;
    if (!strcmp(c, "discoverable")) {
        uint8_t d[3] = { 1, 120, 0 };
        auth_fails = 0;
        printf("discoverable: %d\n", mgmt(0x0006, d, 3));
        snprintf(status_extra, sizeof status_extra, "pairing|Sýnilegur í 2 mín. Veldu Ferdabeinir í símanum.|");
        ev("Bluetooth: sýnilegur í 2 mín. til pörunar");
    } else if (!strcmp(c, "pan-on")) {
        pan_repaired = 0; auth_fails = 0;
        pan_forced = 1; write_file("/run/bt-force", "1\n");
        if (pan_up) pan_down("skipt yfir í valda tengingu");
        pan_fail_logged = 0;
        if (pan_connect("valið handvirkt") && !pan_repaired) { pan_forced = 0; unlink("/run/bt-force"); }   /* re-pairing: keep trying */
    } else if (!strcmp(c, "pan-off")) {
        pan_forced = 0; unlink("/run/bt-force"); pan_down("valið handvirkt");
        next_pan_try = time(NULL) + 600;      /* do not jump straight back on in auto mode */
    } else if (!strcmp(c, "forget")) {
        int i;
        pan_down("pörun gleymd");
        for (i = 0; i < nkeys; i++) { uint8_t b[8]; memcpy(b, keys[i].addr, 6); b[6] = 0; b[7] = 1; mgmt(0x001B, b, 8); }
        nkeys = 0; unlink(KEYS); unlink(PANDEV);
        ev("Bluetooth: öllum pörunum eytt");
    }
}

#include "ble.c"

int main(void)
{
    struct sockaddr_hci a = { AF_BT, NODEV, HCI_CHANNEL_CONTROL };
    time_t last_tick = 0, disc_until = 0;
    signal(SIGPIPE, SIG_IGN);
    mkdir("/etc/bt", 0700);
    ms = socket(AF_BT, SOCK_RAW, BTPROTO_HCI);
    if (ms < 0 || bind(ms, (void *)&a, sizeof a) < 0) { perror("mgmt"); return 1; }
    controller_setup();
    ble_start();
    update_status();
    for (;;) {
        struct pollfd pf[3] = { { ms, POLLIN, 0 }, { ble_listen, POLLIN, 0 }, { ble_cli, POLLIN, 0 } };
        uint8_t b[600]; time_t now;
        if (poll(pf, 3, 1000) > 0) {
            if (pf[0].revents & POLLIN) {
                int n = read(ms, b, sizeof b);
                if (n >= 6) handle_event(b[0] | b[1] << 8, b + 6, n - 6);
            }
            if (ble_listen >= 0 && (pf[1].revents & POLLIN)) ble_accept();
            if (ble_cli >= 0 && (pf[2].revents & (POLLIN | POLLHUP | POLLERR))) ble_read();
        }
        now = time(NULL);
        if (need_setup) { need_setup = 0; sleep(1); controller_setup(); ble_start(); kmsg("BTVAKT controller re-setup\n"); }
        if (pair_pending) {
            char ans[8] = ""; FILE *f = fopen("/run/bt-pair.ans", "r");
            if (f) { if (!fgets(ans, sizeof ans, f)) ans[0] = 0; fclose(f); pair_answer(ans[0] == '1'); }
            else if (now > pair_deadline) pair_answer(0);
        }
        if (access("/run/bt-cmd", F_OK) == 0) {
            if (strstr(status_extra, "pairing")) disc_until = 0;
            do_command();
            if (strstr(status_extra, "pairing")) disc_until = now + 120;
            update_status();
        }
        if (disc_until && now > disc_until) { disc_until = 0; status_extra[0] = 0; update_status(); }
        if (now - last_tick < 20) continue;
        last_tick = now;

        if (pan_up && !iface_exists("bnep0")) {          /* phone went away or turned tethering off */
            pan_up = 0;
            if (system("kill $(cat /run/udhcpc.bnep0.pid 2>/dev/null) 2>/dev/null") == -1) {}
            if (now - pan_up_at < 120) quick_drops++; else quick_drops = 0;
            if (quick_drops >= 3) {   /* the phone keeps refusing: usually "Bluetooth tethering" is off on it */
                ev("Bluetooth: síminn slítur netdeilingu strax. Er kveikt á Bluetooth-tjóðrun í símanum? Reyni aftur eftir 10 mín.");
                snprintf(status_extra, sizeof status_extra, "Kveiktu á Bluetooth-tjóðrun í símanum");
                next_pan_try = now + 600; disc_until = now + 600; quick_drops = 0; update_status();
            } else { ev("Bluetooth: netdeiling rofnaði"); next_pan_try = now + 60; }
        }
        /* auto policy, driven by the Wi-Fi uplink itself */
        if (access("/run/flight", F_OK) == 0) { wifi_bad_since = wifi_ok_since = 0; }
        else if (has_ipv4("wlan0")) {
            wifi_bad_since = 0; if (!wifi_ok_since) wifi_ok_since = now;
            if (pan_up && !pan_forced && now - wifi_ok_since >= 180) pan_down("Wi-Fi komið aftur");
        } else {
            wifi_ok_since = 0; if (!wifi_bad_since) wifi_bad_since = now;
            struct sysinfo si; sysinfo(&si);   /* not during boot, while Wi-Fi is still coming up */
            /* 28 Nov: automatic fallback only when the owner asked for it (/etc/bt-auto-pan); by default the
             * router is a Wi-Fi router and Bluetooth tethering is used only when chosen ("Fá net úr síma") */
            if (!pan_up && access("/etc/bt-auto-pan", F_OK) == 0 && si.uptime > 150 && now - wifi_bad_since >= 60 && now >= next_pan_try && access(PANDEV, F_OK) == 0) {
                if (auth_fails < 3 && pan_connect("ekkert Wi-Fi") < 0) next_pan_try = now + 120;
            }
        }
        if (pan_forced && !pan_up && now >= next_pan_try && auth_fails < 3) {
            if (pan_connect("valið handvirkt") < 0) next_pan_try = now + 120;
        }
        update_status();
    }
}

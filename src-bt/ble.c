/*
 * ble.c (included by btvakt.c): a minimal GATT server over the LE ATT fixed channel, so the user's
 * phone can read the router's status and send a few commands with no Wi-Fi at all.
 *
 * Service 6f1a0000-8b3c-4b8e-9d2f-1e7a5c4b3a20 "Ferðabeinir"
 *   ...0001 Staða   read:  status text (UTF-8, Icelandic), long reads via Read Blob
 *   ...0002 Skipun  write: flight-off | flight-on | wifi-restart | pan-on | pan-off | captive | vpn-on | vpn-off
 * The last command and what was done with it is the first line of the status text, so the app can
 * show that the router really acted on it.
 * Both need an encrypted (paired) link once BLE_NEED_ENC is 1; the phone then pairs, with the
 * confirmation shown on the router's screen like Bluetooth tethering pairing.
 * One client at a time. All parsing is bounds-checked: any phone in range can talk to this.
 */
#define BLE_NEED_ENC 1
#define ATT_CID 4
#define ATT_MTU_MAX 185
#define BDADDR_LE_PUBLIC 1
#define L2CAP_OPTIONS 1
#define SOL_L2CAP 6

/* 128-bit UUIDs little-endian as on the air: 6f1a00xx-8b3c-4b8e-9d2f-1e7a5c4b3a20 */
static const uint8_t UUID_SVC[16]  = { 0x20,0x3a,0x4b,0x5c,0x7a,0x1e,0x2f,0x9d,0x8e,0x4b,0x3c,0x8b,0x00,0x00,0x1a,0x6f };
static const uint8_t UUID_STAT[16] = { 0x20,0x3a,0x4b,0x5c,0x7a,0x1e,0x2f,0x9d,0x8e,0x4b,0x3c,0x8b,0x01,0x00,0x1a,0x6f };
static const uint8_t UUID_CMD[16]  = { 0x20,0x3a,0x4b,0x5c,0x7a,0x1e,0x2f,0x9d,0x8e,0x4b,0x3c,0x8b,0x02,0x00,0x1a,0x6f };

enum { P_READ = 1, P_WRITE = 2, P_ENC = 4 };
struct attr { uint16_t h; uint8_t tlen; uint8_t type[16]; uint8_t vlen; uint8_t val[24]; int perm; int dyn; };
/* dyn: 1 = status text, 2 = command */
static struct attr at[] = {
    { 1, 2, {0x00,0x28}, 2, {0x00,0x18}, P_READ, 0 },                         /* GAP service */
    { 2, 2, {0x03,0x28}, 5, {0x02, 3,0, 0x00,0x2a}, P_READ, 0 },              /*  device name char */
    { 3, 2, {0x00,0x2a}, 11, "Ferdabeinir", P_READ, 0 },
    { 4, 2, {0x00,0x28}, 2, {0x01,0x18}, P_READ, 0 },                         /* GATT service */
    { 5, 2, {0x03,0x28}, 5, {0x20, 6,0, 0x05,0x2a}, P_READ, 0 },              /*  service changed (indicate) */
    { 6, 2, {0x05,0x2a}, 4, {0x01,0x00,0xff,0xff}, 0, 0 },
    { 7, 2, {0x02,0x29}, 2, {0x00,0x00}, P_READ | P_WRITE, 0 },               /*  CCCD */
    { 8, 2, {0x00,0x28}, 16, {0}, P_READ, 0 },                                /* our service (value filled at start) */
    { 9, 2, {0x03,0x28}, 19, {0x02, 10,0}, P_READ, 0 },                       /*  status char */
    { 10, 16, {0}, 0, {0}, P_READ | P_ENC, 1 },
    { 11, 2, {0x03,0x28}, 19, {0x0c, 12,0}, P_READ, 0 },                      /*  command char (write, write w/o rsp) */
    { 12, 16, {0}, 0, {0}, P_WRITE | P_ENC, 2 },
};
#define NAT ((int)(sizeof at / sizeof at[0]))
static const uint16_t svc_end[] = { 0, 3, 3, 3, 7, 7, 7, 7, 12, 12, 12, 12, 12 };   /* group end per service start */

static int ble_listen = -1, ble_cli = -1, ble_mtu = 23;
static char ble_status[600]; static int ble_status_len;

static void ble_init_table(void)
{
    memcpy(at[7].val, UUID_SVC, 16);
    memcpy(at[8].val + 3, UUID_STAT, 16);
    memcpy(at[9].type, UUID_STAT, 16);
    memcpy(at[10].val + 3, UUID_CMD, 16);
    memcpy(at[11].type, UUID_CMD, 16);
}

static void ble_build_status(void)
{
    char line[256], *o = ble_status; int left = sizeof ble_status - 1, n;
    FILE *f;
    char cap[8] = "?", st[24] = "", ns[24] = "";
    /* mainline: battd's mirror (the fuel gauge driver can hang and freeze its readers, 8 Dec); 3.18: sysfs */
    const char *psb = access("/sys/class/power_supply/qcom-battery", F_OK) == 0 ? "/run/batt" : "/sys/class/power_supply/battery";
    char pp[96];
    snprintf(pp, sizeof pp, "%s/capacity", psb);
    if ((f = fopen(pp, "r"))) { if (!fgets(cap, sizeof cap, f)) cap[0] = 0; fclose(f); cap[strcspn(cap, "\n")] = 0; }
    snprintf(pp, sizeof pp, "%s/status", psb);
    if ((f = fopen(pp, "r"))) { if (!fgets(st, sizeof st, f)) st[0] = 0; fclose(f); st[strcspn(st, "\n")] = 0; }
    if ((f = fopen("/run/netstate.txt", "r"))) { if (!fgets(ns, sizeof ns, f)) ns[0] = 0; fclose(f); ns[strcspn(ns, "|\n")] = 0; }
    {   char last[160] = ""; FILE *lf = fopen("/run/ble-last.txt", "r");
        if (lf) { if (!fgets(last, sizeof last, lf)) last[0] = 0; fclose(lf); last[strcspn(last, "\n")] = 0; }
        char *bar = strchr(last, '|');
        if (bar) { *bar = 0; n = snprintf(o, left, "Síðasta skipun kl. %s UTC: %s\n", last, bar + 1); o += n; left -= n; }
    }
    n = snprintf(o, left, "Rafhlaða %s%%%s%s\n", cap, !strcmp(st, "Charging") ? " (hleðst)" : "",
                 access("/run/flight", F_OK) == 0 ? "\nFLUGVÉLARHAMUR" : !strcmp(ns, "portal") ? "\nINNSKRÁNING VANTAR" : "");
    o += n; left -= n;
    if ((f = fopen("/run/tiles.txt", "r"))) {
        while (left > 2 && fgets(line, sizeof line, f)) {
            char *a = strchr(line, '|'), *b;
            if (!a) continue;
            b = strchr(a + 1, '|'); if (!b) continue;
            *b = 0; line[strcspn(b + 1, "\n") + (b + 1 - line)] = 0;
            n = snprintf(o, left, "%s: %s\n", a + 1, b + 1);
            if (n >= left) break;
            o += n; left -= n;
        }
        fclose(f);
    }
    ble_status_len = o - ble_status;
}

/* "tz=Europe/Oslo 3600" from the app: the phone's time zone and offset in seconds (strictly checked) */
static void ble_tz(const uint8_t *v, int len)
{
    char z[48]; long off; int i, n = 0;
    for (i = 3; i < len && v[i] != ' ' && n < 47; i++) {
        char ch = v[i];
        if (!((ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9') || ch == '/' || ch == '_' || ch == '-' || ch == '+')) return;
        z[n++] = ch;
    }
    z[n] = 0;
    if (!n || i >= len) return;
    {   char num[16]; int k = 0; for (i++; i < len && k < 15; i++) num[k++] = v[i]; num[k] = 0; off = strtol(num, NULL, 10); }
    if (off < -50400 || off > 50400) return;
    {   char line[80]; snprintf(line, sizeof line, "%s %ld\n", z, off);
        write_file("/etc/localtz.txt", line); write_file("/run/localtz.txt", line); }
}

static void ble_cmd(const uint8_t *v, int len)
{
    char c[32]; int i, n = 0;
    if (len > 3 && !memcmp(v, "tz=", 3)) { ble_tz(v, len); return; }   /* silent: no "last command" line */
    for (i = 0; i < len && n < 31; i++) {
        uint8_t ch = v[i];
        if (ch >= 'A' && ch <= 'Z') ch += 32;
        if ((ch >= 'a' && ch <= 'z') || ch == '-') c[n++] = ch;
    }
    c[n] = 0;
    printf("ble: command '%s' (%d bytes:", c, len);
    for (i = 0; i < len && i < 24; i++) printf(" %02x", v[i]);
    printf(")\n"); fflush(stdout);
    const char *what = 0;
    if (!strcmp(c, "flight-off")) { if (system("(/bin/sh /etc/flight.sh off >/dev/null 2>&1 &)") == -1) {} what = "slekk á flugvélarham"; }
    else if (!strcmp(c, "flight-on")) { if (system("(/bin/sh /etc/flight.sh on >/dev/null 2>&1 &)") == -1) {} what = "kveiki á flugvélarham"; }
    else if (!strcmp(c, "wifi-restart")) {
        ev("Bluetooth (BLE): Wi-Fi endurræst að beiðni síma");
        if (system("(/bin/sh /etc/flight.sh on quiet; sleep 3; /bin/sh /etc/flight.sh off quiet) >/dev/null 2>&1 &") == -1) {}
        what = "endurræsi Wi-Fi (um 1 mín.)";
    }
    else if (!strcmp(c, "pan-on") || !strcmp(c, "pan-off")) { write_file("/run/bt-cmd", !strcmp(c, "pan-on") ? "pan-on\n" : "pan-off\n");
        what = !strcmp(c, "pan-on") ? "tengist netdeilingu símans" : "hætti að nota netdeilingu símans"; }
    else if (!strcmp(c, "captive")) { if (system("(/bin/sh /etc/captive.sh on >/dev/null 2>&1 &)") == -1) {} what = "innskráningarhamur í 60 s"; }
    else if (!strcmp(c, "vpn-on")) { if (system("(/bin/sh /etc/vpn.sh on >/dev/null 2>&1 &)") == -1) {} what = "kveiki á VPN"; }
    else if (!strcmp(c, "vpn-off")) { if (system("(/bin/sh /etc/vpn.sh off >/dev/null 2>&1 &)") == -1) {} what = "slekk á VPN"; }
    {   char line[160]; time_t t = time(NULL); struct tm *u = gmtime(&t);
        snprintf(line, sizeof line, "%02d:%02d:%02d|%s\n", u->tm_hour, u->tm_min, u->tm_sec, what ? what : "óþekkt skipun, ekkert gert");
        write_file("/run/ble-last.txt", line); }
}

static int ble_encrypted(void)
{
    struct bt_security s = { 0, 0 }; socklen_t l = sizeof s;
    if (getsockopt(ble_cli, SOL_BLUETOOTH, BT_SECURITY, &s, &l) < 0) return 0;
    return s.level >= 2;
}

static void att_send(const uint8_t *p, int n) { if (write(ble_cli, p, n) < 0) {} }
static void att_err(uint8_t op, uint16_t h, uint8_t code)
{
    uint8_t e[5] = { 0x01, op, h & 0xff, h >> 8, code };
    att_send(e, 5);
}
static struct attr *find_h(uint16_t h) { int i; for (i = 0; i < NAT; i++) if (at[i].h == h) return &at[i]; return 0; }
static int uuid_eq(const struct attr *a, const uint8_t *u, int ul) { return a->tlen == ul && !memcmp(a->type, u, ul); }

static int attr_value(struct attr *a, const uint8_t **v)
{
    if (a->dyn == 1) { *v = (const uint8_t *)ble_status; return ble_status_len; }
    *v = a->val; return a->vlen;
}

/* permission check for read/write; returns 0 or an ATT error code */
static int perm_err(struct attr *a, int want)
{
    if (!(a->perm & want)) return want == P_READ ? 0x02 : 0x03;
    if (BLE_NEED_ENC && (a->perm & P_ENC) && !ble_encrypted()) return 0x05;   /* insufficient authentication -> phone pairs */
    return 0;
}

static void att_handle(const uint8_t *p, int n)
{
    uint8_t r[ATT_MTU_MAX]; int i, o, e;
    uint16_t s, en, h, off;
    if (n < 1) return;
    switch (p[0]) {
    case 0x02:                                         /* exchange MTU */
        if (n < 3) return;
        ble_mtu = p[1] | p[2] << 8; if (ble_mtu > ATT_MTU_MAX) ble_mtu = ATT_MTU_MAX; if (ble_mtu < 23) ble_mtu = 23;
        r[0] = 0x03; r[1] = ATT_MTU_MAX & 0xff; r[2] = ATT_MTU_MAX >> 8; att_send(r, 3); return;
    case 0x10:                                         /* read by group type (primary services) */
        if (n != 7 && n != 21) { att_err(p[0], 0, 0x04); return; }
        s = p[1] | p[2] << 8; en = p[3] | p[4] << 8;
        if (n != 7 || p[5] != 0x00 || p[6] != 0x28) { att_err(p[0], s, 0x10); return; }   /* only primary services */
        o = 2; r[0] = 0x11; r[1] = 0;
        for (i = 0; i < NAT; i++) {
            struct attr *a = &at[i];
            if (a->h < s || a->h > en || a->tlen != 2 || a->type[0] != 0x00 || a->type[1] != 0x28) continue;
            if (!r[1]) r[1] = 4 + a->vlen; else if (r[1] != 4 + a->vlen) break;
            if (o + r[1] > ble_mtu) break;
            r[o] = a->h; r[o + 1] = 0; r[o + 2] = svc_end[a->h]; r[o + 3] = 0;
            memcpy(r + o + 4, a->val, a->vlen); o += r[1];
        }
        if (!r[1]) att_err(p[0], s, 0x0a); else att_send(r, o);
        return;
    case 0x06:                                         /* find by type value (service by UUID) */
        if (n < 7) return;
        s = p[1] | p[2] << 8; en = p[3] | p[4] << 8;
        o = 1; r[0] = 0x07;
        for (i = 0; i < NAT; i++) {
            struct attr *a = &at[i];
            if (a->h < s || a->h > en || a->tlen != 2 || a->type[0] != p[5] || a->type[1] != p[6]) continue;
            if (a->vlen != n - 7 || memcmp(a->val, p + 7, n - 7)) continue;
            if (o + 4 > ble_mtu) break;
            r[o] = a->h; r[o + 1] = 0; r[o + 2] = svc_end[a->h]; r[o + 3] = 0; o += 4;
        }
        if (o == 1) att_err(p[0], s, 0x0a); else att_send(r, o);
        return;
    case 0x08:                                         /* read by type (characteristic declarations, or by uuid) */
        if (n != 7 && n != 21) { att_err(p[0], 0, 0x04); return; }
        s = p[1] | p[2] << 8; en = p[3] | p[4] << 8;
        o = 2; r[0] = 0x09; r[1] = 0;
        for (i = 0; i < NAT; i++) {
            struct attr *a = &at[i]; const uint8_t *v; int vl;
            if (a->h < s || a->h > en || !uuid_eq(a, p + 5, n - 5)) continue;
            if ((e = perm_err(a, P_READ))) { if (!r[1]) { att_err(p[0], a->h, e); return; } break; }
            if (a->dyn == 1) ble_build_status();
            vl = attr_value(a, &v); if (vl > ble_mtu - 4) vl = ble_mtu - 4;
            if (!r[1]) r[1] = 2 + vl; else if (r[1] != 2 + vl) break;
            if (o + r[1] > ble_mtu) break;
            r[o] = a->h; r[o + 1] = 0; memcpy(r + o + 2, v, vl); o += r[1];
        }
        if (!r[1]) att_err(p[0], s, 0x0a); else att_send(r, o);
        return;
    case 0x04:                                         /* find information (descriptors) */
        if (n < 5) return;
        s = p[1] | p[2] << 8; en = p[3] | p[4] << 8;
        o = 2; r[0] = 0x05; r[1] = 0;
        for (i = 0; i < NAT; i++) {
            struct attr *a = &at[i]; int fmt = a->tlen == 2 ? 1 : 2;
            if (a->h < s || a->h > en) continue;
            if (!r[1]) r[1] = fmt; else if (r[1] != fmt) break;
            if (o + 2 + a->tlen > ble_mtu) break;
            r[o] = a->h; r[o + 1] = 0; memcpy(r + o + 2, a->type, a->tlen); o += 2 + a->tlen;
        }
        if (!r[1]) att_err(p[0], s, 0x0a); else att_send(r, o);
        return;
    case 0x0A: case 0x0C: {                            /* read, read blob */
        struct attr *a; const uint8_t *v; int vl;
        if (n < 3 || (p[0] == 0x0C && n < 5)) return;
        h = p[1] | p[2] << 8; off = p[0] == 0x0C ? (p[3] | p[4] << 8) : 0;
        if (!(a = find_h(h))) { att_err(p[0], h, 0x01); return; }
        if ((e = perm_err(a, P_READ))) { att_err(p[0], h, e); return; }
        if (a->dyn == 1 && off == 0) ble_build_status();
        vl = attr_value(a, &v);
        if (off > vl) { att_err(p[0], h, 0x07); return; }
        vl -= off; if (vl > ble_mtu - 1) vl = ble_mtu - 1;
        r[0] = p[0] + 1; memcpy(r + 1, v + off, vl); att_send(r, 1 + vl);
        return; }
    case 0x12: case 0x52: {                            /* write request / write command */
        struct attr *a;
        if (n < 3) return;
        h = p[1] | p[2] << 8;
        if (!(a = find_h(h))) { if (p[0] == 0x12) att_err(p[0], h, 0x01); return; }
        if ((e = perm_err(a, P_WRITE))) { if (p[0] == 0x12) att_err(p[0], h, e); return; }
        if (a->dyn == 2) ble_cmd(p + 3, n - 3);
        else if (a->h == 7 && n >= 5) { a->val[0] = p[3]; a->val[1] = p[4]; }
        if (p[0] == 0x12) { r[0] = 0x13; att_send(r, 1); }
        return; }
    case 0x1E:                                         /* handle value confirmation */
        return;
    default:
        if (!(p[0] & 0x40)) att_err(p[0], 0, 0x06);    /* request not supported (commands are ignored) */
    }
}

static void ble_start(void)
{
    struct sockaddr_l2 sa; uint8_t on = 1;
    ble_init_table();
    if (ble_listen >= 0) close(ble_listen);
    ble_listen = socket(AF_BT, SOCK_SEQPACKET, BTPROTO_L2CAP);
    memset(&sa, 0, sizeof sa);
    sa.f = AF_BT; sa.cid = ATT_CID; sa.type = BDADDR_LE_PUBLIC;
    if (ble_listen < 0 || bind(ble_listen, (void *)&sa, sizeof sa) < 0 || listen(ble_listen, 1) < 0) {
        printf("ble: listen failed: %s\n", strerror(errno)); fflush(stdout);
        if (ble_listen >= 0) close(ble_listen);
        ble_listen = -1; return;
    }
    printf("ble: advertising %d, listening on ATT\n", mgmt(0x0029, &on, 1)); fflush(stdout);
}

static void ble_accept(void)
{
    struct sockaddr_l2 sa; socklen_t l = sizeof sa; int c = accept(ble_listen, (void *)&sa, &l);
    char as[20];
    if (c < 0) return;
    if (ble_cli >= 0) close(ble_cli);
    ble_cli = c; ble_mtu = 23;
    fmt_addr(as, sa.bdaddr);
    printf("ble: client %s type %d\n", as, sa.type); fflush(stdout);
}

static void ble_read(void)
{
    uint8_t b[ATT_MTU_MAX + 8]; int n = read(ble_cli, b, sizeof b);
    if (n <= 0) { close(ble_cli); ble_cli = -1; printf("ble: client gone\n"); fflush(stdout); return; }
    att_handle(b, n);
}

/* ferdanet.h: devices page, Ferdanet page, device card, data allowance, keyboard results */
/* split out of fbtext.c (28 Nov); included at the same place, so it compiles exactly as before */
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
/* 3 Dec: "Leita að myndavélum" runs `netvakt.sh scan` in the background and shows "Leita…" until /run/netvakt.txt
   (netvakt's result, written once at the end by mv) is newer than the tap. 10 min at most (a /22 takes a while). */
static time_t dev_scan_t0;
static int dev_scanning(void) {
    struct stat sb;
    if (!dev_scan_t0) return 0;
    if (stat("/run/netvakt.txt", &sb) == 0 && sb.st_mtime >= dev_scan_t0) { dev_scan_t0 = 0; return 0; }
    if (time(NULL) - dev_scan_t0 > 600) { dev_scan_t0 = 0; return 0; }
    return 1;
}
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
    int sc = dev_scanning();
    button(12, 1040, 696, 96, sc ? "Leita…" : "Leita að myndavélum", 2, sc);
    button(12, 1150, 340, 100, armed ? armtxt(devall_armed, "#Öll?") : "Samþykkja öll", 2, armed);
    button(364, 1150, 344, 100, "Til baka", 2, 0);
}
static void devices_tap(int x, int y) {
    if (y >= 1040 && y < 1140) {
        if (!dev_scanning()) { dev_scan_t0 = time(NULL); if (system("(/bin/sh /etc/netvakt.sh scan >/dev/null 2>&1 &)") == -1) {} }
    } else if (y >= 1150) {
        if (x < 358) { if (devall_armed && now_ms() < devall_armed) { for (int i = 0; i < ndev; i++) if (!dev_ok[i]) dev_set(i, 1); dev_apply(); devall_armed = 0; }
                            else devall_armed = now_ms() + 5000; }
        else mode = M_HOME;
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
static long long fn_iso_armed, fn_sec_armed, fn_rst_armed;
static int fn_down(void) { return !ap_on_air() && !flight_on() && !restart_on(); }   /* 2 Dec: really not on air, and not by choice */
static void draw_ferdanet(void) {
    char l[160], ssid[64], pw[80], v[16]; fn_load();
    /* 2 Dec: "virkt" only when really on air (ap_on_air), not just because ap0 exists */
    int fl = flight_on(), rs = restart_on(), up = ap_on_air() && !fl && !rs, down = fn_down();
    uint32_t sc0 = up ? ST_OK : (fl || rs) ? ACC_AMBER : ST_ERR;
    text_bold = 1; text_fit(24, 20, "Ferdanet", 3, 400, T_PRIMARY, BLACK); text_bold = 0;
    rect(560, 40, 14, 14, sc0); text_fit(584, 28, up ? "Virkt" : rs ? "Endurræsir" : fl ? "Slökkt" : "Óvirkt", 2, 130, sc0, BLACK);
    int ch = env_get("AP_CH", v, sizeof v) ? atoi(v) : 0;
    if (up) snprintf(l, sizeof l, "%s · rás %d · %s · %d %s", ch > 14 ? "5 GHz" : "2,4 GHz", ch, ch > 14 ? "80 MHz" : "20 MHz", fn_n, fn_n == 1 ? "tæki" : "tæki");
    else if (fl) snprintf(l, sizeof l, "Slökkt í flugvélarham");
    else if (rs) snprintf(l, sizeof l, "Endurræsi Wi-Fi… Ferdanet kemur eftir smástund");
    else if (ap_dfs_blocked()) snprintf(l, sizeof l, "Ytra netið er á radarrás: Ferdanet getur ekki farið í loftið");
    else { char pl[96]; ap_plan_text(pl, sizeof pl); snprintf(l, sizeof l, "Ekki í loftinu · %s", pl); }   /* only what wifiwatch.sh really planned */
    text_fit(24, 82, l, 2, 672, up || fl || rs ? T_SECOND : ST_ERR, BLACK);
    /* how to join */
    conf_val("ssid", ssid, sizeof ssid); conf_val("wpa_passphrase", pw, sizeof pw);
    rect(12, 126, 696, 112, CARD_BG); frame(12, 126, 696, 112, CARD_EDGE);
    snprintf(l, sizeof l, "Nafn:  %s", ssid); text_fit(28, 136, l, 2, 660, T_PRIMARY, CARD_BG);
    if (fn_showpw) snprintf(l, sizeof l, "Lykilorð:  %s", pw); else snprintf(l, sizeof l, "Lykilorð:  ********");
    text_fit(28, 186, l, 2, 520, T_PRIMARY, CARD_BG);
    button(560, 178, 136, 52, fn_showpw ? "Fela" : "Sýna", 2, 0);
    if (down) {   /* 2 Dec: no QR for a network that is not on air; the way out instead */
        if (ap_dfs_blocked()) button(12, 250, 696, 86, "Velja annað net (Ytra net)", 2, 1);
        else {
            int armed = fn_rst_armed && now_ms() < fn_rst_armed;
            button(12, 250, 456, 86, armed ? "Aftur? (Wi-Fi fer af í hálfa mín.)" : "Endurræsa Wi-Fi", 2, 1);
            button(484, 250, 224, 86, "Velja net", 2, 0);
        }
    } else {
    button(12, 250, 224, 86, "QR-kóði", 2, 0);
    {   /* client isolation (29 Nov): applying it restarts Wi-Fi, so a second tap confirms */
        int iso = access("/etc/fn-isolate", F_OK) == 0, armed = fn_iso_armed && now_ms() < fn_iso_armed;
        button(248, 250, 224, 86, armed ? "Aftur? (endurr.)" : iso ? "Einangruð" : "Sjá hvert annað", 2, armed || iso);
    }
    {   /* 30 Nov: security, WPA2/WPA3 mixed (default) or WPA2 only for an old device that will not connect */
        int w2 = access("/etc/fn-wpa2only", F_OK) == 0, armed = fn_sec_armed && now_ms() < fn_sec_armed;
        button(484, 250, 224, 86, armed ? "Aftur? (endurr.)" : w2 ? "Aðeins WPA2" : "WPA2 + WPA3", 2, armed);
    }
    }   /* else (on air, in flight mode or restarting) */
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
    c = fopen("/etc/fn-cap", "w"); if (c) { fprintf(c, "%d %lld\n", mb, start); fclose(c); persist("/etc/fn-cap"); }
    unlink("/run/fn-cap-warned");
    /* v2 (8 Dec): a new bag (new trip) also resets the backup network's 20 GB trip cap (fb/backupcap.sh) */
    if (!keep_start && system("(/bin/sh /etc/fb/backupcap.sh reset >/dev/null 2>&1 &)") == -1) {}
}
static void cap_tap(int x, int y) {
    (void)x; char c1[16]; int cap = env_get("CAP_MB", c1, sizeof c1) ? atoi(c1) : 0;
    if (y >= 1150) mode = M_FERDANET;
    else if (y >= 180 && y < 780) { int i = (y - 180) / 120; if (i >= 0 && i < 5) cap_set(cap_mb[i], cap > 0 && cap_mb[i] > 0); }
    else if (y >= 800 && y < 904) cap_set(cap, 0);
    redraw_flag = 1;
}
static void ferdanet_tap(int x, int y) {
    if (y >= 1150) { if (x < 240) { kb_purpose = 2; psk_n = 0; kb_shift = 0; kb_sym = 0; mode = M_KEYBOARD; } else if (x < 478) mode = M_ALLOWANCE; else mode = M_HOME; }
    else if (y >= 170 && y < 240 && x >= 550) fn_showpw = !fn_showpw;
    else if (y >= 250 && y < 336 && fn_down()) {   /* 2 Dec: Ferdanet is not on air: restart Wi-Fi (second tap) or pick another network */
        if (ap_dfs_blocked() || x >= 478) { if (system("(/bin/sh /etc/wifi-net.sh scan >/dev/null 2>&1 &)") == -1) {} mode = M_WIFI; }
        else if (fn_rst_armed && now_ms() < fn_rst_armed) { fn_rst_armed = 0; wifi_restart_now(); }
        else fn_rst_armed = now_ms() + 5000; }
    else if (y >= 250 && y < 336 && x >= 478) {
        if (fn_sec_armed && now_ms() < fn_sec_armed) { fn_sec_armed = 0;
            int w2 = access("/etc/fn-wpa2only", F_OK) == 0;
            if (w2) unlink("/etc/fn-wpa2only"); else { FILE *f = fopen("/etc/fn-wpa2only", "w"); if (f) fclose(f); }
            persist("/etc/fn-wpa2only");
            if (system(w2 ? "(/bin/sh /etc/ap-restart.sh --fast 'Ferdanet: WPA2 og WPA3 (nýrri tæki nota WPA3)' &)"
                          : "(/bin/sh /etc/ap-restart.sh --fast 'Ferdanet: aðeins WPA2 (fyrir eldri tæki)' &)") == -1) {}
        } else fn_sec_armed = now_ms() + 5000; }
    else if (y >= 250 && y < 336 && x >= 242) {
        if (fn_iso_armed && now_ms() < fn_iso_armed) { fn_iso_armed = 0;
            int iso = access("/etc/fn-isolate", F_OK) == 0;
            if (iso) unlink("/etc/fn-isolate"); else { FILE *f = fopen("/etc/fn-isolate", "w"); if (f) fclose(f); }
            persist("/etc/fn-isolate");
            if (system(iso ? "(/bin/sh /etc/ap-restart.sh --fast 'Ferdanet: tæki sjá nú hvert annað (t.d. Chromecast)' &)"
                           : "(/bin/sh /etc/ap-restart.sh --fast 'Ferdanet: tæki einangruð frá hvert öðru' &)") == -1) {}
        } else fn_iso_armed = now_ms() + 5000; }
    else if (y >= 250 && y < 336) { if (qr_visible()) { mode = M_QR; qr_until = now_ms() + 60000; qr_back = 2; } }
    else if (y >= 396 && y < 396 + FN_MAX * 96) { int i = (y - 396) / 96; if (i < fn_n) { fn_sel = i; mode = M_FN_DEVICE; } }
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
                   if (t[0]) fprintf(out, "%s\t%s\n", fn_mac[fn_sel], t); fclose(out); rename("/etc/dev-names.tmp", "/etc/dev-names"); persist("/etc/dev-names"); }
        if (in) fclose(in);
        if (t[0]) snprintf(fn_name[fn_sel], sizeof fn_name[0], "%s", t);
        mode = M_FN_DEVICE;
    } else if (kb_purpose == 2) { fn_pw_save(t); mode = M_FERDANET; }
    memset(t, 0, sizeof t); memset(psk_cp, 0, sizeof psk_cp); psk_n = 0; kb_purpose = 0;
}
static long long fn_pause_armed;
static int fn_state(int i, const char *what) {   /* is this device paused / limited (/etc/fn-ctl)? */
    FILE *fp = fopen("/etc/fn-ctl", "r"); char b[200], key[40]; int hit = 0; snprintf(key, sizeof key, "\t%s\t", what);
    while (fp && fgets(b, sizeof b, fp)) if (!strncasecmp(b, fn_mac[i], strlen(fn_mac[i])) && strstr(b, key)) hit = 1;
    if (fp) fclose(fp); return hit;
}
static void draw_fn_device(void) {
    char l[160], mb[24]; if (fn_sel < 0 || fn_sel >= fn_n) { mode = M_FERDANET; draw_ferdanet(); return; }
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
    (void)x; if (fn_sel < 0 || fn_sel >= fn_n) { mode = M_FERDANET; redraw_flag = 1; return; }
    char cmd[160]; int paused = fn_state(fn_sel, "pause"), limited = fn_state(fn_sel, "limit");
    if (y >= 1150) mode = M_FERDANET;
    else if (y >= 460 && y < 570) {
        if (paused) { snprintf(cmd, sizeof cmd, "/bin/sh /etc/fn-ctl.sh resume '%s' >/dev/null 2>&1", fn_mac[fn_sel]); if (system(cmd) == -1) {} }
        else if (fn_pause_armed && now_ms() < fn_pause_armed) { snprintf(cmd, sizeof cmd, "/bin/sh /etc/fn-ctl.sh pause '%s' >/dev/null 2>&1", fn_mac[fn_sel]); if (system(cmd) == -1) {} fn_pause_armed = 0; }
        else fn_pause_armed = now_ms() + 5000;
    } else if (y >= 590 && y < 700) { snprintf(cmd, sizeof cmd, "/bin/sh /etc/fn-ctl.sh %s '%s' >/dev/null 2>&1", limited ? "unlimit" : "limit", fn_mac[fn_sel]); if (system(cmd) == -1) {} }
    else if (y >= 720 && y < 830) { kb_purpose = 1; psk_n = 0; kb_shift = 1; kb_sym = 0; mode = M_KEYBOARD; }
    redraw_flag = 1;
}

/* dashboard.h: main screen parts: design tokens, interpretations, priority strip, uplink strip, core tiles, bottom bar, trend page */
/* split out of fbtext.c (28 Nov); included at the same place, so it compiles exactly as before */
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
enum { S_NONE, S_CAM, S_FLIGHT, S_PORTAL, S_VPN, S_NOLINK, S_NOINET, S_PAUSED, S_UPDATE, S_CAP, S_AUTO };
static int strip_kind(char *upd, int updmax) {
    char ns[16]; read_str("/run/netstate.txt", ns, sizeof ns);
    if (banner_visible()) return S_CAM;
    if (flight_on()) return S_FLIGHT;
    if (!strncmp(ns, "portal|", 7)) return S_PORTAL;
    if (vpn_error()) return S_VPN;
    if (!strncmp(ns, "nolink|", 7)) return S_NOLINK;
    if (!strncmp(ns, "noinet|", 7)) return S_NOINET;
    if (!strncmp(ns, "paused|", 7)) return S_PAUSED;
    { char an[200]; read_str("/run/auto-note", an, sizeof an); long t = atol(an);   /* what I just did by myself, 2 min */
      if (t && time(NULL) - t < 120) return S_AUTO; }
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
    case S_VPN: snprintf(msg, sizeof msg, access("/run/vpn-guard", F_OK) == 0 ? "VPN tengist ekki · strangur rofi lokar á netið" : "VPN tengist ekki · athugaðu ytra net eða slökktu á VPN"); edge = ST_ERR; fg = ST_ERR; break;
    case S_NOLINK: snprintf(msg, sizeof msg, "Ekki tengt ytra neti · veldu Wi-Fi eða Bluetooth"); edge = ST_ERR; fg = ST_ERR; break;
    case S_NOINET: { char cl[8] = "0"; env_get("CLIENTS", cl, sizeof cl);
        /* 29 Nov field test: the phone giving the hotspot had also joined Ferdanet, so Android sent its hotspot
           traffic back through Ferdanet: a loop with no internet. On a phone hotspot with a device on Ferdanet, say so. */
        if (atoi(cl) > 0 && access("/run/uplink-hotspot", F_OK) == 0)
            snprintf(msg, sizeof msg, "Netið svarar ekki · er síminn sem deilir netinu tengdur Ferdanet? Aftengdu hann");
        else snprintf(msg, sizeof msg, "Netið svarar ekki · snertu og veldu annað net");
        edge = ST_ERR; fg = ST_ERR; break; }
    case S_PAUSED: snprintf(msg, sizeof msg, "Aftengt ytra neti · snertu og veldu net"); edge = ACC_AMBER; fg = ACC_AMBER; break;
    case S_UPDATE: { char *bar = strchr(upd, '|'); snprintf(msg, sizeof msg, "%s · snertu", bar ? bar + 1 : "Uppfærsla í boði"); edge = ACC_AMBER; fg = ACC_AMBER; break; }
    case S_CAP: { char c[16], u[16], m[16]; env_get("CAP_PCT", c, sizeof c); env_get("CAP_USED", u, sizeof u); env_get("CAP_MB", m, sizeof m);
        int left = atoi(m) - atoi(u); if (left < 0) left = 0;
        snprintf(msg, sizeof msg, "Gagnapoki %s %% notaður · %d MB eftir", c, left); edge = atoi(c) >= 95 ? ST_ERR : ACC_AMBER; fg = edge; break; }
    case S_AUTO: { char an[200]; read_str("/run/auto-note", an, sizeof an); char *b = strchr(an, '|');
        snprintf(msg, sizeof msg, "%s", b ? b + 1 : "Ég gerði breytingu sjálfur"); edge = T_SECOND; fg = T_SECOND; break; }
    default: snprintf(msg, sizeof msg, "Engar viðvaranir");
    }
    rect(12, STRIP_Y, 696, STRIP_H, bg); frame(12, STRIP_Y, 696, STRIP_H, edge);
    int tx = 28;
    if (k == S_NONE && access("/run/on-backup", F_OK) == 0) {   /* on the backup network: say so (and the saver) */
        snprintf(msg, sizeof msg, "Á varaneti%s", access("/etc/backup-nosave", F_OK) == 0 ? "" : " · gögn spöruð (5 Mbit/s)"); edge = ACC_AMBER; fg = ACC_AMBER; }
    else     if (k == S_NONE) { rect(28, STRIP_Y + 23, 12, 12, ST_OK); tx = 50; fg = T_SECOND; }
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

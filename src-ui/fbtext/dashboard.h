/* dashboard.h: main screen parts: design tokens, interpretations, priority strip, uplink strip, core tiles, bottom bar, trend page */
/* split out of fbtext.c (28 Nov); included at the same place, so it compiles exactly as before */
/* ---- v3.2 design tokens and plain-language interpretations (ux/v3.2-serfraedingur.txt 1.1, 2) ---- */
enum { H_OK, H_WARN, H_CRIT, H_UNK };   /* H_UNK (8 Dec): no reading (fuel gauge hung) = grey, never a colour */
/* Home layout (8 Dec, Neon's audit; the owner kept it and dropped the old one): big fixed hero card, strip under it,
 * 2x2 tiles, three vital cards, dock. Nothing moves when the state changes. */
#define UPL_Y 146
#define UPL_H 252
#define STRIP_Y 410
#define STRIP_H 58
#define T4_Y 480
#define T4_H 214
#define VIT_Y 960
static const int T4Y[2] = { T4_Y, T4_Y + T4_H + 16 };
static uint32_t h_col(int h) { return h == H_UNK ? T_SECOND : h == H_CRIT ? ST_ERR : h == H_WARN ? ACC_AMBER : ST_OK; }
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
/* hardware vitals: 3 cards (load, battery temp, CPU temp) and the memory/storage bars */
static void draw_vitals(int y0) {
    char tb[8], tc[8], a[8], val[24]; const char *m;
    rect(0, y0, 720, 130, BLACK);
    int cw = 224, ch = 130;
    if (env_get("LOAD", a, sizeof a)) { int p = atoi(a); int hl = eval_load(p, &m); snprintf(val, sizeof val, "%d %%", p); vital_card(12, y0, cw, ch, "Örgjörvaálag", val, m, hl); }
    if (env_get("TEMP_BATT", tb, sizeof tb) && tb[0]) { int t = atoi(tb); int hl = eval_batt_temp(t, &m); snprintf(val, sizeof val, "%d °C", t); vital_card(248, y0, cw, ch, "Rafhlöðuhiti", val, m, hl); }
    else vital_card(248, y0, cw, ch, "Rafhlöðuhiti", "?", "Óþekkt", H_UNK);   /* battd: gauge hung */
    if (env_get("TEMP_CPU", tc, sizeof tc)) { int t = atoi(tc); int hl = eval_cpu_temp(t, &m); snprintf(val, sizeof val, "%d °C", t); vital_card(484, y0, cw, ch, "Örgjörvahiti", val, m, hl); }
}
/* priority strip under the clock: the single most important thing now, with its next step (v3.2 3.1) */
enum { S_NONE, S_CAM, S_FLIGHT, S_PORTAL, S_VPN, S_NOLINK, S_NOINET, S_PAUSED, S_UPDATE, S_CAP, S_AUTO, S_UPLIM, S_RESTART, S_APDOWN, S_BACKUP, S_DNS, S_GAUGE };
/* 3 Dec (review): only things that need the owner may occupy the strip. /run/auto-note ("time|text", written by
   autonote.sh) also carries self-healed events ("Wi-Fi-vakt: tenging komin aftur", "Ferdanet uppi", "Wi-Fi endurræst"):
   those stay in the event log only. A note shows when its text starts with "!" (a script that wants the owner to see it:
   "!" is not displayed) or, without "!", when it holds a known action-needed keyword and no recovery word. */
static int auto_action_note(char *out, int max) {
    char an[200]; read_str("/run/auto-note", an, sizeof an); long t = atol(an);
    if (!t || time(NULL) - t >= 120) return 0;
    char *b = strchr(an, '|'); const char *tx = b ? b + 1 : "";
    int force = tx[0] == '!'; if (force) tx++;
    if (!force) {
        static const char *no[] = { "komin aftur", "uppi", "endurræst", "endurhlaðinn", "Slökkti", "aðlöguð", "Skipti yfir", "Reyni aftur", 0 };
        static const char *yes[] = { "Árásarvakt", "Hringrás", "VPN", "fullt", "full:", "endurræsi símann", "í ólagi", "Eftir breytinguna", 0 };
        for (int i = 0; no[i]; i++) if (strstr(tx, no[i])) return 0;
        int hit = 0; for (int i = 0; yes[i]; i++) if (strstr(tx, yes[i])) hit = 1;
        if (!hit) return 0;
    }
    if (out) snprintf(out, max, "%s", tx[0] ? tx : "Ég gerði breytingu sjálfur");
    return 1;
}
/* DoT forwarder fell back to plain DNS (dnsvakt.sh: /run/dns-mode = plain) although the owner did not ask for it
   (/etc/dns-plain absent), internet works, no login page, and it has lasted 2 min (dns-mode is only rewritten on a change) */
static int dns_plain_alarm(void) {
    char m[16] = "", ns[16] = ""; struct stat sb;
    if (access("/etc/dns-plain", F_OK) == 0 || access("/run/captive", F_OK) == 0) return 0;
    read_str("/run/dns-mode", m, sizeof m); read_str("/run/netstate.txt", ns, sizeof ns);
    if (strncmp(m, "plain", 5) != 0 || strncmp(ns, "ok|", 3) != 0) return 0;
    return stat("/run/dns-mode", &sb) == 0 && time(NULL) - sb.st_mtime >= 120;
}
/* Order (top = most important), 3 Dec:
   1 camera warning, 2 Wi-Fi restart (only after 8 s), 3 airplane mode, 4 Ferdanet off air, 5 login page, 6 VPN error,
   7 no uplink, 8 no internet, 9 uplink paused, 10 upload limited, 11 DNS not encrypted, 12 on backup network / data saver,
   13 auto-note needing action, 14 data allowance, 15 update available, 16 nothing ("Engar viðvaranir").
   Connectivity and security problems stay on top; the backup network (state the owner pays for: slower, saver on) now
   outranks the auto-note, the allowance and the update; the update is the last item before "no warnings". */
static int strip_kind(char *upd, int updmax) {
    char ns[16]; read_str("/run/netstate.txt", ns, sizeof ns);
    fs_refresh();
    if (FS.valid) {   /* v2 (8 Dec): connection kinds come from the one state, so the strip and the uplink card agree */
        const char *u = FS.up;
        snprintf(ns, sizeof ns, "%s|", !strcmp(u, "PORTAL") ? "portal" : !strcmp(u, "NO_LINK") ? "nolink" :
                 !strcmp(u, "NO_INTERNET") ? "noinet" : !strcmp(u, "PAUSED") ? "paused" :
                 (!strcmp(u, "NO_IP") && UV.tone == UI_WARN) ? "noinet" : "ok");
    }
    static long long rs_since;                /* when the router's own Wi-Fi restart began (monotonic ms) */
    if (!restart_on()) rs_since = 0; else if (!rs_since) rs_since = now_ms();
    if (banner_visible()) return S_CAM;
    /* v2: when the one state is fresh, the uplink card already says restart/flight/portal/no link/no internet/paused
       with its action: the strip does not repeat it and shows the next item instead */
    int hero = FS.valid && strcmp(FS.up, "OK") != 0;
    if (!hero && restart_on() && now_ms() - rs_since >= 8000) return S_RESTART;   /* 3 Dec: fast channel follows (3-5 s) must not flash */
    if (!hero && flight_on()) return S_FLIGHT;
    if (ap_alarm()) return S_APDOWN;        /* 2 Dec: Ferdanet is not on air and nobody asked for that */
    if (!hero && !strncmp(ns, "portal|", 7)) return S_PORTAL;
    if (vpn_error() || vpn_block()) return S_VPN;
    if (!hero && !strncmp(ns, "nolink|", 7)) return S_NOLINK;
    if (!hero && !strncmp(ns, "noinet|", 7)) return S_NOINET;
    if (!hero && !strncmp(ns, "paused|", 7)) return S_PAUSED;
    if (access("/run/upload-limited", F_OK) == 0) return S_UPLIM;   /* 1 Dec: upcheck.sh */
    if (access("/run/batt/hung", F_OK) == 0) return S_GAUGE;   /* 8 Dec: battd: fuel gauge driver hung */
    /* 9 Dec (owner): plain DNS is no front-page/lock-screen warning any more; Netöryggi > Nafnauppflettingar explains it */
    if (0 && dns_plain_alarm()) return S_DNS;
    if (access("/run/on-backup", F_OK) == 0) return S_BACKUP;
    if (auto_action_note(0, 0)) return S_AUTO;
    { char c[16]; if (env_get("CAP_PCT", c, sizeof c) && atoi(c) >= 80) { char m[16]; if (env_get("CAP_MB", m, sizeof m) && atoi(m) > 0) return S_CAP; } }
    read_str("/run/update-status.txt", upd, updmax);
    if (!strncmp(upd, "sec|", 4) || !strncmp(upd, "opt|", 4)) return S_UPDATE;
    return S_NONE;
}
static void draw_strip(void) {
    char upd[200] = "", msg[200]; int k = strip_kind(upd, sizeof upd);
    uint32_t edge = CARD_EDGE, fg = T_PRIMARY, bg = CARD_BG;
    switch (k) {
    case S_CAM: { int c = cams_found(); snprintf(msg, sizeof msg, "VIÐVÖRUN: %d %s á netinu · snertu hér", c, c == 1 ? "myndavél" : "myndavélar"); edge = ST_ERR; fg = ST_ERR; break; }
    case S_FLIGHT: snprintf(msg, sizeof msg, "Flugvélarhamur: þráðlaust net og Bluetooth slökkt"); edge = T_SECOND; fg = T_SECOND; break;   /* v2: grey = owner's choice */
    case S_RESTART: snprintf(msg, sizeof msg, "Endurræsi Wi-Fi… Ferdanet kemur eftir smástund"); edge = ACC_AMBER; fg = ACC_AMBER; break;
    case S_APDOWN: { char pl[96] = "";
        if (ap_dfs_blocked()) snprintf(msg, sizeof msg, "Ytra netið er á radarrás – Ferdanet getur ekki farið í loftið");
        else { ap_plan_text(pl, sizeof pl); if (!strncmp(pl, "Síminn", 7)) snprintf(msg, sizeof msg, "Ferdanet ekki í loftinu · %s", pl); else snprintf(msg, sizeof msg, "Ferdanet ekki í loftinu · snertu: hjálp"); }
        edge = ST_ERR; fg = ST_ERR; break; }
    case S_PORTAL: if (FS.valid) snprintf(msg, sizeof msg, "%s%s%s · snertu: %s", UV.glyph, UV.glyph[0] ? " " : "", UV.headline, UV.action_label);
        else snprintf(msg, sizeof msg, "Netið krefst innskráningar · snertu hér");
        edge = ACC_AMBER; bg = ACC_AMBER; fg = BLACK; break;
    case S_VPN: snprintf(msg, sizeof msg, vpn_block() ? "VPN niðri · strangur hamur lokar á netið (líka nafnaþjón)" : "VPN tengist ekki · athugaðu ytra net eða slökktu á VPN"); edge = ST_ERR; fg = ST_ERR; break;
    case S_NOLINK: if (FS.valid) snprintf(msg, sizeof msg, "%s%s%s · snertu: %s", UV.glyph, UV.glyph[0] ? " " : "", UV.headline, UV.action_label);
        else snprintf(msg, sizeof msg, "Ekki tengt ytra neti · snertu: leiðsögn");
        edge = ST_ERR; fg = ST_ERR; break;
    case S_NOINET: { char cl[8] = "0"; env_get("CLIENTS", cl, sizeof cl);
        /* 29 Nov field test: the phone giving the hotspot had also joined Ferdanet, so Android sent its hotspot
           traffic back through Ferdanet: a loop with no internet. On a phone hotspot with a device on Ferdanet, say so. */
        if (atoi(cl) > 0 && access("/run/uplink-hotspot", F_OK) == 0)
            snprintf(msg, sizeof msg, "Netið svarar ekki · er síminn sem deilir netinu tengdur Ferdanet? Aftengdu hann");
        else if (FS.valid && UV.action) snprintf(msg, sizeof msg, "%s%s%s · snertu: %s", UV.glyph, UV.glyph[0] ? " " : "", UV.headline, UV.action_label);
        else snprintf(msg, sizeof msg, "Netið svarar ekki · snertu og veldu annað net");
        edge = ST_ERR; fg = ST_ERR; break; }
    case S_UPLIM: { char k[16] = "?"; FILE *f = fopen("/run/upload-limited", "r"); if (f) { if (fscanf(f, "%15s", k) != 1) {} fclose(f); }
        snprintf(msg, sizeof msg, "Upphleðsla takmörkuð: %s kbit/s", k); edge = ACC_AMBER; fg = ACC_AMBER; break; }
    case S_PAUSED: snprintf(msg, sizeof msg, "Aftengt (þú aftengdir) · snertu: Tengjast aftur"); edge = T_SECOND; fg = T_SECOND; break;   /* v2: grey = owner's choice */
    case S_UPDATE: { char *bar = strchr(upd, '|'); snprintf(msg, sizeof msg, "%s · snertu", bar ? bar + 1 : "Uppfærsla í boði"); edge = ACC_AMBER; fg = ACC_AMBER; break; }
    case S_CAP: { char c[16], u[16], m[16]; env_get("CAP_PCT", c, sizeof c); env_get("CAP_USED", u, sizeof u); env_get("CAP_MB", m, sizeof m);
        int left = atoi(m) - atoi(u); if (left < 0) left = 0;
        snprintf(msg, sizeof msg, "Gagnapoki %s %% notaður · %d MB eftir", c, left); edge = atoi(c) >= 95 ? ST_ERR : ACC_AMBER; fg = edge; break; }
    case S_AUTO: auto_action_note(msg, sizeof msg); edge = ACC_AMBER; fg = ACC_AMBER; break;
    case S_GAUGE: snprintf(msg, sizeof msg, "Rafhlöðumælir hangir · endurræstu"); edge = ACC_AMBER; fg = ACC_AMBER; break;
    case S_DNS: snprintf(msg, sizeof msg, "DNS ódulkóðað · netið lokar á dulkóðaðar fyrirspurnir"); edge = ACC_AMBER; fg = ACC_AMBER; break;
    case S_BACKUP: snprintf(msg, sizeof msg, "Á varaneti%s", access("/etc/backup-nosave", F_OK) == 0 ? "" : " · gögn spöruð (5 Mbit/s)"); edge = ACC_AMBER; fg = ACC_AMBER; break;
    default: snprintf(msg, sizeof msg, "%s", FS.valid && strcmp(FS.up, "OK") ? "Engar aðrar viðvaranir" : "Engar viðvaranir");
    }
    rect(12, STRIP_Y, 696, STRIP_H, bg); frame(12, STRIP_Y, 696, STRIP_H, edge);
    int tx = 28;
    if (k == S_NONE && !(FS.valid && strcmp(FS.up, "OK"))) { rect(28, STRIP_Y + 23, 12, 12, ST_OK); tx = 50; fg = T_SECOND; }   /* v2: no green dot next to a problem */
    else if (k == S_NONE) fg = T_SECOND;
    { int sc = text_w(msg, 2) > 700 - tx - 12 ? 1 : 2;   /* long messages (radar channel) in small type rather than cut off */
      text_fit(tx, STRIP_Y + (sc == 2 ? 13 : 21), msg, sc, 700 - tx - 12, fg, bg); }
}
/* uplink quality strip (v3.2 3.1 / eval_uplink): bars, plain word, speed and latency, details */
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
/* Hero card (Neon's audit, 8 Dec): fixed 252 px, never resizes. Line 1 answers "do my devices have
 * internet?", line 2 where from / what is wrong, line 3 Ferdanet; the bottom 90 px slot is the one action, or the
 * uplink quality when all is well (nothing below ever moves). */
static int eval_uplink(int *bars, const char **l);
static void draw_hero_v3(void) {
    int y = UPL_Y; fs_refresh();
    int ok = FS.valid && !strcmp(FS.up, "OK");
    uint32_t tc = ok ? ST_OK : tone_col(UV.tone);
    rect(12, y, 696, UPL_H, CARD_BG); frame(12, y, 696, UPL_H, ok ? CARD_EDGE : tc); if (!ok) frame(13, y + 1, 694, UPL_H - 2, tc);
    char l[200], v[64], v2[16], cl[8] = "0";
    snprintf(l, sizeof l, "%s%s%s", UV.glyph, UV.glyph[0] ? " " : "", UV.headline);
    text_bold = 1; text_fit(32, y + 16, l, 3, 656, tc, CARD_BG); text_bold = 0;
    if (ok) {
        char ss[64] = ""; env_get("UPL_SSID", ss, sizeof ss); l[0] = 0;
        snprintf(l, sizeof l, "%s", ss[0] ? ss : FS.ssid);
        if (env_get("UPL_MBPS", v, sizeof v) && v[0]) { size_t n = strlen(l); snprintf(l + n, sizeof l - n, " · %s Mbit/s", v); }
        if (env_get("PING_MS", v2, sizeof v2) && v2[0] && atoi(v2) >= 0) { size_t n = strlen(l); snprintf(l + n, sizeof l - n, " · %s ms", v2); }
    } else snprintf(l, sizeof l, "%s", UV.detail);
    text_fit(32, y + 82, l, 2, 656, T_SECOND, CARD_BG);
    env_get("CLIENTS", cl, sizeof cl);
    snprintf(l, sizeof l, "Ferdanet: %s · VPN %s", atoi(cl) == 1 ? "1 tæki" : atoi(cl) ? (snprintf(v, sizeof v, "%d tæki", atoi(cl)), v) : "engin tæki",
             !strcmp(FS.vpn, "on") ? "á" : "af");
    text_fit(32, y + 118, l, 2, 656, T_SECOND, CARD_BG);
    int sy = y + 152;
    if (!ok && UV.action) {   /* the one action, full width */
        rect(24, sy, 672, 86, tc); text_bold = 1; int w = text_w(UV.action_label, 3); if (w > 640) w = 640;
        text_fit(24 + (672 - w) / 2, sy + 18, UV.action_label, 3, 640, BLACK, tc); text_bold = 0;
    } else if (ok) {           /* calm: quality bars + word */
        int bars; const char *q; int hl = eval_uplink(&bars, &q); uint32_t c = h_col(hl);
        for (int i = 0; i < 4; i++) { int bh = 14 + i * 12; rect(32 + i * 18, sy + 70 - bh, 13, bh, i < bars ? c : BAR_TRACK); }
        snprintf(l, sizeof l, "Ytra net: %s", q); text_fit(120, sy + 30, l, 2, 560, T_PRIMARY, CARD_BG);
    }
}
static void draw_uplink(void) { draw_hero_v3(); }
/* four core tiles (v3.2 3.1): Ferdanet, Ytra net, Netöryggi, Tengivakt; /run/tiles4.txt from status.sh */
#define T4_W 340
static const int T4X[2] = {12, 368};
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
        if (i == 3) {   /* 8 Dec (v3, Neon): the hero already says the connection state; tile 4 = help & repair */
            f[1] = "Hjálp"; f[2] = "Greina · endurræsa";
            f[3] = access("/run/diag.txt", F_OK) == 0 ? "Síðasta greining  >" : "Bilunarskýrsla  >";
            lv = wifi_restart_offered() ? 'a' : 'g';   /* amber only when the self-test advises a restart */
        }
        uint32_t dot = lv == 'g' ? ST_OK : lv == 'a' ? ACC_AMBER : lv == 'r' ? ST_ERR : GRY;
        rect(x, y, T4_W, T4_H, CARD_BG);
        frame(x, y, T4_W, T4_H, lv == 'r' ? ST_ERR : lv == 'a' ? ACC_AMBER : CARD_EDGE);
        rect(x + T4_W - 30, y + 20, 14, 14, dot);
        if (lv == 'a' || lv == 'r') {   /* 8 Dec (Neon): colour-blind safe: a glyph next to the dot (font has "!" and "×") */
            text_bold = 1; text_fit(x + T4_W - 58, y + 10, lv == 'r' ? "×" : "!", 2, 24, dot, CARD_BG); text_bold = 0; }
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
/* 30 Nov (owner): a small airplane button (drawn: the font has no airplane) and a "Vafri" button for light browsing.
 * Bottom bar: [plane 120] [QR-kóði 180] [Vafri 180] [Beinir 180]; bb_x/bb_w also used by the tap code. */
static const int bb_x[4] = { 12, 189, 366, 543 }, bb_w[4] = { 165, 165, 165, 165 };
static void pet_icon(int cx, int cy);   /* pet.h: Beinir, small */
static void draw_qr_icon(int cx, int cy, uint32_t c) {   /* a 21x21 "QR code": the three finder squares and some modules */
    int m = 3, x0 = cx - 31, y0 = cy - 31;
    for (int r = 0; r < 21; r++) for (int k = 0; k < 21; k++) {
        int fr = (r < 7 && k < 7) || (r < 7 && k > 13) || (r > 13 && k < 7), on;
        if (fr) { int rr = r > 13 ? r - 14 : r, kk = k > 13 ? k - 14 : k;
                  on = rr == 0 || rr == 6 || kk == 0 || kk == 6 || (rr >= 2 && rr <= 4 && kk >= 2 && kk <= 4); }
        else if ((r == 7 && k < 8) || (k == 7 && r < 8) || (r == 7 && k > 12) || (k == 13 && r < 8) || (r == 13 && k < 8) || (k == 7 && r > 12)) on = 0;
        else on = ((r * 7 + k * 13 + r * k) % 5) < 2;
        if (on) rect(x0 + k * m, y0 + r * m, m, m, c);
    }
}
static void draw_globe(int cx, int cy, uint32_t c) {   /* outline, equator, two latitudes, a meridian and its curved neighbours */
    const int R = 30;
    for (int a = 0; a < 360; a += 3) {
        double t = a * 3.14159265 / 180, sn = sin(t), cs = cos(t);
        rect(cx + (int)(R * cs) - 1, cy + (int)(R * sn) - 1, 3, 3, c);                  /* outline */
        rect(cx + (int)(12 * cs) - 1, cy + (int)(R * sn) - 1, 2, 2, c);                 /* curved meridians */
    }
    rect(cx - R, cy - 1, 2 * R, 2, c);                                                   /* equator */
    rect(cx - 26, cy - 15, 52, 2, c); rect(cx - 26, cy + 14, 52, 2, c);                  /* latitudes */
    rect(cx - 1, cy - R, 2, 2 * R, c);                                                   /* central meridian */
}
static void draw_plane(int cx, int cy, uint32_t c) {   /* pointing up, about 64 x 64 */
    rect(cx - 4, cy - 30, 8, 58, c);                                         /* fuselage */
    rect(cx - 2, cy - 34, 4, 4, c);                                          /* nose */
    for (int i = 0; i < 6; i++) rect(cx - 10 - i * 4, cy - 6 + i * 2, 20 + i * 8, 2, c);   /* swept wings */
    rect(cx - 32, cy + 6, 64, 4, c);                                         /* wing tips */
    rect(cx - 13, cy + 21, 26, 3, c); rect(cx - 9, cy + 18, 18, 3, c);       /* tail */
}
static void draw_bottom_bar(void) {
    const char *lab[4] = { NULL, "QR-kóði", "Vafri", "Beinir" };
    for (int i = 0; i < 4; i++) {
        int x = bb_x[i], w0 = bb_w[i], on = (i == flash_idx && now_ms() < flash_until), dis = (i == 1 && !qr_visible());
        int fl = i == 0 && flight_on();
        rect(x, BB_Y, w0, BB_H, on ? ACC_AMBER : BLACK);
        frame(x, BB_Y, w0, BB_H, fl ? ACC_AMBER : dis ? CARD_EDGE : COL(59, 68, 79));
        /* 30 Nov (owner): icons instead of words on all four */
        uint32_t ic = on ? BLACK : fl ? ACC_AMBER : dis ? GRY : COL(242, 239, 233);
        int cx = x + w0 / 2, cy = BB_Y + BB_H / 2;
        if (i == 0) draw_plane(cx, cy, ic);
        else if (i == 1) draw_qr_icon(cx, cy, ic);
        else if (i == 2) draw_globe(cx, cy, ic);
        else pet_icon(cx, cy);
        (void)lab;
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
/* ---- battery history (1 Dec): last 48 h of charge %, charging shaded. Lines "epoch load batt_temp cpu_temp cap online"
 * come once a minute from vitals-log.sh: /data/hist/vitals.log (365 d, flushed every 10 min; only its last 200 kB are read)
 * plus /run/vitals.log (newest 6 h, also the fallback when /data/hist is missing). Gaps over 15 min are not joined. ---- */
#define BH_SPAN 172800L
#define BH_MAX 3300
static long bh_t[BH_MAX]; static unsigned char bh_c[BH_MAX], bh_o[BH_MAX]; static int bh_n;
static void bh_read(const char *path, int tail) {
    FILE *fp = fopen(path, "r"); char line[128]; long now = (long)time(NULL);
    if (!fp) return;
    if (tail && fseek(fp, 0, SEEK_END) == 0) { long sz = ftell(fp); if (sz > 200000) { fseek(fp, sz - 200000, SEEK_SET); if (!fgets(line, sizeof line, fp)) sz = 0; } else rewind(fp); }
    while (fgets(line, sizeof line, fp)) { long t; int a, b, c, cp, on;
        if (sscanf(line, "%ld %d %d %d %d %d", &t, &a, &b, &c, &cp, &on) != 6) continue;
        if (t < now - BH_SPAN || t > now + 600 || cp < 0 || cp > 100) continue;
        if (bh_n && t <= bh_t[bh_n - 1]) continue;
        if (bh_n >= BH_MAX) break;
        bh_t[bh_n] = t; bh_c[bh_n] = (unsigned char)cp; bh_o[bh_n] = on != 0; bh_n++; }
    fclose(fp);
}
static void draw_bathist(void) {
    char l[128]; long now = (long)time(NULL), t0 = now - BH_SPAN;
    bh_n = 0; bh_read("/data/hist/vitals.log", 1); bh_read("/run/vitals.log", 0);
    text_bold = 1; text_fit(24, 24, "Rafhlaða · síðustu 48 klst", 3, 672, T_PRIMARY, BLACK); text_bold = 0;
    const int gx = 84, gy = 120, gw = 612, gh = 560;
    #define BX(t) (gx + (int)(((t) - t0) * (gw - 1) / BH_SPAN))
    #define BY(val) (gy + gh - 1 - (int)((long)(val) * (gh - 1) / 100))
    rect(gx, gy, gw, gh, CARD_BG);
    static unsigned char chg[612]; memset(chg, 0, sizeof chg);   /* charging columns, shaded behind the line */
    for (int i = 0; i < bh_n; i++) if (bh_o[i]) {
        int a = BX(bh_t[i]) - gx, b = (i + 1 < bh_n && bh_t[i + 1] - bh_t[i] <= 900) ? BX(bh_t[i + 1]) - gx : a;
        for (int k = a; k <= b && k < gw; k++) if (k >= 0) chg[k] = 1; }
    for (int k = 0; k < gw; k++) if (chg[k]) rect(gx + k, gy, 1, gh, COL(16, 52, 32));
    long off = tz_off(NULL, 0);
    for (long m = (t0 + off) / 21600 * 21600 + 21600 - off; m < now; m += 21600)    /* a faint line every 6 h; local midnight brighter */
        rect(BX(m), gy, 1, gh, ((m + off) % 86400) ? COL(28, 34, 42) : COL(60, 70, 84));
    for (int k = 1; k < 5; k++) rect(gx, BY(k * 25), gw, 1, COL(28, 34, 42));
    rect(gx, BY(65), gw, 1, COL(110, 80, 20));                                      /* the 65 % charge ceiling */
    frame(gx, gy, gw, gh, CARD_EDGE);
    for (int k = 0; k <= 4; k++) { snprintf(l, sizeof l, "%d", k * 25); text_fit(12, BY(k * 25) - 16, l, 2, 66, T_SECOND, BLACK); }
    for (int k = 0; k <= 4; k++) {                                                  /* hours ago, and the clock time under it */
        long tk = t0 + k * 43200L; struct tm *u; time_t lt = tk + off; u = gmtime(&lt);
        char a[16], b[16]; if (k == 4) snprintf(a, sizeof a, "núna"); else snprintf(a, sizeof a, "-%d klst", 48 - k * 12);
        snprintf(b, sizeof b, "%02d:%02d", u->tm_hour, u->tm_min);
        int w = text_w(a, 2), x = gx + k * (gw - 1) / 4 - w / 2; if (x < 4) x = 4; if (x + w > 716) x = 716 - w;
        text_fit(x, gy + gh + 8, a, 2, 140, T_SECOND, BLACK);
        w = text_w(b, 2); x = gx + k * (gw - 1) / 4 - w / 2; if (x < 4) x = 4; if (x + w > 716) x = 716 - w;
        text_fit(x, gy + gh + 40, b, 2, 140, T_SECOND, BLACK);
    }
    int px = -1, py = 0, mn = 101, mx = -1; long cmin = 0, tot = 0;
    for (int i = 0; i < bh_n; i++) {
        int x = BX(bh_t[i]), y = BY(bh_c[i]); uint32_t col = bh_o[i] ? ST_OK : COL(120, 190, 255);
        if (y > gy + gh - 3) y = gy + gh - 3;
        if (bh_c[i] < mn) { mn = bh_c[i]; }
        if (bh_c[i] > mx) { mx = bh_c[i]; }
        if (i && bh_t[i] - bh_t[i - 1] <= 900) { long dt = bh_t[i] - bh_t[i - 1]; tot += dt; if (bh_o[i - 1]) cmin += dt; }
        if (i && bh_t[i] - bh_t[i - 1] <= 900 && px >= 0) {
            if (x > px) rect(px, py, x - px + 1, 3, col);
            int ya = py < y ? py : y, yb = py < y ? y : py; rect(x, ya, 2, yb - ya + 3, col);
        } else rect(x, y, 2, 3, col);
        px = x; py = y;
    }
    int y0 = gy + gh + 90;
    if (!bh_n) text_fit(24, y0, "Engar mælingar enn. Saga safnast á mínútu fresti.", 2, 672, T_SECOND, BLACK);
    else {
        snprintf(l, sizeof l, "Nú %d %% · lægst %d %% · hæst %d %%", bh_c[bh_n - 1], mn, mx); text_fit(24, y0, l, 2, 672, T_PRIMARY, BLACK);
        snprintf(l, sizeof l, "Í hleðslu %ld klst %02ld mín af %ld klst mældum", cmin / 3600, cmin % 3600 / 60, tot / 3600); text_fit(24, y0 + 44, l, 2, 672, ST_OK, BLACK);
        text_fit(24, y0 + 88, "Grænt: í hleðslu · blátt: á rafhlöðu · gult strik: 65 %", 2, 672, T_SECOND, BLACK);
        snprintf(l, sizeof l, "Saga: %d mælingar (eyður þegar slökkt var)", bh_n); text_fit(24, y0 + 132, l, 2, 672, T_SECOND, BLACK);
    }
    button(12, 1150, 696, 100, "Til baka", 2, 0);
    #undef BX
    #undef BY
}

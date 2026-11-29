/* lockscreens.h: lock screen and nightstand */
/* split out of fbtext.c (28 Nov); included at the same place, so it compiles exactly as before */
static void draw_lock(void) {
    /* 29 Nov (UX review): a glance from across the room. Big clock, the one thing that matters now, three big
       cards (uplink, Ferdanet, battery); load, temperatures and storage only when something is off. */
    char line[160], v[32]; time_t tt = time(NULL); struct tm *u;
    static const char *wd[7] = { "Sunnudagur", "Mánudagur", "Þriðjudagur", "Miðvikudagur", "Fimmtudagur", "Föstudagur", "Laugardagur" };
    static const char *mo[12] = { "jan", "feb", "mar", "apr", "maí", "jún", "júl", "ágú", "sep", "okt", "nóv", "des" };
    char city[48]; long off = tz_off(city, sizeof city); u = local_tm(); (void)tt;
    snprintf(line, sizeof line, "%02d:%02d", u->tm_hour, u->tm_min);
    text_bold = 1; { int w = text_w(line, 10); text_fit(360 - w / 2, 60, line, 10, 700, T_PRIMARY, BLACK); } text_bold = 0;
    snprintf(line, sizeof line, "%s %d. %s · %s", wd[u->tm_wday], u->tm_mday, mo[u->tm_mon], off ? city : "Ísland");
    { int w = text_w(line, 2); text_fit(360 - w / 2, 250, line, 2, 680, T_SECOND, BLACK); }
    /* status card: what matters now */
    { char upd[200] = ""; int k = strip_kind(upd, sizeof upd);
      if (k == S_AUTO) { char an[200]; read_str("/run/auto-note", an, sizeof an); char *bb = strchr(an, '|'); snprintf(line, sizeof line, "%s", bb ? bb + 1 : ""); }
      else if (k == S_CAM) { int c = cams_found(); snprintf(line, sizeof line, "%d %s á netinu", c, c == 1 ? "myndavél" : "myndavélar"); }
      else if (k == S_UPDATE) snprintf(line, sizeof line, "Uppfærsla í boði");
      else if (k != S_NONE) snprintf(line, sizeof line, "%s", k == S_FLIGHT ? "Flugvélarhamur" : k == S_PORTAL ? "Netið krefst innskráningar" :
          k == S_VPN ? "VPN tengist ekki" : k == S_NOLINK ? "Ekki tengt ytra neti" : k == S_NOINET ? "Netið svarar ekki" : k == S_PAUSED ? "Ytra net í hvíld" : k == S_CAP ? "Gagnapokinn er að klárast" : "Aftengt ytra neti");
      else if (access("/run/on-backup", F_OK) == 0) snprintf(line, sizeof line, "Á varaneti");
      else snprintf(line, sizeof line, "Allt í lagi");
      int alert = k != S_NONE && k != S_AUTO && k != S_UPDATE; uint32_t c = alert ? (k == S_VPN || k == S_NOINET || k == S_NOLINK ? ST_ERR : ACC_AMBER) : k == S_AUTO ? T_SECOND : ST_OK;
      rect(12, 320, 696, 120, CARD_BG); frame(12, 320, 696, 120, c); rect(12, 320, 10, 120, c);
      int sc = text_w(line, 3) <= 640 ? 3 : 2; text_bold = sc == 3; text_fit(44, sc == 3 ? 352 : 362, line, sc, 650, alert ? c : T_PRIMARY, CARD_BG); text_bold = 0; }
    /* three big cards */
    { int bars; const char *q; int hu = eval_uplink(&bars, &q); char ss[64] = ""; env_get("UPL_SSID", ss, sizeof ss); { int L = (int)strlen(ss); while (L && ss[L - 1] == ' ') ss[--L] = 0; }
      uint32_t c = hu == H_OK ? ST_OK : hu == H_WARN ? ACC_AMBER : ST_ERR;
      rect(12, 480, 696, 140, CARD_BG); frame(12, 480, 696, 140, CARD_EDGE);
      for (int i = 0; i < 4; i++) { int bh = 18 + i * 16; rect(40 + i * 22, 575 - bh, 14, bh, i < bars ? c : BAR_TRACK); }
      text_fit(150, 500, "Ytra net", 2, 300, T_SECOND, CARD_BG);
      text_bold = 1; text_fit(150, 540, q, 3, 540, hu == H_OK ? T_PRIMARY : c, CARD_BG); text_bold = 0;
      if (ss[0]) { int w = text_w(ss, 2); if (w > 260) w = 260; text_fit(690 - w, 500, ss, 2, 260, T_SECOND, CARD_BG); } }
    { char cl[8] = "0"; env_get("CLIENTS", cl, sizeof cl); int n = atoi(cl);
      rect(12, 640, 696, 140, CARD_BG); frame(12, 640, 696, 140, CARD_EDGE);
      text_fit(40, 660, "Ferdanet", 2, 300, T_SECOND, CARD_BG);
      snprintf(line, sizeof line, n == 0 ? "Ekkert tæki tengt" : n == 1 ? "1 tæki tengt" : "%d tæki tengd", n);
      text_bold = 1; text_fit(40, 700, line, 3, 640, T_PRIMARY, CARD_BG); text_bold = 0; }
    { char cs[8] = "?", st[24] = ""; env_get("BATT_CAP", cs, sizeof cs); env_get("BATT_ST", st, sizeof st);
      int cap = atoi(cs), h = cap < 15 ? H_CRIT : cap < 25 ? H_WARN : H_OK; uint32_t c = h == H_OK ? ST_OK : h == H_WARN ? ACC_AMBER : ST_ERR;
      rect(12, 800, 696, 140, CARD_BG); frame(12, 800, 696, 140, CARD_EDGE);
      text_fit(40, 820, "Rafhlaða", 2, 300, T_SECOND, CARD_BG);
      snprintf(line, sizeof line, "%d %%%s", cap, !strcmp(st, "Charging") ? " · hleðst" : !strcmp(st, "Full") || cap >= 64 ? " · hámark náð" : "");
      text_bold = 1; text_fit(40, 860, line, 3, 520, h == H_OK ? T_PRIMARY : c, CARD_BG); text_bold = 0;
      int lvl = cap > 100 ? 100 : cap; frame(580, 856, 100, 44, c); rect(680, 868, 8, 20, c); rect(584, 860, 92 * lvl / 100, 36, c); }
    /* only what is off: load, temperatures, storage */
    { int y = 970; const char *m;
      if (env_get("LOAD", v, sizeof v) && eval_load(atoi(v), &m) != H_OK) { snprintf(line, sizeof line, "Örgjörvaálag %s %% · %s", v, m); text_fit(24, y, line, 2, 672, ACC_AMBER, BLACK); y += 40; }
      if (env_get("TEMP_BATT", v, sizeof v) && eval_batt_temp(atoi(v), &m) != H_OK) { snprintf(line, sizeof line, "Rafhlöðuhiti %s °C · %s", v, m); text_fit(24, y, line, 2, 672, ACC_AMBER, BLACK); y += 40; }
      if (env_get("TEMP_CPU", v, sizeof v) && eval_cpu_temp(atoi(v), &m) != H_OK) { snprintf(line, sizeof line, "Örgjörvahiti %s °C · %s", v, m); text_fit(24, y, line, 2, 672, ACC_AMBER, BLACK); y += 40; }
      if (env_get("DISK", v, sizeof v) && atoi(v) >= 90) { snprintf(line, sizeof line, "Geymsla %s %% full", v); text_fit(24, y, line, 2, 672, ACC_AMBER, BLACK); y += 40; }
      if (y == 970) { const char *t = "Skjárinn er læstur"; int w = text_w(t, 2); text_fit(360 - w / 2, 990, t, 2, 600, T_SECOND, BLACK); } }
    if (pw_confirm_until && now_ms() < pw_confirm_until) {   /* hold power 2 s: confirm power off with the slider */
        rect(12, 270, 696, 120, CARD_BG); frame(12, 270, 696, 120, ST_ERR); rect(12, 270, 10, 120, ST_ERR);
        text_bold = 1; text_fit(44, 302, "Slökkva á mér?", 3, 650, ST_ERR, CARD_BG); text_bold = 0;
        { const char *t = "Strjúktu sleðann til að slökkva, eða bíddu"; int w = text_w(t, 2); text_fit(360 - w / 2, 1000, t, 2, 680, ST_ERR, BLACK); } }
    else if (now_ms() < lock_hint_until) { const char *t = "Strjúktu neðst til að opna"; text_bold = 1; int w = text_w(t, 2); text_fit(360 - w / 2, 1080, t, 2, 640, ACC_AMBER, BLACK); text_bold = 0; }
    /* unlock track: drag the handle at least 65 % to the right, or hold it for 1 s */
    int maxd = LK_W - LK_H, d = lock_drag < 0 ? 0 : lock_drag > maxd ? maxd : lock_drag;
    rect(LK_X, LK_Y, LK_W, LK_H, CARD_BG); frame(LK_X, LK_Y, LK_W, LK_H, COL(59, 68, 79));
    { const char *t = pw_confirm_until && now_ms() < pw_confirm_until ? "Strjúktu til að slökkva" : "Strjúktu til að opna"; int w = text_w(t, 2); text_fit(LK_X + LK_H + (LK_W - LK_H - w) / 2, LK_Y + LK_H / 2 - 16, t, 2, LK_W - LK_H - 16, T_SECOND, CARD_BG); }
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
      if (k == S_AUTO) { char an[200]; read_str("/run/auto-note", an, sizeof an); char *bb = strchr(an, '|'); snprintf(l, sizeof l, "%s", bb ? bb + 1 : ""); }
      else if (k == S_CAM) { int c = cams_found(); snprintf(l, sizeof l, "%d %s á netinu", c, c == 1 ? "myndavél" : "myndavélar"); }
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

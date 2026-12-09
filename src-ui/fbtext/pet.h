/*
 * pet.h (included by fbtext.c): "Beinir", a small pixel creature that shows how the router feels.
 * Opened and closed with three presses of volume down. M_BEINIR = the creature, M_BEINIR_PAGE = its sub-pages.
 * Mood comes from the same numbers as the dashboard: network state, battery, temperatures, memory,
 * storage and Netöryggi findings. It wanders slowly, bobs, blinks, and jumps with a heart when touched.
 * Buttons: Matur (battery and expected runtime, "charge for a trip"), Leika (network list),
 *          Bað (Netöryggi), Sofa (uptime).
 */
#define PET_W 16
#define PET_H 16
#define PET_PX 14
/* palette letters: . transparent, K outline, B body, L belly, W eye white, P pupil, C cheek,
 * M mouth, A sprout, G sprout leaf, T tear */
static const char *pet_base[PET_H] = {
    ".......GG.......",
    "......GAG.......",
    ".......A........",
    ".....KKKKKK.....",
    "...KKBBBBBBKK...",
    "..KBBBBBBBBBBK..",
    ".KBBBBBBBBBBBBK.",
    ".KBBWWBBBBWWBBK.",
    "KBBBWPBBBBWPBBBK",
    "KBCCBBBBBBBBCCBK",
    "KBBBBBBBBBBBBBBK",
    "KBBBBLLLLLLBBBBK",
    ".KBBLLLLLLLLBBK.",
    ".KBBBLLLLLLBBBK.",
    "..KKBBKKKKBBKK..",
    "...KKK....KKK...",
};
static long ps_int(const char *attr, long def) {   /* battery attribute from the per-kernel power_supply dir */
    char pp[160]; snprintf(pp, sizeof pp, "%s/%s", ps_dir, attr); return read_int(pp, def);
}
static long long pet_quip_until; static int pet_quip;
static const char *pet_quips[] = { "Skál fyrir stöðugu Wi-Fi!", "Detti netið, tengist ég aftur sjálfur!", "Árás á netinu? Þá kveiki ég á VPN.",
    "Ég passa netið ykkar.", "Takk fyrir klappið!", "Auglýsingar? Ekki hjá mér!", "Ég vara við fölskum tvíförum!", "Gott að sjá þig!" };
/* 29 Nov: what I am doing for you right now, when there is something to tell (else a general quip) */
static const char *pet_quip_now(int k) {
    const char *c[6]; int n = 0;
    if (access("/run/on-backup", F_OK) == 0) c[n++] = "Ég er á varanetinu þar til hitt lagast.";
    if (access("/run/vpn-guard", F_OK) == 0) c[n++] = "Ekkert fer óvarið út, lofa!";
    else if (access("/etc/vpn-on", F_OK) == 0) c[n++] = "Umferðin fer um VPN-göngin heim.";
    { char d[8] = ""; read_str("/run/dns-mode", d, sizeof d); if (!strncmp(d, "dot", 3)) c[n++] = "Uppflettingarnar eru dulkóðaðar."; }
    if (access("/etc/backup-ssid", F_OK) == 0) c[n++] = "Varanetið er tilbúið ef þetta deyr.";
    if (n && k % 2 == 0) return c[(k / 2) % n];
    return pet_quips[k % (int)(sizeof pet_quips / sizeof pet_quips[0])];
}
static int pet_score, pet_level, pet_x = 240, pet_dir = 1, pet_jump;
static long long pet_t0, pet_heart_until, pet_last_mood;
static char pet_reason[3][64]; static int pet_nreason;
static int pet_sub;          /* mode 8: 1 = Matur, 2 = Sofa, 3 = Hvernig virka ég? */
static int how_pg;           /* page of /etc/hvernig.txt (pages split by a line "---") */
static int how_npg = 1;
static const char *how_file = "/etc/hvernig.txt";   /* pet_sub 3: "Hvernig virka ég?"; pet_sub 6: "Hvað geri ég ef…?" */

static long long full_armed;

static uint32_t pet_col(char c, int lvl) {
    switch (c) {
    case 'K': return COL(40, 30, 60);
    case 'B': return lvl >= 3 ? COL(110, 220, 190) : lvl == 2 ? COL(140, 200, 180) : lvl == 1 ? COL(150, 170, 170) : COL(140, 150, 175);
    case 'L': return COL(235, 250, 225);
    case 'W': return COL(255, 255, 255);
    case 'P': return COL(30, 30, 40);
    case 'C': return lvl >= 2 ? COL(255, 140, 170) : COL(200, 160, 175);
    case 'M': return COL(150, 40, 60);
    case 'A': return COL(120, 90, 50);
    case 'G': return lvl >= 2 ? COL(90, 200, 70) : COL(150, 150, 80);
    case 'T': return COL(110, 180, 255);
    }
    return 0;
}

/* how the router feels: 100 = great; also the top reasons, in plain words */
static void pet_mood(void) {
    char v[24], ns[24]; int s = 100; pet_nreason = 0;
#define WHY(txt) do { if (pet_nreason < 3) snprintf(pet_reason[pet_nreason++], 64, "%s", txt); } while (0)
    read_str("/run/netstate.txt", ns, sizeof ns);
    if (!strncmp(ns, "nolink", 6) || !strncmp(ns, "noinet", 6)) { s -= 30; WHY("Ég næ ekki netinu"); }
    else if (!strncmp(ns, "portal", 6)) { s -= 15; WHY("Netið vill að þú skráir þig inn"); }
    else if (!strncmp(ns, "flight", 6)) { s -= 5; WHY("Ég er í flugvélarham"); }
    else if (!strncmp(ns, "restart", 7)) { s -= 5; WHY("Ég er að endurræsa Wi-Fi"); }
    if (ap_alarm()) { s -= 25; WHY("Ferdanet er ekki í loftinu"); }
    int cap = (int)ps_int("capacity", 50);
    if (cap < 20) { s -= 30; WHY("Ég er svangur, rafhlaðan er nær tóm"); } else if (cap < 40) { s -= 15; WHY("Ég er dálítið svangur"); }
    if (env_get("TEMP_BATT", v, sizeof v) && v[0]) { int t = atoi(v); if (t >= 45) { s -= 40; WHY("Mér er alltof heitt!"); } else if (t >= 40) { s -= 20; WHY("Mér er heitt"); } else if (t <= 5) { s -= 10; WHY("Brrr, mér er kalt"); } }
    if (env_get("TEMP_CPU", v, sizeof v) && atoi(v) >= 75) { s -= 20; WHY("Ég er að ofhitna í hausnum"); }
    if (env_get("RAM", v, sizeof v) && atoi(v) >= 90) { s -= 15; WHY("Minnið mitt er fullt"); }
    if (env_get("DISK", v, sizeof v) && atoi(v) >= 90) { s -= 15; WHY("Geymslan mín er full"); }
    { FILE *fp = fopen("/run/tiles.txt", "r"); char l[160];
      if (fp) { while (fgets(l, sizeof l, fp)) if (strstr(l, "|Netöryggi|") && l[0] == 'a') { s -= 10; WHY("Ég sá eitthvað grunsamlegt á netinu"); }
                fclose(fp); } }
    if (s < 0) s = 0;
    pet_score = s;
    pet_level = s >= 80 ? 3 : s >= 60 ? 2 : s >= 40 ? 1 : 0;
#undef WHY
}

/* 30 Nov: Beinir as the bottom-bar icon, happy, 4 px per pixel, centred */
static void pet_icon(int cx, int cy) {
    const int px = 4, ox = cx - PET_W * px / 2, oy = cy - PET_H * px / 2;
    for (int r = 0; r < PET_H; r++) for (int c = 0; c < PET_W; c++) {
        char ch = pet_base[r][c];
        if ((r == 10 && (c == 5 || c == 10)) || (r == 11 && c >= 6 && c <= 9)) ch = 'M';
        if (ch != '.') rect(ox + c * px, oy + r * px, px, px, pet_col(ch, 3));
    }
}
static void pet_sprite(int ox, int oy, int lvl, int blink) {
    for (int r = 0; r < PET_H; r++)
        for (int c = 0; c < PET_W; c++) {
            char ch = pet_base[r][c];
            if (blink && (r == 7 || r == 8) && (ch == 'W' || ch == 'P')) ch = (r == 8) ? 'K' : 'B';
            /* mouth: rows 10-11, columns 5-10 */
            if (r == 10 || r == 11) {
                int m = 0;
                if (lvl == 3) m = (r == 10 && (c == 5 || c == 10)) || (r == 11 && c >= 6 && c <= 9);
                else if (lvl == 2) m = (r == 10 && (c == 6 || c == 9)) || (r == 11 && (c == 7 || c == 8));
                else if (lvl == 1) m = r == 10 && c >= 6 && c <= 9;
                else m = (r == 10 && (c == 7 || c == 8)) || (r == 11 && (c == 6 || c == 9));
                if (m) ch = 'M';
            }
            if (lvl == 0 && r == 9 && c == 4 && !blink) ch = 'T';
            if (ch == '.') continue;
            rect(ox + c * PET_PX, oy + r * PET_PX, PET_PX, PET_PX, pet_col(ch, lvl));
        }
}

static void pet_heart(int x, int y, int s, uint32_t col) {
    static const char *h[6] = { ".XX.XX.", "XXXXXXX", "XXXXXXX", ".XXXXX.", "..XXX..", "...X..." };
    for (int r = 0; r < 6; r++) for (int c = 0; c < 7; c++) if (h[r][c] == 'X') rect(x + c * s, y + r * s, s, s, col);
}

static void draw_pet(void) {
    long long t = now_ms();
    if (!pet_t0) pet_t0 = t;
    if (t - pet_last_mood > 5000) { pet_mood(); pet_last_mood = t; }
    int lvl = pet_level;
    /* sky: the real local weather when we have it (weather.sh, < 3 h old), else Beinir's mood as before */
    int wx = -1, wday = 1; char wcity[48] = ""; float wtemp = 0;
    { FILE *wf = fopen("/run/weather.txt", "r"); long wt = 0; int code = 0;
      if (wf) { if (fscanf(wf, "%ld %d %d %f %47[^\n]", &wt, &code, &wday, &wtemp, wcity) >= 4 && time(NULL) - wt < 3 * 3600)
                    wx = code <= 1 ? 0 : code == 2 ? 1 : code == 3 ? 2 : code <= 48 ? 3 : code <= 67 || (code >= 80 && code <= 82) ? 4 : code <= 86 ? 5 : 6;
                fclose(wf); } }
    /* top and bottom sky colours */
    int c1[3], c2[3];
    #define SET(a, r, g, b) do { a[0] = r; a[1] = g; a[2] = b; } while (0)
    if (wx < 0) { if (lvl >= 2) { SET(c1, 120, 190, 255); SET(c2, 205, 232, 190); } else if (lvl == 1) { SET(c1, 150, 170, 200); SET(c2, 200, 212, 200); } else { SET(c1, 110, 115, 135); SET(c2, 152, 157, 166); } }
    else if (!wday && wx <= 1) { SET(c1, 18, 20, 60); SET(c2, 60, 55, 110); }                  /* clear night */
    else if (!wday) { SET(c1, 35, 40, 60); SET(c2, 75, 80, 100); }                               /* overcast night */
    else if (wx == 0) { SET(c1, 40, 120, 230); SET(c2, 150, 205, 255); }
    else if (wx == 1) { SET(c1, 90, 150, 225); SET(c2, 180, 210, 240); }
    else if (wx == 2 || wx == 3) { SET(c1, 140, 150, 165); SET(c2, 195, 200, 205); }
    else if (wx == 5) { SET(c1, 150, 165, 195); SET(c2, 215, 225, 240); }
    else { SET(c1, 80, 90, 110); SET(c2, 130, 140, 155); }                                        /* rain, storm */
    #undef SET
    #define SKY(y) COL(c1[0] + (c2[0] - c1[0]) * (y) / 780, c1[1] + (c2[1] - c1[1]) * (y) / 780, c1[2] + (c2[2] - c1[2]) * (y) / 780)
    for (int y = 0; y < 780; y += 4) rect(0, y, 720, 4, SKY(y));
    int storm_flash = wx == 6 && (t / 100) % 70 == 0;
    if (storm_flash) rect(0, 0, 720, 780, COL(235, 235, 255));
    if (wx < 0) {   /* mood sky as before */
        if (lvl >= 2) { rect(560, 110, 90, 90, COL(255, 210, 60)); rect(550, 140, 110, 30, COL(255, 210, 60)); rect(590, 100, 30, 110, COL(255, 210, 60)); }
        else { uint32_t cc = lvl == 1 ? COL(235, 235, 245) : COL(160, 160, 175);
               rect(470, 120, 180, 50, cc); rect(500, 90, 100, 40, cc); rect(450, 140, 220, 40, cc);
               if (lvl == 0) for (int i = 0; i < 6; i++) { int dy = (int)((t / 60 + i * 37) % 120); rect(480 + i * 30, 190 + dy, 5, 18, COL(110, 160, 230)); } }
    } else {
        if (!wday && wx <= 1) {   /* moon and twinkling stars */
            rect(560, 110, 80, 80, COL(240, 235, 200)); rect(585, 100, 70, 80, SKY(100));
            for (int i = 0; i < 14; i++) { int sx = (i * 97) % 700 + 10, sy = (i * 53) % 300 + 20; if ((t / 400 + i) % 5) rect(sx, sy, 4, 4, COL(250, 250, 220)); }
        } else if (wday && wx <= 1) { rect(560, 110, 90, 90, COL(255, 210, 60)); rect(550, 140, 110, 30, COL(255, 210, 60)); rect(590, 100, 30, 110, COL(255, 210, 60)); }
        if (wx >= 1) {            /* drifting clouds */
            uint32_t cc = wx == 1 ? COL(245, 245, 250) : wday ? COL(215, 218, 225) : COL(95, 100, 120);
            for (int k = 0; k < (wx == 1 ? 1 : 3); k++) { int cx = (int)((t / 80 + k * 260) % 900) - 180, cy = 70 + k * 70;
                rect(cx, cy + 20, 180, 50, cc); rect(cx + 30, cy, 100, 40, cc); rect(cx - 20, cy + 40, 220, 40, cc); }
        }
        if (wx == 3) for (int k = 0; k < 4; k++) rect(0, 330 + k * 90, 720, 26, COL(220, 222, 226));           /* fog bands */
        if (wx == 4 || wx == 6) for (int i = 0; i < 24; i++) { int dx = (i * 31) % 720, dy = (int)((t / 30 + i * 47) % 700); rect(dx, 60 + dy, 4, 18, COL(150, 185, 235)); }
        if (wx == 5) for (int i = 0; i < 26; i++) { int dx = (i * 29 + (int)(t / 200 % 20)) % 720, dy = (int)((t / 60 + i * 41) % 700); rect(dx, 60 + dy, 7, 7, COL(250, 250, 255)); }
    }
    /* ground with flowers (frosty in snow) */
    rect(0, 700, 720, 80, wx == 5 ? COL(200, 220, 215) : (wx < 0 ? lvl >= 2 : wday) ? COL(110, 200, 90) : COL(90, 130, 90));
    for (int i = 0; i < 8; i++) { int fx = 30 + i * 90; uint32_t fc = i % 3 == 0 ? COL(255, 120, 160) : i % 3 == 1 ? COL(255, 230, 90) : COL(180, 130, 255);
        rect(fx, 712, 12, 12, fc); rect(fx + 4, 724, 4, 18, COL(60, 140, 60)); }
    /* title, and the weather pill when we know it */
    { uint32_t sky = SKY(24); uint32_t ink = (!wday && wx >= 0) || storm_flash ? COL(240, 240, 250) : COL(40, 30, 60);
      rect(0, 20, 720, 72, sky); text_fit(24, 24, "Beinir", 4, 300, ink, sky);
      if (wx >= 0) { static const char *wn[7] = { "Heiðskírt", "Léttskýjað", "Skýjað", "Þoka", "Rigning", "Snjókoma", "Þrumuveður" };
          char wl[96]; snprintf(wl, sizeof wl, "%s · %.0f °C · %s", strcmp(wcity, "Reykjavik") ? wcity : "Reykjavík", wtemp, wn[wx]);
          int w = text_w(wl, 2); if (w > 380) w = 380;
          rect(696 - w - 24, 34, w + 24, 44, COL(255, 255, 255)); frame(696 - w - 24, 34, w + 24, 44, COL(40, 30, 60));
          text_fit(696 - w - 12, 40, wl, 2, 380, COL(40, 30, 60), COL(255, 255, 255)); } }
    #undef SKY
    /* wander slowly and bob; blink now and then; jump when touched */
    if (!(t / 100 % 3)) { pet_x += pet_dir * 2; if (pet_x > 470) pet_dir = -1; if (pet_x < 20) pet_dir = 1; }
    int bob = (int)((t / 120) % 16); bob = bob < 8 ? bob : 16 - bob;
    int jump = 0;
    if (pet_heart_until > t) { long long d = pet_heart_until - t; jump = (int)(d > 800 ? (1200 - d) / 6 : d / 8); if (jump > 70) jump = 70; }
    int blink = (t / 100) % 40 == 0;
    int oy = 460 - 4 * bob / 2 - jump;
    rect(pet_x + 30, 688, 164, 14, COL(70, 120, 60));                 /* shadow */
    pet_sprite(pet_x, oy, lvl, blink);
    /* accessories (v3.2 3.4): what the router is doing, and the weather */
    #define PX(c) (pet_x + (c) * PET_PX)
    #define PY(r) (oy + (r) * PET_PX)
    if (access("/etc/vpn-on", F_OK) == 0 && !vpn_error()) {          /* VPN works: sunglasses */
        uint32_t g = COL(20, 20, 30);
        rect(PX(3), PY(7), 4 * PET_PX, 2 * PET_PX, g); rect(PX(9), PY(7), 4 * PET_PX, 2 * PET_PX, g); rect(PX(7), PY(7), 2 * PET_PX, PET_PX / 2, g);
        rect(PX(3) + 6, PY(7) + 5, 12, 6, COL(120, 160, 220)); rect(PX(9) + 6, PY(7) + 5, 12, 6, COL(120, 160, 220));
    }
    if (access("/run/netvakt.hosts", F_OK) == 0) {                   /* security scan running: magnifying glass */
        int mx = PX(15), my = PY(5);
        frame(mx, my, 56, 56, COL(60, 50, 40)); frame(mx + 2, my + 2, 52, 52, COL(60, 50, 40)); rect(mx + 6, my + 6, 44, 44, COL(200, 230, 255));
        for (int k = 0; k < 6; k++) rect(mx + 50 + k * 6, my + 50 + k * 6, 10, 10, COL(120, 80, 40));
    }
    { char st[24] = ""; char pp[160]; snprintf(pp, sizeof pp, "%s/status", ps_dir); read_str(pp, st, sizeof st);
      if (!strcmp(st, "Charging") && (t / 400) % 2) {                 /* charging: a little spark by the sprout */
          uint32_t y = COL(255, 220, 40); int sx = PX(10), sy = PY(0);
          rect(sx + 14, sy, 14, 14, y); rect(sx + 7, sy + 14, 14, 14, y); rect(sx, sy + 28, 28, 10, y); rect(sx + 14, sy + 38, 14, 14, y); rect(sx + 7, sy + 52, 14, 14, y); } }
    if (wx == 4 || wx == 6) {                                         /* rain: umbrella */
        uint32_t u = COL(230, 60, 90); int cx = PX(8), top = PY(0) - 70;
        for (int k = 0; k < 6; k++) rect(cx - 30 - k * 22, top + k * 12, 60 + k * 44, 14, u);
        rect(cx - 3, top + 72, 6, PY(3) - top - 72, COL(80, 60, 50));   /* handle stops at the head */
    }
    if (wx == 5) {                                                    /* snow: scarf */
        uint32_t r = COL(200, 40, 50); rect(PX(2), PY(13), 12 * PET_PX, PET_PX, r); rect(PX(10), PY(14), 2 * PET_PX, 3 * PET_PX, r);
        for (int k = 0; k < 6; k++) rect(PX(2) + k * 2 * PET_PX, PY(13), PET_PX / 2, PET_PX, COL(250, 250, 250));
    }
    #undef PX
    #undef PY
    if (pet_quip_until > t) {                                         /* a pat: a little quip in a speech bubble */
        const char *q = pet_quip_now(pet_quip);
        int w = text_w(q, 2); if (w > 640) w = 640; int bx = 360 - w / 2 - 16;
        rect(bx, 110, w + 32, 52, COL(255, 255, 255)); frame(bx, 110, w + 32, 52, COL(40, 30, 60));
        text_fit(bx + 16, 120, q, 2, 640, COL(40, 30, 60), COL(255, 255, 255));
    }
    if (pet_heart_until > t) pet_heart(pet_x + 150, oy - 60, 8, COL(255, 70, 110));
    else if (lvl == 3) { int hy = (int)((t / 40) % 200); pet_heart(pet_x + 200, oy - hy / 2, 5, COL(255, 120, 160)); }
    /* mood words */
    rect(0, 780, 720, 190, COL(255, 248, 235));
    const char *mood = lvl == 3 ? "Beinir er í essinu sínu!" : lvl == 2 ? "Beinir hefur það fínt" : lvl == 1 ? "Beinir er hálf daufur" : "Beinir líður illa";
    text_fit(24, 792, mood, 3, 672, COL(60, 40, 90), COL(255, 248, 235));
    char sc[32]; snprintf(sc, sizeof sc, "Vellíðan %d / 100", pet_score);
    text_fit(24, 842, sc, 2, 672, COL(120, 100, 140), COL(255, 248, 235));
    { char ok[8] = "0"; env_get("NV_OK", ok, sizeof ok);
      if (!pet_nreason && atoi(ok)) { text_fit(24, 880, "Ég sá eitthvað grunsamlegt á netinu,", 2, 672, COL(60, 140, 80), COL(255, 248, 235));
                                      text_fit(24, 914, "en mér er sagt að hafa ekki áhyggjur.", 2, 672, COL(60, 140, 80), COL(255, 248, 235)); }
      else if (!pet_nreason) text_fit(24, 880, "Allt í góðu: net, rafhlaða og hiti.", 2, 672, COL(60, 140, 80), COL(255, 248, 235)); }
    for (int i = 0; i < pet_nreason; i++) text_fit(24, 880 + i * 30, pet_reason[i], 2, 672, COL(190, 80, 90), COL(255, 248, 235));
    /* four buttons */
    rect(0, 970, 720, 310, COL(255, 248, 235));
    /* wide "how do I work" button */
    for (int b = 0; b < 2; b++) { int bx = 12 + b * 354;
        rect(bx, 972, 342, 76, COL(255, 236, 205)); frame(bx, 972, 342, 76, COL(232, 168, 56)); frame(bx + 1, 973, 340, 74, COL(232, 168, 56));
        const char *hl = b ? "Hvað ef...?" : "Hvernig virka ég?"; int w = text_w(hl, 2); text_fit(bx + (342 - w) / 2, 994, hl, 2, 330, COL(60, 40, 90), COL(255, 236, 205)); }
    static const char *lab[4] = { "Matur", "Leika", "Bað", "Sofa" };
    static const char *sub[4] = { "Rafhlaða", "Wi-Fi net", "Öryggi", "Skjár" };
    uint32_t bc[4] = { COL(255, 150, 70), COL(160, 110, 240), COL(70, 170, 240), COL(90, 90, 170) };
    for (int i = 0; i < 4; i++) {
        int x = 12 + i * 177;
        rect(x, 1060, 165, 150, bc[i]); frame(x, 1060, 165, 150, COL(40, 30, 60));
        int w = text_w(lab[i], 3); text_fit(x + (165 - w) / 2, 1086, lab[i], 3, 160, COL(255, 255, 255), bc[i]);
        w = text_w(sub[i], 2); if (w > 157) w = 157; text_fit(x + (165 - w) / 2, 1146, sub[i], 2, 157, COL(255, 255, 255), bc[i]);
    }
    text_fit(24, 1232, "Þrisvar niður á hljóðstyrk: til baka", 2, 672, COL(150, 130, 150), COL(255, 248, 235));
}

/* "Hvernig virka ég?": /etc/hvernig.txt, "# " lines are headings, "---" starts a new page.
 * Word wrap by measured width; returns nothing, sets how_npg. */
static void how_text(int y0, int maxy, uint32_t ink, uint32_t hd, uint32_t bg) {
    FILE *fp = fopen(how_file, "r");
    if (!fp) { text_fit(24, y0, "Textinn fannst ekki", 2, 672, ink, bg); return; }
    char line[640]; int y = y0, pg = 0; const int W = 672;
    while (fgets(line, sizeof line, fp)) {
        line[strcspn(line, "\r\n")] = 0;
        if (!strcmp(line, "---")) { pg++; continue; }
        if (pg != how_pg) continue;
        if (!line[0]) { y += 16; continue; }
        if (y >= maxy) continue;
        int head = !strncmp(line, "# ", 2);
        char *txt = head ? line + 2 : line;
        int sc = head && text_w(txt, 3) <= W ? 3 : 2, lh = sc == 3 ? 50 : 36;
        uint32_t col = head ? hd : ink;
        char out[300] = ""; int nw = 0;
        char *save = NULL, *w = strtok_r(txt, " ", &save);
        while (w) {
            char cand[340]; snprintf(cand, sizeof cand, "%s%s%s", out, nw ? " " : "", w);
            if (nw && text_w(cand, sc) > W) {
                if (y < maxy) text_fit(24, y, out, sc, W, col, bg);
                y += lh; snprintf(out, sizeof out, "%s", w);
            } else snprintf(out, sizeof out, "%s", cand);
            nw++; w = strtok_r(NULL, " ", &save);
        }
        if (nw && y < maxy) { text_fit(24, y, out, sc, W, col, bg); y += lh; }
    }
    fclose(fp);
    how_npg = pg + 1;
}

/* Beinir's own button: filled with the menu colour, white text, a friendly dark outline (28 Nov, B1) */
#define PET_BACK COL(120, 100, 140)
static void pet_button(int x, int y, int w, int h, const char *label, const char *sub, uint32_t c, int armed) {
    uint32_t f = armed ? COL(232, 168, 56) : c, t = armed ? COL(40, 30, 60) : COL(255, 255, 255);
    rect(x + 4, y + 6, w, h, COL(225, 215, 200));                       /* soft shadow */
    rect(x, y, w, h, f); frame(x, y, w, h, COL(40, 30, 60)); frame(x + 1, y + 1, w - 2, h - 2, COL(40, 30, 60));
    int sc = text_w(label, 3) <= w - 24 ? 3 : 2;
    text_bold = 1; int tw = text_w(label, sc); if (tw > w - 16) tw = w - 16;
    int ty = sub && sub[0] ? y + h / 2 - 8 * sc - 16 : y + h / 2 - 8 * sc;
    text_fit(x + (w - tw) / 2, ty, label, sc, w - 16, t, f); text_bold = 0;
    if (sub && sub[0]) { int sw = text_w(sub, 2); if (sw > w - 16) sw = w - 16; text_fit(x + (w - sw) / 2, ty + 16 * sc + 4, sub, 2, w - 16, t, f); }
}
static void draw_pet_page(void) {
    uint32_t bg = COL(255, 248, 235), ink = COL(60, 40, 90), soft = COL(120, 100, 140);
    rect(0, 0, 720, 1280, bg);
    char l[96];
    if (pet_sub == 1) {
        text_fit(24, 30, "Matur", 4, 672, COL(255, 150, 70), bg);
        int cap = (int)ps_int("capacity", 0);
        long cur = ps_int("current_now", 0) / 1000;    /* mA, + = from battery (3.18) */
        if (g_mainline) cur = -cur;                     /* mainline ABI: negative = discharging */
        long full = ps_int("charge_full", ps_int("charge_full_design", 3125000)) / 1000;
        char st[24], pp[160]; snprintf(pp, sizeof pp, "%s/status", ps_dir); read_str(pp, st, sizeof st);
        snprintf(l, sizeof l, "Rafhlaða: %d %% af %ld mAh", cap, full); text_fit(24, 140, l, 3, 672, ink, bg);
        const char *ss = !strcmp(st, "Charging") ? "Hleðst" : cur <= 5 ? "Gengur á hleðslutæki" : "Gengur á rafhlöðu";
        text_fit(24, 200, ss, 3, 672, soft, bg);
        long use = cur > 30 ? cur : 300;          /* on the charger: assume ~300 mA (measured with Wi-Fi + Ferdanet) */
        long mins = (long)cap * full / 100 * 60 / use;
        /* 28 Nov: measured when possible: the battery's own drop over the last stretch off the charger */
        int meas_min = 0; { FILE *vf = fopen("/run/vitals.log", "r"); char vl[96]; long t0 = 0, t1 = 0; int c0 = -1, c1 = -1;
            while (vf && fgets(vl, sizeof vl, vf)) { long t; int a, b2, c, cp, on;
                if (sscanf(vl, "%ld %d %d %d %d %d", &t, &a, &b2, &c, &cp, &on) == 6) { if (on) { t0 = 0; c0 = -1; } else { if (!t0) { t0 = t; c0 = cp; } t1 = t; c1 = cp; } } }
            if (vf) fclose(vf);
            if (t0 && t1 - t0 >= 1200 && c0 - c1 >= 2) { double rate = (c0 - c1) * 3600.0 / (t1 - t0); mins = (long)(cap / rate * 60); meas_min = (int)((t1 - t0) / 60); } }
        snprintf(l, sizeof l, "Endist um %ld klst. %ld mín. á rafhlöðu", mins / 60, mins % 60); text_fit(24, 290, l, 2, 672, ink, bg);
        if (meas_min) snprintf(l, sizeof l, "(mælt: síðustu %d mín. án hleðslutækis)", meas_min);
        else snprintf(l, sizeof l, cur > 30 ? "(áætlað út frá núverandi %ld mA)" : "(áætlað út frá um %ld mA, venjuleg notkun)", use);
        text_fit(24, 330, l, 2, 672, soft, bg);
        text_fit(24, 400, "Skjárinn tekur um 100 mA. Hann slokknar", 2, 672, soft, bg);
        text_fit(24, 436, "eftir 25 mín. án snertingar.", 2, 672, soft, bg);
        int on = access("/etc/charge-full", F_OK) == 0, armed = full_armed && now_ms() < full_armed;
        if (on) { text_fit(24, 540, "Hleður í 100 % fyrir ferð. Svo aftur 65 %.", 2, 672, COL(60, 140, 80), bg); pet_button(12, 600, 696, 130, "Hætta við fulla hleðslu", "", COL(255, 150, 70), 0); }
        else { text_fit(24, 506, "Venjulega hleð ég aðeins í 65 %:", 2, 672, soft, bg); text_fit(24, 540, "þá endist rafhlaðan lengur.", 2, 672, soft, bg);
               pet_button(12, 600, 696, 130, "Hlaða í 100 % fyrir ferð", "", COL(255, 150, 70), 0); (void)armed; }
    } else if (pet_sub == 3 || pet_sub == 6) {
        how_text(30, 1030, ink, COL(190, 90, 30), bg);
        if (how_pg >= how_npg) how_pg = 0;
        if (how_npg > 1) {
            snprintf(l, sizeof l, "Síða %d af %d · strjúktu til hliðar", how_pg + 1, how_npg); text_fit(24, 1036, l, 2, 520, soft, bg);
            for (int i = 0; i < how_npg && i < 12; i++) { int dx0 = 696 - (how_npg - i) * 22;   /* page dots */
                rect(dx0, 1044, 12, 12, i == how_pg ? COL(232, 168, 56) : COL(215, 200, 185)); }
            pet_button(12, 1080, 340, 130, "Til baka", "", PET_BACK, 0);
            pet_button(368, 1080, 340, 130, how_pg + 1 < how_npg ? "Næsta síða" : "Fyrsta síða", "", COL(232, 168, 56), 0);
            return;
        }
    } else if (pet_sub == 4) {           /* Leika: where my internet comes from, in plain words */
        text_fit(24, 30, "Leika", 4, 672, COL(160, 110, 240), bg);
        char ifc[16] = "", ss[64] = ""; env_get("UPL_IF", ifc, sizeof ifc); env_get("UPL_SSID", ss, sizeof ss);
        int bars; const char *q; eval_uplink(&bars, &q);
        if (!ifc[0] || !bars) { text_fit(24, 140, "Ég er ekki tengdur neinu neti.", 3, 672, ink, bg);
                                text_fit(24, 210, "Veldu net hér fyrir neðan, eða", 2, 672, soft, bg);
                                text_fit(24, 250, "fáðu net úr símanum þínum.", 2, 672, soft, bg); }
        else if (!strcmp(ifc, "bnep0")) { text_fit(24, 140, "Ég fæ netið úr símanum", 3, 672, ink, bg);
                                text_fit(24, 196, "þínum um Bluetooth.", 3, 672, ink, bg);
                                text_fit(24, 270, "Það er hægt en dugar fyrir skilaboð og póst.", 2, 672, soft, bg); }
        else { snprintf(l, sizeof l, "Ég er tengdur við %s.", ss[0] ? fall_acc(ss) : "Wi-Fi"); text_fit(24, 140, l, 3, 672, ink, bg);
               snprintf(l, sizeof l, "Netið er: %s", q); text_fit(24, 210, l, 3, 672, bars >= 3 ? COL(60, 140, 80) : COL(190, 120, 30), bg);
               text_fit(24, 290, "Öll tækin þín fá netið í gegnum mig.", 2, 672, soft, bg); }
        pet_button(12, 480, 696, 130, "Skipta um net", "Velja Wi-Fi", COL(160, 110, 240), 0);
        pet_button(12, 630, 696, 130, "Fá net úr síma", "Bluetooth", COL(70, 170, 240), 0);
        if (doom_available() && duke_available()) {   /* 1 Dec: two shooters side by side */
            pet_button(12, 780, 342, 130, "Doom", "Á hlið, takkar upp", COL(200, 60, 50), 0);
            pet_button(366, 780, 342, 130, "Duke 3D", "Á hlið, takkar upp", COL(220, 150, 30), 0);
        } else if (doom_available()) pet_button(12, 780, 696, 130, "Spila Doom", "Snúðu símanum á hlið (takkar upp)", COL(200, 60, 50), 0);
        else if (duke_available()) pet_button(12, 780, 696, 130, "Duke Nukem 3D", "Snúðu símanum á hlið (takkar upp)", COL(220, 150, 30), 0);
        if (cpc_available()) pet_button(12, 930, 696, 130, "Amstrad CPC", "Leikir í /data/play/cpc/games", COL(70, 140, 90), 0);
        if (game_msg && now_ms() < game_msg_until) text_fit(24, 340, game_msg, 2, 672, COL(200, 60, 50), bg);
    } else if (pet_sub == 7) {           /* Amstrad CPC: list of game files */
        text_fit(24, 30, "Amstrad CPC", 4, 672, COL(70, 140, 90), bg);
        if (!cpc_n) { text_fit(24, 140, "Engir leikir.", 3, 672, ink, bg);
                      text_fit(24, 200, "Settu .dsk-skrár í /data/play/cpc/games/", 2, 672, soft, bg); }
        for (int i = 0; i < cpc_n; i++) {
            char nm[96]; snprintf(nm, sizeof nm, "%.90s", cpc_names[i]); char *dot = strrchr(nm, '.'); if (dot) *dot = 0;
            pet_button(12, 110 + i * 120, 696, 108, nm, "", COL(70, 140, 90), 0);
        }
        if (game_msg && now_ms() < game_msg_until) text_fit(24, 1040, game_msg, 2, 672, COL(200, 60, 50), bg);
    } else if (pet_sub == 5) {           /* Bað: how I keep the network clean and safe */
        text_fit(24, 30, "Bað", 4, 672, COL(70, 170, 240), bg);
        text_fit(24, 140, "Ég passa netið ykkar.", 3, 672, ink, bg);
        FILE *fp = fopen("/run/tiles4.txt", "r"); char t[256], ads[96] = ""; int k = 0;
        while (fp && fgets(t, sizeof t, fp)) { if (++k == 3) { t[strcspn(t, "\r\n")] = 0; char *b = strrchr(t, '|'); if (b) snprintf(ads, sizeof ads, "%s", b + 1); } }
        if (fp) fclose(fp);
        int y = 220, cams = cams_found(); char v[16];
        if (ads[0]) { snprintf(l, sizeof l, "Auglýsingar stöðvaðar: %s", ads); text_fit(24, y, l, 2, 672, ink, bg); y += 50; }
        if (cams) snprintf(l, sizeof l, "Ég sé %d %s á netinu.", cams, cams == 1 ? "myndavél" : "myndavélar"); else snprintf(l, sizeof l, "Ég sé engar myndavélar á netinu.");
        text_fit(24, y, l, 2, 672, cams ? COL(190, 120, 30) : COL(60, 140, 80), bg); y += 50;
        FILE *ip = fopen("/run/ids.count", "r"); int ids = 0; if (ip) { if (fscanf(ip, "%d", &ids) != 1) ids = 0; fclose(ip); }
        if (ids) snprintf(l, sizeof l, "Ég sá %d grunsamlegar tilraunir!", ids); else snprintf(l, sizeof l, "Enginn hefur reynt að brjótast inn.");
        text_fit(24, y, l, 2, 672, ids ? COL(190, 60, 60) : COL(60, 140, 80), bg); y += 50;
        if (env_get("CLIENTS", v, sizeof v)) { if (atoi(v) == 1) snprintf(l, sizeof l, "1 tæki er tengt við mig."); else snprintf(l, sizeof l, "%s tæki eru tengd við mig.", v); text_fit(24, y, l, 2, 672, ink, bg); }
        {   /* 8 Dec (owner): memory and storage moved here from the old home screen; a tap shows what uses them */
            static const char *nm[2] = { "Vinnsluminni", "Geymsla" }, *kp[2] = { "RAM", "DISK" }, *ku[2] = { "RAM_MB", "DISK_MB" }, *kt[2] = { "RAM_TOT", "DISK_TOT" };
            for (int i = 0; i < 2; i++) {
                char pc[8] = "", us[12] = "", to[12] = ""; int by = 470 + i * 120;
                if (!env_get(kp[i], pc, sizeof pc) || !pc[0]) continue;
                env_get(ku[i], us, sizeof us); env_get(kt[i], to, sizeof to);
                int p = atoi(pc); if (p < 0) p = 0; if (p > 100) p = 100;
                snprintf(l, sizeof l, "%s %d %%", nm[i], p); text_fit(24, by, l, 2, 400, ink, bg);
                if (us[0] && to[0]) { snprintf(l, sizeof l, "%s/%s MB  >", us, to); int w = text_w(l, 2); text_fit(696 - w, by, l, 2, 300, soft, bg); }
                uint32_t c = p >= 90 ? COL(200, 60, 60) : p >= 75 ? COL(210, 140, 40) : COL(60, 150, 90);
                rect(24, by + 44, 672, 18, COL(225, 215, 200)); rect(24, by + 44, 672 * p / 100, 18, c);
            }
        }
        pet_button(12, 740, 696, 150, "Sjá nánar", "Tæki, myndavélar og vaktir", COL(70, 170, 240), 0);
    } else {
        text_fit(24, 30, "Sofa", 4, 672, COL(90, 90, 170), bg);
        long up = 0; FILE *fp = fopen("/proc/uptime", "r"); if (fp) { double d; if (fscanf(fp, "%lf", &d) == 1) up = (long)d; fclose(fp); }
        snprintf(l, sizeof l, "Vakandi í %ld d. %ld klst. %ld mín.", up / 86400, up % 86400 / 3600, up % 3600 / 60); text_fit(24, 140, l, 3, 672, ink, bg);
        time_t bt = time(NULL) - up; struct tm *u = gmtime(&bt);
        snprintf(l, sizeof l, "Ræstur %02d.%02d. kl. %02d:%02d (UTC)", u->tm_mday, u->tm_mon + 1, u->tm_hour, u->tm_min); text_fit(24, 200, l, 2, 672, soft, bg);
        text_fit(24, 280, "Skjárinn sefur á nóttunni (00:30-07:00)", 2, 672, soft, bg);
        text_fit(24, 316, "og eftir 25 mín. án snertingar.", 2, 672, soft, bg);
        char la[64] = ""; read_str("/proc/loadavg", la, sizeof la);
        snprintf(l, sizeof l, "Álag síðustu 1, 5, 15 mín.: %.14s", la); text_fit(24, 390, l, 2, 672, soft, bg);
        pet_button(12, 520, 696, 150, "Fara í náttborðsham núna", "Dauf klukka fyrir nóttina", COL(90, 90, 170), 0);
        pet_button(12, 700, 696, 150, "Kerfi og uppfærslur", "Útgáfur, leita að uppfærslum", COL(70, 170, 240), 0);
        if (dream_available()) {   /* Draumahamur: Beinir sleeps on the nightstand; the small button switches the auto-start (2 min idle on the charger) */
            pet_button(12, 880, 480, 150, "Draumahamur", "Beinir sefur · lítil orka", COL(70, 70, 150), 0);
            pet_button(508, 880, 200, 150, "Sjálfvirkt", dream_auto_on() ? "Á" : "Af", dream_auto_on() ? COL(60, 140, 80) : COL(150, 140, 160), 0);
            if (game_msg && now_ms() < game_msg_until) text_fit(24, 1040, game_msg, 2, 672, COL(200, 60, 50), bg);
        }
    }
    pet_button(12, 1080, 696, 130, "Til baka", "", PET_BACK, 0);
}

static void pet_tap(int x, int y) {
    if (mode == M_BEINIR_PAGE) {
        if (y >= 1080 && (pet_sub == 3 || pet_sub == 6) && how_npg > 1 && x >= 360) how_pg = (how_pg + 1) % how_npg;
        else if (y >= 1080 && pet_sub == 7) { pet_sub = 4; }
        else if (y >= 1080) { mode = M_BEINIR; full_armed = 0; }
        else if (pet_sub == 7) { int i = (y - 110) / 120; if (y >= 110 && i < cpc_n && (y - 110) % 120 < 108) launch_cpc(i); }
        else if (pet_sub == 4 && y >= 480 && y < 610) { if (system("(/bin/sh /etc/wifi-net.sh scan >/dev/null 2>&1 &)") == -1) {} mode = M_WIFI; pet_return = 1; }
        else if (pet_sub == 4 && y >= 630 && y < 760) { mode = M_BT; forget_armed = 0; }
        else if (pet_sub == 4 && y >= 780 && y < 910 && doom_available() && duke_available()) { if (x < 360) launch_doom(); else launch_duke(); }
        else if (pet_sub == 4 && y >= 780 && y < 910 && doom_available()) { launch_doom(); }
        else if (pet_sub == 4 && y >= 780 && y < 910 && duke_available()) { launch_duke(); }
        else if (pet_sub == 4 && y >= 930 && y < 1060 && cpc_available()) { cpc_scan(); pet_sub = 7; }
        else if (pet_sub == 5 && y >= 460 && y < 700) {   /* memory / storage -> what uses them (sysdetail.sh) */
            int disk = y >= 580;
            if (system(disk ? "(/bin/sh /etc/sysdetail.sh disk >/dev/null 2>&1 &)" : "/bin/sh /etc/sysdetail.sh mem >/dev/null 2>&1") == -1) {}
            mode = M_HOME; page = 0; detail = disk ? 8 : 7; pet_return = 1; }
        else if (pet_sub == 5 && y >= 740 && y < 890) { mode = M_HOME; page = 0; detail = 3; pet_return = 1; }
        else if (pet_sub == 2 && y >= 520 && y < 670) { enter_night(); return; }
        else if (pet_sub == 2 && y >= 700 && y < 850) { mode = M_ABOUT; }
        else if (pet_sub == 2 && y >= 880 && y < 1030 && dream_available()) { if (x < 500) launch_dream(); else dream_auto_toggle(); }

        else if (pet_sub == 1 && y >= 600 && y < 730) {
            if (access("/etc/charge-full", F_OK) == 0) { unlink("/etc/charge-full"); }
            else { FILE *fp = fopen("/etc/charge-full", "w"); if (fp) fclose(fp); full_armed = 0;   /* 8 Dec (Neon): one tap: harmless, undone with one tap */
                if (system("(/bin/sh /etc/ev.sh 'Hleðsla: hleð í 100 % fyrir ferð' &)") == -1) {} }
        }
        redraw_flag = 1; return;
    }
    if (y >= 972 && y < 1048) { mode = M_BEINIR_PAGE; how_pg = 0; if (x < 360) { pet_sub = 3; how_file = "/etc/hvernig.txt"; } else { pet_sub = 6; how_file = "/etc/hjalp.txt"; } }
    else if (y >= 1060 && y < 1210) {
        int i = (x - 12) / 177; if (i < 0) i = 0; if (i > 3) i = 3;
        if (i == 0) { mode = M_BEINIR_PAGE; pet_sub = 1; }
        else if (i == 1) { mode = M_BEINIR_PAGE; pet_sub = 4; }
        else if (i == 2) { mode = M_BEINIR_PAGE; pet_sub = 5; }
        else { mode = M_BEINIR_PAGE; pet_sub = 2; }
    } else if (y < 780) { pet_heart_until = now_ms() + 1200; pet_quip_until = now_ms() + 2500; pet_quip = (int)(now_ms() / 7) % 8; }   /* a pat: jump, heart, quip */
    redraw_flag = 1;
}

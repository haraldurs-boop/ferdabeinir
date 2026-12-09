/*
 * pet.h (included by fbtext.c): "Beinir", a small pixel creature that shows how the router feels.
 * Opened via the Beinir dock icon or three presses of volume down; closed via "<- Heim" or 3x volume down.
 * M_BEINIR = the creature, M_BEINIR_PAGE = its sub-pages.
 * Mood comes from the same numbers as the dashboard: network state, battery, temperatures, memory,
 * storage and Netöryggi findings. It wanders slowly, bobs, blinks, looks where it walks, and jumps with a heart when touched.
 * Buttons: Matur (battery and expected runtime, "charge for a trip"), Leika (network list),
 *          Bað (Netöryggi), Sofa (uptime).
 */
#define PET_W 16
#define PET_H 16
#define PET_PX 14
/* palette letters: . transparent, K outline, B body, L belly, W eye white, P pupil, C cheek,
 * M mouth, A sprout, G sprout leaf, T tear, F flower petal, Y flower centre */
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
static int pet_score, pet_level, pet_x = 248, pet_dir = 1, pet_jump;
static long long pet_t0, pet_heart_until, pet_last_mood;
static char pet_reason[3][64]; static int pet_nreason;
static int pet_sub;          /* mode 8: 1 = Matur, 2 = Sofa, 3 = Hvernig virka ég? */
static int how_pg;           /* page of /etc/hvernig.txt (pages split by a line "---") */
static int how_npg = 1;
static const char *how_file = "/etc/hvernig.txt";   /* pet_sub 3: "Hvernig virka ég?"; pet_sub 6: "Hvað geri ég ef…?" */

static long long full_armed;

static uint32_t col_scale(uint32_t c, int pct) {
    uint32_t o = 0;
    for (int sh = 0; sh < 32; sh += 8) {
        int v0 = ((c >> sh) & 255) * pct / 100;
        if (v0 > 255) v0 = 255;
        o |= (uint32_t)v0 << sh;
    }
    return o;
}
static uint32_t col_tint(uint32_t c, int white_pct) {
    uint32_t o = 0;
    for (int sh = 0; sh < 32; sh += 8) {
        int v0 = (((c >> sh) & 255) * (100 - white_pct) + 255 * white_pct) / 100;
        if (v0 > 255) v0 = 255;
        o |= (uint32_t)v0 << sh;
    }
    return o;
}

static uint32_t pet_col_ex(char c, int lvl, int happy) {
    switch (c) {
    case 'K': return COL(40, 30, 60);
    case 'B': return lvl >= 3 ? COL(102, 222, 190) : lvl == 2 ? COL(136, 202, 182) : lvl == 1 ? COL(150, 170, 170) : COL(140, 150, 175);
    case 'L': return COL(238, 252, 228);
    case 'W': return COL(255, 255, 255);
    case 'P': return COL(30, 28, 44);
    case 'C': return happy ? COL(255, 105, 148) : lvl >= 2 ? COL(255, 140, 170) : COL(200, 160, 175);
    case 'M': return COL(155, 42, 64);
    case 'A': return COL(120, 90, 50);
    case 'G': return lvl >= 2 ? COL(82, 198, 66) : COL(150, 150, 80);
    case 'T': return COL(105, 182, 255);
    case 'F': return COL(255, 132, 172);
    case 'Y': return COL(255, 220, 65);
    }
    return 0;
}
static uint32_t pet_col(char c, int lvl) { return pet_col_ex(c, lvl, 0); }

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

/* Expressive pixel sprite at any pixel scale `px`:
 * dir: -1 looks left, +1 looks right; happy: ^ ^ eyes & rosy blush; step: 0 still, 1 left foot up, 2 right foot up;
 * bloom: sprout flower when thriving; hot: sweat drop on temple. */
static void pet_sprite_ex(int ox, int oy, int px, int lvl, int blink, int happy, int dir, int step, int bloom, int hot) {
    for (int r = 0; r < PET_H; r++) {
        for (int c = 0; c < PET_W; c++) {
            char ch = pet_base[r][c];
            if (happy && (r == 7 || r == 8) && ((c >= 3 && c <= 5) || (c >= 10 && c <= 12))) {
                int arch = (r == 7 && (c == 4 || c == 11)) || (r == 8 && (c == 3 || c == 5 || c == 10 || c == 12));
                ch = arch ? 'K' : 'B';
            } else if (blink && (r == 7 || r == 8) && (ch == 'W' || ch == 'P')) {
                ch = (r == 8) ? 'K' : 'B';
            } else if (!blink && !happy && dir < 0 && r == 8) {
                if (c == 4 || c == 10) ch = 'P';
                else if (c == 5 || c == 11) ch = 'W';
            }
            /* mouth: rows 10-11, columns 5-10 */
            if (r == 10 || r == 11) {
                int m = 0;
                if (lvl == 3 || happy) m = (r == 10 && (c == 5 || c == 10)) || (r == 11 && c >= 6 && c <= 9);
                else if (lvl == 2) m = (r == 10 && (c == 6 || c == 9)) || (r == 11 && (c == 7 || c == 8));
                else if (lvl == 1) m = r == 10 && c >= 6 && c <= 9;
                else m = (r == 10 && (c == 7 || c == 8)) || (r == 11 && (c == 6 || c == 9));
                if (m) ch = 'M';
            }
            if (lvl == 0 && r == 9 && c == 4 && !blink && !happy) ch = 'T';
            if (hot && ((r == 5 && c == 13) || (r == 6 && c == 13))) ch = 'T';
            if (ch == '.') continue;
            int dy = 0;
            if (r == 15 && step == 1 && c <= 6) dy = -px / 3;
            else if (r == 15 && step == 2 && c >= 9) dy = -px / 3;
            rect(ox + c * px, oy + r * px + dy, px, px, pet_col_ex(ch, lvl, happy));
        }
    }
    if (bloom) {   /* tiny sprout blossom when thriving (score >= 95) */
        int bx = ox + 7 * px, by = oy - px;
        rect(bx, by, px, px, pet_col_ex('Y', lvl, 0));
        rect(bx - px, by, px, px, pet_col_ex('F', lvl, 0));
        rect(bx + px, by, px, px, pet_col_ex('F', lvl, 0));
        rect(bx, by - px, px, px, pet_col_ex('F', lvl, 0));
    }
}

/* 30 Nov: Beinir as the bottom-bar icon, happy, 4 px per pixel, centred */
static void pet_icon(int cx, int cy) {
    const int px = 4;
    pet_sprite_ex(cx - PET_W * px / 2, cy - PET_H * px / 2, px, 3, 0, 0, 1, 0, 0, 0);
}

static void pet_heart(int x, int y, int s, uint32_t col) {
    static const char *h[6] = { ".XX.XX.", "XXXXXXX", "XXXXXXX", ".XXXXX.", "..XXX..", "...X..." };
    for (int r = 0; r < 6; r++) for (int c = 0; c < 7; c++) if (h[r][c] == 'X') rect(x + c * s, y + r * s, s, s, col);
}

static void pet_cloud(int cx, int cy, float sc, uint32_t col) {
    uint32_t sh = col_scale(col, 90);
    rrect(cx - (int)(74 * sc), cy + (int)(10 * sc), (int)(148 * sc), (int)(36 * sc), (int)(18 * sc), sh, 0, 0);
    rrect(cx - (int)(74 * sc), cy + (int)(6 * sc), (int)(148 * sc), (int)(36 * sc), (int)(18 * sc), col, 0, 0);
    circle_aaf((float)cx - 38 * sc, (float)cy + 12 * sc, 24 * sc, col);
    circle_aaf((float)cx - 6 * sc, (float)cy - 2 * sc, 32 * sc, col);
    circle_aaf((float)cx + 32 * sc, (float)cy + 8 * sc, 26 * sc, col);
}

static void pet_flower(int fx, int fy, uint32_t petal) {
    line_aa((float)fx, (float)fy + 4, (float)fx + 2, (float)fy + 22, 3.0f, COL(58, 138, 58));
    circle_aaf((float)fx - 5.5f, (float)fy, 4.8f, petal);
    circle_aaf((float)fx + 5.5f, (float)fy, 4.8f, petal);
    circle_aaf((float)fx, (float)fy - 5.5f, 4.8f, petal);
    circle_aaf((float)fx, (float)fy + 5.5f, 4.8f, petal);
    circle_aaf((float)fx, (float)fy, 3.6f, COL(255, 222, 75));
}

/* Toy-style tactile icon on the 4 main Beinir menu tiles */
static void pet_tile_icon(int kind, int cx, int cy) {
    uint32_t w = COL(255, 255, 255);
    if (kind == 0) {   /* Matur: rounded mini battery with warm energy heart/bolt */
        rrect(cx - 20, cy - 11, 36, 22, 6, col_scale(COL(248, 138, 54), 78), w, 2);
        rrect(cx + 16, cy - 5, 4, 10, 2, w, 0, 0);
        rrect(cx - 15, cy - 6, 18, 12, 3, w, 0, 0);
    } else if (kind == 1) {   /* Leika: playful Wi-Fi / radio sparkle */
        dot_aa(cx - 4, cy + 6, 8, w);
        ring_aa((float)cx, (float)cy + 10, 14.0f, 14.0f, 2.5f, w);
        rect(cx - 22, cy + 10, 44, 18, COL(148, 98, 232));   /* keep upper arcs only */
        dot_aa(cx - 4, cy + 6, 8, w);
    } else if (kind == 2) {   /* Bað: floating soap bubbles */
        ring_aa((float)cx - 6, (float)cy + 2, 11.0f, 11.0f, 2.2f, w);
        dot_aa(cx - 11, cy - 4, 3, w);
        ring_aa((float)cx + 11, (float)cy - 6, 6.5f, 6.5f, 2.0f, w);
        dot_aa(cx + 6, cy + 7, 5, w);
    } else {                  /* Sofa: crescent moon + tiny star */
        circle_aa(cx - 2, cy, 13, w);
        circle_aa(cx + 5, cy - 4, 11, COL(86, 86, 168));
        dot_aa(cx + 12, cy - 10, 4, COL(255, 235, 140));
    }
}

/* Beinir's tactile 3D cushion button (used across Beinir's main screen and sub-pages) */
#define PET_BACK COL(122, 102, 144)
static void pet_button(int x, int y, int w, int h, const char *label, const char *sub, uint32_t c, int armed) {
    uint32_t f = armed ? COL(232, 168, 56) : c, t = armed ? COL(40, 30, 60) : COL(255, 255, 255);
    uint32_t lip = col_scale(f, 68), hi = col_tint(f, 18);
    int r = h >= 100 ? 20 : 16, lip_h = h >= 100 ? 7 : 5;
    rrect(x + 2, y + 6, w, h, r, COL(226, 214, 196), 0, 0);              /* warm ground shadow */
    rrect(x, y, w, h, r, lip, COL(46, 34, 68), 2);                       /* 3D darker bottom lip */
    rrect(x + 2, y + 2, w - 4, h - lip_h - 2, r - 2, f, 0, 0);           /* main cushion face */
    if (w > 48) rrect(x + 14, y + 5, w - 28, 4, 2, hi, 0, 0);            /* subtle top highlight */
    int sc = text_w(label, 3) <= w - 24 ? 3 : 2;
    text_bold = 1; int tw = text_w(label, sc); if (tw > w - 16) tw = w - 16;
    int cy = y + (h - lip_h) / 2;
    int ty = sub && sub[0] ? cy - 8 * sc - 15 : cy - 8 * sc;
    text_fit(x + (w - tw) / 2, ty, label, sc, w - 16, t, f); text_bold = 0;
    if (sub && sub[0]) { int sw = text_w(sub, 2); if (sw > w - 16) sw = w - 16; text_fit(x + (w - sw) / 2, ty + 16 * sc + 4, sub, 2, w - 16, t, f); }
}

static void draw_pet(void) {
    long long t = now_ms();
    if (!pet_t0) pet_t0 = t;
    if (t - pet_last_mood > 5000) { pet_mood(); pet_last_mood = t; }
    int lvl = pet_level;
    /* sky: the real local weather when we have it (weather.sh, < 3 h old), else Beinir's mood */
    int wx = -1, wday = 1; char wcity[48] = ""; float wtemp = 0;
    { FILE *wf = fopen("/run/weather.txt", "r"); long wt = 0; int code = 0;
      if (wf) { if (fscanf(wf, "%ld %d %d %f %47[^\n]", &wt, &code, &wday, &wtemp, wcity) >= 4 && time(NULL) - wt < 3 * 3600)
                    wx = code <= 1 ? 0 : code == 2 ? 1 : code == 3 ? 2 : code <= 48 ? 3 : code <= 67 || (code >= 80 && code <= 82) ? 4 : code <= 86 ? 5 : 6;
                fclose(wf); } }
    int c1[3], c2[3];
    #define SET(a, r, g, b) do { a[0] = r; a[1] = g; a[2] = b; } while (0)
    if (wx < 0) { if (lvl >= 2) { SET(c1, 95, 178, 252); SET(c2, 198, 234, 205); } else if (lvl == 1) { SET(c1, 146, 168, 202); SET(c2, 200, 214, 205); } else { SET(c1, 108, 114, 136); SET(c2, 152, 158, 168); } }
    else if (!wday && wx <= 1) { SET(c1, 18, 22, 64); SET(c2, 58, 56, 114); }                  /* clear night */
    else if (!wday) { SET(c1, 34, 40, 62); SET(c2, 74, 80, 102); }                               /* overcast night */
    else if (wx == 0) { SET(c1, 46, 128, 236); SET(c2, 158, 212, 255); }
    else if (wx == 1) { SET(c1, 88, 152, 228); SET(c2, 182, 214, 244); }
    else if (wx == 2 || wx == 3) { SET(c1, 138, 150, 166); SET(c2, 196, 202, 208); }
    else if (wx == 5) { SET(c1, 148, 166, 198); SET(c2, 218, 228, 242); }
    else { SET(c1, 78, 90, 112); SET(c2, 130, 142, 158); }                                        /* rain, storm */
    #undef SET
    #define SKY(y) COL(c1[0] + (c2[0] - c1[0]) * (y) / 760, c1[1] + (c2[1] - c1[1]) * (y) / 760, c1[2] + (c2[2] - c1[2]) * (y) / 760)
    for (int y = 0; y < 740; y += 2) rect(0, y, 720, 2, SKY(y));
    int storm_flash = wx == 6 && (t / 100) % 70 == 0;
    if (storm_flash) rect(0, 0, 720, 740, COL(235, 235, 255));

    /* sun, moon, stars, fluffy clouds and precipitation */
    int show_sun = (wx < 0 && lvl >= 2) || (wx >= 0 && wday && wx <= 1);
    if (show_sun) {
        int sx = 602, sy = 152;
        circle_aa(sx, sy, 54, COL(255, 230, 118));
        for (int a = 0; a < 8; a++) {
            float ang = a * 0.785398f + (float)((t / 250) % 628) * 0.01f;
            line_aa(sx + cosf(ang) * 46.0f, sy + sinf(ang) * 46.0f, sx + cosf(ang) * 60.0f, sy + sinf(ang) * 60.0f, 4.5f, COL(255, 218, 72));
        }
        circle_aa(sx, sy, 39, COL(255, 204, 48));
    }
    if (wx < 0 && lvl < 2) {
        uint32_t cc = lvl == 1 ? COL(238, 240, 248) : COL(162, 166, 180);
        pet_cloud(555, 136, 1.05f, cc);
        if (lvl == 0) for (int i = 0; i < 6; i++) { int dy = (int)((t / 60 + i * 37) % 120); line_aa(490.0f + i * 28, 188.0f + dy, 486.0f + i * 28, 206.0f + dy, 3.5f, COL(110, 162, 232)); }
    } else if (wx >= 0) {
        if (!wday && wx <= 1) {   /* smooth crescent moon and twinkling stars */
            for (int i = 0; i < 16; i++) {
                int sx = (i * 97) % 680 + 20, sy = (i * 53) % 280 + 96;
                if ((t / 400 + i) % 5) circle_aaf((float)sx, (float)sy, (i % 3 == 0) ? 2.6f : 1.8f, COL(252, 250, 220));
            }
            circle_aa(600, 148, 36, COL(246, 240, 204));
            circle_aa(616, 138, 30, SKY(140));
        }
        if (wx >= 1) {            /* drifting fluffy clouds */
            uint32_t cc = wx == 1 ? COL(248, 250, 255) : wday ? COL(218, 222, 230) : COL(96, 102, 124);
            for (int k = 0; k < (wx == 1 ? 1 : 3); k++) {
                int cx = (int)((t / 80 + k * 280) % 940) - 110, cy = 112 + k * 68;
                pet_cloud(cx, cy, k == 1 ? 0.85f : 1.0f, cc);
            }
        }
        if (wx == 3) for (int k = 0; k < 4; k++) rrect(24, 330 + k * 88, 672, 24, 12, COL(222, 225, 230), 0, 0);
        if (wx == 4 || wx == 6) for (int i = 0; i < 24; i++) { int dx = (i * 31) % 700 + 10, dy = (int)((t / 30 + i * 47) % 640); line_aa((float)dx, 70.0f + dy, (float)dx - 4.0f, 88.0f + dy, 3.0f, COL(148, 186, 238)); }
        if (wx == 5) for (int i = 0; i < 26; i++) { int dx = (i * 29 + (int)(t / 200 % 20)) % 700 + 10, dy = (int)((t / 60 + i * 41) % 640); circle_aaf((float)dx, 70.0f + dy, 3.8f, COL(250, 252, 255)); }
    }

    /* rolling hills and meadow with wildflowers */
    int snowy = (wx == 5), sunny_meadow = (wx < 0 ? lvl >= 2 : wday);
    uint32_t hill_back = snowy ? COL(186, 206, 204) : sunny_meadow ? COL(88, 174, 74) : COL(68, 106, 70);
    uint32_t meadow = snowy ? COL(206, 224, 220) : sunny_meadow ? COL(112, 202, 88) : COL(88, 130, 88);
    ellipse_aa(530.0f, 718.0f, 360.0f, 54.0f, hill_back);
    ellipse_aa(195.0f, 722.0f, 340.0f, 52.0f, meadow);
    rect(0, 704, 720, 76, meadow);
    rect(0, 774, 720, 6, col_scale(meadow, 82));
    {
        static const int fx[7] = { 46, 128, 238, 356, 474, 592, 668 };
        static const int fy[7] = { 722, 742, 718, 746, 724, 740, 718 };
        for (int i = 0; i < 7; i++) {
            uint32_t fc = i % 3 == 0 ? COL(255, 122, 164) : i % 3 == 1 ? COL(255, 232, 92) : COL(186, 134, 255);
            pet_flower(fx[i], fy[i], snowy ? COL(238, 245, 255) : fc);
        }
    }

    /* top bar: "<- Heim" touch pill, "Beinir" title (transparent over gradient), and rounded weather pill */
    {
        uint32_t sky = SKY(36);
        uint32_t ink = (!wday && wx >= 0) || storm_flash ? COL(242, 242, 252) : COL(44, 32, 68);
        rrect(14, 28, 118, 46, 23, COL(255, 250, 240), COL(60, 40, 90), 2);
        draw_chevron(33, 51, 7, -1, COL(60, 40, 90));
        text_bold = 1; text_trans(46, 35, "Heim", 2, 82, COL(60, 40, 90)); text_bold = 0;
        text_trans(144, 20, "Beinir", 4, 200, ink);
        if (wx >= 0) {
            static const char *wn[7] = { "Heiðskírt", "Léttskýjað", "Skýjað", "Þoka", "Rigning", "Snjókoma", "Þrumuveður" };
            char wl[96]; snprintf(wl, sizeof wl, "%s · %.0f °C · %s", strcmp(wcity, "Reykjavik") ? wcity : "Reykjavík", wtemp, wn[wx]);
            int w = text_w(wl, 2); if (w > 376) w = 376;
            int px0 = 706 - (w + 26);
            rrect(px0 + 2, 33, w + 26, 44, 22, col_scale(sky, 78), 0, 0);
            rrect(px0, 30, w + 26, 44, 22, COL(255, 252, 246), COL(60, 40, 90), 2);
            text_trans(px0 + 13, 35, wl, 2, 376, COL(44, 32, 68));
        }
    }
    #undef SKY

    /* wander slowly and bob; blink now and then; jump when touched */
    int moving = 0;
    if (!(t / 100 % 3)) { pet_x += pet_dir * 2; if (pet_x > 470) pet_dir = -1; if (pet_x < 20) pet_dir = 1; moving = 1; }
    (void)moving;
    int bob = (int)((t / 120) % 16); bob = bob < 8 ? bob : 16 - bob;
    int happy = pet_heart_until > t;
    int jump = 0;
    if (happy) { long long d = pet_heart_until - t; jump = (int)(d > 800 ? (1200 - d) / 6 : d / 8); if (jump > 70) jump = 70; }
    int blink = !happy && ((t / 100) % 40 == 0);
    int step = happy ? 0 : (int)((t / 240) % 4);
    step = (step == 1) ? 1 : (step == 3) ? 2 : 0;
    int hot = 0;
    { char tb[8] = "", tc[8] = "";
      if ((env_get("TEMP_BATT", tb, sizeof tb) && atoi(tb) >= 40) || (env_get("TEMP_CPU", tc, sizeof tc) && atoi(tc) >= 70)) hot = 1; }
    int oy = 460 - 4 * bob / 2 - jump;

    /* oval ground shadow that shrinks as Beinir jumps */
    float sh_rx = 80.0f - (float)jump * 0.42f, sh_ry = 11.0f - (float)jump * 0.06f;
    ellipse_aa((float)(pet_x + 8 * PET_PX), 700.0f, sh_rx, sh_ry, col_scale(meadow, 64));

    pet_sprite_ex(pet_x, oy, PET_PX, lvl, blink, happy, pet_dir, step, pet_score >= 95, hot);

    /* accessories (v3.2 3.4): what the router is doing, and the weather */
    #define PX(c) (pet_x + (c) * PET_PX)
    #define PY(r) (oy + (r) * PET_PX)
    if (access("/etc/vpn-on", F_OK) == 0 && !vpn_error()) {          /* VPN works: cool sunglasses */
        uint32_t g = COL(20, 20, 30);
        rrect(PX(3), PY(7), 4 * PET_PX, 2 * PET_PX, 6, g, 0, 0);
        rrect(PX(9), PY(7), 4 * PET_PX, 2 * PET_PX, 6, g, 0, 0);
        rect(PX(7), PY(7) + 4, 2 * PET_PX, PET_PX / 2, g);
        rrect(PX(3) + 6, PY(7) + 5, 14, 6, 3, COL(120, 165, 230), 0, 0);
        rrect(PX(9) + 6, PY(7) + 5, 14, 6, 3, COL(120, 165, 230), 0, 0);
    }
    if (access("/run/netvakt.hosts", F_OK) == 0) {                   /* security scan running: smooth magnifying glass */
        float mx = (float)(PX(15) + 24), my = (float)(PY(5) + 24);
        line_aa(mx + 16.0f, my + 16.0f, mx + 44.0f, my + 44.0f, 9.0f, COL(122, 80, 42));
        circle_aa((int)mx, (int)my, 23, COL(202, 234, 255));
        ring_aa(mx, my, 24.0f, 24.0f, 5.0f, COL(60, 48, 40));
    }
    { char st[24] = ""; char pp[160]; snprintf(pp, sizeof pp, "%s/status", ps_dir); read_str(pp, st, sizeof st);
      if (!strcmp(st, "Charging") && (t / 400) % 2) {                 /* charging: spark by the sprout */
          uint32_t y = COL(255, 220, 40); int sx = PX(10), sy = PY(0);
          line_aa((float)sx + 20, (float)sy, (float)sx + 6, (float)sy + 26, 6.0f, y);
          line_aa((float)sx + 6, (float)sy + 26, (float)sx + 22, (float)sy + 26, 6.0f, y);
          line_aa((float)sx + 22, (float)sy + 26, (float)sx + 8, (float)sy + 52, 6.0f, y); } }
    if (wx == 4 || wx == 6) {                                         /* rain: smooth rounded umbrella canopy */
        uint32_t u = COL(232, 62, 94); int cx = PX(8), top = PY(0) - 56;
        line_aa((float)cx, (float)(top + 8), (float)cx, (float)PY(3), 5.0f, COL(82, 60, 50));
        for (int dy = 0; dy <= 44; dy++) {
            float ny = (float)(44 - dy) / 44.0f;
            int hw = (int)(116.0f * sqrtf(1.0f - ny * ny) + 0.5f);
            rrect(cx - hw, top + dy, 2 * hw, 3, 1, u, 0, 0);
        }
    }
    #undef PX
    #undef PY
    if (wx == 5) {                                                    /* snow: striped cosy scarf */
        int sx = pet_x + 2 * PET_PX, sy = oy + 13 * PET_PX;
        uint32_t r = COL(206, 44, 56);
        rrect(sx, sy, 12 * PET_PX, PET_PX + 2, 6, r, 0, 0);
        rrect(pet_x + 10 * PET_PX, sy + PET_PX - 2, 2 * PET_PX, 3 * PET_PX, 6, r, 0, 0);
        for (int k = 0; k < 5; k++) rect(sx + 10 + k * 2 * PET_PX, sy, PET_PX / 2, PET_PX + 2, COL(250, 250, 252));
    }

    if (pet_quip_until > t) {                                         /* a pat: true rounded speech bubble with pointer */
        const char *q = pet_quip_now(pet_quip);
        int w = text_w(q, 2); if (w > 632) w = 632;
        int bw = w + 36, bx = 360 - bw / 2, by = 104, bh = 54;
        int tx = pet_x + 8 * PET_PX;
        if (tx < bx + 30) tx = bx + 30;
        if (tx > bx + bw - 30) tx = bx + bw - 30;
        rrect(bx + 2, by + 4, bw, bh, 20, COL(90, 120, 160), 0, 0);
        rrect(bx, by, bw, bh, 20, COL(255, 255, 255), COL(44, 32, 68), 2);
        for (int dy = 0; dy < 14; dy++) {
            int hw = (14 - dy) * 9 / 14;
            rect(tx - hw, by + bh - 2 + dy, 2 * hw + 1, 1, COL(255, 255, 255));
        }
        line_aa((float)(tx - 9), (float)(by + bh - 1), (float)tx, (float)(by + bh + 12), 2.2f, COL(44, 32, 68));
        line_aa((float)(tx + 9), (float)(by + bh - 1), (float)tx, (float)(by + bh + 12), 2.2f, COL(44, 32, 68));
        text_fit(bx + 18, by + 11, q, 2, 632, COL(44, 32, 68), COL(255, 255, 255));
    }
    if (happy) pet_heart(pet_x + 150, oy - 60, 8, COL(255, 70, 110));
    else if (lvl == 3) { int hy = (int)((t / 40) % 200); pet_heart(pet_x + 200, oy - hy / 2, 5, COL(255, 120, 160)); }

    /* warm cream dashboard below the meadow */
    uint32_t cream = COL(255, 248, 235), card_w = COL(255, 253, 248);
    rect(0, 780, 720, 500, cream);
    rrect(12, 788, 696, 170, 18, card_w, COL(232, 218, 196), 2);
    const char *mood = lvl == 3 ? "Beinir er í essinu sínu!" : lvl == 2 ? "Beinir hefur það fínt" : lvl == 1 ? "Beinir er hálf daufur" : "Beinir líður illa";
    text_bold = 1; text_fit(28, 800, mood, 3, 500, COL(60, 40, 90), card_w); text_bold = 0;

    /* wellness score badge on the right of the mood card */
    {
        char sc[24]; snprintf(sc, sizeof sc, "%d / 100", pet_score);
        uint32_t sb = lvl >= 2 ? COL(222, 246, 228) : lvl == 1 ? COL(255, 238, 200) : COL(255, 222, 224);
        uint32_t sf = lvl >= 2 ? COL(44, 132, 68) : lvl == 1 ? COL(176, 108, 20) : COL(184, 52, 60);
        int sw = text_w(sc, 2) + 28;
        rrect(692 - sw, 804, sw, 40, 20, sb, sf, 1);
        text_bold = 1; text_fit(692 - sw + 14, 808, sc, 2, sw - 20, sf, sb); text_bold = 0;
    }

    {
        char ok[8] = "0"; env_get("NV_OK", ok, sizeof ok);
        /* Bugfix: only mention acknowledged suspicious devices when cameras were actually seen and approved */
        if (!pet_nreason && cams_found() > 0 && atoi(ok) > 0) {
            text_fit(28, 862, "Ég sá myndavél á netinu,", 2, 656, COL(60, 140, 80), card_w);
            text_fit(28, 898, "en þú sagðir mér að hafa ekki áhyggjur.", 2, 656, COL(60, 140, 80), card_w);
        } else if (!pet_nreason) {
            text_fit(28, 868, "Allt í góðu: net, rafhlaða og hiti.", 2, 656, COL(60, 140, 80), card_w);
        }
    }
    for (int i = 0; i < pet_nreason; i++) text_fit(28, 858 + i * 32, pet_reason[i], 2, 656, COL(190, 74, 86), card_w);

    /* two guide buttons (972..1048) */
    for (int b = 0; b < 2; b++) {
        int bx = 12 + b * 354;
        uint32_t gf = COL(255, 236, 202), glip = COL(222, 162, 62);
        rrect(bx + 2, 976, 342, 74, 16, COL(228, 216, 198), 0, 0);
        rrect(bx, 972, 342, 74, 16, glip, COL(196, 134, 36), 2);
        rrect(bx + 2, 974, 338, 65, 14, gf, 0, 0);
        const char *hl = b ? "Hvað ef…?" : "Hvernig virka ég?";
        text_bold = 1; int w = text_w(hl, 2);
        text_fit(bx + (342 - w) / 2, 991, hl, 2, 326, COL(60, 40, 90), gf); text_bold = 0;
    }

    /* four tactile toy menu tiles (1060..1210) */
    static const char *lab[4] = { "Matur", "Leika", "Bað", "Sofa" };
    static const char *sub[4] = { "Rafhlaða", "Wi-Fi net", "Öryggi", "Skjár" };
    uint32_t bc[4] = { COL(248, 138, 54), COL(148, 98, 232), COL(56, 162, 232), COL(86, 86, 168) };
    for (int i = 0; i < 4; i++) {
        int x = 12 + i * 177, y = 1060, w0 = 165, h0 = 152;
        uint32_t f = bc[i], lip = col_scale(f, 68), hi = col_tint(f, 20);
        rrect(x + 2, y + 6, w0, h0, 20, COL(226, 214, 196), 0, 0);
        rrect(x, y, w0, h0, 20, lip, COL(44, 32, 68), 2);
        rrect(x + 2, y + 2, w0 - 4, h0 - 9, 18, f, 0, 0);
        rrect(x + 16, y + 6, w0 - 32, 4, 2, hi, 0, 0);
        pet_tile_icon(i, x + w0 / 2, y + 32);
        text_bold = 1; int w = text_w(lab[i], 3);
        text_fit(x + (w0 - w) / 2, y + 58, lab[i], 3, 156, COL(255, 255, 255), f); text_bold = 0;
        w = text_w(sub[i], 2); if (w > 154) w = 154;
        text_fit(x + (w0 - w) / 2, y + 110, sub[i], 2, 154, COL(255, 255, 255), f);
    }
    {
        const char *ht = "Snertu Heim efst · eða 3× hljóðstyrk niður";
        int w = text_w(ht, 2);
        text_fit(360 - w / 2, 1232, ht, 2, 672, COL(146, 126, 148), cream);
    }
}

/* Mini Beinir companion badge in the top-right corner of Matur, Leika, Bað and Sofa */
static void draw_mini_beinir(int sub, uint32_t accent) {
    int cx = 644, cy = 66, px = 5;
    circle_aa(cx, cy, 52, col_tint(accent, 78));
    ring_aa((float)cx, (float)cy, 52.0f, 52.0f, 2.0f, col_tint(accent, 45));
    int ox = cx - PET_W * px / 2, oy = cy - PET_H * px / 2 + 2;
    int sleepy = (sub == 2), happy = (sub == 1 || sub == 4);
    pet_sprite_ex(ox, oy, px, pet_level >= 2 ? 3 : 2, sleepy, happy && !sleepy, -1, 0, pet_score >= 95, 0);
    if (sub == 1) {   /* Matur: warm little heart */
        pet_heart(ox + 68, oy - 6, 3, COL(255, 90, 120));
    } else if (sub == 5) {   /* Bað: floating soap bubbles */
        ring_aa((float)(ox - 4), (float)(oy + 12), 8.0f, 8.0f, 1.8f, COL(70, 170, 240));
        ring_aa((float)(ox + 78), (float)(oy + 4), 10.0f, 10.0f, 2.0f, COL(70, 170, 240));
        dot_aa(ox + 74, oy - 2, 3, COL(255, 255, 255));
        ring_aa((float)(ox + 70), (float)(oy + 28), 6.0f, 6.0f, 1.6f, COL(70, 170, 240));
    } else if (sub == 2) {   /* Sofa: sleepy z Z */
        text_bold = 1;
        text_trans(ox + 66, oy - 8, "z", 2, 24, COL(90, 90, 170));
        text_trans(ox + 78, oy - 22, "z", 1, 20, COL(120, 120, 190));
        text_bold = 0;
    }
}

/* "Hvernig virka ég?": /etc/hvernig.txt, "# " lines are headings, "---" starts a new page.
 * Word wrap by measured width; returns nothing, sets how_npg. */
static void how_text(int y0, int maxy, uint32_t ink, uint32_t hd, uint32_t bg) {
    FILE *fp = fopen(how_file, "r");
    if (!fp) { text_fit(32, y0, "Textinn fannst ekki", 2, 656, ink, bg); return; }
    char line[640]; int y = y0, pg = 0; const int W = 656;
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
                if (y < maxy) text_fit(32, y, out, sc, W, col, bg);
                y += lh; snprintf(out, sizeof out, "%s", w);
            } else snprintf(out, sizeof out, "%s", cand);
            nw++; w = strtok_r(NULL, " ", &save);
        }
        if (nw && y < maxy) { text_fit(32, y, out, sc, W, col, bg); y += lh; }
    }
    fclose(fp);
    how_npg = pg + 1;
}

static void draw_pet_page(void) {
    uint32_t bg = COL(255, 248, 235), card = COL(255, 253, 248), edge = COL(232, 218, 196);
    uint32_t ink = COL(60, 40, 90), soft = COL(120, 100, 140);
    rect(0, 0, 720, 1280, bg);
    char l[96];
    if (pet_sub == 1) {
        text_fit(24, 30, "Matur", 4, 520, COL(248, 138, 54), bg);
        draw_mini_beinir(1, COL(248, 138, 54));
        rrect(12, 128, 696, 444, 18, card, edge, 2);
        int cap = (int)ps_int("capacity", 0);
        long cur = ps_int("current_now", 0) / 1000;    /* mA, + = from battery (3.18) */
        if (g_mainline) cur = -cur;                     /* mainline ABI: negative = discharging */
        long full = ps_int("charge_full", ps_int("charge_full_design", 3125000)) / 1000;
        char st[24], pp[160]; snprintf(pp, sizeof pp, "%s/status", ps_dir); read_str(pp, st, sizeof st);
        snprintf(l, sizeof l, "Rafhlaða: %d %% af %ld mAh", cap, full); text_fit(32, 146, l, 3, 656, ink, card);
        const char *ss = !strcmp(st, "Charging") ? "Hleðst" : cur <= 5 ? "Gengur á hleðslutæki" : "Gengur á rafhlöðu";
        text_fit(32, 206, ss, 3, 656, soft, card);
        /* rounded battery gauge bar */
        { int p = cap < 0 ? 0 : cap > 100 ? 100 : cap;
          rrect(32, 266, 656, 18, 9, COL(236, 226, 210), 0, 0);
          if (p > 0) rrect(32, 266, 656 * p / 100, 18, 9, p < 20 ? COL(220, 70, 60) : COL(248, 138, 54), 0, 0); }
        long use = cur > 30 ? cur : 300;          /* on the charger: assume ~300 mA (measured with Wi-Fi + Ferdanet) */
        long mins = (long)cap * full / 100 * 60 / use;
        int meas_min = 0; { FILE *vf = fopen("/run/vitals.log", "r"); char vl[96]; long t0 = 0, t1 = 0; int c0 = -1, c1 = -1;
            while (vf && fgets(vl, sizeof vl, vf)) { long t; int a, b2, c, cp, on;
                if (sscanf(vl, "%ld %d %d %d %d %d", &t, &a, &b2, &c, &cp, &on) == 6) { if (on) { t0 = 0; c0 = -1; } else { if (!t0) { t0 = t; c0 = cp; } t1 = t; c1 = cp; } } }
            if (vf) fclose(vf);
            if (t0 && t1 - t0 >= 1200 && c0 - c1 >= 2) { double rate = (c0 - c1) * 3600.0 / (t1 - t0); mins = (long)(cap / rate * 60); meas_min = (int)((t1 - t0) / 60); } }
        snprintf(l, sizeof l, "Endist um %ld klst. %ld mín. á rafhlöðu", mins / 60, mins % 60); text_fit(32, 304, l, 2, 656, ink, card);
        if (meas_min) snprintf(l, sizeof l, "(mælt: síðustu %d mín. án hleðslutækis)", meas_min);
        else snprintf(l, sizeof l, cur > 30 ? "(áætlað út frá núverandi %ld mA)" : "(áætlað út frá um %ld mA, venjuleg notkun)", use);
        text_fit(32, 342, l, 2, 656, soft, card);
        text_fit(32, 404, "Skjárinn tekur um 100 mA. Hann slokknar", 2, 656, soft, card);
        text_fit(32, 438, "eftir 25 mín. án snertingar.", 2, 656, soft, card);
        int on = access("/etc/charge-full", F_OK) == 0, armed = full_armed && now_ms() < full_armed;
        if (on) { text_fit(32, 506, "Hleður í 100 % fyrir ferð. Svo aftur 65 %.", 2, 656, COL(60, 140, 80), card); pet_button(12, 600, 696, 130, "Hætta við fulla hleðslu", "", COL(248, 138, 54), 0); }
        else { text_fit(32, 492, "Venjulega hleð ég aðeins í 65 %:", 2, 656, soft, card); text_fit(32, 526, "þá endist rafhlaðan lengur.", 2, 656, soft, card);
               pet_button(12, 600, 696, 130, "Hlaða í 100 % fyrir ferð", "", COL(248, 138, 54), 0); (void)armed; }
    } else if (pet_sub == 3 || pet_sub == 6) {
        rrect(12, 20, 696, 1004, 18, card, edge, 2);
        how_text(36, 1012, ink, COL(190, 90, 30), card);
        if (how_pg >= how_npg) how_pg = 0;
        if (how_npg > 1) {
            snprintf(l, sizeof l, "Síða %d af %d · strjúktu til hliðar", how_pg + 1, how_npg); text_fit(24, 1036, l, 2, 520, soft, bg);
            for (int i = 0; i < how_npg && i < 12; i++) { int dx0 = 696 - (how_npg - i) * 22;
                dot_aa(dx0, 1044, 12, i == how_pg ? COL(232, 168, 56) : COL(215, 200, 185)); }
            pet_button(12, 1080, 340, 130, "Til baka", "", PET_BACK, 0);
            pet_button(368, 1080, 340, 130, how_pg + 1 < how_npg ? "Næsta síða" : "Fyrsta síða", "", COL(232, 168, 56), 0);
            return;
        }
    } else if (pet_sub == 4) {           /* Leika: where my internet comes from, in plain words */
        text_fit(24, 30, "Leika", 4, 520, COL(148, 98, 232), bg);
        draw_mini_beinir(4, COL(148, 98, 232));
        rrect(12, 128, 696, 224, 18, card, edge, 2);
        char ifc[16] = "", ss[64] = ""; env_get("UPL_IF", ifc, sizeof ifc); env_get("UPL_SSID", ss, sizeof ss);
        int bars; const char *q; eval_uplink(&bars, &q);
        if (!ifc[0] || !bars) { text_fit(32, 146, "Ég er ekki tengdur neinu neti.", 3, 656, ink, card);
                                text_fit(32, 214, "Veldu net hér fyrir neðan, eða", 2, 656, soft, card);
                                text_fit(32, 252, "fáðu net úr símanum þínum.", 2, 656, soft, card); }
        else if (!strcmp(ifc, "bnep0")) { text_fit(32, 146, "Ég fæ netið úr símanum", 3, 656, ink, card);
                                text_fit(32, 202, "þínum um Bluetooth.", 3, 656, ink, card);
                                text_fit(32, 274, "Það er hægt en dugar fyrir skilaboð og póst.", 2, 656, soft, card); }
        else { snprintf(l, sizeof l, "Ég er tengdur við %s.", ss[0] ? fall_acc(ss) : "Wi-Fi"); text_fit(32, 146, l, 3, 656, ink, card);
               snprintf(l, sizeof l, "Netið er: %s", q); text_fit(32, 214, l, 3, 656, bars >= 3 ? COL(60, 140, 80) : COL(190, 120, 30), card);
               text_fit(32, 290, "Öll tækin þín fá netið í gegnum mig.", 2, 656, soft, card); }
        pet_button(12, 480, 696, 130, "Skipta um net", "Velja Wi-Fi", COL(148, 98, 232), 0);
        pet_button(12, 630, 696, 130, "Fá net úr síma", "Bluetooth", COL(56, 162, 232), 0);
        if (doom_available() && duke_available()) {
            pet_button(12, 780, 342, 130, "Doom", "Á hlið, takkar upp", COL(200, 60, 50), 0);
            pet_button(366, 780, 342, 130, "Duke 3D", "Á hlið, takkar upp", COL(220, 150, 30), 0);
        } else if (doom_available()) pet_button(12, 780, 696, 130, "Spila Doom", "Snúðu símanum á hlið (takkar upp)", COL(200, 60, 50), 0);
        else if (duke_available()) pet_button(12, 780, 696, 130, "Duke Nukem 3D", "Snúðu símanum á hlið (takkar upp)", COL(220, 150, 30), 0);
        if (cpc_available()) pet_button(12, 930, 696, 130, "Amstrad CPC", "Leikir í /data/play/cpc/games", COL(70, 140, 90), 0);
        if (game_msg && now_ms() < game_msg_until) text_fit(24, 368, game_msg, 2, 672, COL(200, 60, 50), bg);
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
        text_fit(24, 30, "Bað", 4, 520, COL(56, 162, 232), bg);
        draw_mini_beinir(5, COL(56, 162, 232));
        rrect(12, 128, 696, 316, 18, card, edge, 2);
        text_fit(32, 144, "Ég passa netið ykkar.", 3, 656, ink, card);
        FILE *fp = fopen("/run/tiles4.txt", "r"); char t[256], ads[96] = ""; int k = 0;
        while (fp && fgets(t, sizeof t, fp)) { if (++k == 3) { t[strcspn(t, "\r\n")] = 0; char *b = strrchr(t, '|'); if (b) snprintf(ads, sizeof ads, "%s", b + 1); } }
        if (fp) fclose(fp);
        int y = 218, cams = cams_found(); char v[16];
        if (ads[0]) { snprintf(l, sizeof l, "Auglýsingar stöðvaðar: %s", ads); text_fit(32, y, l, 2, 656, ink, card); y += 48; }
        if (cams) snprintf(l, sizeof l, "Ég sé %d %s á netinu.", cams, cams == 1 ? "myndavél" : "myndavélar"); else snprintf(l, sizeof l, "Ég sé engar myndavélar á netinu.");
        text_fit(32, y, l, 2, 656, cams ? COL(190, 120, 30) : COL(60, 140, 80), card); y += 48;
        FILE *ip = fopen("/run/ids.count", "r"); int ids = 0; if (ip) { if (fscanf(ip, "%d", &ids) != 1) ids = 0; fclose(ip); }
        if (ids) snprintf(l, sizeof l, "Ég sá %d grunsamlegar tilraunir!", ids); else snprintf(l, sizeof l, "Enginn hefur reynt að brjótast inn.");
        text_fit(32, y, l, 2, 656, ids ? COL(190, 60, 60) : COL(60, 140, 80), card); y += 48;
        if (env_get("CLIENTS", v, sizeof v)) { if (atoi(v) == 1) snprintf(l, sizeof l, "1 tæki er tengt við mig."); else snprintf(l, sizeof l, "%s tæki eru tengd við mig.", v); text_fit(32, y, l, 2, 656, ink, card); }
        {   /* 8 Dec (owner): memory and storage moved here from the old home screen; a tap shows what uses them */
            rrect(12, 458, 696, 256, 18, card, edge, 2);
            static const char *nm[2] = { "Vinnsluminni", "Geymsla" }, *kp[2] = { "RAM", "DISK" }, *ku[2] = { "RAM_MB", "DISK_MB" }, *kt[2] = { "RAM_TOT", "DISK_TOT" };
            for (int i = 0; i < 2; i++) {
                char pc[8] = "", us[12] = "", to[12] = ""; int by = 476 + i * 116;
                if (!env_get(kp[i], pc, sizeof pc) || !pc[0]) continue;
                env_get(ku[i], us, sizeof us); env_get(kt[i], to, sizeof to);
                int p = atoi(pc); if (p < 0) p = 0; if (p > 100) p = 100;
                snprintf(l, sizeof l, "%s %d %%", nm[i], p); text_fit(32, by, l, 2, 380, ink, card);
                if (us[0] && to[0]) {
                    snprintf(l, sizeof l, "%s/%s MB", us, to);
                    int w = text_w(l, 2); text_fit(666 - w, by, l, 2, 280, soft, card);
                    draw_chevron(684, by + 16, 7, 1, soft);
                }
                uint32_t c = p >= 90 ? COL(200, 60, 60) : p >= 75 ? COL(210, 140, 40) : COL(60, 150, 90);
                rrect(32, by + 46, 656, 18, 9, COL(236, 226, 210), 0, 0);
                if (p > 0) rrect(32, by + 46, 656 * p / 100, 18, 9, c, 0, 0);
            }
        }
        pet_button(12, 740, 696, 150, "Sjá nánar", "Tæki, myndavélar og vaktir", COL(56, 162, 232), 0);
    } else {
        text_fit(24, 30, "Sofa", 4, 520, COL(86, 86, 168), bg);
        draw_mini_beinir(2, COL(86, 86, 168));
        rrect(12, 128, 696, 336, 18, card, edge, 2);
        long up = 0; FILE *fp = fopen("/proc/uptime", "r"); if (fp) { double d; if (fscanf(fp, "%lf", &d) == 1) up = (long)d; fclose(fp); }
        snprintf(l, sizeof l, "Vakandi í %ld d. %ld klst. %ld mín.", up / 86400, up % 86400 / 3600, up % 3600 / 60); text_fit(32, 146, l, 3, 656, ink, card);
        time_t bt = time(NULL) - up; struct tm *u = gmtime(&bt);
        snprintf(l, sizeof l, "Ræstur %02d.%02d. kl. %02d:%02d (UTC)", u->tm_mday, u->tm_mon + 1, u->tm_hour, u->tm_min); text_fit(32, 206, l, 2, 656, soft, card);
        text_fit(32, 280, "Skjárinn sefur á nóttunni (00:30-07:00)", 2, 656, soft, card);
        text_fit(32, 316, "og eftir 25 mín. án snertingar.", 2, 656, soft, card);
        char la[64] = ""; read_str("/proc/loadavg", la, sizeof la);
        snprintf(l, sizeof l, "Álag síðustu 1, 5, 15 mín.: %.14s", la); text_fit(32, 390, l, 2, 656, soft, card);
        pet_button(12, 520, 696, 150, "Fara í náttborðsham núna", "Dauf klukka fyrir nóttina", COL(86, 86, 168), 0);
        pet_button(12, 700, 696, 150, "Kerfi og uppfærslur", "Útgáfur, leita að uppfærslum", COL(56, 162, 232), 0);
        if (dream_available()) {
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
        else if (pet_sub == 5 && y >= 460 && y < 714) {   /* memory / storage -> what uses them (sysdetail.sh) */
            int disk = y >= 580;
            if (system(disk ? "(/bin/sh /etc/sysdetail.sh disk >/dev/null 2>&1 &)" : "/bin/sh /etc/sysdetail.sh mem >/dev/null 2>&1") == -1) {}
            mode = M_HOME; page = 0; detail = disk ? 8 : 7; pet_return = 1; }
        else if (pet_sub == 5 && y >= 740 && y < 890) { mode = M_HOME; page = 0; detail = 3; pet_return = 1; }
        else if (pet_sub == 2 && y >= 520 && y < 670) { enter_night(); return; }
        else if (pet_sub == 2 && y >= 700 && y < 850) { mode = M_ABOUT; }
        else if (pet_sub == 2 && y >= 880 && y < 1030 && dream_available()) { if (x < 500) launch_dream(); else dream_auto_toggle(); }
        else if (pet_sub == 1 && y >= 600 && y < 730) {
            if (access("/etc/charge-full", F_OK) == 0) { unlink("/etc/charge-full"); }
            else { FILE *fp = fopen("/etc/charge-full", "w"); if (fp) fclose(fp); full_armed = 0;
                if (system("(/bin/sh /etc/ev.sh 'Hleðsla: hleð í 100 % fyrir ferð' &)") == -1) {} }
        }
        redraw_flag = 1; return;
    }
    if (x < 136 && y < 90) { mode = M_HOME; pet_return = 0; redraw_flag = 1; return; }   /* "<- Heim" touch pill */
    if (y >= 972 && y < 1048) { mode = M_BEINIR_PAGE; how_pg = 0; if (x < 360) { pet_sub = 3; how_file = "/etc/hvernig.txt"; } else { pet_sub = 6; how_file = "/etc/hjalp.txt"; } }
    else if (y >= 1060 && y < 1214) {
        int i = (x - 12) / 177; if (i < 0) i = 0; if (i > 3) i = 3;
        if (i == 0) { mode = M_BEINIR_PAGE; pet_sub = 1; }
        else if (i == 1) { mode = M_BEINIR_PAGE; pet_sub = 4; }
        else if (i == 2) { mode = M_BEINIR_PAGE; pet_sub = 5; }
        else { mode = M_BEINIR_PAGE; pet_sub = 2; }
    } else if (y < 780) { pet_heart_until = now_ms() + 1200; pet_quip_until = now_ms() + 2500; pet_quip = (int)(now_ms() / 7) % 8; }   /* a pat: jump, heart, quip */
    redraw_flag = 1;
}

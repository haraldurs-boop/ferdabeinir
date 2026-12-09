/* arrive.h: "Komin á nýjan stað" (30 Nov, Neon UI idea 3). Arriving at a hotel or airport is stressful, so this
 * page is the whole job in three steps, in order: join the place's network, log in if it asks, connect your own
 * devices. Each step ticks itself off from the router's state (no "next" button to remember); the current step
 * is amber and has one big button that does it. Opened from the red/amber strip on the home screen. */
#define AR_Y0 190
#define AR_RH 300
static int arrive_steps(int st[3], char *ssid, int ssz, int *clients, int *portal) {
    char ns[16] = "", cl[8] = "0"; read_str("/run/netstate.txt", ns, sizeof ns);
    ssid[0] = 0; env_get("UPL_SSID", ssid, ssz); { int L = (int)strlen(ssid); while (L && ssid[L - 1] == ' ') ssid[--L] = 0; }
    env_get("CLIENTS", cl, sizeof cl); *clients = atoi(cl);
    *portal = !strncmp(ns, "portal|", 7);
    st[0] = ssid[0] && !flight_on();
    st[1] = st[0] && !strncmp(ns, "ok|", 3);
    st[2] = *clients > 0;
    int cur = 0; while (cur < 3 && st[cur]) cur++;
    return cur;   /* 3 = all done */
}
static void ar_tick(int x, int y, uint32_t c) {   /* a check mark from small squares */
    static const int pts[][2] = { {0, 22}, {6, 28}, {12, 34}, {18, 28}, {24, 22}, {30, 16}, {36, 10}, {42, 4} };
    for (unsigned i = 0; i < sizeof pts / sizeof pts[0]; i++) rect(x + pts[i][0], y + pts[i][1], 9, 9, c);
}
static void draw_arrive(void) {
    char ssid[64], l[160]; int st[3], n, portal, cur = arrive_steps(st, ssid, sizeof ssid, &n, &portal);
    text_bold = 1; text_fit(24, 40, "Komin á nýjan stað", 3, 672, T_PRIMARY, BLACK); text_bold = 0;
    text_fit(24, 110, cur == 3 ? "Allt klárt. Góða dvöl!" : "Þrjú skref. Hakið kemur sjálfkrafa.", 2, 672, cur == 3 ? ST_OK : T_SECOND, BLACK);
    static const char *title[3] = { "Tengjast neti staðarins", "Skrá inn ef netið biður um það", "Tengja tækin þín" };
    for (int i = 0; i < 3; i++) {
        int y = AR_Y0 + i * AR_RH, done = st[i], now = i == cur;
        uint32_t ec = done ? ST_OK : now ? ACC_AMBER : CARD_EDGE;
        rect(12, y, 696, AR_RH - 20, CARD_BG); frame(12, y, 696, AR_RH - 20, ec); if (now) frame(13, y + 1, 694, AR_RH - 22, ec);
        /* status square: tick when done, the step number otherwise */
        rect(32, y + 24, 64, 64, done ? ST_OK : now ? ACC_AMBER : CARD_EDGE);
        if (done) ar_tick(42, y + 32, BLACK);
        else { char d[4]; snprintf(d, sizeof d, "%d", i + 1); text_bold = 1; int w = text_w(d, 3); text_fit(64 - w / 2, y + 30, d, 3, 60, now ? BLACK : T_SECOND, now ? ACC_AMBER : CARD_EDGE); text_bold = 0; }
        text_bold = 1; text_fit(116, y + 36, title[i], 2, 580, done || now ? T_PRIMARY : T_SECOND, CARD_BG); text_bold = 0;
        const char *btn = NULL;
        if (i == 0) {
            if (done) snprintf(l, sizeof l, "Tengt: %s", ssid);
            else { snprintf(l, sizeof l, "Veldu net staðarins og sláðu inn lykilorðið (oft í móttökunni)"); btn = "Velja net"; }
        } else if (i == 1) {
            if (done) snprintf(l, sizeof l, "Netið virkar");
            else if (portal) { snprintf(l, sizeof l, "Netið biður um innskráningu. Vottorðsvilla? Prófaðu Firefox"); btn = "Opna innskráningu"; }
            else if (st[0]) snprintf(l, sizeof l, "Athuga hvort netið virki... augnablik");
            else snprintf(l, sizeof l, "Kemur á eftir skrefi 1");
        } else {
            if (done) snprintf(l, sizeof l, n == 1 ? "1 tæki tengt Ferdanet" : "%d tæki tengd Ferdanet", n);
            else { snprintf(l, sizeof l, "Skannaðu QR-kóðann með myndavél símans: þá tengist hann Ferdanet"); btn = qr_visible() ? "Sýna QR-kóða" : NULL; }
        }
        wrap_text(116, y + 92, l, 570, done ? ST_OK : T_SECOND, CARD_BG);
        if (btn && i == 1 && now) {   /* 8 Dec (trip): Firefox as the fallback for login pages WebKit cannot open (TLS errors) */
            button(116, y + 170, 370, 90, btn, 2, 1); button(496, y + 170, 190, 90, "Firefox", 2, 0);
        } else if (btn && (now || i == 2)) button(116, y + 170, 570, 90, btn, 2, now);
    }
    button(12, 1150, 696, 100, "Til baka", 2, 0);
}
static void arrive_tap(int x, int y) {
    if (y >= 1150) { mode = M_HOME; redraw_flag = 1; return; }
    int i = (y - AR_Y0) / AR_RH, off = (y - AR_Y0) % AR_RH;
    if (y < AR_Y0 || i > 2 || off < 170 || off >= 260) return;
    char ssid[64]; int st[3], n, portal, cur = arrive_steps(st, ssid, sizeof ssid, &n, &portal);
    if (i == 0 && cur == 0) { if (system("(/bin/sh /etc/wifi-net.sh scan >/dev/null 2>&1 &)") == -1) {} mode = M_WIFI; }
    else if (i == 1 && cur == 1 && portal && x >= 496) { if (system("(BROWSER_ENGINE=firefox /bin/sh /etc/browser.sh start >/dev/null 2>&1 &)") == -1) {} }
    else if (i == 1 && cur == 1 && portal) open_browser();
    else if (i == 2 && !st[2] && qr_visible()) { mode = M_QR; qr_until = now_ms() + 60000; qr_back = 3; }
    redraw_flag = 1;
}

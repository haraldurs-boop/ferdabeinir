/* Ferðabeinir web: tiny HTTP server for the AP (and the paired phone over Bluetooth); the firewall
 * restricts port 8080 to ap0, bnep0 and lo. Basic auth against /etc/web.pass (root-only file).
 * Mirrors the screen: GET / (tiles + buttons), /d?n=N (tile details), /log (event log), /bt (Bluetooth),
 * /confirm?w=flight|forget (yes/no pages), /wifi (uplink chooser); POST /act, /bt-act, /wifi-*.
 * POSTs from another site's page are refused (Origin check), so a hostile page cannot press buttons
 * with the browser's saved password. */
#include <arpa/inet.h>
#include <netinet/in.h>
#include <signal.h>
#include <stdio.h>
#include <time.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <unistd.h>
#include <sys/wait.h>
#include <sys/time.h>
#include <fcntl.h>
#include "../fbtext/ui_model.h"   /* v2: same state -> words/colour mapping as the screen (one source: /run/fb-state.env) */
#define PORT 8080
#define BUFSZ 4096
static const char *B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
static int b64dec(const char *in, char *out, int outmax) {
    int n = 0; unsigned val = 0, bits = 0;
    for (; *in && *in != '='; in++) {
        const char *q = strchr(B64, *in); if (!q) continue;
        val = (val << 6) | (unsigned)(q - B64); bits += 6;
        if (bits >= 8) { bits -= 8; if (n < outmax - 1) out[n++] = (char)((val >> bits) & 0xFF); }
    }
    out[n] = 0; return n;
}
static void send_all(int c, const char *s);
static void redirect(int c, const char *to);
/* login with a code shown on the router's screen (28 Nov): GET /login makes a 6-digit code (/run/web-code.txt,
 * 2 min, 5 tries), POST /login with it gives a session cookie for 12 h. Basic auth still works (scripts). */
#define NTOK 8
static char tok[NTOK][33]; static time_t tok_until[NTOK];
static char code[8]; static time_t code_until; static int code_tries;
static void rnd_hex(char *out, int n) {
    unsigned char b[32]; FILE *fp = fopen("/dev/urandom", "r"); size_t k = fp ? fread(b, 1, (size_t)n / 2, fp) : 0; if (fp) fclose(fp);
    if (k != (size_t)n / 2) for (int i = 0; i < n / 2; i++) b[i] = (unsigned char)(rand() ^ time(NULL));
    for (int i = 0; i < n / 2; i++) sprintf(out + 2 * i, "%02x", b[i]); out[n] = 0;
}
static int cookie_ok(const char *req) {
    const char *h = strcasestr(req, "\r\nCookie:"); if (!h) return 0;
    const char *e = strstr(h + 2, "\r\n"); const char *t = strstr(h, "fb=");
    if (!t || (e && t > e)) return 0; t += 3;
    for (int i = 0; i < NTOK; i++) if (tok[i][0] && time(NULL) < tok_until[i] && !strncmp(t, tok[i], 32)) return 1;
    return 0;
}
static void new_code(void) {
    unsigned char b[4] = { 0 }; FILE *fp = fopen("/dev/urandom", "r"); if (fp) { if (fread(b, 1, 4, fp) != 4) b[0] = (unsigned char)time(NULL); fclose(fp); }
    snprintf(code, sizeof code, "%06u", (unsigned)((b[0] << 24 | b[1] << 16 | b[2] << 8 | b[3]) % 1000000u));
    code_until = time(NULL) + 120; code_tries = 0;
    fp = fopen("/run/web-code.txt", "w"); if (fp) { fprintf(fp, "%s %ld\n", code, (long)code_until); fclose(fp); }
}
static void page_login(int c, const char *msg) {
    send_all(c, "HTTP/1.0 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
      "<!doctype html><html lang=\"is\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">"
      "<title>Innskráning</title><style>body{background:#000;color:#f4f1ea;font-family:sans-serif;padding:16px;max-width:520px}"
      "input{font-size:32px;letter-spacing:6px;width:9em;padding:10px;background:#0e1115;color:#f4f1ea;border:1px solid #3b444f;border-radius:10px}"
      "button{font-size:20px;padding:12px 20px;margin-top:14px;background:#000;color:#f2efe9;border:1px solid #3b444f;border-radius:10px}.s{color:#8cc2f0}</style></head><body>"
      "<h2>Ferðabeinir</h2><p>Sláðu inn kóðann sem birtist núna á skjá beinisins.</p>");
    if (msg && msg[0]) { send_all(c, "<p style=\"color:#e8a838\">"); send_all(c, msg); send_all(c, "</p>"); }
    send_all(c, "<form method=\"post\" action=\"/login\"><input name=\"code\" inputmode=\"numeric\" autocomplete=\"one-time-code\" maxlength=\"6\" autofocus>"
      "<br><button>Skrá inn</button></form><p class=\"s\">Kóðinn gildir í 2 mínútur. <a style=\"color:#e8a838\" href=\"/login\">Nýr kóði</a></p></body></html>\n");
}
/* 29 Nov: brute-force guard over all ways in: 20 wrong codes or passwords within 10 min lock logins for 10 min */
static time_t fail_t[20]; static int fail_i; static time_t lock_until;
static void login_failed(void) {
    time_t now = time(NULL); fail_t[fail_i] = now; fail_i = (fail_i + 1) % 20;
    if (fail_t[fail_i] && now - fail_t[fail_i] < 600) {   /* the oldest of the last 20 is recent */
        lock_until = now + 600; memset(fail_t, 0, sizeof fail_t);
        if (system("/bin/sh /etc/autonote.sh 'Vefsíða: 20 rangar innskráningartilraunir, innskráning læst í 10 mín.' &") == -1) {} }
}
static int login_locked(void) { return time(NULL) < lock_until; }
static int try_login(int c, const char *req) {   /* 1 = handled */
    if (login_locked() && (!strncmp(req, "GET /login", 10) || !strncmp(req, "POST /login", 11))) { page_login(c, "Of margar rangar tilraunir. Reyndu aftur eftir 10 mínútur."); return 1; }
    if (!strncmp(req, "GET /login", 10)) { new_code(); page_login(c, ""); return 1; }
    if (strncmp(req, "POST /login", 11)) return 0;
    const char *b = strstr(req, "\r\n\r\n"); const char *v = b ? strstr(b, "code=") : NULL; char got[8] = "";
    if (v) { v += 5; int i = 0; while (i < 6 && v[i] >= '0' && v[i] <= '9') { got[i] = v[i]; i++; } got[i] = 0; }
    if (!code[0] || time(NULL) > code_until || ++code_tries > 5) { code[0] = 0; unlink("/run/web-code.txt"); page_login(c, "Kóðinn er útrunninn. Biddu um nýjan."); return 1; }
    if (strcmp(got, code)) { login_failed(); page_login(c, "Rangur kóði. Reyndu aftur."); return 1; }
    code[0] = 0; unlink("/run/web-code.txt");
    int k = 0; for (int i = 0; i < NTOK; i++) if (tok_until[i] < tok_until[k]) k = i;   /* replace the oldest */
    rnd_hex(tok[k], 32); tok_until[k] = time(NULL) + 12 * 3600;
    char h[300]; snprintf(h, sizeof h, "HTTP/1.0 303 See Other\r\nLocation: /\r\nSet-Cookie: fb=%s; Max-Age=43200; Path=/; HttpOnly; SameSite=Strict\r\n"
                          "Content-Length: 0\r\nConnection: close\r\n\r\n", tok[k]);
    send_all(c, h); return 1;
}
static int authed(const char *req) {
    if (cookie_ok(req)) return 1;
    const char *h = strcasestr(req, "\r\nAuthorization: Basic ");
    if (!h || login_locked()) return 0;
    h += 23; char enc[256] = "", dec[256] = "";
    int i = 0; while (h[i] && h[i] != '\r' && i < 255) { enc[i] = h[i]; i++; } enc[i] = 0;
    b64dec(enc, dec, sizeof dec);
    char pass[128] = "";
    FILE *fp = fopen("/etc/web.pass", "r");
    if (!fp) return 0;
    if (!fgets(pass, sizeof pass, fp)) { fclose(fp); return 0; }
    fclose(fp); pass[strcspn(pass, "\r\n")] = 0;
    char want[160]; snprintf(want, sizeof want, "admin:%s", pass);
    int ok = strcmp(dec, want) == 0; memset(want, 0, sizeof want); memset(pass, 0, sizeof pass);
    if (!ok) login_failed();
    return ok;
}
static void send_all(int c, const char *s) { send(c, s, strlen(s), 0); }
static void envval(const char *key, char *out, int outmax) {
    out[0] = 0;
    FILE *fp = fopen("/run/status.env", "r"); char line[160]; size_t kl = strlen(key);
    if (!fp) return;
    while (fgets(line, sizeof line, fp)) {
        if (strncmp(line, key, kl) == 0 && line[kl] == '=') {
            strncpy(out, line + kl + 1, outmax - 1); out[outmax - 1] = 0;
            out[strcspn(out, "\r\n")] = 0; break;
        }
    }
    fclose(fp);
}
static int hexv(int c) { return c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : c >= 'A' && c <= 'F' ? c - 'A' + 10 : -1; }
/* form value: '+' is space, %XX is a byte */
static void url_decode(const char *in, char *out, int outmax) {
    int n = 0;
    while (*in && *in != '&' && n < outmax - 1) {
        if (*in == '+') { out[n++] = ' '; in++; }
        else if (*in == '%' && hexv(in[1]) >= 0 && hexv(in[2]) >= 0) { out[n++] = (char)(hexv(in[1]) * 16 + hexv(in[2])); in += 3; }
        else out[n++] = *in++;
    }
    out[n] = 0;
}
static int get_param(const char *body, const char *key, char *out, int outmax) {
    char k[32]; snprintf(k, sizeof k, "%s=", key);
    const char *p = body;
    while ((p = strstr(p, k))) {
        if (p == body || p[-1] == '&') { url_decode(p + strlen(k), out, outmax); return 1; }
        p++;
    }
    out[0] = 0; return 0;
}
/* iw prints non-printable SSID bytes as \xHH */
static void iw_unescape(const char *in, char *out, int outmax) {
    int n = 0;
    while (*in && n < outmax - 1) {
        if (in[0] == '\\' && in[1] == 'x' && hexv(in[2]) >= 0 && hexv(in[3]) >= 0) { out[n++] = (char)(hexv(in[2]) * 16 + hexv(in[3])); in += 4; }
        else out[n++] = *in++;
    }
    out[n] = 0;
}
static void html_esc(int c, const char *s) {
    char buf[8];
    for (; *s; s++) {
        if (*s == '<') send_all(c, "&lt;"); else if (*s == '>') send_all(c, "&gt;");
        else if (*s == '&') send_all(c, "&amp;"); else if (*s == '"') send_all(c, "&quot;");
        else { buf[0] = *s; buf[1] = 0; send_all(c, buf); }
    }
}
static void head(int c, const char *title, int refresh) {
    send_all(c, "HTTP/1.0 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
      "<!doctype html><html lang=\"is\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">");
    if (refresh) send_all(c, "<meta http-equiv=\"refresh\" content=\"5\">");
    send_all(c, "<title>"); html_esc(c, title); send_all(c, "</title><style>"
      "body{background:#000;color:#f4f1ea;font-family:sans-serif;margin:0;padding:16px;max-width:720px}"
      ".card{background:#0e1115;border:1px solid #3b444f;border-radius:14px;padding:12px 14px;margin:10px 0}"
      ".grid{display:grid;grid-template-columns:1fr 1fr;gap:10px}.grid3{display:grid;grid-template-columns:1fr 1fr 1fr;gap:8px}"
      ".tile{display:block;color:inherit;text-decoration:none;background:#0e1115;border:1px solid #3b444f;border-radius:14px;padding:12px 14px}"
      ".tile b{font-size:20px}.s{color:#8cc2f0}.big{font-size:26px;font-weight:600;font-variant-numeric:tabular-nums}"
      ".bar{height:10px;background:#1e242b;border-radius:5px;overflow:hidden;margin:4px 0 10px}.bar i{display:block;height:100%}"
      ".t{display:block;color:inherit;text-decoration:none;border:1px solid #333;padding:12px;margin:10px 0;border-radius:6px}"
      ".d{display:inline-block;width:14px;height:14px;border-radius:7px;margin-right:10px}"
      ".g{background:#34c759}.a{background:#e8a838}.r{background:#ff453a}.x{background:#777}"
      "button{background:#000;color:#f2efe9;border:1px solid #3b444f;padding:14px 18px;margin:6px 4px;font-size:16px;border-radius:10px}"
      "button.big{display:block;width:100%;margin:10px 0;font-size:18px}"
      "small{color:#8cc2f0}a{color:#e8a838}pre{white-space:pre-wrap;font-family:sans-serif;line-height:1.5}"
      "</style></head><body>");
}
static void back(int c, const char *href, const char *label) {
    send_all(c, "<p><a href=\""); send_all(c, href); send_all(c, "\">&larr; "); send_all(c, label); send_all(c, "</a></p>");
}
static void file_pre(int c, const char *path, int skip_first) {
    FILE *fp = fopen(path, "r"); char line[512]; int first = 1;
    send_all(c, "<pre>");
    if (fp) {
        while (fgets(line, sizeof line, fp)) {
            if (first && skip_first) { first = 0; continue; }
            first = 0; html_esc(c, line);
        }
        fclose(fp);
    } else send_all(c, "Ekkert hér ennþá.");
    send_all(c, "</pre>");
}
static void redirect(int c, const char *to) {
    send_all(c, "HTTP/1.0 303 See Other\r\nLocation: "); send_all(c, to);
    send_all(c, "\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
}
/* a POST must come from our own pages: Origin = http://<Host>, or (no Origin) Referer = http://<Host>/...
 * 3 Dec: a POST with neither header is refused (it used to pass "for old browsers and curl"; curl/scripts use
 * Basic auth, see basic_only()). Cookies are SameSite=Strict + HttpOnly as a second layer. */
static int same_origin(const char *req) {
    const char *o = strcasestr(req, "\r\nOrigin: "), *r = strcasestr(req, "\r\nReferer: "), *h = strcasestr(req, "\r\nHost: ");
    char ov[200] = "", hv[128] = "", want[140];
    int i;
    if (!h) return 0;
    h += 8; for (i = 0; h[i] && h[i] != '\r' && i < 127; i++) hv[i] = h[i]; hv[i] = 0;
    snprintf(want, sizeof want, "http://%s", hv);
    if (o) { o += 10; for (i = 0; o[i] && o[i] != '\r' && i < 127; i++) ov[i] = o[i]; ov[i] = 0; return strcmp(ov, want) == 0; }
    if (r) { r += 11; for (i = 0; r[i] && r[i] != '\r' && i < 199; i++) ov[i] = r[i]; ov[i] = 0;
             size_t n = strlen(want); return strncmp(ov, want, n) == 0 && (ov[n] == '/' || ov[n] == 0); }
    return 0;
}
/* scripts: Basic auth header and no session cookie (a browser's cookie would be what CSRF rides on) */
static int basic_only(const char *req) { return strcasestr(req, "\r\nAuthorization: Basic ") && !strcasestr(req, "\r\nCookie:"); }
/* time zone from the phone: zone like Europe/Oslo, offset in seconds; strictly checked, written without a shell */
static int store_tz(const char *zone, long off) {
    size_t n = strlen(zone);
    if (n < 1 || n > 40 || off < -50400 || off > 50400) return 0;
    for (size_t i = 0; i < n; i++) { char ch = zone[i];
        if (!((ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9') || ch == '/' || ch == '_' || ch == '-' || ch == '+')) return 0; }
    char line[80]; snprintf(line, sizeof line, "%s %ld\n", zone, off);
    FILE *fp = fopen("/etc/localtz.txt", "w"); if (fp) { fputs(line, fp); fclose(fp); }
    fp = fopen("/run/localtz.txt", "w"); if (fp) { fputs(line, fp); fclose(fp); }
    return 1;
}
static void touch_cmd(const char *path, const char *val) {
    FILE *fp = fopen(path, "w"); if (fp) { fputs(val, fp); fclose(fp); }
}
static void write_secret(const char *path, const char *val) {
    FILE *fp = fopen(path, "w");
    if (fp) { chmod(path, 0600); fputs(val, fp); fclose(fp); }
}
static int is_saved(const char *ssid) {
    FILE *fp = fopen("/run/wifi-saved.txt", "r"); char line[128]; int hit = 0;
    if (!fp) return 0;
    while (!hit && fgets(line, sizeof line, fp)) { line[strcspn(line, "\r\n")] = 0; if (strcmp(line, ssid) == 0) hit = 1; }
    fclose(fp); return hit;
}
static void page_wifi(int c) {
    send_all(c, "HTTP/1.0 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nConnection: close\r\n\r\n"
      "<!doctype html><html lang=\"is\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">"
      "<title>Wi-Fi tenging</title><style>body{background:#000;color:#eadcc6;font-family:sans-serif;padding:16px}"
      "label{display:block;padding:10px;border:1px solid #333;margin:6px 0;border-radius:6px}"
      "input[type=password],input[type=text]{width:100%;padding:12px;font-size:18px;background:#111;color:#eadcc6;border:1px solid #554422}"
      "button{background:#000;color:#ffb000;border:1px solid #554422;padding:14px 18px;margin:8px 4px;font-size:16px;border-radius:6px}"
      "small{color:#7eb6e6}a{color:#ffb000}</style></head><body><h1>Wi-Fi tenging</h1><p><a href=\"/\">&larr; Yfirlit</a></p>");
    char st[160] = ""; FILE *fp = fopen("/run/wifi-state.txt", "r");
    if (fp) { if (fgets(st, sizeof st, fp)) st[strcspn(st, "\r\n")] = 0; fclose(fp); }
    if (st[0]) { char *bar = strchr(st, '|'); send_all(c, "<p><b>Staða:</b> "); html_esc(c, bar ? bar + 1 : st); send_all(c, "</p>"); }
    send_all(c, "<form method=\"post\" action=\"/wifi-scan\"><button>Skanna net</button></form>"
                "<form method=\"post\" action=\"/wifi-connect\"><p>Veldu net:</p>");
    fp = fopen("/run/wifi-scan.txt", "r"); char line[256];
    if (fp) {
        while (fgets(line, sizeof line, fp)) {
            line[strcspn(line, "\r\n")] = 0;
            char *tab = strchr(line, '\t'); if (!tab) continue; *tab = 0;
            char *t2 = strchr(tab + 1, '\t'); const char *sec = "";   /* third column: open, psk, sae, eap, wep */
            if (t2) { *t2 = 0; sec = t2 + 1; }
            char ssid[96]; iw_unescape(tab + 1, ssid, sizeof ssid);
            send_all(c, "<label><input type=\"radio\" name=\"ssid\" value=\""); html_esc(c, ssid);
            send_all(c, "\"> "); html_esc(c, ssid); send_all(c, " <small>("); html_esc(c, line); send_all(c, " dBm)</small>"); send_all(c, !strcmp(sec, "open") ? " <small style=\"color:#ffb000\">opið</small>" : !strcmp(sec, "eap") ? " <small>notandanafn + lykilorð</small>"
                        : !strcmp(sec, "wep") ? " <small style=\"color:#ff3030\">WEP (ekki stutt)</small>" : sec[0] ? " <small>lykilorð</small>" : "");
            { char cur[128] = ""; FILE *cf = fopen("/run/uplink-ssid", "r");
              if (cf) { if (!fgets(cur, sizeof cur, cf)) cur[0] = 0; fclose(cf); cur[strcspn(cur, "\r\n")] = 0; }
              if (cur[0] && !strcmp(cur, ssid)) send_all(c, " <b style=\"color:#00c840\">tengt núna</b>");
              else if (is_saved(ssid)) send_all(c, " <small>vistað</small>"); }
            send_all(c, "</label>");
        }
        fclose(fp);
    } else send_all(c, "<p><small>Engin skönnun ennþá. Ýttu á Skanna net.</small></p>");
    send_all(c, "<p>Notandanafn (aðeins fyrir net merkt „notandanafn“, t.d. eduroam eða vinnunet):</p>"
                "<input type=\"text\" name=\"user\" autocomplete=\"off\" autocapitalize=\"off\">"
                "<p><small>Skírteini slíkra neta er ekki staðfest: notaðu þetta aðeins á netum sem þú treystir.</small></p>"
                "<p>Lykilorð (tómt fyrir vistað eða opið net):</p><input type=\"password\" name=\"psk\" autocomplete=\"off\">"
                "<button>Tengjast</button></form><p><small>Síminn reynir í allt að 90 s. Ef það mistekst fer hann aftur á fyrra net. "
                "Ferdanet dettur út í um eina mínútu á meðan.</small></p>"
                "<h2>Ný lota</h2><p>Beinirinn fær nýtt, tilviljanakennt auðkenni (MAC-vistfang) á Wi-Fi, svo netið sér hann sem nýtt tæki. "
                "Gagnlegt þegar ókeypis Wi-Fi er tímatakmarkað, eða netið á ekki að þekkja beininn frá fyrri heimsókn.</p>"
                "<p><small>Beinirinn endurræsir sig (um 2 mín.), Ferdanet dettur út á meðan og oft þarf að skrá sig inn aftur. "
                "Vistuð net og lykilorð haldast.</small></p>"
                "<a href=\"/confirm?w=newsession\"><button>Ný lota&hellip;</button></a>");
    if (access("/etc/wifi-mac", F_OK) == 0)
        send_all(c, "<form method=\"post\" action=\"/act\"><button name=\"a\" value=\"ns-reset\">Upprunalegt auðkenni (endurræsir)</button></form>"
                    "<p><small>Nú er tilviljanakennt auðkenni í notkun.</small></p>");
    send_all(c, "</body></html>\n");
}
/* v3.2 interpretations, same rules as the touch screen (ux/v3.2-serfraedingur.txt kafli 2) */
static const char *hcol(int h) { return h == 2 ? "#ff453a" : h == 1 ? "#e8a838" : "#34c759"; }
static int w_load(int p, const char **l) { if (p >= 90) { *l = "Yfirálag"; return 2; } if (p >= 70) { *l = "Mikið álag"; return 1; }
    *l = p >= 45 ? "Hóflegt" : p >= 20 ? "Lítið álag" : "Rólegt"; return 0; }
static int w_btemp(int c, const char **l) { if (c >= 45) { *l = "Of heitt!"; return 2; } if (c >= 39) { *l = "Heitt"; return 1; }
    if (c <= 0) { *l = "Alltof kalt"; return 2; } if (c <= 5) { *l = "Kalt"; return 1; } *l = c >= 35 ? "Hlýtt" : "Eðlilegt"; return 0; }
static int w_ctemp(int c, const char **l) { if (c >= 75) { *l = "Of heitt!"; return 2; } if (c >= 60) { *l = "Hlýtt"; return 1; }
    *l = "Eðlilegt"; return 0; }
static int w_uplink(const char **l, int *bars) {
    char v[96], ns[16] = ""; FILE *nf = fopen("/run/netstate.txt", "r"); if (nf) { if (!fgets(ns, sizeof ns, nf)) ns[0] = 0; fclose(nf); }
    envval("UPL_IF", v, sizeof v); if (!v[0]) { *l = "Ótengt"; *bars = 0; return 1; }
    int bt = !strcmp(v, "bnep0"), sc = 4; char r[16], pg[16], ls[16], mb[16];
    envval("UPL_RSSI", r, sizeof r); envval("PING_MS", pg, sizeof pg); envval("LOSS_PCT", ls, sizeof ls); envval("UPL_MBPS", mb, sizeof mb);
    if (!bt && r[0]) { int x = atoi(r); sc = x < -80 ? 1 : x < -72 ? 2 : x < -64 ? 3 : 4; } if (bt) sc = 2;
    int ping = pg[0] ? atoi(pg) : -1, loss = ls[0] ? atoi(ls) : 0;
    if (loss >= 5 || ping > 200) sc = 1; else if ((loss >= 2 || ping > 100) && sc > 2) sc = 2;
    if (mb[0]) { int m = atoi(mb); if (m < 3) sc = 1; else if (m < 12 && sc > 2) sc = 2; else if (m < 35 && sc > 3) sc = 3; }
    const char *why = NULL;   /* v2: fb-state.env first; the label then names the real problem, like the hero card */
    { struct fbstate fs; if (fbstate_load(&fs)) { if (strcmp(fs.up, "OK")) { sc = 1;
          why = !strcmp(fs.up, "PORTAL") ? "Bíður innskráningar" : !strcmp(fs.up, "NO_INTERNET") ? "Ekkert internet" :
                !strcmp(fs.up, "PAUSED") ? "Aftengt" : !strcmp(fs.up, "FLIGHT") ? "Flugvélarhamur" : "Tengist"; } }
      else if (strncmp(ns, "ok|", 3)) sc = 1; }
    *bars = sc; *l = why ? why : sc >= 4 ? "Mjög gott" : sc == 3 ? "Gott" : sc == 2 ? "Sæmilegt" : "Veikt / hægt";
    return sc >= 3 ? 0 : (sc == 1 && loss >= 5) ? 2 : 1;
}
/* 6 h trend of one vital as inline SVG, same zones as the touch screen (user's idea, 28 Nov) */
static void page_trend(int c, int v) {
    static const char *nm[3] = { "Örgjörvaálag", "Rafhlöðuhiti", "Örgjörvahiti" };
    static const char *un[3] = { "%", "&deg;C", "&deg;C" };
    int lo, hi, y1, y2, cold = v == 1; if (v == 0) { lo = 0; hi = 100; y1 = 70; y2 = 90; } else if (v == 1) { lo = 0; hi = 50; y1 = 39; y2 = 45; } else { lo = 20; hi = 80; y1 = 60; y2 = 75; }
    static long tt[360]; static int vv[360]; int n = 0; char line[96];
    FILE *fp = fopen("/run/vitals.log", "r");
    while (fp && n < 360 && fgets(line, sizeof line, fp)) { long t; int a, b, d; if (sscanf(line, "%ld %d %d %d", &t, &a, &b, &d) == 4) { tt[n] = t; vv[n] = v == 0 ? a : v == 1 ? b : d; n++; } }
    if (fp) fclose(fp);
    for (int i = 0; i < n; i++) { if (vv[i] < lo) lo = vv[i] - 2; if (vv[i] > hi) hi = vv[i] + 2; }
    head(c, nm[v], 0);
    char l[800]; snprintf(l, sizeof l, "<p><a href=\"/\">&larr; Yfirlit</a></p><h2>%s &middot; síðustu 6 klst</h2>", nm[v]); send_all(c, l);
    #define SY(x) (300 - ((x) - lo) * 300 / (hi - lo))
    snprintf(l, sizeof l, "<svg viewBox=\"0 0 720 330\" style=\"width:100%%;background:#0e1115;border:1px solid #3b444f;border-radius:10px\">"
      "<rect x=\"0\" y=\"%d\" width=\"720\" height=\"%d\" fill=\"#461614\"/><rect x=\"0\" y=\"%d\" width=\"720\" height=\"%d\" fill=\"#46320f\"/>",
      SY(hi), SY(y2) - SY(hi), SY(y2), SY(y1) - SY(y2)); send_all(c, l);
    if (cold) { snprintf(l, sizeof l, "<rect x=\"0\" y=\"%d\" width=\"720\" height=\"%d\" fill=\"#46320f\"/>", SY(5), SY(lo) - SY(5)); send_all(c, l); }
    long now = (long)time(NULL); int inY = 0, inR = 0, tot = 0, mn = 1000, mx = -1000; long sum = 0;
    send_all(c, "<polyline fill=\"none\" stroke=\"#34c759\" stroke-width=\"3\" points=\"");
    for (int i = 0; i < n; i++) { long age = now - tt[i]; if (age < 0 || age > 21600) continue;
        int x = 720 - (int)(age * 720 / 21600), x2 = vv[i]; snprintf(l, sizeof l, "%d,%d ", x, SY(x2)); send_all(c, l);
        tot++; sum += x2; if (x2 < mn) mn = x2; if (x2 > mx) mx = x2;
        int h = v == 0 ? (x2 >= 90 ? 2 : x2 >= 70) : v == 1 ? (x2 >= 45 || x2 <= 0 ? 2 : x2 >= 39 || x2 <= 5) : (x2 >= 75 ? 2 : x2 >= 60);
        if (h == 2) inR++; else if (h == 1) inY++; }
    send_all(c, "\"/>");
    snprintf(l, sizeof l, "<text x=\"6\" y=\"322\" fill=\"#8cc2f0\" font-size=\"18\">-6 klst</text><text x=\"330\" y=\"322\" fill=\"#8cc2f0\" font-size=\"18\">-3 klst</text>"
      "<text x=\"668\" y=\"322\" fill=\"#8cc2f0\" font-size=\"18\">núna</text><text x=\"6\" y=\"20\" fill=\"#8cc2f0\" font-size=\"18\">%d</text><text x=\"6\" y=\"296\" fill=\"#8cc2f0\" font-size=\"18\">%d</text></svg>", hi, lo);
    send_all(c, l);
    #undef SY
    if (!tot) send_all(c, "<p class=\"s\">Engar mælingar enn. Saga safnast á mínútu fresti.</p>");
    else { snprintf(l, sizeof l, "<p>Lægst %d %s &middot; hæst %d %s &middot; meðaltal %ld %s</p><p style=\"color:%s\">Innan marka %d %% &middot; gult %d %% &middot; rautt %d %%</p>"
             "<p class=\"s\">Saga: %d mín. af 360 &middot; gult frá %d %s, rautt frá %d %s%s</p>", mn, un[v], mx, un[v], sum / tot, un[v],
             inR ? "#ff453a" : inY ? "#e8a838" : "#34c759", (tot - inY - inR) * 100 / tot, inY * 100 / tot, inR * 100 / tot, tot, y1, un[v], y2, un[v], cold ? "; kalt undir 5 &deg;C" : "");
           send_all(c, l); }
    send_all(c, "</body></html>\n");
}
/* Ferdanet page (28 Nov, F1): devices with name, maker, signal, speed and use; today's total; allowance */
static void page_ferdanet(int c) {
    char l[700], v[16], w[16], x[16];
    head(c, "Ferdanet", 1);
    send_all(c, "<p><a href=\"/\">&larr; Yfirlit</a></p><h2>Ferdanet</h2>");
    envval("AP_CH", v, sizeof v); int ch = atoi(v);
    snprintf(l, sizeof l, "<p class=\"s\">%s &middot; rás %d &middot; %s</p>", ch > 14 ? "5 GHz" : "2,4 GHz", ch, ch > 14 ? "80 MHz" : "20 MHz"); send_all(c, l);
    send_all(c, "<div class=\"card\"><b>Tengd tæki</b><table style=\"width:100%;border-collapse:collapse;margin-top:8px\">"
                "<tr class=\"s\"><td>Tæki</td><td style=\"text-align:right\">dBm</td><td style=\"text-align:right\">Mbit/s</td><td style=\"text-align:right\">MB</td></tr>");
    FILE *fp = fopen("/run/ferdanet.txt", "r"); char b[300]; int n = 0;
    while (fp && fgets(b, sizeof b, fp)) {
        b[strcspn(b, "\r\n")] = 0; char *f[8] = { "", "", "", "", "", "", "", "" }; int k = 0; char *p = b;
        while (k < 8) { f[k++] = p; char *t = strchr(p, '\t'); if (!t) break; *t = 0; p = t + 1; }
        send_all(c, "<tr><td>"); html_esc(c, f[2][0] ? f[2] : f[7]); send_all(c, "<br><small>"); html_esc(c, f[7]);
        snprintf(l, sizeof l, "</small></td><td style=\"text-align:right\">%s</td><td style=\"text-align:right\">%s</td><td style=\"text-align:right\">%s</td></tr>", f[3], f[5], f[4]);
        send_all(c, l); n++;
    }
    if (fp) fclose(fp);
    if (!n) send_all(c, "<tr><td colspan=\"4\" class=\"s\">Ekkert tæki tengt enn.</td></tr>");
    send_all(c, "</table></div>");
    { FILE *u = fopen("/run/ferdanet-usage", "r"); long d = 0; long long a = 0; if (u) { if (fscanf(u, "%ld %lld", &d, &a) != 2) a = 0; fclose(u); }
      snprintf(l, sizeof l, "<p>Notkun í dag: <b>%lld MB</b></p>", a / 1048576); send_all(c, l); }
    envval("CAP_MB", v, sizeof v); envval("CAP_USED", w, sizeof w); envval("CAP_PCT", x, sizeof x);
    if (atoi(v) > 0) { int pct = atoi(x); const char *col = pct >= 95 ? "#ff453a" : pct >= 80 ? "#e8a838" : "#34c759";
        snprintf(l, sizeof l, "<p>Gagnapoki: %s MB af %s MB (%d %%)</p><div class=\"bar\"><i style=\"width:%d%%;background:%s\"></i></div>", w, v, pct, pct > 100 ? 100 : pct, col);
        send_all(c, l); }
    send_all(c, "<p class=\"s\">Pása, endurnefning, gagnapoki og lykilorð eru á skjá beinisins (Ferdanet-flísin).</p></body></html>\n");
}
/* "Hvað geri ég ef...?" as a printable page (28 Nov): /etc/hjalp.txt, "# " = heading, "---" = page break on screen */
static void page_help(int c) {
    head(c, "Hjálp", 0);
    send_all(c, "<p class=\"noprint\"><a href=\"/\">&larr; Yfirlit</a></p><style>@media print{.noprint{display:none}body{background:#fff;color:#000}}</style>");
    FILE *fp = fopen("/etc/hjalp.txt", "r"); char b[400];
    while (fp && fgets(b, sizeof b, fp)) {
        b[strcspn(b, "\r\n")] = 0;
        if (!strcmp(b, "---") || !b[0]) continue;
        if (!strncmp(b, "# ", 2)) { send_all(c, "<h3>"); html_esc(c, b + 2); send_all(c, "</h3>"); }
        else { send_all(c, "<p>"); html_esc(c, b); send_all(c, "</p>"); }
    }
    if (fp) fclose(fp);
    send_all(c, "</body></html>\n");
}
static void page_status(int c) {
    char tm[32], dt[32], gw[32], cap[16], bst[32], cap_on[4], fl_on[4], top[600];
    { time_t now = time(NULL); struct tm g; gmtime_r(&now, &g);   /* 9 Dec: own clock (status.env is up to 30 s old with the screen off) */
      strftime(tm, sizeof tm, "%H:%M:%S", &g); strftime(dt, sizeof dt, "%d.%m.%Y", &g); }
    envval("GW", gw, sizeof gw);
    envval("BATT_CAP", cap, sizeof cap); envval("BATT_ST", bst, sizeof bst);
    envval("CAPTIVE", cap_on, sizeof cap_on); envval("FLIGHT", fl_on, sizeof fl_on);
    head(c, "Ferðabeinir", 1);
    snprintf(top, sizeof top, "<h2 style=\"font-size:44px;margin:4px 0;font-variant-numeric:tabular-nums\">%s</h2><p class=\"s\">%s &middot; Ísland &middot; %s</p>"
             "<p>Rafhlaða <b style=\"color:%s\">%s%%</b> %s <span class=\"s\">&middot; %s</span>%s</p>", tm, dt, gw,
             atoi(cap) < 15 ? "#ff453a" : atoi(cap) < 25 ? "#e8a838" : "#34c759", cap,
             strcmp(bst, "Charging") == 0 ? "hleðst" : "",
             access("/etc/charge-full", F_OK) == 0 ? "Ferðahleðsla 100%" : "Hámark 65%",
             fl_on[0] == '1' ? " &middot; <b style=\"color:#e8a838\">FLUGVÉLARHAMUR</b>" : "");
    (void)cap_on;
    send_all(c, top);
    {   /* v2 hero (8 Dec, UI audit): when the devices do NOT have working internet, ONE card says why and offers ONE action,
         * worded and coloured exactly like the screen (ui_model.h). Nothing is shown when all is well. */
        struct fbstate fs; struct ui_view uv; fbstate_load(&fs); ui_view_of(&fs, &uv);
        if (uv.tone != UI_OK) {
            static const char *tc[5] = { "#34c759", "#0a84ff", "#ffb000", "#ff453a", "#8e8e93" };
            const char *col = tc[uv.tone >= 0 && uv.tone <= 4 ? uv.tone : 4]; char l[400];
            snprintf(l, sizeof l, "<div class=\"t\" style=\"border-color:%s\"><b style=\"color:%s\">%s%s", col, col, uv.glyph, uv.glyph[0] ? " " : "");
            send_all(c, l); html_esc(c, uv.headline); send_all(c, "</b><br>"); html_esc(c, uv.detail); send_all(c, "<br>");
            if (uv.action == ACT_LOGIN) {
                char pu[220]; snprintf(pu, sizeof pu, "%s", fs.portal[0] ? fs.portal : "http://neverssl.com/");
                if (strncmp(pu, "http://", 7) && strncmp(pu, "https://", 8)) snprintf(pu, sizeof pu, "http://neverssl.com/");
                send_all(c, "<b>Slökktu fyrst á farsímagögnum</b> í símanum, annars fer vafrinn framhjá Ferdanet.<br>"
                  "<a class=\"big\" style=\"font-size:20px\" href=\""); html_esc(c, pu);
                send_all(c, "\">Skrá inn &rarr;</a><br><small>Auglýsingavörn er af á meðan. Hún kveikir á sér aftur þegar netið opnast.</small>");
            } else if (uv.action == ACT_PICK_NET) {
                send_all(c, "<a class=\"big\" style=\"font-size:20px\" href=\"/wifi\">Velja net &rarr;</a>");
            } else if (uv.action) {
                const char *v = uv.action == ACT_FLIGHT_OFF ? "fb-flight-off" : uv.action == ACT_RESTART_WIFI ? "fb-restart" : "fb-rejoin";
                snprintf(l, sizeof l, "<form method=\"post\" action=\"/act\" style=\"margin:6px 0 0\"><button class=\"big\" name=\"a\" value=\"%s\">", v);
                send_all(c, l); html_esc(c, uv.action_label); send_all(c, "</button></form>");
            }
            send_all(c, "</div>\n");
        }
    }
    if (access("/run/batt/hung", F_OK) == 0)   /* 8 Dec: battd: fuel gauge driver hung (same words as the screen's strip) */
        send_all(c, "<div class=\"t\" style=\"border-color:#ffb000\"><b style=\"color:#ffb000\">! Rafhlöðumælir hangir</b><br>"
          "Rafhlöðu- og hitatölur eru óþekktar og hleðsla er stöðvuð. Netið virkar. Endurræstu beininn þegar hentar.</div>\n");
    if (access("/run/bt-pair.txt", F_OK) == 0 && access("/run/bt-pair.ans", F_OK) != 0)
        send_all(c, "<a class=\"t\" style=\"border-color:#ffb000\" href=\"/bt\"><b style=\"color:#ffb000\">Bluetooth: sími vill parast</b><br><small>Opnaðu til að staðfesta</small></a>");
    {   /* uplink quality (v3.2 2c) */
        const char *ul; int bars, h = w_uplink(&ul, &bars); char l[600], ss[64], rs[16], fq[16], mb[16], pg[16], ifc[16];
        envval("UPL_SSID", ss, sizeof ss); envval("UPL_RSSI", rs, sizeof rs); envval("UPL_FREQ", fq, sizeof fq);
        envval("UPL_MBPS", mb, sizeof mb); envval("PING_MS", pg, sizeof pg); envval("UPL_IF", ifc, sizeof ifc);
        send_all(c, "<a class=\"tile\" href=\"/d?n=5\" style=\"margin:10px 0\">");
        if (!bars) send_all(c, "<b style=\"color:#e8a838\">Ótengt ytra neti</b><br><span class=\"s\">Veldu Wi-Fi eða Bluetooth</span>");
        else {
            snprintf(l, sizeof l, "<b style=\"color:%s\">%.*s</b> <b>Ytra net: %s</b> <span style=\"float:right\" class=\"big\">%s%s%s%s%s</span><br>",
                     hcol(h), bars, "||||", ul, mb, mb[0] ? " Mbit/s" : "", mb[0] && pg[0] ? " &middot; " : "", pg, pg[0] ? " ms" : "");
            send_all(c, l); send_all(c, "<span class=\"s\">");
            if (!strcmp(ifc, "bnep0")) send_all(c, "Bluetooth-netdeiling úr síma");
            else { html_esc(c, ss); snprintf(l, sizeof l, " &middot; %s dBm &middot; %s GHz", rs, atoi(fq) >= 4900 ? "5" : "2,4"); send_all(c, l); }
            send_all(c, "</span>");
        }
        send_all(c, "</a>");
    }
    {   /* four core tiles (v3.2 2d), same file as the touch screen */
        FILE *fp = fopen("/run/tiles4.txt", "r"); char line[256]; int i = 0;
        static const char *href[4] = { "/d?n=0", "/wifi", "/d?n=3", "/d?n=5" };
        static const char *sub[4] = { "", "/bt", "/d?n=2", "" };
        send_all(c, "<div class=\"grid\">");
        while (fp && i < 4 && fgets(line, sizeof line, fp)) {
            line[strcspn(line, "\r\n")] = 0; char *f[4] = { line, "", "", "" }; int n = 1; char *p = line;
            while (n < 4) { char *b = strchr(p, '|'); if (!b) break; *b = 0; p = b + 1; f[n++] = p; }
            const char *cls = f[0][0] == 'g' ? "g" : f[0][0] == 'a' ? "a" : f[0][0] == 'r' ? "r" : "x";
            send_all(c, "<div class=\"tile\"><a style=\"color:inherit;text-decoration:none\" href=\""); send_all(c, href[i]);
            send_all(c, "\"><span class=\"d "); send_all(c, cls); send_all(c, "\"></span><b>"); html_esc(c, f[1]);
            send_all(c, "</b><br>"); html_esc(c, f[2]); send_all(c, "</a><br>");
            if (sub[i][0]) { send_all(c, "<a class=\"s\" href=\""); send_all(c, sub[i]); send_all(c, "\">"); html_esc(c, f[3]); send_all(c, " &rsaquo;</a>"); }
            else { send_all(c, "<span class=\"s\">"); html_esc(c, f[3]); send_all(c, "</span>"); }
            send_all(c, "</div>"); i++;
        }
        if (fp) fclose(fp);
        send_all(c, "</div>");
    }
    {   /* hardware vitals: three cards with plain words, memory and storage bars */
        char tb[8], tc[8], la[8], ra[8], da[8], rm[12], rt[12], dm[12], dt[12], l[700]; const char *m1, *m2, *m3;
        envval("TEMP_BATT", tb, sizeof tb); envval("TEMP_CPU", tc, sizeof tc); envval("LOAD", la, sizeof la);
        envval("RAM", ra, sizeof ra); envval("DISK", da, sizeof da);
        envval("RAM_MB", rm, sizeof rm); envval("RAM_TOT", rt, sizeof rt); envval("DISK_MB", dm, sizeof dm); envval("DISK_TOT", dt, sizeof dt);
        if (la[0] && tb[0]) {
            int h1 = w_load(atoi(la), &m1), h2 = w_btemp(atoi(tb), &m2), h3 = w_ctemp(atoi(tc), &m3);
            snprintf(l, sizeof l, "<div class=\"grid3\" style=\"margin-top:10px\">"
              "<a class=\"card\" href=\"/trend?v=0\" style=\"margin:0;display:block;color:inherit;text-decoration:none\"><span class=\"d\" style=\"background:%s\"></span><span class=\"s\">Örgjörvaálag</span><br><span class=\"big\">%d %%</span><br><span style=\"color:%s\">%s</span></a>"
              "<a class=\"card\" href=\"/trend?v=1\" style=\"margin:0;display:block;color:inherit;text-decoration:none\"><span class=\"d\" style=\"background:%s\"></span><span class=\"s\">Rafhlöðuhiti</span><br><span class=\"big\">%d &deg;C</span><br><span style=\"color:%s\">%s</span></a>"
              "<a class=\"card\" href=\"/trend?v=2\" style=\"margin:0;display:block;color:inherit;text-decoration:none\"><span class=\"d\" style=\"background:%s\"></span><span class=\"s\">Örgjörvahiti</span><br><span class=\"big\">%d &deg;C</span><br><span style=\"color:%s\">%s</span></a></div>",
              hcol(h1), atoi(la), h1 ? hcol(h1) : "#8cc2f0", m1, hcol(h2), atoi(tb), h2 ? hcol(h2) : "#8cc2f0", m2, hcol(h3), atoi(tc), h3 ? hcol(h3) : "#8cc2f0", m3);
            send_all(c, l);
            int r = atoi(ra), d = atoi(da);
            snprintf(l, sizeof l, "<p style=\"margin:14px 0 0\">Minni %d %% <span class=\"s\" style=\"float:right\">%s/%s MB</span></p><div class=\"bar\"><i style=\"width:%d%%;background:%s\"></i></div>"
              "<p style=\"margin:0\">Geymsla %d %% <span class=\"s\" style=\"float:right\">%s/%s MB</span></p><div class=\"bar\"><i style=\"width:%d%%;background:%s\"></i></div>",
              r, rm, rt, r, hcol(r >= 90 ? 2 : r >= 70), d, dm, dt, d, hcol(d >= 90 ? 2 : d >= 70));
            send_all(c, l);
        }
    }
    send_all(c, "<p><a href=\"/confirm?w=flight\"><button>Flugvélarhamur&hellip;</button></a>"
      "<a href=\"/bt\"><button>Bluetooth</button></a><a href=\"/d?n=4\"><button>Árásarvakt</button></a></p>");
    {   /* software updates */
        char u[200] = ""; FILE *uf = fopen("/run/update-status.txt", "r");
        if (uf) { if (!fgets(u, sizeof u, uf)) u[0] = 0; fclose(uf); }
        u[strcspn(u, "\r\n")] = 0;
        char *bar = strchr(u, '|');
        if (bar) {
            *bar = 0;
            int offer = !strcmp(u, "sec") || !strcmp(u, "opt");
            const char *col = !strcmp(u, "sec") || !strcmp(u, "fail") ? "#ff3030" : offer || !strcmp(u, "busy") ? "#ffb000" : "#8a7d64";
            send_all(c, offer ? "<a class=\"t\" href=\"/confirm?w=update\" style=\"border-color:" : "<p style=\"color:");
            send_all(c, col); send_all(c, offer ? "\"><b style=\"color:" : "\">");
            if (offer) { send_all(c, col); send_all(c, "\">"); }
            html_esc(c, bar + 1);
            send_all(c, offer ? "</b><br><small>Ýttu til að uppfæra</small></a>" : "</p>");
        }
    }
    {   char cur[80] = ""; FILE *zf = fopen("/run/localtz.txt", "r");
        if (zf) { if (!fgets(cur, sizeof cur, zf)) cur[0] = 0; fclose(zf); }
        cur[strcspn(cur, "\r\n")] = 0;
        send_all(c, "<script>(function(){try{var z=Intl.DateTimeFormat().resolvedOptions().timeZone,"
                    "o=-new Date().getTimezoneOffset()*60,cur='"); html_esc(c, cur);
        send_all(c, "';if(z&&cur!==z+' '+o){fetch('/tz',{method:'POST',headers:{'Content-Type':'application/x-www-form-urlencoded'},"
                    "body:'z='+encodeURIComponent(z)+'&o='+o});}}catch(e){}})();</script>");
    }
    send_all(c, "<p><a href=\"/log\">Atburðaskrá &rarr;</a> &middot; <a href=\"/hjalp\">Hvað geri ég ef...? (prentvænt) &rarr;</a></p></body></html>\n");
}
static void page_detail(int c, int n) {
    char path[40], title[64] = "Nánar";
    snprintf(path, sizeof path, "/run/detail-%d.txt", n);
    FILE *fp = fopen(path, "r");
    if (fp) { if (fgets(title, sizeof title, fp)) title[strcspn(title, "\r\n")] = 0; fclose(fp); }
    head(c, title, 0); back(c, "/", "Yfirlit");
    send_all(c, "<h1>"); html_esc(c, title); send_all(c, "</h1>");
    file_pre(c, path, 1);
    if (n == 2) send_all(c, access("/run/adblock-paused", F_OK) == 0
                            ? "<form method=\"post\" action=\"/act\"><button name=\"a\" value=\"adpause-off\">Kveikja á auglýsingavörn aftur</button></form>"
                            : "<form method=\"post\" action=\"/act\"><button name=\"a\" value=\"adpause-on\">Gera hlé á auglýsingavörn í 15 mín.</button></form>"
                              "<p><small>Ef vefsíða virkar ekki vegna varnarinnar. Vörnin kemur sjálf aftur eftir 15 mín.</small></p>");
    if (n == 3) send_all(c, "<form method=\"post\" action=\"/act\"><button name=\"a\" value=\"scan\">Skanna núna</button></form>"
                            "<p><a href=\"/log\">Atburðaskrá &rarr;</a></p>");
    if (n == 5) send_all(c, access("/etc/vpn-on", F_OK) == 0
                            ? "<form method=\"post\" action=\"/act\"><button name=\"a\" value=\"vpn-off\">Slökkva á VPN</button></form>"
                            : "<form method=\"post\" action=\"/act\"><button name=\"a\" value=\"vpn-on\">Kveikja á VPN</button></form>"
                              "<p><small>VPN sendir alla umferð Ferdanet dulkóðaða um heimaþjóninn. Gott á ókunnum netum. "
                              "Á meðan innskráning stendur yfir fer það sjálfkrafa í bið.</small></p>");
    if (n == 5) send_all(c, "<form method=\"post\" action=\"/act\"><button name=\"a\" value=\"report\">Senda bilunarskýrslu</button></form>"
                            "<p><small>Sendir stöðu og nýjustu atburði (án lykilorða og MAC-talna) í greiningu. Svarið kemur sem tilkynning. "
                            "Án nets bíður hún og fer þegar netið kemur.</small></p>");
    if (n == 5) send_all(c, "<form method=\"post\" action=\"/act\"><button name=\"a\" value=\"captive\">Opna fyrir innskráningu (15 mín.)</button></form>"
                            "<p><small>Kveikir sjálfkrafa þegar innskráningarsíða greinist. Þessi hnappur er varaleið ef það gerist ekki.</small></p>");
    send_all(c, "</body></html>\n");
}
static void page_log(int c) {
    head(c, "Atburðaskrá", 0); back(c, "/", "Yfirlit");
    send_all(c, "<h1>Atburðaskrá</h1>");
    file_pre(c, "/run/detail-6.txt", 1);
    send_all(c, "</body></html>\n");
}
/* Ferdabeinir v2: /incidents.md = the incident analysis report written by fb-incident (plain markdown, same auth as the rest) */
static void serve_incidents(int c) {
    FILE *fp = fopen("/var/lib/fb-incidents/gemini-report.md", "r"); char b[1024]; size_t n, tot = 0;
    send_all(c, "HTTP/1.0 200 OK\r\nContent-Type: text/markdown; charset=utf-8\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n");
    if (!fp) { send_all(c, "# Engin atvik skráð\n"); return; }
    while (tot < 200000 && (n = fread(b, 1, sizeof b, fp)) > 0) { send(c, b, n, 0); tot += n; }
    fclose(fp);
}
static void page_confirm(int c, const char *w) {
    int fl = access("/run/flight", F_OK) == 0;
    if (!strcmp(w, "newsession")) {
        head(c, "Ný lota", 0); back(c, "/wifi", "Wi-Fi");
        send_all(c, "<h1>Ný lota?</h1><p>Beinirinn fær nýtt auðkenni og endurræsir sig. Ferdanet dettur út í um 2 mín. "
                    "Á netum með innskráningu þarf oft að skrá sig inn aftur.</p>"
                    "<form method=\"post\" action=\"/act\"><button class=\"big\" name=\"a\" value=\"ns-new\">Já, ný lota</button></form>"
                    "<a href=\"/wifi\"><button class=\"big\">Nei</button></a></body></html>\n");
        return;
    }
    if (!strcmp(w, "update")) {
        char u[200] = ""; FILE *uf = fopen("/run/update-status.txt", "r");
        if (uf) { if (!fgets(u, sizeof u, uf)) u[0] = 0; fclose(uf); }
        char *bar = strchr(u, '|');
        head(c, "Uppfærsla", 0); back(c, "/", "Yfirlit");
        { char k[16] = ""; FILE *kf = fopen("/run/update-kind", "r");
          if (kf) { if (!fgets(k, sizeof k, kf)) k[0] = 0; fclose(kf); }
          if (!strncmp(k, "kernel", 6)) {
              send_all(c, "<h1>Kjarnauppfærsla</h1><p>Beinirinn setur aldrei upp nýjan kjarna sjálfur. Tengdu hann við tölvu með USB og fylgdu "
                          "leiðbeiningunum í kaflanum <i>Updating the kernel</i> á <a href=\"https://github.com/haraldurs-boop/ferdabeinir\">"
                          "github.com/haraldurs-boop/ferdabeinir</a>.</p></body></html>\n");
              return;
          } }
        send_all(c, "<h1>Setja upp uppfærslu?</h1><p>"); html_esc(c, bar ? bar + 1 : "");
        send_all(c, "</p><p>Ferdanet dettur út í 1-2 mín. Ef eitthvað bregst er fyrri útgáfa sett aftur inn.</p>"
                    "<form method=\"post\" action=\"/act\"><button class=\"big\" name=\"a\" value=\"update-yes\">Já, uppfæra</button></form>"
                    "<a href=\"/\"><button class=\"big\">Nei</button></a></body></html>\n");
        return;
    }
    if (!strcmp(w, "flight")) {
        head(c, "Flugvélarhamur", 0); back(c, "/", "Yfirlit");
        send_all(c, fl ? "<h1>Slökkva á flugvélarham?</h1><p>Wi-Fi og Ferdanet kveikjast aftur.</p>"
                       : "<h1>Kveikja á flugvélarham?</h1><p>Wi-Fi og Ferdanet slokkna, og þessi síða hættir að svara þar til slökkt er á honum á skjá beinisins"
                         " (eða yfir Bluetooth-netdeilingu).</p>");
        send_all(c, "<form method=\"post\" action=\"/act\"><button class=\"big\" name=\"a\" value=\"flight-yes\">Já</button></form>"
                    "<a href=\"/\"><button class=\"big\">Nei</button></a></body></html>\n");
    } else {
        head(c, "Gleyma pörun", 0); back(c, "/bt", "Bluetooth");
        send_all(c, "<h1>Gleyma öllum pörunum?</h1><p>Síminn þarf þá að parast aftur áður en netdeiling virkar.</p>"
                    "<form method=\"post\" action=\"/bt-act\"><button class=\"big\" name=\"a\" value=\"forget\">Já, gleyma</button></form>"
                    "<a href=\"/bt\"><button class=\"big\">Nei</button></a></body></html>\n");
    }
}
static void page_bt(int c) {
    char line[300] = "", st[32] = "", txt[200] = "", ip[64] = "", *p, *q;
    FILE *fp = fopen("/run/bt-status.txt", "r");
    if (fp) { if (!fgets(line, sizeof line, fp)) line[0] = 0; fclose(fp); }
    line[strcspn(line, "\r\n")] = 0;
    p = strchr(line, '|');
    if (p) { *p = 0; snprintf(st, sizeof st, "%s", line); q = strchr(p + 1, '|'); if (q) { *q = 0; snprintf(ip, sizeof ip, "%s", q + 1); } snprintf(txt, sizeof txt, "%s", p + 1); }
    head(c, "Bluetooth", 1); back(c, "/", "Yfirlit");
    send_all(c, "<h1>Bluetooth</h1>");
    if (access("/run/bt-pair.txt", F_OK) == 0 && access("/run/bt-pair.ans", F_OK) != 0) {
        char pl[160] = "", *bar; FILE *pf = fopen("/run/bt-pair.txt", "r");
        if (pf) { if (!fgets(pl, sizeof pl, pf)) pl[0] = 0; fclose(pf); }
        pl[strcspn(pl, "\r\n")] = 0; bar = strchr(pl, '|'); if (bar) *bar++ = 0;
        send_all(c, "<div class=\"t\" style=\"border-color:#ffb000\"><b>Para við síma?</b> "); html_esc(c, bar ? bar : "");
        send_all(c, "<p style=\"font-size:48px;color:#ffb000;margin:8px 0\">"); html_esc(c, pl);
        send_all(c, "</p><p>Er sama tala á símanum?</p><form method=\"post\" action=\"/bt-act\">"
                    "<button name=\"a\" value=\"pair-yes\">Já</button><button name=\"a\" value=\"pair-no\">Nei</button></form></div>");
    }
    send_all(c, "<p><span class=\"d "); send_all(c, !strcmp(st, "pan") ? "g" : !strcmp(st, "pairing") ? "a" : !strcmp(st, "ready") ? "g" : "x");
    send_all(c, "\"></span>"); html_esc(c, txt[0] ? txt : "Bluetooth er ekki í gangi"); send_all(c, "</p>");
    if (!strcmp(st, "pan") && ip[0]) { send_all(c, "<p><small>Vefsíða yfir Bluetooth: http://"); html_esc(c, ip); send_all(c, ":8080</small></p>"); }
    send_all(c, "<p><small>Ef Wi-Fi vantar notar Ferdanet netdeilingu símans þíns yfir Bluetooth. Kveiktu á Bluetooth-netdeilingu í símanum.</small></p>"
                "<form method=\"post\" action=\"/bt-act\">"
                "<button class=\"big\" name=\"a\" value=\"discoverable\">Para síma</button>");
    send_all(c, access("/run/bt-force", F_OK) == 0 ? "<button class=\"big\" name=\"a\" value=\"pan-off\">Hætta að nota síma</button>"
                                                    : "<button class=\"big\" name=\"a\" value=\"pan-on\">Nota síma núna</button>");
    send_all(c, "</form><a href=\"/confirm?w=forget\"><button class=\"big\">Gleyma pörun&hellip;</button></a></body></html>\n");
}
static void do_act(const char *body) {
    if (strstr(body, "a=captive")) system("(/bin/sh /etc/captive.sh on >/dev/null 2>&1 &)");
    else if (strstr(body, "a=scan")) system("(/bin/sh /etc/netvakt.sh >/dev/null 2>&1 &)");
    else if (strstr(body, "a=flight-yes")) system("if [ -f /run/flight ]; then (/bin/sh /etc/flight.sh off >/dev/null 2>&1 &); else (/bin/sh /etc/flight.sh on >/dev/null 2>&1 &); fi");
    else if (strstr(body, "a=ns-new")) system("(/bin/sh /etc/newsession.sh new >/dev/null 2>&1 &)");
    else if (strstr(body, "a=ns-reset")) system("(/bin/sh /etc/newsession.sh reset >/dev/null 2>&1 &)");
    else if (strstr(body, "a=vpn-on")) system("(/bin/sh /etc/vpn.sh on >/dev/null 2>&1 &)");
    else if (strstr(body, "a=vpn-off")) system("(/bin/sh /etc/vpn.sh off >/dev/null 2>&1 &)");
    else if (strstr(body, "a=update-yes")) { FILE *uf = fopen("/run/update-cmd", "w"); if (uf) { fputs("apply\n", uf); fclose(uf); } }
    else if (strstr(body, "a=dim")) system("/bin/sh /etc/dim.sh");
    else if (strstr(body, "a=adpause-on")) system("(/bin/sh /etc/fb/adpause.sh on >/dev/null 2>&1 &)");
    else if (strstr(body, "a=adpause-off")) system("(/bin/sh /etc/fb/adpause.sh off >/dev/null 2>&1 &)");
    else if (strstr(body, "a=report")) {   /* 8 Dec: fault report, same as the screen's button; exec'd, no shell */
        pid_t p = fork();
        if (p == 0) { if (fork() != 0) _exit(0); setsid();
            int dn = open("/dev/null", O_RDWR); if (dn >= 0) { dup2(dn, 0); dup2(dn, 1); dup2(dn, 2); }
            execl("/usr/sbin/fb-ctl", "fb-ctl", "report-now", "Bilunarskýrsla úr vefviðmóti", (char *)NULL); _exit(127); }
        if (p > 0) waitpid(p, NULL, 0);
    }
    /* v2 hero actions: the same commands as the screen's buttons (fbtext ui_do_action) */
    else if (strstr(body, "a=fb-rejoin")) system("(/usr/sbin/fb-ctl rejoin >/dev/null 2>&1 &)");
    else if (strstr(body, "a=fb-restart")) system("(/usr/sbin/fb-ctl restart-wifi >/dev/null 2>&1 &)");
    else if (strstr(body, "a=fb-flight-off")) system("(/bin/sh /etc/flight.sh off >/dev/null 2>&1 &)");
}
/* ---- 1 Dec (owner): speed test for the devices on Ferdanet. The router's own test measures its uplink (e.g. 50
 * Mbit/s); a device gets less (one radio carries every byte twice, its signal, CAKE). This measures the real thing:
 * the device's browser downloads N MB of random data from the router and reports Mbit/s. No login (any device on
 * Ferdanet may measure itself); one at a time; served from a child process so the page stays responsive. ---- */
static char client_ip[INET_ADDRSTRLEN];
static double uplink_mbit(void) {   /* this network's measured download (qos-rates.txt: SSID TAB down TAB up) */
    char ss[96] = "", l[256]; FILE *f = fopen("/run/uplink-ssid", "r"); if (f) { if (!fgets(ss, sizeof ss, f)) ss[0] = 0; fclose(f); }
    ss[strcspn(ss, "\n")] = 0; while (strlen(ss) && ss[strlen(ss) - 1] == ' ') ss[strlen(ss) - 1] = 0;
    double v = 0; f = fopen("/etc/qos-rates.txt", "r");
    while (f && fgets(l, sizeof l, f)) { char *t = strchr(l, '\t'); if (!t) continue; *t = 0;
        char *n = l; while (strlen(n) && n[strlen(n) - 1] == ' ') n[strlen(n) - 1] = 0;
        if (ss[0] && !strcmp(n, ss)) v = atof(t + 1); }
    if (f) fclose(f);
    return v;
}
static void page_speed(int c) {
    char b[160]; double up = uplink_mbit();
    head(c, "Hraðapróf", 0);
    send_all(c, "<h2>Hraðapróf</h2><p class=s>Mælir hraðann frá beininum <b>í þetta tæki</b> (20 MB).</p>");
    if (up > 0) { snprintf(b, sizeof b, "<div class=card>Ytra net (mælt af beininum): <span class=big>%.0f Mbit/s</span></div>", up); send_all(c, b); }
    send_all(c, "<div class=card>Til þessa tækis: <span class=big id=r>&ndash;</span><br><small id=h></small></div>"
      "<button class=big id=go onclick=run()>Mæla hraða</button>"
      "<p class=s>Tækið fær oftast minna en ytra netið: sama útvarpið tekur við gögnunum og sendir þau áfram, "
      "svo hvert bæti fer tvisvar um loftið. Fjarlægð og veggir skipta líka máli.</p>"
      "<script>async function run(){var g=document.getElementById('go'),r=document.getElementById('r'),h=document.getElementById('h');"
      "g.disabled=true;r.textContent='mæli...';h.textContent='';try{var t0=performance.now(),res=await fetch('/hradi-gogn?n=20',{cache:'no-store'});"
      "if(!res.ok){r.textContent='upptekið, reyndu aftur eftir smá stund';g.disabled=false;return;}"
      "var rd=res.body.getReader(),n=0;for(;;){var x=await rd.read();if(x.done)break;n+=x.value.length;}"
      "var s=(performance.now()-t0)/1000,m=n*8/s/1e6;r.textContent=m.toFixed(1)+' Mbit/s';"
      "var up=");
    snprintf(b, sizeof b, "%.1f", up); send_all(c, b);
    send_all(c, ";h.textContent=up>0?('Raunhæft á þessu tæki: um '+Math.min(m,up).toFixed(0)+' Mbit/s'):'';"
      "fetch('/hradi-nidurstada',{method:'POST',headers:{'Content-Type':'application/x-www-form-urlencoded'},body:'m='+m.toFixed(1)});}"
      "catch(e){r.textContent='mæling mistókst';}g.disabled=false;}</script>");
    back(c, "/", "Til baka"); send_all(c, "</body></html>");
}
static void serve_speed(int c, int mb) {
    FILE *lk = fopen("/run/speedtest-client.lock", "r");   /* one at a time (a stale lock is ignored after 60 s) */
    struct stat st; if (lk) { fclose(lk); if (stat("/run/speedtest-client.lock", &st) == 0 && time(NULL) - st.st_mtime < 60) {
        send_all(c, "HTTP/1.0 503 Service Unavailable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"); return; } }
    if (mb < 1) mb = 1; if (mb > 50) mb = 50;
    pid_t p = fork();
    if (p != 0) { if (p > 0) waitpid(p, NULL, 0); return; }   /* parent: reap the short-lived child; the grandchild sends */
    if (fork() != 0) _exit(0);   /* grandchild, so nobody has to reap it */
    FILE *l = fopen("/run/speedtest-client.lock", "w"); if (l) fclose(l);
    static char buf[65536]; FILE *r = fopen("/dev/urandom", "r"); if (r) { if (fread(buf, 1, sizeof buf, r) != sizeof buf) {} fclose(r); }
    char h[160]; snprintf(h, sizeof h, "HTTP/1.0 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: %d\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n", mb * 1048576);
    send_all(c, h);
    for (int i = 0; i < mb * 16; i++) if (send(c, buf, sizeof buf, 0) <= 0) break;
    unlink("/run/speedtest-client.lock"); close(c); _exit(0);
}
static void store_speed(const char *req) {
    char *body = strstr(req, "\r\n\r\n"); body = body ? body + 4 : (char *)"";
    char m[16]; get_param(body, "m", m, sizeof m); double v = atof(m);
    if (v <= 0 || v > 2000 || !client_ip[0]) return;
    /* keep one line per device IP: "IP Mbit/s epoch" */
    char lines[64][96]; int n = 0; FILE *f = fopen("/run/client-speed.txt", "r"); char l[96];
    while (f && n < 63 && fgets(l, sizeof l, f)) { char ip[48]; if (sscanf(l, "%47s", ip) == 1 && strcmp(ip, client_ip)) snprintf(lines[n++], sizeof lines[0], "%s", l); }
    if (f) fclose(f);
    f = fopen("/run/client-speed.txt.tmp", "w"); if (!f) return;
    for (int i = 0; i < n; i++) fputs(lines[i], f);
    fprintf(f, "%s %.1f %ld\n", client_ip, v, (long)time(NULL)); fclose(f);
    rename("/run/client-speed.txt.tmp", "/run/client-speed.txt");
}
static void handle(int c) {
    static char req[BUFSZ];
    int n = recv(c, req, sizeof req - 1, 0);
    if (n <= 0) return;
    req[n] = 0;
    {   /* who is asking (for the speed result) */
        struct sockaddr_in pa; socklen_t pl = sizeof pa; client_ip[0] = 0;
        if (getpeername(c, (struct sockaddr *)&pa, &pl) == 0) inet_ntop(AF_INET, &pa.sin_addr, client_ip, sizeof client_ip);
    }
    if (strncmp(req, "GET /hradi-gogn", 15) == 0) { char *q = strstr(req, "n="); serve_speed(c, q ? atoi(q + 2) : 20); return; }
    if (strncmp(req, "GET /hradi", 10) == 0) { page_speed(c); return; }
    if (strncmp(req, "POST /hradi-nidurstada", 22) == 0) {
        if (same_origin(req)) store_speed(req);
        send_all(c, "HTTP/1.0 204 No Content\r\nConnection: close\r\n\r\n"); return; }
    if (try_login(c, req)) return;
    if (!authed(req)) {
        if (strcasestr(req, "\r\nAuthorization: Basic ")) {   /* wrong password from a script */
            send_all(c, "HTTP/1.0 401 Unauthorized\r\nWWW-Authenticate: Basic realm=\"Ferdabeinir\"\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
            return; }
        redirect(c, "/login"); return;
    }
    if (strncmp(req, "GET / ", 6) == 0 || strncmp(req, "GET /index", 10) == 0) { page_status(c); return; }
    if (strncmp(req, "GET /d?n=0", 10) == 0) { page_ferdanet(c); return; }
    if (strncmp(req, "GET /d?n=", 9) == 0) { int n = req[9] - '0'; if (n >= 0 && n <= 6) page_detail(c, n); else redirect(c, "/"); return; }
    if (strncmp(req, "GET /log", 8) == 0) { page_log(c); return; }
    if (strncmp(req, "GET /hjalp", 10) == 0) { page_help(c); return; }
    if (strncmp(req, "GET /incidents.md", 17) == 0) { serve_incidents(c); return; }
    if (strncmp(req, "GET /trend?v=", 13) == 0) { int v = req[13] - '0'; if (v >= 0 && v <= 2) page_trend(c, v); else redirect(c, "/"); return; }
    if (strncmp(req, "GET /bt", 7) == 0) { page_bt(c); return; }
    if (strncmp(req, "GET /confirm?w=forget", 21) == 0) { page_confirm(c, "forget"); return; }
    if (strncmp(req, "GET /confirm?w=update", 21) == 0) { page_confirm(c, "update"); return; }
    if (strncmp(req, "GET /confirm?w=newsession", 25) == 0) { page_confirm(c, "newsession"); return; }
    if (strncmp(req, "GET /confirm", 12) == 0) { page_confirm(c, "flight"); return; }
    if (strncmp(req, "POST ", 5) == 0 && !same_origin(req) && !basic_only(req)) {
        send_all(c, "HTTP/1.0 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"); return;
    }
    if (strncmp(req, "POST /tz", 8) == 0) {
        char *body = strstr(req, "\r\n\r\n"); body = body ? body + 4 : "";
        char z[64], o[16]; get_param(body, "z", z, sizeof z); get_param(body, "o", o, sizeof o);
        store_tz(z, strtol(o, NULL, 10));
        send_all(c, "HTTP/1.0 204 No Content\r\nConnection: close\r\n\r\n"); return;
    }
    if (strncmp(req, "POST /bt-act", 12) == 0) {
        char *body = strstr(req, "\r\n\r\n"); body = body ? body + 4 : "";
        char a[32]; get_param(body, "a", a, sizeof a);
        if (!strcmp(a, "pair-yes")) touch_cmd("/run/bt-pair.ans", "1\n");
        else if (!strcmp(a, "pair-no")) touch_cmd("/run/bt-pair.ans", "0\n");
        else if (!strcmp(a, "discoverable") || !strcmp(a, "pan-on") || !strcmp(a, "pan-off") || !strcmp(a, "forget")) {
            char cmd[40]; snprintf(cmd, sizeof cmd, "%s\n", a); touch_cmd("/run/bt-cmd", cmd);
        }
        redirect(c, "/bt"); return;
    }
    if (strncmp(req, "GET /wifi", 9) == 0) { page_wifi(c); return; }
    if (strncmp(req, "POST /wifi-scan", 15) == 0) {
        if (system("/bin/sh /etc/wifi-net.sh scan") == -1) {}
        send_all(c, "HTTP/1.0 303 See Other\r\nLocation: /wifi\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"); return;
    }
    if (strncmp(req, "POST /wifi-connect", 18) == 0) {
        char *body = strstr(req, "\r\n\r\n"); body = body ? body + 4 : "";
        char ssid[96], psk[96], user[96];
        get_param(body, "ssid", ssid, sizeof ssid); get_param(body, "psk", psk, sizeof psk); get_param(body, "user", user, sizeof user);
        write_secret("/run/wifi-req.ssid", ssid); write_secret("/run/wifi-req.psk", psk);
        if (user[0]) write_secret("/run/wifi-req.user", user);
        memset(psk, 0, sizeof psk); memset(user, 0, sizeof user);
        if (system("(/bin/sh /etc/wifi-net.sh connect >/dev/null 2>&1 &)") == -1) {}
        send_all(c, "HTTP/1.0 303 See Other\r\nLocation: /wifi\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"); return;
    }
    if (strncmp(req, "POST /act", 9) == 0) {
        char *body = strstr(req, "\r\n\r\n"); if (body) body += 4; else body = "";
        do_act(body);
        send_all(c, "HTTP/1.0 303 See Other\r\nLocation: /\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
        return;
    }
    send_all(c, "HTTP/1.0 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
}
int main(void) {
    signal(SIGPIPE, SIG_IGN);
    int s = socket(AF_INET, SOCK_STREAM, 0), one = 1;
    setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    struct sockaddr_in a = {0}; a.sin_family = AF_INET; a.sin_addr.s_addr = htonl(INADDR_ANY); a.sin_port = htons(PORT);
    if (bind(s, (struct sockaddr *)&a, sizeof a) < 0) { perror("bind"); return 1; }
    listen(s, 8);
    for (;;) {
        int c = accept(s, NULL, NULL);
        if (c < 0) continue;
        {   /* 9 Dec review: one connection at a time, so a client that sends nothing (or never reads) must not freeze the
             * web UI for everyone: 5 s to send the request, 10 s per send call (the speed test's 64 KB chunks too) */
            struct timeval rt = { 5, 0 }, wt = { 10, 0 };
            setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &rt, sizeof rt); setsockopt(c, SOL_SOCKET, SO_SNDTIMEO, &wt, sizeof wt); }
        handle(c);
        close(c);
    }
}

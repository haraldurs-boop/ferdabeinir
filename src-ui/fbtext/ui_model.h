/* ui_model.h (8 Dec, UI audit + Neon review): the ONE mapping from the connection state to what the owner sees.
 * Shared by fbtext (screen) and webvakt (web UI), so the two can never word or colour the same state differently.
 * Input: /run/fb-state.env, written only by /etc/state.sh (KEY=value lines). Older than 30 s (by /proc/uptime,
 * never the wall clock) or missing = UNKNOWN.
 * Output: tone (colour meaning), a glyph (colour-blind safe; only "!" and "×": the screen font has no ✓ ✕ ✈), a headline, a detail line, one primary action.
 * Tone rule (Neon): grey = the owner's own choice (flight mode, paused), blue = working on it, amber = needs the
 * owner, red = broken, green = devices have internet. */
#ifndef UI_MODEL_H
#define UI_MODEL_H
#include <stdio.h>
#include <string.h>
#include <stdlib.h>

#ifndef FBSTATE_PATH
#define FBSTATE_PATH "/run/fb-state.env"
#endif

enum ui_tone { UI_OK = 0, UI_WORK, UI_WARN, UI_BAD, UI_NEUTRAL };
enum ui_action { ACT_NONE = 0, ACT_PICK_NET, ACT_LOGIN, ACT_REJOIN, ACT_RESUME, ACT_FLIGHT_OFF, ACT_RESTART_WIFI };

struct fbstate {
    char up[16], reason[96], ifc[8], ssid[96], ip[20], qual[24], portal[200], vpn[16], dns[12];
    int backup, captive, ap, client_ok, probe_stale, seq, valid;
    long ts_mono, since_mono, probe_age;
};

static long ui_mono_now(void) {
    FILE *f = fopen("/proc/uptime", "r"); double u = 0;
    if (f) { if (fscanf(f, "%lf", &u) != 1) u = 0; fclose(f); }
    return (long)u;
}

/* returns 1 when the file was read and is fresh; on failure st->up = "UNKNOWN" */
static int fbstate_load(struct fbstate *st) {
    memset(st, 0, sizeof *st);
    FILE *f = fopen(FBSTATE_PATH, "r"); char ln[320];
    if (f) {
        while (fgets(ln, sizeof ln, f)) {
            ln[strcspn(ln, "\r\n")] = 0;
            char *eq = strchr(ln, '='); if (!eq) continue; *eq = 0; const char *k = ln, *v = eq + 1;
#define S_(name, field) if (!strcmp(k, name)) { snprintf(st->field, sizeof st->field, "%s", v); continue; }
#define I_(name, field) if (!strcmp(k, name)) { st->field = atol(v); continue; }
            S_("UP", up) S_("UP_REASON", reason) S_("UP_IF", ifc) S_("UP_SSID", ssid) S_("UP_IP", ip) S_("UP_QUAL", qual)
            S_("PORTAL_URL", portal) S_("VPN", vpn) S_("DNS", dns)
            I_("UP_BACKUP", backup) I_("CAPTIVE", captive) I_("AP", ap) I_("CLIENT_NET_OK", client_ok)
            I_("PROBE_STALE", probe_stale) I_("SEQ", seq) I_("TS_MONO", ts_mono) I_("SINCE_MONO", since_mono)
            I_("PROBE_AGE", probe_age)
#undef S_
#undef I_
        }
        fclose(f);
    }
    long now = ui_mono_now();
    st->valid = st->up[0] && st->ts_mono > 0 && now - st->ts_mono <= 30 && now >= st->ts_mono - 2;
    if (!st->valid) snprintf(st->up, sizeof st->up, "UNKNOWN");
    return st->valid;
}

struct ui_view {
    int tone; const char *glyph;
    char headline[120];      /* the one sentence: answers "do my devices have internet?" */
    char detail[200];        /* what / where / what to do next */
    int action; const char *action_label;   /* ACT_NONE: no primary button */
};

/* how long the current state has lasted, seconds */
static long ui_state_age(const struct fbstate *st) { return st->valid ? ui_mono_now() - st->since_mono : 0; }

static void ui_view_of(const struct fbstate *st, struct ui_view *v) {
    memset(v, 0, sizeof *v); v->tone = UI_NEUTRAL; v->glyph = ""; v->action = ACT_NONE; v->action_label = "";
    const char *ss = st->ssid[0] ? st->ssid : "netið";
    const char *u = st->up;
    if (!strcmp(u, "OK")) {
        if (st->ap) {
            v->tone = UI_OK; v->glyph = "";
            snprintf(v->headline, sizeof v->headline, "%s", st->backup ? "Netið virkar (varanet)" : "Netið virkar");
            snprintf(v->detail, sizeof v->detail, "%s%s%s", st->backup && !strcmp(st->ifc, "bnep0") ? "Net úr símanum" : ss,
                     st->qual[0] ? " · " : "", st->qual);
        } else {
            v->tone = UI_BAD; v->glyph = "×";
            snprintf(v->headline, sizeof v->headline, "Ferdanet er ekki í loftinu");
            snprintf(v->detail, sizeof v->detail, "Síminn er á netinu (%s) en tækin þín ná ekki sambandi", ss);
            v->action = ACT_RESTART_WIFI; v->action_label = "Endurræsa Wi-Fi";
        }
    } else if (!strcmp(u, "PORTAL")) {
        v->tone = UI_WARN; v->glyph = "!";
        snprintf(v->headline, sizeof v->headline, "%s vill innskráningu", ss);
        snprintf(v->detail, sizeof v->detail, "Skráðu þig inn hér á skjánum, eða í símanum þínum á Ferdanet");
        v->action = ACT_LOGIN; v->action_label = "Skrá inn";
    } else if (!strcmp(u, "NO_INTERNET")) {
        v->tone = UI_WARN; v->glyph = "!";
        snprintf(v->headline, sizeof v->headline, "Tengt, en ekkert internet");
        snprintf(v->detail, sizeof v->detail, "%s svarar ekki út á netið%s%s", ss, st->reason[0] ? " · " : "", st->reason);
        v->action = ACT_REJOIN; v->action_label = "Tengjast aftur";
    } else if (!strcmp(u, "CHECKING")) {
        v->tone = UI_WORK; v->glyph = "";
        snprintf(v->headline, sizeof v->headline, "Athuga tenginguna");
        snprintf(v->detail, sizeof v->detail, "%s%s", ss, st->probe_stale ? " · vaktin hefur ekki svarað lengi" : "");
    } else if (!strcmp(u, "NO_IP")) {
        int slow = ui_state_age(st) > 30;
        v->tone = slow ? UI_WARN : UI_WORK; v->glyph = slow ? "!" : "";
        snprintf(v->headline, sizeof v->headline, "%s", slow ? "Netið gefur ekki vistfang" : "Bíð eftir vistfangi");
        snprintf(v->detail, sizeof v->detail, "%s", ss);
        if (slow) { v->action = ACT_REJOIN; v->action_label = "Tengjast aftur"; }
    } else if (!strcmp(u, "ASSOCIATING")) {
        v->tone = UI_WORK; v->glyph = "";
        snprintf(v->headline, sizeof v->headline, "Tengist");
        snprintf(v->detail, sizeof v->detail, "%s", st->reason[0] ? st->reason : ss);
    } else if (!strcmp(u, "NO_LINK")) {
        v->tone = UI_BAD; v->glyph = "×";
        snprintf(v->headline, sizeof v->headline, "Ekki tengt neti");
        snprintf(v->detail, sizeof v->detail, "Veldu net af listanum");
        v->action = ACT_PICK_NET; v->action_label = "Velja net";
    } else if (!strcmp(u, "PAUSED")) {
        v->tone = UI_NEUTRAL; v->glyph = "";
        snprintf(v->headline, sizeof v->headline, "Aftengt (þú aftengdir)");
        snprintf(v->detail, sizeof v->detail, "Ferdanet er í loftinu en án internets");
        v->action = ACT_RESUME; v->action_label = "Tengjast aftur";
    } else if (!strcmp(u, "FLIGHT")) {
        v->tone = UI_NEUTRAL; v->glyph = "";
        snprintf(v->headline, sizeof v->headline, "Flugvélarhamur");
        snprintf(v->detail, sizeof v->detail, "Slökkt á Wi-Fi");
        v->action = ACT_FLIGHT_OFF; v->action_label = "Kveikja á Wi-Fi";
    } else if (!strcmp(u, "RESTARTING")) {
        v->tone = UI_WORK; v->glyph = "";
        snprintf(v->headline, sizeof v->headline, "Endurræsi Wi-Fi");
        snprintf(v->detail, sizeof v->detail, "Ferdanet getur dottið út í smástund");
    } else {
        v->tone = UI_NEUTRAL; v->glyph = "";
        snprintf(v->headline, sizeof v->headline, "Staðan er óþekkt");
        snprintf(v->detail, sizeof v->detail, "Ástandsvaktin svarar ekki");
        v->action = ACT_RESTART_WIFI; v->action_label = "Endurræsa Wi-Fi";
    }
}
#endif

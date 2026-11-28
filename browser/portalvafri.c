/*
 * portalvafri: single-purpose login-page browser for the travel router (runs inside the Debian
 * chroot on Xorg/fbdev). Ephemeral WebKit context: no cookies, cache, history or downloads kept.
 * Top bar: address, Back, Reload, keyboard toggle, Loka. "Loka" (or the window closing) quits;
 * the launcher script then kills the whole session and wipes the temporary profile.
 * Built without GTK headers: only the few functions used are declared (opaque pointers).
 *   portalvafri URL [REPLAY.json]
 * "Muna" (28 Nov): when switched on, the clicks and form fields the user gives the login page are
 * printed as "RECIPE <json>" lines (never passwords, codes, card numbers or hidden fields); browser.sh
 * keeps them per network. With REPLAY.json the same steps are done again by themselves.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <signal.h>
#include <unistd.h>
#include <sys/wait.h>
#include <grp.h>

typedef void *P; typedef int gboolean; typedef unsigned long gulong;
extern void gtk_init(int *, char ***);
extern P gtk_window_new(int);
extern void gtk_window_set_default_size(P, int, int);
extern void gtk_window_set_title(P, const char *);
extern void gtk_window_fullscreen(P);
extern P gtk_box_new(int, int);
extern P gtk_button_new_with_label(const char *);
extern P gtk_label_new(const char *);
extern void gtk_label_set_text(P, const char *);
extern void gtk_label_set_ellipsize(P, int);
extern void gtk_label_set_xalign(P, float);
extern void gtk_box_pack_start(P, P, gboolean, gboolean, unsigned);
extern void gtk_container_add(P, P);
extern void gtk_widget_show_all(P);
extern void gtk_widget_set_size_request(P, int, int);
extern void gtk_main(void);
extern void gtk_main_quit(void);
extern P gtk_css_provider_new(void);
extern gboolean gtk_css_provider_load_from_data(P, const char *, long, P);
extern P gdk_screen_get_default(void);
extern void gtk_style_context_add_provider_for_screen(P, P, unsigned);
extern gulong g_signal_connect_data(P, const char *, void (*)(void), P, P, int);
extern P webkit_web_context_new_ephemeral(void);
extern P webkit_web_view_new_with_context(P);
extern void webkit_web_view_load_uri(P, const char *);
extern void webkit_web_view_go_back(P);
extern void webkit_web_view_reload(P);
extern const char *webkit_web_view_get_uri(P);
extern void webkit_web_context_set_cache_model(P, int);
extern P webkit_web_view_get_user_content_manager(P);
extern gboolean webkit_user_content_manager_register_script_message_handler(P, const char *, const char *);
extern P webkit_user_script_new(const char *, int, int, P, P);
extern void webkit_user_content_manager_add_script(P, P);
extern P webkit_javascript_result_get_js_value(P);
extern char *jsc_value_to_string(P);
extern void g_free(P);
extern void gtk_button_set_label(P, const char *);

/* recorder: what the user clicks and types on the login page, minus anything secret */
static const char *JS_REC =
"(function(){if(window.__fbRec)return;window.__fbRec=1;"
"var bad=/pass|pwd|code|otp|sms|pin|token|card|cvv|kort|lykil|secret/i;"
"function lab(e){return((e.innerText||e.value||e.getAttribute('aria-label')||'')+'').trim().slice(0,60);}"
"function fields(f){var a=[];if(!f)return a;var l=f.querySelectorAll('input,select,textarea');"
" for(var i=0;i<l.length&&a.length<20;i++){var e=l[i],t=(e.type||'').toLowerCase(),n=e.name||e.id;"
"  if(!n||t=='password'||t=='hidden'||t=='submit'||t=='button'||t=='image'||t=='file'||bad.test(n)||bad.test(e.placeholder||'')||bad.test(e.autocomplete||''))continue;"
"  if(t=='checkbox'||t=='radio'){if(e.checked)a.push({n:n,t:t,v:e.value});continue;}"
"  if(e.value)a.push({n:n,t:t,v:String(e.value).slice(0,100)});}return a;}"
"function send(o){o.h=location.host;o.p=location.pathname;try{window.webkit.messageHandlers.fb.postMessage(JSON.stringify(o));}catch(x){}}"
"document.addEventListener('click',function(ev){var el=ev.target.closest&&ev.target.closest('button,input[type=submit],input[type=button],input[type=image],[role=button]');"
" if(!el)return;send({c:{id:el.id||'',name:el.name||'',text:lab(el)},f:fields(el.form||(el.closest&&el.closest('form')))});},true);"
"document.addEventListener('submit',function(ev){send({s:1,f:fields(ev.target)});},true);"
"})();";
/* replayer: the remembered steps for this page, once (twice at most) per page */
static const char *JS_PLAY =
"(function(){var A=window.__fbReplay||[];if(!A.length||window.__fbDone)return;window.__fbDone=1;"
"var k='fbrep:'+location.host+location.pathname,n=0;try{n=+sessionStorage.getItem(k)||0;}catch(x){}"
"if(n>=2)return;try{sessionStorage.setItem(k,n+1);}catch(x){}"
"var acts=A.filter(function(a){return a.h==location.host&&a.p==location.pathname;});if(!acts.length)return;"
"setTimeout(function(){acts.forEach(function(a,i){setTimeout(function(){"
" (a.f||[]).forEach(function(f){var e=document.getElementsByName(f.n)[0]||document.getElementById(f.n);if(!e)return;"
"  if(f.t=='checkbox'||f.t=='radio'){if(!e.checked)e.click();}else{e.value=f.v;e.dispatchEvent(new Event('input',{bubbles:true}));e.dispatchEvent(new Event('change',{bubbles:true}));}});"
" var c=a.c,el=null;if(c){el=(c.id&&document.getElementById(c.id))||(c.name&&document.getElementsByName(c.name)[0]);"
"  if(!el){var q=document.querySelectorAll('button,input[type=submit],input[type=button],input[type=image],[role=button]');"
"   for(var j=0;j<q.length;j++){var t=((q[j].innerText||q[j].value||'')+'').trim().slice(0,60);if(t&&t==c.text){el=q[j];break;}}}"
"  if(el)el.click();}"
" else if(a.s){var fm=document.forms[0];if(fm){if(fm.requestSubmit)fm.requestSubmit();else fm.submit();}}"
"},i*700);});},1500);})();";
static int muna;
static P bmuna;
static void on_muna(void) { muna = !muna; gtk_button_set_label(bmuna, muna ? "Muna: \xc3\xa1" : "Muna"); printf("MUNA %d\n", muna); fflush(stdout); }
static void on_msg(P ucm, P res) {
    (void)ucm; if (!muna) return;
    char *j = jsc_value_to_string(webkit_javascript_result_get_js_value(res));
    if (j) { if (!strchr(j, '\n') && strlen(j) < 4000) { printf("RECIPE %s\n", j); fflush(stdout); } g_free(j); }
}

static P view, addr, win;
extern void gtk_window_present(P);
extern void gtk_widget_grab_focus(P);
extern unsigned g_timeout_add(unsigned, int (*)(P), P);
/* the keyboard window takes the X focus when it maps: give it back to the page so typing lands there */
static int refocus(P unused) { (void)unused; gtk_window_present(win); gtk_widget_grab_focus(view); return 0; }
static pid_t kbd;

static void on_quit(void) { if (kbd > 0) kill(kbd, SIGTERM); gtk_main_quit(); }
static void on_back(void) { webkit_web_view_go_back(view); }
static void on_reload(void) { webkit_web_view_reload(view); }
static void on_kbd(void)
{
    if (kbd > 0) { kill(kbd, SIGTERM); waitpid(kbd, NULL, 0); kbd = 0; return; }
    kbd = fork();
    if (kbd == 0) { execlp("matchbox-keyboard", "matchbox-keyboard", "is", (char *)0); _exit(1); }
    g_timeout_add(800, refocus, NULL); g_timeout_add(1800, refocus, NULL);
}
static void on_uri(P v) { const char *u = webkit_web_view_get_uri(v); gtk_label_set_text(addr, u ? u : ""); }

int main(int argc, char **argv)
{
    const char *url = argc > 1 ? argv[1] : "http://example.com/";
    if (strncmp(url, "http://", 7) && strncmp(url, "https://", 8)) url = "http://example.com/";
    if (getuid() == 0) {   /* never browse a stranger's login page as root: drop to nobody first */
        gid_t inet = 3003;   /* Android kernel (PARANOID_NETWORK): only group inet may open network sockets */
        if (setgroups(1, &inet) || setgid(65534) || setuid(65534) || setuid(0) == 0) { fprintf(stderr, "cannot drop root\n"); return 1; }
    }
    gtk_init(&argc, &argv);
    P css = gtk_css_provider_new();
    gtk_css_provider_load_from_data(css,
        "window, box { background: #000; }"
        "button { background: #111; color: #8cc2f0; border: 1px solid #7aa2c8; border-radius: 3px; font-size: 13px; padding: 3px 7px; min-height: 26px; }"
        "button#loka { color: #ffb000; border-color: #ffb000; font-weight: bold; }"
        "label { color: #7aa2c8; font-size: 9px; }", -1, NULL);   /* sizes in GDK_SCALE=2 units */
    gtk_style_context_add_provider_for_screen(gdk_screen_get_default(), css, 800);

    win = gtk_window_new(0);
    gtk_window_set_title(win, "Innskráning");
    gtk_window_set_default_size(win, 360, 640);
    P vbox = gtk_box_new(1, 0), bar = gtk_box_new(0, 4);
    P bback = gtk_button_new_with_label("\xe2\x86\x90"), brel = gtk_button_new_with_label("\xe2\x86\xbb");
    P bkbd = gtk_button_new_with_label("\xe2\x8c\xa8"), bloka = gtk_button_new_with_label("Loka");
    bmuna = gtk_button_new_with_label("Muna");
    extern void gtk_widget_set_name(P, const char *); gtk_widget_set_name(bloka, "loka");
    addr = gtk_label_new(url); gtk_label_set_ellipsize(addr, 3); gtk_label_set_xalign(addr, 0.0f);
    gtk_box_pack_start(bar, bback, 0, 0, 0); gtk_box_pack_start(bar, brel, 0, 0, 0);
    gtk_box_pack_start(bar, addr, 1, 1, 6); gtk_box_pack_start(bar, bkbd, 0, 0, 0); gtk_box_pack_start(bar, bmuna, 0, 0, 0); gtk_box_pack_start(bar, bloka, 0, 0, 0);
    gtk_widget_set_size_request(bar, -1, 34);

    P ctx = webkit_web_context_new_ephemeral();          /* nothing is written to disk */
    webkit_web_context_set_cache_model(ctx, 0);          /* WEBKIT_CACHE_MODEL_DOCUMENT_VIEWER: minimal */
    view = webkit_web_view_new_with_context(ctx);
    gtk_box_pack_start(vbox, bar, 0, 0, 0); gtk_box_pack_start(vbox, view, 1, 1, 0);
    {   /* recorder always present (prints only while "Muna" is on); replayer when a recipe was given */
        P ucm = webkit_web_view_get_user_content_manager(view);
        webkit_user_content_manager_register_script_message_handler(ucm, "fb", NULL);
        g_signal_connect_data(ucm, "script-message-received::fb", (void (*)(void))on_msg, NULL, NULL, 0);
        webkit_user_content_manager_add_script(ucm, webkit_user_script_new(JS_REC, 0, 1, NULL, NULL));   /* all frames, document end */
        if (argc > 2) {
            FILE *rf = fopen(argv[2], "r"); static char rp[20000]; size_t n = rf ? fread(rp, 1, sizeof rp - 1, rf) : 0; if (rf) fclose(rf);
            if (n > 2 && rp[0] == '[') {
                rp[n] = 0; static char js[21000]; snprintf(js, sizeof js, "window.__fbReplay=%s;", rp);
                webkit_user_content_manager_add_script(ucm, webkit_user_script_new(js, 0, 0, NULL, NULL));       /* document start */
                webkit_user_content_manager_add_script(ucm, webkit_user_script_new(JS_PLAY, 0, 1, NULL, NULL));
                printf("REPLAY %zu\n", n); fflush(stdout);
            }
        }
    }
    gtk_container_add(win, vbox);

    g_signal_connect_data(bloka, "clicked", on_quit, NULL, NULL, 0);
    g_signal_connect_data(bback, "clicked", on_back, NULL, NULL, 0);
    g_signal_connect_data(brel, "clicked", on_reload, NULL, NULL, 0);
    g_signal_connect_data(bkbd, "clicked", on_kbd, NULL, NULL, 0);
    g_signal_connect_data(bmuna, "clicked", on_muna, NULL, NULL, 0);
    g_signal_connect_data(view, "notify::uri", (void (*)(void))on_uri, NULL, NULL, 0);
    g_signal_connect_data(win, "destroy", on_quit, NULL, NULL, 0);

    gtk_widget_show_all(win);
    gtk_window_fullscreen(win);
    webkit_web_view_load_uri(view, url);
    gtk_main();
    return 0;
}

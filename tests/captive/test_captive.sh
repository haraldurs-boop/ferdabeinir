#!/bin/sh
# portal.sh try-accept (strict auto-accept) and captive.sh (15 min. window) against mock HTTP and mock helper scripts.
ROOT=${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}; export ROOT
. "$ROOT/tests/lib/t.sh"
MD=$ROOT/tests/captive/mock
PORTAL=$ROOT/rootfs/etc/fb/portal.sh; CAPTIVE=$ROOT/rootfs/etc/captive.sh
GS=http://connectivitycheck.gstatic.com/generate_204
LOGIN=http://login.hotel.test/portal

setup() {
  t_setup; t_uptime 1000
  SC=$MOCK/scripts; mkdir -p "$SC"
  for n in ev vpn vpnguard clock recipe adblock-strong; do cp "$MD/logger.sh" "$SC/$n.sh"; done
  for n in kill dnsmasq iw; do cp "$MD/logger.sh" "$SC/$n"; done
  cp "$MD/ps.sh" "$SC/ps"; chmod +x "$SC"/*
  : > $MOCK/calls; : > $MOCK/routes; : > $MOCK/posts.log; : > $MOCK/req.log
  printf 'nameserver 10.0.0.1\n' > $T_DIR/etc/resolv.conf; printf 'interface=ap0\naddn-hosts=/x\n' > $T_DIR/etc/dnsmasq-ap.conf
  echo Hotel > $T_DIR/run/uplink-ssid
  export FB_HTTP_GET=$MD/get.sh FB_HTTP_POST=$MD/post.sh FB_SLEEP=$MD/sleep.sh FB_SCRIPTS=$SC FB_PORTAL=$PORTAL
  export FB_KILL=$SC/kill FB_PS=$SC/ps FB_DNSMASQ=$SC/dnsmasq FB_IW=$SC/iw FB_KMSG=$T_DIR/kmsg FB_NO_SPAWN=1
}
route() { echo "$1|$2|$3|$4" >> $MOCK/routes; }
page() {   # page BODY : the login page behind the gstatic redirect
  printf '%s' "$1" > $T_DIR/page.html
  route "$GS" 302 "$LOGIN" ""; route "$LOGIN" 200 "" "$T_DIR/page.html"
}
try() { sh "$PORTAL" try-accept; echo $? > $T_DIR/rc; }
fblog() { cat "$FB_PREFIX/var/log/fb.log" 2>/dev/null; }
nposts() { wc -l < $MOCK/posts.log | tr -d ' '; }
FORM_OK='<html><head><title>Hotel WiFi</title></head><body><form method="post" action="/accept?x=1&amp;y=2"><input type="hidden" name="token" value="abc123"><input type="hidden" name="mac" value="aa:bb"><input type="checkbox" name="terms" value="yes"><input type="checkbox" name="agree"><input type="submit" name="go" value="Connect now"></form></body></html>'

# (a) already online
setup; echo "204" > $MOCK/probe-seq; try
eq "$(cat $T_DIR/rc)" 2 "(a) 204 -> exit 2, nothing attempted"; eq "$(nposts)" 0 "(a) no POST"
eq "$(grep -c . $MOCK/req.log)" 1 "(a) only the probe was fetched"
check "(a) decision logged" sh -c "grep -q 'decision=none reason=already-online' $FB_PREFIX/var/log/fb.log"
t_teardown

# (b) simple accept-terms form
setup; page "$FORM_OK"; echo "http://login.hotel.test/accept?x=1&y=2" > $MOCK/post_ok; try
eq "$(cat $T_DIR/rc)" 0 "(b) accepted, exit 0"; eq "$(nposts)" 1 "(b) exactly one POST"
eq "$(cat $MOCK/posts.log)" "POST http://login.hotel.test/accept?x=1&y=2 token=abc123&mac=aa%3Abb&terms=yes&agree=on&go=Connect%20now" "(b) right action and fields"
check "(b) accept logged with status/redirect host/title" sh -c "grep -q 'http_status=200 redirect_host=login.hotel.test title=\"Hotel WiFi\" decision=accept' $FB_PREFIX/var/log/fb.log"
t_teardown
# (b2) POST that does not bring 204: no retry
setup; page "$FORM_OK"; try
eq "$(cat $T_DIR/rc)" 1 "(b2) no 204 after POST -> not accepted"; eq "$(nposts)" 1 "(b2) still only one POST"
t_teardown
# (b3) relative action, same-host absolute action, redirect host allowed; POST without action = same URL
setup; page '<form method=POST><input type=hidden name=a value=1><button name=b value=2>OK</button></form>'; echo "$LOGIN" > $MOCK/post_ok; try
eq "$(cat $T_DIR/rc)" 0 "(b3) no action -> same URL, <button> submit"; eq "$(cat $MOCK/posts.log)" "POST $LOGIN a=1&b=2" "(b3) body"
t_teardown

# (c) refusals: no POST, reason logged, 15 min window opened
refuse() {   # name reason html
  setup; page "$3"; echo "any" > $MOCK/post_ok
  sh "$CAPTIVE" portal >/dev/null 2>&1
  eq "$(nposts)" 0 "(c) $1: no POST"
  check "(c) $1: reason $2 logged" sh -c "grep -q 'decision=reject reason=$2' $FB_PREFIX/var/log/fb.log"
  check "(c) $1: captive mode open" test -f "$FB_PREFIX/run/captive"
  check "(c) $1: message says 15 mín." sh -c "grep -q 'ev .*15 mín' $MOCK/calls"
  t_teardown
}
refuse password password-field '<form method="post" action="/l"><input type="hidden" name="u" value="1"><input type="password" name="p"><input type="submit"></form>'
refuse email personal-data-field '<form method="post" action="/l"><input type="email" name="x"><input type="submit"></form>'
refuse email-name personal-data-field '<form method="post" action="/l"><input type="text" name="guest_email"><input type="submit"></form>'
refuse room personal-data-field '<form method="post" action="/l"><input type="text" name="roomnumber"><input type="submit"></form>'
refuse zimmer personal-data-field '<form method="post" action="/l"><input type="text" id="Zimmer"><input type="submit"></form>'
refuse lastname personal-data-field '<form method="post" action="/l"><input type="text" name="Nachname"><input type="submit"></form>'
refuse phone personal-data-field '<form method="post" action="/l"><input type="text" name="phone"><input type="submit"></form>'
refuse card personal-data-field '<form method="post" action="/l"><input type="hidden" name="card"><input type="submit"></form>'
refuse plaintext needs-user-input '<form method="post" action="/l"><input type="text" name="note"><input type="submit"></form>'
refuse voucher payment-or-voucher '<p>Enter your voucher at reception</p><form method="post" action="/l"><input type="hidden" name="t" value="1"><input type="submit" value="Connect"></form>'
refuse price payment-or-voucher '<p>Premium access 9.90 EUR per day</p><form method="post" action="/l"><input type="hidden" name="t" value="1"><input type="submit" value="Connect"></form>'
refuse euro payment-or-voucher '<p>Fast WiFi €5</p><form method="post" action="/l"><input type="hidden" name="t" value="1"><input type="submit" value="Go"></form>'
refuse two-buttons several-submit-buttons '<form method="post" action="/l"><input type="hidden" name="t" value="1"><input type="submit" name="free" value="30 min"><input type="submit" name="long" value="24 h"></form>'
refuse captcha captcha '<form method="post" action="/l"><div class="g-recaptcha"></div><input type="submit"></form>'
refuse turnstile captcha '<script src="https://challenges.cloudflare.com/turnstile/v0/api.js"></script><form method="post" action="/l"><input type="submit"></form>'
refuse js-only script-builds-or-submits-form '<html><body><div id=x></div><script>document.getElementById("x").innerHTML="<form>";</script></body></html>'
refuse no-form no-static-form '<html><body><script>location.href="/x"</script>Please wait</body></html>'
refuse js-built script-builds-or-submits-form '<form method="post" action="/l"><input type="submit"></form><script>document.forms[0].submit()</script>'
refuse js-onclick inline-javascript '<form method="post" action="/l"><input type="submit" onclick="doit()"></form>'
refuse js-onsubmit inline-javascript '<form method="post" action="/l" onsubmit="return f()"><input type="submit"></form>'
refuse js-button script-button '<form method="post" action="/l"><input type="button" value="Go"></form>'
refuse js-action javascript-action '<form method="post" action="javascript:go()"><input type="submit"></form>'
refuse noscript noscript-needs-js '<noscript>Please enable JavaScript to continue</noscript><form method="post" action="/l"><input type="submit"></form>'
refuse two-forms multiple-forms '<form method="post"><input type="submit"></form><form method="post"><input type="submit"></form>'
refuse get-form method-not-post '<form action="/l"><input type="submit"></form>'
refuse foreign action-foreign-host '<form method="post" action="http://evil.test/steal"><input type="hidden" name="a" value="1"><input type="submit"></form>'
refuse foreign2 action-foreign-host '<form method="post" action="//evil.test/steal"><input type="submit"></form>'
refuse ftp action-not-http '<form method="post" action="ftp://login.hotel.test/x"><input type="submit"></form>'

# (d) hostile HTML: nothing executed, sanitised log
setup
printf '<html><head><title>Evil \001\002 $(touch %s/pwn1) `touch %s/pwn2` "q" \\ %s</title></head><body>\n<form method="post" action="/a">\n<input type="hidden" name="n$(touch %s/pwn3)" value="$(touch %s/pwn4) `touch %s/pwn5` &quot;x&quot; '"'"'y'"'"'\nline2 ; rm -rf /">\n<input type="submit" name="s" value="`id`"></form></body></html>' \
  "$T_DIR" "$T_DIR" "$(printf 'A%.0s' $(seq 1 300))" "$T_DIR" "$T_DIR" "$T_DIR" > $T_DIR/page.html
route "$GS" 302 "$LOGIN" ""; route "$LOGIN" 200 "" "$T_DIR/page.html"; echo "http://login.hotel.test/a" > $MOCK/post_ok
try
eq "$(cat $T_DIR/rc)" 0 "(d) hostile but harmless form accepted"
check "(d) nothing executed" sh -c "! ls $T_DIR/pwn* >/dev/null 2>&1"
check "(d) POST data is percent-encoded only" sh -c "grep -qE '^POST [^ ]+ [A-Za-z0-9%._~=&-]+\$' $MOCK/posts.log"
check "(d) \$( and backtick encoded in the body" sh -c "grep -q '%24%28touch' $MOCK/posts.log && grep -q '%60touch' $MOCK/posts.log && grep -q '%22x%22' $MOCK/posts.log"
check "(d) log has no control characters" sh -c "! tr -d '\n' < $FB_PREFIX/var/log/fb.log | grep -q '[[:cntrl:]]'"
check "(d) log has no backtick, \$ or backslash from the title" sh -c "! grep -q '[\`\$\\\\]' $FB_PREFIX/var/log/fb.log"
tl=$(sed -n 's/.*title="\([^"]*\)".*/\1/p' $FB_PREFIX/var/log/fb.log | head -n 1 | awk '{print length($0)}')
check "(d) title <= 120 chars" test "${tl:-999}" -le 120
t_teardown
# (d2) hostile redirect: javascript: / ftp location, too many redirects
setup; route "$GS" 302 "javascript:alert(1)" ""; try; eq "$(cat $T_DIR/rc)" 1 "(d2) javascript: redirect refused"; eq "$(nposts)" 0 "(d2) no POST"; t_teardown
setup; route "$GS" 302 "http://a.test/1" ""; route "http://a.test/1" 302 "http://a.test/2" ""; route "http://a.test/2" 302 "http://a.test/3" ""; route "http://a.test/3" 302 "http://a.test/4" ""
try; check "(d2) 4 redirects refused" sh -c "grep -q 'reason=too-many-redirects' $FB_PREFIX/var/log/fb.log"; t_teardown

# (e) window timing (fake uptime; the sleep mock advances it)
winsetup() { setup; unset FB_NO_SPAWN; . "$FB_LIB"; fb_flag_set captive; : > $MOCK/probe-seq; }
runwait() { sh "$CAPTIVE" wait >/dev/null 2>&1; }
upof() { awk -v n="$1" '$2==n {print $1; exit}' $MOCK/calls; }
winsetup; yes 302 | head -n 200 > $MOCK/probe-seq; : > $MOCK/skew; FB_CAPTIVE_MAX_EXT=1 runwait
check "(e) still on at 899 s (a probe saw the flag at +899)" grep -q "^1899 GET $GS flag=on" $MOCK/req.log
eq "$(grep ' ev ' $MOCK/calls | grep -c 'framlengt um 15 mín')" 1 "(e) page still there at 900 s: extended once (cap 1)"
eq "$(grep ' ev ' $MOCK/calls | grep 'framlengt' | cut -d' ' -f1)" 1900 "(e) extended at exactly 900 s"
check "(e) no DNS flush at the extension (still on at +1000)" grep -q "^2[0-9][0-9][0-9] GET $GS flag=on" $MOCK/req.log
eq "$(grep ' ev ' $MOCK/calls | grep -c '15 mín. liðnar')" 1 "(e) 15 min. end message once"
eq "$(grep ' ev ' $MOCK/calls | grep '15 mín. liðnar' | cut -d' ' -f1)" 2800 "(e) switched off after the capped extension (1800 s)"
check "(e) flag gone" test ! -e "$FB_PREFIX/run/captive"
check "(e) dnsmasq flushed (SIGHUP) on exit" grep -q 'kill .* -HUP 123' $MOCK/calls
t_teardown


t_teardown
winsetup; printf '204\n204\n' > $MOCK/probe-seq; runwait
a=$(grep "GET $GS" $MOCK/req.log | cut -d' ' -f1 | sed -n 1p); b=$(grep "GET $GS" $MOCK/req.log | cut -d' ' -f1 | sed -n 2p)
eq "$((b - a))" 30 "(e) the two 204 probes are 30 s apart"
check "(e) ended after two 204s, long before 900 s" test "$(cut -d. -f1 $FB_UPTIME)" -lt 1100
check "(e) clock sync run at once, after the flag was removed" grep -q ' clock flag=off sync' $MOCK/calls
check "(e) dnsmasq flushed on exit" grep -q 'kill .* -HUP 123' $MOCK/calls
check "(e) end message: login done" grep -q 'ev .*lokið' $MOCK/calls
t_teardown
# (e3) Neon 8 Dec: probe host whitelisted (204) but verified HTTPS fails -> the window stays; HTTPS ok -> ends as before
VF=$(mktemp); printf '#!/bin/sh\nexit 1\n' > $VF; chmod +x $VF
winsetup; printf '204\n204\n' > $MOCK/probe-seq; FB_VERIFY_CMD=$VF FB_CAPTIVE_MAX_EXT=0 runwait
check "(e3) 204+204 but https fails: window not ended early" test "$(cut -d. -f1 $FB_UPTIME)" -ge 1900
check "(e3) owner told once that the page still blocks" sh -c "[ \$(grep -c 'prófunarslóð svarar en vefurinn ekki' $MOCK/calls) = 1 ]"
t_teardown
VO=$(mktemp); printf '#!/bin/sh\nexit 0\n' > $VO; chmod +x $VO
winsetup; printf '204\n204\n' > $MOCK/probe-seq; FB_VERIFY_CMD=$VO runwait
check "(e3) 204+204 and https ok: ended early" test "$(cut -d. -f1 $FB_UPTIME)" -lt 1100
check "(e3) verify logged" grep -q 'portal: verify https=0' $FB_PREFIX/var/log/fb.log
t_teardown; rm -f $VF $VO
winsetup; printf '204\n302\n302\n302\n' > $MOCK/probe-seq; yes 302 | head -n 200 >> $MOCK/probe-seq; runwait
u=$(cut -d. -f1 $FB_UPTIME); check "(e) anti-flap: 204 then redirect does not end the window early (ended at $u)" test "$u" -ge 1900
t_teardown
winsetup; printf '302\n302\n302 ssid=Other\n302\n' > $MOCK/probe-seq; yes 302 | head -n 100 >> $MOCK/probe-seq; runwait
check "(e) ends on uplink SSID change" test "$(cut -d. -f1 $FB_UPTIME)" -lt 1100
check "(e) no 15 min. message for SSID change" sh -c "! grep -q 'liðnar' $MOCK/calls"
check "(e) off ran" test ! -e "$FB_PREFIX/run/captive"
t_teardown
winsetup; yes - | head -n 100 > $MOCK/probe-seq; runwait
u=$(cut -d. -f1 $FB_UPTIME); check "(e) ends after 5 min. without any answer ($((u - 1000)) s)" test "$u" -ge 1300 -a "$u" -lt 1400
t_teardown
winsetup; rm -f $T_DIR/run/captive; runwait; check "(e) flag removed by hand: loop exits silently" test ! -s $MOCK/calls
t_teardown

# portal entry: window opened, dnsmasq flushed on entry, auto-accept message
setup; page "$FORM_OK"; echo "http://login.hotel.test/accept?x=1&y=2" > $MOCK/post_ok
sh "$CAPTIVE" portal >/dev/null 2>&1
check "(f) accepted: 'Innskráning samþykkt sjálfkrafa' via ev.sh" grep -q 'ev .*Innskráning samþykkt sjálfkrafa' $MOCK/calls
check "(f) dnsmasq flushed on entry" grep -q 'kill .* -HUP 123' $MOCK/calls
check "(f) clients not kicked after auto-accept" sh -c "! grep -q '^[0-9]* iw' $MOCK/calls"
check "(f) captive flag holds uptime (fb_mono)" sh -c "grep -qE '^[0-9]+\$' $FB_PREFIX/run/captive"
t_teardown

# never date +%s for timing (the one wall-clock write is wifiwatch's /run/dnsmasq-start contract)
n=$(grep -n 'date +%s' "$CAPTIVE" "$PORTAL" | grep -vc 'dnsmasq-start')
eq "$n" 0 "(e) no date +%s timing in captive.sh / portal.sh"
eq "$(grep -c '^CAPTIVE_WINDOW_S=900' "$CAPTIVE")" 1 "CAPTIVE_WINDOW_S=900 defined once"
t_done

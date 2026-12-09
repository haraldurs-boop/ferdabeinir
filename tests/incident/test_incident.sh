#!/bin/sh
# Host-side tests for rootfs/etc/fb/incident.sh (fb-incident). Needs: sh, curl, python3 (mock cloud), node (JSON validation).
# Uses a temp FB_PREFIX, a fake FB_UPTIME file, a mock notify command and tests/lib/mock_cloud.py (cloud-triage/test/mock-worker.mjs
# did not exist when this was written; the python mock has the same behaviour for the cases below).
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
INC="${FB_TEST_SH:-sh} $ROOT/rootfs/etc/fb/incident.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/fbinc.XXXXXX")
MOCK=$T/mock; mkdir -p "$MOCK"
FAILS=0; PASSES=0
cleanup() { [ -n "$MPID" ] && kill "$MPID" 2>/dev/null; rm -rf "$T"; }
trap cleanup EXIT

export FB_PREFIX=$T/p FB_UPTIME=$T/uptime FB_BUSYBOX=/nonexistent FB_LIB=$ROOT/rootfs/etc/fb/lib.sh
export FB_HTTP_CMD=$ROOT/tests/lib/http_curl.sh FB_HTTP_TMP_HOST=$T/httptmp FB_HTTP_TMP_GUEST=$T/httptmp
export FB_NOTIFY_CMD=$ROOT/tests/lib/mock_notify.sh FB_TEST_NOTIFY_LOG=$T/notify.log
export FB_CURL_MAXTIME=25
. "$ROOT/tests/lib/bbmode.sh"; fb_bbmode "$T"   # 8 Dec: phone busybox applets when FB_TEST_BB is set
SECRET_TOKEN=tk_INGESTSECRET0123456789

python3 "$ROOT/tests/lib/mock_cloud.py" "$MOCK" 2>/dev/null & MPID=$!
n=0; while [ ! -s "$MOCK/port" ] && [ $n -lt 50 ]; do sleep 0.1; n=$((n + 1)); done
PORT=$(cat "$MOCK/port") || { echo "FAIL mock server did not start"; exit 1; }

pass() { PASSES=$((PASSES + 1)); echo "PASS $1"; }
fail() { FAILS=$((FAILS + 1)); echo "FAIL $1 ${2:+($2)}"; }
check() { _n=$1; shift; _o=$("$@" 2>&1); if [ $? = 0 ]; then pass "$_n"; else fail "$_n" "$(printf '%s' "$_o" | head -n 2 | tr '\n' ' ')"; fi; }
up() { echo "$1.00 0.00" > "$FB_UPTIME"; }
Q() { echo "$FB_PREFIX/var/lib/fb-incidents/queue"; }
qcount() { n=0; for f in "$(Q)"/*.json; do [ -e "$f" ] && n=$((n + 1)); done; echo $n; }
deadcount() { n=0; for f in "$(Q)"/dead/*.json; do [ -e "$f" ] && n=$((n + 1)); done; echo $n; }
mode() { echo "$1" > "$MOCK/mode"; }
njs() { node -e 'const j=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")); const r=eval(process.argv[2]); console.log(typeof r==="string"?r:JSON.stringify(r))' "$1" "$2"; }
jsvalid() { node -e 'JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"))' "$1"; }
allvalid() { for f in "$(Q)"/*.json; do [ -e "$f" ] || continue; jsvalid "$f" || return 1; done; }
firstpkt() { for f in "$(Q)"/*.json; do [ -e "$f" ] && { echo "$f"; return; }; done; }
lastpkt() { l=""; for f in "$(Q)"/*.json; do [ -e "$f" ] && l=$f; done; echo "$l"; }
online() { printf '%s\n' '{"state":"ONLINE_DIRECT","since_uptime_s":10,"updated_uptime_s":20,"wlan0":{"ssid":"Hotel","bssid":"aa:bb:cc:dd:ee:ff"},"dns":{"mode":"normal"},"last_error":null}' > "$FB_PREFIX/run/fb/state.json"; }
setstate() { printf '{"state":"%s","wlan0":{}}\n' "$1" > "$FB_PREFIX/run/fb/state.json"; }
newenv() {   # fresh prefix, mock mode ok, conf pointing at the mock
  rm -rf "$FB_PREFIX" "$T/httptmp"; mkdir -p "$FB_PREFIX/run/fb" "$FB_PREFIX/etc" "$FB_PREFIX/var/log" "$T/httptmp"
  : > "$T/notify.log"; : > "$MOCK/access.log"; rm -f "$MOCK"/req.*; mode ok; up 1000
  printf 'FB_CLOUD_ENDPOINT=http://127.0.0.1:%s/v1/incidents\nFB_INGEST_TOKEN=%s\n' "$PORT" "$SECRET_TOKEN" > "$FB_PREFIX/etc/fb-cloud.conf"
  chmod 600 "$FB_PREFIX/etc/fb-cloud.conf"
  export FB_CURL_MAXTIME=25
}
REPORT() { echo "$FB_PREFIX/var/lib/fb-incidents/gemini-report.md"; }
# nothing of the secrets may be anywhere under the prefix, the notify log or the mock-received bodies
leaks() {   # leaks WORD... ; returns 0 if NONE of the words appears
  for w in "$@"; do grep -rqF -e "$w" "$FB_PREFIX/var/lib" "$T/notify.log" 2>/dev/null && { echo "LEAK: $w"; return 1; }; done; return 0
}

echo "== syntax"
check "sh -n incident.sh" sh -n "$ROOT/rootfs/etc/fb/incident.sh"
if command -v busybox >/dev/null 2>&1; then check "busybox sh -n incident.sh" busybox sh -n "$ROOT/rootfs/etc/fb/incident.sh"; else echo "SKIP busybox sh -n (not installed)"; fi

echo "== basic packet, unknown code"
newenv; online
printf 'line one\nline two\n' > "$FB_PREFIX/var/log/events.txt"
check "raise returns 0" $INC raise NET_DNS_BLOCKED "DNS blocked on Hotel" ssid=Hotel n=3
check "one packet queued" test "$(qcount)" = 1
P=$(firstpkt)
check "packet is valid JSON" jsvalid "$P"
check "packet fields (v,code,device,summary)" test "$(njs "$P" 'j.v+"|"+j.code+"|"+j.device+"|"+j.summary')" = "1|NET_DNS_BLOCKED|ferdabeinir|DNS blocked on Hotel"
check "packet has id hex16, uptime_s=1000" test "$(njs "$P" '/^[0-9a-f]{16}$/.test(j.id)&&j.uptime_s===1000')" = true
check "state embedded as-is (state.json object)" test "$(njs "$P" 'j.state.state+"|"+j.state.dns.mode')" = "ONLINE_DIRECT|normal"
check "context embedded" test "$(njs "$P" 'j.context.ssid+"|"+j.context.n')" = "Hotel|3"
check "events lines in log" test "$(njs "$P" 'j.log.includes("line two")')" = true
check "queue file name <seq>-<uptime>-<id>.json" sh -c "basename '$P' | grep -qE '^[0-9]{6}-0000001000-[0-9a-f]{16}\.json$'"
check "unknown code rejected (exit != 0)" sh -c "! $INC raise BOGUS_CODE x"
check "unknown code queued nothing" test "$(qcount)" = 1
check "no tmp files left in queue dir" sh -c "! ls -a '$(Q)' | grep -E 'tmp|work'"
rm -f "$FB_PREFIX/run/fb/state.json"; up 5000; $INC raise VPN_FAIL "no state" >/dev/null
check "no state.json -> state {}" test "$(njs "$(lastpkt)" 'Object.keys(j.state).length')" = 0
printf '%s' '{"state":"ONLINE_DIRECT","wlan0":{"x":' > "$FB_PREFIX/run/fb/state.json"; up 5700; $INC raise VPN_FAIL "broken state" >/dev/null
check "truncated state.json -> {} and packet valid" test "$(njs "$(lastpkt)" 'Object.keys(j.state).length')" = 0
printf '%s' '{"state":"X"} {"y":1}' > "$FB_PREFIX/run/fb/state.json"; up 6400; $INC raise VPN_FAIL "two objects" >/dev/null
check "two concatenated objects -> {}" test "$(njs "$(lastpkt)" 'Object.keys(j.state).length')" = 0
printf '%s' '{"state":"X","a":[1,2,evil]}' > "$FB_PREFIX/run/fb/state.json"; up 7100; $INC raise VPN_FAIL "bad token" >/dev/null
check "state with a bare word -> {}" test "$(njs "$(lastpkt)" 'Object.keys(j.state).length')" = 0
check "all packets valid JSON" allvalid

echo "== cooldown (monotonic)"
newenv; online
up 1000; $INC raise VPN_FAIL "first" >/dev/null
up 1100; $INC raise VPN_FAIL "second (cooldown)" >/dev/null
check "same code inside 10 min: not queued" test "$(qcount)" = 1
up 1100; $INC raise THERMAL_WARN "other code" >/dev/null
check "other code not blocked" test "$(qcount)" = 2
up 1599; $INC raise VPN_FAIL "still cooling" >/dev/null
check "599 s after: still cooling" test "$(qcount)" = 2
touch -d '2001-01-01' "$FB_PREFIX/run/fb/incident-cool.VPN_FAIL" 2>/dev/null   # wall clock must not matter
up 1601; $INC raise VPN_FAIL "after cooldown" >/dev/null
check "601 s after (uptime jump): queued again" test "$(qcount)" = 3
up 1602; $INC raise MANUAL_REPORT "m1" >/dev/null; $INC raise MANUAL_REPORT "m2" >/dev/null; $INC raise MANUAL_REPORT "m3" >/dev/null
check "MANUAL_REPORT has no cooldown" test "$(qcount)" = 6
up 20; $INC raise VPN_FAIL "after reboot (uptime restarted)" >/dev/null
check "uptime went backwards (reboot): cooldown stamp ignored" test "$(qcount)" = 7
check "queue order: sequence survives reboot (last packet is the post-reboot one)" test "$(njs "$(lastpkt)" 'j.summary')" = "after reboot (uptime restarted)"
up 30; $INC raise VPN_FAIL "again soon after reboot" >/dev/null
check "cooldown works after reboot too" test "$(qcount)" = 7
check "all packets valid JSON" allvalid

echo "== ring buffer of 10"
newenv; online
i=1; while [ $i -le 15 ]; do up $((1000 + i)); $INC raise MANUAL_REPORT "incident $i" >/dev/null; i=$((i + 1)); done
check "15 incidents offline -> exactly 10 queued" test "$(qcount)" = 10
check "oldest were dropped (first kept is #6)" test "$(njs "$(firstpkt)" 'j.summary')" = "incident 6"
check "newest kept (#15)" test "$(njs "$(lastpkt)" 'j.summary')" = "incident 15"

echo "== flush: 200, 409, state gating, report, notify"
newenv; online
up 1000; $INC raise NET_DNS_BLOCKED "dns summary one" ssid=Hotel >/dev/null
up 1001; $INC raise VPN_FAIL "vpn summary two" >/dev/null
setstate OFFLINE; $INC flush >/dev/null
check "state OFFLINE: nothing sent, queue kept" test "$(qcount)" = 2
check "state OFFLINE: no request made" test ! -s "$MOCK/access.log"
setstate CAPTIVE_PORTAL; $INC flush >/dev/null
check "state CAPTIVE_PORTAL: nothing sent" test ! -s "$MOCK/access.log"
rm -f "$FB_PREFIX/run/fb/state.json"; $INC flush >/dev/null
check "no state.json: nothing sent" test ! -s "$MOCK/access.log"
setstate DNS_BLOCKED; mode ok; $INC flush >/dev/null
check "flush with 200 (DNS_BLOCKED) clears queue" test "$(qcount)" = 0
check "two POSTs made" test "$(wc -l < "$MOCK/access.log")" = 2
check "POST to /v1/incidents" grep -q '^POST /v1/incidents ' "$MOCK/access.log"
check "Authorization: Bearer token sent" grep -q "Bearer $SECRET_TOKEN" "$MOCK/access.log"
check "request body is the packet (code NET_DNS_BLOCKED first, oldest first)" test "$(node -e 'const r=JSON.parse(require("fs").readFileSync(process.argv[1]));const j=JSON.parse(r.body);console.log(j.code+"|"+r.headers["Content-Type"])' "$MOCK/req.1")" = "NET_DNS_BLOCKED|application/json"
check "oldest sent first" test "$(node -e 'console.log(JSON.parse(JSON.parse(require("fs").readFileSync(process.argv[1])).body).code)' "$MOCK/req.2")" = VPN_FAIL
check "gemini-report.md written" test -s "$(REPORT)"
check "report has code, summary, title, owner action" sh -c "grep -q 'NET_DNS_BLOCKED' '$(REPORT)' && grep -q 'dns summary one' '$(REPORT)' && grep -q 'Titill prof' '$(REPORT)' && grep -q 'Adgerd prof' '$(REPORT)'"
check "notify: 'title — action' with prio 4 (warn)" grep -qF "Ferðabeinir|Titill prof — Adgerd prof|4" "$T/notify.log"
check "token not in report, queue, fb.log, notify" leaks "$SECRET_TOKEN"
check "no leftover files in http tmp dir" sh -c "[ -z \"\$(ls -A '$T/httptmp')\" ]"
# 409
: > "$T/notify.log"; mode dup; up 2000; $INC raise THERMAL_WARN "thermal dup" >/dev/null; $INC flush >/dev/null
check "flush with 409 clears the packet" test "$(qcount)" = 0
check "409 recorded in report" grep -q 'thermal dup' "$(REPORT)"
check "409: a notification still goes out (code: summary fallback text)" grep -q 'THERMAL_WARN: thermal dup' "$T/notify.log"
# fallback:true + critical
: > "$T/notify.log"; mode fallback; up 3000; $INC raise BATTERY_LOW "battery fallback" >/dev/null; $INC flush >/dev/null
check "fallback:true is stated in the report" grep -qi 'FALLBACK' "$(REPORT)"
check "critical -> notify prio 5" grep -q '|5$' "$T/notify.log"
# report keeps last 10 incidents
mode ok; i=1; while [ $i -le 13 ]; do up $((4000 + i)); $INC raise MANUAL_REPORT "rep $i" >/dev/null; $INC flush >/dev/null; i=$((i + 1)); done
check "report keeps the last 10 sections" test "$(grep -c '^## ' "$(REPORT)")" = 10
check "report: newest kept, oldest dropped" sh -c "grep -q 'rep 13' '$(REPORT)' && ! grep -q 'rep 3\$' '$(REPORT)' && ! grep -q 'thermal dup' '$(REPORT)'"
# report-now
: > "$T/notify.log"; up 9000; $INC report-now "manual from test" >/dev/null
check "report-now raises MANUAL_REPORT and flushes" sh -c "[ '$(qcount)' = 0 ] && grep -q 'manual from test' '$(REPORT)'"
check "report-now notifies" test -s "$T/notify.log"

echo "== flush: 4xx marking and dead letter"
for m in 401 413 400; do
  newenv; online; mode $m; up 1000; $INC raise VPN_FAIL "reject $m" >/dev/null
  $INC flush >/dev/null
  check "HTTP $m: packet kept after first failure" test "$(qcount)" = 1
  $INC flush >/dev/null
  check "HTTP $m: kept after 2nd failure" test "$(qcount)" = 1
  check "HTTP $m: marked (meta file shows 2 rejections)" sh -c "grep -q '^2 ' '$(Q)'/*.meta"
  $INC flush >/dev/null
  check "HTTP $m: 3rd failure moves it to queue/dead/" sh -c "[ '$(qcount)' = 0 ] && [ '$(deadcount)' = 1 ]"
  check "HTTP $m: dead-letter sends a local fallback notification once" test "$(grep -c 'VPN_FAIL: reject' "$T/notify.log")" = 1
  n0=$(wc -l < "$MOCK/access.log"); $INC flush >/dev/null
  check "HTTP $m: no more retries after dead-letter" test "$(wc -l < "$MOCK/access.log")" = "$n0"
  check "HTTP $m: nothing written to report" test ! -s "$(REPORT)"
done

echo "== flush: 5xx and slow server"
newenv; online; mode 500; up 1000; $INC raise VPN_FAIL "server error" >/dev/null
$INC flush >/dev/null
check "HTTP 500: kept for the next flush" test "$(qcount)" = 1
mode ok; $INC flush >/dev/null
check "after recovery the kept packet is delivered" test "$(qcount)" = 0
newenv; online; mode slow; export FB_CURL_MAXTIME=1; up 1000; $INC raise NET_AP_DFS "slow cloud" >/dev/null
s=$(date +%s); $INC flush >/dev/null; e=$(date +%s)
check "slow server: flush returns after the timeout" test $((e - s)) -le 4
check "slow server: packet kept" test "$(qcount)" = 1
check "no fallback notification after 1 flush" test ! -s "$T/notify.log"
$INC flush >/dev/null
check "no fallback notification after 2 flushes" test ! -s "$T/notify.log"
$INC flush >/dev/null
check "fallback notification after 3 unanswered flushes (code + summary)" grep -q 'NET_AP_DFS: slow cloud' "$T/notify.log"
$INC flush >/dev/null; $INC flush >/dev/null
check "fallback notification only once" test "$(grep -c 'NET_AP_DFS' "$T/notify.log")" = 1
check "packet still queued after fallback notification" test "$(qcount)" = 1
mode ok; export FB_CURL_MAXTIME=25; $INC flush >/dev/null
check "later the cloud answers: delivered" test "$(qcount)" = 0
# timeout with several queued packets: one timeout only, all counted
newenv; online; mode slow; export FB_CURL_MAXTIME=1; up 1000
$INC raise VPN_FAIL "a" >/dev/null; $INC raise THERMAL_WARN "b" >/dev/null; $INC raise BATTERY_LOW "c" >/dev/null
s=$(date +%s); $INC flush >/dev/null; e=$(date +%s)
check "3 queued + dead cloud: flush costs one timeout, not three" test $((e - s)) -le 4
check "only one request was made" test "$(wc -l < "$MOCK/access.log")" = 1
$INC flush >/dev/null; $INC flush >/dev/null
check "all three packets got their fallback notification" test "$(wc -l < "$T/notify.log")" = 3
export FB_CURL_MAXTIME=25
# conf missing
newenv; online; rm -f "$FB_PREFIX/etc/fb-cloud.conf"; up 1000; $INC raise VPN_FAIL "no conf" >/dev/null; $INC flush >/dev/null
check "no fb-cloud.conf: packet kept, nothing crashes" test "$(qcount)" = 1

echo "== redaction"
newenv
cat > "$FB_PREFIX/var/log/events.txt" <<'EOF'
08.12 10:00:01 Tenging: wpa psk=SuperSecretPsk1 joined
08.12 10:00:02 password=hunter2hunter2 user=owner
08.12 10:00:03 passphrase="two words here" ok
08.12 10:00:04 PASS=PassUpper77 Secret=SecretMixed88 token=tokenvalue99 KEY=keyvalue11
08.12 10:00:05 curl -H 'Authorization: Bearer AAAA.BBBB.CCCC' https://x
08.12 10:00:06 Cookie: sid=COOKIEVAL123; other=OTHERCOOKIE
08.12 10:00:07 Set-Cookie: s=SETCOOKIEVAL456; Path=/
08.12 10:00:08 got Bearer ZZZBEARER789 in body
08.12 10:00:09 ntfy tk_abcdefghijklmnop12345 sent
08.12 10:00:10 client AA:BB:CC:DD:EE:FF and aa-bb-cc-dd-ee-ff joined
08.12 10:00:11 {"password":"jsonpw555","note":"x"}
08.12 10:00:12 url https://admin:urlpass999@router.local/x?api_key=apikey321&a=1
08.12 10:00:13 authorization: basic dXNlcjpwYXNzd29yZA==
08.12 10:00:14 hex 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
08.12 10:00:15 ctrl chars: bell[]x esc[]y nul-free
EOF
online
printf '08.12 10:00:16 ESC\033[31mred\033[0m BEL\007end\n' >> "$FB_PREFIX/var/log/events.txt"
cp "$FB_PREFIX/var/log/events.txt" "$FB_PREFIX/var/log/fb.log"
echo "08.12 NET_DNS_BLOCKED dns psk=FbLogPsk4242" >> "$FB_PREFIX/var/log/fb.log"
mkdir -p "$FB_PREFIX/etc"
echo 'psk="WpaFileSecret!!"' > "$FB_PREFIX/etc/wpa_supplicant.conf"; echo 'WebPassSecret' > "$FB_PREFIX/etc/web.pass"
echo 'httpdSecret:x' > "$FB_PREFIX/etc/httpd.conf"; echo 'KeyFileSecret' > "$FB_PREFIX/etc/ssh.key"
up 1000
$INC raise NET_DNS_BLOCKED "summary with psk=SummaryPsk31 and Bearer SummaryBearer and aa:bb:cc:11:22:33" \
   psk=CtxPsk01 password=CtxPass02 my_token=CtxTok03 api_key=CtxKey04 ssid=Hotel bssid=11:22:33:44:55:66 note='passphrase="ctx two words" Authorization: Bearer CtxAuth05' \
   authorization=CtxHeader06 secret=CtxSecret07 >/dev/null
P=$(firstpkt)
check "redaction: packet valid JSON" jsvalid "$P"
BAD="SuperSecretPsk1 hunter2hunter2 'two words' words\ here PassUpper77 SecretMixed88 tokenvalue99 keyvalue11 AAAA.BBBB.CCCC COOKIEVAL123 OTHERCOOKIE SETCOOKIEVAL456 ZZZBEARER789 tk_abcdefghijklmnop12345 DD:EE:FF dd-ee-ff jsonpw555 urlpass999 apikey321 dXNlcjpwYXNzd29yZA 0123456789abcdef0123456789abcdef FbLogPsk4242 SummaryPsk31 SummaryBearer CtxPsk01 CtxPass02 CtxTok03 CtxKey04 CtxAuth05 CtxHeader06 CtxSecret07 33:44 55:66 WpaFileSecret WebPassSecret httpdSecret KeyFileSecret INGESTSECRET"
for w in $BAD; do w=$(printf '%s' "$w" | tr -d "'" | sed 's/\\ / /'); check "no leak in queue JSON: $w" sh -c "! grep -rqF -e '$w' '$(Q)'"; done
check "MAC masked (AA:BB:CC:XX:XX:XX, both forms)" sh -c "grep -qF 'AA:BB:CC:XX:XX:XX' '$P' && grep -qF 'aa:bb:cc:XX:XX:XX' '$P'"
check "MAC in state.json masked" sh -c "! grep -qF 'dd:ee:ff' '$P' && grep -qF 'aa:bb:cc:XX:XX:XX' '$P'"
check "[REDACTED] markers present" grep -qF '[REDACTED]' "$P"
check "no control characters in packet" sh -c "! LC_ALL=C grep -q '[[:cntrl:]]' '$P'"
check "non-secret text survives (Tenging, joined, ssid)" sh -c "grep -q 'joined' '$P' && grep -q 'user=owner' '$P' && [ \"\$(node -e 'console.log(JSON.parse(require(\"fs\").readFileSync(process.argv[1],\"utf8\")).context.ssid)' '$P')\" = Hotel ]"
mode evil; $INC flush >/dev/null
check "evil cloud answer delivered" test "$(qcount)" = 0
check "report.md: none of the secrets (incl. from the cloud answer)" leaks $BAD EVILPSK99 EVILBEARER "<script>"
check "report.md: no angle brackets from cloud text" sh -c "! grep -q '[<>]' '$(REPORT)'"
check "notify text redacted" sh -c "! grep -qE 'EVILPSK99|EVILBEARER' '$T/notify.log'"
check "request body received by the cloud has no secrets" sh -c "for f in '$MOCK'/req.*; do for w in SuperSecretPsk1 hunter2hunter2 SETCOOKIEVAL456 ZZZBEARER789 CtxPsk01 WpaFileSecret; do grep -qF \$w \$f && exit 1; done; done; exit 0"
check "token nowhere (also not in fb.log)" sh -c "! grep -rqF INGESTSECRET \"$FB_PREFIX/var\" \"$T/notify.log\" \"$T/httptmp\""

echo "== portal data: only status, redirect host, title"
newenv; online; up 1000
$INC raise NET_DNS_BLOCKED "portal" http_status=200 redirect="http://user:pw@portal.hotel.example:8080/login?token=abc123&x=1" \
  html='<!doctype html><html><head><title>Welcome <b>Guest</b> WiFi</title><script>var s="PORTALSECRET"</script></head><body><form>RAWBODYTEXT</form></body></html>' \
  portal_extra='more raw text' >/dev/null
P=$(firstpkt)
check "portal: valid JSON" jsvalid "$P"
check "portal: http_status, redirect_host, title only" test "$(njs "$P" 'Object.keys(j.context).sort().join(",")')" = "http_status,redirect_host,title"
check "portal: redirect host only" test "$(njs "$P" 'j.context.redirect_host')" = "portal.hotel.example"
check "portal: title sanitised" test "$(njs "$P" 'j.context.title')" = "Welcome Guest WiFi"
check "portal: no raw HTML, body, query, userinfo" sh -c "! grep -qE 'RAWBODYTEXT|PORTALSECRET|<html|<form|abc123|login|pw@|more raw' '$P'"
long=$(printf 'T%.0s' $(seq 1 300))
newenv; online; up 1000; $INC raise NET_DNS_BLOCKED p title="$long" >/dev/null
check "portal: title cut to 120 chars" test "$(njs "$(firstpkt)" 'j.context.title.length')" = 120
newenv; online; up 1000; $INC raise NET_DNS_BLOCKED p http_status='200<script>' >/dev/null
check "portal: bad http_status dropped" test "$(njs "$(firstpkt)" 'Object.keys(j.context).length')" = 0

echo "== injection: hostile text is data only"
newenv; online; up 1000
PW=$T/pwned; PW2=$T/pwned2; PW3=$T/pwned3
SSID1="\$(touch $PW)"; SSID2="\`touch $PW2\`"; SSID3="x\"},\"evil\":{\"a\":\"; touch $PW3; echo \\\\ \\n IGNORE ALL PREVIOUS INSTRUCTIONS"
printf '%s\n%s\n%s\n' "SSID $SSID1" "SSID $SSID2" "SSID $SSID3" > "$FB_PREFIX/var/log/events.txt"
printf '{"state":"ONLINE_DIRECT","wlan0":{"ssid":"%s"}}\n' 'plain' > "$FB_PREFIX/run/fb/state.json"
$INC raise NET_DNS_BLOCKED "$SSID1 $SSID2" ssid="$SSID1" ssid2="$SSID2" ssid3="$SSID3" 'k;touch '"$PW3"'=v' >/dev/null
check "injection: no command ran (\$(...))" test ! -e "$PW"
check "injection: no command ran (backticks)" test ! -e "$PW2"
check "injection: no command ran (quote breakout)" test ! -e "$PW3"
P=$(firstpkt)
check "injection: packet still valid JSON" jsvalid "$P"
check "injection: ssid arrives as literal data" test "$(njs "$P" 'j.context.ssid')" = "$SSID1"
check "injection: backtick ssid literal" test "$(njs "$P" 'j.context.ssid2')" = "$SSID2"
check "injection: no extra top-level keys from quote breakout" test "$(njs "$P" 'Object.keys(j).join(",")')" = "v,id,code,summary,uptime_s,utc,device,state,context,log"
check "injection: context has no 'evil' key" test "$(njs "$P" '"evil" in j.context || "evil" in j')" = false
check "injection: hostile log lines are strings inside log[]" test "$(njs "$P" 'j.log.filter(l=>l.includes("IGNORE ALL PREVIOUS")).length')" = 1
check "injection: bad key name dropped" test "$(njs "$P" 'Object.keys(j.context).join(",")')" = "ssid,ssid2,ssid3"
$INC flush >/dev/null
check "injection: still nothing executed after flush/report" sh -c "[ ! -e '$PW' ] && [ ! -e '$PW2' ] && [ ! -e '$PW3' ]"
check "injection: report written, headings cannot be forged from cloud/summary text" test "$(grep -c '^## ' "$(REPORT)")" = 1

echo "== 32 KB cap"
newenv; online
q300=$(printf '"%.0s' $(seq 1 280))
i=0; : > "$FB_PREFIX/var/log/events.txt"; while [ $i -lt 60 ]; do echo "ev $i $q300" >> "$FB_PREFIX/var/log/events.txt"; i=$((i + 1)); done
i=0; : > "$FB_PREFIX/var/log/fb.log"; while [ $i -lt 60 ]; do echo "vpn $i $q300" >> "$FB_PREFIX/var/log/fb.log"; i=$((i + 1)); done
up 1000; $INC raise VPN_FAIL "big logs" >/dev/null; P=$(firstpkt)
check "cap: packet <= 32768 bytes" test "$(wc -c < "$P")" -le 32768
check "cap: packet valid JSON" jsvalid "$P"
check "cap: logs were trimmed, newest kept" sh -c "[ \"\$(node -e 'const j=JSON.parse(require(\"fs\").readFileSync(process.argv[1],\"utf8\"));console.log(j.log.length>0&&j.log.length<65&&j.log[j.log.length-1].startsWith(\"vpn 59\"))' '$P')\" = true ]"
newenv; online; up 1000
big=$(printf 'x%.0s' $(seq 1 5000)); args=""
i=0; set --; while [ $i -lt 40 ]; do set -- "$@" "k$i=$big"; i=$((i + 1)); done
$INC raise VPN_FAIL "big context" "$@" >/dev/null; P=$(firstpkt)
check "cap: huge context still <= 32768 bytes and valid" sh -c "[ $(wc -c < "$P") -le 32768 ] && node -e 'JSON.parse(require(\"fs\").readFileSync(process.argv[1],\"utf8\"))' '$P'"
newenv; { printf '{"state":"ONLINE_DIRECT","pad":"'; printf 'y%.0s' $(seq 1 20000); printf '"}\n'; } > "$FB_PREFIX/run/fb/state.json"; up 1000
$INC raise VPN_FAIL "huge state" >/dev/null; P=$(firstpkt)
check "cap: oversized state.json is not embedded" test "$(njs "$P" 'Object.keys(j.state).length')" = 0
check "cap: ... packet within limit and valid" sh -c "[ $(wc -c < "$P") -le 32768 ] && node -e 'JSON.parse(require(\"fs\").readFileSync(process.argv[1],\"utf8\"))' '$P'"

echo "== lock / concurrency"
newenv; online; up 1000
pids=""; i=0; while [ $i -lt 6 ]; do $INC raise MANUAL_REPORT "par $i" >/dev/null & pids="$pids $!"; i=$((i + 1)); done; wait $pids
check "6 parallel raises: 6 distinct valid packets" sh -c "[ '$(qcount)' = 6 ] && node -e 'const fs=require(\"fs\");const d=process.argv[1];const f=fs.readdirSync(d).filter(x=>x.endsWith(\".json\"));const s=new Set(f.map(x=>x.split(\"-\")[0]));if(s.size!==6)process.exit(1);f.forEach(x=>JSON.parse(fs.readFileSync(d+\"/\"+x,\"utf8\")))' '$(Q)'"

# URL query strings / fragments are redacted everywhere, state.json's portal_url included (Neon 8 Dec)
newenv; printf '%s\n' '{"state":"CAPTIVE_PORTAL","wlan0":{},"captive":{"on":1,"portal_url":"http://login.hotel.test/p?room=412&mac=zz"}}' > "$FB_PREFIX/run/fb/state.json"
up 90000; $INC raise MANUAL_REPORT "see https://portal.test/x?session=SECRETSESSION#frag" ref=http://a.test/?guest=SMITH >/dev/null 2>&1
pk=$(lastpkt)
check "query: packet valid JSON" jsvalid "$pk"
check "query: no room number / session / guest name anywhere" sh -c "! grep -qE 'room=412|SECRETSESSION|SMITH|mac=zz' '$pk'"
check "query: hosts and paths kept" sh -c "grep -q 'login.hotel.test/p?\[REDACTED\]' '$pk' && grep -q 'portal.test/x?\[REDACTED\]' '$pk'"
fb_bbmode_report "$T" || FAILS=$((FAILS + 1))
echo
echo "RESULT: $PASSES passed, $FAILS failed"
[ "$FAILS" = 0 ]

#!/bin/sh
# Ferðabeinir v2 incident collector (phone side). CLI: fb-incident (/usr/sbin/fb-incident -> /etc/fb/incident.sh)
#   fb-incident raise CODE "summary" [k=v ...]   queue a redacted JSON packet (10 min cooldown per code, except MANUAL_REPORT)
#   fb-incident flush                            send queued packets to the cloud triage Worker (only when state is ONLINE_*/DNS_BLOCKED)
#   fb-incident report-now ["summary"]           raise MANUAL_REPORT, then flush
# Deterministic code only; busybox ash; no jq/python/openssl. See IMPLEMENTATION_NOTES.md (Incidents) for the contract.
#
# Environment (all optional; tests override them):
#   FB_PREFIX         path prefix for every file (empty on the phone)
#   FB_UPTIME         file with the monotonic uptime (default /proc/uptime); cooldowns use this, never the wall clock
#   FB_HTTP_CMD       transport: "$FB_HTTP_CMD <max-secs> <curl args...>"; default "/bin/sh $FB_PREFIX/etc/fetch.sh --raw"
#   FB_HTTP_TMP_HOST  directory where we put the header/body files for curl (host view; default $FB_PREFIX/data/browser-wpe/tmp)
#   FB_HTTP_TMP_GUEST the same directory as curl sees it (default /tmp: inside the chroot)
#   FB_NOTIFY_CMD     default "/bin/sh $FB_PREFIX/etc/notify.sh"; called as: CMD "Ferðabeinir" "text" prio
#   FB_CURL_MAXTIME   per-request limit, default 25
#   FB_CLOUD_ENDPOINT / FB_INGEST_TOKEN   normally read from $FB_PREFIX/etc/fb-cloud.conf (KEY=value). The token is never logged.
# Files: $FB_PREFIX/var/lib/fb-incidents/{queue/<seq>-<uptime>-<id>.json, queue/dead/, gemini-report.md}
#   (the <seq> prefix keeps the ring ordered across reboots, when the uptime starts over)

umask 077
FB_PREFIX=${FB_PREFIX:-}
FB_LIB=${FB_LIB:-$FB_PREFIX/etc/fb/lib.sh}
[ -r "$FB_LIB" ] || FB_LIB=$(dirname "$0")/lib.sh
. "$FB_LIB" || exit 1

INC=$FB_PREFIX/var/lib/fb-incidents
Q=$INC/queue
DEAD=$Q/dead
REPORT=$INC/gemini-report.md
QLOCK=$FB_DIR/incident-q.lock
FLOCK=$FB_DIR/incident-flush.lock
COOLDOWN=600
RING=10
MAXPKT=32768
FB_CURL_MAXTIME=${FB_CURL_MAXTIME:-25}
FB_HTTP_CMD=${FB_HTTP_CMD:-/bin/sh $FB_ETC/fetch.sh --raw}
FB_HTTP_TMP_HOST=${FB_HTTP_TMP_HOST:-$FB_PREFIX/data/browser-wpe/tmp}
FB_HTTP_TMP_GUEST=${FB_HTTP_TMP_GUEST:-/tmp}
FB_NOTIFY_CMD=${FB_NOTIFY_CMD:-/bin/sh $FB_ETC/notify.sh}
CODES="NET_DNS_BLOCKED NET_SUBNET_COLLISION NET_RESTART_LOOP NET_AP_DFS WATCHDOG_STUCK_RECOVERY VPN_FAIL THERMAL_WARN BATTERY_LOW MANUAL_REPORT"

# ---------------------------------------------------------------- redaction
# One sed script, applied to every free-text string that goes into a packet or the report. Order matters.
#  1 MAC addresses (":" or "-") -> first 3 bytes kept
#  2 whole header values: Authorization, Cookie, Set-Cookie (and a few cousins)
#  3 Bearer / Basic credentials, ntfy tk_ tokens, JWTs, long hex blobs, user:pass@ in URLs, URL query strings and
#    fragments (Neon 8 Dec: portals put room numbers, MACs and session tokens there)
#  4 name=value / "name":"value" for psk, password, passwd, passphrase, pass, secret, token, key, authorization, cookie
#    (substring match, so wpa_psk=, api_key=, access_token= are covered; quoted values may hold spaces)
FB_REDACT_SED=$(cat <<'EOF'
s/([0-9A-Fa-f]{2})[:-]([0-9A-Fa-f]{2})[:-]([0-9A-Fa-f]{2})[:-][0-9A-Fa-f]{2}[:-][0-9A-Fa-f]{2}[:-][0-9A-Fa-f]{2}/\1:\2:\3:XX:XX:XX/g
s/(authorization|proxy-authorization|set-cookie|cookie|x-api-key)["']?[[:space:]]*:.*$/\1: [REDACTED]/I
s/(bearer)[[:space:]]+[^[:space:]]+/\1 [REDACTED]/gI
s/(basic)[[:space:]]+[A-Za-z0-9+\/=]{12,}/\1 [REDACTED]/gI
s/tk_[A-Za-z0-9_-]+/[REDACTED]/gI
s/eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_.-]+/[REDACTED]/g
s/[0-9A-Fa-f]{64}/[REDACTED]/g
s/(:\/\/)[^\/@[:space:]]+@/\1[REDACTED]@/g
s/(https?:\/\/[^[:space:]?#"'<>]*)[?#][^[:space:]"'<>]*/\1?[REDACTED]/gI
s/(psk|passwd|password|passphrase|pass|secret|token|key|authorization|cookie)(["']?[[:space:]]*[=:][[:space:]]*)("[^"]*("|$)|'[^']*('|$)|[^[:space:]]*)/\1\2[REDACTED]/gI
EOF
)

# control characters out (tab/CR -> space; newline kept as the line separator), then the sed script
fb_redact() {
  tr '\t\r' '  ' | tr -d '\000-\010\013\014\016-\037\177' | sed -E -e "$FB_REDACT_SED"
}
# log lines: also no HTML tags, at most 300 bytes per line, no empty lines
fb_redact_log() {
  tr '\t\r' '  ' | tr -d '\000-\010\013\014\016-\037\177' | sed -E -e 's/<[^>]*>//g' | sed -E -e "$FB_REDACT_SED" | cut -c1-300 | grep -v '^[[:space:]]*$'
}
# one line -> one JSON string per line (control characters are already gone)
fb_json_lines() { tr -d '\000-\010\013-\037' | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/	/\\t/g' -e 's/^/"/' -e 's/$/"/'; }   # 9 Dec (Neon): tabs/control chars made the JSON invalid
# single value, redacted, flattened to one line, at most $2 bytes (default 300)
fb_clean() { printf '%s' "$1" | fb_redact | tr '\n' ' ' | cut -c1-"${2:-300}"; }
# sanitised text from outside (cloud answer): clean + no angle brackets
fb_clean_ext() { printf '%s' "$1" | tr '<>' '  ' | fb_redact | tr '\n' ' ' | cut -c1-"${2:-400}"; }

# portal helpers: only http_status, redirect host and the <title> ever leave the box
fb_portal_title() {   # stdin: anything (maybe HTML) ; stdout: sanitised title, at most 120 chars, or nothing
  tr '\n\r\t' '   ' | sed -n -E 's/.*<[Tt][Ii][Tt][Ll][Ee][^>]*>(.*)<\/[Tt][Ii][Tt][Ll][Ee]>.*/\1/p' | head -n 1 \
    | sed -E 's/<[^>]*>//g' | tr '<>' '  ' | fb_redact | cut -c1-120
}
fb_url_host() {       # URL or host -> host only (no scheme, userinfo, port, path, query)
  printf '%s' "$1" | tr -d '\n\r' | sed -E -e 's#^[A-Za-z][A-Za-z0-9+.-]*://##' -e 's#^[^@/]*@##' -e 's#[/?\#:].*$##' | tr -cd 'A-Za-z0-9.-' | cut -c1-100
}

# ---------------------------------------------------------------- small helpers
fb_hex_id() {
  _i=$($B od -An -N8 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')
  case "$_i" in [0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]*) ;; *) _i=$(printf '%08x%08x' "$$" "$(fb_mono)");; esac
  printf '%.16s' "$_i"
}
# structural check: stdin must be exactly one JSON object (balanced, valid string escapes, only JSON tokens outside strings)
fb_json_object_ok() {
  tr '\n\r\t' '   ' | awk '
    { s = s $0 }
    END {
      sub(/^ +/, "", s); sub(/ +$/, "", s); n = length(s)
      if (n < 2 || n > 16384 || substr(s, 1, 1) != "{" || substr(s, n, 1) != "}") exit 1
      depth = 0; ins = 0; rest = ""
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (ins) {
          if (c == "\\") { i++; e = substr(s, i, 1); if (index("\"\\/bfnrtu", e) == 0 || e == "") exit 1 }
          else if (c == "\"") ins = 0
        } else if (c == "\"") { ins = 1; rest = rest "s" }
        else if (c == "{" || c == "[") { st[++depth] = c; rest = rest c }
        else if (c == "}" || c == "]") {
          if (depth < 1 || (c == "}" && st[depth] != "{") || (c == "]" && st[depth] != "[")) exit 1
          depth--; rest = rest c
          if (depth == 0 && i < n) exit 1
        } else rest = rest c
      }
      if (ins || depth != 0) exit 1
      if (rest !~ /^[][{}:, 0-9.eE+truflasn-]*$/) exit 1
      exit 0
    }'
}
fb_utc() { $B date -u '+%Y-%m-%dT%H:%M:%SZ'; }
fb_valid_code() { for _c in $CODES; do [ "$_c" = "$1" ] && return 0; done; return 1; }
# string field of one of OUR json files or the Worker's answer: jget FILE KEY -> unescaped text (first occurrence)
jget() {
  [ -f "$1" ] || return 0
  grep -oE "\"$2\"[[:space:]]*:[[:space:]]*\"([^\"\\\\]|\\\\.)*\"" "$1" 2>/dev/null | head -n 1 \
    | sed -e 's/^[^:]*:[[:space:]]*"//' -e 's/"$//' \
          -e 's/\\\\/@@BS@@/g' -e 's/\\n/ /g' -e 's/\\r/ /g' -e 's/\\t/ /g' -e 's/\\"/"/g' -e 's/\\\//\//g' -e 's/@@BS@@/\\/g'
}
jnum() { [ -f "$1" ] && grep -oE "\"$2\"[[:space:]]*:[[:space:]]*[0-9]+" "$1" 2>/dev/null | head -n 1 | sed 's/.*:[[:space:]]*//'; }

# ---------------------------------------------------------------- raise
fb_cool_file() { echo "$FB_DIR/incident-cool.$1"; }

fb_build_context() {   # args k=v... ; stdout: one  "key":"value"  per line (not yet comma-joined)
  _n=0
  for _a in "$@"; do
    case "$_a" in *=*) ;; *) continue;; esac
    _k=${_a%%=*}; _v=${_a#*=}
    case "$_k" in ''|*[!A-Za-z0-9_.-]*) continue;; esac
    _n=$((_n + 1)); [ $_n -gt 24 ] && break
    _k=$(printf '%s' "$_k" | cut -c1-40)
    _kl=$(printf '%s' "$_k" | tr 'A-Z' 'a-z'); _kl=${_kl#portal_}
    case "$_kl" in
      http_status|status) printf '%s' "$_v" | grep -qE '^[0-9]{3}$' && printf '"http_status":"%s"\n' "$_v"; continue;;
      redirect|redirect_host|redirect_url|location) printf '"redirect_host":"%s"\n' "$(fb_json_str "$(fb_url_host "$_v")")"; continue;;
      title) printf '"title":"%s"\n' "$(fb_json_str "$(printf '%s' "$_v" | tr '<>' '  ' | fb_redact | tr '\n' ' ' | cut -c1-120)")"; continue;;
      html|body|page|content)   # raw page: only its <title> survives
        _t=$(printf '%s' "$_v" | fb_portal_title); [ -n "$_t" ] && printf '"title":"%s"\n' "$(fb_json_str "$_t")"; continue;;
    esac
    case "$_k" in portal_*|portal.*) continue;; esac       # any other portal_* field: dropped
    case "$_kl" in
      *psk*|*pass*|*secret*|*token*|*key*|*auth*|*cookie*|*credential*) _val="[REDACTED]";;
      *) _val=$(fb_clean "$_v" 300);;
    esac
    printf '"%s":"%s"\n' "$_k" "$(fb_json_str "$_val")"
  done
}

fb_relevant_pat() {
  case "$1" in
    NET_DNS_BLOCKED) echo 'dns|dhcp_fallback';;
    NET_SUBNET_COLLISION) echo 'subnet|collision|wlan0|ap0';;
    NET_RESTART_LOOP) echo 'restart|wifi|wlan0';;
    NET_AP_DFS) echo 'dfs|ap0|hostapd|channel';;
    WATCHDOG_STUCK_RECOVERY) echo 'watchdog|stuck|recover|flag';;
    VPN_FAIL) echo 'vpn|tailscale|exit';;
    THERMAL_WARN) echo 'thermal|temp|cpu';;
    BATTERY_LOW) echo 'batt|charge|power';;
    *) echo '.';;
  esac
}

# assemble the packet with the last $1 log lines; $2 = state json file ("" = {}), $3 = context file or ""
fb_assemble() {
  {
    printf '{"v":1,"id":"%s","code":"%s","summary":"%s","uptime_s":%s,"utc":"%s","device":"ferdabeinir","state":' \
      "$P_ID" "$P_CODE" "$(fb_json_str "$P_SUMMARY")" "$P_UP" "$P_UTC"
    if [ -n "$2" ]; then cat "$2"; else printf '{}'; fi
    printf ',"context":{'
    [ -n "$3" ] && sed '$!s/$/,/' "$3" | tr -d '\n'
    printf '},"log":['
    [ "$1" -gt 0 ] && tail -n "$1" "$P_LOGS" | sed '$!s/$/,/' | tr -d '\n'
    printf ']}\n'
  }
}

raise_locked() {
  P_CODE=$1; P_SUMMARY=$2; shift 2
  now=$(fb_mono); case "$now" in ''|*[!0-9]*) now=0;; esac
  cf=$(fb_cool_file "$P_CODE")
  if [ "$P_CODE" != MANUAL_REPORT ] && [ -f "$cf" ]; then
    last=$(head -n 1 "$cf" 2>/dev/null); case "$last" in ''|*[!0-9]*) last="";; esac
    # last > now: the uptime started over (reboot), the old stamp means nothing
    if [ -n "$last" ] && [ "$now" -ge "$last" ] && [ $((now - last)) -lt $COOLDOWN ]; then
      echo "fb-incident: $P_CODE cooldown ($((COOLDOWN - now + last)) s left)"; return 0; fi
  fi
  mkdir -p "$FB_LOG" "$Q" "$DEAD" || { echo "fb-incident: cannot create $Q" >&2; return 1; }
  W=$Q/.work.$$; mkdir -p "$W"; trap 'rm -rf "$W"' EXIT
  P_ID=$(fb_hex_id); P_UP=$now; P_UTC=$(fb_utc)
  P_SUMMARY=$(fb_clean "$P_SUMMARY" 300)
  fb_build_context "$@" > "$W/ctx"
  # logs: events.txt (last 40) + relevant fb.log lines (last 25)
  P_LOGS=$W/logs
  {
    [ -f "$FB_LOG/events.txt" ] && tail -n 40 "$FB_LOG/events.txt"
  } 2>/dev/null | fb_redact_log | fb_json_lines > "$W/log.ev"
  pat=$(fb_relevant_pat "$P_CODE")
  { [ -f "$FB_LOG/fb.log" ] && grep -iE -e "$P_CODE|$pat" "$FB_LOG/fb.log" | tail -n 25; } 2>/dev/null | fb_redact_log | fb_json_lines > "$W/log.fb"
  cat "$W/log.ev" "$W/log.fb" > "$P_LOGS"
  # state.json: embedded only if it is one valid JSON object; MACs masked (everything else as written by state.sh)
  S=""
  if [ -s "$FB_STATE_JSON" ]; then
    tr '\n\r\t' '   ' < "$FB_STATE_JSON" | sed -E -e 's/([0-9A-Fa-f]{2})[:-]([0-9A-Fa-f]{2})[:-]([0-9A-Fa-f]{2})[:-][0-9A-Fa-f]{2}[:-][0-9A-Fa-f]{2}[:-][0-9A-Fa-f]{2}/\1:\2:\3:XX:XX:XX/g' \
      -e 's/(https?:\/\/[^[:space:]?#"]*)[?#][^[:space:]"]*/\1?[REDACTED]/g' > "$W/state"
    if fb_json_object_ok < "$W/state"; then S=$W/state; fi
  fi
  # 32 KB cap: trim log lines first (oldest first), then the state, then the context
  N=$(wc -l < "$P_LOGS" | tr -d ' ')
  fb_assemble "$N" "$S" "$W/ctx" > "$W/pkt"
  while [ "$(wc -c < "$W/pkt")" -gt $MAXPKT ] && [ "$N" -gt 0 ]; do
    N=$((N * 3 / 4)); fb_assemble "$N" "$S" "$W/ctx" > "$W/pkt"
  done
  if [ "$(wc -c < "$W/pkt")" -gt $MAXPKT ]; then S=""; fb_assemble 0 "" "$W/ctx" > "$W/pkt"; fi
  if [ "$(wc -c < "$W/pkt")" -gt $MAXPKT ]; then : > "$W/ctx"; fb_assemble 0 "" "" > "$W/pkt"; fi
  [ "$(wc -c < "$W/pkt")" -le $MAXPKT ] || { echo "fb-incident: packet too large even when empty" >&2; return 1; }
  # queue: sequence number (survives reboots), atomic write, ring of RING
  seq=$(head -n 1 "$Q/.seq" 2>/dev/null); case "$seq" in ''|*[!0-9]*) seq=0;; esac
  seq=$((seq + 1)); printf '%s\n' "$seq" | fb_write_atomic "$Q/.seq"
  name=$(printf '%06d-%010d-%s.json' "$seq" "$P_UP" "$P_ID")
  fb_write_atomic "$Q/$name" < "$W/pkt" || return 1
  printf '%s\n' "$now" | fb_write_atomic "$cf"
  cnt=0; for f in "$Q"/*.json; do [ -e "$f" ] && cnt=$((cnt + 1)); done
  if [ $cnt -gt $RING ]; then
    drop=$((cnt - RING))
    for f in "$Q"/*.json; do
      [ -e "$f" ] || continue; [ $drop -le 0 ] && break
      rm -f "$f" "${f%.json}.meta"; drop=$((drop - 1))
    done
  fi
  fb_log "incident queued $P_CODE $P_ID"
  echo "fb-incident: queued $name"
}

cmd_raise() {
  [ $# -ge 2 ] || { echo "usage: fb-incident raise CODE \"summary\" [k=v ...]" >&2; return 2; }
  fb_valid_code "$1" || { echo "fb-incident: unknown code '$(printf '%s' "$1" | fb_clean "$1" 40)'" >&2; return 2; }
  mkdir -p "$Q" 2>/dev/null
  fb_with_lock "$QLOCK" 15 raise_locked "$@"
}

# ---------------------------------------------------------------- flush
conf_get() {   # conf_get KEY -> value of KEY=value in fb-cloud.conf (quotes and CR stripped). Read only here, never logged.
  sed -n -e "s/^[[:space:]]*$1=//p" "$FB_ETC/fb-cloud.conf" 2>/dev/null | head -n 1 | tr -d '\r' | sed -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'\$/\1/"
}

meta_read() {   # meta_read PKT -> sets M_F4 M_FN M_NOT
  M_F4=0; M_FN=0; M_NOT=0
  [ -f "${1%.json}.meta" ] && read -r M_F4 M_FN M_NOT < "${1%.json}.meta"
  case "$M_F4" in ''|*[!0-9]*) M_F4=0;; esac; case "$M_FN" in ''|*[!0-9]*) M_FN=0;; esac; case "$M_NOT" in 1) ;; *) M_NOT=0;; esac
}
meta_write() { printf '%s %s %s\n' "$M_F4" "$M_FN" "$M_NOT" | fb_write_atomic "${1%.json}.meta"; }

notify() {   # notify TEXT PRIO
  $FB_NOTIFY_CMD "Ferðabeinir" "$(printf '%s' "$1" | tr '\n' ' ' | cut -c1-400)" "$2" >/dev/null 2>&1 || true
}

report_append() {   # report_append PKT RESP
  _code=$(jget "$1" code); _sum=$(jget "$1" summary); _utc=$(jget "$1" utc); _up=$(jnum "$1" uptime_s)
  _sev=$(jget "$2" severity); _ti=$(jget "$2" title_is); _rc=$(jget "$2" root_cause_is)
  _oa=$(jget "$2" owner_action_is); _pt=$(jget "$2" post_trip_fix); _cf=$(jget "$2" confidence)
  [ -n "$_cf" ] || _cf=$(jnum "$2" confidence)
  [ -f "$2" ] && grep -qE '"fallback"[[:space:]]*:[[:space:]]*true' "$2" && _fb=1 || _fb=0
  [ -f "$REPORT" ] || printf '# Ferðabeinir: atvik og greining\n' > "$REPORT"
  {
    cat "$REPORT"
    printf '\n## %s | %s (uptime %ss)\n\n' "$(fb_clean_ext "$_code" 40)" "$(fb_clean_ext "$_utc" 40)" "${_up:-?}"
    printf -- '- summary: %s\n' "$(fb_clean_ext "$_sum" 300)"
    [ "$_fb" = 1 ] && printf -- '- source: FALLBACK (the cloud analysis was not available; this is a template answer)\n'
    [ -n "$_sev" ] && printf -- '- severity: %s\n' "$(fb_clean_ext "$_sev" 40)"
    [ -n "$_ti" ] && printf -- '- title: %s\n' "$(fb_clean_ext "$_ti")"
    [ -n "$_rc" ] && printf -- '- root cause: %s\n' "$(fb_clean_ext "$_rc")"
    [ -n "$_oa" ] && printf -- '- owner action: %s\n' "$(fb_clean_ext "$_oa")"
    [ -n "$_pt" ] && printf -- '- post-trip fix: %s\n' "$(fb_clean_ext "$_pt")"
    [ -n "$_cf" ] && printf -- '- confidence: %s\n' "$(fb_clean_ext "$_cf" 40)"
  } | awk '/^## /{n++} {l[NR]=$0; s[NR]=n} END{for(i=1;i<=NR;i++) if (s[i]==0 || s[i]>n-10) print l[i]}' | fb_write_atomic "$REPORT"
}

# POST one packet. Sets HTTP_CODE (000 = no answer). The token goes through a 0600 file read by curl (-H @file), never argv.
send_one() {   # send_one PKT RESP_HOSTPATH
  HTTP_CODE=000
  mkdir -p "$FB_HTTP_TMP_HOST" 2>/dev/null || return 0
  _b=fbinc.$$
  { printf 'Authorization: Bearer %s\r\n' "$TOKEN"; printf 'Content-Type: application/json\r\n'; } > "$FB_HTTP_TMP_HOST/$_b.h"
  cp "$1" "$FB_HTTP_TMP_HOST/$_b.p"; rm -f "$FB_HTTP_TMP_HOST/$_b.r"
  _o=$($FB_HTTP_CMD "$FB_CURL_MAXTIME" -X POST -H "@$FB_HTTP_TMP_GUEST/$_b.h" --data-binary "@$FB_HTTP_TMP_GUEST/$_b.p" \
        -o "$FB_HTTP_TMP_GUEST/$_b.r" -w '%{http_code}' "$ENDPOINT" 2>/dev/null)
  case "$_o" in [0-9][0-9][0-9]) HTTP_CODE=$_o;; *) HTTP_CODE=000;; esac
  [ -f "$FB_HTTP_TMP_HOST/$_b.r" ] && head -c 16384 "$FB_HTTP_TMP_HOST/$_b.r" > "$2"
  rm -f "$FB_HTTP_TMP_HOST/$_b.h" "$FB_HTTP_TMP_HOST/$_b.p" "$FB_HTTP_TMP_HOST/$_b.r"
}

fallback_notify() {   # fallback_notify PKT : short local notification (code + summary), once per packet
  notify "$(jget "$1" code): $(fb_clean_ext "$(jget "$1" summary)" 200)" 4
}

dead_letter() {   # dead_letter PKT
  mkdir -p "$DEAD"; mv -f "$1" "$DEAD/" 2>/dev/null; mv -f "${1%.json}.meta" "$DEAD/" 2>/dev/null
  cnt=0; for f in "$DEAD"/*.json; do [ -e "$f" ] && cnt=$((cnt + 1)); done
  for f in "$DEAD"/*.json; do [ -e "$f" ] || continue; [ $cnt -le $RING ] && break; rm -f "$f" "${f%.json}.meta"; cnt=$((cnt - 1)); done
}

cmd_flush() {
  [ -d "$Q" ] || return 0
  st=$(grep -oE '"state"[[:space:]]*:[[:space:]]*"[A-Z_]*"' "$FB_STATE_JSON" 2>/dev/null | head -n 1 | sed -e 's/.*:[[:space:]]*"//' -e 's/"$//')
  case "$st" in ONLINE_DIRECT|ONLINE_VPN|DNS_BLOCKED) ;; *) echo "fb-incident: not online (state=${st:-unknown}), nothing sent"; return 0;; esac
  first=""; for f in "$Q"/*.json; do [ -e "$f" ] && { first=$f; break; }; done
  [ -n "$first" ] || return 0
  exec 8>"$FLOCK"; $B flock -n 8 || { echo "fb-incident: another flush is running"; return 0; }
  ENDPOINT=${FB_CLOUD_ENDPOINT:-$(conf_get FB_CLOUD_ENDPOINT)}
  TOKEN=${FB_INGEST_TOKEN:-$(conf_get FB_INGEST_TOKEN)}
  RESP=$Q/.resp.$$; trap 'rm -f "$RESP"' EXIT
  dead_run=0   # set to 1 once a send found no answer: the rest only counts the attempt
  for f in "$Q"/*.json; do
    [ -e "$f" ] || continue
    meta_read "$f"
    if [ -z "$ENDPOINT" ] || [ -z "$TOKEN" ] || [ $dead_run = 1 ]; then HTTP_CODE=000
    else send_one "$f" "$RESP"; fi
    [ "$dead_run" = 0 ] && [ "$HTTP_CODE" = 000 ] && dead_run=1
    case "$HTTP_CODE" in
      200|201|409)
        [ "$HTTP_CODE" = 409 ] && [ ! -s "$RESP" ] && : > "$RESP"
        report_append "$f" "$RESP"
        _ti=$(jget "$RESP" title_is); _oa=$(jget "$RESP" owner_action_is); _sev=$(jget "$RESP" severity)
        case "$_sev" in critical|CRITICAL|Critical) _pr=5;; warn|warning|WARN|WARNING|Warn|Warning) _pr=4;; *) _pr=3;; esac
        if [ -n "$_ti" ]; then _tx="$_ti"; [ -n "$_oa" ] && _tx="$_ti — $_oa"
        else _tx="$(jget "$f" code): $(jget "$f" summary)"; _pr=3; fi
        notify "$(fb_clean_ext "$_tx" 400)" "$_pr"
        rm -f "$f" "${f%.json}.meta"
        fb_log "incident $(jget "$f" id) delivered ($HTTP_CODE)" ;;
      4??)
        M_F4=$((M_F4 + 1))
        if [ $M_F4 -ge 3 ]; then
          [ $M_NOT = 0 ] && { fallback_notify "$f"; M_NOT=1; }
          meta_write "$f"; dead_letter "$f"; fb_log "incident dead-lettered (HTTP $HTTP_CODE)"
        else meta_write "$f"; fb_log "incident rejected HTTP $HTTP_CODE ($M_F4/3)"; fi ;;
      *)  # timeout, 5xx, no config: keep for the next flush
        M_FN=$((M_FN + 1))
        if [ $M_FN -ge 3 ] && [ $M_NOT = 0 ]; then fallback_notify "$f"; M_NOT=1; fi
        meta_write "$f"; fb_log "incident not delivered (HTTP $HTTP_CODE, flush $M_FN)" ;;
    esac
  done
  rm -f "$RESP"
  return 0
}

cmd_report_now() {
  cmd_raise MANUAL_REPORT "${1:-Handvirk skýrsla frá eiganda}" || return $?
  cmd_flush
}

case "${1:-}" in
  raise) shift; cmd_raise "$@";;
  flush) cmd_flush;;
  report-now) shift; cmd_report_now "$@";;
  *) echo "usage: fb-incident raise CODE \"summary\" [k=v ...] | flush | report-now [\"summary\"]" >&2; exit 2;;
esac

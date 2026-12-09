#!/bin/sh
# Ferðabeinir v2: captive-portal helper (8 Dec). Subcommands:
#   probe        print the HTTP status of the connectivity probe (gstatic first, cp.cloudflare second), empty = no answer
#   verify       a real site over verified HTTPS answers too (0 yes, 1 no: the probe host is whitelisted, 2 cannot tell)
#   try-accept   STRICT auto-accept of a plain "accept the terms" page. Exit 0 = accepted (probe answers 204 afterwards),
#                1 = not attempted / not accepted (decision + reason logged), 2 = already online (204, nothing done).
# SAFETY (the page is attacker-controlled data, never code): no script is run, nothing from the HTML is evaluated by the
# shell (values are parsed by awk and percent-encoded there), at most ONE POST, only to http/https on the page's own host or
# its redirect host, and only when the form needs no personal data (no password / email / room / name / phone / card /
# CAPTCHA, no JavaScript needed to submit). Logged: http_status, redirect_host, sanitised title, decision, reason. Nothing else.
# HTTP goes through http_get / http_post: FB_HTTP_GET=cmd (cmd URL BODYFILE HDRFILE) and
# FB_HTTP_POST=cmd (cmd URL DATA BODYFILE HDRFILE) override them (tests); the cmd must NOT follow redirects, or may (busybox wget does).
FB_LIB=${FB_LIB:-/etc/fb/lib.sh}
. "$FB_LIB"
LC_ALL=C; export LC_ALL
PROBE_URL=http://connectivitycheck.gstatic.com/generate_204
PROBE_URL2=http://cp.cloudflare.com/generate_204
SLEEP=${FB_SLEEP:-sleep}
TAB=$(printf '\t')
W=$FB_DIR/portal.$$
trap '[ -n "$FB_KEEP" ] || rm -f "$W".*' EXIT

http_get() {   # url bodyfile hdrfile
  if [ -n "$FB_HTTP_GET" ]; then "$FB_HTTP_GET" "$1" "$2" "$3" >/dev/null 2>&1; return 0; fi
  $B timeout 15 $B wget -S -q -T 6 -O "$2" "$1" >/dev/null 2>"$3"   # busybox wget: -S prints the headers to stderr
  return 0
}
http_post() {  # url data bodyfile hdrfile   (data is already percent-encoded, passed as ONE argument, never through a shell)
  if [ -n "$FB_HTTP_POST" ]; then "$FB_HTTP_POST" "$1" "$2" "$3" "$4" >/dev/null 2>&1; return 0; fi
  $B timeout 15 $B wget -S -q -T 6 -O "$3" --post-data "$2" "$1" >/dev/null 2>"$4"
  return 0
}
hdr_status() { tr -d '\r' < "$1" 2>/dev/null | awk '/^[ \t]*HTTP\//{s=$2} END{gsub(/[^0-9]/,"",s); print s}'; }
hdr_locs() { tr -d '\r' < "$1" 2>/dev/null | awk 'tolower($0) ~ /^[ \t]*location:/ {sub(/^[^:]*:[ \t]*/,""); print}' | tr -cd 'A-Za-z0-9:/._?=&%~+#@;,\n-'; }

probe_code() {
  for _u in $PROBE_URL $PROBE_URL2; do
    http_get "$_u" "$W.pb" "$W.ph"; _c=$(hdr_status "$W.ph")
    [ -n "$_c" ] && { echo "$_c"; return 0; }
  done
  echo ""
}

authority() { _a=${1#*://}; _a=${_a%%[/?#]*}; printf '%s' "$_a" | tr 'A-Z' 'a-z'; }
scheme_ok() { case "$1" in http://?*|https://?*) return 0 ;; esac; return 1; }
resolve() {    # base rel -> absolute url on stdout (nothing if the scheme is not http/https)
  _b=$1; _r=$2
  case "$_r" in
    http://*|https://*) printf '%s' "$_r"; return 0 ;;
    //*) printf '%s' "${_b%%://*}:$_r"; return 0 ;;
    /*|\?*|\#*|'') ;;
    *) case "${_r%%[/?#]*}" in *:*) return 0 ;; esac ;;   # javascript:, data:, ftp: ...
  esac
  _resolve_rel "$_b" "$_r"
}
_resolve_rel() {
  _sch=${1%%://*}; _au=$(authority_raw "$1"); _p=${1#*://}; _p=${_p#"$_au"}; _p=${_p%%[?#]*}
  case "$2" in
    '') printf '%s://%s%s' "$_sch" "$_au" "$_p" ;;
    /*) printf '%s://%s%s' "$_sch" "$_au" "$2" ;;
    \?*|\#*) printf '%s://%s%s%s' "$_sch" "$_au" "$_p" "$2" ;;
    *) _d=${_p%/*}; printf '%s://%s%s/%s' "$_sch" "$_au" "$_d" "$2" ;;
  esac
}
authority_raw() { _a=${1#*://}; printf '%s' "${_a%%[/?#]*}"; }

san_title() { tr -d '\r\n\t' | tr -cd ' -~' | tr -d '`$\\"' | cut -c1-120; }
page_title() {  # file -> sanitised title
  tr '\r\n\t' '   ' < "$1" 2>/dev/null | head -c 262144 | sed -n 's/.*<[Tt][Ii][Tt][Ll][Ee][^>]*>\([^<]*\).*/\1/p' | head -n 1 | san_title
}

# awk form analyser: reads the page (newlines already blanked), prints lines: REJECT<TAB>reason | NFORM<TAB>n | METHOD/ACTION | F<TAB>name<TAB>value (encoded)
FORM_AWK='
BEGIN { for (i = 1; i < 256; i++) ord[sprintf("%c", i)] = i }
function rej(r) { print "REJECT\t" r; exit 0 }
function enc(x,   o, i, c) { o = ""; for (i = 1; i <= length(x); i++) { c = substr(x, i, 1); if (c ~ /[A-Za-z0-9._~-]/) o = o c; else o = o sprintf("%%%02X", ord[c]) } return o }
function dec(x) { gsub(/&quot;/, "\"", x); gsub(/&#0*39;|&apos;/, "\047", x); gsub(/&lt;/, "<", x); gsub(/&gt;/, ">", x); gsub(/&amp;/, "\\&", x); return x }
function getattr(t, lt, a,   p, rest, q, v, e) {
  if (!match(lt, "[ ]" a "[ ]*=[ ]*")) return ""
  p = RSTART + RLENGTH; q = substr(t, p, 1)
  if (q == "\"" || q == "\047") { rest = substr(t, p + 1); e = index(rest, q); v = e ? substr(rest, 1, e - 1) : rest }
  else { rest = substr(t, p); e = match(rest, /[ >]/); v = e ? substr(rest, 1, e - 1) : rest }
  return v
}
function hasattr(lt, a) { return match(lt, "[ ]" a "([ =/>]|$)") }
function strip(op, cl,   i, j) {   # remove open..close blocks (case-insensitive) from s, keep l in step
  while ((i = index(l, op)) > 0) { j = index(substr(l, i), cl); if (!j) { s = substr(s, 1, i - 1); l = tolower(s); break }
    s = substr(s, 1, i - 1) " " substr(s, i + j - 1 + length(cl)); l = tolower(s) }
}
function sens(x,   n, k) {   # personal-data field names in several languages
  n = x; gsub(/[^a-z0-9]/, "", n)
  if (n ~ /(mail|room|zimmer|vaerelse|vrelse|herbergi|chambre|habitacion|surname|lastname|familyname|nachname|phone|mobile|passw|creditcard|cardnumber|cardno|cvv|cvc|firstname|fullname|guestname|username|login)/) return 1
  k = x; gsub(/[^a-z0-9]+/, " ", k); k = " " k " "
  if (k ~ / (tel|cc|card|pin|name|last|surname|zip|dob|birth) /) return 1
  return 0
}
{ s = s " " $0 }
END {
  l = tolower(s)
  if (l ~ /(recaptcha|hcaptcha|turnstile|captcha|g-recaptcha|geetest)/) rej("captcha")
  # Neon 8 Dec: anything that smells of money, vouchers or tiers is for the owner to decide, never auto-accepted
  if (l ~ /(voucher|access code|accesscode|prepaid|purchase|buy now|pay now|payment|price|pricing|premium|upgrade|per hour|per day|credit card|€|£|\$[0-9]|[0-9] ?(eur|usd|gbp|isk|dkk|sek|nok|kr)[^a-z])/) rej("payment-or-voucher")
  # noscript saying JavaScript is needed
  t = l
  while ((i = index(t, "<noscript")) > 0) { t = substr(t, i); j = index(t, "</noscript"); b = j ? substr(t, 1, j) : t; if (b ~ /script/) rej("noscript-needs-js"); t = substr(t, 10) }
  # scripts: a script that builds or submits a form means the page needs JavaScript
  t = l
  while ((i = index(t, "<script")) > 0) { t = substr(t, i); j = index(t, "</script"); b = j ? substr(t, 1, j) : t
    if (b ~ /(<form|createelement|\.submit *\(|submit\(\)|innerhtml *=|document\.write)/) rej("script-builds-or-submits-form"); t = substr(t, 8) }
  strip("<!--", "-->"); strip("<script", "</script>"); strip("<style", "</style>"); strip("<noscript", "</noscript>")
  n = 0; t = l; while ((i = index(t, "<form")) > 0) { n++; t = substr(t, i + 5) }
  print "NFORM\t" n
  if (n == 0) rej("no-static-form")
  if (n > 1) rej("multiple-forms")
  fs = index(l, "<form"); body = substr(s, fs); fe = index(tolower(body), "</form"); if (fe) body = substr(body, 1, fe - 1)
  nsub = 0; nf = 0; first = 1
  while ((i = index(body, "<")) > 0) {
    body = substr(body, i); j = index(body, ">"); if (!j) break
    tag = substr(body, 1, j); body = substr(body, j + 1); lt = tolower(tag)
    match(lt, /^<[a-z0-9]+/); nm = substr(lt, 2, RLENGTH - 1)
    if (match(lt, /[ ]on[a-z]+[ ]*=/)) rej("inline-javascript")
    if (nm == "form") {
      m = tolower(getattr(tag, lt, "method")); if (m != "post") rej("method-not-post")
      a = dec(getattr(tag, lt, "action")); if (tolower(a) ~ /^[ ]*(javascript|data|vbscript):/) rej("javascript-action")
      e = tolower(getattr(tag, lt, "enctype")); if (e ~ /multipart/) rej("multipart")
      gsub(/[^A-Za-z0-9:\/._?=\&%~+#@;,-]/, "", a); print "ACTION\t" a; continue
    }
    if (nm == "textarea" || nm == "select") rej("needs-user-input")
    if (nm == "button") {
      ty = tolower(getattr(tag, lt, "type")); if (ty == "" ) ty = "submit"
      if (ty == "button") rej("script-button")
      if (ty == "reset") continue
      nsub++; if (nsub == 1) { sn = dec(getattr(tag, lt, "name")); sv = dec(getattr(tag, lt, "value")); if (sn != "") sub_f = "F\t" enc(sn) "\t" enc(sv) }
      continue
    }
    if (nm != "input") continue
    ty = tolower(getattr(tag, lt, "type")); if (ty == "") ty = "text"
    na = tolower(dec(getattr(tag, lt, "name"))); id = tolower(dec(getattr(tag, lt, "id")))
    if (ty == "password") rej("password-field")
    if (ty == "email" || ty == "tel") rej("personal-data-field")
    if (ty == "submit") { nsub++; if (nsub == 1) { sn = dec(getattr(tag, lt, "name")); sv = dec(getattr(tag, lt, "value")); if (sn != "") sub_f = "F\t" enc(sn) "\t" enc(sv) } continue }
    if (ty == "reset") continue
    if (ty == "button" || ty == "image") rej("script-button")
    if (ty != "hidden" && (sens(na) || sens(id))) rej("personal-data-field")
    if (ty == "hidden") { if (sens(na) || sens(id)) rej("personal-data-field"); nn = dec(getattr(tag, lt, "name")); if (nn == "") continue; v = dec(getattr(tag, lt, "value")); if (length(v) > 500) rej("oversize"); out[++nf] = "F\t" enc(nn) "\t" enc(v); continue }
    if (ty == "checkbox") { nn = dec(getattr(tag, lt, "name")); if (nn == "") continue; v = dec(getattr(tag, lt, "value")); if (v == "" && !hasattr(lt, "value")) v = "on"; if (v == "") v = "on"; out[++nf] = "F\t" enc(nn) "\t" enc(v); continue }
    rej("needs-user-input")   # text, radio, file, number, ... : something a person must fill in
  }
  if (nsub < 1) rej("no-submit-button")
  if (nsub > 1) rej("several-submit-buttons")   # Neon 8 Dec: "free 30 min" vs "paid 24 h": never pick one for the owner
  if (nf > 40) rej("oversize")
  for (k = 1; k <= nf; k++) print out[k]
  if (sub_f != "") print sub_f
  print "OK"
}'

dec_log() {   # decision reason
  _dec=$1; _rs=$2
  fb_log "portal: http_status=${st:-none} redirect_host=${rhost:-none} title=\"${title}\" decision=$_dec reason=$_rs"
}

try_accept() {
  code=$(probe_code)
  st=$code; rhost=""; title=""
  if [ "$code" = 204 ]; then dec_log none already-online; return 2; fi
  [ -n "$code" ] || { st=""; dec_log none no-answer; return 1; }
  url=$PROBE_URL; first_host=""; nred=0; iter=0
  while :; do
    iter=$((iter + 1)); [ $iter -le 5 ] || { dec_log reject too-many-redirects; return 1; }
    http_get "$url" "$W.body" "$W.hdr"; st=$(hdr_status "$W.hdr")
    hdr_locs "$W.hdr" > "$W.locs"
    while IFS= read -r loc; do
      [ -n "$loc" ] || continue
      nred=$((nred + 1)); [ $nred -le 3 ] || { dec_log reject too-many-redirects; return 1; }
      nu=$(resolve "$url" "$loc")
      scheme_ok "$nu" || { dec_log reject redirect-not-http; return 1; }
      url=$nu; rhost=$(authority "$url" | tr -cd 'a-z0-9.:-'); [ -n "$first_host" ] || first_host=$rhost
    done < "$W.locs"
    case "$st" in 3??) [ -s "$W.locs" ] || { dec_log reject redirect-without-location; return 1; } ;; *) break ;; esac
  done
  [ "$st" = 200 ] || { dec_log reject "http-${st:-none}"; return 1; }
  title=$(page_title "$W.body")
  tr '\r\n\t' '   ' < "$W.body" | head -c 262144 > "$W.page"
  grep -qi '<' "$W.page" || { dec_log reject not-html; return 1; }
  awk "$FORM_AWK" "$W.page" > "$W.form" 2>/dev/null
  rj=$(awk -F"$TAB" '$1=="REJECT"{print $2; exit}' "$W.form")
  [ -z "$rj" ] || { dec_log reject "$rj"; return 1; }
  grep -qx OK "$W.form" || { dec_log reject parse-failed; return 1; }
  act=$(awk -F"$TAB" '$1=="ACTION"{print $2; exit}' "$W.form")
  post_url=$(resolve "$url" "$act")
  scheme_ok "$post_url" || { dec_log reject action-not-http; return 1; }
  pa=$(authority_raw "$post_url"); case "$pa" in *@*) dec_log reject action-userinfo; return 1 ;; esac
  pa=$(authority "$post_url"); fa=$(authority "$url")
  if [ "$pa" != "$fa" ] && [ "$pa" != "$(printf '%s' "$first_host" | tr 'A-Z' 'a-z')" ]; then dec_log reject action-foreign-host; return 1; fi
  data=$(awk -F"$TAB" '$1=="F"{printf "%s%s=%s", (n++ ? "&" : ""), $2, $3}' "$W.form")
  http_post "$post_url" "$data" "$W.pbody" "$W.phdr"      # the one and only POST
  pst=$(hdr_status "$W.phdr")
  $SLEEP 2
  code=$(probe_code)
  if [ "$code" = 204 ]; then dec_log accept "post-ok post_status=${pst:-none}"; return 0; fi
  dec_log reject "post-no-204 post_status=${pst:-none}"; return 1
}

# verify (Neon 8 Dec): some portals let the probe hosts through (204) while everything else is still blocked. A real site
# over verified HTTPS (curl + CA bundle in the chroot, fetch.sh) must answer too. Exit 0 = real internet, 1 = the probe is
# lying (TLS/connect failed), 2 = cannot tell (no chroot/curl, clock unset, ...): callers then trust the 204 as before.
verify() {
  if [ -n "$FB_VERIFY_CMD" ]; then "$FB_VERIFY_CMD"; return $?; fi
  # two unrelated big sites: one blocked site (a country or a hotel filter) must not read as "no internet"
  _vr=2
  for _vu in ${FB_VERIFY_URL:-https://en.wikipedia.org/ https://www.cloudflare.com/}; do
    /bin/sh ${FB_SCRIPTS:-/etc}/fetch.sh --raw 12 -s -o /dev/null -I "$_vu" >/dev/null 2>&1
    case $? in 0) return 0 ;; 1) _vr=1 ;; esac
  done
  return $_vr
}
case "$1" in
  probe) probe_code ;;
  try-accept) try_accept; exit $? ;;
  verify) verify; _v=$?; fb_log "portal: verify https=$_v"; exit $_v ;;
  *) echo "usage: portal.sh probe|try-accept|verify" >&2; exit 64 ;;
esac

#!/bin/sh
# mock FB_HTTP_GET: get.sh URL BODYFILE HDRFILE. Does NOT follow redirects. Uses $MOCK/{routes,probe-seq,online,req.log}.
# routes: URL|status|location|bodyfile        probe-seq: one line per gstatic probe: "204" | "302" | "-" (no answer) [ssid=NAME]
url=$1; body=$2; hdr=$3
up=$(cut -d. -f1 "$FB_UPTIME")
fl=off; [ -f "$FB_PREFIX/run/captive" ] && fl=on
echo "$up GET $url flag=$fl" >> "$MOCK/req.log"
: > "$body"; : > "$hdr"
reply() { { printf 'HTTP/1.1 %s X\r\n' "$1"; [ -z "$2" ] || printf 'Location: %s\r\n' "$2"; printf '\r\n'; } > "$hdr"; [ -z "$3" ] || cp "$3" "$body"; }
case "$url" in
  *generate_204)
    if [ -f "$MOCK/online" ]; then reply 204 "" ""; exit 0; fi
    if [ -s "$MOCK/probe-seq" ]; then
      case "$url" in *gstatic*) ;; *) exit 0 ;; esac
      line=$(head -n 1 "$MOCK/probe-seq"); [ "$(wc -l < "$MOCK/probe-seq")" -le 1 ] || sed -i 1d "$MOCK/probe-seq"
      code=${line%% *}; case "$line" in *ssid=*) printf '%s\n' "${line##*ssid=}" > "$FB_PREFIX/run/uplink-ssid" ;; esac
      case "$code" in -) exit 0 ;; 204) reply 204 "" "" ;; *) reply "$code" "http://login.hotel.test/portal" "" ;; esac
      exit 0
    fi ;;
esac
r=$(awk -F'|' -v u="$url" '$1==u {print; exit}' "$MOCK/routes" 2>/dev/null)
if [ -z "$r" ]; then reply 404 "" ""; exit 0; fi
st=$(echo "$r" | cut -d'|' -f2); loc=$(echo "$r" | cut -d'|' -f3); f=$(echo "$r" | cut -d'|' -f4)
reply "$st" "$loc" "$f"

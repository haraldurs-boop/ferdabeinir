#!/bin/sh
# Network "recipes" (26 Nov): what each saved network needed last time, remembered per SSID and applied
# when the router joins it again. The password is already kept by wpa_supplicant; this adds three flags:
#   portal=1   the network had a login page        -> say so at once on joining
#   browser=1  the login was done in our browser   -> open the browser by itself when the page appears
#   vpn=1      the VPN was on while using it       -> switch the VPN on after joining (never off by itself)
# File: /etc/net-recipes, one line per SSID: "ssid<TAB>portal=0<TAB>browser=0<TAB>vpn=0".
#   recipe.sh set portal|browser|vpn 0|1    for the network we are on now (/run/uplink-ssid)
#   recipe.sh get portal|browser|vpn         prints 0 or 1 for the current network
#   recipe.sh apply                          called by wifi-sta.sh after a join
#   recipe.sh forget SSID                    called when a saved network is forgotten
#   recipe.sh text                           one line for the Tengivakt page
B=/bin/busybox
F=/etc/net-recipes
SSID=$($B cat /run/uplink-ssid 2>/dev/null); export SSID   # awk reads it from ENVIRON (no escape processing)
case "$SSID" in *"	"*) exit 0 ;; esac   # a tab in a name would break the file: such a network gets no recipe

get() { $B awk -F'\t' -v k="$1" 'BEGIN { s = ENVIRON["SSID"] } $1 == s { for (i = 2; i <= NF; i++) { split($i, a, "="); if (a[1] == k) { print a[2]; f = 1 } } } END { if (!f) print 0 }' $F 2>/dev/null || echo 0; }

case "$1" in
set)
  [ -n "$SSID" ] || exit 0
  case "$2" in portal|browser|vpn) ;; *) exit 2 ;; esac
  case "$3" in 0|1) ;; *) exit 2 ;; esac
  [ "$(get "$2")" = "$3" ] && $B awk -F'\t' 'BEGIN { s = ENVIRON["SSID"] } $1 == s { f = 1 } END { exit !f }' $F 2>/dev/null && exit 0
  $B touch $F
  $B awk -F'\t' -v k="$2" -v v="$3" 'BEGIN { OFS = "\t"; s = ENVIRON["SSID"] }
    $1 == s { found = 1; p = 0; b = 0; n = 0
              for (i = 2; i <= NF; i++) { split($i, a, "="); if (a[1] == "portal") p = a[2]; if (a[1] == "browser") b = a[2]; if (a[1] == "vpn") n = a[2] }
              if (k == "portal") p = v; if (k == "browser") b = v; if (k == "vpn") n = v
              print s, "portal=" p, "browser=" b, "vpn=" n; next }
    { print }
    END { if (!found) print s, "portal=" (k == "portal" ? v : 0), "browser=" (k == "browser" ? v : 0), "vpn=" (k == "vpn" ? v : 0) }' $F > $F.tmp && $B mv $F.tmp $F && $B fsync $F /etc 2>/dev/null   # 3 Dec: global sync is only every 10 min now
  ;;
get) get "$2" ;;
apply)
  [ -n "$SSID" ] || exit 0
  if [ "$(get vpn)" = 1 ] && [ ! -e /etc/vpn-on ]; then
    /bin/sh /etc/ev.sh "Uppskrift fyrir $SSID: kveiki á VPN eins og síðast"
    ( /bin/sh /etc/vpn.sh on ) </dev/null >/dev/null 2>&1 &
  fi
  [ "$(get portal)" = 1 ] && /bin/sh /etc/ev.sh "Uppskrift fyrir $SSID: netið krafðist innskráningar síðast"
  ;;
forget) [ -n "$2" ] && [ -f $F ] && GONE="$2" $B awk -F'\t' '$1 != ENVIRON["GONE"]' $F > $F.tmp && $B mv $F.tmp $F
        [ -n "$2" ] && [ -f /etc/portal-forms ] && GONE="$2" $B awk -F'\t' '$1 != ENVIRON["GONE"]' /etc/portal-forms > /etc/portal-forms.tmp \
          && chmod 600 /etc/portal-forms.tmp && $B mv /etc/portal-forms.tmp /etc/portal-forms && $B fsync /etc/portal-forms /etc ;;   # remembered login goes too
text)
  [ -n "$SSID" ] || exit 0
  t=""; [ "$(get portal)" = 1 ] && t="innskráning"; [ "$(get browser)" = 1 ] && t="${t:+$t · }vafri"; [ "$(get vpn)" = 1 ] && t="${t:+$t · }VPN"
  $B awk -F'\t' 'BEGIN { s = ENVIRON["SSID"] } $1 == s { f = 1 } END { exit !f }' /etc/portal-forms 2>/dev/null && t="${t:+$t · }sjálfvirk innskráning"
  echo "Uppskrift netsins: ${t:-ekkert sérstakt}"
  ;;
*) echo "usage: recipe.sh set|get|apply|forget|text"; exit 2 ;;
esac

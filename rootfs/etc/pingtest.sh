#!/bin/sh
# Latency, jitter and packet loss (26 Nov): 10 pings each to the gateway, the internet (1.1.1.1) and, when
# the VPN is on, the exit node. Jitter = mean difference between consecutive round trips (RFC 3550 style).
# Writes /run/pingtest.txt (shown on the Tengivakt page). Runs when that page is opened and every 15 min
# from keepalive. Usage: pingtest.sh
B=/bin/busybox
OUT=/run/pingtest.txt
LOCK=/run/pingtest.lock
[ -e $LOCK ] && exit 0
: > $LOCK
trap 'rm -f $LOCK' EXIT

one() {   # label host
  $B ping -c 10 -i 0.3 -W 2 "$2" 2>/dev/null | $B awk -v l="$1" '
    /time=/ { x = $0; sub(/.*time=/, "", x); t = x + 0; n++; s += t; if (n > 1) { d = t - p; if (d < 0) d = -d; j += d } p = t }
    END { loss = int((10 - n) * 10 + 0.5)
          if (l ~ /^Internet/ && n > 0) { q = "/run/uplink-q.tmp"; printf "PING_MS=%.0f\nLOSS_PCT=%d\n", (n ? s / n : -1), loss > q; close(q)
                                 system("mv /run/uplink-q.tmp /run/uplink-q.env") }   # for the uplink quality strip
          if (n) printf "  %s: %.0f ms · flökt %.1f ms · tap %d%%\n", l, s / n, (n > 1 ? j / (n - 1) : 0), loss
          else   printf "  %s: svarar ekki (tap 100%%)\n", l }' | $B tr '.' ','
}

gw=$(ip route 2>/dev/null | $B awk '/^default/ {print $3; exit}')
# no uplink yet (or flight mode): no numbers for the quality strip rather than a false "100 % loss"
[ -z "$gw" ] || [ -e /run/flight ] && rm -f /run/uplink-q.env
{
  echo "Svartími (10 pakkar, kl. $($B date -u +%H:%M) UTC):"
  if [ -e /run/flight ]; then echo "  Flugvélarhamur: engin mæling"
  else
    [ -n "$gw" ] && one "Gátt" "$gw" || echo "  Gátt: engin"
    if [ -e /etc/vpn-on ] && ip link show tailscale0 >/dev/null 2>&1; then
      one "Internet (um VPN)" 1.1.1.1
      ex=$(/usr/sbin/tailscale --socket=/run/tailscale.sock status 2>/dev/null | $B awk '/exit node/ {print $1; exit}')
      [ -n "$ex" ] && one "VPN-hnútur" "$ex"
    else
      one "Internet" 1.1.1.1
    fi
  fi
} > $OUT.tmp && $B mv $OUT.tmp $OUT
# quality history per network (29 Nov): /etc/net-quality "ssid<TAB>ping_ms<TAB>loss_pct<TAB>Mbit/s<TAB>epoch"
# (ping smoothed over visits), shown in the Wi-Fi list as "síðast: gott · 12 ms"
Q=/etc/net-quality; S=$($B head -n 1 /run/uplink-ssid 2>/dev/null); export S   # exact name (some end in a space)
pq=$($B sed -n 's/^PING_MS=//p' /run/uplink-q.env 2>/dev/null); lq=$($B sed -n 's/^LOSS_PCT=//p' /run/uplink-q.env 2>/dev/null)
mq=$($B sed -n 's/.*niður \([0-9]*\) Mbit.*/\1/p' /run/speedtest.txt 2>/dev/null)
if [ -n "$S" ] && [ -n "$pq" ] && [ "$pq" -ge 0 ] 2>/dev/null; then
  [ -f $Q ] || { : > $Q; chmod 600 $Q; }
  $B awk -F'\t' -v OFS='\t' -v p="$pq" -v l="${lq:-0}" -v m="$mq" -v t="$($B date +%s)" 'BEGIN { s = ENVIRON["S"] }
    $1 == s { f = 1; p = int(($2 + p) / 2); if (m == "") m = $4; print s, p, l, m, t; next } { print }
    END { if (!f) print s, p, l, m, t }' $Q | $B tail -n 40 > $Q.tmp && $B mv $Q.tmp $Q && $B fsync $Q /etc 2>/dev/null   # 3 Dec: sync is only every 10 min now
fi
/bin/sh /etc/nethist.sh ping "${pq:--1}" "${lq:-0}"
# queue target follows the latency (qos.sh); only when the class changed, and say so once

old=$($B cut -d'|' -f4 /run/qos.txt 2>/dev/null)
p=$($B sed -n 's/^PING_MS=//p' /run/uplink-q.env 2>/dev/null); p=${p:--1}
if [ "$p" -gt 300 ] 2>/dev/null; then cls=satellite; elif [ "$p" -gt 120 ] 2>/dev/null; then cls="rtt 300ms"; else cls=internet; fi
if [ -n "$old" ] && [ "$cls" != "$old" ] && [ -x /etc/qos.sh ]; then
  /bin/sh /etc/qos.sh apply
  [ "$cls" != internet ] && /bin/sh /etc/autonote.sh "Langur svartími ($p ms, t.d. flugvél): forgangsröðun aðlöguð"
fi

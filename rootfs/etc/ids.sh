#!/bin/sh
# Kaffihúsavaktari: watches the uplink neighbour table for MAC changes on the same IP (possible ARP spoofing).
# Every 30 s: compare with the previous snapshot. Alerts go to /run/ids.alerts (kept last 20, with timestamp).
B=/bin/busybox
export PATH=/bin:/sbin:/usr/sbin
while true; do
  GW=$($B ip route 2>/dev/null | $B awk '/^default/ {print $3; exit}')   # every round: the gateway changes with the network
  $B ip neigh show dev wlan0 2>/dev/null | $B awk '$2=="lladdr" && $1 ~ /^[0-9.]+$/ {print $1, $3}' | $B sort > /run/ids.now
  if [ -f /run/ids.prev ]; then
    $B awk -v gw="$GW" 'NR==FNR {old[$1]=$2; next} ($1 in old) && old[$1] != $2 {
        tag = ($1 == gw) ? "GATEWAY" : "IP"
        print tag, $1, old[$1], "->", $2 }' /run/ids.prev /run/ids.now | while read TAG IP OLD ARROW NEW; do
      echo "$($B date +%s) $($B date -u +%H:%M) $TAG $IP $OLD -> $NEW" >> /run/ids.alerts
      ( /bin/sh /etc/vpn-auto.sh apply ) </dev/null >/dev/null 2>&1 &   # VPN on (mode "untrusted")
      if [ "$TAG" = GATEWAY ]; then /bin/sh /etc/ev.sh "Árásarvakt: VIÐVÖRUN, beinir netsins ($IP) skipti um vélbúnaðarauðkenni. Getur bent á svikabeini (ARP-svik)"; else /bin/sh /etc/ev.sh "Árásarvakt: tæki $IP skipti um vélbúnaðarauðkenni"; fi
    done
    $B tail -n 20 /run/ids.alerts > /run/ids.tmp 2>/dev/null && $B mv /run/ids.tmp /run/ids.alerts
  fi
  $B mv /run/ids.now /run/ids.prev
  # recent alerts (last 30 min) drive the tile
  NOW=$($B date +%s)
  $B awk -v t=$((NOW-1800)) '$1 > t' /run/ids.alerts 2>/dev/null | $B wc -l > /run/ids.count
  $B sleep 30
done

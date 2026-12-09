#!/bin/sh
# Kaffihúsavaktari: watches the uplink's DEFAULT GATEWAY for a MAC change (possible ARP spoofing / rogue router).
# 3 Dec: ordinary hosts are no longer compared: hotel DHCP churn (a new device taking an old address) and the
# netvakt subnet sweeps made "IP -> new MAC" a normal event and caused false alarms and needless VPN switches.
# 8 Dec (false alarm at a shopping mall, 3 Dec; big hotel/mall networks answer for the gateway from several boxes:
# VRRP/HSRP pairs, per-access-point proxy ARP): the gateway MAC is LEARNED per network instead of compared with the
# last round only:
#   - every MAC seen for this gateway on this network is remembered (/run/ids.known: "ssid|gw mac");
#   - for the first 10 min on a network, new MACs are learned silently;
#   - a change back to a known MAC, or a new MAC right after roaming to another access point (BSSID changed in
#     the last 2 min), is learned silently too;
#   - an alarm needs a NEW MAC on the same access point after the learning time, seen in 2 rounds in a row
#     (one odd ARP reply is not enough). If the new MAC is also another host's MAC (the classic spoof sign: an
#     attacker answering for the gateway with its own card) the message says so.
# Every 30 s. Alerts go to /run/ids.alerts (kept last 20, with timestamp).
B=/bin/busybox
export PATH=/bin:/sbin:/usr/sbin
K=/run/ids.known
learn_s=0; ss0=""; bss0=""; bss_t=0; cand=""
while true; do
  NOW=$($B date +%s)
  GW=$($B ip route 2>/dev/null | $B awk '/^default/ && $5 != "ap0" {print $3; exit}')   # every round: the gateway changes with the network
  SS=$($B cat /run/uplink-ssid 2>/dev/null)
  BSS=$(/usr/sbin/iw dev wlan0 link 2>/dev/null | $B awk '/^Connected to/ {print $3; exit}')
  [ "$SS" != "$ss0" ] && { ss0=$SS; learn_s=$NOW; cand=""; }
  [ "$BSS" != "$bss0" ] && { bss0=$BSS; bss_t=$NOW; }
  GWM=""
  [ -n "$GW" ] && GWM=$($B ip neigh show $GW dev wlan0 2>/dev/null | $B awk '$2=="lladdr" {print tolower($3); exit}')
  if [ -n "$GW" ] && [ -n "$GWM" ] && [ -n "$SS" ]; then
    key="$SS|$GW $GWM"
    if ! $B grep -qxF -e "$key" $K 2>/dev/null; then
      # the same MAC answering for another IP too (not the gateway): the classic ARP-spoof sign
      other=$($B ip neigh show dev wlan0 2>/dev/null | $B awk -v g="$GW" -v m="$GWM" '$1 != g && tolower($3) == m {print $1; exit}')
      known=$($B grep -cF -e "$SS|$GW " $K 2>/dev/null)
      # learning first: proxy-ARP access points answer for EVERY address with their own MAC, so "same MAC as
      # another host" is normal there right after joining or roaming
      if [ "${known:-0}" -eq 0 ] || [ $((NOW - learn_s)) -lt 600 ] || [ $((NOW - bss_t)) -lt 120 ]; then alarm=0
      elif [ "$cand" = "$GWM" ]; then
        if [ -n "$other" ]; then why="skipti um vélbúnaðarauðkenni, og nýja auðkennið tilheyrir líka tækinu $other"
        else why="skipti um vélbúnaðarauðkenni"; fi; alarm=1
      else cand=$GWM; alarm=2; fi          # first sighting: wait one more round
      if [ $alarm != 2 ]; then
        echo "$key" >> $K; $B tail -n 200 $K > $K.t && $B mv $K.t $K; cand=""
      fi
      if [ $alarm = 1 ]; then
        echo "$NOW $($B date -u +%H:%M) GATEWAY $GW -> $GWM" >> /run/ids.alerts
        ( /bin/sh /etc/vpn-auto.sh apply ) </dev/null >/dev/null 2>&1 &   # VPN on (mode "untrusted")
        /bin/sh /etc/ev.sh "Árásarvakt: VIÐVÖRUN, beinir netsins ($GW) $why. Getur bent á svikabeini (ARP-svik)"
        /bin/sh /etc/notify.sh "Árásarvakt" "Beinir netsins ($GW) $why: mögulega ARP-svik" 5   # ntfy (only if /etc/ntfy.conf)
        $B tail -n 20 /run/ids.alerts > /run/ids.tmp 2>/dev/null && $B mv /run/ids.tmp /run/ids.alerts
      fi
    else cand=""; fi
  fi
  # recent alerts (last 30 min) drive the tile
  $B awk -v t=$((NOW-1800)) '$1 > t' /run/ids.alerts 2>/dev/null | $B wc -l > /run/ids.count
  $B sleep 30
done

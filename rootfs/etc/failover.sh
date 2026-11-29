#!/bin/sh
# Backup uplink (28 Nov): if the network we are on has no internet for 3 min, join the owner's backup network
# (/etc/backup-ssid, e.g. the phone's Wi-Fi hotspot; a saved network, so its password is known), and every
# 30 min try the original network again. A login page is not a failure. Uses the backup's data: opt-in.
B=/bin/busybox
ev() { /bin/sh /etc/ev.sh "$*"; }
bad=0; tried=0
while true; do
  $B sleep 30
  BK=$($B cat /etc/backup-ssid 2>/dev/null); [ -n "$BK" ] || { bad=0; continue; }
  [ -f /run/flight ] || [ -f /run/uplink-paused ] && { bad=0; continue; }
  $B grep -q '^busy' /run/wifi-state.txt 2>/dev/null && continue
  ns=$($B cut -d'|' -f1 /run/netstate.txt 2>/dev/null); cur=$($B cat /run/uplink-ssid 2>/dev/null)
  if [ -f /run/on-backup ]; then
    # on the backup: back to the original every 30 min if it is in range (wifi-net rolls back if it fails)
    read -r since orig < /run/on-backup   # "epoch ssid" (ssid may contain spaces)
    case "$since" in ''|*[!0-9]*) since=0;; esac
    if [ -n "$orig" ] && [ "$orig" != "?" ] && [ $(( $($B date +%s) - since )) -ge 1800 ] && /usr/sbin/iw dev wlan0 scan dump 2>/dev/null | $B sed -n 's/^[[:space:]]*SSID: //p' | while IFS= read -r x; do $B printf '%b\n' "$x"; done | $B grep -qxF -e "$orig"; then   # seen in the kernel's last scan results (no new scan)
      echo "$($B date +%s) $orig" > /run/on-backup
      printf '%s' "$orig" > /run/wifi-req.ssid; : > /run/wifi-req.psk
      /bin/sh /etc/autonote.sh "Reyni aftur við $(/bin/sh /etc/fall.sh acc "$orig") (á varaneti í 30 mín.)"
      /bin/sh /etc/wifi-net.sh connect
      [ "$($B cat /run/uplink-ssid 2>/dev/null)" = "$orig" ] && rm -f /run/on-backup
    fi
    continue
  fi
  case "$ns" in noinet|nolink) bad=$((bad + 1));; *) bad=0;; esac
  if [ $bad -ge 6 ] && [ "$cur" != "$BK" ]; then   # 6 x 30 s = 3 min without internet
    bad=0
    /bin/sh /etc/autonote.sh "Skipti yfir á varanetið $(/bin/sh /etc/fall.sh acc "$BK"): ekkert internet á $(/bin/sh /etc/fall.sh dat "${cur:-netinu}") í 3 mín."
    echo "$($B date +%s) ${cur:-?}" > /run/on-backup
    printf '%s' "$BK" > /run/wifi-req.ssid; : > /run/wifi-req.psk
    /bin/sh /etc/wifi-net.sh connect
    [ "$($B cat /run/uplink-ssid 2>/dev/null)" = "$BK" ] || { ev "Varanet: náði ekki sambandi við $(/bin/sh /etc/fall.sh acc "$BK")"; rm -f /run/on-backup; }
    [ -f /run/on-backup ] && /bin/sh /etc/qos.sh apply   # data saver on the backup (qos.sh)
  fi
done

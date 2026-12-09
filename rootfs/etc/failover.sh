#!/bin/sh
# Backup uplink (28 Nov): if the network we are on has no internet for 4 failed probes in a row (3 Dec: keepalive.sh probes
# every 15 s after a failure, so ~1-1.5 min; it used to be 3 min of 30 s reads that counted each 60 s probe twice), join the owner's backup network
# (/etc/backup-ssid, e.g. the phone's Wi-Fi hotspot; a saved network, so its password is known), and every
# 30 min try the original network again. A login page is not a failure. Uses the backup's data: opt-in.
B=/bin/busybox
ev() { /bin/sh /etc/ev.sh "$*"; }
# 3 Dec (owner decision C, MS-NCT): Ferdanet's vendor IE ("metered", ap-conf.sh) must follow /run/on-backup. ap-conf.sh only reads the
# flag when hostapd is (re)started, and wifi-net.sh's same-channel fast path does not restart it. So after every change of the
# flag (and after the connect that follows) compare what the running AP config says with the flag, and if they differ rebuild it
# and restart the AP with "ap-restart.sh --fast" (~3 s; ap-restart.sh falls back to the full restart by itself).
ap_follow() {
  [ -f /run/flight ] && return 0
  have=0; $B grep -q '^vendor_elements=DD080050F21102' /run/hostapd-ap.conf 2>/dev/null && have=1
  want=0; [ -f /run/on-backup ] && want=1
  [ $have = $want ] && return 0
  /bin/sh /etc/ap-restart.sh --fast "Ferdanet: $([ $want = 1 ] && echo 'merkt sem mælt net (varanet)' || echo 'ekki lengur mælt net')"
}
bad=0; tried=0; lastseq=""
while true; do
  $B sleep 10
  BK=$($B cat /etc/backup-ssid 2>/dev/null); [ -n "$BK" ] || { bad=0; continue; }
  [ -f /run/backup-capped ] && { bad=0; continue; }   # v2: the trip's backup data cap (fb/backupcap.sh) is used up
  [ -f /run/flight ] || [ -f /run/uplink-paused ] && { bad=0; continue; }
  $B grep -q '^busy' /run/wifi-state.txt 2>/dev/null && continue
  ns=$($B cut -d'|' -f1 /run/netstate.txt 2>/dev/null); cur=$($B cat /run/uplink-ssid 2>/dev/null)
  if [ -f /run/on-backup ]; then
    # on the backup: back to the original every 30 min if it is in range (wifi-net rolls back if it fails)
    read -r since orig < /run/on-backup   # "epoch ssid" (ssid may contain spaces)
    case "$since" in ''|*[!0-9]*) since=0;; esac
    if [ -n "$orig" ] && [ "$orig" != "?" ] && [ $(( $($B date +%s) - since )) -ge 1800 ] && /usr/sbin/iw dev wlan0 scan dump 2>/dev/null | $B sed -n 's/^[[:space:]]*SSID: //p' | while IFS= read -r x; do $B printf '%b\n' "$x"; done | $B grep -qxF -e "$orig"; then   # seen in the kernel's last scan results (no new scan)
      # 3 Dec: the flag goes away BEFORE the return connect (a successful full restart then builds Ferdanet without the
      # "metered" IE at once); if the return fails the flag is put back (new timestamp = next try in 30 min)
      rm -f /run/on-backup
      printf '%s' "$orig" > /run/wifi-req.ssid; : > /run/wifi-req.psk
      /bin/sh /etc/autonote.sh "Reyni aftur við $(/bin/sh /etc/fall.sh acc "$orig") (á varaneti í 30 mín.)"
      /bin/sh /etc/wifi-net.sh connect
      if [ "$($B cat /run/uplink-ssid 2>/dev/null)" != "$orig" ]; then echo "$($B date +%s) $orig" > /run/on-backup; fi
      ap_follow                                   # same-channel fast path / rollback: the AP config may be stale
      [ -f /run/on-backup ] || ( /bin/sh /etc/qos.sh apply ) </dev/null >/dev/null 2>&1 &   # leave the data saver
    fi
    continue
  fi
  # 3 Dec: count only NEW probe results from keepalive.sh (/run/netsample.txt "seq|epoch|raw state"); a result older than
  # 150 s, or one already counted, is ignored. A login page, ok, flight and restart reset the count.
  sq=""; sep=""; sst=""; [ -r /run/netsample.txt ] && IFS='|' read -r sq sep sst _mono < /run/netsample.txt
  if [ -n "$sq" ] && [ "$sq" != "$lastseq" ]; then
    lastseq=$sq
    if [ $(( $($B date +%s) - ${sep:-0} )) -lt 150 ]; then
      case "$sst" in noinet|nolink) bad=$((bad + 1));; *) bad=0;; esac
    fi
  fi
  if [ $bad -ge 4 ] && [ "$cur" != "$BK" ]; then   # 4 failed probes in a row (~1-1.5 min)
    bad=0
    /bin/sh /etc/autonote.sh "Skipti yfir á varanetið $(/bin/sh /etc/fall.sh acc "$BK"): ekkert internet á $(/bin/sh /etc/fall.sh dat "${cur:-netinu}") í 3 mín."
    echo "$($B date +%s) ${cur:-?}" > /run/on-backup
    printf '%s' "$BK" > /run/wifi-req.ssid; : > /run/wifi-req.psk
    /bin/sh /etc/wifi-net.sh connect
    [ "$($B cat /run/uplink-ssid 2>/dev/null)" = "$BK" ] || { ev "Varanet: náði ekki sambandi við $(/bin/sh /etc/fall.sh acc "$BK")"; rm -f /run/on-backup; }
    ap_follow                                     # vendor IE on/off to match (3 Dec, C)
    [ -f /run/on-backup ] && /bin/sh /etc/qos.sh apply   # data saver on the backup (qos.sh)
  fi
done

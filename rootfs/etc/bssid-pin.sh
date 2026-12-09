#!/bin/sh
# BSSID pinning (3 Dec, owner-approved, OFF until /etc/bssid-pin exists).
# Problem: on a network with several access points (same SSID on more than one BSSID: hotel, campus, a home with a repeater)
# wpa_supplicant may roam by itself; a roam to another channel takes Ferdanet down (one radio, one channel).
# Idea: once connected with a decent signal, tell wpa_supplicant to stay on THIS access point (runtime only, nothing is
# written to wpa_supplicant.conf, so a restart of wpa_supplicant always forgets it) and take the pin away at the first sign
# that the access point is bad. A pin must never trap us on a dead or weak access point.
#   bssid-pin.sh pin            called by wifi-sta.sh after AP-ENABLED. Pins only if ALL hold: /etc/bssid-pin exists, the network is
#                               not in /etc/wifi-locks (the owner's own, permanent lock, wifi-net.sh lock), the same SSID is
#                               seen on 2 or more BSSIDs in wpa_supplicant's scan cache, signal >= -75 dBm, wpa_state is
#                               COMPLETED and the gateway answers a ping (a gateway that ignores ping would look "dead" later).
#   bssid-pin.sh unpin [why]    clear the pin ("bssid any"). why = text for the event log; "quiet" = kernel log only.
#   bssid-pin.sh check          called every 15 s by wifiwatch.sh while a pin is active (/run/bssid-pin exists). Unpins when
#                               - /etc/bssid-pin was removed, or the network is no longer the pinned one (the owner picked another)
#                               - wlan0 not associated for 15 s or more
#                               - signal below -82 dBm for 60 s (continuous)
#                               - the gateway did not answer a ping twice in a row (2 checks, ~15 s apart)
# Other unpin triggers (callers): wifi-sta.sh unpins "quiet" on EVERY new bring-up (never carry a pin across restarts),
# wifi-net.sh connect / disconnect unpin when the owner (or failover) changes network.
# After an unpin nothing pins again until the next wifi-sta.sh bring-up: no pin/unpin flapping.
# Time is measured with /proc/uptime (an NTP step must not look like 15 s or 60 s of trouble).
# wpa_cli: the pin is set with "set_network <id> bssid <mac>", cleared with "set_network <id> bssid any" (the same calls
# wifi-net.sh lock/unlock use, known to work here; the short "bssid <id> any" command wants a real MAC address).
B=/bin/busybox
export PATH=/bin:/sbin:/usr/sbin
W="/usr/sbin/wpa_cli -p /run/wpa -i wlan0"
S=/run/bssid-pin             # state: "id|bssid|ssid"
ev() { /bin/sh /etc/ev.sh "$*"; }
up() { read -r u _ < /proc/uptime; echo "${u%.*}"; }
sig() { /usr/sbin/iw dev wlan0 link 2>/dev/null | $B awk '/signal:/ {print int($2); exit}'; }
gwip() { ip route 2>/dev/null | $B awk '/^default/ && /wlan0/ {print $3; exit}'; }
clear_aux() { rm -f $S.disc $S.low $S.gw; }

do_unpin() {   # $1 = why
  clear_aux
  [ -s $S ] || { rm -f $S; return 0; }
  IFS='|' read -r id bs ss < $S
  rm -f $S
  # only touch the network we pinned: after a wpa_supplicant restart the ids can be different
  if [ -n "$id" ] && $W list_networks 2>/dev/null | $B awk -F '\t' -v i="$id" -v s="$ss" '$1 == i && $2 == s {f = 1} END {exit !f}'; then
    [ "$($W set_network "$id" bssid any 2>/dev/null)" = OK ] || echo "BSSIDPIN unpin: wpa_cli failed (id $id)" > /dev/kmsg
  fi
  case "$1" in
    quiet|"") echo "BSSIDPIN unpinned ($1)" > /dev/kmsg;;
    *) ev "BSSID-festing felld niður: $1 (netið $(/bin/sh /etc/fall.sh acc "$ss"), sendir $bs)";;
  esac
}

case "$1" in
  pin)
    [ -f /etc/bssid-pin ] || exit 0
    [ -f /run/flight ] && exit 0
    [ -s $S ] && exit 0
    st=$($W status 2>/dev/null)
    [ "$(echo "$st" | $B sed -n 's/^wpa_state=//p')" = COMPLETED ] || exit 0
    id=$(echo "$st" | $B sed -n 's/^id=//p' | $B head -n 1)
    bs=$(echo "$st" | $B sed -n 's/^bssid=//p' | $B head -n 1)
    ss=$(echo "$st" | $B sed -n 's/^ssid=//p' | $B head -n 1)
    case "$id" in ''|*[!0-9]*) exit 0;; esac
    [ -n "$bs" ] && [ -n "$ss" ] || exit 0
    case "$ss" in *\\*|*\"*) exit 0;; esac       # odd names: leave alone
    $B grep -qxF -e "$ss" /etc/wifi-locks 2>/dev/null && { echo "BSSIDPIN skipped: network is locked by the owner" > /dev/kmsg; exit 0; }
    # how many access points of this network does wpa_supplicant know? (scan_results: bssid, freq, signal, flags, ssid; tab separated)
    n=$($W scan_results 2>/dev/null | $B awk -F '\t' -v s="$ss" 'NR > 1 && $5 == s {print tolower($1)}' | $B sort -u | $B wc -l)
    [ "$n" -ge 2 ] || { echo "BSSIDPIN skipped: only $n access point seen" > /dev/kmsg; exit 0; }
    sg=$(sig); [ -n "$sg" ] && [ "$sg" -ge -75 ] || { echo "BSSIDPIN skipped: signal ${sg:-?} dBm" > /dev/kmsg; exit 0; }
    gw=$(gwip); [ -n "$gw" ] && $B ping -c 1 -W 2 "$gw" >/dev/null 2>&1 || { echo "BSSIDPIN skipped: gateway does not answer ping" > /dev/kmsg; exit 0; }
    [ "$($W set_network "$id" bssid "$bs" 2>/dev/null)" = OK ] || { echo "BSSIDPIN pin failed (id $id)" > /dev/kmsg; exit 0; }
    echo "$id|$bs|$ss" > $S; clear_aux
    ev "BSSID-festing: fastur á sendi $bs (netið $(/bin/sh /etc/fall.sh acc "$ss"), $n sendar sjást, merki $sg dBm)" ;;
  unpin)
    shift; do_unpin "$*" ;;
  check)
    [ -s $S ] || { rm -f $S; clear_aux; exit 0; }
    IFS='|' read -r id bs ss < $S
    [ -f /etc/bssid-pin ] || { do_unpin "slökkt á stillingunni"; exit 0; }
    [ -f /run/flight ] && { do_unpin quiet; exit 0; }
    now=$(up)
    st=$($W status 2>/dev/null)
    wst=$(echo "$st" | $B sed -n 's/^wpa_state=//p')
    cs=$(echo "$st" | $B sed -n 's/^ssid=//p' | $B head -n 1); cb=$(echo "$st" | $B sed -n 's/^bssid=//p' | $B head -n 1)
    if [ "$wst" = COMPLETED ]; then
      rm -f $S.disc
      if [ "$cs" != "$ss" ]; then do_unpin "annað net valið"; exit 0; fi
      if [ -n "$cb" ] && [ "$cb" != "$bs" ]; then do_unpin "tengt við annan sendi en festur"; exit 0; fi
      # signal: below -82 dBm for 60 s in a row
      sg=$(sig)
      if [ -n "$sg" ] && [ "$sg" -lt -82 ]; then
        [ -s $S.low ] || echo "$now" > $S.low
        t0=$($B cat $S.low); [ $((now - t0)) -ge 60 ] && { do_unpin "merki undir -82 dBm í 60 s ($sg dBm)"; exit 0; }
      else rm -f $S.low; fi
      # gateway: two pings in a row without an answer
      gw=$(gwip)
      if [ -n "$gw" ]; then
        if $B ping -c 1 -W 2 "$gw" >/dev/null 2>&1; then rm -f $S.gw
        else
          c=$($B cat $S.gw 2>/dev/null); c=$(( ${c:-0} + 1 )); echo $c > $S.gw
          [ $c -ge 2 ] && { do_unpin "gáttin svaraði ekki tvisvar í röð"; exit 0; }
        fi
      fi
    else
      # not associated (scanning, authenticating, disconnected, or wpa_supplicant gone): 15 s is enough
      rm -f $S.low $S.gw
      [ -s $S.disc ] || echo "$now" > $S.disc
      t0=$($B cat $S.disc); [ $((now - t0)) -ge 15 ] && { do_unpin "ótengt í $((now - t0)) s"; exit 0; }
    fi ;;
  *) echo "usage: bssid-pin.sh pin|unpin [why]|check"; exit 2 ;;
esac
exit 0

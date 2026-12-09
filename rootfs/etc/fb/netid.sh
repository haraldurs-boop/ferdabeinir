#!/bin/sh
# Open networks are known by more than their name (v2, 8 Dec; owner's decision). Anyone can broadcast "Hotel-Guest";
# a saved OPEN network would be joined automatically wherever that name appears. So for every saved open network we
# remember a fingerprint of the real one and compare on every automatic join:
#   OUI   the vendor part (first 3 bytes) of the access points' BSSIDs   (big sites: several, same vendor)
#   GWMAC the gateway's MAC                                               (from the ARP table)
#   DHCP  the DHCP server's identity (option 54)                          (udhcpc: $serverid)
#   PHOST the login page's host name                                       (captive.sh: /run/portal-url.txt)
# A join MATCHES when the gateway MAC or the DHCP server matches, or the OUI and the portal host both match.
# No record yet = first join: learn. Mismatch on an AUTOMATIC join (not chosen on the screen) = leave the network,
# disable it in wpa_supplicant until the owner picks it again, and say why. Chosen on the screen = trust + learn.
#   netid.sh observe              print the current observation (one KEY=value per line)
#   netid.sh learn SSID           merge the current observation into SSID's record
#   netid.sh verdict SSID         print: learn | match | mismatch   (pure, tests)
#   netid.sh auto                 called after each DHCP lease: open network? verdict, act
# Records: /etc/fb-netid/<md5 of SSID> (KEY=value lines, values space-separated, newest first, max 8 each).
. ${FB_LIB:-/etc/fb/lib.sh}
E=${FB_SCRIPTS:-/etc}
DIR=$FB_ETC/fb-netid
key() { printf '%s' "$1" | $B md5sum | cut -c1-16; }
observe() {
  bss=$(iw dev wlan0 link 2>/dev/null | awk '/^Connected to/ {print tolower($3); exit}')
  gw=$(ip route 2>/dev/null | awk '/^default/ && $5 != "ap0" {print $3; exit}')
  gwm=""; [ -n "$gw" ] && gwm=$(ip neigh show "$gw" dev wlan0 2>/dev/null | awk '$2 == "lladdr" {print tolower($3); exit}')
  ph=$(sed -n 's#^[a-z]*://\([^/:?]*\).*#\1#p' $FB_RUN/portal-url.txt 2>/dev/null | head -n 1)
  echo "OUI=$(echo "$bss" | cut -c1-8)"
  echo "GWMAC=$gwm"
  echo "DHCP=$(head -n 1 $FB_RUN/dhcp-server 2>/dev/null)"
  echo "PHOST=$ph"
}
get() { sed -n "s/^$1=//p" "$2" 2>/dev/null | head -n 1; }
has() { [ -n "$2" ] && echo " $(get "$1" "$3") " | grep -qF " $2 "; }
learn() {
  mkdir -p "$DIR"; f="$DIR/$(key "$1")"; o=$(observe)
  { echo "SSID=$(echo "$1" | tr -d '\n')"
    for k in OUI GWMAC DHCP PHOST; do
      new=$(echo "$o" | sed -n "s/^$k=//p"); old=$(get $k "$f")
      v=$(for x in $new $old; do echo "$x"; done | awk 'NF && !seen[$0]++' | head -n 8 | tr '\n' ' ' | sed 's/ $//')
      echo "$k=$v"
    done; } | fb_write_atomic "$f"
}
verdict() {
  f="$DIR/$(key "$1")"; [ -s "$f" ] || { echo learn; return; }
  o=$(observe); g=$(echo "$o" | sed -n 's/^GWMAC=//p'); d=$(echo "$o" | sed -n 's/^DHCP=//p')
  u=$(echo "$o" | sed -n 's/^OUI=//p'); p=$(echo "$o" | sed -n 's/^PHOST=//p')
  if has GWMAC "$g" "$f" || has DHCP "$d" "$f"; then echo match
  elif has OUI "$u" "$f" && has PHOST "$p" "$f"; then echo match
  elif [ -z "$(get GWMAC "$f")$(get DHCP "$f")" ]; then echo learn   # nothing solid learned yet
  else echo mismatch; fi
}
case "$1" in
  observe) observe ;;
  learn) learn "$2" ;;
  verdict) verdict "$2" ;;
  auto)
    st=$(wpa_cli -p $FB_RUN/wpa -i wlan0 status 2>/dev/null)
    echo "$st" | grep -qx 'key_mgmt=NONE' || exit 0          # only open networks need this
    ss=$(head -n 1 $FB_RUN/uplink-ssid 2>/dev/null); [ -n "$ss" ] || ss=$(echo "$st" | sed -n 's/^ssid=//p')
    [ -n "$ss" ] || exit 0
    gw=$(ip route 2>/dev/null | awk '/^default/ && $5 != "ap0" {print $3; exit}')
    [ -n "$gw" ] && $B ping -c 1 -W 2 "$gw" >/dev/null 2>&1    # fill the ARP entry
    if [ -e $FB_RUN/wifi-pick ] || [ -e $FB_RUN/netid-trust ]; then learn "$ss"; rm -f $FB_RUN/netid-trust; exit 0; fi   # chosen on the screen
    v=$(verdict "$ss"); fb_log "netid: $ss -> $v"
    case "$v" in
      learn|match) learn "$ss" ;;
      mismatch)
        id=$(echo "$st" | sed -n 's/^id=//p')
        [ -n "$id" ] && wpa_cli -p $FB_RUN/wpa -i wlan0 disable_network "$id" >/dev/null 2>&1
        wpa_cli -p $FB_RUN/wpa -i wlan0 disconnect >/dev/null 2>&1
        grep -qxF -e "$ss" $FB_RUN/netid-blocked 2>/dev/null && exit 0   # said once; a Wi-Fi restart re-enabled it
        echo "$ss" >> $FB_RUN/netid-blocked
        /bin/sh $E/autonote.sh "Opið net „$ss“ er ekki það sama og síðast (annar beinir): tengdist ekki sjálfkrafa. Veldu það á listanum ef þú treystir því" 2>/dev/null
        /bin/sh $E/ev.sh "Netvörn: opið net með sama nafni en öðru fingrafari ($ss), aftengt" 2>/dev/null ;;
    esac ;;
  *) echo "usage: netid.sh observe|learn SSID|verdict SSID|auto" >&2; exit 2 ;;
esac
exit 0

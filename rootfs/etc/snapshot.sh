#!/bin/sh
# Settings snapshots (29 Nov): saved networks, Ferdanet, VPN and router choices, so a bad change can be undone.
#   snapshot.sh take      one snapshot in /etc/snap (root only, the newest 7 kept); daily from init
#   snapshot.sh restore   back to the newest snapshot that is at least 12 h old, then restart Wi-Fi
#   snapshot.sh info      prints the time of the snapshot "restore" would use (for the screen)
# Holds the Wi-Fi passwords, so it never leaves the phone (not in updates, not on the web page).
B=/bin/busybox; D=/etc/snap
L="etc/wpa_supplicant/wpa_supplicant.conf etc/hostapd/hostapd-ap.conf etc/backup-ssid etc/backup-nosave etc/vpn-mode
   etc/vpn-strict etc/vpn-on etc/fn-ctl etc/fn-cap etc/fn-isolate etc/dev-names etc/net-recipes etc/wifi-locks
   etc/wifi-mac etc/wifi-mac-kind etc/web.pass"
pick() { now=$($B date +%s); for f in $($B ls -1r $D/*.tar 2>/dev/null); do t=${f##*/}; t=${t%.tar}; [ $((now - t)) -ge 43200 ] && { echo "$f"; return; }; done; }
case "$1" in
  take)
    mkdir -p $D && chmod 700 $D
    ex=""; for f in $L; do [ -e /$f ] && ex="$ex $f"; done
    n=$D/$($B date +%s).tar
    (cd / && $B tar -cf $n.tmp $ex) && chmod 600 $n.tmp && $B tar -tf $n.tmp >/dev/null 2>&1 && $B mv $n.tmp $n && $B fsync $n $D; rm -f $n.tmp
    $B ls -1t $D/*.tar | $B tail -n +8 | while read -r f; do rm -f "$f"; done ;;
  info)
    f=$(pick); [ -n "$f" ] && { t=${f##*/}; $B date -d @${t%.tar} '+%d.%m. kl. %H:%M'; } ;;
  restore)
    f=$(pick); [ -n "$f" ] || { echo "ekkert afrit nógu gamalt"; exit 1; }
    $B tar -tf "$f" etc/wpa_supplicant/wpa_supplicant.conf >/dev/null 2>&1 || { /bin/sh /etc/ev.sh "Stillingar: afritið er skemmt, ekkert sett aftur"; exit 1; }
    t=${f##*/}; when=$($B date -d @${t%.tar} '+%d.%m. kl. %H:%M')
    /bin/sh /etc/snapshot.sh take          # what we have now can be undone again too
    for x in $L; do [ -e /$x ] && $B tar -tf "$f" "$x" >/dev/null 2>&1 || case "$x" in etc/wpa_supplicant/*|etc/hostapd/*|etc/web.pass) ;; *) rm -f /$x;; esac; done
    (cd / && $B tar -xf "$f")
    /bin/sh /etc/ap-restart.sh "Stillingar settar aftur eins og þær voru $when, Wi-Fi endurræst" ;;
  loop)
    $B sleep 900; while :; do /bin/sh /etc/snapshot.sh take; $B sleep 86400; done ;;
esac

#!/bin/sh
# Flight mode: "on" turns off AP and Wi-Fi uplink; "off" restores them via wifi-sta.sh. Clock keeps running.
B=/bin/busybox
export PATH=/bin:/sbin:/usr/sbin
case "$1" in
  on)
    : > /run/flight
    for p in $($B ps | $B awk '/hostapd|wpa_supplicant|udhcpd|udhcpc -i wlan0/ && !/awk/ {print $1}'); do kill $p 2>/dev/null; done
    /usr/sbin/iw dev ap0 del 2>/dev/null
    $B ip link set wlan0 down 2>/dev/null
    echo "FLIGHT on" > /dev/kmsg; [ "$2" = quiet ] || /bin/sh /etc/ev.sh "Flugvélarhamur: kveikt, Wi-Fi og Ferdanet slökkt" ;;
  off)
    rm -f /run/uplink-paused
    rm -f /run/flight
    ( /bin/sh /etc/wifi-sta.sh ) </dev/null >/var/log/wifi-sta.log 2>&1 &
    echo "FLIGHT off" > /dev/kmsg; [ "$2" = quiet ] || /bin/sh /etc/ev.sh "Flugvélarhamur: slökkt, Wi-Fi og Ferdanet ræst" ;;
  *) echo "usage: flight.sh on|off" ;;
esac

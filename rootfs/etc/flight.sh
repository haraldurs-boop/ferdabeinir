#!/bin/sh
# Flight mode: "on" turns off AP and Wi-Fi uplink; "off" restores them via wifi-sta.sh. Clock keeps running.
# 2 Dec: "on quiet" is the router's own Wi-Fi restart (wifiwatch, ap-restart, wifi-net ...), not the owner's airplane
# mode: it also sets /run/flight-internal, so screens and keepalive show "Endurræsi Wi-Fi" instead of "Flugvélarhamur".
# The owner's "on" (screen, web page) removes the marker, so a restart that overlaps the owner's choice counts as theirs.
B=/bin/busybox
. ${FB_LIB:-/etc/fb/lib.sh}; fb_net_guard "$0" "$@"   # 8 Dec: runs under net.lock (see lib.sh)
export PATH=/bin:/sbin:/usr/sbin
case "$1" in
  on)
    : > /run/flight
    if [ "$2" = quiet ]; then : > /run/flight-internal; else rm -f /run/flight-internal; fi
    # 30 Nov: stop a bring-up that is still running, or the next "off" refuses to start ("already running")
    # while this one carries on with killed daemons, leaving Wi-Fi down (seen when a connect was cancelled)
    op=$($B cat /run/wifi-sta.pid 2>/dev/null); [ -n "$op" ] && [ "$op" != "$$" ] && kill "$op" 2>/dev/null; rm -f /run/wifi-sta.pid
    for p in $($B ps | $B awk '/hostapd|wpa_supplicant|udhcpd|udhcpc -i wlan0/ && !/awk/ {print $1}'); do kill $p 2>/dev/null; done
    /usr/sbin/iw dev ap0 del 2>/dev/null
    $B ip link set wlan0 down 2>/dev/null
    echo "FLIGHT on" > /dev/kmsg; [ "$2" = quiet ] || /bin/sh /etc/ev.sh "Flugvélarhamur: kveikt, Wi-Fi og Ferdanet slökkt" ;;
  off)
    rm -f /run/uplink-paused
    rm -f /run/flight /run/flight-internal
    ( /bin/sh /etc/wifi-sta.sh ) </dev/null >>/var/log/wifi-sta.log 2>&1 &
    echo "FLIGHT off" > /dev/kmsg; [ "$2" = quiet ] || /bin/sh /etc/ev.sh "Flugvélarhamur: slökkt, Wi-Fi og Ferdanet ræst" ;;
  *) echo "usage: flight.sh on|off" ;;
esac

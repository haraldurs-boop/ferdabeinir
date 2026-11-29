#!/bin/sh
# Restart Ferdanet cleanly on mainline (28 Nov). Restarting hostapd alone (also after re-creating ap0) leaves the
# old BSS in the WCN3680 firmware ("hal_delete_bss failed err=16") and broadcast frames (DHCP) stop reaching
# devices; tested twice. A full Wi-Fi restart (wlan0 down, everything brought up again) clears it, so every
# "restart the AP" in the system goes through here. Usage: ap-restart.sh "reason for the event log"
B=/bin/busybox
[ -f /run/flight ] && exit 0                       # the owner turned Wi-Fi off: leave it off
[ -n "$1" ] && /bin/sh /etc/autonote.sh "$1"
/bin/sh /etc/flight.sh on quiet; $B sleep 3; /bin/sh /etc/flight.sh off quiet

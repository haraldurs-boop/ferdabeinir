#!/bin/sh
# Reload the Wi-Fi driver without touching the WCNSS processor (29 Nov, Carbon "tier 1", tested: ~3.5 s, then
# the normal bring-up). Deeper than a normal Wi-Fi restart: the driver's scan state, stations and DMA rings are
# rebuilt, like switching Wi-Fi off and on in Android. (Stopping/starting the WCNSS itself wedges the chip on
# this kernel and needs a reboot: never do that.) The radio comes back as phy1, phy2...: wifi-sta.sh reads it.
#   wifi-reload.sh ["reason for the event log"]
B=/bin/busybox
. ${FB_LIB:-/etc/fb/lib.sh}; fb_net_guard "$0" "$@"   # 8 Dec: runs under net.lock (see lib.sh)
. /etc/hw.sh
export PATH=/bin:/sbin:/usr/sbin
# 3 Dec: a lock older than 2 min is stale (the script was killed); wifiwatch's escalation ladder calls this too
[ -e /run/wifi-reload.lock ] && [ $(( $($B date +%s) - $($B stat -c %Y /run/wifi-reload.lock 2>/dev/null || echo 0) )) -gt 120 ] && rm -f /run/wifi-reload.lock
[ -e /run/wifi-reload.lock ] && exit 0; : > /run/wifi-reload.lock; trap 'rm -f /run/wifi-reload.lock; /bin/sh /etc/flight.sh off quiet' EXIT
/bin/sh /etc/flight.sh on quiet; $B sleep 2
$B rmmod wcn36xx 2>/dev/null; $B sleep 1
$B grep -q '^wcn36xx ' /proc/modules 2>/dev/null && echo "W1 wcn36xx did not unload (in use)" > /dev/kmsg
if [ "$KMAIN" = 1 ]; then mload wcn36xx   # mainline: with its dependencies in order (hw.sh)
else $B modprobe wcn36xx 2>/dev/null || $B insmod /lib/modules/$($B uname -r)/kernel/drivers/net/wireless/ath/wcn36xx/wcn36xx.ko 2>/dev/null; fi
n=0; until [ -d /sys/class/net/wlan0 ] || [ $n -ge 30 ]; do $B sleep 1; n=$((n + 1)); done
/bin/sh /etc/autonote.sh "${1:-Wi-Fi-rekill endurhlaðinn}"

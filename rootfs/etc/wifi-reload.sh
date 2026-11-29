#!/bin/sh
# Reload the Wi-Fi driver without touching the WCNSS processor (29 Nov, Carbon "tier 1", tested: ~3.5 s, then
# the normal bring-up). Deeper than a normal Wi-Fi restart: the driver's scan state, stations and DMA rings are
# rebuilt, like switching Wi-Fi off and on in Android. (Stopping/starting the WCNSS itself wedges the chip on
# this kernel and needs a reboot: never do that.) The radio comes back as phy1, phy2...: wifi-sta.sh reads it.
#   wifi-reload.sh ["reason for the event log"]
B=/bin/busybox
[ -e /run/wifi-reload.lock ] && exit 0; : > /run/wifi-reload.lock; trap 'rm -f /run/wifi-reload.lock; /bin/sh /etc/flight.sh off quiet' EXIT
/bin/sh /etc/flight.sh on quiet; $B sleep 2
$B rmmod wcn36xx 2>/dev/null; $B sleep 1
$B modprobe wcn36xx 2>/dev/null || $B insmod /lib/modules/$($B uname -r)/kernel/drivers/net/wireless/ath/wcn36xx/wcn36xx.ko 2>/dev/null
n=0; until [ -d /sys/class/net/wlan0 ] || [ $n -ge 30 ]; do $B sleep 1; n=$((n + 1)); done
/bin/sh /etc/autonote.sh "${1:-Wi-Fi-rekill endurhlaðinn}"

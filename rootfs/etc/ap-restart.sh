#!/bin/sh
# Restart Ferdanet cleanly on mainline (28 Nov). Restarting hostapd alone (also after re-creating ap0) leaves the
# old BSS in the WCN3680 firmware ("hal_delete_bss failed err=16") and broadcast frames (DHCP) stop reaching
# devices; tested twice. A full Wi-Fi restart (wlan0 down, everything brought up again) clears it, so every
# "restart the AP" in the system goes through here. Usage: ap-restart.sh [--fast] "reason for the event log"
# 30 Nov: --fast (Ferdanet must move to the uplink's new channel) restarts hostapd alone, ~3 s instead of ~25 s and
# the uplink is not touched, but ONLY with the patched driver (AP BSS lifecycle + broadcast STA fix; it has the
# ap_sw_gtk parameter). If Ferdanet is not up again within 12 s, or with the stock driver: the full restart.
B=/bin/busybox
. ${FB_LIB:-/etc/fb/lib.sh}; fb_net_guard "$0" "$@"   # 8 Dec: runs under net.lock (see lib.sh)
[ -f /run/flight ] && exit 0                       # the owner turned Wi-Fi off: leave it off
rm -f /run/ap-idle                                 # 26 Dec: any restart wakes a resting Ferdanet (apidle.sh)
fast=0; [ "$1" = --fast ] && { fast=1; shift; }
[ -n "$1" ] && /bin/sh /etc/autonote.sh "$1"
if [ $fast = 1 ] && [ -e /sys/module/wcn36xx/parameters/ap_sw_gtk ] && [ ! -f /etc/ap-fast-off ]; then
  f=$(/usr/sbin/iw dev wlan0 link 2>/dev/null | $B awk '/freq/{print int($2)}')
  if [ -n "$f" ]; then
    for p in $($B ps | $B awk '$4 == "/usr/sbin/hostapd" {print $1}'); do kill $p 2>/dev/null; done   # exact program, never a shell whose command line mentions it
    n=0; while $B ps | $B awk '$4 == "/usr/sbin/hostapd" {f = 1} END {exit !f}' && [ $n -lt 5 ]; do $B sleep 1; n=$((n + 1)); done
    ch=$(/bin/sh /etc/ap-conf.sh "$f")
    if [ "$ch" = 0 ]; then
      # 3 Dec: the uplink moved to a frequency Ferdanet cannot mirror (radar channel ...): wifi-sta.sh decides (ap-dfs-blocked)
      echo "W4 uplink on $f MHz, no Ferdanet channel: full Wi-Fi restart" > /dev/kmsg
    else
      setsid /usr/sbin/hostapd /run/hostapd-ap.conf </dev/null >/var/log/hostapd.log 2>&1 &
      n=0; until $B grep -q AP-ENABLED /var/log/hostapd.log 2>/dev/null || [ $n -ge 12 ]; do $B sleep 1; n=$((n + 1)); done
      if $B grep -q AP-ENABLED /var/log/hostapd.log; then
        echo "W4 ap0 Ferdanet channel $ch (hostapd only, ${n}s)" > /dev/kmsg
        /usr/sbin/iw dev wlan0 set power_save off 2>/dev/null   # 26 Dec: a resting Ferdanet leaves the uplink in power save
        /usr/sbin/iw dev ap0 set power_save off 2>/dev/null
        [ -x /etc/qos.sh ] && /bin/sh /etc/qos.sh apply 2>/dev/null
        exit 0
      fi
      echo "W4 hostapd-only restart failed, full Wi-Fi restart" > /dev/kmsg
    fi
  fi
fi
/bin/sh /etc/flight.sh on quiet; $B sleep 3; /bin/sh /etc/flight.sh off quiet

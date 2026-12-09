#!/bin/sh
# udhcpc event script for bnep0 (Bluetooth tethering from the paired phone).
# Default route metric 50: Wi-Fi (metric 10) wins while it is there; 5 when chosen by hand
# (/run/bt-force), so the phone's link wins. resolv.conf is left alone (dnsmasq uses public servers).
B=/bin/busybox
case "$1" in
  deconfig)
    $B ip route del default dev bnep0 2>/dev/null
    $B ip addr flush dev bnep0 2>/dev/null
    $B ip link set bnep0 up 2>/dev/null
    ;;
  bound|renew)
    $B ip addr flush dev bnep0
    $B ip addr add "$ip/$mask" dev bnep0
    $B ip route del default dev bnep0 2>/dev/null
    echo 2 > /proc/sys/net/ipv4/conf/bnep0/rp_filter 2>/dev/null   # loose: two default routes
    m=50; [ -f /run/bt-force ] && m=5
    for r in $router; do $B ip route add default via "$r" dev bnep0 metric $m; break; done
    echo "BT bound $ip/$mask gw $router metric $m" > /dev/kmsg
    ;;
esac
exit 0

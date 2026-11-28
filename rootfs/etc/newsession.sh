#!/bin/sh
# "Ný lota" (new session): give the router a new random Wi-Fi address (MAC) so the network it joins
# sees a device it has never seen: a fresh free-Wi-Fi time limit, and no link to earlier visits.
# The Prima driver only takes an address at load (our mac_override patch), so this restarts the router.
#   newsession.sh new     random locally administered address, then reboot
#   newsession.sh reset   back to the phone's own address, then reboot
#   newsession.sh show    print the address in use and whether it is the phone's own
B=/bin/busybox
case "$1" in
  new)
    m=02:$($B od -An -tx1 -N5 /dev/urandom | $B tr -s ' ' ':' | $B sed 's/^://; s/:$//')
    echo "$m" > /etc/wifi-mac
    /bin/sh /etc/ev.sh "Ný lota: nýtt Wi-Fi-vistfang ($m), beinirinn endurræsir sig"
    sync; $B sleep 2; echo b > /proc/sysrq-trigger ;;
  reset)
    rm -f /etc/wifi-mac
    /bin/sh /etc/ev.sh "Ný lota: upprunalegt Wi-Fi-vistfang aftur, beinirinn endurræsir sig"
    sync; $B sleep 2; echo b > /proc/sysrq-trigger ;;
  show)
    a=$($B cat /sys/class/net/wlan0/address 2>/dev/null)
    if [ -f /etc/wifi-mac ]; then echo "tilviljun $a"; else echo "upprunalegt $a"; fi ;;
  *) echo "usage: newsession.sh new|reset|show" ;;
esac

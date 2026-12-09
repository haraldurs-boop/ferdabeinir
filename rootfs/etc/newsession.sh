#!/bin/sh
# "Ný lota" (new session): give the router a new random Wi-Fi address (MAC) so the network it joins
# sees a device it has never seen: a fresh free-Wi-Fi time limit, and no link to earlier visits.
# The Prima driver only takes an address at load (our mac_override patch), so this restarts the router.
#   newsession.sh new     random locally administered address, then reboot
#   newsession.sh apple   (29 Nov) an address that starts like an Apple device's (fallback for networks that turn
#                         away unknown devices; modern iPhones use random addresses, so "new" is the normal choice)
#   newsession.sh reset   back to the phone's own address, then reboot
#   newsession.sh show    print the address in use and whether it is the phone's own
B=/bin/busybox
case "$1" in
  new)
    m=02:$($B od -An -tx1 -N5 /dev/urandom | $B tr -s ' ' ':' | $B sed 's/^://; s/:$//')
    echo "$m" > /etc/wifi-mac; rm -f /etc/wifi-mac-kind
    /bin/sh /etc/ev.sh "Ný lota: nýtt Wi-Fi-vistfang ($m), beinirinn endurræsir sig"
    /bin/sh /etc/flush.sh; sync; $B sleep 2; echo b > /proc/sysrq-trigger ;;
  apple)
    set -- f0:18:98 3c:22:fb a4:83:e7 ac:bc:32 f4:0f:24 88:66:a5
    i=$(( $($B od -An -tu1 -N1 /dev/urandom) % 6 + 1 )); eval o=\${$i}
    m=$o:$($B od -An -tx1 -N3 /dev/urandom | $B tr -s ' ' ':' | $B sed 's/^://; s/:$//')
    echo "$m" > /etc/wifi-mac; echo apple > /etc/wifi-mac-kind
    /bin/sh /etc/ev.sh "Ný lota: Wi-Fi-vistfang eins og Apple-tæki ($m), beinirinn endurræsir sig"
    /bin/sh /etc/flush.sh; sync; $B sleep 2; echo b > /proc/sysrq-trigger ;;
  reset)
    rm -f /etc/wifi-mac /etc/wifi-mac-kind
    /bin/sh /etc/ev.sh "Ný lota: upprunalegt Wi-Fi-vistfang aftur, beinirinn endurræsir sig"
    /bin/sh /etc/flush.sh; sync; $B sleep 2; echo b > /proc/sysrq-trigger ;;
  show)
    a=$($B cat /sys/class/net/wlan0/address 2>/dev/null)
    if [ -f /etc/wifi-mac ]; then echo "tilviljun $a"; else echo "upprunalegt $a"; fi ;;
  *) echo "usage: newsession.sh new|reset|show" ;;
esac

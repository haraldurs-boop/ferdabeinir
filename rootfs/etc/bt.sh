#!/bin/sh
# Bluetooth: Pronto BT sits inside WCNSS, which is up once the Wi-Fi driver has loaded.
# btbridge sets the BD_ADDR (Wi-Fi MAC + 1, stable per device) and hands the controller to the
# kernel Bluetooth stack as hci0 via /dev/vhci. btvakt then runs pairing and phone tethering.
# Both are restarted if they exit (e.g. WCNSS restart).
B=/bin/busybox
. /etc/hw.sh
# 28 Nov: Bluetooth is off unless the owner switches it on (/etc/bt-on): it shares the radio with Wi-Fi and
# costs battery. "bt.sh on" / "bt.sh off" from the screen; the radio is blocked with rfkill while off.
rfk() { for r in /sys/class/rfkill/rfkill*; do [ "$($B cat $r/type 2>/dev/null)" = bluetooth ] && echo $1 > $r/soft; done; }
case "$1" in
  on)  : > /etc/bt-on; $B fsync /etc/bt-on /etc 2>/dev/null; rfk 0; /bin/sh /etc/ev.sh "Bluetooth: kveikt"; exit 0 ;;
  off) rm -f /etc/bt-on; $B fsync /etc 2>/dev/null; for p in $($B pidof btvakt); do kill $p; done; rfk 1
       echo "off|Slökkt á Bluetooth|" > /run/bt-status.txt; /bin/sh /etc/ev.sh "Bluetooth: slökkt"; exit 0 ;;
esac
if [ $KMAIN = 1 ]; then
  # mainline: the WCNSS Bluetooth is a normal hci0 (btqcomsmd over rpmsg), no btbridge, no /dev/smd*, no vhci.
  # Load order matters: busybox modprobe may pull btqcomsmd in before bluetooth.ko, so name them explicitly.
  mload btqcomsmd bnep   # pulls bluetooth, btqca and the crypto modules in the right order (hw.sh)
  n=0; until [ -e /sys/class/bluetooth/hci0 ] || [ $n -ge 120 ]; do $B sleep 1; n=$((n+1)); done
  echo "BT hci0 after ${n}s ($([ -e /sys/class/bluetooth/hci0 ] && echo present || echo MISSING))" > /dev/kmsg
  while true; do
    if [ -f /etc/bt-on ]; then
      rfk 0; $B sleep 1
      /usr/sbin/btvakt >>/var/log/btvakt.log 2>&1
      [ -f /etc/bt-on ] && { echo "BTVAKT exited, restarting in 10 s" > /dev/kmsg; $B sleep 10; }
    else
      rfk 1; echo "off|Slökkt á Bluetooth|" > /run/bt-status.txt; $B sleep 5
    fi
  done
fi
[ -e /dev/smd2 ] || $B mknod /dev/smd2 c 243 2
[ -e /dev/smd3 ] || $B mknod /dev/smd3 c 243 3
[ -e /dev/vhci ] || $B mknod /dev/vhci c 10 137
n=0; until [ -e /sys/class/net/wlan0 ] || [ $n -ge 120 ]; do $B sleep 2; n=$((n+1)); done
mac=$($B cat /sys/class/net/wlan0/address 2>/dev/null)
[ -n "$mac" ] || mac=02:46:42:00:00:00     # no Wi-Fi address: a fixed locally administered one
last=$(printf "%d" 0x${mac##*:}); last=$(( (last + 1) % 256 ))
addr=$(printf "%s:%02x" "${mac%:*}" $last)
(
  n=0; until [ -e /sys/class/bluetooth/hci0 ] || [ $n -ge 60 ]; do $B sleep 1; n=$((n+1)); done
  while true; do
    /usr/sbin/btvakt >>/var/log/btvakt.log 2>&1
    echo "BTVAKT exited, restarting in 10 s" > /dev/kmsg
    $B sleep 10
  done
) &
while true; do
  echo "BT bridge start $addr" > /dev/kmsg
  /usr/sbin/btbridge "$addr"
  echo "BT bridge exited, restarting in 10 s" > /dev/kmsg
  $B sleep 10
done

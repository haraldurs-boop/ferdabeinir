#!/bin/sh
# USB gadget on mainline (configfs): ECM network "ecm0" 172.16.42.1/24, same MACs as the 3.18 g_android
# setup (host 02:00:00:00:42:01, phone 02:00:00:00:42:02). On 3.18 the ramdisk/kernel does this
# (android_usb), so this script does nothing there. Started in the background from init; retries until
# the UDC (chipidea) has probed. No serial shell, no telnet here: SSH (dropbear) is started by init.
B=/bin/busybox
export PATH=/bin:/sbin:/usr/sbin
. /etc/hw.sh
[ $KMAIN = 1 ] || exit 0
HOSTMAC=02:00:00:00:42:01
DEVMAC=02:00:00:00:42:02
G=/sys/kernel/config/usb_gadget/g1
say() { echo "USB: $*" > /dev/kmsg; }
$B mount -t configfs configfs /sys/kernel/config 2>/dev/null
i=0; while [ ! -d /sys/kernel/config/usb_gadget ] && [ $i -lt 30 ]; do $B sleep 1; i=$((i+1)); done
[ -d /sys/kernel/config/usb_gadget ] || { say "no configfs usb_gadget"; exit 1; }
if [ ! -d $G ]; then
  $B mkdir -p $G
  echo 0x18d1 > $G/idVendor
  echo 0xd001 > $G/idProduct
  echo 0x0100 > $G/bcdDevice
  echo 0x0200 > $G/bcdUSB
  $B mkdir -p $G/strings/0x409
  echo "Ferdabeinir" > $G/strings/0x409/manufacturer
  echo "Beinir"      > $G/strings/0x409/product
  echo "yamcha"      > $G/strings/0x409/serialnumber
  $B mkdir -p $G/functions/ecm.usb0 || { say "ecm function failed"; exit 1; }
  echo $HOSTMAC > $G/functions/ecm.usb0/host_addr
  echo $DEVMAC  > $G/functions/ecm.usb0/dev_addr
  $B mkdir -p $G/configs/c.1/strings/0x409
  echo "ECM" > $G/configs/c.1/strings/0x409/configuration
  echo 250 > $G/configs/c.1/MaxPower
  $B ln -s $G/functions/ecm.usb0 $G/configs/c.1/ecm.usb0
fi
i=0
while [ -z "$($B cat $G/UDC 2>/dev/null)" ] && [ $i -lt 600 ]; do   # configfs files always look 4096 bytes long, so no -s
  U=$(ls /sys/class/udc 2>/dev/null | $B head -n 1)
  [ -n "$U" ] && echo "$U" > $G/UDC 2>/dev/null && { say "gadget bound to UDC $U"; break; }
  $B sleep 1; i=$((i+1))
done
[ -n "$($B cat $G/UDC 2>/dev/null)" ] || { say "no UDC after ${i}s"; exit 1; }
# the ECM netdev appears as usb0; the rest of the system (and 3.18) calls it ecm0
i=0; while [ ! -d /sys/class/net/usb0 ] && [ ! -d /sys/class/net/ecm0 ] && [ $i -lt 60 ]; do $B sleep 1; i=$((i+1)); done
if [ -d /sys/class/net/usb0 ]; then $B ip link set usb0 down 2>/dev/null; $B ip link set usb0 name ecm0 2>/dev/null; fi
[ -d /sys/class/net/ecm0 ] || { say "no ecm netdev"; exit 1; }
$B ip addr add 172.16.42.1/24 dev ecm0 2>/dev/null
$B ip link set ecm0 up
say "ecm0 up 172.16.42.1/24"

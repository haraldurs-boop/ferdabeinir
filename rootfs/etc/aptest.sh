#!/bin/sh
# Mainline Wi-Fi AP test (27 Nov), started instead of the normal uplink when /etc/aptest.flag exists.
# Flag content: "open" = open AP "Ferdatest" (no encryption), "wpa" = WPA2 with Ferdanet's own password,
# add "sta" to also join the uplink first (AP on its channel). 2.4 GHz channel 6 when AP only.
# DHCP from udhcpd as normal. Remove the flag to go back to normal.
B=/bin/busybox
. /etc/hw.sh
MODE=$($B cat /etc/aptest.flag 2>/dev/null)
log() { echo "APTEST $*" > /dev/kmsg; /bin/sh /etc/ev.sh "Prófun: $*"; }
mload wcn36xx
n=0; until [ -d /sys/class/net/wlan0 ] || [ $n -ge 90 ]; do $B sleep 1; n=$((n+1)); done
/usr/sbin/iw reg set IS 2>/dev/null; $B sleep 1
ch=6; hw=g
case "$MODE" in *sta*)
  rm -f /run/wpa/wlan0; $B ip link set wlan0 up
  /usr/sbin/wpa_supplicant -B -D nl80211 -i wlan0 -c /etc/wpa_supplicant/wpa_supplicant.conf -P /run/wpa.pid -f /run/wpa.log
  n=0; until /usr/sbin/iw dev wlan0 link | $B grep -q freq || [ $n -ge 45 ]; do $B sleep 1; n=$((n+1)); done
  f=$(/usr/sbin/iw dev wlan0 link | $B awk '/freq/{print int($2)}')
  if [ "${f:-0}" -ge 4900 ]; then ch=$(( (f - 5000) / 5 )); hw=a; elif [ -n "$f" ]; then ch=$(( (f - 2407) / 5 )); fi
  $B udhcpc -i wlan0 -s /usr/share/udhcpc/default.script -b -p /run/udhcpc.wlan0.pid >>/var/log/dhcp.log 2>&1
  log "uplink $f MHz" ;;
esac
/usr/sbin/iw phy phy0 interface add ap0 type __ap 2>/dev/null
m=$($B cat /sys/class/net/wlan0/address); l=$(printf "%d" 0x${m##*:}); l=$(( (l + 2) % 256 ))
$B ip link set ap0 address $(printf "%s:%02x" "${m%:*}" $l) 2>/dev/null
$B ip link set ap0 up; $B ip addr add 192.168.43.1/24 dev ap0
{ echo "interface=ap0"; echo "driver=nl80211"; echo "hw_mode=$hw"; echo "channel=$ch"; echo "country_code=IS"; echo "wmm_enabled=1"; echo "ieee80211n=1"
  case "$MODE" in
    *open*) echo "ssid=Ferdatest" ;;
    *) echo "ssid=Ferdanet"; $B grep -E "^(wpa|wpa_passphrase|wpa_key_mgmt|rsn_pairwise)=" /etc/hostapd/hostapd-ap.conf ;;
  esac; } > /run/hostapd-test.conf
chmod 600 /run/hostapd-test.conf
setsid /usr/sbin/hostapd /run/hostapd-test.conf </dev/null >/var/log/hostapd.log 2>&1 &
mkdir -p /var/lib/misc; : >> /var/lib/misc/udhcpd.leases
setsid $B udhcpd -f /etc/udhcpd-ap.conf </dev/null >>/var/log/udhcpd.log 2>&1 &
$B sleep 6
log "AP $MODE rás $ch: $($B grep -c AP-ENABLED /var/log/hostapd.log) AP-ENABLED"

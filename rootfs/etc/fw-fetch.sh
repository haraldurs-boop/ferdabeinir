#!/bin/sh
# First-boot firmware: copy the Wi-Fi/Bluetooth (WCNSS) firmware from the phone's own partitions
# into /lib/firmware, so this project never has to distribute it (it belongs to Qualcomm and is
# signed for this phone model). Unlocking the bootloader wipes only userdata; these stay intact:
#   modem   (FAT)  image/wcnss.mdt, image/wcnss.b*      the WCNSS firmware
#   system  (ext4) .../prima/WCNSS_cfg.dat, WCNSS_qcom_cfg.ini, WCNSS_qcom_wlan_nv.bin
#   persist (ext4) WCNSS_wlan_dictionary.dat (and calibration, read only)
# Then our settings go into WCNSS_qcom_cfg.ini (see SETTINGS below).
#   fw-fetch.sh            only if /lib/firmware/wcnss.mdt is missing (called from init)
#   fw-fetch.sh force      always
#   fw-fetch.sh test DIR   write into DIR instead of /lib/firmware (nothing else changes)
# Partitions are found by name, all mounts are read-only.
B=/bin/busybox
DEST=/lib/firmware
[ "$1" = test ] && DEST=$2
[ "$1" = force ] || [ "$1" = test ] || [ ! -f $DEST/wcnss.mdt ] || exit 0
MODE=$1
ev() { [ "$MODE" = test ] || /bin/sh /etc/ev.sh "$*"; }
# our WCNSS settings: no roaming to another band or AP while the access point runs on the same radio
SETTINGS="gRoamIntraBand=1 gEnableFastRoamInConcurrency=0 BandCapability=0"

part() {   # device node for a partition name, created if needed
  for d in /sys/class/block/mmcblk0p*; do
    if [ "$($B sed -n 's/^PARTNAME=//p' $d/uevent)" = "$1" ]; then
      n=/dev/${d##*/}; [ -e $n ] || $B mknod $n b $($B cut -d: -f1 $d/dev) $($B cut -d: -f2 $d/dev)
      echo $n; return 0
    fi
  done
  return 1
}
M=/run/fwf; mkdir -p $M/modem $M/system $M/persist
cleanup() { umount $M/modem $M/system $M/persist 2>/dev/null; }
trap cleanup EXIT
mount -t vfat -o ro "$(part modem)" $M/modem 2>/dev/null || { echo "modem partition not readable"; ev "Fastbúnaður: náði ekki að lesa modem-hólfið"; exit 1; }
mount -t ext4 -o ro,noload "$(part system)" $M/system 2>/dev/null
mount -t ext4 -o ro,noload "$(part persist)" $M/persist 2>/dev/null
mkdir -p $DEST/wlan/prima
n=0
for f in $M/modem/image/wcnss.mdt $M/modem/image/wcnss.b[0-9][0-9]; do
  [ -f "$f" ] && cp "$f" $DEST/ && n=$((n + 1))
done
first() { for f in "$@"; do [ -f "$f" ] && { echo "$f"; return 0; }; done; return 1; }
S=$M/system
cfgdat=$(first $S/etc/firmware/wlan/prima/WCNSS_cfg.dat $S/vendor/firmware/wlan/prima/WCNSS_cfg.dat)
nv=$(first $S/vendor/firmware/wlan/prima/WCNSS_qcom_wlan_nv.bin $S/etc/firmware/wlan/prima/WCNSS_qcom_wlan_nv.bin $M/persist/WCNSS_qcom_wlan_nv.bin)
ini=$(first $S/vendor/firmware/wlan/prima/WCNSS_qcom_cfg.ini $S/vendor/etc/wifi/WCNSS_qcom_cfg.ini $S/etc/wifi/WCNSS_qcom_cfg.ini)
dict=$(first $M/persist/WCNSS_wlan_dictionary.dat $S/vendor/firmware/wlan/prima/WCNSS_wlan_dictionary.dat)
for f in "$cfgdat" "$nv" "$dict"; do [ -n "$f" ] && cp "$f" $DEST/wlan/prima/ && n=$((n + 1)); done
# our own tested ini (from Essential's open device tree, with our settings) wins; the phone's own
# copy lived in /data and is gone after unlocking, /vendor/etc/wifi has a different default set
[ -f /etc/wcnss/WCNSS_qcom_cfg.ini ] && ini=/etc/wcnss/WCNSS_qcom_cfg.ini
if [ -n "$ini" ]; then
  cp "$ini" $DEST/wlan/prima/WCNSS_qcom_cfg.ini
  for kv in $SETTINGS; do
    k=${kv%%=*}
    if $B grep -q "^$k=" $DEST/wlan/prima/WCNSS_qcom_cfg.ini; then $B sed -i "s/^$k=.*/$kv/" $DEST/wlan/prima/WCNSS_qcom_cfg.ini
    else $B sed -i "/^END/i $kv" $DEST/wlan/prima/WCNSS_qcom_cfg.ini; fi
  done
  n=$((n + 1))
fi
echo "copied $n files to $DEST"
if [ $n -ge 13 ]; then ev "Fastbúnaður: Wi-Fi og Bluetooth sóttur úr hólfum símans ($n skrár)"; exit 0; fi
ev "Fastbúnaður: aðeins $n skrár fundust í hólfum símans, Wi-Fi gæti ekki virkað"; exit 1

#!/bin/sh
# Vitals history for the trend graphs (28 Nov): once a minute, "epoch load batt_temp cpu_temp" from
# /run/status.env into /run/vitals.log, 6 h kept (360 lines). Copied to /etc every 10 min so a reboot
# keeps the history (flash wear: 144 small writes a day).
B=/bin/busybox
. /etc/hw.sh
L=/run/vitals.log; P=/etc/vitals.log
[ -f $L ] || { [ -f $P ] && cp $P $L; }
n=0
while true; do
  # 28 Nov: also battery % and whether on the charger (online), for a measured runtime estimate (Matur)
  on=$($B cat $PSU/online 2>/dev/null); cp_=$($B cat $PSB/capacity 2>/dev/null)
  $B awk -F= -v t=$($B date +%s) -v cp="${cp_:-0}" -v on="${on:-1}" '$1 == "LOAD" {l = $2} $1 == "TEMP_BATT" {b = $2} $1 == "TEMP_CPU" {c = $2}
    END { if (l != "" && b != "") print t, l + 0, b + 0, c + 0, cp + 0, on + 0 }' /run/status.env 2>/dev/null >> $L
  # 30 Nov: the long history (owner: keep it) grows on /data, one line a minute; flushed with the 10-min copy
  [ -d /data/hist ] && $B tail -n 1 $L >> /run/vitals.pending
  $B tail -n 360 $L > $L.tmp && $B mv $L.tmp $L
  n=$((n + 1)); [ $((n % 10)) -eq 0 ] && cp $L $P.tmp && $B mv $P.tmp $P && $B fsync $P /etc 2>/dev/null && { [ -s /run/vitals.pending ] && cat /run/vitals.pending >> /data/hist/vitals.log 2>/dev/null && $B fsync /data/hist/vitals.log; rm -f /run/vitals.pending; }
  $B sleep 60
done

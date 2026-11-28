#!/bin/sh
# Vitals history for the trend graphs (28 Nov): once a minute, "epoch load batt_temp cpu_temp" from
# /run/status.env into /run/vitals.log, 6 h kept (360 lines). Copied to /etc every 10 min so a reboot
# keeps the history (flash wear: 144 small writes a day).
B=/bin/busybox
L=/run/vitals.log; P=/etc/vitals.log
[ -f $L ] || { [ -f $P ] && cp $P $L; }
n=0
while true; do
  $B awk -F= -v t=$($B date +%s) '$1 == "LOAD" {l = $2} $1 == "TEMP_BATT" {b = $2} $1 == "TEMP_CPU" {c = $2}
    END { if (l != "" && b != "") print t, l + 0, b + 0, c + 0 }' /run/status.env 2>/dev/null >> $L
  $B tail -n 360 $L > $L.tmp && $B mv $L.tmp $L
  n=$((n + 1)); [ $((n % 10)) -eq 0 ] && cp $L $P.tmp && $B mv $P.tmp $P
  $B sleep 60
done

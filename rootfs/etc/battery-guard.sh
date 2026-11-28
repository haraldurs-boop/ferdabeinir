#!/bin/sh
# Power off cleanly before the battery is empty, when not charging (27 Nov: the old guard, 4 % and 3 readings
# 20 s apart, was too slow; the phone died hard, the file system needed recovery and the event log was lost).
# Trigger: capacity <= 6 % OR voltage under 3.30 V OR (under 3.45 V AND capacity <= 15 %) (an old battery's percentage can drop from 7 % to 0 at once
# under load; the voltage shows it first). Needs 3 consecutive readings 10 s apart so one bad reading
# cannot switch it off.
. /etc/hw.sh
B=$PSB
hits=0
while true; do
  cap=$(cat $B/capacity 2>/dev/null); st=$(cat $B/status 2>/dev/null); uv=$(cat $B/voltage_now 2>/dev/null)
  low=0
  [ -n "$cap" ] && [ "$cap" -le 6 ] && low=1
  # 28 Nov field trip: at 14 °C (car) the voltage sagged to 3.44 V at 22 % under Wi-Fi load and the old
  # "< 3.45 V" rule switched a usable phone off. Now: < 3.30 V always, 3.30-3.45 V only at <= 15 %.
  if [ -n "$uv" ] && [ "$uv" -gt 1000000 ]; then                            # µV; >1 V guards a bad read
    [ "$uv" -lt 3300000 ] && low=1
    [ "$uv" -lt 3450000 ] && [ -n "$cap" ] && [ "$cap" -le 15 ] && low=1
  fi
  if [ "$low" = 1 ] && [ "$st" != "Charging" ]; then
    hits=$((hits+1))
    echo "BATTERY ${cap}% ${uv}uV - power-off check $hits/3" > /dev/kmsg
    if [ "$hits" -ge 3 ]; then
      /bin/sh /etc/ev.sh "Rafhlaða: ${cap}% ($((uv / 10000))0 mV), slekk á símanum til að verja rafhlöðu og gögn"
      sync; sleep 1; sync; echo o > /proc/sysrq-trigger
    fi
  else
    hits=0
  fi
  sleep 10
done

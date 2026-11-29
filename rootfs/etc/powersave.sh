#!/bin/sh
# Battery saver (29 Nov). Measured: the CPUs are ~1.5 % busy, but this kernel has no cpuidle states, so all
# 8 cores stay powered; 2 cores carry the full 55 Mbit/s (tested 2/4/8 cores: 56/53/54). So on battery:
#   - CPU cores 2-7 off (back on as soon as the charger is in)
#   - /run/power-save set: the screen goes off after 5 min instead of 25 (fbtext), status every 10 s, not 5
# Loop every 30 s, from init. Charger state from the battery's power_supply "status".
B=/bin/busybox
st() { for d in /sys/class/power_supply/qcom-battery /sys/class/power_supply/battery; do [ -r $d/status ] && { $B cat $d/status; return; }; done; }
cores() { for c in 2 3 4 5 6 7; do f=/sys/devices/system/cpu/cpu$c/online; [ -w $f ] && [ "$($B cat $f)" != "$1" ] && echo "$1" > $f 2>/dev/null; done; }
prev=""
while :; do
  cur=$(st); same=0; [ "$cur" = "$prev" ] && same=1; prev=$cur   # two readings in a row (no flapping)
  if [ $same = 0 ]; then $B sleep 30; continue; fi
  if [ "$cur" = Discharging ] && [ ! -f /etc/powersave-off ]; then
    [ -f /run/power-save ] || { : > /run/power-save; cores 0; /bin/sh /etc/ev.sh "Rafhlöðusparnaður: á rafhlöðu, 2 kjarnar og skjár slokknar eftir 5 mín."; }
  elif [ -f /run/power-save ]; then
    rm -f /run/power-save; cores 1; /bin/sh /etc/ev.sh "Rafhlöðusparnaður: hleðslutæki tengt, allt á fullu"
  fi
  $B sleep 30
done

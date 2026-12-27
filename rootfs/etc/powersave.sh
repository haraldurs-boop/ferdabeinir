#!/bin/sh
# Battery saver (29 Nov). Measured: the CPUs are ~1.5 % busy, but this kernel has no cpuidle states, so all
# 8 cores stay powered; 2 cores carry the full 55 Mbit/s (tested 2/4/8 cores: 56/53/54). So on battery:
#   - CPU cores 2-7 off (back on as soon as the charger is in)
#   - 2 Dec: while a game runs (/run/cpu-boost-active, cpu-boost.sh) cores 5-7 are not taken offline (games are pinned
#     to them); cpu-boost.sh off puts the saver's set back (/run/power-save-mate = the core the saver keeps)
#   - /run/power-save set: the screen goes off after 5 min instead of 25 (fbtext), status every 10 s, not 5
# Loop every 30 s, from init. Charger state from the battery's power_supply "status".
B=/bin/busybox
# 29 Nov: "on battery" = no charger input. The battery status says "Discharging" also on the charger when
# charge-ctl holds it at 65 %, so the USB supply's "online" flag decides (2 cores were kept at home all day).
st() { for u in /sys/class/power_supply/*; do [ "$($B cat $u/type 2>/dev/null)" = USB ] && [ -r $u/online ] && { [ "$($B cat $u/online)" = 1 ] && echo Charger || echo Discharging; return; }; done
       for d in /run/batt /sys/class/power_supply/battery; do [ -s $d/status ] && { $B cat $d/status; return; }; done; }
# Which cores stay online on battery: cpu0 plus one more core of cpu0's own cluster, so the other cluster can
# power off completely (29 Nov review: keeping 0 and 1 kept one core in each cluster). Found from MPIDR at start.
MATE=""   # a core in cpu0's cluster, read from topology while all cores are online (charger)
find_mate() { c0=$($B cat /sys/devices/system/cpu/cpu0/topology/cluster_id 2>/dev/null) || return
  for c in 1 2 3 4 5 6 7; do [ "$($B cat /sys/devices/system/cpu/cpu$c/topology/cluster_id 2>/dev/null)" = "$c0" ] && { MATE=$c; return; }; done; }
cores() { for c in 1 2 3 4 5 6 7; do
  [ "$1" = 0 ] && [ "$c" = "${MATE:-1}" ] && continue   # the saver keeps it; turning on covers all of them
  [ "$1" = 0 ] && [ -f /run/cpu-boost-active ] && case $c in 5|6|7) continue;; esac   # a game owns 5-7 until cpu-boost.sh off
  f=/sys/devices/system/cpu/cpu$c/online; [ -w $f ] && [ "$($B cat $f)" != "$1" ] && echo "$1" > $f 2>/dev/null; done; }
# 26 Dec: L2 power collapse of a whole CPU cluster, measured ~15 mA less with the 2 battery cores (sequential eMMC reads 13 % slower).
# Only kernels with cluster domains have this switch. They boot with it off, it goes on here because the watchdog runs by now.
# /etc/l2sleep-off keeps it off; echo 0 to the same file switches it off at once.
L2=/sys/module/cpuidle_psci_domain/parameters/max_state
[ -w $L2 ] && [ ! -f /etc/l2sleep-off ] && echo 0x41000053 > $L2
prev=""
while :; do
  cur=$(st); same=0; [ "$cur" = "$prev" ] && same=1; prev=$cur   # two readings in a row (no flapping)
  if [ $same = 0 ]; then $B sleep 30; continue; fi
  # 26 Dec: Ferdanet rests when nobody is connected (apidle.sh); keep that loop running
  p=""; { read -r p < /run/apidle.pid; } 2>/dev/null
  { [ -n "$p" ] && kill -0 "$p" 2>/dev/null; } || { [ -f /etc/apidle.sh ] && setsid /bin/sh /etc/apidle.sh </dev/null >>/var/log/apidle.log 2>&1 & }
  # 26 Dec: look for the mate while every core is still online, also when the phone booted on battery
  # (before, that kept cpu1 of the other cluster, so neither cluster could stay off)
  [ -z "$MATE" ] && [ ! -f /run/power-save ] && find_mate
  if [ "$cur" = Discharging ] && [ ! -f /etc/powersave-off ]; then
    [ -f /run/power-save ] || { echo "${MATE:-1}" > /run/power-save-mate; : > /run/power-save; cores 0; /bin/sh /etc/ev.sh "Rafhlöðusparnaður: á rafhlöðu, 2 kjarnar og skjár slokknar eftir 5 mín."; }
  elif [ -f /run/power-save ]; then
    rm -f /run/power-save; cores 1; /bin/sh /etc/ev.sh "Rafhlöðusparnaður: hleðslutæki tengt, allt á fullu"
  fi
  $B sleep 30
done

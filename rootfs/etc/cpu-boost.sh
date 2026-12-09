#!/bin/sh
# 1 Dec: full CPU speed while a game (beinir-doom, beinir-cpc) runs; the CPU part of browser.sh cpu_full/cpu_cap, without
# the GPU. Same /run/cpu-caps file ("<cpufreq dir> <saved scaling_max_freq>"), so the browser and games never conflict:
#   cpu-boost.sh on    does nothing if caps are already saved (browser or an earlier boost)
# 2 Dec: also brings CPUs 5, 6 and 7 online (fbtext pins games to them; the battery saver, powersave.sh, leaves only
# CPU0 and CPU5 online on battery). On "off", if the saver is still active (/run/power-save) the cores it keeps offline
# (5-7 except /run/power-save-mate, the one it keeps) go offline again; if the saver ended meanwhile (charger in:
# it brought everything online itself) they stay online. While the boost flag exists powersave.sh does not offline 5-7.
#   cpu-boost.sh off   restores only what this script saved, and never while the browser is open (browser.sh restores
#                      the caps itself when it closes)
B=/bin/busybox
CAPS=/run/cpu-caps
FLAG=/run/cpu-boost-active
CPU=/sys/devices/system/cpu
# battery saver still active: put its offline set back on 5-7 (it keeps cpu0 and one mate core of cpu0's cluster)
restore_saver() {
  [ -f /run/power-save ] || return 0
  mate=$($B cat /run/power-save-mate 2>/dev/null); mate=${mate:-1}
  for c in 5 6 7; do [ "$c" = "$mate" ] && continue; [ -w $CPU/cpu$c/online ] && echo 0 > $CPU/cpu$c/online 2>/dev/null; done
}
case "$1" in
on)
  [ -f $CAPS ] && exit 0
  : > $FLAG   # first: powersave.sh then leaves cores 5-7 alone
  # cores first, so their cpufreq limits are saved and lifted with the rest
  for c in 5 6 7; do f=$CPU/cpu$c/online; [ -w $f ] && [ "$($B cat $f)" = 0 ] && echo 1 > $f 2>/dev/null; done
  for d in $CPU/cpu[0-9]*/cpufreq; do [ -f $d/scaling_max_freq ] && echo "$d $($B cat $d/scaling_max_freq)"; done > $CAPS
  for d in $CPU/cpu[0-9]*/cpufreq; do [ -f $d/cpuinfo_max_freq ] && $B cat $d/cpuinfo_max_freq > $d/scaling_max_freq 2>/dev/null; done
  ;;
off)
  [ -f $FLAG ] || exit 0
  rm -f $FLAG
  [ -e /run/browser-active ] && { restore_saver; exit 0; }
  [ -f $CAPS ] || { restore_saver; exit 0; }
  # limits first (they need the core online), then the saver's offline set
  while read -r d f; do case "$d" in */min_freq) ;; *) echo $f > $d/scaling_max_freq 2>/dev/null;; esac; done < $CAPS
  rm -f $CAPS
  restore_saver
  ;;
esac
exit 0

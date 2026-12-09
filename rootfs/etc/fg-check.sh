#!/bin/sh
# Fuel gauge check (24 Nov): after a quick warm reboot the PMI fuel gauge sometimes fails to probe
# ("IMA exception ... Unable to setup mem_if"); the battery then reads 50 %, 20.0 C and 0 V, and the
# battery, charge and heat guards are blind. A reboot clears it. Reboot at most twice in a row.
B=/bin/busybox
. /etc/hw.sh
P=${PSB_REAL:-$PSB}   # the driver itself: this check is about whether the gauge probed at boot
C=/etc/fg-retry
$B sleep 30
# Did the last boot end in a kernel panic or lockup? (panic=10 oops=panic softlockup_panic=1 make the
# phone reboot itself; ramoops keeps the kernel's last words in RAM across that reboot.)
mount | $B grep -q pstore || mount -t pstore pstore /sys/fs/pstore 2>/dev/null
for f in /sys/fs/pstore/dmesg-ramoops-*; do
  [ -f "$f" ] || continue
  out=/var/log/crash-$($B date -u +%Y%m%d-%H%M)-${f##*-}.txt
  cp "$f" "$out" && rm -f "$f"
  why=$($B grep -m1 -oE "Kernel panic - not syncing: .{0,60}|soft lockup.{0,40}|Watchdog.{0,40}" "$out")
  /bin/sh /etc/ev.sh "Síminn endurræsti sig sjálfur eftir kerfisvillu (${why:-sjá $out})"
done
ls -t /var/log/crash-*.txt 2>/dev/null | $B tail -n +11 | while read -r old; do rm -f "$old"; done   # keep 10
v=$($B cat $P/voltage_now 2>/dev/null)
if [ "${v:-0}" -gt 0 ]; then
  rm -f $C
  exit 0
fi
n=$($B cat $C 2>/dev/null); n=${n:-0}
if [ "$n" -lt 2 ]; then
  # 3 Dec: the counter lives on the flash (/etc), so it survives the reboot it causes; it is cleared only when the
  # gauge reads a voltage. If it cannot be stored (read-only/full flash), do NOT reboot: that would loop forever.
  echo $((n + 1)) > $C; sync
  [ "$($B cat $C 2>/dev/null)" = "$((n + 1))" ] || { /bin/sh /etc/ev.sh "VIÐVÖRUN: rafhlöðumælir virkar ekki og ég get ekki vistað endurræsitalningu, endurræsi ekki"; exit 0; }
  /bin/sh /etc/ev.sh "Rafhlöðumælir ræstist ekki, endurræsi símann (tilraun $((n + 1)) af 2)"
  echo "FGCHECK fuel gauge missing, reboot $((n + 1))/2" > /dev/kmsg
  /bin/sh /etc/flush.sh; sync; $B sleep 2; echo b > /proc/sysrq-trigger
else
  /bin/sh /etc/ev.sh "VIÐVÖRUN: rafhlöðumælir virkar ekki. Rafhlöðu- og hitavarsla er blind. Slökktu á símanum og kveiktu aftur"
  echo "FGCHECK fuel gauge missing, giving up" > /dev/kmsg
fi

#!/bin/sh
# Keep the kernel log of this boot on the flash (init moves the last one to dmesg-prev.txt at boot) without
# rewriting ~75 KB every minute (30 Nov: that was a quarter of all writes). Checked every minute; written when
# something new was logged and 10 min have passed, or at once when the new lines look like trouble.
# 26 Dec: that copy only holds what is still in the 128 KB ring buffer (a CPU hotplug stress test pushed the
# boot messages out), so one extra copy is made 3 min after boot and left alone until the next boot:
# dmesg-boot.txt, and the boot before that as dmesg-boot-prev.txt.
B=/bin/busybox; L=/var/log/dmesg-last.txt; last=""; t0=0; nb0=0
S=/var/log/dmesg-boot.txt; M=/run/dmesg-boot.done
while true; do
  now=$($B cut -d. -f1 /proc/uptime)
  if [ ! -e $M ] && [ "$now" -ge 180 ]; then
    $B dmesg > $S.tmp 2>/dev/null && { [ ! -f $S ] || $B mv $S ${S%.txt}-prev.txt; } && $B mv $S.tmp $S && : > $M
  fi
  cur=$($B dmesg 2>/dev/null | $B tail -n 1)
  if [ "$cur" != "$last" ]; then
    nb=$($B dmesg 2>/dev/null | $B grep -ciE "oops|panic|bug:|warning:|watchdog|crash|fatal|timed out|stall")
    [ "$nb" -lt "$nb0" ] && nb0=$nb   # older hits have left the ring buffer: a new one must still count
    if [ $((now - t0)) -ge 600 ] || [ "$nb" -gt "$nb0" ] || [ $t0 = 0 ]; then
      $B dmesg > $L.tmp 2>/dev/null && $B mv $L.tmp $L; last=$cur; t0=$now; nb0=$nb
    fi
  fi
  $B sleep 60
done

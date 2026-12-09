#!/bin/sh
# Keep the kernel log of this boot on the flash (init moves the last one to dmesg-prev.txt at boot) without
# rewriting ~75 KB every minute (30 Nov: that was a quarter of all writes). Checked every minute; written when
# something new was logged and 10 min have passed, or at once when the new lines look like trouble.
B=/bin/busybox; L=/var/log/dmesg-last.txt; last=""; t0=0; nb0=0
while true; do
  cur=$($B dmesg 2>/dev/null | $B tail -n 1)
  if [ "$cur" != "$last" ]; then
    now=$($B cut -d. -f1 /proc/uptime)
    nb=$($B dmesg 2>/dev/null | $B grep -ciE "oops|panic|bug:|watchdog|crash|fatal|timed out|stall")
    if [ $((now - t0)) -ge 600 ] || [ "$nb" -gt "$nb0" ] || [ $t0 = 0 ]; then
      $B dmesg > $L.tmp 2>/dev/null && $B mv $L.tmp $L; last=$cur; t0=$now; nb0=$nb
    fi
  fi
  $B sleep 60
done

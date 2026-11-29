#!/bin/sh
# Storage guard (29 Nov): once a day, keep logs from growing on a trip and warn before the disk fills.
#   - text logs in /var/log over 256 KB keep their last 2000 lines; crash reports: the newest 5
#   - events.txt and vitals.log keep a bounded tail
#   - at 90 % full: a note on the strip with what to do (once a day)
B=/bin/busybox
while :; do
  for f in /var/log/*.log /var/log/events.txt; do
    [ -f "$f" ] || continue
    [ "$($B stat -c %s "$f")" -gt 262144 ] && { $B tail -n 2000 "$f" > "$f.t" && cat "$f.t" > "$f"; rm -f "$f.t"; }   # in place: writers keep their fd
  done
  [ -f /etc/vitals.log ] && [ "$($B stat -c %s /etc/vitals.log)" -gt 1048576 ] && { $B tail -n 20000 /etc/vitals.log > /etc/vitals.t && $B mv /etc/vitals.t /etc/vitals.log; }
  $B ls -1t /var/log/crash-*.txt 2>/dev/null | $B tail -n +6 | while read -r f; do rm -f "$f"; done
  u=$($B df / | $B awk 'NR==2 {print int($5)}')
  [ "${u:-0}" -ge 90 ] && /bin/sh /etc/autonote.sh "Geymslan er ${u} % full: ég klippti annála. Láttu vita ef hún fyllist frekar"
  $B sleep 86400
done

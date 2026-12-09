#!/bin/sh
# Storage guard (29 Nov): once a day, keep logs from growing on a trip and warn before the disk fills.
#   - text logs in /var/log over 256 KB keep their last 2000 lines; crash reports: the newest 5
#   - events.txt and vitals.log keep a bounded tail
#   - at 90 % full: a note on the strip with what to do (once a day)
B=/bin/busybox
while :; do
  # 30 Nov: with the logs on /data (6 GB) keep a long history: 20 MB / 200000 lines per file instead of 256 KB / 2000
  if $B grep -q " /var/log " /proc/mounts; then LIM=20971520; LN=200000; else LIM=262144; LN=2000; fi
  for f in /var/log/*.log /var/log/events.txt /var/log/events-archive.txt /var/log/temp.csv; do
    [ -f "$f" ] || continue
    [ "$($B stat -c %s "$f")" -gt $LIM ] && { $B tail -n $LN "$f" > "$f.t" && cat "$f.t" > "$f"; rm -f "$f.t"; }   # in place: writers keep their fd
  done
  [ -f /etc/vitals.log ] && [ "$($B stat -c %s /etc/vitals.log)" -gt 1048576 ] && { $B tail -n 20000 /etc/vitals.log > /etc/vitals.t && $B mv /etc/vitals.t /etc/vitals.log; }
  $B ls -1t /var/log/crash-*.txt 2>/dev/null | $B tail -n +6 | while read -r f; do rm -f "$f"; done
  d=$($B df /data 2>/dev/null | $B awk 'NR==2 {print int($5)}')
  [ "${d:-0}" -ge 90 ] && /bin/sh /etc/autonote.sh "Gagnasvæðið er ${d} % fullt"
  u=$($B df / | $B awk 'NR==2 {print int($5)}')
  [ "${u:-0}" -ge 90 ] && /bin/sh /etc/autonote.sh "Geymslan er ${u} % full: ég klippti annála. Láttu vita ef hún fyllist frekar"
  $B sleep 86400
done

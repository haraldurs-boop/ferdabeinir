#!/bin/sh
# Event log in plain Icelandic: /var/log/events.txt, one line per event, newest last, last 200 kept.
# 8 Dec (trip: the flight's events were gone after a day): lines that drop out are appended to
# /var/log/events-archive.txt (on /data, trimmed by storage.sh at 20 MB), so a whole trip can be read back.
# The same message again right after itself is folded into the last line, with the newest time and a
# count: "24.11 10:24 Wi-Fi-vakt: ... (×5)", so a long outage does not flood the log (24 Nov).
# Usage: /bin/sh /etc/ev.sh "text"
B=/bin/busybox
F=/var/log/events.txt
now=$($B date -u '+%d.%m %H:%M')
msg="$*"
$B touch $F
$B awk -v now="$now" -v msg="$msg" '
  { line[NR] = $0 }
  END {
    n = NR; folded = 0
    if (n > 0) {
      last = substr(line[n], 13); cnt = 1
      if (match(last, / \(×[0-9]+\)$/)) { cnt = substr(last, RSTART + 4, RLENGTH - 5) + 0; last = substr(last, 1, RSTART - 1) }
      if (last == msg) { line[n] = now " " msg " (×" cnt + 1 ")"; folded = 1 }
    }
    if (!folded) line[++n] = now " " msg
    for (i = 1; i <= n - 200; i++) print line[i] >> arch   # 8 Dec: older lines go to the archive, not away
    for (i = (n > 200 ? n - 199 : 1); i <= n; i++) print line[i]
  }' arch=/var/log/events-archive.txt $F > $F.$$ && $B fsync $F.$$ 2>/dev/null; $B mv $F.$$ $F && { $B fsync $F /var/log 2>/dev/null || $B sync; }   # per-process temp (29 Nov review)
# fsync of the new file, then of the file and its directory after the rename (3 Dec: instead of a global sync on every event; falls back
# to sync if fsync fails). 27 Nov: after a hard power loss the renamed file came back empty and the whole log was lost

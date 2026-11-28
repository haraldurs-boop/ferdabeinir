#!/bin/sh
# Ad-block counter: reads dnsmasq's query log from a FIFO and keeps only numbers per hour
# (blocked, total) for the last 48 hours. Domain names never go to flash: the last 40 blocked
# names are kept only in RAM (/run/blocked-recent.txt, root only, gone on reboot) to find a block
# that breaks a sign-in.
# /run/adblock-hours.txt is updated every minute, /etc/adblock-hours.txt every 10 min (survives reboot).
B=/bin/busybox
F=/run/dnsq.fifo
[ -p $F ] || { rm -f $F; $B mkfifo -m 600 $F; }
# hold the FIFO open read-write: dnsmasq never blocks on open and never sees a broken pipe,
# even while the reader below restarts
exec 3<>$F
[ -f /etc/adblock-hours.txt ] && [ ! -f /run/adblock-hours.txt ] && $B cp /etc/adblock-hours.txt /run/adblock-hours.txt
while true; do
  $B awk '
    function save(   h, cut, o) {
      cut = int(systime() / 3600) - 47; o = "/run/adblock-hours.tmp"
      for (h in t) if (h + 0 >= cut) printf "%d %d %d\n", h, b[h] + 0, t[h] + 0 > o
      close(o); system("mv /run/adblock-hours.tmp /run/adblock-hours.txt")
    }
    BEGIN {
      while ((getline l < "/run/adblock-hours.txt") > 0) { split(l, a, " "); b[a[1]] = a[2]; t[a[1]] = a[3] }
      close("/run/adblock-hours.txt"); last = systime(); lastp = last
    }
    { now = systime(); h = int(now / 3600) }
    /query\[/ { t[h]++ }
    /blocklist\.hosts / { b[h]++; t[h] += 0
      for (i = 1; i < NF; i++) if ($i ~ /blocklist\.hosts$/) { nm = $(i + 1); break }
      if (nm ~ /[a-z0-9]\.[a-z]/ && nm != lastnm) { rc[rn % 40] = strftime("%H:%M ") nm; rn++; lastnm = nm; dirty = 1 }
    }
    now - last >= 60 {
      save(); last = now
      if (dirty) { o = "/run/blocked-recent.tmp"; for (k = rn - 1; k >= 0 && k >= rn - 40; k--) print rc[k % 40] > o
        close(o); system("chmod 600 /run/blocked-recent.tmp; mv /run/blocked-recent.tmp /run/blocked-recent.txt"); dirty = 0 }
      if (now - lastp >= 600) { system("cp /run/adblock-hours.txt /etc/adblock-hours.txt"); lastp = now }
    }
  ' < $F
  $B sleep 2
done

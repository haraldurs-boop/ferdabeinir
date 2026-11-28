#!/bin/sh
# Download speed of the router's own uplink (26 Nov). Only when asked ("Prófa hraða" on Tengivakt): it
# uses 10 MB of data. Plain HTTP on purpose: busybox's TLS is so slow on this CPU that an HTTPS test
# would measure the processor, not the network. 28 Nov: shaping off while measuring, the download is
# measured twice (first one warms up), then 5 MB upload; the result sets the traffic-priority limits.
# Writes /run/speedtest.txt (shown on Tengivakt).
B=/bin/busybox
OUT=/run/speedtest.txt
URL=http://speedtest.tele2.net/10MB.zip
[ -e /run/speedtest.lock ] && exit 0
: > /run/speedtest.lock; trap 'rm -f /run/speedtest.lock' EXIT
if [ -f /run/flight ] || [ -f /run/uplink-paused ]; then echo "Hraðapróf: ekki tengt neti" > $OUT; exit 0; fi
echo "Hraðapróf: í gangi..." > $OUT
# traffic shaping is off while measuring, or we would measure our own limit; back on at the end
[ -x /etc/qos.sh ] && { /bin/sh /etc/qos.sh off; trap 'rm -f /run/speedtest.lock; /bin/sh /etc/qos.sh apply' EXIT; }
t0=$($B awk '{print $1}' /proc/uptime)
n=$($B timeout 40 $B wget -q -T 20 -O - "$URL" 2>/dev/null | $B wc -c)
t1=$($B awk '{print $1}' /proc/uptime)
r=$($B awk -v n="$n" -v a="$t0" -v b="$t1" 'BEGIN { d = b - a; if (n < 1000000 || d <= 0) print ""; else printf "%.0f", n * 8 / d / 1000000 }')
if [ -n "$r" ]; then
  t0=$($B awk '{print $1}' /proc/uptime)
  n=$($B timeout 40 $B wget -q -T 20 -O - "$URL" 2>/dev/null | $B wc -c)
  t1=$($B awk '{print $1}' /proc/uptime)
  r=$($B awk -v n="$n" -v a="$t0" -v b="$t1" -v o="$r" 'BEGIN { d = b - a; if (n < 1000000 || d <= 0) print o; else printf "%.0f", n * 8 / d / 1000000 }')
  # upload: 5 MB posted to the same test server (plain HTTP)
  ur=""
  $B dd if=/dev/urandom of=/run/st-up.bin bs=1M count=5 2>/dev/null
  t0=$($B awk '{print $1}' /proc/uptime)
  if $B timeout 40 $B wget -q -T 20 -O /dev/null --post-file=/run/st-up.bin http://speedtest.tele2.net/upload.php 2>/dev/null; then
    t1=$($B awk '{print $1}' /proc/uptime)
    ur=$($B awk -v a="$t0" -v b="$t1" 'BEGIN { d = b - a; if (d > 0.05) printf "%.0f", 5 * 1048576 * 8 / d / 1000000 }')
    # 5 MB can vanish into socket buffers: above the radio's ~150 Mbit/s the number is not real
    [ -n "$ur" ] && [ "$ur" -gt 150 ] && ur=""
  fi
  rm -f /run/st-up.bin
  echo "Hraðapróf (kl. $($B date -u +%H:%M) UTC): niður $r Mbit/s${ur:+, upp $ur Mbit/s}" > $OUT
  /bin/sh /etc/ev.sh "Hraðapróf: niður $r Mbit/s${ur:+, upp $ur Mbit/s}"
  [ -x /etc/qos.sh ] && /bin/sh /etc/qos.sh set "$r" "$ur"
else echo "Hraðapróf: tókst ekki (netið lokar e.t.v. á það)" > $OUT; fi

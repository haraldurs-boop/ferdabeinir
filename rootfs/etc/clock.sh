#!/bin/sh
# Clock without NTP (29 Nov). Many hotel networks block NTP (port 123); a wrong clock breaks encrypted DNS
# (certificates "not yet valid"/"expired") and signed updates.
#   clock.sh sync   NTP first; if that fails, the Date header of two web servers (Cloudflare, Google) that
#                   must agree within 60 s. Never earlier than the last known good time (/etc/last-time),
#                   so a forged answer cannot wind the clock back to accept old certificates.
#   clock.sh keep   loop: save the time every hour once it is known to be good
B=/bin/busybox; F=/etc/last-time
hdr() { $B wget -S -q -T 6 -O /dev/null "$1" 2>&1 | $B sed -n 's/^ *[Dd]ate: *//p' | $B head -n 1 | $B tr -d '\r'; }
secs() { [ -n "$1" ] && $B date -u -D "%a, %d %b %Y %H:%M:%S GMT" -d "$1" +%s 2>/dev/null; }
case "$1" in
  sync)
    if $B timeout 30 $B ntpd -q -n -p 162.159.200.1 >/var/log/ntp.log 2>&1 || $B timeout 30 $B ntpd -q -n -p 216.239.35.0 >>/var/log/ntp.log 2>&1; then
      echo ntp > /run/clock-src; $B date +%s > $F; exit 0; fi
    [ -f /run/captive ] && { echo none > /run/clock-src; exit 1; }   # a login page can answer anything
    a=$(secs "$(hdr http://cp.cloudflare.com/generate_204)"); b=$(secs "$(hdr http://connectivitycheck.gstatic.com/generate_204)")
    [ -n "$a" ] && [ -n "$b" ] || { echo none > /run/clock-src; exit 1; }
    d=$((a - b)); [ ${d#-} -le 60 ] || { echo none > /run/clock-src; exit 1; }
    floor=$($B cat $F 2>/dev/null); floor=${floor:-0}; now=$($B date +%s)
    # 29 Nov review: never more than a year past the last good time (a forged date in 2035 would stick)
    [ "$floor" -gt 0 ] && [ "$a" -gt $((floor + 31536000)) ] && { echo none > /run/clock-src; /bin/sh /etc/ev.sh "Klukka: vefþjónar gáfu upp ótrúverðugan tíma, ég hunsa hann"; exit 1; }
    [ "$a" -ge "$floor" ] || { echo none > /run/clock-src; /bin/sh /etc/ev.sh "Klukka: vefþjónar gáfu upp eldri tíma en síðast þekktur réttur tími, ég hunsa það"; exit 1; }
    off=$((a - now))
    if [ ${off#-} -gt 120 ]; then
      $B date -u -s "$($B date -u -d @$a '+%Y-%m-%d %H:%M:%S')" >/dev/null
      /bin/sh /etc/ev.sh "Klukka: tímaþjónn svaraði ekki (lokað á netinu?), klukkan leiðrétt um ${off} s eftir vefþjónum"
    fi
    echo http > /run/clock-src; $B date +%s > $F ;;
  keep)
    while :; do $B sleep 3600; [ -s /run/clock-src ] && [ "$($B cat /run/clock-src)" != none ] && $B date +%s > $F; done ;;
esac

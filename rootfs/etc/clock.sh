#!/bin/sh
# Clock without NTP (29 Nov; hardened 3 Dec after an external review). Many hotel networks block NTP (port 123);
# a wrong clock breaks encrypted DNS (certificates "not yet valid"/"expired") and signed updates.
#   clock.sh sync          NTP first; if that fails, the Date header of two web servers (Cloudflare, Google) that
#                          must agree within 60 s. HTTP is only trusted for small corrections (see rules).
#   clock.sh save          save the clock to /etc/last-time (+ /data/last-time), unless the time comes only from
#                          HTTP and is more than a day ahead of the last saved value. Called by keepalive/flush.
#   clock.sh keep          loop: "save" every hour
#   clock.sh reset-forward [@epoch]
#                          recovery from a poisoned saved time: NTP (must answer) is applied and OVERWRITES the saved
#                          time even if that is earlier. With an explicit @epoch (from ssh, by hand) that time is set
#                          and saved without asking the network.
# Rules:
#  1. NTP always wins: when it answers, the clock is set to it and the saved times are overwritten (also backwards).
#  2. HTTP Date is unauthenticated: both servers must agree within 60 s, never while a captive portal is up,
#     never earlier than the saved time, and when the clock already looks set (year >= 2026) never more than
#     +7 days ahead of it. When the clock is clearly unset (boot default, year < 2026) up to a year past the saved time.
#  3. /run/clock-source says where the current time comes from: saved (restored at boot) | http | ntp.
#     /run/clock-src (ntp|http|none) is kept for the older scripts (none = last attempt failed).
#  4. While the source is http, "save" refuses to store a time more than 1 day ahead of the saved one, so a
#     forged date cannot reach the flash and come back after every reboot.
B=/bin/busybox; F=/etc/last-time
Y2026=1767225600
hdr() { $B wget -S -q -T 6 -O /dev/null "$1" 2>&1 | $B sed -n 's/^ *[Dd]ate: *//p' | $B head -n 1 | $B tr -d '\r'; }
secs() { [ -n "$1" ] && $B date -u -D "%a, %d %b %Y %H:%M:%S GMT" -d "$1" +%s 2>/dev/null; }
wr() {   # store a time unconditionally (also earlier than the old value)
  echo "$1" > $F.tmp && $B mv $F.tmp $F
  [ -d /data/hist ] && { echo "$1" > /data/last-time.tmp && $B mv /data/last-time.tmp /data/last-time; }
  $B fsync $F /etc /data/last-time 2>/dev/null   # 3 Dec: the global sync is only every 10 min now (keepalive.sh)
}
ntp() { $B timeout 30 $B ntpd -q -n -p 162.159.200.1 >>/var/log/ntp.log 2>&1 || $B timeout 30 $B ntpd -q -n -p 216.239.35.0 >>/var/log/ntp.log 2>&1; }
case "$1" in
  sync)
    if ntp; then
      echo ntp > /run/clock-src; echo ntp > /run/clock-source; rm -f /run/clock-nosave; wr "$($B date +%s)"; exit 0; fi
    [ -f /run/captive ] && { echo none > /run/clock-src; exit 1; }   # a login page can answer anything
    a=$(secs "$(hdr http://cp.cloudflare.com/generate_204)"); b=$(secs "$(hdr http://connectivitycheck.gstatic.com/generate_204)")
    [ -n "$a" ] && [ -n "$b" ] || { echo none > /run/clock-src; exit 1; }
    d=$((a - b)); [ ${d#-} -le 60 ] || { echo none > /run/clock-src; exit 1; }
    floor=$($B cat $F 2>/dev/null); floor=${floor:-0}; now=$($B date +%s)
    [ "$a" -ge $Y2026 ] || { echo none > /run/clock-src; exit 1; }
    if [ "$now" -ge $Y2026 ]; then
      # the clock looks set: HTTP may only correct it by a small step forward (or any step back down to the saved time)
      [ $((a - now)) -le 604800 ] || { echo none > /run/clock-src; /bin/sh /etc/ev.sh "Klukka: vefþjónar gáfu upp tíma meira en 7 dögum á undan, ég hunsa hann"; exit 1; }
    else
      # clock unset (boot default): never more than a year past the last good time
      [ "$floor" -gt 0 ] && [ "$a" -gt $((floor + 31536000)) ] && { echo none > /run/clock-src; /bin/sh /etc/ev.sh "Klukka: vefþjónar gáfu upp ótrúverðugan tíma, ég hunsa hann"; exit 1; }
    fi
    [ "$a" -ge "$floor" ] || { echo none > /run/clock-src; /bin/sh /etc/ev.sh "Klukka: vefþjónar gáfu upp eldri tíma en síðast þekktur réttur tími, ég hunsa það"; exit 1; }
    off=$((a - now))
    if [ ${off#-} -gt 120 ]; then
      $B date -u -s "$($B date -u -d @$a '+%Y-%m-%d %H:%M:%S')" >/dev/null
      echo http > /run/clock-source   # stepped by HTTP: from now on only http-trusted until NTP answers
      /bin/sh /etc/ev.sh "Klukka: tímaþjónn svaraði ekki (lokað á netinu?), klukkan leiðrétt um ${off} s eftir vefþjónum"
    fi
    [ -s /run/clock-source ] || echo http > /run/clock-source
    echo http > /run/clock-src
    /bin/sh /etc/clock.sh save ;;
  save)
    now=$($B date +%s); last=$($B cat $F 2>/dev/null); last=${last:-0}
    if [ "$($B cat /run/clock-source 2>/dev/null)" = http ] && [ $((now - last)) -gt 86400 ] && [ "$last" -gt 0 ]; then
      [ -f /run/clock-nosave ] || { : > /run/clock-nosave; /bin/sh /etc/ev.sh "Klukka: tími frá vefþjónum er meira en sólarhring á undan vistuðum tíma, ég vista hann ekki fyrr en tímaþjónn staðfestir"; }
      exit 0
    fi
    # an earlier time is only stored when the source is trusted (ntp) via wr in "sync"; here never go backwards
    [ "$now" -gt "$last" ] && wr "$now"
    exit 0 ;;
  keep)
    while :; do $B sleep 3600; [ -s /run/clock-src ] && [ "$($B cat /run/clock-src)" != none ] && /bin/sh /etc/clock.sh save; done ;;
  reset-forward)
    case "$2" in
      @[0-9]*) e=${2#@}; [ "$e" -ge $Y2026 ] 2>/dev/null || { echo "bad epoch"; exit 2; }
        $B date -u -s "@$e" >/dev/null && echo saved > /run/clock-source && rm -f /run/clock-nosave && wr "$e" && echo "clock and saved time set to $e" && exit 0; exit 1 ;;
    esac
    if ntp; then
      echo ntp > /run/clock-src; echo ntp > /run/clock-source; rm -f /run/clock-nosave; wr "$($B date +%s)"
      /bin/sh /etc/ev.sh "Klukka: tímaþjónn svaraði, vistaður tími endurstilltur"; echo "NTP ok, saved time overwritten"; exit 0
    fi
    echo "NTP did not answer: nothing changed (use 'clock.sh reset-forward @EPOCH' to set by hand)"; exit 1 ;;
esac

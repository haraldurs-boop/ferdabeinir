#!/bin/sh
# Upload check (1 Dec; owner: a café guest network let downloads through but blocked uploads, so Messenger and
# Signal could not send pictures, and nothing said why). Sends 1 MB of random data to a plain-HTTP speed-test
# server and times the ACKs (upprobe, not the server's answer). Run when a network comes up (keepalive.sh, state
# ok) and every 3 hours on the same network. Not on the backup (phone hotspot) link, in captive mode or flight.
#   upcheck.sh [force]    -> /run/upcheck.txt "KBIT|HH:MM|SSID"; /run/upload-limited (+ event) when < 500 kbit/s
B=/bin/busybox
OUT=/run/upcheck.txt
LIM=500
[ -x /usr/sbin/upprobe ] || exit 0
[ -e /run/upcheck.lock ] && exit 0
# 3 Dec: also not on a phone hotspot (/run/uplink-hotspot, wifi-sta.sh's heuristic) or any uplink flagged metered
# (/run/uplink-metered, nothing writes it yet): the 1 MB upload would use the owner's mobile data
if [ -f /run/flight ] || [ -f /run/captive ] || [ -f /run/on-backup ] || [ -f /run/uplink-paused ] || [ -f /run/uplink-hotspot ] || [ -f /run/uplink-metered ]; then exit 0; fi
ssid=$($B printf "%b" "$(/usr/sbin/iw dev wlan0 link 2>/dev/null | $B sed -n 's/^[[:space:]]*SSID: //p')")
last=$($B cat $OUT 2>/dev/null)
if [ "$1" != force ] && [ "${last##*|}" = "$ssid" ] && [ -n "$ssid" ]; then
  age=$(( $($B date +%s) - $($B stat -c %Y $OUT 2>/dev/null || echo 0) ))
  [ $age -lt 10800 ] && exit 0
fi
: > /run/upcheck.lock; trap 'rm -f /run/upcheck.lock' EXIT
# 3 Dec: a false "0 kbit/s" came from a probe run while Wi-Fi was reconnecting (no SSID yet). Only measure on an
# associated uplink with an address; a probe that cannot connect at all is "unknown", not "limited"; a low result
# is measured again after 30 s before anyone is warned.
[ -n "$ssid" ] && ip -4 addr show wlan0 2>/dev/null | $B grep -q "inet " || exit 0
probe() { r=$(/usr/sbin/upprobe speedtest.tele2.net /upload.php 1048576 15 2>/dev/null); rc=$?; k=${r%% *}; k=${k:-0}; }
probe
[ $rc -ne 0 ] && [ "$k" = 0 ] && exit 0          # no connection to the test server: say nothing
if [ "$k" -lt $LIM ] 2>/dev/null; then $B sleep 30; probe; [ $rc -ne 0 ] && [ "$k" = 0 ] && exit 0; fi
echo "$k|$($B date +%H:%M)|$ssid" > $OUT
if [ "$k" -lt $LIM ] 2>/dev/null; then
  # a failed probe on a network that otherwise works is itself a strong hint (uploads blocked)
  [ -f /run/upload-limited ] || /bin/sh /etc/ev.sh "Viðvörun: þetta net takmarkar upphleðslu ($k kbit/s). Myndir og viðhengi gætu ekki farið."
  echo "$k" > /run/upload-limited
else
  [ -f /run/upload-limited ] && /bin/sh /etc/ev.sh "Upphleðsla í lagi aftur ($k kbit/s)"
  rm -f /run/upload-limited
fi
exit 0

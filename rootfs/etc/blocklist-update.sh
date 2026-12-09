#!/bin/sh
# Ad-block list update (StevenBlack hosts), at most once a week.
#   blocklist-update.sh         loop: first check 30 min after boot, then every 6 h
#   blocklist-update.sh now     one attempt now, ignoring the 7-day age (for testing)
# Download (3 Dec): /etc/fetch.sh = curl with certificate checking inside the Alpine chroot (busybox wget does not verify TLS
# certificates). When that is not possible nothing is downloaded: the last good list stays and an event says why (no wget fallback).
# Safety:
#  - only on a trusted uplink (SSID listed in /etc/blocklist-trusted, a WPA2 home network), never
#    over the phone's Bluetooth tethering, in captive mode or in flight mode
#  - only lines "0.0.0.0 <name>" are taken (a forged list can block names, never redirect them);
#    the localhost header is our own
#  - refused if it would block a name we rely on, or if the count changes by more than 30 %
#  - dnsmasq reloads it (SIGHUP); if blocking or normal lookups then fail, the old list comes back
#  - names in /etc/blocklist-allow (and their subdomains) are always removed from the list
#   blocklist-update.sh allow   apply /etc/blocklist-allow to the current list now
B=/bin/busybox
URL=https://raw.githubusercontent.com/StevenBlack/hosts/master/hosts
L=/etc/blocklist.hosts
STAMP=/etc/blocklist.updated
ev() { /bin/sh /etc/ev.sh "$*"; }
ALLOW=/etc/blocklist-allow
# stdin hosts list -> stdout without allowed names (exact or subdomain); comment lines pass through
allow_filter() {
  $B awk -v af=$ALLOW 'BEGIN { while ((getline l < af) > 0) { gsub(/[ \t\r]/, "", l); if (l != "" && l !~ /^#/) a[tolower(l)] = 1 } }
    $1 != "0.0.0.0" { print; next }
    { n = $2; while (1) { if (n in a) next; i = index(n, "."); if (i == 0) break; n = substr(n, i + 1) } print }'
}
MUST_RESOLVE="cp.cloudflare.com neverssl.com connectivitycheck.gstatic.com captive.apple.com www.google.com www.apple.com github.com raw.githubusercontent.com ruv.is easylist-downloads.adblockplus.org adblock.gardar.net secure.fanboy.co.nz"   # 3 Dec: + the list hosts (fetch.sh resolves through dnsmasq)

attempt() {   # $1 = force
  now=$($B date +%s)
  [ "$now" -gt 1700000000 ] || return 0                       # clock not set yet
  last=$($B cat $STAMP 2>/dev/null); last=${last:-0}
  [ "$1" = force ] || [ $((now - last)) -ge 604800 ] || return 0
  [ -f /run/flight ] && return 0
  [ -f /run/captive ] && return 0
  $B grep -q "^ok" /run/netstate.txt 2>/dev/null || return 0
  ip route get 1.1.1.1 2>/dev/null | $B grep -q "dev wlan0" || return 0
  ssid=$($B printf "%b" "$(/usr/sbin/iw dev wlan0 link 2>/dev/null | $B sed -n "s/^[[:space:]]*SSID: //p")")
  $B grep -qxF "$ssid" /etc/blocklist-trusted 2>/dev/null || { echo "BLUPD not a trusted network" > /dev/kmsg; return 0; }

  rm -f /run/bl.dl /run/bl.new
  /bin/sh /etc/fetch.sh "$URL" /run/bl.dl 100 || { ev "Auglýsingavörn: staðfest sókn mistókst ($($B cat /run/fetch.why 2>/dev/null)), held þeim gamla"; return 1; }
  sz=$($B stat -c %s /run/bl.dl 2>/dev/null); sz=${sz:-0}
  if [ "$sz" -lt 500000 ] || [ "$sz" -gt 12000000 ]; then
    rm -f /run/bl.dl; ev "Auglýsingavörn: náði ekki í nýjan lista (stærð $sz), held þeim gamla"; return 1
  fi
  {
    echo "# Ferðabeinir blocklist, from $URL, $($B date -u '+%Y-%m-%d %H:%M') UTC (only 0.0.0.0 lines kept)"
    echo "127.0.0.1 localhost"
    echo "::1 localhost"
    $B awk '$1 == "0.0.0.0" && NF >= 2 && $2 ~ /^[A-Za-z0-9._-]+$/ && $2 != "0.0.0.0" {print "0.0.0.0 " tolower($2)}' /run/bl.dl | allow_filter
  } > /run/bl.new
  rm -f /run/bl.dl
  new=$($B grep -c '^0\.0\.0\.0 ' /run/bl.new); old=$($B grep -c '^0\.0\.0\.0 ' $L 2>/dev/null); old=${old:-0}
  for d in $MUST_RESOLVE; do
    if $B grep -qxF "0.0.0.0 $d" /run/bl.new; then
      rm -f /run/bl.new; ev "Auglýsingavörn: nýr listi hafnaður (lokaði á $d)"; return 1
    fi
  done
  if [ "$old" -gt 0 ] && { [ $((new * 10)) -lt $((old * 7)) ] || [ $((new * 10)) -gt $((old * 13)) ]; }; then
    rm -f /run/bl.new; ev "Auglýsingavörn: nýr listi hafnaður ($new lén, núverandi $old: of mikil breyting)"; return 1
  fi
  if [ "$new" = "$old" ] && [ "$($B tail -n +4 /run/bl.new | $B md5sum)" = "$($B grep '^0\.0\.0\.0 ' $L | $B md5sum)" ]; then
    rm -f /run/bl.new; echo "$now" > $STAMP; echo "BLUPD unchanged" > /dev/kmsg; return 0
  fi
  cp $L /etc/blocklist.hosts.prev
  chmod 644 /run/bl.new; mv /run/bl.new $L.tmp && mv $L.tmp $L
  kill -HUP $($B pidof dnsmasq) 2>/dev/null; $B sleep 3
  blk=$($B nslookup doubleclick.net 127.0.0.1 2>/dev/null | $B awk '/^Address/{a=$2} END{print a}')
  okr=$($B nslookup www.google.com 127.0.0.1 2>/dev/null | $B awk '/^Address/{a=$2} END{print a}')
  if [ "$blk" != "0.0.0.0" ] || [ -z "$okr" ] || [ "$okr" = "0.0.0.0" ]; then
    mv /etc/blocklist.hosts.prev $L; kill -HUP $($B pidof dnsmasq) 2>/dev/null
    ev "Auglýsingavörn: nýr listi virkaði ekki rétt, gamli listinn settur aftur"; return 1
  fi
  echo "$now" > $STAMP; rm -f /run/blocklist.count
  ev "Auglýsingavörn: listi uppfærður ($new lén, áður $old)"
}

if [ "$1" = now ]; then attempt force; exit $?; fi
if [ "$1" = allow ]; then
  before=$($B grep -c '^0\.0\.0\.0 ' $L)
  allow_filter < $L > $L.tmp && chmod 644 $L.tmp && mv $L.tmp $L
  after=$($B grep -c '^0\.0\.0\.0 ' $L)
  kill -HUP $($B pidof dnsmasq) 2>/dev/null; rm -f /run/blocklist.count
  [ "$before" = "$after" ] || ev "Auglýsingavörn: $((before - after)) lén leyfð (innskráning, rafræn skilríki, VPN)"
  /bin/sh /etc/adblock-strong.sh reallow   # the same names out of the strong list too
  echo "$before -> $after"; exit 0
fi
$B sleep 1800
while true; do attempt; /bin/sh /etc/adblock-strong.sh update; $B nice -n 15 /bin/sh /etc/browserfilter-update.sh; $B sleep 21600; done   # 1 Dec: + strong list (weekly, if on); 2 Dec: + browser filter store (weekly, not while the browser is open)

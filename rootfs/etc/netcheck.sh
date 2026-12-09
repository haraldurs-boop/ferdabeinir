#!/bin/sh
# Netcheck: does the network we joined tamper with traffic? Hourly, and soon after joining a new network.
#  1. DNS rewriting by the network's own DNS server: ask it for a name that cannot exist. An address
#     back means it invents answers (common on hotel networks and some ISPs). Information only:
#     devices on Ferdanet do not use that server (except in captive mode).
#  2. DNS interception: ask 1.1.1.1 for a name that cannot exist. An address back means the network
#     intercepts DNS traffic to outside servers, which also touches Ferdanet's lookups. Serious.
#  3. Hidden web proxy: the plain-HTTP probe comes back with proxy headers (Via, X-Cache, Proxy-*),
#     so the network reads or rewrites unencrypted web traffic.
# Writes /run/netcheck.txt ("dnsrewrite=0|1 dnsintercept=0|1 proxy=0|1 ssid=..."), and logs an event
# when a finding first appears on a network and when it clears. Never while in captive or flight mode.
B=/bin/busybox
ev() { /bin/sh /etc/ev.sh "$*"; }
nx() {   # resolve a random name that cannot exist through server $1; prints 1 if an address came back
  n="fb$($B head -c 6 /dev/urandom | $B md5sum | $B cut -c1-10).nonexistent.example.com"
  $B timeout 8 $B nslookup "$n" "$1" 2>/dev/null | $B awk 'f && /^Address/ {print 1; exit} /^Name:/ {f = 1}'
}
check() {
  [ -f /run/flight ] && return
  [ -f /run/captive ] && return
  $B grep -q '^ok|' /run/netstate.txt 2>/dev/null || return
  ssid=$($B printf "%b" "$(/usr/sbin/iw dev wlan0 link 2>/dev/null | $B sed -n "s/^[[:space:]]*SSID: //p")")
  [ -e /sys/class/net/bnep0 ] && ip route get 1.1.1.1 2>/dev/null | $B grep -q "dev bnep0" && ssid="Bluetooth-netdeiling"
  [ -n "$ssid" ] || return
  ns=$($B awk '/^nameserver /{print $2; exit}' /etc/resolv.conf 2>/dev/null)
  rw=0; [ -n "$ns" ] && [ "$(nx "$ns")" = 1 ] && rw=1
  ic=0; [ "$(nx 1.1.1.1)" = 1 ] && ic=1
  px=0; $B timeout 10 $B wget -S -q -T 8 -O /dev/null http://cp.cloudflare.com/generate_204 2>&1 \
        | $B grep -qiE '^ *(via|x-cache|x-squid|proxy-connection|x-bluecoat|x-forwarded-for):' && px=1
  old=$($B cat /run/netcheck.txt 2>/dev/null)
  echo "dnsrewrite=$rw dnsintercept=$ic proxy=$px ssid=$ssid" > /run/netcheck.txt
  oldssid=$(echo "$old" | $B sed -n 's/.*ssid=//p')
  same=0; [ "$oldssid" = "$ssid" ] && same=1
  was() { [ $same = 1 ] && echo "$old" | $B grep -q "$1=1"; }
  if [ $ic = 1 ] && ! was dnsintercept; then ev "Netöryggi: VIÐVÖRUN, $ssid grípur DNS-fyrirspurnir út á netið og svarar sjálft. Notaðu VPN á þessu neti"; fi
  if [ $ic = 0 ] && was dnsintercept; then ev "Netöryggi: $ssid grípur ekki lengur DNS-fyrirspurnir"; fi
  if [ $px = 1 ] && ! was proxy; then ev "Netöryggi: $ssid fer með ódulkóðaða vefumferð um millilið (proxy). Dulkóðaðar síður (https) eru óhultar"; fi
  if [ $px = 0 ] && was proxy; then ev "Netöryggi: enginn milliliður lengur á $(/bin/sh /etc/fall.sh dat "$ssid")"; fi
  if [ $rw = 1 ] && ! was dnsrewrite; then ev "Netöryggi: DNS-þjónn $ssid býr til svör við lénum sem eru ekki til. Ferdanet notar hann ekki, svo þetta snertir ekki tækin þín"; fi
}
[ "$1" = now ] && { check; cat /run/netcheck.txt 2>/dev/null; exit 0; }
$B sleep 300
last=""
n=0
while true; do
  s=$($B cat /run/uplink-ssid 2>/dev/null)
  # every hour, and 2 min after the uplink network changed
  if [ $n -ge 60 ] || { [ "$s" != "$last" ] && [ $n -ge 2 ]; }; then check; n=0; last=$s; fi
  n=$((n + 1)); $B sleep 60
done

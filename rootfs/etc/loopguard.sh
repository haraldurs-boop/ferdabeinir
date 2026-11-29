#!/bin/sh
# Hotspot loop guard (29 Nov field test). When the uplink is a phone's hotspot and that same phone has also
# joined Ferdanet, Android sends its hotspot traffic out through Ferdanet, i.e. back into this router: a loop,
# no internet for anyone. Test: ping 198.51.100.42 (TEST-NET-2: no real device ever sends there, TTL 16) from the router through the uplink and count, per Ferdanet device,
# pings to 198.51.100.42 arriving from Ferdanet. The device they come from is the hotspot phone: its traffic through
# the router is blocked (local access to the router stays), so the phone falls back to mobile data.
# The block is temporary (chain loopblock, emptied when Wi-Fi comes up again). Usage: loopguard.sh check
B=/bin/busybox; I=/usr/sbin/iptables
[ -f /run/uplink-hotspot ] || exit 0
L=$(/bin/sh /etc/leases.sh 2>/dev/null | $B awk 'NR > 1 && $2 ~ /^[0-9.]+$/ {print $1, $2}')
[ -n "$L" ] || exit 0
$I -N loopdet 2>/dev/null; $I -F loopdet
$I -C FORWARD -i ap0 -d 198.51.100.42 -p icmp -j loopdet 2>/dev/null || $I -I FORWARD 1 -i ap0 -d 198.51.100.42 -p icmp -j loopdet
echo "$L" | while read -r mac ip; do $I -A loopdet -s "$ip" -j RETURN; done
$B ping -c 3 -W 2 -t 16 -I wlan0 198.51.100.42 >/dev/null 2>&1
hit=$($I -L loopdet -v -n -x 2>/dev/null | $B awk 'NR > 2 && $1 > 0 {print $8; exit}')
$I -D FORWARD -i ap0 -d 198.51.100.42 -p icmp -j loopdet 2>/dev/null; $I -F loopdet; $I -X loopdet 2>/dev/null
[ -n "$hit" ] || exit 0
$I -N loopblock 2>/dev/null
$I -C FORWARD -i ap0 -j loopblock 2>/dev/null || $I -I FORWARD 1 -i ap0 -j loopblock
P=$($B cat /run/fn-prefix 2>/dev/null || echo 192.168.43)
$I -C loopblock -s "$hit" ! -d $P.0/24 -j DROP 2>/dev/null || $I -A loopblock -s "$hit" ! -d $P.0/24 -j DROP
echo "$hit" >> /run/loopblock.ips
/bin/sh /etc/autonote.sh "Hringrás: síminn sem gefur netið ($hit) var líka tengdur Ferdanet. Ég lokaði á umferð hans í gegnum mig, þá notar hann farsímanetið"

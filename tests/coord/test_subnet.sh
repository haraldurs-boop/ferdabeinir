#!/bin/sh
# subnet.sh: overlap of the uplink's CIDR (any size) with Ferdanet's /24, and the switch to 192.168.143.0/24.
ROOT=${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}; export ROOT
. "$ROOT/tests/lib/t.sh"
t_setup
P() { sh "$ROOT/rootfs/etc/fb/subnet.sh" pick "$1"; }
eq "$(P 10.1.2.3/24)" 192.168.43 "ordinary hotel /24 keeps 192.168.43"
eq "$(P 192.168.43.22/24)" 192.168.143 "uplink 192.168.43.22/24 -> 192.168.143"
eq "$(P 192.168.0.5/16)" 172.27.43 "uplink /16 covering both 192.168 candidates -> 172.27.43"
eq "$(P 172.16.0.9/12)" 192.168.43 "172.16/12 does not touch 192.168.43"
eq "$(P 192.168.143.7/24)" 192.168.43 "uplink on 192.168.143 keeps the default"
eq "$(P 10.0.0.2/8)" 192.168.43 "10/8 keeps the default"
eq "$(P garbage)" 192.168.43 "unparsable -> default"
eq "$(P '$(touch '"$T_DIR"'/x)')" 192.168.43 "hostile input -> default"; check "hostile input executed nothing" test ! -e $T_DIR/x
# check: applies the move (ap0 address, DHCP range, DNS redirect, dnsmasq restart, incident)
mkdir -p $T_DIR/etc/fb; export FB_SCRIPTS=$T_DIR/etc
cp "$ROOT/rootfs/etc/fb/subnet.sh" "$ROOT/rootfs/etc/fb/lib.sh" $T_DIR/etc/fb/
printf '#!/bin/sh\necho restart >> %s/acts\n' $T_DIR > $T_DIR/etc/fb/dnsmasq-restart.sh
printf '#!/bin/sh\necho "incident $*" >> %s/acts\n' $T_DIR > $T_DIR/etc/fb/incident.sh
printf '#!/bin/sh\necho "note $*" >> %s/acts\n' $T_DIR > $T_DIR/etc/autonote.sh
echo 192.168.43 > $T_DIR/run/fn-prefix; echo 192.168.43.22/24 > $MOCK/ip-wlan0
sh $T_DIR/etc/fb/subnet.sh check
eq "$(cat $T_DIR/run/fn-prefix)" 192.168.143 "check moves Ferdanet to 192.168.143"
check "ap0 gets 192.168.143.1/24" grep -q "addr add 192.168.143.1/24 dev ap0" $MOCK/ip.log
check "DHCP range on 192.168.143" grep -q "dhcp-range=192.168.143.100,192.168.143.150" $T_DIR/run/dnsmasq.d/dhcp.conf
check "DNS redirect to 192.168.143.1" grep -q "DNAT --to-destination 192.168.143.1:53" $MOCK/iptables.log
check "dnsmasq restarted" grep -qx restart $T_DIR/acts
check "incident NET_SUBNET_COLLISION" grep -q "incident raise NET_SUBNET_COLLISION" $T_DIR/acts
check "hostapd/wlan0 untouched" sh -c "! grep -qE 'hostapd|dev wlan0' $MOCK/ip.log $T_DIR/acts | grep -v 'addr show'"
: > $T_DIR/acts; sh $T_DIR/etc/fb/subnet.sh check; check "second check: nothing to do" test ! -s $T_DIR/acts
echo 10.9.8.7/24 > $MOCK/ip-wlan0; sh $T_DIR/etc/fb/subnet.sh check
eq "$(cat $T_DIR/run/fn-prefix)" 192.168.43 "back to the default on a non-overlapping network"
check "no incident when returning to default" sh -c "! grep -q incident $T_DIR/acts"
t_done

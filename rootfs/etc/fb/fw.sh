#!/bin/sh
# Firewall pieces that must follow the uplink (v2, 8 Dec). Run under net.lock (fb-ctl fw-apply) after every
# wlan0/bnep0 address change and after a Ferdanet range change.
#   fw.sh apply        all of the below
#   fw.sh mss          one generic TCPMSS clamp in mangle FORWARD (covers every path, also new interfaces)
#   fw.sh local-rules  policy rules (prio 5100) that keep our own networks out of the VPN tunnel: Ferdanet's
#                      CURRENT range, USB (172.16.42.0/24) and the uplinks' own subnets. Stale ones are removed
#                      (before, a network change left the old subnets' rules behind).
# The tailnet isolation rule (-o tailscale0 -d 100.64.0.0/10 DROP) lives in vpnguard.sh (applied here too).
. ${FB_LIB:-/etc/fb/lib.sh}
E=${FB_SCRIPTS:-/etc}
IPT=${FB_IPTABLES:-iptables}
mss() {
  $IPT -t mangle -C FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu 2>/dev/null ||
    $IPT -t mangle -I FORWARD 1 -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu
}
want_nets() {
  echo "$(cat $FB_RUN/fn-prefix 2>/dev/null || echo 192.168.43).0/24"
  echo 172.16.42.0/24
  for d in wlan0 bnep0; do ip -4 route show dev $d 2>/dev/null | awk '/scope link/ {print $1}'; done
}
local_rules() {
  want=$(want_nets | sort -u)
  have=$(ip rule show 2>/dev/null | awk '$1 == "5100:" { for (i = 1; i < NF; i++) if ($i == "to") print $(i + 1) }' | sort -u)
  for n in $have; do echo "$want" | grep -qxF "$n" || ip rule del to "$n" lookup main priority 5100 2>/dev/null; done
  for n in $want; do echo "$have" | grep -qxF "$n" || ip rule add to "$n" lookup main priority 5100; done
}
case "$1" in
  mss) mss ;;
  local-rules) local_rules ;;
  apply) mss; local_rules; /bin/sh $E/vpnguard.sh apply ;;
  *) echo "usage: fw.sh apply|mss|local-rules" >&2; exit 2 ;;
esac
exit 0

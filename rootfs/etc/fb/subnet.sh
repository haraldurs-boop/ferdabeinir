#!/bin/sh
# Ferdanet address range vs. the uplink's (v2, 8 Dec). If the uplink's network (address + mask, any size: a
# hotel /16 can cover several of our candidates) overlaps Ferdanet's range, both sides claim the same
# addresses and nothing gets through. Candidates in order: 192.168.43.0/24 (default), 192.168.143.0/24,
# 172.27.43.0/24, 10.143.43.0/24: the first one that does not overlap.
#   subnet.sh pick CIDR        print the prefix (a.b.c) to use for the uplink CIDR (e.g. 192.168.43.22/24)
#   subnet.sh check            read wlan0's (or bnep0's) address; if the prefix must change, apply it (only ap0's
#                              address, the DHCP range file and dnsmasq restart: never hostapd or wlan0)
# Called by wifi-sta.sh at bring-up and by the DHCP hook on every new lease (fb-ctl subnet-check, under net.lock).
. ${FB_LIB:-/etc/fb/lib.sh}
E=${FB_SCRIPTS:-/etc}
CANDS=${FB_FN_CANDIDATES:-"192.168.43 192.168.143 172.27.43 10.143.43"}

ip2n() { echo "$1" | awk -F. '{printf "%.0f\n", (($1*256+$2)*256+$3)*256+$4}'; }   # %.0f: busybox awk %u clips at 2^31
# overlap A/a with B/b: same network when both are masked with the shorter mask
overlap() {   # overlap IP LEN IP2 LEN2
  _l=$2; [ "$4" -lt "$_l" ] && _l=$4
  awk -v a="$(ip2n "$1")" -v b="$(ip2n "$3")" -v l="$_l" 'BEGIN {
    m = (l == 0) ? 0 : 2^32 - 2^(32 - l); x = a - a % (2^(32 - l)); y = b - b % (2^(32 - l));
    exit (l == 0 || x == y) ? 0 : 1 }'
}
pick() {
  _c=$1; _ip=${_c%/*}; _len=${_c#*/}; [ "$_len" = "$_c" ] && _len=24
  case "$_ip" in ''|*[!0-9.]*) echo "${CANDS%% *}"; return;; esac
  for p in $CANDS; do overlap "$_ip" "$_len" "$p.0" 24 || { echo "$p"; return; }; done
  echo "${CANDS##* }"
}
cur_cidr() {
  for d in bnep0 wlan0; do
    c=$(ip -4 addr show dev $d 2>/dev/null | awk '/inet /{print $2; exit}'); [ -n "$c" ] && { echo "$c"; return; }
  done
}
apply() {   # apply PREFIX
  FN=$1
  ip addr flush dev ap0 2>/dev/null; ip addr add $FN.1/24 dev ap0
  mkdir -p $FB_RUN/dnsmasq.d
  { echo "dhcp-range=$FN.100,$FN.150,255.255.255.0,12h"; echo "dhcp-option=3,$FN.1"; echo "dhcp-option=6,$FN.1"
    echo "domain=ferdanet"; echo "local=/ferdanet/"
    [ -f $FB_RUN/uplink-hotspot ] && echo "dhcp-option-force=43,ANDROID_METERED"; } | fb_write_atomic $FB_RUN/dnsmasq.d/dhcp.conf
  iptables -t nat -F fndns 2>/dev/null
  for pr in udp tcp; do iptables -t nat -A fndns -p $pr --dport 53 ! -d $FN.1 -j DNAT --to-destination $FN.1:53; done
  echo $FN | fb_write_atomic $FB_RUN/fn-prefix
  /bin/sh $E/fb/dnsmasq-restart.sh
}
case "$1" in
  pick) pick "$2" ;;
  check)
    c=$(cur_cidr); [ -n "$c" ] || exit 0
    want=$(pick "$c"); have=$(cat $FB_RUN/fn-prefix 2>/dev/null); have=${have:-${CANDS%% *}}
    [ "$want" = "$have" ] && exit 0
    fb_log "subnet: uplink $c overlaps Ferdanet $have.0/24 -> $want.0/24"
    apply "$want"
    if [ "$want" != "${CANDS%% *}" ]; then
      /bin/sh $E/autonote.sh "Ytra netið notar sama vistfangasvið og Ferdanet: Ferdanet notar $want.x á meðan. Tæki tengjast sjálf aftur" 2>/dev/null
      /bin/sh $E/fb/incident.sh raise NET_SUBNET_COLLISION "Ytra net $c skarast við Ferdanet; fært á $want.0/24" "uplink=$c" "ferdanet=$want.0/24" >/dev/null 2>&1
    fi ;;
  *) echo "usage: subnet.sh pick CIDR | check" >&2; exit 2 ;;
esac
exit 0

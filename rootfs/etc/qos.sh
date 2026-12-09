#!/bin/sh
# Traffic priority (CAKE), 28 Nov. Mainline only (3.18 has no CAKE).
#   qos.sh apply            set queues for the current uplink, using the last measured speed of this network
#   qos.sh set DOWN [UP]    store measured Mbit/s for the current network and apply (called by speedtest.sh)
#   qos.sh off | status
# What it does:
#   ap0 egress (downloads to our devices): CAKE, fair per device; shaped to 90 % of the measured download
#     speed when known, so the queue builds here (short, fair) and not in the hotel's router.
#   uplink egress (wlan0 or bnep0, uploads): CAKE, fair per device (nat), shaped to 90 % of the measured
#     upload when known.
#   AP_CAP: the radio itself is the bottleneck at home (~70 Mbit/s to a client on 5 GHz/80 MHz), so ap0 is
#   never shaped above 60 Mbit/s. Measured 28 Nov (laptop on Ferdanet, 4 downloads, ping under load):
#     no CAKE 34-41 ms avg / 73-101 ms max, 5-7 % ping loss, 70-76 Mbit/s
#     CAKE 60 Mbit/s 17 ms / 83 ms, 0 % loss, 56 Mbit/s;  54: 15 / 60 ms, 51;  40: 12 / 28-35 ms, 38
#   Without a measurement CAKE still sorts flows (small packets, DNS and calls are not stuck behind a
#   download in our own queue), but it cannot control the hotel's queue.
B=/bin/busybox
. /etc/hw.sh
TC=/usr/sbin/tc
RATES=/etc/qos-rates.txt
AP_CAP=60
[ "$KMAIN" = 1 ] || { echo "qos: only on mainline"; exit 0; }
[ -x $TC ] || exit 0
ssid() { $B printf "%b" "$(/usr/sbin/iw dev wlan0 link 2>/dev/null | $B sed -n 's/^[[:space:]]*SSID: //p')"; }
up_if() { ip route show default 2>/dev/null | $B awk '{for (i = 1; i < NF; i++) if ($i == "dev") {print $(i + 1); exit}}'; }
lmods() { mload sch_cake 2>/dev/null; }

# 29 Nov: CAKE's queue target follows the uplink's latency: aircraft and satellite links have 500-800 ms round
# trips, and the default (100 ms) then drops far too eagerly. From the last ping test (/run/uplink-q.env).
rtt_opt() {
  p=$($B sed -n 's/^PING_MS=//p' /run/uplink-q.env 2>/dev/null); p=${p:--1}
  if [ "$p" -gt 300 ] 2>/dev/null; then echo satellite; elif [ "$p" -gt 120 ] 2>/dev/null; then echo "rtt 300ms"; else echo internet; fi
}
cake() {   # $1 dev, $2 Mbit (empty = no shaping), $3 extra options
  [ -d /sys/class/net/$1 ] || return 0
  if [ -n "$2" ] && [ "$2" -gt 0 ] 2>/dev/null; then bw="bandwidth $(( $2 * 9 / 10 ))mbit"; else bw="unlimited"; fi
  $TC qdisc replace dev $1 root cake $bw besteffort $(rtt_opt) $3 2>/dev/null || echo "qos: cake on $1 failed" > /dev/kmsg
}

apply() {
  lmods
  u=$(up_if); s=$(ssid); down=""; up=""
  if [ "$u" = wlan0 ] && [ -n "$s" ]; then
    line=$($B awk -F '\t' -v s="$s" '$1 == s {l = $0} END {print l}' $RATES 2>/dev/null)
    down=$(echo "$line" | $B cut -f2); up=$(echo "$line" | $B cut -f3)
  fi
  # 29 Nov: on the backup network (usually the phone's hotspot) Ferdanet is held to 5 Mbit/s unless the owner
  # turned the saver off (/etc/backup-nosave): calls and the web work, a big download cannot eat the phone's data
  if [ -f /run/on-backup ] && [ ! -f /etc/backup-nosave ]; then down=6; fi   # cake() takes 90 %: ~5 Mbit/s
  apd=$AP_CAP; [ -n "$down" ] && [ "$down" -gt 0 ] 2>/dev/null && [ $(( down * 9 / 10 )) -lt $AP_CAP ] && apd=$down
  [ "$apd" = "$AP_CAP" ] && apd=$(( AP_CAP * 10 / 9 ))     # cake() takes 90 %; the cap itself is the limit
  cake ap0 "$apd" "dual-dsthost"
  [ -n "$u" ] && [ "$u" != ap0 ] && cake "$u" "$up" "dual-srchost nat"
  echo "${u:-ekkert}|${down:-0}|${up:-0}|$(rtt_opt)" > /run/qos.txt
}

case "$1" in
  apply) apply ;;
  set)
    s=$(ssid); [ -n "$s" ] || { apply; exit 0; }
    case "$s" in *"	"*) apply; exit 0;; esac
    old=$($B awk -F '\t' -v s="$s" '$1 == s {l = $3} END {print l}' $RATES 2>/dev/null)
    # 8 Dec (trip, airport): ONE slow measurement (6 Mbit/s at a busy moment) capped downloads on that network for
    # good and pages loaded badly. A too-high limit only makes shaping less effective; a too-low one hurts. So keep
    # the HIGHEST measurement of this network (down and up), never lower it.
    oldd=$($B awk -F '\t' -v s="$s" '$1 == s {l = $2} END {print l}' $RATES 2>/dev/null)
    nd=$2; [ -n "$oldd" ] && [ "$oldd" -gt "${nd:-0}" ] 2>/dev/null && nd=$oldd
    nu=${3:-$old}; [ -n "$3" ] && [ -n "$old" ] && [ "$old" -gt "$3" ] 2>/dev/null && nu=$old
    { $B awk -F '\t' -v s="$s" '$1 != s' $RATES 2>/dev/null; printf "%s\t%s\t%s\n" "$s" "$nd" "$nu"; } | $B tail -n 50 > $RATES.tmp
    chmod 600 $RATES.tmp; mv $RATES.tmp $RATES
    apply ;;
  off) for d in ap0 wlan0 bnep0; do $TC qdisc del dev $d root 2>/dev/null; done; rm -f /run/qos.txt ;;
  status) for d in ap0 wlan0 bnep0; do [ -d /sys/class/net/$d ] && $TC -s qdisc show dev $d | $B head -n 3; done; cat /run/qos.txt 2>/dev/null ;;
  *) echo "usage: qos.sh apply|set DOWN [UP]|off|status"; exit 1 ;;
esac

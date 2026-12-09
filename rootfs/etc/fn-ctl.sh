#!/bin/sh
# Ferdanet device controls (28 Nov, F2). Kept in /etc/fn-ctl ("MAC<TAB>pause"), re-applied by "apply".
#   fn-ctl.sh pause MAC | resume MAC | limit MAC | unlimit MAC | apply | status MAC
# Limit = 5 Mbit/s each way for that device: u32 filters with a police action on ap0's clsact hooks
# (CAKE stays the root qdisc for fairness); filter priority 100 + the address's last byte.
# Pause = no forwarding to or from the device's DHCP address (DNS and the router itself still answer).
# The kernel has no MAC match, so the rule uses the address from the DHCP lease (stable for days).
B=/bin/busybox
F=/etc/fn-ctl
# 3 Dec: the global sync is only every 10 min now; the paused/limited device list is the owner's choice, so fsync it (file and /etc directory)
persist() { $B fsync $F /etc 2>/dev/null; }
[ -f $F ] || : > $F
ipof() { /bin/sh /etc/leases.sh 2>/dev/null | $B awk -v m="$1" 'tolower($1) == tolower(m) {print $2; exit}'; }
rules() {   # $1 = -I or -D, $2 = IP
  /usr/sbin/iptables $1 FORWARD -i ap0 -s "$2" -j DROP 2>/dev/null
  /usr/sbin/iptables $1 FORWARD -o ap0 -d "$2" -j DROP 2>/dev/null
}
. /etc/hw.sh
TC=/usr/sbin/tc
lim() {   # $1 = add|del, $2 = IP
  pr=$(( 100 + ${2##*.} ))
  $TC filter del dev ap0 egress prio $pr 2>/dev/null; $TC filter del dev ap0 ingress prio $pr 2>/dev/null
  [ "$1" = add ] || return 0
  mload sch_ingress cls_u32 act_police 2>/dev/null
  $TC qdisc show dev ap0 2>/dev/null | $B grep -q clsact || $TC qdisc add dev ap0 clsact 2>/dev/null
  $TC filter add dev ap0 egress prio $pr protocol ip u32 match ip dst "$2"/32 action police rate 5mbit burst 100k drop 2>/dev/null
  $TC filter add dev ap0 ingress prio $pr protocol ip u32 match ip src "$2"/32 action police rate 5mbit burst 100k drop 2>/dev/null
}
case "$1" in
  limit)
    ip=$(ipof "$2"); [ -n "$ip" ] || exit 1
    $B grep -qi "^$2	limit" $F || printf '%s\tlimit\t%s\n' "$2" "$ip" >> $F; persist
    lim add "$ip"; /bin/sh /etc/ev.sh "Ferdanet: hægt á tæki í 5 Mbit/s (.${ip##*.})" ;;
  unlimit)
    for ip in $($B awk -F'\t' -v m="$2" 'tolower($1) == tolower(m) && $2 == "limit" {print $3}' $F) $(ipof "$2"); do lim del "$ip"; done
    $B awk -F'\t' -v m="$2" '!(tolower($1) == tolower(m) && $2 == "limit")' $F > $F.tmp && $B mv $F.tmp $F; persist
    /bin/sh /etc/ev.sh "Ferdanet: tæki á fullum hraða aftur" ;;
  pause)
    ip=$(ipof "$2"); [ -n "$ip" ] || exit 1
    $B grep -qi "^$2	pause" $F || printf '%s\tpause\t%s\n' "$2" "$ip" >> $F; persist
    rules -D "$ip"; rules -I "$ip"; /bin/sh /etc/ev.sh "Ferdanet: tæki sett í pásu (.${ip##*.})" ;;
  resume)
    for ip in $($B awk -F'\t' -v m="$2" 'tolower($1) == tolower(m) && $2 == "pause" {print $3}' $F) $(ipof "$2"); do rules -D "$ip"; rules -D "$ip"; done
    $B awk -F'\t' -v m="$2" '!(tolower($1) == tolower(m) && $2 == "pause")' $F > $F.tmp && $B mv $F.tmp $F; persist
    /bin/sh /etc/ev.sh "Ferdanet: tæki tekið úr pásu" ;;
  apply)
    $B awk -F'\t' '$2 == "pause" {print $1}' $F | while read m; do ip=$(ipof "$m"); [ -n "$ip" ] && { rules -D "$ip"; rules -I "$ip"; }; done
    [ "$KMAIN" = 1 ] && $B awk -F'\t' '$2 == "limit" {print $1}' $F | while read m; do ip=$(ipof "$m"); [ -n "$ip" ] && lim add "$ip"; done ;;
  status) $B grep -qi "^$2	pause" $F && echo pause; $B grep -qi "^$2	limit" $F && echo limit; true ;;
  *) echo "usage: fn-ctl.sh pause|resume MAC | apply | status MAC"; exit 2 ;;
esac

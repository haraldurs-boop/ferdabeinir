#!/bin/sh
# fw.sh (generic MSS clamp, stale/current tunnel-bypass rules, vpnguard tailnet rule) and logcap.sh.
ROOT=${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}; export ROOT
. "$ROOT/tests/lib/t.sh"
t_setup; mkdir -p $T_DIR/etc/fb; export FB_SCRIPTS=$T_DIR/etc
cp "$ROOT/rootfs/etc/fb/fw.sh" "$ROOT/rootfs/etc/fb/lib.sh" "$ROOT/rootfs/etc/fb/logcap.sh" $T_DIR/etc/fb/
# vpnguard.sh from the repo, with its iptables pointed at the mock (it uses IPT=/usr/sbin/iptables)
sed 's#^IPT=/usr/sbin/iptables#IPT=iptables#' "$ROOT/rootfs/etc/vpnguard.sh" > $T_DIR/etc/vpnguard.sh
echo 192.168.143 > $T_DIR/run/fn-prefix
echo "10.20.0.0/16 proto kernel scope link src 10.20.3.4" > $MOCK/route-wlan0
printf '5100:\tfrom all to 192.168.43.0/24 lookup main\n5100:\tfrom all to 10.99.0.0/24 lookup main\n' > $MOCK/rules
sh $T_DIR/etc/fb/fw.sh apply
check "generic TCPMSS clamp in mangle FORWARD" grep -q -- "-t mangle -I FORWARD 1 -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu" $MOCK/iptables.log
sh $T_DIR/etc/fb/fw.sh mss
eq "$(grep -c -- '-I FORWARD 1 -p tcp --tcp-flags SYN,RST SYN -j TCPMSS' $MOCK/iptables.log)" 1 "MSS clamp added only once (idempotent)"
check "current Ferdanet range bypasses the tunnel" grep -q " to 192.168.143.0/24 lookup" $MOCK/rules
check "USB net bypasses the tunnel" grep -q " to 172.16.42.0/24 lookup" $MOCK/rules
check "uplink subnet bypasses the tunnel" grep -q " to 10.20.0.0/16 lookup" $MOCK/rules
check "stale old Ferdanet range removed" sh -c "! grep -q ' to 192.168.43.0/24 ' $MOCK/rules"
check "stale old uplink subnet removed" sh -c "! grep -q ' to 10.99.0.0/24 ' $MOCK/rules"
check "tailnet isolation only on -o tailscale0" grep -q -- "-A vpnguard -o tailscale0 -d 100.64.0.0/10 -j DROP" $MOCK/iptables.log
check "no blanket 100.64 DROP without -o tailscale0" sh -c "! grep -- '-d 100.64.0.0/10 -j DROP' $MOCK/iptables.log | grep -qv 'tailscale0'"
# logcap: a 3 MB /run log is cut in place to <= 1 MB, same inode, still ends with the newest line
i=0; while [ $i -lt 30000 ]; do echo "line $i padding padding padding padding padding padding padding padding padding"; i=$((i + 1)); done > $T_DIR/run/tailscaled.log
ino=$(ls -i $T_DIR/run/tailscaled.log | awk '{print $1}')
sh $T_DIR/etc/fb/logcap.sh
sz=$(wc -c < $T_DIR/run/tailscaled.log)
check "logcap: /run log cut to <= 1 MB" test "$sz" -le 1048576
eq "$(ls -i $T_DIR/run/tailscaled.log | awk '{print $1}')" "$ino" "logcap: same inode (writers keep their fd)"
eq "$(tail -n 1 $T_DIR/run/tailscaled.log | awk '{print $2}')" 29999 "logcap: newest line kept"
eq "$(head -n 1 $T_DIR/run/tailscaled.log | awk '{print $1}')" line "logcap: no half line at the start"
# 9 Dec: /var/log/db.log capped at FB_VAR_LOG_MAX, same inode, newest line kept; other /var/log files untouched
mkdir -p $T_DIR/var/log; i=0; while [ $i -lt 12000 ]; do echo "db $i padding padding padding padding padding"; i=$((i + 1)); done > $T_DIR/var/log/db.log
cp $T_DIR/var/log/db.log $T_DIR/var/log/other.log; ino=$(ls -i $T_DIR/var/log/db.log | awk '{print $1}')
FB_VAR_LOG_MAX=100000 sh $T_DIR/etc/fb/logcap.sh
check "logcap: db.log cut to <= 100 KB" test "$(wc -c < $T_DIR/var/log/db.log)" -le 100000
eq "$(ls -i $T_DIR/var/log/db.log | awk '{print $1}')" "$ino" "logcap: db.log same inode"
eq "$(tail -n 1 $T_DIR/var/log/db.log | awk '{print $2}')" 11999 "logcap: db.log newest line kept"
eq "$(wc -l < $T_DIR/var/log/other.log)" 12000 "logcap: other /var/log files untouched"
check "logcap: no temp file left" test ! -e $T_DIR/run/logcap.tmp
# O_APPEND writer + in-place cut: no sparse file
( exec >>$T_DIR/run/app.log; i=0; while [ $i -lt 40000 ]; do echo "x $i yyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyy"; i=$((i + 1)); done; sleep 0.5; FB_RUN_LOG_MAX=1000000 sh $T_DIR/etc/fb/logcap.sh; echo "after cut" )
blocks=$(du -k $T_DIR/run/app.log | cut -f1); apparent=$(( $(wc -c < $T_DIR/run/app.log) / 1024 ))
check "append writer after cut: file is not sparse" test $((apparent - blocks)) -lt 64
check "append writer after cut: new line at the end" sh -c "tail -n 1 $T_DIR/run/app.log | grep -qx 'after cut'"
check "phone daemons log with >> (append)" sh -c "! grep -nE '(^|[^>2:])> ?/var/log/(keepalive|wifiwatch|webvakt|dotfwd|charge-ctl|status|ids|thermal|battery-guard)' '$ROOT/rootfs/init' '$ROOT/rootfs/etc/'*.sh"
check "tailscaled logs to /run (tmpfs)" grep -q '>>/run/tailscaled.log' "$ROOT/rootfs/etc/vpn.sh"
t_done

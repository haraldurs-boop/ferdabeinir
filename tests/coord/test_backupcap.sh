#!/bin/sh
# backupcap.sh: 20 GB per trip on the backup network; warnings at 80/95 %, leave + block at 100 %.
ROOT=${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}; export ROOT
. "$ROOT/tests/lib/t.sh"
t_setup; mkdir -p $T_DIR/etc/fb $T_DIR/sys/class/net/wlan0/statistics; export FB_SCRIPTS=$T_DIR/etc
cp "$ROOT/rootfs/etc/fb/backupcap.sh" "$ROOT/rootfs/etc/fb/lib.sh" $T_DIR/etc/fb/
for s in autonote notify wifi-net; do printf '#!/bin/sh\necho "%s $*" >> %s/acts\n' $s $T_DIR > $T_DIR/etc/$s.sh; done
S=$T_DIR/sys/class/net/wlan0/statistics
setb() { echo "$1" > $S/rx_bytes; echo 0 > $S/tx_bytes; }
C() { sh $T_DIR/etc/fb/backupcap.sh "$@"; }
echo 1 > $T_DIR/etc/backup-cap-gb     # 1 GB cap for the test
G=1073741824
setb 0; C tick
setb $((G / 2)); C tick; eq "$(C status | cut -d' ' -f3)" 0 "not on backup: nothing counted"
echo My-Phone > $T_DIR/etc/backup-ssid; echo "1765000000 Hotel-Net" > $T_DIR/run/on-backup; echo My-Phone > $T_DIR/run/uplink-ssid
setb $((G / 2 + G * 85 / 100)); C tick
p=$(C status | cut -d" " -f3); check "about 85 % counted while on backup" test "$p" -ge 84 -a "$p" -le 85
check "80 % warning" grep -q "autonote Varanetið: 80 %" $T_DIR/acts
check "80 % ntfy" grep -q "notify Varanet 80 %" $T_DIR/acts
setb $((G / 2 + G * 96 / 100)); C tick; check "95 % warning" grep -q "autonote Varanetið: 95 %" $T_DIR/acts
eq "$(grep -c 'autonote Varanetið: 80' $T_DIR/acts)" 1 "80 % said only once"
setb $((G / 2 + G * 101 / 100)); C tick
check "100 %: block flag" test -f $T_DIR/run/backup-capped
check "100 %: leaves the backup" grep -q "wifi-net disconnect" $T_DIR/acts
check "100 %: on-backup cleared" test ! -f $T_DIR/run/on-backup
check "100 %: counter persisted" test "$(cat $T_DIR/etc/backup-usage)" -ge $G
# counters reset by a driver reload: no negative delta
setb 1000; C tick; check "driver reload: counter never decreases" test "$(cat $T_DIR/run/fb/backupcap.cur 2>/dev/null || cat $T_DIR/etc/backup-usage)" -ge $G
C reset; check "reset: block lifted" test ! -f $T_DIR/run/backup-capped; eq "$(cat $T_DIR/etc/backup-usage)" 0 "reset: counter 0"
check "failover honours the block" grep -q "backup-capped" "$ROOT/rootfs/etc/failover.sh"
check "default cap is 20 GB" grep -q "capgb=20" "$ROOT/rootfs/etc/fb/backupcap.sh"
t_done

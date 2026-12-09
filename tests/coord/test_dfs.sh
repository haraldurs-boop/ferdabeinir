#!/bin/sh
# dfs.sh: radar-channel uplink -> same SSID on a non-DFS channel, else backup network, else uplink only.
ROOT=${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}; export ROOT
. "$ROOT/tests/lib/t.sh"
t_setup
D() { sh "$ROOT/rootfs/etc/fb/dfs.sh" plan "$1" "$2"; }
T=$(printf '\t')
scan() { printf '%s\n' "$@" > $T_DIR/run/wifi-scan.all; }
scan "-60${T}Hotel-Net${T}psk${T}1${T}5500" "-70${T}Hotel-Net${T}psk${T}1${T}2437" "-75${T}Cafe${T}open${T}1${T}2412"
eq "$(D 5180 Hotel-Net)" ok "non-DFS uplink: nothing to do"
eq "$(D 2437 Hotel-Net)" ok "2.4 GHz uplink: nothing to do"
eq "$(D 5500 Hotel-Net)" "rejoin-nondfs 2437" "DFS uplink, same SSID on 2.4 GHz -> rejoin there"
scan "-60${T}Hotel-Net${T}psk${T}1${T}5500" "-62${T}Hotel-Net${T}psk${T}1${T}5600" "-70${T}My-Phone${T}psk${T}1${T}2462"
echo My-Phone > $T_DIR/etc/backup-ssid
eq "$(D 5500 Hotel-Net)" "backup My-Phone" "DFS only, backup in range -> backup"
rm -f $T_DIR/etc/backup-ssid
eq "$(D 5500 Hotel-Net)" uplink-only "DFS only, no backup -> uplink only"
scan "-60${T}Hotel\x20Net${T}psk${T}1${T}5500" "-61${T}Hotel\x20Net${T}psk${T}1${T}5745"
eq "$(D 5500 'Hotel Net')" "rejoin-nondfs 5745" "encoded SSID decoded; 5745 is non-DFS"
scan "-60${T}\$(touch $T_DIR/pwn)${T}psk${T}1${T}2412"
D 5500 x >/dev/null; check "hostile SSID in scan executes nothing" test ! -e $T_DIR/pwn
# act: rejoin path drives wpa_cli and raises NET_AP_DFS
mkdir -p $T_DIR/etc/fb; export FB_SCRIPTS=$T_DIR/etc
cp "$ROOT/rootfs/etc/fb/dfs.sh" "$ROOT/rootfs/etc/fb/lib.sh" $T_DIR/etc/fb/
printf '#!/bin/sh\necho "incident $*" >> %s/acts\n' $T_DIR > $T_DIR/etc/fb/incident.sh
printf '#!/bin/sh\necho "note $*" >> %s/acts\n' $T_DIR > $T_DIR/etc/autonote.sh
printf '#!/bin/sh\necho "wifi-net $*" >> %s/acts\n' $T_DIR > $T_DIR/etc/wifi-net.sh
scan "-60${T}Hotel-Net${T}psk${T}1${T}5500" "-70${T}Hotel-Net${T}psk${T}1${T}2437"
sh $T_DIR/etc/fb/dfs.sh act 5500 Hotel-Net
check "rejoin: freq_list without DFS set" grep -q "set_network 0 freq_list 2412 .* 5825" $MOCK/wpa_cli.log
check "rejoin: reassociate" grep -q "reassociate" $MOCK/wpa_cli.log
check "incident NET_AP_DFS" grep -q "incident raise NET_AP_DFS" $T_DIR/acts
check "freq_list has no DFS channel" sh -c "! grep -E 'freq_list.* (52[6-9]0|5[3-6][0-9]0|57[0-2]0)' $MOCK/wpa_cli.log"
: > $T_DIR/acts; echo My-Phone > $T_DIR/etc/backup-ssid; scan "-60${T}Hotel-Net${T}psk${T}1${T}5500" "-70${T}My-Phone${T}psk${T}1${T}2462"
sh $T_DIR/etc/fb/dfs.sh act 5500 Hotel-Net
check "backup: connects to the backup network" grep -q "wifi-net connect" $T_DIR/acts
eq "$(cat $T_DIR/run/wifi-req.ssid)" My-Phone "backup: requested SSID"
check "backup: on-backup marker" test -s $T_DIR/run/on-backup
t_done

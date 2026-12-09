#!/bin/sh
# netid.sh: open saved networks known by fingerprint (gateway MAC, DHCP server, AP vendor, portal host).
ROOT=${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}; export ROOT
. "$ROOT/tests/lib/t.sh"
t_setup; mkdir -p $T_DIR/etc/fb; export FB_SCRIPTS=$T_DIR/etc
cp "$ROOT/rootfs/etc/fb/netid.sh" "$ROOT/rootfs/etc/fb/lib.sh" $T_DIR/etc/fb/
printf '#!/bin/sh\necho "note $*" >> %s/acts\n' $T_DIR > $T_DIR/etc/autonote.sh
printf '#!/bin/sh\necho "ev $*" >> %s/acts\n' $T_DIR > $T_DIR/etc/ev.sh
N() { sh $T_DIR/etc/fb/netid.sh "$@"; }
real() { echo "Connected to aa:bb:cc:11:22:33 (on wlan0)" > $MOCK/iw-link; echo "default via 10.0.0.1 dev wlan0" > $MOCK/route
         echo "10.0.0.1 dev wlan0 lladdr 00:11:22:33:44:55 REACHABLE" > $MOCK/neigh; echo 10.0.0.1 > $T_DIR/run/dhcp-server; }
evil() { echo "Connected to de:ad:be:ef:00:01 (on wlan0)" > $MOCK/iw-link; echo "default via 192.168.1.1 dev wlan0" > $MOCK/route
         echo "192.168.1.1 dev wlan0 lladdr de:ad:be:ef:00:99 REACHABLE" > $MOCK/neigh; echo 192.168.1.1 > $T_DIR/run/dhcp-server; }
real
eq "$(N verdict Hotel-Guest)" learn "first time: learn"
N learn Hotel-Guest
eq "$(N verdict Hotel-Guest)" match "same gateway: match"
echo "Connected to aa:bb:cc:99:99:99 (on wlan0)" > $MOCK/iw-link
eq "$(N verdict Hotel-Guest)" match "other access point, same gateway (big hotel): match"
evil
eq "$(N verdict Hotel-Guest)" mismatch "same name, other gateway and DHCP server: mismatch"
# a second real gateway (VRRP pair) learned while the owner chose it
echo "10.0.0.1 dev wlan0 lladdr 00:11:22:33:44:56 REACHABLE" > $MOCK/neigh; real; echo "10.0.0.1 dev wlan0 lladdr 00:11:22:33:44:56 REACHABLE" > $MOCK/neigh
eq "$(N verdict Hotel-Guest)" match "DHCP server still matches with a new gateway MAC"
# auto: open network, automatic join by the evil twin -> disabled + disconnect + note once
evil; printf 'id=3\nssid=Hotel-Guest\nkey_mgmt=NONE\nwpa_state=COMPLETED\n' > $MOCK/wpa-status; echo Hotel-Guest > $T_DIR/run/uplink-ssid
N auto
check "mismatch: network disabled" grep -q "disable_network 3" $MOCK/wpa_cli.log
check "mismatch: disconnected" grep -q "disconnect" $MOCK/wpa_cli.log
check "mismatch: owner told" grep -q "note Opið net" $T_DIR/acts
N auto; eq "$(grep -c 'note Opið net' $T_DIR/acts)" 1 "told only once per block"
# chosen on the screen: trusted and learned even if different
: > $T_DIR/run/netid-trust; rm -f $MOCK/wpa_cli.log; N auto
check "chosen on screen: no disable" sh -c "! grep -q disable_network $MOCK/wpa_cli.log 2>/dev/null"
eq "$(N verdict Hotel-Guest)" match "chosen network learned"
# WPA network: not checked at all
printf 'id=1\nssid=Home\nkey_mgmt=WPA2-PSK\n' > $MOCK/wpa-status; rm -f $MOCK/wpa_cli.log; N auto
check "WPA network ignored" sh -c "! grep -q disable_network $MOCK/wpa_cli.log 2>/dev/null"
# hostile SSID: stored safely, nothing executed
printf 'id=4\nssid=x\nkey_mgmt=NONE\n' > $MOCK/wpa-status; printf '%s\n' '$(touch '"$T_DIR"'/pwn)`touch '"$T_DIR"'/pwn2`' > $T_DIR/run/uplink-ssid
N auto; check "hostile SSID executes nothing" test ! -e $T_DIR/pwn -a ! -e $T_DIR/pwn2
t_done

#!/bin/sh
# state.sh: one round per scenario (FB_STATE_ONCE=1) against a fake /run, /sys and mock ip/pidof.
ROOT=${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}; export ROOT
. "$ROOT/tests/lib/t.sh"
run_state() { FB_STATE_ONCE=1 sh "$ROOT/rootfs/etc/fb/state.sh" 2>"$T_DIR/err"; }
J() { json_get "$FB_PREFIX/run/fb/state.json" "$1"; }
base_ok() {   # associated, address, fresh ok probe, Ferdanet on air
  t_setup; t_uptime 500
  echo up > $T_DIR/sys/class/net/wlan0/operstate; echo up > $T_DIR/sys/class/net/ap0/operstate
  echo 10.1.2.3/24 > $MOCK/ip-wlan0; printf 'hostapd\ndnsmasq\n' > $MOCK/running
  echo "Hotel-Net" > $T_DIR/run/uplink-ssid
  echo "7|1765000000|ok|500" > $T_DIR/run/netsample.txt
  echo "ok|10:00|" > $T_DIR/run/netstate.txt
  echo "dot" > $T_DIR/run/dns-mode; echo "off|" > $T_DIR/run/vpn-status.txt
}
base_ok; run_state
check "state.json is valid JSON" json_valid "$FB_PREFIX/run/fb/state.json"
eq "$(J state)" ONLINE_DIRECT "ok -> ONLINE_DIRECT"
eq "$(J ap0.client_net_ok)" 1 "client_net_ok when AP+dnsmasq up"
eq "$(J updated_uptime_s)" 500 "updated_uptime_s from /proc/uptime"
check "env file has UP=OK" grep -qx "UP=OK" "$FB_PREFIX/run/fb-state.env"
t_teardown

base_ok; echo "on|" > $T_DIR/run/vpn-status.txt; run_state; eq "$(J state)" ONLINE_VPN "vpn on -> ONLINE_VPN"; t_teardown
base_ok; echo "net" > $T_DIR/run/dns-mode; run_state; eq "$(J state)" DNS_BLOCKED "dns fallback -> DNS_BLOCKED"; eq "$(J dns.mode)" dhcp_fallback "dns.mode named dhcp_fallback"; t_teardown
base_ok; echo "portal|10:00|HTTP 302" > $T_DIR/run/netstate.txt; run_state; eq "$(J state)" CAPTIVE_PORTAL "portal -> CAPTIVE_PORTAL"; t_teardown
base_ok; echo "noinet|10:00|gátt svarar" > $T_DIR/run/netstate.txt; run_state; eq "$(J state)" DEGRADED "noinet -> DEGRADED"; t_teardown
base_ok; echo "nolink|10:00|x" > $T_DIR/run/netstate.txt; run_state; eq "$(J detail)" NO_INTERNET "associated+IP but probe says nolink -> NO_INTERNET (not 'not connected')"; t_teardown
base_ok; : > $T_DIR/run/flight; run_state; eq "$(J state)" OFFLINE "flight -> OFFLINE"; eq "$(J detail)" FLIGHT "detail FLIGHT"; t_teardown
base_ok; : > $T_DIR/run/flight; : > $T_DIR/run/flight-internal; run_state; eq "$(J state)" RECOVERING "internal restart -> RECOVERING"; t_teardown
base_ok; : > $T_DIR/run/uplink-paused; run_state; eq "$(J detail)" PAUSED "paused"; t_teardown
base_ok; echo down > $T_DIR/sys/class/net/wlan0/operstate; run_state; eq "$(J detail)" NO_LINK "link down -> NO_LINK"; eq "$(J state)" OFFLINE "NO_LINK -> OFFLINE"; t_teardown
base_ok; : > $MOCK/ip-wlan0; run_state; eq "$(J detail)" NO_IP "no address -> NO_IP"; t_teardown
base_ok; echo "7|1765000000|ok|400" > $T_DIR/run/netsample.txt; run_state; eq "$(J detail)" CHECKING "probe older than the link -> CHECKING"; eq "$(J state)" CONNECTING "CHECKING -> CONNECTING"; t_teardown
base_ok; echo "busy|Tengist við X" > $T_DIR/run/wifi-state.txt; run_state; eq "$(J detail)" ASSOCIATING "connect in progress -> ASSOCIATING"; t_teardown
base_ok; printf 'hostapd\n' > $MOCK/running; run_state; eq "$(J ap0.client_net_ok)" 0 "no dnsmasq -> client_net_ok 0"; t_teardown
base_ok; echo down > $T_DIR/sys/class/net/ap0/operstate; run_state; eq "$(J health.status)" ap_down "AP down while online -> health ap_down"; t_teardown
# hostile SSID: quotes, backslashes, command substitution, newline -> valid JSON, nothing executed
base_ok; printf '%s\n' 'Evil"\$(touch '"$T_DIR"'/pwned)`touch '"$T_DIR"'/pwned2`\x' > $T_DIR/run/uplink-ssid
run_state; check "hostile SSID keeps JSON valid" json_valid "$FB_PREFIX/run/fb/state.json"
check "hostile SSID executed nothing" test ! -e "$T_DIR/pwned" -a ! -e "$T_DIR/pwned2"
t_teardown
# wall clock irrelevant: timestamps come only from the uptime file
base_ok; t_uptime 123456; echo "7|1|ok|123456" > $T_DIR/run/netsample.txt; run_state; eq "$(J updated_uptime_s)" 123456 "monotonic timestamps"
# single writer (Neon 8 Dec): a second state.sh exits at once while the first holds the writer lock
t_teardown; base_ok
sh "$ROOT/rootfs/etc/fb/state.sh" 2>/dev/null & w1=$!
sleep 1
( sh "$ROOT/rootfs/etc/fb/state.sh" 2>"$T_DIR/err2"; echo "rc=$?" > "$T_DIR/second" ) & w2=$!
sleep 2
check "second state.sh exited at once" grep -q "rc=0" "$T_DIR/second"
check "second state.sh says another writer holds the lock" grep -q "another writer" "$T_DIR/err2"
kill $w1 2>/dev/null; kill $w2 2>/dev/null; wait $w1 2>/dev/null
t_done

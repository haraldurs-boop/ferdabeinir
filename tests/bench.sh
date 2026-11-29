#!/bin/sh
# Ferðabeinir test bench (29 Nov). Run on the laptop after every deploy: sh m1/tests/bench.sh
# Local lint first, then read-only checks and harmless self-tests on the phone over USB ssh.
# Written after a field trip broke on bugs these tests catch: a bad config line (wifi-net), loop scripts running
# old code for 15 h, a reboot that did nothing. Prints PASS/FAIL per test; exit 1 if any failed.
M=$(cd "$(dirname "$0")/.." && pwd); R=$M/rootfs
S="ssh -i $M/keys/u2_ed25519 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o BatchMode=yes -o ConnectTimeout=8 root@172.16.42.1"
fail=0; ok() { echo "PASS  $1"; }; bad() { echo "FAIL  $1${2:+: $2}"; fail=1; }

# --- local lint
for f in $R/init $R/etc/*.sh; do sh -n "$f" 2>/dev/null || bad "syntax ${f#$R/}"; done; ok "syntax of all scripts checked"
# printf formats in single quotes must not contain \" (that is how the bgscan bug happened)
h=$(grep -n "printf '[^']*\\\\\"" $R/etc/*.sh | head -3); [ -z "$h" ] && ok "no \\\" inside single-quoted printf" || bad "\\\" in printf" "$h"
# kill patterns must not be loose pkill -f (they killed our own sessions)
h=$(grep -n "pkill -f" $R/etc/*.sh | head -3); [ -z "$h" ] && ok "no pkill -f" || bad "pkill -f" "$h"

# --- on the phone
$S true </dev/null 2>/dev/null || { bad "phone reachable over USB"; exit 1; }
r=$($S 'sh /etc/wifi-net.sh selftest' </dev/null 2>&1); [ "$r" = "selftest ok" ] && ok "new-network config blocks parse (psk, open, 802.1X)" || bad "wifi-net selftest" "$r"
$S 'sh /etc/wpa-check.sh /etc/wpa_supplicant/wpa_supplicant.conf' </dev/null >/dev/null && ok "live Wi-Fi config parses" || bad "live Wi-Fi config"
# loops run the version on disk (start time after the file's mtime)
r=$($S 'B=/bin/busybox; [ "$($B cut -d. -f1 /proc/uptime)" -lt 300 ] && exit 0; bt=$(($($B date +%s) - $($B cut -d. -f1 /proc/uptime))); hz=100
  for n in keepalive ids status wifiwatch failover dnsvakt storage powersave charge-ctl battery-guard; do
    p=$($B ps -o pid,args | $B awk -v n=$n '"'"'$2 == "/bin/sh" && $3 == "/etc/" n ".sh" && NF == 3 {print $1; exit}'"'"')
    [ -z "$p" ] && { echo "$n:notrunning"; continue; }
    st=$(( bt + $($B cut -d" " -f22 /proc/$p/stat) / hz )); mt=$($B stat -c %Y /etc/$n.sh)
    [ $mt -gt $st ] && echo "$n:stale"
  done' </dev/null 2>&1); [ -z "$r" ] && ok "all loop scripts running their current version" || bad "loops" "$r"
r=$($S 'for c in "Brekkuhjalli:Brekkuhjalla" "Hotel-Gestir:Hotel-Gesti" "Cafe Central:Cafe Central" "Hafnarfjörður:Hafnarfjörð"; do i=${c%%:*}; w=${c#*:}; [ "$(sh /etc/fall.sh acc "$i")" = "$w" ] || echo "$i"; done' </dev/null); [ -z "$r" ] && ok "Icelandic case of network names" || bad "fall.sh" "$r"
r=$($S 'B=/bin/busybox; $B nslookup wikipedia.org 127.0.0.1 2>&1 | $B grep -c "^Address.*[1-9]"' </dev/null); [ "${r:-0}" -ge 1 ] && ok "DNS answers ($($S 'cat /run/dns-mode' </dev/null))" || bad "DNS"
r=$($S '/usr/sbin/nettest | grep "^tcp443|"' </dev/null); case "$r" in *"|ok|"*) ok "nettest runs (443 open)";; *) bad "nettest" "$r";; esac
# the VPN guard must come before the rule that lets Ferdanet out to the uplink (device pauses may come first)
r=$($S 'I=/usr/sbin/iptables; $I -S FORWARD | awk "/-j vpnguard/ {g=NR} /-i ap0 -o wlan0 -j ACCEPT/ {a=NR} END {print (g && a && g < a) ? \"ok\" : \"order\"}"; $I -t nat -S PREROUTING | grep -c fndns; $I -t nat -S POSTROUTING | grep -c "o wlan0 -j MASQ"' </dev/null | tr '\n' ' ')
case "$r" in "ok 1 1 ") ok "firewall: VPN guard before uplink, DNS redirect, NAT";; *) bad "firewall" "$r";; esac
r=$($S 'cut -f2 /etc/fn-ctl 2>/dev/null | grep -c pause' </dev/null); [ "${r:-0}" = 0 ] && ok "no Ferdanet device paused" || echo "NOTE  $r Ferdanet device(s) paused (fn-ctl)"
r=$($S 'a=$(/usr/sbin/iw dev ap0 info 2>/dev/null | awk "/channel/{print \$2}"); s=$(/usr/sbin/iw dev wlan0 info 2>/dev/null | awk "/channel/{print \$2}"); echo "$a $s"' </dev/null)
set -- $r; [ -n "$1" ] && { [ -z "$2" ] || [ "$1" = "$2" ]; } && ok "Ferdanet up (channel $1, uplink ${2:-none})" || bad "Ferdanet channel" "$r"
r=$($S 'sh /etc/wifi-net.sh scan >/dev/null 2>&1; cat /run/wifi-state.txt' </dev/null); case "$r" in "ok|Skönnun lokið: "*) ok "scan finds networks (${r#*: })";; *) bad "scan" "$r";; esac
r=$($S 'sh /etc/selfcheck.sh quiet' </dev/null); case "$r" in *"allt í lagi"*) ok "self-test: $r";; *) bad "self-test" "$r";; esac
[ $fail = 0 ] && echo "== all tests passed" || echo "== SOME TESTS FAILED"
exit $fail

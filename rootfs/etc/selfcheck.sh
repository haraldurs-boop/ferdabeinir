#!/bin/sh
# Self-test (28 Nov): run 3 min after boot (init) and after an update. Each check prints "ok|text" or
# "fail|text" to /run/selfcheck.txt; one line goes to the event log. Usage: selfcheck.sh [quiet]
B=/bin/busybox
. /etc/hw.sh
OUT=/run/selfcheck.txt; : > $OUT.tmp
c() { if eval "$2" >/dev/null 2>&1; then echo "ok|$1" >> $OUT.tmp; else echo "fail|$1" >> $OUT.tmp; fi; }
run() { $B ps | $B grep -q "$1"; }
c "Ferdanet í loftinu" '$B grep -q AP-ENABLED /var/log/hostapd.log && [ "$($B cat /sys/class/net/ap0/operstate)" = up ]'
if /usr/sbin/iw dev wlan0 link 2>/dev/null | $B grep -q freq; then
  sf=$(/usr/sbin/iw dev wlan0 link | $B awk '/freq:/{print int($2)}'); af=$(/usr/sbin/iw dev ap0 info 2>/dev/null | $B awk '/channel/{gsub(/\(/, "", $3); print int($3)}')
  c "Ferdanet á sömu rás og ytra netið" '[ "$sf" = "$af" ]'
  c "Nafnaþjónn svarar" '$B nslookup cp.cloudflare.com 127.0.0.1 | $B grep -q "Address.*[1-9]"'
  c "Internet svarar" '$B grep -q "^ok\|^portal" /run/netstate.txt'
fi
c "Auglýsingavörn lokar" '$B nslookup doubleclick.net 127.0.0.1 | $B grep -q "0\.0\.0\.0"'
c "DHCP fyrir Ferdanet" '$B netstat -lnu 2>/dev/null | $B grep -q ":67 "'
c "Nafnaþjónn (dnsmasq)" '$B pidof dnsmasq'
c "Eldveggur" '/usr/sbin/iptables -S INPUT | $B grep -q "FB_IN"'
[ "$KMAIN" = 1 ] && c "Forgangsröðun (CAKE)" '/usr/sbin/tc qdisc show dev ap0 | $B grep -q cake'
c "Skjár (fbtext)" '$B pidof fbtext'
c "Vefsíða" '$B pidof webvakt'
c "Vaktir (staða, tengivakt, Wi-Fi, hleðsla, rafhlaða)" 'run "[/]etc/status.sh" && run "[/]etc/keepalive.sh" && run "[/]etc/wifiwatch.sh" && run "[/]etc/charge-ctl.sh" && run "[/]etc/battery-guard.sh"'
[ "$KMAIN" = 1 ] && c "Vaktari (endurræsir ef kjarninn frýs)" '[ "$($B cat /sys/class/watchdog/watchdog0/state 2>/dev/null)" = active ]'
c "Klukka rétt (tímaþjónn eða vefþjónar)" '[ -s /run/clock-src ] && [ "$($B cat /run/clock-src)" != none ]'
c "Geymsla undir 90 %" '[ "$(df / | $B awk "NR==2{print int(\$5)}")" -lt 90 ]'
$B mv $OUT.tmp $OUT
n=$($B grep -c . $OUT); bad=$($B grep '^fail|' $OUT | $B cut -d'|' -f2 | $B tr '\n' ',' | $B sed 's/,$//; s/,/, /g; s/  */ /g')
if [ -z "$bad" ]; then msg="Sjálfsprófun: allt í lagi ($n atriði)"; else msg="Sjálfsprófun: í ólagi: $bad"; fi
[ "$1" = quiet ] || /bin/sh /etc/ev.sh "$msg"
echo "$msg"

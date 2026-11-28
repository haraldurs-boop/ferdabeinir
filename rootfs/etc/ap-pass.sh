#!/bin/sh
# New Ferdanet password from the screen (28 Nov, F4): /run/ap-newpass (600) -> the AP template, then hostapd
# reloads (SIGHUP) on the same channel. Every device on Ferdanet has to join again with the new password.
B=/bin/busybox
T=/etc/hostapd/hostapd-ap.conf
st() { echo "$1|$2" > /run/wifi-state.txt; }
P=$($B cat /run/ap-newpass 2>/dev/null); rm -f /run/ap-newpass
n=${#P}
if [ $n -lt 8 ] || [ $n -gt 63 ]; then st fail "Lykilorð þarf 8 til 63 stafi"; exit 1; fi
# WPA2 allows printable ASCII only (no Icelandic letters); no tab or newline
if echo "$P" | $B grep -q '[^ -~]'; then st fail "Aðeins enskir stafir, tölur og tákn (ekki á, ð, þ...)"; exit 1; fi
cp -p $T /etc/hostapd/hostapd-ap.conf.prev
PW="$P" $B awk 'BEGIN { p = ENVIRON["PW"] } /^wpa_passphrase=/ { print "wpa_passphrase=" p; next } { print }' $T > $T.tmp && chmod 600 $T.tmp && $B mv $T.tmp $T
unset P
# a full Wi-Fi restart (not a hostapd reload: see ap-restart.sh); wifi-sta.sh writes the AP config from the template
( /bin/sh /etc/ap-restart.sh ) </dev/null >/dev/null 2>&1 &
st done "Nýtt lykilorð virkt. Tengdu tækin aftur (QR-kóðinn er uppfærður)"
/bin/sh /etc/ev.sh "Ferdanet: nýtt lykilorð sett (tækin þurfa að tengjast aftur)"

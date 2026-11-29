#!/bin/sh
# Encrypted DNS (29 Nov): keeps /usr/sbin/dotfwd (DNS over TLS, 127.0.0.1:5053) running and points dnsmasq
# at it while it works; falls back to plain 1.1.1.1/8.8.8.8 when it does not (port 853 blocked, clock wrong,
# no internet yet). dnsmasq reads /run/dns-servers.conf (servers-file) again on SIGHUP.
# Login pages are not affected: captive mode runs dnsmasq with the network's own DNS (captive.sh).
# /run/dns-mode: "dot" or "plain" (shown under Netöryggi). Loop every 30 s, from init.
B=/bin/busybox; F=/run/dns-servers.conf
plain() { printf 'server=1.1.1.1\nserver=8.8.8.8\n'; }
[ -s $F ] || plain > $F
while :; do
  if [ ! -f /etc/dns-plain ] && ! $B pidof dotfwd >/dev/null; then
    ( setsid /usr/sbin/dotfwd ) </dev/null >/var/log/dotfwd.log 2>&1 &
    $B sleep 8
  fi
  set -- $($B cat /run/dot-status 2>/dev/null)
  # 29 Nov: the TLS connection was made but the certificate was false (not the clock: it is checked):
  # the network is reading or faking encrypted traffic. Árásarvakt alert (VPN comes on in "untrusted" mode).
  # 29 Nov review: only a fresh result (<2 min) counts, and while it lasts the alert is renewed every 10 min so
  # the VPN ("untrusted" mode) stays on; the first alert per network also goes on the strip
  if [ "$1" = badcert ] && [ $(($($B date +%s) - ${2:-0})) -lt 120 ] && [ ! -f /run/captive ] && [ "$($B cat /run/clock-src 2>/dev/null)" != none ]; then
    ss=$($B cat /run/uplink-ssid 2>/dev/null); last=$($B cat /run/tls-last 2>/dev/null); last=${last:-0}
    [ $(($($B date +%s) - last)) -ge 600 ] && { $B date +%s > /run/tls-last; echo "$($B date +%s) $($B date -u +%H:%M) TLS netið framvísar fölsuðu skírteini" >> /run/ids.alerts; ( /bin/sh /etc/vpn-auto.sh apply ) </dev/null >/dev/null 2>&1 & }
    if ! $B grep -qxF -e "$ss" /run/tls-told 2>/dev/null; then
      echo "$ss" >> /run/tls-told
      /bin/sh /etc/autonote.sh "Árásarvakt: netið reynir að lesa dulkóðaða umferð (falsað skírteini). Notaðu VPN"
    fi
  fi
  if [ ! -f /etc/dns-plain ] && [ "$1" = ok ] && [ $(($($B date +%s) - ${2:-0})) -lt 400 ]; then want=dot; else want=plain; fi
  if [ "$want" != "$($B cat /run/dns-mode 2>/dev/null)" ]; then
    if [ $want = dot ]; then echo 'server=127.0.0.1#5053' > $F.tmp; else plain > $F.tmp; fi
    $B mv $F.tmp $F; echo $want > /run/dns-mode
    p=$($B cat /run/dnsmasq.pid 2>/dev/null); [ -n "$p" ] && kill -HUP "$p" 2>/dev/null
  fi
  $B sleep 30
done

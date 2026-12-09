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
    ( setsid /usr/sbin/dotfwd ) </dev/null >>/var/log/dotfwd.log 2>&1 &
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
  # 3 Dec (pre-trip audit, Neon: "High" abroad): some hotel/airport networks block ALL outside DNS (53 and 853), only
  # their own resolver answers. Then plain 1.1.1.1/8.8.8.8 fails too and Ferdanet's devices had no names while the
  # screen said ok. Third step "net": the network's own DHCP resolvers (/etc/resolv.conf), only after 2 failed probes
  # in a row, re-checked every round (back to plain/dot as soon as 1.1.1.1 or 8.8.8.8 answers). Not in captive mode
  # (captive.sh handles that) and never with strict VPN on (strict must not use the hotel's DNS).
  if [ $want = plain ] && [ ! -f /run/captive ] && [ -s /run/uplink-ssid ] && \
     ! { [ -f /etc/vpn-strict ] && [ -f /etc/vpn-on ]; }; then
    if $B timeout 5 $B nslookup -type=a cloudflare.com 1.1.1.1 >/dev/null 2>&1 || \
       $B timeout 5 $B nslookup -type=a google.com 8.8.8.8 >/dev/null 2>&1; then pubfail=0
    else pubfail=$((${pubfail:-0}+1)); fi
    netns=$($B sed -n 's/^nameserver \([0-9.]*\)$/\1/p' /etc/resolv.conf 2>/dev/null | $B grep -vE '^(127\.|0\.)' | $B head -3)
    if [ ${pubfail:-0} -ge 2 ] && [ -n "$netns" ]; then
      for d in $netns; do $B timeout 5 $B nslookup -type=a cloudflare.com "$d" >/dev/null 2>&1 && { want=net; break; }; done
    fi
  else pubfail=0; fi
  if [ "$want" != "$($B cat /run/dns-mode 2>/dev/null)" ] || { [ $want = net ] && [ "$netns" != "$($B cat /run/dns-net 2>/dev/null)" ]; }; then
    if [ $want = dot ]; then echo 'server=127.0.0.1#5053' > $F.tmp
    elif [ $want = net ]; then for d in $netns; do echo "server=$d"; done > $F.tmp; echo "$netns" > /run/dns-net
      /bin/sh /etc/ev.sh "DNS: netið lokar á ytri nafnaþjóna, nota nafnaþjón netsins"
      /bin/sh /etc/fb/incident.sh raise NET_DNS_BLOCKED "Netið lokar á 1.1.1.1/8.8.8.8 (53/853); nota DHCP-nafnaþjón" "ssid=$($B cat /run/uplink-ssid 2>/dev/null)" >/dev/null 2>&1
    else plain > $F.tmp; fi
    $B mv $F.tmp $F; echo $want > /run/dns-mode
    p=$($B cat /run/dnsmasq.pid 2>/dev/null); [ -n "$p" ] && kill -HUP "$p" 2>/dev/null
  fi
  $B sleep 30
done

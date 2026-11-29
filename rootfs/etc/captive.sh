#!/bin/sh
# Captive-portal mode: DNS blocklist off and the uplink network's own DNS, so hotel/flight login pages resolve.
#   on      by hand (button): for 60 s, or until "off"
#   portal  automatic, started by keepalive.sh when a login page is detected: stays on until the
#           probe answers 204 again (login done; then 30 s more so the page can finish), at most 15 min
B=/bin/busybox
export PATH=/bin:/sbin:/usr/sbin
restart_dns() {
  for p in $($B ps | $B awk '/dnsmasq -k/ && !/awk/ {print $1}'); do kill $p 2>/dev/null; done
  $B sleep 2
  (setsid /usr/sbin/dnsmasq -k -C "$1" </dev/null >/dev/null 2>&1 &)
}
find_portal_url() {   # where the login page lives: redirect, meta refresh or the first link of the page
  rm -f /run/portal-url.txt
  $B timeout 15 $B wget -S -T 8 -O /run/portal.html http://cp.cloudflare.com/generate_204 > /run/portal.hdr 2>&1
  u=$($B sed -n 's/^ *[Ll]ocation: *//p' /run/portal.hdr | $B head -n 1)
  [ -n "$u" ] || u=$($B tr -d '\r\n' < /run/portal.html 2>/dev/null | $B grep -oiE 'url=[^"'"'"' >;]+|location(\.href)? *= *["'"'"'][^"'"'"']+|href=["'"'"']https?://[^"'"'"']+' | $B head -n 1 \
                    | $B sed -E 's/^(url=|location(\.href)? *= *["'"'"']|href=["'"'"'])//I')
  u=$(echo "$u" | $B tr -cd 'A-Za-z0-9:/._?=&%~+#@-' | $B cut -c1-200)
  case "$u" in http://*|https://*) echo "$u" > /run/portal-url.txt ;; esac
  rm -f /run/portal.html /run/portal.hdr
}
kick_clients() {   # restart the access point so connected devices reconnect and re-check the network
  $B pidof hostapd >/dev/null || return 0
  kill $($B pidof hostapd) 2>/dev/null; $B sleep 2
  setsid /usr/sbin/hostapd /run/hostapd-ap.conf </dev/null >/var/log/hostapd.log 2>&1 &
  $B sleep 6
  /usr/sbin/iw dev ap0 set power_save off 2>/dev/null
  echo "CAPTIVE kicked clients" > /dev/kmsg
}
case "$1" in
  on|portal)
    # no blocklist, and the uplink network's own DNS (from DHCP, /etc/resolv.conf), so hotel/inflight
    # portal names that only exist inside that network resolve; 1.1.1.1 only if the network gave none
    $B grep -vE '^(addn-hosts|server|servers-file)=|^no-resolv$' /etc/dnsmasq-ap.conf > /run/dnsmasq-captive.conf
    echo "no-resolv" >> /run/dnsmasq-captive.conf
    ns=$($B awk '/^nameserver /{print $2}' /etc/resolv.conf 2>/dev/null)
    [ -z "$ns" ] && ns=1.1.1.1
    for d in $ns; do echo "server=$d" >> /run/dnsmasq-captive.conf; done
    : > /run/captive; /bin/sh /etc/vpnguard.sh apply
    /bin/sh /etc/vpn.sh pause     # the login page needs the plain local network
    restart_dns /run/dnsmasq-captive.conf
    for p in $($B ps | $B awk '/captive.sh (auto|wait)/ && !/awk/ {print $1}'); do kill $p 2>/dev/null; done
    if [ "$1" = portal ]; then
      ( /bin/sh /etc/captive.sh wait ) </dev/null >/dev/null 2>&1 &
      echo "CAPTIVE portal" > /dev/kmsg
      find_portal_url
      u=$($B cat /run/portal-url.txt 2>/dev/null)
      /bin/sh /etc/ev.sh "Innskráningarhamur: kveikt sjálfkrafa. Opnaðu ${u:-neverssl.com} í tæki á Ferdanet (farsímagögn af) til að skrá þig inn"
      # devices that joined before the login page was found have already decided the Wi-Fi has no
      # internet and use mobile data; a short AP restart makes them reconnect and check again, and
      # then Android/iOS show "Sign in to network" themselves
      [ "$2" = early ] || kick_clients
    else
      ( /bin/sh /etc/captive.sh auto ) </dev/null >/dev/null 2>&1 &
      echo "CAPTIVE on" > /dev/kmsg; /bin/sh /etc/ev.sh "Innskráningarhamur: kveikt, auglýsingavörn af og DNS netsins notað í 60 s"
    fi ;;
  off)
    rm -f /run/captive; /bin/sh /etc/vpnguard.sh apply
    restart_dns /etc/dnsmasq-ap.conf
    /bin/sh /etc/vpn.sh resume
    rm -f /run/portal-url.txt
    echo "CAPTIVE off" > /dev/kmsg; [ "$2" = quiet ] || /bin/sh /etc/ev.sh "Innskráningarhamur: lokið, auglýsingavörn virk á ný" ;;
  auto)
    $B sleep 60
    [ -f /run/captive ] && /bin/sh /etc/captive.sh off ;;
  wait)
    t=0
    while [ $t -lt 900 ] && [ -f /run/captive ]; do
      $B sleep 15; t=$((t + 15))
      code=$($B wget -S -q -T 6 -O /dev/null http://cp.cloudflare.com/generate_204 2>&1 | $B awk '/HTTP\//{print $2; exit}')
      if [ "$code" = 204 ]; then $B sleep 30; break; fi
    done
    [ $t -ge 900 ] && /bin/sh /etc/ev.sh "Innskráningarhamur: engin innskráning á 15 mín., slekk á honum"
    [ -f /run/captive ] && /bin/sh /etc/captive.sh off ;;
esac

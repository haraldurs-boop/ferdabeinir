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
  # 29 Nov: the network may say it directly (DHCP option 114 -> RFC 8908 JSON with "user-portal-url")
  if [ -s /run/portal-api.txt ]; then
    u=$($B timeout 12 $B wget -q -T 8 -O - "$($B cat /run/portal-api.txt)" 2>/dev/null | $B tr -d '\r\n' | $B sed -n 's/.*"user-portal-url" *: *"\([^"]*\)".*/\1/p' | $B tr -cd 'A-Za-z0-9:/._?=&%~+#@-' | $B cut -c1-200)
    case "$u" in http://*|https://*) echo "$u" > /run/portal-url.txt; return 0 ;; esac
  fi
  $B timeout 15 $B wget -S -T 8 -O /run/portal.html http://cp.cloudflare.com/generate_204 > /run/portal.hdr 2>&1
  u=$($B sed -n 's/^ *[Ll]ocation: *//p' /run/portal.hdr | $B head -n 1)
  [ -n "$u" ] || u=$($B tr -d '\r\n' < /run/portal.html 2>/dev/null | $B grep -oiE 'url=[^"'"'"' >;]+|location(\.href)? *= *["'"'"'][^"'"'"']+|href=["'"'"']https?://[^"'"'"']+' | $B head -n 1 \
                    | $B sed -E 's/^(url=|location(\.href)? *= *["'"'"']|href=["'"'"'])//I')
  u=$(echo "$u" | $B tr -cd 'A-Za-z0-9:/._?=&%~+#@-' | $B cut -c1-200)
  case "$u" in http://*|https://*) echo "$u" > /run/portal-url.txt ;; esac
  rm -f /run/portal.html /run/portal.hdr
}
kick_clients() {   # make connected devices reconnect and re-check the network (their "Sign in" sheet appears)
  # 29 Nov: no longer restarts hostapd (that alone breaks broadcast/DHCP on this firmware); each device is
  # disconnected by the kernel (nl80211 del_station = a deauth) and comes straight back (<1 s).
  # (Our hostapd is built without a control socket, so hostapd_cli cannot do it.)
  for m in $(/usr/sbin/iw dev ap0 station dump 2>/dev/null | $B awk '/^Station/ {print $2}'); do /usr/sbin/iw dev ap0 station del "$m" 2>/dev/null; done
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

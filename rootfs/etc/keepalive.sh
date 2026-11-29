#!/bin/sh
# Connection watch (Tengivakt), once a minute:
#  - HTTP probe http://cp.cloudflare.com/generate_204 (and connectivitycheck.gstatic.com when that fails) through the uplink:
#      204 = ok; 200 or a redirect = a login page caught the request (captive portal suspected);
#      no answer + gateway answers = no internet; no IPv4 on wlan0 or bnep0 = not connected
#  - a new state is accepted after 2 equal results in a row (no alarm on a single blip)
#  - writes /run/netstate.txt "state|HH:MM since|detail", /run/keepalive.txt (last good UTC time),
#    and logs every state change to /var/log/events.txt
#  - the probe request also keeps hotel/inflight idle timers from expiring
B=/bin/busybox
ev() { /bin/sh /etc/ev.sh "$*"; }
cur=""; cand=""; n=0; vb=0
while true; do
  if [ -f /run/flight ]; then
    s=flight; d=""
  elif [ -f /run/uplink-paused ]; then
    s=paused; d=""
  elif [ "$(ip -4 addr show wlan0 2>/dev/null | $B grep -c 'inet ')" = 0 ] && [ "$(ip -4 addr show bnep0 2>/dev/null | $B grep -c 'inet ')" = 0 ]; then
    # neither Wi-Fi nor the phone's Bluetooth tethering (bnep0) has an address
    s=nolink; d=""
  else
    code=$($B wget -S -q -T 6 -O /dev/null http://cp.cloudflare.com/generate_204 2>&1 | $B awk '/HTTP\//{print $2; exit}')
    # 29 Nov: a second opinion before calling it a fault (some networks block or slow Cloudflare): Google's check
    if [ "$code" != 204 ]; then
      c2=$($B wget -S -q -T 6 -O /dev/null http://connectivitycheck.gstatic.com/generate_204 2>&1 | $B awk '/HTTP\//{print $2; exit}')
      [ -z "$code" ] && code=$c2   # only when Cloudflare gave no answer; a login page's 200/302 must stay visible
    fi
    # 29 Nov (review): a third opinion when neither answered (some networks block both): Apple's check page
    if [ -z "$code" ]; then
      ab=$($B wget -q -T 6 -O - http://captive.apple.com/hotspot-detect.html 2>/dev/null)
      case "$ab" in *Success*) code=204;; ?*) code=200;; esac
    fi
    case "$code" in
      204) s=ok; d="";;
      "") gw=$(ip route 2>/dev/null | $B awk '/^default/{print $3; exit}')
          if [ -n "$gw" ] && $B ping -c 1 -W 3 "$gw" >/dev/null 2>&1; then s=noinet; d="gátt svarar"; else s=nolink; d="gátt svarar ekki"; fi;;
      *) s=portal; d="HTTP $code";;
    esac
  fi
  [ "$s" = ok ] && echo "$($B date -u +%H:%M)" > /run/keepalive.txt
  if [ "$s" = "$cand" ]; then n=$((n + 1)); else cand=$s; n=1; fi
  # a good result is accepted at once (a 204 cannot be a blip); bad states still need 2 in a row
  if [ "$s" != "$cur" ] && { [ $n -ge 2 ] || [ -z "$cur" ] || [ "$s" = flight ] || [ "$s" = ok ] || [ "$s" = paused ]; }; then
    case "$s" in
      ok) txt="Tenging í lagi";; portal) txt="Innskráning grunuð ($d)";; noinet) txt="Ekkert internet ($d)";;
      nolink) txt="Ekki tengt neti";; flight) txt="Flugvélarhamur";; paused) txt="Aftengt (í hvíld)";;
    esac
    [ -n "$cur" ] && ev "Tengivakt: $txt"
    # traffic priority: queues follow the uplink (and this network's measured speed), mainline only
    [ "$s" = ok ] && [ -x /etc/qos.sh ] && ( /bin/sh /etc/qos.sh apply ) </dev/null >/dev/null 2>&1 &
    [ "$s" = ok ] && ( /bin/sh /etc/vpn-auto.sh apply ) </dev/null >/dev/null 2>&1 &   # VPN on untrusted networks
    # a login page caught us: open captive mode by itself so devices on Ferdanet can reach the page
    # (it closes itself once the probe passes again); 24 Nov field trip: the page never opened
    if [ "$s" = portal ] && [ ! -f /run/captive ]; then ( /bin/sh /etc/captive.sh portal ) </dev/null >/dev/null 2>&1 & fi
    # recipe: remember the login page; if it was done in our own browser last time, open it again by itself
    if [ "$s" = portal ]; then
      /bin/sh /etc/recipe.sh set portal 1
      [ "$(/bin/sh /etc/recipe.sh get browser)" = 1 ] && ( $B sleep 5; /bin/sh /etc/browser.sh start ) </dev/null >/dev/null 2>&1 &
    fi
    cur=$s; since=$($B date -u +%H:%M)
  fi
  echo "$cur|$since|$d" > /run/netstate.tmp && $B mv /run/netstate.tmp /run/netstate.txt
  /bin/sh /etc/nethist.sh state "$cur"   # history by hour of day (nethist.sh)
  if [ "$cur" = noinet ] && [ -f /run/uplink-hotspot ] && [ $((pt % 2)) -eq 0 ]; then ( /bin/sh /etc/loopguard.sh check ) </dev/null >/dev/null 2>&1 & fi
  # remember the clock every minute: this board has no RTC, so the saved time is restored at boot
  $B date +%s > /etc/last-time.tmp && $B mv /etc/last-time.tmp /etc/last-time
  # VPN health (26 Nov: it failed in the field and nothing on the screen said so): refresh the status every
  # minute while the VPN is on; after 3 bad minutes in a row on a working uplink, reconnect once, then
  # again only every 10 min. The screen shows the error (status.sh) until it works.
  if [ -f /etc/vpn-on ] && [ ! -f /run/vpn-paused ]; then
    /bin/sh /etc/vpn.sh status
    if $B grep -q '^error|' /run/vpn-status.txt 2>/dev/null && [ "$cur" = ok ]; then
      vb=$((vb + 1))
      if [ "$vb" -eq 3 ] || [ $((vb % 10)) -eq 0 ]; then /bin/sh /etc/ev.sh "VPN: reyni að tengjast aftur"; /bin/sh /etc/vpn.sh on quiet; fi
    else vb=0; fi
  else vb=0; fi
  pt=$((pt + 1)); [ $((pt % 15)) -eq 1 ] && ( /bin/sh /etc/pingtest.sh ) </dev/null >/dev/null 2>&1 &   # latency every 15 min
  $B sync   # logs must survive a reset or power loss (user rule, 27 Nov): flush /var/log once a minute
  # sleep 60 s, but check again within 5 s when asked (/run/probe-now: browser closed, new network),
  # and every 15 s while a login page is pending, so the QR code and "Í lagi" come quickly after login
  w=0; while [ $w -lt 60 ]; do
    [ -e /run/probe-now ] && { rm -f /run/probe-now; break; }
    [ "$cur" = portal ] && [ $w -ge 15 ] && break
    $B sleep 5; w=$((w + 5))
  done
done

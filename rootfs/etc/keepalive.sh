#!/bin/sh
# Connection watch (Tengivakt), once a minute:
#  - HTTP probe http://cp.cloudflare.com/generate_204 (and connectivitycheck.gstatic.com when that fails) through the uplink:
#      204 = ok; 200 or a redirect = a login page caught the request (captive portal suspected);
#      no answer + gateway answers = no internet; no IPv4 on wlan0 or bnep0 = not connected
#  - a new state is accepted after 2 equal results in a row (no alarm on a single blip)
#  - writes /run/netstate.txt "state|HH:MM since|detail", /run/keepalive.txt (last good UTC time),
#    and logs every state change to /var/log/events.txt
#  - the probe request also keeps hotel/inflight idle timers from expiring
#  - 3 Dec: every probe also writes /run/netsample.txt "seq|epoch|raw state" (raw = this probe, not the accepted state), so
#    failover.sh counts each probe once. After a failed probe (noinet/nolink) the next one comes after 15 s instead of
#    60 s, until it is ok again or 4 failed in a row. /run/netstate.txt keeps its format.
B=/bin/busybox
ev() { /bin/sh /etc/ev.sh "$*"; }
cur=""; cand=""; n=0; vb=0; seq=0; fails=0
while true; do
  if [ -f /run/flight-internal ] && [ -f /run/flight ]; then
    s=restart; d=""      # 2 Dec: the router's own Wi-Fi restart (flight.sh on quiet), not the owner's airplane mode
  elif [ -f /run/flight ]; then
    s=flight; d=""
  elif [ -f /run/uplink-paused ]; then
    s=paused; d=""
  elif { [ "$(ip -4 addr show wlan0 2>/dev/null | $B grep -c 'inet ')" = 0 ] || [ "$($B cat /sys/class/net/wlan0/operstate 2>/dev/null)" != up ]; } \
       && [ "$(ip -4 addr show bnep0 2>/dev/null | $B grep -c 'inet ')" = 0 ]; then
    # 8 Dec: also when wlan0 still holds an address but is no longer associated (the address outlives the link)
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
          # 8 Dec (UI audit #1, Neon): many hotel gateways ignore ping. Associated (operstate up) with an address but
          # no answer = no internet, NOT "not connected" (the screen said "ekki tengt ytra neti" next to a green light).
          if [ -n "$gw" ] && $B ping -c 1 -W 3 "$gw" >/dev/null 2>&1; then s=noinet; d="gátt svarar"
          elif [ "$($B cat /sys/class/net/wlan0/operstate 2>/dev/null)" = up ] || [ -d /sys/class/net/bnep0 ]; then s=noinet; d="gátt svarar ekki prófum"
          else s=nolink; d="gátt svarar ekki"; fi;;
      *) s=portal; d="HTTP $code";;
    esac
  fi
  # 8 Dec (Neon): some portals let the probe hosts through (204) while the rest is blocked. Before the verdict turns
  # into "ok" (from anything else), a real site over verified HTTPS must answer too (fb/portal.sh verify: 0 yes, 1 no,
  # 2 cannot tell -> trust the 204). Only on the way INTO ok, so a steady connection costs nothing.
  if [ "$s" = ok ] && [ "$cur" != ok ] && [ "$cand" != ok ]; then
    /bin/sh /etc/fb/portal.sh verify >/dev/null 2>&1
    if [ $? = 1 ]; then
      if [ "$cur" = portal ]; then s=portal; d="prófunarslóð opin en vefurinn lokaður"; else s=noinet; d="vefurinn svarar ekki (HTTPS)"; fi
    fi
  fi
  [ "$s" = ok ] && echo "$($B date -u +%H:%M)" > /run/keepalive.txt
  # 8 Dec: 4th field = seconds since boot when this probe finished (state.sh: a probe older than the current link
  # does not count; monotonic, so clock jumps do not matter)
  read -r upm _ < /proc/uptime
  seq=$((seq + 1)); echo "$seq|$($B date +%s)|$s|${upm%.*}" > /run/netsample.tmp && $B mv /run/netsample.tmp /run/netsample.txt
  : > /run/state-now   # state.sh: recompute now
  case "$s" in noinet|nolink) fails=$((fails + 1));; *) fails=0;; esac
  if [ "$s" = "$cand" ]; then n=$((n + 1)); else cand=$s; n=1; fi
  # a good result is accepted at once (a 204 cannot be a blip); bad states still need 2 in a row
  if [ "$s" != "$cur" ] && { [ $n -ge 2 ] || [ -z "$cur" ] || [ "$s" = flight ] || [ "$s" = ok ] || [ "$s" = paused ] || [ "$s" = restart ]; }; then
    case "$s" in
      ok) txt="Tenging í lagi";; portal) txt="Innskráning grunuð ($d)";; noinet) txt="Ekkert internet ($d)";;
      nolink) txt="Ekki tengt neti";; flight) txt="Flugvélarhamur";; restart) txt="Endurræsi Wi-Fi";; paused) txt="Aftengt (í hvíld)";;
    esac
    # a Wi-Fi restart is logged by whoever started it; no "Tengivakt" lines for it (or for the return from it)
    [ -n "$cur" ] && [ "$s" != restart ] && [ "$cur" != restart ] && ev "Tengivakt: $txt"
    [ "$s" = ok ] && { ( $B sleep 8; /bin/sh /etc/fb/incident.sh flush ) >/dev/null 2>&1 & }   # v2: queued incidents go out once online
    # 30 Nov (Neon #3): after a login page or an outage, forget cached DNS answers (a login page answers every
    # name with its own address; devices kept being sent there after the login). SIGHUP clears dnsmasq's cache.
    if [ "$s" = ok ] && { [ "$cur" = portal ] || [ "$cur" = noinet ]; }; then
      p=$($B cat /run/dnsmasq.pid 2>/dev/null); [ -n "$p" ] && kill -HUP "$p" 2>/dev/null; fi
    # traffic priority: queues follow the uplink (and this network's measured speed), mainline only
    [ "$s" = ok ] && [ -x /etc/qos.sh ] && ( /bin/sh /etc/qos.sh apply ) </dev/null >/dev/null 2>&1 &
    [ "$s" = ok ] && ( /bin/sh /etc/vpn-auto.sh apply ) </dev/null >/dev/null 2>&1 &   # VPN on untrusted networks
    # 1 Dec: does this network let uploads through? (warns on the screen if not; upcheck.sh)
    [ "$s" = ok ] && ( $B sleep 20; /bin/sh /etc/upcheck.sh ) </dev/null >/dev/null 2>&1 &
    # 8 Dec: notifications queued before a reboot (wifiwatch.sh), sent once the connection works again
    if [ "$s" = ok ] && [ -s /etc/notify-pending ]; then
      $B mv /etc/notify-pending /run/notify-pending.send
      ( while IFS='|' read -r t m; do [ -n "$t" ] && NOTIFY_WAIT=1 /bin/sh /etc/notify.sh "$t" "$m" 4; done < /run/notify-pending.send
        rm -f /run/notify-pending.send ) </dev/null >/dev/null 2>&1 &
    fi
    # a login page caught us: open captive mode by itself so devices on Ferdanet can reach the page
    # (it closes itself once the probe passes again); 24 Nov field trip: the page never opened
    # recipe: remember the login page; if it was done in our own browser last time, open it again by itself
    if [ "$s" = portal ]; then
      /bin/sh /etc/recipe.sh set portal 1
      # 8 Dec (live test): not when the page is already gone (auto-accept in captive.sh, or the login was done elsewhere)
      [ "$(/bin/sh /etc/recipe.sh get browser)" = 1 ] && ( $B sleep 5
        [ "$(/bin/sh /etc/fb/portal.sh probe 2>/dev/null)" = 204 ] || /bin/sh /etc/browser.sh start ) </dev/null >/dev/null 2>&1 &
    fi
    cur=$s; since=$($B date -u +%H:%M)
  fi
  # 8 Dec (trip): (re)open captive mode whenever the CONFIRMED state is a login page and the mode is off, not only
  # at the moment the state changes (before, once the mode had ended the page could never be reached again).
  # At most every 2 min so a failing start does not loop.
  if [ "$cur" = portal ] && [ ! -f /run/captive ] && [ $(( $($B date +%s) - ${cap_last:-0} )) -ge 120 ]; then
    cap_last=$($B date +%s); ( /bin/sh /etc/captive.sh portal ) </dev/null >/dev/null 2>&1 &
  fi
  [ "$s" = ok ] && rm -f /run/captive-episode   # a login-page episode ends with a working connection (captive.sh)
  echo "$cur|$since|$d" > /run/netstate.tmp && $B mv /run/netstate.tmp /run/netstate.txt
  [ "$cur" = ok ] || rm -f /run/upload-limited   # the warning belongs to the network it was measured on
  [ "$cur" = ok ] && [ $((pt % 30)) -eq 0 ] && ( /bin/sh /etc/upcheck.sh ) </dev/null >/dev/null 2>&1 &   # re-check (3 h rule inside)
  /bin/sh /etc/nethist.sh state "$cur"   # history by hour of day (nethist.sh)
  if [ "$cur" = noinet ] && [ -f /run/uplink-hotspot ] && [ $((pt % 2)) -eq 0 ]; then ( /bin/sh /etc/loopguard.sh check ) </dev/null >/dev/null 2>&1 & fi
  # remember the clock every minute: this board has no RTC, so the saved time is restored at boot
  # 30 Nov (eMMC wear): every 10 min is enough (flush.sh saves it at planned shutdowns)
  lt=$($B cat /etc/last-time 2>/dev/null); nw=$($B date +%s)
  # 3 Dec (Neon review): saved through clock.sh, which refuses to persist an unverified (HTTP-only) jump forward
  [ $((nw - ${lt:-0})) -ge 600 ] && /bin/sh /etc/clock.sh save
  # VPN health (26 Nov: it failed in the field and nothing on the screen said so): refresh the status every
  # minute while the VPN is on; after 3 bad minutes in a row on a working uplink, reconnect once, then
  # again only every 10 min. The screen shows the error (status.sh) until it works.
  if [ -f /etc/vpn-on ] && [ ! -f /run/vpn-paused ]; then
    /bin/sh /etc/vpn.sh status
    if $B grep -q '^error|' /run/vpn-status.txt 2>/dev/null && [ "$cur" = ok ]; then
      vb=$((vb + 1))
      if [ "$vb" -eq 3 ] || [ $((vb % 10)) -eq 0 ]; then /bin/sh /etc/ev.sh "VPN: reyni að tengjast aftur"; /bin/sh /etc/vpn.sh on quiet; fi
    else vb=0; fi
  else
    vb=0
    # 3 Dec: tailscaled always runs once set up (notify.sh needs it); VPN "off" only means no exit node. If it died, start it again.
    [ -f /run/captive ] || /bin/sh /etc/vpn.sh ensure
  fi
  pt=$((pt + 1)); [ $((pt % 15)) -eq 1 ] && ( /bin/sh /etc/pingtest.sh ) </dev/null >/dev/null 2>&1 &   # latency every 15 min
  # 3 Dec (owner-approved): the global sync is now every 10 minutes (it was every minute: eMMC wear), the same rhythm as the clock save above.
  # It is kept global on purpose: it also flushes the other daemons' logs (/var/log). A hard power loss can therefore lose up to
  # 10 minutes of those logs. Files that must not be lost are fsync'ed by whoever writes them (ev.sh events, wpa config, fn-ctl,
  # recipes, history: grep fsync /etc/*.sh). Own monotonic timer (/proc/uptime): a clock step must not trigger or skip it.
  read -r ut _ < /proc/uptime; ut=${ut%.*}
  if [ $((ut - ${lsync:-0})) -ge 600 ]; then lsync=$ut; $B sync; fi
  # sleep 60 s, but check again within 5 s when asked (/run/probe-now: browser closed, new network),
  # and every 15 s while a login page is pending, so the QR code and "Í lagi" come quickly after login
  w=0; while [ $w -lt 60 ]; do
    [ -e /run/probe-now ] && { rm -f /run/probe-now; break; }
    [ "$cur" = portal ] && [ $w -ge 15 ] && break
    [ $fails -ge 1 ] && [ $fails -lt 4 ] && [ $w -ge 15 ] && break   # a failed probe: look again after 15 s
    $B sleep 5; w=$((w + 5))
  done
done

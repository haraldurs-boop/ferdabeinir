#!/bin/sh
# Captive-portal mode: DNS blocklist off and the uplink network's own DNS, so hotel/flight login pages resolve.
#   on      by hand (button): one 15 min. window, or until "off"
#   portal  automatic, started by keepalive.sh when a login page is detected: one 15 min. window (see below)
# 8 Dec (v2): ONE 15-minute window (CAPTIVE_WINDOW_S=900, "15 mín." in every message; keepalive.sh re-opens it every
# 2 min while the confirmed state is still "portal" and the mode is off). All timing from /proc/uptime (fb_mono).
#   portal  first tries the strict auto-accept (fb/portal.sh try-accept), then the window as above
#   wait    the window loop: ends at 204 (two in a row 30 s apart), after 5 min without any answer, on an uplink SSID change,
#           or when the 15 minutes are used up
CAPTIVE_WINDOW_S=900
CAPTIVE_MAX_EXT=${FB_CAPTIVE_MAX_EXT:-7}   # quiet 15 min. extensions while the page is still there (2 h in all)
B=/bin/busybox
[ -n "$FB_PREFIX" ] || export PATH=/bin:/sbin:/usr/sbin
FB_LIB=${FB_LIB:-/etc/fb/lib.sh}
. "$FB_LIB"            # FB_PREFIX (empty on the phone), $B, fb_mono, fb_flag_set
R=$FB_RUN
S=${FB_SCRIPTS:-$FB_ETC}                 # ev.sh vpn.sh vpnguard.sh clock.sh recipe.sh adblock-strong.sh (tests: mocks)
PORTAL=${FB_PORTAL:-$FB_ETC/fb/portal.sh}
SH=${FB_SH:-/bin/sh}
SELF=$0
KMSG=${FB_KMSG:-/dev/kmsg}
KILL=${FB_KILL:-kill}
PSCMD=${FB_PS:-$B ps}
IW=${FB_IW:-/usr/sbin/iw}
DNSMASQ=${FB_DNSMASQ:-/usr/sbin/dnsmasq}
SLEEP=${FB_SLEEP:-$B sleep}
# 3 Dec: a portal "episode" = one login page on one uplink network. Devices are kicked at most once per episode
# (/run/captive-episode holds the uplink SSID; the episode file is set when a kick happens). The episode ends when
# keepalive.sh sees netstate ok again (it deletes the file) or when the uplink SSID is another one. So when the 15 min
# timer runs out with the page still unanswered, the next detection in the same episode does not kick again.
EP=$R/captive-episode
restart_dns() {
  $B date +%s > $R/dnsmasq-start   # wifiwatch.sh (wall-clock contract): no DNS health probe for 60 s after a start
  for p in $($PSCMD | $B awk '/dnsmasq -k/ && !/awk/ {print $1}'); do $KILL $p 2>/dev/null; done
  $SLEEP 2
  ($B setsid $DNSMASQ -k -C "$1" $($SH $S/adblock-strong.sh args "$1") </dev/null >/dev/null 2>&1 &)   # strong list: never in captive mode
}
flush_dns() {   # Neon review: drop cached answers (a portal's fake replies) on entry and exit; SIGHUP clears the dnsmasq cache
  for p in $($PSCMD | $B awk '/dnsmasq -k/ && !/awk/ {print $1}'); do $KILL -HUP $p 2>/dev/null; done
}
find_portal_url() {   # where the login page lives: redirect, meta refresh or the first link of the page
  rm -f $R/portal-url.txt
  # 29 Nov: the network may say it directly (DHCP option 114 -> RFC 8908 JSON with "user-portal-url")
  if [ -s $R/portal-api.txt ]; then
    u=$($B timeout 12 $B wget -q -T 8 -O - "$($B cat $R/portal-api.txt)" 2>/dev/null | $B tr -d '\r\n' | $B sed -n 's/.*"user-portal-url" *: *"\([^"]*\)".*/\1/p' | $B tr -cd 'A-Za-z0-9:/._?=&%~+#@-' | $B cut -c1-200)
    case "$u" in http://*|https://*) echo "$u" > $R/portal-url.txt; return 0 ;; esac
  fi
  if [ -n "$FB_HTTP_GET" ]; then "$FB_HTTP_GET" http://connectivitycheck.gstatic.com/generate_204 $R/portal.html $R/portal.hdr >/dev/null 2>&1
  else $B timeout 15 $B wget -S -T 8 -O $R/portal.html http://connectivitycheck.gstatic.com/generate_204 > $R/portal.hdr 2>&1; fi
  u=$($B sed -n 's/^ *[Ll]ocation: *//p' $R/portal.hdr | $B head -n 1)
  [ -n "$u" ] || u=$($B tr -d '\r\n' < $R/portal.html 2>/dev/null | $B grep -oiE 'url=[^"'"'"' >;]+|location(\.href)? *= *["'"'"'][^"'"'"']+|href=["'"'"']https?://[^"'"'"']+' | $B head -n 1 \
                    | $B sed -E 's/^(url=|location(\.href)? *= *["'"'"']|href=["'"'"'])//I')
  u=$(echo "$u" | $B tr -cd 'A-Za-z0-9:/._?=&%~+#@-' | $B cut -c1-200)
  case "$u" in http://*|https://*) echo "$u" > $R/portal-url.txt ;; esac
  rm -f $R/portal.html $R/portal.hdr
}
kick_clients() {   # make connected devices reconnect and re-check the network (their "Sign in" sheet appears)
  # 29 Nov: no longer restarts hostapd (that alone breaks broadcast/DHCP on this firmware); each device is
  # disconnected by the kernel (nl80211 del_station = a deauth) and comes straight back (<1 s).
  # (Our hostapd is built without a control socket, so hostapd_cli cannot do it.)
  for m in $($IW dev ap0 station dump 2>/dev/null | $B awk '/^Station/ {print $2}'); do $IW dev ap0 station del "$m" 2>/dev/null; done
  echo "CAPTIVE kicked clients" > $KMSG
}
window_start() {   # the single 15 min. window loop, in the background
  [ -n "$FB_NO_SPAWN" ] && return 0
  ( $SH $SELF wait ) </dev/null >/dev/null 2>&1 &
}
case "$1" in
  on|portal)
    # no blocklist, and the uplink network's own DNS (from DHCP, resolv.conf), so hotel/inflight
    # portal names that only exist inside that network resolve; 1.1.1.1 only if the network gave none
    $B grep -vE '^(addn-hosts|server|servers-file)=|^no-resolv$' $FB_ETC/dnsmasq-ap.conf > $R/dnsmasq-captive.conf
    echo "no-resolv" >> $R/dnsmasq-captive.conf
    ns=$($B awk '/^nameserver /{print $2}' $FB_ETC/resolv.conf 2>/dev/null)
    [ -z "$ns" ] && ns=1.1.1.1
    for d in $ns; do echo "server=$d" >> $R/dnsmasq-captive.conf; done
    fb_flag_set captive; $SH $S/vpnguard.sh apply      # the flag holds the uptime at which the window opened
    $SH $S/vpn.sh pause     # the login page needs the plain local network
    restart_dns $R/dnsmasq-captive.conf
    flush_dns
    for p in $($PSCMD | $B awk '/captive.sh (auto|wait)/ && !/awk/ {print $1}'); do $KILL $p 2>/dev/null; done
    window_start
    if [ "$1" = portal ]; then
      echo "CAPTIVE portal" > $KMSG
      # strict auto-accept of a plain "accept the terms" page (fb/portal.sh; logs its own decision), before anyone is kicked
      $B timeout 90 $SH $PORTAL try-accept; acc=$?
      if [ $acc = 0 ]; then
        $SH $S/ev.sh "Innskráning samþykkt sjálfkrafa"
      else
        find_portal_url
        u=$($B cat $R/portal-url.txt 2>/dev/null)
        $SH $S/ev.sh "Innskráningarhamur: kveikt sjálfkrafa í 15 mín. Opnaðu ${u:-neverssl.com} í tæki á Ferdanet (farsímagögn af) til að skrá þig inn"
      fi
      # devices that joined before the login page was found have already decided the Wi-Fi has no
      # internet and use mobile data; a short AP restart makes them reconnect and check again, and
      # then Android/iOS show "Sign in to network" themselves
      if [ "$2" != early ] && [ $acc -ne 0 ] && [ $acc -ne 2 ]; then
        cs=$($B cat $R/uplink-ssid 2>/dev/null)
        if [ -f $EP ] && [ "$($B cat $EP 2>/dev/null)" = "$cs" ]; then
          echo "CAPTIVE no second kick in this episode" > $KMSG
        else
          # a remembered login in our own browser (recipe) opens by itself ~5 s after detection: give it 15 s to finish
          # silently before devices are disconnected
          if [ "$($SH $S/recipe.sh get browser 2>/dev/null)" = 1 ]; then
            $SLEEP 15
            code=$($SH $PORTAL probe)
          else code=""; fi
          if [ "$code" = 204 ]; then echo "CAPTIVE login done silently, no kick" > $KMSG
          else printf '%s' "$cs" > $EP; kick_clients; fi
        fi
      fi
    else
      echo "CAPTIVE on" > $KMSG; $SH $S/ev.sh "Innskráningarhamur: kveikt, auglýsingavörn af og DNS netsins notað í 15 mín."
    fi ;;
  off)   # off [quiet|ok]   ok = the probe answered 204: sync the clock at once
    rm -f $R/captive; $SH $S/vpnguard.sh apply
    restart_dns $FB_ETC/dnsmasq-ap.conf
    flush_dns
    $SH $S/vpn.sh resume
    rm -f $R/portal-url.txt
    # 3 Dec (pre-trip audit): the only clock sync (wifi-sta.sh, 15 s after connect) runs while the portal still blocks
    # everything, so at hotels the clock stayed unsynced for the whole stay. Sync again once the login is done:
    # at once on 204 (clock.sh refuses while /run/captive exists, so the flag is removed first), else after 10 s.
    if [ "$2" = ok ]; then $B timeout 30 $SH $S/clock.sh sync </dev/null >/dev/null 2>&1
    else ( $SLEEP 10; $SH $S/clock.sh sync ) </dev/null >/dev/null 2>&1 & fi
    echo "CAPTIVE off" > $KMSG; [ "$2" = quiet ] || $SH $S/ev.sh "Innskráningarhamur: lokið, auglýsingavörn virk á ný" ;;
  auto|wait)
    # ONE window of CAPTIVE_WINDOW_S (15 min.), timed with /proc/uptime. It ends (a) when the probe answers 204 twice in a
    # row 30 s apart (aircraft portals flap between 204 and a redirect), (b) when nothing answers for 5 min (network
    # gone), (c) when the uplink network changes, (d) when the 15 min. are used up. If the login page is still there
    # afterwards the window is extended quietly (up to CAPTIVE_MAX_EXT times), then keepalive.sh opens a new one.
    t0=$(fb_mono); ss0=$($B cat $R/uplink-ssid 2>/dev/null); dead=""; why=""; ext=0; vwarn=""
    while [ -f $R/captive ]; do
      el=$(( $(fb_mono) - t0 ))
      if [ $el -ge $CAPTIVE_WINDOW_S ]; then
        # Neon 8 Dec: a login page still there at the end of the window -> extend it quietly (no DNS switch, no kick in
        # the middle of someone's login), at most CAPTIVE_MAX_EXT times; then off, and keepalive starts a fresh episode
        c=$($SH $PORTAL probe)
        case "$c" in
          204) why=online; break ;;
          "")  why=timeout; break ;;
          *)   [ $ext -ge $CAPTIVE_MAX_EXT ] && { why=timeout; break; }
               ext=$((ext + 1)); t0=$(fb_mono); el=0
               echo "CAPTIVE window extended ($ext)" > $KMSG
               $SH $S/ev.sh "Innskráningarhamur: síðan er enn til staðar, framlengt um 15 mín." ;;
        esac
      fi
      step=15; rem=$((CAPTIVE_WINDOW_S - el)); [ $rem -lt $step ] && step=$rem
      $SLEEP $step
      [ -f $R/captive ] || break
      [ "$($B cat $R/uplink-ssid 2>/dev/null)" = "$ss0" ] || { why=ssid; break; }
      code=$($SH $PORTAL probe)
      case "$code" in
        204) dead=""; $SLEEP 30; [ -f $R/captive ] || break
             if [ "$($SH $PORTAL probe)" = 204 ]; then
               # Neon 8 Dec: two 204s from the probe host are not enough on portals that whitelist it
               $SH $PORTAL verify; vf=$?
               [ $vf != 1 ] && { why=online; break; }
               [ -n "$vwarn" ] || { vwarn=1; echo "CAPTIVE probe 204 but https fails" > $KMSG
                 $SH $S/ev.sh "Innskráning: prófunarslóð svarar en vefurinn ekki enn. Held innskráningarham opnum"; }
             fi ;;
        "")  now=$(fb_mono); [ -n "$dead" ] || dead=$now; [ $((now - dead)) -ge 300 ] && { why=dead; break; } ;;
        *)   dead="" ;;
      esac
    done
    [ -f $R/captive ] || exit 0       # switched off by hand meanwhile
    case "$why" in
      online)  $SH $SELF off ok ;;
      timeout) $SH $S/ev.sh "Innskráningarhamur: 15 mín. liðnar, slekk á honum"; $SH $SELF off quiet ;;
      *)       $SH $SELF off ;;
    esac ;;
esac

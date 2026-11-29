#!/bin/sh
# Wi-Fi watchdog, every 60 s:
#  1. Single services (no Wi-Fi restart, Ferdanet clients stay connected): if hostapd runs but the DHCP
#     server, DNS server, ad-block counter or web server has died, restart just that one at once.
#     DNS also counts as dead if queries pile up unread on port 53 (it can hang, e.g. on its log pipe).
#  2. Whole Wi-Fi: if the uplink has no IPv4 or hostapd is gone 3 checks in a row, restart Wi-Fi
#     (same path as leaving flight mode). If that does not help, wait 10, 20, 40, then 60 min between tries.
# Leaves things alone in flight mode and while a network change is in progress.
B=/bin/busybox
. /etc/hw.sh
ev() { /bin/sh /etc/ev.sh "$*"; }
bad=0; k=0     # k = Wi-Fi restarts in a row that did not bring the uplink back
# WCNSS restarts (restart_level=RELATED, see init): counted from the kernel log; each one is logged and
# followed by a clean Wi-Fi restart (after one, Ferdanet's send queue stalled until the driver restarted again)
# 3.18: subsystem restart message of msm_subsys. Mainline: remoteproc crash message (rproc recovers the chip itself).
if [ $KMAIN = 0 ]; then SSRPAT="Restart sequence requested for wcnss"; else SSRPAT="crash detected in wcnss"; fi
ssr_count() { $B dmesg 2>/dev/null | $B grep -c "$SSRPAT"; }
ssr=$(ssr_count)
gw=0           # minutes in a row with an address but a gateway that does not answer
while true; do
  s2=$(ssr_count)
  if [ "$s2" -gt "$ssr" ]; then
    ssr=$s2
    ev "Wi-Fi-vakt: Wi-Fi-kubburinn hrundi og var endurræstur (síminn hélt áfram), endurræsi Wi-Fi"
    $B sleep 20   # let the driver finish its own recovery first
    if [ ! -f /run/flight ] && [ ! -f /run/uplink-paused ]; then
      /bin/sh /etc/flight.sh on quiet; $B sleep 3; /bin/sh /etc/flight.sh off quiet
    fi
    bad=0; $B sleep 90; continue
  fi
  [ "$s2" -lt "$ssr" ] && ssr=$s2   # kernel log wrapped
  # Ferdanet must share the uplink's channel (one radio). If they differ two checks in a row, move Ferdanet
  # (28 Nov field trip: AP on 6, uplink on 1, devices could not stay). Only while no bring-up is running.
  if [ "$KMAIN" = 1 ] && [ ! -f /run/flight ] && ! { [ -f /run/wifi-sta.pid ] && kill -0 "$($B cat /run/wifi-sta.pid)" 2>/dev/null; }; then
    sf=$(/usr/sbin/iw dev wlan0 link 2>/dev/null | $B awk '/freq:/{print int($2)}')
    af=$(/usr/sbin/iw dev ap0 info 2>/dev/null | $B awk '/channel/{gsub(/\(/, "", $3); print int($3)}')
    if [ -n "$sf" ] && [ -n "$af" ] && [ "$sf" != "$af" ]; then
      chmis=$((${chmis:-0} + 1))
      if [ $chmis -ge 2 ]; then
        chmis=0
        # never restart hostapd alone on mainline (broadcast stops reaching devices): full Wi-Fi restart
        /bin/sh /etc/ap-restart.sh "Wi-Fi-vakt: Ferdanet var á annarri rás en ytra netið, endurræsi Wi-Fi"
        $B sleep 60
      fi
    else chmis=0; fi
    # the uplink renewed into Ferdanet's own address range (29 Nov): Wi-Fi restart picks another range
    fp=$($B cat /run/fn-prefix 2>/dev/null)
    if [ -n "$fp" ] && ip -4 addr show wlan0 2>/dev/null | $B grep -q "inet $fp\."; then
      /bin/sh /etc/ap-restart.sh "Wi-Fi-vakt: ytra netið fór á sama vistfangasvið og Ferdanet, endurræsi Wi-Fi"; $B sleep 90
    fi
    # not associated at all for 2 min (29 Nov: the home router moved from channel 40 to 44 at night; Ferdanet held
    # the old channel, so the phone could not follow and was offline 9 min). A saved network must be in range.
    if [ -z "$sf" ] && [ ! -f /run/uplink-paused ] && [ -s /run/wifi-saved.txt ]; then
      nolk=$((${nolk:-0} + 1))
      # 29 Nov review: only when a SAVED network is in range (otherwise this restarted Wi-Fi every 3.5 min
      # wherever only unknown networks are around) and never during a connect from the screen
      seen=$(/usr/sbin/iw dev wlan0 scan dump 2>/dev/null | $B sed -n 's/^[[:space:]]*SSID: //p' | while IFS= read -r x; do $B printf '%b\n' "$x"; done)
      saved_near=0; while IFS= read -r x; do [ -n "$x" ] && echo "$seen" | $B grep -qxF -e "$x" && saved_near=1; done < /run/wifi-saved.txt
      if [ $nolk -ge 3 ] && [ $saved_near = 1 ] && ! $B grep -q '^busy' /run/wifi-state.txt 2>/dev/null; then
        nolk=0; /bin/sh /etc/ap-restart.sh "Wi-Fi-vakt: ótengt í 3 mín. þó vistað net sjáist (skipti það um rás?), endurræsi Wi-Fi"; $B sleep 90
      fi
    else nolk=0; fi
  fi
  if [ -f /run/flight ] || [ -f /run/uplink-paused ] || $B grep -q '^busy' /run/wifi-state.txt 2>/dev/null; then
    bad=0
  else
    ip=$(ip -4 addr show wlan0 2>/dev/null | $B grep -c "inet ")
    # wpa_supplicant may move to another saved network by itself (24 Nov: hotspot turned off -> home
    # network). udhcpc keeps the old lease and Ferdanet keeps the old channel, so restart Wi-Fi.
    cur=$($B printf "%b" "$(/usr/sbin/iw dev wlan0 link 2>/dev/null | $B sed -n "s/^[[:space:]]*SSID: //p")")
    if [ -n "$cur" ] && [ -f /run/uplink-ssid ] && [ "$cur" != "$($B cat /run/uplink-ssid)" ]; then
      ev "Wi-Fi-vakt: síminn skipti sjálfur yfir á $(/bin/sh /etc/fall.sh acc "$cur"), endurræsi Wi-Fi fyrir nýja IP-tölu og rás"
      rm -f /run/uplink-ssid
      /bin/sh /etc/flight.sh on quiet; $B sleep 3; /bin/sh /etc/flight.sh off quiet
      bad=0; $B sleep 90; continue
    fi
    ha=$($B ps | $B grep -c "[h]ostapd /run")
    if [ "$ha" -gt 0 ]; then
      if ! $B ps | $B grep -q "[a]dcount.sh"; then
        setsid /bin/sh /etc/adcount.sh </dev/null >/var/log/adcount.log 2>&1 & $B sleep 1
        ev "Wi-Fi-vakt: teljari auglýsingavarnar hafði stöðvast, endurræstur"
      fi
      dns_ok=1
      $B ps | $B grep -q "[d]nsmasq -k" || dns_ok=0
      # hung = queries pile up unread on port 53 (seen 24 Nov); independent of the internet being up
      q1=$($B netstat -lnu 2>/dev/null | $B awk '$4 == "0.0.0.0:53" {print $2; exit}'); $B sleep 2
      q2=$($B netstat -lnu 2>/dev/null | $B awk '$4 == "0.0.0.0:53" {print $2; exit}')
      [ $dns_ok = 1 ] && [ "${q1:-0}" -gt 0 ] && [ "${q2:-0}" -gt 0 ] && dns_ok=0
      if [ $dns_ok = 0 ]; then
        for p in $($B ps | $B awk '/[d]nsmasq -k/{print $1}'); do kill $p 2>/dev/null; done; $B sleep 1
        [ -s /run/dns-servers.conf ] || printf 'server=1.1.1.1\nserver=8.8.8.8\n' > /run/dns-servers.conf   # dnsvakt.sh keeps it
        if [ -f /run/captive ]; then c=/run/dnsmasq-captive.conf; else c=/etc/dnsmasq-ap.conf; fi
        setsid /usr/sbin/dnsmasq -k -C $c </dev/null >/var/log/dnsmasq.log 2>&1 &
        ev "Wi-Fi-vakt: DNS (nafnaþjónn) svaraði ekki, endurræstur"
      fi
      if ! $B ps | $B grep -q "[u]dhcpd -f"; then
        : >> /var/lib/misc/udhcpd.leases
        setsid $B udhcpd -f /run/udhcpd-ap.conf </dev/null >/var/log/udhcpd.log 2>&1 &
        ev "Wi-Fi-vakt: DHCP-þjónn Ferdanet hafði stöðvast, endurræstur"
      fi
    fi
    if ! $B ps | $B grep -q "[/]usr/sbin/webvakt"; then
      setsid /usr/sbin/webvakt </dev/null >/var/log/webvakt.log 2>&1 &
      ev "Wi-Fi-vakt: vefviðmót hafði stöðvast, endurræst"
    fi
    if [ "$ip" -gt 0 ] && [ "$ha" -gt 0 ]; then bad=0; else bad=$((bad + 1)); fi
    # address but the gateway has not answered for 10 min (keepalive: nolink "gátt svarar ekki"), and the
    # phone's Bluetooth tethering is not carrying us: a stuck association, restart like a lost link
    # (25 Nov night: home gateway gone 3-5 min, recovered alone; 10 min leaves room for that)
    if [ "$ip" -gt 0 ] && $B grep -q '^nolink|' /run/netstate.txt 2>/dev/null && [ ! -e /sys/class/net/bnep0 ]; then gw=$((gw + 1)); else gw=0; fi
    if [ $gw -ge 10 ]; then gw=0; bad=3; ip=gw; fi
    if [ $bad -ge 3 ]; then
      echo "WIFIWATCH restart (ip=$ip hostapd=$ha k=$k)" > /dev/kmsg
      if [ $k = 0 ]; then
        if [ "$ip" = gw ]; then ev "Wi-Fi-vakt: gáttin hefur ekki svarað í 10 mín., endurræsti Wi-Fi"
        else
          if [ "$ip" -gt 0 ]; then w="Ferdanet datt út"; else w="tenging við netið rofnaði"; fi
          ev "Wi-Fi-vakt: $w í 3 mín., endurræsti Wi-Fi"
        fi
      fi
      [ $k -gt 0 ] && : > /run/wifiwatch-retry    # wifi-sta.sh then skips its "Ferdanet uppi" line
      /bin/sh /etc/flight.sh on quiet
      $B sleep 3
      /bin/sh /etc/flight.sh off quiet
      bad=0
      $B sleep 90
      rm -f /run/wifiwatch-retry
      if [ "$(ip -4 addr show wlan0 2>/dev/null | $B grep -c "inet ")" -gt 0 ]; then
        ev "Wi-Fi-vakt: tenging komin aftur"; k=0
      else
        # back off: 10, 20, 40, then every 60 min (24 Nov: 13 restarts in 2.5 h, log flood, heat)
        case $k in 0) w=10;; 1) w=20;; 2) w=40;; *) w=60;; esac
        if [ $k = 0 ]; then ev "Wi-Fi-vakt: ekkert þekkt net í færi, reyni aftur eftir $w mín."
        else ev "Wi-Fi-vakt: enn ekkert þekkt net, reyni áfram (næst eftir allt að 60 mín.)"; fi
        k=$((k + 1))
        # wait, but stop early if Wi-Fi comes back by itself (wpa_supplicant keeps scanning)
        t=0; while [ $t -lt $((w * 60 - 90)) ]; do
          $B sleep 30; t=$((t + 30))
          [ -f /run/flight ] && break
          if [ "$(ip -4 addr show wlan0 2>/dev/null | $B grep -c "inet ")" -gt 0 ]; then ev "Wi-Fi-vakt: tenging komin aftur"; k=0; break; fi
        done
      fi
    fi
  fi
  $B sleep 60
done

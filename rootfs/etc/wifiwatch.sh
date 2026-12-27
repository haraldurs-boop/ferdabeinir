#!/bin/sh
# Wi-Fi watchdog, every 60 s:
#  1. Single services (no Wi-Fi restart, Ferdanet clients stay connected): if hostapd runs but the DHCP
#     server, DNS server, ad-block counter or web server has died, restart just that one at once.
#     DNS also counts as dead if it does not answer an active probe (3 Dec: two queries to 127.0.0.1 five seconds apart; not
#     in the first 60 s after a dnsmasq start, when it may still be loading the strong blocklist; /run/dnsmasq-start).
#  2. Whole Wi-Fi: if the uplink has no IPv4 or hostapd is gone 3 checks in a row, restart Wi-Fi
#     (same path as leaving flight mode). If that does not help, wait 10, 20, 40, then 60 min between tries.
#  3. (2 Dec) Uplink has an address but Ferdanet is not on air (hostapd gone, or its log's last state line is not
#     AP-ENABLED) and it is not a radar-channel block (/run/ap-dfs-blocked, written by wifi-sta.sh): each Wi-Fi restart
#     that does not bring Ferdanet up counts; 3 of them within 20 min = reboot the phone (the WCNSS firmware cannot be
#     restarted on its own on this phone, a reboot is the only deep reset). 3 Dec ladder: failure 1 -> normal restart,
#     failures 2 and 3 -> the restart also reloads the wcn36xx driver (wifi-reload.sh), failure 3 counted -> reboot (graceful:
#     flush, sync, filesystems read-only, reboot -f, dead-man sysrq after 15 s). At most one such reboot per 2 hours (time
#     kept in /data or /etc, so it survives the reboot) and never while a game or the browser has the screen: then the
#     reboot waits ("postponed"). Inside the 2 h: Wi-Fi restarts go on, every 20 min.
#     /run/wifiwatch-ap.txt "kind|epoch" tells the screen what really is planned: retry (next try at epoch),
#     reload (3 Dec: reloading the Wi-Fi driver now),
#     postponed (reboot waits for the game/browser), reboot (rebooting now). No file = nothing scheduled beyond the
#     normal 3 minute check.
# Leaves things alone in the OWNER's flight mode (/run/flight without /run/flight-internal) and while a network
# change is in progress.
B=/bin/busybox
. /etc/hw.sh
ev() { /bin/sh /etc/ev.sh "$*"; }
bad=0; k=0     # k = Wi-Fi restarts in a row that did not bring the uplink back
ft=""; esc=0   # ft = times (epoch) of Wi-Fi restarts that left Ferdanet down; esc = 1: reboot wanted, waiting for the game/browser
NOTE=/run/wifiwatch-ap.txt
LASTREB=/etc/wifiwatch-reboot; [ -d /data/hist ] && LASTREB=/data/wifiwatch-reboot   # shared by both roots (A/B)
note() { printf '%s|%s\n' "$1" "$2" > $NOTE.tmp && $B mv $NOTE.tmp $NOTE; }
owner_flight() { [ -f /run/flight ] && [ ! -f /run/flight-internal ]; }
# Ferdanet really on air: operstate up and the LAST state line of the hostapd log is AP-ENABLED (a failed start leaves
# an old AP-ENABLED above AP-DISABLED / "Failed to set beacon"). Same rule as status.sh and fbtext's ap_on_air().
ap_air() { [ "$($B cat /sys/class/net/ap0/operstate 2>/dev/null)" = up ] &&
  $B grep -E 'AP-ENABLED|AP-DISABLED|nitialization failed|Failed to set beacon' /var/log/hostapd.log 2>/dev/null | $B tail -n 1 | $B grep -q AP-ENABLED; }
ap_up() { $B ps | $B grep -q "[h]ostapd /run" && ap_air; }
fg_busy() { [ -e /run/browser-active ] || $B pidof beinir-doom beinir-cpc beinir-duke3d >/dev/null 2>&1; }
# 3 Dec: reboot that does not corrupt /data: flush + sync, then /data (ext4 on a loop device) and the root filesystem read-only
# (the remount can fail with EBUSY while something has a file open for writing: then the sync above is all we have),
# then reboot -f (busybox: no init round trip); a dead-man switch pulls the sysrq reset after 15 s if that hangs.
graceful_reboot() {
  ( setsid /bin/sh -c "sleep 15; echo s > /proc/sysrq-trigger; sleep 2; echo u > /proc/sysrq-trigger; sleep 1; echo b > /proc/sysrq-trigger" ) </dev/null >/dev/null 2>&1 &
  /bin/sh /etc/flush.sh; $B sync
  for mp in $($B awk '$3 ~ /^ext[234]$/ && $2 != "/" {print $2}' /proc/mounts) /; do   # /data and others first, root last
    $B mount -o remount,ro "$mp" 2>/dev/null && echo "WIFIWATCH $mp read-only" > /dev/kmsg || echo "WIFIWATCH $mp remount ro failed" > /dev/kmsg
  done
  $B sync
  $B reboot -f
  $B sleep 2; echo b > /proc/sysrq-trigger
}
# Three Wi-Fi restarts in a row left Ferdanet down: reboot the phone (rules above). Returns when it did not reboot.
esc_try() {
  /bin/sh /etc/fb/incident.sh raise NET_RESTART_LOOP "Ferdanet fór ekki í loftið eftir 3 Wi-Fi-endurræsingar" >/dev/null 2>&1
  now=$($B date +%s); last=$($B cat $LASTREB 2>/dev/null); last=${last:-0}; since=$((now - last))
  if [ "$last" -gt 0 ] && [ $since -ge -7200 ] && [ $since -lt 7200 ]; then   # (a clock set back by more than 2 h is not trusted as "recent")
    [ $since -lt 0 ] && since=0
    ev "Wi-Fi-vakt: Ferdanet fór ekki í loftið eftir 3 tilraunir, en síminn var endurræstur fyrir $((since / 60)) mín.; næsta endurræsing í fyrsta lagi eftir $(((7200 - since) / 60)) mín., reyni Wi-Fi aftur eftir 20 mín."
    esc=0; ft=""; note retry $((now + 1200))
    t=0; while [ $t -lt 1200 ]; do   # really wait: no restart for 20 min, unless Ferdanet comes up, the owner takes over or the uplink goes
      $B sleep 30; t=$((t + 30))
      owner_flight && break
      [ -f /run/uplink-paused ] && break
      ap_up && break
      [ "$(ip -4 addr show wlan0 2>/dev/null | $B grep -c "inet ")" -gt 0 ] || break
    done
    rm -f $NOTE; bad=0; return 1
  fi
  if fg_busy; then
    [ $esc = 1 ] || ev "Wi-Fi-vakt: Ferdanet fór ekki í loftið eftir 3 tilraunir, endurræsing símans bíður þar til leik eða vafra lýkur"
    esc=1; note postponed ""; return 1
  fi
  note reboot "$now"
  # 8 Dec (pre-trip audit #12): the uplink is usually down at this point, so a send that waits could hold the reboot
  # back for a minute or more. Now: try for at most 15 s; the message is also queued in /etc/notify-pending and
  # keepalive.sh sends it after the reboot once the connection works.
  printf '%s|%s\n' "Endurræsing" "Wi-Fi-vakt endurræsti símann $($B date -u '+%d.%m %H:%M') UTC: Ferdanet fór ekki í loftið eftir 3 tilraunir" >> /etc/notify-pending
  $B fsync /etc/notify-pending 2>/dev/null
  $B timeout 15 $B env NOTIFY_WAIT=1 /bin/sh /etc/notify.sh "Endurræsing" "Wi-Fi-vakt endurræsir símann: Ferdanet fór ekki í loftið eftir 3 tilraunir" 4 && rm -f /etc/notify-pending
  echo "$now" > $LASTREB.tmp && $B mv $LASTREB.tmp $LASTREB; $B sync
  echo "WIFIWATCH reboot (Ferdanet not on air after 3 restarts)" > /dev/kmsg
  AUTONOTE_NOCHECK=1 /bin/sh /etc/autonote.sh "Wi-Fi-vakt: Ferdanet fór ekki í loftið eftir 3 tilraunir, endurræsi símann"
  $B sleep 6   # let the screen show it
  graceful_reboot
  $B sleep 30; return 0
}
# 3 Dec: does dnsmasq answer at all? busybox nslookup against 127.0.0.1 with a 3 s timeout. A reply of any kind counts
# (an address, SERVFAIL, NXDOMAIN: the uplink may be down); only silence/timeouts do not.
dns_answers() {
  # 3 Dec (field test): a name that needs the uplink made silence on a dead/portal uplink look like a hung
  # dnsmasq (4 false restarts). x.ferdanet is answered by dnsmasq itself (local=/ferdanet/: NXDOMAIN at once).
  o=$($B timeout 3 $B nslookup x.ferdanet 127.0.0.1 2>&1)
  case "$o" in *Name:*|*"can't find"*|*NXDOMAIN*|*SERVFAIL*|*REFUSED*) return 0;; esac
  return 1
}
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
  # Ferdanet must share the uplink's channel (one radio). If they differ, move Ferdanet
  # (28 Nov field trip: AP on 6, uplink on 1, devices could not stay). Only while no bring-up is running.
  # 3 Dec: this is the ONE channel-follow rule (the 2 Dec "chm" duplicate below the flight check is gone). The mismatch is
  # confirmed after 8 s (not 2 x 60 s), then ap-restart.sh --fast: it regenerates the AP config from wlan0's CURRENT
  # frequency (ap-conf.sh) and restarts hostapd alone with the patched driver (ap_sw_gtk), else it does the full
  # Wi-Fi restart itself. Not for a radar-blocked uplink, not during a connect from the screen, at most every 3 min.
  if [ "$KMAIN" = 1 ] && [ ! -f /run/flight ] && ! { [ -f /run/wifi-sta.pid ] && kill -0 "$($B cat /run/wifi-sta.pid)" 2>/dev/null; }; then
    sf=$(/usr/sbin/iw dev wlan0 link 2>/dev/null | $B awk '/freq:/{print int($2)}')
    af=$(/usr/sbin/iw dev ap0 info 2>/dev/null | $B awk '/channel/{gsub(/\(/, "", $3); print int($3)}')
    if [ -n "$sf" ] && [ -n "$af" ] && [ "$sf" != "$af" ] && [ ! -f /run/ap-dfs-blocked ] && ! $B grep -q '^busy' /run/wifi-state.txt 2>/dev/null \
       && [ $(( $($B date +%s) - ${chlast:-0} )) -ge 180 ]; then
      $B sleep 8   # confirm: a roam or a scan can show the two for a moment
      sf2=$(/usr/sbin/iw dev wlan0 link 2>/dev/null | $B awk '/freq:/{print int($2)}')
      af2=$(/usr/sbin/iw dev ap0 info 2>/dev/null | $B awk '/channel/{gsub(/\(/, "", $3); print int($3)}')
      if [ -n "$sf2" ] && [ -n "$af2" ] && [ "$sf2" != "$af2" ] && [ ! -f /run/flight ]; then
        chlast=$($B date +%s)
        # 30 Nov: hostapd alone with the patched driver, otherwise a full Wi-Fi restart (ap-restart.sh)
        /bin/sh /etc/ap-restart.sh --fast "Wi-Fi-vakt: Ferdanet var á annarri rás en ytra netið ($af2 -> $sf2 MHz), færði Ferdanet"
        $B sleep 20
      fi
    fi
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
      saved_near=0; while IFS= read -r x; do [ -n "$x" ] && ! $B grep -qxF -e "$x" /run/netid-blocked 2>/dev/null && echo "$seen" | $B grep -qxF -e "$x" && saved_near=1; done < /run/wifi-saved.txt   # v2: not a network fb/netid.sh refused
      if [ $nolk -ge 3 ] && [ $saved_near = 1 ] && ! $B grep -q '^busy' /run/wifi-state.txt 2>/dev/null; then
        nolk=0; /bin/sh /etc/ap-restart.sh "Wi-Fi-vakt: ótengt í 3 mín. þó vistað net sjáist (skipti það um rás?), endurræsi Wi-Fi"; $B sleep 90
      fi
      # 3 Dec (owner, outdoors: "it did not connect to an open network fast enough"): with NO saved network in range the
      # phone never joins an unknown network by itself (on purpose: security). Say so on the strip, so the owner knows to
      # pick one from the list, instead of waiting in silence. After 2 min unlinked; at most every 15 min; not while
      # a connect from the screen is running.
      if [ $nolk -ge 2 ] && [ $saved_near = 0 ] && ! $B grep -q '^busy' /run/wifi-state.txt 2>/dev/null; then
        nseen=$(echo "$seen" | $B grep -v '^$' | $B sort -u | $B wc -l)
        lastn=$($B cat /run/nosaved-note 2>/dev/null); lastn=${lastn:-0}; nown=$($B date +%s)
        if [ "$nseen" -gt 0 ] && [ $((nown - lastn)) -ge 900 ]; then
          echo $nown > /run/nosaved-note
          AUTONOTE_NOCHECK=1 /bin/sh /etc/autonote.sh "Ekkert vistað net í færi ($nseen önnur sjást): veldu net á Wi-Fi-listanum"
        fi
      fi
    else nolk=0; fi
  fi
  # v2 (8 Dec): every stale flag (stuck internal restart, "busy" string lock, job locks) is handled by ONE reaper,
  # timed by /proc/uptime (300 s), with an incident; /run logs are capped at 2 MB (tmpfs).
  /bin/sh /etc/fb/reaper.sh; /bin/sh /etc/fb/logcap.sh; /bin/sh /etc/fb/backupcap.sh tick
  # v2: retry queued incidents every ~5 min while there are any (flush itself does nothing unless online)
  if [ -n "$($B ls /var/log/fb-incidents/queue/*.json 2>/dev/null | $B head -n 1)" ] && [ $(( ${wwn:=0} % 5 )) -eq 0 ]; then
    ( /bin/sh /etc/fb/incident.sh flush ) </dev/null >/dev/null 2>&1 &
  fi; wwn=$((wwn + 1))
  if [ -f /run/flight ] || [ -f /run/uplink-paused ] || $B grep -q '^busy' /run/wifi-state.txt 2>/dev/null; then
    bad=0
    if owner_flight || [ -f /run/uplink-paused ]; then ft=""; esc=0; rm -f $NOTE; fi   # the owner took over: nothing is scheduled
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
    # (3 Dec: the second channel-follow rule "chm" was removed; the one above, with the 8 s confirmation, does it)
    ha=$($B ps | $B grep -c "[h]ostapd /run")
    [ -f /run/ap-idle ] && ha=1   # resting on purpose (apidle.sh): the DHCP/DNS/web supervision below goes on
    if [ "$ha" -gt 0 ]; then
      if ! $B ps | $B grep -q "[a]dcount.sh"; then
        setsid /bin/sh /etc/adcount.sh </dev/null >>/var/log/adcount.log 2>&1 & $B sleep 1
        ev "Wi-Fi-vakt: teljari auglýsingavarnar hafði stöðvast, endurræstur"
      fi
      dns_ok=1
      dp=$($B ps | $B awk '/[d]nsmasq -k/{print $1; exit}')
      [ -n "$dp" ] || dns_ok=0
      if [ -n "$dp" ]; then
        # hung = it does not ANSWER (seen 24 Nov). 3 Dec: an active probe instead of the old "queue on UDP 53 twice" rule, which
        # could kill dnsmasq while it was busy loading the 230k-line blocklist. SERVFAIL/NXDOMAIN (uplink down) is an answer.
        # Start time = /run/dnsmasq-start (written by whoever starts it) or when this loop first saw the PID.
        [ "$dp" != "$dpl" ] && { dpl=$dp; dseen=$($B date +%s); }
        ds=$($B cat /run/dnsmasq-start 2>/dev/null); ds=${ds:-0}; [ "${dseen:-0}" -gt "$ds" ] && ds=$dseen
        if [ $(( $($B date +%s) - ds )) -ge 60 ] && ! dns_answers; then
          $B sleep 5; dns_answers || dns_ok=0
        fi
      fi
      if [ $dns_ok = 0 ]; then
        for p in $($B ps | $B awk '/[d]nsmasq -k/{print $1}'); do kill $p 2>/dev/null; done; $B sleep 2
        # 3 Dec (test): a hung/stopped dnsmasq ignores SIGTERM and keeps port 53, so the new one could not start
        for p in $($B ps | $B awk '/[d]nsmasq -k/{print $1}'); do kill -CONT $p 2>/dev/null; kill -9 $p 2>/dev/null; done; $B sleep 1
        $B date +%s > /run/dnsmasq-start
        [ -s /run/dns-servers.conf ] || printf 'server=1.1.1.1\nserver=8.8.8.8\n' > /run/dns-servers.conf   # dnsvakt.sh keeps it
        if [ -f /run/captive ]; then c=/run/dnsmasq-captive.conf; else c=/etc/dnsmasq-ap.conf; fi
        setsid /usr/sbin/dnsmasq -k -C $c $(/bin/sh /etc/adblock-strong.sh args $c) </dev/null >>/var/log/dnsmasq.log 2>&1 &
        dpl=""
        ev "Wi-Fi-vakt: DNS (nafnaþjónn) svaraði ekki, endurræstur"
      fi
    fi
    if ! $B ps | $B grep -q "[/]usr/sbin/webvakt"; then
      setsid /usr/sbin/webvakt </dev/null >>/var/log/webvakt.log 2>&1 &
      ev "Wi-Fi-vakt: vefviðmót hafði stöðvast, endurræst"
    fi
    # 2 Dec: uplink on a radar channel = Ferdanet cannot run there; restarting does not help (wifi-sta.sh said so)
    air=0; [ "$ha" -gt 0 ] && ap_air && air=1
    [ -f /run/ap-dfs-blocked ] && [ "$ip" -gt 0 ] && { ha=1; air=1; }
    [ -f /run/ap-idle ] && air=1   # resting is not a fault: no restart, no reboot ladder, no "Ferdanet niðri"
    # 3 Dec: ntfy when Ferdanet has been off the air for 5 min while the uplink works (once per episode; only if /etc/ntfy.conf)
    if [ "$ip" -gt 0 ] && [ "$air" = 0 ] && $B grep -q '^ok|' /run/netstate.txt 2>/dev/null; then
      read -r apu _ < /proc/uptime; apu=${apu%.*}; [ -n "$apd" ] || apd=$apu
      [ $((apu - apd)) -ge 300 ] && [ -z "$apn" ] && { apn=1; /bin/sh /etc/notify.sh "Ferdanet niðri" "Ferdanet er ekki í loftinu í meira en 5 mín. þótt ytra netið virki" 4; }
    else apd=""; apn=""; fi
    if [ "$ip" -gt 0 ] && [ "$air" = 1 ]; then bad=0; ft=""; esc=0; rm -f $NOTE
    else bad=$((bad + 1)); fi
    # a reboot is wanted but waits for the game/browser (or Ferdanet came back / the uplink went)
    if [ $esc = 1 ]; then
      if [ "$ip" -gt 0 ] && [ "$air" = 0 ]; then esc_try
      else esc=0; ft=""; bad=0; rm -f $NOTE; fi
    fi
    # address but the gateway has not answered for 10 min (keepalive: nolink "gátt svarar ekki"), and the
    # phone's Bluetooth tethering is not carrying us: a stuck association, restart like a lost link
    # (25 Nov night: home gateway gone 3-5 min, recovered alone; 10 min leaves room for that)
    if [ "$ip" -gt 0 ] && $B grep -q '^nolink|' /run/netstate.txt 2>/dev/null && [ ! -e /sys/class/net/bnep0 ]; then gw=$((gw + 1)); else gw=0; fi
    if [ $gw -ge 10 ]; then gw=0; bad=3; ip=gw; fi
    if [ $bad -ge 3 ] && [ $esc = 0 ]; then
      echo "WIFIWATCH restart (ip=$ip hostapd=$ha air=$air k=$k)" > /dev/kmsg
      if [ $k = 0 ]; then
        if [ "$ip" = gw ]; then ev "Wi-Fi-vakt: gáttin hefur ekki svarað í 10 mín., endurræsti Wi-Fi"
        else
          if [ "$ip" -gt 0 ]; then w="Ferdanet datt út"; else w="tenging við netið rofnaði"; fi
          ev "Wi-Fi-vakt: $w í 3 mín., endurræsti Wi-Fi"
        fi
      fi
      [ $k -gt 0 ] && : > /run/wifiwatch-retry    # wifi-sta.sh then skips its "Ferdanet uppi" line
      # 3 Dec ladder: the first restart is the normal one; once one restart in the last 20 min left Ferdanet down (ft), the next
      # ones also reload the wcn36xx driver (wifi-reload.sh: Wi-Fi down first, rmmod, load, Wi-Fi up). The reboot comes after
      # the third failed one (esc_try).
      now0=$($B date +%s); rc=0
      for t in $ft; do [ $((now0 - t)) -le 1200 ] && rc=$((rc + 1)); done
      if [ $rc -ge 1 ] && [ "$ip" != gw ] && [ -x /etc/wifi-reload.sh ]; then
        note reload "$now0"
        echo "WIFIWATCH driver reload (failed restarts: $rc)" > /dev/kmsg
        /bin/sh /etc/wifi-reload.sh "Wi-Fi-vakt: Ferdanet fór ekki í loftið, hleð Wi-Fi-reklinum upp á nýtt (tilraun $((rc + 1)) af 3)"
        rm -f $NOTE
      else
        /bin/sh /etc/flight.sh on quiet
        $B sleep 3
        /bin/sh /etc/flight.sh off quiet
      fi
      bad=0
      $B sleep 90
      rm -f /run/wifiwatch-retry
      if [ "$(ip -4 addr show wlan0 2>/dev/null | $B grep -c "inet ")" -gt 0 ]; then
        k=0
        if [ -f /run/ap-dfs-blocked ]; then
          ft=""; rm -f $NOTE   # radar channel: restarting cannot help, wifi-sta.sh has logged it; nothing is scheduled
        elif ap_up; then
          ev "Wi-Fi-vakt: tenging komin aftur"; ft=""; rm -f $NOTE
        else
          # uplink is back but Ferdanet is not on air: count the failed restart (only those of the last 20 min)
          now=$($B date +%s); nf=""; cnt=0
          for t in $ft $now; do if [ $((now - t)) -le 1200 ]; then nf="$nf $t"; cnt=$((cnt + 1)); fi; done; ft=$nf
          if [ $cnt -ge 3 ]; then esc_try
          else
            ev "Wi-Fi-vakt: Ferdanet fór ekki í loftið eftir endurræsingu (tilraun $cnt af 3), reyni aftur eftir um 3 mín."
            note retry $((now + 180))
          fi
        fi
      else
        # back off: 10, 20, 40, then every 60 min (24 Nov: 13 restarts in 2.5 h, log flood, heat)
        case $k in 0) w=10;; 1) w=20;; 2) w=40;; *) w=60;; esac
        if [ $k = 0 ]; then ev "Wi-Fi-vakt: ekkert þekkt net í færi, reyni aftur eftir $w mín."
        else ev "Wi-Fi-vakt: enn ekkert þekkt net, reyni áfram (næst eftir allt að 60 mín.)"; fi
        note retry $(($($B date +%s) + w * 60))
        k=$((k + 1))
        # wait, but stop early if Wi-Fi comes back by itself (wpa_supplicant keeps scanning)
        t=0; while [ $t -lt $((w * 60 - 90)) ]; do
          $B sleep 30; t=$((t + 30))
          owner_flight && break
          if [ "$(ip -4 addr show wlan0 2>/dev/null | $B grep -c "inet ")" -gt 0 ]; then ev "Wi-Fi-vakt: tenging komin aftur"; k=0; break; fi
        done
        rm -f $NOTE
      fi
    fi
  fi
  # 3 Dec: while a BSSID pin is active (bssid-pin.sh, only with /etc/bssid-pin) look at it every 15 s; otherwise the old 60 s sleep
  if [ -f /run/bssid-pin ]; then
    t=0; while [ $t -lt 60 ]; do $B sleep 15; /bin/sh /etc/bssid-pin.sh check; t=$((t + 15)); done
  else $B sleep 60; fi
done

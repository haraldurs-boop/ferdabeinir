#!/bin/sh
# Strong ad and tracker blocking for all traffic (1 Dec, owner's wish: "like Brave"), optional, off by default.
# HaGeZi Multi PRO in dnsmasq syntax (~230 000 names; "local=/name/" also blocks every subdomain) on top of the
# normal StevenBlack hosts list. Never used in captive (login page) mode.
#   adblock-strong.sh on | off      the switch on the ad-block page (downloads the list if it is missing)
#   adblock-strong.sh update        refresh (weekly, from blocklist-update.sh; only on a trusted network)
#   adblock-strong.sh args CONF     extra dnsmasq arguments for a start with config CONF (empty when off/captive)
#   adblock-strong.sh status        "on N" / "off"
# Download (3 Dec): /etc/fetch.sh = curl with certificate checking inside the Alpine chroot (busybox wget does not check TLS
# certificates). If that is not possible (chroot/curl/CA missing, bad certificate, clock) nothing is downloaded: the last good list
# stays and an event says why. No wget fallback.
# Safety on top of that: only lines "local=/<name>/" are kept, so a forged list can
# block names but never redirect them or change anything else in dnsmasq; refused if it would block a name we need
# (or a parent of one: local= blocks subdomains); names in /etc/blocklist-allow and their subdomains are removed.
B=/bin/busybox
URL=https://raw.githubusercontent.com/hagezi/dns-blocklists/main/dnsmasq/pro.txt
L=/etc/blocklist-strong.conf
FLAG=/etc/adblock-strong
STAMP=/etc/blocklist-strong.updated
ALLOW=/etc/blocklist-allow
MUST_RESOLVE="cp.cloudflare.com neverssl.com connectivitycheck.gstatic.com captive.apple.com www.google.com www.apple.com github.com raw.githubusercontent.com ruv.is login.tailscale.com controlplane.tailscale.com easylist-downloads.adblockplus.org adblock.gardar.net secure.fanboy.co.nz"   # 3 Dec: + the list hosts (fetch.sh resolves through dnsmasq)
ev() { /bin/sh /etc/ev.sh "$*"; }

fetch() {   # $1 = any: also on an untrusted network (the owner just switched it on)
  $B grep -q "^ok" /run/netstate.txt 2>/dev/null || return 1
  [ -f /run/captive ] && return 1
  if [ "$1" != any ]; then
    ssid=$($B printf "%b" "$(/usr/sbin/iw dev wlan0 link 2>/dev/null | $B sed -n "s/^[[:space:]]*SSID: //p")")
    $B grep -qxF "$ssid" /etc/blocklist-trusted 2>/dev/null || return 1
  fi
  rm -f /run/bls.dl /run/bls.new
  /bin/sh /etc/fetch.sh "$URL" /run/bls.dl 150 || { ev "Öflug auglýsingavörn: staðfest sókn mistókst ($($B cat /run/fetch.why 2>/dev/null)), held gamla listanum"; return 1; }
  sz=$($B stat -c %s /run/bls.dl 2>/dev/null); sz=${sz:-0}
  if [ "$sz" -lt 2000000 ] || [ "$sz" -gt 30000000 ]; then rm -f /run/bls.dl; ev "Öflug auglýsingavörn: náði ekki í listann (stærð $sz)"; return 1; fi
  {
    echo "# Ferðabeinir strong blocklist, from $URL, $($B date -u '+%Y-%m-%d %H:%M') UTC (only local=/name/ lines kept)"
    $B awk -v af=$ALLOW 'BEGIN { while ((getline l < af) > 0) { gsub(/[ \t\r]/, "", l); if (l != "" && l !~ /^#/) a[tolower(l)] = 1 } }
      /^local=\/[A-Za-z0-9._-]+\/$/ { n = tolower(substr($0, 8, length($0) - 8)); m = n
        while (1) { if (m in a) next; i = index(m, "."); if (i == 0) break; m = substr(m, i + 1) }
        print "local=/" n "/" }' /run/bls.dl
  } > /run/bls.new
  rm -f /run/bls.dl
  new=$($B grep -c '^local=' /run/bls.new)
  [ "$new" -ge 50000 ] || { rm -f /run/bls.new; ev "Öflug auglýsingavörn: listi hafnaður (aðeins $new lén)"; return 1; }
  for d in $MUST_RESOLVE; do   # the name itself or any parent of it
    n=$d; while :; do
      $B grep -qxF "local=/$n/" /run/bls.new && { rm -f /run/bls.new; ev "Öflug auglýsingavörn: listi hafnaður (lokaði á $n)"; return 1; }
      case "$n" in *.*) n=${n#*.};; *) break;; esac
    done
  done
  $B mv /run/bls.new $L; chmod 644 $L; $B date +%s > $STAMP
  return 0
}

restart_dnsmasq() {   # pick up the change (a SIGHUP does not reread conf files)
  [ -f /run/captive ] && return 0
  p=$($B cat /run/dnsmasq.pid 2>/dev/null); [ -n "$p" ] && kill "$p" 2>/dev/null
  n=0; while $B pidof dnsmasq >/dev/null && [ $n -lt 5 ]; do $B sleep 1; n=$((n + 1)); done
  setsid /usr/sbin/dnsmasq -k -C /etc/dnsmasq-ap.conf $(/bin/sh /etc/adblock-strong.sh args /etc/dnsmasq-ap.conf) </dev/null >>/var/log/dnsmasq.log 2>&1 &
  $B sleep 2
  $B nslookup cp.cloudflare.com 127.0.0.1 2>/dev/null | $B grep -q "Address.*[1-9]"   # still resolving?
}

case "$1" in
  args)
    [ -f $FLAG ] && [ -s $L ] && [ ! -f /run/captive ] && [ "$2" != /run/dnsmasq-captive.conf ] && [ "$2" != /run/dnsmasq-nofilter.conf ] && echo "--conf-file=$L" ;;   # 8 Dec: none during an ad-block pause
  on)
    : > $FLAG
    if [ ! -s $L ]; then fetch any || { rm -f $FLAG; ev "Öflug auglýsingavörn: gat ekki kveikt (listinn náðist ekki)"; exit 1; }; fi
    if restart_dnsmasq; then ev "Öflug auglýsingavörn: kveikt ($($B grep -c '^local=' $L) lén)"
    else rm -f $FLAG; restart_dnsmasq; ev "Öflug auglýsingavörn: nafnaþjónninn svaraði ekki, slökkt aftur"; exit 1; fi ;;
  off)
    rm -f $FLAG; restart_dnsmasq; ev "Öflug auglýsingavörn: slökkt" ;;
  update)
    [ -f $FLAG ] || exit 0
    last=$($B cat $STAMP 2>/dev/null); now=$($B date +%s)
    [ $((now - ${last:-0})) -ge 604800 ] || exit 0
    fetch && restart_dnsmasq ;;
  reallow)   # /etc/blocklist-allow changed: remove those names (and subdomains) from the strong list too
    [ -s $L ] || exit 0
    $B awk -v af=$ALLOW 'BEGIN { while ((getline l < af) > 0) { gsub(/[ \t\r]/, "", l); if (l != "" && l !~ /^#/) a[tolower(l)] = 1 } }
      /^local=/ { n = substr($0, 8, length($0) - 8); m = n; while (1) { if (m in a) next; i = index(m, "."); if (i == 0) break; m = substr(m, i + 1) } }
      { print }' $L > $L.tmp && $B mv $L.tmp $L && chmod 644 $L
    [ -f $FLAG ] && restart_dnsmasq ;;
  status)
    if [ -f $FLAG ] && [ -s $L ]; then echo "on $($B grep -c '^local=' $L)"; else echo off; fi ;;
  *) echo "usage: adblock-strong.sh on|off|update|args CONF|status"; exit 2 ;;
esac
exit 0

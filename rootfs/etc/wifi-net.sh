#!/bin/sh
# Uplink Wi-Fi management.
#   scan            -> /run/wifi-scan.txt  ("signal<TAB>ssid", strongest first, max 15)
#   connect         -> reads /run/wifi-req.ssid and /run/wifi-req.psk (empty psk = open network),
#                      adds the network with top priority, restarts Wi-Fi (STA + AP), rolls back if no IP in 90 s.
#   forget          -> reads /run/wifi-req.forget, removes that network (password) and its recipe.
#                      The current connection stays up until the next restart of Wi-Fi.
#   disconnect      -> leave the uplink network (not forgotten); Ferdanet stays up. /run/uplink-paused
#                      keeps the watchdog from reconnecting until a network is chosen again.
#   lock | unlock   -> (29 Nov) stay on the access point we are connected to now (no roaming between the
#                      hotel's transmitters, which restarts Ferdanet when the channel changes), or roam again.
#                      Saved in the network's block (bssid=), list of locked networks in /etc/wifi-locks.
#   status          -> /run/wifi-state.txt (ok|fail|busy and a message)
B=/bin/busybox
export PATH=/bin:/sbin:/usr/sbin
CONF=/etc/wpa_supplicant/wpa_supplicant.conf
# 3 Dec: the global sync runs only every 10 min now (keepalive.sh). The saved networks (passwords!) and the owner's locks must survive a power cut:
# fsync the file and its directory after every change of them.
persist() { $B fsync "$@" 2>/dev/null; }
state() { echo "$1|$2" > /run/wifi-state.txt; }
cur_ssid() { $B printf "%b" "$(/usr/sbin/iw dev wlan0 link 2>/dev/null | $B sed -n 's/^[[:space:]]*SSID: //p')"; }
save_list() { $B sed -n 's/^[[:space:]]*ssid="\(.*\)"$/\1/p' $CONF > /run/wifi-saved.txt; }
# block-wise edits of the wpa config (network blocks are not separated by blank lines)
drop_ssid() {  # print config without the block for SSID $1
  $B awk -v s="$1" '
    /^network=\{/ {inb=1; buf=$0 "\n"; m=0; next}
    inb { v=$0; if (v ~ /^[ \t]*ssid="/) { sub(/^[ \t]*ssid="/,"",v); sub(/"[ \t]*$/,"",v); if (v==s) m=1 }
          buf=buf $0 "\n"; if ($0 ~ /^}/) { if (!m) printf "%s", buf; inb=0 }; next }
    {print}' $CONF
}
prefer_ssid() {  # print config with priority=10 for SSID $1 and priority=1 for the others
  $B awk -v s="$1" '
    /^network=\{/ {inb=1; buf=$0 "\n"; m=0; next}
    inb { if ($0 ~ /^[ \t]*priority=/) next
          v=$0; if (v ~ /^[ \t]*ssid="/) { sub(/^[ \t]*ssid="/,"",v); sub(/"[ \t]*$/,"",v); if (v==s) m=1 }
          if ($0 ~ /^}/) { printf "%s priority=%d\n}\n", buf, (m ? 10 : 1); inb=0; next }
          buf=buf $0 "\n"; next }
    {print}' $CONF
}
set_bssid() {  # print config with bssid=$2 (empty = none) in the block for SSID $1
  $B awk -v s="$1" -v b="$2" '
    /^network=\{/ {inb=1; buf=$0 "\n"; m=0; next}
    inb { if ($0 ~ /^[ \t]*bssid=/) next
          v=$0; if (v ~ /^[ \t]*ssid="/) { sub(/^[ \t]*ssid="/,"",v); sub(/"[ \t]*$/,"",v); if (v==s) m=1 }
          if ($0 ~ /^}/) { if (m && b != "") buf = buf " bssid=" b "\n"; printf "%s}\n", buf; inb=0; next }
          buf=buf $0 "\n"; next }
    {print}' $CONF
}
# one network block (29 Nov: one function, so selftest checks exactly what connect writes)
# No bgscan (29 Nov, after review): on one radio a roam to another channel takes Ferdanet down, and the
# background scans add delay on Ferdanet. wpa_supplicant still moves on when the current AP is lost.
#   net_block SSID PSK USER    (USER set: 802.1X; PSK empty: open network)
net_block() {
  if [ -n "$3" ]; then
    # 802.1X (eduroam, hotels, work): PEAP or TTLS with MSCHAPv2, the common case. The server
    # certificate is not checked (no CA bundle on the router), so a fake network with the same
    # name could collect the login: the screen says so before connecting.
    printf 'network={\n ssid="%s"\n key_mgmt=WPA-EAP\n eap=PEAP TTLS\n identity="%s"\n password="%s"\n phase2="auth=MSCHAPV2"\n}\n' "$1" "$3" "$2"
  elif [ -n "$2" ]; then
    printf 'network={\n ssid="%s"\n psk="%s"\n key_mgmt=WPA-PSK\n}\n' "$1" "$2"
  else
    printf 'network={\n ssid="%s"\n key_mgmt=NONE\n}\n' "$1"
  fi
}
# 8 Dec: the commands that change the radio run under net.lock (fb_net_guard); scans and lists do not need it
case "$1" in connect|rejoin|disconnect|forget|lock|unlock)
  fb_on_lock_busy() { state fail "Önnur Wi-Fi-aðgerð er í gangi. Reyndu aftur eftir smástund"; }
  . ${FB_LIB:-/etc/fb/lib.sh}; B=/bin/busybox; fb_net_guard "$0" "$@" ;;
esac
case "$1" in
  selftest)   # every kind of block wpa_supplicant must accept (used by the test bench)
    t=/run/wpa-selftest.conf; echo "ctrl_interface=/run/wpa" > $t
    net_block "Próf net 1" "lykilord123" "" >> $t; net_block "Opið net" "" "" >> $t; net_block "Vinna" "leyni" "notandi@x.is" >> $t
    if /bin/sh /etc/wpa-check.sh $t; then echo "selftest ok"; rm -f $t; else echo "selftest FAIL"; rm -f $t; exit 1; fi ;;
  unlock)   # 29 Nov review: works without a link (a locked access point that disappeared left no way back)
    W="/usr/sbin/wpa_cli -p /run/wpa -i wlan0"
    $B sed '/^[[:space:]]*bssid=/d' $CONF > /run/wpa.conf.tmp && cp /run/wpa.conf.tmp $CONF && chmod 600 $CONF && rm -f /run/wpa.conf.tmp; persist $CONF /etc/wpa_supplicant
    for id in $($W list_networks 2>/dev/null | $B awk 'NR > 1 {print $1}'); do $W set_network "$id" bssid any >/dev/null 2>&1; done
    $W reassociate >/dev/null 2>&1
    rm -f /etc/wifi-locks; persist /etc
    state ok "Lás opnaður"; /bin/sh /etc/ev.sh "Wi-Fi: sendilás opnaður" ;;
  lock)
    W="/usr/sbin/wpa_cli -p /run/wpa -i wlan0"
    SSID=$(cur_ssid); ID=$($W status 2>/dev/null | $B sed -n 's/^id=//p')
    BS=$(/usr/sbin/iw dev wlan0 link 2>/dev/null | $B awk '/^Connected to/ {print $3}')
    [ -n "$SSID" ] && [ -n "$ID" ] && [ -n "$BS" ] || { state fail "Ekki tengt neti"; exit 1; }
    case "$SSID" in *\"*|*\\*) state fail "Nafn netsins er óvenjulegt, get ekki læst"; exit 1;; esac
    nb=$BS
    $W set_network "$ID" bssid "${nb:-any}" >/dev/null           # takes effect now, without reconnecting
    set_bssid "$SSID" "$nb" > /run/wpa.conf.tmp && cp /run/wpa.conf.tmp $CONF && chmod 600 $CONF && rm -f /run/wpa.conf.tmp; persist $CONF /etc/wpa_supplicant
    $B grep -vxF -e "$SSID" /etc/wifi-locks 2>/dev/null > /run/wl.tmp; echo "$SSID" >> /run/wl.tmp
    $B mv /run/wl.tmp /etc/wifi-locks; persist /etc/wifi-locks /etc
    state ok "Læst á þennan sendi"; /bin/sh /etc/ev.sh "Wi-Fi: læst á núverandi sendi (netið $SSID)" ;;
  scan|scan-again)
    # A scan takes ~7 s at home and longer where there are many networks (and passive 5 GHz channels);
    # the driver refuses one while wpa_supplicant is scanning. So: up to 25 s, up to 3 tries, and
    # networks seen in the last 3 minutes stay on the list (25 Nov field test: lists came back empty
    # when a slow scan was cut at 10 s). Each network also gets its security: open, psk, sae, eap, wep.
    state busy "Skanna..."
    now=$($B date +%s)
    # 29 Nov (review): scan through wpa_supplicant when it runs; "iw scan" next to it collides in the driver
    # (EBUSY, empty results). wpa_cli serialises our scan with its own. iw stays as the fallback.
    W="/usr/sbin/wpa_cli -p /run/wpa -i wlan0"; viawpa=0
    if $B pidof wpa_supplicant >/dev/null && $W ping 2>/dev/null | $B grep -q PONG; then
      $W bss_flush 0 >/dev/null 2>&1   # only this scan's results
      n=0; until [ "$($W scan 2>/dev/null)" = OK ] || [ $n -ge 5 ]; do $B sleep 2; n=$((n + 1)); done
      last=-1; n=0
      while [ $n -lt 20 ]; do $B sleep 1; n=$((n + 1))
        c=$($W scan_results 2>/dev/null | $B awk 'NR > 1' | $B wc -l)
        [ $n -ge 5 ] && [ "$c" -gt 0 ] && [ "$c" = "$last" ] && break; last=$c
      done
      $W scan_results 2>/dev/null > /run/wifi-scan.raw
      $B awk 'NR > 1' /run/wifi-scan.raw | $B grep -q . && viawpa=1
    fi
    if [ $viawpa = 1 ]; then
      $B awk -F '\t' -v now="$now" 'NR > 1 && $5 != "" && $5 !~ /\\x00/ {
        f = $4; sec = (f ~ /EAP/) ? "eap" : (f ~ /PSK/) ? "psk" : (f ~ /SAE/) ? "sae" : (f ~ /WEP/) ? "wep" : "open"
        print $3 "\t" $5 "\t" sec "\t" now "\t" $2 }' /run/wifi-scan.raw > /run/wifi-scan.new
    else
    ok=0; try=0
    while [ $try -lt 3 ] && [ $ok = 0 ]; do
      try=$((try + 1))
      ( /usr/sbin/iw dev wlan0 scan > /run/wifi-scan.raw 2>/run/wifi-scan.err ) & P=$!
      n=0; while kill -0 $P 2>/dev/null && [ $n -lt 25 ]; do $B sleep 1; n=$((n + 1)); done
      kill -0 $P 2>/dev/null && kill $P 2>/dev/null
      if $B grep -q "^BSS" /run/wifi-scan.raw 2>/dev/null; then ok=1; else $B sleep 3; fi
    done
    [ $ok = 1 ] || /usr/sbin/iw dev wlan0 scan dump > /run/wifi-scan.raw 2>/dev/null
    $B awk -v now="$now" '
      function flush(   sec) {
        if (ssid == "" || ssid ~ /\\x00/) return
        sec = eap ? "eap" : rsn ? (psk ? "psk" : (sae ? "sae" : "psk")) : (priv ? "wep" : "open")
        print sig "\t" ssid "\t" sec "\t" now "\t" freq
      }
      /^BSS / { flush(); sig = ""; ssid = ""; freq = ""; rsn = 0; eap = 0; sae = 0; psk = 0; priv = 0; next }
      /^[ \t]*freq:/ { freq = $2 + 0 }
      /^[ \t]*signal:/ { sig = $2 }
      /^[ \t]*SSID:/ { v = $0; sub(/^[ \t]*SSID: ?/, "", v); ssid = v }
      /capability:.*Privacy/ { priv = 1 }
      /^[ \t]*(RSN|WPA):/ { rsn = 1 }
      /Authentication suites:/ { if ($0 ~ /802\.1X/) eap = 1; if ($0 ~ /PSK/) psk = 1; if ($0 ~ /SAE/) sae = 1 }
      END { flush() }' /run/wifi-scan.raw > /run/wifi-scan.new
    fi
    # 29 Nov: "evil twin" check: the same name both open and with a password in this scan. A saved network
    # with a password never joins the open one (wpa_supplicant requires the key), but the owner should know.
    $B awk -F "\t" '{ if ($3 == "open") o[$2] = 1; else if ($3 != "") l[$2] = 1 } END { for (n in o) if (n in l) print n }' \
      /run/wifi-scan.new > /run/wifi-twins
    while IFS= read -r tw; do
      $B grep -qxF -e "$tw" /run/wifi-twins.told 2>/dev/null && continue
      echo "$tw" >> /run/wifi-twins.told
      /bin/sh /etc/ev.sh "Árásarvakt: opinn tvífari af $(/bin/sh /etc/fall.sh dat "$tw") fannst (sama nafn, ekkert lykilorð). Ég tengist honum ekki"
    done < /run/wifi-twins
    # merge with the last 3 minutes; a network seen now keeps its newest signal
    $B cat /run/wifi-scan.new /run/wifi-scan.cache 2>/dev/null \
      | $B awk -F "\t" -v now="$now" '$4 + 0 >= now - 180' \
      | $B sort -t "	" -k4,4rn -k1,1rn > /run/wifi-scan.all
    $B awk -F "\t" '!seen[$2]++' /run/wifi-scan.all > /run/wifi-scan.cache.tmp
    $B mv /run/wifi-scan.cache.tmp /run/wifi-scan.cache
    # 4th column: bands the network was seen on (2, 5 or 25 = both), from all cached sightings
    $B awk -F "\t" 'NR == FNR { b[$2] = b[$2] ($5 + 0 >= 4900 ? "5" : $5 + 0 > 0 ? "2" : ""); next }
      { x = b[$2]; band = (x ~ /2/ ? "2" : "") (x ~ /5/ ? "5" : ""); print $1 "\t" $2 "\t" $3 "\t" band }' \
      /run/wifi-scan.all /run/wifi-scan.cache | $B sort -t "	" -k1,1 -rn | $B head -n 30 > /run/wifi-scan.tmp
    $B mv /run/wifi-scan.tmp /run/wifi-scan.txt
    c=$($B grep -c . /run/wifi-scan.txt)
    save_list
    # 29 Nov field test: after a VPN switch the scan found nothing although 4 networks were near, and only a reboot
    # helped. An empty scan now restarts Wi-Fi once (at most every 10 min) and scans again by itself.
    if [ "$c" = 0 ] && [ ! -f /run/flight ] && [ "$1" != scan-again ]; then
      last=$($B cat /run/scan-heal 2>/dev/null); now2=$($B date +%s)
      if [ $((now2 - ${last:-0})) -ge 600 ]; then
        echo $now2 > /run/scan-heal; state busy "Fann engin net: endurhleð Wi-Fi og skanna aftur..."
        /bin/sh /etc/wifi-reload.sh "Wi-Fi: skönnun fann engin net, endurhlóð Wi-Fi-reklinum"; $B sleep 25
        exec /bin/sh /etc/wifi-net.sh scan-again
      fi
    fi
    if [ "$c" -gt 0 ]; then state ok "Skönnun lokið: $c net"; else state ok "Skönnun fann engin net. Reyndu aftur eftir smá stund"; fi ;;
  rejoin)   # 8 Dec (trip, airport): connected to the network but no internet (session expired, login page came back).
            # Before, choosing the network only said "already connected". Re-associate, renew DHCP and probe again.
    was=$($B cat /run/uplink-ssid 2>/dev/null)
    state busy "Tengist aftur${was:+ við $(/bin/sh /etc/fall.sh acc "$was")}"
    rm -f /run/uplink-paused
    /usr/sbin/wpa_cli -p /run/wpa -i wlan0 reassociate >/dev/null 2>&1
    n=0; until /usr/sbin/iw dev wlan0 link 2>/dev/null | $B grep -q "freq:" || [ $n -ge 15 ]; do $B sleep 1; n=$((n + 1)); done
    p=$($B cat /run/udhcpc.wlan0.pid 2>/dev/null); [ -n "$p" ] && kill -USR1 "$p" 2>/dev/null   # renew the lease
    $B sleep 4; : > /run/probe-now
    p=$($B cat /run/dnsmasq.pid 2>/dev/null); [ -n "$p" ] && kill -HUP "$p" 2>/dev/null       # forget cached answers
    /bin/sh /etc/ev.sh "Wi-Fi: tengdist aftur${was:+ við $(/bin/sh /etc/fall.sh acc "$was")} að beiðni eiganda (ekkert internet)"
    state done "Tengt aftur. Ef netið vill innskráningu birtist hún eftir smástund" ;;
  disconnect)
    : > /run/uplink-paused
    /bin/sh /etc/bssid-pin.sh unpin "aftengt af eiganda"
    for p in $($B ps | $B awk '/[w]pa_supplicant /{print $1}') $($B cat /run/udhcpc.wlan0.pid 2>/dev/null); do kill $p 2>/dev/null; done
    ip -4 addr flush dev wlan0 2>/dev/null
    was=$($B cat /run/uplink-ssid 2>/dev/null); rm -f /run/uplink-ssid
    : > /run/probe-now
    state done "Aftengt${was:+ frá $(/bin/sh /etc/fall.sh dat "$was")}. Veldu net til að tengjast aftur"
    /bin/sh /etc/ev.sh "Wi-Fi: aftengt${was:+ frá $(/bin/sh /etc/fall.sh dat "$was")} (beinirinn í hvíld, Ferdanet áfram uppi)" ;;
  connect)
    rm -f /run/uplink-paused
    : > /run/netid-trust; rm -f /run/netid-blocked   # v2: chosen on the screen = trusted (fb/netid.sh learns it)
    SSID=$($B head -c 32 /run/wifi-req.ssid 2>/dev/null | $B tr -d '\n')
    PSK=$($B head -c 63 /run/wifi-req.psk 2>/dev/null | $B tr -d '\n')
    USR=$($B head -c 64 /run/wifi-req.user 2>/dev/null | $B tr -d '\n')   # set only for 802.1X (username) networks
    rm -f /run/wifi-req.ssid /run/wifi-req.psk /run/wifi-req.user
    case "$SSID$PSK$USR" in *\"*|*\\*) state fail "Ógild tákn í nafni eða lykilorði"; exit 1;; esac
    [ -z "$SSID" ] && { state fail "Ekkert net valið"; exit 1; }
    if [ -z "$USR" ] && [ -n "$PSK" ] && [ ${#PSK} -lt 8 ]; then state fail "Lykilorð of stutt (minnst 8)"; exit 1; fi
    if [ -n "$USR" ] && [ -z "$PSK" ]; then state fail "Lykilorð vantar"; exit 1; fi
    state busy "Tengist $SSID..."
    /bin/sh /etc/bssid-pin.sh unpin "annað net valið"   # 3 Dec: owner (or failover) changes network: no BSSID pin
    # 30 Nov: step card on the screen (progress.sh); "Hætta við" there writes /run/progress-cancel
    trap '/bin/sh /etc/progress.sh end connect' EXIT
    pg() { /bin/sh /etc/progress.sh step connect "$@"; }
    /bin/sh /etc/progress.sh begin connect 180 4 "Tengist $SSID" connect; pg 1 "Undirbý tenginguna"
    cp $CONF /run/wpa.conf.bak
    if [ -z "$PSK" ] && $B grep -qF "ssid=\"$SSID\"" $CONF; then
      prefer_ssid "$SSID" > /run/wpa.conf.new        # known network: keep its credentials
    else
      drop_ssid "$SSID" > /run/wpa.conf.tmp
      net_block "$SSID" "$PSK" "$USR" >> /run/wpa.conf.tmp
      cp /run/wpa.conf.tmp $CONF && rm -f /run/wpa.conf.tmp; persist $CONF
      prefer_ssid "$SSID" > /run/wpa.conf.new
    fi
    if ! /bin/sh /etc/wpa-check.sh /run/wpa.conf.new > /run/wpa-check.why; then   # never write a config wpa_supplicant cannot read
      state fail "Stillingar fyrir netið voru gallaðar, ekkert breytt"; /bin/sh /etc/ev.sh "Netskipti: gallaðar stillingar fyrir $SSID, hætt við ($($B head -n 1 /run/wpa-check.why))"
      rm -f /run/wpa.conf.new; exit 1; fi
    cp /run/wpa.conf.new $CONF && chmod 600 $CONF && rm -f /run/wpa.conf.new; persist $CONF /etc/wpa_supplicant
    # 29 Nov (review): a network on Ferdanet's own channel needs no restart. wpa_supplicant re-reads the config,
    # picks the network, udhcpc asks for a new address; Ferdanet stays up (5-15 s instead of 90-160 s).
    # Anything else, or no success within 30 s, falls back to the full restart below.
    W="/usr/sbin/wpa_cli -p /run/wpa -i wlan0"
    apf=$(/usr/sbin/iw dev ap0 info 2>/dev/null | $B sed -n 's/.*channel [0-9]* (\([0-9]*\) MHz).*/\1/p')
    tf=$($W scan_results 2>/dev/null | $B awk -F '\t' -v t="$SSID" 'NR > 1 && $5 == t {print $2}' | $B sort -u)
    if [ -n "$apf" ] && echo "$tf" | $B grep -qx "$apf" && $W ping 2>/dev/null | $B grep -q PONG; then
      state busy "Tengist $SSID án þess að Ferdanet detti út..."
      pg 3 "Tengist án þess að Ferdanet detti út"
      $W reconfigure >/dev/null
      id=$($W list_networks 2>/dev/null | $B awk -F '\t' -v t="$SSID" 'NR > 1 && $2 == t {print $1; exit}')
      [ -n "$id" ] && $W select_network "$id" >/dev/null
      q=0
      while [ $q -lt 30 ]; do $B sleep 2; q=$((q + 2))
        if [ "$(cur_ssid)" = "$SSID" ]; then
          up=$($B cat /run/udhcpc.wlan0.pid 2>/dev/null); [ -n "$up" ] && { kill -USR2 $up; $B sleep 1; kill -USR1 $up; }
          r=0; while [ $r -lt 15 ]; do $B sleep 1; r=$((r + 1))
            IP=$($B ip -4 addr show wlan0 2>/dev/null | $B awk '/inet /{print $2}'); [ -n "$IP" ] && break; done
          if [ -n "$IP" ]; then
            fp=$($B cat /run/fn-prefix 2>/dev/null)
            case "$IP" in "$fp".*) break;; esac   # same address range as Ferdanet: needs the full bring-up
            $W enable_network all >/dev/null   # select_network disabled the others for this session
            printf '%s\n' "$SSID" > /run/uplink-ssid; rm -f /run/uplink-q.env /run/speedtest.txt /run/dot-status /run/wifi-pick
            cp -p $CONF /etc/wpa_supplicant/last-good.conf; persist /etc/wpa_supplicant/last-good.conf; rm -f /run/wpa.conf.bak; save_list
            state ok "Tengt: $SSID"; /bin/sh /etc/ev.sh "Netskipti: tengt við $(/bin/sh /etc/fall.sh acc "$SSID") án endurræsingar (Ferdanet hélst uppi)"
            : > /run/probe-now; ( /bin/sh /etc/qos.sh apply ) </dev/null >/dev/null 2>&1 &   # keepalive checks within 5 s
            exit 0
          fi
          break
        fi
      done
      $W enable_network all >/dev/null
      state busy "Tengist $SSID (endurræsi Wi-Fi)..."
      pg 1 "Endurræsi Wi-Fi"
    fi
    : > /run/wifi-pick    # wifi-sta.sh: skip the 5 GHz-first window, the chosen network may be 2.4 GHz only
    /bin/sh /etc/flight.sh on quiet >/dev/null 2>&1; $B sleep 3; /bin/sh /etc/flight.sh off quiet >/dev/null 2>&1
    # 29 Nov field test: bring-up plus DHCP can take ~90 s, and the old 90 s limit rolled back connections that
    # were just succeeding ("failed" but connected). Now 150 s, the screen counts, and a last check before rollback.
    # 29 Nov: say which step we are at (from wpa_supplicant's log), and stop early on a wrong password
    T0=$($B date +%s); export SSID
    phase() {   # prints: search | assoc | auth | dhcp | wrongkey | reject  (only this attempt's log, only this SSID)
      L=""; for f in /var/log/wpa.log /var/log/wpa-5g.log; do [ -f $f ] && [ "$($B stat -c %Y $f)" -ge "$T0" ] && L="$L $f"; done
      [ -n "$L" ] || { echo search; return; }
      $B cat $L | $B awk 'BEGIN { t = ENVIRON["SSID"]; st = "search"; wk = 0 }
        /SSID=\x27/ { s = $0; sub(/.*SSID=\x27/, "", s); sub(/\x27.*/, "", s); mine = (s == t) }
        mine && /Trying to (authenticate|associate)/ { if (st == "search") st = "assoc" }
        mine && /Associated with/ { st = "auth" }
        mine && /WRONG_KEY|4-Way Handshake failed|pre-shared key may be incorrect/ { wk++ }
        mine && /CTRL-EVENT-ASSOC-REJECT/ { rj = 1 }
        mine && /CTRL-EVENT-CONNECTED/ { st = "dhcp" }
        END { if (wk >= 2) print "wrongkey"; else if (rj && st != "dhcp") print "reject"; else print st }'
    }
    why=""
    n=0
    while [ $n -lt 30 ]; do
      i=0; while [ $i -lt 5 ] && [ ! -f /run/progress-cancel ]; do $B sleep 1; i=$((i+1)); done
      n=$((n+1))
      [ -f /run/progress-cancel ] && { why="hætt við"; break; }
      case "$(phase)" in
        search) state busy "Leita að $SSID... ($((n * 5)) s)"; pg 2 "Leita að $SSID" ;;
        assoc)  state busy "Tengist $SSID... ($((n * 5)) s)"; pg 3 "Tengist $SSID" ;;
        auth)   state busy "Staðfesti lykilorð... ($((n * 5)) s)"; pg 3 "Staðfesti lykilorðið" ;;
        dhcp)   state busy "Tengt, bíð eftir vistfangi frá netinu... ($((n * 5)) s)"; pg 4 "Tengt, bíð eftir vistfangi" ;;
        wrongkey) why="rangt lykilorð"; break ;;
        reject) [ $n -ge 6 ] && { why="netið hafnaði tengingunni"; break; }; state busy "Netið hafnaði, reyni aftur... ($((n * 5)) s)"; pg 3 "Netið hafnaði, reyni aftur" ;;
      esac
      IP=$($B ip -4 addr show wlan0 2>/dev/null | $B awk '/inet /{print $2}')
      if [ -n "$IP" ] && [ "$(cur_ssid)" = "$SSID" ]; then state ok "Tengt: $SSID"; /bin/sh /etc/ev.sh "Netskipti: tengt við $(/bin/sh /etc/fall.sh acc "$SSID")"; rm -f /run/wpa.conf.bak; rm -f /run/wifi-pick; save_list; exit 0; fi
    done
    IP=$($B ip -4 addr show wlan0 2>/dev/null | $B awk '/inet /{print $2}')
    [ "$why" = "hætt við" ] && IP=""   # the owner cancelled: go back to the previous network even if this one answered
    if [ -n "$IP" ] && [ "$(cur_ssid)" = "$SSID" ]; then state ok "Tengt: $SSID"; rm -f /run/wpa.conf.bak /run/wifi-pick; save_list; exit 0; fi
    if [ "$why" != "hætt við" ] && [ "$(cur_ssid)" = "$SSID" ]; then   # associated but no address yet: keep it, DHCP may still answer
      state ok "Tengt við $SSID en ekkert IP-vistfang enn (netið svarar hægt)"; rm -f /run/wpa.conf.bak /run/wifi-pick; save_list
      /bin/sh /etc/ev.sh "Netskipti: tengdist við $(/bin/sh /etc/fall.sh acc "$SSID") en netið gaf ekki vistfang á 150 s"; exit 0; fi
    [ -z "$why" ] && case "$(phase)" in search) why="netið fannst ekki (of langt í burtu?)";; assoc|auth) why="tenging náðist ekki";; dhcp) why="netið gaf ekki vistfang";; esac
    # rollback
    rm -f /run/wifi-pick
    cp /run/wpa.conf.bak $CONF && chmod 600 $CONF; persist $CONF /etc/wpa_supplicant
    /bin/sh /etc/progress.sh begin connect 60 2 "Endurheimti fyrra net"; pg 1 "Endurræsi Wi-Fi"
    /bin/sh /etc/flight.sh on quiet >/dev/null 2>&1; $B sleep 3; /bin/sh /etc/flight.sh off quiet >/dev/null 2>&1
    pg 2 "Tengist fyrra neti"
    $B sleep 2; n=0; while [ -f /run/wifi-sta.pid ] && [ $n -lt 60 ]; do $B sleep 1; n=$((n+1)); done   # bring-up finished
    if [ "$why" = "hætt við" ]; then
      state done "Hætt við. Fyrra net endurheimt"; /bin/sh /etc/ev.sh "Netskipti: hætt við tengingu við $(/bin/sh /etc/fall.sh acc "$SSID"), fyrra net endurheimt"; exit 0
    fi
    state fail "Tenging mistókst: ${why:-óþekkt ástæða}. Fyrra net endurheimt"; /bin/sh /etc/ev.sh "Netskipti: tenging við $(/bin/sh /etc/fall.sh acc "$SSID") mistókst (${why:-óþekkt ástæða}), fyrra net endurheimt" ;;
  forget)
    SSID=$($B head -c 32 /run/wifi-req.forget 2>/dev/null | $B tr -d '\n')
    rm -f /run/wifi-req.forget
    case "$SSID" in ""|*\"*|*\\*) state fail "Ekkert net til að gleyma"; exit 1;; esac
    $B grep -qF "ssid=\"$SSID\"" $CONF || { state fail "$SSID er ekki vistað"; exit 1; }
    drop_ssid "$SSID" > /run/wpa.conf.tmp && cp /run/wpa.conf.tmp $CONF && chmod 600 $CONF && rm -f /run/wpa.conf.tmp; persist $CONF /etc/wpa_supplicant
    /bin/sh /etc/recipe.sh forget "$SSID"
    $B grep -vxF -e "$SSID" /etc/wifi-locks 2>/dev/null > /run/wl.tmp; $B mv /run/wl.tmp /etc/wifi-locks; persist /etc/wifi-locks /etc
    save_list
    state done "Gleymt: $SSID"
    /bin/sh /etc/ev.sh "Wi-Fi: netinu $SSID gleymt" ;;
esac

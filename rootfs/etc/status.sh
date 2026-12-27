#!/bin/sh
# Writes the on-screen status every 5 s; fbtext redraws /run/screen.txt (Latin-1 font, UTF-8 input).
B=/bin/busybox
export PATH=/bin:/sbin:/usr/sbin
. /etc/hw.sh
# 2 Dec: Ferdanet really on air = hostapd runs, ap0 is up and the LAST state line of its log is AP-ENABLED (a failed
# start, e.g. a radar channel, leaves an old AP-ENABLED line above AP-DISABLED / "Failed to set beacon"). fbtext's
# ap_on_air() and wifiwatch.sh use the same rule.
ap_air() { $B pidof hostapd >/dev/null 2>&1 && [ "$($B cat /sys/class/net/ap0/operstate 2>/dev/null)" = up ] &&
  $B grep -E 'AP-ENABLED|AP-DISABLED|nitialization failed|Failed to set beacon' /var/log/hostapd.log 2>/dev/null | $B tail -n 1 | $B grep -q AP-ENABLED; }
# 8 Dec: battd is the only fuel-gauge reader on mainline (hw.sh PSB=/run/batt); started here (init starts this loop at boot,
# no change to /init). It holds its own lock, so a second start exits at once; the loop below re-checks it every round.
start_battd() { [ "$KMAIN" = 1 ] && ( setsid /bin/sh /etc/fb/battd.sh </dev/null >>/var/log/battd.log 2>&1 & ); }
start_battd; $B sleep 2; bn=0
rdbl() { _bl=""; [ -r "$BLP" ] && { IFS= read -r _bl < "$BLP" || :; }; }   # backlight level, shell's own read
SWF=/run/status-wait.fifo; [ -p $SWF ] || { rm -f $SWF; $B mkfifo $SWF 2>/dev/null; }
# "dd.mm HH:MM rest" (UTC) -> local by $TZO seconds, across midnight and month ends (year from the clock: leap years)
ev_local() { $B awk -v off="$TZO" -v yr="$($B date -u +%Y)" 'BEGIN { split("31 28 31 30 31 30 31 31 30 31 30 31", ml, " ")
    if ((yr % 4 == 0 && yr % 100 != 0) || yr % 400 == 0) ml[2] = 29; m = int(off / 60) }
  m == 0 || $0 !~ /^[0-9][0-9]\.[0-9][0-9] [0-9][0-9]:[0-9][0-9]/ { print; next }
  { d = substr($0, 1, 2) + 0; mo = substr($0, 4, 2) + 0; h = substr($0, 7, 2) + 0; mi = substr($0, 10, 2) + 0
    t = h * 60 + mi + m
    while (t < 0) { t += 1440; d--; if (d < 1) { mo--; if (mo < 1) mo = 12; d = ml[mo] } }
    while (t >= 1440) { t -= 1440; d++; if (d > ml[mo]) { d = 1; mo++; if (mo > 12) mo = 1 } }
    printf "%02d.%02d %02d:%02d%s\n", d, mo, int(t / 60), t % 60, substr($0, 12) }'; }
while true; do
  # 9 Dec (fork diet): one date call per round; the parts below reuse it
  set -- $($B date -u '+%s %H:%M:%S %d.%m.%Y %M %Y%m%d'); E=$1; HMS=$2; DMY=$3; SMIN=$4; YMD=$5
  bn=$((bn + 1)); [ $((bn % 4)) = 0 ] && [ "$KMAIN" = 1 ] && $B flock -n /run/fb/battd.lock $B true 2>/dev/null && start_battd   # lock free = battd gone
  # 9 Dec: wifiwatch runs the reaper that supervises everything else; status.sh watches wifiwatch (2 misses in a row)
  if [ $((bn % 4)) = 0 ]; then
    case "$($B ps -o args 2>/dev/null)" in *"/bin/sh /etc/wifiwatch.sh"*) wwmiss=0;;
      *) wwmiss=$(( ${wwmiss:-0} + 1 )); [ $wwmiss -ge 2 ] && { wwmiss=0; /bin/sh /etc/restart-loop.sh wifiwatch; /bin/sh /etc/ev.sh "Vakt: Wi-Fi-vaktin hafði stöðvast og var ræst aftur"; };;
    esac
  fi
  wip=$(ip -4 addr show wlan0 2>/dev/null | $B awk '/inet /{print $2}' | $B cut -d/ -f1)
  ch=$($B awk -F= '/^channel=/{print $2}' /run/hostapd-ap.conf 2>/dev/null)
  # clients straight from the access point; names from the DHCP leases
  # Prima's AP gives no station dump: connected = last hostapd event per MAC is AP-STA-CONNECTED
  $B awk '/AP-STA-CONNECTED/{st[tolower($3)]=1} /AP-STA-DISCONNECTED/{st[tolower($3)]=0} END{for (m in st) if (st[m]) print m}' /var/log/hostapd.log 2>/dev/null > /run/stations.tmp
  cl=$($B wc -l < /run/stations.tmp)
  $B awk '{ h = ($4 == "*") ? "" : $4; print tolower($2), $3, h }' /var/lib/misc/dnsmasq.leases > /run/leases.tmp 2>/dev/null   # = leases.sh, one process
  # one `iw link` per round (each one is a firmware stats request on mainline wcn36xx; 27 Nov)
  LK=$(/usr/sbin/iw dev wlan0 link 2>/dev/null)
  ssid=$($B printf "%b" "$(echo "$LK" | $B sed -n 's/^[[:space:]]*SSID: //p')" | $B sed 's/ *$//')
  # numbers from the same iw output in ONE awk (was six): freq (int), signal, signal (int), tx bitrate (int)
  set -- $(echo "$LK" | $B awk '/freq:/ {f = int($2)} /signal:/ {g = $2; gi = int($2)} /tx bitrate:/ {r = int($3); rr = $3}
    END {printf "%s %s %s %s %s", (f == "" ? "_" : f), (g == "" ? "_" : g), (gi == "" ? "_" : gi), (r == "" ? "_" : r), (rr == "" ? "_" : rr)}')
  LKF=$1; LKG=$2; LKGI=$3; LKR=$4; LKRR=$5   # "_" = not in the iw output (signal is negative: no "-" placeholder)
  [ "$LKF" = _ ] && LKF=""; [ "$LKG" = _ ] && LKG=""; [ "$LKGI" = _ ] && LKGI=""; [ "$LKR" = _ ] && LKR=""; [ "$LKRR" = _ ] && LKRR=""
  # uplink quality strip (v3.2): interface, signal, band, last measured download speed
  UIF=$(ip route show default 2>/dev/null | $B awk '{for (i = 1; i < NF; i++) if ($i == "dev") {print $(i + 1); exit}}')
  URSSI=$LKGI; UFREQ=$LKF
  UMBPS=$($B sed -n 's/.*niður \([0-9]*\) Mbit.*/\1/p' /run/speedtest.txt 2>/dev/null)
  cap=""; t=""; st=""; [ -r $PSB/capacity ] && read -r cap < $PSB/capacity; [ -r $PSB/temp ] && read -r t < $PSB/temp
  [ -r $PSB/status ] && { IFS= read -r st < $PSB/status || :; }   # battd mirror: plain files, shell reads
  read -r up _ < /proc/uptime; up=${up%.*}
  warn=""; [ -n "$t" ] && [ "$t" -ge 450 ] && warn="  HITI VIÐVÖRUN"
  case "$st" in
    Charging) sti="hleðst";; Discharging) sti="tæmist";; Full) sti="full";;
    "Not charging") sti="hleður ekki";; *) sti="óþekkt";;
  esac
  # 2 Dec: /run/flight-internal = the router's own Wi-Fi restart, not the owner's airplane mode
  if [ -f /run/flight-internal ]; then fl="  ENDURRÆSI WI-FI"; elif [ -f /run/flight ]; then fl="  FLUGVÉLARHAMUR"; else fl=""; fi
  if [ -f /run/captive ]; then fl="$fl  INNSKRÁNING"; fi
  printf "FERÐABEINIR\nNet: %s\nAP Ferdanet rás %s  tengd tæki: %s\nHleðsla %s%% (%s)  hiti %s.%s °C\nÍ gangi í %s s%s%s\n" \
    "${wip:-ekkert net}" "$ch" "${cl:-0}" "$cap" "$sti" "$((t/10))" "$((t%10))" "$up" "$warn$fl" > /run/screen.tmp
  $B mv /run/screen.tmp /run/screen.txt
  { echo "TENGD TÆKI (Ferdanet)"; $B awk '
      FNR==NR { nm[$1] = ($3 != "" ? $3 : $2); next }
      { m=$1; printf "  %s\n", (m in nm ? nm[m] : "óþekkt tæki") }' /run/leases.tmp /run/stations.tmp | $B head -n 10
    echo "Samtals: ${cl:-0}"; echo "Uppnet: ${ssid:-ekkert}  ${LKF:+$LKF MHz }${LKRR:+$LKRR Mbit/s }"; } > /run/screen1.tmp
  $B mv /run/screen1.tmp /run/screen1.txt
  LT=""; LZ=""
  if [ -f /run/localtz.txt ]; then LZ=$($B awk '{print $1}' /run/localtz.txt); OFF=$($B awk '{print $2}' /run/localtz.txt); LT=$($B date -u -d @$((E+OFF)) +%H:%M:%S); fi
  { echo "KLUKKA"; echo "$DMY"; echo "Ísland  $HMS"; if [ -n "$LT" ] && [ "$OFF" != "0" ]; then echo "Staður  $LT  ($LZ)"; fi; if [ -f /run/flight-internal ]; then echo "ENDURRÆSI WI-FI"; elif [ -f /run/flight ]; then echo "FLUGVÉLARHAMUR"; fi; } > /run/screen2.tmp
  $B mv /run/screen2.tmp /run/screen2.txt
  # six dashboard tiles: level|title|summary (level g=ok a=check r=problem x=not installed)
  NV_FLAG=$($B awk '/flagged/{print $NF; exit}' /run/netvakt.txt 2>/dev/null); NV_FLAG=${NV_FLAG:-0}
  NV_CAM=$($B grep -c '^KAMERA' /run/netvakt.txt 2>/dev/null); NV_CAM=${NV_CAM:-0}
  NV_OK=$($B awk '{for (i = 1; i < NF; i++) if ($i == "ok") {print $(i + 1); exit}; exit}' /run/netvakt.txt 2>/dev/null); NV_OK=${NV_OK:-0}
  KA=""; [ -r /run/keepalive.txt ] && read -r KA < /run/keepalive.txt
  if [ -n "$wip" ]; then L1=g; else L1=r; fi
  # 8 Dec (Neon): was "Innskráning: opin", which a traveller reads as "login done"
  if [ -f /run/captive ]; then L3=a; S3="Vörn af á meðan"
  elif [ -f /run/adblock-paused ]; then L3=a; S3="Vörn í hléi"   # fb/adpause.sh
  else L3=g; S3="Blokkalisti virkur"; fi
  # tile lines fit 18 characters (the details page has the full wording)
  if [ -f /run/adblock-hours.txt ] && [ ! -f /run/captive ] && [ ! -f /run/adblock-paused ]; then
    AB=$($B awk -v now=$((E / 3600)) '$1 + 0 > now - 48 {b += $2} END {printf "%d", b}' /run/adblock-hours.txt)
    if [ "${AB:-0}" -ge 1000 ]; then S3="$((AB / 1000)),$((AB % 1000 / 100)) þús. lokað"; else S3="${AB:-0} lokað · 48 klst"; fi
  fi
  if [ "$NV_CAM" -gt 0 ] || [ "$NV_FLAG" -gt 0 ]; then L4=a; else L4=g; fi
  # Tengivakt from keepalive.sh: ok | portal | noinet | nolink | flight | restart | paused
  NS=""; NSS=""; [ -r /run/netstate.txt ] && IFS='|' read -r NS NSS _ < /run/netstate.txt
  case "$NS" in
    ok) L6=g; S6="Í lagi · $KA"; $B grep -q '^on|' /run/vpn-status.txt 2>/dev/null && S6="Í lagi · VPN"
        [ -f /etc/vpn-on ] && $B grep -q '^error|' /run/vpn-status.txt 2>/dev/null && { L6=a; S6="VPN virkar ekki"; }
        [ -f /etc/vpn-on ] && [ -f /run/vpn-block ] && { L6=r; S6="VPN niðri · lokað"; };;   # 3 Dec: strict guard (vpnguard.sh) is blocking
    portal) L6=a; S6="Skráðu þig inn";;
    noinet) L6=r; S6="Ekkert internet";;
    nolink) L6=r; S6="Ekki tengt neti";;
    flight) L6=x; S6="Flugvélarhamur";;
    restart) L6=x; S6="Endurræsi Wi-Fi";;
    paused) L6=x; S6="Aftengt · í hvíld";;
    *) L6=x; S6="Athuga...";;
  esac
  IDSN=""; [ -r /run/ids.count ] && read -r IDSN < /run/ids.count; IDSN=${IDSN:-0}
  if [ "$IDSN" -gt 0 ]; then L5=r; S5="VIÐVÖRUN: $IDSN"; else L5=g; S5="Rólegt"; fi
  BTS=""; BTT=""; [ -r /run/bt-status.txt ] && IFS='|' read -r BTS BTT _ < /run/bt-status.txt
  case "$BTS" in
    pan) L2=g; S2="Netið um ${BTT#Netdeiling um }";;
    ready) L2=g; S2="Tilbúin · ${BTT#Paraður: }";;
    pairing) L2=a; S2="Bíður pörunar";;
    none) L2=x; S2="Engin pörun";;
    off) L2=x; S2="Slökkt";;
    *) L2=x; S2="Ekki í gangi";;
  esac
  [ -z "$wip" ] && [ "$BTS" = pan ] && L1=a      # Ferdanet runs on the phone backup
  { if [ -n "$wip" ]; then SS=$(echo "${ssid:-?}" | $B sed 's/ *$//'); if [ ${#SS} -le 6 ]; then S1="$SS · ${cl:-0} tæki"; elif [ ${#SS} -le 13 ]; then S1="$SS (${cl:-0})"; else S1="$(echo "$SS" | $B cut -c1-11)… (${cl:-0})"; fi; elif [ "$BTS" = pan ]; then S1="${cl:-0} tæki · Bluetooth"; else S1="Ekkert net"; fi; echo "$L1|Ferðabeinir|$S1"; echo "$L2|Bluetooth|$S2"; echo "$L3|Auglýsingavörn|$S3"; if [ "$NV_FLAG" = 0 ]; then S4="Ekkert grunsamlegt"; elif [ "$NV_CAM" = 1 ]; then S4="1 myndavél"; elif [ "$NV_CAM" -gt 1 ]; then S4="$NV_CAM myndavélar"; else S4="$NV_FLAG til skoðunar"; fi; echo "$L4|Netöryggi|$S4"; echo "$L5|Árásarvakt|$S5"; echo "$L6|Tengivakt|$S6"; } > /run/tiles.tmp
  $B mv /run/tiles.tmp /run/tiles.txt
  # v3.2: four core tiles for the touch screen, level|title|line 1|line 2 (tiles.txt stays for the web page)
  worst() { case "$*" in *r*) echo r;; *a*) echo a;; *g*) echo g;; *) echo x;; esac; }
  if [ -f /run/flight-internal ]; then F1=x; F1A="Endurræsi Wi-Fi"; F1B="Ferdanet kemur eftir smástund"
  elif [ -f /run/flight ]; then F1=x; F1A="Slökkt (flugvélarhamur)"; F1B=""
  elif [ -f /run/ap-dfs-blocked ]; then F1=r; F1A="Ekki í loftinu"; F1B="Ytra netið er á radarrás"
  elif [ -f /run/ap-idle ]; then F1=x; F1A="Í hvíld · engin tæki"; F1B="Aflhnappur vekur"
  elif ap_air; then F1=g; if [ "${cl:-0}" = 1 ]; then F1A="Virkt · 1 tæki tengt"; else F1A="Virkt · ${cl:-0} tæki tengd"; fi
       if [ "${ch:-0}" -gt 14 ] 2>/dev/null; then F1B="5 GHz · rás $ch"; else F1B="2,4 GHz · rás ${ch:-?}"; fi
  else F1=r; F1A="Ekki í loftinu"; F1B="Endurræstu ef þetta varir"; fi
  if [ "$BTS" = pan ]; then Y1A="Bluetooth · netdeiling"; elif [ -n "$wip" ]; then Y1A="$(echo "${ssid:-Wi-Fi}" | $B sed 's/ *$//')"; else Y1A="Ekkert net · veldu net"; fi
  # v2 (8 Dec): the "Ytra net" tile follows the ONE connection state (fb/state.sh), so it cannot disagree with the
  # uplink card and the strip (trip: green tile while the banner said "not connected"). Only if fresh (30 s, uptime).
  if [ -r /run/fb-state.env ]; then
    read -r upn _ < /proc/uptime; upn=${upn%.*}
    FSU=""; FST=""; FSS=""
    while IFS='=' read -r fk fv; do case "$fk" in UP) FSU=$fv;; TS_MONO) FST=$fv;; UP_SSID) FSS=$fv;; esac; done < /run/fb-state.env
    while [ "${FSS% }" != "$FSS" ]; do FSS=${FSS% }; done
    if [ -n "$FST" ] && [ $((upn - FST)) -le 30 ]; then
      case "$FSU" in
        OK) L1=g;; PORTAL) L1=a; Y1A="Innskráning · ${FSS:-netið}";;
        NO_INTERNET) L1=a; Y1A="${FSS:-Netið} · ekkert internet";;
        NO_LINK) L1=r; Y1A="Ekkert net · veldu net";;
        FLIGHT) L1=x; Y1A="Flugvélarhamur";;
        PAUSED) L1=x; Y1A="Aftengt (þú aftengdir)";;
        RESTARTING|ASSOCIATING|CHECKING|NO_IP) L1=x; Y1A="Tengist${FSS:+ · $FSS}";;
      esac
    fi
  fi
  N1A=$S4; [ "$L5" != g ] && N1A="Árásarvakt: $S5"
  if [ -f /etc/vpn-on ]; then T1B="VPN: á"; else T1B="VPN: af"; fi
  { echo "$F1|Ferdanet|$F1A|$F1B"; echo "$L1|Ytra net|$Y1A|Bluetooth: $S2"
    echo "$(worst $L3 $L4 $L5)|Netöryggi|$N1A|$S3"; echo "$L6|Tengivakt|$S6|$T1B"; } > /run/tiles4.tmp
  $B mv /run/tiles4.tmp /run/tiles4.txt
  # Ferdanet page (28 Nov, F1): connected devices with name, maker, signal, speed and use; today's total.
  # station dump is safe on mainline since wcn36xx no longer asks the firmware for statistics (cae6e6922).
  if [ "$KMAIN" = 1 ] && [ -d /sys/class/net/ap0 ]; then
    [ -f /run/fn-prev ] || : > /run/fn-prev; [ -f /etc/dev-names ] || : > /etc/dev-names; [ -f /run/fn-vendor ] || : > /run/fn-vendor
    /usr/sbin/iw dev ap0 station dump 2>/dev/null | $B awk -v now=$E '
      FILENAME == "/run/leases.tmp" { ip[$1] = $2; hn[$1] = $3; next }
      FILENAME == "/run/fn-prev"   { pb[$1] = $2; pt[$1] = $3; next }
      FILENAME == "/etc/dev-names" { split($0, f, "\t"); nm[tolower(f[1])] = f[2]; next }
      /^Station/ { m = tolower($2); ms[++n] = m }
      /rx bytes:/ { rx[m] = $3 } /tx bytes:/ { tx[m] = $3 } /signal:/ && !sg[m] { sg[m] = $2 } /connected time:/ { ct[m] = $3 }
      END { for (i = 1; i <= n; i++) { m = ms[i]; b = rx[m] + tx[m]
              r = (m in pb && now > pt[m]) ? (b - pb[m]) * 8 / (now - pt[m]) / 1000000 : 0; if (r < 0) r = 0
              printf "%s\t%s\t%s\t%s\t%d\t%.1f\t%d\t%d\t%s\n", m, ip[m], (m in nm) ? nm[m] : hn[m], sg[m], b / 1048576, r, ct[m], b, now } }' \
      /run/leases.tmp /run/fn-prev /etc/dev-names - > /run/ferdanet.tmp 2>/dev/null
    $B awk -F'\t' '{print $1, $8, $9}' /run/ferdanet.tmp > /run/fn-prev
    # maker from the IEEE list, looked up once per device (randomised addresses: bit 2 of the first byte)
    for mm in $($B cut -f1 /run/ferdanet.tmp); do
      $B grep -q "^$mm	" /run/fn-vendor && continue
      p=$(echo "$mm" | $B tr -d ':' | $B cut -c1-6 | $B tr 'a-f' 'A-F')
      case "$p" in ?[26AE]*) mk="falið auðkenni";; *) mk=$($B grep -m1 "^$p" /etc/oui-db.txt | $B cut -f2 | $B sed 's/,.*//'); mk=${mk:-óþekktur framleiðandi};; esac
      printf '%s\t%s\n' "$mm" "$mk" >> /run/fn-vendor
    done
    $B awk -F'\t' -v OFS='\t' 'FILENAME == "/run/fn-vendor" { v[$1] = $2; next } { print $1, $2, $3, $4, $5, $6, $7, v[$1] }' \
      /run/fn-vendor /run/ferdanet.tmp > /run/ferdanet.txt 2>/dev/null
    # today's use through Ferdanet (ap0 counters, survive reboots and the counter resetting)
    read -r rxb < /sys/class/net/ap0/statistics/rx_bytes; read -r txb < /sys/class/net/ap0/statistics/tx_bytes
    cur=$(( rxb + txb )); day=$YMD
    [ -z "$FN_DAY" ] && [ -f /etc/ferdanet-usage ] && read FN_DAY FN_ACC FN_TOT < /etc/ferdanet-usage
    [ "$FN_DAY" != "$day" ] && { FN_DAY=$day; FN_ACC=0; }
    [ -n "$FN_LAST" ] && [ "$cur" -ge "$FN_LAST" ] && { FN_ACC=$(( FN_ACC + cur - FN_LAST )); FN_TOT=$(( ${FN_TOT:-0} + cur - FN_LAST )); }
    FN_LAST=$cur
    FN_N=$(( ${FN_N:-0} + 1 )); [ $((FN_N % 12)) -eq 0 ] && echo "$FN_DAY $FN_ACC ${FN_TOT:-0}" > /etc/ferdanet-usage
    echo "$FN_DAY $FN_ACC ${FN_TOT:-0}" > /run/ferdanet-usage
    # data allowance (F3): /etc/fn-cap "MB start_total_bytes"; warn once at 80 % and 95 %
    CAP_MB=0; CAP_USED=0; CAP_PCT=0
    if [ -f /etc/fn-cap ] && read cm cs < /etc/fn-cap && [ "${cm:-0}" -gt 0 ] 2>/dev/null; then
      CAP_MB=$cm; CAP_USED=$(( (${FN_TOT:-0} - ${cs:-0}) / 1048576 )); [ $CAP_USED -lt 0 ] && CAP_USED=0
      CAP_PCT=$(( CAP_USED * 100 / CAP_MB )); left=$(( CAP_MB - CAP_USED )); [ $left -lt 0 ] && left=0
      w=$($B cat /run/fn-cap-warned 2>/dev/null); w=${w:-0}
      if [ $CAP_PCT -ge 95 ] && [ $w -lt 95 ]; then /bin/sh /etc/ev.sh "Gagnapoki næstum búinn: $left MB eftir"; echo 95 > /run/fn-cap-warned
      elif [ $CAP_PCT -ge 80 ] && [ $w -lt 80 ]; then /bin/sh /etc/ev.sh "Gagnapoki $CAP_PCT % notaður: $left MB eftir"; echo 80 > /run/fn-cap-warned; fi
    fi
  fi
  # shared data file: the touch screen and the web page both show values from this file
  # temperatures for the bottom line of the screen and the web page (whole degrees C)
  TB=$($B cat $PSB/temp 2>/dev/null); case "$TB" in ''|*[!0-9-]*) TB="";; *) TB=$((TB / 10));; esac   # 8 Dec: empty = gauge hung (battd) -> unknown, never $(( / 10 ))
  TC=$(cpu_max_c)
  # CPU load (% busy since the last round, from /proc/stat), RAM in use, root file system in use
  read -r _cpu c1 c2 c3 c4 c5 c6 c7 c8 c9 c10 < /proc/stat; set -- $c1 $c2 $c3 $c4 $c5 $c6 $c7 $c8 $c9 $c10; CT=0; for v in "$@"; do CT=$((CT + v)); done; CI=$(($4 + $5))
  if [ -n "$PCT" ] && [ $((CT - PCT)) -gt 0 ]; then LOAD=$(( 100 - 100 * (CI - PCI) / (CT - PCT) )); fi
  PCT=$CT; PCI=$CI
  set -- $($B awk '/^MemTotal:/{t=$2} /^MemAvailable:/{a=$2} END{if (t) printf "%d %d %d", 100 - 100 * a / t, (t - a) / 1024, t / 1024}' /proc/meminfo)
  RAM=$1; RAM_MB=$2; RAM_TOT=$3
  set -- $($B df -k / 2>/dev/null | $B awk 'NR==2{sub(/%/, "", $5); printf "%d %d %d", $5, $3 / 1024, $2 / 1024}')
  DISK=$1; DISK_MB=$2; DISK_TOT=$3
  { echo "TEMP_BATT=$TB"; echo "TEMP_CPU=$TC"; echo "LOAD=${LOAD:-0}"; echo "RAM=${RAM:-0}"; echo "RAM_MB=${RAM_MB:-0}"; echo "RAM_TOT=${RAM_TOT:-0}"; echo "DISK=${DISK:-0}"; echo "DISK_MB=${DISK_MB:-0}"; echo "DISK_TOT=${DISK_TOT:-0}"; echo "GW=$($B cat /run/fn-prefix 2>/dev/null || echo 192.168.43).1"; echo "WAN=${wip:-engin}"; echo "AP_CH=${ch:-?}"; echo "CLIENTS=${cl:-0}"; echo "BATT_CAP=${cap:-?}"; echo "BATT_ST=${st:-?}"; echo "CAPTIVE=$([ -f /run/captive ] && echo 1 || echo 0)"; echo "FLIGHT=$([ -f /run/flight ] && [ ! -f /run/flight-internal ] && echo 1 || echo 0)"; echo "RESTART=$([ -f /run/flight-internal ] && echo 1 || echo 0)"; echo "NV_CAM=${NV_CAM:-0}"; echo "NV_OK=${NV_OK:-0}"; echo "CAP_MB=${CAP_MB:-0}"; echo "CAP_USED=${CAP_USED:-0}"; echo "CAP_PCT=${CAP_PCT:-0}"; echo "UPL_IF=${UIF:-}"; echo "UPL_SSID=${ssid:-}"; echo "UPL_RSSI=${URSSI:-}"; echo "UPL_FREQ=${UFREQ:-}"; echo "UPL_MBPS=${UMBPS:-}"; $B cat /run/uplink-q.env 2>/dev/null; echo "TIME_UTC=$HMS"; echo "DATE_UTC=$DMY"; } > /run/status.env.tmp
  $B mv /run/status.env.tmp /run/status.env
  # detail pages shown when a tile is tapped
  { cat /run/screen1.txt 2>/dev/null; } > /run/detail-0.txt
  { echo "VPN-hnútur"; echo "Ekki uppsett ennþá."; echo "Ákvörðun um VPN bíður."; } > /run/detail-1.txt
  # ad-block numbers for the last 48 h and last hour (counts only, from adcount.sh)
  set -- $($B awk -v now=$((E / 3600)) '$1 + 0 > now - 48 {b += $2; t += $3} $1 + 0 == now {hb = $2; ht = $3} END {printf "%d %d %d %d", b, t, hb, ht}' /run/adblock-hours.txt 2>/dev/null)
  AB48=${1:-0}; AT48=${2:-0}; ABH=${3:-0}; ATH=${4:-0}; ABP=0; [ "$AT48" -gt 0 ] && ABP=$((AB48 * 100 / AT48))
  [ -s /run/blocklist.count ] || $B grep -c '^0' /etc/blocklist.hosts > /run/blocklist.count 2>/dev/null
  NL=$($B cat /run/blocklist.count 2>/dev/null)
  # detail pages (28 Nov review): first line = title, "## " = section heading (fbtext draws them as such)
  { echo "Auglýsingavörn"; echo "## Síðustu 48 klst."; echo "Stöðvað: $AB48 af $AT48 fyrirspurnum ($ABP %)"; echo "Síðustu klst.: $ABH af $ATH";
    echo "## Listinn"; echo "${NL:-?} lén á bannlista · $($B grep -c '^[a-z0-9]' /etc/blocklist-allow 2>/dev/null) alltaf leyfð (innskráning, bankar, VPN, Office)"; echo "Uppfærist vikulega, aðeins á traustu neti.";
    [ -s /etc/browserfilter.status ] && { echo "## Vafrasía"; $B cat /etc/browserfilter.status; }
    if [ -f /run/captive ]; then echo "## Innskráningarhamur"; echo "Virkur: vörnin er af á meðan netið vill innskráningu."; fi
    if [ -s /run/blocked-recent.txt ]; then echo "## Nýlega stöðvað"; $B head -n 6 /run/blocked-recent.txt; fi
    echo "## Nafnauppflettingar"; if [ -f /run/captive ]; then echo "Nafnaþjónn netsins á meðan innskráning stendur yfir."; elif [ "$($B cat /run/dns-mode 2>/dev/null)" = net ]; then echo "Nafnaþjónn netsins: netið lokar á aðra nafnaþjóna. Ódulkóðað; notaðu VPN fyrir viðkvæma umferð."; elif [ "$($B cat /run/dns-mode 2>/dev/null)" = dot ]; then echo "Dulkóðaðar (til Cloudflare eða Google): netið getur hvorki lesið né falsað þær."; else echo "Ódulkóðaðar (varaleið): dulkóðun náðist ekki á þessu neti. Reyni aftur á 5 mín. fresti."; fi
    echo "## Persónuvernd"; echo "Talning á klukkustund er geymd. Lén eru aðeins geymd í minni (síðustu 40) og hverfa við endurræsingu."; } > /run/detail-2.txt
  { echo "Netöryggi"; $B cat /run/netvakt-human.txt 2>/dev/null || echo "Fyrsta skönnun keyrir eftir ræsingu."; } > /run/detail-3.txt
  # event log page (opened from the Netöryggi window): newest first
  # 8 Dec (Neon): the event log is SHOWN in local time (the file stays UTC: a trip across zones never mixes them).
  # /run/localtz.txt = "Zone/City offset_seconds" from the owner's phone; none = Iceland (UTC).
  TZO=0; TZL="tími á Íslandi"; if [ -r /run/localtz.txt ] && read -r tzz tzo < /run/localtz.txt ; then case "$tzo" in ''|*[!0-9-]*) ;; *) TZO=$tzo; TZL="staðartími: ${tzz##*/}";; esac; fi
  [ "$TZO" = 0 ] && TZL="tími á Íslandi"
  # 24-hour summary and daily Ferðadagbók, recomputed once a minute
  SM=$SMIN; if [ "$SM" != "$SUMM_M" ]; then /bin/sh /etc/summary.sh > /run/summary-24h.tmp 2>/dev/null && $B mv /run/summary-24h.tmp /run/summary-24h.txt; /bin/sh /etc/fb/diary.sh 2>/dev/null; SUMM_M=$SM; fi
  { echo "Atburðaskrá"; echo "## Síðasti sólarhringur"; $B tail -n +2 /run/summary-24h.txt 2>/dev/null | $B sed 's/^ *//'; echo "## Nýjast efst ($TZL)"; $B tail -n 25 /var/log/events.txt 2>/dev/null | ev_local | $B sed '1!G;h;$!d'; } > /run/detail-6.txt
  { echo "Árásarvakt"; echo "Fylgist með því hvort annað tæki á ytra netinu þykist vera beinir þess (ARP-svik), en þannig mætti hlera umferðina. Athugað á 30 sek. fresti.";
    echo "## Staða"; if [ "${IDSN:-0}" -gt 0 ]; then echo "VIÐVÖRUN: $IDSN grunsamlegar breytingar. Kveiktu á VPN eða skiptu um net."; else echo "Rólegt: ekkert grunsamlegt."; fi
    VM=$($B cat /etc/vpn-mode 2>/dev/null); case "${VM:-untrusted}" in off) VMT="af";; always) VMT="alltaf á";; *) VMT="kveikir sjálft ef ég vara við árás";; esac
    echo "## VPN"; echo "VPN: $VMT (breyta: Tengivakt > VPN)."
    if [ -s /run/ids.alerts ]; then echo "## Síðustu viðvaranir"; tail -n 6 /run/ids.alerts | cut -d" " -f2-; fi; } > /run/detail-4.txt
  # the uplink and Ferdanet in numbers (26 Nov field test: "is this 5 or 2.4 GHz?")
  UF=$LKF; USG=$LKG; URT=$LKR
  band() { [ -z "$1" ] && return; if [ "$1" -ge 4900 ]; then echo "5 GHz rás $((($1 - 5000) / 5))"; else echo "2,4 GHz rás $((($1 - 2407) / 5))"; fi; }
  APC=$($B sed -n 's/^channel=//p' /run/hostapd-ap.conf 2>/dev/null | $B head -n 1)
  if [ -n "$APC" ] && [ "$APC" -gt 14 ]; then APB="5 GHz rás $APC"; elif [ -n "$APC" ]; then APB="2,4 GHz rás $APC"; fi
  # NOT `iw dev ap0 station dump`: on mainline it sends hal_get_stats per client, and with a phone connected the
  # WCNSS firmware stopped answering after ~2 min (27 Nov: Ferdanet gave no DHCP answers). Count from hostapd events.
  APN=${cl:-0}
  { echo "Tengivakt"; echo "## Staða"; echo "$S6 (frá $NSS UTC)";
    [ -n "$UF" ] && echo "Net: $(band $UF) · ${USG:-?} dBm${URT:+ · $URT Mbit/s}";
    if [ -f /run/flight-internal ]; then echo "Endurræsi Wi-Fi: Ferdanet kemur eftir smástund.";
    elif [ -f /run/flight ]; then :
    elif [ -f /run/ap-dfs-blocked ]; then echo "Ferdanet: EKKI Í LOFTINU. Ytra netið er á radarrás (DFS) og Ferdanet getur ekki starfað þar. Veldu annað net eða rás.";
    elif [ -f /run/ap-idle ]; then echo "Ferdanet: í hvíld (engin tæki tengd). Aflhnappurinn eða hleðslutæki vekur það.";
    elif ap_air; then [ -n "$APB" ] && if [ "$APN" = 1 ]; then echo "Ferdanet: $APB · 1 tæki tengt"; else echo "Ferdanet: $APB · $APN tæki tengd"; fi;
    else echo "Ferdanet: EKKI Í LOFTINU. Ýttu á Endurræsa Wi-Fi hér fyrir neðan."; fi;
    # 2 Dec: failed self-test items with what to do about each (selfcheck.sh writes fail|item|hint)
    if $B grep -q "^fail|" /run/selfcheck.txt 2>/dev/null; then echo "## Sjálfsprófun: í ólagi"; $B awk -F'|' '$1 == "fail" { print "Í ÓLAGI: " $2; if ($3 != "") print "  Hvað á að gera: " $3 }' /run/selfcheck.txt; fi;
    # 3 Dec: items selfcheck.sh did not test because of a root cause above (no uplink / login page): "skip|item|why", not failures
    if $B grep -q "^skip|" /run/selfcheck.txt 2>/dev/null; then echo "Sleppt (á meðan: $($B awk -F'|' '$1 == "skip" { print $3; exit }' /run/selfcheck.txt)): $($B awk -F'|' '$1 == "skip" { printf "%s%s", (n++ ? ", " : ""), $2 }' /run/selfcheck.txt)"; fi;
    echo "## Hraði og VPN"; if [ -f /run/speedtest.txt ]; then $B cat /run/speedtest.txt; else echo "Ekki mælt á þessu neti: ýttu á Greina."; fi; VT=$($B cut -d'|' -f2 /run/vpn-status.txt 2>/dev/null); echo "${VT:-VPN af}"; [ -f /etc/vpn-on ] && [ -f /run/vpn-block ] && echo "Strangur hamur lokar á netið (líka nafnaþjón) á meðan göngin eru niðri. Bíddu (tengist sjálft aftur) eða slökktu á ströngum ham á VPN-síðunni."; [ "$NS" = portal ] && { PU=$($B cat /run/portal-url.txt 2>/dev/null); echo "Netið krefst innskráningar."; echo "1. Slökktu á farsímagögnum í símanum (annars fer vafrinn framhjá Ferdanet)."; echo "2. Tengdu símann við Ferdanet. Síminn býður oft sjálfur upp á innskráningu."; echo "3. Ef ekki: opnaðu ${PU:-http://neverssl.com} í vafra."; echo "Einfaldast: snertu Opna vafra hér fyrir neðan og skráðu þig inn á beininum sjálfum."; echo "Auglýsingavörn er af á meðan og kveikir á sér þegar netið opnast."; }; echo "## Svartími"; echo "Síðasta svar: ${KA:-engin} UTC · IP ${wip:-engin}"; $B tail -n +2 /run/pingtest.txt 2>/dev/null | $B sed 's/^ *//'; echo "## Netið"; /bin/sh /etc/recipe.sh text; [ -s /run/selfcheck.txt ] && ! $B grep -q "^fail|" /run/selfcheck.txt && { echo "## Sjálfsprófun"; echo "Allt í lagi ($($B grep -c . /run/selfcheck.txt) atriði)"; }; echo "## Nýjustu atburðir"; $B tail -n 4 /var/log/events.txt 2>/dev/null | $B sed '1!G;h;$!d'; } > /run/detail-5.txt
  # 9 Dec (fork diet: ~180 processes per round, 12 rounds a minute): with the screen off nobody looks, so a full round
  # every 30 s; the wait ends at once when the screen comes on (or on /run/status-now). Screen on: every 5 s (battery
  # saver: 10 s) as before. The 1 s steps are the shell's own "read -t" on a FIFO nobody writes to: no process.
  rdbl; if [ -n "$_bl" ] && [ "$_bl" != 0 ]; then W=5; [ -f /run/power-save ] && W=10; else W=30; fi
  i=0
  while [ $i -lt $W ]; do
    if [ -p $SWF ]; then read -t 1 _ <> $SWF; else $B sleep 1; fi
    i=$((i + 1))
    if [ $W = 30 ]; then rdbl; [ -n "$_bl" ] && [ "$_bl" != 0 ] && break; fi
    [ -e /run/status-now ] && { rm -f /run/status-now; break; }
  done
done

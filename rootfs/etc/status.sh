#!/bin/sh
# Writes the on-screen status every 5 s; fbtext redraws /run/screen.txt (Latin-1 font, UTF-8 input).
B=/bin/busybox
export PATH=/bin:/sbin:/usr/sbin
. /etc/hw.sh
while true; do
  wip=$(ip -4 addr show wlan0 2>/dev/null | $B awk '/inet /{print $2}' | $B cut -d/ -f1)
  ch=$($B awk -F= '/^channel=/{print $2}' /run/hostapd-ap.conf 2>/dev/null)
  # clients straight from the access point; names from the DHCP leases
  # Prima's AP gives no station dump: connected = last hostapd event per MAC is AP-STA-CONNECTED
  $B awk '/AP-STA-CONNECTED/{st[tolower($3)]=1} /AP-STA-DISCONNECTED/{st[tolower($3)]=0} END{for (m in st) if (st[m]) print m}' /var/log/hostapd.log 2>/dev/null > /run/stations.tmp
  cl=$($B wc -l < /run/stations.tmp)
  $B dumpleases -f /var/lib/misc/udhcpd.leases 2>/dev/null | $B awk 'NR>1{print tolower($1), $2, $3}' > /run/leases.tmp
  # one `iw link` per round (each one is a firmware stats request on mainline wcn36xx; 27 Nov)
  LK=$(/usr/sbin/iw dev wlan0 link 2>/dev/null)
  ssid=$($B printf "%b" "$(echo "$LK" | $B sed -n 's/^[[:space:]]*SSID: //p')" | $B sed 's/ *$//')
  # uplink quality strip (v3.2): interface, signal, band, last measured download speed
  UIF=$(ip route show default 2>/dev/null | $B awk '{for (i = 1; i < NF; i++) if ($i == "dev") {print $(i + 1); exit}}')
  URSSI=$(echo "$LK" | $B awk '/signal:/ {print int($2); exit}')
  UFREQ=$(echo "$LK" | $B awk '/freq:/ {print int($2); exit}')
  UMBPS=$($B sed -n 's/.*niður \([0-9]*\) Mbit.*/\1/p' /run/speedtest.txt 2>/dev/null)
  cap=$($B cat $PSB/capacity 2>/dev/null)
  t=$($B cat $PSB/temp 2>/dev/null)
  st=$($B cat $PSB/status 2>/dev/null)
  up=$($B cut -d. -f1 /proc/uptime)
  warn=""; [ -n "$t" ] && [ "$t" -ge 450 ] && warn="  HITI VIÐVÖRUN"
  case "$st" in
    Charging) sti="hleðst";; Discharging) sti="tæmist";; Full) sti="full";;
    "Not charging") sti="hleður ekki";; *) sti="óþekkt";;
  esac
  if [ -f /run/flight ]; then fl="  FLUGVÉLARHAMUR"; else fl=""; fi
  if [ -f /run/captive ]; then fl="$fl  INNSKRÁNING"; fi
  printf "FERÐABEINIR\nNet: %s\nAP Ferdanet rás %s  tengd tæki: %s\nHleðsla %s%% (%s)  hiti %s.%s °C\nÍ gangi í %s s%s%s\n" \
    "${wip:-ekkert net}" "$ch" "${cl:-0}" "$cap" "$sti" "$((t/10))" "$((t%10))" "$up" "$warn$fl" > /run/screen.tmp
  $B mv /run/screen.tmp /run/screen.txt
  { echo "TENGD TÆKI (Ferdanet)"; $B awk '
      FNR==NR { nm[$1] = ($3 != "" ? $3 : $2); next }
      { m=$1; printf "  %s\n", (m in nm ? nm[m] : "óþekkt tæki") }' /run/leases.tmp /run/stations.tmp | $B head -n 10
    echo "Samtals: ${cl:-0}"; echo "Uppnet: ${ssid:-ekkert}  $(echo "$LK" | $B awk '/freq/{print int($2)" MHz"} /tx bitrate/{print $3" Mbit/s"}' | $B tr '\n' ' ')"; } > /run/screen1.tmp
  $B mv /run/screen1.tmp /run/screen1.txt
  E=$($B date +%s); LT=""; LZ=""
  if [ -f /run/localtz.txt ]; then LZ=$($B awk '{print $1}' /run/localtz.txt); OFF=$($B awk '{print $2}' /run/localtz.txt); LT=$($B date -u -d @$((E+OFF)) +%H:%M:%S); fi
  { echo "KLUKKA"; echo "$($B date -u +%d.%m.%Y)"; echo "Ísland  $($B date -u +%H:%M:%S)"; if [ -n "$LT" ] && [ "$OFF" != "0" ]; then echo "Staður  $LT  ($LZ)"; fi; if [ -f /run/flight ]; then echo "FLUGVÉLARHAMUR"; fi; } > /run/screen2.tmp
  $B mv /run/screen2.tmp /run/screen2.txt
  # six dashboard tiles: level|title|summary (level g=ok a=check r=problem x=not installed)
  NV_FLAG=$($B awk '/flagged/{print $NF; exit}' /run/netvakt.txt 2>/dev/null); NV_FLAG=${NV_FLAG:-0}
  NV_CAM=$($B grep -c '^KAMERA' /run/netvakt.txt 2>/dev/null); NV_CAM=${NV_CAM:-0}
  NV_OK=$($B awk '{for (i = 1; i < NF; i++) if ($i == "ok") {print $(i + 1); exit}; exit}' /run/netvakt.txt 2>/dev/null); NV_OK=${NV_OK:-0}
  KA=$($B cat /run/keepalive.txt 2>/dev/null)
  if [ -n "$wip" ]; then L1=g; else L1=r; fi
  if [ -f /run/captive ]; then L3=a; S3="Innskráning: opin"; else L3=g; S3="Blokkalisti virkur"; fi
  # tile lines fit 18 characters (the details page has the full wording)
  if [ -f /run/adblock-hours.txt ] && [ ! -f /run/captive ]; then
    AB=$($B awk -v now=$(($($B date +%s) / 3600)) '$1 + 0 > now - 48 {b += $2} END {printf "%d", b}' /run/adblock-hours.txt)
    if [ "${AB:-0}" -ge 1000 ]; then S3="$((AB / 1000)),$((AB % 1000 / 100)) þús. lokað"; else S3="${AB:-0} lokað · 48 klst"; fi
  fi
  if [ "$NV_CAM" -gt 0 ] || [ "$NV_FLAG" -gt 0 ]; then L4=a; else L4=g; fi
  # Tengivakt from keepalive.sh: ok | portal | noinet | nolink | flight
  NS=$($B cut -d'|' -f1 /run/netstate.txt 2>/dev/null); NSS=$($B cut -d'|' -f2 /run/netstate.txt 2>/dev/null)
  case "$NS" in
    ok) L6=g; S6="Í lagi · $KA"; $B grep -q '^on|' /run/vpn-status.txt 2>/dev/null && S6="Í lagi · VPN"
        [ -f /etc/vpn-on ] && $B grep -q '^error|' /run/vpn-status.txt 2>/dev/null && { L6=a; S6="VPN virkar ekki"; };;
    portal) L6=a; S6="Skráðu þig inn";;
    noinet) L6=r; S6="Ekkert internet";;
    nolink) L6=r; S6="Ekki tengt neti";;
    flight) L6=x; S6="Flugvélarhamur";;
    paused) L6=x; S6="Aftengt · í hvíld";;
    *) L6=x; S6="Athuga...";;
  esac
  IDSN=$($B cat /run/ids.count 2>/dev/null); IDSN=${IDSN:-0}
  if [ "$IDSN" -gt 0 ]; then L5=r; S5="VIÐVÖRUN: $IDSN"; else L5=g; S5="Rólegt"; fi
  BTS=$($B cut -d"|" -f1 /run/bt-status.txt 2>/dev/null); BTT=$($B cut -d"|" -f2 /run/bt-status.txt 2>/dev/null)
  case "$BTS" in
    pan) L2=g; S2="Netið um ${BTT#Netdeiling um }";;
    ready) L2=g; S2="Tilbúin · ${BTT#Paraður: }";;
    pairing) L2=a; S2="Bíður pörunar";;
    none) L2=x; S2="Engin pörun";;
    *) L2=x; S2="Ekki í gangi";;
  esac
  [ -z "$wip" ] && [ "$BTS" = pan ] && L1=a      # Ferdanet runs on the phone backup
  { if [ -n "$wip" ]; then SS=$(echo "${ssid:-?}" | $B sed 's/ *$//'); if [ ${#SS} -le 6 ]; then S1="$SS · ${cl:-0} tæki"; elif [ ${#SS} -le 13 ]; then S1="$SS (${cl:-0})"; else S1="$(echo "$SS" | $B cut -c1-11)… (${cl:-0})"; fi; elif [ "$BTS" = pan ]; then S1="${cl:-0} tæki · Bluetooth"; else S1="Ekkert net"; fi; echo "$L1|Ferðabeinir|$S1"; echo "$L2|Bluetooth|$S2"; echo "$L3|Auglýsingavörn|$S3"; if [ "$NV_FLAG" = 0 ]; then S4="Ekkert grunsamlegt"; elif [ "$NV_CAM" = 1 ]; then S4="1 myndavél"; elif [ "$NV_CAM" -gt 1 ]; then S4="$NV_CAM myndavélar"; else S4="$NV_FLAG til skoðunar"; fi; echo "$L4|Netöryggi|$S4"; echo "$L5|Kaffihúsavaktari|$S5"; echo "$L6|Tengivakt|$S6"; } > /run/tiles.tmp
  $B mv /run/tiles.tmp /run/tiles.txt
  # v3.2: four core tiles for the touch screen, level|title|line 1|line 2 (tiles.txt stays for the web page)
  worst() { case "$*" in *r*) echo r;; *a*) echo a;; *g*) echo g;; *) echo x;; esac; }
  if [ -f /run/flight ]; then F1=x; F1A="Slökkt (flugvélarhamur)"; F1B=""
  elif [ "$($B cat /sys/class/net/ap0/operstate 2>/dev/null)" = up ]; then F1=g; F1A="Virkt · ${cl:-0} tæki tengd"
       if [ "${ch:-0}" -gt 14 ] 2>/dev/null; then F1B="5 GHz · rás $ch"; else F1B="2,4 GHz · rás ${ch:-?}"; fi
  else F1=r; F1A="Ekki í loftinu"; F1B="Endurræstu ef þetta varir"; fi
  if [ "$BTS" = pan ]; then Y1A="Bluetooth · netdeiling"; elif [ -n "$wip" ]; then Y1A="$(echo "${ssid:-Wi-Fi}" | $B sed 's/ *$//')"; else Y1A="Ekkert net · veldu net"; fi
  N1A=$S4; [ "$L5" != g ] && N1A="Árásarvakt: $S5"
  if [ -f /etc/vpn-on ]; then T1B="VPN: á"; else T1B="VPN: af"; fi
  { echo "$F1|Ferdanet|$F1A|$F1B"; echo "$L1|Ytra net|$Y1A|Bluetooth: $S2"
    echo "$(worst $L3 $L4 $L5)|Netöryggi|$N1A|$S3"; echo "$L6|Tengivakt|$S6|$T1B"; } > /run/tiles4.tmp
  $B mv /run/tiles4.tmp /run/tiles4.txt
  # shared data file: the touch screen and the web page both show values from this file
  # temperatures for the bottom line of the screen and the web page (whole degrees C)
  TB=$(( $($B cat $PSB/temp 2>/dev/null || echo 0) / 10 ))
  TC=$(cpu_max_c)
  # CPU load (% busy since the last round, from /proc/stat), RAM in use, root file system in use
  set -- $($B head -n 1 /proc/stat); shift; CT=0; for v in "$@"; do CT=$((CT + v)); done; CI=$(($4 + $5))
  if [ -n "$PCT" ] && [ $((CT - PCT)) -gt 0 ]; then LOAD=$(( 100 - 100 * (CI - PCI) / (CT - PCT) )); fi
  PCT=$CT; PCI=$CI
  set -- $($B awk '/^MemTotal:/{t=$2} /^MemAvailable:/{a=$2} END{if (t) printf "%d %d %d", 100 - 100 * a / t, (t - a) / 1024, t / 1024}' /proc/meminfo)
  RAM=$1; RAM_MB=$2; RAM_TOT=$3
  set -- $($B df -k / 2>/dev/null | $B awk 'NR==2{sub(/%/, "", $5); printf "%d %d %d", $5, $3 / 1024, $2 / 1024}')
  DISK=$1; DISK_MB=$2; DISK_TOT=$3
  { echo "TEMP_BATT=$TB"; echo "TEMP_CPU=$TC"; echo "LOAD=${LOAD:-0}"; echo "RAM=${RAM:-0}"; echo "RAM_MB=${RAM_MB:-0}"; echo "RAM_TOT=${RAM_TOT:-0}"; echo "DISK=${DISK:-0}"; echo "DISK_MB=${DISK_MB:-0}"; echo "DISK_TOT=${DISK_TOT:-0}"; echo "GW=192.168.43.1"; echo "WAN=${wip:-engin}"; echo "AP_CH=${ch:-?}"; echo "CLIENTS=${cl:-0}"; echo "BATT_CAP=${cap:-?}"; echo "BATT_ST=${st:-?}"; echo "CAPTIVE=$([ -f /run/captive ] && echo 1 || echo 0)"; echo "FLIGHT=$([ -f /run/flight ] && echo 1 || echo 0)"; echo "NV_CAM=${NV_CAM:-0}"; echo "NV_OK=${NV_OK:-0}"; echo "UPL_IF=${UIF:-}"; echo "UPL_SSID=${ssid:-}"; echo "UPL_RSSI=${URSSI:-}"; echo "UPL_FREQ=${UFREQ:-}"; echo "UPL_MBPS=${UMBPS:-}"; $B cat /run/uplink-q.env 2>/dev/null; echo "TIME_UTC=$($B date -u +%H:%M:%S)"; echo "DATE_UTC=$($B date -u +%d.%m.%Y)"; } > /run/status.env.tmp
  $B mv /run/status.env.tmp /run/status.env
  # detail pages shown when a tile is tapped
  { cat /run/screen1.txt 2>/dev/null; } > /run/detail-0.txt
  { echo "VPN-hnútur"; echo "Ekki uppsett ennþá."; echo "Ákvörðun um VPN bíður."; } > /run/detail-1.txt
  # ad-block numbers for the last 48 h and last hour (counts only, from adcount.sh)
  set -- $($B awk -v now=$(($($B date +%s) / 3600)) '$1 + 0 > now - 48 {b += $2; t += $3} $1 + 0 == now {hb = $2; ht = $3} END {printf "%d %d %d %d", b, t, hb, ht}' /run/adblock-hours.txt 2>/dev/null)
  AB48=${1:-0}; AT48=${2:-0}; ABH=${3:-0}; ATH=${4:-0}; ABP=0; [ "$AT48" -gt 0 ] && ABP=$((AB48 * 100 / AT48))
  [ -s /run/blocklist.count ] || $B grep -c '^0' /etc/blocklist.hosts > /run/blocklist.count 2>/dev/null
  NL=$($B cat /run/blocklist.count 2>/dev/null)
  { echo "Auglýsingavörn"; echo "Blokkað sl. 48 klst.: $AB48"; echo "af $AT48 fyrirspurnum ($ABP%)"; echo "Síðustu klst.: $ABH af $ATH"; echo "Blokkalisti: ${NL:-?} lén"; if [ -f /run/captive ]; then echo "Innskráningarhamur: virkur"; echo "DNS netsins: $($B awk '/^server=/{sub("server=","");printf "%s ",$0}' /run/dnsmasq-captive.conf 2>/dev/null)"; else echo "Innskráningarhamur: óvirkur"; fi; echo "Aðeins tölur eru geymdar, aldrei lén."; } > /run/detail-2.txt
  { echo "Netöryggi"; $B cat /run/netvakt-human.txt 2>/dev/null || echo "Fyrsta skönnun keyrir eftir ræsingu."; } > /run/detail-3.txt
  # event log page (opened from the Netöryggi window): newest first
  # 24-hour summary at the top of the event log, recomputed once a minute
  SM=$($B date +%M); if [ "$SM" != "$SUMM_M" ]; then /bin/sh /etc/summary.sh > /run/summary-24h.tmp 2>/dev/null && $B mv /run/summary-24h.tmp /run/summary-24h.txt; SUMM_M=$SM; fi
  { echo "Atburðaskrá (nýjast efst, UTC)"; $B cat /run/summary-24h.txt 2>/dev/null; echo; $B tail -n 25 /var/log/events.txt 2>/dev/null | $B sed '1!G;h;$!d'; } > /run/detail-6.txt
  { echo "Kaffihúsavaktari"; echo "Vaktar MAC-breytingar á Wi-Fi."; tail -n 8 /run/ids.alerts 2>/dev/null | cut -d" " -f2-; } > /run/detail-4.txt
  # the uplink and Ferdanet in numbers (26 Nov field test: "is this 5 or 2.4 GHz?")
  UF=$(echo "$LK" | $B awk '/freq:/ {print int($2)}'); USG=$(echo "$LK" | $B awk '/signal:/ {print $2}')
  URT=$(echo "$LK" | $B awk '/tx bitrate:/ {print int($3)}')
  band() { [ -z "$1" ] && return; if [ "$1" -ge 4900 ]; then echo "5 GHz rás $((($1 - 5000) / 5))"; else echo "2,4 GHz rás $((($1 - 2407) / 5))"; fi; }
  APC=$($B sed -n 's/^channel=//p' /run/hostapd-ap.conf 2>/dev/null | $B head -n 1)
  if [ -n "$APC" ] && [ "$APC" -gt 14 ]; then APB="5 GHz rás $APC"; elif [ -n "$APC" ]; then APB="2,4 GHz rás $APC"; fi
  # NOT `iw dev ap0 station dump`: on mainline it sends hal_get_stats per client, and with a phone connected the
  # WCNSS firmware stopped answering after ~2 min (27 Nov: Ferdanet gave no DHCP answers). Count from hostapd events.
  APN=${cl:-0}
  { echo "Tengivakt"; echo "Staða: $S6 (frá $NSS UTC)";
    [ -n "$UF" ] && echo "Net: $(band $UF) · ${USG:-?} dBm · ${URT:-?} Mbit/s";
    [ -n "$APB" ] && echo "Ferdanet: $APB · $APN tæki tengd";
    [ -f /run/speedtest.txt ] && $B cat /run/speedtest.txt; VT=$($B cut -d'|' -f2 /run/vpn-status.txt 2>/dev/null); echo "${VT:-VPN af}"; [ "$NS" = portal ] && { PU=$($B cat /run/portal-url.txt 2>/dev/null); echo "Netið krefst innskráningar."; echo "1. Slökktu á farsímagögnum í símanum (annars fer vafrinn framhjá Ferdanet)."; echo "2. Tengdu símann við Ferdanet. Síminn býður oft sjálfur upp á innskráningu."; echo "3. Ef ekki: opnaðu ${PU:-http://neverssl.com} í vafra."; echo "Einfaldast: snertu Opna vafra hér fyrir neðan og skráðu þig inn á beininum sjálfum."; echo "Auglýsingavörn er af á meðan og kveikir á sér þegar netið opnast."; }; echo "Síðasta svar: ${KA:-engin} UTC · IP ${wip:-engin}"; $B cat /run/pingtest.txt 2>/dev/null; /bin/sh /etc/recipe.sh text; echo "Atburðir:"; $B tail -n 8 /var/log/events.txt 2>/dev/null | $B sed 's/^/  /'; } > /run/detail-5.txt
  $B sleep 5
done

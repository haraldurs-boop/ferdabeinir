#!/bin/sh
# Netvakt: finds cameras and possible microphones (IoT) on the Wi-Fi network the phone is joined to.
# Only the uplink's own subnet is probed. Never logs into devices.
#   netvakt.sh          full scan (the "scan now" entry point, also used by the UI): ping sweep in small batches of
#                       all of the subnet up to a /22 (1022 addresses), on bigger networks the /22 around our address
#   netvakt.sh scan     the same, explicit name
#   netvakt.sh passive  background mode (init, every 30 min since 3 Dec): no sweep, no port scan of the whole
#                       network. Uses the ARP table plus one ping to each host seen in the last scan, only in the
#                       /24 around our address, then the camera port probe on those hosts only. (A /22 sweep every
#                       10 min is noisy and looks like an attack to hotel networks.)
#   netvakt.sh mark     re-apply the accepted list to the last scan
# Outputs:
#  /run/netvakt.txt        header + one tab-separated line per device: CAT TYPE VENDOR IP MAC PORTS
#                          (CAT: KAMERA, HLJOD-IOT, OTHEKKT, SLEMBI-MAC, THEKKT; camera lines start with KAMERA)
#  /run/netvakt-human.txt  the same in plain Icelandic: devices worth a look one by one, the rest summarised
# Lists: /etc/oui-cat.txt (prefix, category, type, vendor: cameras and IoT/audio makers),
#        /etc/oui-db.txt  (prefix, vendor: the IEEE list, for naming all other devices)
B=/bin/busybox
export PATH=/bin:/sbin:/usr/sbin
# Devices the user has accepted ("Í lagi" on the screen, 28 Nov): /etc/netvakt-ok.txt, one "network<TAB>MAC"
# per line, network = uplink SSID. They stay on the list but as category "OK:<cat>" (green, not counted).
#   netvakt.sh mark    re-apply the accepted list to the last scan (no new scan), after a change on the screen
OKF=/etc/netvakt-ok.txt
netid() { $B printf "%b" "$(/usr/sbin/iw dev wlan0 link 2>/dev/null | $B sed -n 's/^[[:space:]]*SSID: //p')"; }
apply_ok() {   # /run/netvakt.tmp in place
  N=$(netid)
  # the list is read in BEGIN: with "NR == FNR" an empty list file would swallow every device
  $B awk -F'\t' -v OFS='\t' -v net="$N" -v okf="$OKF" '
    BEGIN { while ((getline l < okf) > 0) { split(l, a, "\t"); if (a[1] == net) ok[tolower(a[2])] = 1 } close(okf) }
    { sub(/^OK:/, "", $1); if (tolower($5) in ok) $1 = "OK:" $1; print }' /run/netvakt.tmp > /run/netvakt.ok.tmp
  $B mv /run/netvakt.ok.tmp /run/netvakt.tmp
}
if [ "$1" = mark ]; then
  [ -f /run/netvakt.txt ] || exit 0
  NETTXT=$($B head -n 1 /run/netvakt.txt | $B awk '{for (i = 1; i < NF; i++) if ($i == "net") print $(i + 1)}')
  $B tail -n +2 /run/netvakt.txt > /run/netvakt.tmp
  MARK=1
fi
CIDR=$($B ip -4 addr show wlan0 2>/dev/null | $B awk '/inet /{print $2; exit}')
IP=${CIDR%/*}; PFX=${CIDR#*/}
if [ -z "$MARK" ] && [ -z "$IP" ]; then
  echo "Netvakt: ekkert net" > /run/netvakt.txt
  echo "Ekki tengt neti, ekkert að skoða." > /run/netvakt-human.txt
  exit 0
fi
if [ -z "$MARK" ]; then
# 1. populate the neighbour cache for our subnet (capped at a /22), batches of 32 pings
[ "$PFX" -ge 22 ] 2>/dev/null || PFX=22
[ "$PFX" -le 30 ] || PFX=30
[ "$1" = passive ] && [ "$PFX" -lt 24 ] && PFX=24   # passive: only the /24 around our address
ipn() { local IFS=.; set -- $1; echo $(( (($1 * 256 + $2) * 256 + $3) * 256 + $4 )); }   # shell maths is 64-bit, awk %d is not
dot() { echo "$(($1 >> 24 & 255)).$(($1 >> 16 & 255)).$(($1 >> 8 & 255)).$(($1 & 255))"; }
SIZE=$((1 << (32 - PFX)))
BASE=$(( $(ipn $IP) / SIZE * SIZE ))
NETTXT="$(dot $BASE)/$PFX"
i=1
if [ "$1" = passive ]; then
  # refresh the ARP entries of hosts already seen (same /24 only), nothing else
  P24=${IP%.*}.
  SEEN=""; [ -f /run/netvakt.txt ] && SEEN=$($B tail -n +2 /run/netvakt.txt | $B awk -F'\t' -v p="$P24" 'index($4, p) == 1 {print $4}' | $B head -n 254)
  for H in $SEEN; do $B ping -c1 -W1 "$H" >/dev/null 2>&1 & done
  wait
  i=$SIZE   # skip the sweep
fi
while [ $i -lt $((SIZE - 1)) ]; do
  j=$i
  while [ $j -le $((i + 31)) ] && [ $j -lt $((SIZE - 1)) ]; do $B ping -c1 -W1 $(dot $((BASE + j))) >/dev/null 2>&1 & j=$((j + 1)); done
  wait
  i=$((i + 32))
done
GW=$($B ip route 2>/dev/null | $B awk '/^default/{print $3; exit}')
# 2. neighbours on wlan0 with MAC addresses (not ourselves, not the gateway)
if [ "$1" = passive ]; then NF24=${IP%.*}.; else NF24=""; fi   # passive: same /24 only
$B ip neigh show dev wlan0 | $B awk -v gw="$GW" -v me="$IP" -v p="$NF24" '$2 == "lladdr" && $1 != gw && $1 != me && (p == "" || index($1, p) == 1) {print $1, $3}' > /run/netvakt.hosts

# type guess from the maker's name, for devices not on the camera/IoT list
guess() {
  case "$1" in
    *Apple*) echo "Apple-tæki (iPhone, iPad eða Mac)";;
    *Samsung*) echo "Samsung-tæki (sími, spjaldtölva eða sjónvarp)";;
    *Google*) echo "Google-tæki (sími, Chromecast eða hátalari)";;
    *Intel*|*Liteon*|*LITE-ON*|*AzureWave*|*Hon\ Hai*|*Foxconn*|*Realtek*|*Chicony*|*Dell*|*Hewlett*|*Lenovo*|*ASUSTek*|*Micro-Star*|*GIGA-BYTE*|*Universal\ Global*|*Murata*|*Qualcomm*|*MediaTek*|*Microsoft*) echo "tölva (fartölva eða borðtölva)";;
    *Sonos*|*Bose*|*Harman*|*Bang*) echo "hátalari";;
    *LG\ Electronics*|*Sony*|*VIZIO*|*TCL*|*Hisense*|*Roku*|*Philips*|*Panasonic*) echo "sjónvarp eða streymitæki";;
    *Nintendo*) echo "leikjatölva (Nintendo)";;
    *Raspberry*) echo "smátölva (Raspberry Pi)";;
    *Ubiquiti*|*Cisco*|*NETGEAR*|*Netgear*|*Zyxel*|*ZyXEL*|*Huawei*|*HUAWEI*|*Technicolor*|*Sagemcom*|*Arcadyan*|*AVM*|*eero*|*Nokia*|*Aruba*|*Ruckus*|*MikroTik*|*Routerboard*) echo "netbúnaður (beinir eða aðgangspunktur)";;
    *Amazon*) echo "Amazon-tæki (Echo, Fire TV eða Kindle)";;
    *Ring*) echo "Ring-tæki (dyrabjalla, myndavél eða skynjari)";;
    *Atheros*) echo "tölva eða netbúnaður";;
    *Xiaomi*) echo "Xiaomi-tæki (sími eða snjalltæki)";;
    *) echo "tæki frá ${1%%,*}";;
  esac
}

# 3. classify; camera ports are checked on every device (fast: 1 s timeout)
: > /run/netvakt.tmp
while read HIP MAC; do
  P=$(echo "$MAC" | $B tr -d ':' | $B tr 'a-f' 'A-F' | $B cut -c1-6)
  LINE=$($B grep -m1 "^$P" /etc/oui-cat.txt 2>/dev/null)
  if [ -n "$LINE" ]; then
    CAT=$(echo "$LINE" | $B cut -f2); TYPE=$(echo "$LINE" | $B cut -f3); VEN=$(echo "$LINE" | $B cut -f4)
  else
    SEC=$(echo "$MAC" | $B cut -c2 | $B tr 'a-f' 'A-F')
    case "$SEC" in
      2|6|A|E) CAT="SLEMBI-MAC"; TYPE="sími eða tölva með falið auðkenni"; VEN="";;
      *) VEN=$($B grep -m1 "^$P" /etc/oui-db.txt 2>/dev/null | $B cut -f2)
         if [ -n "$VEN" ]; then CAT="THEKKT"; TYPE=$(guess "$VEN"); else CAT="OTHEKKT"; TYPE="óþekkt tæki"; fi;;
    esac
  fi
  PORTS=""
  for PORT in 554 8000 37777; do
    if $B nc -z -w 1 "$HIP" $PORT >/dev/null 2>&1; then PORTS="$PORTS $PORT"; fi
  done
  printf '%s\t%s\t%s\t%s\t%s\tporta:%s\n' "$CAT" "$TYPE" "$VEN" "$HIP" "$MAC" "${PORTS:- engin}" >> /run/netvakt.tmp
done < /run/netvakt.hosts
fi   # end of the scan (skipped by "mark")
[ -f $OKF ] || : > $OKF
apply_ok

# flagged = worth a look: cameras, open camera ports, unknown makers, possible microphones
FLAG=$($B awk -F'\t' '$1 !~ /^OK:/ && ($1=="KAMERA" || $1=="OTHEKKT" || $2 ~ /óstaðfest/ || $6 != "porta: engin") {n++} END {print n+0}' /run/netvakt.tmp)
OKN=$($B awk -F'\t' '$1 ~ /^OK:/ {n++} END {print n+0}' /run/netvakt.tmp)
# 3 Dec: ntfy when a camera is found, once per network and count (/run/netvakt-camnote), only if /etc/ntfy.conf
CAMN=$($B awk -F'\t' '$1 == "KAMERA" {n++} END {print n + 0}' /run/netvakt.tmp); CAMK="$($B cat /run/uplink-ssid 2>/dev/null)|$CAMN"
[ "$CAMN" -gt 0 ] && [ "$($B cat /run/netvakt-camnote 2>/dev/null)" != "$CAMK" ] && { echo "$CAMK" > /run/netvakt-camnote; /bin/sh /etc/notify.sh "Myndavél fannst" "Netvakt fann $CAMN myndavél(ar) á netinu sem síminn er tengdur" 4; }
echo "Netvakt $($B date -u +%H:%M) UTC  net $NETTXT  ok $OKN  flagged $FLAG" | $B cat - /run/netvakt.tmp > /run/netvakt.new
$B mv /run/netvakt.new /run/netvakt.txt

# 4. plain-language summary
TOT=$($B wc -l < /run/netvakt.tmp)
{
  echo "Skannað $($B date -u +%H:%M) UTC, net $NETTXT: $TOT tæki."
  if [ "$FLAG" = 0 ]; then echo "Ekkert grunsamlegt fannst."; else echo "Til skoðunar: $FLAG"; fi
  $B awk -F'\t' '
    function ending(ip,  a) { split(ip, a, "."); return "." a[4] }
    function ports(p,   s) {
      s = ""
      if (p ~ / 554/) s = s " Myndstraumur (554) opinn: líklega virk myndavél."
      if (p ~ / 8000/) s = s " Stjórnviðmót Hikvision-myndavéla (8000) opið."
      if (p ~ / 37777/) s = s " Stjórnviðmót Dahua-myndavéla (37777) opið."
      return s
    }
    $1 ~ /^OK:/ { okn++; next }
    $1 == "KAMERA" { print "· MYNDAVÉL frá " $3 " (" ending($4) ")." ports($6) " Athugaðu hvort hún beinist að rúmi eða baði."; next }
    $6 != "porta: engin" { print "· " $2 (($3 != "") ? " frá " $3 : "") " (" ending($4) ")." ports($6); next }
    $1 == "OTHEKKT" { print "· Óþekkt tæki (" ending($4) "): framleiðandi er ekki á neinum lista. Gæti verið ómerkt myndavél eða hljóðnemi."; next }
    $2 ~ /óstaðfest/ { print "· Snjalltæki með " $3 "-kubb (" ending($4) "). Slíkir kubbar eru í mörgu, m.a. földum hljóðnemum og myndavélum."; next }
    $1 == "HLJOD-IOT" && $2 == "hátalari" { n["snjallhátalari (með hljóðnema)"]++; next }
    { n[$2]++ }
    END {
      if (okn) { print ""; print "Samþykkt af þér á þessu neti: " okn " tæki (sjá Tæki og myndavélar)." }
      first = 1
      for (t in n) { if (first) { print ""; print "Venjuleg tæki:"; first = 0 } print "· " n[t] " x " t }
    }' /run/netvakt.tmp
  echo ""
  echo "Aðeins netið sem síminn er tengdur er skoðað. Engin innskráning í tæki."
} > /run/netvakt-human.tmp
$B mv /run/netvakt-human.tmp /run/netvakt-human.txt
$B rm -f /run/netvakt.tmp /run/netvakt.hosts

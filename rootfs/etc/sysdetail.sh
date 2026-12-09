#!/bin/sh
# Detail pages for the screen's "Minni" and "Geymsla" bars (30 Nov, owner's request): what uses the memory, and how
# the phone's whole storage is divided and used. Writes /run/detail-7.txt (memory) or /run/detail-8.txt (storage)
# in detail_page() format: first line = title, "## " = heading.   sysdetail.sh mem | disk
B=/bin/busybox
mb() { echo $(( ($1 + 512) / 1024 )); }   # kB -> MB
pct() {   # percent; one decimal (Icelandic comma) below 10 %
  [ "$2" -gt 0 ] || { echo 0; return; }
  t=$(( ($1 * 1000 + $2 / 2) / $2 )); if [ $t -lt 100 ]; then echo "$((t / 10)),$((t % 10))"; else echo $(( (t + 5) / 10 )); fi; }
friendly() {
  case "$1" in
    tailscaled) echo "VPN (tailscaled)";; hostapd) echo "Ferdanet (hostapd)";; wpa_supplicant) echo "Ytra net (wpa_supplicant)";;
    dnsmasq) echo "Nafnaþjónn og DHCP (dnsmasq)";; fbtext) echo "Skjárinn (fbtext)";; webvakt) echo "Vefsíðan (webvakt)";;
    dropbear) echo "Fjartenging (dropbear)";; dotfwd) echo "Dulkóðað DNS (dotfwd)";; sh) echo "Vaktir og skriftur (sh)";;
    btvakt|btbridge) echo "Bluetooth ($1)";; busybox) echo "Smáforrit (busybox: bið, mælingar)";;
    init) echo "Vaktir ræstar við ræsingu (init)";; udhcpc) echo "Vistfang ytra nets (udhcpc)";; *) echo "$1";;
  esac
}
case "$1" in
mem)
  O=/run/detail-7.txt
  eval "$($B awk '/^MemTotal:/{print "T="$2} /^MemFree:/{print "F="$2} /^MemAvailable:/{print "A="$2} /^Buffers:/{print "BU="$2} /^Cached:/{print "C="$2} /^Shmem:/{print "SH="$2}' /proc/meminfo)"
  # Pss (proportional): memory shared by many processes (busybox, libraries) is split between them, so the sum is real
  for d in /proc/[0-9]*; do
    n=$($B awk '/^Name:/{print $2; exit}' $d/status 2>/dev/null); [ -n "$n" ] || continue
    r=$($B awk '/^Pss:/{print $2; exit}' $d/smaps_rollup 2>/dev/null)
    [ -n "$r" ] || r=$($B awk '/^VmRSS:/{print $2}' $d/status 2>/dev/null)
    [ "${r:-0}" -gt 0 ] && echo "$n $r"
  done |
    $B awk '{s[$1] += $2; c[$1]++} END {for (k in s) print s[k], c[k], k}' | $B sort -rn > /run/mem-procs
  P=$($B awk '{t += $1} END {print t + 0}' /run/mem-procs)
  CACHE=$((BU + C - SH)); K=$((T - F - CACHE - P)); [ $K -lt 0 ] && K=0
  { echo "Minni: hvað notar það"
    echo "Heildarminni $(mb $T) MB. Laust til notkunar strax: $(mb $A) MB ($(pct $A $T) %)."
    echo ""
    echo "## Skipting"
    echo "Forrit: $(mb $P) MB ($(pct $P $T) %)"
    echo "Skyndiminni (losnar sjálft ef forrit þurfa): $(mb $CACHE) MB ($(pct $CACHE $T) %)"
    echo "Kjarninn og reklar: $(mb $K) MB ($(pct $K $T) %)"
    echo "Alveg ónotað: $(mb $F) MB ($(pct $F $T) %)"
    echo ""
    echo "## Forrit, stærst fyrst (% af heildarminni)"
    $B head -n 12 /run/mem-procs | while read -r r n name; do
      x=""; [ "$n" -gt 1 ] && x=" (${n} stk.)"
      echo "$(friendly "$name")$x: $(mb $r) MB · $(pct $r $T) %"
    done
  } > $O.tmp && $B mv $O.tmp $O ;;
disk)
  O=/run/detail-8.txt
  echo "Geymsla: skipting og notkun
Reikna, augnablik..." > $O
  tot=$(( $($B cat /sys/block/mmcblk0/size) / 2048 ))   # MiB
  u49=$(( $($B cat /sys/block/mmcblk0/mmcblk0p49/size) / 2048 ))
  sys=0; [ -f /sys/block/mmcblk0/mmcblk0p24/size ] && sys=$(( $($B cat /sys/block/mmcblk0/mmcblk0p24/size) / 2048 ))
  cch=0; [ -f /sys/block/mmcblk0/mmcblk0p25/size ] && cch=$(( $($B cat /sys/block/mmcblk0/mmcblk0p25/size) / 2048 ))
  other=$((tot - u49 - sys - cch))
  # 30 Nov (A/B): which root is running, and the size/use of the other one (mounted read-only for a moment)
  case " $($B cat /proc/cmdline) " in *" m6.root=/dev/mmcblk0p24 "*) me=B; odev=/dev/mmcblk0p49;; *) me=A; odev=/dev/mmcblk0p24;; esac
  mkdir -p /run/sd-o; ot=0; ou=0
  if mount -t ext4 -o ro,noload $odev /run/sd-o 2>/dev/null; then set -- $($B df -m /run/sd-o | $B awk 'NR==2 {print $2, $3}'); ot=$1; ou=$2; umount /run/sd-o; fi
  df_line() { $B df -m "$1" 2>/dev/null | $B awk 'NR==2 {print $2, $3, $4}'; }
  set -- $(df_line /); rt=$1; ru=$2; rf=$3
  set -- $(df_line /data); dt=${1:-0}; du_=${2:-0}; dfree=${3:-0}
  { echo "Geymsla: skipting og notkun"
    lt=$($B awk '{print $1}' /sys/class/mmc_host/mmc0/mmc0:*/life_time 2>/dev/null)
    wear=""; [ -n "$lt" ] && { w=$(( ($(printf %d "$lt") - 1) * 10 )); wear=" Ending: $w-$((w + 10)) % notað."; }
    echo "Flassminni símans: $((tot / 1024)),$(( (tot % 1024) * 10 / 1024 )) GB.$wear"
    echo ""
    echo "## Hvernig því er skipt"
    if [ $me = A ]; then oname=B; else oname=A; fi
    echo "Kerfið sem keyrir (rót $me): $rt MB, $ru MB notað ($(pct $ru $rt) %)"
    echo "Varakerfið (rót $oname, fyrir öruggar uppfærslur): $ot MB, $ou MB notað"
    echo "Gögn (/data, annálar og saga, sameiginleg): $dt MB, $du_ MB notað ($(pct $du_ $dt) %)"
    echo "Ræsiskrár (kjarni og ræsing, p25): $cch MB"
    echo "Ónotað svæði (milli rótar A og gagna): 2048 MB"
    echo "Ræsiforrit, fastbúnaður og annað frá framleiðanda (ekki snerta): $other MB"
    echo ""
    echo "## Hvað tekur plássið í kerfinu"
    for d in /usr /lib /opt /etc /bin /sbin /root /var; do
      [ -d $d ] && echo "$($B du -xsk $d 2>/dev/null | $B awk '{print $1}') $d"
    done | $B sort -rn | while read -r k d; do
      case $d in /usr) w="Forrit (/usr)";; /lib) w="Reklar og bókasöfn (/lib)";; /opt) w="Vafrinn (/opt)";; /etc) w="Stillingar og skriftur (/etc)";;
                 /root) w="Þróunarskrár (/root)";; /var) w="Breytileg gögn (/var)";; *) w="$d";; esac
      echo "$w: $(mb $k) MB"
    done
    echo ""
    echo "## Gagnasvæðið"
    for d in /data/log /data/hist; do [ -d $d ] && echo "$d $($B du -sk $d 2>/dev/null | $B awk '{print $1}')"; done | while read -r d k; do
      case $d in /data/log) w="Annálar";; /data/hist) w="Netsaga, ferðadagbók, mælingar";; esac
      if [ "$k" -ge 1024 ]; then echo "$w: $(( (k + 512) / 1024 )) MB"; else echo "$w: $k KB"; fi
    done
    echo "Laust: $dfree MB"
  } > $O.tmp && $B mv $O.tmp $O ;;
esac
exit 0

#!/bin/sh
# Self-test (28 Nov): run 3 min after boot (init) and after an update. Each check prints "ok|text" or
# "fail|text|hint" to /run/selfcheck.txt (2 Dec: the hint says in plain Icelandic what to do; status.sh shows it on the
# Tengivakt page, fbtext adds a "Endurræsa Wi-Fi" button there for the Ferdanet items); one line goes to the event log.
# Usage: selfcheck.sh [quiet]
B=/bin/busybox
. /etc/hw.sh
OUT=/run/selfcheck.txt; : > $OUT.tmp
c() { if eval "$2" >/dev/null 2>&1; then echo "ok|$1" >> $OUT.tmp; else echo "fail|$1|$3" >> $OUT.tmp; fi; }
run() { $B ps | $B grep -q "$1"; }
# 26 Dec: checks of the hotspot itself are skipped while it rests on purpose (apidle.sh)
apc() { if [ -f /run/ap-idle ]; then echo "skip|$1|Ferdanet í hvíld" >> $OUT.tmp; else c "$@"; fi; }
# 3 Dec: root cause first. No uplink (nolink/noinet) or a login page (portal / /run/captive) breaks DNS, clock, ad-block lists
# and more by itself: report ONLY the cause as a failure and mark what depends on it "skip|text|why" (not a failure).
# paused = the owner left the uplink on purpose: dependants skipped, no failure.
ns=$($B cut -d'|' -f1 /run/netstate.txt 2>/dev/null); ROOT=""; WHY=""
if [ -f /run/captive ] || [ "$ns" = portal ]; then ROOT=portal; WHY="netið krefst innskráningar"
elif [ "$ns" = nolink ]; then ROOT=nolink; WHY="ekki tengt ytra neti"
elif [ "$ns" = noinet ]; then ROOT=noinet; WHY="ytra netið svarar ekki"
elif [ "$ns" = paused ]; then ROOT=paused; WHY="ytra net aftengt að ósk eiganda"; fi
cdep() { if [ -n "$ROOT" ]; then echo "skip|$1|$WHY" >> $OUT.tmp; else c "$@"; fi; }   # c() for items that need the uplink
case $ROOT in
  portal) c "Innskráning á netinu" 'false' "Netið krefst innskráningar. Snertu gulu línuna efst á heimaskjá og skráðu þig inn." ;;
  nolink) c "Tengt ytra neti" 'false' "Síminn er ekki tengdur ytra neti. Snertu Ytra net og veldu net." ;;
  noinet) c "Internet svarar" 'false' "Ytra netið svarar ekki. Opnaðu Tengivakt (snertu Ytra net) og veldu innskráningu eða annað net." ;;
esac
# what to do when Ferdanet is not on air: depends on why
if [ -f /run/ap-dfs-blocked ]; then aph="Ytra netið er á radarrás (DFS) og Ferdanet getur ekki starfað þar. Veldu annað net eða rás undir Ytra net."
elif [ -f /run/flight ] && [ ! -f /run/flight-internal ]; then aph="Flugvélarhamur er á. Slökktu á honum (flugvélartáknið á heimaskjá)."
else aph="Ferdanet fór ekki í loftið. Ýttu á Endurræsa Wi-Fi hér fyrir neðan. Ef það dugar ekki endurræsir síminn sig sjálfur eftir 3 misheppnaðar tilraunir."; fi
# last state line of hostapd decides (a failed start can leave an old AP-ENABLED line above it)
apc "Ferdanet í loftinu" '$B grep -E "AP-ENABLED|AP-DISABLED|nitialization failed|Failed to set beacon" /var/log/hostapd.log | $B tail -n 1 | $B grep -q AP-ENABLED && [ "$($B cat /sys/class/net/ap0/operstate)" = up ]' "$aph"
if /usr/sbin/iw dev wlan0 link 2>/dev/null | $B grep -q freq; then
  sf=$(/usr/sbin/iw dev wlan0 link | $B awk '/freq:/{print int($2)}'); af=$(/usr/sbin/iw dev ap0 info 2>/dev/null | $B awk '/channel/{gsub(/\(/, "", $3); print int($3)}')
  apc "Ferdanet á sömu rás og ytra netið" '[ "$sf" = "$af" ]' "Ferdanet og ytra netið þurfa sömu rás. Wi-Fi-vaktin færir Ferdanet sjálf eftir um 2 mín.; annars: Endurræsa Wi-Fi."
  cdep "Nafnaþjónn svarar" '$B nslookup cp.cloudflare.com 127.0.0.1 | $B grep -q "Address.*[1-9]"' "Nafnaþjónninn svarar ekki. Wi-Fi-vaktin endurræsir hann innan mínútu; ef það dugar ekki: Endurræsa Wi-Fi."
  [ -z "$ROOT" ] && c "Internet svarar" '$B grep -q "^ok\|^portal" /run/netstate.txt' "Ytra netið svarar ekki. Opnaðu Tengivakt (snertu Ytra net) og veldu innskráningu eða annað net."
fi
cdep "Auglýsingavörn lokar" '$B nslookup doubleclick.net 127.0.0.1 | $B grep -q "0\.0\.0\.0"' "Auglýsingavörnin lokar ekki enn. Hún lagast oftast þegar listinn hefur hlaðist eða eftir Endurræsa Wi-Fi."
c "DHCP fyrir Ferdanet" '$B netstat -lnu 2>/dev/null | $B grep -q ":67 "' "Tæki fá ekki vistfang á Ferdanet. Ýttu á Endurræsa Wi-Fi."
c "Nafnaþjónn (dnsmasq)" '$B pidof dnsmasq' "Nafnaþjónninn er stopp. Wi-Fi-vaktin ræsir hann aftur innan mínútu; annars: Endurræsa Wi-Fi."
c "Eldveggur" '/usr/sbin/iptables -S INPUT | $B grep -q "FB_IN"' "Eldveggsreglur vantar. Endurræstu Wi-Fi; ef það dugar ekki skaltu slökkva á símanum og kveikja aftur."
[ "$KMAIN" = 1 ] && apc "Forgangsröðun (CAKE)" '/usr/sbin/tc qdisc show dev ap0 | $B grep -q cake' "Fylgir Ferdanet: forgangsröðunin er sett á þegar Ferdanet er komið í loftið. Lagast þá af sjálfu sér."
c "Skjár (fbtext)" '$B pidof fbtext' "Skjáforritið er ekki í gangi. Endurræstu símann (haltu inni aflrofa og slökktu, kveiktu aftur)."
c "Vefsíða" '$B pidof webvakt' "Vefþjónninn er stopp. Wi-Fi-vaktin ræsir hann aftur innan mínútu."
c "Vaktir (staða, tengivakt, Wi-Fi, hleðsla, rafhlaða)" 'run "[/]etc/status.sh" && run "[/]etc/keepalive.sh" && run "[/]etc/wifiwatch.sh" && run "[/]etc/charge-ctl.sh" && run "[/]etc/battery-guard.sh"' "Ein vaktin er stopp. Endurræstu símann ef þetta varir."
[ "$KMAIN" = 1 ] && c "Vaktari (endurræsir ef kjarninn frýs)" '[ "$($B cat /sys/class/watchdog/watchdog0/state 2>/dev/null)" = active ]' "Vaktari kjarnans er ekki virkur. Endurræstu símann; ef þetta varir þarf nýja kjarnaútgáfu."
cdep "Klukka rétt (tímaþjónn eða vefþjónar)" '[ -s /run/clock-src ] && [ "$($B cat /run/clock-src)" != none ]' "Klukkan er óstaðfest (enginn tímaþjónn svaraði). Tengdu símann við net með interneti."
# 3 Dec: the DoT forwarder (dotfwd, started by dnsvakt.sh) fell back to plain DNS although it was not asked to (no /etc/dns-plain),
# the net works and it has lasted 2 min (/run/dns-mode is only rewritten on a change). Same rule as the strip "DNS ódulkóðað".
if [ -f /run/dns-mode ] && [ ! -f /etc/dns-plain ]; then
  cdep "Dulkóðað DNS í notkun" '[ "$($B cat /run/dns-mode)" = dot ] || [ $(( $($B date +%s) - $($B stat -c %Y /run/dns-mode) )) -lt 120 ]' "DNS ódulkóðað: netið lokar líklega á dulkóðaðar nafnafyrirspurnir (port 853). Uppflettingar sjást á netinu; notaðu VPN fyrir viðkvæma umferð."
fi
c "Geymsla undir 90 %" '[ "$(df / | $B awk "NR==2{print int(\$5)}")" -lt 90 ]' "Geymslan er yfir 90 % full. Snertu Geymsla-súluna á heimaskjá til að sjá hvað tekur pláss."
# 30 Nov: the boot-time file system check (ramdisk e2fsck -p, rootfs init for /data): rc 0/1 fine, 4+ needs a look
[ -f /etc/fsck-root.last ] && c "Skráakerfi heilt við ræsingu" '[ "$($B sed -n "1s/^rc=\([0-9-]*\).*/\1/p" /etc/fsck-root.last)" -lt 4 ] && ! $B grep -q "rc=[4-9]" /var/log/fsck-data.log 2>/dev/null' "Skráakerfið þurfti viðgerð við ræsingu. Ef þetta endurtekur sig gæti geymslan verið biluð: taktu afrit."
# 30 Nov (Neon #7): the flash chip's own wear estimate (eMMC EXT_CSD): life_time 0x01..0x0a = 0-10 % .. 90-100 %
# used, pre_eol 1 normal / 2 warning / 3 urgent. Fails from 70 % worn or a pre-EOL warning.
lt=$($B awk '{print $1}' /sys/class/mmc_host/mmc0/mmc0:*/life_time 2>/dev/null); eol=$($B cat /sys/class/mmc_host/mmc0/mmc0:*/pre_eol_info 2>/dev/null)
[ -n "$lt" ] && { lp=$(( ($(printf %d "$lt") - 1) * 10 )); echo "$lp" > /run/emmc-wear
  c "Flassminni: $lp-$((lp + 10)) % af endingu notað" '[ $(printf %d "$lt") -lt 8 ] && [ "$(printf %d "${eol:-1}")" -lt 2 ]' "Flassminnið er farið að slitna. Skipuleggðu varabúnað og forðastu óþarfa skrif."; }
$B mv $OUT.tmp $OUT
n=$($B grep -c . $OUT); sk=$($B grep -c '^skip|' $OUT); bad=$($B grep '^fail|' $OUT | $B cut -d'|' -f2 | $B tr '\n' ',' | $B sed 's/,$//; s/,/, /g; s/  */ /g')
[ -f /run/ap-idle ] && WHY="${WHY:+$WHY, }Ferdanet í hvíld"
skx=""; [ "$sk" -gt 0 ] && skx=", $sk sleppt vegna: $WHY"
if [ -z "$bad" ]; then msg="Sjálfsprófun: allt í lagi ($((n - sk)) atriði$skx)"; else msg="Sjálfsprófun: í ólagi: $bad$skx"; fi
[ "$1" = quiet ] || /bin/sh /etc/ev.sh "$msg"
echo "$msg"

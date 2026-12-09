#!/bin/sh
# Vandamálagreining (29 Nov): "the network feels sloppy" -> find out where, in about a minute, and say it in
# plain words. Started from Tengivakt > Greina (screen) or the web page. Writes /run/diag.txt:
#   S|running|<what I am doing now>        first line while running, S|done|<time> at the end
#   R|ok|warn|bad|<title>|<detail>        one line per check, in order
#   V|<verdict>                           what is most likely wrong and what to do (several allowed)
# Checks, from near to far: signal -> the network's router (gateway) -> the internet -> name lookups ->
# crowding on the channel -> devices on Ferdanet -> speed and latency under load -> the router itself.
# The speed test uses ~20 MB; skipped on the backup network (phone data).
B=/bin/busybox; OUT=/run/diag.txt; T=/run/diag.tmp
[ -e /run/diag.lock ] && kill -0 "$($B cat /run/diag.lock)" 2>/dev/null && exit 0
echo $$ > /run/diag.lock; trap 'rm -f /run/diag.lock' EXIT
: > $T
st() { { echo "S|running|$1"; $B cat $T; } > $OUT.n && $B mv $OUT.n $OUT; }
r() { echo "R|$1|$2|$3" >> $T; }
v() { echo "V|$1" >> $T; nv=$((nv + 1)); }
pingstat() {   # host count -> "loss avg" (avg -1 when nothing came back)
  $B ping -c "$2" -i 0.2 -W 2 "$1" 2>/dev/null | $B awk '/packet loss/ { for (i = 1; i <= NF; i++) if ($i ~ /%/) { l = $i; sub(/%/, "", l) } }
    /min\/avg/ { split($4, a, "/"); g = a[2] } END { printf "%d %d\n", (l == "" ? 100 : l), (g == "" ? -1 : g) }'
}
nv=0

st "Les merkið frá sendinum..."
link=$(/usr/sbin/iw dev wlan0 link 2>/dev/null)
sig=$(echo "$link" | $B awk '/signal:/ {print $2}'); ss=$($B printf "%b" "$(echo "$link" | $B sed -n 's/^[[:space:]]*SSID: //p')" | $B sed 's/ *$//')
freq=$(echo "$link" | $B awk '/freq:/ {print int($2)}'); rate=$(echo "$link" | $B awk '/tx bitrate:/ {print int($3)}')
if [ -z "$sig" ]; then
  r bad "Ekki tengt ytra neti" "Veldu net á Ytra net."
  v "Ég er ekki tengdur neinu ytra neti. Veldu net (Ytra net) eða bíddu meðan ég tengist aftur."
  { $B cat $T; echo "S|done|$($B date -u +%H:%M)"; } > $OUT; exit 0
fi
if [ "$sig" -ge -64 ]; then lv=ok; elif [ "$sig" -ge -74 ]; then lv=warn; else lv=bad; fi
r $lv "Merki: $sig dBm" "$ss · $( [ "$freq" -ge 4900 ] && echo 5 || echo 2,4) GHz${rate:+ · $rate Mbit/s á loftinu}"
weak=0; [ $lv = bad ] && weak=1

st "Spyr beini netsins (gáttina)..."
gw=$(ip route 2>/dev/null | $B awk '/^default/ && /wlan0/ {print $3; exit}')
set -- $(pingstat "${gw:-0.0.0.0}" 20); gl=$1; ga=$2
if [ -z "$gw" ]; then r bad "Gátt netsins" "Engin gátt (ekkert IP-vistfang)"; gbad=1
elif [ "$ga" -lt 0 ]; then r warn "Gátt netsins" "Svarar ekki ping (sum net loka á það)"; gbad=0; gnoping=1
else
  if [ "$gl" -ge 10 ] || [ "$ga" -ge 60 ]; then lv=bad; gbad=1; elif [ "$gl" -ge 3 ] || [ "$ga" -ge 25 ]; then lv=warn; gbad=0; else lv=ok; gbad=0; fi
  r $lv "Gátt netsins" "$ga ms · tap $gl %"
fi

st "Spyr internetið..."
set -- $(pingstat 1.1.1.1 20); il=$1; ia=$2
[ "$ia" -lt 0 ] && { set -- $(pingstat 8.8.8.8 10); il=$1; ia=$2; }
if [ "$ia" -lt 0 ]; then lv=bad; ibad=1; r bad "Internet" "Svarar ekki"
else
  if [ "$il" -ge 10 ] || [ "$ia" -ge 250 ]; then lv=bad; ibad=1; elif [ "$il" -ge 3 ] || [ "$ia" -ge 100 ]; then lv=warn; ibad=0; else lv=ok; ibad=0; fi
  r $lv "Internet" "$ia ms · tap $il %"
fi

st "Prófa nafnauppflettingar..."
t0=$($B awk '{print $1}' /proc/uptime); n=0; ok=0
while [ $n -lt 3 ]; do n=$((n + 1)); $B nslookup "d$RANDOM$n.wikipedia.org" 127.0.0.1 >/dev/null 2>&1 && ok=$((ok + 1)); done
t1=$($B awk '{print $1}' /proc/uptime)
dm=$($B awk -v a="$t0" -v b="$t1" 'BEGIN { printf "%d", (b - a) * 1000 / 3 }')
dmode=$($B cat /run/dns-mode 2>/dev/null)
if [ "$dm" -ge 600 ]; then lv=bad; dbad=1; elif [ "$dm" -ge 250 ]; then lv=warn; dbad=0; else lv=ok; dbad=0; fi
r $lv "Nafnauppflettingar" "$dm ms · $( [ "$dmode" = dot ] && echo dulkóðaðar || echo venjulegar)"

st "Tel net á sömu rás..."
crowd=$(/usr/sbin/iw dev wlan0 scan dump 2>/dev/null | $B awk -v f="$freq" '/^BSS / {n++} /freq:/ && int($2) == f {c++} END {print c + 0}')
if [ "$crowd" -ge 15 ]; then lv=bad; elif [ "$crowd" -ge 8 ]; then lv=warn; else lv=ok; fi
r $lv "Þrengsli á rásinni" "$crowd sendar á rásinni"

st "Skoða tækin á Ferdanet..."
wd=$(/usr/sbin/iw dev ap0 station dump 2>/dev/null | $B awk '/^Station/ {m = $2} /signal:/ && $2 < -75 {print m; exit}')
nst=$(/usr/sbin/iw dev ap0 station dump 2>/dev/null | $B grep -c '^Station')
if [ -n "$wd" ]; then
  nm=$($B awk -F '\t' -v m="$wd" 'tolower($1) == tolower(m) {print $2}' /etc/dev-names 2>/dev/null)
  r warn "Tæki á Ferdanet" "$nst tengd · ${nm:-eitt tæki} með veikt samband við mig"
elif [ "$nst" = 0 ]; then r ok "Tæki á Ferdanet" "Ekkert tæki tengt"
else r ok "Tæki á Ferdanet" "$nst tengd · öll með gott samband"; fi

# 29 Nov: "silent blackholes": ports, UDP (calls), large packets, TLS handshakes (nettest, ~20 s)
nt=""
if [ -x /usr/sbin/nettest ]; then
  st "Prófa port, símtöl og stóra pakka..."
  nt=$(/usr/sbin/nettest 2>/dev/null)
  res() { echo "$nt" | $B awk -F'|' -v n="$1" '$1 == n {print $2; exit}'; }
  note() { echo "$nt" | $B awk -F'|' -v n="$1" '$1 == n {print $4; exit}'; }
  blk=""
  for t in "tcp993:tölvupóstur" "tcp587:póstsending" "tcp5228:Android-tilkynningar" "tcp5223:Apple-tilkynningar" "tcp22:SSH" "tcp853:dulkóðað DNS"; do
    [ "$(res ${t%%:*})" = blocked ] && blk="$blk${blk:+, }${t#*:}"
  done
  if [ "$(res tcp443)" != ok ]; then r bad "Port" "Vefport (443) svarar ekki"
  elif [ -n "$blk" ]; then r warn "Port" "Lokað: $blk"
  else r ok "Port" "Vefur, póstur og tilkynningar opin"; fi
  us=$(res udp_stun)
  if [ "$us" = ok ]; then r ok "Símtöl (UDP)" "Opið"; else r bad "Símtöl (UDP)" "Lokað"; fi
  mt=$(res mtu); mn=$(note mtu)
  if [ "$mt" = ok ]; then r ok "Stórir pakkar" "1500 bæti komast í gegn"
  elif [ "$mt" = blocked ]; then r bad "Stórir pakkar" "Stöðvast yfir $mn bætum"
  else r ok "Stórir pakkar" "Netið svarar ekki prófinu (ekki hægt að meta)"; fi
  th=$(res tls_hs); tn=$(note tls_hs)
  if [ "$th" = ok ]; then r ok "Dulkóðaðar tengingar" "Handaband í lagi"
  elif [ "$tn" = stall ]; then r bad "Dulkóðaðar tengingar" "Frjósa í handabandi"
  elif [ "$tn" = badcert ]; then r bad "Dulkóðaðar tengingar" "Falsað skírteini"
  else r warn "Dulkóðaðar tengingar" "Villa ($tn)"; fi
  [ "$(note udp_dns)" = hijacked ] && r warn "Nafnauppflettingar netsins" "Netið grípur þær (mínar eru dulkóðaðar)"
fi

if [ -f /run/on-backup ]; then
  r warn "Hraði" "Ekki mældur á varaneti (sparar gögn símans)"; sp=""; bloat=0
else
  st "Mæli hraða og svartíma undir álagi (um 30 s)..."
  ( $B sleep 1; $B ping -c 15 -i 0.2 -W 2 1.1.1.1 2>/dev/null | $B awk '/min\/avg/ {split($4, a, "/"); print int(a[2])}' > /run/diag.loaded ) &
  /bin/sh /etc/speedtest.sh; wait
  sp=$($B sed -n 's/.*niður \([0-9]*\) Mbit.*/\1/p' /run/speedtest.txt 2>/dev/null)
  la=$($B cat /run/diag.loaded 2>/dev/null); rm -f /run/diag.loaded
  bloat=0; [ -n "$la" ] && [ "$ia" -ge 0 ] && bloat=$((la - ia))
  if [ -z "$sp" ]; then r warn "Hraði" "Mæling tókst ekki (netið lokar e.t.v. á hana)"
  else
    if [ "$sp" -lt 3 ]; then lv=bad; elif [ "$sp" -lt 10 ]; then lv=warn; else lv=ok; fi
    r $lv "Hraði" "$sp Mbit/s niður"
    if [ "$bloat" -ge 150 ]; then lv=bad; elif [ "$bloat" -ge 60 ]; then lv=warn; else lv=ok; fi
    r $lv "Svartími undir álagi" "+$bloat ms við niðurhal"
  fi
fi

st "Skoða mig sjálfan..."
ld=$($B awk '{printf "%d", $1 * 100 / 8}' /proc/loadavg); . /etc/hw.sh; tc=$(cpu_max_c)   # 9 Dec: was the first thermal zone = the battery zone on mainline (hangs with the gauge)
if [ "$ld" -ge 80 ] || [ "${tc:-0}" -ge 70 ]; then lv=warn; me=1; else lv=ok; me=0; fi
r $lv "Ferðabeinir" "álag $ld % · ${tc:-?} °C"

# verdicts, nearest cause first
[ "$weak" = 1 ] && v "Merkið er veikt ($sig dBm). Færðu mig nær sendinum eða út að glugga: Tengivakt > Staður hjálpar."
[ "${gbad:-0}" = 1 ] && [ "$weak" = 0 ] && v "Sambandið við beini netsins er slæmt þó merkið sé gott. Líklega er sendirinn yfirhlaðinn$( [ "$crowd" -ge 8 ] && echo " eða rásin þröng ($crowd sendar)"). Prófaðu annað net, eða læstu mig á betri sendi (Staður)."
[ -n "$gnoping" ] && [ "${ibad:-0}" = 1 ] && v "Internetið svarar illa. Beinir netsins svarar ekki prófum, svo ég sé ekki hvort vandinn er hér inni eða úti. Prófaðu annað net eða varanetið."
[ -z "$gnoping" ] && [ "${gbad:-0}" = 0 ] && [ "${ibad:-0}" = 1 ] && v "Netið hérna inni er í lagi, en tenging þess út á internetið er slæm. Það get ég ekki lagað: prófaðu annað net eða varanetið."
[ "${dbad:-0}" = 1 ] && v "Nafnauppflettingar eru hægar ($dm ms). Síður eru þá lengi að byrja að hlaðast. Ég reyni dulkóðuðu leiðina og fell á venjulega ef hún er hæg."
[ -n "$sp" ] && [ "$sp" -lt 3 ] && v "Netið er hægt ($sp Mbit/s). Myndsímtöl ganga en stór niðurhöl ekki. Ég hef stillt forgangsröðunina eftir hraðanum."
[ "$bloat" -ge 60 ] && v "Svartíminn eykst um $bloat ms undir álagi á netinu sjálfu. Forgangsröðunin mín heldur Ferdanet stöðugu héðan í frá (stillt eftir mælingunni)."
[ -n "$wd" ] && v "${nm:-Eitt tæki} er með veikt samband við Ferdanet. Færðu það nær mér."
if [ -n "$nt" ]; then
  if [ "$mt" = blocked ] && [ -n "$mn" ] && [ "$mn" -ge 576 ] 2>/dev/null; then
    cur=$($B cat /sys/class/net/wlan0/mtu 2>/dev/null)
    if [ "${cur:-1500}" -gt "$mn" ]; then ip link set wlan0 mtu "$mn" 2>/dev/null && /bin/sh /etc/ev.sh "Greining: pakkastærð á ytra neti lækkuð í $mn bæti (stórir pakkar stöðvuðust)"; fi
    v "Stórir pakkar stöðvast á þessu neti (yfir $mn bætum), og þá hanga sumar síður og forrit án skýringar. Ég lækkaði pakkastærðina mína í $mn, svo það ætti að lagast."
  fi
  [ "$th" != ok ] && [ "$tn" = stall ] && v "Dulkóðaðar tengingar frjósa í miðju handabandi. Oftast er það pakkastærð eða milliliður á netinu. Prófaðu aftur eftir Greina; hjálpi það ekki, kveiktu á VPN (Alltaf)."
  [ "$us" != ok ] && v "Netið lokar á UDP. Myndsímtöl (WhatsApp, FaceTime, Meet) hiksta eða ná ekki sambandi. VPN (Alltaf) hjálpar: þá fara símtölin um göngin yfir vefportið, hægar en virka."
  [ -n "$blk" ] && v "Netið lokar á: $blk. Vefurinn virkar, en forrit sem nota þessi port gera það ekki$(echo "$blk" | $B grep -q tilkynningar && echo " (skilaboð berast seint)"). VPN (Alltaf) fer framhjá þessu."
fi
[ "$me" = 1 ] && v "Ég er undir miklu álagi eða heitur. Leyfðu mér að kólna og athugaðu hvort tæki sækir mikið (Ferdanet)."
pat=$(/bin/sh /etc/nethist.sh pattern 2>/dev/null)
[ -n "$pat" ] && v "Saga netsins: það dettur oftast út kl. $pat. Á þeim tíma getur varanetið hjálpað (Ytra net > Varanet)."
[ "$nv" = 0 ] && v "Allt lítur vel út hjá mér og netinu. Ef ein síða eða app er hægt er líklega vandinn þar. Prófaðu aftur ef það versnar."
{ $B cat $T; echo "S|done|$($B date -u +%H:%M)"; } > $OUT.n && $B mv $OUT.n $OUT
/bin/sh /etc/ev.sh "Vandamálagreining: $($B grep -c '^V|' $OUT) niðurstaða/ur, fyrst: $($B sed -n 's/^V|//p' $OUT | $B head -n 1 | $B cut -c1-80)"

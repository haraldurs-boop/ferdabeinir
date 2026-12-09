#!/bin/sh
# Browser ad/tracker filter update (2 Dec), at most once a week, called from the blocklist-update.sh loop.
#   browserfilter-update.sh          one attempt if the last success is 7+ days old (the loop's call)
#   browserfilter-update.sh now      one attempt now, ignoring the 7-day age (for testing; every safety check stays)
#   browserfilter-update.sh status   print the status line
# What it does: download the three ABP/WebKit lists (URLs just below, the only place they are written), check size and
# shape, convert + merge with /usr/sbin/abp2webkit (static C port of browser/wayland/abp2webkit.py, no python), compile the
# result with pvfilter inside the browser chroot into a NEW store directory and swap it in only if that worked. The old
# store stays as store.prev; the browser is never left without a working store.
# Download (3 Dec): /etc/fetch.sh = curl with certificate checking inside the Alpine chroot (busybox wget does not verify TLS
# certificates). No chroot/curl/CA or a bad certificate = failure (the required EasyList fails the run, the optional lists keep
# their last good copy); never a wget fallback.
# Safety (same rules as blocklist-update.sh / adblock-strong.sh):
#  - only on a trusted uplink (SSID in /etc/blocklist-trusted), never in captive or flight mode
#  - never while the browser is open (/run/browser-active): postponed to the next loop round; a compile that is
#    running when the browser is opened is killed (the old store stays)
#  - each file must look like what it is, the merged list must keep 70-130 % of the previous rule count, and must not
#    contain a rule that hides body/html/div everywhere or blocks everything (a forged list could only break pages)
#  - run niced, with a timeout; one run at a time (/run/browserfilter.lock)
B=/bin/busybox
. /etc/hw.sh
# ---- the lists (one place) ----
URL_BASE=https://easylist-downloads.adblockplus.org/easylist_min_content_blocker.json   # EasyList as WebKit JSON (required)
URL_IS=https://adblock.gardar.net/is.abp.txt                                            # Icelandic ABP list (optional)
URL_COOKIE=https://secure.fanboy.co.nz/fanboy-cookiemonster.txt                          # Cookie Monster (optional)
# ---- places ----
WL=/data/browser-wpe                      # the Alpine aarch64 browser chroot
PV=$WL/var/lib/pvfilter                   # = /var/lib/pvfilter inside the chroot
STORE=$PV/store NEW=$PV/store.new PREV=$PV/store.prev
LISTS=$PV/lists WORK=$PV/work
NAME=easylist                             # identifier portalvafri loads
CONV=/usr/sbin/abp2webkit
STAMP=/etc/browserfilter.updated COUNT=/etc/browserfilter.count STATUS=/etc/browserfilter.status
LOCK=/run/browserfilter.lock BUSY=/run/browserfilter-busy RETRY=/run/browserfilter.retry
ev() { /bin/sh /etc/ev.sh "$*"; }
nowfmt() { $B date -u '+%d.%m %H:%M'; }
status() { echo "$*" > $STATUS.tmp && $B mv $STATUS.tmp $STATUS; chmod 644 $STATUS; }

[ "$1" = status ] && { $B cat $STATUS 2>/dev/null || echo "Vafrasía: ekki uppfærð ennþá"; exit 0; }

# a swap that was interrupted (power loss between the two renames): put the previous store back
[ -d $STORE ] || { [ -d $PREV ] && $B mv $PREV $STORE && ev "Vafrasía: fyrri sía sett aftur (hálfkláruð skipti)"; }

now=$($B date +%s)
[ "$now" -gt 1700000000 ] || exit 0                                        # clock not set yet
last=$($B cat $STAMP 2>/dev/null); last=${last:-0}
[ "$1" = now ] || [ $((now - last)) -ge 604800 ] || exit 0
rt=$($B cat $RETRY 2>/dev/null); [ "$1" = now ] || [ "$now" -ge "${rt:-0}" ] || exit 0   # after a failure: not before tomorrow
[ -d $WL/usr ] || exit 0                                                   # no browser chroot on this phone
[ -f /run/browser-active ] && exit 0                                       # browser open: next round
[ -f /run/flight ] && exit 0
[ -f /run/captive ] && exit 0
$B grep -q "^ok" /run/netstate.txt 2>/dev/null || exit 0
ip route get 1.1.1.1 2>/dev/null | $B grep -q "dev wlan0" || exit 0
ssid=$($B printf "%b" "$(/usr/sbin/iw dev wlan0 link 2>/dev/null | $B sed -n "s/^[[:space:]]*SSID: //p")")
$B grep -qxF "$ssid" /etc/blocklist-trusted 2>/dev/null || { echo "BFUPD not a trusted network" > /dev/kmsg; exit 0; }
# battery: not when it is low and not charging (the compile loads the CPU for a minute or two)
cap=$($B cat $PSB/capacity 2>/dev/null); st=$($B cat $PSB/status 2>/dev/null)
[ "${cap:-100}" -ge 30 ] || [ "$st" = Charging ] || exit 0

if ! $B mkdir $LOCK 2>/dev/null; then   # one at a time; a lock from a dead run is removed
  p=$($B cat $LOCK/pid 2>/dev/null); [ -n "$p" ] && [ -d /proc/$p ] && exit 0
  rm -rf $LOCK; $B mkdir $LOCK 2>/dev/null || exit 0
fi
echo $$ > $LOCK/pid; : > $BUSY
MOUNTED=""
cleanup() {
  for m in $MOUNTED; do $B umount $WL/$m 2>/dev/null; done; MOUNTED=""
  rm -rf $WORK $NEW; rm -f $BUSY; rm -rf $LOCK
}
fail() {   # $1 = reason (Icelandic); the old store stays
  ev "Vafrasía: uppfærsla mistókst ($1), fyrri sía í notkun"
  status "Vafrasía: síðasta uppfærsla mistókst ($(nowfmt) UTC: $1); fyrri sía í notkun"
  echo $((now + 86400)) > $RETRY; cleanup; exit 1
}
trap 'cleanup; exit 1' INT TERM

# --- tools present? (a clear event instead of failing silently) ---
[ -x $CONV ] || fail "abp2webkit vantar ($CONV)"
PVF=""
for c in usr/local/bin/pvfilter usr/bin/pvfilter root/pvfilter opt/pvfilter/pvfilter var/lib/pvfilter/pvfilter usr/local/sbin/pvfilter home/pvfilter; do
  [ -x $WL/$c ] && { PVF=/$c; break; }
done
[ -n "$PVF" ] || fail "pvfilter vantar í $WL (þýddu pvfilter.c í chroot og settu í /usr/local/bin)"
kb=$($B df -k $WL 2>/dev/null | $B awk 'NR==2{print $4}'); [ "${kb:-0}" -ge 80000 ] || fail "of lítið pláss á /data (${kb:-0} kB)"
mem=$($B awk '/^MemAvailable:/{print $2}' /proc/meminfo); [ "${mem:-0}" -ge 150000 ] || fail "of lítið minni (${mem:-0} kB laust)"

rm -rf $WORK; $B mkdir -p $WORK $LISTS; chmod 755 $PV $WORK

# --- download + shape check:  fetch URL DEST MIN MAX KIND(json|abp) ---
fetch() {
  rm -f "$2"
  $B nice -n 10 /bin/sh /etc/fetch.sh "$1" "$2" 170 || return 1
  s=$($B stat -c %s "$2" 2>/dev/null); s=${s:-0}
  [ "$s" -ge "$3" ] && [ "$s" -le "$4" ] || { rm -f "$2"; return 1; }
  if [ "$5" = json ]; then
    [ "$($B head -c 4096 "$2" | $B tr -d ' \t\r\n' | $B head -c 1)" = "[" ] || { rm -f "$2"; return 1; }
    [ "$($B grep -c '"trigger"' "$2")" -ge 10000 ] || { rm -f "$2"; return 1; }
  else
    $B head -n 6 "$2" | $B tr -d '\r' | $B grep -qE '^(\[Adblock|!)' || { rm -f "$2"; return 1; }
    [ "$($B grep -c '^[|.a-z0-9]' "$2")" -ge 20 ] || { rm -f "$2"; return 1; }
  fi
  return 0
}
fetch $URL_BASE $WORK/easylist.json 1500000 40000000 json || fail "EasyList náðist ekki eða lítur ekki rétt út ($($B cat /run/fetch.why 2>/dev/null))"
NOTE=""
fetch $URL_IS $WORK/is.abp.txt 800 2000000 abp || {
  if [ -s $LISTS/is.abp.txt ]; then $B cp $LISTS/is.abp.txt $WORK/is.abp.txt; NOTE="$NOTE íslenski listinn gamall;"; else : > $WORK/is.abp.txt; NOTE="$NOTE íslenski listinn vantar;"; fi; }
fetch $URL_COOKIE $WORK/cookie.txt 100000 8000000 abp || {
  if [ -s $LISTS/cookie.txt ]; then $B cp $LISTS/cookie.txt $WORK/cookie.txt; NOTE="$NOTE kökulistinn gamall;"; else : > $WORK/cookie.txt; NOTE="$NOTE kökulistinn vantar;"; fi; }

# nothing new since the last build? (and a store exists) -> just note the check
sum=$($B cat $WORK/easylist.json $WORK/is.abp.txt $WORK/cookie.txt | $B md5sum | $B cut -d' ' -f1)
if [ "$sum" = "$($B cat $LISTS/sum 2>/dev/null)" ] && [ -d $STORE ] && [ -z "$NOTE" ]; then
  echo "$now" > $STAMP; echo "BFUPD unchanged" > /dev/kmsg
  status "Vafrasía: $($B cat $COUNT 2>/dev/null) reglur, athugað $(nowfmt) UTC, engin breyting"
  cleanup; exit 0
fi

# --- convert + merge, then sanity checks ---
$B nice -n 15 $CONV --merge $WORK/easylist.json $WORK/merged.json $WORK/is.abp.txt $WORK/cookie.txt > $WORK/conv.txt 2>&1 || fail "umbreyting mistókst"
n=$($B grep -c '"trigger"' $WORK/merged.json)
[ "$n" -ge 20000 ] || fail "of fáar reglur ($n)"
old=$($B cat $COUNT 2>/dev/null); old=${old:-0}
if [ "$old" -gt 0 ] && { [ $((n * 10)) -lt $((old * 7)) ] || [ $((n * 10)) -gt $((old * 13)) ]; }; then fail "of mikil breyting ($n reglur, áður $old)"; fi
# a rule that would blank or block every page (outside rules limited to named domains)
bad=$($B grep -E '"url-filter":"\.\*"' $WORK/merged.json | $B grep -E '"type":"block"' | $B grep -vc 'if-domain')
bad2=$($B grep -E '"selector":"(html|body|\*|div|a|p|span|img|head|main)"' $WORK/merged.json | $B grep -vc 'if-domain')
[ "${bad:-1}" = 0 ] && [ "${bad2:-1}" = 0 ] || fail "hættuleg regla í listanum"

# --- compile with pvfilter in the chroot (slow: ~1-2 min), killed at once if the browser is opened ---
for m in proc sys dev; do
  if ! $B grep -q " $WL/$m " /proc/mounts; then $B mount -o bind /$m $WL/$m && MOUNTED="$MOUNTED $m" || fail "mount $m mistókst"; fi
done
rm -rf $NEW; $B mkdir -p $NEW; chmod 755 $NEW
$B nice -n 15 $B timeout 900 $B chroot $WL /usr/bin/env -i PATH=/usr/local/bin:/usr/bin:/bin HOME=/tmp \
  $PVF /var/lib/pvfilter/store.new $NAME /var/lib/pvfilter/work/merged.json > $WORK/pv.out 2>&1 &
cp=$!; t0=$($B date +%s)
while [ -d /proc/$cp ]; do
  if [ -f /run/browser-active ]; then kill $cp 2>/dev/null; $B sleep 2; kill -9 $cp 2>/dev/null; wait $cp 2>/dev/null; fail "vafrinn var opnaður, reyni aftur síðar"; fi
  $B sleep 2
done
wait $cp; rc=$?
for m in $MOUNTED; do $B umount $WL/$m 2>/dev/null; done; MOUNTED=""
secs=$(($($B date +%s) - t0))
[ $rc = 0 ] && [ "$($B tail -n 1 $WORK/pv.out)" = ok ] || fail "þýðing mistókst: $($B tail -n 1 $WORK/pv.out | $B head -c 60)"
sz=$($B ls -l $NEW | $B awk '$1 ~ /^-/ {s += $5} END {print s + 0}')
[ "$sz" -ge 200000 ] || fail "ný sía of lítil ($sz bæti)"

# --- swap (the browser is closed; checked again) ---
[ -f /run/browser-active ] && fail "vafrinn var opnaður, reyni aftur síðar"
chmod -R a+rX $NEW
rm -rf $PREV
$B mv $STORE $PREV 2>/dev/null; $B mv $NEW $STORE || { $B mv $PREV $STORE; fail "skipti á síu mistókst"; }
$B sync
for f in easylist.json is.abp.txt cookie.txt; do [ -s $WORK/$f ] && $B cp $WORK/$f $LISTS/$f; done   # last good downloads
[ -z "$NOTE" ] && echo "$sum" > $LISTS/sum || rm -f $LISTS/sum   # a build with an old/missing list is retried next week
echo "$n" > $COUNT; echo "$now" > $STAMP; rm -f $RETRY
status "Vafrasía: $n reglur, uppfærð $(nowfmt) UTC${NOTE:+ (}${NOTE%;}${NOTE:+)}"
ev "Vafrasía uppfærð ($n reglur, þýðing $secs s${NOTE:+,}${NOTE%;})"
cleanup; exit 0

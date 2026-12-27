#!/bin/sh
# fb-ctl health (8 Dec): READ-ONLY check of the running router, for the owner's next agent or a quick look over ssh.
# Prints one line per item, "OK ..." or "WARN ...", and exits 0 if all OK, 1 otherwise. Never touches the fuel gauge
# driver (reads battd's /run/batt only) and changes nothing.
. ${FB_LIB:-/etc/fb/lib.sh}
w=0
ok()   { echo "OK   $*"; }
warn() { echo "WARN $*"; w=1; }
# 1. every loop runs exactly once (two writers / a stale copy bit us on 8 Dec)
for n in /etc/fb/state.sh /etc/keepalive.sh /etc/wifiwatch.sh /etc/status.sh /etc/failover.sh /etc/dnsvakt.sh \
         /etc/thermal-guard.sh /etc/battery-guard.sh /etc/charge-ctl.sh /etc/fb/battd.sh; do
  c=$($B ps -o pid,ppid,args 2>/dev/null | $B awk -v f="$n" '$3 == "/bin/sh" && $4 == f && NF == 4 {print $2}' | $B sort -u | $B wc -l)
  # count distinct parents: a loop's own subshells share its pid as parent; 1 parent group = 1 instance
  if [ "$c" = 0 ]; then warn "$n not running"; elif [ "$c" -gt 2 ]; then warn "$n: $c instances?"; else ok "$n running"; fi
done
for d in fbtext webvakt dnsmasq hostapd dotfwd; do
  [ $d = hostapd ] && [ -e $FB_RUN/ap-idle ] && { ok "hostapd resting (no devices, apidle.sh)"; continue; }
  $B pidof $d >/dev/null && ok "$d running" || warn "$d not running"; done
# 2. state freshness
if [ -s $FB_STATE_ENV ]; then
  ts=$($B sed -n 's/^TS_MONO=//p' $FB_STATE_ENV); age=$(( $(fb_mono) - ${ts:-0} ))
  [ $age -le 30 ] && ok "fb-state.env fresh (${age}s, $($B sed -n 's/^UP=//p' $FB_STATE_ENV))" || warn "fb-state.env stale (${age}s)"
else warn "no $FB_STATE_ENV"; fi
# 3. battery mirror (battd)
if [ -e $FB_RUN/batt/hung ]; then warn "fuel gauge HUNG since uptime $(cat $FB_RUN/batt/hung): reboot advised"
elif [ -s $FB_RUN/batt/ok ]; then a=$(( $(fb_mono) - $(cat $FB_RUN/batt/ok) )); [ $a -le 60 ] && ok "battd mirror fresh (${a}s, $(cat $FB_RUN/batt/capacity)%)" || warn "battd mirror ${a}s old"
else warn "battd mirror missing"; fi
# 4. errors in the daemons' logs (last 200 lines each)
for f in status keepalive wifiwatch failover dnsvakt state-run battd thermal battery-guard charge-ctl powersave fbtext webvakt; do
  L=$FB_LOG/$f.log; [ -f $L ] || continue
  e=$($B tail -n 200 $L | $B grep -ciE "not found|syntax error|can't open|unexpected|arithmetic")
  [ "$e" = 0 ] || warn "$f.log: $e error lines in the last 200 (e.g. $($B tail -n 200 $L | $B grep -iE "not found|syntax error|can't open|unexpected|arithmetic" | $B tail -n 1 | $B cut -c1-90))"
done
# 5. space
for m in /data / /run; do p=$($B df $m 2>/dev/null | $B awk 'NR == 2 {sub(/%/, "", $5); print $5}'); [ "${p:-0}" -lt 85 ] && ok "$m ${p}% used" || warn "$m ${p}% used"; done
# 7. (9 Dec, Neon) filesystem errors must not grow; zombies; inodes; free memory (no swap)
rdev=$($B awk '$2 == "/" {print $1; exit}' $FB_PREFIX/proc/mounts 2>/dev/null); rdev=${rdev##*/}   # the root device, read only
EC=$FB_PREFIX/sys/fs/ext4/${rdev:-none}/errors_count; BASE=$FB_ETC/fb-ext4-errors
if [ -r $EC ]; then read -r ec < $EC; [ -s $BASE ] || echo "$ec" > $BASE; read -r eb < $BASE
  [ "$ec" -gt "$eb" ] 2>/dev/null && warn "root ext4 errors grew $eb -> $ec (offline e2fsck advised)" || ok "root ext4 errors $ec (baseline $eb)"; fi
z=0; for st in $FB_PREFIX/proc/[0-9]*/stat; do s=""; [ -r $st ] && read -r _ _ s _ < $st; [ "$s" = Z ] && z=$((z + 1)); done 2>/dev/null
[ $z -le 5 ] && ok "zombies $z" || warn "zombies $z"
for m in /data /; do p=$($B df -i $m 2>/dev/null | $B awk 'NR == 2 {sub(/%/, "", $5); print $5}'); [ "${p:-0}" -lt 80 ] && ok "$m inodes ${p}%" || warn "$m inodes ${p}%"; done
ma=$($B awk '/^MemAvailable:/ {print int($2 / 1024)}' $FB_PREFIX/proc/meminfo 2>/dev/null)
[ "${ma:-0}" -ge 200 ] && ok "MemAvailable ${ma} MB" || warn "MemAvailable ${ma} MB"
# 6. incident queue
q=$(ls $FB_LOG/fb-incidents/queue/*.json 2>/dev/null | $B wc -l); [ "$q" -le 3 ] && ok "incident queue $q" || warn "incident queue $q (cloud unreachable?)"
exit $w

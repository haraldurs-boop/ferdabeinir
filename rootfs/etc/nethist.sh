#!/bin/sh
# Network history by hour of day (29 Nov): how each network behaves over the day, so a pattern like
# "drops every evening 18-22" shows. /etc/net-hours (root only), one line per network and local hour:
#   ssid<TAB>hour<TAB>minutes<TAB>bad minutes<TAB>ping sum<TAB>ping count<TAB>loss sum<TAB>last epoch
#   nethist.sh state STATE      once a minute from keepalive (ok counts as good; noinet/nolink as bad)
#   nethist.sh ping MS LOSS     from pingtest (every 15 min)
#   nethist.sh pattern [SSID]   prints "18-22" when some hours are clearly worse (for Greina and the page)
# Kept to 30 networks; a network not seen for 30 days is dropped.
# Also the travel journal (29 Nov, "Ferðadagbók"): one line per stay on a network in /etc/ferdalog (root only,
# never leaves the phone, entries older than 48 h deleted):
#   start<TAB>end<TAB>ssid<TAB>minutes<TAB>bad minutes<TAB>avg ping<TAB>flags (p=login page b=backup a=attack)<TAB>city
# The open stay is in /run/journal.cur. Off when /etc/ferdalog-off exists.
B=/bin/busybox; F=/etc/net-hours
S=$($B head -n 1 /run/uplink-ssid 2>/dev/null); export S
off=$($B awk '{print $2 + 0}' /run/localtz.txt 2>/dev/null); now=$($B date +%s)
h=$(( ((now + ${off:-0}) % 86400) / 3600 ))
upd() {   # $1 add-minutes $2 add-bad $3 ping $4 pingn $5 loss
  [ -n "$S" ] || exit 0
  [ -f $F ] || { : > $F; chmod 600 $F; }
  $B awk -F'\t' -v OFS='\t' -v h=$h -v m=$1 -v b=$2 -v p=$3 -v pn=$4 -v l=$5 -v t=$now 'BEGIN { s = ENVIRON["S"] }
    $8 + 0 < t - 2592000 { next }
    $1 == s && $2 == h { $3 += m; $4 += b; $5 += p; $6 += pn; $7 += l; $8 = t; f = 1 } { print }
    END { if (!f) print s, h, m, b, p, pn, l, t }' $F > $F.$$ && $B mv $F.$$ $F
  [ "$($B cut -f1 $F | $B sort -u | $B wc -l)" -gt 30 ] && { $B sort -t'	' -k8,8n $F | $B tail -n 720 > $F.$$ && $B mv $F.$$ $F; }
}
J=/etc/ferdalog; C=/run/journal.cur
jclose() {   # write the open stay to the journal
  [ -s $C ] || return 0
  IFS='	' read -r js jss jm jb jp jn jf < $C
  [ "${jm:-0}" -ge 1 ] && { [ -f $J ] || { : > $J; chmod 600 $J; }
    ap=-1; [ "${jn:-0}" -gt 0 ] && ap=$((jp / jn)); city=$($B awk '{print $1}' /run/localtz.txt 2>/dev/null)
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$js" "$now" "$jss" "$jm" "$jb" "$ap" "$jf" "${city##*/}" >> $J; }
  rm -f $C
}
journal() {   # $1 good/bad minute, $2 ping ms (or empty)
  [ -f /etc/ferdalog-off ] && { rm -f $C; return 0; }
  if [ -s $C ] && [ "$($B cut -f2 $C)" != "$S" ]; then jclose; fi
  [ -n "$S" ] || { jclose; return 0; }
  [ -s $C ] || printf '%s\t%s\t0\t0\t0\t0\t\n' "$now" "$S" > $C
  fl=""; [ -f /run/captive ] && fl=p; [ -f /run/on-backup ] && fl="${fl}b"; [ "$($B awk -v t=$((now - 1800)) '$1 > t' /run/ids.alerts 2>/dev/null | $B wc -l)" -gt 0 ] && fl="${fl}a"
  $B awk -F'\t' -v OFS='\t' -v m="$1" -v p="$2" -v fl="$fl" '{ if (m == "g") $3++; else if (m == "b") { $3++; $4++ }
    if (p != "") { $5 += p; $6++ }; for (i = 1; i <= length(fl); i++) { c = substr(fl, i, 1); if (index($7, c) == 0) $7 = $7 c } print }' $C > $C.$$ && $B mv $C.$$ $C
  # 48 h only
  [ -f $J ] && $B awk -F'\t' -v t=$((now - 172800)) '$2 + 0 >= t' $J > $J.$$ && $B mv $J.$$ $J && chmod 600 $J
}
case "$1" in
  state)
    case "$2" in ok|portal) journal g;; noinet|nolink) journal b;; flight|paused) S=""; journal x;; esac
    case "$2" in ok) upd 1 0 0 0 0;; noinet|nolink) upd 1 1 0 0 0;; esac ;;
  ping) [ "$2" -ge 0 ] 2>/dev/null && { upd 0 0 "$2" 1 "${3:-0}"; journal x "$2"; } ;;
  clear) rm -f $J $C ;;
  pattern)
    [ -n "$2" ] && S=$2
    $B awk -F'\t' 'BEGIN { s = ENVIRON["S"] } $1 == s { m[$2] = $3; bd[$2] = $4; tot += $3; totb += $4 }
      END { if (tot < 600) exit; avg = totb / tot
        for (i = 0; i < 24; i++) bad[i] = (m[i] >= 30 && bd[i] / m[i] > 0.1 && bd[i] / m[i] > 3 * avg)
        for (i = 0; i < 24; i++) if (bad[i] && !bad[(i + 23) % 24]) { j = i; while (bad[(j + 1) % 24] && j < i + 23) j++
          printf "%s%d-%d", (o++ ? ", " : ""), i, (j + 1) % 24 }
        if (o) print "" }' $F 2>/dev/null ;;
esac

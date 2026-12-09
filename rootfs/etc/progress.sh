#!/bin/sh
# Step-by-step progress for the screen (30 Nov, Neon UI idea 1: "is it still doing something?").
# One line in /run/ui-progress that only fbtext reads (the Wi-Fi watchers keep using /run/wifi-state.txt):
#   T0|MAX|STEP|N|OWNER|TITLE|STEPTEXT|CANCEL
# The screen shows N step boxes (STEP blinks once a second), the step text, the seconds since T0 against MAX,
# and a "Hætta við" button when CANCEL is set (a tap writes CANCEL to /run/progress-cancel).
#   progress.sh begin OWNER MAX N "Title" [CANCEL]   only if no other owner's progress is live
#   progress.sh step OWNER STEP "text"
#   progress.sh end OWNER
B=/bin/busybox; F=/run/ui-progress
clean() { printf '%s' "$1" | $B tr '|\n' '/ ' | $B head -c 120; }
field() { $B cut -d'|' -f"$1" $F 2>/dev/null; }
live() {   # another owner's progress that is not stale (T0 + MAX + 60 s)
  [ -f $F ] || return 1
  [ "$(field 5)" = "$1" ] && return 1
  t0=$(field 1); mx=$(field 2); now=$($B date +%s)
  [ -n "$t0" ] && [ -n "$mx" ] && [ $((t0 + mx + 60)) -gt "$now" ] 2>/dev/null
}
case "$1" in
  begin)
    live "$2" && exit 0
    rm -f /run/progress-cancel
    echo "$($B date +%s)|$3|1|$4|$2|$(clean "$5")|...|$6" > $F.tmp && mv $F.tmp $F ;;
  step)
    [ "$(field 5)" = "$2" ] || exit 0
    l=$($B cat $F); echo "$l" | $B awk -F'|' -v s="$3" -v t="$(clean "$4")" 'BEGIN{OFS="|"} {$3 = s; $7 = t; print}' > $F.tmp && mv $F.tmp $F ;;
  end)
    [ "$(field 5)" = "$2" ] && rm -f $F /run/progress-cancel ;;
  *) echo "usage: progress.sh begin|step|end OWNER ..." ;;
esac
exit 0

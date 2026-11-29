#!/bin/sh
# Something the router did by itself (29 Nov): shown on the priority strip for 2 min with its reason, and logged.
#   autonote.sh "Skipti yfir á varanet: ekkert internet í 3 mín."
[ -n "$1" ] || exit 0
printf '%s|%s\n' "$(/bin/busybox date +%s)" "$1" > /run/auto-note.tmp && /bin/busybox mv /run/auto-note.tmp /run/auto-note
/bin/sh /etc/ev.sh "$1"
# 29 Nov: after anything I changed by myself, a self-test 90 s later; only a failure is reported (once)
if [ -z "$AUTONOTE_NOCHECK" ] && ! [ -f /run/autocheck.pending ]; then
  : > /run/autocheck.pending
  ( /bin/busybox sleep 90; rm -f /run/autocheck.pending
    r=$(/bin/sh /etc/selfcheck.sh quiet)
    case "$r" in *"í ólagi"*) AUTONOTE_NOCHECK=1 /bin/sh /etc/autonote.sh "Eftir breytinguna: $r";; esac
  ) </dev/null >/dev/null 2>&1 &
fi

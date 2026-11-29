#!/bin/sh
# Something the router did by itself (29 Nov): shown on the priority strip for 2 min with its reason, and logged.
#   autonote.sh "Skipti yfir á varanet: ekkert internet í 3 mín."
[ -n "$1" ] || exit 0
printf '%s|%s\n' "$(/bin/busybox date +%s)" "$1" > /run/auto-note.tmp && /bin/busybox mv /run/auto-note.tmp /run/auto-note
/bin/sh /etc/ev.sh "$1"

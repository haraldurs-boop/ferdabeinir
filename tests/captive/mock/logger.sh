#!/bin/sh
# stands in for ev.sh vpn.sh vpnguard.sh clock.sh recipe.sh adblock-strong.sh kill dnsmasq iw (name = the symlink/copy name)
n=$(basename "$0" .sh); up=$(cut -d. -f1 "$FB_UPTIME"); fl=off; [ -f "$FB_PREFIX/run/captive" ] && fl=on
echo "$up $n flag=$fl $*" >> "$MOCK/calls"
exit 0

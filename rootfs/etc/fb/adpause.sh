#!/bin/sh
# Ad-block pause (8 Dec, Neon's audit): a site broken by the blocklist is common on a trip; editing the lists from the
# touch screen is risky, so instead: "pause ad blocking for 15 min" for everything on Ferdanet, then it comes back by itself.
#   adpause.sh on       /run/adblock-paused (uptime of the start), dnsmasq restarted without the blocklist and the strong list
#   adpause.sh off      back to the normal config (also called by the timer, and by the reaper if the timer was lost)
#   adpause.sh status   "on SECONDS_LEFT" / "off"
# Anything else that restarts dnsmasq with the normal config (Wi-Fi bring-up, captive mode) simply ends the pause early:
# the safe direction. Clients' plain DNS is still redirected to dnsmasq (fndns), now unfiltered.
. ${FB_LIB:-/etc/fb/lib.sh}
E=${FB_SCRIPTS:-/etc}
F=$FB_RUN/adblock-paused; NF=$FB_RUN/dnsmasq-nofilter.conf; LEN=${FB_ADPAUSE_S:-900}
case "$1" in
  on)
    [ -f $FB_RUN/captive ] && { echo "captive mode: ad blocking is already off"; exit 0; }
    $B grep -vE '^(addn-hosts|conf-file)=' $FB_ETC/dnsmasq-ap.conf | fb_write_atomic $NF
    fb_mono | fb_write_atomic $F
    /bin/sh $E/fb/dnsmasq-restart.sh
    /bin/sh $E/ev.sh "Auglýsingavörn: hlé í $((LEN / 60)) mín. (kemur sjálf aftur)" 2>/dev/null
    t0=$(cat $F)
    ( sleep $LEN; [ "$(cat $F 2>/dev/null)" = "$t0" ] && /bin/sh $E/fb/adpause.sh off ) </dev/null >/dev/null 2>&1 &
    ;;
  off)
    [ -f $F ] || exit 0
    rm -f $F
    /bin/sh $E/fb/dnsmasq-restart.sh
    /bin/sh $E/ev.sh "Auglýsingavörn: virk á ný" 2>/dev/null ;;
  status)
    if [ -s $F ]; then l=$(( LEN - ($(fb_mono) - $(cat $F)) )); [ $l -lt 0 ] && l=0; echo "on $l"; else echo off; fi ;;
  *) echo "usage: adpause.sh on|off|status" >&2; exit 2 ;;
esac
exit 0

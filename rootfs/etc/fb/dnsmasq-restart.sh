#!/bin/sh
# Restart Ferdanet's dnsmasq with its current config (v2, 8 Dec; the same steps wifi-sta.sh does at bring-up).
# Used when the DHCP range changes (subnet.sh). Captive mode keeps its own config.
. ${FB_LIB:-/etc/fb/lib.sh}
E=${FB_SCRIPTS:-/etc}
for p in $($B pidof dnsmasq); do kill $p 2>/dev/null; done
n=0; while $B pidof dnsmasq >/dev/null && [ $n -lt 5 ]; do sleep 1; n=$((n + 1)); done
if [ -f $FB_RUN/captive ]; then DC=$FB_RUN/dnsmasq-captive.conf
elif [ -f $FB_RUN/adblock-paused ] && [ -s $FB_RUN/dnsmasq-nofilter.conf ]; then DC=$FB_RUN/dnsmasq-nofilter.conf   # fb/adpause.sh
else DC=$FB_ETC/dnsmasq-ap.conf; fi
$B date +%s > $FB_RUN/dnsmasq-start   # wallclock-ok: wifiwatch's 60 s grace uses this wall-clock stamp (legacy reader)
setsid ${FB_DNSMASQ:-/usr/sbin/dnsmasq} -k -C $DC $(/bin/sh $E/adblock-strong.sh args $DC 2>/dev/null) </dev/null >>$FB_LOG/dnsmasq.log 2>&1 &
exit 0

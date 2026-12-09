#!/bin/sh
# fb/adpause.sh: 15-min ad-block pause (dnsmasq without the blocklist), back by itself; reaper ends a lost pause.
ROOT=${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}; export ROOT
. "$ROOT/tests/lib/t.sh"
asetup() {
  t_setup; t_uptime 1000
  mkdir -p $T_DIR/etc/fb
  cp "$ROOT/rootfs/etc/fb/adpause.sh" "$ROOT/rootfs/etc/fb/dnsmasq-restart.sh" "$ROOT/rootfs/etc/fb/reaper.sh" "$ROOT/rootfs/etc/fb/lib.sh" $T_DIR/etc/fb/
  printf 'interface=ap0\nservers-file=/run/dns-servers.conf\naddn-hosts=/etc/blocklist.hosts\ndomain=ferdanet\n' > $T_DIR/etc/dnsmasq-ap.conf
  printf '#!/bin/sh\necho "ev $*" >> %s/actions\n' $T_DIR > $T_DIR/etc/ev.sh
  printf '#!/bin/sh\n[ "$1" = args ] && echo "--conf-file=/strong"; exit 0\n' > $T_DIR/etc/adblock-strong.sh   # stub: always offers the list
  printf '#!/bin/sh\necho "dnsmasq $*" >> %s/actions\n' $T_DIR > $T_DIR/dnsmasq; chmod +x $T_DIR/dnsmasq
  export FB_SCRIPTS=$T_DIR/etc FB_DNSMASQ=$T_DIR/dnsmasq FB_ADPAUSE_S=900
}
asetup
sh $T_DIR/etc/fb/adpause.sh on; sleep 1
check "pause flag holds the start uptime" grep -qx 1000 $T_DIR/run/adblock-paused
check "no-filter config has no blocklist" sh -c "! grep -q addn-hosts $T_DIR/run/dnsmasq-nofilter.conf && grep -q domain=ferdanet $T_DIR/run/dnsmasq-nofilter.conf"
check "dnsmasq restarted with the no-filter config" grep -q "dnsmasq -k -C $T_DIR/run/dnsmasq-nofilter.conf" $T_DIR/actions
check "owner told (event)" grep -q "ev Auglýsingavörn: hlé í 15 mín" $T_DIR/actions
t_uptime 1300; eq "$(sh $T_DIR/etc/fb/adpause.sh status)" "on 600" "status shows the time left"
: > $T_DIR/actions; sh $T_DIR/etc/fb/adpause.sh off; sleep 1
check "off removes the flag" test ! -e $T_DIR/run/adblock-paused
check "off restarts dnsmasq with the normal config" grep -q "dnsmasq -k -C $T_DIR/etc/dnsmasq-ap.conf" $T_DIR/actions
eq "$(sh $T_DIR/etc/fb/adpause.sh status)" off "status off"
t_teardown
# captive mode: ad blocking is already off, the pause does nothing
asetup; : > $T_DIR/run/captive; sh $T_DIR/etc/fb/adpause.sh on >/dev/null
check "no pause in captive mode" test ! -e $T_DIR/run/adblock-paused
t_teardown
# a pause whose timer was lost ends via the reaper after 16 min
asetup; echo 1000 > $T_DIR/run/adblock-paused; cp $T_DIR/etc/dnsmasq-ap.conf $T_DIR/run/dnsmasq-nofilter.conf
t_uptime 1500; sh $T_DIR/etc/fb/reaper.sh; check "reaper leaves a fresh pause alone" test -e $T_DIR/run/adblock-paused
t_uptime 2000; sh $T_DIR/etc/fb/reaper.sh; sleep 1; check "reaper ends a pause older than 16 min" test ! -e $T_DIR/run/adblock-paused
t_teardown
# the strong-list hook skips the no-filter config
check "adblock-strong.sh adds nothing to the no-filter config" grep -q 'dnsmasq-nofilter.conf' "$ROOT/rootfs/etc/adblock-strong.sh"
t_done

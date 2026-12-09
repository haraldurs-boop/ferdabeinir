#!/bin/sh
# locks (flock, 45 s cap, release on exit/kill), monotonic flag ages under wall-clock jumps, the reaper, fb-ctl.
ROOT=${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}; export ROOT
. "$ROOT/tests/lib/t.sh"
t_setup
. "$FB_LIB"
# --- locks: two holders are serialised
( fb_with_net_lock sh -c 'echo A1 >> '"$T_DIR"'/order; sleep 1; echo A2 >> '"$T_DIR"'/order' ) &
sleep 0.2
fb_with_net_lock sh -c 'echo B >> '"$T_DIR"'/order'
wait
eq "$(tr '\n' ' ' < $T_DIR/order)" "A1 A2 B " "net.lock serialises concurrent changes"
# --- timeout: a holder that never lets go -> 75 after FB_LOCK_WAIT
( fb_with_net_lock sleep 3 ) & h=$!
sleep 0.3
FB_LOCK_WAIT=1 fb_with_net_lock true 2>/dev/null; rc=$?
eq "$rc" 75 "lock wait times out with 75"
# --- release on kill: kill the holder, the lock is free at once
kill $h 2>/dev/null; wait $h 2>/dev/null
for p in $(pgrep -f "^sleep 3$" 2>/dev/null); do :; done
sleep 0.3
FB_LOCK_WAIT=4 fb_with_net_lock true; eq "$?" 0 "lock is released when the holder dies"
# --- a daemon started inside the lock must not inherit it (Neon 8 Dec): the lock is free once the command returns
fb_with_net_lock sh -c 'sleep 4 >/dev/null 2>&1 &'
FB_LOCK_WAIT=0 fb_with_net_lock true; eq "$?" 0 "lock free while a daemon started under it still runs"
# --- fb_net_guard (8 Dec): a radio-changing script runs itself under net.lock; nested calls do not deadlock
cat > $T_DIR/g1.sh <<EOF2
. "\$FB_LIB"; fb_net_guard "\$0" "\$@"
echo "g1 \$1 held=\$FB_NET_LOCK_HELD" >> $T_DIR/guard
[ "\$1" = nest ] && sh $T_DIR/g1.sh inner
[ "\$1" = slow ] && sleep 3
exit 0
EOF2
sh $T_DIR/g1.sh plain; check "guarded script ran under net.lock" grep -qx "g1 plain held=1" $T_DIR/guard
sh $T_DIR/g1.sh nest; check "nested guarded call runs straight through (no deadlock)" grep -qx "g1 inner held=1" $T_DIR/guard
fb_with_net_lock sh $T_DIR/g1.sh viafbctl; check "called under fb-ctl's lock: no second lock" grep -qx "g1 viafbctl held=1" $T_DIR/guard
( sh $T_DIR/g1.sh slow ) & gs=$!; sleep 0.5
cat > $T_DIR/g2.sh <<EOF2
fb_on_lock_busy() { echo busy-hook >> $T_DIR/guard; }
. "\$FB_LIB"; fb_net_guard "\$0" "\$@"
echo "g2 ran" >> $T_DIR/guard
EOF2
FB_LOCK_WAIT=1 sh $T_DIR/g2.sh; eq "$?" 75 "guarded script gives up with 75 while another holds the lock"
check "busy hook called" grep -qx busy-hook $T_DIR/guard
check "the script body did not run without the lock" sh -c "! grep -q 'g2 ran' $T_DIR/guard"
wait $gs
check "wifi-net/ap-restart/flight/wifi-reload use the guard" sh -c "grep -q fb_net_guard '$ROOT/rootfs/etc/wifi-net.sh' && grep -q fb_net_guard '$ROOT/rootfs/etc/ap-restart.sh' && grep -q fb_net_guard '$ROOT/rootfs/etc/flight.sh' && grep -q fb_net_guard '$ROOT/rootfs/etc/wifi-reload.sh'"
# --- ui.lock is independent of net.lock
( fb_with_net_lock sleep 1 ) &
FB_LOCK_WAIT=0 fb_with_ui_lock true; eq "$?" 0 "ui.lock independent of net.lock"; wait
# --- flag ages are monotonic: the wall clock is never read
t_uptime 1000; fb_flag_set testflag
t_uptime 1100; eq "$(fb_flag_age testflag)" 100 "flag age from uptime"
eq "$(FAKETIME_IGNORED=1 fb_flag_age testflag)" 100 "flag age unaffected by wall clock (date never used)"
check "fb/*.sh never time with date +%s" sh -c "! cat '$ROOT/rootfs/etc/fb/'*.sh | grep -v '^ *#' | grep -v 'wallclock-ok' | grep -q 'date +%s'"
# legacy empty flag: counted from first sight
: > $T_DIR/run/legacy; t_uptime 2000; eq "$(fb_flag_age legacy)" 0 "legacy flag counted from first sight"
t_uptime 2400; eq "$(fb_flag_age legacy)" 400 "legacy flag age grows with uptime"
# --- reaper: stub scripts record what it does
mkdir -p $T_DIR/etc/fb; export FB_SCRIPTS=$T_DIR/etc
cp "$ROOT/rootfs/etc/fb/reaper.sh" "$ROOT/rootfs/etc/fb/lib.sh" $T_DIR/etc/fb/
printf '#!/bin/sh\necho "flight $*" >> %s/actions; rm -f %s/run/flight %s/run/flight-internal\n' $T_DIR $T_DIR $T_DIR > $T_DIR/etc/flight.sh
printf '#!/bin/sh\necho "ev $*" >> %s/actions\n' $T_DIR > $T_DIR/etc/ev.sh
printf '#!/bin/sh\necho "incident $*" >> %s/actions\n' $T_DIR > $T_DIR/etc/fb/incident.sh
t_uptime 5000; : > $T_DIR/run/flight; : > $T_DIR/run/flight-internal
sh $T_DIR/etc/fb/reaper.sh; check "fresh stuck restart is left alone" test ! -s $T_DIR/actions
t_uptime 5250; sh $T_DIR/etc/fb/reaper.sh; check "at 250 s still left alone" test ! -s $T_DIR/actions
t_uptime 5301; sh $T_DIR/etc/fb/reaper.sh
check "after 300 s by uptime: flight.sh off quiet" grep -q "flight off quiet" $T_DIR/actions
check "after 300 s: incident WATCHDOG_STUCK_RECOVERY" grep -q "incident raise WATCHDOG_STUCK_RECOVERY" $T_DIR/actions
# wall-clock jump during the wait changes nothing (only uptime is read): flag with birth time inside
rm -f $T_DIR/actions; t_uptime 6000; echo 6000 > $T_DIR/run/flight-internal; : > $T_DIR/run/flight
t_uptime 6100; sh $T_DIR/etc/fb/reaper.sh; check "clock-jump-proof: 100 s not reaped" test ! -s $T_DIR/actions
# busy string lock
rm -f $T_DIR/actions $T_DIR/run/flight $T_DIR/run/flight-internal
echo "busy|Tengist" > $T_DIR/run/wifi-state.txt; t_uptime 7000; sh $T_DIR/etc/fb/reaper.sh
t_uptime 7301; sh $T_DIR/etc/fb/reaper.sh
check "stuck busy -> fail state" grep -q '^fail|' $T_DIR/run/wifi-state.txt
# tmp leftovers of a killed writer are removed; a live writer's tmp file is left alone
echo x > $T_DIR/run/foo.tmp.999999; echo y > $T_DIR/run/fb/bar.tmp.$$; sh $T_DIR/etc/fb/reaper.sh
# oom order: daemons -900, browser 600 (fake /proc under the prefix, pidof mock)
mkdir -p $T_DIR/proc/4242; echo 0 > $T_DIR/proc/4242/oom_score_adj
printf 'hostapd\n' > $MOCK/running; sh $T_DIR/etc/fb/reaper.sh
eq "$(cat $T_DIR/proc/4242/oom_score_adj)" -900 "AP daemon protected from the OOM killer"
printf 'portalvafri\n' > $MOCK/running; echo 0 > $T_DIR/proc/4242/oom_score_adj; sh $T_DIR/etc/fb/reaper.sh
eq "$(cat $T_DIR/proc/4242/oom_score_adj)" 600 "browser goes before the network"
: > $MOCK/running
# supervision: a loop missing for 90 s (uptime) is restarted, once; present = left alone
printf '#!/bin/sh\nprintf "/bin/sh /etc/keepalive.sh\\n/usr/sbin/fbtext\\n/usr/sbin/dropbear -F\\n"\n' > $T_DIR/ps.sh; chmod +x $T_DIR/ps.sh
printf '#!/bin/sh\necho "restart $*" >> %s/sup\n' $T_DIR > $T_DIR/rl.sh; chmod +x $T_DIR/rl.sh
export FB_PS=$T_DIR/ps.sh FB_RESTART_LOOP=$T_DIR/rl.sh FB_START_FBTEXT="echo fbtext-start" FB_START_UDHCPC="$T_DIR/rl.sh udhcpc"
echo 10.1.2.3/24 > $MOCK/ip-wlan0
t_uptime 9000; sh $T_DIR/etc/fb/reaper.sh; check "first miss only noted" test ! -s $T_DIR/sup
t_uptime 9050; sh $T_DIR/etc/fb/reaper.sh; check "not before 90 s" test ! -s $T_DIR/sup
t_uptime 9100; sh $T_DIR/etc/fb/reaper.sh
check "missing state loop restarted after 90 s" grep -qx "restart state" $T_DIR/sup
check "missing udhcpc (wlan0 has an address) restarted" grep -qx "restart udhcpc" $T_DIR/sup
check "running keepalive left alone" sh -c "! grep -q 'restart keepalive' $T_DIR/sup"
check "restart reported (event)" grep -q "ev Vakt: state hafði stöðvast" $T_DIR/actions
unset FB_PS FB_RESTART_LOOP FB_START_FBTEXT FB_START_UDHCPC; rm -f $MOCK/ip-wlan0
# nightly health: WARN lines -> one ntfy message, once per night
printf '#!/bin/sh\necho "OK   fine"; echo "WARN zombies 9"\n' > $T_DIR/etc/fb/health.sh
printf '#!/bin/sh\necho "notify $*" >> %s/actions\n' $T_DIR > $T_DIR/etc/notify.sh
: > $T_DIR/actions; FB_HEALTH_NOW=20261209 sh $T_DIR/etc/fb/reaper.sh
check "nightly health WARN goes to ntfy" grep -q "^notify Ferðabeinir: næturathugun zombies 9" $T_DIR/actions
: > $T_DIR/actions; FB_HEALTH_NOW=20261209 sh $T_DIR/etc/fb/reaper.sh
check "only once per night" sh -c "! grep -q næturathugun $T_DIR/actions"
check "dead writer's tmp file removed" test ! -e $T_DIR/run/foo.tmp.999999
check "live writer's tmp file kept" test -e $T_DIR/run/fb/bar.tmp.$$
# lock flags
mkdir $T_DIR/run/notify.lock; t_uptime 8000; sh $T_DIR/etc/fb/reaper.sh; t_uptime 8400; sh $T_DIR/etc/fb/reaper.sh
check "stale notify.lock removed" test ! -e $T_DIR/run/notify.lock
# --- fb-ctl dispatch under the lock
cp "$ROOT/rootfs/etc/fb/ctl.sh" $T_DIR/etc/fb/
for s in ap-restart wifi-net captive vpn; do printf '#!/bin/sh\necho "%s $*" >> %s/ctl\n' $s $T_DIR > $T_DIR/etc/$s.sh; done
sh $T_DIR/etc/fb/ctl.sh restart-wifi; sh $T_DIR/etc/fb/ctl.sh vpn on; sh $T_DIR/etc/fb/ctl.sh captive-open; sh $T_DIR/etc/fb/ctl.sh rejoin
check "fb-ctl restart-wifi -> ap-restart.sh" grep -q "^ap-restart " $T_DIR/ctl
check "fb-ctl vpn on -> vpn.sh on" grep -qx "vpn on" $T_DIR/ctl
check "fb-ctl captive-open -> captive.sh portal" grep -qx "captive portal" $T_DIR/ctl
check "fb-ctl rejoin -> wifi-net.sh rejoin" grep -qx "wifi-net rejoin" $T_DIR/ctl
: > $T_DIR/actions; sh $T_DIR/etc/fb/ctl.sh report-now "Skjár frosinn"
check "fb-ctl report-now passes the summary" grep -qx "incident report-now Skjár frosinn" $T_DIR/actions
printf '#!/bin/sh\necho reboot >> %s/actions\n' $T_DIR > $T_DIR/rb.sh; chmod +x $T_DIR/rb.sh
: > $T_DIR/actions; FB_REBOOT_CMD=$T_DIR/rb.sh sh $T_DIR/etc/fb/ctl.sh reboot
check "fb-ctl reboot goes through fb_graceful_reboot" grep -qx reboot $T_DIR/actions
sh $T_DIR/etc/fb/ctl.sh vpn sideways 2>/dev/null; eq "$?" 2 "fb-ctl rejects bad args"
check "fb-ctl pokes state.sh" test -e $T_DIR/run/state-now
t_done

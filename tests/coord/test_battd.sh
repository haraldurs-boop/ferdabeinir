#!/bin/sh
# battd.sh: the single fuel-gauge reader. A FIFO stands in for a hung driver (a read on it blocks, like pmi8994_fg on 8 Dec).
ROOT=${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}; export ROOT
. "$ROOT/tests/lib/t.sh"
bsetup() {
  t_setup; t_uptime 1000
  SRC=$T_DIR/sys/qcom-battery; mkdir -p $SRC $T_DIR/etc/fb
  echo 64 > $SRC/capacity; echo Discharging > $SRC/status; echo 362 > $SRC/temp; echo 3900000 > $SRC/voltage_now
  echo 150000 > $SRC/current_now; echo 2900000 > $SRC/charge_full; echo 3000000 > $SRC/charge_full_design
  for s in fb/incident notify ev; do printf '#!/bin/sh\necho "%s $*" >> %s/actions\n' "${s##*/}" $T_DIR > $T_DIR/etc/$s.sh; done
  export FB_PSB_REAL=$SRC FB_SCRIPTS=$T_DIR/etc FB_BATT_WAIT=1 FB_BATT_EVERY=1
  M=$T_DIR/run/batt
}
# 1. normal round: the mirror has the same names and values
bsetup; FB_BATT_ONCE=1 sh "$ROOT/rootfs/etc/fb/battd.sh"
eq "$(cat $M/capacity)" 64 "mirror: capacity"
eq "$(cat $M/status)" Discharging "mirror: status"
eq "$(cat $M/temp)" 362 "mirror: temp"
eq "$(cat $M/current_now)" 150000 "mirror: current_now"
eq "$(cat $M/ok)" 1000 "ok stamped with uptime"
check "no hung flag" test ! -e $M/hung
check "no incident when the gauge answers" test ! -s $T_DIR/actions
t_teardown

# 2. hung gauge: one reader blocks; the mirror is emptied, owner told once, no second reader while the first is stuck
bsetup; FB_BATT_ONCE=1 sh "$ROOT/rootfs/etc/fb/battd.sh"   # good values first
rm $SRC/capacity; mkfifo $SRC/capacity
sh "$ROOT/rootfs/etc/fb/battd.sh" >/dev/null 2>&1 & d=$!
sleep 5
check "hung flag written" test -s $M/hung
eq "$(cat $M/capacity)" "" "capacity emptied (unknown, not stale)"
eq "$(cat $M/temp)" "" "temp emptied"
eq "$(grep -c '^incident raise WATCHDOG_STUCK_RECOVERY' $T_DIR/actions)" 1 "one incident"
eq "$(grep -c '^notify Rafhlöðumælir hangir' $T_DIR/actions)" 1 "one owner notification"
n=$(ps -eo args 2>/dev/null | grep -c "[c]at $SRC/capacity")
eq "$n" 1 "only one reader stuck after several rounds"
# 3. the driver comes back: the stuck reader finishes, reading resumes
mv $SRC/capacity $SRC/fifo.old; echo 61 > $SRC/capacity   # a sane file first, so no new reader can block
echo 61 > $SRC/fifo.old   # opens the old FIFO for writing: the stuck reader gets its line and finishes
sleep 4
check "hung flag cleared after recovery" test ! -e $M/hung
eq "$(cat $M/capacity)" 61 "mirror fresh again after recovery"
check "recovery logged" grep -q 'battd: gauge answers again' $FB_PREFIX/var/log/fb.log
# a second battd exits at once (single reader)
FB_BATT_ONCE=1 sh "$ROOT/rootfs/etc/fb/battd.sh" 2>$T_DIR/err2; eq "$?" 0 "second battd exits"
check "second battd says already running" grep -q "already running" $T_DIR/err2
kill $d 2>/dev/null; wait $d 2>/dev/null
t_teardown

# 5. auto-reboot while hung: only after AR_AFTER, only with no clients for AR_QUIET, at most once per 24 h
arsetup() { bsetup; rm $SRC/capacity; mkfifo $SRC/capacity
  printf '#!/bin/sh\necho reboot >> %s/reboots\n' $T_DIR > $T_DIR/rb.sh; chmod +x $T_DIR/rb.sh
  export FB_REBOOT_CMD=$T_DIR/rb.sh FB_BATT_AR_AFTER=2 FB_BATT_AR_QUIET=1 FB_BATT_AR_STAMP=$T_DIR/etc/ar-stamp; }
runfor() {   # battd for $1 s while the fake uptime ticks 1 s per second
  ( u=$(cut -d. -f1 $FB_UPTIME); while :; do u=$((u + 1)); echo "$u.00 1.00" > $FB_UPTIME; sleep 1; done ) & tk=$!
  sh "$ROOT/rootfs/etc/fb/battd.sh" >/dev/null 2>&1 & bd=$!; sleep "$1"; kill $bd $tk 2>/dev/null; wait $bd $tk 2>/dev/null
  echo x > $SRC/capacity & sleep 1; }   # release the stuck reader
arsetup; echo "CLIENTS=2" > $T_DIR/run/status.env; runfor 7
check "no reboot while devices are on Ferdanet" test ! -e $T_DIR/reboots
t_teardown
arsetup; echo "CLIENTS=2" > $T_DIR/run/status.env; FB_BATT_AR_FORCE=3 runfor 7
check "after the force limit: reboot even with devices connected" grep -q reboot $T_DIR/reboots
t_teardown
arsetup; echo "CLIENTS=2" > $T_DIR/run/status.env; echo 1 > $T_DIR/usb-online; FB_USB_ONLINE=$T_DIR/usb-online FB_BATT_AR_FORCE_BATT=3 runfor 7
check "on USB power: the short on-battery limit does not apply" test ! -e $T_DIR/reboots
t_teardown
arsetup; echo "CLIENTS=2" > $T_DIR/run/status.env; echo 0 > $T_DIR/usb-online; FB_USB_ONLINE=$T_DIR/usb-online FB_BATT_AR_FORCE_BATT=3 runfor 7
check "on battery: reboot after the short limit even with devices connected" grep -q reboot $T_DIR/reboots
t_teardown
arsetup; echo "CLIENTS=0" > $T_DIR/run/status.env; runfor 7
check "reboot when hung long enough and nobody is connected" grep -q reboot $T_DIR/reboots
check "owner notified before the reboot" grep -q "^notify Endurræsi beininn" $T_DIR/actions
check "24 h stamp written" test -s $T_DIR/etc/ar-stamp
rm -f $T_DIR/reboots; rm -f $SRC/capacity; mkfifo $SRC/capacity; runfor 7
check "no second reboot within 24 h" test ! -e $T_DIR/reboots
t_teardown

# 4. hw.sh on mainline points everyone at the mirror; only battd and fg-check use the driver
check "hw.sh: PSB is the mirror on mainline" grep -q '^  PSB=/run/batt' "$ROOT/rootfs/etc/hw.sh"
check "no script reads a thermal zone by number (zone0 = battery on mainline)" sh -c "! grep -rn 'thermal_zone[0-9]' '$ROOT/rootfs/etc' --include=*.sh"
check "no script reads qcom-battery directly (except hw.sh, battd.sh)" sh -c "! grep -rl 'power_supply/qcom-battery' '$ROOT/rootfs/etc' --include=*.sh | grep -v -e '/hw.sh\$' -e '/fb/battd.sh\$'"
check "fbtext reads the mirror" grep -q 'ps_dir = "/run/batt"' "$ROOT/src-ui/fbtext/fbtext.c"
t_done

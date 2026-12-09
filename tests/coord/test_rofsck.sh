#!/bin/sh
# fb/rofsck.sh (9 Dec): freeze set, aborts that change nothing, and the read-only check + reboot path, with a fake /proc.
ROOT=${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}; export ROOT
. "$ROOT/tests/lib/t.sh"
S="$ROOT/rootfs/etc/fb/rofsck.sh"
fp() {   # fake process: pid comm cmdline(with spaces) [ppid]
  mkdir -p $T_DIR/proc/$1; echo "$2" > $T_DIR/proc/$1/comm; printf '%s' "$3" | tr ' ' '\0' > $T_DIR/proc/$1/cmdline
  printf 'Name:\t%s\nPPid:\t%s\n' "$2" "${4:-1}" > $T_DIR/proc/$1/status; }
rsetup() {
  t_setup
  fp 1 init "/sbin/init"; fp 2 kthreadd ""; fp 692 busybox "/bin/busybox watchdog -T 60 -t 10 /dev/watchdog"
  fp 1982 dropbear "/usr/sbin/dropbear -F -p 22"; fp 3000 dnsmasq "/usr/sbin/dnsmasq -k"; fp 3001 sh "/bin/sh /etc/wifiwatch.sh"
  echo "/dev/mmcblk0p24 / ext4 rw,noatime 0 0" > $T_DIR/mounts; echo 1 > $T_DIR/online; mkdir -p $T_DIR/run/batt; echo 50 > $T_DIR/run/batt/capacity
  printf '#!/bin/sh\necho "e2fsck $*" >> %s/acts\necho "pass 1"\nexit 1\n' $T_DIR > $T_DIR/e2fsck; chmod +x $T_DIR/e2fsck
  printf '#!/bin/sh\necho "kill $*" >> %s/acts\n' $T_DIR > $T_DIR/kill; chmod +x $T_DIR/kill
  export FB_PROC=$T_DIR/proc FB_MOUNTS=$T_DIR/mounts FB_SYSRQ=$T_DIR/sysrq FB_E2FSCK=$T_DIR/e2fsck FB_USB_ONLINE=$T_DIR/online \
         FB_KILL=$T_DIR/kill FB_ROFSCK_HOLD=0 FB_ROFSCK_SETTLE=0
}
# dry: the freeze set
rsetup; out=$(sh $S dry); eq "$?" 0 "dry run exits 0"
check "dry: dnsmasq would be frozen" sh -c "echo '$out' | grep -q 'would freeze 3000'"
check "dry: wifiwatch would be frozen" sh -c "echo '$out' | grep -q 'would freeze 3001'"
check "dry: init, kernel threads, watchdog feeder and dropbear are not frozen" sh -c "! echo '$out' | grep -qE 'would freeze (1|2|692|1982) '"
check "dry: nothing killed, no sysrq" sh -c "test ! -e $T_DIR/acts && test ! -e $T_DIR/sysrq"
t_teardown
# aborts before anything is touched
rsetup; echo 0 > $T_DIR/online; sh $S run; eq "$?" 1 "not on USB power: abort"
check "not on USB power: nothing frozen" test ! -e $T_DIR/acts
t_teardown
rsetup; rm -rf $T_DIR/proc/692; sh $S run; eq "$?" 1 "no watchdog feeder: abort"
check "no watchdog feeder: nothing frozen, no sysrq" sh -c "test ! -e $T_DIR/acts && test ! -e $T_DIR/sysrq"
t_teardown
rsetup; echo 9 > $T_DIR/run/batt/capacity; sh $S run; eq "$?" 1 "battery 9 %: abort"
t_teardown
# / never becomes read-only: everyone resumed, no check, no reboot
rsetup; sh $S run; eq "$?" 3 "/ stays rw: exit 3"
check "/ stays rw: processes were frozen" grep -q "kill -STOP 3000" $T_DIR/acts
check "/ stays rw: and resumed" sh -c "grep -q 'kill -CONT 3000' $T_DIR/acts && grep -q 'kill -CONT 3001' $T_DIR/acts"
check "/ stays rw: e2fsck not run" sh -c "! grep -q e2fsck $T_DIR/acts"
eq "$(cat $T_DIR/sysrq)" u "/ stays rw: no reboot (sysrq only 'u')"
t_teardown
# / read-only: check, exit code kept, reboot
rsetup; echo "/dev/mmcblk0p24 / ext4 ro,noatime 0 0" > $T_DIR/mounts; sh $S run
check "ro: e2fsck -fy on the root device" grep -q "e2fsck -fy /dev/mmcblk0p24" $T_DIR/acts
eq "$(cat $T_DIR/run/rofsck.rc)" 1 "ro: e2fsck exit code saved"
check "ro: e2fsck output in the log" grep -q "pass 1" $T_DIR/run/rofsck.log
eq "$(cat $T_DIR/sysrq)" b "ro: reboot via sysrq b"
check "ro: never resumed (reboot follows)" sh -c "! grep -q 'kill -CONT' $T_DIR/acts"
t_teardown
t_done

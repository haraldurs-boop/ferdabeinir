#!/bin/sh
# Offline-style check of the root file system without touching the boot loader or the root slots (9 Dec, owner
# approved for a time when he is present). The classic "fsck on a read-only root" method:
#   1. preconditions (USB power, battery, e2fsck, the hardware-watchdog feeder found, root device from /proc/mounts)
#   2. freeze (SIGSTOP) every user process except init, this script, the watchdog feeder and dropbear (SSH stays up
#      so the log can be read; nothing can write or decide to reboot in the middle)
#   3. sync + SysRq "u" (emergency remount of everything read-only); if / is not read-only within 10 s: SIGCONT
#      everyone, log, exit 3 (nothing changed)
#   4. e2fsck -fy on the root device (allowed on a read-only mounted root), log + exit code in /run/rofsck.*
#   5. FB_ROFSCK_HOLD seconds (default 30) to fetch the log over SSH, then SysRq "b" (immediate reboot: after a check
#      of a mounted root the kernel's cached metadata is stale, so no sync and no clean shutdown)
# Usage: rofsck.sh dry   (prints the checks and what would be frozen; changes nothing)
#        rofsck.sh run   (start it detached: setsid /bin/sh /etc/fb/rofsck.sh run </dev/null >/dev/null 2>&1 &)
# Test hooks: FB_PROC, FB_MOUNTS, FB_SYSRQ, FB_E2FSCK, FB_USB_ONLINE, FB_BATT_CAP, FB_ROFSCK_HOLD, FB_KILL.
. ${FB_LIB:-/etc/fb/lib.sh}
PROC=${FB_PROC:-/proc}; MOUNTS=${FB_MOUNTS:-/proc/mounts}; SYSRQ=${FB_SYSRQ:-/proc/sysrq-trigger}
E2FSCK=${FB_E2FSCK:-/usr/sbin/e2fsck}; ONL=${FB_USB_ONLINE:-/sys/class/power_supply/qcom-smbchg-usb/online}
CAPF=${FB_BATT_CAP:-$FB_RUN/batt/capacity}; HOLD=${FB_ROFSCK_HOLD:-30}; KILL=${FB_KILL:-kill}
LOG=$FB_RUN/rofsck.log; RC=$FB_RUN/rofsck.rc
say() { echo "$($B date -u +%H:%M:%S) $*" >> $LOG; [ "$MODE" = dry ] && echo "$*"; }
MODE=$1
case "$MODE" in dry|run) ;; *) echo "usage: rofsck.sh dry|run" >&2; exit 2;; esac
: > $LOG; rm -f $RC
[ "$MODE" = run ] && sleep ${FB_ROFSCK_SETTLE:-3}   # let the SSH session that started us end first

# 1. preconditions
dev=$(awk '$2 == "/" && $1 ~ /^\/dev\// {print $1; exit}' $MOUNTS)
[ -n "$dev" ] || { say "ABORT: no root device in $MOUNTS"; exit 1; }
[ -x "$E2FSCK" ] || { say "ABORT: no $E2FSCK"; exit 1; }
[ "$(cat $ONL 2>/dev/null)" = 1 ] || { say "ABORT: not on USB power"; exit 1; }
cap=$(cat $CAPF 2>/dev/null); case "$cap" in ''|*[!0-9]*) ;; *) [ "$cap" -ge 15 ] || { say "ABORT: battery $cap %"; exit 1; };; esac
wd=""; frz=""
for d in $PROC/[0-9]*; do
  p=${d##*/}; c=$(cat $d/comm 2>/dev/null) || continue
  cl=$(tr '\0' ' ' < $d/cmdline 2>/dev/null)
  case "$cl" in *watchdog*/dev/watchdog*) wd="$wd $p"; continue;; esac
  [ -n "$cl" ] || continue                                   # kernel threads
  [ "$p" = 1 ] || [ "$p" = $$ ] && continue
  pp=$(awk '/^PPid:/{print $2}' $d/status 2>/dev/null); [ "$pp" = $$ ] && continue   # our own helpers
  case "$c" in dropbear) continue;; esac
  frz="$frz $p"
done
[ -n "$wd" ] || { say "ABORT: no watchdog feeder found (the hardware watchdog would fire while everything is frozen)"; exit 1; }
say "root $dev; watchdog feeder:$wd; freezing $(echo $frz | wc -w) processes"
if [ "$MODE" = dry ]; then
  for p in $frz; do echo "  would freeze $p $(tr '\0' ' ' < $PROC/$p/cmdline 2>/dev/null | cut -c1-60)"; done
  say "dry run: nothing changed"; exit 0
fi

# 2. freeze
for p in $frz; do $KILL -STOP $p 2>/dev/null; done
say "frozen"

# 3. read-only
sync; echo u > $SYSRQ
i=0; ro=""
while [ $i -lt 10 ]; do
  sleep 1; i=$((i + 1))
  o=$(awk '$2 == "/" {print $4; exit}' $MOUNTS)
  case ",$o," in *,ro,*) ro=1; break;; esac
done
if [ -z "$ro" ]; then
  for p in $frz; do $KILL -CONT $p 2>/dev/null; done
  say "ABORT: / still read-write after 10 s; everything resumed, nothing checked"; exit 3
fi
say "/ is read-only; running e2fsck -fy $dev"

# 4. check
$E2FSCK -fy "$dev" >> $LOG 2>&1; r=$?
echo $r > $RC
say "e2fsck exit $r (0 clean, 1 fixed, 2 fixed+reboot, 4 left errors, 8 could not run)"

# 5. reboot
say "rebooting in $HOLD s"
sleep $HOLD
echo b > $SYSRQ
exit 0

#!/bin/sh
# battd (8 Dec, after a live hang): the ONLY reader of the battery fuel gauge on mainline.
# On 8 Dec the pmi8994_fg driver hung at 09:31 (its SRAM access worker stuck in the kernel): every process that read
# /sys/class/power_supply/qcom-battery/* froze in uninterruptible sleep (D), unkillable. The screen (fbtext), status.sh
# and the battery/heat guards all froze with it; the screen showed 13:33 for six hours. Only a reboot frees the driver.
# Now: this loop reads the attributes in a CHILD process every FB_BATT_EVERY s and mirrors them into /run/batt/<attr>
# (same file names as sysfs). hw.sh points PSB at /run/batt, so every script, the screen and BLE read the mirror and can
# never block. If the child does not finish within FB_BATT_WAIT s the gauge is hung:
#   - the mirror is emptied (readers show "unknown" instead of stale numbers), /run/batt/hung holds the uptime it started,
#   - one incident (WATCHDOG_STUCK_RECOVERY) and one owner notification per boot: "restart the router when convenient",
#   - NO new reader is started while the stuck one exists (each would freeze too): at most one process is ever lost,
#   - after 60 min hung, with no device on Ferdanet for 10 min, it reboots the phone; after 3 h also with devices
#     connected (at most once per 24 h; notified).
# If the stuck child ever returns (the driver recovered), normal reading resumes and /run/batt/hung goes away.
# Test hooks: FB_PSB_REAL (the real supply dir), FB_BATT_DIR, FB_BATT_EVERY, FB_BATT_WAIT, FB_BATT_ONCE=1 (one round).
. ${FB_LIB:-/etc/fb/lib.sh}
E=${FB_SCRIPTS:-/etc}
if [ -z "$FB_PSB_REAL" ]; then . /etc/hw.sh; fi
SRC=${FB_PSB_REAL:-$PSB_REAL}
D=${FB_BATT_DIR:-$FB_RUN/batt}
EVERY=${FB_BATT_EVERY:-15}; WAIT=${FB_BATT_WAIT:-5}
ATTRS="capacity status temp voltage_now current_now charge_full charge_full_design"
AR_AFTER=${FB_BATT_AR_AFTER:-3600}; AR_QUIET=${FB_BATT_AR_QUIET:-600}; AR_FORCE=${FB_BATT_AR_FORCE:-10800}; AR_STAMP=${FB_BATT_AR_STAMP:-$FB_ETC/battd-autoreboot}
# 9 Dec (Neon review): on battery (no USB power) the 6 % shutdown guard is blind too, so force after 30 min instead of 3 h.
# The charger node (smbchg) is a different driver: reading it does not touch the hung gauge.
AR_FORCE_BATT=${FB_BATT_AR_FORCE_BATT:-1800}; USB_ONLINE=${FB_USB_ONLINE:-$PSU/online}
mkdir -p $D
[ -n "$SRC" ] || { echo "battd: no battery supply dir (3.18 reads sysfs directly)"; exit 0; }

exec 8>"$FB_DIR/battd.lock"
$B flock -n 8 || { echo "battd: already running" >&2; exit 0; }

child=""; warned=""
clear_mirror() { for a in $ATTRS; do : > $D/$a; done; }
while :; do
  if [ -n "$child" ] && [ -d /proc/$child ]; then
    : # a reader is still stuck in the driver: never start another one
    # 8 Dec: only a reboot frees the driver, and until then the phone is blind to battery heat (charging is held off).
    # Reboot by itself, carefully: hung >= AR_AFTER, no device on Ferdanet for AR_QUIET, at most once per 24 h.
    if [ -s $D/hung ]; then
      ha=$(( $(fb_mono) - $(cat $D/hung) ))
      cl=$(sed -n 's/^CLIENTS=//p' $FB_RUN/status.env 2>/dev/null)
      if [ "${cl:-1}" = 0 ]; then [ -n "$quiet" ] || quiet=$(fb_mono); else quiet=""; fi
      # 9 Dec: after AR_FORCE (3 h) also with devices connected: blind to heat and to an empty battery for longer is worse
      # than a 1-2 min outage (still at most once per 24 h, the owner is told first)
      if { [ $ha -ge $AR_AFTER ] && [ -n "$quiet" ] && [ $(( $(fb_mono) - quiet )) -ge $AR_QUIET ]; } || [ $ha -ge $AR_FORCE ] || \
         { [ $ha -ge $AR_FORCE_BATT ] && [ "$(cat $USB_ONLINE 2>/dev/null)" = 0 ]; }; then
        now=$($B date +%s); last=$(cat $AR_STAMP 2>/dev/null)   # wallclock-ok: "once per 24 h" must survive the reboot
        case "$last" in ''|*[!0-9]*) last=0;; esac
        if [ $((now - last)) -ge 86400 ]; then
          echo $now > $AR_STAMP; sync
          fb_log "battd: gauge hung ${ha}s, no clients: rebooting"
          /bin/sh $E/ev.sh "Rafhlöðumælir hékk í $((ha / 60)) mín.: endurræsi beininn" 2>/dev/null
          NOTIFY_WAIT=1 /bin/sh $E/notify.sh "Endurræsi beininn" "Rafhlöðumælirinn hékk í $((ha / 60)) mín. Endurræsi til að fá hita- og rafhlöðuvörn aftur. Kem aftur eftir um 1-2 mín." 4 >/dev/null 2>&1
          fb_graceful_reboot
        fi
      fi
    fi
  else
    if [ -n "$child" ]; then   # the stuck reader came back: the driver recovered
      rm -f $D/hung; child=""; fb_log "battd: gauge answers again"
    fi
    rm -f $D/.new
    ( for a in $ATTRS; do v=$($B cat $SRC/$a 2>/dev/null); printf '%s=%s\n' "$a" "$v"; done > $D/.new.$$; mv -f $D/.new.$$ $D/.new ) 8>&- &
    pid=$!; i=0
    while [ $i -lt $WAIT ] && [ ! -s $D/.new ]; do sleep 1; i=$((i + 1)); done
    if [ -s $D/.new ]; then
      wait $pid 2>/dev/null
      while IFS='=' read -r a v; do
        case " $ATTRS " in *" $a "*) printf '%s\n' "$v" > $D/$a.tmp && mv -f $D/$a.tmp $D/$a ;; esac
      done < $D/.new
      fb_mono > $D/ok.tmp && mv -f $D/ok.tmp $D/ok
    else
      child=$pid
      [ -f $D/hung ] || fb_mono > $D/hung
      clear_mirror
      fb_log "battd: fuel gauge did not answer in ${WAIT}s (reader $pid stuck in the driver)"
      if [ -z "$warned" ]; then
        warned=1
        /bin/sh $E/fb/incident.sh raise WATCHDOG_STUCK_RECOVERY "Rafhlöðumælir (pmi8994_fg) hangir: rafhlöðu- og hitatölur óþekktar þar til beinirinn er endurræstur" part=battery-gauge >/dev/null 2>&1
        /bin/sh $E/notify.sh "Rafhlöðumælir hangir" "Rafhlöðu- og hitatölur eru óþekktar. Netið virkar. Endurræstu beininn þegar hentar." 4 >/dev/null 2>&1 &
        /bin/sh $E/ev.sh "Rafhlöðumælir hangir: tölur óþekktar, endurræsing ráðlögð" 2>/dev/null
      fi
    fi
  fi
  [ "${FB_BATT_ONCE:-0}" = 1 ] && exit 0
  sleep $EVERY
done

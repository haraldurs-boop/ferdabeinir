#!/bin/sh
# Stale-flag reaper (v2, 8 Dec). No file flag may outlive its job: each flag below is checked by AGE IN
# /proc/uptime seconds (fb_flag_age; legacy empty flags count from when they were first seen), never by the
# wall clock. Older than FB_FLAG_MAX (300 s) -> the recovery action, an event and an incident.
# Called every round from wifiwatch.sh (and by tests with FB_PREFIX). Usage: reaper.sh [check]
. ${FB_LIB:-/etc/fb/lib.sh}
MAX=${FB_FLAG_MAX:-300}
E=${FB_SCRIPTS:-/etc}
ev() { /bin/sh $E/ev.sh "$*" 2>/dev/null; }
inc() { /bin/sh $E/fb/incident.sh raise WATCHDOG_STUCK_RECOVERY "$1" "flag=$2" "age_s=$3" >/dev/null 2>&1; }
busy_running() {   # a connect/scan from the screen still running?
  for f in wifi-sta.pid; do p=$(cat $FB_RUN/$f 2>/dev/null); [ -n "$p" ] && kill -0 "$p" 2>/dev/null && return 0; done
  return 1
}
reaped=""
# 1. the router's own Wi-Fi restart left half done (flight.sh on quiet ... off quiet killed in between)
if [ -e $FB_RUN/flight-internal ] && [ -e $FB_RUN/flight ]; then
  a=$(fb_flag_age flight-internal)
  if [ "$a" -gt "$MAX" ] && ! busy_running; then
    ev "Wi-Fi-vakt: endurræsing Wi-Fi hafði stöðvast í $a s, lýk henni"
    inc "Innri Wi-Fi-endurræsing föst" flight-internal "$a"
    /bin/sh $E/flight.sh off quiet; reaped="$reaped flight-internal"
  fi
else rm -f "$FB_DIR/seen.flight-internal"; fi
# 2. "busy" in wifi-state.txt is a string lock: a killed wifi-net.sh left it and wedged wifiwatch/failover
if grep -q '^busy' $FB_RUN/wifi-state.txt 2>/dev/null; then
  [ -s $FB_DIR/busy.since ] || fb_mono > $FB_DIR/busy.since
  a=$(( $(fb_mono) - $(cat $FB_DIR/busy.since) ))
  if [ $a -gt "$MAX" ] && ! busy_running; then
    echo "fail|Aðgerð stöðvaðist (eftir $a s). Reyndu aftur" | fb_write_atomic $FB_RUN/wifi-state.txt
    inc "Wi-Fi-aðgerð föst í busy" wifi-state "$a"; reaped="$reaped wifi-state"; rm -f $FB_DIR/busy.since
  fi
else rm -f $FB_DIR/busy.since; fi
# 3. plain lock flags of jobs that never run that long
for f in diag.lock adblock-strong-busy speedtest.lock vpn-ensure.lock notify.lock; do
  [ -e $FB_RUN/$f ] || { rm -f "$FB_DIR/seen.$f"; continue; }
  a=$(fb_flag_age $f)
  if [ "$a" -gt "$MAX" ]; then rm -rf "$FB_RUN/$f"; rm -f "$FB_DIR/seen.$f"; inc "Lás $f sat fastur" "$f" "$a"; reaped="$reaped $f"; fi
done
# 3b. an ad-block pause whose timer was lost (killed, reboot of the loop): never longer than 16 min
if [ -s $FB_RUN/adblock-paused ]; then
  pa=$(( $(fb_mono) - $(cat $FB_RUN/adblock-paused) ))
  [ $pa -gt ${FB_ADPAUSE_MAX:-960} ] && { /bin/sh $E/fb/adpause.sh off; reaped="$reaped adpause"; }
fi
# 6. supervision (9 Dec review): nothing restarted a loop, the screen program or dropbear (the USB-SSH way in) if it died.
#    Missing for 90 s (by uptime; a restart-loop.sh restart takes ~1 s) -> started again, event + incident.
#    wifiwatch itself (which runs this reaper) is watched by status.sh.
PSL=$(${FB_PS:-$B ps} -o args 2>/dev/null)
sup() {   # sup NAME PATTERN-IN-PS START-COMMAND...
  _n=$1; _p=$2; shift 2; _f=$FB_DIR/sup-$_n
  case "$PSL" in *"$_p"*) rm -f $_f; return;; esac
  [ -s $_f ] || { fb_mono > $_f; return; }
  [ $(( $(fb_mono) - $(cat $_f) )) -lt ${FB_SUP_GRACE:-90} ] && return
  rm -f $_f; fb_log "reaper: $_n not running, restarting"; reaped="$reaped sup:$_n"
  "$@" </dev/null >/dev/null 2>&1
  /bin/sh $E/ev.sh "Vakt: $_n hafði stöðvast og var ræst aftur" 2>/dev/null
  /bin/sh $E/fb/incident.sh raise WATCHDOG_STUCK_RECOVERY "$_n hafði stöðvast og var ræst aftur" part=$_n >/dev/null 2>&1
}
RL=${FB_RESTART_LOOP:-/bin/sh $E/restart-loop.sh}
# only on the phone itself (FB_PREFIX empty), or in a test that supplies its own process list (FB_PS)
if [ -z "$FB_PREFIX" ] || [ -n "$FB_PS" ]; then
for l in state keepalive status failover dnsvakt ids battery-guard thermal-guard charge-ctl powersave; do
  pth=/etc/$l.sh; [ $l = state ] && pth=/etc/fb/state.sh
  sup $l "/bin/sh $pth" $RL $l
done
start_fbtext() { if [ -n "$FB_START_FBTEXT" ]; then $FB_START_FBTEXT; else setsid /usr/sbin/fbtext </dev/null >>/var/log/fbtext.log 2>&1 & fi; }
start_dropbear() {   # same command as harden.sh (hardened: no forwarding, -j -k)
  if [ -n "$FB_START_DROPBEAR" ]; then $FB_START_DROPBEAR
  else /bin/busybox setsid /usr/sbin/dropbear -F -T 3 -j -k -p 22 -r /etc/dropbear/dropbear_ed25519_host_key >>/var/log/db.log 2>&1 </dev/null & fi; }
sup fbtext "/usr/sbin/fbtext" start_fbtext
sup dropbear "/usr/sbin/dropbear" start_dropbear
# udhcpc renews the uplink lease; without it the address stays but the lease runs out (hotel reuses it). Only when wlan0
# has an address and no bring-up is running (wifi-sta.sh starts it itself), same command as wifi-sta.sh.
start_udhcpc() {
  if [ -n "$FB_START_UDHCPC" ]; then $FB_START_UDHCPC
  else /bin/busybox udhcpc -i wlan0 -O 114 -s /usr/share/udhcpc/default.script -t 10 -T 3 -b -p /run/udhcpc.wlan0.pid </dev/null >>/var/log/dhcp.log 2>&1; fi; }
if [ -n "$(ip -4 addr show dev wlan0 2>/dev/null | $B awk '/inet /{print $2; exit}')" ] && ! { [ -f $FB_RUN/wifi-sta.pid ] && kill -0 "$(cat $FB_RUN/wifi-sta.pid)" 2>/dev/null; } \
   && [ ! -f $FB_RUN/flight ]; then
  sup udhcpc "udhcpc -i wlan0" start_udhcpc
else rm -f $FB_DIR/sup-udhcpc; fi
fi
# 5. memory pressure order (9 Dec review): the network must outlive a heavy browser or game. No swap, so the kernel's
#    OOM killer picks by oom_score: Ferdanet's daemons get -900 (last to go), the browser +600 (games/dream set 800 themselves)
for d in hostapd dnsmasq wpa_supplicant udhcpc dropbear dotfwd; do
  for p in $($B pidof $d 2>/dev/null); do f=$FB_PREFIX/proc/$p/oom_score_adj; [ -w $f ] && { read -r a < $f; [ "$a" = -900 ] || echo -900 > $f; }; done
done
# udhcpc runs as "/bin/busybox udhcpc" (pidof cannot see it): by its pid file
[ -r $FB_RUN/udhcpc.wlan0.pid ] && { read -r p < $FB_RUN/udhcpc.wlan0.pid; f=$FB_PREFIX/proc/$p/oom_score_adj
  [ -w $f ] && { read -r a < $f; [ "$a" = -900 ] || echo -900 > $f; }; }
for d in portalvafri firefox-esr WebKitWebProcess WebKitNetworkProcess; do
  for p in $($B pidof $d 2>/dev/null); do f=$FB_PREFIX/proc/$p/oom_score_adj; [ -w $f ] && { read -r a < $f; [ "$a" -ge 600 ] 2>/dev/null || echo 600 > $f; }; done
done
# 7. nightly health check (9 Dec, Neon): once a night at 04 UTC; any WARN -> one ntfy message (first 3 lines)
if [ -z "$FB_PREFIX" ] || [ -n "$FB_HEALTH_NOW" ]; then
  hd=$($B date -u +%H%Y%m%d); [ -n "$FB_HEALTH_NOW" ] && hd="04$FB_HEALTH_NOW"
  if [ "${hd%????????}" = 04 ] && [ "$(cat $FB_DIR/health-night 2>/dev/null)" != "${hd#??}" ]; then
    echo "${hd#??}" > $FB_DIR/health-night
    hw=$(/bin/sh $E/fb/health.sh 2>/dev/null | $B grep '^WARN' | $B head -n 3 | $B cut -c6-90 | $B tr '\n' ';')
    if [ -n "$hw" ]; then fb_log "nightly health: $hw"; /bin/sh $E/notify.sh "Ferðabeinir: næturathugun" "$hw" 3 >/dev/null 2>&1
    else fb_log "nightly health: all OK"; fi
  fi
fi
# 4. leftovers of fb_write_atomic (FILE.tmp.PID) whose writer is gone (killed mid-write): /run is a 16 MB tmpfs (Neon 8 Dec)
for f in $FB_RUN/*.tmp.[0-9]* $FB_DIR/*.tmp.[0-9]*; do
  [ -e "$f" ] || continue
  p=${f##*.tmp.}; case "$p" in ''|*[!0-9]*) continue;; esac
  [ -d /proc/$p ] && continue
  rm -f "$f"; reaped="$reaped tmp"
done
[ -n "$reaped" ] && fb_log "reaper:$reaped"
exit 0

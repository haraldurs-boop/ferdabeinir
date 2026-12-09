#!/bin/sh
# Ferðabeinir v2 common library (8 Dec). Source it: . /etc/fb/lib.sh
# Every path goes through FB_PREFIX (empty on the phone; a temp dir in tests), so the same code runs under
# tests/run_all.sh with mock commands first in PATH. No bashisms: busybox ash.
B=${FB_BUSYBOX:-/bin/busybox}; [ -x "$B" ] || B=""        # tests on the PC: plain coreutils
FB_PREFIX=${FB_PREFIX:-}
FB_RUN=$FB_PREFIX/run
FB_ETC=$FB_PREFIX/etc
FB_LOG=$FB_PREFIX/var/log
FB_DIR=$FB_RUN/fb
FB_STATE_JSON=$FB_DIR/state.json
FB_STATE_ENV=$FB_RUN/fb-state.env
FB_NET_LOCK=$FB_DIR/net.lock
FB_UI_LOCK=$FB_DIR/ui.lock
FB_LOCK_WAIT=${FB_LOCK_WAIT:-45}
FB_UPTIME=${FB_UPTIME:-/proc/uptime}       # tests point this at a file they control
mkdir -p "$FB_DIR" 2>/dev/null

# seconds since boot (monotonic). NEVER use date +%s for timers.
fb_mono() { read -r _u _ < "$FB_UPTIME"; echo "${_u%.*}"; }

# atomic write: fb_write_atomic FILE < content   (tmp -> fsync -> mv)
fb_write_atomic() {
  _t="$1.tmp.$$"
  cat > "$_t" || { rm -f "$_t"; return 1; }
  $B fsync "$_t" 2>/dev/null || true
  mv -f "$_t" "$1"
}

# run a command holding a lock: fb_with_lock LOCKFILE WAIT_S cmd args...   (returns 75 if the lock timed out)
fb_with_lock() {
  _lf=$1; _w=$2; shift 2
  (
    mkdir -p "${_lf%/*}" 2>/dev/null   # early boot: /run/fb may not exist yet
    exec 9>"$_lf"
    # busybox flock (the phone's) has no -w: poll with -n once a second up to the wait (live test 8 Dec)
    _i=0
    until $B flock -n 9; do
      [ "$_i" -ge "$_w" ] && { echo "fb: lock $_lf busy for ${_w}s" >&2; exit 75; }
      sleep 1; _i=$((_i + 1))
    done
    [ "$_lf" = "$FB_NET_LOCK" ] && export FB_NET_LOCK_HELD=1   # nested fb_net_guard calls run straight through
    "$@" 9>&-   # Neon 8 Dec: the command (and any daemon it starts) must not inherit the lock fd, or the lock lives on
    _rc=$?; exit $_rc   # not the last command: ash would exec it in place and drop the lock with fd 9
  )
}
# fb_graceful_reboot (same steps as wifiwatch.sh graceful_reboot): flush RAM state, sync, ext4 read-only, reboot -f,
# dead-man sysrq after 15 s. FB_REBOOT_CMD replaces it in tests.
fb_graceful_reboot() {
  if [ -n "$FB_REBOOT_CMD" ]; then $FB_REBOOT_CMD; return; fi
  ( setsid /bin/sh -c "sleep 15; echo s > /proc/sysrq-trigger; sleep 2; echo u > /proc/sysrq-trigger; sleep 1; echo b > /proc/sysrq-trigger" ) </dev/null >/dev/null 2>&1 &
  /bin/sh /etc/flush.sh; $B sync
  for _mp in $($B awk '$3 ~ /^ext[234]$/ && $2 != "/" {print $2}' /proc/mounts) /; do $B mount -o remount,ro "$_mp" 2>/dev/null; done
  $B sync; $B reboot -f; $B sleep 2; echo b > /proc/sysrq-trigger
}
# fb_net_guard "$0" "$@" (8 Dec, Neon: action serialization): at the top of a script that changes wlan0/ap0/hostapd/the
# driver. Unless net.lock is already held by a caller (fb-ctl, or a guarded script that called this one), the script
# runs itself again under the lock and exits with its status: wifiwatch/failover and a tap on the screen no longer tear
# the radio down under each other. If the lock stays busy (75), fb_on_lock_busy is called when the script defines it.
fb_net_guard() {
  [ -n "$FB_NET_LOCK_HELD" ] && return 0
  _g=$1; shift
  fb_with_net_lock /bin/sh "$_g" "$@"; _r=$?
  if [ $_r = 75 ]; then fb_log "net.lock busy: ${_g##*/} $1 not run"; command -v fb_on_lock_busy >/dev/null 2>&1 && fb_on_lock_busy; fi
  exit $_r
}
fb_with_net_lock() { fb_with_lock "$FB_NET_LOCK" "$FB_LOCK_WAIT" "$@"; }
fb_with_ui_lock()  { fb_with_lock "$FB_UI_LOCK" "$FB_LOCK_WAIT" "$@"; }

# flags with a monotonic birth time: fb_flag_set NAME ; fb_flag_age NAME (seconds, or -1 if absent)
# The file holds the uptime at creation, so a reaper can expire it whatever the wall clock does.
fb_flag_set() { fb_mono | fb_write_atomic "$FB_RUN/$1"; }
fb_flag_age() {
  [ -e "$FB_RUN/$1" ] || { echo -1; return; }
  _b=$(head -n 1 "$FB_RUN/$1" 2>/dev/null); case "$_b" in ''|*[!0-9]*) _b="";; esac
  if [ -z "$_b" ]; then
    # legacy flag (empty file, made with ': >'): remember when we first saw it
    _s="$FB_DIR/seen.$(echo "$1" | tr '/' '_')"
    [ -s "$_s" ] || fb_mono > "$_s"
    _b=$(cat "$_s")
  fi
  echo $(( $(fb_mono) - _b ))
}
fb_flag_clear() { rm -f "$FB_RUN/$1" "$FB_DIR/seen.$(echo "$1" | tr '/' '_')"; }

# JSON string escaping (no jq on the phone)
fb_json_str() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g; s/	/\\t/g' | tr -d '\000-\010\013\014\016-\037' | awk 'BEGIN{ORS=""} NR>1{print "\\n"} {print}'; }

fb_log() { echo "$($B date -u '+%d.%m %H:%M:%S') $*" >> "$FB_LOG/fb.log" 2>/dev/null; }

#!/bin/sh
# apidle.sh: Ferdanet rests after 15 quiet minutes on battery and wakes on screen / charger; never when unsure.
ROOT=${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}; export ROOT
. "$ROOT/tests/lib/t.sh"
A=$ROOT/rootfs/etc/apidle.sh
hostapd_up() { ( sleep 120 >/dev/null 2>&1 & echo $! > $MOCK/pid-hostapd ); }
hostapd_is_up() { [ -f $MOCK/pid-hostapd ] && kill -0 "$(cat $MOCK/pid-hostapd)" 2>/dev/null; }
dpms() { echo "$1" > $T_DIR/sys/class/drm/card1-DSI-1/dpms; }
usb() { echo "$1" > $T_DIR/sys/class/power_supply/usb/online; }
isetup() {   # on battery, screen off, hostapd up, nobody connected
  t_setup; t_uptime 1000
  mkdir -p $T_DIR/sys/class/drm/card1-DSI-1 $T_DIR/sys/class/power_supply/usb $T_DIR/sys/class/power_supply/battery
  echo USB > $T_DIR/sys/class/power_supply/usb/type; echo Battery > $T_DIR/sys/class/power_supply/battery/type
  dpms Off; usb 0; : > $T_DIR/run/power-save; hostapd_up
  printf '#!/bin/sh\necho "ev $*" >> %s/actions\n' $T_DIR > $T_DIR/etc/ev.sh
  # stands in for ap-restart.sh: drops the flag and starts "hostapd", like the real one
  printf '#!/bin/sh\necho "ap-restart $1 [$2]" >> %s/actions; rm -f %s/run/ap-idle; ( sleep 120 >/dev/null 2>&1 & echo $! > %s/mock/pid-hostapd )\n' $T_DIR $T_DIR $T_DIR > $T_DIR/etc/ap-restart.sh
  # fake sleep: moves the fake clock and runs the step scripted for that moment
  printf '#!/bin/sh\nread -r u _ < %s/uptime; u=$((${u%%.*} + $1)); echo "$u.00 1.00" > %s/uptime\n[ -f %s/at-$u ] && . %s/at-$u\nexit 0\n' $T_DIR $T_DIR $T_DIR $T_DIR > $T_DIR/fsleep; chmod +x $T_DIR/fsleep
  : > $T_DIR/actions
  export FB_SCRIPTS=$T_DIR/etc FB_WIFI_LIB=$ROOT/rootfs/etc/fb/wifi.sh FB_KMSG=$T_DIR/kmsg FB_SLEEP=$T_DIR/fsleep
}
idone() { [ -f $MOCK/pid-hostapd ] && kill "$(cat $MOCK/pid-hostapd)" 2>/dev/null; t_teardown; }
resting() { [ -f $T_DIR/run/ap-idle ]; }

isetup
sh $A rest
check "rests: flag set" resting
check "rests: hostapd stopped" sh -c "! kill -0 $(cat $MOCK/pid-hostapd) 2>/dev/null"
check "rests: ap0 down" grep -q "ip link set ap0 down" $MOCK/ip.log
check "rests: uplink power save on" grep -q "iw dev wlan0 set power_save on" $MOCK/iw.log
check "rests: owner told" grep -q "ev Ferdanet í hvíld" $T_DIR/actions
: > $T_DIR/actions; sh $A rest; eq "$(cat $T_DIR/actions)" "" "second rest does nothing"
sh $A wake prufa
check "wake: hostapd-only restart asked, without a banner" grep -qx "ap-restart --fast \[\]" $T_DIR/actions
check "wake: flag gone, power save off" sh -c "[ ! -f $T_DIR/run/ap-idle ] && grep -q 'iw dev wlan0 set power_save off' $MOCK/iw.log"
check "wake: reason in the event log" grep -q "ev Ferdanet vaknar: prufa" $T_DIR/actions
: > $T_DIR/actions; sh $A wake again; eq "$(cat $T_DIR/actions)" "" "wake without rest does nothing"
idone

# every reason not to rest
no() { _d=$1; shift; isetup; eval "$*"; sh $A rest; if resting || [ -s $T_DIR/actions ]; then bad "stays up: $_d"; else ok "stays up: $_d"; fi; idone; }
no "switched off (/etc/apidle-off)"       ': > $T_DIR/etc/apidle-off'
no "on the charger (no power saver)"      'rm $T_DIR/run/power-save'
no "charger in, saver not yet off"        'usb 1'
no "screen lit"                           'dpms On'
no "screen state unknown"                 'rm -r $T_DIR/sys/class/drm'
no "a device is connected"                'echo "Station aa:bb (on ap0)" > $MOCK/iw-stations'
no "station list cannot be read"          ': > $MOCK/iw-fail'
no "owner flight mode"                    ': > $T_DIR/run/flight'
no "Wi-Fi busy"                           'echo "busy|connecting" > $T_DIR/run/wifi-state.txt'
no "radar-channel block"                  ': > $T_DIR/run/ap-dfs-blocked'
no "hotspot not running"                  'kill $(cat $MOCK/pid-hostapd); sleep 0.2 2>/dev/null || sleep 1'
isetup; dpms On; sh $A rest now; check "rest now ignores the conditions (measurements)" resting; idone

# the loop: 15 quiet minutes
loop() { FB_APIDLE_ROUNDS=$1 sh $A; }
isetup; loop 30; check "loop: not after 14.5 min" sh -c "[ ! -f $T_DIR/run/ap-idle ]"; idone
isetup; loop 32; check "loop: rests after 15 min" resting; idone
isetup; echo 'echo "Station x" > '$T_DIR'/mock/iw-stations' > $T_DIR/at-1600; echo 'rm '$T_DIR'/mock/iw-stations' > $T_DIR/at-1660
loop 40; check "loop: a visit starts the 15 min again" sh -c "[ ! -f $T_DIR/run/ap-idle ]"; idone
isetup; echo 'echo On > '$T_DIR'/sys/class/drm/card1-DSI-1/dpms' > $T_DIR/at-1600; echo 'echo Off > '$T_DIR'/sys/class/drm/card1-DSI-1/dpms' > $T_DIR/at-1660
loop 40; check "loop: a lit screen starts the 15 min again" sh -c "[ ! -f $T_DIR/run/ap-idle ]"; idone
isetup; echo 120 > $T_DIR/run/apidle-secs; loop 6; check "loop: shorter time from /run/apidle-secs" resting; idone
isetup; echo "soon" > $T_DIR/run/apidle-secs; loop 10; check "loop: rubbish in apidle-secs = 15 min" sh -c "[ ! -f $T_DIR/run/ap-idle ]"; idone

isetup; echo 99999999999999999999 > $T_DIR/run/apidle-secs; loop 6; check "loop: an absurdly long number = 15 min, not at once" sh -c "[ ! -f $T_DIR/run/ap-idle ]"; idone
# odd inputs and interruptions
isetup; : > $T_DIR/sys/class/drm/card1-DSI-1/dpms; sh $A rest; check "empty screen state counts as lit" sh -c "[ ! -f $T_DIR/run/ap-idle ]"; idone
isetup; kill $(cat $MOCK/pid-hostapd); ( sh -c 'trap "" TERM; while :; do sleep 1; done' >/dev/null 2>&1 & echo $! > $MOCK/pid-hostapd ); sh $A rest >/dev/null 2>&1 & R=$!; sleep 2; kill $R 2>/dev/null; wait $R 2>/dev/null
loop 1; check "rest interrupted halfway: the loop drops the stale flag, no restart" sh -c "[ ! -f $T_DIR/run/ap-idle ] && ! grep -q ap-restart $T_DIR/actions"; kill -9 $(cat $MOCK/pid-hostapd); idone

# the loop while resting
rested() { isetup; sh $A rest; : > $T_DIR/actions; }
rested; loop 5; check "resting: stays at rest while all is quiet" resting; eq "$(cat $T_DIR/actions)" "" "resting: no noise"; idone
rested; dpms On; loop 1; check "resting: screen wakes it" grep -q "ev Ferdanet vaknar: skjárinn kveiktur" $T_DIR/actions; idone
rested; usb 1; loop 1; check "resting: charger wakes it" grep -q "ev Ferdanet vaknar: hleðslutæki tengt" $T_DIR/actions; idone
rested; rm $T_DIR/run/power-save; loop 1; check "resting: power saver stopped wakes it, and says so" grep -q "vaknar: rafhlöðusparnaður hættur" $T_DIR/actions; idone
rested; : > $T_DIR/etc/apidle-off; loop 1; check "resting: switching the feature off wakes it" grep -q "vaknar: hvíld slökkt" $T_DIR/actions; idone
rested; hostapd_up; loop 1; check "resting: hostapd started elsewhere -> flag dropped" sh -c "[ ! -f $T_DIR/run/ap-idle ] && [ ! -s $T_DIR/actions ]"; idone
rested; : > $T_DIR/run/flight; loop 1; check "resting: owner flight mode -> flag dropped, no restart" sh -c "[ ! -f $T_DIR/run/ap-idle ] && ! grep -q ap-restart $T_DIR/actions"; idone
rested; : > $T_DIR/run/flight; : > $T_DIR/run/flight-internal; loop 1; check "resting: the router's own restart is not the owner's flight mode" resting; idone

# one loop only
isetup; mkdir -p $T_DIR/proc/$$; printf '/bin/sh\0/etc/apidle.sh\0' > $T_DIR/proc/$$/cmdline; echo $$ > $T_DIR/run/apidle.pid
echo 60 > $T_DIR/run/apidle-secs; loop 6; check "a second loop exits at once" sh -c "[ ! -f $T_DIR/run/ap-idle ]"
printf 'other\0' > $T_DIR/proc/$$/cmdline; loop 6; check "a reused pid does not block the loop" resting; idone
t_done

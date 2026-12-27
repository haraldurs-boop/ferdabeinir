#!/bin/sh
# Ferdanet rests (26 Dec). On battery, with the screen off and no device on Ferdanet for 15 min, hostapd is stopped, ap0
# goes down and the uplink goes to Wi-Fi power save (measured ~43 mA of ~125 mA; this Wi-Fi chip saves no power while a
# second interface is up). The uplink stays connected. Ferdanet wakes when the screen is lit (power button), when the
# charger is plugged in, or when anything restarts Wi-Fi (wifi-sta.sh and ap-restart.sh drop the flag).
# /run/ap-idle = resting (wifiwatch, status, selfcheck, health and upd read it). /etc/apidle-off keeps Ferdanet on.
# /run/apidle-secs changes the 15 min (tests). Started and kept alive by powersave.sh.
# Usage: apidle.sh              the loop
#        apidle.sh rest [now]   rest if the conditions hold (now: whatever they are, for measurements)
#        apidle.sh wake [why]
. ${FB_LIB:-/etc/fb/lib.sh}
E=${FB_SCRIPTS:-/etc}
export PATH="$PATH:/usr/sbin:/sbin"
. ${FB_WIFI_LIB:-$E/fb/wifi.sh}
FLAG=$FB_RUN/ap-idle

# Unknown counts as lit: without a screen state Ferdanet never rests.
screen_on() {
  _seen=0
  for _f in $FB_PREFIX/sys/class/drm/card*-DSI-1/dpms; do
    { read -r _v < "$_f"; } 2>/dev/null || continue
    _seen=1; [ "$_v" = Off ] || return 0
  done
  [ $_seen = 0 ]
}
usb_online() {
  for _u in $FB_PREFIX/sys/class/power_supply/*; do
    _t=""; { read -r _t < "$_u/type"; } 2>/dev/null; [ "$_t" = USB ] || continue
    _o=""; { read -r _o < "$_u/online"; } 2>/dev/null; [ "$_o" = 1 ] && return 0
  done
  return 1
}
may_rest() {
  [ ! -f "$FB_ETC/apidle-off" ] && [ -f "$FB_RUN/power-save" ] && ! usb_online && ! screen_on && ! wf_busy &&
    [ ! -f "$FB_RUN/ap-dfs-blocked" ] && $B pidof hostapd >/dev/null && ! wf_clients
}
# why a resting Ferdanet should come back, or nothing
wake_why() {
  if screen_on; then echo "skjárinn kveiktur"
  elif usb_online; then echo "hleðslutæki tengt"
  elif [ ! -f "$FB_RUN/power-save" ]; then echo "rafhlöðusparnaður hættur"
  elif [ -f "$FB_ETC/apidle-off" ]; then echo "hvíld slökkt"
  fi
}
secs() { _s=""; { read -r _s < "$FB_RUN/apidle-secs"; } 2>/dev/null; wf_number "$_s" && [ ${#_s} -le 6 ] || _s=900; echo "$_s"; }   # 6 digits: [ ] has limits

case "$1" in
  rest)
    fb_net_guard "$0" "$@"
    [ -f "$FLAG" ] && exit 0
    [ "$2" = now ] || may_rest || exit 0
    : > "$FLAG"   # first, so wifiwatch never takes the stopping hotspot for a fault
    for _p in $($B pidof hostapd); do kill "$_p" 2>/dev/null; done
    _n=0; while $B pidof hostapd >/dev/null && [ $_n -lt 10 ]; do sleep 1; _n=$((_n + 1)); done
    for _p in $($B pidof hostapd); do kill -9 "$_p" 2>/dev/null; done
    $B ip link set ap0 down 2>/dev/null
    iw dev wlan0 set power_save on 2>/dev/null
    echo "W4 Ferdanet resting (no devices)" > ${FB_KMSG:-/dev/kmsg}
    /bin/sh $E/ev.sh "Ferdanet í hvíld: ekkert tæki tengt. Aflhnappurinn eða hleðslutæki vekur það." ;;
  wake)
    fb_net_guard "$0" "$@"
    [ -f "$FLAG" ] || exit 0
    iw dev wlan0 set power_save off 2>/dev/null
    echo "W4 Ferdanet wakes (${2:-?})" > ${FB_KMSG:-/dev/kmsg}
    /bin/sh $E/ev.sh "Ferdanet vaknar: ${2:-óþekkt ástæða}"
    # hostapd alone (the uplink stays up), a full Wi-Fi restart only if that fails; it does nothing in flight mode
    /bin/sh $E/ap-restart.sh --fast ""
    rm -f "$FLAG" ;;
  "")
    PIDF=$FB_RUN/apidle.pid
    _old=""; { read -r _old < "$PIDF"; } 2>/dev/null
    [ -n "$_old" ] && [ "$_old" != $$ ] && kill -0 "$_old" 2>/dev/null &&
      $B tr '\000' ' ' < $FB_PREFIX/proc/$_old/cmdline 2>/dev/null | grep -q 'apidle\.sh' && exit 0
    echo $$ > "$PIDF"
    since=""; rounds=${FB_APIDLE_ROUNDS:-0}; r=0
    while :; do
      if [ -f "$FLAG" ]; then
        since=""
        if $B pidof hostapd >/dev/null; then rm -f "$FLAG"   # something else started it
        elif [ -f "$FB_RUN/flight" ] && [ ! -f "$FB_RUN/flight-internal" ]; then rm -f "$FLAG"   # the owner's flight mode
        else why=$(wake_why); [ -z "$why" ] || /bin/sh $0 wake "$why"
        fi
        nap=2
      else
        if may_rest; then
          now=$(fb_mono); [ -n "$since" ] || since=$now
          [ $((now - since)) -lt $(secs) ] || /bin/sh $0 rest
        else since=""
        fi
        nap=30
      fi
      r=$((r + 1)); [ $rounds = 0 ] || [ $r -lt $rounds ] || exit 0
      ${FB_SLEEP:-sleep} $nap
    done ;;
  *) echo "usage: apidle.sh [rest [now]|wake [why]]"; exit 1 ;;
esac

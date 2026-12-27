#!/bin/sh
# Shared Wi-Fi helpers, only the ones apidle.sh needs. Source after fb/lib.sh.
wf_number() { case "$1" in ''|*[!0-9]*) return 1;; *) return 0;; esac; }
wf_starting() {
  _sta_pid=$(cat "$FB_RUN/wifi-sta.pid" 2>/dev/null)
  wf_number "$_sta_pid" && [ "$_sta_pid" -gt 1 ] && [ -r "$FB_PREFIX/proc/$_sta_pid/cmdline" ] &&
    tr '\000' ' ' < "$FB_PREFIX/proc/$_sta_pid/cmdline" | grep -qE '^(/bin/)?sh /etc/wifi-sta\.sh '
}
wf_busy() {
  [ -e "$FB_RUN/flight" ] || [ -e "$FB_RUN/uplink-paused" ] || wf_starting ||
    grep -q '^busy|' "$FB_RUN/wifi-state.txt" 2>/dev/null
}
wf_clients() {
  # Unknown counts as occupied: never tear down the AP on an iw error.
  _stations=$($B timeout 4 iw dev ap0 station dump 2>/dev/null) || return 0
  case "$_stations" in *Station*) return 0;; *) return 1;; esac
}

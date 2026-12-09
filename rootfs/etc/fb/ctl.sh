#!/bin/sh
# fb-ctl (v2, 8 Dec): the one entry point for actions. The screen, the web UI and wifiwatch call this instead of
# the scripts, so every change to wlan0/ap0/hostapd/dnsmasq/iptables/tailscale is serialised by /run/fb/net.lock
# (wait at most 45 s; exit 75 if busy). Installed as /usr/sbin/fb-ctl -> /etc/fb/ctl.sh.
#   fb-ctl status | health | reboot | restart-wifi | rejoin | captive-open | vpn on|off | report-now | subnet-check | fw-apply | reap
. ${FB_LIB:-/etc/fb/lib.sh}
E=${FB_SCRIPTS:-/etc}
cmd=$1; shift 2>/dev/null
case "$cmd" in
  status)       cat "$FB_STATE_JSON" 2>/dev/null || echo '{"state":"INIT"}' ;;
  # Neon 8 Dec: every locked action has a hard time limit, so one hung iw/wpa_cli cannot hold net.lock for good
  restart-wifi) fb_with_net_lock $B timeout 180 /bin/sh $E/ap-restart.sh "${1:-Endurræsing Wi-Fi að beiðni eiganda}" ;;
  rejoin)       fb_with_net_lock $B timeout 90 /bin/sh $E/wifi-net.sh rejoin ;;
  captive-open) fb_with_net_lock $B timeout 150 /bin/sh $E/captive.sh portal ;;
  vpn)          case "$1" in on|off) fb_with_net_lock $B timeout 120 /bin/sh $E/vpn.sh "$1" ;; *) echo "usage: fb-ctl vpn on|off" >&2; exit 2;; esac ;;
  report-now)   /bin/sh $E/fb/incident.sh report-now "$@" ;;   # 8 Dec: the summary was dropped
  subnet-check) fb_with_net_lock $B timeout 60 /bin/sh $E/fb/subnet.sh check ;;
  fw-apply)     fb_with_net_lock $B timeout 60 /bin/sh $E/fb/fw.sh apply ;;
  reap)         /bin/sh $E/fb/reaper.sh ;;
  backup-cap)   /bin/sh $E/fb/backupcap.sh "${1:-status}" ;;
  health) /bin/sh $E/fb/health.sh ;;
  reboot) # 9 Dec: the clean way (a plain "reboot -f" on 8 Dec left 3 orphan-inode errors on the root fs): flush RAM state,
          # sync, ext4 read-only, reboot -f, sysrq dead-man after 15 s (lib.sh fb_graceful_reboot, same as wifiwatch/battd)
          /bin/sh $E/fb/incident.sh flush >/dev/null 2>&1; fb_log "fb-ctl reboot (owner/agent)"; fb_graceful_reboot ;;   # 8 Dec: one-command check of the running system (read-only)
  *) echo "usage: fb-ctl status|health|reboot|restart-wifi|rejoin|captive-open|vpn on|off|report-now|subnet-check|fw-apply|reap|backup-cap [status|reset]" >&2; exit 2 ;;
esac
rc=$?
: > "$FB_RUN/state-now" 2>/dev/null   # state.sh: recompute at once
exit $rc

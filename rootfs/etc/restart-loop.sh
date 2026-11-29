#!/bin/sh
# Restart one long-running loop script so it runs its current version (29 Nov: a shell loop keeps the code it
# started with; updates to keepalive/ids/status/wifiwatch were not live for 15 h). Detached, exact match.
#   restart-loop.sh NAME      (keepalive ids status wifiwatch failover dnsvakt storage charge-ctl battery-guard thermal-guard)
B=/bin/busybox; n=$1
case "$n" in keepalive|ids|status|wifiwatch|failover|dnsvakt|storage|charge-ctl|battery-guard|thermal-guard|powersave) ;; *) exit 2;; esac
( for p in $($B ps -o pid,args | $B awk -v n="$n" '$2 == "/bin/sh" && $3 == "/etc/" n ".sh" && NF == 3 {print $1}'); do kill $p; done
  $B sleep 1
  setsid /bin/sh /etc/$n.sh </dev/null >>/var/log/$n.log 2>&1 &
) </dev/null >/dev/null 2>&1 &

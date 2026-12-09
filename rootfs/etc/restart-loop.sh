#!/bin/sh
# Restart one long-running loop script so it runs its current version (29 Nov: a shell loop keeps the code it
# started with; updates to keepalive/ids/status/wifiwatch were not live for 15 h). Detached, exact match.
#   restart-loop.sh NAME      (state keepalive ids status wifiwatch failover dnsvakt storage charge-ctl battery-guard thermal-guard)
B=/bin/busybox; n=$1
case "$n" in state|keepalive|ids|status|wifiwatch|failover|dnsvakt|storage|charge-ctl|battery-guard|thermal-guard|powersave) ;; *) exit 2;; esac
f=/etc/$n.sh; [ $n = state ] && f=/etc/fb/state.sh   # v2: the state writer lives in /etc/fb
# (8 Dec, live: a pre-v2 /etc/state.sh loop kept running after the move = two writers; the old path is killed too)
( for p in $($B ps -o pid,args | $B awk -v f="$f" -v o="/etc/$n.sh" '$2 == "/bin/sh" && ($3 == f || $3 == o) && NF == 3 {print $1}'); do kill $p; done
  $B sleep 1
  setsid /bin/sh $f </dev/null >>/var/log/$n.log 2>&1 &
) </dev/null >/dev/null 2>&1 &

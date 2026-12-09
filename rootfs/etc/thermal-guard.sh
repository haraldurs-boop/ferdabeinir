#!/bin/sh
# Constraint 1.4: warn above 45 C, cut load (sync + power off) above 50 C.
# Temps are in tenths of a degree. Cut needs 3 consecutive samples (30 s) to avoid one bad reading.
# 9 Dec: battery temp empty (fuel gauge hung, battd) -> guard on the PMIC die temp instead, 15 C higher limits
# (PMIC runs ~7 C above the battery at idle; charging is already stopped while the gauge hangs).
# Args: $1 cut threshold (default 500), $2 warn threshold (default 450), $3 dry (1 = log only, no power-off)
. /etc/hw.sh
B=$PSB
CUT=${1:-500}; WARN=${2:-450}; DRY=${3:-0}
hot=0; warned=0; n=1   # first row after 10 min: readings right after boot are not settled
# history every 10 min (24 Nov: phone ran hot on a trip and nothing was recorded):
# /var/log/temp.csv  date,battery_C,cpu_max_C,capacity,current_mA,uplink(wlan/bt/none),wifi_restarts_so_far
H=/var/log/temp.csv
while true; do
  if [ $((n % 60)) = 0 ]; then
    cpu=$(cpu_max_c)
    up=none; [ -e /sys/class/net/bnep0 ] && up=bt; ip -4 addr show wlan0 2>/dev/null | /bin/busybox grep -q "inet " && up=wlan
    wr=$(/bin/busybox grep -c "endurræsti Wi-Fi" /var/log/events.txt 2>/dev/null)
    lt=$(cat $B/temp 2>/dev/null); lc=$(cat $B/current_now 2>/dev/null)   # 8 Dec: empty when the gauge hangs (battd)
    case "$lt" in ''|*[!0-9-]*) lt="";; *) lt=$((lt / 10));; esac; case "$lc" in ''|*[!0-9-]*) lc="";; *) lc=$((lc / 1000));; esac
    echo "$(/bin/busybox date -u '+%d.%m %H:%M'),$lt,$cpu,$(cat $B/capacity 2>/dev/null),$lc,$up,$wr" >> $H
    /bin/busybox tail -n 1000 $H > $H.tmp && /bin/busybox mv $H.tmp $H
  fi
  n=$((n + 1))
  t=$(cat $B/temp 2>/dev/null); src=rafhlaða; OFF=0
  case "$t" in ''|*[!0-9-]*) t=$(pmic_c10); src=PMIC-flaga; OFF=150;; esac
  CUT_=$((CUT + OFF)); WARN_=$((WARN + OFF))
  if [ -n "$t" ] && [ "$t" -ge "$CUT_" ]; then
    hot=$((hot+1))
    echo "THERMAL cut $src $t ($hot/3)" > /dev/kmsg
    if [ "$hot" -ge 3 ]; then
      if [ "$DRY" = 1 ]; then echo "THERMAL dry-run: would power off" > /dev/kmsg
      else /bin/sh /etc/ev.sh "Hiti: $src $((t/10)) °C, slekk á símanum til að verja hann"; /bin/sh /etc/flush.sh; sync; echo o > /proc/sysrq-trigger; fi
    fi
  else
    hot=0
    if [ -n "$t" ] && [ "$t" -ge "$WARN_" ]; then echo "THERMAL warn $src $t" > /dev/kmsg
      [ "$t" -gt $((460 + OFF)) ] && /bin/sh /etc/fb/incident.sh raise THERMAL_WARN "Hiti $src $((t/10)) °C" "temp_c10=$t src=$src" >/dev/null 2>&1
      [ $warned = 0 ] && /bin/sh /etc/ev.sh "Hiti: $src $((t/10)) °C, of heitt. Hleðsla stöðvuð, láttu hann kólna"; warned=1
    elif [ -n "$t" ] && [ "$t" -lt $((WARN_ - 30)) ] && [ $warned = 1 ]; then /bin/sh /etc/ev.sh "Hiti: kominn í eðlilegt horf ($((t/10)) °C)"; warned=0; fi
  fi
  sleep 10
done

#!/bin/sh
# Hard data cap on the backup network (v2, 8 Dec; owner: 20 GB per trip while roaming on the Pixel hotspot).
# Counts wlan0 bytes (rx+tx) ONLY while the uplink is the backup network (/run/on-backup, or uplink SSID =
# /etc/backup-ssid). Warns at 80 % and 95 % (strip + ntfy), and at 100 %: leaves the backup network, and
# blocks failover to it (/run/backup-capped) until the owner resets the counter ("Ný lota" or fb-ctl).
#   backupcap.sh tick     every minute (wifiwatch.sh)
#   backupcap.sh status   "used_mb cap_mb pct"
#   backupcap.sh reset    new trip: counter to 0, block lifted
# Counter: /etc/backup-usage "bytes" (written at most every 5 min and at each 5 % step: few eMMC writes).
# Cap: /etc/backup-cap-gb (default 20). Bytes come from /sys/class/net/wlan0/statistics (reset on driver reload:
# a smaller value than last time just restarts the delta).
. ${FB_LIB:-/etc/fb/lib.sh}
E=${FB_SCRIPTS:-/etc}
SYS=$FB_PREFIX/sys/class/net/wlan0/statistics
U=$FB_ETC/backup-usage; L=$FB_DIR/backupcap.last; W=$FB_DIR/backupcap.warned
capgb=$(head -n 1 $FB_ETC/backup-cap-gb 2>/dev/null); case "$capgb" in ''|*[!0-9]*) capgb=20;; esac
CAPB=$((capgb * 1073741824))
on_backup() {
  [ -f $FB_RUN/on-backup ] && return 0
  bk=$(head -n 1 $FB_ETC/backup-ssid 2>/dev/null); [ -n "$bk" ] && [ "$(head -n 1 $FB_RUN/uplink-ssid 2>/dev/null)" = "$bk" ]
}
used() { u=$(head -n 1 $U 2>/dev/null); case "$u" in ''|*[!0-9]*) u=0;; esac; echo $u; }
case "$1" in
  tick)
    now=$(( $(cat $SYS/rx_bytes 2>/dev/null || echo 0) + $(cat $SYS/tx_bytes 2>/dev/null || echo 0) ))
    last=$(cat $L 2>/dev/null || echo ""); echo $now > $L
    on_backup || exit 0
    [ -n "$last" ] || exit 0
    d=$((now - last)); [ $d -lt 0 ] && d=$now            # counters reset (driver reload)
    u0=$(used); u=$((u0 + d))
    p0=$((u0 * 100 / CAPB)); p=$((u * 100 / CAPB))
    sv=$(cat $FB_DIR/backupcap.saved 2>/dev/null || echo 0); t=$(fb_mono)
    if [ $((p / 5)) -ne $((p0 / 5)) ] || [ $((t - sv)) -ge 300 ]; then echo $u | fb_write_atomic $U; echo $t > $FB_DIR/backupcap.saved
    else echo $u > $FB_DIR/backupcap.pending; fi
    echo $u > $FB_DIR/backupcap.cur
    w=$(cat $W 2>/dev/null || echo 0)
    if [ $p -ge 100 ]; then
      [ -f $FB_RUN/backup-capped ] && exit 0
      : > $FB_RUN/backup-capped; echo 100 > $W; echo $u | fb_write_atomic $U
      /bin/sh $E/autonote.sh "Varanetið hefur notað ${capgb} GB (hámark ferðarinnar): hætti að nota það. Endurstilltu á Ferdanet-síðunni" 2>/dev/null
      /bin/sh $E/notify.sh "Varanet" "Hámarkinu ${capgb} GB náð: Ferðabeinir hættir að nota varanetið" 5 2>/dev/null
      orig=$(cut -d' ' -f2- $FB_RUN/on-backup 2>/dev/null); rm -f $FB_RUN/on-backup
      /bin/sh $E/wifi-net.sh disconnect 2>/dev/null   # leave the backup; wifiwatch/the owner pick the next network
      [ -n "$orig" ] && fb_log "backupcap: left backup at ${u} B, original was $orig"
    elif [ $p -ge 95 ] && [ $w -lt 95 ]; then echo 95 > $W
      /bin/sh $E/autonote.sh "Varanetið: 95 % af ${capgb} GB notuð" 2>/dev/null; /bin/sh $E/notify.sh "Varanet" "95 % af ${capgb} GB notuð" 4 2>/dev/null
    elif [ $p -ge 80 ] && [ $w -lt 80 ]; then echo 80 > $W
      /bin/sh $E/autonote.sh "Varanetið: 80 % af ${capgb} GB notuð" 2>/dev/null; /bin/sh $E/notify.sh "Varanet" "80 % af ${capgb} GB notuð" 3 2>/dev/null
    fi ;;
  status) u=$(cat $FB_DIR/backupcap.cur 2>/dev/null || used); echo "$((u / 1048576)) $((capgb * 1024)) $((u * 100 / CAPB))" ;;
  reset) echo 0 | fb_write_atomic $U; rm -f $FB_RUN/backup-capped $W $FB_DIR/backupcap.cur $FB_DIR/backupcap.pending ;;
  *) echo "usage: backupcap.sh tick|status|reset" >&2; exit 2 ;;
esac
exit 0

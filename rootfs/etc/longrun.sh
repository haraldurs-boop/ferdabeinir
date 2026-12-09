#!/bin/sh
# Long-run test (item 5): one CSV line per minute; every 30 min a 50 MB download as load.
# Started by hand for a test night, not from init. Output: /var/log/longrun.csv
B=/bin/busybox
. /etc/hw.sh
P=$PSB
O=/var/log/longrun.csv
[ -f $O ] || echo "epoch,cap,status,cur_mA,volt_mV,batt_dC,cpu_max_C,pmic_dC,chg_en,uplink_MHz,wan_ip,hostapd,clients,backlight,ping_ms,dl_Mbit" > $O
n=0
while true; do
  E=$($B date +%s)
  cap=$($B cat $P/capacity); st=$($B cat $P/status | $B tr ' ' '_')
  cur=$($B cat $P/current_now 2>/dev/null); volt=$($B cat $P/voltage_now 2>/dev/null)   # 8 Dec: empty = gauge hung (battd)
  cur=$(( ${cur:-0} / 1000 )); volt=$(( ${volt:-0} / 1000 ))
  bt=$($B cat $P/temp); en=$(chg_en)
  cpu=$(cpu_max_c); pm=$(pmic_c10)   # 9 Dec: tenths; mainline zone is pm8937-thermal
  f=$(/usr/sbin/iw dev wlan0 link 2>/dev/null | $B awk '/freq/{print int($2)}')
  ip=$(ip -4 addr show wlan0 2>/dev/null | $B grep -c "inet ")
  ha=$($B ps | $B grep -c "[h]ostapd /run")
  cl=$($B grep '^CLIENTS=' /run/status.env 2>/dev/null | $B cut -d= -f2)
  bl=$($B cat $BLP 2>/dev/null)
  pg=$($B ping -c 1 -W 3 1.1.1.1 2>/dev/null | $B sed -n 's/.*time=\([0-9.]*\).*/\1/p')
  dl=""
  if [ $((n % 30)) -eq 15 ]; then
    T0=$($B cut -d' ' -f1 /proc/uptime)
    if $B wget -q -T 60 -O /dev/null http://speedtest.tele2.net/50MB.zip; then
      T1=$($B cut -d' ' -f1 /proc/uptime)
      dl=$($B awk -v a=$T0 -v b=$T1 'BEGIN{d=b-a; if (d>0) printf "%.0f", 400/d}')
    else dl=fail; fi
  fi
  echo "$E,$cap,$st,$cur,$volt,$bt,$cpu,$pm,$en,${f:-0},$ip,$ha,${cl:-0},${bl:-?},${pg:-fail},$dl" >> $O
  n=$((n + 1))
  $B sleep 60
done

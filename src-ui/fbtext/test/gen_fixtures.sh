#!/bin/bash
# Regenerates test/fixtures/<scenario>/ (invented data only). Formats follow rootfs/etc/*.sh.
# {{NOW-N}} in a file = epoch seconds, expanded by fbtext-host at run time. Fixtures are checked in; run this only to change them.
set -e
D="$(cd "$(dirname "$0")" && pwd)/fixtures"
rm -rf "$D"; mkdir -p "$D"

base() {   # connected to Hotel-Net, Ferdanet on air, 3 devices
  local r=$D/$1; mkdir -p $r/run $r/etc/update $r/var/log $r/proc/412 $r/sys/class/net/ap0 $r/sys/class/power_supply/qcom-battery $r/data
  echo hostapd > $r/proc/412/comm; echo up > $r/sys/class/net/ap0/operstate
  echo 82 > $r/sys/class/power_supply/qcom-battery/capacity; echo Discharging > $r/sys/class/power_supply/qcom-battery/status
  mkdir -p $r/run/batt; cp $r/sys/class/power_supply/qcom-battery/* $r/run/batt/   # 8 Dec: fbtext reads battd's mirror
  echo "1.4.2" > $r/etc/update/version
  printf '[1733.10] wlan: AP-ENABLED\n' > $r/var/log/hostapd.log
  printf 'ssid=Ferdanet\nchannel=36\nwpa_passphrase=Fjallagras-42\nhw_mode=a\n' > $r/run/hostapd-ap.conf
  echo "ok|13:58|" > $r/run/netstate.txt
  echo "Hotel-Net" > $r/run/uplink-ssid; echo "Atlantic/Reykjavik 0" > $r/run/localtz.txt
  cat > $r/run/status.env <<E
TEMP_BATT=31
TEMP_CPU=52
LOAD=18
RAM=47
RAM_MB=190
RAM_TOT=405
DISK=38
DISK_MB=310
DISK_TOT=820
GW=192.168.43.1
WAN=10.20.0.37
AP_CH=36
CLIENTS=3
BATT_CAP=82
BATT_ST=Discharging
CAPTIVE=0
FLIGHT=0
RESTART=0
NV_CAM=0
NV_OK=4
CAP_MB=0
CAP_USED=0
CAP_PCT=0
UPL_IF=wlan0
UPL_SSID=Hotel-Net
UPL_RSSI=-58
UPL_FREQ=5200
UPL_MBPS=86
PING_MS=24
LOSS_PCT=0
TIME_UTC=14:32:07
DATE_UTC=09.12.2026
E
  printf 'g|Ferdanet|Virkt · 3 tæki tengd|5 GHz · rás 36\ng|Ytra net|Hotel-Net|Bluetooth: Tilbúin · Pixel\ng|Netöryggi|Rólegt|412 lokað · 48 klst\ng|Tengivakt|Í lagi · 13:58|VPN: af\n' > $r/run/tiles4.txt
  cp $r/run/tiles4.txt $r/run/tiles.txt
  printf 'ready|Paraður: Pixel 8\n' > $r/run/bt-status.txt
  printf 'Hotel-Net\nCafe-5G\nHeima-Net\n' > $r/run/wifi-saved.txt
  printf -- '-58\tHotel-Net\tpsk\t5200\n-63\tCafe-5G\tpsk\t5180\n-71\tLobby-Open\topen\t2437\n-77\tHeima-Net\tpsk\t2412\n' > $r/run/wifi-scan.txt
  printf 'ok|Tengt við Hotel-Net\n' > $r/run/wifi-state.txt
  printf '20261209 734003200 5368709120\n' > $r/run/ferdanet-usage
  printf 'aa:bb:cc:00:11:01\t192.168.43.21\tSimi\t-48\t812\t2.4\t5400\t851443712\tPixel 8\naa:bb:cc:00:11:02\t192.168.43.22\tFartolva\t-55\t1340\t0.3\t3100\t1405091840\tLaptop Co\naa:bb:cc:00:11:03\t192.168.43.23\tSjonvarp\t-63\t210\t0.0\t900\t220200960\tTV Maker\n' > $r/run/ferdanet.txt
  printf 'netvakt: 4 ok 4 flagged 0\n' > $r/run/netvakt.txt
  echo 0 > $r/run/ids.count
  for i in $(seq 0 5 359); do echo "{{NOW-$(( (359 - i) * 60 ))}} $((15 + (i % 40))) $((28 + i / 60)) $((46 + i / 30)) $((95 - i / 18)) 0"; done > $r/run/vitals.log
  printf '{{NOW-600}} 1 1 4.5 Reykjavik\n' > $r/run/weather.txt
  printf 'none|\n' > $r/run/update-status.txt
  printf 'ok|Ferdanet|í loftinu\nok|DHCP|svarar\nok|Nafnaþjónn|svarar\n' > $r/run/selfcheck.txt
  printf 'FERÐABEINIR\nNet: 10.20.0.37\nAP Ferdanet rás 36  tengd tæki: 3\nHleðsla 82%% (tæmist)  hiti 31.0 °C\nÍ gangi í 18240 s\n' > $r/run/screen.txt
  printf 'TENGD TÆKI (Ferdanet)\n  Simi\n  Fartolva\n  Sjonvarp\nSamtals: 3\nUppnet: Hotel-Net  5200 MHz 433 Mbit/s\n' > $r/run/screen1.txt
  printf 'KLUKKA\n09.12.2026\nÍsland  14:32:07\n' > $r/run/screen2.txt
  printf 'Ytra net\n\nHotel-Net, 5 GHz, -58 dBm.\n' > $r/run/detail-1.txt
  printf 'Blokkalisti\n\nVirkur. 412 lokað síðustu 48 klst.\n' > $r/run/detail-2.txt
  printf 'Netöryggi\n\n412 vefsíður lokaðar síðustu 48 klst.\nEngin árásarmerki.\n' > $r/run/detail-3.txt
  printf 'Ferdanet\n\nrás 36, 5 GHz, 3 tæki.\n' > $r/run/detail-4.txt
  printf 'Tengivakt\n\nNet: Hotel-Net, 86 Mbit/s niður, 24 ms svartími.\nInternet svarar.\nFerdanet í loftinu, 3 tæki.\n' > $r/run/detail-5.txt
  cp $r/run/screen1.txt $r/run/detail-0.txt
}
sc() { rm -rf "$D/$1"; cp -r "$D/ok_home" "$D/$1"; }

base ok_home

sc portal; r=$D/portal   # login page detected
echo "portal|14:25|" > $r/run/netstate.txt; touch $r/run/captive; sed -i 's/^CAPTIVE=0/CAPTIVE=1/;s/^UPL_MBPS=.*/UPL_MBPS=/;s/^PING_MS=.*/PING_MS=/' $r/run/status.env
printf 'g|Ferdanet|Virkt · 3 tæki tengd|5 GHz · rás 36\ng|Ytra net|Hotel-Net|Bluetooth: Tilbúin · Pixel\na|Netöryggi|Ekkert grunsamlegt|Vörn af á meðan\na|Tengivakt|Skráðu þig inn|VPN: af\n' > $r/run/tiles4.txt

sc noinet; r=$D/noinet   # connected, internet does not answer
echo "noinet|14:20|" > $r/run/netstate.txt
sed -i 's/^PING_MS=.*/PING_MS=-1/;s/^LOSS_PCT=.*/LOSS_PCT=100/;s/^UPL_MBPS=.*/UPL_MBPS=/' $r/run/status.env
printf 'g|Ferdanet|Virkt · 3 tæki tengd|5 GHz · rás 36\na|Ytra net|Hotel-Net|Bluetooth: Tilbúin · Pixel\ng|Netöryggi|Rólegt|412 lokað · 48 klst\nr|Tengivakt|Ekkert internet|VPN: af\n' > $r/run/tiles4.txt

sc nolink; r=$D/nolink   # no uplink
echo "nolink|14:10|" > $r/run/netstate.txt; rm -f $r/run/uplink-ssid
sed -i 's/^UPL_IF=.*/UPL_IF=/;s/^UPL_SSID=.*/UPL_SSID=/;s/^UPL_RSSI=.*/UPL_RSSI=/;s/^UPL_FREQ=.*/UPL_FREQ=/;s/^UPL_MBPS=.*/UPL_MBPS=/;s/^PING_MS=.*/PING_MS=/;s/^WAN=.*/WAN=engin/' $r/run/status.env
printf 'g|Ferdanet|Virkt · 3 tæki tengd|5 GHz · rás 36\nr|Ytra net|Ekkert net · veldu net|Bluetooth: Tilbúin · Pixel\ng|Netöryggi|Rólegt|412 lokað · 48 klst\nr|Tengivakt|Ekki tengt neti|VPN: af\n' > $r/run/tiles4.txt

sc flight; r=$D/flight   # airplane mode
echo "flight|14:00|" > $r/run/netstate.txt; touch $r/run/flight; rm -f $r/run/uplink-ssid $r/proc/412/comm; echo down > $r/sys/class/net/ap0/operstate
sed -i 's/^FLIGHT=0/FLIGHT=1/;s/^UPL_IF=.*/UPL_IF=/;s/^UPL_SSID=.*/UPL_SSID=/;s/^CLIENTS=.*/CLIENTS=0/' $r/run/status.env
printf 'x|Ferdanet|Slökkt (flugvélarhamur)|\nx|Ytra net|Ekkert net · veldu net|Bluetooth: Slökkt\ng|Netöryggi|Rólegt|412 lokað · 48 klst\nx|Tengivakt|Flugvélarhamur|VPN: af\n' > $r/run/tiles4.txt

sc restarting; r=$D/restarting   # the router's own Wi-Fi restart
echo "restart|14:30|" > $r/run/netstate.txt; touch $r/run/flight $r/run/flight-internal; echo down > $r/sys/class/net/ap0/operstate; rm -f $r/proc/412/comm
sed -i 's/^RESTART=0/RESTART=1/;s/^CLIENTS=.*/CLIENTS=0/' $r/run/status.env
echo "busy|Endurræsi" > $r/run/wifi-state.txt
printf 'x|Ferdanet|Endurræsi Wi-Fi|Ferdanet kemur eftir smástund\nx|Ytra net|Hotel-Net|Bluetooth: Tilbúin · Pixel\ng|Netöryggi|Rólegt|412 lokað · 48 klst\nx|Tengivakt|Endurræsi Wi-Fi|VPN: af\n' > $r/run/tiles4.txt

sc backup; r=$D/backup   # on the phone's hotspot
echo "Pixel-Hotspot" > $r/run/uplink-ssid; touch $r/run/on-backup $r/run/uplink-hotspot; echo "Pixel-Hotspot" > $r/etc/backup-ssid
sed -i 's/^UPL_SSID=.*/UPL_SSID=Pixel-Hotspot/;s/^UPL_RSSI=.*/UPL_RSSI=-66/;s/^UPL_FREQ=.*/UPL_FREQ=2437/;s/^UPL_MBPS=.*/UPL_MBPS=14/;s/^PING_MS=.*/PING_MS=61/' $r/run/status.env
printf -- '-66\tPixel-Hotspot\tpsk\t2437\n-58\tHotel-Net\tpsk\t5200\n-63\tCafe-5G\tpsk\t5180\n' > $r/run/wifi-scan.txt
printf 'Hotel-Net\nCafe-5G\nPixel-Hotspot\nHeima-Net\n' > $r/run/wifi-saved.txt
printf 'g|Ferdanet|Virkt · 3 tæki tengd|5 GHz · rás 36\na|Ytra net|Pixel-Hotspot|Bluetooth: Tilbúin · Pixel\ng|Netöryggi|Rólegt|412 lokað · 48 klst\ng|Tengivakt|Í lagi · 14:22|VPN: af\n' > $r/run/tiles4.txt

sc wifi_list_15; r=$D/wifi_list_15   # 15 networks (paging)
{ i=0; for n in Hotel-Net Cafe-5G Lobby-Open Heima-Net Bokasafn-Gestir Flugstod-Free Strandbar Kaffihus-Mia Hostel-Wifi Taxi-Guest Gisting-Nord Verslun-5G Bakari-Net Skoli-Gestir Torg-Open; do
  sec=psk; case $n in Lobby-Open|Flugstod-Free|Torg-Open) sec=open;; esac; f=2437; [ $((i % 2)) = 0 ] && f=5200
  printf -- '-%d\t%s\t%s\t%d\n' $((55 + i * 2)) $n $sec $f; i=$((i + 1)); done; } > $r/run/wifi-scan.txt

sc update; printf 'sec|Öryggisuppfærsla 1.4.3 tilbúin\n' > $D/update/run/update-status.txt   # update strip
echo "fixtures: $(ls $D | tr '\n' ' ')"

#!/bin/sh
# Writes /run/hostapd-ap.conf for Ferdanet on the same channel as the uplink (one radio: same channel = full speed).
# 5 GHz non-DFS (36-48, 149-161): 802.11n 40 MHz (802.11ac 80 MHz if hostapd supports it). 165 (5825 MHz): 20 MHz only.
# 2.4 GHz: 802.11n 20 MHz.
# Prints the channel it chose. Usage: ap-conf.sh <uplink freq in MHz>
# 3 Dec: an uplink frequency Ferdanet cannot mirror (radar/DFS channels, 2484, 5845+ ...) used to get "channel 6" here, which
# is impossible on one radio (the AP and the uplink must share the channel). Now it prints 0 and leaves
# /run/hostapd-ap.conf untouched: the caller must not start hostapd (wifi-sta.sh: "ap-dfs-blocked", uplink only).
# No uplink at all (freq 0): AP alone on 2.4 GHz channel 6.
B=/bin/busybox
f=${1:-0}
case "$f" in ''|*[!0-9]*) f=0;; esac
OUT=/run/hostapd-ap.conf
# base settings (SSID, WPA2 passphrase) from the template, minus the radio lines
$B grep -vE '^(hw_mode|channel|ieee80211|ht_capab|vht_|wmm_enabled|country_code|ap_isolate)=' /etc/hostapd/hostapd-ap.conf > $OUT.tmp
# 29 Nov: devices on Ferdanet cannot reach each other when /etc/fn-isolate exists (switch on the Ferdanet page)
[ -f /etc/fn-isolate ] && echo ap_isolate=1 >> $OUT.tmp
# 30 Nov: WPA2/WPA3 mixed mode by default (tested with the owner's phone: SAE-capable hostapd + patched driver,
# PMF on, DHCP and internet fine). Older devices keep using WPA2 on the same network. /etc/fn-wpa2only (switch
# on the Ferdanet page) goes back to WPA2 only. Needs a hostapd built with SAE (/etc/hostapd/sae-ok).
if [ -f /etc/hostapd/sae-ok ] && [ ! -f /etc/fn-wpa2only ]; then
  $B sed -i 's/^wpa_key_mgmt=.*/wpa_key_mgmt=WPA-PSK SAE/' $OUT.tmp
  printf 'ieee80211w=1\nsae_pwe=2\n' >> $OUT.tmp
fi
echo "country_code=IS" >> $OUT.tmp
echo "ieee80211d=1" >> $OUT.tmp
echo "wmm_enabled=1" >> $OUT.tmp
echo "ieee80211n=1" >> $OUT.tmp
# 3 Dec: on the backup uplink (the phone's hotspot, /run/on-backup written by failover.sh) tell Windows that Ferdanet is
# metered, so it holds back big background downloads/updates: Microsoft "Network Cost Transfer" vendor IE
# (OUI 00:50:F2 type 0x11, cost level 2 = fixed/metered). Only Windows reads it; no Apple IE. hostapd puts vendor_elements into
# beacons and probe responses. The file is rebuilt at every AP (re)start (wifi-sta.sh, ap-restart.sh --fast), so the IE
# follows /run/on-backup as it is at that moment. An uplink switch that does not restart hostapd (wifi-net.sh same-channel fast path) would keep the old IE, so failover.sh
# (ap_follow) compares this file with /run/on-backup after every switch and runs ap-restart.sh --fast when they differ.
[ -f /run/on-backup ] && echo "vendor_elements=DD080050F21102000200" >> $OUT.tmp
ch=6
if [ "$f" -eq 0 ]; then
  printf 'hw_mode=g\nchannel=6\nht_capab=[SHORT-GI-20]\n' >> $OUT.tmp
elif [ "$f" -ge 2412 ] && [ "$f" -le 2472 ]; then
  ch=$(( (f - 2407) / 5 ))
  printf 'hw_mode=g\nchannel=%s\nht_capab=[SHORT-GI-20]\n' $ch >> $OUT.tmp
elif [ "$f" -eq 5825 ]; then
  # 3 Dec: channel 165, 20 MHz only (no HT40/VHT80 pair exists above 161). Iceland's regulatory.db rule covers 5725-5850 MHz.
  ch=165
  printf 'hw_mode=a\nchannel=165\nht_capab=[SHORT-GI-20]\n' >> $OUT.tmp
elif { [ "$f" -ge 5180 ] && [ "$f" -le 5240 ]; } || { [ "$f" -ge 5745 ] && [ "$f" -le 5805 ]; }; then
  ch=$(( (f - 5000) / 5 ))
  case $ch in 36|44|149|157) ht="[HT40+]";; *) ht="[HT40-]";; esac
  if [ $ch -le 48 ]; then seg=42; else seg=155; fi
  printf 'hw_mode=a\nchannel=%s\nht_capab=%s[SHORT-GI-20][SHORT-GI-40]\n' $ch "$ht" >> $OUT.tmp
  # 802.11ac (80 MHz) lines only once a hostapd built with CONFIG_IEEE80211AC has been tested on this
  # driver and /etc/hostapd/vht-ok exists. (`hostapd -h` does not say whether 11ac is compiled in.)
  # mainline (27 Nov): hostapd rebuilt with CONFIG_IEEE80211AC; on 3.18 still only with /etc/hostapd/vht-ok
  case "$(/bin/busybox uname -r)" in 3.*) vht=0;; *) vht=1;; esac
  if [ -f /etc/hostapd/vht-ok ] || [ $vht = 1 ]; then
    printf 'ieee80211ac=1\nvht_oper_chwidth=1\nvht_oper_centr_freq_seg0_idx=%s\nvht_capab=[SHORT-GI-80]\n' $seg >> $OUT.tmp
  fi
else
  # DFS or any other frequency Ferdanet cannot mirror: no AP config, the caller keeps the AP off
  rm -f $OUT.tmp
  echo 0
  exit 0
fi
$B chmod 600 $OUT.tmp
$B mv $OUT.tmp $OUT
echo $ch

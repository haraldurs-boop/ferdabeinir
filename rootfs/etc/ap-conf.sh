#!/bin/sh
# Writes /run/hostapd-ap.conf for Ferdanet on the same channel as the uplink (one radio: same channel = full speed).
# 5 GHz non-DFS (36-48, 149-161): 802.11n 40 MHz (802.11ac 80 MHz if hostapd supports it). 2.4 GHz: 802.11n 20 MHz. DFS uplink: AP falls back to 2.4 GHz ch 6.
# Prints the channel it chose. Usage: ap-conf.sh <uplink freq in MHz>
B=/bin/busybox
f=${1:-0}
OUT=/run/hostapd-ap.conf
# base settings (SSID, WPA2 passphrase) from the template, minus the radio lines
$B grep -vE '^(hw_mode|channel|ieee80211|ht_capab|vht_|wmm_enabled|country_code|ap_isolate)=' /etc/hostapd/hostapd-ap.conf > $OUT.tmp
# 29 Nov: devices on Ferdanet cannot reach each other when /etc/fn-isolate exists (switch on the Ferdanet page)
[ -f /etc/fn-isolate ] && echo ap_isolate=1 >> $OUT.tmp
echo "country_code=IS" >> $OUT.tmp
echo "ieee80211d=1" >> $OUT.tmp
echo "wmm_enabled=1" >> $OUT.tmp
echo "ieee80211n=1" >> $OUT.tmp
ch=6
if [ "$f" -ge 2412 ] && [ "$f" -le 2472 ]; then
  ch=$(( (f - 2407) / 5 ))
  printf 'hw_mode=g\nchannel=%s\nht_capab=[SHORT-GI-20]\n' $ch >> $OUT.tmp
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
  # DFS or unknown uplink channel: an AP may not start there without radar detection
  printf 'hw_mode=g\nchannel=6\nht_capab=[SHORT-GI-20]\n' >> $OUT.tmp
fi
$B chmod 600 $OUT.tmp
$B mv $OUT.tmp $OUT
echo $ch

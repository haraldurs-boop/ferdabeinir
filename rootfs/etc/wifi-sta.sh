#!/bin/sh
# Wi-Fi station bring-up: WCNSS firmware (triggered by opening /dev/wcnss_wlan),
# Prima wlan.ko, wpa_supplicant (WPA2-PSK), DHCP via udhcpc. Runs in background from init.
B=/bin/busybox
. /etc/hw.sh
export PATH=/bin:/sbin:/usr/sbin
# one bring-up at a time (28 Nov field trip: a second run 25 s after boot started hostapd while the first
# one's was up -> "Match already configured" -> the old fallback put Ferdanet on channel 6 while the
# uplink stayed on channel 1, and devices could not stay connected).
# 3 Dec: a run is "alive" when its PID exists and its command line really is wifi-sta.sh (a manual connect with a
# 150 s timeout + rollback + restart can take longer than the old 180 s age rule). Hard cap 10 min for a wedged run.
LOCK=/run/wifi-sta.pid
if [ -f $LOCK ]; then
  op=$($B cat $LOCK 2>/dev/null); age=$(( $($B date +%s) - $($B stat -c %Y $LOCK 2>/dev/null || echo 0) ))
  if [ -n "$op" ] && [ "$op" != "$$" ] && kill -0 "$op" 2>/dev/null && $B tr '\0' ' ' < /proc/$op/cmdline 2>/dev/null | $B grep -q 'wifi-sta\.sh' && [ "$age" -lt 600 ]; then echo "W0 wifi-sta already running ($op), not starting again" > /dev/kmsg; exit 0; fi
  # a stale lock: stop the old run, but only if the PID still is a wifi-sta.sh (PIDs get reused)
  [ -n "$op" ] && [ "$op" != "$$" ] && $B tr '\0' ' ' < /proc/$op/cmdline 2>/dev/null | $B grep -q 'wifi-sta\.sh' && kill "$op" 2>/dev/null
fi
echo $$ > $LOCK; trap 'rm -f $LOCK; /bin/sh /etc/progress.sh end wifi' EXIT
echo "W0 wifi-sta start" > /dev/kmsg
rm -f /run/ap-dfs-blocked   # 2 Dec: re-decided for every new uplink (below)
rm -f /run/ap-idle   # 26 Dec: a new bring-up starts Ferdanet again (apidle.sh lets it rest after 15 quiet min)
/bin/sh /etc/bssid-pin.sh unpin quiet   # 3 Dec: a BSSID pin never survives a new bring-up (bssid-pin.sh)
# 30 Nov: the screen shows the steps (only if nothing else, e.g. a connect, already owns the progress card)
pg() { /bin/sh /etc/progress.sh step wifi "$@"; }
/bin/sh /etc/progress.sh begin wifi 60 4 "Ræsi Wi-Fi"; pg 1 "Kveiki á Wi-Fi"
# black box (29 Nov): the field trip left no Wi-Fi logs to read afterwards, because each bring-up overwrites them.
# Keep each previous run in /var/log/wifi-history.log (storage.sh keeps it to the last 2000 lines). Local only.
{ for f in /var/log/wpa-5g.log /var/log/wpa.log /var/log/dhcp.log /var/log/hostapd.log; do
    [ -s $f ] && { echo "=== $($B date -u -r $f '+%d.%m %H:%M') ${f##*/}"; $B tail -n 60 $f; }
  done; } >> /var/log/wifi-history.log 2>/dev/null
rm -f /run/uplink-q.env /run/speedtest.txt   # quality numbers belong to the previous connection
$B mknod /dev/wcnss_wlan c 10 61 2>/dev/null
$B mknod /dev/wcnss_ctrl c 10 62 2>/dev/null
$B mkdir -p /run/wpa
# a new connection starts with a clean slate: captive mode is decided again for this network
[ -f /run/captive ] && /bin/sh /etc/captive.sh off quiet    # normal DNS and blocklist again
rm -f /run/portal-url.txt
# saved networks (names only) for the on-screen and web lists
$B sed -n 's/^[[:space:]]*ssid="\(.*\)"$/\1/p' /etc/wpa_supplicant/wpa_supplicant.conf > /run/wifi-saved.txt
$B sleep 5
# mainline AP test mode (27 Nov): /etc/aptest.flag -> /etc/aptest.sh instead of the normal bring-up
[ $KMAIN = 1 ] && [ -e /etc/aptest.flag ] && { : > /run/uplink-paused; exec /bin/sh /etc/aptest.sh; }
if [ $KMAIN = 0 ]; then
# opening the node triggers WCNSS (wcnss_node_open -> wcnss_trigger_config)
: < /dev/wcnss_wlan 2>/dev/null
n=0
until [ "$($B cat /sys/bus/msm_subsys/devices/subsys2/state 2>/dev/null)" = ONLINE ] || [ $n -ge 30 ]; do
  $B sleep 2; n=$((n+1))
done
echo "W1 wcnss state=$($B cat /sys/bus/msm_subsys/devices/subsys2/state 2>/dev/null) after ${n}x2s" > /dev/kmsg
$B sleep 3
fi
# optional firmware files (WCNSS_wlan_country_info.dat, WCNSS_wlan_ho_config, wlan_mac.bin) are absent;
# default firmware timeout is 60 s per missing file. 5 s: driver loads in ~5 s and continues without them.
echo 5 > /sys/class/firmware/timeout 2>/dev/null
if [ $KMAIN = 0 ]; then
# "Ný lota": a chosen MAC address for this session (/etc/wifi-mac, written by newsession.sh); the driver
# takes it at load (mac_override, our Prima patch). Locally administered unicast only.
MACOPT=""; WM=$($B cat /etc/wifi-mac 2>/dev/null)
case "$WM" in [0-9a-f][26ae]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]) MACOPT="mac_override=$WM";; esac
n=0
until [ -d /sys/class/net/wlan0 ] || [ $n -ge 3 ]; do
  # wlan.ko must match the running kernel's version string; the previous kernel's build is kept as a
  # fallback so Wi-Fi still works if an older boot image is flashed back (older builds have no
  # mac_override, so they are loaded without it)
  for m in /lib/modules/wlan.ko /lib/modules/wlan-*.ko; do
    [ -f "$m" ] || continue
    if [ -n "$MACOPT" ] && $B insmod "$m" $MACOPT 2>/dev/null; then echo "W2a loaded $m $MACOPT" > /dev/kmsg; break; fi
    $B insmod "$m" 2>/dev/null && { echo "W2a loaded $m" > /dev/kmsg; break; }
  done
  $B sleep 5; n=$((n+1))
done
else
# mainline: the wcnss remoteproc boots by itself and wcn36xx (in-tree, akbar patches) registers wlan0.
# Load order is explicit; firmware (wcnss.mdt, wlan/prima/WCNSS_qcom_wlan_nv.bin) is in /lib/firmware.
mload wcn36xx   # with cfg80211, mac80211 etc. (hw.sh)
# 90 s: on the first boot wlan0 appeared at 30 s, exactly when the old 30 s wait gave up (27 Nov)
n=0; until [ -d /sys/class/net/wlan0 ] || [ $n -ge 90 ]; do $B sleep 1; n=$((n+1)); done
echo "W1 wcn36xx: wlan0 after ${n}s" > /dev/kmsg
# "Ný lota": chosen MAC for this session (/etc/wifi-mac); mainline takes it with ip link, interface still down
WM=$($B cat /etc/wifi-mac 2>/dev/null)
case "$WM" in [0-9a-f][26ae]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]) $B ip link set wlan0 address $WM 2>/dev/null && echo "W2a wlan0 address $WM" > /dev/kmsg;; esac
fi
if [ ! -d /sys/class/net/wlan0 ]; then echo "W2 wlan0 missing, giving up" > /dev/kmsg; exit 1; fi
echo "W2 wlan0 present" > /dev/kmsg
# country Iceland (ETSI): without it every 5 GHz channel is passive-only and no AP can start there
/usr/sbin/iw reg set IS 2>/dev/null; $B sleep 1
$B ip link set wlan0 up
# 5 GHz first: Ferdanet follows the uplink channel, and on 5 GHz it is ~10x faster. Try only the
# non-DFS 5 GHz channels (where the AP may start) for 35 s, then fall back to every band.
# 29 Nov field test: a malformed line in the config (my quoting bug) stopped wpa_supplicant from starting at all,
# so no network worked. Check the config first; if wpa_supplicant rejects it, go back to the last config that
# connected (/etc/wpa_supplicant/last-good.conf, saved by wifi-net.sh and below) and say so.
C=/etc/wpa_supplicant/wpa_supplicant.conf; G=/etc/wpa_supplicant/last-good.conf
restore_good() {   # $1 why
  [ -s $G ] || return 1
  cp $C /etc/bak-allow/wpa.conf.rejected; cp $G $C; chmod 600 $C; $B fsync $C /etc/wpa_supplicant 2>/dev/null
  /bin/sh /etc/ev.sh "Wi-Fi: stillingaskráin var gölluð ($1), setti síðustu virku stillingar aftur"
}
/bin/sh /etc/wpa-check.sh $C >/dev/null || restore_good "wpa_supplicant getur ekki lesið hana"
# 29 Nov (review): one scan before wpa_supplicant starts (~5 s). If no saved network is on a non-DFS 5 GHz
# channel, the 35 s "5 GHz first" window is skipped: it only ever waited for nothing in such places.
no5=0
pg 2 "Leita að þekktum netum"
if [ ! -f /run/wifi-pick ]; then
  $B ip link set wlan0 up 2>/dev/null
  pre=$($B timeout 12 /usr/sbin/iw dev wlan0 scan 2>/dev/null | $B awk '/^BSS / {f = 0} /^[ \t]*freq:/ {f = int($2)} /^[ \t]*SSID: / {s = $0; sub(/^[ \t]*SSID: /, "", s); if (f == 5180 || f == 5200 || f == 5220 || f == 5240 || f == 5745 || f == 5765 || f == 5785 || f == 5805 || f == 5825) print s}' | while IFS= read -r x; do $B printf '%b\n' "$x"; done)
  saved5=0
  $B sed -n 's/^[[:space:]]*ssid="\(.*\)"$/\1/p' $C | while IFS= read -r x; do echo "$pre" | $B grep -qxF -e "$x" && echo y; done | $B grep -q y && saved5=1
  [ $saved5 = 0 ] && { no5=1; echo "W2p no saved network on 5 GHz in the pre-scan, all bands at once" > /dev/kmsg; }
fi
umask 077
$B awk 'BEGIN {print "disable_btm=1"} /^[ \t]*(freq_list|disable_btm)=/ {next} /^}/ {print " freq_list=5180 5200 5220 5240 5745 5765 5785 5805 5825"} {print}' /etc/wpa_supplicant/wpa_supplicant.conf > /run/wpa-5g.conf
umask 022
$B ps | $B grep -q "[w]pa_supplicant " || rm -f /run/wpa/wlan0    # stale socket from a killed instance
setsid /usr/sbin/wpa_supplicant -D nl80211 -i wlan0 -c /run/wpa-5g.conf -P /run/wpa.pid </dev/null >>/var/log/wpa-5g.log 2>&1 &
$B sleep 2
if ! $B ps | $B grep -q "[w]pa_supplicant " && $B grep -qi "failed to read or parse\|line [0-9]*:" /var/log/wpa-5g.log && restore_good "wpa_supplicant hafnaði henni"; then
  $B awk 'BEGIN {print "disable_btm=1"} /^[ \t]*(freq_list|disable_btm)=/ {next} /^}/ {print " freq_list=5180 5200 5220 5240 5745 5765 5785 5805 5825"} {print}' $C > /run/wpa-5g.conf
  setsid /usr/sbin/wpa_supplicant -D nl80211 -i wlan0 -c /run/wpa-5g.conf -P /run/wpa.pid </dev/null >>/var/log/wpa-5g.log 2>&1 &
fi
n=0
WIN=35; [ -f /run/band-retry ] && WIN=60    # the one retry after boot gets a longer window
# a network picked by hand on the screen: no 5 GHz window, or a saved 5 GHz network in range would
# win before the picked (maybe 2.4 GHz only) one is ever tried (24 Nov)
[ -f /run/wifi-pick ] && WIN=0
[ $no5 = 1 ] && WIN=0
until /usr/sbin/iw dev wlan0 link 2>/dev/null | $B grep -q "freq: 5" || [ $n -ge $WIN ]; do $B sleep 1; n=$((n+1)); done
if /usr/sbin/iw dev wlan0 link 2>/dev/null | $B grep -q "freq: 5"; then
  echo "W2b uplink on 5 GHz after ${n}s" > /dev/kmsg
else
  echo "W2b no 5 GHz network in ${n}s, trying all bands" > /dev/kmsg
  # -P writes no pid file unless daemonised, so find the 5 GHz-only instance by its config (24 Nov bug:
  # it was never killed, the all-band one refused to start on the busy control socket, no uplink anywhere)
  for p in $($B ps | $B awk '/[w]pa_supplicant .*wpa-5g/ {print $1}'); do kill $p 2>/dev/null; done
  n=0; while $B ps | $B grep -q "[w]pa_supplicant .*wpa-5g" && [ $n -lt 10 ]; do $B sleep 1; n=$((n+1)); done
  rm -f /run/wpa/wlan0
  # 2 Dec field trip (guest network): "all bands" let wpa_supplicant pick a radar (DFS) 5 GHz access point (ch 132).
  # Ferdanet may not transmit there, and the radio cannot run it on another channel at the same time, so
  # Ferdanet never came up and wifiwatch restarted Wi-Fi every 4-5 min for an hour (same AP every time).
  # 2 Dec: disable_btm=1 (a GLOBAL option in this wpa_supplicant, at the top of the file; inside a network
  # block it is an unknown field and kills Wi-Fi) refuses the hotel's 802.11v 'move to another AP' requests:
  # a move to another channel takes Ferdanet down (one radio, one channel). Tested with a dry-run parse.
  # All bands now means 2.4 GHz + non-DFS 5 GHz; a DFS-only network is the last resort (uplink without Ferdanet).
  NODFS="2412 2417 2422 2427 2432 2437 2442 2447 2452 2457 2462 2467 2472 5180 5200 5220 5240 5745 5765 5785 5805 5825"
  $B awk -v fl="$NODFS" 'BEGIN {print "disable_btm=1"} /^[ \t]*(freq_list|disable_btm)=/ {next} /^}/ {print " freq_list=" fl} {print}' /etc/wpa_supplicant/wpa_supplicant.conf > /run/wpa-nodfs.conf
  rm -f /run/ap-dfs-blocked
  setsid /usr/sbin/wpa_supplicant -D nl80211 -i wlan0 -c /run/wpa-nodfs.conf -P /run/wpa.pid </dev/null >>/var/log/wpa.log 2>&1 &
  # 3 Dec (owner: joining an open network outdoors was slow): 10 s, not 25 s; a visible non-DFS network joins in < 8 s
  n=0; until /usr/sbin/iw dev wlan0 link 2>/dev/null | $B grep -q "freq:" || [ $n -ge 10 ]; do $B sleep 1; n=$((n+1)); done
  if ! /usr/sbin/iw dev wlan0 link 2>/dev/null | $B grep -q "freq:"; then
    echo "W2c no network outside radar channels in ${n}s, allowing DFS (no Ferdanet there)" > /dev/kmsg
    for p in $($B ps | $B awk '/[w]pa_supplicant .*wpa-nodfs/ {print $1}'); do kill $p 2>/dev/null; done
    n=0; while $B ps | $B grep -q "[w]pa_supplicant .*wpa-nodfs" && [ $n -lt 10 ]; do $B sleep 1; n=$((n+1)); done
    rm -f /run/wpa/wlan0
    $B awk 'BEGIN {print "disable_btm=1"} /^[ \t]*disable_btm=/ {next} {print}' /etc/wpa_supplicant/wpa_supplicant.conf > /run/wpa-dfs.conf
    setsid /usr/sbin/wpa_supplicant -D nl80211 -i wlan0 -c /run/wpa-dfs.conf -P /run/wpa.pid </dev/null >>/var/log/wpa.log 2>&1 &
    $B sleep 10
  fi
fi
rm -f /run/wpa-5g.conf
pg 3 "Tengist og fæ vistfang"
$B udhcpc -i wlan0 -O 114 -s /usr/share/udhcpc/default.script -t 10 -T 3 -b -p /run/udhcpc.wlan0.pid </dev/null >>/var/log/dhcp.log 2>&1
echo "W3 wpa+dhcp started" > /dev/kmsg
# Login page check right after the lease, before devices join Ferdanet: if captive mode is already on
# when a phone connects, the phone's own connectivity check meets the login page and offers
# "Sign in to network" (25 Nov field test: mode came on ~2 min late, the phone had already given up
# on the Wi-Fi and used mobile data). keepalive.sh still checks every minute after this.
( n=0; until ip -4 addr show wlan0 2>/dev/null | $B grep -q "inet " || [ $n -ge 30 ]; do $B sleep 1; n=$((n + 1)); done
  $B sleep 2
  code=$($B wget -S -q -T 6 -O /dev/null http://cp.cloudflare.com/generate_204 2>&1 | $B awk '/HTTP\//{print $2; exit}')
  case "$code" in 204|"") ;; *) echo "W5 login page at connect (HTTP $code)" > /dev/kmsg; /bin/sh /etc/captive.sh portal early ;; esac
) </dev/null >/dev/null 2>&1 &
# one-shot clock sync once DHCP is up (no RTC on this board); IP of a public NTP server avoids DNS
( $B sleep 15; /bin/sh /etc/clock.sh sync ) </dev/null >/dev/null 2>&1 &   # NTP, else web servers' Date (clock.sh)

# AP "Ferdanet" on the same radio; channel must follow the STA link (concurrent operation)
n=0
until /usr/sbin/iw dev wlan0 link 2>/dev/null | grep -q freq || [ $n -ge 30 ]; do $B sleep 2; n=$((n+1)); done
f=$(/usr/sbin/iw dev wlan0 link 2>/dev/null | $B awk '/freq/{print int($2)}')
ch=$(/bin/sh /etc/ap-conf.sh "${f:-0}")
PHY=$($B cat /sys/class/net/wlan0/phy80211/name 2>/dev/null); PHY=${PHY:-phy0}   # phy1, phy2... after a driver reload
/usr/sbin/iw phy $PHY interface add ap0 type __ap 2>/dev/null
if [ $KMAIN = 1 ]; then
  # mainline: ap0 gets its own locally administered address = wlan0's last byte + 2 (Bluetooth uses +1)
  m=$($B cat /sys/class/net/wlan0/address 2>/dev/null)
  if [ -n "$m" ]; then
    l=$(printf "%d" 0x${m##*:}); l=$(( (l + 2) % 256 )); f=$(printf "%d" 0x${m%%:*}); f=$(( f | 2 ))
    $B ip link set ap0 address $(printf "%02x:%s:%02x" $f "$(echo "${m#*:}" | $B cut -d: -f1-4)" $l) 2>/dev/null
  fi
fi
$B ip link set ap0 up
rm -f /run/dot-status   # a result from the previous network must not count here (dnsvakt)
ip link set wlan0 mtu 1500 2>/dev/null   # a lower packet size from Greina belongs to the previous network
# 29 Nov: Ferdanet's address range must differ from the uplink's. Older Android hotspots and some hotels
# hand out 192.168.43.x too; then both networks claim the same addresses and nothing gets through.
# In that case Ferdanet uses 10.43.43.x for as long as this uplink lasts. /run/fn-prefix = what is in use.
# v2 (8 Dec): any overlap with the uplink's CIDR (also /16 or bigger), candidates 192.168.43 -> 192.168.143 ->
# 172.27.43 -> 10.143.43 (fb/subnet.sh); later DHCP leases are checked again by the udhcpc hook.
wcidr=$(ip -4 addr show wlan0 2>/dev/null | $B awk '/inet /{print $2; exit}')
wip=${wcidr%/*}
FN=$(/bin/sh /etc/fb/subnet.sh pick "$wcidr"); [ -n "$FN" ] || FN=192.168.43
[ "$FN" != 192.168.43 ] && { /bin/sh /etc/autonote.sh "Ytra netið notar sama vistfangasvið og Ferdanet: Ferdanet notar $FN.x á meðan"
  /bin/sh /etc/fb/incident.sh raise NET_SUBNET_COLLISION "Ytra net $wcidr skarast við Ferdanet; fært á $FN.0/24" "uplink=$wcidr" >/dev/null 2>&1; }
echo $FN > /run/fn-prefix
/usr/sbin/iptables -F loopblock 2>/dev/null; rm -f /run/loopblock.ips   # loop blocks belong to the previous uplink
# is the uplink a phone's hotspot? (randomised, locally administered BSSID like modern phones, iPhone's 172.20.10.x,
# or the chosen backup network). Used for the "loop" hint: that phone must not also join Ferdanet.
rm -f /run/uplink-hotspot
bss=$(/usr/sbin/iw dev wlan0 link 2>/dev/null | $B awk '/^Connected to/ {print $3}')
b1=$(printf '%d' "0x${bss%%:*}" 2>/dev/null)
case "$wip" in 172.20.10.*) : > /run/uplink-hotspot;; esac
[ -n "$b1" ] && [ $((b1 & 2)) -ne 0 ] && : > /run/uplink-hotspot
[ -s /etc/backup-ssid ] && [ "$($B cat /etc/backup-ssid)" = "$($B head -n 1 /run/uplink-ssid 2>/dev/null)" ] && : > /run/uplink-hotspot
$B ip addr flush dev ap0 2>/dev/null
$B ip addr add $FN.1/24 dev ap0
# DHCP for Ferdanet by dnsmasq (29 Nov, replaces udhcpd): range and options for the current address range;
# on a phone hotspot uplink, devices are told the network is metered (Android: no big background downloads)
mkdir -p /run/dnsmasq.d
{ echo "dhcp-range=$FN.100,$FN.150,255.255.255.0,12h"; echo "dhcp-option=3,$FN.1"; echo "dhcp-option=6,$FN.1"
  echo "domain=ferdanet"; echo "local=/ferdanet/"
  [ -f /run/uplink-hotspot ] && echo "dhcp-option-force=43,ANDROID_METERED"; } > /run/dnsmasq.d/dhcp.conf.new
dhcp_changed=0; $B cmp -s /run/dnsmasq.d/dhcp.conf.new /run/dnsmasq.d/dhcp.conf || dhcp_changed=1
$B mv /run/dnsmasq.d/dhcp.conf.new /run/dnsmasq.d/dhcp.conf
# every DNS query from Ferdanet goes to our dnsmasq (also from devices that ask 8.8.8.8 themselves)
/usr/sbin/iptables -t nat -N fndns 2>/dev/null
/usr/sbin/iptables -t nat -C PREROUTING -i ap0 -j fndns 2>/dev/null || /usr/sbin/iptables -t nat -I PREROUTING -i ap0 -j fndns
/usr/sbin/iptables -t nat -F fndns
for pr in udp tcp; do /usr/sbin/iptables -t nat -A fndns -p $pr --dport 53 ! -d $FN.1 -j DNAT --to-destination $FN.1:53; done
echo 1 > /proc/sys/net/ipv4/ip_forward
/usr/sbin/iptables -t nat -C POSTROUTING -o wlan0 -j MASQUERADE 2>/dev/null || /usr/sbin/iptables -t nat -A POSTROUTING -o wlan0 -j MASQUERADE
/usr/sbin/iptables -C FORWARD -i ap0 -o wlan0 -j ACCEPT 2>/dev/null || /usr/sbin/iptables -A FORWARD -i ap0 -o wlan0 -j ACCEPT
/bin/sh /etc/vpnguard.sh apply   # strict VPN switch stays first in FORWARD
/bin/sh /etc/fb/fw.sh apply      # v2: generic MSS clamp + tunnel-bypass rules for THIS uplink/range
/usr/sbin/iptables -C FORWARD -i wlan0 -o ap0 -m state --state RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || /usr/sbin/iptables -A FORWARD -i wlan0 -o ap0 -m state --state RELATED,ESTABLISHED -j ACCEPT
stop_hostapd() {   # and wait until it is really gone (its nl80211 registrations go with it)
  for p in $($B ps | $B awk '/[h]ostapd /{print $1}'); do kill $p 2>/dev/null; done
  n=0; while $B ps | $B grep -q "[h]ostapd " && [ $n -lt 10 ]; do $B sleep 1; n=$((n + 1)); done
  for p in $($B ps | $B awk '/[h]ostapd /{print $1}'); do kill -9 $p 2>/dev/null; done; $B sleep 1
}
pg 4 "Ræsi Ferdanet"
stop_hostapd
if [ "${f:-0}" -ge 5250 ] && [ "${f:-0}" -le 5730 ]; then
  # uplink on a radar (DFS) channel: Ferdanet cannot run (see above); say so once and let wifiwatch leave it
  : > /run/ap-dfs-blocked; : >/var/log/hostapd.log
  echo "W4 uplink on DFS ($f MHz): no Ferdanet" > /dev/kmsg
  /bin/sh /etc/ev.sh "Ytra netið er aðeins á radarrás ($f MHz): Ferdanet getur ekki verið í loftinu á meðan."
  # v2: same network on a non-DFS channel -> rejoin there; else the backup network; else uplink only (fb/dfs.sh)
  ( $B sleep 5; /bin/sh /etc/fb/dfs.sh act "$f" "$($B head -n 1 /run/uplink-ssid 2>/dev/null)" ) </dev/null >/dev/null 2>&1 &
elif [ "$ch" = 0 ]; then
  # 3 Dec: some other frequency ap-conf.sh cannot mirror (2484, 5845+ ...): same uplink-only path, never a wrong channel
  : > /run/ap-dfs-blocked; : >/var/log/hostapd.log
  echo "W4 uplink on $f MHz: no Ferdanet channel for it" > /dev/kmsg
  /bin/sh /etc/ev.sh "Ytra netið er á tíðni ($f MHz) þar sem Ferdanet getur ekki starfað: Ferdanet er ekki í loftinu á meðan. Veldu annað net ef hægt er."
else
setsid /usr/sbin/hostapd /run/hostapd-ap.conf </dev/null >/var/log/hostapd.log 2>&1 &
$B sleep 8
# safety: if the AP did not come up, do not restart hostapd here (on mainline that leaves a stale BSS in the
# firmware and devices get no broadcast): leave it to wifiwatch, which restarts the whole Wi-Fi
if ! $B grep -q "AP-ENABLED" /var/log/hostapd.log; then
  $B cp /var/log/hostapd.log /var/log/hostapd-failed.log
  echo "W4 AP failed on ch $ch; wifiwatch will restart Wi-Fi" > /dev/kmsg
  /bin/sh /etc/ev.sh "Ferdanet fór ekki í loftið (rás $ch), Wi-Fi-vaktin endurræsir Wi-Fi"
fi
fi
for p in $($B pidof udhcpd); do kill $p 2>/dev/null; done   # udhcpd is retired (dnsmasq does DHCP)
: >> /var/lib/misc/dnsmasq.leases
[ $dhcp_changed = 1 ] && for p in $($B pidof dnsmasq); do kill $p 2>/dev/null; done   # new range/options: restart below
# ad-block counter must hold the log FIFO open before dnsmasq starts
$B ps | $B grep -q "[a]dcount.sh" || { setsid /bin/sh /etc/adcount.sh </dev/null >>/var/log/adcount.log 2>&1 & $B sleep 1; }
[ -s /run/dns-servers.conf ] || printf 'server=1.1.1.1\nserver=8.8.8.8\n' > /run/dns-servers.conf   # dnsvakt.sh keeps it
if [ -f /run/captive ]; then DC=/run/dnsmasq-captive.conf; else DC=/etc/dnsmasq-ap.conf; fi
n=0; while $B pidof dnsmasq >/dev/null && [ $dhcp_changed = 1 ] && [ $n -lt 5 ]; do $B sleep 1; n=$((n + 1)); done
# 30 Nov: a new uplink starts with an empty DNS cache (answers from the last network, or its login page, are wrong here)
if $B pidof dnsmasq >/dev/null; then p=$($B cat /run/dnsmasq.pid 2>/dev/null); [ -n "$p" ] && kill -HUP "$p" 2>/dev/null
else $B date +%s > /run/dnsmasq-start; setsid /usr/sbin/dnsmasq -k -C $DC $(/bin/sh /etc/adblock-strong.sh args $DC) </dev/null >>/var/log/dnsmasq.log 2>&1 & fi   # /run/dnsmasq-start: wifiwatch gives it 60 s to load the lists
# power save off: in STA+AP mode it cut client throughput from ~97 to ~5 Mbit/s (measured 23 Nov)
/usr/sbin/iw dev wlan0 set power_save off 2>/dev/null; /usr/sbin/iw dev ap0 set power_save off 2>/dev/null
echo "W4 ap0 Ferdanet channel $ch" > /dev/kmsg
if [ "$ch" -ge 36 ] 2>/dev/null; then band="5 GHz, rás $ch"; else band="2,4 GHz, rás $ch"; fi
up=$($B printf "%b" "$(/usr/sbin/iw dev wlan0 link 2>/dev/null | $B sed -n "s/^[[:space:]]*SSID: //p")")
echo "$up" > /run/uplink-ssid
# 3 Dec (field test): two saved open portal networks at one site with the same priority; each time the portal
# dropped the unauthenticated client, wpa_supplicant picked the OTHER network (6 Wi-Fi restarts, login restarted
# each time). Prefer the network we are on in the running wpa_supplicant only (not saved): after a drop it comes
# back to the same SSID if it is still there.
if [ -n "$up" ]; then
  nid=$(/usr/sbin/wpa_cli -p /run/wpa -i wlan0 status 2>/dev/null | $B sed -n 's/^id=//p')
  [ -n "$nid" ] && /usr/sbin/wpa_cli -p /run/wpa -i wlan0 set_network "$nid" priority 50 >/dev/null 2>&1
fi
[ -n "$up" ] && cp -p /etc/wpa_supplicant/wpa_supplicant.conf /etc/wpa_supplicant/last-good.conf && $B fsync /etc/wpa_supplicant/last-good.conf   # 3 Dec: fsync (sync is only every 10 min now); connected: known good    # wifiwatch.sh: notices if wpa_supplicant later moves to another network
: > /run/probe-now               # keepalive: check the new network within 5 s
( /bin/sh /etc/recipe.sh apply ) </dev/null >/dev/null 2>&1 &   # what this network needed last time
/bin/sh /etc/fn-ctl.sh apply 2>/dev/null   # devices the owner has paused stay paused
[ -x /etc/qos.sh ] && /bin/sh /etc/qos.sh apply 2>/dev/null   # the new ap0 needs its CAKE queue again (28 Nov)
# 2 Dec: only claim "uppi" when hostapd really reported AP-ENABLED (it used to say so after a failure too)
if $B grep -q "AP-ENABLED" /var/log/hostapd.log; then
  if [ -n "$up" ]; then /bin/sh /etc/ev.sh "Ferdanet uppi ($band), tengt við $(/bin/sh /etc/fall.sh acc "$up")"; elif [ ! -f /run/wifiwatch-retry ]; then /bin/sh /etc/ev.sh "Ferdanet uppi ($band), ekkert net tengt"; fi
  ( /bin/sh /etc/bssid-pin.sh pin ) </dev/null >/dev/null 2>&1 &   # 3 Dec: only does anything if /etc/bssid-pin exists
fi
# second chance for 5 GHz: if we ended on 2.4 GHz but the same network is seen on a usable
# non-DFS 5 GHz channel with a decent signal, retry once (per boot) after 2 minutes.
# 3 Dec: only with a strong 5 GHz signal (-68 dBm or better), never while a login page is pending, and only when
# Ferdanet is quiet (no clients, or ap0 rx+tx under 50 KB/s over 30 s): the retry drops Ferdanet for about a minute.
# Otherwise it is skipped (the next bring-up gets another chance).
rm -f /run/band-retry
if [ "$ch" -lt 36 ] && [ "$ch" -gt 0 ] 2>/dev/null && [ ! -f /run/band-retried ]; then
  (
    $B sleep 120
    [ -f /run/flight ] && exit 0
    [ -f /run/captive ] && exit 0
    case "$($B cat /run/netstate.txt 2>/dev/null)" in portal\|*) exit 0;; esac
    cur=$(/usr/sbin/iw dev wlan0 link 2>/dev/null | $B sed -n 's/^[[:space:]]*SSID: //p')
    [ -z "$cur" ] && exit 0
    /usr/sbin/iw dev wlan0 scan dump 2>/dev/null | $B awk -v want="$cur" '
      /^BSS/ {f=0; s=-100} /freq:/ {f=int($2)} /signal:/ {s=int($2)}
      /^[[:space:]]*SSID: / {sub(/^[[:space:]]*SSID: /, ""); if ($0 == want && ((f >= 5180 && f <= 5240) || (f >= 5745 && f <= 5825)) && s >= -68) ok=1}
      END {exit ok ? 0 : 1}' || exit 0
    # Ferdanet traffic: skip unless there are no clients or less than 50 KB/s (1.5 MB in 30 s) goes through ap0
    if [ "$(/usr/sbin/iw dev ap0 station dump 2>/dev/null | $B grep -c '^Station')" -gt 0 ]; then
      t0=$(( $($B cat /sys/class/net/ap0/statistics/rx_bytes 2>/dev/null || echo 0) + $($B cat /sys/class/net/ap0/statistics/tx_bytes 2>/dev/null || echo 0) ))
      $B sleep 30
      t1=$(( $($B cat /sys/class/net/ap0/statistics/rx_bytes 2>/dev/null || echo 0) + $($B cat /sys/class/net/ap0/statistics/tx_bytes 2>/dev/null || echo 0) ))
      if [ $((t1 - t0)) -ge 1536000 ]; then echo "W2b 5 GHz second chance skipped: Ferdanet busy" > /dev/kmsg; exit 0; fi
      [ -f /run/flight ] && exit 0
      [ -f /run/captive ] && exit 0
    fi
    : > /run/band-retried; : > /run/band-retry
    /bin/sh /etc/ev.sh "Ferðabeinir: netið sést líka á 5 GHz, reyni aftur þar (Ferdanet dettur út í um mínútu)"
    /bin/sh /etc/flight.sh on quiet; $B sleep 3; /bin/sh /etc/flight.sh off quiet
  ) </dev/null >/dev/null 2>&1 &
fi
exit 0

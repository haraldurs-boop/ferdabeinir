#!/bin/sh
# Uplink on a radar (DFS) channel (v2, 8 Dec). One radio: Ferdanet must share the uplink's channel and may not
# transmit as an access point on DFS channels, so with a DFS-only uplink Ferdanet is down. Decision, in order:
#   1. the SAME network is seen on a non-DFS channel (2.4 GHz, 5180-5240, 5745-5825; last 3 min of scans):
#      rejoin it with the DFS channels excluded (wpa freq_list), Ferdanet then comes up on that channel
#   2. else the owner's backup network (/etc/backup-ssid) is in range: switch to it (as failover.sh does;
#      the 20 GB roaming cap and the data saver apply there)
#   3. else: uplink only (as before), say so on the screen; incident NET_AP_DFS either way
# Without any uplink Ferdanet already runs alone on 2.4 GHz channel 6 (ap-conf.sh).
#   dfs.sh plan FREQ SSID      print: ok | rejoin-nondfs FREQ | backup SSID | uplink-only   (pure; tests)
#   dfs.sh act FREQ SSID       carry out the plan (called by wifi-sta.sh when the AP is blocked)
. ${FB_LIB:-/etc/fb/lib.sh}
E=${FB_SCRIPTS:-/etc}
NODFS="2412 2417 2422 2427 2432 2437 2442 2447 2452 2457 2462 2467 2472 5180 5200 5220 5240 5745 5765 5785 5805 5825"
is_dfs() { [ "$1" -ge 5250 ] 2>/dev/null && [ "$1" -le 5730 ]; }
# scan file SSIDs are \xNN-encoded (wifi-net.sh); decode in awk (dash's printf has no \x; nothing is evaluated)
dec() { printf '%s\n' "$1" | awk '{ s = $0; o = ""; h = "0123456789abcdef"
  while (match(s, /\\x[0-9a-fA-F][0-9a-fA-F]/)) {
    o = o substr(s, 1, RSTART - 1); c = tolower(substr(s, RSTART + 2, 2))
    o = o sprintf("%c", (index(h, substr(c, 1, 1)) - 1) * 16 + index(h, substr(c, 2, 1)) - 1); s = substr(s, RSTART + 4) }
  printf "%s", o s }'; }
plan() {
  f=$1; ss=$2
  is_dfs "$f" || { echo ok; return; }
  # same SSID on a non-DFS frequency? (strongest first in the file)
  while IFS='	' read -r sig enc sec t fr; do
    [ -n "$fr" ] || continue
    [ "$(dec "$enc")" = "$ss" ] || continue
    is_dfs "$fr" && continue
    case " $NODFS " in *" $fr "*) echo "rejoin-nondfs $fr"; return;; esac
  done < $FB_RUN/wifi-scan.all
  bk=$(head -n 1 $FB_ETC/backup-ssid 2>/dev/null)
  if [ -n "$bk" ] && [ "$bk" != "$ss" ]; then
    while IFS='	' read -r sig enc sec t fr; do
      [ "$(dec "$enc")" = "$bk" ] && { echo "backup $bk"; return; }
    done < $FB_RUN/wifi-scan.all
  fi
  echo uplink-only
}
case "$1" in
  plan) plan "$2" "$3" ;;
  act)
    p=$(plan "$2" "$3"); fb_log "dfs: uplink $3 on $2 MHz -> $p"
    case "$p" in
      ok) exit 0 ;;
      rejoin-nondfs*)
        nf=${p#rejoin-nondfs }
        id=$(wpa_cli -p $FB_RUN/wpa -i wlan0 status 2>/dev/null | sed -n 's/^id=//p')
        fl=$(echo $NODFS)
        [ -n "$id" ] && wpa_cli -p $FB_RUN/wpa -i wlan0 set_network "$id" freq_list "$fl" >/dev/null 2>&1
        wpa_cli -p $FB_RUN/wpa -i wlan0 reassociate >/dev/null 2>&1
        /bin/sh $E/autonote.sh "Ytra netið var á radarrás: tengist sama neti á rás sem Ferdanet getur notað ($nf MHz)" 2>/dev/null
        act="sama net á $nf MHz" ;;
      backup*)
        bk=${p#backup }
        echo "$($B date +%s) $3" > $FB_RUN/on-backup   # wallclock-ok: failover.sh format ("epoch ssid"), not a timer here
        printf '%s' "$bk" > $FB_RUN/wifi-req.ssid; : > $FB_RUN/wifi-req.psk
        /bin/sh $E/autonote.sh "Ytra netið er aðeins á radarrás: skipti yfir á varanetið svo Ferdanet komist í loftið" 2>/dev/null
        /bin/sh $E/wifi-net.sh connect
        act="varanet" ;;
      *) /bin/sh $E/autonote.sh "Ytra netið er aðeins á radarrás: Ferdanet getur ekki verið í loftinu. Veldu annað net" 2>/dev/null
         act="ekkert (aðeins ytra net)" ;;
    esac
    /bin/sh $E/fb/incident.sh raise NET_AP_DFS "Ytra net á radarrás ($2 MHz); úrræði: $act" "freq=$2" >/dev/null 2>&1 ;;
  *) echo "usage: dfs.sh plan|act FREQ SSID" >&2; exit 2 ;;
esac
exit 0

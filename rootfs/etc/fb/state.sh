#!/bin/sh
# ONE answer to "are we connected?" (8 Dec, UI audit + Neon review). Before this, the screen, the web UI and the
# scripts each had their own test (wlan0 has an IP / a default route exists / $R/uplink-ssid exists / iw link /
# the last probe), so two parts of the screen could disagree ("green light" next to "ekki tengt ytra neti").
#
# This loop is the ONLY writer of $OUT (KEY=value lines, atomic mv). Readers (fbtext, webvakt,
# scripts) use only this file and treat it as UNKNOWN when TS_MONO is more than 30 s old.
#
# UP (connection lifecycle, mutually exclusive):
#   FLIGHT       owner's airplane mode                  RESTARTING  the router's own Wi-Fi restart
#   PAUSED       owner disconnected the uplink          NO_LINK     not associated to any network
#   ASSOCIATING  joining a network (or a short roam)    NO_IP       associated, no address yet (DHCP)
#   CHECKING     address on a new link, first probe not in yet
#   PORTAL       a login page answers instead of the internet
#   NO_INTERNET  connected, the internet does not answer
#   OK           internet works
# Modifiers (never separate states): UP_IF (wlan0|bnep0), UP_BACKUP (1 = on the backup network), UP_SSID,
#   UP_QUAL (ping ms / loss from pingtest), CAPTIVE (login mode on), VPN, DNS, AP (Ferdanet on air), CLIENT_NET_OK
#   (1 = devices on Ferdanet can use the internet: UP=OK, Ferdanet on air, local DNS running).
#   PROBE_AGE = seconds since keepalive's last probe; PROBE_STALE=1 above 150 s (keepalive hung: OK is not trusted).
#
# Rules (Neon):
#   - no "iw" calls here (wcn36xx can hang in them): link = /sys/class/net/wlan0/operstate, address = ip addr
#   - monotonic time (/proc/uptime) for everything; the wall clock jumps behind portals
#   - link lost: ASSOCIATING for a 4 s grace (roaming between hotel access points), then NO_LINK
#   - a new link (other SSID or address) shows CHECKING until a probe NEWER than the link arrives (max 20 s)
#   - probe-based states come from keepalive's confirmed state ($R/netstate.txt: two bad probes in a row,
#     one good one) so there is one hysteresis, not two
#   - wake: every 5 s with the screen on, 20 s with it off, at once when $R/state-now appears
#   - external commands are cheap and bounded (timeout 2)
# Transitions are logged to /var/log/state.log (shadow-mode comparison while the UI still has its old tests).
# v2 (8 Dec): also writes $R/fb/state.json (the brief's contract, see IMPLEMENTATION_NOTES.md), through
# lib.sh so tests run it with FB_PREFIX + mock commands. FB_STATE_ONCE=1: one round, then exit (tests).
[ -z "$PATH" ] && export PATH=/bin:/sbin:/usr/sbin
. ${FB_LIB:-/etc/fb/lib.sh}
OUT=$FB_STATE_ENV; R=$FB_RUN; S=$FB_PREFIX/sys/class/net
seq=0; prev=""; key0=""; gen_t=0; down_t=0; linked=0; up0=""; since_mono=""
mono() { fb_mono; }
rd() { [ -r "$1" ] && head -n 1 "$1" 2>/dev/null; }
# 9 Dec (fork diet: this loop made ~950 processes a minute): first line of a file into a variable with the shell's own
# read (no subshell, no head). rdv VAR FILE
rdv() { _v=""; [ -r "$2" ] && { IFS= read -r _v < "$2" || :; }; eval "$1=\$_v"; }
has_ip() { ${FB_TIMEOUT:-$B timeout} 2 ip -4 addr show dev "$1" 2>/dev/null | awk '/inet /{split($2, a, "/"); print a[1]; exit}'; }
is_running() { $B pidof "$1" >/dev/null 2>&1; }
js() { fb_json_str "$1"; }
# single writer (Neon 8 Dec, after a pre-v2 copy ran beside this one): hold an exclusive lock for the process lifetime;
# a second instance exits at once. state.sh starts no background children, so only this process holds the lock.
exec 8>"$FB_DIR/state-writer.lock"
$B flock -n 8 || { echo "state.sh: another writer holds $FB_DIR/state-writer.lock" >&2; exit 0; }
# a FIFO nobody writes to: "read -t 1 <> fifo" waits 1 s inside the shell (busybox sleep would be a new process each second)
WF=$FB_DIR/state-wait.fifo; [ -p $WF ] || { rm -f $WF; $B mkfifo $WF 2>/dev/null; }
json_t=-999
while :; do
  read -r now _ < $FB_UPTIME; now=${now%.*}
  rdv ss $R/uplink-ssid; ifc=wlan0; bk=0
  [ -f $R/on-backup ] && bk=1
  if [ -d $S/bnep0 ] && [ -n "$(has_ip bnep0)" ]; then ifc=bnep0; bk=1; fi
  rdv op $S/wlan0/operstate
  [ $ifc = bnep0 ] && op=up
  ip4=""; [ "$op" = up ] && ip4=$(has_ip $ifc)
  rdv ws $R/wifi-state.txt
  reason=""
  if [ -f $R/flight-internal ] && [ -f $R/flight ]; then up=RESTARTING
  elif [ -f $R/flight ]; then up=FLIGHT
  elif [ -f $R/uplink-paused ]; then up=PAUSED
  elif [ "${ws#busy}" != "$ws" ]; then up=ASSOCIATING; reason=${ws#*|}; [ "$reason" = "$ws" ] && reason=""; reason=${reason%%|*}
  elif [ "$op" != up ]; then
    if [ $linked = 1 ]; then down_t=$now; linked=0; fi
    if [ $down_t -gt 0 ] && [ $((now - down_t)) -lt 4 ]; then up=ASSOCIATING; else up=NO_LINK; fi
  elif [ -z "$ip4" ]; then
    linked=1; up=NO_IP
  else
    linked=1
    key="$ss|$ip4"; [ "$key" != "$key0" ] && { key0=$key; gen_t=$now; }
    pmono=""; [ -r $R/netsample.txt ] && IFS='|' read -r _sq _ep pst pmono < $R/netsample.txt
    cur=""; [ -r $R/netstate.txt ] && IFS='|' read -r cur since det < $R/netstate.txt
    if [ "${pmono:-0}" -lt "$gen_t" ] && [ $((now - gen_t)) -lt 20 ]; then up=CHECKING
    else
      case "$cur" in
        ok) up=OK;; portal) up=PORTAL; reason=$det;; noinet) up=NO_INTERNET; reason=$det;;
        nolink) up=NO_INTERNET; reason=$det;;   # associated with an address: "not linked" is not true here
        restart) up=RESTARTING;; flight) up=FLIGHT;; paused) up=PAUSED;;
        *) up=CHECKING;;
      esac
    fi
  fi
  pmono=""; [ -r $R/netsample.txt ] && IFS='|' read -r _sq _ep _pst pmono < $R/netsample.txt
  page=$(( now - ${pmono:-0} )); pst=0; [ $page -gt 150 ] && pst=1
  [ $up = OK ] && [ $pst = 1 ] && { up=CHECKING; reason="vaktin hefur ekki prófað í $page s"; }
  rdv aop $S/ap0/operstate; ap=0; [ "$aop" = up ] && is_running hostapd && ap=1
  rdv dns $R/dns-mode; [ -f $R/captive ] && dns=captive
  [ "$dns" = net ] && dns=dhcp_fallback   # v2 name (dnsvakt.sh writes "net")
  rdv vl $R/vpn-status.txt; vpn=${vl%%|*}
  q=""; if [ -r $R/uplink-q.env ]; then qp=""; ql=""
    while IFS='=' read -r k v; do case "$k" in PING_MS) qp=$v;; LOSS_PCT) ql=$v;; esac; done < $R/uplink-q.env
    [ -n "$qp" ] && q="${qp}ms/${ql}%"; fi
  cno=0; [ $up = OK ] && [ $ap = 1 ] && is_running dnsmasq && cno=1
  cap=0; [ -f $R/captive ] && cap=1
  rdv purl $R/portal-url.txt
  body="UP=$up
UP_REASON=$reason
UP_IF=$ifc
UP_SSID=$ss
UP_IP=$ip4
UP_BACKUP=$bk
UP_QUAL=$q
CAPTIVE=$cap
PORTAL_URL=$purl
VPN=$vpn
DNS=$dns
AP=$ap
CLIENT_NET_OK=$cno
PROBE_STALE=$pst"
  if [ "$up" != "$up0" ]; then
    echo "$($B date -u '+%d.%m %H:%M:%S') $now ${up0:-start} -> $up ${reason:+($reason)} if=$ifc ap=$ap ok=$cno" >> $FB_LOG/state.log
    up0=$up; since_mono=$now
  fi
  changed=0; [ "$body" != "$prev" ] && { seq=$((seq + 1)); prev=$body; changed=1; }
  # written every round (readers check TS_MONO): printf into the temp file is the shell's own, only mv is a process
  printf '%s\nSEQ=%s\nTS_MONO=%s\nSINCE_MONO=%s\nPROBE_AGE=%s\n' "$body" "$seq" "$now" "${since_mono:-$now}" "$page" > $OUT.tmp.$$ && mv -f $OUT.tmp.$$ $OUT
  # the brief's coarse state (IMPLEMENTATION_NOTES.md table): on a change, else every 30 s (the JSON escaping costs processes)
  if [ $changed = 1 ] || [ $((now - json_t)) -ge 30 ] || [ "${FB_STATE_ONCE:-0}" = 1 ]; then
  json_t=$now
  vpnon=0; case "$vpn" in on|direct|relay) vpnon=1;; esac
  case "$up" in
    NO_LINK|PAUSED|FLIGHT) st=OFFLINE;;
    ASSOCIATING|NO_IP|CHECKING) st=CONNECTING;;
    PORTAL) st=CAPTIVE_PORTAL;;
    RESTARTING) st=RECOVERING;;
    NO_INTERNET) st=DEGRADED;;
    OK) if [ "$dns" = dhcp_fallback ]; then st=DNS_BLOCKED; elif [ $vpnon = 1 ]; then st=ONLINE_VPN; else st=ONLINE_DIRECT; fi;;
    *) st=INIT;;
  esac
  [ $seq -le 1 ] && [ "$up" = CHECKING ] && [ $now -lt 60 ] && st=INIT
  health=ok; [ $pst = 1 ] && health=probe_stale; [ $up = OK ] && [ $ap = 0 ] && [ ! -e $R/ap-idle ] && health=ap_down
  le=$(tail -n 1 $FB_LOG/fb.log 2>/dev/null | cut -c1-160)
  cat <<J | fb_write_atomic $FB_STATE_JSON
{"state":"$st","detail":"$up","reason":"$(js "$reason")","since_uptime_s":${since_mono:-$now},"updated_uptime_s":$now,"seq":$seq,
"wlan0":{"if":"$ifc","ssid":"$(js "$ss")","ip":"$ip4","backup":$bk,"quality":"$q"},
"ap0":{"up":$ap,"client_net_ok":$cno},
"vpn":{"state":"$(js "$vpn")","on":$vpnon},
"captive":{"on":$cap,"portal_url":"$(js "$purl")"},
"dns":{"mode":"$(js "$dns")"},
"health":{"status":"$health","probe_age_s":$page},
"last_error":"$(js "$le")"}
J
  fi
  [ "${FB_STATE_ONCE:-0}" = 1 ] && exit 0
  # wait: 5 s with the screen on, 20 s with it off, at once on $R/state-now (1 s granularity, no process per second)
  rdv bl $FB_PREFIX/sys/class/backlight/backlight/brightness; w=20; [ -n "$bl" ] && [ "$bl" != 0 ] && w=5
  i=0
  while [ $i -lt $w ] && [ ! -e $R/state-now ]; do
    if [ -p $WF ]; then read -t 1 _ <> $WF; else sleep 1; fi
    i=$((i + 1))
  done
  [ -e $R/state-now ] && rm -f $R/state-now
done

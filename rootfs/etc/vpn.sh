#!/bin/sh
# VPN through the home exit node (Tailscale), for the travel router and everything on Ferdanet.
#
#   vpn.sh start     boot: start tailscaled + "tailscale up" whenever it is set up (the daemon ALWAYS runs, 3 Dec: owner decision,
#                    so notify.sh can reach the owner's server); the exit node is set only if VPN was left on
#   vpn.sh ensure    keepalive calls this: if set up and tailscaled is gone, start it again (in the background)
#   vpn.sh login     first time only: prints a login URL (also /run/vpn-login.txt) for the user to open
#                    and approve on their own device; no keys are typed or stored by hand
#   vpn.sh on|off    "on" = route all traffic through the exit node; "off" = NO exit node (tailscaled keeps running, no exit
#                    node = traffic goes directly; this is shown and handled everywhere as "VPN off")
#   vpn.sh pause|resume   used by captive mode: login pages need the plain local network
#   vpn.sh status    writes /run/vpn-status.txt "state|text" (off, on, direct/relay, paused, error)
#                    and /run/vpn-block (strict guard is blocking while the tunnel is not up; read by the screen)
#
# tailscaled runs with --netfilter-mode=off: this 3.18 kernel has no nftables and the router keeps
# its own firewall (init): NAT and MSS clamping towards tailscale0, and nothing new may come IN from
# the tailnet (no SSH, DNS or web for other tailnet devices).
# DNS: dnsmasq keeps its public servers; with the exit node on, those lookups also go through the
# tunnel (no DNS leak to the local network). Tailscale's own DNS is not used (--accept-dns=false).
# With the daemon always up and no exit node, tailscale0 exists but carries only tailnet traffic: nothing new may come IN
# (init: INPUT drop on tailscale0) and Ferdanet's devices may not reach tailnet addresses (vpnguard.sh drops 100.64.0.0/10).
B=/bin/busybox
export PATH=/bin:/sbin:/usr/sbin:/usr/bin
TS="/usr/sbin/tailscale --socket=/run/tailscale.sock"
EXIT=$($B cat /etc/vpn-exit-node 2>/dev/null)
ev() { /bin/sh /etc/ev.sh "$*"; }
# st STATE TEXT: also keeps /run/vpn-block: present while the strict guard (vpnguard.sh, /run/vpn-guard) is active and the
# state is not "on" (tunnel down or not up yet), i.e. while Ferdanet and the router's own DNS are shut out of the uplink.
st() {
  echo "$1|$2" > /run/vpn-status.$$ && $B mv /run/vpn-status.$$ /run/vpn-status.txt
  if [ "$1" != on ] && [ -f /run/vpn-guard ]; then : > /run/vpn-block; else rm -f /run/vpn-block; fi
}
FLAGS="--netfilter-mode=off --accept-dns=false --accept-routes=false --hostname=ferdabeinir"
ts_running() { $TS status --json 2>/dev/null | $B tr -d ' \n' | $B grep -q '"BackendState":"Running"'; }
# --reset: a saved exit node in the prefs must not make "up" fail ("requires mentioning all non-default flags")
ts_up() { $TS up --reset $FLAGS --timeout=60s >/dev/null 2>&1; }

start_daemon() {
  [ -e /dev/net/tun ] || { mkdir -p /dev/net; $B mknod /dev/net/tun c 10 200; }
  $B pidof tailscaled >/dev/null && return 0
  mkdir -p /etc/tailscale && chmod 700 /etc/tailscale
  setsid /usr/sbin/tailscaled --state=/etc/tailscale/tailscaled.state --socket=/run/tailscale.sock \
    --tun=tailscale0 --port=41641 </dev/null >>/run/tailscaled.log 2>&1 &   # v2: tmpfs, O_APPEND, capped at 2 MB by fb/logcap.sh (it wrote ~22 MB/day to eMMC)
  n=0; until [ -S /run/tailscale.sock ] || [ $n -ge 30 ]; do $B sleep 1; n=$((n + 1)); done
  [ -S /run/tailscale.sock ]
}

# Our own networks never go into the tunnel: Ferdanet, USB to the computer, the phone's Bluetooth
# tethering, and the uplink's own subnet (DHCP renewals, login pages). Without these, replies to
# Ferdanet and USB went into the tunnel (25 Nov: the router dropped off USB the moment VPN came on).
# Priority 5100 is ahead of Tailscale's rules (5210-5270) and its table 52.
local_rules() { /bin/sh /etc/fb/fw.sh local-rules; }   # v2: also removes stale rules (fb/fw.sh)
case "$1" in
  start)
    # 3 Dec (owner decision): the daemon always runs once set up (measured: 0.4 % CPU, 49 MB without an exit node)
    [ -f /etc/tailscale/tailscaled.state ] || { st off "VPN ekki uppsett"; exit 0; }
    /bin/sh /etc/vpnguard.sh apply
    if [ -f /etc/vpn-on ]; then sh /etc/vpn.sh on quiet
    else
      st off "VPN af"
      start_daemon || exit 1
      ts_running || ts_up
      $TS set --exit-node= 2>/dev/null      # never an exit node while the VPN is "off" (a saved one in the prefs)
      local_rules
    fi ;;
  ensure)
    # daemon crashed or was never started: start it again (not during the first 150 s after boot: "start" does that)
    [ -f /etc/tailscale/tailscaled.state ] || exit 0
    $B pidof tailscaled >/dev/null && exit 0
    read -r ut _ < /proc/uptime; [ "${ut%.*}" -ge 150 ] || exit 0
    $B mkdir /run/vpn-ensure.lock 2>/dev/null || exit 0
    ( /bin/sh /etc/vpn.sh start; rm -rf /run/vpn-ensure.lock ) </dev/null >/dev/null 2>&1 & ;;
  login)
    start_daemon || exit 1
    rm -f /run/vpn-login.txt
    ( $TS up --netfilter-mode=off --accept-dns=false --accept-routes=false --hostname=ferdabeinir --timeout=300s >/var/log/vpn-login.log 2>&1 ) &
    n=0; until $B grep -q 'https://login.tailscale.com/' /var/log/vpn-login.log 2>/dev/null || [ $n -ge 30 ]; do $B sleep 1; n=$((n + 1)); done
    $B grep -o 'https://login.tailscale.com/[^ ]*' /var/log/vpn-login.log | $B head -n 1 > /run/vpn-login.txt
    cat /run/vpn-login.txt ;;
  on)
    [ -n "$EXIT" ] || { st error "VPN: enginn útgönguhnútur valinn (/etc/vpn-exit-node)"; exit 1; }
    : > /etc/vpn-on; $B fsync /etc/vpn-on /etc 2>/dev/null; /bin/sh /etc/vpnguard.sh apply
    st connecting "VPN: tengist..."          # (strict mode: /run/vpn-block now, the guard is already in place)
    start_daemon || { st error "VPN: tailscaled ræstist ekki"; exit 1; }
    ts_running || ts_up
    if [ -f /run/captive ]; then : > /run/vpn-paused; st paused "VPN í bið meðan á innskráningu stendur"; exit 0; fi
    local_rules
    # wait until Tailscale has logged in and has its peer list; the exit node is set by its Tailscale IP
    # (26 Nov field test: setting it by name right after "up" failed every time: "while Tailscale is
    # starting up ... use its Tailscale IP address instead"). The IP is kept for offline starts.
    # "Running" comes before the peer list, so wait for the exit node's name to resolve (max 45 s)
    n=0; XIP=""
    while [ $n -lt 45 ]; do
      XIP=$($TS ip -4 "$EXIT" 2>/dev/null | $B head -n 1)
      case "$XIP" in 100.*) break ;; esac
      $B sleep 1; n=$((n + 1))
    done
    case "$XIP" in 100.*) echo "$XIP" > /etc/vpn-exit-node.ip ;; *) XIP=$($B cat /etc/vpn-exit-node.ip 2>/dev/null) ;; esac
    [ -n "$XIP" ] || XIP=$EXIT
    if $TS set --exit-node="$XIP" --exit-node-allow-lan-access=true 2>/var/log/vpn-set.log; then
      [ "$2" = quiet ] || ev "VPN: kveikt, öll umferð fer um heimaþjóninn"
      /bin/sh /etc/recipe.sh set vpn 1   # remembered for this network
      sh /etc/vpn.sh status
    else st error "VPN: náði ekki sambandi við útgönguhnút"; ev "VPN: náði ekki sambandi við útgönguhnút"
      /bin/sh /etc/fb/incident.sh raise VPN_FAIL "Náði ekki sambandi við útgönguhnút" >/dev/null 2>&1; fi ;;
  off)
    rm -f /etc/vpn-on /run/vpn-paused; $B fsync /etc 2>/dev/null
    $TS set --exit-node= 2>/dev/null          # 3 Dec: "off" = no exit node; tailscaled keeps running (notifications)
    [ "$2" = quiet ] || ev "VPN: slökkt, umferð fer beint út á netið"
    /bin/sh /etc/recipe.sh set vpn 0
    /bin/sh /etc/vpnguard.sh apply
    st off "VPN af"
    /bin/sh /etc/vpn.sh ensure ;;
  pause)
    [ -f /etc/vpn-on ] || exit 0
    $TS set --exit-node= 2>/dev/null; : > /run/vpn-paused; /bin/sh /etc/vpnguard.sh apply
    st paused "VPN í bið meðan á innskráningu stendur"; ev "VPN: í bið vegna innskráningarsíðu" ;;
  resume)
    [ -f /run/vpn-paused ] || exit 0
    rm -f /run/vpn-paused; /bin/sh /etc/vpnguard.sh apply
    sh /etc/vpn.sh on quiet && ev "VPN: virkt á ný eftir innskráningu" ;;
  status)
    [ -f /etc/vpn-on ] || { st off "VPN af"; exit 0; }
    [ -f /run/vpn-paused ] && { st paused "VPN í bið meðan á innskráningu stendur"; exit 0; }
    # the exit node peer: "active; exit node; direct <addr>" or "...; relay \"xyz\"" in the plain status. 3 Dec: the
    # JSON was split on "}," which cut the peer object at its nested objects, so CurAddr was never seen ("relay").
    line=$($TS status 2>/dev/null | $B grep -m 1 "; exit node")
    if [ -z "$line" ]; then st error "VPN: útgönguhnútur svarar ekki"; exit 0; fi
    case "$line" in *"direct "*) st on "VPN virkt · beint samband" ;; *) st on "VPN virkt · um endurvarpa (hægara)" ;; esac ;;
  *) echo "usage: vpn.sh start|login|on|off|pause|resume|status" ;;
esac

#!/bin/sh
# VPN through the home exit node (Tailscale), for the travel router and everything on Ferdanet.
#
#   vpn.sh start     start tailscaled (if set up); resumes the exit node if VPN was left on
#   vpn.sh login     first time only: prints a login URL (also /run/vpn-login.txt) for the user to open
#                    and approve on their own device; no keys are typed or stored by hand
#   vpn.sh on|off    route all traffic through the exit node / directly
#   vpn.sh pause|resume   used by captive mode: login pages need the plain local network
#   vpn.sh status    writes /run/vpn-status.txt "state|text" (off, on, direct/relay, paused, error)
#
# tailscaled runs with --netfilter-mode=off: this 3.18 kernel has no nftables and the router keeps
# its own firewall (init): NAT and MSS clamping towards tailscale0, and nothing new may come IN from
# the tailnet (no SSH, DNS or web for other tailnet devices).
# DNS: dnsmasq keeps its public servers; with the exit node on, those lookups also go through the
# tunnel (no DNS leak to the local network). Tailscale's own DNS is not used (--accept-dns=false).
B=/bin/busybox
export PATH=/bin:/sbin:/usr/sbin:/usr/bin
TS="/usr/sbin/tailscale --socket=/run/tailscale.sock"
EXIT=$($B cat /etc/vpn-exit-node 2>/dev/null)
ev() { /bin/sh /etc/ev.sh "$*"; }
st() { echo "$1|$2" > /run/vpn-status.$$ && $B mv /run/vpn-status.$$ /run/vpn-status.txt; }

start_daemon() {
  [ -e /dev/net/tun ] || { mkdir -p /dev/net; $B mknod /dev/net/tun c 10 200; }
  $B pidof tailscaled >/dev/null && return 0
  mkdir -p /etc/tailscale && chmod 700 /etc/tailscale
  setsid /usr/sbin/tailscaled --state=/etc/tailscale/tailscaled.state --socket=/run/tailscale.sock \
    --tun=tailscale0 --port=41641 </dev/null >/var/log/tailscaled.log 2>&1 &
  n=0; until [ -S /run/tailscale.sock ] || [ $n -ge 30 ]; do $B sleep 1; n=$((n + 1)); done
  [ -S /run/tailscale.sock ]
}

# Our own networks never go into the tunnel: Ferdanet, USB to the computer, the phone's Bluetooth
# tethering, and the uplink's own subnet (DHCP renewals, login pages). Without these, replies to
# Ferdanet and USB went into the tunnel (25 Nov: the router dropped off USB the moment VPN came on).
# Priority 5100 is ahead of Tailscale's rules (5210-5270) and its table 52.
local_rules() {
  for n in $($B cat /run/fn-prefix 2>/dev/null || echo 192.168.43).0/24 172.16.42.0/24 \
           $(ip -4 route show dev wlan0 2>/dev/null | $B awk '/scope link/ {print $1}') \
           $(ip -4 route show dev bnep0 2>/dev/null | $B awk '/scope link/ {print $1}'); do
    ip rule del to "$n" lookup main priority 5100 2>/dev/null
    ip rule add to "$n" lookup main priority 5100
  done
}
case "$1" in
  start)
    # off by default: tailscaled only runs while the VPN is on (saves battery and memory)
    [ -f /etc/tailscale/tailscaled.state ] || { st off "VPN ekki uppsett"; exit 0; }
    if [ -f /etc/vpn-on ]; then sh /etc/vpn.sh on quiet; else st off "VPN af"; fi ;;
  login)
    start_daemon || exit 1
    rm -f /run/vpn-login.txt
    ( $TS up --netfilter-mode=off --accept-dns=false --accept-routes=false --hostname=ferdabeinir --timeout=300s > /var/log/vpn-login.log 2>&1 ) &
    n=0; until $B grep -q 'https://login.tailscale.com/' /var/log/vpn-login.log 2>/dev/null || [ $n -ge 30 ]; do $B sleep 1; n=$((n + 1)); done
    $B grep -o 'https://login.tailscale.com/[^ ]*' /var/log/vpn-login.log | $B head -n 1 > /run/vpn-login.txt
    cat /run/vpn-login.txt ;;
  on)
    [ -n "$EXIT" ] || { st error "VPN: enginn útgönguhnútur valinn (/etc/vpn-exit-node)"; exit 1; }
    : > /etc/vpn-on; /bin/sh /etc/vpnguard.sh apply
    start_daemon || { st error "VPN: tailscaled ræstist ekki"; exit 1; }
    $TS up --netfilter-mode=off --accept-dns=false --accept-routes=false --hostname=ferdabeinir --timeout=60s >/dev/null 2>&1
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
    else st error "VPN: náði ekki sambandi við útgönguhnút"; ev "VPN: náði ekki sambandi við útgönguhnút"; fi ;;
  off)
    rm -f /etc/vpn-on /run/vpn-paused
    $TS set --exit-node= 2>/dev/null
    for p in $($B pidof tailscaled); do kill $p 2>/dev/null; done
    [ "$2" = quiet ] || ev "VPN: slökkt, umferð fer beint út á netið"
    /bin/sh /etc/recipe.sh set vpn 0
    /bin/sh /etc/vpnguard.sh apply
    st off "VPN af" ;;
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
    j=$($TS status --json 2>/dev/null)
    # the exit node peer: direct when CurAddr is set, else through a Tailscale relay (DERP)
    line=$(echo "$j" | $B tr -d '\n' | $B sed 's/},/}\n/g' | $B grep '"ExitNode": *true' | $B head -n 1)
    if [ -z "$line" ]; then st error "VPN: útgönguhnútur svarar ekki"; exit 0; fi
    if echo "$line" | $B grep -q '"CurAddr": *"[0-9]'; then st on "VPN virkt · beint samband"
    else st on "VPN virkt · um endurvarpa (hægara)"; fi ;;
  *) echo "usage: vpn.sh start|login|on|off|pause|resume|status" ;;
esac

#!/bin/sh
# Strict VPN switch (29 Nov): with /etc/vpn-strict set and the VPN switched on, Ferdanet's traffic may only
# leave through the tunnel. If tailscaled dies or the exit node drops, nothing goes out directly on the
# hotel network (the devices would otherwise send their traffic unprotected without anyone noticing).
# Off while a login page is open (captive mode pauses the VPN), so the hotel login still works.
# Called by vpn.sh (start/on/off/pause/resume), captive.sh and wifi-sta.sh. Usage: vpnguard.sh apply
#
# Three parts (all rebuilt on every call, so every state change goes through here):
# 1. FORWARD chain "vpnguard" (first in FORWARD for -i ap0): strict + VPN on = no direct way out (-o wlan0 / bnep0).
# 2. 3 Dec: OUTPUT chain "vpnout" (strict only): the DNS that the ROUTER itself sends (dnsmasq answering Ferdanet's devices,
#    dotfwd's DNS-over-TLS) must not leave on the uplinks while the tunnel is down. Before this, strict stopped the devices'
#    data but their DNS NAMES kept leaking (dnsmasq/dotfwd asked 1.1.1.1/8.8.8.8 over the hotel network).
#    dnsmasq runs as root (user=root in dnsmasq-ap.conf) and so does dotfwd, so "--uid-owner" cannot tell them from
#    tailscaled or busybox. Instead the rule matches the DESTINATION: only dnsmasq and dotfwd talk DNS to the fixed
#    upstreams UPSTREAM below (UDP/TCP 53 and TCP 853). Everything else is left alone (tailscaled and the busybox tools use
#    the hotel's own DHCP resolver; tailscaled's own sockets carry fwmark 0x80000 and are let through first in any case).
#    The rule does not need to watch the tunnel: while it is up, these packets leave through tailscale0 (route table 52)
#    and never match "-o wlan0"; the moment it drops, they match, with no gap and no polling. When the tunnel is back,
#    the packets take tailscale0 again by themselves. Never active in captive mode (dnsmasq uses the hotel DNS then),
#    while the VPN is paused/off, or when the owner turned strict off.
# 3. FORWARD: while there is no exit node (VPN off or paused) tailscaled still runs (3 Dec), so Ferdanet's devices must not
#    reach tailnet addresses (100.64.0.0/10) through the router (they could not before, when the daemon was down).
IPT=/usr/sbin/iptables
UPSTREAM="1.1.1.1 8.8.8.8"          # dotfwd.c UP[] and dnsvakt.sh plain mode: the only upstreams of dnsmasq/dotfwd
$IPT -N vpnguard 2>/dev/null
$IPT -C FORWARD -i ap0 -j vpnguard 2>/dev/null || $IPT -I FORWARD 1 -i ap0 -j vpnguard
$IPT -F vpnguard
$IPT -N vpnout 2>/dev/null
$IPT -C OUTPUT -j vpnout 2>/dev/null || $IPT -I OUTPUT 1 -j vpnout
$IPT -F vpnout
# 3 Dec (pre-trip audit, Neon): ALWAYS, also with the VPN on (before: only when off, so with the exit node on any device
# on Ferdanet could reach the owner's tailnet machines, masqueraded as the router). Only "-o tailscale0": internet
# traffic through the exit node goes to public addresses and is not touched, and a hotel network that uses
# 100.64.0.0/10 itself (CGNAT, e.g. its login page) on wlan0 is not blocked by mistake.
$IPT -A vpnguard -o tailscale0 -d 100.64.0.0/10 -j DROP
if [ -f /etc/vpn-strict ] && [ -f /etc/vpn-on ] && [ -s /etc/vpn-exit-node ] && [ ! -f /run/captive ] && [ ! -f /run/vpn-paused ]; then
  $IPT -A vpnguard -o wlan0 -j DROP
  $IPT -A vpnguard -o bnep0 -j DROP
  $IPT -A vpnout -m mark --mark 0x80000/0xff0000 -j RETURN     # tailscaled's own sockets (it needs DNS to reconnect)
  for i in wlan0 bnep0; do
    for d in $UPSTREAM; do
      $IPT -A vpnout -o $i -d $d -p udp --dport 53 -j DROP
      $IPT -A vpnout -o $i -d $d -p tcp --dport 53 -j DROP
      $IPT -A vpnout -o $i -d $d -p tcp --dport 853 -j DROP
    done
  done
  : > /run/vpn-guard
  # the screen's "blocking" message (vpn.sh st() keeps this file too): present while the tunnel is not reported "on"
  case "$(/bin/busybox cut -d'|' -f1 /run/vpn-status.txt 2>/dev/null)" in on) rm -f /run/vpn-block;; *) : > /run/vpn-block;; esac
else
  rm -f /run/vpn-guard /run/vpn-block
fi

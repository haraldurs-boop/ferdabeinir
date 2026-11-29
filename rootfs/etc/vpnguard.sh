#!/bin/sh
# Strict VPN switch (29 Nov): with /etc/vpn-strict set and the VPN switched on, Ferdanet's traffic may only
# leave through the tunnel. If tailscaled dies or the exit node drops, nothing goes out directly on the
# hotel network (the devices would otherwise send their traffic unprotected without anyone noticing).
# Off while a login page is open (captive mode pauses the VPN), so the hotel login still works.
# Called by vpn.sh (on/off/pause/resume), captive.sh and wifi-sta.sh. Usage: vpnguard.sh apply
IPT=/usr/sbin/iptables
$IPT -N vpnguard 2>/dev/null
$IPT -C FORWARD -i ap0 -j vpnguard 2>/dev/null || $IPT -I FORWARD 1 -i ap0 -j vpnguard
$IPT -F vpnguard
if [ -f /etc/vpn-strict ] && [ -f /etc/vpn-on ] && [ ! -f /run/captive ] && [ ! -f /run/vpn-paused ]; then
  $IPT -A vpnguard -o wlan0 -j DROP
  $IPT -A vpnguard -o bnep0 -j DROP
  : > /run/vpn-guard
else
  rm -f /run/vpn-guard
fi

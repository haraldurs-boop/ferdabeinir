#!/bin/sh
# VPN mode (29 Nov), chosen on the screen: /etc/vpn-mode = off | untrusted | always (default untrusted).
# "untrusted" (the default): the VPN goes on by itself only when Árásarvakt has seen an attack in the last
# 30 min (a fake gateway, or a forged certificate), and off again (only if this script switched it on) when
# that is over. 29 Nov: no longer just because a network is open: Ferdanet is WPA2, web and apps use TLS and
# DNS is encrypted, so an open network alone is not worth the VPN's extra latency and lower speed.
# Called by keepalive when the connection becomes OK and by ids.sh on an alert. Usage: vpn-auto.sh apply
B=/bin/busybox
[ -f /etc/tailscale/tailscaled.state ] || exit 0           # VPN not set up (log in on the VPN page first)
[ -f /run/captive ] && exit 0                               # login pages first
M=$($B cat /etc/vpn-mode 2>/dev/null); M=${M:-untrusted}
on() { [ -f /etc/vpn-on ] || /bin/sh /etc/vpn.sh on >/dev/null 2>&1; }
off() { [ -f /etc/vpn-on ] && /bin/sh /etc/vpn.sh off >/dev/null 2>&1; }
case "$M" in
  always) on ;;
  off) [ -f /run/vpn-auto-on ] && { off; rm -f /run/vpn-auto-on; } ;;
  untrusted)
    bss=$(/usr/sbin/iw dev wlan0 link 2>/dev/null | $B awk '/^Connected to/ {print $3}')
    open=0
    if [ -n "$bss" ]; then
      /usr/sbin/iw dev wlan0 scan dump 2>/dev/null | $B awk -v b="$bss" '/^BSS / { inb = (index($2, b) == 1) } inb && /RSN:|WPA:/ { s = 1 } END { exit s ? 1 : 0 }' && open=1
    fi
    ids=$($B awk -v t=$(($($B date +%s) - 1800)) '$1 > t' /run/ids.alerts 2>/dev/null | $B wc -l)   # last 30 min
    if [ "$ids" -gt 0 ]; then
      if [ ! -f /etc/vpn-on ]; then
        on; : > /run/vpn-auto-on
        why="Árásarvakt sá merki um árás"
        /bin/sh /etc/autonote.sh "Kveikti á VPN: $why"
      fi
    elif [ -f /run/vpn-auto-on ]; then
      off; rm -f /run/vpn-auto-on; /bin/sh /etc/autonote.sh "Slökkti á VPN: engin merki um árás í 30 mín."
    fi ;;
esac

#!/bin/sh
# VPN mode (29 Nov), chosen on the screen: /etc/vpn-mode = off | untrusted | always (default untrusted).
# "untrusted": the VPN goes on by itself on an open network (no password) or when Árásarvakt has seen
# something, and off again (only if it was switched on by this script) once the network is a locked one.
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
    if [ $open = 1 ] || [ "$ids" -gt 0 ]; then
      if [ ! -f /etc/vpn-on ]; then
        on; : > /run/vpn-auto-on
        if [ $open = 1 ]; then why="netið er opið, án lykilorðs"; else why="Árásarvakt sá eitthvað grunsamlegt"; fi
        /bin/sh /etc/autonote.sh "Kveikti á VPN: $why"
      fi
    elif [ -f /run/vpn-auto-on ]; then
      off; rm -f /run/vpn-auto-on; /bin/sh /etc/autonote.sh "Slökkti á VPN: netið er læst og rólegt"
    fi ;;
esac

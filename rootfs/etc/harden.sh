#!/bin/sh
# Final hardening (26 Nov). Turns the firewall from "block a few things" into "allow only what is needed",
# switches IPv6 off (it had no firewall at all, and its addresses carry the real MAC), stops the rescue
# telnet from the boot ramdisk and restarts SSH without passwords or port forwarding.
#   harden.sh apply [S] apply now; REVERTS BY ITSELF after S seconds (default 120) unless "harden.sh confirm" is run
#   harden.sh confirm   keep it, and from now on apply it at every boot (flag /etc/hardened)
#   harden.sh revert    back to the old rules now (also removes the boot flag)
#   harden.sh early     called from init before Wi-Fi when /etc/hardened exists: IPv6 off + FB_IN rules (3 Dec)
#   harden.sh boot      called from init 20 s later: stops telnetd, restarts SSH strict (rules only if early did not run)
#   harden.sh status    short report
# What stays open:  USB (ecm0): SSH. Ferdanet (ap0): DHCP, DNS, web page 8080, ping.
#                   Uplinks (wlan0, bnep0) and VPN (tailscale0): only replies to our own traffic, DHCP replies,
#                   and UDP 41641 on wlan0 for a direct Tailscale path.
# USB SSH is never closed, so a mistake cannot lock us out.
B=/bin/busybox
IPT=/usr/sbin/iptables
SAVE=/run/harden.prev

v6off() {
  for f in /proc/sys/net/ipv6/conf/default/disable_ipv6 /proc/sys/net/ipv6/conf/all/disable_ipv6; do echo 1 > $f 2>/dev/null; done
  for d in /proc/sys/net/ipv6/conf/*; do case "${d##*/}" in lo) ;; *) echo 1 > $d/disable_ipv6 2>/dev/null ;; esac; done
  echo 0 > /proc/sys/net/ipv6/conf/lo/disable_ipv6 2>/dev/null
}
rules() {
  $IPT -N FB_IN 2>/dev/null || $IPT -F FB_IN
  $IPT -A FB_IN -i lo -j ACCEPT
  $IPT -A FB_IN -m state --state RELATED,ESTABLISHED -j ACCEPT
  $IPT -A FB_IN -i ecm0 -p tcp --dport 22 -j ACCEPT
  $IPT -A FB_IN -i ecm0 -p icmp -j ACCEPT
  for i in ap0; do
    $IPT -A FB_IN -i $i -p udp --dport 67 -j ACCEPT
    $IPT -A FB_IN -i $i -p udp --dport 53 -j ACCEPT
    $IPT -A FB_IN -i $i -p tcp --dport 53 -j ACCEPT
    $IPT -A FB_IN -i $i -p tcp --dport 8080 -j ACCEPT
    $IPT -A FB_IN -i $i -p icmp --icmp-type echo-request -j ACCEPT
  done
  # wlan0 and bnep0 are UPLINKS (bnep0 = Bluetooth PAN from the owner's phone): no DNS/DHCP server/web page there,
  # only replies (ESTABLISHED,RELATED above) and DHCP client replies for our own address
  for i in wlan0 bnep0; do $IPT -A FB_IN -i $i -p udp --sport 67 --dport 68 -j ACCEPT; done
  $IPT -A FB_IN -i wlan0 -p udp --dport 41641 -j ACCEPT   # Tailscale direct path (WireGuard, authenticated)
  $IPT -A FB_IN -j DROP
  $IPT -D INPUT -j FB_IN 2>/dev/null
  $IPT -I INPUT 1 -j FB_IN          # first: the older per-port rules below it are never reached
}
unrules() { $IPT -D INPUT -j FB_IN 2>/dev/null; $IPT -F FB_IN 2>/dev/null; $IPT -X FB_IN 2>/dev/null; }
notelnet() {   # the boot ramdisk restarts telnetd in a loop: stop the loop first, then telnetd
  for p in $($B pgrep -f "telnetd -F -l /bin/sh" 2>/dev/null); do
    pp=$($B awk '/^PPid:/ {print $2}' /proc/$p/status 2>/dev/null)
    [ -n "$pp" ] && [ "$pp" != 1 ] && kill $pp 2>/dev/null
    kill $p 2>/dev/null
  done
}
ssh_strict() {   # restart the SSH listener without port forwarding (-j -k); sessions stay. (Password logins are not
                 # even compiled into our dropbear, so there is no -s.)
  for p in $($B pgrep -f "dropbear -F" 2>/dev/null); do
    $B grep -q -- "-2" /proc/$p/cmdline 2>/dev/null && continue   # a running session, leave it
    kill $p 2>/dev/null
  done
  $B sleep 1
  $B setsid /usr/sbin/dropbear -F -T 3 -j -k -p 22 -r /etc/dropbear/dropbear_ed25519_host_key >>/var/log/db.log 2>&1 </dev/null &
}
ssh_old() {
  for p in $($B pgrep -f "dropbear -F" 2>/dev/null); do $B grep -q -- "-2" /proc/$p/cmdline 2>/dev/null || kill $p 2>/dev/null; done
  $B sleep 1
  $B setsid /usr/sbin/dropbear -F -T 3 -p 22 -r /etc/dropbear/dropbear_ed25519_host_key >>/var/log/db.log 2>&1 </dev/null &
}
all_on() { v6off; rules; notelnet; ssh_strict; }

case "$1" in
apply)
  $IPT -S INPUT > $SAVE
  all_on
  /bin/sh /etc/ev.sh "Herðing virk til prófunar (afturkallast nema staðfest)"
  T=${2:-120}; case "$T" in *[!0-9]*|"") T=120 ;; esac
  ( $B sleep $T; [ -e /run/harden.ok ] || /bin/sh /etc/harden.sh revert ) </dev/null >/dev/null 2>&1 &
  echo "applied; run 'harden.sh confirm' within $T s to keep it" ;;
confirm)
  : > /run/harden.ok; : > /etc/hardened
  /bin/sh /etc/ev.sh "Herðing staðfest: virk við hverja ræsingu"; echo "kept" ;;
revert)
  rm -f /etc/hardened /run/harden.ok
  unrules; ssh_old
  for d in /proc/sys/net/ipv6/conf/*; do echo 0 > $d/disable_ipv6 2>/dev/null; done
  /bin/sh /etc/ev.sh "Herðing afturkölluð"; echo "reverted (telnet stays off until the next boot)" ;;
early) v6off; rules; : > /run/harden.early ;;   # from init, before Wi-Fi comes up (no process restarts here)
boot) if [ -e /run/harden.early ]; then notelnet; ssh_strict; else all_on; fi ;;   # rules already in place: no open gap by re-flushing
status)
  echo "boot flag: $([ -e /etc/hardened ] && echo yes || echo no)"
  echo "filter chain: $($IPT -S FB_IN 2>/dev/null | $B grep -c .) rules, first in INPUT: $($IPT -S INPUT | $B sed -n 2p)"
  echo "IPv6 addresses outside lo: $(ip -6 addr 2>/dev/null | $B grep inet6 | $B grep -vc '::1/128')"
  echo "telnetd running: $($B pgrep -f 'telnetd -F' | $B grep -c .)"
  echo "ssh listener: $($B pgrep -f 'dropbear -F' | while read p; do $B tr '\0' ' ' < /proc/$p/cmdline; echo; done | $B grep -v -- ' -2 ' | head -1)" ;;
*) echo "usage: harden.sh apply|confirm|revert|early|boot|status"; exit 2 ;;
esac

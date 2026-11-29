#!/bin/sh
# Ferdanet's DHCP leases (29 Nov: dnsmasq now does DHCP too, udhcpd is gone). Prints the same columns as
# busybox dumpleases did, with its header line, so the readers did not change: "mac ip hostname".
echo "Mac Address       IP Address      Host Name"
/bin/busybox awk '{ h = ($4 == "*") ? "" : $4; print tolower($2), $3, h }' /var/lib/misc/dnsmasq.leases 2>/dev/null

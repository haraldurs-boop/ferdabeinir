#!/bin/sh
# Save what is kept in RAM to the flash before a planned power-off or reboot (30 Nov, eMMC wear).
# Called by battery-guard, thermal-guard, upd.sh and the screen's power-off; quick and safe to call twice.
B=/bin/busybox
/bin/sh /etc/nethist.sh flush 2>/dev/null
/bin/sh /etc/clock.sh save   # skips a time that came only from unverified HTTP and is >1 day ahead; also copies to /data/last-time
[ -f /run/vitals.log ] && cp /run/vitals.log /etc/vitals.t 2>/dev/null && $B mv /etc/vitals.t /etc/vitals.log
$B dmesg > /var/log/dmesg-last.tmp 2>/dev/null && $B mv /var/log/dmesg-last.tmp /var/log/dmesg-last.txt
sync
exit 0

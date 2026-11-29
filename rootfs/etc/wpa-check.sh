#!/bin/sh
# Check a wpa_supplicant config before it is used (29 Nov: a malformed bgscan line once stopped all Wi-Fi).
# wpa_supplicant parses the whole file before it looks at the interface, so a non-existent interface gives a
# pure syntax check with no side effects. Exit 0 = valid; 1 = invalid (the offending line on stdout).
#   wpa-check.sh FILE
B=/bin/busybox; f=$1; o=/run/wpa-check.$$
[ -r "$f" ] || { echo "no file"; exit 1; }
t=/run/wpa-check-conf.$$; $B sed 's/^ctrl_interface=.*/ctrl_interface=\/run\/wpa-check-ctl.'$$'/' "$f" > $t
$B timeout 5 /usr/sbin/wpa_supplicant -i nosuchif0 -D nl80211 -c $t > $o 2>&1
rm -f $t; rm -rf /run/wpa-check-ctl.$$
if $B grep -qiE "^Line [0-9]+:|failed to read or parse" $o; then $B grep -iE "^Line [0-9]+:|failed to read" $o | $B head -n 2; rm -f $o; exit 1; fi
rm -f $o; exit 0

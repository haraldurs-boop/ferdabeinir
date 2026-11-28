#!/bin/sh
# Local time zone, told by the user's own phone (no third-party lookup, nothing leaves the router):
# the web page sends the browser's zone, the app sends the phone's zone over Bluetooth. Both write
# /etc/localtz.txt ("<zone> <offset_seconds>"); this script, run at boot, puts it in /run for the
# screen. Without it the router shows Iceland time (UTC). Until 25 Nov this asked ip-api.com with the
# uplink's public address every 30 minutes; that sent the address to a third party.
[ -f /etc/localtz.txt ] && cp /etc/localtz.txt /run/localtz.txt
exit 0

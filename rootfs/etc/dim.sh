#!/bin/sh
# Toggle backlight between full (255) and dim (30); path differs per kernel (see /etc/hw.sh).
. /etc/hw.sh
if [ "$(cat $BLP 2>/dev/null)" = 255 ]; then echo 30 > $BLP; else echo 255 > $BLP; fi

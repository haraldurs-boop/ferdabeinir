#!/bin/sh
# Log caps for tmpfs (v2, 8 Dec). /run is a 16 MB tmpfs: no log there may pass FB_RUN_LOG_MAX (2 MB). When one
# does, keep its newest half IN PLACE (same inode): the writers open these files with O_APPEND (">>"), so they go
# on at the new end. No sparse files, nothing written to the eMMC. Called every minute by wifiwatch.sh.
. ${FB_LIB:-/etc/fb/lib.sh}
# 9 Dec: also the O_APPEND logs on the eMMC that nothing else caps (db.log: dropbear, one line per login, was
# 1.4 MB and growing), at FB_VAR_LOG_MAX (512 KB). The temp copy goes to /run, not the eMMC.
MAX=${FB_RUN_LOG_MAX:-2097152}; VMAX=${FB_VAR_LOG_MAX:-524288}
cap() {   # $1 file, $2 max bytes
  [ -f "$1" ] || return 0
  sz=$(wc -c < "$1" 2>/dev/null); [ "${sz:-0}" -gt "$2" ] || return 0
  tail -c $(($2 / 2)) "$1" | sed '1d' > "$FB_RUN/logcap.tmp" && cat "$FB_RUN/logcap.tmp" > "$1"; rm -f "$FB_RUN/logcap.tmp"   # drop the cut first line
}
for f in $FB_RUN/*.log; do cap "$f" $MAX; done
for f in db.log; do cap "$FB_PREFIX/var/log/$f" $VMAX; done
exit 0

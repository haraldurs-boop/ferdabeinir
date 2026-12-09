#!/bin/sh
# Static scan (8 Dec): every phone shell script, for commands that are NOT on the phone's PATH (busybox without standalone
# shell: date, touch, md5sum, od, ping, pidof, timeout ... must be "$B applet"). The busybox-mode shims catch this only on
# paths the tests execute; this scan sees every line. Known false positives (words inside awk programs, case labels,
# function names, chroot-side scripts) are listed in ALLOW as "file:word".
ROOT=${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}; export ROOT
. "$ROOT/tests/lib/t.sh"
BB=${FB_TEST_BB:-$ROOT/tests/.bb/busybox}
if [ ! -x "$BB" ]; then echo "SKIP no tests/.bb/busybox (tests/build_busybox.sh)"; exit 0; fi
ONPATH=" $(grep -v '^#' "$ROOT/tests/lib/phone-path.txt" | tr '\n' ' ') "
MISS=""
for a in $("$BB" --list); do
  case "$ONPATH" in *" $a "*) continue;; esac
  case "$a" in sh|ash|test|\[|\[\[|true|false|echo|printf|kill|read|pwd|cd|export|set|unset|trap|wait|exit|return|shift|eval|exec|type|times|ulimit|umask|alias|let|local|hash|command|getopts|break|continue|source) continue;; esac
  MISS="$MISS|$a"
done
PAT=${MISS#|}
ALLOW="adcount.sh:last ev.sh:last fall.sh:last fn-ctl.sh:resume harden.sh:notelnet harden.sh:reset nethist.sh:clear newsession.sh:reset
summary.sh:printf sysdetail.sh:init vpn.sh:login vpn.sh:resume wifiwatch.sh:while bt.sh:last diag.sh:r browser-wl/session.sh:chown
fb/backupcap.sh:reset fb/incident.sh:dirname fb/incident.sh:seq fb/incident.sh:printf fb/portal.sh:dec fb/portal.sh:sub fb/state.sh:seq
keepalive.sh:seq keepalive.sh:w upd.sh:w nethist.sh:upd sysdetail.sh:w fb/portal.sh:nsub
diag.sh:sum fall.sh:w harden.sh:telnetd harden.sh:telnet summary.sh:svc wifiwatch.sh:w fb/incident.sh:uptime fb/portal.sh:login
fb/portal.sh:sv captive.sh:timeout nethist.sh:ping fb/rofsck.sh:watchdog"
t_setup
for f in "$ROOT"/rootfs/init "$ROOT"/rootfs/etc/*.sh "$ROOT"/rootfs/etc/*/*.sh; do
  [ -f "$f" ] || continue
  rel=${f#$ROOT/rootfs/etc/}; rel=${rel#$ROOT/rootfs/}
  grep -nE "(^|[;&|({\`]|\\\$\\(|then |do |else |&& |\\|\\| )[[:space:]]*($PAT)([[:space:]]|$|;|\\))" "$f" 2>/dev/null \
    | grep -vE '^[0-9]+:[[:space:]]*#' | while IFS= read -r line; do
      w=$(printf '%s\n' "${line#*:}" | grep -oE "(^|[;&|({\`]|\\\$\\(|then |do |else |&& |\\|\\| )[[:space:]]*($PAT)([[:space:]]|$|;|\\))" | head -n 1 \
          | sed -E 's/[[:space:];)]*$//; s/.*[^A-Za-z0-9._-]//')
      [ -n "$w" ] || continue
      case " $(echo $ALLOW) " in *" $rel:$w "*) continue;; esac
      echo "FAIL $rel: '$w' is not on the phone's PATH (use \$B $w): ${line%%:*}"
    done
done > "$T_DIR/scan.out" 2>/dev/null
# 9 Dec: a command run BY another program (flock FILE cmd, timeout N cmd, setsid/nohup/nice cmd) is exec'd, so shell
# builtins do not count either: "$B flock -n LOCK true" failed on the phone ("true: No such file") and battd was never
# restarted. Only the phone's PATH, "$B ..." or an absolute path may follow the wrapper.
for f in "$ROOT"/rootfs/init "$ROOT"/rootfs/etc/*.sh "$ROOT"/rootfs/etc/*/*.sh; do
  [ -f "$f" ] || continue
  rel=${f#$ROOT/rootfs/etc/}; rel=${rel#$ROOT/rootfs/}
  grep -n . "$f" | sed -E 's/(^[0-9]+:)[[:space:]]*#.*/\1/; s/[[:space:]]#[^"]*$//' \
    | grep -oE "^[0-9]+:|(flock( -[a-z])* [^ ;]+|timeout( -s [A-Z]+)? [0-9]+|setsid|nohup|nice( -n -?[0-9]+)?) [a-z][a-z0-9_.-]*([[:space:]]|$)" \
    | awk '/^[0-9]+:$/{n=$0; next} {sub(/[[:space:]]+$/,""); print n $0}' | while IFS= read -r m; do
      w=${m##* }; case "$ONPATH" in *" $w "*) continue;; esac
      echo "FAIL $rel: '$w' run via a wrapper is not on the phone's PATH (use \$B $w or a full path): ${m%%:*}"
    done
done >> "$T_DIR/scan.out" 2>/dev/null
cat "$T_DIR/scan.out"
n=$(grep -c '^FAIL' "$T_DIR/scan.out")
eq "$n" 0 "no phone script calls a command outside the phone's PATH"
t_done

#!/bin/sh
# tiny test helpers. Source: . "$ROOT/tests/lib/t.sh"
ROOT=${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}
T_FAIL=0; T_N=0
t_setup() {   # fresh fake root with mocks first in PATH
  T_DIR=$(mktemp -d /tmp/fbtest.XXXXXX); export FB_PREFIX=$T_DIR FB_UPTIME=$T_DIR/uptime FB_LIB=$ROOT/rootfs/etc/fb/lib.sh
  export FB_BUSYBOX=/nonexistent MOCK=$T_DIR/mock
  mkdir -p $T_DIR/run/fb $T_DIR/etc $T_DIR/var/log $T_DIR/var/lib $MOCK $T_DIR/sys/class/net/wlan0 $T_DIR/sys/class/net/ap0 $T_DIR/sys/class/backlight/backlight
  echo "100.00 50.00" > $FB_UPTIME
  export PATH="$ROOT/tests/lib/mockbin:$PATH"
  . "$ROOT/tests/lib/bbmode.sh"; fb_bbmode "$T_DIR"
}
t_teardown() {
  if [ -n "$T_DIR" ] && ! fb_bbmode_report "$T_DIR"; then T_FAIL=$((T_FAIL + 1)); T_N=$((T_N + 1)); fi
  [ -n "$T_DIR" ] && rm -rf "$T_DIR"; }
t_uptime() { echo "$1.00 1.00" > "$FB_UPTIME"; }
ok()   { T_N=$((T_N + 1)); echo "PASS $*"; }
bad()  { T_N=$((T_N + 1)); T_FAIL=$((T_FAIL + 1)); echo "FAIL $*"; }
check() { _d=$1; shift; if "$@"; then ok "$_d"; else bad "$_d"; fi; }
eq() { [ "$1" = "$2" ] && ok "$3" || bad "$3 (got '$1', want '$2')"; }
t_done() { t_teardown; echo "  $T_N checks, $T_FAIL failed"; [ $T_FAIL = 0 ]; }
json_get() { node -e 'const o=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));let v=o;for(const k of process.argv[2].split("."))v=v?.[k];console.log(v===undefined?"":typeof v==="object"?JSON.stringify(v):v)' "$1" "$2"; }
json_valid() { node -e 'JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"))' "$1" 2>/dev/null; }

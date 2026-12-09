#!/bin/sh
# Ferðabeinir v2 test suite. Runs every tests/*/test_*.sh (each prints PASS/FAIL lines and exits non-zero on
# failure), plus syntax checks of all phone shell scripts. Exit 0 only when everything passes.
cd "$(dirname "$0")/.." || exit 1
ROOT=$(pwd); export ROOT
fail=0; n=0; failed=""
# 8 Dec: run the suites with the PHONE's busybox (PC build, tests/build_busybox.sh) when present; FB_TEST_BB= disables
[ -z "${FB_TEST_BB+x}" ] && [ -x "$ROOT/tests/.bb/busybox" ] && FB_TEST_BB=$ROOT/tests/.bb/busybox
export FB_TEST_BB; echo "== busybox mode: ${FB_TEST_BB:-off (GNU tools; run tests/build_busybox.sh)}"
echo "== syntax (sh -n) of phone scripts"
for f in rootfs/init rootfs/etc/*.sh rootfs/etc/fb/*.sh; do
  [ -f "$f" ] || continue
  n=$((n + 1))
  if sh -n "$f" 2>/tmp/fbsyn.$$; then :; else echo "FAIL syntax $f: $(cat /tmp/fbsyn.$$)"; fail=$((fail + 1)); failed="$failed syntax:$f"; fi
  if command -v busybox >/dev/null; then busybox sh -n "$f" 2>/dev/null || { echo "FAIL busybox-syntax $f"; fail=$((fail + 1)); failed="$failed bbsyntax:$f"; }; fi
done
rm -f /tmp/fbsyn.$$
echo "   $n scripts checked"
if command -v shellcheck >/dev/null; then
  echo "== shellcheck (errors only) of rootfs/etc/fb"
  shellcheck -S error -s sh rootfs/etc/fb/*.sh || { fail=$((fail + 1)); failed="$failed shellcheck"; }
fi
for t in tests/*/test_*.sh; do
  [ -f "$t" ] || continue
  echo "== $t"
  if sh "$t"; then :; else echo "FAIL: $t"; fail=$((fail + 1)); failed="$failed $t"; fi
done
echo
if [ $fail = 0 ]; then echo "ALL GREEN"; exit 0; else echo "FAILED ($fail):$failed"; exit 1; fi

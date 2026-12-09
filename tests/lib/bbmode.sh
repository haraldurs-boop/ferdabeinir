#!/bin/sh
# busybox mode for the test suites (8 Dec). Source it, then: fb_bbmode DIR [MOCKBIN]; at the end fb_bbmode_report DIR
# (prints FAIL lines, returns 1 if a phone script called a command the phone does not have on its PATH).
fb_bbmode() {
  _D=$1; _MB=${2:-$ROOT/tests/lib/mockbin}
  # busybox mode (8 Dec): with FB_TEST_BB = a PC build of the PHONE's busybox (tests/build_busybox.sh), every applet
  # (sh, flock, date, awk, sed, grep ...) comes from it, as on the phone; mocks still come first.
  _T_HOSTPATH=$PATH
  if [ -n "$FB_TEST_BB" ] && [ -x "$FB_TEST_BB" ]; then
    mkdir -p $_D/bbin
    # only the applets the phone really has on its PATH (tests/lib/phone-path.txt); host tools the harness itself needs
    # (node, mktemp ...) stay reachable after them. Anything else in a phone script must go through "$B applet".
    [ -r "$ROOT/tests/lib/phone-path.txt" ] || { echo "t.sh: no $ROOT/tests/lib/phone-path.txt" >&2; exit 2; }
    for _a in $(grep -v '^#' "$ROOT/tests/lib/phone-path.txt"); do
      "$FB_TEST_BB" --list | grep -qx "$_a" && ln -s "$FB_TEST_BB" $_D/bbin/$_a; done
    # "$B applet" must hit the mocks too (pidof, ip, iptables ...): a wrapper that prefers tests/lib/mockbin
    printf '#!/bin/sh\n[ -x "%s/$1" ] && { _m=$1; shift; exec "%s/$_m" "$@"; }\nexec "%s" "$@"\n' \
      "$_MB" "$_MB" "$FB_TEST_BB" > $_D/bbwrap; chmod +x $_D/bbwrap
    # every OTHER busybox applet name (date, touch, pidof, tee ...) gets a shim that records who called it: a call from a
    # phone script (rootfs/ or a copy under $_D/etc) would be "not found" on the phone. t_done fails on those.
    mkdir -p $_D/shim
    for _a in $("$FB_TEST_BB" --list); do
      [ -e $_D/bbin/$_a ] && continue; [ -e "$ROOT/tests/lib/mockbin/$_a" ] && continue
      case "$_a" in sh|ash|bash|"[") continue;; esac
      printf '#!/bin/sh\n_c=$(%s tr "\\000" " " < /proc/$PPID/cmdline 2>/dev/null)\n_s=$(echo "$_c" | %s awk "{ if (\\$1 ~ /(^|\\/)a?sh\\$/) print \\$2; else print \\$1 }"); case "$_s" in */mock/*) ;; *rootfs/etc/*|%s/etc/*) echo "%s <- $_c" >> %s/phone-missing.log;; esac\nPATH=%s exec %s "$@"\n' \
        "$FB_TEST_BB" "$FB_TEST_BB" "$_D" "$_a" "$_D" "$_T_HOSTPATH" "$_a" > $_D/shim/$_a; chmod +x $_D/shim/$_a
    done
    # mocks: those for commands ON the phone's PATH run as they are; the others (ping, pidof ...) run behind the same
    # recording shim, so a bare "ping" in a phone script is flagged even though a mock answers it
    mkdir -p $_D/mpath
    for _m in "$_MB"/*; do _a=${_m##*/}
      if [ -e $_D/bbin/$_a ] || ! "$FB_TEST_BB" --list | grep -qx "$_a"; then ln -s "$_m" $_D/mpath/$_a
      else
        printf '#!/bin/sh\n_c=$(%s tr "\\000" " " < /proc/$PPID/cmdline 2>/dev/null)\n_s=$(echo "$_c" | %s awk "{ if (\\$1 ~ /(^|\\/)a?sh\\$/) print \\$2; else print \\$1 }"); case "$_s" in */mock/*) ;; *rootfs/etc/*|%s/etc/*) echo "%s <- $_c" >> %s/phone-missing.log;; esac\nexec %s "$@"\n' \
          "$FB_TEST_BB" "$FB_TEST_BB" "$_D" "$_a" "$_D" "$_m" > $_D/mpath/$_a; chmod +x $_D/mpath/$_a
      fi
    done
    export FB_BUSYBOX=$_D/bbwrap PATH="$_D/mpath:$_D/bbin:$_D/shim:$PATH"
  fi
}
fb_bbmode_report() {
  [ -s "$1/phone-missing.log" ] || return 0
  sort -u "$1/phone-missing.log" | while read -r l; do echo "FAIL not on the phone's PATH (use \$B): $l"; done
  return 1
}

#!/bin/sh
# deploy.sh v2-install: static guarantees (it talks to the phone, so it is not run here).
ROOT=${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}; export ROOT
. "$ROOT/tests/lib/t.sh"
D="$ROOT/deploy.sh"
check "deploy.sh syntax" sh -n "$D"
check "v2-install arm is reachable (before the catch-all)" sh -c "awk '/^v2-install\\)/{v=NR} /^\\*\\)/{c=NR} END{exit !(v && c && v < c)}' '$D'"
check "v2-install gates on tests/run_all.sh" grep -q 'tests/run_all.sh >/tmp/v2-tests.log' "$D"
check "v2-install backs up to /var/backups/ferdabeinir-pre-v2" grep -q '/var/backups/ferdabeinir-pre-v2/' "$D"
check "v2-install writes rollback.sh on the phone" grep -q 'rollback.sh' "$D"
check "v2-install syntax-checks scripts ON THE PHONE before replacing" grep -q 'busybox sh -n /$f.v2new' "$D"
check "v2-install never touches boot, firmware, keys, wpa/ssh config" grep -q "grep -vE '^(boot|lib/firmware|etc/(wpa_supplicant|dropbear|ssl|update|wcnss|hostapd)/)'" "$D"
check "no extlinux/kernel writes in v2 code" sh -c "! grep -nE 'extlinux|mmcblk0p2[45]|/boot/' '$ROOT/rootfs/etc/fb/'*.sh"
check "rootfs files changed on the branch all pass busybox sh -n" sh -c "cd '$ROOT' && for f in \$(git diff --name-only \$(git rev-list --max-parents=0 HEAD) -- rootfs | grep -E '\.sh\$|/init\$|default.script\$'); do [ -f \"\$f\" ] || continue; busybox sh -n \"\$f\" || exit 1; done"
check "fbtext cross-compiles" sh -c "arm-linux-gnueabihf-gcc -static -O2 -o /tmp/fbt-chk.\$\$ '$ROOT/src-ui/fbtext/fbtext.c' -lm 2>/dev/null; r=\$?; rm -f /tmp/fbt-chk.\$\$; exit \$r"
check "webvakt cross-compiles" sh -c "arm-linux-gnueabihf-gcc -static -O2 -o /tmp/wv-chk.\$\$ '$ROOT/src-ui/web/webvakt.c' 2>/dev/null; r=\$?; rm -f /tmp/wv-chk.\$\$; exit \$r"
t_done

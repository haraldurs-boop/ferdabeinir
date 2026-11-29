#!/bin/sh
# One source of truth for the router (28 Nov): m1/rootfs is what the phone should have.
#   deploy.sh build            build our programs and copy them into m1/rootfs (static ARM)
#   deploy.sh check            compare the phone with m1/rootfs (scripts, config, programs); state files skipped
#   deploy.sh push FILE...     copy files (paths relative to m1/rootfs) to the phone, old copy kept in /etc/bak-allow,
#                              and restart what uses them (fbtext, webvakt, btvakt; scripts take effect on next run)
# Never copies secrets: only the files named, and check reads checksums only.
set -e
M=$(cd "$(dirname "$0")" && pwd); R=$M/rootfs; P=$(dirname "$M")
KEY=$M/keys/u2_ed25519; HOST=root@172.16.42.1
S="ssh -i $KEY -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o BatchMode=yes -o ConnectTimeout=8 $HOST"
CC="arm-linux-gnueabihf-gcc -static -O2 -Wall"
# files that are the router's own state, not source
STATE='etc/adblock-hours.txt|etc/localtz.txt|etc/netvakt-ok.txt|etc/qos-rates.txt|etc/oui-db.txt|etc/blocklist.hosts|etc/vitals.log|etc/ferdanet-usage|etc/fn-ctl|etc/fn-cap|etc/dev-names|etc/net-recipes|etc/portal-forms'

case "$1" in
build)
  (cd $M/src-ui/fbtext && $CC -o fbtext fbtext.c -lm 2>/dev/null) && cp $M/src-ui/fbtext/fbtext $R/usr/sbin/
  (cd $M/src-ui/web && $CC -o webvakt webvakt.c 2>/dev/null) && cp $M/src-ui/web/webvakt $R/usr/sbin/
  (cd $M/src-bt && $CC -o btvakt btvakt.c 2>/dev/null) && cp $M/src-bt/btvakt $R/usr/sbin/
  (cd $M/src-dns && $CC -I$P/src/openssl-arm/include -o dotfwd dotfwd.c $P/src/openssl-arm/lib/libssl.a $P/src/openssl-arm/lib/libcrypto.a -lpthread 2>/dev/null && arm-linux-gnueabihf-strip dotfwd) && cp $M/src-dns/dotfwd $R/usr/sbin/
  (cd $M/src-dns && $CC -I$P/src/openssl-arm/include -o nettest nettest.c $P/src/openssl-arm/lib/libssl.a $P/src/openssl-arm/lib/libcrypto.a -lpthread 2>/dev/null && arm-linux-gnueabihf-strip nettest) && cp $M/src-dns/nettest $R/usr/sbin/
  [ -x $P/src/iproute2/tc/tc.stripped ] && cp $P/src/iproute2/tc/tc.stripped $R/usr/sbin/tc
  mkdir -p $R/opt/browser-root/usr/local/bin && cp $P/browser/portalvafri $R/opt/browser-root/usr/local/bin/
  echo "built into $R" ;;
check)
  L="init $(cd $R && ls etc/*.sh etc/*.txt etc/*.conf etc/blocklist-allow 2>/dev/null | tr '\n' ' ') usr/sbin/fbtext usr/sbin/webvakt usr/sbin/btvakt usr/sbin/dotfwd usr/sbin/nettest usr/sbin/tc opt/browser-root/usr/local/bin/portalvafri"
  $S "cd / && /bin/busybox md5sum $L 2>/dev/null" < /dev/null | grep -vE " ($STATE)$" | while read h f; do
    if [ ! -f "$R/$f" ]; then echo "only on the phone: $f"
    elif [ "$(md5sum "$R/$f" | cut -d' ' -f1)" != "$h" ]; then echo "DIFFERENT: $f"; fi
  done
  for f in $L; do $S "[ -e /$f ]" < /dev/null || echo "only in m1/rootfs: $f"; done
  echo "check done" ;;
push)
  shift
  for f in "$@"; do
    [ -f "$R/$f" ] || { echo "no such file: $R/$f"; exit 1; }
    case "$f" in */web.pass|*/httpd.conf|*/wpa_supplicant.conf|*/hostapd-ap.conf|*/hostapd/*) echo "refusing secret file $f"; exit 1;; esac
    $S "mkdir -p /etc/bak-allow; [ -f /$f ] && cp -p /$f /etc/bak-allow/${f##*/}.prev; cat > /$f.new && chmod 755 /$f.new && mv /$f.new /$f" < "$R/$f"
    case "$f" in
      usr/sbin/fbtext) $S 'for p in $(/bin/busybox pidof fbtext); do kill $p; done; sleep 1; (setsid /usr/sbin/fbtext </dev/null >/var/log/fbtext.log 2>&1 &)' < /dev/null ;;
      usr/sbin/webvakt) $S 'kill $(/bin/busybox pidof webvakt); sleep 1; (setsid /usr/sbin/webvakt </dev/null >/var/log/webvakt.log 2>&1 &)' < /dev/null ;;
      usr/sbin/btvakt) $S 'kill $(/bin/busybox pidof btvakt) 2>/dev/null; true' < /dev/null ;;   # bt.sh restarts it when Bluetooth is on
      etc/*.txt|etc/*.conf|etc/ssl/*|etc/blocklist-allow) $S "chmod 644 /$f" < /dev/null ;;
      etc/keepalive.sh|etc/ids.sh|etc/status.sh|etc/wifiwatch.sh|etc/failover.sh|etc/dnsvakt.sh|etc/storage.sh|etc/charge-ctl.sh|etc/battery-guard.sh|etc/thermal-guard.sh|etc/powersave.sh)
        n=${f##*/}; n=${n%.sh}; $S "[ -x /etc/restart-loop.sh ] && /bin/sh /etc/restart-loop.sh $n" < /dev/null; echo "  restarted loop $n" ;;   # 29 Nov: loops keep old code
    esac
    echo "pushed $f"
  done ;;
test)
  sh $M/tests/bench.sh ;;   # 29 Nov: run after every push
*) echo "usage: deploy.sh build | check | push FILE... | test"; exit 2 ;;
esac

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
  (cd $M/src-ui/abp2webkit && $CC -o abp2webkit abp2webkit.c 2>/dev/null) && cp $M/src-ui/abp2webkit/abp2webkit $R/usr/sbin/
  [ -x $P/src/iproute2/tc/tc.stripped ] && cp $P/src/iproute2/tc/tc.stripped $R/usr/sbin/tc
  mkdir -p $R/opt/browser-root/usr/local/bin && cp $P/browser/portalvafri $R/opt/browser-root/usr/local/bin/
  echo "built into $R" ;;
check)
  L="init $(cd $R && ls etc/*.sh etc/*.txt etc/*.conf etc/blocklist-allow 2>/dev/null | tr '\n' ' ') usr/sbin/fbtext usr/sbin/webvakt usr/sbin/btvakt usr/sbin/dotfwd usr/sbin/nettest usr/sbin/abp2webkit usr/sbin/tc opt/browser-root/usr/local/bin/portalvafri"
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
      etc/fb/state.sh|etc/keepalive.sh|etc/ids.sh|etc/status.sh|etc/wifiwatch.sh|etc/failover.sh|etc/dnsvakt.sh|etc/storage.sh|etc/charge-ctl.sh|etc/battery-guard.sh|etc/thermal-guard.sh|etc/powersave.sh)
        n=${f##*/}; n=${n%.sh}; $S "[ -x /etc/restart-loop.sh ] && /bin/sh /etc/restart-loop.sh $n" < /dev/null; echo "  restarted loop $n" ;;   # 29 Nov: loops keep old code
    esac
    echo "pushed $f"
  done ;;
test)
  sh $M/tests/bench.sh ;;   # 29 Nov: run after every push
v2-install)
  # Ferðabeinir v2 (8 Dec): install every file changed on branch feat/ferdabeinir-v2 since the baseline commit.
  # Gate: ./tests/run_all.sh must be green. Backup of the phone's current copies in
  # /var/backups/ferdabeinir-pre-v2/<stamp>/ with a rollback.sh next to them; each script is syntax-checked ON THE
  # PHONE (busybox sh -n) before it replaces the old one. Never touches boot (p25/extlinux), kernel or keys.
  [ "$2" = --no-tests ] || { sh $M/tests/run_all.sh >/tmp/v2-tests.log 2>&1 || { echo "tests not green (see /tmp/v2-tests.log): refusing"; exit 1; }; echo "tests: ALL GREEN"; }
  BASE=$(cd $M && git rev-list --max-parents=0 HEAD)
  # binaries first (deploy.sh build hides compile errors: compile-check explicitly)
  (cd $M/src-ui/fbtext && $CC -o /tmp/v2-fbtext fbtext.c -lm) || { echo "fbtext does not compile"; exit 1; }
  (cd $M/src-ui/web && $CC -o /tmp/v2-webvakt webvakt.c) || { echo "webvakt does not compile"; exit 1; }
  cp /tmp/v2-fbtext $R/usr/sbin/fbtext; cp /tmp/v2-webvakt $R/usr/sbin/webvakt
  F=$(cd $M && git diff --name-only $BASE HEAD -- rootfs | sed 's#^rootfs/##' | grep -vE '^(boot|lib/firmware|etc/(wpa_supplicant|dropbear|ssl|update|wcnss|hostapd)/)' || true)
  F="$F usr/sbin/fbtext usr/sbin/webvakt"
  # an install that stopped half way left INCOMPLETE in its backup dir: reuse that dir and back up only files it
  # does not hold yet, so rollback.sh always restores the ORIGINALS (not files the first attempt already replaced)
  OLDBK=$($S 'for d in /var/backups/ferdabeinir-pre-v2/*/; do [ -f "$d/INCOMPLETE" ] && echo "${d%/}"; done | /bin/busybox tail -n 1' < /dev/null)
  if [ -n "$OLDBK" ]; then BK=$OLDBK; STAMP=${BK##*/}; else STAMP=$(date -u +%Y%m%d-%H%M%S); BK=/var/backups/ferdabeinir-pre-v2/$STAMP; fi
  echo "backup on the phone: $BK"
  $S "mkdir -p $BK && : > $BK/INCOMPLETE && touch $BK/FILES.list && cd / && L=''; for f in $(echo $F); do grep -qxF \$f $BK/FILES.list && continue; if [ -e \$f ]; then L=\"\$L \$f\"; else echo \$f >> $BK/NEW.list; fi; done; [ -n \"\$L\" ] && /bin/busybox tar -cf - \$L | (cd $BK && /bin/busybox tar -xf -); for f in $(echo $F); do echo \$f; done >> $BK/FILES.list; /bin/busybox sort -u $BK/FILES.list -o $BK/FILES.list; /bin/busybox tr '\\n' ' ' < $BK/FILES.list > $BK/FILES" < /dev/null
  # every listed file must be backed up or recorded as new; otherwise rollback.sh would delete an original
  $S "cd $BK && for f in \$(cat FILES.list); do [ -e \$f ] || grep -qxF \$f NEW.list 2>/dev/null || { echo NOT-BACKED-UP \$f; exit 1; }; done" < /dev/null || { echo "backup incomplete: refusing"; exit 1; }
  # rollback.sh on the phone: put every backed-up file back, remove files that did not exist before
  $S "cat > $BK/rollback.sh && chmod 755 $BK/rollback.sh" <<RB
#!/bin/sh
# Ferðabeinir v2 rollback (made $STAMP): restore the files as they were before v2-install.
cd $BK || exit 1
for f in \$(cat FILES); do if [ -e "\$f" ]; then /bin/busybox mkdir -p "/\$(/bin/busybox dirname \$f)"; cp -p "\$f" "/\$f.rb" && mv "/\$f.rb" "/\$f"; elif grep -qxF "\$f" NEW.list 2>/dev/null; then rm -f "/\$f"; fi; done   # only files v2 ADDED are removed
rm -f /usr/sbin/fb-ctl /usr/sbin/fb-incident
sync; echo "rolled back to the state of $STAMP; reboot (or restart the loops) to run the old code"
RB
  for f in $F; do
    [ -f "$R/$f" ] || continue
    $S "/bin/busybox mkdir -p /\$(/bin/busybox dirname $f) && cat > /$f.v2new" < "$R/$f"
    case "$f" in
      *.sh|init|usr/share/udhcpc/default.script)
        $S "/bin/busybox sh -n /$f.v2new" < /dev/null || { echo "SYNTAX FAIL on the phone: $f (left the old one)"; $S "rm -f /$f.v2new" < /dev/null; exit 1; } ;;
    esac
    $S "chmod 755 /$f.v2new; mv /$f.v2new /$f" < /dev/null; echo "  installed $f"
  done
  $S 'ln -sf /etc/fb/ctl.sh /usr/sbin/fb-ctl; ln -sf /etc/fb/incident.sh /usr/sbin/fb-incident; chmod 755 /etc/fb/*.sh
      mkdir -p /var/log/fb-incidents/queue /run/fb; [ -e /var/lib/fb-incidents ] || ln -s /var/log/fb-incidents /var/lib/fb-incidents
      [ -f /etc/state.sh ] && rm -f /etc/state.sh' < /dev/null
  # restart what runs the changed code (loops keep their old code otherwise)
  for f in $F; do case "$f" in
    etc/keepalive.sh|etc/ids.sh|etc/status.sh|etc/wifiwatch.sh|etc/failover.sh|etc/dnsvakt.sh|etc/storage.sh|etc/charge-ctl.sh|etc/battery-guard.sh|etc/thermal-guard.sh)
      n=${f##*/}; n=${n%.sh}; $S "/bin/sh /etc/restart-loop.sh $n" < /dev/null; echo "  restarted $n" ;;
  esac; done
  $S "/bin/sh /etc/restart-loop.sh state" < /dev/null; echo "  started state.sh"
  $S 'for p in $(/bin/busybox pidof fbtext); do kill $p; done; sleep 1; (setsid /usr/sbin/fbtext </dev/null >>/var/log/fbtext.log 2>&1 &)
      for p in $(/bin/busybox pidof webvakt); do kill $p; done; sleep 1; (setsid /usr/sbin/webvakt </dev/null >>/var/log/webvakt.log 2>&1 &)' < /dev/null
  printf '#!/bin/sh\n# undo the last v2-install on the phone\nexec ssh -i %s -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR %s "sh %s/rollback.sh"\n' "$KEY" "$HOST" "$BK" > $M/rollback.sh
  chmod 755 $M/rollback.sh
  $S "rm -f $BK/INCOMPLETE" < /dev/null
  echo "v2 installed. Undo: ./rollback.sh (runs $BK/rollback.sh on the phone)" ;;
*) echo "usage: deploy.sh build | check | push FILE... | test | v2-install"; exit 2 ;;
esac

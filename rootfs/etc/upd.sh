#!/bin/sh
# Software updates for the travel router, signed with the project's Ed25519 key.
#
#   upd.sh          loop (started by init): health check after an update, first check 10 min after
#                   boot, then every 24 h; also watches /run/update-cmd ("apply", "check") from screen and web
#   upd.sh check    check now      upd.sh apply    install the offered update now
#
# Source:  /etc/update/source (base URL) serves manifest.txt, manifest.sig and the package.
# Trust:   manifest.sig must be a valid Ed25519 signature by /etc/update/pubkey (upd-verify);
#          the package must match the size and SHA-256 written in the signed manifest. HTTPS
#          certificates are not checked by busybox wget, so the signature is what counts.
# Rules:   never older than /etc/update/version (no downgrade); kind=files only installs regular
#          files under etc/ usr/sbin/ usr/bin/ usr/share/ lib/modules/ lib/firmware/ and /init;
#          kind=kernel is never installed here: the screen says to plug the router into a computer.
# Safety:  replaced files are backed up first; after the reboot Ferdanet, DNS, the web page and
#          the screen must all be up within 5 min, or the backup goes back and it reboots again.
#
# Manifest (key=value lines):
#   format=1  version=2026112601  kind=files|kernel  severity=sec|opt
#   summary=<one line, Icelandic>  package=<file name>  size=<bytes>  sha256=<hex>
B=/bin/busybox
export PATH=/bin:/sbin:/usr/sbin:/usr/bin
D=/etc/update
W=/var/tmp/upd
BK=/var/lib/update
ST=/run/update-status.txt
ev() { /bin/sh /etc/ev.sh "$*"; }
status() { echo "$1|$2" > $ST.tmp && $B mv $ST.tmp $ST; }
val() { $B sed -n "s/^$1=//p" "$2" | $B head -n 1; }

fetch_manifest() {   # -> $W/manifest.txt verified, or return 1
  src=$($B cat $D/source 2>/dev/null)
  [ -n "$src" ] || return 1
  rm -rf $W; mkdir -p $W
  if ! e=$($B timeout 60 $B wget -q -T 20 -O $W/manifest.txt "$src/manifest.txt" 2>&1); then
    case "$e" in *" 404"*) return 3;; esac   # the update source is not published yet (28 Nov)
    return 1
  fi
  $B timeout 60 $B wget -q -T 20 -O $W/manifest.sig "$src/manifest.sig" 2>/dev/null || return 1
  if ! /usr/sbin/upd-verify "$($B cat $D/pubkey)" $W/manifest.txt $W/manifest.sig >/dev/null 2>&1; then
    ev "Uppfærslur: undirskrift ógild, uppfærslu hafnað"; return 2
  fi
  [ "$(val format $W/manifest.txt)" = 1 ] || return 1
  return 0
}

check() {
  [ -f /run/flight ] && return 0
  fetch_manifest; r=$?
  t=$($B date -u +%H:%M)
  echo "$($B date +%s) $r" > /run/update-last-check   # 29 Nov: shown on "Kerfi og uppfærslur" (0 = reached)
  if [ $r = 2 ]; then status fail "Uppfærsla hafnað: ógild undirskrift"; return 1; fi
  if [ $r = 3 ]; then status none "Uppfærslur: veitan er ekki komin í loftið enn"; return 1; fi
  if [ $r != 0 ]; then
    # no line at all while the last good check (or install) is less than a day old
    last=$($B cat $D/last-ok 2>/dev/null); now=$($B date +%s)
    if [ $((now - ${last:-0})) -gt 86400 ]; then status none "Uppfærslur: ekki náðst í þær í sólarhring"; else rm -f $ST; fi
    return 1
  fi
  $B date +%s > $D/last-ok
  new=$(val version $W/manifest.txt); cur=$($B cat $D/version 2>/dev/null)
  case "$new" in ''|*[!0-9]*) status fail "Uppfærsluskrá ógild"; return 1;; esac
  if [ "$new" -le "${cur:-0}" ]; then status none "Kerfið er uppfært · athugað $t"; rm -f /run/update-kind; return 0; fi
  if [ "$new" = "$($B cat $D/rejected 2>/dev/null)" ]; then status none "Útgáfa $new virkaði ekki · athugað $t"; return 0; fi
  sev=$(val severity $W/manifest.txt); kind=$(val kind $W/manifest.txt); sum=$(val summary $W/manifest.txt | $B cut -c1-60)
  echo "$kind" > /run/update-kind
  if [ "$kind" = kernel ]; then
    status sec "Kjarnauppfærsla: tengdu beininn við tölvu"
  elif [ "$sev" = sec ]; then status sec "Öryggisuppfærsla: $sum"
  else status opt "Uppfærsla: $sum"; fi
  [ -f /run/update-announced-$new ] || { ev "Uppfærslur: ný útgáfa $new til staðar ($sev): $sum"; : > /run/update-announced-$new; }
}

apply() {
  status busy "Sæki uppfærslu..."
  fetch_manifest || { status fail "Uppfærsla mistókst: náði ekki í lýsingu"; return 1; }
  M=$W/manifest.txt
  new=$(val version $M); cur=$($B cat $D/version 2>/dev/null); kind=$(val kind $M)
  case "$new" in ''|*[!0-9]*) status fail "Uppfærsluskrá ógild"; return 1;; esac
  [ "$new" -gt "${cur:-0}" ] || { status none "Kerfið er uppfært"; return 0; }
  [ "$kind" = files ] || { status sec "Kjarnauppfærsla: tengdu beininn við tölvu"; return 1; }
  pkg=$(val package $M); size=$(val size $M); sha=$(val sha256 $M)
  case "$pkg" in ''|*/*|*..*) status fail "Uppfærsluskrá ógild"; return 1;; esac
  $B timeout 600 $B wget -q -T 30 -O $W/pkg.tar "$($B cat $D/source)/$pkg" 2>/dev/null
  [ "$($B stat -c %s $W/pkg.tar 2>/dev/null)" = "$size" ] || { status fail "Uppfærsla mistókst: rangt niðurhal"; ev "Uppfærslur: niðurhal mistókst"; return 1; }
  [ "$($B sha256sum $W/pkg.tar | $B cut -d' ' -f1)" = "$sha" ] || { status fail "Uppfærsla hafnað: gátsumma passar ekki"; ev "Uppfærslur: gátsumma passaði ekki, hafnað"; return 1; }
  # every entry: a regular file or a directory, relative, no "..", under an allowed place
  $B tar -tvf $W/pkg.tar > $W/list 2>/dev/null || { status fail "Uppfærslupakki ógildur"; return 1; }
  bad=$($B awk '{t = substr($1, 1, 1); p = $NF; sub(/^\.\//, "", p)
        if (t != "-" && t != "d") { print; next }
        if (p ~ /^\// || p ~ /(^|\/)\.\.(\/|$)/) { print; next }
        if (p !~ /^(etc|usr\/sbin|usr\/bin|usr\/share|lib\/modules|lib\/firmware)(\/|$)/ && p != "init") print }' $W/list)
  [ -z "$bad" ] || { status fail "Uppfærslupakki ógildur"; ev "Uppfærslur: pakki með óleyfilegum skrám, hafnað"; return 1; }
  mkdir -p $W/new && $B tar -xf $W/pkg.tar -C $W/new || { status fail "Uppfærslupakki ógildur"; return 1; }
  status busy "Set upp uppfærslu..."
  rm -rf $BK; mkdir -p $BK/files
  : > $BK/added
  (cd $W/new && $B find . -type f | $B sed 's|^\./||') > $W/files
  while read -r f; do
    if [ -e "/$f" ]; then mkdir -p "$BK/files/$($B dirname "$f")"; cp -p "/$f" "$BK/files/$f"; else echo "$f" >> $BK/added; fi
  done < $W/files
  cp "$D/version" $BK/version
  while read -r f; do
    mkdir -p "/$($B dirname "$f")"
    cp -p "$W/new/$f" "/$f.updnew" && $B mv "/$f.updnew" "/$f"
  done < $W/files
  echo "$new" > $D/version
  echo "$cur" > $D/pending
  ev "Uppfærslur: útgáfa $new sett upp, endurræsi"
  status busy "Endurræsi eftir uppfærslu..."
  sync; $B sleep 2; echo b > /proc/sysrq-trigger
}

healthy() {
  $B pidof hostapd >/dev/null || return 1
  $B pidof webvakt >/dev/null || return 1
  $B pidof fbtext >/dev/null || return 1
  [ "$($B nslookup doubleclick.net 127.0.0.1 2>/dev/null | $B awk '/^Address/{a=$2} END{print a}')" = 0.0.0.0 ] || return 1
  return 0
}

after_update() {   # first boot after apply: keep it, or put the old files back
  [ -f $D/pending ] || return 0
  new=$($B cat $D/version); t=0
  while [ $t -lt 300 ]; do
    if healthy; then
      rm -f $D/pending; rm -rf $BK $W; $B date +%s > $D/last-ok
      ( $B sleep 300; /bin/sh /etc/selfcheck.sh ) </dev/null >/dev/null 2>&1 &   # full self-test after an update
      ev "Uppfærslur: útgáfa $new virkar, uppfærslu lokið"; status none "Uppfærsla $new tókst"; return 0
    fi
    $B sleep 15; t=$((t + 15))
  done
  ev "Uppfærslur: útgáfa $new virkaði ekki (Ferdanet, DNS eða skjár), set fyrri útgáfu aftur inn"
  (cd $BK/files && $B find . -type f | $B sed 's|^\./||') | while read -r f; do
    cp -p "$BK/files/$f" "/$f.updold" && $B mv "/$f.updold" "/$f"
  done
  while read -r f; do [ -n "$f" ] && rm -f "/$f"; done < $BK/added
  cp $BK/version $D/version
  rm -f $D/pending
  echo "$new" > $D/rejected      # do not offer the same version again
  sync; $B sleep 2; echo b > /proc/sysrq-trigger
}

case "$1" in
  check) check; exit $? ;;
  apply) apply; exit $? ;;
esac
after_update
w=0; while [ $w -lt 120 ] && [ ! -f /run/update-cmd ]; do $B sleep 5; w=$((w + 1)); done   # 10 min, or a command from the screen
next=0
while true; do
  now=$($B cut -d. -f1 /proc/uptime)
  if [ "$now" -ge "$next" ]; then check; next=$((now + 86400)); fi
  if [ -f /run/update-cmd ]; then
    c=$($B cat /run/update-cmd); rm -f /run/update-cmd
    [ "$c" = check ] && { check; next=$((now + 86400)); }   # "Leita núna" on the screen
    if [ "$c" = apply ]; then
      if [ "$($B cat /run/update-kind 2>/dev/null)" = kernel ]; then :; else apply; fi
    fi
  fi
  $B sleep 5
done

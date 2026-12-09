#!/bin/sh
# Verified HTTPS download (3 Dec, owner-approved): the router's busybox wget does NOT check TLS certificates, so anything
# whose content we trust (blocklists) is fetched with curl + the CA bundle from the Alpine chroot /data/browser-wpe
# (apk packages "curl" and "ca-certificates", listed in the chroot's /etc/apk/world).
#   fetch.sh URL OUTFILE [MAXSECS]     MAXSECS = whole-transfer limit, default 120
#   fetch.sh --check                   0 if the chroot, curl and the CA bundle are all there, else 2 (nothing downloaded)
#   fetch.sh --raw MAXSECS CURLARGS... 3 Dec: the same chroot/mount/lock/TLS setup for other callers (notify.sh): runs curl with
#                                      our fixed safety options plus CURLARGS, curl's stdout is our stdout. Files named in
#                                      CURLARGS (-H @file, --data-binary @file) must be given as paths INSIDE the chroot
#                                      (/tmp/...) so the caller can keep secrets (tokens) off the command line. No redirects.
# Exit codes: 0 ok (OUTFILE is complete); 1 download/TLS failed; 2 chroot, curl or CA bundle missing; 3 clock not plausible;
#             4 bad arguments or no lock. The reason goes to /run/fetch.why (one line, English) for the caller's event.
# There is NO fallback: no chroot / no curl / no CA file / bad certificate = failure, and the callers (adblock-strong.sh,
# blocklist-update.sh, browserfilter-update.sh) keep their last good list and log an event. Never fall back to wget here.
# curl: https only (also for redirects), TLS 1.2 or newer, certificate and host name verified against the chroot's CA file,
# at most 5 redirects, --max-time, --fail (HTTP errors are failures), size cap 40 MB (callers check the real limits).
# The file is written to a temp file inside the chroot (/tmp there), then moved to OUTFILE.part and renamed, so OUTFILE
# only ever appears complete. OUTFILE is removed first: a failed run leaves no stale file the caller could mistake for new.
# CLOCK: certificate validity needs a sane clock (no RTC on this board). The new clock rules (clock.sh: NTP first,
# HTTP Date only for small corrections, no persisted unverified jumps) are what make this reliable; with an unset clock
# (before 1 Jan 2026) we refuse here, and a clock that is a day or two off still passes the certificate dates.
# Later this same curl+CA also makes DNS over HTTPS possible (a DoH forwarder), which works on networks that block port 853.
# 3 Dec (owner decision D): names are resolved through OUR dnsmasq (127.0.0.1: DoT, ad filter), never through the uplink's own
# resolv.conf: /etc/resolv.conf of the chroot is bind-mounted from /run/fetch-resolv.conf ("nameserver 127.0.0.1"). Exception:
# while the browser is open its own mount (the router's resolv.conf) is used as it is and left alone, see below.
# The list hosts must therefore resolve through dnsmasq: they are in /etc/blocklist-allow and in the MUST_RESOLVE checks of
# blocklist-update.sh / adblock-strong.sh. Downloads never run in captive mode (the callers check /run/captive; so do we).
# Mounts: curl needs only /dev (and a resolv.conf). Only what is missing is bind-mounted, and only that is unmounted again.
# When the browser is open (/run/browser-active) its own mounts are used as they are and left alone (browser.sh unmounts them
# twice at close); never unmount anything while the browser runs.
B=/bin/busybox
WL=/data/browser-wpe
CA=/etc/ssl/certs/ca-certificates.crt          # path inside the chroot
why() { echo "$*" > /run/fetch.why 2>/dev/null; echo "fetch.sh: $*" >&2; }
Y2026=1767225600

have_tools() {
  [ -d $WL/usr ] || { why "chroot $WL vantar"; return 2; }
  [ -x $WL/usr/bin/curl ] || { why "curl vantar í chroot (apk add curl)"; return 2; }
  [ -s $WL$CA ] || { why "CA-skrá vantar í chroot (apk add ca-certificates)"; return 2; }
  return 0
}
if [ "$1" = "--check" ]; then have_tools; exit $?; fi

RAW=0
if [ "$1" = "--raw" ]; then RAW=1; MAX=${2:-30}; shift 2; case "$MAX" in ''|*[!0-9]*) MAX=30;; esac
else
  URL=$1; OUT=$2; MAX=${3:-120}
  case "$URL" in https://*) ;; *) why "aðeins https-slóðir leyfðar"; exit 4;; esac
  case "$MAX" in ''|*[!0-9]*) MAX=120;; esac
  [ -n "$OUT" ] || { why "OUTFILE vantar"; exit 4; }
  rm -f "$OUT" "$OUT.part"
fi
[ $RAW = 0 ] && [ -f /run/captive ] && { why "innskráningarhamur: engin sókn"; exit 1; }   # downloads never in captive mode (notify.sh --raw may: the tunnel can be up)
have_tools || exit $?
[ "$($B date +%s)" -ge $Y2026 ] || { why "klukkan er ekki rétt stillt (TLS-vottorð)"; exit 3; }

# one fetch at a time (the mounts below are shared); wait up to 60 s for another one
LOCK=/run/fetch.lock; n=0
until $B mkdir $LOCK 2>/dev/null; do
  p=$($B cat $LOCK/pid 2>/dev/null)
  if [ -z "$p" ] || [ ! -d /proc/$p ]; then rm -rf $LOCK; continue; fi
  n=$((n + 1)); [ $n -ge 60 ] && { why "önnur sókn í gangi"; exit 4; }; $B sleep 1
done
echo $$ > $LOCK/pid
MOUNTED=""; TMP=fetch.$$
cleanup() {
  if [ ! -e /run/browser-active ]; then for m in $MOUNTED; do $B umount $WL/$m 2>/dev/null; done; fi
  MOUNTED=""; rm -f $WL/tmp/$TMP; rm -rf $LOCK
}
trap 'cleanup; exit 1' INT TERM
mnt() {   # $1 = mount point inside the chroot, $2 = source; only when nothing is mounted there yet
  $B grep -q " $WL/$1 " /proc/mounts || { $B mount -o bind "$2" $WL/$1 && MOUNTED="$MOUNTED $1"; }
}
# /dev: only if the chroot has no usable device nodes of its own
if [ ! -c $WL/dev/null ] || [ ! -c $WL/dev/urandom ]; then mnt dev /dev || { why "mount /dev mistókst"; cleanup; exit 1; }; fi
# resolver: ALWAYS our own dnsmasq on 127.0.0.1 (3 Dec, D), not the uplink's DNS; the mount is only skipped when something is
# mounted there already (the browser's, see above)
if ! $B grep -q " $WL/etc/resolv.conf " /proc/mounts; then
  $B mkdir -p $WL/etc $WL/tmp; [ -e $WL/etc/resolv.conf ] || : > $WL/etc/resolv.conf
  echo "nameserver 127.0.0.1" > /run/fetch-resolv.conf
  mnt etc/resolv.conf /run/fetch-resolv.conf || { why "mount resolv.conf mistókst"; cleanup; exit 1; }
fi
$B mkdir -p $WL/tmp; chmod 1777 $WL/tmp 2>/dev/null

if [ $RAW = 1 ]; then
  $B timeout $((MAX + 15)) $B chroot $WL /usr/bin/env -i PATH=/usr/bin:/bin HOME=/tmp \
    /usr/bin/curl --silent --show-error --fail --proto =https --tlsv1.2 --max-time "$MAX" --connect-timeout 10 \
    --cacert $CA --noproxy '*' "$@" 2>/run/fetch.err
  rc=$?
  [ $rc -eq 0 ] || why "curl mistókst (kóði $rc: $($B tr '\n' ' ' < /run/fetch.err 2>/dev/null | $B head -c 120))"
  rm -f /run/fetch.err; cleanup
  [ $rc -eq 0 ] && { rm -f /run/fetch.why; exit 0; }
  exit 1
fi
$B timeout $((MAX + 15)) $B chroot $WL /usr/bin/env -i PATH=/usr/bin:/bin HOME=/tmp \
  /usr/bin/curl --silent --show-error --fail --proto =https --proto-redir =https --tlsv1.2 \
  --location --max-redirs 5 --max-time "$MAX" --connect-timeout 20 --max-filesize 40000000 \
  --cacert $CA --noproxy '*' --output /tmp/$TMP "$URL" 2>/run/fetch.err
rc=$?
if [ $rc -ne 0 ] || [ ! -s $WL/tmp/$TMP ]; then
  why "curl mistókst (kóði $rc: $($B tr '\n' ' ' < /run/fetch.err 2>/dev/null | $B head -c 120))"
  cleanup; exit 1
fi
$B mv $WL/tmp/$TMP "$OUT.part" && $B mv "$OUT.part" "$OUT" || { why "gat ekki fært skrána á $OUT"; rm -f "$OUT.part"; cleanup; exit 1; }
rm -f /run/fetch.why /run/fetch.err
cleanup; exit 0

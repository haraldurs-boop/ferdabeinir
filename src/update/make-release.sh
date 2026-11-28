#!/bin/sh
# Make a signed update for the travel router.
#   make-release.sh VERSION SEVERITY "SUMMARY" OUTDIR FILE...     (kind=files)
#   make-release.sh VERSION SEVERITY "SUMMARY" OUTDIR --kernel     (kind=kernel: no package)
# VERSION: YYYYMMDDNN, larger than the routers' /etc/update/version. SEVERITY: sec | opt.
# FILE: paths relative to m1/rootfs (e.g. etc/upd.sh usr/sbin/fbtext). Signs with m1/keys/update_ed25519.pem.
set -e
HERE=$(cd "$(dirname "$0")" && pwd); ROOT=$HERE/../rootfs; KEY=$HERE/../keys/update_ed25519.pem
V=$1; SEV=$2; SUM=$3; OUT=$4; shift 4
case "$V" in [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]) ;; *) echo "bad version"; exit 1;; esac
case "$SEV" in sec|opt) ;; *) echo "bad severity"; exit 1;; esac
mkdir -p "$OUT"
if [ "$1" = --kernel ]; then
  printf 'format=1\nversion=%s\nkind=kernel\nseverity=%s\nsummary=%s\n' "$V" "$SEV" "$SUM" > "$OUT/manifest.txt"
else
  PKG=ferdabeinir-$V.tar
  (cd "$ROOT" && tar --owner=0 --group=0 --format=ustar -cf "$OUT/$PKG" "$@")
  SIZE=$(stat -c %s "$OUT/$PKG"); SHA=$(sha256sum "$OUT/$PKG" | cut -d' ' -f1)
  printf 'format=1\nversion=%s\nkind=files\nseverity=%s\nsummary=%s\npackage=%s\nsize=%s\nsha256=%s\n' \
    "$V" "$SEV" "$SUM" "$PKG" "$SIZE" "$SHA" > "$OUT/manifest.txt"
fi
openssl pkeyutl -sign -inkey "$KEY" -rawin -in "$OUT/manifest.txt" -out "$OUT/manifest.sig"
cat "$OUT/manifest.txt"

#!/bin/sh
# Build a PC (x86) busybox from the phone's own busybox source and .config (../src/busybox), so the test suite can run
# the phone scripts with the same applets and options as the phone (8 Dec: busybox flock has no -w; the PC's GNU flock
# hid that). Output: tests/.bb/busybox (not in git). run_all.sh uses it when present.
set -e
cd "$(dirname "$0")/.."; M=$(pwd); SRC=$M/../src/busybox; W=$(mktemp -d /tmp/fbbb.XXXXXX)
[ -f "$SRC/.config" ] || { echo "no $SRC/.config"; exit 1; }
cp -a "$SRC" "$W/bb"; cd "$W/bb"; make clean >/dev/null 2>&1 || true
yes "" | make oldconfig >/dev/null 2>&1
make -j"$(nproc)" CROSS_COMPILE= CC=gcc busybox >/dev/null 2>&1
mkdir -p "$M/tests/.bb"; cp busybox "$M/tests/.bb/busybox"; rm -rf "$W"; echo "built $M/tests/.bb/busybox"

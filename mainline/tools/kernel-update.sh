#!/bin/sh
# Bring the router's mainline kernel up to a newer msm89x7-mainline release in one go (28 Nov).
#   kernel-update.sh BRANCH          e.g. msm89x7/7.2.1   (a branch of github.com/msm89x7-mainline/linux)
#   kernel-update.sh BRANCH --test   also boot it once from RAM through lk2nd (phone in lk2nd fastboot)
# Steps: fetch -> rebase our yamcha patches onto BRANCH (stops on conflicts) -> config (msm8916_defconfig +
# yamcha fragments) -> build -> size check (lk2nd loads the dtb at +52 MiB) -> modules tarball -> boot images:
#   out/BOOT.img        the mainline image (Image.gz + dtb + initramfs)
#   out/BOOT-lk2nd.img  lk2nd padded to 512 KiB + that image = what goes on the boot partition
#   out/modules.tar     /lib/modules/<release> for the root file system (install it BEFORE flashing)
# It never flashes: installing is "deploy modules, then dd BOOT-lk2nd.img to boot" with the owner's approval,
# and the old image stays in kernel-study/ (3.18 is always on recovery as the fallback).
set -e
B=${1:?usage: kernel-update.sh BRANCH [--test]}
P=$(cd "$(dirname "$0")/.." && pwd); K=$P/src/linux-msm89x7; OUT=$P/kernel-study/update-$(echo "$B" | tr '/' '-')
X="make -C $K ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu-"
mkdir -p "$OUT"
cd "$K"
git fetch origin "$B"
OLD=$(git rev-parse yamcha); git tag -f "yamcha-before-$(echo "$B" | tr '/' '-')" "$OLD"
echo "== rebasing $(git rev-list --count origin/msm89x7/7.1.3..yamcha) patches onto origin/$B"
git checkout -q yamcha
if ! git rebase --onto "origin/$B" origin/msm89x7/7.1.3 yamcha; then
  echo "CONFLICT: fix it in $K (git status), then 'git rebase --continue' and run this again; 'git rebase --abort' undoes"; exit 1
fi
$X msm8916_defconfig yamcha.config yamcha-debug.config >/dev/null
$X -j"$(nproc)" Image.gz dtbs modules >"$OUT/build.log" 2>&1 || { echo "BUILD FAILED: $OUT/build.log"; tail -20 "$OUT/build.log"; exit 1; }
R=$(cat include/config/kernel.release)
sz=$(python3 -c "import struct;print(struct.unpack('<Q',open('arch/arm64/boot/Image','rb').read(24)[16:24])[0])")
[ "$sz" -lt $((0x3400000)) ] || { echo "Image too big for lk2nd ($sz)"; exit 1; }
rm -rf "$OUT/mods"; $X INSTALL_MOD_PATH="$OUT/mods" INSTALL_MOD_STRIP=1 modules_install >/dev/null
rm -f "$OUT/mods/lib/modules/$R/build" "$OUT/mods/lib/modules/$R/source"
tar -C "$OUT/mods" -cf "$OUT/modules.tar" "lib/modules/$R"
sh "$P/kernel-study/mk-m4-boot.sh" "$OUT/BOOT.img" "$P/kernel-study/m6-initramfs/m6-initramfs.cpio.gz" >/dev/null
L=$P/kernel-study/lk2nd-yamcha-C.img
{ cat "$L"; head -c $((512 * 1024 - $(stat -c %s "$L"))) /dev/zero; cat "$OUT/BOOT.img"; } > "$OUT/BOOT-lk2nd.img"
echo "== $R ready in $OUT (image_size $(printf 0x%x "$sz"))"
sha256sum "$OUT/BOOT-lk2nd.img" "$OUT/modules.tar"
if [ "$2" = --test ]; then
  echo "== booting once from RAM (lk2nd fastboot); the phone falls back to the installed kernel on the next reboot"
  fastboot boot "$OUT/BOOT.img"
fi
echo "Install (with approval): copy modules.tar to the phone and untar in /, then dd BOOT-lk2nd.img to the boot partition."

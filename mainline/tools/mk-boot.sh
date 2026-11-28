#!/bin/sh
# Pack the mainline kernel for lk2nd `fastboot boot`: Image.gz + yamcha dtb appended, rescue initramfs.
# lk2nd ignores the header load addresses on msm8952 (ABOOT_IGNORE_BOOT_HEADER_ADDRS): kernel at
# 0x80000000, dtb at 0x83400000, ramdisk at 0x83600000. So the kernel's image_size must stay below
# 0x3400000 (52 MiB) or it overwrites the dtb (27 Nov: the 52.8 MiB defconfig kernel hung silently).
# Usage: mk-m4-boot.sh [output.img] [initramfs.cpio.gz]   (extra kernel command line words: CMDEXTRA="m6.rescue")
set -e
K=$HOME/aquaris-u2-pmos/src/linux-msm89x7
O=${1:-$HOME/aquaris-u2-pmos/kernel-study/m4-boot.img}
INITRD=${2:-$HOME/aquaris-u2-pmos/kernel-study/m3-initramfs/m3-initramfs.cpio.gz}
# 28 Nov: quiet boot. No kernel text on the screen and fbcon kept off the panel (fbcon=map:9 = a framebuffer that
# does not exist), so the splash stays until fbtext draws; messages still go to ramoops (pstore). Debug: CMDEXTRA="console=tty0 ignore_loglevel".
CMD="quiet loglevel=3 fbcon=map:9 vt.global_cursor_default=0 lk2nd.pass-simplefb lk2nd.pass-ramoops=zap panic=10 oops=panic${CMDEXTRA:+ $CMDEXTRA}"
sz=$(python3 -c "import struct;print(struct.unpack('<Q',open('$K/arch/arm64/boot/Image','rb').read(24)[16:24])[0])")
echo "image_size $(printf 0x%x $sz) (limit 0x3400000)"; [ "$sz" -lt $((0x3400000)) ] || { echo "TOO BIG"; exit 1; }
mkdir -p /tmp/claude-1000
cat $K/arch/arm64/boot/Image.gz $K/arch/arm64/boot/dts/qcom/msm8940-bq-yamcha.dtb > /tmp/claude-1000/kernel-dtb
$HOME/aquaris-u2-pmos/src/mkbootimg/mkbootimg --kernel /tmp/claude-1000/kernel-dtb \
  --ramdisk "$INITRD" \
  --cmdline "$CMD" --base 0x80000000 --pagesize 2048 -o "$O"
ls -l "$O"

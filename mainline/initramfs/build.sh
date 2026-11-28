#!/bin/bash
# Build the M6 boot initramfs (mounts /dev/mmcblk0p49, switch_root into the rootfs /init, rescue fallback).
# Output: ./m6-initramfs.cpio.gz  (tree in ./root).
# SSH identity of the rescue mode (dropbear, key-only):
#   host key:        reuses the M3 rescue image's host key if ../m3-initramfs/root/etc/dropbear/ has one
#                    (same fingerprint as before, see ../m3-initramfs/host_key_fingerprint.txt); otherwise set
#                    DBK_NATIVE=<native x86-64 dropbearkey> to generate a new one
#   authorized_keys: public key only; default = the one the M3 image already carries, or set PUB=<file>
set -e
cd "$(dirname "$0")"
R=$PWD/root
M3=$PWD/../m3-initramfs
BB=$HOME/aquaris-u2-pmos/src/busybox/busybox     # same binary as the rootfs /bin/busybox
DB=$HOME/aquaris-u2-pmos/m1/rootfs/usr/sbin/dropbear
PUB=${PUB:-$M3/root/root/.ssh/authorized_keys}
rm -rf "$R"; mkdir -p "$R"/{bin,sbin,usr/sbin,usr/bin,etc/dropbear,dev,proc,sys,run,tmp,var/log,root/.ssh,lib,newroot}
install -m755 "$BB" "$R/bin/busybox"
for a in sh ash cat ls cp mv rm mkdir mknod mount umount ln ps kill sleep echo cut head tail wc tr sed grep awk date \
         dmesg ip ifconfig route ping telnetd udhcpc uname sync reboot poweroff halt setsid cttyhack nc \
         insmod rmmod lsmod modprobe df free top id whoami stat touch dd od hexdump find xargs tee chmod \
         logger lsusb nslookup basename dirname readlink printf test true false env switch_root blkid; do
	ln -s busybox "$R/bin/$a"
done
install -m755 src/init "$R/init"
install -m755 $M3/src/m3-status "$R/bin/m3-status"
install -m755 $M3/src/rebootbl "$R/sbin/rebootbl"
install -m755 $M3/src/reboot2 "$R/sbin/reboot2"
install -m755 "$DB" "$R/usr/sbin/dropbear"
install -m644 $M3/src/passwd "$R/etc/passwd"; install -m644 $M3/src/group "$R/etc/group"
if [ -n "$DBK_NATIVE" ]; then
	"$DBK_NATIVE" -t ed25519 -f "$R/etc/dropbear/dropbear_ed25519_host_key" 2>&1 | grep -i fingerprint > host_key_fingerprint.txt
	rm -f "$R/etc/dropbear/dropbear_ed25519_host_key.pub"
else
	install -m600 $M3/root/etc/dropbear/dropbear_ed25519_host_key "$R/etc/dropbear/dropbear_ed25519_host_key"
fi
chmod 600 "$R/etc/dropbear/dropbear_ed25519_host_key"
install -m600 "$PUB" "$R/root/.ssh/authorized_keys"; chmod 700 "$R/root" "$R/root/.ssh"
chmod 1777 "$R/tmp"
OUT=$PWD/m6-initramfs.cpio.gz
( cd "$R" && find . | sort | cpio -o -H newc -R 0:0 --quiet ) | gzip -9 > "$OUT"
ls -l "$OUT"

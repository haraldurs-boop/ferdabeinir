#!/usr/bin/env python3
"""Rebuild an Android v0 boot image with a new zImage, keeping everything else.

The kernel blob in the old image is: zImage (its size is the u32 at offset 0x2c, the zImage end
address with start 0) followed by the stock table of 91 appended DTBs. We keep that DTB table, the
ramdisk, the second stage, the command line and all load addresses, and only swap the zImage.

Usage: rebuild-boot.py OLD.img NEW_zImage OUT.img
"""
import struct, sys, hashlib

def pages(n, ps):
    return (n + ps - 1) // ps

old, zimg, out = sys.argv[1:4]
b = open(old, 'rb').read()
assert b[:8] == b'ANDROID!', 'not an Android boot image'
(ksize, kaddr, rsize, raddr, ssize, saddr, taddr, ps) = struct.unpack_from('<8I', b, 8)
name = b[48:64]
cmdline = b[64:64 + 512]
extra = b[608:608 + 1024]
off = ps
kernel = b[off:off + ksize]; off += pages(ksize, ps) * ps
ramdisk = b[off:off + rsize]; off += pages(rsize, ps) * ps
second = b[off:off + ssize]

zold = struct.unpack_from('<I', kernel, 0x2c)[0] - struct.unpack_from('<I', kernel, 0x28)[0]
dtbs = kernel[zold:]
assert dtbs[:4] == b'\xd0\x0d\xfe\xed', 'DTB table not found after the old zImage'
znew = open(zimg, 'rb').read()
assert struct.unpack_from('<I', znew, 0x24)[0] == 0x016f2818, 'new file is not a zImage'
kernel_new = znew + dtbs

hdr = bytearray(ps)
hdr[:8] = b'ANDROID!'
struct.pack_into('<8I', hdr, 8, len(kernel_new), kaddr, rsize, raddr, ssize, saddr, taddr, ps)
hdr[48:64] = name
hdr[64:64 + 512] = cmdline
sha = hashlib.sha1()
for part in (kernel_new, ramdisk, second):
    sha.update(part); sha.update(struct.pack('<I', len(part)))
hdr[576:576 + 20] = sha.digest()
hdr[608:608 + 1024] = extra

def pad(x):
    return x + b'\0' * (pages(len(x), ps) * ps - len(x))

img = bytes(hdr) + pad(kernel_new) + pad(ramdisk) + (pad(second) if ssize else b'')
open(out, 'wb').write(img)
print(f'old zImage {zold} B, new zImage {len(znew)} B, DTB table {len(dtbs)} B, '
      f'ramdisk {rsize} B, second {ssize} B, page {ps}, image {len(img)} B')
print('cmdline:', cmdline.split(b'\0')[0].decode(errors='replace')[:200])

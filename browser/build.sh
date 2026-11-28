#!/bin/sh
# Rebuild the login-browser chroot (Debian 12 armhf) and copy it to the phone at /opt/browser-root.
# Reproduces what was done by hand on 25-26 Nov. Needs: python3, dpkg-deb, glib-compile-schemas,
# arm-linux-gnueabihf-gcc, ssh access to the router (KEY, HOST below). About 15 min, ~180 MB download.
set -e
cd "$(dirname "$0")"
KEY=${KEY:-../m1/keys/u2_ed25519}; HOST=${HOST:-root@172.16.42.1}
SSH="ssh -i $KEY -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o BatchMode=yes $HOST"

# 1. package index and dependency closure (Depends only, no Recommends)
mkdir -p dl
[ -f dl/Packages ] || { curl -s -o dl/Packages.xz http://deb.debian.org/debian/dists/bookworm/main/binary-armhf/Packages.xz; xz -dkf dl/Packages.xz; }
python3 resolve.py dl/Packages libc6 busybox ca-certificates xserver-xorg-core xserver-xorg-video-fbdev \
  xserver-xorg-input-evdev xserver-xorg-input-libinput matchbox-window-manager matchbox-keyboard \
  fonts-dejavu-core libwebkit2gtk-4.1-0 dash libc-bin
# resolve.py writes the closure list; runtime.list here is the list used on 25 Nov
# 2. download (SHA-256 checked against the index) and unpack
python3 fetch.py dl/Packages runtime.list debs
rm -rf root; mkdir root
for f in debs/*.deb; do dpkg-deb -x "$f" root; done
# 3. trim: docs, locales except Icelandic, perl, systemd, dpkg, most icons and cursors, GStreamer plugins.
#    Mesa (swrast + LLVM) stays: WebKitGTK 2.50 aborts without an EGL display.
( cd root
  rm -rf usr/share/doc usr/share/man usr/share/info usr/share/lintian usr/share/bug usr/share/bash-completion \
         usr/share/zsh usr/share/gtk-doc usr/share/help usr/share/iso-codes usr/share/xml/iso-codes \
         usr/lib/arm-linux-gnueabihf/perl* usr/lib/arm-linux-gnueabihf/libperl* usr/share/perl* usr/bin/perl* \
         lib/systemd lib/udev usr/lib/udev usr/lib/systemd usr/lib/arm-linux-gnueabihf/systemd bin/systemctl \
         usr/bin/dpkg* usr/share/dpkg var/lib/dpkg usr/lib/arm-linux-gnueabihf/gstreamer-1.0
  find usr/share/locale -mindepth 1 -maxdepth 1 ! -name is ! -name locale.alias -exec rm -rf {} +
  for d in usr/share/icons/Adwaita/*; do case "${d##*/}" in index.theme|16x16|24x24|symbolic|cursors) ;; *) rm -rf "$d";; esac; done
  for f in usr/share/icons/Adwaita/cursors/*; do case "${f##*/}" in left_ptr|default) ;; *) rm -f "$f";; esac; done
  for f in usr/lib/arm-linux-gnueabihf/dri/*_dri.so; do case "${f##*/}" in swrast_dri.so|kms_swrast_dri.so) ;; *) rm -f "$f";; esac; done )
# 4. our files: browser, Icelandic keyboard, Xorg config, users, udev tag for the touch screen
R=root/usr/lib/arm-linux-gnueabihf
for l in webkit2gtk-4.1 javascriptcoregtk-4.1 gtk-3 gdk-3 gobject-2.0 glib-2.0; do [ -e $R/lib$l.so ] || ln -sf $(ls $R | grep "^lib$l.so.[0-9]" | head -1) $R/lib$l.so; done
arm-linux-gnueabihf-gcc -O2 -Wall -Wno-incompatible-pointer-types -o portalvafri portalvafri.c -L$R \
  -Wl,-rpath-link,$R:root/lib/arm-linux-gnueabihf -lwebkit2gtk-4.1 -ljavascriptcoregtk-4.1 -lgtk-3 -lgdk-3 -lgobject-2.0 -lglib-2.0 -Wl,--allow-shlib-undefined
arm-linux-gnueabihf-gcc -static -O2 -Wall -o fbrefresh fbrefresh.c
mkdir -p root/usr/local/bin root/etc/X11 root/tmp root/dev root/proc root/sys root/run/udev/data
cp portalvafri root/usr/local/bin/
cp files/keyboard-is.xml root/usr/share/matchbox-keyboard/
cp files/xorg.conf root/etc/X11/xorg.conf
printf 'root:x:0:0:root:/root:/bin/sh\nnobody:x:65534:65534:nobody:/nonexistent:/usr/sbin/nologin\n' > root/etc/passwd
printf 'root:x:0:\nvideo:x:44:\ninput:x:105:\ninet:x:3003:\nnogroup:x:65534:\n' > root/etc/group
printf 'passwd: files\ngroup: files\nhosts: files dns\n' > root/etc/nsswitch.conf
printf '127.0.0.1 localhost\n' > root/etc/hosts
printf 'E:ID_INPUT=1\nE:ID_INPUT_TOUCHSCREEN=1\n' > root/run/udev/data/c13:65
glib-compile-schemas root/usr/share/glib-2.0/schemas
(cd root/usr/share/ca-certificates && find . -name '*.crt' | sed 's|^\./||' | sort) > root/etc/ca-certificates.conf
# 5. copy to the phone and finish setup inside the chroot (busybox applets, ld cache, CA bundle, fonts, pixbuf)
tar -C root -cf - . | $SSH 'rm -rf /opt/browser-root; mkdir -p /opt/browser-root && cd /opt/browser-root && /bin/busybox tar -xf -'
$SSH 'cat > /usr/sbin/fbrefresh; chmod 755 /usr/sbin/fbrefresh' < fbrefresh
$SSH 'B=/bin/busybox; R=/opt/browser-root; for d in proc sys dev; do mount -o bind /$d $R/$d; done
  $B chroot $R /bin/busybox --install -s /usr/local/bin
  $B chroot $R /bin/sh -c "export PATH=/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin; ldconfig; update-ca-certificates; fc-cache -f; /usr/lib/arm-linux-gnueabihf/gdk-pixbuf-2.0/gdk-pixbuf-query-loaders --update-cache"
  for d in dev sys proc; do umount $R/$d; done; df -h / | tail -1'
echo "done: start with  sh /etc/browser.sh start http://example.com/"

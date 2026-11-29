#!/bin/sh
# The router's own login-page browser (26 Nov). Debian 12 chroot at /opt/browser-root with Xorg on
# the framebuffer, matchbox and WebKitGTK (portalvafri, runs as nobody, ephemeral: nothing saved).
# While /run/browser-active exists fbtext stops drawing and ignores touches. Everything the session
# wrote lives in a tmpfs that is unmounted at the end, so cookies and history vanish.
#   browser.sh start [URL]   open (default: the portal URL captive.sh found, else example.com)
#   browser.sh stop          close and clean up (also run automatically when "Loka" is tapped)
# Remembered login (28 Nov, opt-in "Muna" button in the browser): the steps the user took (clicks,
# checkboxes, plain text fields; never passwords, codes or card numbers) are kept per network in
# /etc/portal-forms ("ssid<TAB>[json steps]", 600). Next time that network's login page appears the
# browser opens, repeats the steps and closes itself once the internet works.
B=/bin/busybox
. /etc/hw.sh
R=/opt/browser-root
FLAG=/run/browser-active
LOG=/run/browser.log
PROCS="portalvafri WebKitWebProcess WebKitNetworkProcess matchbox-keyboard matchbox-window-manager Xorg fbrefresh"
MAXMIN=20   # closes by itself after this many minutes
PF=/etc/portal-forms
SSID=$($B cat /run/uplink-ssid 2>/dev/null); export SSID
# 29 Nov (review): a remembered login is tied to the network's router (gateway MAC). A fake network with the
# same name has another router, so the steps (room number, surname...) are never typed into it.
gwmac() { g=$(ip route 2>/dev/null | $B awk '/^default/ && /wlan0/ {print $3; exit}'); [ -n "$g" ] && ip neigh show "$g" dev wlan0 2>/dev/null | $B awk '{for (i = 1; i < NF; i++) if ($i == "lladdr") print $(i+1); exit}'; }
GM=$(gwmac); export GM

teardown() {
  for p in $($B pidof $PROCS); do kill $p 2>/dev/null; done
  $B sleep 2
  for p in $($B pidof $PROCS); do kill -9 $p 2>/dev/null; done
  for m in etc/X11/xorg.conf etc/resolv.conf tmp dev/shm dev sys proc; do $B umount $R/$m 2>/dev/null; done
  rm -f $FLAG
}

case "$1" in
stop) teardown ;;
start)
  [ -e $FLAG ] && exit 0
  [ -x $R/usr/local/bin/portalvafri ] || { /bin/sh /etc/ev.sh "Vafri: ekki uppsettur"; exit 1; }
  URL="$2"; [ -n "$URL" ] || URL=$($B cat /run/portal-url.txt 2>/dev/null)
  case "$URL" in http://*|https://*) ;; *) URL=http://example.com/ ;; esac
  case "$URL" in *[[:space:]]*|*[[:cntrl:]]*) URL=http://example.com/ ;; esac
  : > $FLAG
  case "$($B cat /run/netstate.txt 2>/dev/null)" in portal\|*) /bin/sh /etc/recipe.sh set browser 1 ;; esac   # recipe
  exec > $LOG 2>&1
  for d in proc sys dev; do $B mount -o bind /$d $R/$d || { teardown; exit 1; }; done
  $B mkdir -p $R/dev/shm
  $B mount -t tmpfs -o size=64m,mode=1777 tmpfs $R/dev/shm
  $B mount -t tmpfs -o size=128m,mode=1777 tmpfs $R/tmp
  [ -e $R/etc/resolv.conf ] || : > $R/etc/resolv.conf
  $B mount -o bind /etc/resolv.conf $R/etc/resolv.conf
  if [ $KMAIN = 1 ]; then
    # mainline: the Goodix touch screen is not /dev/input/event1 (that is the volume-down key); point Xorg at it
    TD=$(input_by_name "Goodix Capacitive TouchScreen")
    if [ -n "$TD" ]; then
      $B sed "s#/dev/input/event1#$TD#" $R/etc/X11/xorg.conf > /run/xorg-touch.conf
      $B mount -o bind /run/xorg-touch.conf $R/etc/X11/xorg.conf
    fi
  fi
  $B mkdir -p -m 700 $R/tmp/p $R/tmp/x; $B chown 65534:65534 $R/tmp/p $R/tmp/x
  REPLAY=""
  if [ -n "$SSID" ] && [ -f $PF ]; then
    $B awk -F'\t' 'BEGIN { s = ENVIRON["SSID"]; g = ENVIRON["GM"] } $1 == s && g != "" && $3 == g { j = $2 } END { if (j != "") print j }' $PF > $R/tmp/replay.json
    if [ ! -s $R/tmp/replay.json ] && $B awk -F'\t' 'BEGIN { s = ENVIRON["SSID"] } $1 == s { f = 1 } END { exit !f }' $PF; then
      /bin/sh /etc/ev.sh "Muna: beinir netsins er annar en síðast, sjálfvirk innskráning sleppt (öryggi). Skráðu þig inn handvirkt"; fi
    if [ -s $R/tmp/replay.json ]; then $B chmod 644 $R/tmp/replay.json; REPLAY=/tmp/replay.json; else rm -f $R/tmp/replay.json; fi
  fi
  /usr/sbin/fbrefresh &
  $B chroot $R /usr/lib/xorg/Xorg :0 -config /etc/X11/xorg.conf -nolisten tcp -keeptty -novtswitch -sharevts -nocursor -logfile /tmp/Xorg.0.log &
  i=0; while [ ! -S $R/tmp/.X11-unix/X0 ] && [ $i -lt 30 ]; do $B sleep 0.5; i=$((i + 1)); done
  [ -S $R/tmp/.X11-unix/X0 ] || { echo "Xorg did not start"; teardown; /bin/sh /etc/ev.sh "Vafri: skjárinn ræstist ekki"; exit 1; }
  E="$B env -i PATH=/usr/local/bin:/usr/bin:/bin DISPLAY=:0 HOME=/tmp/p XDG_RUNTIME_DIR=/tmp/x NO_AT_BRIDGE=1 LANG=C.UTF-8 GDK_SCALE=2
     WEBKIT_DISABLE_COMPOSITING_MODE=1 WEBKIT_DISABLE_DMABUF_RENDERER=1 WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS=1 LIBGL_ALWAYS_SOFTWARE=1"
  $E $B chroot $R /usr/bin/matchbox-window-manager -use_titlebar no &
  ( $B sleep $((MAXMIN * 60)); kill $($B pidof portalvafri) 2>/dev/null ) & W=$!
  /bin/sh /etc/ev.sh "Vafri opnaður: $URL${REPLAY:+ (munuð innskráning endurtekin)}"
  if [ -n "$REPLAY" ] && ! $B grep -q "^ok" /run/netstate.txt 2>/dev/null; then   # remembered login: close once the internet works
    ( $B sleep 8; while $B pidof portalvafri >/dev/null; do
        if $B grep -q "^ok" /run/netstate.txt 2>/dev/null; then /bin/sh /etc/ev.sh "Innskráning endurtekin sjálfkrafa á $(/bin/sh /etc/fall.sh dat "$SSID")"; kill $($B pidof portalvafri) 2>/dev/null; break; fi
        : > /run/probe-now; $B sleep 4; done ) & A=$!
  fi
  $E $B chroot $R /usr/local/bin/portalvafri "$URL" $REPLAY   # URL is one argument, never parsed by a shell
  kill $W ${A:-} 2>/dev/null
  # "Muna" was on at the end: keep this session's steps for the network (the log is in RAM; scrub it)
  if [ -n "$SSID" ] && [ "$($B sed -n 's/^MUNA //p' $LOG | $B tail -n 1)" = 1 ] && $B grep -q "^RECIPE " $LOG; then
    J="[$($B sed -n 's/^RECIPE //p' $LOG | $B tail -n 8 | $B tr '\n' ',' | $B sed 's/,$//')]"
    touch $PF; chmod 600 $PF
    J="$J" $B awk -F'\t' 'BEGIN { s = ENVIRON["SSID"]; OFS = "\t" } $1 != s { print } END { print s, ENVIRON["J"], ENVIRON["GM"] }' $PF > $PF.tmp && $B mv $PF.tmp $PF
    chmod 600 $PF
    /bin/sh /etc/ev.sh "Innskráning munuð fyrir $SSID (engin lykilorð)"
  fi
  $B sed -i '/^RECIPE /d' $LOG 2>/dev/null
  teardown
  : > /run/probe-now   # keepalive checks the connection right away (QR code, "Í lagi")
  /bin/sh /etc/ev.sh "Vafra lokað, ekkert vistað"
  ;;
*) echo "usage: browser.sh start [URL] | stop"; exit 2 ;;
esac

#!/bin/sh
# The router's own login-page browser (26 Nov). Debian 12 chroot at /opt/browser-root with Xorg on
# the framebuffer, matchbox and WebKitGTK (portalvafri, runs as nobody, ephemeral: nothing saved).
# While /run/browser-active exists fbtext stops drawing and ignores touches. Everything the session
# wrote lives in a tmpfs that is unmounted at the end, so cookies and history vanish.
#   browser.sh start [URL]   open (default: the portal URL captive.sh found, else the start page; URL pv:start = start page)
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

# 30 Nov: the Wayland browser (Alpine aarch64 on /data: labwc, WebKitGTK, Icelandic on-screen keyboard that comes up
# by itself in text fields): opens in ~4-6 s instead of ~11 s. The Debian/Xorg one stays as the fallback
# (/etc/browser-x11 forces it, or when /data is not there).
WL=/data/browser-wpe
WPROCS="portalvafri wvkbd-is WebKitWebProcess WebKitNetworkProcess firefox-esr labwc seatd"
# 8 Dec: second engine, Firefox ESR (Alpine package, same chroot, same labwc/keyboard). /etc/browser-engine = "firefox"
# or "webkit" (default webkit until Firefox is proven; BROWSER_ENGINE in the environment overrides for tests).
# Firefox is judged started when its window is up (/tmp/pvrun/ff-ready, written by mozilla.cfg) within FFWAIT seconds;
# otherwise it is torn down and WebKit takes over.
FFWAIT=45
engine() { e="${BROWSER_ENGINE:-$($B cat /etc/browser-engine 2>/dev/null)}"; [ "$e" = firefox ] && [ -x $WL/usr/lib/firefox-esr/firefox-esr ] && [ -x $WL/usr/local/bin/pv-firefox ] && echo firefox || echo webkit; }
use_wl() { [ ! -f /etc/browser-x11 ] && [ -x $WL/usr/local/bin/portalvafri ] && [ -x $WL/usr/bin/labwc ]; }
# 30 Nov (owner): full CPU speed while the browser is open (pages render on the CPU, no GPU yet); the boot-time cap
# (init, constraint 3.3: 960/768 MHz for heat and battery) comes back when it closes. thermal-guard keeps watching.
cpu_full() {
  [ -f /run/cpu-caps ] && return 0
  for d in /sys/devices/system/cpu/cpu[0-9]*/cpufreq; do [ -f $d/scaling_max_freq ] && echo "$d $($B cat $d/scaling_max_freq)"; done > /run/cpu-caps
  for d in /sys/devices/system/cpu/cpu[0-9]*/cpufreq; do [ -f $d/cpuinfo_max_freq ] && $B cat $d/cpuinfo_max_freq > $d/scaling_max_freq 2>/dev/null; done
  # 1 Dec (Neon): the GPU starts from 300 MHz while browsing instead of waking from 19 MHz on every scroll
  G=/sys/class/devfreq/1c00000.gpu; [ -f $G/min_freq ] && { echo "$G/min_freq $($B cat $G/min_freq)" >> /run/cpu-caps; echo 300000000 > $G/min_freq 2>/dev/null; }
}
cpu_cap() {
  [ -f /run/cpu-caps ] || return 0
  while read -r d f; do case "$d" in */min_freq) echo $f > $d 2>/dev/null;; *) echo $f > $d/scaling_max_freq 2>/dev/null;; esac; done < /run/cpu-caps
  rm -f /run/cpu-caps
}
wl_teardown() {
  for p in $($B pidof $WPROCS); do kill $p 2>/dev/null; done; $B sleep 2
  for p in $($B pidof $WPROCS); do kill -9 $p 2>/dev/null; done
  for i in 1 2; do for m in var/lib/pvfilter etc/resolv.conf run/xdg run/udev tmp dev/shm dev/pts dev sys proc; do $B umount $WL/$m 2>/dev/null; done; done
  cpu_cap; rm -f $FLAG
}
wl_run() {   # $1 URL, $2 replay file inside the chroot (or empty), $3 engine (webkit|firefox); returns when the browser is closed
  for d in proc sys dev dev/pts; do $B mount -o bind /$d $WL/$d || return 1; done
  $B mkdir -p $WL/dev/shm $WL/run/xdg $WL/run/udev
  $B mount -t tmpfs -o size=64m,mode=1777 tmpfs $WL/dev/shm; $B mount -t tmpfs -o size=128m,mode=1777 tmpfs $WL/tmp
  $B mount -t tmpfs -o mode=700 tmpfs $WL/run/xdg; $B mount -t tmpfs tmpfs $WL/run/udev
  [ -e $WL/etc/resolv.conf ] || : > $WL/etc/resolv.conf; $B mount -o bind /etc/resolv.conf $WL/etc/resolv.conf
  # no udevd: tell libinput which device is the touch screen (the keys stay with the screen program)
  $B mkdir -p $WL/run/udev/data; for e in /sys/class/input/event*; do
    case "$($B cat $e/device/name)" in *[Tt]ouch*) printf 'I:1\nE:ID_INPUT=1\nE:ID_INPUT_TOUCHSCREEN=1\nG:seat\nQ:seat\n' > $WL/run/udev/data/c$($B cat $e/dev);; esac; done
  $B mkdir -p $WL/root/.config/labwc; cp /etc/browser-wl/rc.xml $WL/root/.config/labwc/rc.xml; : > $WL/root/.config/labwc/autostart
  cp /etc/browser-wl/session.sh $WL/root/session.sh
  # the URL comes from the network (a login page): never into a command line, only into a file read as one value
  printf '%s' "$1" > $WL/tmp/pv-url; $B chmod 644 $WL/tmp/pv-url
  # 2 Dec (owner): start page + visit history. The history is the only thing that survives the session (private,
  # nobody's own dir on /data). A login-page session (PORTAL=1) or a replay records nothing: the browser sees /tmp/pv-portal.
  $B mkdir -p $WL/var/lib/portalvafri; $B chown 65534:65534 $WL/var/lib/portalvafri; $B chmod 700 $WL/var/lib/portalvafri
  rm -f $WL/tmp/pv-portal; [ "$PORTAL" = 1 ] && { : > $WL/tmp/pv-portal; $B chmod 644 $WL/tmp/pv-portal; }
  # 8 Dec: a login-page session never uses the content filter (it blocked portal scripts/images): an empty tmpfs hides the
  # compiled easylist store from WebKit, which then loads no filter ("FILTER easylist" is not printed)
  if [ "$PORTAL" = 1 ]; then $B mkdir -p $WL/var/lib/pvfilter; $B mount -t tmpfs -o size=1m,mode=755 tmpfs $WL/var/lib/pvfilter; fi
  [ -f /etc/browser-ffgfx ] && $B cp /etc/browser-ffgfx $WL/tmp/pv-ffgfx; [ -n "$FFGFX" ] && printf '%s' "$FFGFX" > $WL/tmp/pv-ffgfx; $B chmod 644 $WL/tmp/pv-ffgfx 2>/dev/null
  printf '%s' "${3:-webkit}" > $WL/tmp/pv-engine; $B chmod 644 $WL/tmp/pv-engine; rm -f $WL/tmp/pvrun/ff-ready
  rm -f $WL/tmp/replay.json; [ -n "$2" ] && cp "$2" $WL/tmp/replay.json && $B chmod 644 $WL/tmp/replay.json
  $B chroot $WL /usr/bin/seatd -g root >/dev/null 2>&1 & $B sleep 1
  [ -s /var/log/browser.log ] && $B mv /var/log/browser.log /var/log/browser-prev.log
  # 1 Dec: with the Adreno 505 up (yamcha-gpu.dtb) and /etc/browser-gpu, compositor and WebKit use the GPU (Mesa
  # freedreno); otherwise everything is drawn by the CPU (pixman, software GL) as before
  if [ -f /etc/browser-gpu ] && [ -e /dev/dri/renderD128 ] && $B grep -q "adreno" /sys/bus/platform/devices/1c00000.gpu/uevent 2>/dev/null; then
    GFX="WLR_RENDERER=gles2 WEBKIT_SKIA_ENABLE_CPU_RENDERING=1 WEBKIT_SKIA_CPU_PAINTING_THREADS=2"
    chmod 666 /dev/dri/renderD128   # the browser runs as nobody: the render node (no display control) like on desktops
  else
    GFX="WLR_RENDERER=pixman WEBKIT_DISABLE_DMABUF_RENDERER=1 WEBKIT_DISABLE_COMPOSITING_MODE=1 LIBGL_ALWAYS_SOFTWARE=1"
  fi
  $B chroot $WL /usr/bin/env -i PATH=/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin XDG_RUNTIME_DIR=/run/xdg LIBSEAT_BACKEND=seatd \
    HOME=/tmp LANG=C.UTF-8 NO_AT_BRIDGE=1 $GFX /usr/bin/labwc -C /root/.config/labwc -s "/bin/sh /root/session.sh" \
    >/var/log/browser.log 2>&1 &   # 2 Dec: kept (prev in browser-prev.log) so a black page can be explained afterwards
  if [ "$3" = firefox ]; then
    i=0; until [ -e $WL/tmp/pvrun/ff-ready ] || [ $i -ge $((FFWAIT * 2)) ]; do $B sleep 0.5; i=$((i + 1)); done
    [ -e $WL/tmp/pvrun/ff-ready ] || { echo "firefox did not come up in ${FFWAIT}s"; return 1; }
    while $B pidof firefox-esr >/dev/null; do $B sleep 1; done
    return 0
  fi
  i=0; until $B pidof portalvafri >/dev/null || [ $i -ge 40 ]; do $B sleep 0.5; i=$((i + 1)); done
  $B pidof portalvafri >/dev/null || return 1
  while $B pidof portalvafri >/dev/null; do $B sleep 1; done
}

save_recipe() {   # "Muna" was on at the end: keep this session's steps for the network (the log is in RAM; scrub it)
  if [ -n "$SSID" ] && [ "$($B sed -n 's/^MUNA //p' $LOG | $B tail -n 1)" = 1 ] && $B grep -q "^RECIPE " $LOG; then
    J="[$($B sed -n 's/^RECIPE //p' $LOG | $B tail -n 8 | $B tr '\n' ',' | $B sed 's/,$//')]"
    $B touch $PF; chmod 600 $PF
    J="$J" $B awk -F'\t' 'BEGIN { s = ENVIRON["SSID"]; OFS = "\t" } $1 != s { print } END { print s, ENVIRON["J"], ENVIRON["GM"] }' $PF > $PF.tmp && $B mv $PF.tmp $PF
    chmod 600 $PF
    /bin/sh /etc/ev.sh "Innskráning munuð fyrir $SSID (engin lykilorð)"
  fi
  $B sed -i '/^RECIPE /d' $LOG 2>/dev/null
}
replay_for() {   # $1 = where to write the remembered steps for this network (only with the same router)
  rm -f "$1"
  [ -n "$SSID" ] && [ -f $PF ] || return 0
  $B awk -F'\t' 'BEGIN { s = ENVIRON["SSID"]; g = ENVIRON["GM"] } $1 == s && g != "" && $3 == g { j = $2 } END { if (j != "") print j }' $PF > "$1"
  if [ ! -s "$1" ] && $B awk -F'\t' 'BEGIN { s = ENVIRON["SSID"] } $1 == s { f = 1 } END { exit !f }' $PF; then
    /bin/sh /etc/ev.sh "Muna: beinir netsins er annar en síðast, sjálfvirk innskráning sleppt (öryggi). Skráðu þig inn handvirkt"; fi
  [ -s "$1" ] || rm -f "$1"
}
autoclose() {   # remembered login: close once the internet works
  ( $B sleep 8; while $B pidof portalvafri >/dev/null; do
      if $B grep -q "^ok" /run/netstate.txt 2>/dev/null; then /bin/sh /etc/ev.sh "Innskráning endurtekin sjálfkrafa á $(/bin/sh /etc/fall.sh dat "$SSID")"; kill $($B pidof portalvafri) 2>/dev/null; break; fi
      : > /run/probe-now; $B sleep 4; done ) &
}

teardown() {   # the Debian/Xorg browser
  for p in $($B pidof $PROCS); do kill $p 2>/dev/null; done
  $B sleep 2
  for p in $($B pidof $PROCS); do kill -9 $p 2>/dev/null; done
  for m in etc/X11/xorg.conf etc/resolv.conf tmp dev/shm dev sys proc; do $B umount $R/$m 2>/dev/null; done
  cpu_cap; rm -f $FLAG
}

case "$1" in
stop) if use_wl && $B pidof labwc >/dev/null; then wl_teardown; else teardown; fi ;;
start)
  [ -e $FLAG ] && exit 0
  [ -x $R/usr/local/bin/portalvafri ] || { /bin/sh /etc/ev.sh "Vafri: ekki uppsettur"; exit 1; }
  # 2 Dec: no URL (and no login page known) or "pv:start" = the browser's start page (frequent sites); the old X11
  # browser has none and gets DuckDuckGo. Anything opened for a login page (portal state, portal URL, remembered steps)
  # is a portal session: PORTAL=1, no history is written.
  PORTAL=0; case "$($B cat /run/netstate.txt 2>/dev/null)" in portal\|*) PORTAL=1 ;; esac
  URL="$2"; [ -n "$URL" ] || { URL=$($B cat /run/portal-url.txt 2>/dev/null); [ -n "$URL" ] && PORTAL=1; }
  [ -n "$URL" ] || URL=pv:start
  case "$URL" in pv:start|http://*|https://*) ;; *) URL=http://example.com/ ;; esac
  case "$URL" in *[[:space:]]*|*[[:cntrl:]]*) URL=http://example.com/ ;; esac
  [ -n "$2" ] && [ "$2" != pv:start ] && case "$2" in https://lite.duckduckgo.com/*) ;; *) PORTAL=1 ;; esac
  : > $FLAG
  case "$($B cat /run/netstate.txt 2>/dev/null)" in portal\|*) /bin/sh /etc/recipe.sh set browser 1 ;; esac   # recipe
  exec > $LOG 2>&1
  cpu_full
  if use_wl; then
    replay_for /run/replay.json; RP=""; [ -s /run/replay.json ] && { RP=/run/replay.json; PORTAL=1; }
    ( $B sleep $((MAXMIN * 60)); kill $($B pidof portalvafri firefox-esr) 2>/dev/null ) & W=$!
    /bin/sh /etc/ev.sh "Vafri opnaður: $URL${RP:+ (munuð innskráning endurtekin)}"
    A=""; if [ -n "$RP" ] && ! $B grep -q "^ok" /run/netstate.txt 2>/dev/null; then autoclose; A=$!; fi
    ENG=$(engine); OK=0
    if [ "$ENG" = firefox ]; then
      # Firefox has no "Muna" recorder: a remembered login needs WebKit
      if [ -n "$RP" ]; then :
      elif wl_run "$URL" "" firefox; then OK=1
      else wl_teardown; : > $FLAG; cpu_full; /bin/sh /etc/ev.sh "Vafri: Firefox ræstist ekki, nota WebKit"; fi
    fi
    [ $OK = 1 ] || { wl_run "$URL" "$RP" webkit && OK=1; }
    if [ $OK = 1 ]; then
      kill $W $A 2>/dev/null; save_recipe; wl_teardown; rm -f /run/replay.json
      : > /run/probe-now; /bin/sh /etc/ev.sh "Vafra lokað, ekkert vistað"; exit 0
    fi
    kill $W $A 2>/dev/null; wl_teardown; rm -f /run/replay.json; : > $FLAG; cpu_full
    /bin/sh /etc/ev.sh "Vafri: nýi vafrinn ræstist ekki, nota eldri vafrann"
  fi
  [ "$URL" = pv:start ] && URL=https://lite.duckduckgo.com/lite/   # the old browser has no start page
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
  save_recipe
  teardown
  : > /run/probe-now   # keepalive checks the connection right away (QR code, "Í lagi")
  /bin/sh /etc/ev.sh "Vafra lokað, ekkert vistað"
  ;;
*) echo "usage: browser.sh start [URL] | stop"; exit 2 ;;
esac

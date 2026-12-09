#!/bin/sh
# Started by labwc (browser.sh, 30 Nov): the unprivileged browser may use the compositor; scale 2 (720x1280 ->
# 360x640, like the X build); the browser and its keyboard run as nobody with their own runtime dir (the keymap
# needs a writable one) and reach the compositor's socket by its absolute path.
chmod 711 /run/xdg; chmod 666 /run/xdg/wayland-0
o=$(wlr-randr 2>/dev/null | head -1 | cut -d' ' -f1); # Firefox's toolbar needs more than 360 css px: scale 1.4 for it (514 css px wide; its window is never narrower than ~495), 2 for WebKit
SC=2; [ "$(cat /tmp/pv-engine 2>/dev/null)" = firefox ] && SC=1.4
[ -n "$o" ] && wlr-randr --output "$o" --scale $SC
mkdir -p /tmp/pvrun && chown 65534:65534 /tmp/pvrun && chmod 700 /tmp/pvrun
export XDG_RUNTIME_DIR=/tmp/pvrun WAYLAND_DISPLAY=/run/xdg/wayland-0 HOME=/tmp/pvrun
# the URL (from the network) is read as one argument from a file, never parsed by a shell
U=$(cat /tmp/pv-url 2>/dev/null)
# 8 Dec: engine chosen by browser.sh (portalvafri = WebKit, pv-firefox = Firefox ESR)
if [ "$(cat /tmp/pv-engine 2>/dev/null)" = firefox ]; then exec /usr/local/bin/pv-firefox "$U"; fi
if [ -s /tmp/replay.json ]; then exec /usr/local/bin/portalvafri "$U" /tmp/replay.json; else exec /usr/local/bin/portalvafri "$U"; fi

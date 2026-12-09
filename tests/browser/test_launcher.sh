#!/bin/sh
# Host-side, mock-based checks for the browser launcher (browser.sh engine switch, portal mode, Firefox profile).
# Needs only sh + python3 (JSON check). Exit 0 = all pass. Run from anywhere: sh tests/browser/test_launcher.sh
D=$(cd "$(dirname "$0")/../.." && pwd)
BS=$D/rootfs/etc/browser.sh; WLD=$D/rootfs/etc/browser-wl; FF=$WLD/firefox
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0; n=0
ok()  { n=$((n+1)); echo "ok $n - $1"; }
bad() { n=$((n+1)); echo "not ok $n - $1"; fail=1; }
chk() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

for f in "$BS" "$WLD/session.sh" "$FF/pv-firefox"; do chk "syntax $(basename "$f")" "sh -n '$f'"; done
chk "policies.json is valid JSON" "python3 -c 'import json,sys; json.load(open(\"$FF/policies.json\"))'"
chk "DoH disabled and locked" "python3 -c 'import json; p=json.load(open(\"$FF/policies.json\"))[\"policies\"]; assert p[\"DNSOverHTTPS\"][\"Enabled\"] is False and p[\"DNSOverHTTPS\"][\"Locked\"]'"
chk "captive-portal detection off (policy + pref)" "grep -q '\"CaptivePortal\": false' '$FF/policies.json' && grep -q 'captive-portal-service.enabled\", false' '$FF/user.js'"
chk "telemetry and updates off" "grep -q DisableTelemetry '$FF/policies.json' && grep -q DisableAppUpdate '$FF/policies.json'"
chk "no HTTPS-only upgrade (portals start on http)" "grep -q 'https_only_mode\", false' '$FF/user.js'"
chk "content sandbox level 0 (no user namespaces)" "grep -q 'security.sandbox.content.level\", 0' '$FF/user.js'"
chk "autoconfig points at mozilla.cfg" "grep -q 'general.config.filename\", \"mozilla.cfg\"' '$FF/autoconfig.js'"
chk "mozilla.cfg first line is a comment" "head -1 '$FF/mozilla.cfg' | grep -q '^//'"

# engine(): extract the function, point it at a mock chroot and a mock /etc/browser-engine
sed -n '/^engine() {/p' "$BS" > "$T/engine.sh"
chk "engine() found" "[ -s '$T/engine.sh' ]"
mkdir -p "$T/wl/usr/lib/firefox-esr" "$T/wl/usr/local/bin"
sed -i "s#/etc/browser-engine#$T/engine-file#" "$T/engine.sh"
run_engine() { ( B=/bin/busybox; [ -x /bin/busybox ] || B=busybox; WL=$T/wl; unset BROWSER_ENGINE; [ -n "$1" ] && BROWSER_ENGINE=$1; . "$T/engine.sh"; engine ); }
chk "default engine is webkit" "[ \"\$(run_engine '')\" = webkit ]"
echo firefox > "$T/engine-file"
chk "firefox requested but not installed -> webkit" "[ \"\$(run_engine '')\" = webkit ]"
: > "$T/wl/usr/lib/firefox-esr/firefox-esr"; : > "$T/wl/usr/local/bin/pv-firefox"; chmod +x "$T/wl/usr/lib/firefox-esr/firefox-esr" "$T/wl/usr/local/bin/pv-firefox"
chk "firefox requested and installed -> firefox" "[ \"\$(run_engine '')\" = firefox ]"
chk "env BROWSER_ENGINE=webkit overrides file" "[ \"\$(run_engine webkit)\" = webkit ]"
echo webkit > "$T/engine-file"
chk "env BROWSER_ENGINE=firefox overrides file" "[ \"\$(run_engine firefox)\" = firefox ]"

# launcher structure
chk "portal session hides the easylist store with a tmpfs" "grep -q 'PORTAL\" = 1 \]; then .*mount -t tmpfs.*pvfilter' '$BS'"
chk "teardown unmounts the pvfilter tmpfs" "grep -q 'var/lib/pvfilter etc/resolv.conf' '$BS'"
chk "firefox failure falls back to WebKit" "grep -q 'Firefox ræstist ekki, nota WebKit' '$BS' && grep -q 'wl_run \"\$URL\" \"\$RP\" webkit' '$BS'"
chk "remembered-login replay stays on WebKit" "grep -q 'if \[ -n \"\$RP\" \]; then :' '$BS'"
chk "firefox is waited for via ready marker with timeout" "grep -q 'ff-ready' '$BS' && grep -q '^FFWAIT=' '$BS'"
chk "WPROCS lists firefox-esr (teardown kills it)" "grep -q '^WPROCS=.*firefox-esr' '$BS'"
chk "URL never reaches a shell parser in pv-firefox" "grep -q 'PVURL' '$FF/pv-firefox' && ! grep -q 'eval' '$FF/pv-firefox'"
chk "session.sh switches on /tmp/pv-engine" "grep -q 'pv-firefox' '$WLD/session.sh'"
echo "$n checks, fail=$fail"; exit $fail

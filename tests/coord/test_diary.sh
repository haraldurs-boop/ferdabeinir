#!/bin/sh
# diary.sh: daily plain-language summary under Netöryggi (/run/detail-9.txt).
ROOT=${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}; export ROOT
. "$ROOT/tests/lib/t.sh"
t_setup; mkdir -p "$T_DIR/etc/fb" "$T_DIR/run/batt" "$T_DIR/var/log"
cp "$ROOT/rootfs/etc/fb/diary.sh" "$ROOT/rootfs/etc/fb/lib.sh" "$T_DIR/etc/fb/"

# Deterministic time: 2026-12-09 15:00:00 UTC (epoch 1796828400), UTC+0
NOW=1796828400; export FB_NOW=$NOW FB_YEAR=2026 FB_YMD=20261209
echo "Atlantic/Reykjavik 0" > "$T_DIR/run/localtz.txt"

# 1. Networks (closed stay + open stay), adblock, security events, traffic, battery
printf '%s\t%s\tHotel-Net\t90\t0\t22\tp\tReykjavik\n' $((NOW - 14400)) $((NOW - 9000)) > "$T_DIR/run/ferdalog"
printf '%s\t%s\tAirport-WiFi\t30\t5\t120\t\t\n' $((NOW - 3000)) $((NOW - 1200)) >> "$T_DIR/run/ferdalog"
printf '%s\tHotel-Net\t20\t0\t500\t20\t\n' $((NOW - 1200)) > "$T_DIR/run/journal.cur"

h_now=$((NOW / 3600))
printf '%s 42 300\n%s 8 100\n' $((h_now - 1)) "$h_now" > "$T_DIR/run/adblock-hours.txt"

cat > "$T_DIR/var/log/events.txt" <<EOF
08.12 22:00 Kaffihúsavakt: gátt VIÐVÖRUN
09.12 12:10 Netöryggi: VIÐVÖRUN, Airport-WiFi grípur DNS-fyrirspurnir
09.12 13:00 Wi-Fi-vakt: endurræsti Wi-Fi (×2)
EOF

echo "20261209 $((350 * 1048576)) $((900 * 1048576))" > "$T_DIR/run/ferdanet-usage"
printf 'CAP_MB=1000\nCAP_PCT=35\n' > "$T_DIR/run/status.env"
echo 78 > "$T_DIR/run/batt/capacity"; echo Charging > "$T_DIR/run/batt/status"; echo 1 > "$T_DIR/run/batt/ok"
printf '%s 0.5 30 35 42 0\n%s 0.4 31 36 78 1\n' $((NOW - 7200)) $((NOW - 60)) > "$T_DIR/run/vitals.log"

sh "$T_DIR/etc/fb/diary.sh"
OUT="$T_DIR/run/detail-9.txt"
check "detail-9.txt written" test -s "$OUT"
check "title is Ferðadagbók" grep -q '^Ferðadagbók$' "$OUT"
check "Hotel-Net combined stay" grep -q 'Hotel-Net: 1 klst\. 50 mín\., virkaði vel' "$OUT"
check "Airport-WiFi marked bad" grep -q 'Airport-WiFi: 30 mín\., datt oft út' "$OUT"
check "adblock count summed" grep -q 'Auglýsingavörn lokaði á 50 fyrirspurnir' "$OUT"
check "DNS interception noted" grep -q 'DNS-hlerun greind (einu sinni)' "$OUT"
check "yesterday event excluded" sh -c "! grep -q 'Árásarvakt varaði' '$OUT'"
check "Wi-Fi auto-repair folded count" grep -q 'Sjálfvirk Wi-Fi-viðgerð greip inn í (2 sinnum)' "$OUT"
check "data usage + cap" grep -q 'Gagnamagn um Ferdanet: 350 MB (35 % af 1000 MB gagnapoka)' "$OUT"
check "battery range + charging" grep -q 'Rafhlaða: núna 78 % (í hleðslu), fór lægst í 42 % og hæst í 78 % í dag' "$OUT"

# 2. Empty day + hung fuel gauge + ferdalog-off
: > "$T_DIR/run/ferdalog"; : > "$T_DIR/run/journal.cur"; : > "$T_DIR/run/adblock-hours.txt"; : > "$T_DIR/var/log/events.txt"
: > "$T_DIR/run/ferdanet-usage"; : > "$T_DIR/run/status.env"; : > "$T_DIR/run/vitals.log"
echo 0 > "$T_DIR/run/batt/ok"; : > "$T_DIR/run/batt/capacity"
touch "$T_DIR/etc/ferdalog-off"

sh "$T_DIR/etc/fb/diary.sh"
check "ferdalog-off message" grep -q 'Skráning á netum er slökkt' "$OUT"
check "no attacks message" grep -q 'Engar árásir eða hleranir greindust' "$OUT"
check "0 MB message" grep -q 'Gagnamagn um Ferdanet: 0 MB' "$OUT"
check "hung gauge message" grep -q 'Rafhlaða: staða óþekkt' "$OUT"

# 3. Integration checks
check "status.sh invokes fb/diary.sh" grep -q '/etc/fb/diary\.sh' "$ROOT/rootfs/etc/status.sh"
check "fbtext.c links Netöryggi -> Ferðadagbók" grep -q '"Ferðadagbók"' "$ROOT/src-ui/fbtext/fbtext.c"

t_done

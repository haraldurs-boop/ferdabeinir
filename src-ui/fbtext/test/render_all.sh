#!/bin/bash
# Build the host binary and render every fixture's pages to test/out/*.png, plus out/contact.png (thumbnail sheet).
# Usage: test/render_all.sh [scenario ...]   (default: all fixtures)
set -e
T="$(cd "$(dirname "$0")" && pwd)"; cd "$T"; mkdir -p out
gcc -DFB_HOST -O1 -w \
    -I"$T" -o out/fbtext-host ../fbtext.c -lm -lz
R="out/fbtext-host"
# name:mode:sub:detail:extra
PAGES_ALL="home:0:0:-1 tengivakt:0:0:5 wifi:1:0:-1 ferdanet:14:0:-1"
PAGES_OK="$PAGES_ALL devices:13:0:-1 bt:5:0:-1 qr:4:0:-1 backup:18:0:-1 vpn:19:0:-1 about:21:0:-1 beinir:7:0:-1 lock:11:0:-1 trend:10:0:-1 netoryggi:0:0:3"
SC=("$@"); [ ${#SC[@]} -eq 0 ] && SC=($(ls fixtures))
for s in "${SC[@]}"; do
  P="$PAGES_ALL"; [ "$s" = ok_home ] && P="$PAGES_OK"
  for p in $P; do IFS=: read n m sb d <<<"$p"
    $R --root fixtures/$s --mode $m --sub $sb --detail $d --out out/${s}__$n.png 2>/dev/null || echo "FAILED $s $n"
  done
done
# paging: second page of the 15-network list (tap the "next" button)
[ -d fixtures/wifi_list_15 ] && $R --root fixtures/wifi_list_15 --mode 1 --tap 620,860 --out out/wifi_list_15__wifi_p2.png 2>/dev/null || true
python3 - <<'PY'
import glob, os
from PIL import Image, ImageDraw
files = sorted(f for f in glob.glob("out/*__*.png"))
tw, th = 180, 320
cols = 8
rows = (len(files) + cols - 1) // cols
sheet = Image.new("RGB", (cols * (tw + 6) + 6, rows * (th + 22) + 6), (40, 40, 40))
d = ImageDraw.Draw(sheet)
for i, f in enumerate(files):
    im = Image.open(f).convert("RGB").resize((tw, th), Image.LANCZOS)
    x, y = 6 + (i % cols) * (tw + 6), 6 + (i // cols) * (th + 22)
    sheet.paste(im, (x, y + 16)); d.text((x, y + 2), os.path.basename(f)[:-4].replace("__", " / ")[:30], fill=(220, 220, 220))
sheet.save("out/contact.png"); print("rendered", len(files), "pages -> out/contact.png")
PY

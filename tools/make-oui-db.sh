#!/bin/sh
# Build rootfs/etc/oui-db.txt (prefix<TAB>vendor, about 40 000 lines) from the IEEE MA-L registry.
# The IEEE list is public; it is not shipped here because it changes often. Needs curl and python3.
set -e
OUT=${1:-rootfs/etc/oui-db.txt}
curl -sSf -o /tmp/oui.csv https://standards-oui.ieee.org/oui/oui.csv
python3 - /tmp/oui.csv "$OUT" <<'PY'
import csv, sys
with open(sys.argv[1], newline='', encoding='utf-8') as f, open(sys.argv[2], 'w') as o:
    for r in csv.DictReader(f):
        o.write(f"{r['Assignment'].upper()}\t{r['Organization Name'].strip()}\n")
PY
wc -l "$OUT"

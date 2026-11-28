#!/usr/bin/env python3
"""Download the .debs named in a list (one package per line) from deb.debian.org, checking each
file's SHA-256 against the Packages index. Usage: fetch.py Packages list.txt outdir"""
import hashlib, os, sys, urllib.request

def parse(path):
    pk, cur = {}, {}
    for line in open(path, encoding='utf-8', errors='replace'):
        if line == '\n':
            if 'Package' in cur: pk.setdefault(cur['Package'], cur)
            cur = {}; continue
        if line[0] in ' \t': continue
        k, _, v = line.partition(':'); cur[k] = v.strip()
    return pk

pk = parse(sys.argv[1]); out = sys.argv[3]; os.makedirs(out, exist_ok=True)
names = [l.strip() for l in open(sys.argv[2]) if l.strip()]
bad = 0
for n in names:
    p = pk[n]; fn = os.path.join(out, os.path.basename(p['Filename']))
    if os.path.exists(fn) and hashlib.sha256(open(fn, 'rb').read()).hexdigest() == p['SHA256']: continue
    urllib.request.urlretrieve('http://deb.debian.org/debian/' + p['Filename'], fn)
    if hashlib.sha256(open(fn, 'rb').read()).hexdigest() != p['SHA256']:
        print('CHECKSUM MISMATCH', n); os.remove(fn); bad += 1
print(f'{len(names)} packages, {bad} bad')

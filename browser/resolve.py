#!/usr/bin/env python3
"""Resolve Depends/Pre-Depends (no Recommends) for a package set in a Debian Packages index and
print the closure with download and installed sizes. Usage: resolve.py Packages pkg [pkg ...]"""
import re, sys

def parse(path):
    pk, prov, cur = {}, {}, {}
    for line in open(path, encoding='utf-8', errors='replace'):
        if line == '\n':
            if 'Package' in cur:
                pk.setdefault(cur['Package'], cur)
                for p in cur.get('Provides', '').split(','):
                    p = p.strip().split(' ')[0]
                    if p: prov.setdefault(p, []).append(cur['Package'])
            cur = {}; continue
        if line[0] in ' \t': continue
        k, _, v = line.partition(':'); cur[k] = v.strip()
    return pk, prov

def deps(p):
    out = []
    for f in ('Pre-Depends', 'Depends'):
        for alt in p.get(f, '').split(','):
            alt = alt.strip()
            if alt: out.append([re.sub(r'[ (].*', '', a.strip()).split(':')[0] for a in alt.split('|')])
    return out

pk, prov = parse(sys.argv[1])
want, seen, missing = list(sys.argv[2:]), {}, set()
while want:
    n = want.pop()
    if n in seen: continue
    name = n if n in pk else (prov.get(n, [None])[0])
    if not name: missing.add(n); continue
    if name in seen: continue
    seen[name] = pk[name]
    for alts in deps(pk[name]):
        if any(a in seen for a in alts): continue
        choice = next((a for a in alts if a in pk), None) or next((prov[a][0] for a in alts if a in prov), None)
        if choice: want.append(choice)
        else: missing.add('|'.join(alts))
inst = sum(int(p.get('Installed-Size', 0)) for p in seen.values())
dl = sum(int(p.get('Size', 0)) for p in seen.values())
big = sorted(seen.values(), key=lambda p: -int(p.get('Installed-Size', 0)))[:25]
print(f'{len(seen)} packages, download {dl/1e6:.0f} MB, installed {inst/1024:.0f} MB')
for p in big: print(f"  {int(p['Installed-Size'])/1024:7.1f} MB  {p['Package']}")
if missing: print('missing:', ' '.join(sorted(missing)))
if '--list' in sys.argv[2:]: pass
open('runtime.list', 'w').write('\n'.join(sorted(seen)) + '\n')

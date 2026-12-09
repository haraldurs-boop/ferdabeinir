#!/bin/sh
# Last-24-hours summary for the top of the event log ("Síðasti sólarhringur"), from
# /var/log/events.txt (lines "dd.mm HH:MM text", UTC, repeats folded as "(×N)") and the ad-block
# counter. Prints plain Icelandic lines; status.sh puts them on the event-log page once a minute.
B=/bin/busybox
now=$($B date -u +%s)
yr=$($B date -u +%Y)
blocked=$($B awk -v h=$((now / 3600)) '$1 + 0 > h - 24 {b += $2} END {printf "%d", b}' /run/adblock-hours.txt 2>/dev/null)
$B awk -v now="$now" -v yr="$yr" -v blocked="${blocked:-0}" '
  function days_from_civil(y, m, d,    era, yoe, doy, doe) {   # days since 1970-01-01
    y -= (m <= 2); era = int((y >= 0 ? y : y - 399) / 400); yoe = y - era * 400
    doy = int((153 * (m + (m > 2 ? -3 : 9)) + 2) / 5) + d - 1
    doe = yoe * 365 + int(yoe / 4) - int(yoe / 100) + doy
    return era * 146097 + doe - 719468
  }
  {
    split($1, dm, "."); split($2, hm, ":")
    if (dm[2] + 0 < 1 || hm[1] == "") next
    t = days_from_civil(yr, dm[2] + 0, dm[1] + 0) * 86400 + hm[1] * 3600 + hm[2] * 60
    if (t > now + 3600) t = days_from_civil(yr - 1, dm[2] + 0, dm[1] + 0) * 86400 + hm[1] * 3600 + hm[2] * 60
    if (t < now - 86400) next
    line = $0; c = 1
    if (match(line, /\(×[0-9]+\)$/)) c = substr(line, RSTART + 3, RLENGTH - 4) + 0
    if (line ~ /endurræsti Wi-Fi|skipti sjálfur yfir/) wifi += c
    else if (line ~ /Wi-Fi-vakt: (DNS|DHCP|vefviðmót|teljari)/) svc += c
    if (line ~ /Innskráning grunuð|Innskráningarhamur: kveikt sjálfkrafa/) portal += (line ~ /grunuð/) ? c : 0
    if (line ~ /Kaffihúsavakt|gátt.*VIÐVÖRUN|VIÐVÖRUN.*gátt|MAC/) gwwarn += c
    if (line ~ /Netöryggi: VIÐVÖRUN|grípur DNS/ && line !~ /ekki lengur/) dnsint += c
    if (line ~ /millilið/ && line !~ /enginn/) proxy += c
    if (line ~ /býr til svör/) rewrite += c
    if (line ~ /netdeiling um .* tengd/) bt += c
    if (line ~ /Tengivakt: (Ekki tengt neti|Ekkert internet)/) { if (!down) { down = 1; dstart = t; outages++ } }
    if (line ~ /Tengivakt: Tenging í lagi/ && down) { down = 0; outmin += int((t - dstart) / 60) }
    if (line ~ /Uppfærslur: .* (virkar|virkaði ekki|ógild)/) upd += c
  }
  function x(n) { return n == 1 ? "einu sinni" : n " sinnum" }
  END {
    if (down) outmin += int((now - dstart) / 60)
    print "Síðasti sólarhringur:"
    n = 0
    if (outages) { printf "· Netrof: %s, alls um %d mín.\n", x(outages), outmin; n++ }
    if (wifi)    { printf "· Wi-Fi endurræst: %s\n", x(wifi); n++ }
    if (svc)     { printf "· Þjónustur lagaðar (DNS, DHCP, vefur): %s\n", x(svc); n++ }
    if (portal)  { printf "· Innskráningarsíður greindar: %d\n", portal; n++ }
    if (dnsint)  { printf "· DNS-hlerun nets greind: %s\n", x(dnsint); n++ }
    if (proxy)   { printf "· Milliliður (proxy) greindur: %s\n", x(proxy); n++ }
    if (rewrite) { printf "· DNS-þjónn nets falsaði svör: %s\n", x(rewrite); n++ }
    if (gwwarn)  { printf "· Viðvaranir um gátt (MAC breyttist): %d\n", gwwarn; n++ }
    if (bt)      { printf "· Bluetooth-varaleið notuð: %s\n", x(bt); n++ }
    if (upd)     { printf "· Uppfærsluatburðir: %d\n", upd; n++ }
    if (!n) print "· Ekkert þurfti að laga."
    printf "· Auglýsingavörn lokaði á %d fyrirspurnir\n", blocked
  }' /var/log/events.txt 2>/dev/null

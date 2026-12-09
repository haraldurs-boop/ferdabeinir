#!/bin/sh
# Local weather for Beinir's sky (v3.2 3.4), 28 Nov. Every 45 min while the uplink works.
# Privacy: no IP geolocation. The city comes from the time zone we already know (/run/localtz.txt,
# e.g. Europe/Madrid -> Madrid; default Reykjavik); only that city name and its coordinates go to
# Open-Meteo (no key, no account). Plain HTTP: weather is not secret, and busybox TLS is slow.
# Writes /run/weather.txt: "epoch code is_day temp_C city" (code = WMO weather code).
B=/bin/busybox
OUT=/run/weather.txt
while true; do
  if $B grep -q "^ok" /run/netstate.txt 2>/dev/null && [ ! -f /run/flight ]; then
    z=$($B awk '{print $1}' /run/localtz.txt 2>/dev/null); city=${z##*/}; city=$(echo "${city:-Reykjavik}" | $B tr '_' ' ')
    [ "$city" = "$z" ] && city=Reykjavik                     # "UTC" or similar: no city in it
    q=$(echo "$city" | $B sed 's/ /%20/g')
    if [ "$($B cat /run/weather.city 2>/dev/null)" != "$city" ]; then
      g=$($B timeout 30 $B wget -q -T 15 -O - "http://geocoding-api.open-meteo.com/v1/search?name=$q&count=1" 2>/dev/null)
      lat=$(echo "$g" | $B sed -n 's/.*"latitude":\([-0-9.]*\).*/\1/p'); lon=$(echo "$g" | $B sed -n 's/.*"longitude":\([-0-9.]*\).*/\1/p')
      [ -n "$lat" ] && [ -n "$lon" ] && { echo "$lat $lon" > /run/weather.pos; echo "$city" > /run/weather.city; }
    fi
    set -- $($B cat /run/weather.pos 2>/dev/null)
    if [ -n "$2" ]; then
      f=$($B timeout 30 $B wget -q -T 15 -O - "http://api.open-meteo.com/v1/forecast?latitude=$1&longitude=$2&current=temperature_2m,weather_code,is_day" 2>/dev/null)
      cur=$(echo "$f" | $B sed -n 's/.*"current":{\(.*\)}.*/\1/p')
      t=$(echo "$cur" | $B sed -n 's/.*"temperature_2m":\([-0-9.]*\).*/\1/p')
      c=$(echo "$cur" | $B sed -n 's/.*"weather_code":\([0-9]*\).*/\1/p')
      d=$(echo "$cur" | $B sed -n 's/.*"is_day":\([01]\).*/\1/p')
      [ -n "$c" ] && [ -n "$t" ] && echo "$($B date +%s) $c ${d:-1} $t $city" > $OUT.tmp && $B mv $OUT.tmp $OUT
    fi
    $B sleep 2700
  else $B sleep 120; fi
done

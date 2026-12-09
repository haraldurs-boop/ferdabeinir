#!/bin/sh
# Ferðadagbók: daily plain-language summary shown only on the phone under Netöryggi (/run/detail-9.txt).
# Reads local files only (ferdalog, adblock-hours, events.txt, ferdanet-usage, vitals.log, /run/batt).
. "${0%/*}/lib.sh"

now=${FB_NOW:-$($B date -u +%s)}
yr=${FB_YEAR:-$($B date -u +%Y)}
tzo=0; tzl="tími á Íslandi"
if [ -r "$FB_RUN/localtz.txt" ] && read -r tzz _tzo < "$FB_RUN/localtz.txt"; then
  case "$_tzo" in ''|*[!0-9-]*) ;; *) tzo=$_tzo; tzl="${tzz##*/}";; esac
fi
[ "$tzo" = 0 ] && tzl="tími á Íslandi"

local_now=$((now + tzo))
today_start=$(( (local_now / 86400) * 86400 - tzo ))
dmy=$($B date -u -d "@$local_now" '+%d.%m.' 2>/dev/null || echo "")
ymd_utc=${FB_YMD:-$($B date -u -d "@$now" '+%Y%m%d' 2>/dev/null || $B date -u '+%Y%m%d')}

{
  echo "Ferðadagbók"
  echo "Í dag${dmy:+ ($dmy)} · $tzl"

  echo "## Net dagsins"
  if [ -f "$FB_ETC/ferdalog-off" ]; then
    echo "Skráning á netum er slökkt."
  else
    jfile="$FB_RUN/ferdalog"
    [ -f "$jfile" ] || jfile="$FB_ETC/ferdalog"
    curfile="$FB_RUN/journal.cur"
    $B awk -F'\t' -v ts="$today_start" -v now="$now" '
      FILENAME == cur {
        if (NF >= 6 && now >= ts) {
          s = $2; sub(/ +$/, "", s); st = $1 + 0; m = $3 + 0; b = $4 + 0; ps = $5 + 0; pn = $6 + 0; fl = (NF >= 7 ? $7 : "")
          if (st < ts && now > st) {
            frac = (now - ts) / (now - st)
            m = int(m * frac + 0.5); b = int(b * frac + 0.5)
          }
          if (m > 0) {
            if (!(s in seen)) { order[++n] = s; seen[s] = 1 }
            mins[s] += m; bad[s] += b; psum[s] += ps; pcnt[s] += pn; flags[s] = flags[s] fl
          }
        }
        next
      }
      NF >= 7 && ($2 + 0) >= ts {
        s = $3; sub(/ +$/, "", s); st = $1 + 0; en = $2 + 0; m = $4 + 0; b = $5 + 0; ap = $6 + 0; fl = $7
        if (st < ts && en > st) {
          frac = (en - ts) / (en - st)
          m = int(m * frac + 0.5); b = int(b * frac + 0.5)
        }
        if (m > 0) {
          if (!(s in seen)) { order[++n] = s; seen[s] = 1 }
          mins[s] += m; bad[s] += b
          if (ap >= 0) { psum[s] += ap * m; pcnt[s] += m }
          flags[s] = flags[s] fl
        }
      }
      END {
        if (n == 0) { print "Ekkert net skráð í dag."; exit }
        lim = (n > 5 ? 5 : n)
        for (i = 1; i <= lim; i++) {
          s = order[i]; m = mins[s]; b = bad[s]
          r = (m > 0 ? b / m : 0)
          q = (r > 0.10 ? "datt oft út" : (r > 0.02 ? "stundum ótengt" : "virkaði vel"))
          h = int(m / 60); rm = m % 60
          tm = (h > 0 ? h " klst. " rm " mín." : rm " mín.")
          ex = ""
          if (index(flags[s], "p")) ex = ex ", innskráning"
          if (index(flags[s], "b")) ex = ex ", varanet"
          if (index(flags[s], "a")) ex = ex ", VIÐVÖRUN"
          if (pcnt[s] > 0) printf "· %s: %s, %s (%d ms%s)\n", s, tm, q, int(psum[s] / pcnt[s]), ex
          else printf "· %s: %s, %s%s\n", s, tm, q, ex
        }
        if (n > 5) printf "· … og %d önnur net.\n", n - 5
      }
    ' cur="$curfile" "$curfile" "$jfile" 2>/dev/null
  fi

  echo "## Varnir"
  h_start=$((today_start / 3600))
  blocked=$($B awk -v h="$h_start" '$1 + 0 >= h {b += $2} END {printf "%d", b}' "$FB_RUN/adblock-hours.txt" 2>/dev/null)
  blocked=${blocked:-0}
  if [ "$blocked" -gt 0 ] 2>/dev/null; then
    echo "· Auglýsingavörn lokaði á $blocked fyrirspurnir."
  else
    echo "· Auglýsingavörn: engar auglýsingar stöðvaðar í dag."
  fi

  $B awk -v ts="$today_start" -v now="$now" -v yr="$yr" '
    function days_from_civil(y, m, d,    era, yoe, doy, doe) {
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
      if (t < ts) next
      line = $0; c = 1
      if (match(line, /\(×[0-9]+\)$/)) c = substr(line, RSTART + 3, RLENGTH - 4) + 0
      if (line ~ /Kaffihúsavakt|gátt.*VIÐVÖRUN|VIÐVÖRUN.*gátt|ARP-svik/) gwwarn += c
      if (line ~ /Netöryggi: VIÐVÖRUN|grípur DNS/ && line !~ /ekki lengur/) dnsint += c
      if (line ~ /millilið/ && line !~ /enginn/) proxy += c
      if (line ~ /býr til svör/) rewrite += c
      if (line ~ /Innskráning grunuð|Innskráningarhamur: kveikt sjálfkrafa/) portal += (line ~ /grunuð/) ? c : 0
      if (line ~ /endurræsti Wi-Fi|skipti sjálfur yfir/) wifi += c
    }
    function x(n) { return n == 1 ? "einu sinni" : n " sinnum" }
    END {
      sec = 0
      if (gwwarn)  { printf "· Árásarvakt varaði við breyttri gátt (%s).\n", x(gwwarn); sec++ }
      if (dnsint)  { printf "· DNS-hlerun greind (%s).\n", x(dnsint); sec++ }
      if (proxy)   { printf "· Milliliður (proxy) á neti greindur (%s).\n", x(proxy); sec++ }
      if (rewrite) { printf "· Falsaðir DNS-svarar greindir (%s).\n", x(rewrite); sec++ }
      if (!sec)    print "· Engar árásir eða hleranir greindust."
      if (portal)  printf "· Innskráningarsíða opnuð (%d sinnum).\n", portal
      if (wifi)    printf "· Sjálfvirk Wi-Fi-viðgerð greip inn í (%s).\n", x(wifi)
    }
  ' "$FB_LOG/events.txt" 2>/dev/null

  echo "## Gagnamagn og rafhlaða"
  fn_bytes=0
  if [ -r "$FB_RUN/ferdanet-usage" ] && read -r _fd _fa _ft < "$FB_RUN/ferdanet-usage"; then
    [ "$_fd" = "$ymd_utc" ] && fn_bytes=${_fa:-0}
  fi
  cap_mb=0; cap_pct=0
  if [ -r "$FB_RUN/status.env" ]; then
    eval "$($B awk -F= '$1 == "CAP_MB" || $1 == "CAP_PCT" { print $1 "=" $2 }' "$FB_RUN/status.env" 2>/dev/null)"
    cap_mb=${CAP_MB:-0}; cap_pct=${CAP_PCT:-0}
  fi
  data_str=$($B awk -v b="${fn_bytes:-0}" 'BEGIN {
    if (b >= 1073741824) { s = sprintf("%.1f GB", b / 1073741824); gsub(/\./, ",", s); print s }
    else if (b >= 1048576) printf "%d MB", int(b / 1048576 + 0.5)
    else if (b > 0) printf "%d KB", int(b / 1024 + 0.5)
    else print "0 MB"
  }')
  if [ "$cap_mb" -gt 0 ] 2>/dev/null; then
    echo "· Gagnamagn um Ferdanet: $data_str ($cap_pct % af $cap_mb MB gagnapoka)."
  else
    echo "· Gagnamagn um Ferdanet: $data_str."
  fi

  b_cap=$($B cat "$FB_RUN/batt/capacity" 2>/dev/null)
  b_st=$($B cat "$FB_RUN/batt/status" 2>/dev/null)
  b_ok=$($B cat "$FB_RUN/batt/ok" 2>/dev/null)
  case "$b_st" in
    Charging|Full) st_is="í hleðslu" ;;
    Discharging|"Not charging") st_is="á rafhlöðu" ;;
    *) st_is="" ;;
  esac
  if [ "$b_ok" = "0" ] || [ -z "$b_cap" ]; then
    echo "· Rafhlaða: staða óþekkt (mælir svarar ekki)."
  else
    b_range=$($B awk -v ts="$today_start" '
      ($1 + 0) >= ts && ($5 + 0) > 0 {
        c = $5 + 0
        if (!n++) { mn = c; mx = c }
        if (c < mn) mn = c
        if (c > mx) mx = c
      }
      END { if (n > 0 && mn != mx) printf "fór lægst í %d %% og hæst í %d %% í dag", mn, mx }
    ' "$FB_RUN/vitals.log" 2>/dev/null)
    if [ -n "$b_range" ]; then
      echo "· Rafhlaða: núna $b_cap %${st_is:+ ($st_is)}, $b_range."
    else
      echo "· Rafhlaða: núna $b_cap %${st_is:+ ($st_is)}."
    fi
  fi
} | fb_write_atomic "$FB_RUN/detail-9.txt"

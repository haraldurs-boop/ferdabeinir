#!/bin/sh
# Icelandic case for network names in sentences (29 Nov): "tengt við Brekkuhjalla", "á Laugavegi".
#   fall.sh acc NAME   (við, yfir á)      fall.sh dat NAME   (á, frá)
# Only well-known Icelandic word endings of the last part (after a space or hyphen) are declined;
# anything else (English names, codes) is returned as it is: no declension beats a wrong one.
# The same table is in fbtext (fall_acc) - keep them together.
c=$1; n=$(printf '%s' "$2" | /bin/busybox sed 's/ *$//')
printf '%s\n' "$n" | /bin/busybox awk -v c="$c" '
BEGIN {
  # ending  accusative  dative
  t["hjalli"]="hjalla hjalla"; t["bakki"]="bakka bakka"; t["hagi"]="haga haga"; t["skóli"]="skóla skóla"
  t["hellir"]="helli helli"; t["vegur"]="veg vegi"; t["garður"]="garð garði"; t["dalur"]="dal dal"
  t["salur"]="sal sal"; t["fjörður"]="fjörð firði"; t["lækur"]="læk læk"; t["hóll"]="hól hóli"
  t["bær"]="bæ bæ"; t["staður"]="stað stað"; t["staðir"]="staði stöðum"; t["gestir"]="gesti gestum"
  t["gata"]="götu götu"; t["kirkja"]="kirkju kirkju"; t["stofa"]="stofu stofu"; t["smiðja"]="smiðju smiðju"
  t["búð"]="búð búð"; t["hlíð"]="hlíð hlíð"; t["vík"]="vík vík"; t["höfn"]="höfn höfn"
  t["hús"]="hús húsi"; t["tún"]="tún túni"; t["holt"]="holt holti"; t["nes"]="nes nesi"; t["fell"]="fell felli"
  t["foss"]="foss fossi"; t["hamar"]="hamar hamri"; t["heimili"]="heimili heimili"; t["torg"]="torg torgi"
}
{ s = $0; w = s; sub(/.*[ -]/, "", w); lw = tolower(w)
  if (lw !~ /^[a-záéíóúýþæöð]+$/) { print s; exit }
  for (e in t) if (length(lw) >= length(e) && substr(lw, length(lw) - length(e) + 1) == e) {
    if (length(e) > best) { best = length(e); be = e } }
  if (!best) { print s; exit }
  split(t[be], f, " "); r = (c == "dat") ? f[2] : f[1]
  # keep the capital letter when the whole word is the ending ("Gestir" -> "Gesti")
  if (length(w) == length(be) && substr(w, 1, 1) != substr(lw, 1, 1)) r = toupper(substr(r, 1, 1)) substr(r, 2)
  print substr(s, 1, length(s) - length(be)) r }'

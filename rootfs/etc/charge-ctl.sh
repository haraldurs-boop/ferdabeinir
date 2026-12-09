#!/bin/sh
# Charge control (constraints 1.1, 1.4): stop charging the battery at >= 65 % or > 38 C,
# resume at <= 60 % and < 36 C (hysteresis).
# Uses battery_charging_enabled: only battery charging stops, the charger input stays on, so at the
# ceiling the phone runs from the charger instead of the battery. The old method (charging_enabled=0)
# cut the USB input completely; the phone then drew nothing and a travel charger switched itself
# off for good (night 23-24 Nov: battery ran flat while "plugged in").
. /etc/hw.sh
B=$PSB
CTL=battery_charging_enabled
if [ $KMAIN = 0 ]; then
[ -w $B/$CTL ] || CTL=charging_enabled                  # fallback: old method
[ "$CTL" = battery_charging_enabled ] && echo 1 > $B/charging_enabled 2>/dev/null   # input on
else
# mainline: our qcom-smbchg patch, charge_behaviour on the USB supply: "auto" charges, "inhibit-charge"
# holds the battery while the USB input stays online (same effect as battery_charging_enabled=0)
echo auto > $PSU/charge_behaviour 2>/dev/null
fi
chg_set() {   # 1 = charge, 0 = hold
  if [ $KMAIN = 0 ]; then echo $1 > $B/$CTL
  elif [ "$1" = 0 ]; then echo inhibit-charge > $PSU/charge_behaviour
  else echo auto > $PSU/charge_behaviour; fi
}
# mainline: float voltage 4.00 V every day (65 %); 4.35 V only during a trip charge (kernel 9a4522e5a, 28 Nov)
vf_set() { [ $KMAIN = 1 ] && [ "$($B_ cat $PSU/constant_charge_voltage 2>/dev/null)" != "$1" ] && echo $1 > $PSU/constant_charge_voltage 2>/dev/null; }
B_=/bin/busybox
state=""
while true; do
  c=$(cat $B/capacity 2>/dev/null); t=$(cat $B/temp 2>/dev/null)
  want=""
  # "charge for a trip" (/etc/charge-full, from the screen): up to 100 % once, then back to the 65 % rule.
  # 28 Nov: also ends once the charger has been unplugged for 5 min (the trip has started)
  if [ -f /etc/charge-full ] && [ "$($B_ cat $PSU/online 2>/dev/null)" = 0 ]; then
    off=$(( ${off:-0} + 1 ))
    [ $off -ge 30 ] && { rm -f /etc/charge-full; off=0; /bin/sh /etc/ev.sh "Hleðsla: ferðahleðslu lokið (tekið úr sambandi við ${c}%), aftur 65 % reglan"; }
  else off=0; fi
  if [ -f /etc/charge-full ]; then
    if [ -n "$c" ] && { [ "$c" -ge 100 ] || [ "$(cat $B/status 2>/dev/null)" = Full ]; }; then
      rm -f /etc/charge-full; /bin/sh /etc/ev.sh "Hleðsla: 100 %, tilbúinn í ferð. Fer aftur í 65 % regluna"
    elif [ -n "$t" ] && [ "$t" -le 380 ]; then vf_set 4350000; chg_set 1; state=1; sleep 10; continue; fi
  fi
  vf_set 4000000
  if [ -z "$t" ] && [ -f /run/batt/hung ]; then want=0   # 8 Dec: fuel gauge hung (battd) = blind to heat: never charge blind
  elif [ -n "$t" ] && [ "$t" -gt 380 ]; then want=0
  elif [ -n "$c" ] && [ "$c" -ge 65 ]; then want=0
  elif [ -n "$c" ] && [ "$c" -le 60 ] && [ -n "$t" ] && [ "$t" -lt 360 ]; then want=1
  fi
  if [ -n "$want" ]; then
    chg_set $want
    if [ "$want" != "$state" ] && [ -n "$state" ]; then
      if [ "$want" = 0 ]; then if [ -n "$t" ]; then tt="$((t/10)) °C"; else tt="rafhlöðumælir svarar ekki"; fi
        /bin/sh /etc/ev.sh "Hleðsla: stöðvuð við ${c:-?}% ($tt), síminn keyrir á hleðslutækinu"
      else /bin/sh /etc/ev.sh "Hleðsla: hafin aftur við ${c}%"; fi
    fi
    state=$want
  fi
  sleep 10
done

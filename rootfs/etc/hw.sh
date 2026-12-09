# Per-kernel hardware paths (sourced with ". /etc/hw.sh" by init and the scripts in /etc).
# Same rootfs boots Linux 3.18 (downstream, "3.*") and mainline 7.x. The 3.* branch holds the old values.
# Variables: KMAIN (0 = 3.18, 1 = mainline), PSB (battery supply; on mainline the battd mirror /run/batt, PSB_REAL the
#            driver), PSU (USB charger supply),
#            BLP (backlight brightness file), BLMIN (lowest visible non-zero level).
case "$(/bin/busybox uname -r)" in
3.*)
  KMAIN=0
  PSB=/sys/class/power_supply/battery
  PSU=$PSB
  BLP=/sys/class/leds/lcd-backlight/brightness
  BLMIN=0
  ;;
*)
  KMAIN=1
  # 8 Dec: the fuel gauge driver can hang (pmi8994_fg) and freeze every reader. Only /etc/fb/battd.sh reads PSB_REAL;
  # everyone else reads its mirror (same file names) and never blocks. Empty files = unknown (gauge hung).
  PSB_REAL=/sys/class/power_supply/qcom-battery
  PSB=/run/batt
  PSU=/sys/class/power_supply/qcom-smbchg-usb
  BLP=/sys/class/backlight/backlight/brightness   # 0-255; below ~10 the panel looks off
  BLMIN=10
  ;;
esac

# cpu_max_c: highest CPU/SoC temperature in whole degrees C (0 if no sensor).
# 3.18: tsens_tz_sensor* in degrees. Mainline: every zone except PMIC/battery ones, millidegrees.
cpu_max_c() {
  _m=0
  for _z in /sys/class/thermal/thermal_zone*; do
    _ty=$(/bin/busybox cat $_z/type 2>/dev/null); _t=""
    case "$KMAIN:$_ty" in
      0:tsens_tz_sensor*) _t=$(/bin/busybox cat $_z/temp 2>/dev/null);;
      1:*) case "$_ty" in *pm8*|*pmi*|*battery*|*bms*) ;; *) _t=$(/bin/busybox cat $_z/temp 2>/dev/null); [ -n "$_t" ] && _t=$((_t / 1000));; esac;;
    esac
    [ "${_t:-0}" -gt "$_m" ] 2>/dev/null && _m=$_t
  done
  echo $_m
}

# pmic_c10: PMIC die temperature in tenths of a degree C (empty if no sensor). 9 Dec: the fallback for the
# thermal guard when the fuel gauge hangs (battery temp unknown). Never reads the battery zone (it can hang).
pmic_c10() {
  for _z in /sys/class/thermal/thermal_zone*; do
    case "$(/bin/busybox cat $_z/type 2>/dev/null)" in
      pm8937-thermal|pm8937_tz) _t=$(/bin/busybox cat $_z/temp 2>/dev/null)
        case "$_t" in ''|*[!0-9-]*) ;; *) [ $KMAIN = 1 ] && echo $((_t / 100)) || echo $((_t * 10)); return;; esac;;
    esac
  done
}

# chg_en: 1 if battery charging is allowed, 0 if held (empty if unknown)
chg_en() {
  if [ $KMAIN = 0 ]; then /bin/busybox cat $PSB/charging_enabled 2>/dev/null
  else case "$(/bin/busybox cat $PSU/charge_behaviour 2>/dev/null)" in *"[inhibit-charge]"*) echo 0;; "") ;; *) echo 1;; esac
  fi
}

# input_by_name "<device name>": prints /dev/input/eventN of the first input device with that name
# (creates the node if devtmpfs did not). Prints nothing if absent.
input_by_name() {
  for _e in /sys/class/input/event*; do
    [ "$(/bin/busybox cat $_e/device/name 2>/dev/null)" = "$1" ] || continue
    _dn=${_e##*/}; _mm=$(/bin/busybox cat $_e/dev)
    /bin/busybox mkdir -p /dev/input
    [ -c /dev/input/$_dn ] || /bin/busybox mknod /dev/input/$_dn c ${_mm%:*} ${_mm#*:}
    echo /dev/input/$_dn; return 0
  done
  return 1
}

# mload MODULE...: load kernel modules with their dependencies, in the right order (27 Nov: busybox
# modprobe loaded msm and btqcomsmd before what they need -> "Unknown symbol", Bluetooth never came up).
# modules.dep lists every module a module needs; they load in reverse order of the list, then the module.
mload() {
  _d=/lib/modules/$(/bin/busybox uname -r)
  for _m in "$@"; do
    _l=$(/bin/busybox grep -E "(^|/)${_m}\.ko(\.[a-z]+)?:" $_d/modules.dep 2>/dev/null | /bin/busybox head -n 1)
    [ -n "$_l" ] || { echo "mload: $_m not found" > /dev/kmsg; continue; }
    _rev=""; for _x in ${_l#*:}; do _rev="$_x $_rev"; done
    for _x in $_rev ${_l%%:*}; do /bin/busybox insmod $_d/$_x 2>/dev/null; done
  done
}

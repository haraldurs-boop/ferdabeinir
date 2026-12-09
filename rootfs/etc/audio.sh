#!/bin/sh
# Audio on demand (1 Dec): the ADSP (audio Hexagon, its own processor: no modem, no radio) and the QDSP6/WCD sound
# stack are started only when something needs sound (Doom, alerts), so a router that is just routing pays nothing
# but the 17 MB the ADSP's memory region reserves. Headphones, microphones and the loudspeaker (TFA9896 on the
# quinary MI2S, needs yamcha-spk.dtb and the patched tfa989x module; volume capped, no DSP speaker protection).
#   audio.sh on       start ADSP + modules, set the headphone and microphone paths (idempotent)
#   audio.sh status   "on CARD" / "off"
# amixer comes from the browser's Alpine chroot (/data/browser-wpe, alsa-utils).
B=/bin/busybox
. /etc/hw.sh
R=/data/browser-wpe
card() { $B grep -q "bq-yamcha" /proc/asound/cards 2>/dev/null; }
mixer() {   # name value
  [ -x $R/usr/bin/amixer ] || return 0
  for m in proc sys dev; do $B grep -q " $R/$m " /proc/mounts || mount --bind /$m $R/$m; done
  $B chroot $R /usr/bin/amixer -q -c 0 cset "name=$1" "$2" 2>/dev/null
}
case "$1" in
  on)
    card && exit 0
    # a device tree without the ADSP (e.g. the plain GPU one): no sound possible, fail at once
    $B grep -q okay /sys/firmware/devicetree/base/soc@0/remoteproc@c200000/status 2>/dev/null || exit 1
    mload qcom_q6v5_pas
    adsp_up() { for r in /sys/class/remoteproc/remoteproc*; do [ "$($B cat $r/name 2>/dev/null)" = adsp ] && [ "$($B cat $r/state)" = running ] && return 0; done; return 1; }
    n=0; until adsp_up || [ $n -ge 10 ]; do $B sleep 1; n=$((n + 1)); done
    mload apr q6core q6afe q6afe-clocks q6afe-dai q6asm q6asm-dai q6adm q6routing q6cvp q6cvs q6mvm q6voice q6voice-dai \
          snd-soc-msm8916-digital snd-soc-msm8916-analog snd-soc-tfa989x snd-soc-qcom-common snd-soc-apq8016-sbc
    n=0; until card || [ $n -ge 15 ]; do $B sleep 1; n=$((n + 1)); done
    card || { echo "audio: no sound card" > /dev/kmsg; exit 1; }
    # playback: MultiMedia1 -> primary MI2S -> RX1/RX2 -> headphones
    mixer "PRI_MI2S_RX Audio Mixer MultiMedia1" 1
    mixer "RX1 MIX1 INP1" RX1; mixer "RX2 MIX1 INP1" RX2; mixer "RDAC2 MUX" RX2; mixer "HPHL" 1; mixer "HPHR" 1
    # loudspeaker (TFA9896 in DSP bypass, capped in the driver at the Android level): MultiMedia1 -> quinary MI2S
    mixer "QUIN_MI2S_RX Audio Mixer MultiMedia1" 1   # on/off follows the headphone jack (kernel jack pins)
    # capture: handset microphone -> ADC1 -> DEC1 -> tertiary MI2S -> MultiMedia2
    mixer "MultiMedia2 Mixer TERT_MI2S_TX" 1; mixer "DEC1 MUX" ADC1; mixer "CIC1 MUX" AMIC; mixer "ADC1 Volume" 6
    [ -f /run/browser-active ] || for m in dev sys proc; do umount $R/$m 2>/dev/null; done
    echo "audio on" > /dev/kmsg ;;
  status)
    if card; then echo "on $($B awk 'NR==1{print $2}' /proc/asound/cards)"; else echo off; fi ;;
  *) echo "usage: audio.sh on|status"; exit 2 ;;
esac
exit 0

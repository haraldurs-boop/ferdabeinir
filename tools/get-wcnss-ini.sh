#!/bin/sh
# Optional: WCNSS_qcom_cfg.ini for the Wi-Fi chip. Normally not needed: fw-fetch.sh takes the phone's own
# ini from its system partition and writes our settings into it. If your phone's copy is missing, this
# fetches the one we tested with from Essential's open device tree (pinned commit). That repository has no
# licence file, so the file is downloaded by you, not shipped here. fw-fetch.sh applies our settings to it.
set -e
OUT=${1:-rootfs/etc/wcnss/WCNSS_qcom_cfg.ini}
mkdir -p "$(dirname "$OUT")"
curl -sSf -o "$OUT" https://raw.githubusercontent.com/EssentialOpenSource/device_essential_mata/7343aaa1ce951b47dd798190a216aa8df4997021/WCNSS_qcom_cfg.ini
echo "73b354553da308e3bc8c281894001e9cd6e69003ceeb9fba71f1f936236d61df  $OUT" | sha256sum -c -
echo "saved to $OUT; fw-fetch.sh will set gRoamIntraBand=1 gEnableFastRoamInConcurrency=0 BandCapability=0"

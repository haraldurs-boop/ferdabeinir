# Halving the idle power draw (December 2026)

With the screen off and the router running on battery, the draw of the bq Aquaris U2 went from about
250 mA to about 125 mA.

| State | Median / mean current on battery | Estimated runtime |
|---|---|---|
| Start: backlight off, display pipeline still running | ~250 mA | ~11 h |
| Display pipeline powered down when the screen is off | mean ~180 mA (8 samples over 80 min) | ~15 h |
| Interconnect provider, so the bus clocks can scale down | 138 / 143 mA (78 samples over 21 min) | ~18 h |
| L2 power collapse per CPU cluster, CCI at 533 MHz, fewer RPM messages | 122 / 127 mA (37 samples over 36 min) | ~20 h |

Read the table with care. Each row is one session on one phone, on a different day, read from the fuel
gauge (`current_now`), not from a lab meter. Two of the eight cores are online on battery
(`rootfs/etc/powersave.sh`). The runtimes are estimates.

## What made the difference

### 1. "Screen off" was not display off (~70 mA)

Setting the backlight to 0 left MDSS, DSI and the panel scanning at 60 Hz. The UI now does
`FBIOBLANK` / `FB_BLANK_POWERDOWN` at brightness 0 and unblanks before it restores the backlight.
This change is in `fbtext`; the copy under `src-ui/` in this repository is older and does not have it yet.

### 2. Bus clocks were stuck at maximum

`clk-smd-rpm` votes the maximum for the bus clocks at probe, and without an interconnect provider nothing
ever lowers it. Adding the MSM8937 NoC nodes and paths for CPU, display, USB and Wi-Fi firmware lets them
scale. Paired on/off runs on the charger showed +25 to +35 mA.

Two things broke on the way:

- The Wi-Fi firmware (WCNSS) crashed in a loop when the votes dropped during its boot. The driver now votes
  full speed while it boots and for 15 s after.
- USB network throughput fell from 12.0 to 7.3 MB/s. The USB driver now votes full speed while a cable is
  connected.

Known and unfixed: one display FIFO underrun (`04000000`, INTF1) is logged at every screen wake.

### 3. L2 power collapse per cluster (~15 mA)

- The firmware only works in PSCI OS-initiated mode: it takes composite state-IDs but rejects
  `SET_SUSPEND_MODE`, so the device tree uses `force-psci-domains`.
- All eight CPUs get a power domain, below one domain per cluster. The state-IDs follow the downstream
  `msm8937-pm.dtsi`: `0x41000053` is L2 power collapse.
- A cluster's PLL and clock mux must not be reprogrammed while the cluster is collapsed, and another cluster
  can start that change. A cpufreq notifier keeps the target cluster awake for the duration.
- The state is off at boot. `powersave.sh` turns it on about two minutes later, when the watchdog is running.
  `touch /etc/l2sleep-off` keeps it off at the next boot;
  `echo 0 > /sys/module/cpuidle_psci_domain/parameters/max_state` turns it off at once.

In paired runs (screen off, two cores, on the charger) it saved +21, +18 and +6 mA, and +13, +17 and +14 mA
in an independent repeat. The cluster is asleep about 97 % of the time.

### 4. Repeated RPM messages

The RPM interconnect driver sent the same bandwidth values again at every cpufreq transition, about 40
messages each time. It now sends only values that changed: 15 RPM interrupts in 40 s across 931 transitions,
with the screen off.

## What did not help

| Tried | Result |
|---|---|
| CPU-only power collapse on all eight cores, without the cluster level | about 4 mA |
| Disabling the unused video codec (venus) | nothing measurable (still needed so the clock controller reaches `sync_state`) |
| CCI 800 → 533 → 400 MHz | +1.4 mA, then -0.6 mA: noise. 533 MHz is kept as the vendor maximum |
| System-level WFI (`0x42000153`) on top of the L2 state | -1.6 mA and +1.3 mA: noise |
| VDD_APC retention (`0x42000253`) | **froze the phone on first use**, also with the restore voltage programmed into `PMIC_DATA_3`. Left out |

A detail that cost time: asking for a CCI clock of 533333333 Hz gave 800 MHz, because the achievable
533333202 Hz is slightly lower and the request was rounded up.

## Costs

With L2 power collapse on:

- USB ping round trip: 0.29 → 0.49 ms
- eMMC sequential read: 276 → about 240 MB/s (random 4 KiB reads unchanged)
- Wi-Fi and USB throughput: unchanged

## Testing

A 12-hour soak test passed with the L2 state on: one status line per minute (720 in all), no reboot, no gap and
no new kernel warning, with the uplink and the access point up in every sample. Every 30 minutes while on USB a
stress cycle ran (23 in all): seven cores taken offline and back ten times, then 100 rounds of forced frequency
changes on both clusters. The kernel was then made the default and rebooted into.

The hotplug stress also showed that the 128 KB kernel log wraps in a few hours under such a load, taking the
boot messages with it. `rootfs/etc/dmesgsave.sh` now keeps a separate copy of the log from shortly after boot.

## Files

- [`kernel-patches/`](../kernel-patches/): the kernel changes
- `rootfs/etc/powersave.sh`: two cores on battery, turns the L2 state on
- `rootfs/etc/dmesgsave.sh`: keeps the kernel log on flash

The work was done with an AI assistant (Claude) and verified on the device.

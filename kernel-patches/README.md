# Kernel patches for the power work

Base: [msm89x7-mainline/linux](https://github.com/msm89x7-mainline/linux), branch `msm89x7/7.1.3`.
Background and measurements: [docs/power.md](../docs/power.md).

Apply in order. They have been checked to apply to the branch above with `git apply`; they have only been
built and run on top of the author's board tree.

| File | Contents |
|---|---|
| `0001-msm8937-interconnect.patch` | NoC nodes and paths (CPU, display, USB, Wi-Fi firmware), with the two throughput and boot fixes |
| `0002-cpuidle-psci-domain-max-state.patch` | `max_state` limit for domain states, and keeps a cluster awake while its clock changes |
| `0003-interconnect-icc-rpm-send-only-changes.patch` | no repeated RPM bandwidth messages |
| `0004-msm8937-cci-533mhz.patch` | CCI clock request that really gives 533 MHz |
| `yamcha-power.dtsi` | the power-related nodes from the board device tree (bq Aquaris U2), for reference: the full board file is not part of this repository |

Kernel config needed in addition: `CONFIG_INTERCONNECT_QCOM=y`, `CONFIG_INTERCONNECT_QCOM_MSM8937=y`.

The patches are GPL-2.0, like the Linux kernel. The device tree excerpt is BSD-3-Clause, like the board file
it comes from.

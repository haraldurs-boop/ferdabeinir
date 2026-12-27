# Ferðabeinir

A pocket travel router built from an old Android phone (**bq Aquaris U2**, Qualcomm MSM8940, 2 GB RAM) running mainline Linux (`7.1.x`) with a static busybox userland.

One Wi-Fi radio (`wcn36xx`) serves two roles simultaneously:
- `wlan0`: uplink client (hotel / airport Wi-Fi)
- `ap0`: personal access point (**Ferdanet**, `hostapd` + `dnsmasq`)

## Features
- **Touchscreen UI (`src-ui/fbtext/`) & Web UI (`src-ui/web/`)** in Icelandic, with live status, arrival wizard, network history, and a daily plain-language travel diary (*Ferðadagbók*).
- **Captive-portal helper (`rootfs/etc/captive.sh`, `rootfs/etc/fb/portal.sh`)**: safely handles hotel/airport login pages (refuses password/personal-data forms, verifies real HTTPS connectivity before marking online).
- **Privacy & security**: DNS-over-TLS (`src-dns/dotfwd.c`) with fallback, hourly-counted ad/tracker blocking (`adcount.sh`, `fb/adpause.sh`), gateway ARP-spoofing watch (`ids.sh`), and optional Tailscale exit-node VPN (`vpn.sh`, `vpnguard.sh`).
- **v2 Coordination & Resilience (`rootfs/etc/fb/`)**: single-writer state machine (`state.sh`), network lock (`lib.sh`), process supervision (`reaper.sh`), fuel-gauge hang protection (`battd.sh`), and optional Gemini incident triage (`cloud-triage/`).

## Power
Idle draw with the screen off went from about 250 mA to about 125 mA (estimated runtime ~11 h to ~20 h). On battery the hotspot also rests after 15 minutes without devices (roughly 40 mA less; press the power button to bring it back). How, what did not help, and what froze the phone: [docs/power.md](docs/power.md). Kernel changes: [kernel-patches/](kernel-patches/).

## Repository Layout
- `rootfs/` — target root filesystem scripts and configs (`etc/`, `etc/fb/`, `init`)
- `src-ui/` — framebuffer touch UI (`fbtext`) and web UI (`webvakt`)
- `src-dns/` — `dotfwd` and `nettest`
- `src-bt/` — `btvakt` BLE status service
- `cloud-triage/` — Cloudflare Worker for incident triage
- `tests/` — host test suites (busybox and GNU modes)
- `deploy.sh`, `install.sh`, `rollback.sh` — deployment and rollback helpers
- `docs/` — write-ups; `kernel-patches/` — kernel changes for power saving

## Security & Hardening Mitigations

All controls below are implemented directly in this repository:

- **Default-drop firewall & service lockdown (`rootfs/etc/harden.sh`):** Drops inbound traffic on `FB_IN` by default, allowing only `lo`, `RELATED,ESTABLISHED`, USB SSH/ICMP (`ecm0`), AP DHCP/DNS/8080/ICMP (`ap0`), uplink DHCP replies (`wlan0`/`bnep0`), and UDP `41641` on `wlan0`. Disables IPv6 on non-loopback interfaces, stops `telnetd`, and runs `dropbear` with `-j -k` (no port forwarding). `apply` auto-reverts after 120 s unless confirmed.
- **VPN kill-switch & DNS leak guard (`rootfs/etc/vpnguard.sh`, `rootfs/etc/fb/fw.sh`):** Blocks `ap0 -> wlan0/bnep0` forwarding when strict VPN mode is active (outside captive mode), drops uplink DNS/DoT (`53`/`853`) to `1.1.1.1`/`8.8.8.8` in `OUTPUT` unless marked by `tailscaled` (`0x80000/0xff0000`), and isolates `ap0` clients from `100.64.0.0/10` on `tailscale0`.
- **DNS-over-TLS (`src-dns/dotfwd.c`):** Forwards local DNS (`127.0.0.1:5053`) over verified TLS (port `853`) against `/etc/ssl/cert.pem`, reporting `ok|badcert|fail` to `/run/dot-status`.
- **Captive portal handling (`rootfs/etc/captive.sh`, `rootfs/etc/fb/portal.sh`):** Treats portal HTML as untrusted data (no JS execution, no shell `eval`, at most one `POST` to the page/redirect host, rejects credential/personal-data/CAPTCHA forms), verifies real HTTPS connectivity before clearing portal mode, and flushes `dnsmasq` cache on entry/exit.
- **Gateway ARP watch (`rootfs/etc/ids.sh`):** Tracks known gateway MACs per `SSID|GW` with a 10 min learning window, 2 min roam grace period, and a 2-sample confirmation threshold before alerting.
- **Signed updates (`src-upd/upd-verify.c`, `rootfs/etc/upd.sh`):** Verifies Ed25519 manifest signatures (TweetNaCl, 1 MB cap) and package SHA-256 checksums prior to installation.
- **Web UI auth (`src-ui/web/webvakt.c`):** Basic auth against `/etc/web.pass` or 12 h `HttpOnly; SameSite=Strict` session cookies, 10 min lockout after 20 failed logins, and `Origin`/`Referer` checks on `POST`. Note: port `8080` serves plain HTTP on `ap0`.
- **Hardware & watchdog guards (`rootfs/etc/fb/battd.sh`, `rootfs/etc/thermal-guard.sh`, `rootfs/etc/battery-guard.sh`, `rootfs/etc/fb/reaper.sh`):** Isolates `pmi8994_fg` sysfs reads in a timed child process mirrored to `/run/batt/`, powers off after 3 samples >= 50 °C (PMIC +15 °C fallback) or <= 6% / < 3.30 V, and reaps stale uptime-based locks (> 300 s) or restarts stopped daemons (> 90 s).

## Running Tests
```sh
./tests/run_all.sh              # busybox mode
FB_TEST_BB= ./tests/run_all.sh  # GNU mode
(cd cloud-triage && npm test)   # Cloudflare Worker tests
```

## License
Licensed under the **GNU General Public License v3.0 or later** (`GPL-3.0-or-later`). See [LICENSE](LICENSE). The kernel patches in `kernel-patches/` are GPL-2.0, like the Linux kernel.

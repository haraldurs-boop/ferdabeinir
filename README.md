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

## Repository Layout
- `rootfs/` — target root filesystem scripts and configs (`etc/`, `etc/fb/`, `init`)
- `src-ui/` — framebuffer touch UI (`fbtext`) and web UI (`webvakt`)
- `src-dns/` — `dotfwd` and `nettest`
- `src-bt/` — `btvakt` BLE status service
- `cloud-triage/` — Cloudflare Worker for incident triage
- `tests/` — host test suites (busybox and GNU modes)
- `deploy.sh`, `install.sh`, `rollback.sh` — deployment and rollback helpers

## Running Tests
```sh
./tests/run_all.sh              # busybox mode
FB_TEST_BB= ./tests/run_all.sh  # GNU mode
(cd cloud-triage && npm test)   # Cloudflare Worker tests
```

## License
Licensed under the **GNU General Public License v3.0 or later** (`GPL-3.0-or-later`). See [LICENSE](LICENSE).

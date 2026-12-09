# Ferðabeinir v2: implementation notes

Branch `feat/ferdabeinir-v2` in a new local git repo (`m1/`). There was no repo before: the baseline commit holds
the code as deployed on 8 Dec 2026. The repo is code only; `.gitignore` is a whitelist and keeps out secrets,
firmware and images. Never pushed.

## Owner rules (from the v2 brief, 8 Dec)
- Do not touch the bootloader, extlinux.conf, the kernel, root slots A/B or the ecm0 USB-SSH setup.
- Do not change ACTIVE files on the phone until `./tests/run_all.sh` is 100 % green. Read-only inspection over
  USB-SSH is allowed.
- No keys in code or git. Secrets go in `m1/secrets/` (git-ignored) and in `/etc/fb-cloud.conf` (mode 600) on the phone.
- On the phone: deterministic code only (no LLM, Node or API keys). State and locks in `/run`. Watchdogs use
  `/proc/uptime`.

## Facts found (read-only, 8 Dec)
- Phone: aarch64 kernel, armhf/aarch64 static busybox userland. **No python3, jq or openssl.**
  - busybox has `flock`.
  - `curl` exists only inside the browser chroot (`/data/browser-wpe`); `etc/fetch.sh` already wraps it for
    verified TLS.
  - **Decision: POSIX sh + busybox flock + fetch.sh (chroot curl).**
- `/var/log` is bound to /data (6 GB loop file). `/var/lib` is on the root filesystem.
  - **Decision:** the incident queue goes in `/var/log/fb-incidents/queue` (on /data), with a symlink
    `/var/lib/fb-incidents` -> `/var/log/fb-incidents`. The root slot gets few writes and eMMC wear stays on /data.
- Several brief items existed already (some are field-tested, some were done this morning). v2 *reuses* them and
  moves them behind the new lock, state and incident contracts instead of rewriting them:
  - DNS fallback: `dnsvakt.sh` has a third mode `net`, 3 Dec, tested with a simulated block. In v2 it is renamed
    `dhcp_fallback` in state.json and raises `NET_DNS_BLOCKED`.
  - Subnet collision: `wifi-sta.sh:197` already moves Ferdanet to 10.43.43.0/24.
    - v2 follows the brief: **192.168.143.0/24**.
    - The check runs on every wlan0 address change, not only at bring-up.
    - Only ap0 and dnsmasq restart.
  - Captive: `captive.sh` and `keepalive.sh` hold login mode while the portal persists (8 Dec, tested).
    - The brief asks for one number everywhere: **15 min**.
    - Decision: 15 min per window, the same number in code, screen and handbook.
    - If the portal is still there when a window ends, keepalive opens a new window. This was the trip failure on
      the aircraft.
  - Tailnet isolation: `vpnguard.sh` already does `-o tailscale0 -d 100.64.0.0/10 -j DROP` (3 Dec).
  - MSS clamp: exists for `-o wlan0|tailscale0|bnep0`. v2 adds one generic `mangle FORWARD` clamp as the brief asks.
  - Stuck `/run/flight-internal`: wifiwatch finishes it after 300 s by uptime (3 Dec, tested). v2 adds a generic
    reaper for every flag.
- **DFS item (hardware limit):** wcn36xx has one radio, so Ferdanet (ap0) MUST be on the uplink's channel. "5 GHz
  ap0 fails -> fall back to 2.4 GHz channel 1/6/11" is possible only when the uplink is not on 5 GHz:
  - no uplink, or the uplink is on 2.4 GHz: ap0 moves to 2.4 GHz (ch 1/6/11, or the uplink's channel);
  - the uplink is on a DFS channel: ap0 cannot run there. The fallback is: (1) join the same SSID on a non-DFS
    BSS if one is seen, else (2) offer or use the backup uplink, else (3) uplink-only mode, as today, plus the
    incident `NET_AP_DFS`.
  - The tests cover all three branches.

## States (one source of truth)
Writer: `/etc/fb/state.sh` (the only one). Outputs:
- `/run/fb/state.json`, the brief's contract:
  `{"state","since_uptime_s","updated_uptime_s","wlan0":{...},"ap0":{...},"vpn":{...},"captive":{...},"dns":{...},"health":{...},"last_error"}`.
- `/run/fb-state.env`, the same facts as KEY=value for the C readers (fbtext, webvakt) through `src-ui/fbtext/ui_model.h`.

The brief's states, mapped to the detailed lifecycle (Neon review, `docs/ui-neon-svar-8-des.md`):

| state.json `state` | detailed `UP` | meaning |
|---|---|---|
| INIT | (no data yet) | first seconds after boot |
| OFFLINE | NO_LINK, PAUSED, FLIGHT | no uplink (detail says which) |
| CONNECTING | ASSOCIATING, NO_IP, CHECKING | joining or checking |
| CAPTIVE_PORTAL | PORTAL | login page |
| DNS_BLOCKED | OK + dns.mode=dhcp_fallback | internet works, the network's DNS only |
| ONLINE_DIRECT | OK, VPN off | |
| ONLINE_VPN | OK, VPN on (exit node) | |
| RECOVERING | RESTARTING | the router's own restart, or recovery |
| DEGRADED | NO_INTERNET, or probe stale | connected but the internet does not answer |

Time is always `/proc/uptime`. A file older than 30 s is UNKNOWN to readers.

## Locks
- `/run/fb/net.lock`: every change to wlan0, ap0, hostapd, dnsmasq, iptables or tailscale. busybox flock,
  wait at most 45 s, released by trap.
- `/run/fb/ui.lock`: screen owners (dream-auto, browser.sh, games).
- Helpers in `/etc/fb/lib.sh`: `fb_with_net_lock CMD...` and `fb_with_ui_lock CMD...`.

## fb-ctl
`/usr/sbin/fb-ctl` -> `/etc/fb/ctl.sh`: `status | restart-wifi | captive-open | vpn on|off | report-now`.
The screen, web UI and wifiwatch call this instead of the scripts directly. v2 migrates the call sites.

## Incidents (`fb-incident`)
- CLI: `fb-incident raise CODE "summary" [k=v ...]`, `fb-incident flush`, `fb-incident report-now`.
- Codes: NET_DNS_BLOCKED, NET_SUBNET_COLLISION, NET_RESTART_LOOP, NET_AP_DFS, WATCHDOG_STUCK_RECOVERY, VPN_FAIL,
  THERMAL_WARN, BATTERY_LOW, MANUAL_REPORT. Cooldown 10 min per code.
- Packet JSON (v1, at most 32 KB):
  `{"v":1,"id":hex16,"code":CODE,"summary":str,"uptime_s":int,"utc":str,"device":"ferdabeinir","state":{state.json},"context":{k:v},"log":[str,...]}`.
- Redaction:
  - never read wpa_supplicant*, httpd.conf, web.pass, SSH keys, secrets;
  - strip psk=, password=, passphrase=, Authorization:, Cookie:, token=;
  - mask MACs to aa:bb:cc:XX:XX:XX;
  - portal data: http_status, redirect_host and the title (at most 120 chars) only.
- Queue: `/var/lib/fb-incidents/queue/` (ring of 10). Sent when the state is ONLINE_* via
  `fetch.sh --raw 25` to `FB_CLOUD_ENDPOINT` with `Authorization: Bearer FB_INGEST_TOKEN`.
  - On 200/201/409: dequeue, append to `/var/lib/fb-incidents/gemini-report.md` (last 10), and forward
    `title_is` + `owner_action_is` through `notify.sh`.
  - The web UI serves `/incidents.md`.

## Cloud (`cloud-triage/`)
- Cloudflare Worker (TypeScript): `POST /v1/incidents`, Bearer check in constant time, 413 above 64 KB,
  400 on bad JSON.
- Gemini `gemini-2.5-flash` with responseSchema, 20 s timeout, input marked as untrusted data.
- Returns `{"ok":true,"id","analysis":{severity,title_is,root_cause_is,owner_action_is,post_trip_fix,confidence},"fallback":bool}`.
- Pushes to `NTFY_URL` only if that is set and is public HTTPS.
- ntfy here is tailnet-only (`notify.sh` sends over Tailscale to the home server), so the phone forwards the
  analysis itself (the brief's default).

## Install
- `./install.sh [--dry-run|--cloud-only|--phone-only]`: makes the token, asks for GEMINI_API_KEY once, runs
  wrangler login/secret/deploy, reads back the URL, smoke-tests it, then deploys to the phone with a backup
  in `/var/backups/ferdabeinir-pre-v2/` and writes `rollback.sh`.

## Field decisions recorded on 8 Dec (owner)
- Backup hotspot (Pixel) when roaming: hard cap **20 GB** per trip, after warnings at 80 % and 95 %.
- Open saved networks: identify them by more than the name (fingerprint: BSSID OUI set, gateway MAC from
  ids.sh, DHCP server id, portal host). A mismatch means no automatic join; the owner is asked on the screen.
- Tailscale ACL: the owner approved restricting ferdabeinir (exit node + ntfy only); done in the admin console.

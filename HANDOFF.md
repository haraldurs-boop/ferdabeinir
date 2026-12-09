# HANDOFF: Ferðabeinir (travel router on a bq Aquaris U2), for the next AI coding agent

Written 8 Dec 2026 (~20:40 UTC), last updated 8 Dec 2026 23:08 UTC by Claude Code. The owner speaks **Icelandic**: answer in Icelandic, briefly. Read
"3. Gotchas & rules" before touching anything: several rules are the owner's hard rules, not style preferences.

---------------------------------------------------------------------------------------------------------------------
## 1. Project overview & architecture

**What it is.** A pocket travel router built from an old Android phone (bq Aquaris U2, Qualcomm MSM8940, 8× Cortex-A53,
2 GB RAM). It runs mainline Linux **7.1.3-yamcha-pr** (armhf/aarch64 static busybox 1.36.1 userland, no systemd, no
python3/jq/openssl on the device). One radio (wcn36xx) serves two roles at once:
- `wlan0` = client of the hotel/airport Wi-Fi ("uplink", "ytra net");
- `ap0` = the owner's own AP **"Ferdanet"** (hostapd + dnsmasq, default 192.168.43.0/24).
Single radio ⇒ ap0 MUST be on the uplink's channel; no AP on DFS channels.
The phone also has a touch UI (framebuffer, 720×1280), a small web UI, Tailscale (VPN exit node + ntfy to the home
server), a captive-portal helper and an incident pipeline to a Cloudflare Worker (Gemini triage).

**Host side** (this PC): repo `~/aquaris-u2-pmos/m1` (git, branch **`feat/ferdabeinir-v2`**, never pushed anywhere).
`m1/rootfs` mirrors what should be on the phone. `.gitignore` is a **whitelist** (`*` then `!`-exceptions); `docs/`,
`secrets/`, `keys/`, images and firmware are NOT tracked on purpose.

**Phone access:** USB ethernet gadget (ecm0), `root@172.16.42.1`, key `m1/keys/u2_ed25519`:
```sh
ssh -i ~/aquaris-u2-pmos/m1/keys/u2_ed25519 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o BatchMode=yes root@172.16.42.1 '...'
```
Over ssh the PATH has only ~45 busybox applet links (see `tests/lib/phone-path.txt`): use `/bin/busybox date`, etc.

### Key directories (host repo `m1/`)
| Path | What |
|---|---|
| `rootfs/init` | PID 1 boot script (starts every loop). **Do not edit** unless unavoidable (a syntax error = no boot). |
| `rootfs/etc/*.sh` | ~70 legacy daemons/helpers: `keepalive.sh` (connectivity probe every ~30 s → `/run/netstate.txt`, `/run/netsample.txt`), `wifiwatch.sh` (Wi-Fi watchdog), `failover.sh` (backup hotspot), `captive.sh` (login-page mode, 15-min windows), `status.sh` (writes `/run/status.env`, tiles, detail pages; also starts battd), `wifi-sta.sh` (uplink bring-up), `wifi-net.sh` (connect/rejoin/scan/forget), `ap-restart.sh`, `flight.sh`, `dnsvakt.sh` (DoT → plain → network DNS fallback), `vpn.sh`/`vpnguard.sh`, `notify.sh` (ntfy over Tailscale), `charge-ctl.sh` (65 % charge limit), `battery-guard.sh`, `thermal-guard.sh`, `ev.sh` (event log `/var/log/events.txt`), `hw.sh` (per-kernel paths), `fetch.sh` (verified HTTPS via curl in the Alpine chroot). |
| `rootfs/etc/fb/` | **v2 coordination layer** (8 Dec): `lib.sh` (paths, `fb_with_lock`/`fb_with_net_lock` (busybox flock -n polling), `fb_net_guard`, `fb_write_atomic`, `fb_mono`, `fb_log`), `state.sh` (the ONLY writer of `/run/fb/state.json` + `/run/fb-state.env`; holds `/run/fb/state-writer.lock`), `ctl.sh` (= `/usr/sbin/fb-ctl`), `incident.sh` (= `/usr/sbin/fb-incident`), `portal.sh` (probe / strict one-POST auto-accept / `verify` = verified-HTTPS check), `battd.sh` (the ONLY fuel-gauge reader, mirror `/run/batt`), `reaper.sh`, `subnet.sh`, `fw.sh`, `dfs.sh`, `netid.sh` (open-network fingerprints), `backupcap.sh` (20 GB backup-hotspot cap), `logcap.sh`, `dnsmasq-restart.sh`. |
| `src-ui/fbtext/` | Touch UI in C (`fbtext.c` + headers: `ui_model.h` = shared state→words/colour/action mapping, `dashboard.h` (strip, tiles, vitals), `arrive.h` (arrival wizard), `lockscreens.h`, `pet.h`, `ferdanet.h`). Host render harness in `test/` (`FB_HOST`). |
| `src-ui/web/webvakt.c` | Web UI (port 8080; login with a 6-digit code shown on the screen). Includes `../fbtext/ui_model.h`. |
| `src-bt/` | `btvakt` (Bluetooth/BLE; BT tethering is **not** used). `src-dns/` dotfwd, nettest. |
| `cloud-triage/` | Cloudflare Worker (TypeScript, zero deps): `POST /v1/incidents` → Gemini `gemini-3.5-flash-lite` (`thinkingLevel: "MINIMAL"`, responseSchema) → Icelandic analysis; deterministic fallback. Tests: `npm test` (14). Deployed version `58383db7-06d3-4dcb-9aeb-b7e832d34c69`. |
| `tests/` | `run_all.sh` (everything), `lib/t.sh` (helpers), `lib/bbmode.sh` (busybox mode), `lib/mockbin/` (ip, iw, iptables, pidof, ping, wpa_cli mocks), suites in `coord/ captive/ incident/ browser/ cloud/ install/`. |
| `deploy.sh`, `install.sh`, `rollback.sh` | see §5. |
| `HANDOVER.md` (Icelandic, owner-facing), `IMPLEMENTATION_NOTES.md` (v2 design decisions) | read both. |
| `docs/` (untracked) | Audits and reviews: `ui-uttekt-8-des.md`, `ui-neon-svar-8-des.md`, `neon-v2-svar-8-des.md`, `tailscale-acl-8-des.md`, `vafri-firefox-8-des.md`, `ferdayfirferd-3-des.md`. |

Project log (outside the repo): `~/aquaris-u2-pmos/STATE.md` (dated entries, newest at the bottom; keep appending with
real UTC timestamps), quota log `~/aquaris-u2-pmos/quota-log.md`.

### On-device state files (the contracts)
- `/run/fb-state.env` (KEY=value, written by `fb/state.sh` only): `UP` ∈ FLIGHT RESTARTING PAUSED NO_LINK ASSOCIATING NO_IP
  CHECKING PORTAL NO_INTERNET OK, plus UP_REASON UP_IF UP_SSID UP_IP UP_QUAL UP_BACKUP CAPTIVE PORTAL_URL VPN DNS AP
  CLIENT_NET_OK PROBE_STALE SEQ TS_MONO SINCE_MONO PROBE_AGE. Readers treat data >30 s old (by `/proc/uptime`) as UNKNOWN.
- `/run/fb/state.json`: brief-level state (INIT OFFLINE CONNECTING CAPTIVE_PORTAL DNS_BLOCKED ONLINE_DIRECT ONLINE_VPN RECOVERING DEGRADED).
- `/run/netsample.txt`: `seq|epoch|verdict|uptime` from keepalive. `/run/netstate.txt`: `verdict|HH:MM|detail`.
- `/run/batt/{capacity,status,temp,voltage_now,current_now,charge_full,charge_full_design,ok,hung}`: battd mirror (empty = unknown).
- Locks: `/run/fb/net.lock` (every radio/AP/firewall change), `/run/fb/ui.lock`, `/run/fb/state-writer.lock`, `/run/fb/battd.lock`.
- Incidents: queue `/var/log/fb-incidents/queue/` (symlink `/var/lib/fb-incidents`), report `/var/log/fb-incidents/gemini-report.md`,
  cloud config `/etc/fb-cloud.conf` (mode 600; never print it).

---------------------------------------------------------------------------------------------------------------------
## 2. Current state (9 Dec 2026, ~04:00 UTC)

**Phone == repo**: `./deploy.sh check` prints only `check done` (no DIFFERENT lines). Working tree clean except this file.
Last commits (newest first): `29b6db9` fault-report button / fb_net_guard / HTTPS verify before ok / ntfy buckets /
local-time event log · `e4ae57b` worker non-Latin filter · `9ef8409` battd · `3bb8cb6` report-now summary + worker
logging · `03694c0` captive HTTPS verify · `11d5a40` fb-ctl timeouts + reaper tmp · `b81f229` Neon v2 fixes · `d8f0d53`
busybox live-test fixes · baseline `615ee82`.

**Working and live-tested on the phone today:**
- v2 state machine (single writer + writer lock), fb-ctl (status, rejoin, restart-wifi, subnet-check, vpn on/off, report-now).
- Captive portal: simulated portal (nc + DNAT) → detected ~70 s, password form refused, 15-min window, quiet extension
  (max 7), two 204s + HTTPS verify close it; plain accept form auto-accepted (1 POST, online ~5 s).
- Walled-garden guard: with TCP 443 DROPped the state went NO_INTERNET in 15 s although the probe answered 204; back to OK <1 min after.
- Incidents → Worker → Gemini analysis appears in `gemini-report.md` (fallback:false) and is forwarded via ntfy.
- Tailscale ACL ("grants" form) done by the owner: tag:ferdabeinir → internet + home server port 10000 only; verified
  (ntfy port open, ssh/8088/other devices closed, exit node works via `fb-ctl vpn on/off`).
- battd: mirror live (e.g. 56 %, 34 °C), all guards/screen/BLE read it; hang path tested on the PC with a FIFO.
  If the gauge stays hung 60 min and no device is on Ferdanet for 10 min, battd reboots the phone via
  `fb_graceful_reboot` (lib.sh); after 3 h hung also with devices connected; at most once per 24 h (stamp
  `/etc/battd-autoreboot`), after an ntfy message. (No VBAT on the PMIC ADC: only die/charger temp, usbin, dcin.)
- Fault-report button (Greina page), net.lock guard on radio scripts, ntfy alarm bucket, event log in local time.
- Phone rebooted 19:32 UTC (fuel-gauge hang, see §3); time zone reset to Iceland.

**Later on 8 Dec (all deployed, tests green in both modes):** UI items from Neon's audit: "Endurræsa Wi-Fi" always on
the Tengivakt page (amber only when the self-test advises), trip charge (100 %) is one tap, Netöryggi tile says
"Vörn af á meðan" (was "Innskráning: opin"), the connect toast is green "Tengt!" only when `UP=OK` (amber on PORTAL /
NO_INTERNET, neutral while CHECKING); `fb/portal.sh verify` tries two sites; battd auto-reboot (§2 battd line).

**Ad-block pause** (`etc/fb/adpause.sh on|off|status`): dnsmasq restarted with `/run/dnsmasq-nofilter.conf` for 15 min
(`/run/adblock-paused` = start uptime), `fb/dnsmasq-restart.sh` and `adblock-strong.sh args` honour it, reaper ends it
after 16 min; buttons on the screen (Blokkalisti page) and web (`/d?n=2`). Live-tested.

**Night of 9 Dec, second window (all deployed, tests green, phone == repo):**
- `udhcpc` default.script: a renew with the same address/gateway now touches nothing (it flushed and re-added the
  address; removing it makes the kernel drop every MASQUERADE conntrack entry, so all Ferdanet clients lost their TCP
  sessions at each renew). Test `tests/coord/test_udhcpc_script.sh`; live renew OK. (`bba6182`)
- Thermal guard falls back to the PMIC die temp (`pmic_c10` in hw.sh, limits +15 C) when `/run/batt/temp` is empty
  (gauge hung); `diag.sh` no longer reads thermal_zone0 (= battery zone on mainline, blocks with the gauge). (`caee7e0`)
- `fb/logcap.sh` also caps `/var/log/db.log` (dropbear) at 512 KB in place. (`dde0c5a`)
- fbtext: no dream screen on a weak USB source (usb_type `[SDP]`, 500 mA) below 40 %, a running dream ends below 35 %. (`fb7749b`)
- dnsmasq: NXDOMAIN for `use-application-dns.net` (Firefox DoH canary). (`7fd0aed`)
- Two commands that never ran on the phone (exec'd via a wrapper, not on its PATH): status.sh `flock -n LOCK true`
  (a dead battd was never restarted) and wifiwatch.sh `timeout 15 env …` (no ntfy before its reboot). Fixed;
  `tests/coord/test_phone_path.sh` now also scans what flock/timeout/setsid/nohup/nice run. battd: gauge hung and no
  USB power → forced reboot after 30 min (`FB_BATT_AR_FORCE_BATT`), 3 h on USB. (`d9c0bff`)
- Not done (noted): `vpnguard.sh` flushes and refills its chain on every fw-apply, a few-ms window without the strict
  kill-switch DROP (only matters with `/etc/vpn-strict` + tunnel down; currently off). Fix = build a second chain and
  swap the FORWARD jump. Blocking TCP 853 from Ferdanet clients = owner's policy call.

**Uncommitted / in progress:** nothing. Also a web "Senda bilunarskýrslu" button (Tengivakt page, e369504). All "smaller" items the owner listed are done (fault-report button, net.lock
guard, HTTPS verify before ok, ntfy buckets, local-time event log; option 114 existed already).

---------------------------------------------------------------------------------------------------------------------
## 3. Key technical decisions, gotchas, things NOT to break

### Owner's hard rules (do not break; ask the owner when in doubt)
- **Never** change the bootloader, `extlinux.conf`, the kernel, root slots A/B, or the ecm0 USB-SSH setup. No flashing.
- **Do not change active files on the phone until `./tests/run_all.sh` is ALL GREEN.** Read-only inspection is fine.
- **No keys/passwords/tokens in code, git, notes or chat** (web password, Ferdanet password, ntfy token, Gemini key,
  ingest token). `secrets/` and `/etc/fb-cloud.conf` are never printed.
- **Never push or publish** (GitHub user would be haraldurs-boop, only with explicit owner approval). No personal data in
  anything published (home SSID, tailnet names/IPs, MACs, place names). **Never publish Qualcomm firmware** (modem, adsp, gpu fw, EFS backups).
- No Bluetooth tethering. Ask before flashes, sending messages on the owner's behalf, publishing, deploying cloud services
  (Cloudflare deploys were done by the owner's assistant; an automated `wrangler deploy` was refused by the permission system).
- "Turn charging off if serious problems occur" (charge-ctl already stops charging when the gauge hangs).
- Kill processes only by exact PID; never `pkill` with patterns that can match your own shell.
- Phone tests must be detached + self-restoring (`setsid nohup` script that undoes itself), real UTC timestamps in STATE.md.

### Environment gotchas (each one bit us)
- **busybox ≠ GNU.** `flock` has no `-w` (lib.sh polls `-n`); `awk printf "%u"` clips at 2^31 (use `%.0f`); no
  standalone shell, so `date`, `touch`, `md5sum`, `od`, `ping`, `pidof`, `timeout`, `basename`… are NOT on PATH: always
  `$B applet` (`B=/bin/busybox`). ash `$(( $(cat empty) / 10 ))` is fatal, `$((var/10))` with empty var is 0.
  ash execs the last command of a subshell in place (that dropped a lock once): `fb_with_lock` adds `_rc=$?; exit $_rc`.
- **Kernel:** iptables `REJECT` target is missing (use DROP). The fuel gauge driver **pmi8994_fg can hang** (8 Dec 09:31):
  any read of `/sys/class/power_supply/qcom-battery/*` then blocks forever in D state (unkillable). Only `fb/battd.sh`
  (and `fg-check.sh` once at boot via `PSB_REAL`) may read it; everyone else uses `$PSB` = `/run/batt` (hw.sh). Never add
  a direct reader. Don't `cat` battery/thermal sysfs over ssh "to check": you'll leave a stuck process.
- `wcn36xx`: don't poll `iw dev wlan0 link` in tight loops (driver hang trigger).
- `/run` is a 16 MB tmpfs; `/var/log` is bound to `/data`. Use `/proc/uptime` (`fb_mono`) for all timers, never wall clock.
- `fb_net_guard` (lib.sh) makes ap-restart/flight/wifi-reload/wifi-net(connect…) re-run themselves under net.lock;
  inside the lock `FB_NET_LOCK_HELD=1` lets nested calls through. Background children inherit that (run unlocked).
- SSIDs and portal pages are attacker-controlled: never pass them through a shell (`system()`); fbtext uses
  `fork/execl` for report-now; portal.sh parses HTML in awk only.
- Single radio: AP channel follows the uplink; DFS uplink ⇒ `fb/dfs.sh` (same SSID elsewhere → backup → uplink-only).
- `deploy.sh v2-install` / `install.sh`: if the phone differs from the repo they back up the phone's CURRENT files as
  "pre-v2 originals". **Never run them now** (rollback would point at v2 files). Use `deploy.sh push` for changes.
- Rollback: phone `/var/backups/ferdabeinir-pre-v2/20261208-083741/` with `FILES` (space list), `FILES.list`, `NEW.list`,
  `rollback.sh`. When you push a file that is not yet in `FILES`, first copy the phone's current (pre-v2) version into that
  dir and append it to `FILES` and `FILES.list`; brand-new files go to `NEW.list` (see STATE.md entries of 8 Dec).
- `docs/` is untracked (gitignore whitelist) — fine; HANDOVER.md/IMPLEMENTATION_NOTES.md are tracked.

---------------------------------------------------------------------------------------------------------------------
## 4. Pending tasks & next steps (prioritised)

Owner's current order: finish the "smaller" items, then (later, maybe tonight) the "bigger" ones.

1. ~~DHCP option 114~~: already implemented on 29 Nov (`wifi-sta.sh` runs `udhcpc -O 114`; `/usr/share/udhcpc/default.script`
   decodes `opt114` → `/run/portal-api.txt`; `captive.sh` reads `"user-portal-url"` from it). Verified 8 Dec that busybox
   `printf "\x.."` decodes it. Serving option 114 to Ferdanet clients would need an HTTPS API with a valid cert → not done.
2. **Home screen = v3 only** (owner, 8 Dec 23:15: "burt með gamla útlitið"): fixed hero card (`draw_hero_v3()`),
   strip under it, 2×2 tiles (tile 4 "Hjálp"), 3 vital cards, dock. Layout constants are `#define`s in `dashboard.h`.
   Memory/storage bars moved to Beinir's "Bað" page (owner's idea; tap → detail pages 7/8, `sysdetail.sh mem|disk`). (Neon also suggested dropping the Vafri dock button,
   which the owner had asked for: don't); VPN DNS-leak test from a real client: DONE 8 Dec 23:15 (dnsleaktest extended, owner: "virðist virka"; the router-side part passed, see
   `docs/vpn-dns-leak-8-des.md`; possible nicety: restart dotfwd on VPN on/off); report the
   pmi8994_fg hang to the kernel maintainer (no kernel changes ourselves; draft with the likely root cause —
   `secs_to_jiffies(MEM_IF_TIMEOUT_MS)` in `pmi8994_fg_sram_release_access()` = 83 min under `chip->lock` — is in
   `docs/kernel-pmi8994-fg-hang-8-des.md`; owner approved sending: upstream repo refuses issues/discussions/outside PRs, so
   the fix sits in fork https://github.com/haraldurs-boop/linux branch `pmi8994-fg-release-timeout` (commit c7ce745);
   next channel = e-mail/chat to the driver authors, owner's call); LTE (needs a SIM); event-driven C supervisor.
3. **Root fs has 3 ext4 errors** ("clean with errors", bad orphan inodes 7285/7708/7556, from a plain `reboot -f` on
   8 Dec 19:32). Harmless (a few KB not freed) but needs `e2fsck -fy /dev/mmcblk0p24` from a system where it is NOT mounted
   (recovery/ramdisk) — touches the boot/root slot, so OWNER decides. Until then do not worry; always use `fb-ctl reboot`.
   **Supervision (9 Dec):** `fb/reaper.sh` (every wifiwatch loop) restarts missing loops, fbtext, dropbear and udhcpc after
   90 s (event + incident); status.sh restarts wifiwatch; OOM order (daemons -900, browser +600); nightly `fb-ctl health`
   at 04 UTC → ntfy on WARN (ext4 error count baseline `/etc/fb-ext4-errors` = 3). Neon review: `docs/neon-yfirferd-nott-9-des.md`.
   Fork diet done 9 Dec (state.sh, status.sh; screen-on 3370 -> ~2100 new processes/min, screen-off est. ~700).
4. Known nits: Gemini flash-lite Icelandic is imperfect ("Enginna aðgerða"); the HTTPS verify tries en.wikipedia.org then www.cloudflare.com
   (`FB_VERIFY_URL`); only both failing reads as NO_INTERNET; legacy `wifi-sta.sh` is not under
   `fb_net_guard` (started by guarded callers or init); `longrun.sh` (manual tool) still does `$(( $(cat …) / 1000 ))`.
5. Keep `HANDOVER.md` (owner-facing, Icelandic) and STATE.md up to date after each change.

---------------------------------------------------------------------------------------------------------------------
## 5. How to run & verify

```sh
cd ~/aquaris-u2-pmos/m1
./tests/run_all.sh                    # ALL tests; default = busybox mode (phone's busybox, PC build) — must print ALL GREEN
FB_TEST_BB= ./tests/run_all.sh        # same suites with GNU tools (run both before deploying)
tests/build_busybox.sh                # rebuild tests/.bb/busybox from ../src/busybox/.config if missing
sh tests/coord/test_battd.sh          # one suite (set FB_TEST_BB=$PWD/tests/.bb/busybox for busybox mode)
(cd cloud-triage && npm test)         # Worker tests (14)

# build C programs (static ARM)
CC="arm-linux-gnueabihf-gcc -static -O2 -Wall"
(cd src-ui/fbtext && $CC -o fbtext fbtext.c -lm) && cp src-ui/fbtext/fbtext rootfs/usr/sbin/
(cd src-ui/web && $CC -o webvakt webvakt.c) && cp src-ui/web/webvakt rootfs/usr/sbin/
(cd src-bt && $CC -o btvakt btvakt.c) && cp src-bt/btvakt rootfs/usr/sbin/
# render the touch UI on the PC (no phone): see src-ui/fbtext/test/README.md
(cd src-ui/fbtext && gcc -DFB_HOST -O1 -w -Itest -o test/out/fbtext-host fbtext.c -lm -lz && \
  test/out/fbtext-host --root test/fixtures/ok_home --mode 0 --out /tmp/home.png)

./deploy.sh check                     # compare phone with rootfs (checksums only)
./deploy.sh push etc/fb/lib.sh usr/sbin/fbtext   # copy + restart users (loops via etc/restart-loop.sh)
./rollback.sh                         # OWNER decision only: restore pre-v2 files on the phone, then reboot

# on the phone
fb-ctl reboot                          # the ONLY way to reboot (flush, sync, ext4 ro); never plain "reboot -f"
fb-ctl health                          # READ-ONLY system check: every loop once, state/battd fresh, log errors, space (start here)
fb-ctl status | rejoin | restart-wifi | vpn on|off | report-now "summary" | subnet-check | reap
cat /run/fb-state.env; tail /var/log/fb.log /var/log/events.txt; cat /run/batt/capacity
```
Commits: author `haraldurs-boop <noreply@localhost>`, branch `feat/ferdabeinir-v2`, never push without owner approval.

## Opið eftir 9. des. kvöld (2026-12-09T22:01:23Z)
- Komið á síma 9. des: slökkviskjár (2 s hald, eigin skjár; staðfest af eiganda), beinir-dream exit 43 (afrit /opt/play/dream/beinir-dream.pre-pwhold), Aftengja/Gleyma aðeins ef wlan0 er tengt (08c9ca9), DNS-ódulkóðað viðvörun farin af forsíðu/lásaskjá (Netöryggi útskýrir).
- e2fsck rótar keyrt 9. des 21:55 UTC með rofsck.sh: exit 0, clean, FS Error count horfin, /etc/fb-ext4-errors=0.
- Ferðahleðslutæki: óprófað. Stinga í samband, lesa /sys/class/power_supply/qcom-smbchg-usb/usb_type og input_current_limit (í tölvu: CDP 950 mA; í nótt SDP 500 mA).
- Atriði 6 (SSH frá Pixel um USB-C): ecm0 hefur engan DHCP-þjón; rætt síðar (hætta á að tölvan taki sjálfgefna leið).
- Neon: kóðafrysting + 24–48 klst. álagsprófun.
- Rafhlöðumælir (draumur 1): tilbúinn póstur með lagfæringu í docs/pmi8994-fg-patch-email.txt, til höfunda rekilsins (MODULE_AUTHOR). EKKI SENT. Eigandi sendir sjálfur úr eigin pósti og setur eigið Signed-off-by.
- Opinn hugbúnaður (draumur 2): núverandi skrár hreinsaðar 9. des (/home/... slóð, notandanafn í prófi). MAC-tölur í kóða eru gervitölur. Eigandi veitti samþykki 9. des fyrir hreinni sögu (squash í eitt commit) þegar verkefnið verður birt. Aldrei birta keys/, secrets/ eða Qualcomm-fastbúnað.
- Ferðadagbók (draumur 3): KOMIÐ Á SÍMA 9. des (`fb/diary.sh`, `status.sh`, `fbtext`, `tests/coord/test_diary.sh`). Dagleg samantekt á mannamáli, aðeins á símanum, undir Netöryggi (`/run/detail-9.txt`).

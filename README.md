# Ferðabeinir: an old Android phone as a travel router

> **Made by a human and AI together.** This project, its code and this write-up were made in a
> close collaboration between a person ([@haraldurs-boop](https://github.com/haraldurs-boop)) and
> AI models: mainly Anthropic's Claude (through Claude Code), with Google's Gemini models
> consulted on a few hard problems. The person set the goals, made every decision, did all the
> physical work (cables, buttons, flashing approval, field tests) and judged the results. The AI
> read the sources, wrote and built the code, ran the tests over USB and wrote most of this text.
> Neither could have done it alone in this time.

*Ferðabeinir* is Icelandic for "travel router". This repository turns a **bq Aquaris U2**
(codename `yamcha`, Qualcomm MSM8940, 2017) into a pocket travel router with its own touch
screen, running a custom Linux userland on **mainline Linux 7.1** (the msm89x7-mainline fork,
booted by lk2nd). The phone's original 3.18 kernel stays on the recovery partition as a fallback.
No Android is left on the phone.

It joins the hotel / café / train Wi-Fi, makes its own Wi-Fi network ("Ferdanet") for your
devices, blocks ads and trackers for all of them, deals with login pages, and watches the network
you are on for hidden cameras. If you choose to, it can also use your phone's Bluetooth tethering
when there is no Wi-Fi at all.

The user interface is in Icelandic. The code and this documentation are in English.

| | | | |
| --- | --- | --- | --- |
| ![Main screen](screenshots/01-adalskjar.png) | ![Beinir](screenshots/02-beinir.png) | ![Lock screen](screenshots/04-lasskjar.png) | ![Nightstand](screenshots/05-nattbord.png) |
| Main screen | *Beinir*, the companion (real local weather) | Lock screen | Nightstand |
| ![How it works](screenshots/03-hvernig-virka-eg.png) | ![Trend](screenshots/06-throunargraf.png) | ![Devices](screenshots/07-taeki.png) | |
| "How do I work?" | 6-hour trend with limits | Devices you have accepted | |

The boot picture (`screenshots/00-splash.png`, `src/splash/make-splash-v3.py`) was designed by a friend
of the maintainer and is shared with their permission.

Screenshots taken from the phone's framebuffer; network and phone names replaced. What the phone
looks like: search for "bq Aquaris U2" (product photos belong to bq, so none are copied here).

## What it does

**Networking**
- Wi-Fi client (uplink) and access point at the same time on the phone's single radio. The
  access point follows the uplink's channel: 802.11ac (80 MHz) on 5 GHz when it can, 2.4 GHz
  otherwise. Measured through it on mainline: 48–64 Mbit/s down, 44 Mbit/s up, 6 ms.
- **Traffic priority (CAKE):** fair queueing per device, shaped just under the measured speed of
  the current network ("Prófa hraða" measures it). Under a full download, latency for everyone
  else halved (34 → 17 ms) and ping loss went from 5–7 % to 0 %.
- NAT, DHCP and DNS for its own network; outgoing TTL set to 64 so networks that count devices
  by TTL see one device.
- *Ferdanet* page: name, password and QR code; every connected device with its name, maker,
  signal, current speed and data use; per device **pause** or **slow down to 5 Mbit/s**, and
  rename; today's total and an optional data allowance with warnings at 80 % and 95 %; change
  Ferdanet's password on the screen.
- Pick and join networks on the touch screen (with an on-screen keyboard) or in the web page;
  saved networks connect without a password. A QR code on the screen lets your devices join
  "Ferdanet" without typing.
- **Bluetooth tethering (optional):** pairs with your phone (code shown on the screen) and uses
  its Bluetooth tethering when you choose it on the screen. Automatic fallback when no Wi-Fi is
  in range is off unless you create `/etc/bt-auto-pan` (it also takes radio time from Wi-Fi).

**Login pages (captive portals)**
- Detects a login page on the uplink by itself, opens "captive mode" (ad blocking off and the
  network's own DNS, so the portal's names resolve), tells you to open `neverssl.com` on any
  device on Ferdanet, and closes captive mode again once the internet answers.
- Or log in on the router's own screen in a throw-away browser. With **"Muna"** (remember) on,
  it keeps the clicks, check boxes and plain fields you used (never passwords, codes or card
  numbers) and does the same login by itself next time on that network.

**Privacy and security**
- DNS ad and tracker blocking (StevenBlack hosts list, about 80 000 names) with a 48-hour
  counter. The list updates itself weekly, only on a trusted network, and is filtered and
  sanity-checked before use. An allow-list keeps sign-in, bank ID, push notifications, VPN and
  Office working; the last 40 blocked names are kept in RAM only, to find what broke a sign-in.
- *Netöryggi* ("network safety"): every 10 minutes it lists the devices on the network you
  joined, guesses what they are from their manufacturer, and points out cameras and
  unknown devices, in plain language. It only looks at the network the router itself joined.
  Devices you know (your own cameras at home) can be marked "fine" for that network only: they
  stay on the list in green and stop the warning.
- Watches the gateway's MAC address and warns if it changes (a sign of ARP spoofing).
- Firewall: SSH only over USB, the web page only from Ferdanet (and from your phone over
  Bluetooth), no forwarding into Ferdanet, IPv6 off.

**Staying up on its own**
- Watchdogs restart a single service (DNS, DHCP, web, counters) when it dies, and the whole
  Wi-Fi only when needed, backing off (10, 20, 40, 60 min) when no known network is in range.
  If the phone moves to another saved network by itself, Wi-Fi is restarted so the address
  and channel are right.
- Charging stops at 65 % (and above 38 °C): the charger keeps running the phone, the battery
  rests. On mainline the float voltage is 4.00 V every day; "Charge to 100 % for a trip" raises
  it to 4.35 V once and then goes back. Heat warnings at 45 °C, power-off at 50 °C, a clean
  shutdown before the battery runs flat (≤ 6 % or < 3.45 V), and a vitals log every minute.
- A plain-language event log ("Atburðaskrá") of everything it had to fix, and a self-test of 13
  checks after every boot and update (`etc/selfcheck.sh`).
- If Ferdanet ever ends up on another channel than the uplink, Wi-Fi is restarted by itself.
- Bluetooth is off unless you switch it on: it shares the radio with Wi-Fi.

**Unstable and untrusted networks** (design notes: the router says on its strip, for 2 minutes and
with the reason, whenever it changes something by itself)
- *Backup network:* pick a saved network (e.g. your phone's hotspot). After 3 minutes without
  internet the router moves there, holds Ferdanet to 5 Mbit/s to save mobile data (switchable),
  and tries the main network again every 30 minutes (`etc/failover.sh`).
- *Find the best spot:* live signal page with the last minute as a graph, and "lock to this
  access point" so it does not hop between a hotel's access points (a channel change restarts
  Ferdanet on a single radio). Quality history per
  network in the Wi-Fi list, and a fast recovery when the uplink changes channel.
- Two independent connectivity checks before anything is called a fault; MSS clamping on every
  uplink; CAKE switches to a satellite/aircraft latency target when the measured round trip is long.
- *Encrypted DNS:* `src/dns/dotfwd.c`, a small DNS-over-TLS forwarder (Cloudflare, Google;
  certificate and host name verified). dnsmasq uses it while it works and falls back to plain DNS
  when port 853 is blocked; login pages always get the network's own DNS. All DNS from Ferdanet
  is redirected to the router, also from devices with a hard-coded resolver.
- *VPN modes:* off / when the attack watch warns (default) / always, and an optional strict switch:
  nothing from Ferdanet leaves outside the tunnel, except while a login page is open
  (`etc/vpn-auto.sh`, `etc/vpnguard.sh`). An open network alone does not switch the VPN on: Ferdanet
  is WPA2, web and apps use TLS and DNS is encrypted, so the VPN's extra latency is kept for real
  attack signs (a forged gateway, or a forged certificate on the encrypted DNS connection).
- Warns about an open "evil twin" with the same name as a network with a password; optional
  client isolation on Ferdanet; "new session" can also use an Apple-style address prefix for
  networks that turn away unknown devices.
- *Troubleshooting ("Greina"):* in about 30 s it checks signal, the network's gateway, the internet,
  DNS, crowding on the channel, devices on Ferdanet, speed and latency under load and the router
  itself, then says in plain words where the problem most likely is and what to do (`etc/diag.sh`).
- *Looking after itself:* hardware watchdog (qcom_wdt); clock from two web servers' Date headers
  when a network blocks NTP, never moved back past the last known good time (`etc/clock.sh`);
  Ferdanet moves to 10.43.43.x when the uplink uses its 192.168.43.x range; daily settings
  snapshots with a two-tap restore (`etc/snapshot.sh`, kept on the phone only); daily log trimming
  and a 90 % storage warning; the web login locks for 10 minutes after 20 wrong tries; a self-test
  90 s after anything the router changed by itself.
- *Pocket-safe:* only the power key wakes a dark screen; the lock screen goes dark after a minute; power
  off is "hold 2 s, then swipe" (three quick presses used to power it off, and pockets did exactly that).
  The three touch keys under the screen: back, home (hold: lock), Tengivakt (hold: Greina).
- *Connecting* shows each step (searching, connecting, checking the password, waiting for an address) and,
  when it fails, why: wrong password (stops at once), network not found, rejected, no address.
- *Hotspot loop guard:* when the uplink is a phone's hotspot and that phone has also joined Ferdanet, its
  hotspot traffic would go out through Ferdanet and back: a loop with no internet. The router pings out
  through the uplink, sees which Ferdanet device the ping comes back from and blocks that device's traffic
  through the router (`etc/loopguard.sh`).
- *After a design review of the whole connectivity setup:* no background roaming (a roam to another
  channel takes Ferdanet down on one radio); scans go through wpa_supplicant instead of `iw scan` next to
  it; a network on Ferdanet's own channel is joined without a restart (4 s, Ferdanet stays up); a short
  pre-scan skips the 5 GHz-first wait where no saved 5 GHz network is near (full bring-up ~25 s);
  captive mode disconnects devices one by one instead of restarting hostapd; the login page address is
  taken from DHCP option 114 (RFC 8910/8908) when the network sends it; a third connectivity check
  (Apple); a remembered login is replayed only behind the same router (gateway MAC).
- *dnsmasq does DHCP as well as DNS* (udhcpd retired): devices get names (`phone.ferdanet`), and on a
  phone-hotspot uplink devices are told the network is metered (DHCP option 43 `ANDROID_METERED`).
- *Recovery without reboot:* when scans come back empty the Wi-Fi driver is reloaded (`rmmod`/`modprobe
  wcn36xx`, ~3.5 s). Restarting the WCNSS remote processor itself (stop/start) wedges the chip on this
  kernel and needs a reboot.
- *Black box:* each Wi-Fi bring-up's logs are kept (`/var/log/wifi-history.log`) for reading after a trip.
- *Test bench* (`tests/bench.sh`, run after every deploy): script syntax, a lint for the quoting bug below,
  every kind of new-network config block parsed by wpa_supplicant itself, that long-running loops run the
  version on disk, DNS, firewall order, Ferdanet channel, self-test.
- Network names are put in the right Icelandic case in sentences ("tengt við Brekkuhjalla",
  `etc/fall.sh`), only for well-known word endings.

**Ways to control it**
- The touch screen (design revised with a UX reviewer, "v3.2"): a priority strip that always
  says the one thing that matters and what to do, uplink quality ("Very good · 64 Mbit/s ·
  14 ms"), four core tiles, CPU load and temperatures with plain-word meanings, memory and
  storage bars, and a 6-hour trend graph behind each value. Two-tap guard with a countdown for
  anything that cuts the network. A lock screen (swipe to open, no PIN) against pocket touches,
  a dim nightstand clock, and both local and Iceland time when abroad.
- *Beinir*, a small pixel creature for children and anyone new to it: its face shows how the
  router is doing, its sky shows the real local weather (Open-Meteo, only the city name is sent),
  it wears sunglasses when the VPN is on, and its menu explains everything in plain words,
  including an honest "How do I work?".
- A web page on `http://192.168.43.1:8080` that mirrors the screen, trend graphs included. You log
  in with a 6-digit code shown on the router's screen (12-hour session); a printable
  "what do I do if…" page is at `/hjalp`.
- An Android app (`android/`) that talks to the router over **Bluetooth Low Energy**, so it
  works even when there is no network at all: status, leave flight mode, restart Wi-Fi, use
  the phone as uplink.

**Updates**
- Signed updates (Ed25519): the router checks once a day, shows "update available" (and whether
  it is a security update) at the bottom of the screen, installs when you tap it, and puts the
  old files back by itself if Ferdanet, DNS, the web page or the screen are not up within five
  minutes. Kernel updates are never installed by the router itself; it tells you to connect it
  to a computer instead. See [Security model](#security-model-and-limitations).

## How it is built

```
 boot partition    lk2nd (first 512 KiB) + an Android boot image with mainline Linux 7.1
                   (Image.gz + yamcha dtb) and a tiny initramfs that mounts userdata
 recovery          the 3.18 kernel boot image, as a fallback: pick "recovery" in the
                   bootloader menu, or run `rebootto recovery`
 userdata          ext4 root file system: static busybox, our init script, static builds of
                   wpa_supplicant, hostapd, dnsmasq, iw, iptables, tc, dropbear, our programs,
                   and the kernel modules for both kernels
 firmware          the phone's own WCNSS (Wi-Fi/Bluetooth) firmware, copied from the device
```

The same root file system runs on both kernels: `etc/hw.sh` picks the right paths for each.

Everything in user space is statically linked for ARMv7 and started from one shell script
(`init`). There is no package manager, systemd, X or Wayland.

| Part | What it is |
| --- | --- |
| `init`, `etc/*.sh` | boot, firewall, Wi-Fi station + AP bring-up, watchdogs, captive mode, charging, heat, events |
| `fbtext` (C) | the touch-screen UI drawn straight to `/dev/fb0`, touch from evdev; anti-aliased Inter font via stb_truetype (kerning, tabular digits), on-screen Icelandic keyboard, a QR encoder written for this project |
| `webvakt` (C) | the small web server for the web page |
| `btbridge` (C) | the Bluetooth driver this kernel did not have (see below) |
| `btvakt` (C) | pairing, Bluetooth tethering (BNEP) and the BLE GATT server, using only kernel interfaces (no BlueZ, no D-Bus) |
| `upd.sh`, `upd-verify` (C) | signed updates; signature check with TweetNaCl |
| `android/` | the BLE control app (Java, built without Gradle) |
| `browser/` | an optional login-page browser for hotel and café networks: a trimmed Debian 12 armhf chroot (Xorg on the framebuffer, matchbox, WebKitGTK), run as `nobody`, nothing saved; `build.sh` downloads and checks the packages (about 386 MB installed) |
| `etc/recipe.sh`, `etc/pingtest.sh` | per-network "recipes" (login page, browser, VPN, remembered login) and latency/jitter/loss on the status page |
| `etc/qos.sh`, `etc/weather.sh`, `etc/vitals-log.sh` | CAKE traffic priority, Beinir's weather, the per-minute vitals for the trend graphs |
| `mainline/` | kernel patches on msm89x7-mainline 7.1.3, config fragments, lk2nd patches, the boot initramfs and image tool, and a bug report for the Wi-Fi driver |

## Things we learned the hard way

These may help anyone doing the same with an old Qualcomm phone.

- **Wi-Fi module version magic.** The Prima/Pronto `wlan.ko` must be rebuilt with every kernel
  build: its vermagic contains the kernel's git hash, and the old module silently fails to load.
- **One radio, one channel.** The driver moves the access point to the station's channel. Do
  not fight it: build the AP config from the uplink's channel after the station is up. Turn
  Wi-Fi power saving off on both interfaces (5 Mbit/s became 97 Mbit/s).
- **`wpa_supplicant -P` writes no PID file unless it daemonises (`-B`).** Our "try 5 GHz first,
  then all bands" step killed nothing, the second instance refused to start on the busy control
  socket, and every 2.4 GHz-only network failed. Kill by process, wait, remove the socket.
- **Bluetooth on Pronto without `hci_smd`.** The BT controller lives inside WCNSS and talks raw
  HCI (no H4 type byte) over two SMD channels, which this kernel exposes as ttys
  (`/dev/smd3` commands/events, `/dev/smd2` ACL). `btbridge` reassembles those streams and
  registers a controller through `/dev/vhci`. The default address is a placeholder; Qualcomm's
  NVM command `0xFC0B` tag 2 sets a real one (the controller does not answer it; reset after).
- **Android drops a BNEP channel with a small MTU.** Bluetooth tethering (PANU to the phone's NAP)
  only stayed up after setting the L2CAP MTU to at least 1691 before connecting. Android also
  accepts the BNEP setup and then disconnects within milliseconds when "Bluetooth tethering" is
  off on the phone.
- **The fuel gauge sometimes fails after a quick warm reboot** (`IMA exception`): the battery
  then reads 50 %, 20.0 °C and 0 V. We check at boot and reboot (at most twice).
- **Charging.** `charging_enabled=0` cuts the charger input entirely; a travel charger then sees
  no load and switches off for good. `battery_charging_enabled=0` stops only battery charging
  and the phone runs from the charger (tested: 7.5 hours at 65 %, 0 mA from the battery).
- **`/run` must be tmpfs.** A stale FIFO left on disk once blocked the DNS server for a whole night.

On mainline Linux (msm89x7-mainline 7.1.3, lk2nd):

- **lk2nd ignores the boot image's load addresses on msm8952-class SoCs**: kernel at 0x80000000,
  device tree at 0x83400000. A 52 MiB defconfig kernel silently overwrote its own device tree and
  hung without a single message; a trimmed config (18 MiB) booted at once.
- **Build lk2nd with `arm-none-eabi`.** Ubuntu's `arm-linux-gnueabihf` emits VFP instructions,
  PIE and FORTIFY code that crash a bootloader before the FPU is on.
- **WCN3680 in AP mode, two firmware problems** (details and fixes in `mainline/wcn36xx-ap-report.md`):
  a WPA2 group key in the firmware never reaches the clients (no broadcast, so no DHCP), and
  `HAL_GET_STATS` is never answered while a client is associated, freezing the radio for 10 s per
  `station dump`. Keeping the group key in software and not asking the firmware for statistics
  fixed both.
- **The panel backlight** is PWM on PM8937 MPP4, but through DTEST2 with the L5 supply, not DTEST1
  as on the msm8916 boards it was copied from. The 3.18 device tree had the answer.
- **Never restart hostapd alone on WCN3680 (mainline).** After a hostapd restart, even with `ap0`
  deleted and re-created, the firmware keeps the old BSS (`hal_delete_bss failed err=16`) and
  broadcast frames stop reaching devices: they associate, finish the handshake and never get a DHCP
  answer. A full Wi-Fi restart (wlan0 down, everything up again) always fixes it, so every "restart
  the access point" here goes through `etc/ap-restart.sh`.
- **WPA3 (SAE) with management frame protection** shows the same symptom on this firmware (clients
  connect, no DHCP), so Ferdanet stays WPA2.
- **A statically linked `tc` cannot find its own qdiscs** unless iproute2 is built with
  `SHARED_LIBS=n` (it looks them up with `dlopen(NULL)`).
- **`console=tty0 ignore_loglevel`** is great for bring-up and terrible later: every Wi-Fi event
  printed over the UI, and boot text covered the splash. The final command line is
  `quiet loglevel=3 fbcon=map:9`: fbcon maps to a framebuffer that does not exist, so it never takes
  the panel, and messages still reach ramoops.
- **One radio means one channel, also when things go wrong.** A second Wi-Fi bring-up running
  over the first made hostapd fail, and an old "fall back to channel 6" rule then put the access
  point on another channel than the uplink: devices joined but could not stay. A lock and a
  fallback that keeps the uplink's channel fixed it.

- **Hotel networks that block NTP leave the clock wrong after a flat battery**, and then every TLS
  certificate looks invalid. Two web servers' `Date` headers that agree, never earlier than the last
  good time, are a safe enough fallback.
- **One wrong backslash cost a field trip.** `printf '... bgscan=\"x\"'` in single quotes writes the
  backslashes; wpa_supplicant then refuses the whole config and *no* network works. New networks are now
  checked with `wpa_supplicant -i nosuchif0 -c FILE` (it parses before it looks at the interface), and the
  last config that connected comes back by itself if the live one does not parse.
- **A shell loop keeps the code it started with.** Updating `keepalive.sh` on disk changes nothing until
  the loop restarts; ours ran yesterday's version for 15 hours. Deploys now restart the loops they touch.
- **After a driver reload the radio is `phy1`, not `phy0`**: read `/sys/class/net/wlan0/phy80211/name`.
- **Restarting hostapd alone was still hidden in captive mode** and broke DHCP on every login page; on this
  firmware only `iw dev ap0 station del` (per device) or a full Wi-Fi restart are safe.
- **`busybox reboot` does nothing when init is a shell script**; use `sync; echo b > /proc/sysrq-trigger`.
- **The msm8916-mainline kernel config has no `REJECT` or `REDIRECT` iptables targets.** Use
  `DROP` and `DNAT --to-destination <router>:53` instead (we found out when a test "blocked" port
  853 and nothing happened).

## Security model and limitations

Please read this before relying on it.

- **The default kernel is mainline Linux 7.1**, so kernel security fixes exist and can be applied
  by rebuilding. The 3.18 fallback kernel (2017) gets none; use it only if mainline fails you.
  Either way the router keeps its attack surface small (no services towards the uplink network,
  firewall, SSH over USB only). The Wi-Fi firmware is Qualcomm's and cannot be fixed by anyone here.
- **Updates are signed with an Ed25519 key that only the maintainer holds.** Downloads use
  HTTPS without certificate checking (busybox), so the signature, the SHA-256 in the signed
  manifest and the no-downgrade rule are what protect you. An attacker on the network can
  stop you from seeing an update, but cannot make you install one that is not signed.
- **Update packages may only contain regular files in a few places** (`etc`, `usr/sbin`,
  `usr/bin`, `usr/share`, `lib/modules`, `lib/firmware`, `/init`). A broken update is rolled
  back automatically, but an update that stops the phone from reaching user space at all would
  need a USB reflash.
- **Bluetooth:** only paired devices may read the status or send commands over BLE; pairing
  needs the code shown on the router's screen. Anyone in range can still try to connect.
- **The web page asks for a 6-digit code shown on the router's screen** and then keeps a 12-hour
  session cookie. It refuses requests posted from other web sites (Origin check).
- **Netöryggi** looks only at the network the router itself joined and makes no attempt to get
  into devices. Check the law where you are before scanning networks that are not yours.

## Building and installing

> These steps describe what was done on one phone. They have not yet been followed from scratch
> by someone else; expect to need some Linux and fastboot experience. **Unlocking the bootloader
> erases everything on the phone.**

What you need: a bq Aquaris U2 (`yamcha`), a Linux PC with `fastboot`, an ARM cross compiler
(`gcc-arm-linux-gnueabihf`), Python 3, and about 2 GB of disk space.

1. **Unlock the bootloader.** In Android: Settings → About → tap *Build number* seven times →
   Developer options → *OEM unlocking*. Then reboot to the bootloader (on our phone a menu with
   normal / recovery / fastboot shows at every power-on; otherwise `adb reboot bootloader`) and run
   `fastboot oem unlock`. This wipes the phone.
2. **Firmware: nothing to do.** The Wi-Fi/Bluetooth firmware belongs to Qualcomm and cannot be
   shared here, but every U2 already has it: unlocking erases only `userdata`, while the `modem`,
   `system` and `persist` partitions stay. On first boot `etc/fw-fetch.sh` mounts them read-only,
   copies the 14 files it needs into `/lib/firmware` and adds our Wi-Fi settings. (If your phone's
   partitions were erased, the same files are in bq's factory package
   `Aquaris_U2_2.2.0_20191023-1200-yamcha…Fastboot-FW.zip`, found on firmware mirrors.)
3. **Build the kernel** from [fuxi14/kernel_bq_yamcha](https://github.com/fuxi14/kernel_bq_yamcha)
   with the patches and config in `kernel/` (GCC 13 build fixes, touch screen fix, TTL target,
   virtual HCI, crypto user API, watchdog changes):
   ```sh
   ARCH=arm make CC="arm-linux-gnueabihf-gcc -mfloat-abi=soft" CROSS_COMPILE=arm-linux-gnueabihf- \
        PYTHON=python3 HOSTCFLAGS=-fcommon KCFLAGS="-Wno-error -Wno-date-time" -j4 zImage modules
   ```
   Build `wlan.ko` (Prima/Pronto) in the same run: its version magic must match the kernel.
4. **Make the boot image.** `tools/rebuild-boot.py STOCK_BOOT.img arch/arm/boot/zImage boot.img`
   keeps the stock image's 91-entry device tree table, ramdisk and load addresses and swaps only
   the kernel.
5. **Build the root file system.** `rootfs/` holds the init script, the configuration and our
   programs. Add the static third-party programs (next section), our programs (`src/`, built with
   `arm-linux-gnueabihf-gcc -static -O2`), and the downloaded data files:
   `tools/make-oui-db.sh rootfs/etc/oui-db.txt` (IEEE vendor list) and, only if your phone lacks it,
   `tools/get-wcnss-ini.sh`. The ad-block list fetches itself on a trusted network. Then:
   ```sh
   fakeroot -- mke2fs -q -F -t ext4 -L rootfs -d rootfs rootfs.ext4 800M
   ```
6. **Flash** (phone in fastboot):
   ```sh
   fastboot flash userdata rootfs.ext4
   fastboot flash boot boot.img
   fastboot reboot
   ```
7. **First boot.** Connect USB: the phone appears as a network interface (`172.16.42.1`), SSH
   with your key. Set the web page password (`/etc/web.pass`) and Ferdanet's Wi-Fi password, then
   pick an uplink network on the screen.

### Mainline Linux (the default since 28 Nov 2026)

1. Kernel: clone [msm89x7-mainline/linux](https://github.com/msm89x7-mainline/linux) at branch
   `msm89x7/7.1.3`, apply `mainline/kernel-patches/*.patch` (`git am`), copy the two fragments from
   `mainline/` to `arch/arm64/configs/`, then
   `make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- msm8916_defconfig yamcha.config yamcha-debug.config`
   and `make ... -j4 Image.gz dtbs modules`. Keep the Image's `image_size` under 0x3400000 (see above).
2. lk2nd: [msm8916-mainline/lk2nd](https://github.com/msm8916-mainline/lk2nd) plus
   `mainline/lk2nd-patches/`, built with `arm-none-eabi-gcc` (`make TOOLCHAIN_PREFIX=arm-none-eabi- lk2nd-msm8952`; needs dtc 1.7).
3. Boot image: `mainline/initramfs/build.sh`, then `mainline/tools/mk-boot.sh boot-mainline.img initramfs.cpio.gz`.
   The boot partition is lk2nd padded to 512 KiB followed by that image; the 3.18 image goes to recovery.
4. Modules: `make modules_install INSTALL_MOD_PATH=...` into the root file system.
5. Traffic priority needs `tc` from [iproute2](https://git.kernel.org/pub/scm/network/iproute2/iproute2.git)
   6.12, static: `make CC=arm-linux-gnueabihf-gcc LDFLAGS=-static SHARED_LIBS=n SUBDIRS="lib tc"`.

### Third-party programs

All are built statically for ARMv7 (`arm-linux-gnueabihf-gcc`, `LDFLAGS=-static`) from upstream
sources; the configurations we used are in `tools/third-party/`.

| Program | Version | Notes |
| --- | --- | --- |
| busybox | 1.36.1 | `tools/third-party/busybox-1.36.1.config` (`CONFIG_STATIC=y`) |
| hostapd, wpa_supplicant | hostap git `86e16fe` | `.config` files in `tools/third-party/`; internal TLS (no OpenSSL), EAP-PEAP/TTLS for 802.1X; needs libnl 3.9.0 built static |
| iw | git `f74020b` | against the same static libnl |
| dnsmasq | 2.90 | `make CC=arm-linux-gnueabihf-gcc LDFLAGS=-static` |
| iptables | 1.8.10 | legacy backend (`--disable-nftables --enable-static --disable-shared`), `xtables-legacy-multi` |
| dropbear | 2024.86 | `./configure --host=arm-linux-gnueabihf --disable-zlib --enable-static` |
| Tailscale | 1.104.7 | official static `arm` release (only used when the VPN is switched on) |

### Updating the kernel

The router never flashes its own kernel. When a kernel update is offered, the bottom of the
screen says so and points here.

1. Download the new `boot.img` from the release and check its SHA-256 against the release notes.
2. Connect the router to a computer with USB and power it off.
3. Hold *Volume down + Power* until the fastboot screen appears.
4. Run `fastboot flash boot boot.img` and then `fastboot reboot`.
5. If it does not come back up, enter fastboot again and flash the previous `boot.img`.
   Keep the previous image until the new one has run for a day.

## Status

Working and in daily testing on mainline Linux 7.1 (an 8-hour overnight run with no errors; the
router, Ferdanet, Bluetooth, display, touch and charging all work). Field tests on public networks
have been done on 3.18; the remembered login ("Muna") has only been tested against a test page so
far. The VPN (Tailscale to your own exit node) is off until you switch it on. Bluetooth tethering
works but is slow (about 0.7–1 Mbit/s): Wi-Fi and Bluetooth share one radio on this chip.

## Credits

- [msm89x7-mainline/linux](https://github.com/msm89x7-mainline/linux) and
  [msm8916-mainline/lk2nd](https://github.com/msm8916-mainline/lk2nd), and the wcn36xx AP+STA
  patches from [akbar-npj/msm8916-openwrt](https://github.com/akbar-npj/msm8916-openwrt).
- The 3.18 kernel tree [fuxi14/kernel_bq_yamcha](https://github.com/fuxi14/kernel_bq_yamcha) and the
  postmarketOS community's notes on bq devices.
- [Open-Meteo](https://open-meteo.com/) for Beinir's weather, and iproute2 / CAKE for traffic priority.
- [StevenBlack/hosts](https://github.com/StevenBlack/hosts) for the block list.
- [TweetNaCl](https://tweetnacl.cr.yp.to/) (public domain) for signature checks.
- busybox, hostapd / wpa_supplicant, dnsmasq, iw, iptables, dropbear, Tailscale, and the IEEE OUI list.
- [Inter](https://rsms.me/inter/) by Rasmus Andersson (SIL Open Font License 1.1, `fonts/OFL.txt`)
  and [stb_truetype](https://github.com/nothings/stb) by Sean Barrett (public domain / MIT).
- Debian, WebKitGTK, X.Org and matchbox for the login-page browser (downloaded, not shipped).

## License

Our code is GPL-3.0 (`LICENSE`). Exceptions: `kernel/` and `mainline/` (kernel and lk2nd patches)
are under the licences of the trees they patch (GPL-2.0, and lk2nd's own);
`src/update/third_party/` (TweetNaCl) and `src/fbtext/stb_truetype.h` are public domain; the font
files in `fonts/` are SIL OFL 1.1. Qualcomm and bq firmware is not included: it is read from your
own phone.

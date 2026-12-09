# Ferðabeinir v2: afhending (8. des 2026, fyrsti áfangi)

Grein: `feat/ferdabeinir-v2` í staðbundnu git-safni `m1/` (aldrei ýtt á netið).
Prófasett: `./tests/run_all.sh` er **ALL GREEN**: 470+ prófanir í 13 skriftum, auk `sh -n`/`busybox sh -n` á öllum skriftum símans.
v2 er komið á símann (8. des kl. 08:41 UTC) og keyrir: Ferdanet uppi, `fb-ctl status` sýnir ONLINE_DIRECT.

## Hvað var smíðað
| Hluti | Skrár | Prófanir |
|---|---|---|
| Ein sannleikslind fyrir ástand | `fb/state.sh` skrifar `/run/fb/state.json` og `/run/fb-state.env`. Tími eftir `/proc/uptime` | 26 |
| Stjórnskipun + lásar | `fb/ctl.sh` (`fb-ctl`) og `fb/lib.sh`: flock `net.lock`/`ui.lock`, mest 45 s bið | 22 |
| Flaggahreinsir | `fb/reaper.sh`: ekkert flagg lifir lengur en 300 s eftir uptime | (í 22) |
| Lokað DNS | `dnsvakt.sh` skiptir í `dhcp_fallback` og stofnar atvikið NET_DNS_BLOCKED | (í state) |
| Undirnetsárekstur | `fb/subnet.sh`: CIDR-skörun af hvaða stærð sem er, 192.168.143.0/24, endurmetið við hverja DHCP-úthlutun | 19 |
| Innskráningarsíður | `captive.sh`: 15 mín. gluggar sem opnast aftur á meðan síðan er til staðar. `fb/portal.sh`: ein POST-tilraun á einföld „Accept“-form, aldrei lykilorð, netföng, CAPTCHA eða JS | 140 |
| Radarrás (DFS) | `fb/dfs.sh`: sama net á annarri rás, svo varanet, svo aðeins ytra net. Atvikið NET_AP_DFS | 14 |
| Eldveggur | `fb/fw.sh`: almenn TCPMSS-klipping, reglur fram hjá göngunum (úreltar fjarlægðar), Tailscale-einangrun | 17 |
| Annálar og eMMC | Þjónar skrifa með `>>`. `tailscaled.log` fer í /run, með 2 MB hámarki (`fb/logcap.sh`). Engar gisnar skrár | (í 17) |
| Opin net eftir fingrafari | `fb/netid.sh`: MAC-tala gáttar, DHCP-þjónn, framleiðandahluti BSSID og lén innskráningarsíðu. Ef sama nafn birtist með öðru fingrafari er netið aftengt og þú látin(n) vita | 13 |
| Varanet, 20 GB | `fb/backupcap.sh`: viðvaranir við 80 og 95 %, hættir að nota varanetið við 100 %. Núllstillist með „Byrja nýjan poka“ | 15 |
| Atvik | `fb/incident.sh`: hreinsun, biðröð (10 atvik), sending, `gemini-report.md`, `/incidents.md` á vefnum | 168 |
| Ský | `cloud-triage/`: Cloudflare Worker + Gemini 2.5 Flash. Föst JSON-skema, vörn gegn innsprautun skipana, varaleið | 13 |
| Uppsetning | `install.sh` (`--dry-run`, `--cloud-only`, `--phone-only`), `deploy.sh v2-install` (prófahlið, afrit, `sh -n` á símanum), `rollback.sh` | 11 + 6 |
| Skjár | `ui_model.h`: tengistikan sýnir eina setningu og einn hnapp (Velja net / Skrá inn / Tengjast aftur …). Röndin og flísin „Ytra net“ lesa sama ástand. Grátt fyrir þitt eigið val. Prófunarrammi teiknar skjáinn á tölvunni | myndir |

## Eina skrefið sem er eftir hjá þér
```sh
cd ~/aquaris-u2-pmos/m1
GEMINI_API_KEY=<lykillinn þinn> ./install.sh
```
Skriftan:
1. býr til tóka;
2. skráir þig inn í Cloudflare ef þarf (opnar vafra einu sinni);
3. setur leyndarmálin inn og birtir Worker;
4. prófar hann;
5. keyrir öll prófin;
6. setur stillingarskrána á símann.

Síminn sjálfur er þegar uppfærður, svo skriftan setur kóðann ekki inn aftur.

**Ef eitthvað bilar:** keyrðu `./rollback.sh` í `m1/`.
- Allar upprunalegu skrárnar eru settar aftur á sinn stað, úr `/var/backups/ferdabeinir-pre-v2/20261208-083741` á símanum.
- Þær 19 skrár sem v2 bætti við eru fjarlægðar.
- Endurræstu símann á eftir.

**Tailscale-aðgangsreglur:** sjá `docs/tailscale-acl-8-des.md`, um 5 mín. Þar þarf innskráningu, sem ég má ekki gera.

## Frávik frá forskrift (rökstudd)
- **Engin `python3`, `jq` eða `openssl` á símanum**, svo allt þar er POSIX sh + busybox flock + curl í chroot (`fetch.sh`).
- **„5 GHz -> 2,4 GHz“ er háð einu útvarpi.** Ferdanet verður að vera á rás ytra netsins. Án ytra nets var það þegar á 2,4 GHz rás 6. Á radarrás gildir þrepaskiptingin í `fb/dfs.sh`.
- **Atvikabiðröðin er á /data** (`/var/log/fb-incidents`), með `/var/lib/fb-incidents` sem tengil, til að hlífa rótarhólfinu við skrifum.
- **Handvirkur innskráningarhamur** er nú líka 15 mín. (var 60 s), sama tala alls staðar eins og forskriftin segir.

## Lifandi prófun á símanum (8. des síðdegis)
- Hermd innskráningarsíða með lykilorði: hafnað rétt, 15 mín. gluggi, opnast aftur meðan síðan er til staðar, lokast þegar netið opnast.
- Hermt „Samþykkja skilmála“-form: samþykkt sjálfkrafa (ein POST-beiðni), netið virkt á ~5 s.
- `fb-ctl rejoin`, `subnet-check`, atvik í biðröð og Firefox-ræsing staðfest.
- Prófunin fann villur sem prófin á tölvunni földu (busybox símans hegðar sér öðruvísi en verkfæri tölvunnar): lásar, vistfangareikningur, skipanir sem ekki eru á PATH símans, og gamalt ástandsferli sem keyrði samhliða. Allt lagað og komið á símann.
- Prófasettið keyrir nú með busybox símans (þýdd fyrir tölvuna úr sömu stillingum, `tests/build_busybox.sh`), svo svona villur greinast framvegis.

## Kvöldið 8. des: skýið, Tailscale, rafhlaðan og ráð Neon
- **Ský:** Worker birtur (aðstoðarmaður), líkan `gemini-3.5-flash-lite`. Skýrslur af símanum fá greiningu Gemini (staðfest).
  Ný: hnappurinn **„Senda bilunarskýrslu“** á Greina-síðunni sendir stöðumynd. Svarið kemur í símann þinn.
- **Tailscale-reglur:** komnar í gagnið og prófaðar: beinirinn nær aðeins í internetið (VPN) og ntfy á heimaþjóninum.
- **Rafhlöðumælirinn hékk** (kl. 09:31) og frysti skjáinn á 13:33. Nú les aðeins eitt forrit (`battd`) mælinn. Hangi hann
  aftur sýnir skjárinn „--%“ og „Rafhlöðumælir hangir · endurræstu“, hleðsla stöðvast og þú færð eina tilkynningu.
  Klukkan og skjárinn halda áfram.
- **Hótel sem hleypa prófunarslóðinni í gegn:** „Netið virkar“ kemur bara ef alvöru vefur svarar líka yfir HTTPS.
- **Aðgerðir rekast ekki lengur á:** sjálfvirk Wi-Fi-endurræsing bíður á meðan þú ert í miðri aðgerð á skjánum, og öfugt.
- **Tilkynningar:** viðvaranir (hiti, rafhlaða, mælir) hafa sinn eigin kvóta og týnast ekki á eftir Wi-Fi-skilaboðum.
- **Atburðaskráin** sýnir staðartíma (skráin sjálf er í UTC).
- Prófin keyra nú með busybox símans. Öll græn, ~540 prófanir.
- `HANDOFF.md` (á ensku) lýsir öllu fyrir næsta forritunarumboðsmann.

## Þekkt atriði fyrir næstu umferð
- Fullt UI-endurskipulag (2×2 flísar + hetja) bíður þar til eftir hreina ferð (ráð Neon).

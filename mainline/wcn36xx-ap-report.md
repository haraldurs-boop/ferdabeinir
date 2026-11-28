# DRAFT – not sent. wcn36xx on WCN3680 (Pronto): AP mode issues found on an MSM8940 phone

Intended for: linux-wireless@vger.kernel.org, wcn36xx@lists.infradead.org (Cc: the wcn36xx maintainer)
Status: draft for review. Sending = publishing, so it needs the owner's approval. A kernel patch also needs a
real-name Signed-off-by (DCO), which is the owner's decision; this draft is written as a bug report with
proposed fixes, so it can go out without one.
Privacy check done: no MAC addresses, SSIDs, names or local paths below.

---

Subject: wcn36xx: WCN3680 in AP mode: broadcast frames not delivered with WPA2 group key in firmware; HAL_GET_STATS stalls the SMD channel

Hello,

While using an MSM8940 phone (bq Aquaris U2, "yamcha") as a travel router on mainline-based Linux, I found
two problems in wcn36xx AP mode on a WCN3680 (Pronto) and have workarounds that fix both for me. I would
like to know whether they are known, and what a proper fix should look like.

## Setup

- SoC MSM8940, WCNSS reports "WCNSS Version 1.5 1.2", RF chip WCN3680 (rf_id 0x3680), Pronto firmware from
  the phone's stock Android image (CNSS-PR-4-0-00596).
- Kernel: msm8916-mainline fork based on 7.1.3. wcn36xx carries the AP+STA concurrency patches from the
  OpenWrt msm8916 project (interface combinations, scan timeout handling, delete-BSS retry, etc.), so this is
  not a pure upstream driver. Both problems below are in code paths those patches do not touch.
- hostapd 2.13-devel from git (802.11n/ac, WPA2-PSK CCMP), on its own, and together with a managed (STA) interface on the
  same channel.

## Problem 1: WPA2 clients never receive group-addressed data when the GTK is in firmware

Symptom: clients (an Android phone, a Linux laptop with an Intel Wireless 8260) complete the 4-way handshake, send DHCP
DISCOVER, the AP sends DHCP OFFER (broadcast), and the client never receives it. No REQUEST follows.

What I tested, each from a fresh boot:

| Test | Result |
|---|---|
| open AP (no encryption), AP only | works |
| WPA2 AP, AP only | fails (no broadcast at clients) |
| WPA2 AP with the unpatched wcn36xx from the same tree | fails |
| WPA2 AP, BSS no longer recreated on beacon changes | fails |
| WPA2 AP, group key kept in software (below) | works, also with AP+STA |

Unicast data with the pairwise key in firmware works. So it looks like the firmware does not encrypt
(or encrypts wrongly) group-addressed frames with the BSS key installed via SET_BSSKEY in AP mode.

Workaround (works, tested for hours with several clients):

```diff
--- a/drivers/net/wireless/ath/wcn36xx/main.c
+++ b/drivers/net/wireless/ath/wcn36xx/main.c
@@ static int wcn36xx_set_key(struct ieee80211_hw *hw, enum set_key_cmd cmd,
 	mutex_lock(&wcn->conf_mutex);
 
+	/* WCN3680: an AP group key in firmware does not reach WPA2 clients; let mac80211 do it */
+	if (vif->type == NL80211_IFTYPE_AP && !(key_conf->flags & IEEE80211_KEY_FLAG_PAIRWISE)) {
+		ret = -EOPNOTSUPP;
+		goto out;
+	}
+
--- a/drivers/net/wireless/ath/wcn36xx/txrx.c
+++ b/drivers/net/wireless/ath/wcn36xx/txrx.c
@@ static void wcn36xx_set_tx_data(struct wcn36xx_tx_bd *bd,
 		bd->dpu_ne = 1;
 	}
+	/* already encrypted by mac80211 (software key): do not encrypt again */
+	if (!info->control.hw_key && ieee80211_has_protected(hdr->frame_control))
+		bd->dpu_ne = 1;
```

The txrx.c part is needed because otherwise the DPU encrypts the already-protected frame a second time.
Questions: is this a known Pronto firmware limitation? Should it be limited to WCN3680 / specific firmware,
or is the BSS key setup for AP mode (key index, bss_index, encryption type) simply wrong in the driver?

## Problem 2: HAL_GET_STATS never answered while an AP client is associated

With a client associated to the AP, `iw dev <ap> station dump` (and hostapd's inactivity check, which
reads station info) calls `sta_statistics` -> `wcn36xx_smd_get_stats()` (HAL_GET_STATS_REQ, msg type 46).
The firmware does not answer; every call waits for the 10 s SMD timeout ("No SMD response to req 46"),
and the SMD queue is blocked meanwhile, so AP data stalls for 10 s at a time.

Workaround: `sta_statistics` no longer queries the firmware (returns what mac80211 already has).
Question: is GET_STATS known not to work on Pronto in AP mode, or with a STA index of an AP client?

## Observation 3 (not investigated yet)

When a client leaves the AP, the log shows

    wcn36xx: ERROR hal_remove_stakey response failed err=5

once per disconnect. No visible effect. It comes from the DISABLE_KEY path for the pairwise key
(`wcn36xx_smd_remove_stakey`). I have not checked whether it predates the group-key workaround.

## Numbers after the workarounds

Setup: STA uplink 5 GHz VHT80, AP on the same channel): ~48–64 Mbit/s download to a client,
~44 Mbit/s upload, no SMD errors in an 8-hour overnight run.

Thank you for wcn36xx; with these two changes the phone works well as a router.

<p align="center"><img src="docs/icon.png" width="128" alt="HuaSideload icon"></p>

<h1 align="center">HuaSideload</h1>

<p align="center"><b>Install custom watch faces, your own apps and music on Huawei watches from an iPhone.</b><br>No Android phone needed.</p>

<p align="center">▶ <a href="https://youtu.be/za6RO3lPc5c">The story behind this project</a> (YouTube, 10 min, in Turkish and English)</p>

> **Companion fork (this branch):** adds a privacy-first health companion for the HUAWEI WATCH GT 7, meant to replace
> Huawei Health for daily use with no Huawei cloud, no account and no Android phone. It syncs steps, heart rate, SpO2,
> sleep stages, stress, HRV, workouts with GPS and VO2 max into a local SQLite database, optionally into Apple Health,
> and exports JSON, CSV, GPX and FIT. Health protocol and parsers ported from Gadgetbridge (`Packages/WatchCore`).
> What is verified on real hardware and what is not: [docs/COMPATIBILITY.md](docs/COMPATIBILITY.md). Tests:
> [docs/TESTING.md](docs/TESTING.md). Install: [docs/INSTALL.md](docs/INSTALL.md). Licenses: [NOTICE.md](NOTICE.md).

Huawei Health on iPhone can pair with a Huawei watch, but it cannot install custom watch faces, third-party watch
apps or music; Huawei only allows that from Android phones. **HuaSideload** is an iOS app that talks
to Huawei *lite wearable* watches directly over Bluetooth LE: it pairs with the watch, **installs custom
watch faces** (any `.hwt`), **installs your own watch apps** (signed HarmonyOS/OpenHarmony lite JS apps, built with
the included tools), **uploads music** to the watch's player, gives your watch apps a JSON message channel to the iPhone, and
**plays the iPhone's audio on the watch speaker** (with a call trick). Three ready-made games (Dino, Flappy, Snake)
and two watch faces are included.

> **Huawei Health:** two ways, pick one:
> - **With Huawei Health:** set the watch up once with Huawei Health as usual. After that HuaSideload pairs with the
>   watch on its own; leave **Send setup after pairing** off.
> - **Without Huawei Health:** a new or factory-reset watch can be set up by HuaSideload alone: turn on **Send setup
>   after pairing** (Watch tab), leave the account ID empty and pair. Tested on a GT 3 SE. The watch then belongs to
>   no Huawei account; pairing it with Huawei Health later resets it.
>
> Don't mix the two: on a watch set up with Huawei Health, the setup with an empty or wrong account ID can make the
> watch reset itself. Not a big loss usually, you just set it up with Huawei Health again, but double-check the ID first.

The Huawei protocol is a Swift port of [Gadgetbridge](https://codeberg.org/Freeyourgadget/Gadgetbridge)'s
implementation. The app UI is available in **English, Turkish, Spanish, Catalan, German, French, Portuguese, Russian and Simplified Chinese** (globe menu, top right).

> 🛠 **Building your own watch apps or features?** Everything for developers is in the
> **[developer guide](docs/DEVELOPMENT.md)**: signing, the sample app, the games, messaging with the phone,
> watch app pitfalls and how the protocol works.

---

## Contents
1. [What it does and doesn't do](#1-what-it-does-and-doesnt-do)
2. [Requirements](#2-requirements)
3. [Install the iPhone app and pair the watch](#3-install-the-iphone-app-and-pair-the-watch)
4. [Watch apps and watch faces](#4-watch-apps-and-watch-faces)
5. [Troubleshooting](#5-troubleshooting)
6. [Credits and license](#6-credits-and-license)

**For developers:** [developer guide](docs/DEVELOPMENT.md) (own watch apps, signing, games, messaging, protocol)

---

## 1. What it does and doesn't do

**Does:**
- Pairs with the watch over BLE (HiChain), encrypted connection, automatic reconnect; stays connected in the
  background, even when iOS closes the app (it relaunches the app for the watch)
- Battery and watch info, notifications to the watch
- **Health:** live heart rate (every beat, straight from the watch), today's steps/calories/distance, heart rate and
  blood oxygen over the last 24 hours
- **Photo watch face:** any photo from your library on the watch's built-in Gallery face, with a round crop
  editor, time on top/bottom, steps/heart rate/battery… under it, or the photo alone; no debug profile and no signed
  `.hwt` needed (section 4.7)
- **Installs custom watch faces** (any `.hwt`, e.g. from Huawei Theme Studio); no debug profile needed, two
  ready-made faces are bundled (section 4.6)
- **Installs, updates and removes your own watch apps** (signed `.bin` with a debug profile, picked from Files; no
  rebuild of the iPhone app needed)
- **HuaSideload folder:** `.bin` apps and `.hwt` faces copied into the app's folder (Finder or Apple Devices on a
  computer → the iPhone → Files → HuaSideload, or Files → On My iPhone → HuaSideload) show up on the Install tab
  by themselves ([#13](https://github.com/burak4arslan/huawei-watch-sideload-ios/issues/13))
- Comes with three games to build for your watch: **Dino, Flappy, Snake** ([developer guide](docs/DEVELOPMENT.md#25-ready-made-games-dino-flappy-snake))
- Uploads **MP3/M4A/AAC/FLAC/WAV/OPUS** to the watch's own music player (to listen without the phone)
- **JSON messaging** between your watch apps and the phone (Wear Engine P2P)
- Shows the watch's **UDID** (needed for the debug profile; no Android phone required on the GT 3 SE, newer watches may need it once, see Troubleshooting)
- **Plays the iPhone's audio on the watch speaker**: Spotify, Apple Music, YouTube, podcasts… (section 3.1)

**Doesn't (at least for now, tried; limited by the watch hardware or iOS):**
- Music quality on the watch speaker: the watch is no Bluetooth music receiver (A2DP), so the audio goes over the
  call channel at phone-call quality (section 3.1)
- Skip songs of another app from the watch: iOS doesn't let one app control another app's player (a feature with
  that player's own API can, see 3.1)
- Upload DRM-protected songs (Spotify, Apple Music) to the watch
- Give watch apps internet access (but the phone app can send them any data)

**Tested watches:**

| Watch | Firmware | What works | Note | Source |
|---|---|---|---|---|
| HUAWEI WATCH GT 3 SE | 3.0.0.69 | Everything in this README | 466×466 round, OpenHarmony 1.1 lite wearable, API 6 | Tested by me |
| HUAWEI WATCH GT 3 | – | Custom watch face | iOS 26.6.1 | [#5](https://github.com/burak4arslan/huawei-watch-sideload-ios/issues/5) |
| HUAWEI WATCH GT 4 | 5.0.0.88 | Custom watch face | Needs the account setup (4.6) | [#6](https://github.com/burak4arslan/huawei-watch-sideload-ios/issues/6) |
| HUAWEI Band 11 | 6.0.0.130 | Custom watch face (two bands) | Needs the account setup (4.6) | [#4](https://github.com/burak4arslan/huawei-watch-sideload-ios/issues/4) |
| HUAWEI WATCH FIT 4 / FIT 4 Pro | 6.1.0.117 | Pairing, watch info, file upload. App install failed with 103 at 10% | Probably the UDID, see the 103 note in section 5 | [#7](https://github.com/burak4arslan/huawei-watch-sideload-ios/issues/7) |
| HUAWEI WATCH GT 2 Pro | – | Pairing, watch info, P2P messages to a watch app | Uses HiChain Lite pairing (experimental), added by [huydung1232007](https://github.com/huydung1232007/huawei-watch-sideload-ios) | Fork owner's tester |
| HONOR Band 5 | 1.1.0.162 | Pairing (legacy method, experimental), watch face list | No HiChain; the app asks for the watch's MAC | [#11](https://github.com/burak4arslan/huawei-watch-sideload-ios/issues/11) |

Other Huawei *lite wearable* watches on the same platform (GT 2, …) will likely work but are untested.
HarmonyOS *wearable* watches (Watch 3/4) are a different platform.

> ⚠️ **Disclaimer:** This uses an unofficial protocol. Pairing with HuaSideload may break the Huawei Health
> connection; if something goes wrong you may need to reset the watch and pair it with Health again.
> This project is not affiliated with Huawei. Use at your own risk.

---

## 2. Requirements

- An iPhone and an Apple ID (a free one works; the app then has to be reinstalled every 7 days).
- **No Mac needed** with the prebuilt app (section 3). To build it yourself: a Mac with **Xcode 16+** and
  **XcodeGen** (`brew install xcodegen`).
- Pairing, watch faces, music and notifications need nothing else. Your own watch apps also need a Huawei developer
  account and the OpenHarmony SDK: see the [developer guide](docs/DEVELOPMENT.md#1-requirements).

---

## 3. Install the iPhone app and pair the watch

**Without a Mac (prebuilt app):** download `HuaSideload-x.y.ipa` from
[Releases](https://github.com/burak4arslan/huawei-watch-sideload-ios/releases/latest) and install it with
[Sideloadly](https://sideloadly.io) or [AltStore](https://altstore.io) using your own Apple ID. Then on the iPhone:
Settings → General → VPN & Device Management → trust your Apple ID, and turn on Developer Mode if iOS asks. With a
free Apple ID the app has to be reinstalled every 7 days. If your own watch apps will message the phone ([developer guide](docs/DEVELOPMENT.md#24-talking-to-the-phone)), build
the app yourself instead: the sideloading tool may change the bundle ID.
To build an unsigned IPA with your own bundle ID without a Mac, fork the repository and run
*Actions → Build unsigned IPA*.
Running it inside [LiveContainer](https://github.com/LiveContainer/LiveContainer)? If the Files picker doesn't respond, turn on **Fix File Picker** and **(Legacy) Fix File Picker** in LiveContainer's settings for the app ([#11](https://github.com/burak4arslan/huawei-watch-sideload-ios/issues/11)).

**Building it yourself (Mac + Xcode):**

```bash
git clone https://github.com/burak4arslan/huawei-watch-sideload-ios.git HuaSideload && cd HuaSideload
cp Config/local.env.example Config/local.env   # fill in your Team ID and bundle ID
./generate.sh                                  # creates HuaSideload.xcodeproj
open HuaSideload.xcodeproj                     # pick your iPhone, Run
```

- **Team ID:** Xcode → Settings → Accounts → your account → Team. You can also leave it empty and pick the team in Xcode under *Signing & Capabilities*.
- **Bundle ID:** something unique, e.g. `com.yourname.huasideload`. Your watch apps send their messages to this ID.

**The app** has five tabs: **Watch** (status, pairing), **Install** (photo watch face, watch faces, watch apps),
**Health** (live heart rate, activity, heart rate and blood oxygen), **Features** (notifications, music for
the watch's player, the watch speaker and your own features) and **Log**.

**Pairing** (the watch must have been set up once with Huawei Health):
1. Close Huawei Health (swipe it up in the app switcher).
2. **Watch** tab → **Find watch** → tap your watch. If it is connected to Huawei Health it shows up as "connected to phone".
3. **Pair**. If the watch asks for confirmation, accept it.
4. From then on HuaSideload reconnects and pairs automatically.

**UDID:** after pairing it appears on the **Watch** tab under Status, hidden. **Show identity** reveals it, **Copy UDID** copies it. You need it for the debug profile ([developer guide](docs/DEVELOPMENT.md#21-huawei-developer-account-and-signing-once)).

**Language:** the globe menu (top right) switches between English, Turkish, Spanish, Catalan, German, French, Portuguese, Russian and Simplified Chinese. The first launch follows the phone's language.

**In the background:** leave HuaSideload in the background, don't swipe it away in the app switcher. If iOS closes it
to free memory, iOS keeps the connection to the watch and opens the app again in the background when the watch needs
it. After you swipe it away, open it once (after restarting the iPhone too, to be safe).

### 3.1 Listening on the watch speaker

The watch is no Bluetooth music receiver, but it has a speaker for calls, and it opens that speaker for an answered
incoming call. HuaSideload rings the watch with such a call:

1. **Features → Watch speaker → Play the phone's audio on the watch.** The watch rings like a call ("HuaSideload").
2. Answer it on the watch.
3. Play something in any app on the iPhone: Spotify, Apple Music, YouTube, a podcast. It comes out of the watch speaker.
4. Hang up on the watch (or **End** in the app) to stop.

Good to know:
- The watch has to be connected to the iPhone for calls. If phone or Teams calls ring on the watch, it is; if not, the
  app says so (connect it in the iPhone's Bluetooth settings).
- **Phone-call quality** (mono, voice bandwidth). If it crackles, turn the volume down a bit or pick an equalizer
  preset that cuts bass (the speaker is tiny).
- While it plays, the watch shows its call screen. It can't be left, and its buttons don't reach the phone: change
  songs on the phone. The **volume** panel on the watch changes the iPhone's volume.
- Nothing is recorded or captured: the app only plays silence to keep the call's audio route open, and the other
  app's audio takes that route by itself.
- Only an answered *incoming* call works. An outgoing call, or routing audio to the watch without a call, plays
  nothing on the watch (tested).
- **For features:** the speaker events and volume gestures are in the
  [developer guide](docs/DEVELOPMENT.md#26-the-watch-speaker-in-your-features).

---

## 4. Watch apps and watch faces

**4.1–4.5 Your own watch apps** are in the [developer guide](docs/DEVELOPMENT.md#2-your-own-watch-app):
[signing](docs/DEVELOPMENT.md#21-huawei-developer-account-and-signing-once) ·
[sample app](docs/DEVELOPMENT.md#22-start-from-the-sample) ·
[build and install](docs/DEVELOPMENT.md#23-build-bundle-into-the-iphone-app-install-on-the-watch) ·
[talking to the phone](docs/DEVELOPMENT.md#24-talking-to-the-phone) ·
[games: Dino, Flappy, Snake](docs/DEVELOPMENT.md#25-ready-made-games-dino-flappy-snake)

### 4.6 Watch faces

Watch faces don't need a debug profile. Every `.hwt` in `WatchFaces/` is bundled into the iPhone app and shows up
on the **Install** tab under **Watch faces** with a preview and an **Install** button; **Install from Files (.hwt)…** uploads any other `.hwt` file.
After the upload, touch and hold the watch face on the watch and pick the new one.

**Newer watches and bands (e.g. Band 11, GT 4) reject the upload with error 100004** until the phone tells them the Huawei
account they belong to: turn on **Send setup after pairing** on the **Watch** tab, enter the Huawei account ID the
watch was set up with, then **Forget pairing** → **Pair** and install again
([#4](https://github.com/burak4arslan/huawei-watch-sideload-ios/issues/4),
[#6](https://github.com/burak4arslan/huawei-watch-sideload-ios/issues/6)). Double-check the ID first: with a wrong
one the watch says the accounts don't match and may reset itself, so you'd have to set it up with Huawei Health again.
The face stays on the watch after you switch back to Huawei Health.

**Example faces made with HuaSideload:**

| <img src="docs/face-donen.png" width="120" alt="Donen watch face"> | <img src="docs/face-light-speed.png" width="120" alt="Light Speed watch face"> | <img src="docs/face-gauge.png" width="120" alt="Gauge watch face"> | <img src="docs/face-robot.png" width="120" alt="Robot watch face"> |
|:---:|:---:|:---:|:---:|
| Donen | Light Speed | Gauge | Robot |

---

### 4.7 Photo watch face

**Install → Photo watch face** puts any photo on the watch's own **Gallery** face: pick a photo, drag and pinch it
into the circle, **Send**. The watch shows "Loading…" for a moment, then the photo. **Face layout** changes the
photo already on the watch, without sending it again:

- **Show:** the photo with the time, or the photo only.
- **Layout:** time on top, time at the bottom, or time on top and the value at the bottom; five time styles.
- **Shown with the time:** nothing, steps, stand, exercise, heart rate, stress, calories or battery.

No debug profile and no signed `.hwt` are needed: the watch treats it like a photo from Huawei Health. Tested on a
Watch GT 3 SE; on HarmonyOS 6.1, where `.hwt` faces need Huawei's signature, it may be the way to a custom face.
Please report how it goes on your watch.

## 5. Troubleshooting

- **The watch is not in the list:** if it's actively connected to another phone or to Huawei Health it may not show up. Close Health, toggle Bluetooth, **Find watch**.
- **Pairing times out at "1/4 Link parameters" and the log is full of "could not decrypt" packets:** Huawei Health is connected to the watch on the same iPhone and syncing; those packets are its traffic, and the watch ignores HuaSideload until Health lets go. Close Health, turn it off in iOS **Settings → Privacy & Security → Bluetooth** for now, restart the watch, then **Forget pairing** → **Pair**. When you're done, **Disconnect (release for Huawei Health)** and turn Health's Bluetooth permission back on. No watch reset needed ([#6](https://github.com/burak4arslan/huawei-watch-sideload-ios/issues/6)).
- **"Verification failed: the saved key is no longer valid":** the watch was reset. **Forget pairing** → **Pair** again.
- **Newer watches (Watch Fit 4 Pro, GT 6, GT 7…): "Pairing failed" right after pairing:** these watches wait for setup messages after pairing. Turn on **Send setup after pairing (newer watches)** on the **Watch** tab and pair again; if the watch was set up with Huawei Health, enter that Huawei account ID first. ⚠️ Double-check the ID: with an empty or wrong account ID the watch says "phone and watch accounts don't match" and may reset itself. Then set it up with Huawei Health again and pair once more with the right ID.
- **Older watches (first-generation Watch GT / GT Sport, older bands):** they pair without HiChain. HuaSideload picks the method by itself (**Pairing method → Automatic** on the **Watch** tab, which also lists which watches use which method and what has been tested). This legacy method is experimental; it works on an Honor Band 5 ([#11](https://github.com/burak4arslan/huawei-watch-sideload-ios/issues/11)). It needs the watch's Bluetooth MAC address, which iPhones can't read, so the app asks for it when you tap **Pair** (on the watch: Settings → About).
- **Pairing stops at "HiChain JSON could not be decoded" or you want to report a pairing problem:** turn on pairing diagnostics (**Log** tab) and attach the log. It shows packet layouts only, no keys, PIN, UDID or MAC.
- **Watch face install fails with 100004:** the watch wants its Huawei account ID first, see section 4.6.
- **The watch face transfers but never shows up on the watch:** try another **Upload method** under Watch faces. Full HarmonyOS watches may want the whole package instead of watchface.bin. The app checks the watch's face list for up to 90 s and logs what it found.
- **The watch loses the phone after a while:** check that HuaSideload wasn't swiped away (section 3, "In the background"). The log shows "iOS relaunched the app in the background for the watch" when iOS brought it back.
- **Watch speaker: "not connected to the iPhone for calls":** in the iPhone's Bluetooth settings, tap the watch to connect it; calls must ring on the watch.
- **Questions and bug reports:** [GitHub Issues](https://github.com/burak4arslan/huawei-watch-sideload-ios/issues). Attach the log.
- **Sharing the log:** **Copy** on the **Log** tab. Identity details stay masked unless **Show identity** is on.
- **Newer watches (HarmonyOS 6 and later, e.g. GT 7, Watch Fit 4): your own app fails with 103 at 10% although the profile has the UDID from the Watch tab:** these watches check a **different UDID** when installing, the one DevEco Assistant shows. HuaSideload now calculates it and shows it on the **Watch** tab as **Developer UDID (newer watches)** whenever it differs from the other one: put that UDID in the debug profile in AppGallery Connect and rebuild. It's SHA-256 of the watch's serial number plus the MAC address it sends during pairing, as Huawei Health does it; found and verified on a Watch Fit 4 by @IEBsystems ([#7](https://github.com/burak4arslan/huawei-watch-sideload-ios/issues/7)), after @htthinh1999 spotted the second UDID on a GT 7 ([#10](https://github.com/burak4arslan/huawei-watch-sideload-ios/issues/10)) and confirmed it matches DevEco Assistant there too. On a GT 3 SE both UDIDs are the same.
- **HarmonyOS 6.1 and newer: watch faces transfer but never show up:** 6.1 requires a per-install signature from Huawei's server for watch faces, which only Huawei Health can get ([Gadgetbridge #6005](https://codeberg.org/Freeyourgadget/Gadgetbridge/issues/6005), [#12](https://github.com/burak4arslan/huawei-watch-sideload-ios/issues/12)). Not fixable in HuaSideload for now.
- **Watch face install fails with 0x222E4 (140004):** the watch is full. Delete faces under **Install → Watch faces → Watch faces on the watch**, then try again.
- **Your own watch apps** (install fails with 103, "Could not reach the phone", live log on a Mac): see the
  [developer guide's troubleshooting](docs/DEVELOPMENT.md#5-troubleshooting-for-developers).

---

## 6. Credits and license

- The Huawei protocol was ported to Swift from the Huawei support in [Gadgetbridge](https://codeberg.org/Freeyourgadget/Gadgetbridge) (AGPL-3.0); therefore this project is licensed under **AGPL-3.0** as well (`LICENSE`).
- The watch-side install rules were found by reading OpenHarmony's `appexecfwk_lite` and `security_appverify` sources (Apache-2.0).
- The games are fan-made tributes and are not affiliated with the original games or their owners: Dino follows Chrome's offline dinosaur game, Flappy is inspired by Flappy Bird, Snake by the classic Nokia game. All their images are drawn by the scripts in this repository.
- `bridge.js` follows the logic of Huawei's Wear Engine lite wearable JS SDK (Apache-2.0), trimmed down.
- [The-jawi](https://github.com/The-jawi) contributed the tolerant HiChain reply parsing, the setup messages after pairing, Keychain storage for pairing keys, watch face confirmation (service 0x27), the unit tests and the IPA build workflow, while getting a Watch Fit 4 Pro to pair.
- [huydung1232007](https://github.com/huydung1232007) ported the HiChain Lite pairing from Gadgetbridge for the GT 2 Pro.
- [MartinCastellano](https://github.com/MartinCastellano) fixed reconnecting when iOS restores a watch that is still connected.
- [samuelf-dev](https://github.com/samuelf-dev) added the Spanish and Catalan translations.
- Thanks to everyone who tried it on their own watch and reported back in the issues: [megger-cgfx](https://github.com/megger-cgfx), [arduinix52](https://github.com/arduinix52), [Sentiax](https://github.com/Sentiax), [miyuaoki0385](https://github.com/miyuaoki0385), [TalhaKarasu](https://github.com/TalhaKarasu), [macixovv](https://github.com/macixovv), [IEBsystems](https://github.com/IEBsystems), [mascotic](https://github.com/mascotic), [htthinh1999](https://github.com/htthinh1999), [MahmoudPayne](https://github.com/MahmoudPayne) and [J0KER-PR1EST](https://github.com/J0KER-PR1EST).

HUAWEI, HarmonyOS and AppGallery are trademarks of Huawei Technologies Co., Ltd. This project is not affiliated with Huawei.

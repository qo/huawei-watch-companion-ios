# Regression tests

Three layers. Each layer catches what the one below cannot.

## 1. Automated (every push, CI)

| Suite | Where | What it covers |
| --- | --- | --- |
| WatchCore + WatchStore | `Packages/WatchCore`, Linux (Docker on Windows: `pwsh tools/swift-test.ps1`) and macOS | Wire format, every parser (Gadgetbridge-derived vectors), the sync engine against a scripted watch, dedup, store, exporters (FIT round trip), redaction, HealthKit mapping, command policy. 290 tests. |
| Real-device fixtures | `Tests/WatchCoreTests/Fixtures`, `RealDeviceFixtureTests`, `SyncEngineTests`, `DictionarySyncTests` | Decrypted bodies captured from a real GT 7 (no identifiers). They pin down what the watch actually sends: "no reading" bitmaps, empty files (size 0, status 0x23281), the late completion reply, the P2P ping reply as kind 3. |
| App parsing | root `Package.swift`, macOS | HuaSideload's HiChain, protocol and watch-face parsing. |
| Unsigned IPA | `.github/workflows/ci.yml`, job `ipa` | The app compiles and packages (reproducible), entitlements and usage strings present. |
| Audit | `tools/ci/audit.sh` | No remote package dependencies, actions pinned by SHA, no analytics SDKs, only allowlisted hosts in sources, no secrets. |

Add a fixture whenever the hardware shows something new: capture with `tools/pc/bridge.py` or `fetch.py`, copy the
decrypted body (never MACs, serials or keys) into a test, and assert exactly what must and must not be produced.

## 2. Hardware regression from the PC (same Swift code)

Needs the watch paired with the PC harness (docs/BUILDING.md, section 10) and Docker running.

```powershell
cd tools\pc
..\..\..\.venv\Scripts\python.exe bridge.py            # full sync, Swift engine + SQLite + exports
..\..\..\.venv\Scripts\python.exe bridge.py            # again: must be incremental, all old rows "unchanged"
..\..\..\.venv\Scripts\python.exe p2pprobe.py 500044 400012 --wait 60   # HRV / skin temperature dictionary
```

Pass: `capabilities: ... services`, every stream either completed or skipped with a reason, `FAILED` only for streams
listed as open in COMPATIBILITY.md, the second run reports no inserted duplicates. Exports in `captures/export/`.

## 3. On the iPhone (manual protocol)

Record each run in the table at the end: date, iOS version, watch firmware, app commit, result, notes. Before each
test: app log cleared (Log tab), watch charged above 50 %.

| # | Test | Steps | Pass when |
| --- | --- | --- | --- |
| 1 | Fresh pairing without Huawei Health | Reset the watch **on the watch** (Settings > System > Reset). Install the app; Watch tab > find the watch > Pair; type the PIN the watch shows. | Watch leaves the setup screen; app shows PAIRED; the Health tab's first sync completes; no Huawei app or account involved. |
| 2 | Existing pairing, no destructive account changes | A watch set up with Huawei Health. Keep "send setup messages" **off**. Pair. | The watch keeps its data, settings and account; no reset prompt on the watch; Huawei Health (if still installed) can reconnect later. |
| 3 | Locked-screen sync | Paired, auto sync on. Lock the iPhone, keep the watch near, wait 3 h, then open the app. | "Last sync" shows a time while the phone was locked; the log has `Sync (connected)` or `Sync (background refresh)`. |
| 4 | Overnight sleep | Wear the watch overnight, phone locked on the nightstand. In the morning open the Health tab. | Last night is listed with stages; Apple Health shows the same night (Core/Deep/REM/Awake); total sleep within a few minutes of the watch's own sleep screen. |
| 5 | 24-hour disconnected backfill | Turn the iPhone's Bluetooth off for 24 h while wearing the watch. Turn it on, open the app. | One sync fetches the whole day: step total for the day equals the watch's, sleep present, no gaps; nothing duplicated. |
| 6 | Bluetooth interruption | While paired: Bluetooth off/on on the iPhone; then walk out of range for 10 min and come back. | Reconnects and re-pairs (no PIN) on its own within a minute of coming back; next sync incremental. |
| 7 | Phone and watch restart | Restart the iPhone (unlock once, don't open the app); restart the watch. | After the restart the app reconnects (record whether iOS relaunched it without opening it); data continues without gaps. |
| 8 | Apple Health permissions, no duplicates | Turn on "Write to Apple Health", allow only some types. Sync twice. Then delete local data in the app and sync again. | Only allowed types are written; step totals in Apple Health don't change between the syncs; no duplicate samples after the re-sync (sync identifiers). |
| 9 | Battery | 24 h connected with auto sync, normal use. | Settings > Battery: app's share of usage noted (target under 5 % per day, mostly background); watch battery drop per day noted against a day without the app. |
| 10 | Offline | Airplane mode with Bluetooth on, for a full day of use. | Pairing, sync, Apple Health, export all work. Settings > Privacy & Security > App Privacy Report lists **no network activity** for the app. |
| 11 | Notifications and calls | After an account-free pairing: iPhone Settings > Bluetooth, connect the watch if listed. Receive a message and a phone call. Also Features > send a test notification. | Record each separately: iPhone notifications on the watch (ANCS, needs the iOS Bluetooth bond), calls ringing on the watch (HFP), app notification from the companion (Huawei protocol). The companion changes none of these paths; the app answers PhoneInfo as Android (HuaSideload behaviour), which may matter for ANCS: note the result. |

### Results

| Date | # | iOS | Watch firmware | App commit | Result | Notes |
| --- | --- | --- | --- | --- | --- | --- |
| | | | | | | |

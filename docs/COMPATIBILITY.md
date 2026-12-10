# Feature compatibility: HUAWEI WATCH GT 7

Evidence levels. A feature is listed only as far as it was actually tested:

| Mark | Meaning |
| --- | --- |
| ✅ hw | Verified on a real GT 7 (model Atum-B39F, firmware **6.1.0.125(SP8C00M00)**), driven from a Windows PC. The PC runs the **same Swift code** the app ships (`Packages/WatchCore`: sync engine, parsers, SQLite store, exporters) through `tools/pc/bridge.py`; only the Bluetooth layer differs (bleak instead of CoreBluetooth). |
| 🧪 unit | Implemented and unit-tested (vectors ported from Gadgetbridge or hand-derived), but no real GT 7 data of this kind has been seen yet. |
| ⏳ iOS | In the iPhone app, compiled by CI, **not yet tested on an iPhone**. |
| ❌ | Not supported, or excluded on purpose. |

Last updated 2026-12-10. HarmonyOS 7 firmware (7.0.0.x) has **not** been tested: the watch runs 6.1.0.125. The
capability negotiation reads what each firmware offers, so streams a newer firmware adds or drops are picked up or
skipped automatically, but no claim is made until it is tested.

## Pairing and connection

| Feature | Status | Notes |
| --- | --- | --- |
| BLE channel (service FE86, FE01/FE02) | ✅ hw | GT 7 also exposes FE05/FE06; LinkParams: protocol 2, slice 1022, auth v1, support type 4 (HiChain), AES-GCM. |
| Account-free first pairing (HiChain + PIN, no Huawei account) | ✅ hw (PC) · ⏳ iOS | Brand-new watch left its setup screen and showed the watch face. Setup: time, agreements, empty account, device status. |
| Reconnect with the saved key (HiChain bind, no PIN) | ✅ hw | Many reconnects. iPhone: key in the Keychain (this device only, after first unlock). |
| Capability negotiation | ✅ hw | 28 services with commands, 172 of 320 expand-capability bits, SettingRelated (TruSleep/RRI/GPS via 0x2C). Streams the watch doesn't list are skipped, not failed. |
| Factory reset never sent | ✅ | Refused in the packet writer of the app and of the PC harness (`WatchCommandPolicy`, unit-tested). Never present in any capture. |
| Firmware update (OTA) | ❌ by design | Service 0x09 is refused. Firmware is never modified. |
| Watch first set up with Huawei Health (existing pairing) | ⏳ iOS | Not tested: this watch was set up account-free. The app sends no account or setup messages on reconnect; the setup messages stay off unless turned on. |
| Huawei cloud relays (0x37 httpProxy, WeChat device registration) | ✅ hw | Never answered or forwarded (same as Gadgetbridge). Bursts seen at connection time only, not continuous. |

## Health data

| Metric | Source on the watch | Status | Apple Health |
| --- | --- | --- | --- |
| Steps, distance, active energy | FitnessData 0x07 per-minute motion | ✅ hw (real readings, dedup across re-syncs) | Steps, Walking + Running Distance, Active Energy |
| Blood oxygen (SpO2) | Motion stream | ✅ hw (one real reading, 97 %) | Oxygen Saturation |
| Heart rate, resting heart rate | Motion stream | 🧪 unit (no HR in the captures yet: continuous HR was likely off) | Heart Rate, Resting Heart Rate |
| Sleep (light/deep segments) | FitnessData 0x07/0x0C-0D | ✅ hw for the protocol (awake time correctly produces no sleep) · 🧪 for real nights | Sleep (Core, Deep) |
| Sleep stages, TruSleep (light/deep/REM/awake, score) | File download 0x2C, sequence file, dictionary 700013 | ✅ hw for the protocol ("no file yet" handled) · 🧪 parsing: needs a worn night | Sleep stages; score local only |
| Stress | RRI file over 0x2C (watch-computed score) | ✅ hw for the protocol · 🧪 parsing | Local only (no HealthKit type) |
| HRV (RMSSD), skin temperature | P2P data dictionary (0x34) | ⚠️ hw: the watch acknowledges the request (0xCF) but returned no data yet; re-test after a night of wear | Local only (HealthKit HRV is SDNN; wrist skin temperature is not body temperature) |
| Workouts: summary, HR samples | Workout service 0x17 | ✅ hw for the count request (0 workouts so far) · 🧪 records | Workouts with heart rate |
| GPS routes | File download 0x2C, `<n>_gps.bin` | 🧪 unit | Workout routes |
| VO2 max | Workout totals (maxMET) | 🧪 unit; the conversion (16.16 fixed point × 3.5) is inferred from Gadgetbridge, not verified | VO2 Max |
| Altitude | Data dictionary 200003 | 🧪 unit (not requested by default) | Local only |
| Body temperature, respiratory rate, floors | — | ❌ no GT 7 source found | Never written |

Rules that apply to every row: nothing is estimated or filled in (a value the watch did not send has no record),
original timestamps are kept, and each record has a deterministic sync ID, so re-syncs and re-exports never duplicate.

## Storage, export, sync

| Feature | Status | Notes |
| --- | --- | --- |
| SQLite store, deduplication | ✅ hw | Second sync of the same window: 18 unchanged, 3 new. |
| Historical sync (everything the watch holds) | ✅ hw | First sync asks from 2000-01-01, as Gadgetbridge. |
| Incremental sync | ✅ hw | Per-stream cursors with a 2 h overlap; a failed stream keeps its cursor. |
| JSON, CSV export | ✅ hw | Produced from real data by `watchsync`. |
| GPX, FIT export | 🧪 unit | FIT checked by an independent decoder (both CRCs). No real workout yet. |
| Apple Health writing | ⏳ iOS | Needs the HealthKit entitlement at signing; with a free Apple ID this is unverified (see INSTALL.md). |
| Local-network export (encrypted) | ⏳ iOS | Off by default; `tools/pc/lan_pull.py`. |
| Background: Bluetooth reconnection, background refresh, locked-phone sync | ⏳ iOS | See TESTING.md. Advertising after a disconnect: once, right after the very first pairing, the watch stopped advertising until restarted; after later disconnects it kept advertising continuously (passive scan from 16 to 31 minutes after the disconnect: seen every minute), so a pending iOS connection can complete. |
| Notifications, calls | ⏳ iOS | iPhone notifications reach the watch through Apple's ANCS and calls through the iOS Bluetooth connection (HFP); both are system-level, not app code, and need the watch connected in iOS Settings > Bluetooth. App-sent notifications (Huawei protocol) are HuaSideload's, unchanged. Not yet tested after an account-free setup (TESTING.md #11). |
| No network use | ✅ source audit (CI) · ⏳ iOS runtime | Check on the iPhone with Settings > Privacy & Security > App Privacy Report. |

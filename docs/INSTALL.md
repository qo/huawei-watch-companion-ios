# Installing the iPhone app

The release IPA is **unsigned**. It is not an App Store app, and no one can install it as-is. You sign it with your
own Apple ID and install it on your iPhone from a Windows PC. Nothing is signed for you, and no Apple ID or certificate
is stored in the project.

Developers who build from source: see [BUILDING.md](BUILDING.md).

## What you need

- An iPhone on iOS 17 or later, and a USB cable.
- A Windows PC with **Apple Devices** (Microsoft Store) or iTunes, so the PC can talk to the iPhone.
- A free Apple ID (the one you use for iCloud is fine).
- [Sideloadly](https://sideloadly.io) or [AltStore](https://altstore.io) for signing and installing.
- The IPA from the project's Releases page, and its `.sha256` file.

## 1. Check the download

In PowerShell, in the folder with the files:

```powershell
(Get-FileHash .\HuaSideload-<version>.ipa -Algorithm SHA256).Hash
Get-Content .\HuaSideload-<version>.ipa.sha256
```

The two hashes must match (letter case does not matter). The release notes list the same SHA-256.

## 2. Turn on Developer Mode (iOS 16 and later)

On the iPhone: **Settings > Privacy & Security**, scroll to the bottom, and turn on **Developer Mode**. Restart the
iPhone and confirm. If you do not see the setting, connect the iPhone to the PC and open the project's
`tools/windows/device-info.ps1` (developers only), or ask in the project's issues.

## 3. Sign and install

1. Connect the iPhone by USB, unlock it, and tap **Trust** if asked.
2. Start Sideloadly (or AltStore). Drag the unsigned `.ipa` in.
3. Enter your Apple ID and password, and complete any two-factor prompt.
4. Start. The app is re-signed and installed on the iPhone.
5. On the iPhone: **Settings > General > VPN & Device Management**, open your Apple ID's developer app, and tap
   **Trust**.

Use a bundle ID that is unique to you if Apple refuses the default one. Sideloadly can change it before signing.

## 4. Limits of a free Apple ID

These come from Apple's "Enable a personal team in Xcode" page:

- **7 days.** The signature and provisioning profile expire 7 days after signing. The app stops opening after that.
  Sign and install again. AltStore can refresh apps over Wi-Fi while AltServer runs on the PC; with Sideloadly you
  sign again by hand (refresh behaviour not verified for every version).
- **Up to 3 apps per iPhone** installed this way, and up to 3 devices in total for the account.
- **Up to 10 App IDs** registered to the account. Each expires after 7 days.

Whether re-signing keeps the app's data on the iPhone was not verified for this app. Back up your data before you
reinstall, and check the expiry if the app stops starting.

## 5. Health data (HealthKit): unverified for free accounts

The app can write the watch's health data to Apple Health (it never reads from it). That needs the HealthKit entitlement
(`com.apple.developer.healthkit`) in the signed app. Apple's capabilities table lists HealthKit among the features
available to a free personal team, but developer forum threads report problems (for example, the 7-day expiry and
bundle-ID ownership). **We have not verified that HealthKit works with a free Apple ID.** After installing, open the
app's Health tab and turn on "Write to Apple Health". If iOS shows no permission sheet or the write fails, the free
account is the likely cause. Everything else keeps working without HealthKit: the sync, the local database, the
JSON/CSV/GPX/FIT exports and the local-network export. A paid developer account is the other way (see BUILDING.md,
section 11, for developers).

## 6. Trust and privacy

- The project's CI checks that the app sources contain no analytics or crash-reporting SDKs, and that the only web
  addresses in them are documentation links (`tools/ci/audit.sh telemetry`). That is a source check, not a runtime
  network audit.
- Logs are redacted in the app. The developer tools in the repository also mask device identifiers in the output they print.

## 7. Updating

Download the new release, verify its hash, and sign and install it the same way. Your data stays in the app; if the
bundle ID changes, the app is a new app and starts empty.

## 8. Troubleshooting

| Problem | What to do |
| --- | --- |
| "Unable to install" / "Developer Mode disabled" | Turn Developer Mode on (step 2) and restart the iPhone. |
| "Untrusted Developer" when opening the app | Settings > General > VPN & Device Management > trust the profile. |
| Signing error about App IDs or the account's limit | Free accounts allow 10 App IDs, 3 apps per device. Remove an unused sideloaded app or wait for the 7-day expiry. Exact message wording varies by tool. |
| App stopped opening after a week | Expected for a free account. Sign and install again. |
| Health screen empty | See section 5. |

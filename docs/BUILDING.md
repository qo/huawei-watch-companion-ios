# Building and testing on Windows

This project is developed on Windows. There is no Mac: iOS builds run on GitHub Actions macOS runners, and you sign the
resulting IPA on Windows with your own (free) Apple ID. This guide covers the whole loop: clone, test the core in
Docker, push and let CI build the IPA, download and verify it, sign and install it, read the iPhone log, and use the
PC protocol harness.

For end users installing a release, see [INSTALL.md](INSTALL.md).

## 1. Prerequisites

| Tool | Why | Check |
| --- | --- | --- |
| Git for Windows | clone, push | `git --version` |
| PowerShell 7 (`pwsh`) | all `tools/*.ps1` scripts | `pwsh -v` |
| GitHub CLI (`gh`), logged in | download CI artifacts | `gh auth status` |
| Docker Desktop | Linux Swift toolchain for `Packages/WatchCore` | `docker info` |
| Python 3.12 or newer | pymobiledevice3 and the PC harness | `py -3 --version` |
| Apple Devices app (Microsoft Store) or iTunes | USB driver that lets Windows talk to the iPhone | iPhone appears in Apple Devices |
| Sideloadly (or AltStore) | signs the IPA with your Apple ID and installs it | launches |

`gh` needs to point at this repository. If `gh run list` complains about the wrong repository, run
`gh repo set-default <owner>/<repo>` once in the clone.

## 2. Clone and set up Python

```powershell
git clone https://github.com/<owner>/<repo>.git
cd <repo>
py -3 -m venv .venv
.venv\Scripts\python -m pip install -r tools\windows\requirements.txt   # pymobiledevice3 (iPhone tooling)
.venv\Scripts\python -m pip install -r tools\pc\requirements.txt        # bleak, cryptography (protocol harness)
```

`.venv/` is git-ignored. The Windows scripts find `pymobiledevice3` in `.venv` automatically, or in `$env:PYMOBILEDEVICE3`.

## 3. Test the core in Docker

The platform-neutral core (`Packages/WatchCore`: wire format, parsers, exporters, SQLite store) runs its tests in a
Linux Swift container. The image is built once from `tools/docker/swift-linux.Dockerfile` (pinned to `swift:6.2-noble`).

```powershell
$env:WATCHCORE_BUILD_VOLUME = 'watchcore-build'     # named volume for build products; use another name per worktree
pwsh -NoProfile -File tools/swift-test.ps1
pwsh -NoProfile -File tools/swift-test.ps1 --filter Sleep   # extra arguments go to swift test
```

The same tests also run on macOS in CI (`core-macos`), and the Linux run is `core-linux`.

## 4. Push, and CI builds the IPA

```powershell
git push origin <branch>
```

`.github/workflows/ci.yml` runs on every push and pull request:

| Job | Runner | What it proves |
| --- | --- | --- |
| `core-linux` | Ubuntu, `swift:6.2-noble` | WatchCore tests on Linux |
| `core-macos` | macOS 26, Xcode 26.6 | WatchCore tests and the root parsing tests on Apple's toolchain |
| `ipa` | macOS 26, Xcode 26.6 | unsigned Release IPA, reproducible packaging, artifact `companion-unsigned-ipa` |
| `audit` | Ubuntu | zero third-party Swift packages, all actions pinned by SHA, shellcheck, actionlint, pip-audit, gitleaks, no telemetry SDKs, network hosts allowlisted |

Watch a run from the terminal with `gh run watch`, or in the Actions tab.

## 5. Download and verify the IPA

```powershell
pwsh -NoProfile -File tools/windows/get-ipa.ps1            # latest successful ci.yml run on the current branch
```

This downloads `companion-unsigned-ipa` into `build/ipa/<run-id>/`, checks the IPA's SHA-256 against the `.sha256` the
build wrote, and prints the path. It warns if that run built a different commit from your HEAD. A hash mismatch is
an error: do not install that file.

For a bundle ID of your own (free Apple IDs need a unique one), run the **Build unsigned IPA** workflow by hand from
the Actions tab and pass `bundle_id`. It publishes `HuaSideload-unsigned-ipa` in the same way.

## 6. Sign and install with your own Apple ID (free account)

The CI IPA is unsigned by design, so nothing secret lives in the repository. Sign it on Windows:

1. Start Sideloadly (or AltStore). Connect the iPhone by USB and unlock it. Tap **Trust** if asked.
2. Drag the unsigned `.ipa` into Sideloadly. Enter your Apple ID. If the bundle ID is already taken on Apple's side,
   change it in Sideloadly's options before starting (the exact option name may vary by version; not verified here).
3. Sideloadly re-signs the app with a 7-day free profile and installs it.
4. On the iPhone: **Settings > General > VPN & Device Management**, trust your developer profile.

Limits of a free Apple ID, from Apple's "Enable a personal team in Xcode" page: up to 10 App IDs and 3 devices, each
expiring after 7 days; up to 3 apps per device; provisioning profiles expire after 7 days. So the app must be re-signed
and reinstalled weekly. Whether HealthKit is available to a free personal team is **not verified**; see INSTALL.md.

## 7. Developer Mode

iOS 16 and later need Developer Mode to install sideloaded apps:

```powershell
pwsh -NoProfile -File tools/windows/device-info.ps1
```

This reads the iOS version and Developer Mode state (read-only, nothing changes on the phone). If it is off, the
script explains how to turn it on: Settings > Privacy & Security > Developer Mode, restart, confirm. If the toggle is
missing, run `.venv\Scripts\pymobiledevice3 amfi reveal-developer-mode` with the phone unlocked.

## 8. Installing a signed IPA from the command line

`tools/windows/install-ipa.ps1` installs an IPA that is **already signed**, via pymobiledevice3. It refuses unsigned
IPAs (no `embedded.mobileprovision` or code signature):

```powershell
pwsh -NoProfile -File tools/windows/install-ipa.ps1 -Ipa build\signed\HuaSideload-signed.ipa -WhatIf   # check only
pwsh -NoProfile -File tools/windows/install-ipa.ps1 -Ipa build\signed\HuaSideload-signed.ipa
```

Sideloadly installs by itself, so you only need this script for an IPA signed by another tool, such as the optional
`signed-ipa.yml` workflow (section 11).

## 9. Reading the iPhone's log

```powershell
pwsh -NoProfile -File tools/windows/device-log.ps1                     # the app's process, live
pwsh -NoProfile -File tools/windows/device-log.ps1 -Match watch,error  # lines containing both words
```

The script streams `pymobiledevice3 syslog live --process-name HuaSideload`. It masks MAC-like addresses and
UDIDs in the output and writes nothing to disk. Redaction of personal data is done in the app; the masking here is a
second layer for logs you might paste somewhere.

## 10. PC protocol harness

`tools/pc/` (Python, bleak and cryptography, pinned in `tools/pc/requirements.txt`) talks to the watch over Bluetooth
from the PC for protocol work. Run its scripts with the venv interpreter: `.venv\Scripts\python tools\pc\scan.py`.
Windows needs a Bluetooth LE adapter and driver. Do not commit captures, pairing data or keys.

## 11. Optional: signed IPA on a paid Apple Developer account

Only if you have a paid Apple Developer Program membership. Free-account users do not need this.
[`.github/workflows/signed-ipa.yml`](../.github/workflows/signed-ipa.yml) is manual (`workflow_dispatch`) and runs in the
`apple-signing` environment. Set these secrets there: `APPLE_P12_BASE64`, `APPLE_P12_PASSWORD`,
`APPLE_PROFILE_BASE64`, `APPLE_SIGNING_IDENTITY`. The workflow imports them into a temporary keychain, signs with the
entitlements from `HuaSideload/*.entitlements`, uploads `companion-signed-ipa`, and deletes the keychain. It never
echoes the secrets. Create the base64 values locally (`[Convert]::ToBase64String([IO.File]::ReadAllBytes('file'))`)
and never paste them into an issue or log.

## 12. Reproducible IPA

`tools/ci/package-ipa.sh` makes the unsigned IPA byte-identical for identical inputs:

- `SOURCE_DATE_EPOCH` is the time of the last commit; every file and directory mtime is set to it.
- `TZ=UTC`, so zip timestamps do not depend on the runner.
- Modes are fixed (755 for directories and executables, 644 for other files); zip entries are sorted with `LC_ALL=C`;
  zip is run with `-X -D` (no extra attributes, no directory entries).
- The Xcode build uses `-fdebug-prefix-map` and `-debug-prefix-map` so the runner's source path is not compiled in.
  `build-unsigned.sh` passes both; `package-ipa.sh` lists remaining path strings in `path-leaks.txt`.
- CI packages the same app twice and fails if the hashes differ.
- Every IPA ships with `.sha256`, `version.txt`, `info-plist.txt`, `entitlements.txt`, `build-metadata.txt`
  (commit, Xcode version, runner image, executable hash) and `path-leaks.txt`.

**Limits, stated plainly:** Apple's toolchain is not guaranteed to produce bit-identical Mach-O output across Xcode
versions, or across different hosts. The build is pinned to Xcode 26.6 (`XCODE_VERSION` in `ci.yml`) and XcodeGen
2.49.0 (SHA-256 checked). Two builds from the same commit and Xcode are expected to match, but this is not yet
verified on a macOS runner: the first CI run, and its repeat-packaging check, are the evidence. A different Xcode or
runner image may change the hash. `build-metadata.txt` records the Xcode version with each IPA. The
`-debug-prefix-map` / `-fdebug-prefix-map` flags are also unverified on macOS; `path-leaks.txt` shows whether they worked.

## 13. What CI enforces

- `tools/ci/audit.sh deps`: no `Package.resolved` pins and no remote `.package(url:)` in `Package.swift` or `project.yml`.
- `tools/ci/audit.sh pins`: every `uses:` is a full commit SHA; Docker images must use a digest.
- `tools/ci/audit.sh telemetry`: no Firebase, Crashlytics, Sentry, Amplitude, Mixpanel, AppCenter, Segment, Datadog,
  Bugsnag, Flurry, GoogleAnalytics, AppsFlyer, Adjust, Branch, Heap, Instabug, Raygun in the sources, and every
  `https://` host in the Swift sources is listed in `tools/ci/allowed-hosts.txt`.
- pip-audit on both requirements files; gitleaks on the full history; shellcheck on `tools/ci/*.sh`; actionlint on the
  workflows.

Run the first three locally with `bash tools/ci/audit.sh deps` (and `pins`, `telemetry`) from Git Bash.

## 14. Working on the project

- `Config/local.env` (from `Config/local.env.example`) sets your bundle ID and team for local Xcode builds.
  The CI never uses it.
- `project.yml` is the source of truth for the Xcode project; `./generate.sh` regenerates `HuaSideload.xcodeproj`.
  That script needs macOS, so Windows only edits the YAML, and CI generates the project.
- Keep secrets out of the tree: `signing/`, `Config/local.env`, `*.p12`, `*.p7b`, `*.cer`, `password.txt` are ignored.
  gitleaks runs on every push.

# Notices

This fork is licensed under the GNU Affero General Public License v3.0 (see LICENSE), like the projects it builds on.

- **HuaSideload** (huawei-watch-sideload-ios), Copyright (C) its contributors, AGPL-3.0:
  https://github.com/burak4arslan/huawei-watch-sideload-ios. The iOS app, Bluetooth transport, HiChain pairing
  and watch-app/face features come from it.
- **Gadgetbridge**, Copyright (C) Gadgetbridge contributors, AGPL-3.0: https://codeberg.org/Freeyourgadget/Gadgetbridge.
  The Huawei health protocol and parsers in `Packages/WatchCore/Sources/WatchCore/Huawei` are ports of its Java/Kotlin
  code (each file names the source it ports). Deliberate differences, all to avoid inventing data, are documented in
  the file headers.

If you distribute this app, or a modified version, you must offer its complete corresponding source under the same
license. The local-network export (`LocalNetworkSync`) serves data, not the program, but if you modify the app and let
others interact with it over a network, AGPL section 13 applies: offer them the source.

Third-party code: none. The Swift packages use only Foundation and the system SQLite; the PC tools use bleak,
pymobiledevice3 and cryptography (see `tools/windows/requirements.txt`).

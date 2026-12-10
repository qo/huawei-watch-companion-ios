// swift-tools-version:5.9
// WatchCore: platform-neutral health-data core of the companion app (Foundation only, no Apple-only frameworks),
// so it builds and tests on macOS, iOS and Linux (Docker on Windows). No third-party dependencies, by policy.
//
//   WatchCore   wire TLV, normalized records, Huawei health parsers (ported from Gadgetbridge, AGPL-3.0),
//               exporters (JSON, CSV, GPX, FIT), log redaction
//   WatchStore  SQLite persistence (system libsqlite3) with deduplication by sync identifier
import PackageDescription

let package = Package(
    name: "WatchCore",
    platforms: [.macOS(.v13), .iOS(.v17)],
    products: [
        .library(name: "WatchCore", targets: ["WatchCore"]),
        .library(name: "WatchStore", targets: ["WatchStore"]),
    ],
    targets: [
        .target(name: "WatchCore", path: "Sources/WatchCore"),
        .systemLibrary(name: "CSQLite", path: "Sources/CSQLite"),
        .target(name: "WatchStore", dependencies: ["WatchCore", "CSQLite"], path: "Sources/WatchStore"),
        // PC test runner: the same engine against a real watch, BLE handled by tools/pc/bridge.py (not shipped)
        .executableTarget(name: "watchsync", dependencies: ["WatchCore", "WatchStore"], path: "Sources/watchsync"),
        .testTarget(name: "WatchCoreTests", dependencies: ["WatchCore"], path: "Tests/WatchCoreTests",
                    resources: [.copy("Fixtures")]),
        .testTarget(name: "WatchStoreTests", dependencies: ["WatchStore"], path: "Tests/WatchStoreTests"),
    ]
)

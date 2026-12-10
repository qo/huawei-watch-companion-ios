import Foundation
import WatchCore
import XCTest
@testable import WatchStore

final class WatchStoreTests: XCTestCase {
    static let base: Int64 = 1_700_000_000_000
    static let fixedNow = Date(timeIntervalSince1970: 1_700_000_100)

    let device = DeviceRef(model: "HUAWEI WATCH GT 7", firmware: "6.1.0.125", deviceKey: "0123456789abcdef")
    let otherDevice = DeviceRef(model: "HUAWEI WATCH GT 7", firmware: "6.1.0.125", deviceKey: "fedcba9876543210")
    var paths: [String] = []

    override func tearDown() {
        for path in paths {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(atPath: path + suffix)
            }
        }
        super.tearDown()
    }

    func newPath() -> String {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("watchstore-\(UUID().uuidString).sqlite").path
        paths.append(path)
        return path
    }

    func open(_ path: String) throws -> WatchStore {
        try WatchStore(path: path, clock: { Self.fixedNow })
    }

    static func stamp(_ offsetMs: Int64) -> Date { Date(timeIntervalSince1970: Double(base + offsetMs) / 1000) }
    func at(_ offsetMs: Int64) -> Date { Self.stamp(offsetMs) }

    /// Heart rate, steps, an unsupported HealthKit metric (stress), one sleep session, one workout with a route.
    func makeBatch(heartRate: Double = 60) -> SyncBatch {
        var batch = SyncBatch(device: device)
        batch.samples = [
            HealthSample(kind: .heartRate, start: at(0), value: heartRate, origin: "fitness.motion", device: device),
            HealthSample(kind: .steps, start: at(1000), end: at(60_000), value: 42, origin: "fitness.motion", device: device),
            HealthSample(kind: .stress, start: at(2000), value: 33, origin: "file.stress", device: device),
        ]
        batch.sleep = [
            SleepSession(start: at(0), end: at(3_600_000),
                         segments: [SleepSegment(stage: .light, start: at(0), end: at(1_800_000)),
                                    SleepSegment(stage: .deep, start: at(1_800_000), end: at(3_600_000))],
                         score: 80, origin: "file.sleep_state", device: device),
        ]
        batch.workouts = [workout(altitude: 12)]
        return batch
    }

    func workout(altitude: Double, speed: Double? = nil) -> WorkoutRecord {
        WorkoutRecord(
            watchWorkoutId: 4, huaweiSportType: 1, activity: .running, start: at(5000), end: at(605_000),
            activeDuration: 540, distanceMeters: 1500.25, activeEnergyKcal: 85, steps: 1800,
            averageHeartRate: 130, maxHeartRate: 155, totalAscentMeters: 13,
            samples: [HealthSample(kind: .heartRate, start: at(5000), value: 130, origin: "fitness.motion", device: device)],
            route: [RoutePoint(time: at(5000), latitude: 37.7749, longitude: -122.4194, altitude: altitude, speed: speed,
                               horizontalAccuracy: 4.5)],
            origin: "p2p.workout", device: device)
    }

    // MARK: - Schema

    func testSchemaCreatedAndMigrationIsIdempotent() async throws {
        let path = newPath()
        var store: WatchStore? = try open(path)
        let version = try await store!.schemaVersion()
        XCTAssertEqual(version, WatchStoreVersion.schema)
        _ = try await store!.upsert(makeBatch())
        store = nil

        // Reopening runs the migration check again: nothing is re-created and the data is still there.
        let reopened = try open(path)
        let versionAgain = try await reopened.schemaVersion()
        XCTAssertEqual(versionAgain, WatchStoreVersion.schema)
        let counts = try await reopened.sampleCounts()
        XCTAssertEqual(counts[.heartRate], 1)
    }

    func testInMemoryStoreWorks() async throws {
        let store = try open(":memory:")
        let result = try await store.upsert(makeBatch())
        XCTAssertEqual(result.totals.inserted, 5)   // 3 samples + 1 sleep + 1 workout
    }

    // MARK: - Upsert

    func testUpsertInsertsThenReportsUnchangedForSameBatch() async throws {
        let store = try open(newPath())
        let first = try await store.upsert(makeBatch())
        XCTAssertEqual(first.samples, UpsertCounts(inserted: 3, updated: 0, unchanged: 0))
        XCTAssertEqual(first.sleep, UpsertCounts(inserted: 1, updated: 0, unchanged: 0))
        XCTAssertEqual(first.workouts, UpsertCounts(inserted: 1, updated: 0, unchanged: 0))

        let second = try await store.upsert(makeBatch())
        XCTAssertEqual(second.totals.inserted, 0, "re-syncing the same measurements never duplicates")
        XCTAssertEqual(second.totals.updated, 0)
        XCTAssertEqual(second.totals.unchanged, 5)

        let counts = try await store.sampleCounts()
        XCTAssertEqual(counts.values.reduce(0, +), 3)
    }

    func testChangedValueUpdatesAndKeepsOneRow() async throws {
        let store = try open(newPath())
        _ = try await store.upsert(makeBatch(heartRate: 60))
        let result = try await store.upsert(makeBatch(heartRate: 61))
        XCTAssertEqual(result.samples, UpsertCounts(inserted: 0, updated: 1, unchanged: 2))
        let hr = try await store.samples(kind: .heartRate, from: at(0), to: at(1))
        XCTAssertEqual(hr.count, 1)
        XCTAssertEqual(hr.first?.value, 61)
    }

    func testChangedOriginUpdates() async throws {
        let store = try open(newPath())
        _ = try await store.upsert(makeBatch())
        var batch = makeBatch()
        batch.samples[1] = HealthSample(kind: .steps, start: at(1000), end: at(60_000), value: 42,
                                        origin: "fitness.motion.v2", device: device)
        let result = try await store.upsert(batch)
        XCTAssertEqual(result.samples.updated, 1)
        let steps = try await store.samples(kind: .steps, from: at(0), to: at(2000))
        XCTAssertEqual(steps.first?.origin, "fitness.motion.v2")
    }

    func testChangedSleepSegmentsReplaceChildRows() async throws {
        let store = try open(newPath())
        _ = try await store.upsert(makeBatch())
        var batch = makeBatch()
        batch.sleep[0].segments.append(SleepSegment(stage: .awake, start: at(3_600_000), end: at(3_700_000)))
        let result = try await store.upsert(batch)
        XCTAssertEqual(result.sleep, UpsertCounts(inserted: 0, updated: 1, unchanged: 0))
        let sessions = try await store.sleep(from: at(0), to: at(1))
        XCTAssertEqual(sessions.first?.segments.map(\.stage), [.light, .deep, .awake], "segments are replaced, not appended")
    }

    func testChangedWorkoutRouteIsReplaced() async throws {
        let store = try open(newPath())
        _ = try await store.upsert(makeBatch())
        var batch = makeBatch()
        batch.workouts = [workout(altitude: 99, speed: 2.5)]
        let result = try await store.upsert(batch)
        XCTAssertEqual(result.workouts.updated, 1)
        let stored = try await store.workouts(from: at(0), to: at(10_000))
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(stored.first?.route, batch.workouts[0].route)
    }

    func testSameMeasurementFromTwoDevicesIsTwoRecords() async throws {
        let store = try open(newPath())
        var a = SyncBatch(device: device)
        a.samples = [HealthSample(kind: .heartRate, start: at(0), value: 60, origin: "o", device: device)]
        var b = SyncBatch(device: otherDevice)
        b.samples = [HealthSample(kind: .heartRate, start: at(0), value: 60, origin: "o", device: otherDevice)]
        _ = try await store.upsert(a)
        let result = try await store.upsert(b)
        XCTAssertEqual(result.samples.inserted, 1)
        let rows = try await store.samples(kind: .heartRate, from: at(0), to: at(1))
        XCTAssertEqual(rows.count, 2)
        let keys = Set(try await store.devices().map(\.deviceKey))
        XCTAssertEqual(keys, [device.deviceKey, otherDevice.deviceKey])
    }

    func testInvalidRecordRollsBackWholeBatch() async throws {
        let store = try open(newPath())
        var batch = makeBatch()
        batch.samples.append(HealthSample(kind: .heartRate, start: at(9000), value: .nan, origin: "bad", device: device))
        do {
            _ = try await store.upsert(batch)
            XCTFail("a NaN value must be rejected")
        } catch StoreError.invalidRecord {
            // expected
        }
        let counts = try await store.sampleCounts()
        XCTAssertTrue(counts.isEmpty, "nothing from the failed batch is kept")
        let devices = try await store.devices()
        XCTAssertTrue(devices.isEmpty)
    }

    func testConcurrentUpsertsAreSerialized() async throws {
        let store = try open(newPath())
        let key = device
        let total = try await withThrowingTaskGroup(of: Int.self) { group -> Int in
            for i in 0..<20 {
                group.addTask {
                    var batch = SyncBatch(device: key)
                    batch.samples = [
                        HealthSample(kind: .heartRate, start: Self.stamp(Int64(i) * 10_000), value: 60, origin: "o", device: key),
                        HealthSample(kind: .steps, start: Self.stamp(Int64(i) * 10_000 + 1), value: 1, origin: "o", device: key),
                    ]
                    return try await store.upsert(batch).totals.inserted
                }
            }
            var sum = 0
            for try await inserted in group { sum += inserted }
            return sum
        }
        XCTAssertEqual(total, 40)
        let counts = try await store.sampleCounts()
        XCTAssertEqual(counts[.heartRate], 20)
    }

    // MARK: - Reads

    func testRoundTripReturnsEquivalentRecords() async throws {
        let store = try open(newPath())
        let batch = makeBatch()
        _ = try await store.upsert(batch)
        let hr = try await store.samples(kind: .heartRate, from: at(0), to: at(1000))
        XCTAssertEqual(hr, [batch.samples[0]])
        let sleep = try await store.sleep(from: at(0), to: at(1))
        XCTAssertEqual(sleep, batch.sleep)
        let workouts = try await store.workouts(from: at(0), to: at(10_000))
        XCTAssertEqual(workouts, batch.workouts)
    }

    func testRangesUseStartTimeHalfOpen() async throws {
        let store = try open(newPath())
        _ = try await store.upsert(makeBatch())
        let inclusive = try await store.samples(kind: .steps, from: at(1000), to: at(1001))
        XCTAssertEqual(inclusive.count, 1, "from is inclusive")
        let excluded = try await store.samples(kind: .steps, from: at(0), to: at(1000))
        XCTAssertTrue(excluded.isEmpty, "to is exclusive")
    }

    func testLatestPerKindAndCounts() async throws {
        let store = try open(newPath())
        var batch = makeBatch()
        batch.samples.append(HealthSample(kind: .heartRate, start: at(60_000), value: 72, origin: "o", device: device))
        _ = try await store.upsert(batch)
        let latest = try await store.latest(kind: .heartRate)
        XCTAssertEqual(latest?.value, 72)
        let altitude = try await store.latest(kind: .altitude)
        XCTAssertNil(altitude)
        let perKind = try await store.latestPerKind()
        XCTAssertEqual(Set(perKind.keys), [.heartRate, .steps, .stress])
        let counts = try await store.sampleCounts()
        XCTAssertEqual(counts, [.heartRate: 2, .steps: 1, .stress: 1])
    }

    func testUnsupportedHealthKitMetricsAreQueryableByKind() async throws {
        let store = try open(newPath())
        _ = try await store.upsert(makeBatch())
        let stress = try await store.samples(kind: .stress, from: at(0), to: at(10_000))
        XCTAssertEqual(stress.map(\.value), [33])
        XCTAssertEqual(stress.first?.origin, "file.stress")
    }

    // MARK: - Cursors and metadata

    func testCursorPersistsAcrossReopen() async throws {
        let path = newPath()
        var store: WatchStore? = try open(path)
        let before = try await store!.cursor(for: .motion)
        XCTAssertNil(before)
        try await store!.setCursor(SyncCursor(stream: .motion, lastEnd: at(123_456), lastWatchId: nil))
        try await store!.setCursor(SyncCursor(stream: .workouts, lastEnd: at(999), lastWatchId: 17))
        try await store!.setCursor(SyncCursor(stream: .motion, lastEnd: at(200_000), lastWatchId: 3))
        store = nil

        let reopened = try open(path)
        let motion = try await reopened.cursor(for: .motion)
        XCTAssertEqual(motion, SyncCursor(stream: .motion, lastEnd: at(200_000), lastWatchId: 3), "latest write wins")
        let workouts = try await reopened.cursor(for: .workouts)
        XCTAssertEqual(workouts?.lastWatchId, 17)
        let legacy = try await reopened.cursor(for: .sleepLegacy)
        XCTAssertNil(legacy)
    }

    func testMetaPersistsAcrossReopen() async throws {
        let path = newPath()
        var store: WatchStore? = try open(path)
        try await store!.setMeta("lastSyncMs", "1700000100000")
        try await store!.setMeta("lastSyncMs", "1700000200000")
        store = nil
        let reopened = try open(path)
        let value = try await reopened.meta("lastSyncMs")
        XCTAssertEqual(value, "1700000200000")
        let missing = try await reopened.meta("missing")
        XCTAssertNil(missing)
    }

    func testRecordsPersistAcrossReopen() async throws {
        let path = newPath()
        var store: WatchStore? = try open(path)
        _ = try await store!.upsert(makeBatch())
        store = nil
        let reopened = try open(path)
        let workouts = try await reopened.workouts(from: at(0), to: at(10_000))
        XCTAssertEqual(workouts.count, 1)
        let counts = try await reopened.sampleCounts()
        XCTAssertEqual(counts.values.reduce(0, +), 3)
    }

    // MARK: - HealthKit export bookkeeping

    func testUnexportedSamplesLifecycle() async throws {
        let store = try open(newPath())
        _ = try await store.upsert(makeBatch())

        let all = try await store.unexportedSamples(kinds: [.heartRate, .steps, .stress])
        XCTAssertEqual(all.count, 3)
        let none = try await store.unexportedSamples(kinds: [.steps], limit: 0)
        XCTAssertTrue(none.isEmpty)
        let noKinds = try await store.unexportedSamples(kinds: [])
        XCTAssertTrue(noKinds.isEmpty)

        let hr = try XCTUnwrap(all.first { $0.kind == .heartRate })
        try await store.markExported([HealthKitExportMark(syncID: hr.syncID, healthKitUUID: "UUID-1")])
        let afterExport = try await store.unexportedSamples(kinds: [.heartRate, .steps, .stress])
        XCTAssertEqual(afterExport.count, 2)
        XCTAssertFalse(afterExport.contains { $0.syncID == hr.syncID })

        let record = try await store.exportRecord(for: hr.syncID)
        XCTAssertEqual(record?.status, .exported)
        XCTAssertEqual(record?.healthKitUUID, "UUID-1")
        XCTAssertEqual(record?.exportedAt, Self.fixedNow)

        let steps = try XCTUnwrap(all.first { $0.kind == .steps })
        try await store.markFailed(syncIDs: [steps.syncID])
        let failed = try await store.exportRecord(for: steps.syncID)
        XCTAssertEqual(failed?.status, .failed)
        XCTAssertNil(failed?.exportedAt)
        let stillPending = try await store.unexportedSamples(kinds: [.steps])
        XCTAssertEqual(stillPending.count, 1, "failed records are still pending")
    }

    func testLimitAndOrderOfUnexportedSamples() async throws {
        let store = try open(newPath())
        var batch = SyncBatch(device: device)
        batch.samples = (0..<5).map { i in
            HealthSample(kind: .heartRate, start: at(Int64(4 - i) * 1000), value: Double(i + 50), origin: "o", device: device)
        }
        _ = try await store.upsert(batch)
        let first = try await store.unexportedSamples(kinds: [.heartRate], limit: 2)
        XCTAssertEqual(first.map(\.start), [at(0), at(1000)], "oldest first")
    }

    func testChangedExportedSampleBecomesStaleAndIsPendingAgain() async throws {
        let store = try open(newPath())
        _ = try await store.upsert(makeBatch(heartRate: 60))
        let latest = try await store.latest(kind: .heartRate)
        let hr = try XCTUnwrap(latest)
        try await store.markExported([HealthKitExportMark(syncID: hr.syncID, healthKitUUID: "UUID-2")])
        let beforeChange = try await store.unexportedSamples(kinds: [.heartRate])
        XCTAssertTrue(beforeChange.isEmpty)

        _ = try await store.upsert(makeBatch(heartRate: 61))
        let status = try await store.exportRecord(for: hr.syncID)?.status
        XCTAssertEqual(status, .stale)
        let pending = try await store.unexportedSamples(kinds: [.heartRate])
        XCTAssertEqual(pending.map(\.value), [61])
    }

    func testUnchangedReUploadDoesNotMakeExportStale() async throws {
        let store = try open(newPath())
        _ = try await store.upsert(makeBatch())
        let latest = try await store.latest(kind: .heartRate)
        let hr = try XCTUnwrap(latest)
        try await store.markExported([HealthKitExportMark(syncID: hr.syncID)])
        _ = try await store.upsert(makeBatch())
        let status = try await store.exportRecord(for: hr.syncID)?.status
        XCTAssertEqual(status, .exported)
    }

    func testExportRecordForUnknownIDIsNil() async throws {
        let store = try open(newPath())
        let record = try await store.exportRecord(for: "missing")
        XCTAssertNil(record)
    }
}

import Foundation
import WatchCore

// SQLite persistence for normalized health records (see Schema.swift for the tables).
//
// Thread-safety: `WatchStore` is an actor. Every call is serialized by the actor and the one SQLite connection is only
// touched inside it, so there is no lock to get wrong. Calls from other tasks are `await`ed. Open one store per database
// file and share it; a second store on the same file is safe (SQLite locks across connections, WAL allows concurrent
// readers) but gives up the serialization guarantee within this process.
//
// Storage: WAL journal, foreign keys on, prepared statements cached per SQL text. Times are stored as integer
// milliseconds since the Unix epoch (UTC). Sub-millisecond precision is not kept, matching the SyncID rounding.
//
// Time-range queries select records by START time: `from <= start < to`.

/// Schema version this build understands.
public enum WatchStoreVersion {
    public static let schema = 1
}

public enum StoreError: Error, Equatable, CustomStringConvertible {
    /// An SQLite call failed. Carries the SQLite result code and message (never record values).
    case sqlite(code: Int32, message: String)
    /// The database was written by a newer build than this one.
    case unsupportedSchema(found: Int, supported: Int)
    /// A record cannot be stored (non-finite value, empty sync ID).
    case invalidRecord(String)
    /// A stored row does not decode (unknown enum name, and so on).
    case corruptRow(String)

    public var description: String {
        switch self {
        case .sqlite(let code, let message): return "sqlite error \(code): \(message)"
        case .unsupportedSchema(let found, let supported): return "database schema \(found) is newer than supported \(supported)"
        case .invalidRecord(let what): return "invalid record: \(what)"
        case .corruptRow(let what): return "corrupt row: \(what)"
        }
    }
}

/// Counts for one record type of an upsert.
public struct UpsertCounts: Equatable, Sendable {
    public var inserted = 0
    public var updated = 0
    public var unchanged = 0

    public var total: Int { inserted + updated + unchanged }

    enum Outcome { case inserted, updated, unchanged }

    mutating func add(_ outcome: Outcome) {
        switch outcome {
        case .inserted: inserted += 1
        case .updated: updated += 1
        case .unchanged: unchanged += 1
        }
    }
}

public struct UpsertResult: Equatable, Sendable {
    public var samples = UpsertCounts()
    public var sleep = UpsertCounts()
    public var workouts = UpsertCounts()

    public var totals: UpsertCounts {
        var t = UpsertCounts()
        t.inserted = samples.inserted + sleep.inserted + workouts.inserted
        t.updated = samples.updated + sleep.updated + workouts.updated
        t.unchanged = samples.unchanged + sleep.unchanged + workouts.unchanged
        return t
    }
}

public enum ExportStatus: String, Sendable, Equatable {
    case exported, failed
    /// The record changed after it was exported; it must be exported again.
    case stale
}

public struct HealthKitExportMark: Sendable, Equatable {
    public var syncID: String
    /// The HealthKit object's UUID when the write returned one
    public var healthKitUUID: String?
    public init(syncID: String, healthKitUUID: String? = nil) {
        self.syncID = syncID
        self.healthKitUUID = healthKitUUID
    }
}

public struct ExportRecord: Sendable, Equatable {
    public var syncID: String
    public var status: ExportStatus
    public var exportedAt: Date?
    public var healthKitUUID: String?
}

public actor WatchStore {
    private let db: SQLiteDatabase
    private let clock: @Sendable () -> Date

    /// Opens (creating if needed) the database at `path` and migrates it to the current schema. `path` is used as-is:
    /// the iOS app supplies the file location (Application Support, with its file protection class).
    /// `:memory:` is accepted for tests.
    public init(path: String, clock: @escaping @Sendable () -> Date = { Date() }) throws {
        self.clock = clock
        let db = try SQLiteDatabase(path: path)
        try db.exec("PRAGMA foreign_keys = ON")
        try db.exec("PRAGMA busy_timeout = 5000")
        _ = try db.query("PRAGMA journal_mode = WAL") { $0.text(0) }
        try db.exec("PRAGMA synchronous = NORMAL")
        try Schema.migrate(db, nowMilliseconds: clock().utcMilliseconds)
        self.db = db
    }

    public func schemaVersion() throws -> Int {
        Int(try db.query("SELECT COALESCE(MAX(version), 0) FROM migrations") { $0.int(0) }.first ?? 0)
    }

    // MARK: - Upsert

    /// Stores one sync batch in a single transaction. A record is identified by its `syncID`: a new ID is an insert, a
    /// known ID with the same content is "unchanged" (nothing written), and a known ID with a changed value or origin
    /// is an update that marks any HealthKit export of that sample as stale. Records with child rows (sleep segments,
    /// workout samples and route) are compared by a content hash and replaced as a whole when they change.
    /// Re-syncing the same batch therefore reports only "unchanged".
    public func upsert(_ batch: SyncBatch) throws -> UpsertResult {
        let now = clock().utcMilliseconds
        let deviceKey = batch.device.deviceKey
        return try db.transaction {
            try touchDevice(batch.device, nowMilliseconds: now)
            var result = UpsertResult()
            for sample in batch.samples {
                result.samples.add(try upsertSample(sample, deviceKey: deviceKey, nowMilliseconds: now))
            }
            for session in batch.sleep {
                result.sleep.add(try upsertSleep(session, deviceKey: deviceKey, nowMilliseconds: now))
            }
            for workout in batch.workouts {
                result.workouts.add(try upsertWorkout(workout, deviceKey: deviceKey, nowMilliseconds: now))
            }
            return result
        }
    }

    // MARK: - Queries

    /// Samples of one kind whose start is in `from <= start < to`, ordered by start then sync ID.
    public func samples(kind: MetricKind, from: Date, to: Date) throws -> [HealthSample] {
        try db.query(Self.sampleSelect + " WHERE s.kind = ? AND s.start_ms >= ? AND s.start_ms < ? ORDER BY s.start_ms, s.sync_id",
                     [.text(kind.rawValue), .int(from.utcMilliseconds), .int(to.utcMilliseconds)]) { try makeSample($0) }
    }

    /// Sleep sessions starting in `from <= start < to`, with their segments in order.
    public func sleep(from: Date, to: Date) throws -> [SleepSession] {
        var sessions = try db.query("""
            SELECT ss.sync_id, ss.start_ms, ss.end_ms, ss.score, ss.is_nap, ss.origin, d.model, d.firmware, ss.device_key
            FROM sleep_sessions ss JOIN devices d ON d.device_key = ss.device_key
            WHERE ss.start_ms >= ? AND ss.start_ms < ? ORDER BY ss.start_ms, ss.sync_id
            """, [.int(from.utcMilliseconds), .int(to.utcMilliseconds)]) { row -> SleepSession in
            let device = DeviceRef(model: row.text(6), firmware: row.text(7), deviceKey: row.text(8))
            var session = SleepSession(start: date(row.int(1)), end: date(row.int(2)), segments: [],
                                       score: row.optionalInt(3).map { Int($0) }, isNap: row.int(4) != 0,
                                       origin: row.text(5), device: device)
            session.syncID = row.text(0)
            return session
        }
        for index in sessions.indices {
            sessions[index].segments = try db.query(
                "SELECT stage, start_ms, end_ms FROM sleep_segments WHERE sleep_sync_id = ? ORDER BY seq",
                [.text(sessions[index].syncID)]) { row in
                guard let stage = SleepStage(rawValue: row.text(0)) else { throw StoreError.corruptRow("sleep stage") }
                return SleepSegment(stage: stage, start: date(row.int(1)), end: date(row.int(2)))
            }
        }
        return sessions
    }

    /// Workouts starting in `from <= start < to`, with their time series and route.
    public func workouts(from: Date, to: Date) throws -> [WorkoutRecord] {
        var workouts = try db.query("""
            SELECT w.sync_id, w.watch_workout_id, w.huawei_sport_type, w.activity, w.start_ms, w.end_ms,
                   w.active_duration_s, w.distance_m, w.active_energy_kcal, w.steps, w.average_heart_rate,
                   w.max_heart_rate, w.vo2_max, w.total_ascent_m, w.total_descent_m, w.origin,
                   d.model, d.firmware, w.device_key
            FROM workouts w JOIN devices d ON d.device_key = w.device_key
            WHERE w.start_ms >= ? AND w.start_ms < ? ORDER BY w.start_ms, w.sync_id
            """, [.int(from.utcMilliseconds), .int(to.utcMilliseconds)]) { row -> WorkoutRecord in
            guard let activity = ActivityKind(rawValue: row.text(3)) else { throw StoreError.corruptRow("activity") }
            let device = DeviceRef(model: row.text(16), firmware: row.text(17), deviceKey: row.text(18))
            var workout = WorkoutRecord(
                watchWorkoutId: Int(row.int(1)), huaweiSportType: Int(row.int(2)), activity: activity,
                start: date(row.int(4)), end: date(row.int(5)),
                activeDuration: row.optionalDouble(6), distanceMeters: row.optionalDouble(7),
                activeEnergyKcal: row.optionalDouble(8), steps: row.optionalInt(9).map { Int($0) },
                averageHeartRate: row.optionalDouble(10), maxHeartRate: row.optionalDouble(11),
                vo2Max: row.optionalDouble(12), totalAscentMeters: row.optionalDouble(13),
                totalDescentMeters: row.optionalDouble(14), origin: row.text(15), device: device)
            workout.syncID = row.text(0)
            return workout
        }
        for index in workouts.indices {
            let id = workouts[index].syncID
            workouts[index].samples = try db.query(
                "SELECT sync_id, kind, start_ms, end_ms, value, origin FROM workout_samples WHERE workout_sync_id = ? ORDER BY seq",
                [.text(id)]) { try makeChildSample($0) }
            workouts[index].route = try db.query(
                "SELECT time_ms, latitude, longitude, altitude, speed, horizontal_accuracy FROM route_points WHERE workout_sync_id = ? ORDER BY seq",
                [.text(id)]) { row in
                RoutePoint(time: row.optionalInt(0).map(date), latitude: row.double(1), longitude: row.double(2),
                           altitude: row.optionalDouble(3), speed: row.optionalDouble(4),
                           horizontalAccuracy: row.optionalDouble(5))
            }
        }
        return workouts
    }

    /// The most recent sample of a kind (by start time).
    public func latest(kind: MetricKind) throws -> HealthSample? {
        try db.query(Self.sampleSelect + " WHERE s.kind = ? ORDER BY s.start_ms DESC, s.sync_id DESC LIMIT 1",
                     [.text(kind.rawValue)]) { try makeSample($0) }.first
    }

    /// The most recent sample of every kind that has at least one sample.
    public func latestPerKind() throws -> [MetricKind: HealthSample] {
        var result: [MetricKind: HealthSample] = [:]
        for kind in MetricKind.allCases {
            if let sample = try latest(kind: kind) { result[kind] = sample }
        }
        return result
    }

    /// Number of stored samples per kind (kinds with no samples are absent).
    public func sampleCounts() throws -> [MetricKind: Int] {
        var result: [MetricKind: Int] = [:]
        let rows = try db.query("SELECT kind, COUNT(*) FROM samples GROUP BY kind") { ($0.text(0), $0.int(1)) }
        for (raw, count) in rows {
            guard let kind = MetricKind(rawValue: raw) else { throw StoreError.corruptRow("metric kind") }
            result[kind] = Int(count)
        }
        return result
    }

    // MARK: - Sync cursors

    public func cursor(for stream: SyncCursor.Stream) throws -> SyncCursor? {
        try db.query("SELECT last_end_ms, last_watch_id FROM sync_cursors WHERE stream = ?", [.text(stream.rawValue)]) { row in
            SyncCursor(stream: stream, lastEnd: date(row.int(0)), lastWatchId: row.optionalInt(1).map { Int($0) })
        }.first
    }

    /// Stores the high-water mark for a stream. The value is written as given (the caller decides whether it may move back).
    public func setCursor(_ cursor: SyncCursor) throws {
        try db.run("""
            INSERT INTO sync_cursors (stream, last_end_ms, last_watch_id, updated_at) VALUES (?, ?, ?, ?)
            ON CONFLICT(stream) DO UPDATE SET last_end_ms = excluded.last_end_ms,
                last_watch_id = excluded.last_watch_id, updated_at = excluded.updated_at
            """, [.text(cursor.stream.rawValue), .int(cursor.lastEnd.utcMilliseconds),
                  cursor.lastWatchId.map { SQLValue.int(Int64($0)) } ?? .null, .int(clock().utcMilliseconds)])
    }

    // MARK: - HealthKit export bookkeeping

    /// Samples of the given kinds that have no successful export (never exported, failed, or stale), oldest first.
    public func unexportedSamples(kinds: Set<MetricKind>, limit: Int? = nil) throws -> [HealthSample] {
        guard !kinds.isEmpty else { return [] }
        let raws = kinds.map(\.rawValue).sorted()
        let placeholders = Array(repeating: "?", count: raws.count).joined(separator: ", ")
        let sql = Self.sampleSelect + """
             WHERE s.kind IN (\(placeholders))
               AND NOT EXISTS (SELECT 1 FROM healthkit_exports e WHERE e.sync_id = s.sync_id AND e.status = 'exported')
             ORDER BY s.start_ms, s.sync_id LIMIT ?
            """
        return try db.query(sql, raws.map { SQLValue.text($0) } + [.int(Int64(limit ?? -1))]) { try makeSample($0) }
    }

    /// Records successful exports (status exported). Writes in one transaction; a re-export replaces the earlier mark.
    public func markExported(_ marks: [HealthKitExportMark], at date: Date? = nil) throws {
        let timestamp = (date ?? clock()).utcMilliseconds
        try db.transaction {
            for mark in marks {
                try db.run("""
                    INSERT INTO healthkit_exports (sync_id, exported_at_ms, healthkit_uuid, status) VALUES (?, ?, ?, 'exported')
                    ON CONFLICT(sync_id) DO UPDATE SET exported_at_ms = excluded.exported_at_ms,
                        healthkit_uuid = excluded.healthkit_uuid, status = 'exported'
                    """, [.text(mark.syncID), .int(timestamp),
                          mark.healthKitUUID.map { SQLValue.text($0) } ?? .null])
            }
        }
    }

    /// Records a failed export attempt. Failed records stay in `unexportedSamples`.
    public func markFailed(syncIDs: [String]) throws {
        try db.transaction {
            for syncID in syncIDs {
                try db.run("""
                    INSERT INTO healthkit_exports (sync_id, exported_at_ms, healthkit_uuid, status) VALUES (?, NULL, NULL, 'failed')
                    ON CONFLICT(sync_id) DO UPDATE SET status = 'failed'
                    """, [.text(syncID)])
            }
        }
    }

    public func exportRecord(for syncID: String) throws -> ExportRecord? {
        try db.query("SELECT status, exported_at_ms, healthkit_uuid FROM healthkit_exports WHERE sync_id = ?",
                     [.text(syncID)]) { row -> ExportRecord in
            guard let status = ExportStatus(rawValue: row.text(0)) else { throw StoreError.corruptRow("export status") }
            return ExportRecord(syncID: syncID, status: status, exportedAt: row.optionalInt(1).map(date),
                                healthKitUUID: row.optionalText(2))
        }.first
    }

    // MARK: - Devices and metadata

    public func devices() throws -> [DeviceRef] {
        try db.query("SELECT device_key, model, firmware FROM devices ORDER BY device_key") {
            DeviceRef(model: $0.text(1), firmware: $0.text(2), deviceKey: $0.text(0))
        }
    }

    public func setMeta(_ key: String, _ value: String) throws {
        try db.run("INSERT INTO meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                   [.text(key), .text(value)])
    }

    public func meta(_ key: String) throws -> String? {
        try db.query("SELECT value FROM meta WHERE key = ?", [.text(key)]) { $0.text(0) }.first
    }

    // MARK: - Private: writes

    private func touchDevice(_ device: DeviceRef, nowMilliseconds now: Int64) throws {
        try db.run("""
            INSERT INTO devices (device_key, model, firmware, first_seen_ms, last_seen_ms) VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(device_key) DO UPDATE SET model = excluded.model, firmware = excluded.firmware,
                last_seen_ms = excluded.last_seen_ms
            """, [.text(device.deviceKey), .text(device.model), .text(device.firmware), .int(now), .int(now)])
    }

    private func upsertSample(_ sample: HealthSample, deviceKey: String, nowMilliseconds now: Int64) throws -> UpsertCounts.Outcome {
        try validate(syncID: sample.syncID, value: sample.value, what: "sample \(sample.kind.rawValue)")
        let stored = try db.query("SELECT value, origin FROM samples WHERE sync_id = ?", [.text(sample.syncID)]) {
            ($0.double(0), $0.text(1))
        }.first
        guard let stored else {
            try db.run("""
                INSERT INTO samples (sync_id, kind, start_ms, end_ms, value, unit, origin, device_key, inserted_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, [.text(sample.syncID), .text(sample.kind.rawValue), .int(sample.start.utcMilliseconds),
                      .int(sample.end.utcMilliseconds), .double(sample.value), .text(sample.kind.unit),
                      .text(sample.origin), .text(deviceKey), .int(now)])
            return .inserted
        }
        if stored.0 == sample.value && stored.1 == sample.origin { return .unchanged }
        try db.run("UPDATE samples SET value = ?, origin = ?, unit = ? WHERE sync_id = ?",
                   [.double(sample.value), .text(sample.origin), .text(sample.kind.unit), .text(sample.syncID)])
        try db.run("UPDATE healthkit_exports SET status = 'stale' WHERE sync_id = ? AND status = 'exported'",
                   [.text(sample.syncID)])
        return .updated
    }

    private func upsertSleep(_ session: SleepSession, deviceKey: String, nowMilliseconds now: Int64) throws -> UpsertCounts.Outcome {
        try validateID(session.syncID, "sleep session")
        let hash = Fingerprint.sleep(session)
        let stored = try db.query("SELECT content_hash FROM sleep_sessions WHERE sync_id = ?", [.text(session.syncID)]) {
            $0.text(0)
        }.first
        if stored == hash { return .unchanged }
        let outcome: UpsertCounts.Outcome = stored == nil ? .inserted : .updated
        if stored == nil {
            try db.run("""
                INSERT INTO sleep_sessions (sync_id, start_ms, end_ms, score, is_nap, origin, device_key, content_hash, inserted_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, [.text(session.syncID), .int(session.start.utcMilliseconds), .int(session.end.utcMilliseconds),
                      session.score.map { SQLValue.int(Int64($0)) } ?? .null, .int(session.isNap ? 1 : 0),
                      .text(session.origin), .text(deviceKey), .text(hash), .int(now)])
        } else {
            try db.run("""
                UPDATE sleep_sessions SET start_ms = ?, end_ms = ?, score = ?, is_nap = ?, origin = ?, content_hash = ?
                WHERE sync_id = ?
                """, [.int(session.start.utcMilliseconds), .int(session.end.utcMilliseconds),
                      session.score.map { SQLValue.int(Int64($0)) } ?? .null, .int(session.isNap ? 1 : 0),
                      .text(session.origin), .text(hash), .text(session.syncID)])
            try db.run("DELETE FROM sleep_segments WHERE sleep_sync_id = ?", [.text(session.syncID)])
        }
        for (seq, segment) in session.segments.enumerated() {
            try db.run("INSERT INTO sleep_segments (sleep_sync_id, seq, stage, start_ms, end_ms) VALUES (?, ?, ?, ?, ?)",
                       [.text(session.syncID), .int(Int64(seq)), .text(segment.stage.rawValue),
                        .int(segment.start.utcMilliseconds), .int(segment.end.utcMilliseconds)])
        }
        return outcome
    }

    private func upsertWorkout(_ workout: WorkoutRecord, deviceKey: String, nowMilliseconds now: Int64) throws -> UpsertCounts.Outcome {
        try validateID(workout.syncID, "workout")
        for sample in workout.samples { try validate(syncID: sample.syncID, value: sample.value, what: "workout sample") }
        for point in workout.route where !(point.latitude.isFinite && point.longitude.isFinite) {
            throw StoreError.invalidRecord("route point of workout \(workout.syncID)")
        }
        let hash = Fingerprint.workout(workout)
        let stored = try db.query("SELECT content_hash FROM workouts WHERE sync_id = ?", [.text(workout.syncID)]) {
            $0.text(0)
        }.first
        if stored == hash { return .unchanged }
        let outcome: UpsertCounts.Outcome = stored == nil ? .inserted : .updated
        let values: [SQLValue] = [
            .int(Int64(workout.watchWorkoutId)), .int(Int64(workout.huaweiSportType)), .text(workout.activity.rawValue),
            .int(workout.start.utcMilliseconds), .int(workout.end.utcMilliseconds),
            optionalDouble(workout.activeDuration), optionalDouble(workout.distanceMeters),
            optionalDouble(workout.activeEnergyKcal), workout.steps.map { SQLValue.int(Int64($0)) } ?? .null,
            optionalDouble(workout.averageHeartRate), optionalDouble(workout.maxHeartRate), optionalDouble(workout.vo2Max),
            optionalDouble(workout.totalAscentMeters), optionalDouble(workout.totalDescentMeters),
            .text(workout.origin),
        ]
        if stored == nil {
            try db.run("""
                INSERT INTO workouts (watch_workout_id, huawei_sport_type, activity, start_ms, end_ms, active_duration_s,
                    distance_m, active_energy_kcal, steps, average_heart_rate, max_heart_rate, vo2_max, total_ascent_m,
                    total_descent_m, origin, device_key, content_hash, inserted_at, sync_id)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, values + [.text(deviceKey), .text(hash), .int(now), .text(workout.syncID)])
        } else {
            try db.run("""
                UPDATE workouts SET watch_workout_id = ?, huawei_sport_type = ?, activity = ?, start_ms = ?, end_ms = ?,
                    active_duration_s = ?, distance_m = ?, active_energy_kcal = ?, steps = ?, average_heart_rate = ?,
                    max_heart_rate = ?, vo2_max = ?, total_ascent_m = ?, total_descent_m = ?, origin = ?, content_hash = ?
                WHERE sync_id = ?
                """, values + [.text(hash), .text(workout.syncID)])
            try db.run("DELETE FROM workout_samples WHERE workout_sync_id = ?", [.text(workout.syncID)])
            try db.run("DELETE FROM route_points WHERE workout_sync_id = ?", [.text(workout.syncID)])
        }
        for (seq, sample) in workout.samples.enumerated() {
            try db.run("""
                INSERT INTO workout_samples (workout_sync_id, seq, sync_id, kind, start_ms, end_ms, value, unit, origin)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, [.text(workout.syncID), .int(Int64(seq)), .text(sample.syncID), .text(sample.kind.rawValue),
                      .int(sample.start.utcMilliseconds), .int(sample.end.utcMilliseconds), .double(sample.value),
                      .text(sample.kind.unit), .text(sample.origin)])
        }
        for (seq, point) in workout.route.enumerated() {
            try db.run("""
                INSERT INTO route_points (workout_sync_id, seq, time_ms, latitude, longitude, altitude, speed, horizontal_accuracy)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """, [.text(workout.syncID), .int(Int64(seq)), point.time.map { SQLValue.int($0.utcMilliseconds) } ?? .null,
                      .double(point.latitude), .double(point.longitude), optionalDouble(point.altitude),
                      optionalDouble(point.speed), optionalDouble(point.horizontalAccuracy)])
        }
        return outcome
    }

    // MARK: - Private: reads

    private static let sampleSelect = """
        SELECT s.sync_id, s.kind, s.start_ms, s.end_ms, s.value, s.origin, d.model, d.firmware, s.device_key
        FROM samples s JOIN devices d ON d.device_key = s.device_key
        """

    private func makeSample(_ row: SQLiteDatabase.Row) throws -> HealthSample {
        guard let kind = MetricKind(rawValue: row.text(1)) else { throw StoreError.corruptRow("metric kind") }
        let device = DeviceRef(model: row.text(6), firmware: row.text(7), deviceKey: row.text(8))
        var sample = HealthSample(kind: kind, start: date(row.int(2)), end: date(row.int(3)), value: row.double(4),
                                  origin: row.text(5), device: device)
        sample.syncID = row.text(0)
        return sample
    }

    /// Workout time-series samples. The device is not stored with them (the owning workout has it), and `HealthSample`
    /// only uses the device to compute its sync ID, which is overwritten here with the stored one.
    private func makeChildSample(_ row: SQLiteDatabase.Row) throws -> HealthSample {
        guard let kind = MetricKind(rawValue: row.text(1)) else { throw StoreError.corruptRow("metric kind") }
        let unknownDevice = DeviceRef(model: "", firmware: "", deviceKey: "")
        var sample = HealthSample(kind: kind, start: date(row.int(2)), end: date(row.int(3)), value: row.double(4),
                                  origin: row.text(5), device: unknownDevice)
        sample.syncID = row.text(0)
        return sample
    }

    // MARK: - Private: helpers

    private func validateID(_ syncID: String, _ what: String) throws {
        guard !syncID.isEmpty else { throw StoreError.invalidRecord("\(what) has an empty sync ID") }
    }

    private func validate(syncID: String, value: Double, what: String) throws {
        try validateID(syncID, what)
        guard value.isFinite else { throw StoreError.invalidRecord("\(what) \(syncID) has a non-finite value") }
    }

    private func optionalDouble(_ value: Double?) -> SQLValue {
        value.map { SQLValue.double($0) } ?? .null
    }
}

private func date(_ milliseconds: Int64) -> Date {
    Date(timeIntervalSince1970: Double(milliseconds) / 1000)
}

/// Content fingerprints (SHA-256 of a canonical text form), used to recognize unchanged records that have child rows.
/// Strings are length-prefixed so no two different records share a canonical form.
enum Fingerprint {
    static func sleep(_ session: SleepSession) -> String {
        var parts = ["sleep", "\(session.start.utcMilliseconds)", "\(session.end.utcMilliseconds)",
                     session.score.map(String.init) ?? "-", session.isNap ? "1" : "0", lengthPrefixed(session.origin)]
        parts += session.segments.map { "\($0.stage.rawValue),\($0.start.utcMilliseconds),\($0.end.utcMilliseconds)" }
        return SHA256Digest.hex(parts.joined(separator: "|"))
    }

    static func workout(_ w: WorkoutRecord) -> String {
        var parts = ["workout", "\(w.watchWorkoutId)", "\(w.huaweiSportType)", w.activity.rawValue,
                     "\(w.start.utcMilliseconds)", "\(w.end.utcMilliseconds)",
                     optional(w.activeDuration), optional(w.distanceMeters), optional(w.activeEnergyKcal),
                     w.steps.map(String.init) ?? "-", optional(w.averageHeartRate), optional(w.maxHeartRate),
                     optional(w.vo2Max), optional(w.totalAscentMeters), optional(w.totalDescentMeters),
                     lengthPrefixed(w.origin)]
        parts += w.samples.map {
            "s,\($0.syncID),\($0.kind.rawValue),\($0.start.utcMilliseconds),\($0.end.utcMilliseconds),\($0.value),\(lengthPrefixed($0.origin))"
        }
        parts += w.route.map {
            "r,\($0.time.map { String($0.utcMilliseconds) } ?? "-"),\($0.latitude),\($0.longitude),"
                + "\(optional($0.altitude)),\(optional($0.speed)),\(optional($0.horizontalAccuracy))"
        }
        return SHA256Digest.hex(parts.joined(separator: "|"))
    }

    private static func optional(_ value: Double?) -> String { value.map { "\($0)" } ?? "-" }
    private static func lengthPrefixed(_ s: String) -> String { "\(s.utf8.count):\(s)" }
}

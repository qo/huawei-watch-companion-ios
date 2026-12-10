import Foundation
import WatchCore
import WatchStore

// Health sync for the companion: on every (re)connection, at most every 15 minutes, and from background refresh.
//
//   watch --(SyncEngine over SessionTransport)--> SyncBatch --> SQLite (WatchStore, dedup by syncID)
//                                                                --> Apple Health (only if turned on)
//
// Everything stays on this iPhone: the database is in Application Support (readable after first unlock, so a
// locked-phone sync works; excluded from iCloud backup), Apple Health only gets what the user allowed.
// Records are never invented: what the watch did not measure is not stored, shown or written.
@MainActor
final class CompanionSync: ObservableObject {
    enum Phase: Equatable {
        case idle
        case syncing(String)
    }

    enum Keys {
        static let lastSync = "CompanionLastSync"
        static let healthKit = "CompanionHealthKitEnabled"
        static let autoSync = "CompanionAutoSync"
        static let hkSleep = "hk.exported.sleep"
        static let hkWorkouts = "hk.exported.workouts"
    }

    static let minimumAutoInterval: TimeInterval = 15 * 60

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var lastSync: Date? = UserDefaults.standard.object(forKey: Keys.lastSync) as? Date
    @Published private(set) var lastSummary: String?
    @Published private(set) var lastError: String?
    @Published private(set) var latest: [MetricKind: HealthSample] = [:]
    @Published private(set) var counts: [MetricKind: Int] = [:]
    @Published private(set) var recentSleep: [SleepSession] = []
    @Published private(set) var recentWorkouts: [WorkoutRecord] = []
    @Published private(set) var notOffered: [String] = []
    @Published private(set) var watchDescription: String?
    @Published var healthKitEnabled = UserDefaults.standard.bool(forKey: Keys.healthKit) {
        didSet { UserDefaults.standard.set(healthKitEnabled, forKey: Keys.healthKit) }
    }
    @Published var autoSync = UserDefaults.standard.object(forKey: Keys.autoSync) as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoSync, forKey: Keys.autoSync) }
    }

    let healthKit = HealthKitWriter()
    private var storeInstance: WatchStore?
    private var transport: SessionTransport?
    private var running: Task<Bool, Never>?
    private var sink: ((LogKind, String) -> Void)?

    var isSyncing: Bool { running != nil }

    func attach(log: @escaping (LogKind, String) -> Void) {
        sink = log
    }

    private func log(_ kind: LogKind, _ text: String) {
        sink?(kind, Redactor.redact(text))
    }

    /// For code that runs off the main actor (the engine): hops back to append to the app log
    private var logger: @Sendable (String) -> Void {
        { [weak self] text in Task { @MainActor in self?.log(.info, "Sync: " + text) } }
    }

    // MARK: - Store

    static var databaseURL: URL {
        URL.applicationSupportDirectory.appending(path: "Companion", directoryHint: .isDirectory).appending(path: "companion.sqlite")
    }

    func openStore() throws -> WatchStore {
        if let storeInstance { return storeInstance }
        let protection = [FileAttributeKey.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        var dir = Self.databaseURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: protection)
        var noBackup = URLResourceValues()
        noBackup.isExcludedFromBackup = true
        try? dir.setResourceValues(noBackup)
        let store = try WatchStore(path: Self.databaseURL.path)
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.setAttributes(protection, ofItemAtPath: Self.databaseURL.path + suffix)
        }
        storeInstance = store
        return store
    }

    /// Erases the local database (Apple Health keeps what was written there; delete that in the Health app)
    func deleteLocalData() {
        guard running == nil else { return }
        storeInstance = nil
        let path = Self.databaseURL.path
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) }
        UserDefaults.standard.removeObject(forKey: Keys.lastSync)
        lastSync = nil
        lastSummary = nil
        latest = [:]
        counts = [:]
        recentSleep = []
        recentWorkouts = []
        log(.info, "Local health database deleted")
    }

    // MARK: - Sync

    /// Called when the watch is paired on a (re)connection. Throttled so reconnects don't drain the battery.
    func watchConnected(_ session: HuaweiSession, inBackground: (String, @escaping () async -> Void) -> Void) {
        guard autoSync else { return }
        if let lastSync, Date().timeIntervalSince(lastSync) < Self.minimumAutoInterval { return }
        inBackground("Health sync") { [weak self] in _ = await self?.sync(session, reason: "connected") }
    }

    /// One sync; a second call while one runs waits for it instead of starting another
    @discardableResult
    func sync(_ session: HuaweiSession, reason: String) async -> Bool {
        if let running { return await running.value }
        let task = Task { await self.run(session, reason: reason) }
        running = task
        let ok = await task.value
        running = nil
        return ok
    }

    func cancel() {
        running?.cancel()
    }

    private func run(_ session: HuaweiSession, reason: String) async -> Bool {
        phase = .syncing(L("Reading what the watch supports…", "Saatin desteklediği okunuyor…"))
        defer { phase = .idle }
        do {
            let store = try openStore()
            let transport = self.transport ?? SessionTransport(session: session)
            self.transport = transport
            let (identity, caps) = try await CapabilityNegotiation.negotiate(transport, log: logger)
            _ = Redactor.registerSecret(identity.serial)
            let device = identity.deviceRef
            watchDescription = "\(identity.model) · \(identity.firmware)"
            notOffered = SyncEngine.order.compactMap { s in SyncEngine.skipReason(s, caps).map { "\(s.rawValue): \($0)" } }

            var cursors: [SyncCursor] = []
            for stream in SyncCursor.Stream.allCases {
                if let cursor = try await store.cursor(for: stream) { cursors.append(cursor) }
            }
            phase = .syncing(cursors.isEmpty ? L("First sync: reading everything the watch still holds…", "İlk eşitleme: saatteki tüm veriler okunuyor…")
                                             : L("Reading new data from the watch…", "Saatten yeni veriler okunuyor…"))
            let engine = SyncEngine(transport: transport, device: device, config: SyncConfig(capabilities: caps),
                                    cursors: cursors, log: logger)
            let outcome = await engine.run()
            let result = try await store.upsert(outcome.batch)
            for cursor in outcome.cursors { try await store.setCursor(cursor) }

            var summary = "\(result.samples.inserted) new readings, \(result.sleep.inserted) new sleep sessions, \(result.workouts.inserted) new workouts"
            if !outcome.failedStreams.isEmpty {
                summary += "; will retry: " + outcome.failedStreams.keys.map(\.rawValue).sorted().joined(separator: ", ")
            }
            log(outcome.failedStreams.isEmpty ? .success : .info, "Sync (\(reason)): \(summary)")

            if healthKitEnabled && HealthKitWriter.isAvailable {
                phase = .syncing(L("Writing to Apple Health…", "Apple Sağlık'a yazılıyor…"))
                await exportToHealthKit(store: store, device: device)
            }
            let now = Date()
            lastSync = now
            UserDefaults.standard.set(now, forKey: Keys.lastSync)
            lastSummary = summary
            lastError = nil
            await refreshDisplay()
            return outcome.failedStreams.isEmpty
        } catch {
            lastError = "\(error)"
            log(.error, "Sync failed: \(error)")
            return false
        }
    }

    // MARK: - Apple Health

    func enableHealthKit() async {
        guard HealthKitWriter.isAvailable else {
            lastError = L("Apple Health is not available on this device", "Apple Sağlık bu cihazda yok")
            return
        }
        do {
            try await healthKit.requestAuthorization()
            healthKitEnabled = true
            if let store = try? openStore(), let device = try? await store.devices().first {
                phase = .syncing(L("Writing to Apple Health…", "Apple Sağlık'a yazılıyor…"))
                await exportToHealthKit(store: store, device: device)
                phase = .idle
            }
        } catch {
            lastError = "\(error)"
        }
    }

    private func exportToHealthKit(store: WatchStore, device: DeviceRef) async {
        do {
            // Samples: the store tracks what was written; a corrected reading comes back as pending ("stale")
            let kinds = HealthKitMapping.exportedKinds.filter { healthKit.canWrite(kind: $0) }
            var written = 0
            while !kinds.isEmpty {
                let pending = try await store.unexportedSamples(kinds: kinds, limit: 2000)
                if pending.isEmpty { break }
                let ids = try await healthKit.save(samples: pending, device: device)
                try await store.markExported(ids.map { HealthKitExportMark(syncID: $0) })
                written += ids.count
                if ids.count < pending.count { break }
            }
            // Sleep and workouts: exported once per content version (digest), so a corrected night is rewritten
            let all = Date(timeIntervalSince1970: 0), now = Date().addingTimeInterval(60)
            var sleepDone = try await digests(store, Keys.hkSleep)
            let nights = try await store.sleep(from: all, to: now).filter { sleepDone[$0.syncID] != Self.digest($0) }
            for id in try await healthKit.save(sleep: nights, device: device) {
                if let night = nights.first(where: { $0.syncID == id }) { sleepDone[id] = Self.digest(night) }
            }
            try await store.setMeta(Keys.hkSleep, Self.encode(sleepDone))

            var workoutsDone = try await digests(store, Keys.hkWorkouts)
            for workout in try await store.workouts(from: all, to: now) where workoutsDone[workout.syncID] != Self.digest(workout) {
                try await healthKit.save(workout: workout, device: device)
                workoutsDone[workout.syncID] = Self.digest(workout)
            }
            try await store.setMeta(Keys.hkWorkouts, Self.encode(workoutsDone))
            log(.info, "Apple Health: \(written) readings, \(nights.count) sleep sessions written")
        } catch {
            lastError = L("Apple Health: \(error)", "Apple Sağlık: \(error)")
            log(.error, "Apple Health export: \(error)")
        }
    }

    private func digests(_ store: WatchStore, _ key: String) async throws -> [String: String] {
        guard let text = try await store.meta(key), let data = text.data(using: .utf8) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    private static func encode(_ map: [String: String]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(map)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    private static func digest<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return Bytes.hex(SHA256Digest.hash(Array((try? encoder.encode(value)) ?? Data())))
    }

    // MARK: - Display

    func refreshDisplay() async {
        guard let store = try? openStore() else { return }
        latest = (try? await store.latestPerKind()) ?? [:]
        counts = (try? await store.sampleCounts()) ?? [:]
        let now = Date()
        recentSleep = ((try? await store.sleep(from: now.addingTimeInterval(-14 * 86_400), to: now)) ?? []).sorted { $0.start > $1.start }
        recentWorkouts = ((try? await store.workouts(from: now.addingTimeInterval(-60 * 86_400), to: now)) ?? []).sorted { $0.start > $1.start }
    }

    // MARK: - Export files

    enum ExportRange: String, CaseIterable, Identifiable {
        case week, month, year, all
        var id: String { rawValue }
        var days: Double? {
            switch self {
            case .week: return 7
            case .month: return 31
            case .year: return 366
            case .all: return nil
            }
        }
        var label: String {
            switch self {
            case .week: return L("7 days", "7 gün")
            case .month: return L("31 days", "31 gün")
            case .year: return L("1 year", "1 yıl")
            case .all: return L("Everything", "Tümü")
            }
        }
    }

    /// The export as named files (JSON, CSV, and GPX/FIT per workout)
    func exportFiles(range: ExportRange) async throws -> [(name: String, data: Data)] {
        let store = try openStore()
        let to = Date().addingTimeInterval(60)
        let from = range.days.map { to.addingTimeInterval(-$0 * 86_400) } ?? Date(timeIntervalSince1970: 0)
        var samples: [HealthSample] = []
        for kind in MetricKind.allCases { samples += try await store.samples(kind: kind, from: from, to: to) }
        let device = try await store.devices().first ?? DeviceRef(model: "unknown", firmware: "", deviceKey: "none")
        let bundle = ExportBundle(device: device, samples: samples, sleep: try await store.sleep(from: from, to: to),
                                  workouts: try await store.workouts(from: from, to: to))
        var files: [(String, Data)] = [
            ("watch-export.json", try JSONExporter.export(bundle)),
            ("samples.csv", Data(try CSVExporter.samples(bundle).utf8)),
            ("sleep.csv", Data(CSVExporter.sleepSegments(bundle).utf8)),
            ("workouts.csv", Data(try CSVExporter.workouts(bundle).utf8)),
        ]
        for workout in bundle.workouts {
            let stamp = Self.fileStamp.string(from: workout.start)
            let base = "workout-\(stamp)-\(workout.activity.rawValue)"
            if let gpx = try GPXExporter.export(workout) { files.append((base + ".gpx", Data(gpx.utf8))) }
            files.append((base + ".fit", try FITEncoder.encodeActivity(workout)))
        }
        return files
    }

    private static let fileStamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmm"
        return f
    }()

    /// Writes the export into a fresh temporary folder (deleted on the next export) and returns the file URLs to share
    func exportToFolder(range: ExportRange) async throws -> [URL] {
        let root = FileManager.default.temporaryDirectory.appending(path: "CompanionExport", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        var urls: [URL] = []
        for file in try await exportFiles(range: range) {
            let url = root.appending(path: file.name)
            try file.data.write(to: url, options: [.atomic, .completeFileProtection])
            urls.append(url)
        }
        return urls
    }
}

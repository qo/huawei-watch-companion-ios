import Foundation

// One sync run against a connected, paired watch: historical on the first run (everything the watch still holds),
// incremental afterwards from per-stream cursors with a re-fetch overlap that deduplication absorbs.
// Request sequences follow Gadgetbridge's HuaweiSupportProvider.fetchActivityData / HuaweiWorkoutSyncManager /
// HuaweiP2PDataDictionarySyncService (AGPL-3.0). Every stream is isolated: one failing stream doesn't stop the others.
// Logs carry counts and shapes only, never values.

public struct SyncConfig: Sendable {
    public var capabilities: WatchCapabilities
    /// Re-fetch this much before each cursor (the watch may add late data; dedup makes it free)
    public var overlap: TimeInterval = 2 * 3600
    /// First sync with no cursor: Gadgetbridge asks from 2000-01-01 (= everything the watch still holds)
    public var historicalStart = Date(timeIntervalSince1970: TimeInterval(FitnessRequest.defaultStartEpoch))
    public var streams: Set<SyncCursor.Stream> = Set(SyncCursor.Stream.allCases)
    public var requestTimeout: TimeInterval = 10
    public var filePacketTimeout: TimeInterval = 15

    public init(capabilities: WatchCapabilities) { self.capabilities = capabilities }
}

public struct SyncOutcome: Sendable {
    public var batch: SyncBatch
    /// Cursors to persist: only for streams that completed
    public var cursors: [SyncCursor] = []
    public var completedStreams: [SyncCursor.Stream] = []
    public var failedStreams: [SyncCursor.Stream: String] = [:]
    public var skippedStreams: [SyncCursor.Stream: String] = [:]
}

public final class SyncEngine {
    private let transport: WatchTransport
    private let device: DeviceRef
    private let config: SyncConfig
    private let cursors: [SyncCursor.Stream: SyncCursor]
    private let now: Date
    private let log: (String) -> Void
    private var caps: WatchCapabilities { config.capabilities }

    public init(transport: WatchTransport, device: DeviceRef, config: SyncConfig, cursors: [SyncCursor],
                now: Date = Date(), log: @escaping (String) -> Void = { _ in }) {
        self.transport = transport
        self.device = device
        self.config = config
        self.cursors = Dictionary(cursors.map { ($0.stream, $0) }, uniquingKeysWith: { a, b in a.lastEnd > b.lastEnd ? a : b })
        self.now = now
        self.log = log
    }

    /// Streams in the order Gadgetbridge syncs them
    public static let order: [SyncCursor.Stream] = [.motion, .sleepLegacy, .truSleep, .stress, .dictionary, .workouts]

    /// Why a stream is not run on this watch, or nil when the watch advertises it
    public static func skipReason(_ stream: SyncCursor.Stream, _ caps: WatchCapabilities) -> String? {
        switch stream {
        case .motion: return caps.supportsMotion ? nil : "watch lists no 0x07/0x0A-0B"
        case .sleepLegacy: return caps.supportsLegacySleep ? nil : "watch lists no 0x07/0x0C-0D"
        case .truSleep: return caps.bit(WatchCapabilities.Bit.dictSleepSync) ? nil : "no dictionary sleep (bit 143)"
        case .stress: return caps.has(0x20, 0x09) ? nil : "no automatic stress (0x20/0x09)"
        case .dictionary: return caps.supportsDictionary ? nil : "no P2P data dictionary (HRV/temperature bits)"
        case .workouts: return caps.supportsWorkouts ? nil : "watch lists no 0x17/0x07-08"
        case .rri, .temperature, .spo2: return "covered by another stream"
        }
    }

    private func perform(_ stream: SyncCursor.Stream, _ outcome: inout SyncOutcome) async throws -> SyncCursor? {
        switch stream {
        case .motion: return try await motion(&outcome.batch)
        case .sleepLegacy: return try await legacySleep(&outcome.batch)
        case .truSleep: return try await dictionarySleep(&outcome.batch)
        case .stress: return try await stress(&outcome.batch)
        case .dictionary: return try await dictionary(&outcome)
        case .workouts: return try await workouts(&outcome.batch)
        case .rri, .temperature, .spo2: return nil
        }
    }

    public func run() async -> SyncOutcome {
        var outcome = SyncOutcome(batch: SyncBatch(device: device))
        for stream in Self.order where config.streams.contains(stream) {
            if Task.isCancelled { outcome.failedStreams[stream] = "cancelled"; continue }
            if let skipReason = Self.skipReason(stream, caps) {
                outcome.skippedStreams[stream] = skipReason
                continue
            }
            let before = (outcome.batch.samples.count, outcome.batch.sleep.count, outcome.batch.workouts.count)
            do {
                if let cursor = try await perform(stream, &outcome) { outcome.cursors.append(cursor) }
                outcome.completedStreams.append(stream)
                log("sync \(stream.rawValue): +\(outcome.batch.samples.count - before.0) samples, +\(outcome.batch.sleep.count - before.1) sleep, +\(outcome.batch.workouts.count - before.2) workouts")
            } catch {
                outcome.failedStreams[stream] = String(describing: error)
                log("sync \(stream.rawValue) failed: \(error)")
            }
        }
        return outcome
    }

    // MARK: - Windows

    private func window(_ stream: SyncCursor.Stream) -> (start: Int, end: Int) {
        let from = cursors[stream].map { $0.lastEnd.addingTimeInterval(-config.overlap) } ?? config.historicalStart
        let start = max(Int(from.timeIntervalSince1970), FitnessRequest.defaultStartEpoch)
        return (start, Int(now.timeIntervalSince1970))
    }

    private func request(_ service: UInt8, _ command: UInt8, _ body: [UInt8], _ label: String) async throws -> [UInt8] {
        try await transport.request(service: service, command: command, body: body, timeout: config.requestTimeout)
    }

    // MARK: - FitnessData 0x07: per-minute motion (steps, energy, distance, HR, SpO2, resting HR)

    private func motion(_ batch: inout SyncBatch) async throws -> SyncCursor? {
        let w = window(.motion)
        let count = try FitnessParser.count(body: try await request(0x07, 0x0A, FitnessRequest.countBody(start: w.start, end: w.end), "motion count"))
        for index in FitnessRequest.pageIndices(count: count) {
            let page = try FitnessParser.motionData(body: try await request(0x07, 0x0B, FitnessRequest.dataBody(index: index), "motion page"), device: device)
            batch.samples += page.samples
            batch.warnings += page.warnings.map { "motion: " + $0 }
        }
        log("motion: \(count) page(s)")
        return SyncCursor(stream: .motion, lastEnd: now)
    }

    // MARK: - FitnessData 0x07: legacy sleep segments (light/deep only)

    private func legacySleep(_ batch: inout SyncBatch) async throws -> SyncCursor? {
        let w = window(.sleepLegacy)
        let count = try FitnessParser.count(body: try await request(0x07, 0x0C, FitnessRequest.countBody(start: w.start, end: w.end), "sleep count"))
        var segments: [LegacySleepSegment] = []
        for index in FitnessRequest.pageIndices(count: count) {
            let page = try FitnessParser.sleepData(body: try await request(0x07, 0x0D, FitnessRequest.dataBody(index: index), "sleep page"))
            segments += page.segments
            batch.warnings += page.warnings.map { "legacy sleep: " + $0 }
        }
        batch.sleep += legacySleepSessions(segments: segments, device: device)
        log("legacy sleep: \(count) page(s), \(segments.count) sleep segment(s)")
        return SyncCursor(stream: .sleepLegacy, lastEnd: now)
    }

    // MARK: - Sleep stages from the dictionary sleep-details sequence file (dict 700013, bit 143)

    private func dictionarySleep(_ batch: inout SyncBatch) async throws -> SyncCursor? {
        let w = window(.truSleep)
        let request = FileDownloadRequest.sequenceData(startTime: Int32(truncatingIfNeeded: w.start), endTime: Int32(truncatingIfNeeded: w.end),
                                                       dictId: Int32(HuaweiDictionaryClass.sleepDetails))
        guard let file = try await download(request) else {
            log("sleep details: nothing to download")
            return SyncCursor(stream: .truSleep, lastEnd: now)
        }
        let out = HuaweiSleepSessionParser.parse(fileBytes: file.data, windowFrom: w.start, windowTo: w.end,
                                                 supportsBedTime: caps.bit(WatchCapabilities.Bit.bedTime), device: device)
        batch.sleep += out.sessions
        batch.warnings += out.warnings.map { "sleep details: " + $0 }
        log("sleep details: \(file.data.count) B file, \(out.sessions.count) session(s)")
        return SyncCursor(stream: .truSleep, lastEnd: now)
    }

    // MARK: - Stress from the RRI file

    private func stress(_ batch: inout SyncBatch) async throws -> SyncCursor? {
        let w = window(.stress)
        let request = FileDownloadRequest.rri(newSync: caps.rriNewSync, startTime: Int32(truncatingIfNeeded: w.start),
                                              endTime: Int32(truncatingIfNeeded: w.end))
        guard let file = try await download(request) else {
            log("stress: nothing to download")
            return SyncCursor(stream: .stress, lastEnd: now)
        }
        let samples = HuaweiStressParser.parse(file.data, device: device)
        batch.samples += samples
        log("stress: \(file.data.count) B file, \(samples.count) sample(s)")
        return SyncCursor(stream: .stress, lastEnd: now)
    }

    // MARK: - Workouts 0x17 (+ GPS file)

    private func workouts(_ batch: inout SyncBatch) async throws -> SyncCursor? {
        let w = window(.workouts)
        var newSteps = false
        if caps.has(0x17, 0x15) {
            let r = HuaweiWorkout.capabilityRequest()
            newSteps = (try? HuaweiWorkoutCapabilityResponse(body: try await request(r.serviceId, r.commandId, r.serialized(), "workout capability")))?.supportsNewSteps ?? false
        }
        let countReq = HuaweiWorkout.countRequest(start: Int32(truncatingIfNeeded: w.start), end: Int32(truncatingIfNeeded: w.end))
        let count = try HuaweiWorkoutCountResponse(body: try await request(countReq.serviceId, countReq.commandId, countReq.serialized(), "workout count"))
        if let error = count.error { throw SyncError.watchError(String(format: "workout count 0x%X", error)) }
        var lastEnd = cursors[.workouts]?.lastEnd
        for entry in count.workouts.sorted(by: { $0.workoutNumber < $1.workoutNumber }) {
            let number = Int16(truncatingIfNeeded: entry.workoutNumber)
            let totalsReq = HuaweiWorkout.totalsRequest(workoutNumber: number)
            let totals = try HuaweiWorkoutTotals(body: try await request(totalsReq.serviceId, totalsReq.commandId, totalsReq.serialized(), "workout totals"))
            var samples: [HuaweiWorkoutDataSample] = []
            for i in 0..<max(0, entry.dataCount) {
                let r = HuaweiWorkout.dataRequest(workoutNumber: number, dataNumber: Int16(truncatingIfNeeded: i), newSteps: newSteps)
                samples += try HuaweiWorkoutDataPage(body: try await request(r.serviceId, r.commandId, r.serialized(), "workout data")).samples
            }
            var record = HuaweiWorkoutRecordBuilder.record(totals: totals, samples: samples, device: device)
            if entry.trajectoriesData == 1 {
                do {
                    if let file = try await download(.gps(newSync: caps.gpsNewSync, workoutId: number)) {
                        record.route = HuaweiGpsTrack.routePoints(try HuaweiGpsTrack.parse(file.data))
                    }
                } catch {
                    batch.warnings.append("workout \(entry.workoutNumber): GPS file failed (\(error))")
                }
            }
            batch.workouts.append(record)
            if let vo2 = HuaweiWorkoutRecordBuilder.vo2MaxSample(record, device: device) { batch.samples.append(vo2) }
            lastEnd = max(lastEnd ?? record.end, record.end)
            log("workout: \(samples.count) samples, route \(record.route.count) points")
        }
        log("workouts: \(count.workouts.count)")
        return SyncCursor(stream: .workouts, lastEnd: lastEnd ?? now)
    }

    // MARK: - P2P data dictionary: HRV (RMSSD) and skin temperature

    private func dictionary(_ outcome: inout SyncOutcome) async throws -> SyncCursor? {
        var classes: [Int] = []
        var lastSynced: [Int: Int64] = [:]
        if caps.bit(WatchCapabilities.Bit.hrv) {
            classes.append(HuaweiDictionaryClass.heartRateVariability)
            lastSynced[HuaweiDictionaryClass.heartRateVariability] = millis(cursors[.dictionary]?.lastEnd)
        }
        if caps.bit(WatchCapabilities.Bit.temperature) {
            classes.append(HuaweiDictionaryClass.skinTemperature)
            lastSynced[HuaweiDictionaryClass.skinTemperature] = millis(cursors[.temperature]?.lastEnd)
        }
        var sync = HuaweiDictionarySync(device: device, classes: classes, lastSynced: lastSynced.compactMapValues { $0 })
        let queue = PacketQueue()
        transport.setPacketHandler(service: 0x34) { packet in
            guard let command = try? HuaweiP2PCommand(parsing: packet.body),
                  command.source == HuaweiDictionarySync.servicePackage || command.destination == HuaweiDictionarySync.module
                    || command.destination == HuaweiDictionarySync.pingPackage else { return false }
            queue.push(packet)
            return true
        }
        defer { transport.setPacketHandler(service: 0x34, nil) }

        var latest: [Int: Date] = [:]
        var step = sync.begin()
        var finished = false
        var complete = false
        while !finished {
            for command in step.commands {
                try await transport.send(service: 0x34, command: 0x01, body: command.requestBody().serialize(), encrypt: true)
            }
            for event in step.events {
                switch event {
                case .samples(let dictClass, let samples):
                    outcome.batch.samples += samples
                    if let end = samples.map(\.end).max() { latest[dictClass] = max(latest[dictClass] ?? end, end) }
                case .entries:
                    break
                case .warning(let w):
                    outcome.batch.warnings.append("dictionary: " + w)
                case .finished(let c):
                    finished = true
                    complete = c
                }
            }
            if finished { break }
            let packet = try await queue.next(timeout: config.requestTimeout, label: "dictionary sync")
            step = sync.receive(try HuaweiP2PCommand(parsing: packet.body), nowMillis: Int64(now.timeIntervalSince1970 * 1000))
        }
        if !complete { throw SyncError.watchError("dictionary sync incomplete") }
        // Cursors per class (HRV -> .dictionary, skin temperature -> .temperature); kept as-is when nothing new came
        if let t = latest[HuaweiDictionaryClass.skinTemperature] { outcome.cursors.append(SyncCursor(stream: .temperature, lastEnd: t)) }
        return latest[HuaweiDictionaryClass.heartRateVariability].map { SyncCursor(stream: .dictionary, lastEnd: $0) }
    }

    private func millis(_ d: Date?) -> Int64? { d.map { Int64($0.timeIntervalSince1970 * 1000) } }

    // MARK: - File download (0x2C / 0x0A), watch-driven

    private func download(_ request: FileDownloadRequest) async throws -> DownloadedFile? {
        var machine = FileDownloadStateMachine(request: request)
        let service = request.newSync ? HuaweiFileService.newSync : HuaweiFileService.legacy
        let queue = PacketQueue()
        transport.setPacketHandler(service: service) { packet in
            queue.push(packet)
            return true
        }
        defer { transport.setPacketHandler(service: service, nil) }
        var step = try machine.start()
        while true {
            switch step {
            case .send(let requests):
                for r in requests { try await transport.send(service: r.service, command: r.command, body: r.body, encrypt: r.encrypt) }
            case .completed(let file, let requests):
                for r in requests { try await transport.send(service: r.service, command: r.command, body: r.body, encrypt: r.encrypt) }
                // A GT 7 with nothing in the window answers the init with size 0 and status 0x23281: no file
                return file.data.isEmpty ? nil : file
            case .nothingToDownload:
                return nil
            }
            var packet = try await queue.next(timeout: config.filePacketTimeout, label: "file \(request.fileName)")
            // The watch's reply to an earlier "complete" (0x06) can arrive late; it belongs to no download in flight
            while packet.command == NewSyncFileCommand.complete {
                packet = try await queue.next(timeout: config.filePacketTimeout, label: "file \(request.fileName)")
            }
            step = try machine.receive(packet)
        }
    }
}

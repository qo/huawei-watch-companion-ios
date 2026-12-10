// watchsync: runs the companion's SyncEngine + WatchStore + exporters against a real watch from a PC.
// It doesn't talk Bluetooth itself: tools/pc/bridge.py owns the BLE link (pairing key, HiChain, AES) and exchanges
// decrypted bodies with this process as JSON lines over stdin/stdout. Logs go to stderr, redacted.
//
//   stdout  {"id":1,"op":"request","s":7,"c":10,"body":"<hex>","timeout":10}
//           {"id":2,"op":"send","s":44,"c":4,"body":"<hex>","enc":true}
//           {"op":"done","ok":true}
//   stdin   {"id":1,"op":"reply","body":"<hex>"}   {"id":2,"op":"ok"}   {"id":1,"op":"error","msg":"..."}
//           {"op":"packet","s":44,"c":5,"body":"<hex>"}   (unsolicited watch packets)
//
// Usage: watchsync --db PATH [--out DIR] [--streams motion,sleepLegacy,...] [--export-days N]

import Foundation
import WatchCore
import WatchStore

func log(_ line: String) {
    FileHandle.standardError.write(Data((Redactor.redact(line) + "\n").utf8))
}

final class StdioTransport: WatchTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var nextID = 0
    private var pending: [Int: CheckedContinuation<[UInt8], Error>] = [:]
    private var handlers: [UInt8: (IncomingPacket) -> Bool] = [:]
    private var closed = false

    func start() {
        Thread.detachNewThread { [self] in
            while let line = readLine(strippingNewline: true) { handle(line) }
            lock.lock()
            closed = true
            let waiting = pending
            pending = [:]
            lock.unlock()
            waiting.values.forEach { $0.resume(throwing: SyncError.watchError("bridge closed")) }
        }
    }

    private func handle(_ line: String) {
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
              let op = obj["op"] as? String else { return }
        let body = Bytes.fromHex(obj["body"] as? String ?? "") ?? []
        switch op {
        case "reply", "ok", "error":
            lock.lock()
            let c = pending.removeValue(forKey: obj["id"] as? Int ?? -1)
            lock.unlock()
            if op == "error" {
                let msg = obj["msg"] as? String ?? "error"
                c?.resume(throwing: msg.hasPrefix("timeout") ? SyncError.timeout(msg) : SyncError.watchError(msg))
            } else {
                c?.resume(returning: body)
            }
        case "packet":
            guard let s = obj["s"] as? Int, let cmd = obj["c"] as? Int else { return }
            lock.lock()
            let h = handlers[UInt8(s)]
            lock.unlock()
            _ = h?(IncomingPacket(service: UInt8(s), command: UInt8(cmd), body: body))
        default:
            break
        }
    }

    static func write(_ msg: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: msg, options: [.sortedKeys]) else { return }
        FileHandle.standardOutput.write(data + Data("\n".utf8))
    }

    private func call(_ msg: [String: Any]) async throws -> [UInt8] {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<[UInt8], Error>) in
            lock.lock()
            if closed {
                lock.unlock()
                c.resume(throwing: SyncError.watchError("bridge closed"))
                return
            }
            nextID += 1
            let id = nextID
            pending[id] = c
            lock.unlock()
            var m = msg
            m["id"] = id
            Self.write(m)
        }
    }

    func request(service: UInt8, command: UInt8, body: [UInt8], timeout: TimeInterval) async throws -> [UInt8] {
        try await call(["op": "request", "s": Int(service), "c": Int(command), "body": Bytes.hex(body), "timeout": timeout])
    }

    func send(service: UInt8, command: UInt8, body: [UInt8], encrypt: Bool) async throws {
        _ = try await call(["op": "send", "s": Int(service), "c": Int(command), "body": Bytes.hex(body), "enc": encrypt])
    }

    func setPacketHandler(service: UInt8, _ handler: ((IncomingPacket) -> Bool)?) {
        lock.lock()
        handlers[service] = handler
        lock.unlock()
    }
}

// MARK: - Arguments

var options: [String: String] = [:]
var argIterator = CommandLine.arguments.dropFirst().makeIterator()
while let a = argIterator.next() {
    guard a.hasPrefix("--") else { continue }
    options[String(a.dropFirst(2))] = argIterator.next() ?? ""
}
guard let dbPath = options["db"] else {
    log("usage: watchsync --db PATH [--out DIR] [--streams a,b] [--export-days N]")
    exit(2)
}

// MARK: - Run

let transport = StdioTransport()
transport.start()
var ok = false
do {
    let (identity, caps) = try await CapabilityNegotiation.negotiate(transport, log: log)
    _ = Redactor.registerSecret(identity.serial)
    let device = identity.deviceRef
    log("watch: \(identity.model), firmware \(identity.firmware)")
    let skipped = SyncEngine.order.compactMap { s in SyncEngine.skipReason(s, caps).map { "\(s.rawValue) (\($0))" } }
    log("streams not offered by this watch: \(skipped.isEmpty ? "none" : skipped.joined(separator: ", "))")

    let store = try WatchStore(path: dbPath)
    var cursors: [SyncCursor] = []
    for s in SyncCursor.Stream.allCases {
        if let c = try await store.cursor(for: s) { cursors.append(c) }
    }
    log("cursors: " + (cursors.isEmpty ? "none (historical sync)" : cursors.map { "\($0.stream.rawValue)=\(UTCTimestamp.string($0.lastEnd))" }.joined(separator: " ")))

    var config = SyncConfig(capabilities: caps)
    if let list = options["streams"] {
        config.streams = Set(list.split(separator: ",").compactMap { SyncCursor.Stream(rawValue: String($0)) })
    }
    let started = Date()
    let outcome = await SyncEngine(transport: transport, device: device, config: config, cursors: cursors, log: log).run()
    let result = try await store.upsert(outcome.batch)
    for c in outcome.cursors { try await store.setCursor(c) }

    log(String(format: "sync took %.1f s", Date().timeIntervalSince(started)))
    log("completed: \(outcome.completedStreams.map(\.rawValue).joined(separator: ", "))")
    for (s, e) in outcome.failedStreams.sorted(by: { $0.key.rawValue < $1.key.rawValue }) { log("FAILED \(s.rawValue): \(e)") }
    let byKind = Dictionary(grouping: outcome.batch.samples, by: \.kind).mapValues(\.count)
    log("samples by kind: " + byKind.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\($0.key.rawValue)=\($0.value)" }.joined(separator: " "))
    log("sleep sessions: \(outcome.batch.sleep.count), workouts: \(outcome.batch.workouts.count)")
    log("store: samples +\(result.samples.inserted) ~\(result.samples.updated) =\(result.samples.unchanged); sleep +\(result.sleep.inserted) =\(result.sleep.unchanged); workouts +\(result.workouts.inserted) =\(result.workouts.unchanged)")
    log("warnings: \(outcome.batch.warnings.count)")
    for w in outcome.batch.warnings.prefix(15) { log("  \(w)") }

    if let outDir = options["out"] {
        let days = Double(options["export-days"] ?? "") ?? 7
        let from = Date().addingTimeInterval(-days * 86_400), to = Date().addingTimeInterval(3600)
        var samples: [HealthSample] = []
        for kind in MetricKind.allCases { samples += try await store.samples(kind: kind, from: from, to: to) }
        let bundle = ExportBundle(device: device, samples: samples, sleep: try await store.sleep(from: from, to: to),
                                  workouts: try await store.workouts(from: from, to: to))
        let dir = URL(fileURLWithPath: outDir, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONExporter.export(bundle).write(to: dir.appendingPathComponent("export.json"))
        try Data(try CSVExporter.samples(bundle).utf8).write(to: dir.appendingPathComponent("samples.csv"))
        try Data(CSVExporter.sleepSegments(bundle).utf8).write(to: dir.appendingPathComponent("sleep.csv"))
        try Data(try CSVExporter.workouts(bundle).utf8).write(to: dir.appendingPathComponent("workouts.csv"))
        for w in bundle.workouts {
            let name = "workout-\(w.watchWorkoutId)"
            if let gpx = try GPXExporter.export(w) { try Data(gpx.utf8).write(to: dir.appendingPathComponent(name + ".gpx")) }
            try FITEncoder.encodeActivity(w).write(to: dir.appendingPathComponent(name + ".fit"))
        }
        log("exported \(samples.count) samples, \(bundle.sleep.count) sleep, \(bundle.workouts.count) workouts (last \(Int(days)) d)")
    }
    ok = outcome.failedStreams.isEmpty
} catch {
    log("watchsync error: \(error)")
}
StdioTransport.write(["op": "done", "ok": ok])
exit(ok ? 0 : 1)

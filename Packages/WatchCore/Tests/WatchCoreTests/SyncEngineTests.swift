import XCTest
@testable import WatchCore

/// A transport that answers from a script: (service, command) -> replies in order. Records every request.
final class ScriptedTransport: WatchTransport {
    var replies: [String: [[UInt8]]] = [:]
    var failing: Set<String> = []
    private(set) var requests: [(service: UInt8, command: UInt8, body: [UInt8])] = []
    private(set) var sent: [(service: UInt8, command: UInt8, body: [UInt8])] = []
    private var handlers: [UInt8: (IncomingPacket) -> Bool] = [:]

    static func key(_ s: UInt8, _ c: UInt8) -> String { String(format: "%02X/%02X", s, c) }

    func request(service: UInt8, command: UInt8, body: [UInt8], timeout: TimeInterval) async throws -> [UInt8] {
        requests.append((service, command, body))
        let k = Self.key(service, command)
        if failing.contains(k) { throw SyncError.timeout(k) }
        guard var queue = replies[k], !queue.isEmpty else { throw SyncError.timeout(k) }
        let reply = queue.removeFirst()
        replies[k] = queue
        return reply
    }

    /// Packets the "watch" pushes after each send of (service, command), in order of sends
    var packetsAfterSend: [String: [[IncomingPacket]]] = [:]

    func send(service: UInt8, command: UInt8, body: [UInt8], encrypt: Bool) async throws {
        sent.append((service, command, body))
        let k = Self.key(service, command)
        guard var queue = packetsAfterSend[k], !queue.isEmpty else { return }
        let packets = queue.removeFirst()
        packetsAfterSend[k] = queue
        for p in packets { _ = handlers[p.service]?(p) }
    }

    func setPacketHandler(service: UInt8, _ handler: ((IncomingPacket) -> Bool)?) {
        handlers[service] = handler
    }
}

final class SyncEngineTests: XCTestCase {
    let device = DeviceRef(model: "HUAWEI WATCH GT 7", firmware: "6.1.0.125(SP8C00M00)", deviceKey: "fixture")

    struct Fitness: Decodable {
        let captured_at: Int
        let motion_count_response: String
        let motion: [String]
        let sleep_count_response: String
        let sleep: [String]
    }

    func fixture() throws -> Fitness {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "gt7-6.1.0.125-fitness-awake", withExtension: "json",
                                                  subdirectory: "Fixtures"))
        return try JSONDecoder().decode(Fitness.self, from: Data(contentsOf: url))
    }

    /// The fitness commands the real GT 7 listed (SupportedCommands for service 0x07), nothing else
    var fitnessOnly: WatchCapabilities {
        WatchCapabilities(commands: [0x07: [0x01, 0x02, 0x03, 0x0A, 0x0B, 0x0C, 0x0D]])
    }

    func scripted(_ f: Fitness) -> ScriptedTransport {
        let t = ScriptedTransport()
        t.replies[ScriptedTransport.key(0x07, 0x0A)] = [Bytes.fromHex(f.motion_count_response)!]
        t.replies[ScriptedTransport.key(0x07, 0x0B)] = f.motion.map { Bytes.fromHex($0)! }
        t.replies[ScriptedTransport.key(0x07, 0x0C)] = [Bytes.fromHex(f.sleep_count_response)!]
        t.replies[ScriptedTransport.key(0x07, 0x0D)] = f.sleep.map { Bytes.fromHex($0)! }
        return t
    }

    func testRealWatchReplayProducesOnlyTheRealReading() async throws {
        let f = try fixture()
        let t = scripted(f)
        let now = Date(timeIntervalSince1970: TimeInterval(f.captured_at))
        let engine = SyncEngine(transport: t, device: device, config: SyncConfig(capabilities: fitnessOnly), cursors: [], now: now)
        let out = await engine.run()

        XCTAssertEqual(out.completedStreams, [.motion, .sleepLegacy])
        XCTAssertEqual(out.failedStreams, [:])
        XCTAssertEqual(out.batch.samples.map(\.kind), [.oxygenSaturation])
        XCTAssertEqual(out.batch.samples.first?.value, 97)
        XCTAssertTrue(out.batch.sleep.isEmpty)
        XCTAssertEqual(Set(out.cursors.map(\.stream)), [.motion, .sleepLegacy])
        XCTAssertTrue(out.cursors.allSatisfy { $0.lastEnd == now })
        // Two motion pages requested (count 2), one sleep page (count 1)
        XCTAssertEqual(t.requests.filter { $0.command == 0x0B }.count, 2)
        XCTAssertEqual(t.requests.filter { $0.command == 0x0D }.count, 1)
    }

    func testStreamsTheWatchDoesNotListAreSkippedNotFailed() async throws {
        let t = scripted(try fixture())
        let out = await SyncEngine(transport: t, device: device, config: SyncConfig(capabilities: fitnessOnly), cursors: []).run()
        XCTAssertNotNil(out.skippedStreams[.workouts])
        XCTAssertNotNil(out.skippedStreams[.dictionary])
        XCTAssertNotNil(out.skippedStreams[.truSleep])
        XCTAssertNotNil(out.skippedStreams[.stress])
        XCTAssertFalse(t.requests.contains { $0.service == 0x17 }, "no workout request without 0x17 support")
    }

    func testFirstSyncAsksForEverythingThenIncrementalUsesCursorMinusOverlap() async throws {
        let f = try fixture()
        let now = Date(timeIntervalSince1970: TimeInterval(f.captured_at))
        var config = SyncConfig(capabilities: fitnessOnly)
        config.streams = [.motion]

        let first = scripted(f)
        _ = await SyncEngine(transport: first, device: device, config: config, cursors: [], now: now).run()
        XCTAssertEqual(first.requests.first?.body, FitnessRequest.countBody(start: FitnessRequest.defaultStartEpoch, end: f.captured_at))

        let cursor = SyncCursor(stream: .motion, lastEnd: now.addingTimeInterval(-86_400))
        let second = scripted(f)
        _ = await SyncEngine(transport: second, device: device, config: config, cursors: [cursor], now: now).run()
        let expectedStart = f.captured_at - 86_400 - Int(config.overlap)
        XCTAssertEqual(second.requests.first?.body, FitnessRequest.countBody(start: expectedStart, end: f.captured_at))
    }

    func testAFailingStreamKeepsItsCursorAndDoesNotStopTheOthers() async throws {
        let t = scripted(try fixture())
        t.failing = [ScriptedTransport.key(0x07, 0x0B)]
        let out = await SyncEngine(transport: t, device: device, config: SyncConfig(capabilities: fitnessOnly), cursors: []).run()
        XCTAssertNotNil(out.failedStreams[.motion])
        XCTAssertEqual(out.completedStreams, [.sleepLegacy])
        XCTAssertFalse(out.cursors.contains { $0.stream == .motion }, "a failed stream must be retried from its old cursor")
        XCTAssertTrue(out.batch.samples.isEmpty)
    }

    func testReplayingTheSameDataTwiceYieldsIdenticalSyncIDs() async throws {
        let f = try fixture()
        let now = Date(timeIntervalSince1970: TimeInterval(f.captured_at))
        let a = await SyncEngine(transport: scripted(f), device: device, config: SyncConfig(capabilities: fitnessOnly), cursors: [], now: now).run()
        let b = await SyncEngine(transport: scripted(f), device: device, config: SyncConfig(capabilities: fitnessOnly), cursors: [],
                                 now: now.addingTimeInterval(3600)).run()
        XCTAssertEqual(a.batch.samples.map(\.syncID), b.batch.samples.map(\.syncID))
    }

    func testRealGT7EmptyFilesAndLateCompleteReplyAreNotErrors() async throws {
        // Real decrypted 0x2C packets from a GT 7 (6.1.0.125) with no sleep and no stress recorded yet: each init is
        // answered with size 0 and status 0x23281, and the reply to our "complete" arrives after the next init.
        func pkt(_ c: UInt8, _ hex: String) -> IncomingPacket { IncomingPacket(service: 0x2C, command: c, body: Bytes.fromHex(hex)!) }
        let sleepInitReply = pkt(0x01, "010d73657175656e63655f646174610201160404000000000301167f0400023281")
        let lateComplete = pkt(0x06, "7f04000186a0010116")
        let rriInitReply = pkt(0x01, "010f7272697371695f646174612e62696e0201100404000000000301107f0400023281")

        let t = ScriptedTransport()
        t.packetsAfterSend[ScriptedTransport.key(0x2C, 0x01)] = [[sleepInitReply], [lateComplete, rriInitReply]]
        var caps = WatchCapabilities(commands: [0x20: [0x09]], expandBits: [WatchCapabilities.Bit.dictSleepSync])
        caps.rriNewSync = true
        var config = SyncConfig(capabilities: caps)
        config.streams = [.truSleep, .stress]
        let out = await SyncEngine(transport: t, device: device, config: config, cursors: []).run()

        XCTAssertEqual(out.failedStreams, [:])
        XCTAssertEqual(out.completedStreams, [.truSleep, .stress])
        XCTAssertTrue(out.batch.sleep.isEmpty)
        XCTAssertTrue(out.batch.samples.isEmpty)
        XCTAssertTrue(out.batch.warnings.isEmpty, "an empty file is not a malformed file: \(out.batch.warnings)")
        XCTAssertEqual(t.sent.map { ScriptedTransport.key($0.service, $0.command) }, ["2C/01", "2C/06", "2C/01", "2C/06"])
    }

    func testCapabilityBitmapDecoding() {
        // byte 0 bit 0 -> 0, byte 1 bit 3 -> 11, byte 29 bit 3 -> 235 (HRV)
        var bytes = [UInt8](repeating: 0, count: 30)
        bytes[0] = 0x01
        bytes[1] = 0x08
        bytes[29] = 0x08
        XCTAssertEqual(WatchCapabilities.bits(fromExpandBitmap: bytes), [0, 11, 235])
    }

    func testPacketQueueTimesOut() async {
        let q = PacketQueue()
        do {
            _ = try await q.next(timeout: 0.05, label: "x")
            XCTFail("expected timeout")
        } catch {
            XCTAssertEqual(error as? SyncError, .timeout("x"))
        }
        q.push(IncomingPacket(service: 1, command: 2, body: [3]))
        let p = try? await q.next(timeout: 1, label: "y")
        XCTAssertEqual(p?.body, [3])
    }
}

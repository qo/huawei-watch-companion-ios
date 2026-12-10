import XCTest
@testable import WatchCore

/// Dictionary decoding and the P2P exchange, driven end to end with synthetic messages (Gadgetbridge
/// HuaweiP2PDataDictionarySyncService, dictionarysync/*.java). Class ids and type ids are the Java constants.
final class DictionarySyncTests: XCTestCase {

    private let device = DeviceRef(model: "HUAWEI WATCH GT 7", firmware: "6.1.0.125(SP8C00M00)",
                                   deviceKey: "0123456789abcdef")
    private let service = HuaweiDictionarySync.servicePackage
    private let module = HuaweiDictionarySync.module
    private let pingPackage = HuaweiDictionarySync.pingPackage

    // MARK: Decoding

    func testClassIdsAreVariableWidthBigEndian() {
        XCTAssertEqual(HuaweiDictionaryDecoder.classBytes(500044), [0x07, 0xA1, 0x4C])     // HRV
        XCTAssertEqual(HuaweiDictionaryDecoder.classBytes(200003), [0x03, 0x0D, 0x43])     // altitude
        XCTAssertEqual(HuaweiDictionaryDecoder.classBytes(10), [10])
        XCTAssertEqual(HuaweiDictionaryDecoder.classBytes(0), [0])
        XCTAssertEqual(HuaweiDictionaryDecoder.classBytes(300), [0x01, 0x2C])
    }

    func testValueDecodingAcceptsDoubleAndFloatOnly() {
        XCTAssertEqual(HuaweiDictionaryDecoder.number(Bytes.bigEndian(Double(42.5).bitPattern)), 42.5)
        XCTAssertEqual(HuaweiDictionaryDecoder.number(Bytes.bigEndian(Float(19.5).bitPattern)), 19.5)
        // Gadgetbridge returns 0.0 for other lengths; that would be a fabricated reading, so it is nil here
        XCTAssertNil(HuaweiDictionaryDecoder.number([0x01, 0x02, 0x03]))
    }

    func testHrvSkinTemperatureAndAltitudeRanges() {
        func entry(_ cls: Int, _ dataType: Int, _ value: Double, tag: UInt8 = 0x0A, start: Int64 = 1_000_000) -> HuaweiDictEntry {
            HuaweiDictEntry(dictClass: cls, startMillis: start, endMillis: 0, modifyMillis: 0,
                            values: [HuaweiDictValue(dataType: dataType, tag: tag, bytes: Bytes.bigEndian(value.bitPattern))])
        }
        let entries = [
            entry(HuaweiDictionaryClass.heartRateVariability, HuaweiDictionaryClass.DataType.hrvRMSSD, 42.5),
            entry(HuaweiDictionaryClass.heartRateVariability, HuaweiDictionaryClass.DataType.hrvRMSSD, 250),   // out of range
            entry(HuaweiDictionaryClass.skinTemperature, HuaweiDictionaryClass.DataType.skinTemperature, 19),   // below 20
            entry(HuaweiDictionaryClass.skinTemperature, HuaweiDictionaryClass.DataType.skinTemperature, 33.2),
            entry(HuaweiDictionaryClass.altitude, HuaweiDictionaryClass.DataType.altitude, -1500),              // below -1000
            entry(HuaweiDictionaryClass.altitude, HuaweiDictionaryClass.DataType.altitude, 350.5),
            entry(HuaweiDictionaryClass.emotion, 500031195, 1)                                                  // raw only
        ]
        let samples = HuaweiDictionaryDecoder.samples(for: entries, device: device)
        XCTAssertEqual(samples.map(\.kind), [.hrvRMSSD, .skinTemperature, .altitude])
        XCTAssertEqual(samples.map(\.value), [42.5, 33.2, 350.5])
        XCTAssertEqual(samples.map(\.origin), ["p2p.dict.hrv", "p2p.dict.skin_temperature", "p2p.dict.altitude"])
        XCTAssertEqual(samples[0].start, Date(timeIntervalSince1970: 1000))
    }

    func testValueOnTagElevenIsNotUsedAndWrongLengthDropsTheReading() {
        let tag11 = HuaweiDictEntry(dictClass: HuaweiDictionaryClass.heartRateVariability, startMillis: 1000,
                                    endMillis: 0, modifyMillis: 0,
                                    values: [HuaweiDictValue(dataType: HuaweiDictionaryClass.DataType.hrvRMSSD,
                                                             tag: 0x0B, bytes: Bytes.bigEndian(Double(40).bitPattern))])
        let badLength = HuaweiDictEntry(dictClass: HuaweiDictionaryClass.heartRateVariability, startMillis: 1000,
                                        endMillis: 0, modifyMillis: 0,
                                        values: [HuaweiDictValue(dataType: HuaweiDictionaryClass.DataType.hrvRMSSD,
                                                                 tag: 0x0A, bytes: [0x00, 0x01])])
        XCTAssertTrue(HuaweiDictionaryDecoder.samples(for: [tag11, badLength], device: device).isEmpty)
    }

    func testSleepApneaLevelIsRawOnly() {
        let entry = HuaweiDictEntry(dictClass: HuaweiDictionaryClass.sleepApnea, startMillis: 1000, endMillis: 0,
                                    modifyMillis: 0,
                                    values: [HuaweiDictValue(dataType: HuaweiDictionaryClass.DataType.sleepApneaLevel,
                                                             tag: 0x0A, bytes: Bytes.bigEndian(Double(3).bitPattern))])
        XCTAssertEqual(HuaweiDictionaryDecoder.sleepApneaLevel(entry), 3)
        XCTAssertTrue(HuaweiDictionaryDecoder.samples(for: [entry], device: device).isEmpty)
    }

    // MARK: Exchange

    private func dictionaryPayload(operation: UInt32, dictClass: UInt32, blocks: [WireTLV]) -> [UInt8] {
        var page = WireTLV().with(0x01, u32: operation).with(0x02, u32: dictClass)
        for b in blocks { page = page.with(0x83, nested: b) }
        return [0x01] + page.serialize()
    }

    /// One entry with a HRV value (type 500044831, tag 0x0A) and times start, end, modify.
    private func hrvBlock(start: Int64, end: Int64, modify: Int64, value: Double) -> WireTLV {
        let v = WireTLV().with(0x09, u32: 500044831).with(0x0a, Bytes.bigEndian(value.bitPattern))
        let item = WireTLV()
            .with(0x05, Bytes.bigEndian(start))
            .with(0x06, Bytes.bigEndian(end))
            .with(0x0c, Bytes.bigEndian(modify))
            .with(0x87, nested: WireTLV().with(0x88, nested: v))
        return WireTLV().with(0x84, nested: item)
    }

    private func dataCommand(seq: UInt16, payload: [UInt8]) -> HuaweiP2PCommand {
        HuaweiP2PCommand(kind: HuaweiP2PKind.data, sequence: seq, source: service, destination: module,
                         data: payload)
    }

    /// The real GT 7 answers our ping with kind 3 (ack), see testRealGT7PingReplyStartsTheSync
    private func pingReply(seq: UInt16, code: Int) -> HuaweiP2PCommand {
        HuaweiP2PCommand(kind: HuaweiP2PKind.ack, sequence: seq, source: service, destination: pingPackage, code: code)
    }

    func testRealGT7PingReplyStartsTheSync() throws {
        // Decrypted 34/01 body from a HUAWEI WATCH GT 7, firmware 6.1.0.125 (tools/pc/bridge.py, 2026-12-10)
        let body = Bytes.fromHex("01010302020001031868772e77617463682e6865616c74682e66696c6573796e630411636f6d2e6875617765692e6865616c74680801ca")!
        let reply = try HuaweiP2PCommand(parsing: body)
        XCTAssertEqual(reply.kind, HuaweiP2PKind.ack)
        XCTAssertEqual(reply.code, 0xCA)
        var sync = HuaweiDictionarySync(device: device, classes: [500044])
        _ = sync.begin()
        let step = sync.receive(reply, nowMillis: 1)
        XCTAssertEqual(step.commands.count, 1, "0xCA ping reply must start the first class request")
        XCTAssertEqual(step.commands.first?.kind, HuaweiP2PKind.data)
    }

    func testPingReplyWithKindPingIsAlsoAccepted() {
        var sync = HuaweiDictionarySync(device: device, classes: [500044])
        _ = sync.begin()
        let reply = HuaweiP2PCommand(kind: HuaweiP2PKind.ping, sequence: 1, source: service, destination: pingPackage, code: 0xCA)
        XCTAssertEqual(sync.receive(reply, nowMillis: 1).commands.first?.kind, HuaweiP2PKind.data)
    }

    func testFullExchangeHrvThenEmptyPagesThenComplete() throws {
        var sync = HuaweiDictionarySync(device: device, classes: [500044, 400012],
                                        lastSynced: [500044: 1_000_000])
        let ping = sync.begin()
        XCTAssertEqual(ping.commands.count, 1)
        XCTAssertEqual(ping.commands[0].kind, HuaweiP2PKind.ping)
        XCTAssertEqual(ping.commands[0].source, pingPackage)
        XCTAssertEqual(ping.commands[0].destination, service)
        XCTAssertEqual(ping.commands[0].sequence, 1)

        // Ping answered with 0xCA: the first class request, start = cursor + 1000 ms, now = 5_000_000 ms
        let first = sync.receive(pingReply(seq: 1, code: 0xCA), nowMillis: 5_000_000)
        XCTAssertEqual(first.commands.count, 1)
        let request = first.commands[0]
        XCTAssertEqual(request.kind, HuaweiP2PKind.data)
        XCTAssertEqual(request.source, module)
        XCTAssertEqual(request.destination, service)
        XCTAssertEqual(request.sourceFingerprint, "UniteDeviceManagement")
        XCTAssertEqual(request.destinationFingerprint, "SystemApp")
        XCTAssertEqual(request.sequence, 2)
        let payload = try XCTUnwrap(request.data)
        XCTAssertEqual(payload.first, 0x01)
        let tlv = try WireTLV(parsing: Array(payload.dropFirst()))
        XCTAssertEqual(tlv.bytes(0x01), [0x01])
        XCTAssertEqual(tlv.bytes(0x02), [0x07, 0xA1, 0x4C])
        XCTAssertEqual(tlv.bytes(0x05), Bytes.bigEndian(Int64(1_001_000)))
        XCTAssertEqual(tlv.bytes(0x06), Bytes.bigEndian(Int64(5_000_000)))
        XCTAssertEqual(tlv.bytes(0x0D), [0x01])

        // The watch answers with one HRV entry. The ack comes first, then the next page from max(end, modify) + 1000.
        let hrvPage = dictionaryPayload(operation: 1, dictClass: 500044,
                                        blocks: [hrvBlock(start: 1_001_000, end: 1_001_500, modify: 1_001_600, value: 42.5)])
        let page1 = sync.receive(dataCommand(seq: 77, payload: hrvPage), nowMillis: 5_000_000)
        XCTAssertEqual(page1.commands.count, 2)
        let ack = page1.commands[0]
        XCTAssertEqual(ack.kind, HuaweiP2PKind.ack)
        XCTAssertEqual(ack.sequence, 77)
        XCTAssertEqual(ack.source, module)
        XCTAssertEqual(ack.destination, service)
        XCTAssertEqual(ack.code, 0xCF)
        let nextPage = page1.commands[1]
        XCTAssertEqual(nextPage.sequence, 3)
        let nextTLV = try WireTLV(parsing: Array(try XCTUnwrap(nextPage.data).dropFirst()))
        XCTAssertEqual(nextTLV.bytes(0x02), [0x07, 0xA1, 0x4C])
        XCTAssertEqual(nextTLV.bytes(0x05), Bytes.bigEndian(Int64(1_002_600)))

        let hrvSample = try XCTUnwrap(page1.events.compactMap { event -> [HealthSample]? in
            if case .samples(_, let s) = event { return s }
            return nil
        }.first?.first)
        XCTAssertEqual(hrvSample.kind, .hrvRMSSD)
        XCTAssertEqual(hrvSample.value, 42.5)
        XCTAssertEqual(hrvSample.start, Date(timeIntervalSince1970: 1001.0))
        XCTAssertEqual(hrvSample.end, Date(timeIntervalSince1970: 1001.5))
        XCTAssertEqual(hrvSample.origin, "p2p.dict.hrv")
        XCTAssertEqual(page1.events.count, 2)
        if case .entries(let cls, let entries) = page1.events[0] {
            XCTAssertEqual(cls, 500044)
            XCTAssertEqual(entries.count, 1)
        } else {
            XCTFail("expected raw entries first")
        }

        // An empty page for HRV moves on to skin temperature, which has no cursor: start 0 is sent as is
        let emptyHRV = dictionaryPayload(operation: 1, dictClass: 500044, blocks: [])
        let toSkin = sync.receive(dataCommand(seq: 78, payload: emptyHRV), nowMillis: 6_000_000)
        XCTAssertEqual(toSkin.commands.count, 2)
        let skinTLV = try WireTLV(parsing: Array(try XCTUnwrap(toSkin.commands[1].data).dropFirst()))
        XCTAssertEqual(skinTLV.bytes(0x02), [0x06, 0x1A, 0x8C])     // 400012 skin temperature
        XCTAssertEqual(skinTLV.bytes(0x05), Bytes.bigEndian(Int64(0)))
        XCTAssertEqual(skinTLV.bytes(0x06), Bytes.bigEndian(Int64(6_000_000)))

        // The last class ends with an empty page: complete
        let emptySkin = dictionaryPayload(operation: 1, dictClass: 400012, blocks: [])
        let done = sync.receive(dataCommand(seq: 79, payload: emptySkin), nowMillis: 7_000_000)
        XCTAssertEqual(done.commands.map(\.kind), [HuaweiP2PKind.ack])
        XCTAssertEqual(done.events.last, .finished(complete: true))
    }

    func testServiceNotAvailableFinishesIncomplete() {
        var sync = HuaweiDictionarySync(device: device, classes: [500044])
        _ = sync.begin()
        let step = sync.receive(pingReply(seq: 1, code: 0x00), nowMillis: 1)
        XCTAssertTrue(step.commands.isEmpty)
        XCTAssertEqual(step.events.last, .finished(complete: false))
    }

    func testEmptyClassListFinishesIncompleteAfterPing() {
        var sync = HuaweiDictionarySync(device: device, classes: [])
        _ = sync.begin()
        XCTAssertEqual(sync.receive(pingReply(seq: 1, code: 0xCA), nowMillis: 1).events, [.finished(complete: false)])
    }

    func testOnlyTheClassInFlightIsHandledButEveryDataCommandIsAcked() {
        var sync = HuaweiDictionarySync(device: device, classes: [500044])
        _ = sync.begin()
        _ = sync.receive(pingReply(seq: 1, code: 0xCA), nowMillis: 1)

        let stray = dictionaryPayload(operation: 1, dictClass: 200003, blocks: [])
        let step = sync.receive(dataCommand(seq: 40, payload: stray), nowMillis: 2)
        XCTAssertEqual(step.commands.map(\.kind), [HuaweiP2PKind.ack])
        XCTAssertEqual(step.commands[0].sequence, 40)
        XCTAssertTrue(step.events.isEmpty)
    }

    func testWatchPingIsAckedAndOtherPackagesAreIgnored() {
        var sync = HuaweiDictionarySync(device: device, classes: [500044])
        let watchPing = HuaweiP2PCommand(kind: HuaweiP2PKind.ping, sequence: 50, source: service, destination: module)
        let acked = sync.receive(watchPing, nowMillis: 1)
        XCTAssertEqual(acked.commands.map(\.kind), [HuaweiP2PKind.ack])
        XCTAssertEqual(acked.commands[0].sequence, 50)
        XCTAssertEqual(acked.commands[0].code, 0xCF)

        let foreign = HuaweiP2PCommand(kind: HuaweiP2PKind.data, sequence: 9, source: "other.package", destination: module,
                                       data: [0x01])
        XCTAssertEqual(sync.receive(foreign, nowMillis: 1), HuaweiDictionarySync.Step())
    }

    func testZeroCursorSendsZeroStartAndNoOffset() throws {
        var sync = HuaweiDictionarySync(device: device, classes: [500044], lastSynced: [500044: 0])
        _ = sync.begin()
        let first = sync.receive(pingReply(seq: 1, code: 0xCA), nowMillis: 9)
        let tlv = try WireTLV(parsing: Array(try XCTUnwrap(first.commands[0].data).dropFirst()))
        XCTAssertEqual(tlv.bytes(0x05), Bytes.bigEndian(Int64(0)))
    }

    func testPageWithMissingStartTimeEndsTheSyncIncomplete() {
        var sync = HuaweiDictionarySync(device: device, classes: [500044])
        _ = sync.begin()
        _ = sync.receive(pingReply(seq: 1, code: 0xCA), nowMillis: 1)
        // Entry without its start time (tag 0x05)
        let item = WireTLV().with(0x06, Bytes.bigEndian(Int64(2)))
        let block = WireTLV().with(0x84, nested: item)
        let bad = dictionaryPayload(operation: 1, dictClass: 500044, blocks: [block])
        let step = sync.receive(dataCommand(seq: 5, payload: bad), nowMillis: 2)
        XCTAssertEqual(step.events.last, .finished(complete: false))
    }
}

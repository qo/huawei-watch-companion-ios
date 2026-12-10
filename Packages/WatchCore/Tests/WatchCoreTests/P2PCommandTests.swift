import XCTest
@testable import WatchCore

/// Expected bytes come from Gadgetbridge's P2P.P2PCommand.Request (tags 01..08, fingerprints only for data commands,
/// code only for acks) and HuaweiP2PSubMsg (36-byte little-endian header).
final class P2PCommandTests: XCTestCase {

    func testPingRequestHasNoFingerprintsOrCode() {
        let ping = HuaweiP2PCommand(kind: HuaweiP2PKind.ping, sequence: 5, source: "a", destination: "b",
                                    sourceFingerprint: "ignored", destinationFingerprint: "ignored")
        // 01 01 01 | 02 02 00 05 | 03 01 61 | 04 01 62
        XCTAssertEqual(ping.requestBody().serialize(),
                       [0x01, 0x01, 0x01, 0x02, 0x02, 0x00, 0x05, 0x03, 0x01, 0x61, 0x04, 0x01, 0x62])
    }

    func testDataRequestCarriesFingerprintsAndPayload() {
        let data = HuaweiP2PCommand(kind: HuaweiP2PKind.data, sequence: 0x0102, source: "s", destination: "d",
                                    sourceFingerprint: "F1", destinationFingerprint: "F2", data: [0xAA])
        // 01 01 02 | 02 02 01 02 | 03 01 73 | 04 01 64 | 05 02 46 31 | 06 02 46 32 | 07 01 AA
        XCTAssertEqual(data.requestBody().serialize(),
                       [0x01, 0x01, 0x02, 0x02, 0x02, 0x01, 0x02, 0x03, 0x01, 0x73, 0x04, 0x01, 0x64,
                        0x05, 0x02, 0x46, 0x31, 0x06, 0x02, 0x46, 0x32, 0x07, 0x01, 0xAA])
    }

    func testEmptyPayloadIsOmitted() {
        let data = HuaweiP2PCommand(kind: HuaweiP2PKind.data, sequence: 1, source: "s", destination: "d", data: [])
        XCTAssertFalse(data.requestBody().contains(0x07))
    }

    func testAckRequestCarriesCodeAsFourByteInt() {
        let ack = HuaweiP2PCommand(kind: HuaweiP2PKind.ack, sequence: 9, source: "s", destination: "d",
                                   code: 0xCF)
        // 01 01 03 | 02 02 00 09 | 03 01 73 | 04 01 64 | 08 04 00 00 00 CF
        XCTAssertEqual(ack.requestBody().serialize(),
                       [0x01, 0x01, 0x03, 0x02, 0x02, 0x00, 0x09, 0x03, 0x01, 0x73, 0x04, 0x01, 0x64,
                        0x08, 0x04, 0x00, 0x00, 0x00, 0xCF])
    }

    func testResponseParsesAllTags() throws {
        let body = WireTLV()
            .with(0x01, byte: 2).with(0x02, u16: 9).with(0x03, string: "s").with(0x04, string: "d")
            .with(0x07, [1, 2, 3]).with(0x08, u32: 0xCF)
            .serialize()
        let r = try HuaweiP2PCommand(parsing: body)
        XCTAssertEqual(r.kind, 2)
        XCTAssertEqual(r.sequence, 9)
        XCTAssertEqual(r.source, "s")
        XCTAssertEqual(r.destination, "d")
        XCTAssertEqual(r.data, [1, 2, 3])
        XCTAssertEqual(r.code, 0xCF)
        XCTAssertNil(r.sourceFingerprint)
    }

    func testResponseCodeAsSingleByteIsUnsigned() throws {
        let body = WireTLV().with(0x01, byte: 1).with(0x02, u16: 1).with(0x03, string: "s").with(0x04, string: "d")
            .with(0x08, byte: 0xCA).serialize()
        XCTAssertEqual(try HuaweiP2PCommand(parsing: body).code, 0xCA)
    }

    func testResponseWithoutRequiredTagThrows() {
        let body = WireTLV().with(0x01, byte: 1).with(0x02, u16: 1).with(0x03, string: "s").serialize()
        XCTAssertThrowsError(try HuaweiP2PCommand(parsing: body))
    }

    // MARK: Sub-message framing

    func testSubMsgSerializesThirtySixByteHeaderLittleEndian() {
        let msg = HuaweiP2PSubMsg(type: 5, messageId: 1, data: [9, 8])
        let expectedHeader: [UInt8] = [5, 0, 0, 0,  1, 0, 0, 0,  38, 0, 0, 0,  0, 0, 0, 0,  1, 0, 0, 0]
        let padding = [UInt8](repeating: 0, count: 16)
        XCTAssertEqual(msg.serialized(), expectedHeader + padding + [9, 8])
        XCTAssertEqual(msg.serialized().count, 38)
    }

    func testSubMsgRoundTrip() throws {
        let msg = HuaweiP2PSubMsg(type: 6, messageId: 77, data: [1, 2, 3, 4])
        let parsed = try HuaweiP2PSubMsg(parsing: msg.serialized())
        XCTAssertEqual(parsed.type, 6)
        XCTAssertEqual(parsed.version, 1)
        XCTAssertEqual(parsed.messageId, 77)
        XCTAssertEqual(parsed.totalLength, 40)
        XCTAssertEqual(parsed.data, [1, 2, 3, 4])
    }

    func testSubMsgHeaderOnlyHasNoPayload() throws {
        var bytes = HuaweiP2PSubMsg(type: 2, messageId: 3, data: []).serialized()
        XCTAssertEqual(bytes.count, 36)
        bytes[8] = 36                       // totalLength = header only
        XCTAssertEqual(try HuaweiP2PSubMsg(parsing: bytes).data, [])
    }

    func testSubMsgShortHeaderAndShortPayloadThrow() {
        XCTAssertThrowsError(try HuaweiP2PSubMsg(parsing: [UInt8](repeating: 0, count: 20)))
        var bytes = HuaweiP2PSubMsg(type: 2, messageId: 3, data: [1, 2]).serialized()
        bytes.removeLast()                  // payload now shorter than totalLength says
        XCTAssertThrowsError(try HuaweiP2PSubMsg(parsing: bytes))
    }

    func testSubMsgSequenceStartsAtOneAndWrapsAtAMillion() {
        var seq = HuaweiP2PSubMsgSequence()
        XCTAssertEqual(seq.next(), 1)
        XCTAssertEqual(seq.next(), 2)
        var last = 0
        for _ in 0..<999_997 { last = seq.next() }   // counter is at 2, so this reaches 999_999
        XCTAssertEqual(last, 999_999)
        XCTAssertEqual(seq.next(), 0)
    }
}

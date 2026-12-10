import XCTest
@testable import WatchCore

final class WireAndModelTests: XCTestCase {
    func testVarIntRoundTrip() {
        for v in [0, 1, 0x7F, 0x80, 0x3FFF, 0x4000, 1_000_000] {
            let e = WireVarInt.encode(v)
            XCTAssertEqual(WireVarInt.decode(e, at: 0)?.value, v)
            XCTAssertEqual(WireVarInt.decode(e, at: 0)?.size, e.count)
        }
        XCTAssertEqual(WireVarInt.encode(0x80), [0x81, 0x00])
    }

    func testTLVRoundTripAndNesting() throws {
        let inner = WireTLV().with(0x01, byte: 7).with(0x02, u32: 0x01020304)
        let outer = WireTLV().with(0x81, nested: inner).with(0x03, string: "GT7")
        let parsed = try WireTLV(parsing: outer.serialize())
        XCTAssertEqual(try parsed.nested(0x81)?.int(0x02), 0x01020304)
        XCTAssertEqual(parsed.string(0x03), "GT7")
        XCTAssertEqual(parsed.shape, "81:9 03:3")
    }

    func testTLVTrailingZeroAndErrors() throws {
        XCTAssertEqual(try WireTLV(parsing: [0x01, 0x01, 0x05, 0x00]).int(0x01), 5)
        XCTAssertThrowsError(try WireTLV(parsing: [0x01, 0x05, 0x00]))
    }

    func testSignedInt() throws {
        let t = WireTLV().with(0x01, [0xFF, 0xFE]).with(0x02, [0x80])
        XCTAssertEqual(t.signedInt(0x01), -2)
        XCTAssertEqual(t.signedInt(0x02), -128)
        XCTAssertEqual(t.int(0x01), 0xFFFE)
    }

    func testSHA256KnownVectors() {
        XCTAssertEqual(SHA256Digest.hex(""), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(SHA256Digest.hex("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(SHA256Digest.hex(String(repeating: "a", count: 1000)),
                       "41edece42d63e8d9bf515a9ba6932e1c20cbc9f5a5d134645adb5db1b9737ea3")
    }

    func testSyncIDDeterministicAndDistinct() {
        let dev = DeviceRef(model: "HUAWEI WATCH GT 7", firmware: "6.1.0.125", deviceKey: DeviceRef.key(forSerial: "TEST"))
        let t = Date(timeIntervalSince1970: 1_796_000_000)
        let a = HealthSample(kind: .heartRate, start: t, value: 60, origin: "test", device: dev)
        let b = HealthSample(kind: .heartRate, start: t, value: 61, origin: "test2", device: dev)
        let c = HealthSample(kind: .heartRate, start: t.addingTimeInterval(60), value: 60, origin: "test", device: dev)
        XCTAssertEqual(a.syncID, b.syncID, "same measurement slot -> same ID (re-sync replaces, never duplicates)")
        XCTAssertNotEqual(a.syncID, c.syncID)
        XCTAssertEqual(a.syncID.count, 32)
        XCTAssertFalse(dev.deviceKey.contains("TEST"))
    }

    func testByteReader() throws {
        var r = ByteReader([0x00, 0x01, 0xFF, 0xFF, 0xFF, 0xFE, 0x02, 0x01])
        XCTAssertEqual(try r.u16(), 1)
        XCTAssertEqual(try r.i32(), -2)
        r.littleEndian = true
        XCTAssertEqual(try r.u16(), 0x0102)
        XCTAssertThrowsError(try r.u8())
    }
}

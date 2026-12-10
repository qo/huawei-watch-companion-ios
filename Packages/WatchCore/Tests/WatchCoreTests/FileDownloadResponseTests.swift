import XCTest
@testable import WatchCore

/// Response parsers on hand-built decrypted bodies. Layouts come from the Java named in each comment.
final class FileDownloadResponseTests: XCTestCase {

    private func ascii(_ s: String) -> [UInt8] { Array(s.utf8) }

    // FileDownloadService0A.java:121-125: tag 0x01 holds the names separated by ";".
    // 01 0B "a.bin;b.bin" (11 bytes).
    func testLegacyFileNamesDirectTag() throws {
        let body: [UInt8] = [0x01, 0x0B] + ascii("a.bin;b.bin")
        XCTAssertEqual(try HuaweiFileDownloadResponses.legacyFileNames(body), ["a.bin", "b.bin"])
    }

    // FileDownloadService0A.java:124: without 0x01, the GPS list is at 8B{8C{0D}}.
    // 0D 09 "1_gps.bin" (11 bytes) -> 8C 0B (13 bytes) -> 8B 0D (15 bytes).
    func testLegacyFileNamesGpsNested() throws {
        let body: [UInt8] = [0x8B, 0x0D, 0x8C, 0x0B, 0x0D, 0x09] + ascii("1_gps.bin")
        XCTAssertEqual(try HuaweiFileDownloadResponses.legacyFileNames(body), ["1_gps.bin"])
    }

    func testLegacyFileNamesMissingTagThrows() {
        XCTAssertThrowsError(try HuaweiFileDownloadResponses.legacyFileNames([0x02, 0x01, 0x00]))
    }

    // FileDownloadService0A.java:167-171: 04 maxBlockSize (short), 05 timeout (short).
    // 04 02 04 00 -> 0x0400 = 1024; 05 02 00 1E -> 30. Version 01 is optional here.
    func testLegacyParametersBytes() throws {
        let p = try HuaweiFileDownloadResponses.legacyParameters([0x04, 0x02, 0x04, 0x00, 0x05, 0x02, 0x00, 0x1E])
        XCTAssertEqual(p.maxBlockSize, 1024)
        XCTAssertEqual(p.timeoutSeconds, 30)
        XCTAssertNil(p.version)
    }

    func testLegacyParametersWithVersionAndMissingTimeoutThrows() {
        let withVersion: [UInt8] = [0x01, 0x03] + ascii("1.0") + [0x04, 0x02, 0x00, 0x80, 0x05, 0x02, 0x00, 0x05]
        XCTAssertEqual(try HuaweiFileDownloadResponses.legacyParameters(withVersion).version, "1.0")
        XCTAssertThrowsError(try HuaweiFileDownloadResponses.legacyParameters([0x04, 0x02, 0x00, 0x80]))
    }

    // FileDownloadService0A.java:206-209: 02 int length. 02 04 00 00 01 00 -> 256. Missing gives 0 (Java default).
    func testLegacyFileLength() throws {
        XCTAssertEqual(try HuaweiFileDownloadResponses.legacyFileLength([0x02, 0x04, 0x00, 0x00, 0x01, 0x00]), 256)
        XCTAssertEqual(try HuaweiFileDownloadResponses.legacyFileLength([0x04, 0x01, 0x00]), 0)
    }

    // FileDownloadService0A.java:246: OK when 0x7F as int == 0x000186A0 (100000).
    func testLegacyBlockAck() throws {
        XCTAssertTrue(try HuaweiFileDownloadResponses.legacyBlockAck([0x7F, 0x04, 0x00, 0x01, 0x86, 0xA0]))
        XCTAssertFalse(try HuaweiFileDownloadResponses.legacyBlockAck([0x7F, 0x04, 0x00, 0x00, 0x00, 0x01]))
        XCTAssertThrowsError(try HuaweiFileDownloadResponses.legacyBlockAck([0x01, 0x01, 0x00]))
    }

    // FileDownloadService0A.java:282-284: payload[0] is the packet number, the rest is data.
    func testLegacyBlockData() throws {
        let b = try HuaweiFileDownloadResponses.legacyBlockData([0x03, 0xAA, 0xBB])
        XCTAssertEqual(b.number, 3)
        XCTAssertEqual(b.data, [0xAA, 0xBB])
        XCTAssertEqual(try HuaweiFileDownloadResponses.legacyBlockData([0x05]).data, [])
        XCTAssertThrowsError(try HuaweiFileDownloadResponses.legacyBlockData([]))
    }

    // FileDownloadService2C.java:107-112: 01 name, 02 type byte, 03 file id byte, 04 size int.
    func testNewSyncInitResponse() throws {
        let body = WireTLV()
            .with(0x01, string: "sleep_state.bin")
            .with(0x02, byte: 0x0E)
            .with(0x03, byte: 0x07)
            .with(0x04, u32: 16)
            .serialize()
        let r = try HuaweiFileDownloadResponses.newSyncInit(body)
        XCTAssertEqual(r.fileName, "sleep_state.bin")
        XCTAssertEqual(r.fileTypeByte, 0x0E)
        XCTAssertEqual(r.fileId, 0x07)
        XCTAssertEqual(r.fileSize, 16)
    }

    func testNewSyncInitMissingSizeThrows() {
        let body = WireTLV().with(0x01, string: "x").with(0x02, byte: 0x0E).with(0x03, byte: 0x07).serialize()
        XCTAssertThrowsError(try HuaweiFileDownloadResponses.newSyncInit(body))
    }

    // FileDownloadService2C.java:143-146: 01 file id, 03 hash (32 bytes for SHA-256).
    // The hash is the SHA-256 of "abc" (FIPS 180-4), so this doubles as a check of the digest used for verification.
    func testNewSyncHashResponse() throws {
        let digest = SHA256Digest.hash(ascii("abc"))
        let body = WireTLV().with(0x01, byte: 0x07).with(0x03, digest).serialize()
        let r = try HuaweiFileDownloadResponses.newSyncHash(body)
        XCTAssertEqual(r.fileId, 0x07)
        XCTAssertEqual(r.hash, digest)
        XCTAssertEqual(Bytes.hex(r.hash), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    // FileDownloadService2C.java:184-190: 01 file id, 02 timeout byte, 03 burst short, 04 maxBlockSize int, 05 noEncrypt bool.
    func testNewSyncInfoResponse() throws {
        let body: [UInt8] = [
            0x01, 0x01, 0x07,
            0x02, 0x01, 0x0A,
            0x03, 0x02, 0x00, 0x05,
            0x04, 0x04, 0x00, 0x01, 0x00, 0x00,
            0x05, 0x01, 0x01,
        ]
        let r = try HuaweiFileDownloadResponses.newSyncInfo(body)
        XCTAssertEqual(r.fileId, 7)
        XCTAssertEqual(r.timeoutSeconds, 10)
        XCTAssertEqual(r.burstSize, 5)
        XCTAssertEqual(r.maxBlockSize, 65536)
        XCTAssertTrue(r.noEncrypt)
    }

    func testNewSyncInfoNoEncryptDefaultsFalse() throws {
        let body = WireTLV()
            .with(0x01, byte: 1).with(0x02, byte: 2).with(0x03, u16: 3).with(0x04, u32: 4)
            .serialize()
        XCTAssertFalse(try HuaweiFileDownloadResponses.newSyncInfo(body).noEncrypt)
    }

    // FileDownloadService2C.java:247-249: decrypted body is fileId, offset (int BE), unknown byte, data.
    func testNewSyncBlockData() throws {
        let b = try HuaweiFileDownloadResponses.newSyncBlockData([0x07, 0x00, 0x00, 0x01, 0x00, 0x00, 0xDE, 0xAD])
        XCTAssertEqual(b.fileId, 7)
        XCTAssertEqual(b.offset, 256)
        XCTAssertEqual(b.unknown, 0)
        XCTAssertEqual(b.data, [0xDE, 0xAD])
    }

    func testNewSyncBlockDataEmptyAndShort() throws {
        XCTAssertEqual(try HuaweiFileDownloadResponses.newSyncBlockData([0x07, 0, 0, 0, 0, 0]).data, [])
        XCTAssertThrowsError(try HuaweiFileDownloadResponses.newSyncBlockData([0x07, 0, 0, 0, 0]))
    }

    // DeviceConfig.java:1820-1826: tag 02 bitmap: 0x02 TruSleep, 0x04 RRI, 0x08 GPS.
    func testSettingRelatedBitmap() throws {
        let all = try HuaweiFileDownloadResponses.settingRelated([0x02, 0x01, 0x0E])
        XCTAssertEqual(all, HuaweiFileDownloadCapabilities(truSleepNewSync: true, rriNewSync: true, gpsNewSync: true))

        let truSleepOnly = try HuaweiFileDownloadResponses.settingRelated([0x02, 0x01, 0x02])
        XCTAssertEqual(truSleepOnly, HuaweiFileDownloadCapabilities(truSleepNewSync: true, rriNewSync: false, gpsNewSync: false))

        let rriOnly = try HuaweiFileDownloadResponses.settingRelated([0x02, 0x01, 0x04])
        XCTAssertEqual(rriOnly, HuaweiFileDownloadCapabilities(truSleepNewSync: false, rriNewSync: true, gpsNewSync: false))

        let none = try HuaweiFileDownloadResponses.settingRelated([])
        XCTAssertEqual(none, HuaweiFileDownloadCapabilities(truSleepNewSync: false, rriNewSync: false, gpsNewSync: false))
    }
}

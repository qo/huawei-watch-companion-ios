import XCTest
@testable import WatchCore

/// Request bodies checked byte by byte against Gadgetbridge's TLV layout. Each expected array was derived by hand
/// from the Java source named in the comment: tag, VarInt length (single byte here), value. Ints are big-endian.
final class FileDownloadRequestTests: XCTestCase {

    private func ascii(_ s: String) -> [UInt8] { Array(s.utf8) }

    // FileDownloadService0A.java:62-67 (SleepFilesRequest): 02:01, 83{04:start, 05:end}. start 1000 = 00 00 03 E8, end 2000 = 00 00 07 D0.
    // Inner 83 is 6+6 = 12 (0x0C) bytes; outer is 3 + 2 + 12 = 17 bytes.
    func testLegacySleepInitBytes() {
        let r = HuaweiFileDownloadRequests.legacySleepInit(startTime: 1000, endTime: 2000)
        XCTAssertEqual(r.service, 0x0A)
        XCTAssertEqual(r.command, 0x01)
        XCTAssertTrue(r.encrypt)
        XCTAssertEqual(r.body, [
            0x02, 0x01, 0x01,
            0x83, 0x0C,
            0x04, 0x04, 0x00, 0x00, 0x03, 0xE8,
            0x05, 0x04, 0x00, 0x00, 0x07, 0xD0,
        ])
    }

    // FileDownloadService0A.java:80-87 (GpsFileRequest): 02:02, 86{07:01, 88{09: workoutId short}}.
    // workoutId 258 = 01 02 (2 bytes). 09 02 01 02 is 4 bytes; 88 04 .. is 6; 07 01 01 is 3, so 86 holds 9 bytes (0x09); outer 14.
    func testLegacyGpsInitBytes() {
        let r = HuaweiFileDownloadRequests.legacyGpsInit(workoutId: 258)
        XCTAssertEqual(r.body, [
            0x02, 0x01, 0x02,
            0x86, 0x09,
            0x07, 0x01, 0x01,
            0x88, 0x04,
            0x09, 0x02, 0x01, 0x02,
        ])
    }

    // FileDownloadService0A.java:100-105 (RriFileRequest): 02:04, 8F{10:start, 11:end}. Same window as above.
    func testLegacyRriInitBytes() {
        let r = HuaweiFileDownloadRequests.legacyRriInit(startTime: 1000, endTime: 2000)
        XCTAssertEqual(r.body, [
            0x02, 0x01, 0x04,
            0x8F, 0x0C,
            0x10, 0x04, 0x00, 0x00, 0x03, 0xE8,
            0x11, 0x04, 0x00, 0x00, 0x07, 0xD0,
        ])
    }

    // FileDownloadService0A.java:20-21 (DebugFilesRequest): empty TLV, so an empty body.
    func testLegacyDebugInitIsEmpty() {
        let r = HuaweiFileDownloadRequests.legacyDebugInit()
        XCTAssertEqual(r.body, [])
        XCTAssertEqual(r.command, 0x01)
    }

    // FileDownloadService0A.java:133-149 (FileParameters.Request): type 0 gives an empty TLV; otherwise 06:type,
    // and type 0x02 also adds 07:0x03.
    func testLegacyParametersBytes() {
        XCTAssertEqual(HuaweiFileDownloadRequests.legacyParameters(fileTypeByte: 0x00).body, [])
        XCTAssertEqual(HuaweiFileDownloadRequests.legacyParameters(fileTypeByte: 0x01).body, [0x06, 0x01, 0x01])
        XCTAssertEqual(HuaweiFileDownloadRequests.legacyParameters(fileTypeByte: 0x02).body, [0x06, 0x01, 0x02, 0x07, 0x01, 0x03])
        XCTAssertEqual(HuaweiFileDownloadRequests.legacyParameters(fileTypeByte: 0x04).body, [0x06, 0x01, 0x04])
        XCTAssertEqual(HuaweiFileDownloadRequests.legacyParameters(fileTypeByte: 0x02).command, 0x02)
    }

    // FileDownloadService0A.java:186 (FileInfo.Request): 01:fileName. "a.bin" = 61 2E 62 69 6E.
    func testLegacyFileInfoBytes() {
        XCTAssertEqual(HuaweiFileDownloadRequests.legacyFileInfo(fileName: "a.bin").body,
                       [0x01, 0x05, 0x61, 0x2E, 0x62, 0x69, 0x6E])
        XCTAssertEqual(HuaweiFileDownloadRequests.legacyFileInfo(fileName: "a.bin").command, 0x03)
    }

    // FileDownloadService0A.java:226-229 (RequestBlock): 01:name, 02:offset int, 03:size int. offset 256 = 00 00 01 00, size 128 = 00 00 00 80.
    func testLegacyBlockBytes() {
        let r = HuaweiFileDownloadRequests.legacyBlock(fileName: "x.bin", offset: 256, size: 128)
        XCTAssertEqual(r.command, 0x04)
        XCTAssertEqual(r.body, [
            0x01, 0x05, 0x78, 0x2E, 0x62, 0x69, 0x6E,
            0x02, 0x04, 0x00, 0x00, 0x01, 0x00,
            0x03, 0x04, 0x00, 0x00, 0x00, 0x80,
        ])
    }

    // FileDownloadService0A.java:297 (FileDownloadCompleteRequest): 06:true, a boolean is one byte 0x01.
    func testLegacyCompleteBytes() {
        let r = HuaweiFileDownloadRequests.legacyComplete()
        XCTAssertEqual(r.command, 0x06)
        XCTAssertEqual(r.body, [0x06, 0x01, 0x01])
    }

    // FileDownloadService2C.java:83-91 (FileDownloadInit.Request), no dict: 01:name, 02:type 0x0E (sleep_state),
    // 05:start int, 06:end int. "sleep_state.bin" is 15 bytes (0x0F).
    func testNewSyncInitSleepStateBytes() throws {
        let r = try HuaweiFileDownloadRequests.newSyncInit(
            fileName: "sleep_state.bin", fileType: .sleepState, startTime: 1000, endTime: 2000, dictId: 0
        )
        XCTAssertEqual(r.service, 0x2C)
        XCTAssertEqual(r.command, 0x01)
        XCTAssertEqual(r.body,
                       [0x01, 0x0F] + ascii("sleep_state.bin") + [
                           0x02, 0x01, 0x0E,
                           0x05, 0x04, 0x00, 0x00, 0x03, 0xE8,
                           0x06, 0x04, 0x00, 0x00, 0x07, 0xD0,
                       ])
    }

    // Sequence data (type 0x16) adds 0C:dictId only when dictId > 0. SLEEP_DETAILS_CLASS 700013 = 0x000AAE6D.
    // "sequence_data" is 13 bytes (0x0D); window 0 and 0.
    func testNewSyncInitSequenceDataWithDictBytes() throws {
        let r = try HuaweiFileDownloadRequests.newSyncInit(
            fileName: "sequence_data", fileType: .sequenceData, startTime: 0, endTime: 0, dictId: 700013
        )
        XCTAssertEqual(r.body,
                       [0x01, 0x0D] + ascii("sequence_data") + [
                           0x02, 0x01, 0x16,
                           0x05, 0x04, 0x00, 0x00, 0x00, 0x00,
                           0x06, 0x04, 0x00, 0x00, 0x00, 0x00,
                           0x0C, 0x04, 0x00, 0x0A, 0xAE, 0x6D,
                       ])
    }

    func testNewSyncInitOmitsDictForNonSequenceType() throws {
        let r = try HuaweiFileDownloadRequests.newSyncInit(
            fileName: "sleep_state.bin", fileType: .sleepState, startTime: 0, endTime: 0, dictId: 700013
        )
        XCTAssertFalse(r.body.contains(0x0C), "tag 0x0C must only be sent for type 0x16")
    }

    func testNewSyncInitRejectsTypeWithoutNewSyncByte() {
        XCTAssertThrowsError(try HuaweiFileDownloadRequests.newSyncInit(
            fileName: "", fileType: .debug, startTime: 0, endTime: 0, dictId: 0
        )) { error in
            guard case FileDownloadError.unsupported = error else { return XCTFail("wrong error \(error)") }
        }
    }

    // FileDownloadService2C.java:127-129 (FileRequestHash.Request): 01:fileId, 02:0x01.
    func testNewSyncHashBytes() {
        let r = HuaweiFileDownloadRequests.newSyncHash(fileId: 7)
        XCTAssertEqual(r.command, 0x02)
        XCTAssertEqual(r.body, [0x01, 0x01, 0x07, 0x02, 0x01, 0x01])
    }

    // FileDownloadService2C.java:161-166 (FileInfo.Request): 01:fileId, then empty 02, 03, 04, 05 (each "tag 00").
    func testNewSyncInfoBytes() {
        let r = HuaweiFileDownloadRequests.newSyncInfo(fileId: 7)
        XCTAssertEqual(r.command, 0x03)
        XCTAssertEqual(r.body, [0x01, 0x01, 0x07, 0x02, 0x00, 0x03, 0x00, 0x04, 0x00, 0x05, 0x00])
    }

    // FileDownloadService2C.java:204-214 (RequestBlock): 01:fileId, 02:offset, 03:size; encrypted unless noEncrypt.
    // offset 65536 = 00 01 00 00, size 1024 = 00 00 04 00. No 04 tag since dictId is 0.
    func testNewSyncBlockBytesAndEncryptFlag() {
        let r = HuaweiFileDownloadRequests.newSyncBlock(fileId: 7, offset: 65536, size: 1024, dictId: 0, noEncrypt: false)
        XCTAssertEqual(r.command, 0x04)
        XCTAssertEqual(r.body, [0x01, 0x01, 0x07, 0x02, 0x04, 0x00, 0x01, 0x00, 0x00, 0x03, 0x04, 0x00, 0x00, 0x04, 0x00])
        XCTAssertTrue(r.encrypt)

        let plain = HuaweiFileDownloadRequests.newSyncBlock(fileId: 7, offset: 0, size: 16, dictId: 0, noEncrypt: true)
        XCTAssertFalse(plain.encrypt, "noEncrypt from the band's FileInfo turns encryption off for 2C/04")
    }

    // FileDownloadService2C.java:209-211: 04:dictId only when dictId > 0 and fileId == 0x16 (the id tested in Gadgetbridge).
    func testNewSyncBlockDictTagOnlyForFileId0x16() {
        let withDict = HuaweiFileDownloadRequests.newSyncBlock(fileId: 0x16, offset: 0, size: 16, dictId: 700013, noEncrypt: false)
        XCTAssertEqual(withDict.body, [
            0x01, 0x01, 0x16,
            0x02, 0x04, 0x00, 0x00, 0x00, 0x00,
            0x03, 0x04, 0x00, 0x00, 0x00, 0x10,
            0x04, 0x04, 0x00, 0x0A, 0xAE, 0x6D,
        ])

        // fileId 7 with a dict id: no 04 tag, so the body is just 01, 02 and 03 (3 + 6 + 6 = 15 bytes).
        let other = HuaweiFileDownloadRequests.newSyncBlock(fileId: 7, offset: 0, size: 16, dictId: 700013, noEncrypt: false)
        XCTAssertEqual(other.body.count, 15)
    }

    // FileDownloadService2C.java:264-266 (FileDownloadCompleteRequest): 01:fileId, 02:status. Status 1 ok, 2 failed.
    func testNewSyncCompleteBytes() {
        XCTAssertEqual(HuaweiFileDownloadRequests.newSyncComplete(fileId: 7, status: 2).body,
                       [0x01, 0x01, 0x07, 0x02, 0x01, 0x02])
        XCTAssertEqual(HuaweiFileDownloadRequests.newSyncComplete(fileId: 7, status: 1).command, 0x06)
    }

    // DeviceConfig.java:1791-1797 (SettingRelated.Request): empty tags 01..06 under service 0x01, command 0x31.
    func testSettingRelatedRequestBytes() {
        let r = HuaweiFileDownloadRequests.settingRelatedRequest()
        XCTAssertEqual(r.service, 0x01)
        XCTAssertEqual(r.command, 0x31)
        XCTAssertEqual(r.body, [0x01, 0x00, 0x02, 0x00, 0x03, 0x00, 0x04, 0x00, 0x05, 0x00, 0x06, 0x00])
    }

    func testFileTypeConstants() {
        XCTAssertEqual(HuaweiDownloadFileType.sleepState.newSyncTypeByte, 0x0E)
        XCTAssertEqual(HuaweiDownloadFileType.sleepData.newSyncTypeByte, 0x0F)
        XCTAssertEqual(HuaweiDownloadFileType.rri.newSyncTypeByte, 0x10)
        XCTAssertEqual(HuaweiDownloadFileType.gps.newSyncTypeByte, 0x11)
        XCTAssertEqual(HuaweiDownloadFileType.pdr.newSyncTypeByte, 0x12)
        XCTAssertEqual(HuaweiDownloadFileType.sequenceData.newSyncTypeByte, 0x16)
        XCTAssertEqual(HuaweiDownloadFileType.ecgAnalysis.newSyncTypeByte, 0x18)
        XCTAssertNil(HuaweiDownloadFileType.debug.newSyncTypeByte)
        XCTAssertEqual(HuaweiDownloadFileType.debug.legacyParameterByte, 0x00)
        XCTAssertEqual(HuaweiDownloadFileType.sleepState.legacyParameterByte, 0x01)
        XCTAssertEqual(HuaweiDownloadFileType.gps.legacyParameterByte, 0x02)
        XCTAssertEqual(HuaweiDownloadFileType.rri.legacyParameterByte, 0x04)
        XCTAssertNil(HuaweiDownloadFileType.pdr.legacyParameterByte)
        XCTAssertEqual(HuaweiDownloadFileType.fromNewSyncTypeByte(0x10), .rri)
        XCTAssertEqual(HuaweiDownloadFileType.fromNewSyncTypeByte(0x77), .unknown)
    }

    func testFileFactoriesUseGadgetbridgeNames() {
        XCTAssertEqual(FileDownloadRequest.sleepState(newSync: true, startTime: 1, endTime: 2).fileName, "sleep_state.bin")
        XCTAssertEqual(FileDownloadRequest.sleepData(newSync: true, startTime: 1, endTime: 2).fileName, "sleep_data.bin")
        XCTAssertEqual(FileDownloadRequest.rri(newSync: true, startTime: 1, endTime: 2).fileName, "rrisqi_data.bin")
        XCTAssertEqual(FileDownloadRequest.gps(newSync: true, workoutId: 42).fileName, "42_gps.bin")
        XCTAssertEqual(FileDownloadRequest.gps(newSync: false, workoutId: 42).fileName, "")
        XCTAssertEqual(FileDownloadRequest.pdr(workoutId: 42).fileName, "42_pdr.bin")
        XCTAssertEqual(FileDownloadRequest.sequenceData(startTime: 1, endTime: 2, dictId: 700013).fileName, "sequence_data")
        XCTAssertEqual(FileDownloadRequest.ecgAnalysis(startTime: 1, endTime: 2).fileName, "ecg_analysis_data.bin")
        XCTAssertFalse(FileDownloadRequest.sleepState(newSync: true, startTime: 1, endTime: 2).verifySHA256)
    }
}

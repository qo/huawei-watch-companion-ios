// Ported from Gadgetbridge (AGPL-3.0, Copyright (C) 2024 Martin.JM and Gadgetbridge contributors):
// devices/huawei/packets/FileDownloadService0A.java, FileDownloadService2C.java, DeviceConfig.java (SettingRelated),
// and service/devices/huawei/requests/GetFileDownload*, GetFileInfoRequest, GetFileBlockRequest, GetFileHashRequest,
// GetFileParametersRequest, GetFileDownloadCompleteRequest. Re-implemented in Swift; the Java is the reference.
import Foundation

/// Request builders for the file-download protocol. Each returns the TLV body that Gadgetbridge serialises
/// (HuaweiTLV.serialize). Line references are to the Java sources named above.
public enum HuaweiFileDownloadRequests {

    // MARK: legacy service 0x0A

    /// 0A/0x01 with no body. FileDownloadService0A.java:49 (DebugFilesRequest, empty TLV).
    public static func legacyDebugInit() -> OutgoingRequest {
        request(HuaweiFileService.legacy, LegacyFileCommand.initRequest, WireTLV())
    }

    /// 0A/0x01 for sleep. FileDownloadService0A.java:62-67 (SleepFilesRequest):
    /// `02:01 (0x01)`, `83 { 04: start (int), 05: end (int) }`.
    public static func legacySleepInit(startTime: Int32, endTime: Int32) -> OutgoingRequest {
        let window = WireTLV()
            .with(0x04, u32: UInt32(bitPattern: startTime))
            .with(0x05, u32: UInt32(bitPattern: endTime))
        return request(HuaweiFileService.legacy, LegacyFileCommand.initRequest,
                       WireTLV().with(0x02, byte: 0x01).with(0x83, nested: window))
    }

    /// 0A/0x01 for GPS of one workout. FileDownloadService0A.java:80-87 (GpsFileRequest):
    /// `02:02`, `86 { 07:01, 88 { 09: workoutId (short) } }`.
    public static func legacyGpsInit(workoutId: Int16) -> OutgoingRequest {
        let inner = WireTLV().with(0x09, u16: UInt16(bitPattern: workoutId))
        let middle = WireTLV().with(0x07, byte: 0x01).with(0x88, nested: inner)
        return request(HuaweiFileService.legacy, LegacyFileCommand.initRequest,
                       WireTLV().with(0x02, byte: 0x02).with(0x86, nested: middle))
    }

    /// 0A/0x01 for RRI. FileDownloadService0A.java:100-105 (RriFileRequest):
    /// `02:04`, `8F { 10: start (int), 11: end (int) }`.
    public static func legacyRriInit(startTime: Int32, endTime: Int32) -> OutgoingRequest {
        let window = WireTLV()
            .with(0x10, u32: UInt32(bitPattern: startTime))
            .with(0x11, u32: UInt32(bitPattern: endTime))
        return request(HuaweiFileService.legacy, LegacyFileCommand.initRequest,
                       WireTLV().with(0x02, byte: 0x04).with(0x8F, nested: window))
    }

    /// 0A/0x02 FileParameters. FileDownloadService0A.java:133-149. Type 0x00 (debug) sends an empty TLV;
    /// otherwise `06: type`, and type 0x02 (GPS) also adds `07: 0x03`.
    public static func legacyParameters(fileTypeByte: UInt8) -> OutgoingRequest {
        var tlv = WireTLV()
        if fileTypeByte != 0x00 {
            tlv = tlv.with(0x06, byte: fileTypeByte)
            if fileTypeByte == 0x02 {
                tlv = tlv.with(0x07, byte: 0x03)
            }
        }
        return request(HuaweiFileService.legacy, LegacyFileCommand.parameters, tlv)
    }

    /// 0A/0x03 FileInfo. FileDownloadService0A.java:179-190: `01: fileName`.
    public static func legacyFileInfo(fileName: String) -> OutgoingRequest {
        request(HuaweiFileService.legacy, LegacyFileCommand.fileInfo, WireTLV().with(0x01, string: fileName))
    }

    /// 0A/0x04 RequestBlock. FileDownloadService0A.java:219-232: `01: fileName`, `02: offset (int)`, `03: size (int)`.
    public static func legacyBlock(fileName: String, offset: Int32, size: Int32) -> OutgoingRequest {
        request(HuaweiFileService.legacy, LegacyFileCommand.block,
                WireTLV()
                    .with(0x01, string: fileName)
                    .with(0x02, u32: UInt32(bitPattern: offset))
                    .with(0x03, u32: UInt32(bitPattern: size)))
    }

    /// 0A/0x06 FileDownloadCompleteRequest. FileDownloadService0A.java:297: `06: true` (one byte 0x01).
    public static func legacyComplete() -> OutgoingRequest {
        request(HuaweiFileService.legacy, LegacyFileCommand.complete, WireTLV().with(0x06, byte: 0x01))
    }

    // MARK: new sync service 0x2C

    /// 2C/0x01 FileDownloadInit. FileDownloadService2C.java:83-91: `01: fileName`, `02: type byte`, `05: start (int)`,
    /// `06: end (int)`, and `0C: dictId (int)` only when dictId > 0 and the type byte is 0x16 (sequence data).
    /// Throws `unsupported` when the type has no 2C byte (debug).
    public static func newSyncInit(
        fileName: String,
        fileType: HuaweiDownloadFileType,
        startTime: Int32,
        endTime: Int32,
        dictId: Int32
    ) throws -> OutgoingRequest {
        guard let typeByte = fileType.newSyncTypeByte else {
            throw FileDownloadError.unsupported("no new-sync type byte for \(fileType)")
        }
        var tlv = WireTLV()
            .with(0x01, string: fileName)
            .with(0x02, byte: typeByte)
            .with(0x05, u32: UInt32(bitPattern: startTime))
            .with(0x06, u32: UInt32(bitPattern: endTime))
        if dictId > 0 && typeByte == 0x16 {
            tlv = tlv.with(0x0C, u32: UInt32(bitPattern: dictId))
        }
        return request(HuaweiFileService.newSync, NewSyncFileCommand.initRequest, tlv)
    }

    /// 2C/0x02 FileRequestHash. FileDownloadService2C.java:127-129: `01: fileId`, `02: 0x01`.
    public static func newSyncHash(fileId: UInt8) -> OutgoingRequest {
        request(HuaweiFileService.newSync, NewSyncFileCommand.hash,
                WireTLV().with(0x01, byte: fileId).with(0x02, byte: 0x01))
    }

    /// 2C/0x03 FileInfo. FileDownloadService2C.java:161-166: `01: fileId`, then empty tags 02, 03, 04 and 05.
    public static func newSyncInfo(fileId: UInt8) -> OutgoingRequest {
        request(HuaweiFileService.newSync, NewSyncFileCommand.info,
                WireTLV().with(0x01, byte: fileId).with(0x02).with(0x03).with(0x04).with(0x05))
    }

    /// 2C/0x04 RequestBlock. FileDownloadService2C.java:204-214: `01: fileId`, `02: offset (int)`, `03: size (int)`,
    /// and `04: dictId (int)` when `dictId > 0 && fileId == 0x16`. Note that Gadgetbridge tests the file id here
    /// (the id the band assigned), not the type byte as FileInit does. This port copies that. The body is encrypted
    /// unless the band reported noEncrypt.
    public static func newSyncBlock(fileId: UInt8, offset: Int32, size: Int32, dictId: Int32, noEncrypt: Bool) -> OutgoingRequest {
        var tlv = WireTLV()
            .with(0x01, byte: fileId)
            .with(0x02, u32: UInt32(bitPattern: offset))
            .with(0x03, u32: UInt32(bitPattern: size))
        if dictId > 0 && fileId == 0x16 {
            tlv = tlv.with(0x04, u32: UInt32(bitPattern: dictId))
        }
        return request(HuaweiFileService.newSync, NewSyncFileCommand.block, tlv, encrypt: !noEncrypt)
    }

    /// 2C/0x06 FileDownloadCompleteRequest. FileDownloadService2C.java:264-266: `01: fileId`, `02: status`.
    /// Status 1 = file accepted; 2 = verification failed.
    public static func newSyncComplete(fileId: UInt8, status: UInt8) -> OutgoingRequest {
        request(HuaweiFileService.newSync, NewSyncFileCommand.complete,
                WireTLV().with(0x01, byte: fileId).with(0x02, byte: status))
    }

    // MARK: DeviceConfig 0x01 / 0x31

    /// 01/0x31 SettingRelated request. DeviceConfig.java:1791-1797: empty tags 01 through 06.
    public static func settingRelatedRequest() -> OutgoingRequest {
        request(HuaweiDeviceConfigCommand.service, HuaweiDeviceConfigCommand.settingRelated,
                WireTLV().with(0x01).with(0x02).with(0x03).with(0x04).with(0x05).with(0x06))
    }

    // MARK: helpers

    private static func request(_ service: UInt8, _ command: UInt8, _ tlv: WireTLV, encrypt: Bool = true) -> OutgoingRequest {
        OutgoingRequest(service: service, command: command, body: tlv.serialize(), encrypt: encrypt)
    }
}

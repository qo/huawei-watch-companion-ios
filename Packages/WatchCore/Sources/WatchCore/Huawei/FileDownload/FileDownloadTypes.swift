// Ported from Gadgetbridge (AGPL-3.0, Copyright (C) 2024 Martin.JM and Gadgetbridge contributors):
// devices/huawei/packets/FileDownloadService0A.java, devices/huawei/packets/FileDownloadService2C.java,
// service/devices/huawei/HuaweiFileDownloadManager.java. Re-implemented in Swift; the Java is the read-only reference.
// Licensed under the GNU AGPL v3 or later: https://www.gnu.org/licenses/agpl-3.0.html
import Foundation

/// Service ids of the two file-download services. The band says which one to use (Gadgetbridge reads it from
/// the "file support" bitmap; see `HuaweiFileDownloadCapabilities`). 0x0A is the legacy path ("old sync"): the band
/// lists file names and streams numbered packets. 0x2C is the new path ("new sync"): files are addressed by a
/// file id and each data packet carries its file id and byte offset.
public enum HuaweiFileService {
    public static let legacy: UInt8 = 0x0A
    public static let newSync: UInt8 = 0x2C
}

/// Commands of service 0x0A (legacy). Gadgetbridge: FileDownloadService0A.FileDownloadInit (0x01), FileParameters (0x02),
/// FileInfo (0x03), RequestBlock (0x04, also its ack), BlockResponse (0x05, incoming data), FileDownloadCompleteRequest (0x06).
public enum LegacyFileCommand {
    public static let initRequest: UInt8 = 0x01
    public static let parameters: UInt8 = 0x02
    public static let fileInfo: UInt8 = 0x03
    public static let block: UInt8 = 0x04
    public static let blockData: UInt8 = 0x05
    public static let complete: UInt8 = 0x06
}

/// Commands of service 0x2C (new sync). Gadgetbridge: FileDownloadService2C.FileDownloadInit (0x01), FileRequestHash (0x02),
/// FileInfo (0x03), RequestBlock (0x04), BlockResponse (0x05, incoming data), FileDownloadCompleteRequest (0x06).
public enum NewSyncFileCommand {
    public static let initRequest: UInt8 = 0x01
    public static let hash: UInt8 = 0x02
    public static let info: UInt8 = 0x03
    public static let block: UInt8 = 0x04
    public static let blockData: UInt8 = 0x05
    public static let complete: UInt8 = 0x06
}

/// DeviceConfig service (0x01). Command 0x31 (SettingRelated) reports which download path each file type uses.
public enum HuaweiDeviceConfigCommand {
    public static let service: UInt8 = 0x01
    public static let settingRelated: UInt8 = 0x31
}

/// File types this port drives. Gadgetbridge: HuaweiFileDownloadManager.FileType and FileDownloadService2C.FileType.
///
/// New-sync type bytes (2C FileDownloadInit TLV 0x02): sleepState 0x0E, sleepData 0x0F, rri 0x10, gps 0x11, pdr 0x12,
/// sequenceData 0x16, ecgAnalysis 0x18. Debug has no new-sync byte.
///
/// Legacy parameter bytes (0A FileParameters TLV 0x06): debug 0x00 (no TLV), sleep (state and data) 0x01, gps 0x02
/// (plus TLV 0x07 = 0x03), rri 0x04. Legacy init (0A FileDownloadInit) exists for debug, sleepState, gps and rri only.
/// sleepData, pdr, sequenceData and ecgAnalysis have no legacy init in Gadgetbridge (it throws "Unknown file type").
public enum HuaweiDownloadFileType: Equatable, Sendable, CaseIterable {
    case debug
    case sleepState
    case sleepData
    case rri
    case gps
    case pdr
    case sequenceData
    case ecgAnalysis
    /// Reported by the band for a type this port does not know. Never used as a request type.
    case unknown

    /// 2C type byte for a new-sync FileDownloadInit, or nil when the type has no new-sync form.
    public var newSyncTypeByte: UInt8? {
        switch self {
        case .sleepState: return 0x0E
        case .sleepData: return 0x0F
        case .rri: return 0x10
        case .gps: return 0x11
        case .pdr: return 0x12
        case .sequenceData: return 0x16
        case .ecgAnalysis: return 0x18
        case .debug, .unknown: return nil
        }
    }

    /// Legacy 0A FileParameters type byte, or nil when the type has no legacy form.
    public var legacyParameterByte: UInt8? {
        switch self {
        case .debug: return 0x00
        case .sleepState, .sleepData: return 0x01
        case .gps: return 0x02
        case .rri: return 0x04
        case .pdr, .sequenceData, .ecgAnalysis, .unknown: return nil
        }
    }

    /// Maps a 2C type byte reported by the band. Unmatched bytes give `.unknown` (Gadgetbridge byteToFileType).
    public static func fromNewSyncTypeByte(_ byte: UInt8) -> HuaweiDownloadFileType {
        switch byte {
        case 0x0E: return .sleepState
        case 0x0F: return .sleepData
        case 0x10: return .rri
        case 0x11: return .gps
        case 0x12: return .pdr
        case 0x16: return .sequenceData
        case 0x18: return .ecgAnalysis
        default: return .unknown
        }
    }
}

/// One file the caller wants. Time values are Unix seconds as signed 32-bit ints, the same as Gadgetbridge's `int`.
///
/// Factories and the names and windows Gadgetbridge uses (HuaweiSupportProvider.java):
/// - `sleepState(newSync:startTime:endTime:)`: "sleep_state.bin", type sleepState. Used by downloadTruSleepData.
/// - `sleepData(newSync:startTime:endTime:)`: "sleep_data.bin", type sleepData. Used by downloadTruSleepData.
/// - `rri(newSync:startTime:endTime:)`: "rrisqi_data.bin", type rri. Used by downloadStressData (stress is parsed from RRI).
/// - `gps(newSync:workoutId:)`: "<workoutId>_gps.bin" (new sync; start and end are 0). Legacy: name is found in the listing.
/// - `pdr(workoutId:)`: "<workoutId>_pdr.bin", always new sync, start and end 0.
/// - `sequenceData(startTime:endTime:dictId:)`: "sequence_data", always new sync. Used by downloadDictTrueSleepData
///   with dictId 700013 (HuaweiDictTypes.SLEEP_DETAILS_CLASS). The dict id is sent only on the 2C path.
/// - `ecgAnalysis(startTime:endTime:)`: "ecg_analysis_data.bin", always new sync.
/// - `debug(fileName:)`: legacy only, the name is caller-supplied.
///
/// Start and end are the sync window. Gadgetbridge takes end = now (unix seconds), and start from the last stored
/// sample, or 946684800 (2000-01-01 UTC) when nothing is stored.
public struct FileDownloadRequest: Equatable, Sendable {
    public let fileName: String
    public let fileType: HuaweiDownloadFileType
    /// true for the 2C path, false for the legacy 0A path.
    public let newSync: Bool
    public let startTime: Int32
    public let endTime: Int32
    /// Dictionary class for sequence data (0 when unused).
    public let dictId: Int32
    /// Workout id for legacy GPS init and for PDR/GPS file names.
    public let workoutId: Int16?
    /// New sync only. When true the state machine first fetches the SHA-256 (2C 0x02) and checks the assembled
    /// file against it. Gadgetbridge leaves this off for app-initiated downloads (needVerify is false) and only
    /// turns it on for device-pushed P2P files, so the default is false.
    public let verifySHA256: Bool

    public init(
        fileName: String,
        fileType: HuaweiDownloadFileType,
        newSync: Bool,
        startTime: Int32 = 0,
        endTime: Int32 = 0,
        dictId: Int32 = 0,
        workoutId: Int16? = nil,
        verifySHA256: Bool = false
    ) {
        self.fileName = fileName
        self.fileType = fileType
        self.newSync = newSync
        self.startTime = startTime
        self.endTime = endTime
        self.dictId = dictId
        self.workoutId = workoutId
        self.verifySHA256 = verifySHA256
    }

    public static func sleepState(newSync: Bool, startTime: Int32, endTime: Int32) -> FileDownloadRequest {
        FileDownloadRequest(fileName: "sleep_state.bin", fileType: .sleepState, newSync: newSync, startTime: startTime, endTime: endTime)
    }

    public static func sleepData(newSync: Bool, startTime: Int32, endTime: Int32) -> FileDownloadRequest {
        FileDownloadRequest(fileName: "sleep_data.bin", fileType: .sleepData, newSync: newSync, startTime: startTime, endTime: endTime)
    }

    public static func rri(newSync: Bool, startTime: Int32, endTime: Int32) -> FileDownloadRequest {
        FileDownloadRequest(fileName: "rrisqi_data.bin", fileType: .rri, newSync: newSync, startTime: startTime, endTime: endTime)
    }

    public static func gps(newSync: Bool, workoutId: Int16) -> FileDownloadRequest {
        FileDownloadRequest(
            fileName: newSync ? "\(workoutId)_gps.bin" : "",
            fileType: .gps,
            newSync: newSync,
            workoutId: workoutId
        )
    }

    public static func pdr(workoutId: Int16) -> FileDownloadRequest {
        FileDownloadRequest(fileName: "\(workoutId)_pdr.bin", fileType: .pdr, newSync: true, workoutId: workoutId)
    }

    public static func sequenceData(startTime: Int32, endTime: Int32, dictId: Int32) -> FileDownloadRequest {
        FileDownloadRequest(fileName: "sequence_data", fileType: .sequenceData, newSync: true, startTime: startTime, endTime: endTime, dictId: dictId)
    }

    public static func ecgAnalysis(startTime: Int32, endTime: Int32) -> FileDownloadRequest {
        FileDownloadRequest(fileName: "ecg_analysis_data.bin", fileType: .ecgAnalysis, newSync: true, startTime: startTime, endTime: endTime)
    }

    public static func debug(fileName: String) -> FileDownloadRequest {
        FileDownloadRequest(fileName: fileName, fileType: .debug, newSync: false)
    }
}

/// A request for the caller to send: service, command, TLV body (no header, no encryption applied) and whether the
/// body must be encrypted (Gadgetbridge HuaweiPacket.isEncrypted; default true, false only for 2C block requests
/// when the band reports noEncrypt).
public struct OutgoingRequest: Equatable, Sendable, CustomStringConvertible {
    public let service: UInt8
    public let command: UInt8
    public let body: [UInt8]
    public let encrypt: Bool

    public init(service: UInt8, command: UInt8, body: [UInt8], encrypt: Bool = true) {
        self.service = service
        self.command = command
        self.body = body
        self.encrypt = encrypt
    }

    /// Structure only, never the body bytes.
    public var description: String {
        "OutgoingRequest(service: \(String(format: "%02X", service)), command: \(String(format: "%02X", command)), bodyLength: \(body.count))"
    }
}

/// A decrypted incoming packet: service, command and the body after the 2-byte service/command header.
/// For data packets (0A/05, 2C/05) the body is the decrypted block payload (see the parser docs in
/// `HuaweiFileDownloadResponses`). The caller decrypts; this port does no crypto.
public struct IncomingPacket: Equatable, Sendable {
    public let service: UInt8
    public let command: UInt8
    public let body: [UInt8]

    public init(service: UInt8, command: UInt8, body: [UInt8]) {
        self.service = service
        self.command = command
        self.body = body
    }
}

/// A completed download: the assembled file bytes plus the identifier the caller routes on.
/// `fileName` is what the band reported (for legacy GPS, the name picked from the listing).
public struct DownloadedFile: Equatable, Sendable, CustomStringConvertible {
    public let fileName: String
    public let fileType: HuaweiDownloadFileType
    public let newSync: Bool
    /// The 2C file id, or nil on the legacy path.
    public let fileId: UInt8?
    public let data: [UInt8]

    public init(fileName: String, fileType: HuaweiDownloadFileType, newSync: Bool, fileId: UInt8?, data: [UInt8]) {
        self.fileName = fileName
        self.fileType = fileType
        self.newSync = newSync
        self.fileId = fileId
        self.data = data
    }

    /// Name, type and size only. Never the file bytes.
    public var description: String {
        "DownloadedFile(fileName: \(fileName), fileType: \(fileType), newSync: \(newSync), size: \(data.count))"
    }
}

/// Errors from the file-download state machine and the response parsers. No case carries file bytes, hashes or keys.
public enum FileDownloadError: Error, Equatable, CustomStringConvertible {
    /// The request cannot be expressed on this path (for example legacy sleep_data, which Gadgetbridge cannot initiate).
    case unsupported(String)
    /// `start()` called twice, or a packet received after the machine finished or failed.
    case wrongState
    /// A packet that the current step does not expect (wrong service or command for the phase).
    case unexpectedPacket(service: UInt8, command: UInt8)
    /// A packet had the right service and command but its body does not parse.
    case malformed(WireError)
    /// The legacy listing does not contain the requested file name.
    case fileNotListed
    case fileNameMismatch
    case fileTypeMismatch
    case fileIdMismatch(expected: UInt8, actual: UInt8)
    /// A 2C data packet came from a different byte offset than the next one expected (see the state machine docs).
    case offsetMismatch(expected: Int, actual: Int)
    /// A legacy 0A data packet arrived out of sequence within its block.
    case blockNumberMismatch(expected: UInt8, actual: UInt8)
    case invalidFileSize(Int)
    case invalidBlockSize(Int)
    /// More data arrived than the band announced for the file.
    case dataOverflow(expectedSize: Int)
    /// The band answered a legacy block request with a non-OK status (0x7F != 100000).
    case deviceRefusedBlock
    /// The SHA-256 check failed. `reply` is the completion request with status 2, which Gadgetbridge sends before it
    /// reports the failure. The caller should send it and then give up on the file.
    case verificationFailed(reply: OutgoingRequest)

    public var description: String {
        switch self {
        case .unsupported(let s): return "unsupported: \(s)"
        case .wrongState: return "file download state machine in the wrong state"
        case .unexpectedPacket(let service, let command):
            return "unexpected packet service \(String(format: "%02X", service)) command \(String(format: "%02X", command))"
        case .malformed(let e): return "malformed response: \(e)"
        case .fileNotListed: return "requested file not in the band's listing"
        case .fileNameMismatch: return "band answered for a different file name"
        case .fileTypeMismatch: return "band answered for a different file type"
        case .fileIdMismatch(let expected, let actual):
            return "file id mismatch: expected \(expected), got \(actual)"
        case .offsetMismatch(let expected, let actual): return "data offset mismatch: expected \(expected), got \(actual)"
        case .blockNumberMismatch(let expected, let actual):
            return "packet number mismatch: expected \(expected), got \(actual)"
        case .invalidFileSize(let size): return "invalid file size \(size)"
        case .invalidBlockSize(let size): return "invalid block size \(size)"
        case .dataOverflow(let size): return "more data than the announced size \(size)"
        case .deviceRefusedBlock: return "band refused a block request"
        case .verificationFailed: return "file SHA-256 does not match the band's hash"
        }
    }
}

/// Which files the band can sync on the 2C path. Gadgetbridge: DeviceConfig.SettingRelated, command 0x31, tag 0x02
/// bitmap. Bit 0x02 = TruSleep (sleep_state and sleep_data), 0x04 = RRI/stress (rrisqi_data), 0x08 = GPS.
/// A cleared bit means the legacy 0A path is used for that type. Gadgetbridge stores them as
/// HuaweiState.supportsTruSleepNewSync, supportsRriNewSync and supportsGpsNewSync.
public struct HuaweiFileDownloadCapabilities: Equatable, Sendable {
    public let truSleepNewSync: Bool
    public let rriNewSync: Bool
    public let gpsNewSync: Bool

    public init(truSleepNewSync: Bool, rriNewSync: Bool, gpsNewSync: Bool) {
        self.truSleepNewSync = truSleepNewSync
        self.rriNewSync = rriNewSync
        self.gpsNewSync = gpsNewSync
    }
}

// Ported from Gadgetbridge (AGPL-3.0, Copyright (C) 2024 Martin.JM and Gadgetbridge contributors):
// devices/huawei/packets/FileDownloadService0A.java, FileDownloadService2C.java, DeviceConfig.java (SettingRelated),
// and service/devices/huawei/requests/GetFileDownloadInitRequest etc. Re-implemented in Swift; the Java is the reference.
import Foundation

/// Response and data-packet parsers. Inputs are decrypted bodies (after the 2-byte service/command header).
/// Integers are big-endian, as ByteBuffer reads them in Gadgetbridge. Missing required tags throw `WireError.missingTag`.
///
/// Data-packet bodies (the decrypted payload):
/// - legacy 0A/0x05: `[number: UInt8][data...]`. Gadgetbridge: BlockResponse, number = payload[0].
/// - new sync 2C/0x05: `[fileId: UInt8][offset: Int32 BE][unknown: UInt8][data...]`.
///   Gadgetbridge: BlockResponse reads these fields in this order. It decrypts first when the packet starts with
///   tag 0x7C (encrypted TLV); this port takes the already-decrypted body.
public enum HuaweiFileDownloadResponses {

    public struct LegacyFileParameters: Equatable, Sendable {
        public let version: String?
        public let maxBlockSize: UInt16
        public let timeoutSeconds: UInt16
    }

    public struct NewSyncInit: Equatable, Sendable {
        public let fileName: String
        public let fileTypeByte: UInt8
        public let fileId: UInt8
        public let fileSize: Int32
    }

    public struct NewSyncHash: Equatable, Sendable {
        public let fileId: UInt8
        public let hash: [UInt8]
    }

    public struct NewSyncInfo: Equatable, Sendable {
        public let fileId: UInt8
        public let timeoutSeconds: UInt8
        public let burstSize: UInt16
        public let maxBlockSize: Int32
        public let noEncrypt: Bool
    }

    public struct NewSyncBlock: Equatable, Sendable {
        public let fileId: UInt8
        public let offset: Int32
        public let unknown: UInt8
        public let data: [UInt8]
    }

    public struct LegacyBlock: Equatable, Sendable {
        public let number: UInt8
        public let data: [UInt8]
    }

    // MARK: legacy 0A

    /// 0A/0x01 response. FileDownloadService0A.java:119-125. Tag 0x01 holds ";"-separated names. For GPS the band
    /// may instead send 0x8B { 0x8C { 0x0D: names } }. Empty pieces are dropped (Java split behaviour for names).
    public static func legacyFileNames(_ body: [UInt8]) throws -> [String] {
        let tlv = try WireTLV(parsing: body)
        let list: String
        if tlv.contains(0x01), let direct = tlv.string(0x01) {
            list = direct
        } else {
            guard let outer = try tlv.nested(0x8B), let middle = try outer.nested(0x8C), let nested = middle.string(0x0D) else {
                throw WireError.missingTag(0x01)
            }
            list = nested
        }
        return list.split(separator: ";", omittingEmptySubsequences: true).map(String.init)
    }

    /// 0A/0x02 response. FileDownloadService0A.java:163-172. Tags 0x04 (maxBlockSize, short) and 0x05 (timeout, short)
    /// are required. The version string (0x01) is optional here. Gadgetbridge reads it as required.
    public static func legacyParameters(_ body: [UInt8]) throws -> LegacyFileParameters {
        let tlv = try WireTLV(parsing: body)
        let maxBlock = try prefixU16(try tlv.require(0x04))
        let timeout = try prefixU16(try tlv.require(0x05))
        return LegacyFileParameters(version: tlv.string(0x01), maxBlockSize: maxBlock, timeoutSeconds: timeout)
    }

    /// 0A/0x03 response. FileDownloadService0A.java:202-212. Tag 0x02 is the file length (int). Missing means 0,
    /// as in Gadgetbridge's default field value.
    public static func legacyFileLength(_ body: [UInt8]) throws -> Int32 {
        let tlv = try WireTLV(parsing: body)
        guard let raw = tlv.bytes(0x02) else { return 0 }
        return Int32(bitPattern: try prefixU32(raw))
    }

    /// 0A/0x04 ack (the RequestBlock response). FileDownloadService0A.java:244-253: OK when tag 0x7F, read as int,
    /// equals 0x000186A0 (100000). Gadgetbridge ignores the ack in its block path. This port treats a non-OK ack as an error.
    public static func legacyBlockAck(_ body: [UInt8]) throws -> Bool {
        let tlv = try WireTLV(parsing: body)
        return try prefixU32(try tlv.require(0x7F)) == 0x000186A0
    }

    /// 0A/0x05 data packet. FileDownloadService0A.java:270-285: the first byte is the packet number, the rest is data.
    public static func legacyBlockData(_ body: [UInt8]) throws -> LegacyBlock {
        guard let number = body.first else { throw WireError.truncated("0A/05 packet number") }
        return LegacyBlock(number: number, data: Array(body.dropFirst()))
    }

    // MARK: new sync 2C

    /// 2C/0x01 response. FileDownloadService2C.java:107-113: tags 0x01 name, 0x02 type, 0x03 file id, 0x04 size (int).
    public static func newSyncInit(_ body: [UInt8]) throws -> NewSyncInit {
        let tlv = try WireTLV(parsing: body)
        let name = String(decoding: try tlv.require(0x01).prefix { $0 != 0 }, as: UTF8.self)
        return NewSyncInit(
            fileName: name,
            fileTypeByte: try firstByte(try tlv.require(0x02)),
            fileId: try firstByte(try tlv.require(0x03)),
            fileSize: Int32(bitPattern: try prefixU32(try tlv.require(0x04)))
        )
    }

    /// 2C/0x02 response. FileDownloadService2C.java:143-147: tag 0x01 file id, tag 0x03 SHA-256 hash.
    public static func newSyncHash(_ body: [UInt8]) throws -> NewSyncHash {
        let tlv = try WireTLV(parsing: body)
        return NewSyncHash(fileId: try firstByte(try tlv.require(0x01)), hash: try tlv.require(0x03))
    }

    /// 2C/0x03 response. FileDownloadService2C.java:184-191: 0x01 file id, 0x02 timeout (byte), 0x03 burst size (short),
    /// 0x04 max block size (int), 0x05 noEncrypt (bool, optional, default false).
    public static func newSyncInfo(_ body: [UInt8]) throws -> NewSyncInfo {
        let tlv = try WireTLV(parsing: body)
        let noEncrypt = tlv.bytes(0x05).map { $0.first == 0x01 } ?? false
        return NewSyncInfo(
            fileId: try firstByte(try tlv.require(0x01)),
            timeoutSeconds: try firstByte(try tlv.require(0x02)),
            burstSize: try prefixU16(try tlv.require(0x03)),
            maxBlockSize: Int32(bitPattern: try prefixU32(try tlv.require(0x04))),
            noEncrypt: noEncrypt
        )
    }

    /// 2C/0x05 data packet. FileDownloadService2C.java:230-251. Needs at least the 6 header bytes (file id, offset, unknown).
    public static func newSyncBlockData(_ body: [UInt8]) throws -> NewSyncBlock {
        guard body.count >= 6 else { throw WireError.truncated("2C/05 header") }
        return NewSyncBlock(
            fileId: body[0],
            offset: Int32(bitPattern: try prefixU32(Array(body[1..<5]))),
            unknown: body[5],
            data: Array(body.dropFirst(6))
        )
    }

    // MARK: DeviceConfig 0x31

    /// 01/0x31 response, FileDownloadService-independent. DeviceConfig.java:1820-1826: tag 0x02 bitmap. Bit 0x02
    /// TruSleep, 0x04 RRI, 0x08 GPS. A missing tag gives all false.
    public static func settingRelated(_ body: [UInt8]) throws -> HuaweiFileDownloadCapabilities {
        let tlv = try WireTLV(parsing: body)
        let bitmap = tlv.bytes(0x02)?.first ?? 0
        return HuaweiFileDownloadCapabilities(
            truSleepNewSync: bitmap & 0x02 != 0,
            rriNewSync: bitmap & 0x04 != 0,
            gpsNewSync: bitmap & 0x08 != 0
        )
    }

    // MARK: byte helpers (mirror ByteBuffer: read the leading bytes, fail when too short)

    static func firstByte(_ bytes: [UInt8]) throws -> UInt8 {
        guard let b = bytes.first else { throw WireError.truncated("empty value") }
        return b
    }

    static func prefixU16(_ bytes: [UInt8]) throws -> UInt16 {
        guard bytes.count >= 2 else { throw WireError.truncated("u16 of \(bytes.count) bytes") }
        return UInt16(bytes[0]) << 8 | UInt16(bytes[1])
    }

    static func prefixU32(_ bytes: [UInt8]) throws -> UInt32 {
        guard bytes.count >= 4 else { throw WireError.truncated("u32 of \(bytes.count) bytes") }
        return bytes.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
    }
}

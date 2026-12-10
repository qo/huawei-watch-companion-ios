import Foundation

// P2P service 0x34, command 0x01 (Gadgetbridge devices/huawei/packets/P2P.java, AGPL-3.0). The app's existing
// messaging layer (HuaSideload/HuaweiFeatures.swift, enum P2P) uses the same tags and widths; this type is the
// WatchCore copy with a different name so both can be imported. Tags: 01 kind (byte), 02 sequence (short),
// 03 source package, 04 destination package, 05/06 fingerprints (data kind only), 07 payload, 08 code (int for an
// ack in a request, byte or int in a response).

public enum HuaweiP2PKind {
    public static let ping: UInt8 = 1        // cmd 1: app presence check; the reply code tells whether the app runs
    public static let data: UInt8 = 2        // cmd 2: a payload to/from the app
    public static let ack: UInt8 = 3         // cmd 3: acknowledgement of an incoming command (code 0xCF = received)
    public static let getVersion: UInt8 = 4  // cmd 4: app version query
}

public struct HuaweiP2PCommand: Equatable, Sendable {
    public var kind: UInt8
    public var sequence: UInt16
    public var source: String
    public var destination: String
    public var sourceFingerprint: String?
    public var destinationFingerprint: String?
    /// Payload (tag 07). Absent or empty payloads are omitted from the request, as in Java.
    public var data: [UInt8]?
    /// Request: the ack code (tag 08, int). Response: the reply code (tag 08, default 0).
    public var code: Int

    public init(kind: UInt8, sequence: UInt16, source: String, destination: String,
                sourceFingerprint: String? = nil, destinationFingerprint: String? = nil,
                data: [UInt8]? = nil, code: Int = 0) {
        self.kind = kind
        self.sequence = sequence
        self.source = source
        self.destination = destination
        self.sourceFingerprint = sourceFingerprint
        self.destinationFingerprint = destinationFingerprint
        self.data = data
        self.code = code
    }

    /// The TLV body of the request, as Gadgetbridge's P2PCommand.Request builds it. Fingerprints are written only for
    /// data commands, and the code only for acks.
    public func requestBody() -> WireTLV {
        var tlv = WireTLV()
            .with(0x01, byte: kind)
            .with(0x02, u16: sequence)
            .with(0x03, string: source)
            .with(0x04, string: destination)
        if kind == HuaweiP2PKind.data {
            if let sourceFingerprint { tlv = tlv.with(0x05, string: sourceFingerprint) }
            if let destinationFingerprint { tlv = tlv.with(0x06, string: destinationFingerprint) }
        }
        if let data, !data.isEmpty {
            tlv = tlv.with(0x07, data)
        }
        if kind == HuaweiP2PKind.ack {
            tlv = tlv.with(0x08, u32: UInt32(bitPattern: Int32(truncatingIfNeeded: code)))
        }
        return tlv
    }

    /// Parses a response body (Gadgetbridge P2PCommand.Response.parseTlv). Required: kind, sequence, both packages.
    public init(parsing body: [UInt8]) throws {
        let tlv = try WireTLV(parsing: body)
        kind = UInt8(bitPattern: try needTag(tlv.jByte(0x01), 0x01))
        sequence = UInt16(bitPattern: try needTag(tlv.jShort(0x02), 0x02))
        source = try Self.text(tlv, 0x03)
        destination = try Self.text(tlv, 0x04)
        if tlv.contains(0x05) { sourceFingerprint = try Self.text(tlv, 0x05) }
        if tlv.contains(0x06) { destinationFingerprint = try Self.text(tlv, 0x06) }
        data = tlv.bytes(0x07)
        code = try tlv.jAsInteger(0x08) ?? 0
    }

    /// Java getString: the whole value as UTF-8 (no trimming at NUL).
    private static func text(_ tlv: WireTLV, _ tag: UInt8) throws -> String {
        String(decoding: try needTag(tlv.bytes(tag), tag), as: UTF8.self)
    }
}

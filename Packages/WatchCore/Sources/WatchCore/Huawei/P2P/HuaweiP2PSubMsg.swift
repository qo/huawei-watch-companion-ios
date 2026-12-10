import Foundation

// P2P sub-message framing (Gadgetbridge service/devices/huawei/p2p/utils/HuaweiP2PSubMsg.java, AGPL-3.0).
// A 36-byte little-endian header, then the payload. Header: type, version, totalLength (header + payload),
// unknown (written as 0), messageId; bytes 20..35 are padding. Used for payloads such as fitness and track data
// (the dictionary sync does not use it).

public struct HuaweiP2PSubMsg: Equatable, Sendable {
    public static let headerLength = 36

    public var type: Int
    public var version: Int
    public var messageId: Int
    public var data: [UInt8]
    /// As read from the header, or header + payload for a new message
    public private(set) var totalLength: Int

    public init(type: Int, messageId: Int, data: [UInt8]) {
        self.type = type
        self.version = 1
        self.messageId = messageId
        self.data = data
        self.totalLength = Self.headerLength + data.count
    }

    /// Parses a framed message. The header must be complete; the payload length comes from totalLength.
    public init(parsing bytes: [UInt8]) throws {
        guard bytes.count >= Self.headerLength else {
            throw WireError.truncated("sub-message header: \(bytes.count) of \(Self.headerLength) bytes")
        }
        var r = ByteReader(bytes, littleEndian: true)
        type = Int(try r.i32())
        version = Int(try r.i32())
        totalLength = Int(try r.i32())
        _ = try r.i32()                              // unknown
        messageId = Int(try r.i32())
        let payload = totalLength - Self.headerLength
        if payload > 0 {
            guard payload <= bytes.count - Self.headerLength else {
                throw WireError.truncated("sub-message payload \(payload) exceeds \(bytes.count - Self.headerLength)")
            }
            data = Array(bytes[Self.headerLength..<(Self.headerLength + payload)])
        } else {
            data = []
        }
    }

    /// The framed bytes: the 36-byte header (unknown written as 0, padding zero) followed by the payload.
    public func serialized() -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(Self.headerLength + data.count)
        func le(_ value: Int) { out += Bytes.littleEndian(Int32(truncatingIfNeeded: value)) }
        le(type)
        le(version)
        le(Self.headerLength + data.count)
        le(0)
        le(messageId)
        out += [UInt8](repeating: 0, count: Self.headerLength - out.count)
        out += data
        return out
    }
}

/// Message ids for sub-messages: a counter that wraps at 1000000 and starts at 1 (Gadgetbridge HuaweiP2PSubMsg.getNext).
public struct HuaweiP2PSubMsgSequence: Sendable {
    private var counter = 0

    public init() {}

    public mutating func next() -> Int {
        counter = (counter + 1) % 1_000_000
        return counter
    }
}

extension Bytes {
    /// Little-endian bytes of a fixed-width integer.
    static func littleEndian<T: FixedWidthInteger>(_ value: T) -> [UInt8] {
        withUnsafeBytes(of: value.littleEndian) { Array($0) }
    }
}

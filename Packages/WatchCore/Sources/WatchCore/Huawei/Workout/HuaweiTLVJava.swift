import Foundation

// Java-exact TLV getters for the Huawei ports (Gadgetbridge devices/huawei/HuaweiTLV.java, AGPL-3.0).
// The Java getters read the FIRST value of a tag and decode a fixed width from its start (ByteBuffer semantics:
// big-endian, extra trailing bytes ignored, too few bytes is an error). Absent tags return nil; malformed ones throw.
// These sit beside the shared WireTLV accessors, which are stricter about widths and do not match Gadgetbridge.

/// The Java getter throws MissingTagException for an absent required tag; this turns an optional read into that error.
func needTag<T>(_ value: T?, _ tag: UInt8) throws -> T {
    guard let value else { throw WireError.missingTag(tag) }
    return value
}

extension WireTLV {
    private func javaValue(_ tag: UInt8, atLeast width: Int) throws -> [UInt8]? {
        guard let v = bytes(tag) else { return nil }
        guard v.count >= width else {
            throw WireError.truncated("tag \(String(format: "%02X", tag)): \(v.count) bytes, need \(width)")
        }
        return v
    }

    private static func beBits(_ b: ArraySlice<UInt8>) -> UInt64 {
        b.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
    }

    /// Gadgetbridge getInteger: signed big-endian 32-bit from the first 4 bytes.
    public func jInteger(_ tag: UInt8) throws -> Int32? {
        try javaValue(tag, atLeast: 4).map { Int32(truncatingIfNeeded: WireTLV.beBits($0.prefix(4))) }
    }

    /// Gadgetbridge getShort: signed big-endian 16-bit from the first 2 bytes.
    public func jShort(_ tag: UInt8) throws -> Int16? {
        try javaValue(tag, atLeast: 2).map { Int16(truncatingIfNeeded: WireTLV.beBits($0.prefix(2))) }
    }

    /// Gadgetbridge getByte: signed first byte.
    public func jByte(_ tag: UInt8) throws -> Int8? {
        try javaValue(tag, atLeast: 1).map { Int8(bitPattern: $0[0]) }
    }

    /// Gadgetbridge getLong: signed big-endian 64-bit from the first 8 bytes.
    public func jLong(_ tag: UInt8) throws -> Int64? {
        try javaValue(tag, atLeast: 8).map { Int64(bitPattern: WireTLV.beBits($0.prefix(8))) }
    }

    /// Gadgetbridge getAsInteger: 1 byte unsigned, 2 bytes unsigned, otherwise signed 32-bit from the first 4 bytes.
    public func jAsInteger(_ tag: UInt8) throws -> Int? {
        guard let v = bytes(tag) else { return nil }
        switch v.count {
        case 1: return Int(v[0])
        case 2: return Int(WireTLV.beBits(v[...]))
        default:
            guard v.count >= 4 else {
                throw WireError.truncated("tag \(String(format: "%02X", tag)): \(v.count) bytes in getAsInteger")
            }
            return Int(Int32(truncatingIfNeeded: WireTLV.beBits(v.prefix(4))))
        }
    }

    /// Gadgetbridge getAsLong: 1, 2 and 4 byte widths as in getAsInteger (4 is signed), otherwise signed 64-bit.
    public func jAsLong(_ tag: UInt8) throws -> Int64? {
        guard let v = bytes(tag) else { return nil }
        switch v.count {
        case 1: return Int64(v[0])
        case 2: return Int64(WireTLV.beBits(v[...]))
        case 4: return Int64(Int32(truncatingIfNeeded: WireTLV.beBits(v[...])))
        default:
            guard v.count >= 8 else {
                throw WireError.truncated("tag \(String(format: "%02X", tag)): \(v.count) bytes in getAsLong")
            }
            return Int64(bitPattern: WireTLV.beBits(v.prefix(8)))
        }
    }

    /// Gadgetbridge getObject: the first nested container under the tag; a missing tag is an error.
    public func jRequiredObject(_ tag: UInt8) throws -> WireTLV {
        guard let nested = try nested(tag) else { throw WireError.missingTag(tag) }
        return nested
    }
}

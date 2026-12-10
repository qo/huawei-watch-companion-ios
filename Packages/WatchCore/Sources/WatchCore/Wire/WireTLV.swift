import Foundation

// Huawei link-layer TLV as used inside packet bodies (Gadgetbridge HuaweiTLV.java, AGPL-3.0).
// tag: 1 byte; length: big-endian 7-bit VarInt; value: bytes. Tags with bit 0x80 set hold nested TLVs by convention.
// This is WatchCore's own copy (the app's HuaweiTLV lives in the app module and depends on localization).

public enum WireError: Error, Equatable, CustomStringConvertible {
    case truncated(String)
    case malformed(String)
    case missingTag(UInt8)
    case unexpected(String)

    public var description: String {
        switch self {
        case .truncated(let s): return "truncated: \(s)"
        case .malformed(let s): return "malformed: \(s)"
        case .missingTag(let t): return String(format: "missing tag 0x%02X", t)
        case .unexpected(let s): return "unexpected: \(s)"
        }
    }
}

public enum WireVarInt {
    public static func encode(_ value: Int) -> [UInt8] {
        precondition(value >= 0)
        var out: [UInt8] = [UInt8(value & 0x7F)]
        var v = value >> 7
        while v != 0 {
            out.insert(UInt8((v & 0x7F) | 0x80), at: 0)
            v >>= 7
        }
        return out
    }

    /// Returns (value, bytes consumed) or nil when truncated.
    public static func decode(_ bytes: [UInt8], at offset: Int) -> (value: Int, size: Int)? {
        var result = 0
        var i = offset
        while i < bytes.count {
            let b = bytes[i]
            result += Int(b & 0x7F)
            if b & 0x80 == 0 { return (result, i - offset + 1) }
            guard result < (Int.max >> 8) else { return nil }
            result <<= 7
            i += 1
        }
        return nil
    }
}

public struct WireTLV: Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        public let tag: UInt8
        public let value: [UInt8]
    }

    public private(set) var items: [Item] = []

    public init() {}

    public init(parsing bytes: [UInt8]) throws {
        var i = 0
        while i < bytes.count {
            let tag = bytes[i]
            i += 1
            // Decrypted payloads may end with a single 0x00 byte
            if i == bytes.count && tag == 0 { break }
            guard let size = WireVarInt.decode(bytes, at: i) else { throw WireError.truncated("TLV length of tag \(tag)") }
            i += size.size
            guard size.value <= bytes.count - i else { throw WireError.malformed("TLV tag \(tag) length \(size.value) exceeds \(bytes.count - i)") }
            items.append(Item(tag: tag, value: Array(bytes[i..<(i + size.value)])))
            i += size.value
        }
    }

    // MARK: building

    public func with(_ tag: UInt8, _ value: [UInt8] = []) -> WireTLV {
        var copy = self
        copy.items.append(Item(tag: tag, value: value))
        return copy
    }

    public func with(_ tag: UInt8, byte: UInt8) -> WireTLV { with(tag, [byte]) }
    public func with(_ tag: UInt8, u16: UInt16) -> WireTLV { with(tag, [UInt8(u16 >> 8), UInt8(u16 & 0xFF)]) }
    public func with(_ tag: UInt8, u32: UInt32) -> WireTLV { with(tag, Bytes.bigEndian(u32)) }
    public func with(_ tag: UInt8, string: String) -> WireTLV { with(tag, Array(string.utf8)) }
    public func with(_ tag: UInt8, nested: WireTLV) -> WireTLV { with(tag, nested.serialize()) }

    public func serialize() -> [UInt8] {
        items.flatMap { [$0.tag] + WireVarInt.encode($0.value.count) + $0.value }
    }

    // MARK: reading

    public func contains(_ tag: UInt8) -> Bool { items.contains { $0.tag == tag } }
    public func bytes(_ tag: UInt8) -> [UInt8]? { items.first { $0.tag == tag }?.value }
    public func all(_ tag: UInt8) -> [[UInt8]] { items.filter { $0.tag == tag }.map(\.value) }

    public func require(_ tag: UInt8) throws -> [UInt8] {
        guard let v = bytes(tag) else { throw WireError.missingTag(tag) }
        return v
    }

    /// Big-endian unsigned integer of 1...8 bytes (Gadgetbridge getAsInteger/getInteger semantics).
    public func uint(_ tag: UInt8) -> UInt64? {
        guard let v = bytes(tag), !v.isEmpty, v.count <= 8 else { return nil }
        return v.reduce(0) { $0 << 8 | UInt64($1) }
    }

    public func int(_ tag: UInt8) -> Int? { uint(tag).map { Int(truncatingIfNeeded: $0) } }

    /// Signed big-endian integer (two's complement of the value's width).
    public func signedInt(_ tag: UInt8) -> Int? {
        guard let v = bytes(tag), !v.isEmpty, v.count <= 8 else { return nil }
        let u = v.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        let shift = UInt64(64 - 8 * v.count)
        return Int(Int64(bitPattern: u << shift) >> Int64(shift))
    }

    public func string(_ tag: UInt8) -> String? {
        bytes(tag).map { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    public func nested(_ tag: UInt8) throws -> WireTLV? {
        guard let v = bytes(tag) else { return nil }
        return try WireTLV(parsing: v)
    }

    public func allNested(_ tag: UInt8) throws -> [WireTLV] {
        try all(tag).map { try WireTLV(parsing: $0) }
    }

    /// Structure only (tags and lengths), never values: safe for logs.
    public var shape: String {
        items.map { String(format: "%02X:%d", $0.tag, $0.value.count) }.joined(separator: " ")
    }
}

public enum Bytes {
    public static func bigEndian<T: FixedWidthInteger>(_ value: T) -> [UInt8] {
        withUnsafeBytes(of: value.bigEndian) { Array($0) }
    }

    public static func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined() }

    public static func fromHex(_ hex: String) -> [UInt8]? {
        let chars = Array(hex.utf8)
        guard chars.count % 2 == 0 else { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(chars.count / 2)
        var i = 0
        while i < chars.count {
            guard let b = UInt8(String(decoding: chars[i..<(i + 2)], as: UTF8.self), radix: 16) else { return nil }
            out.append(b)
            i += 2
        }
        return out
    }
}

/// Sequential big-/little-endian reader over a byte buffer (Gadgetbridge uses ByteBuffer, big-endian by default).
public struct ByteReader {
    public let bytes: [UInt8]
    public private(set) var offset: Int
    public var littleEndian = false

    public init(_ bytes: [UInt8], offset: Int = 0, littleEndian: Bool = false) {
        self.bytes = bytes
        self.offset = offset
        self.littleEndian = littleEndian
    }

    public var remaining: Int { bytes.count - offset }
    public var isAtEnd: Bool { offset >= bytes.count }

    public mutating func skip(_ n: Int) throws {
        guard n <= remaining else { throw WireError.truncated("skip \(n) at \(offset)") }
        offset += n
    }

    public mutating func seek(_ position: Int) throws {
        guard position >= 0, position <= bytes.count else { throw WireError.truncated("seek \(position)") }
        offset = position
    }

    public mutating func read(_ n: Int) throws -> [UInt8] {
        guard n >= 0, n <= remaining else { throw WireError.truncated("read \(n) at \(offset) of \(bytes.count)") }
        defer { offset += n }
        return Array(bytes[offset..<(offset + n)])
    }

    public mutating func u8() throws -> UInt8 { try read(1)[0] }
    public mutating func i8() throws -> Int8 { Int8(bitPattern: try u8()) }

    public mutating func u16() throws -> UInt16 { UInt16(truncatingIfNeeded: try uint(2)) }
    public mutating func i16() throws -> Int16 { Int16(bitPattern: try u16()) }
    public mutating func u32() throws -> UInt32 { UInt32(truncatingIfNeeded: try uint(4)) }
    public mutating func i32() throws -> Int32 { Int32(bitPattern: try u32()) }
    public mutating func u64() throws -> UInt64 { try uint(8) }

    public mutating func uint(_ width: Int) throws -> UInt64 {
        let b = try read(width)
        let ordered = littleEndian ? b.reversed() : b
        return ordered.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
    }

    public mutating func float32() throws -> Float { Float(bitPattern: try u32()) }
    public mutating func float64() throws -> Double { Double(bitPattern: try u64()) }
}

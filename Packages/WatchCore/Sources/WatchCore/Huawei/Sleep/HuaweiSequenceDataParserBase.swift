// Port of Gadgetbridge HuaweiSequenceDataParserBase.java (Copyright (C) 2025 Me7c7), AGPL-3.0.
// This Swift port is distributed under AGPL-3.0 as well. Foundation only.
//
// Value readers that mirror the Java sentinel handling, and the TLV walk that turns a sequence-record summary into
// (dictId, dataType, value) entries for HuaweiTrueSleepSequenceDataParser.

import Foundation

enum HuaweiSequenceDataParserBase {
    /// One dictionary entry of a summary: 0x03 dictId, 0x04 dataType, 0x05 value.
    struct Entry: Equatable {
        let dictId: Int32
        let dataType: Int32
        let value: [UInt8]
    }

    /// Java readAsInteger: big-endian, 1...4 bytes. Returns `def` for an empty or oversized value and for the bit
    /// pattern 0xBF800000 (float -1), which the watch uses as "no value".
    static func readAsInteger(_ data: [UInt8], def: Int32) -> Int32 {
        guard !data.isEmpty, data.count <= 4 else { return def }
        if data == [0xBF, 0x80, 0x00, 0x00] { return def }
        var res: UInt32 = 0
        for b in data { res = res << 8 | UInt32(b) }
        return Int32(bitPattern: res)
    }

    /// Java readAsLong: big-endian, 1...8 bytes, `def` otherwise.
    static func readAsLong(_ data: [UInt8], def: Int64) -> Int64 {
        guard !data.isEmpty, data.count <= 8 else { return def }
        var res: UInt64 = 0
        for b in data { res = res << 8 | UInt64(b) }
        return Int64(bitPattern: res)
    }

    /// Java getValueAsLong. dataType 1, 2, 4 are integers, 3 is a long, 5 a string (no value), 6 a double bit pattern.
    static func valueAsLong(dataType: Int32, value: [UInt8], def: Int64) -> Int64 {
        switch dataType {
        case 1, 2, 4:
            return Int64(readAsInteger(value, def: Int32(truncatingIfNeeded: def)))
        case 3:
            return readAsLong(value, def: def)
        case 5:
            return def
        case 6:
            return javaLong(Double(bitPattern: UInt64(bitPattern: readAsLong(value, def: def))))
        default:
            return def
        }
    }

    /// Java `(long) double`: truncation toward zero, NaN becomes 0, out-of-range values saturate.
    static func javaLong(_ d: Double) -> Int64 {
        if d.isNaN { return 0 }
        if d >= 9.2233720368547758e18 { return Int64.max }
        if d <= -9.2233720368547758e18 { return Int64.min }
        return Int64(d.rounded(.towardZero))
    }

    /// Java getAsInteger(tag) without default: 1 byte unsigned, 2 bytes unsigned, otherwise the first four bytes as a
    /// big-endian int (Java's ByteBuffer.getInt throws for 0 or 3 bytes, which skips the entry).
    static func asInteger(_ tlv: WireTLV, _ tag: UInt8) -> Int32? {
        guard let bytes = tlv.bytes(tag) else { return nil }
        switch bytes.count {
        case 1:
            return Int32(bytes[0])
        case 2:
            return Int32(bytes[0]) << 8 | Int32(bytes[1])
        default:
            guard bytes.count >= 4 else { return nil }
            var res: UInt32 = 0
            for b in bytes[0..<4] { res = res << 8 | UInt32(b) }
            return Int32(bitPattern: res)
        }
    }

    /// Java parseTLVData walk: the summary holds container items (tag bit 0x80), each holds container items, and each
    /// of those holds the 0x03/0x04/0x05 leaf fields. Entries missing a field are skipped. A malformed nested TLV throws,
    /// as Gadgetbridge's nested parse does.
    static func entries(fromSummary bytes: [UInt8]) throws -> [Entry] {
        let top = try WireTLV(parsing: bytes)
        var out: [Entry] = []
        for level1 in top.items where level1.tag & 0x80 != 0 {
            let middle = try WireTLV(parsing: level1.value)
            for level2 in middle.items where level2.tag & 0x80 != 0 {
                let leaf = try WireTLV(parsing: level2.value)
                guard let dictId = asInteger(leaf, 0x03),
                      let dataType = asInteger(leaf, 0x04),
                      let value = leaf.bytes(0x05) else { continue }
                out.append(Entry(dictId: dictId, dataType: dataType, value: value))
            }
        }
        return out
    }
}

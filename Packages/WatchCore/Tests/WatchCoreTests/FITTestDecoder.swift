import Foundation

/// Minimal FIT decoder used only by the tests, to round-trip what `FITEncoder` writes. It supports exactly the features
/// the encoder uses (little-endian definitions, no compressed timestamps, no developer fields) and fails loudly on
/// anything else. The CRC is computed bit by bit (CRC-16/ARC, reflected polynomial 0xA001), independently of the
/// encoder's nibble table.
enum FITTestDecoder {
    struct Field {
        let number: UInt8
        let baseType: UInt8
        let raw: [UInt8]

        var unsigned: UInt64 {
            raw.enumerated().reduce(UInt64(0)) { $0 | (UInt64($1.element) << (8 * UInt64($1.offset))) }
        }
        var signed32: Int32 { Int32(bitPattern: UInt32(truncatingIfNeeded: unsigned)) }
    }

    struct Message {
        let global: UInt16
        let fields: [Field]

        func field(_ number: UInt8) -> Field? { fields.first { $0.number == number } }
        func uint(_ number: UInt8) -> UInt64? { field(number)?.unsigned }
        func int32(_ number: UInt8) -> Int32? { field(number)?.signed32 }
        var fieldNumbers: [UInt8] { fields.map(\.number) }
    }

    struct File {
        let headerSize: Int
        let protocolVersion: UInt8
        let profileVersion: UInt16
        let dataSize: Int
        let dataType: String
        let headerCRCValid: Bool
        let fileCRCValid: Bool
        let messages: [Message]

        func messages(_ global: UInt16) -> [Message] { messages.filter { $0.global == global } }
    }

    enum DecodeError: Error, Equatable {
        case truncated
        case badLength(expected: Int, actual: Int)
        case unknownLocalType(UInt8)
        case unsupported(String)
    }

    static func decode(_ data: [UInt8]) throws -> File {
        guard data.count >= 14 else { throw DecodeError.truncated }
        let headerSize = Int(data[0])
        guard headerSize == 14 else { throw DecodeError.unsupported("header size \(headerSize)") }
        let dataSize = Int(le(data, 4, 4))
        let dataType = String(decoding: data[8..<12], as: UTF8.self)
        let headerCRCValid = bitwiseCRC16(Array(data[0..<12])) == UInt16(le(data, 12, 2))
        let expectedLength = headerSize + dataSize + 2
        guard data.count == expectedLength else { throw DecodeError.badLength(expected: expectedLength, actual: data.count) }
        let fileCRCValid = bitwiseCRC16(Array(data[0..<(data.count - 2)])) == UInt16(le(data, data.count - 2, 2))

        struct Definition {
            let global: UInt16
            let fields: [(number: UInt8, size: Int, baseType: UInt8)]
        }
        var definitions: [UInt8: Definition] = [:]
        var messages: [Message] = []
        var pos = headerSize
        let end = headerSize + dataSize
        while pos < end {
            let header = data[pos]
            pos += 1
            guard header & 0x80 == 0 else { throw DecodeError.unsupported("compressed timestamp header") }
            let local = header & 0x0F
            if header & 0x40 != 0 {
                guard header & 0x20 == 0 else { throw DecodeError.unsupported("developer fields") }
                guard pos + 5 <= end else { throw DecodeError.truncated }
                guard data[pos + 1] == 0 else { throw DecodeError.unsupported("big-endian definition") }
                let global = UInt16(le(data, pos + 2, 2))
                let count = Int(data[pos + 4])
                pos += 5
                var fields: [(number: UInt8, size: Int, baseType: UInt8)] = []
                for _ in 0..<count {
                    guard pos + 3 <= end else { throw DecodeError.truncated }
                    fields.append((data[pos], Int(data[pos + 1]), data[pos + 2]))
                    pos += 3
                }
                definitions[local] = Definition(global: global, fields: fields)
            } else {
                guard let definition = definitions[local] else { throw DecodeError.unknownLocalType(local) }
                var fields: [Field] = []
                for spec in definition.fields {
                    guard pos + spec.size <= end else { throw DecodeError.truncated }
                    fields.append(Field(number: spec.number, baseType: spec.baseType, raw: Array(data[pos..<(pos + spec.size)])))
                    pos += spec.size
                }
                messages.append(Message(global: definition.global, fields: fields))
            }
        }
        return File(headerSize: headerSize, protocolVersion: data[1], profileVersion: UInt16(le(data, 2, 2)),
                    dataSize: dataSize, dataType: dataType, headerCRCValid: headerCRCValid,
                    fileCRCValid: fileCRCValid, messages: messages)
    }

    /// CRC-16/ARC, bit by bit. Check value for "123456789" is 0xBB3D.
    static func bitwiseCRC16(_ bytes: [UInt8]) -> UInt16 {
        var crc: UInt16 = 0
        for byte in bytes {
            crc ^= UInt16(byte)
            for _ in 0..<8 {
                crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xA001 : crc >> 1
            }
        }
        return crc
    }

    private static func le(_ data: [UInt8], _ offset: Int, _ count: Int) -> UInt64 {
        (0..<count).reduce(UInt64(0)) { $0 | (UInt64(data[offset + $1]) << (8 * UInt64($1))) }
    }
}

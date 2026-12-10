// Port of Gadgetbridge HuaweiTruSleepParser.java (Copyright (C) 2024 Martin.JM), AGPL-3.0.
// This Swift port is distributed under AGPL-3.0 as well. Foundation only.
//
// Decodes the TruSleep binary files: the state file (time ranges) and the data file (accelerometer and PPG samples).
// Gadgetbridge's analyze() step for these ranges is not implemented upstream (FIXME), so this file produces no sleep
// sessions. Sleep sessions with stages come from the sequence-data path, see HuaweiSleepSessionParser.
//
// All integers are little-endian, as in the Java source. Values that Gadgetbridge would reject (a packet that fails to
// decode) are dropped whole; nothing partial is emitted.

import Foundation

public enum HuaweiTruSleepParser {
    public static let tagAcc: UInt8 = 1
    public static let tagPpg: UInt8 = 2

    /// One 16-byte record of the state file. Times are epoch seconds (UTC) as sent by the watch.
    public struct TruSleepStatus: Equatable, Sendable {
        public let startTime: Int32
        public let endTime: Int32

        public init(startTime: Int32, endTime: Int32) {
            self.startTime = startTime
            self.endTime = endTime
        }
    }

    /// Accelerometer packet: timestamp in epoch seconds and a 16-bit activity flag word.
    public struct TruSleepDataAcc: Equatable, Sendable {
        public let startTime: Int32
        public let flags: Int16

        public init(startTime: Int32, flags: Int16) {
            self.startTime = startTime
            self.flags = flags
        }
    }

    /// PPG sample: timestamp in epoch milliseconds (seconds * 1000 + peak * 10, as Gadgetbridge computes it).
    public struct TruSleepDataPpg: Equatable, Sendable {
        public let startTime: Int64
        public let flags: Int16

        public init(startTime: Int64, flags: Int16) {
            self.startTime = startTime
            self.flags = flags
        }
    }

    public struct TruSleepData: Equatable, Sendable {
        public var dataACCs: [TruSleepDataAcc] = []
        public var dataPPGs: [TruSleepDataPpg] = []

        public init() {}
    }

    private static let compressionRaw: UInt8 = 0xAA
    private static let compressionComp: UInt8 = 0xBB
    private static let compressionRestart: UInt8 = 0xFF

    /// State file: 16-byte records (start int32, end int32, 8 unknown bytes). Trailing partial records are ignored.
    public static func parseState(_ bytes: [UInt8]) -> [TruSleepStatus] {
        var reader = ByteReader(bytes, littleEndian: true)
        var out: [TruSleepStatus] = []
        while reader.remaining >= 0x10 {
            guard let start = try? reader.i32(), let end = try? reader.i32(), (try? reader.skip(8)) != nil else { break }
            out.append(TruSleepStatus(startTime: start, endTime: end))
        }
        return out
    }

    /// Data file: a stream of tagged packets, zero padding is skipped. Tag 1 is an ACC packet (1-byte length),
    /// tag 2 a PPG packet (2-byte length). A packet whose length runs past the end stops the stream; a packet that
    /// fails to decode is dropped and the stream continues.
    public static func parseData(_ bytes: [UInt8]) -> TruSleepData {
        var sleepData = TruSleepData()
        var reader = ByteReader(bytes, littleEndian: true)
        while reader.remaining > 0 {
            guard let tag = try? reader.u8() else { break }
            if tag != tagAcc && tag != tagPpg { continue }

            if tag == tagAcc {
                guard let length = try? reader.u8(), reader.remaining >= Int(length),
                      let packet = try? reader.read(Int(length)) else { break }
                if let acc = decodeAcc(packet) { sleepData.dataACCs.append(acc) }
            } else {
                guard let length = try? reader.u16(), reader.remaining >= Int(length),
                      let packet = try? reader.read(Int(length)) else { break }
                if let ppgs = decodePpg(packet) { sleepData.dataPPGs.append(contentsOf: ppgs) }
            }
        }
        return sleepData
    }

    // MARK: packet decoders (Gadgetbridge TruSleepData.decodeAcc / decodePpg)

    /// Timestamp (int32) then flags (int16). Bytes after the flags are ignored, as in Gadgetbridge.
    static func decodeAcc(_ data: [UInt8]) -> TruSleepDataAcc? {
        var reader = ByteReader(data, littleEndian: true)
        guard let start = try? reader.i32(), let flags = try? reader.i16() else { return nil }
        return TruSleepDataAcc(startTime: start, flags: flags)
    }

    /// Timestamp (int32), count (int8, must be 1...127), then the peak section and the amplitude section.
    static func decodePpg(_ data: [UInt8]) -> [TruSleepDataPpg]? {
        var reader = ByteReader(data, littleEndian: true)
        guard let timestamp = try? reader.i32(), let countByte = try? reader.i8() else { return nil }
        let count = Int(countByte)
        guard let peaks = try? decodePeak(count: count, &reader),
              let amps = try? decodeAmp(count: count, &reader) else { return nil }
        // Gadgetbridge's sanity check: both sections must hold exactly `count` values
        guard peaks.count == count, amps.count == count else { return nil }
        var out: [TruSleepDataPpg] = []
        out.reserveCapacity(count)
        for i in 0..<count {
            out.append(TruSleepDataPpg(startTime: Int64(timestamp) * 1000 + Int64(peaks[i]) * 10, flags: amps[i]))
        }
        return out
    }

    /// Raw (0xAA): count int16 values. Compressed (0xBB): first int16, then one unsigned delta byte per value;
    /// the byte 0xFF is a restart followed by a new absolute int16.
    private static func decodePeak(count: Int, _ reader: inout ByteReader) throws -> [Int16] {
        guard count > 0 else { throw WireError.malformed("peak count \(count)") }
        let tag = try reader.u8()
        var out: [Int16] = []
        if tag == compressionRaw {
            guard reader.remaining >= count * 2 else { throw WireError.truncated("raw peaks") }
            for _ in 0..<count { out.append(try reader.i16()) }
        } else if tag == compressionComp {
            var working = try reader.i16()
            out.append(working)
            for _ in 1..<count {
                let c = try reader.u8()
                if c == compressionRestart {
                    working = try reader.i16()
                } else {
                    working = Int16(truncatingIfNeeded: Int(working) + Int(c))
                }
                out.append(working)
            }
        } else {
            throw WireError.unexpected("peak compression tag \(tag)")
        }
        return out
    }

    /// Raw (0xAA): count int16 values. Compressed (0xBB): an int16 offset, then the rest of the packet is signed
    /// delta bytes added to the offset; 0xFF is a restart followed by an absolute int16 (also offset-relative).
    private static func decodeAmp(count: Int, _ reader: inout ByteReader) throws -> [Int16] {
        guard count > 0 else { throw WireError.malformed("amplitude count \(count)") }
        let tag = try reader.u8()
        var out: [Int16] = []
        if tag == compressionRaw {
            guard reader.remaining >= count * 2 else { throw WireError.truncated("raw amplitudes") }
            for _ in 0..<count { out.append(try reader.i16()) }
        } else if tag == compressionComp {
            let offset = try reader.i16()
            var working: Int16 = 0
            while reader.remaining > 0 {
                let c = try reader.i8()
                if UInt8(bitPattern: c) == compressionRestart {
                    let absolute = try reader.i16()
                    working = Int16(truncatingIfNeeded: Int(offset) + Int(absolute))
                } else {
                    working = Int16(truncatingIfNeeded: Int(offset) + Int(c))
                }
                out.append(working)
            }
        } else {
            throw WireError.unexpected("amplitude compression tag \(tag)")
        }
        return out
    }
}

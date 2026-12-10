// Port of Gadgetbridge HuaweiStressParser.java, parseRri (Copyright (C) 2025 Me7c7), AGPL-3.0.
// This Swift port is distributed under AGPL-3.0 as well. Foundation only.
//
// Layout (big-endian): header of 48 bytes: fileSize int64, bitmap int16, version int16, 36 unknown bytes.
// Only version 3 is decoded (Gadgetbridge has no other sample files). Each entry is 66 bytes:
//   startTime int32, endTime int32 (epoch seconds), algorithm int32, score int8, level, cFlag, type, accFlag,
//   ppgFlag (int8 each), 12 float32 features (ignored here).
//
// The stress score is the sample value (0...100). Sentinels never become samples: a score outside 1...100 (0 is
// Gadgetbridge's "no reading", 0xFF reads as -1), a zero start or end time, a non-positive time, and an end before the
// start are all dropped.

import Foundation

public enum HuaweiStressParser {
    static let headerSize = 48
    static let entrySize = 66
    static let origin = "file.rri"

    /// Stress samples from an RRI file, sorted by end time (stable, as Gadgetbridge sorts them). Returns [] when the file
    /// is shorter than the header or uses a version this parser does not decode.
    public static func parse(_ bytes: [UInt8], device: DeviceRef) -> [HealthSample] {
        guard bytes.count >= headerSize else { return [] }
        var reader = ByteReader(bytes)
        guard (try? reader.skip(8)) != nil,
              (try? reader.i16()) != nil,
              let version = try? reader.i16(),
              version == 3 else { return [] }
        guard (try? reader.skip(headerSize - 12)) != nil else { return [] }

        var rows: [(endTime: Int64, sample: HealthSample)] = []
        while reader.remaining >= entrySize {
            guard let entry = try? reader.read(entrySize) else { break }
            var e = ByteReader(entry)
            guard let startTime = try? e.i32(), let endTime = try? e.i32(), (try? e.skip(4)) != nil,
                  let score = try? e.i8() else { continue }
            // Gadgetbridge skips zero start/end times; negative times are not valid watch time either
            guard startTime > 0, endTime > 0, endTime >= startTime else { continue }
            // 1...100 only: 0 and the 0xFF sentinel (-1) are not readings
            guard (1...100).contains(Int(score)) else { continue }
            let sample = HealthSample(
                kind: .stress,
                start: Date(timeIntervalSince1970: TimeInterval(startTime)),
                end: Date(timeIntervalSince1970: TimeInterval(endTime)),
                value: Double(score),
                origin: origin,
                device: device)
            rows.append((Int64(endTime), sample))
        }
        return stableSorted(rows) { $0.endTime < $1.endTime }.map(\.sample)
    }

    private static func stableSorted<T>(_ items: [T], by areInIncreasingOrder: (T, T) -> Bool) -> [T] {
        items.enumerated().sorted { a, b in
            if areInIncreasingOrder(a.element, b.element) { return true }
            if areInIncreasingOrder(b.element, a.element) { return false }
            return a.offset < b.offset
        }.map(\.element)
    }
}

// Port of Gadgetbridge HuaweiSequenceDataFileParser.java (Copyright (C) 2025 Me7c7), AGPL-3.0.
// This Swift port is distributed under AGPL-3.0 as well. Foundation only.
//
// Layout (all big-endian):
//   file header, 32 bytes: dataSize int32, dictId int32, fileType int16, fileVersion int16, 20 unknown bytes
//   record, 32-byte header: startTime int32, endTime int32, dataVersion int8, summaryType int8,
//                           summaryLength int16, detailLength int32, 16 unknown bytes
//                           then summary (only when dataVersion == 1) and details (detailLength bytes)
//
// Where Gadgetbridge would read on from the wrong offset (a version other than 1, a summary or details length that is
// negative or runs past the end), this parser stops and keeps the records it already decoded. It never guesses where
// the next record starts.

import Foundation

enum HuaweiSequenceDataFileParser {
    static let fileHeaderSize = 32
    static let recordHeaderSize = 32
    /// Gadgetbridge accepts detail blocks up to 20 * 1025 * 1024 bytes
    static let maxDetailLength = 20 * 1025 * 1024

    struct Record: Equatable {
        let startTime: Int32
        let endTime: Int32
        let dataVersion: Int8
        let summaryType: Int8
        let summary: [UInt8]?
        let details: [UInt8]?
    }

    struct FileData: Equatable {
        let dataSize: Int32
        let dictId: Int32
        let fileType: Int16
        let fileVersion: Int16
        let records: [Record]
        /// Structure only (never values), for the sync log
        let warnings: [String]
    }

    static func parse(_ data: [UInt8]) throws -> FileData {
        guard data.count >= fileHeaderSize else { throw WireError.truncated("sequence file header") }
        var reader = ByteReader(data)
        let dataSize = try reader.i32()
        let dictId = try reader.i32()
        let fileType = try reader.i16()
        let fileVersion = try reader.i16()
        _ = try reader.read(20)

        var records: [Record] = []
        var warnings: [String] = []
        var stopped = false
        while reader.remaining >= recordHeaderSize {
            let startTime = try reader.i32()
            let endTime = try reader.i32()
            let dataVersion = try reader.i8()
            let summaryType = try reader.i8()
            let summaryLength = Int(try reader.i16())
            let detailLength = Int(try reader.i32())
            _ = try reader.read(16)

            guard dataVersion == 1 else {
                warnings.append("sequence record version \(dataVersion) not supported; stopped")
                stopped = true
                break
            }
            guard summaryLength >= 0 else {
                warnings.append("sequence summary length invalid; stopped")
                stopped = true
                break
            }
            guard summaryLength <= reader.remaining else {
                warnings.append("sequence summary exceeds remaining data; stopped")
                stopped = true
                break
            }
            let summary = try reader.read(summaryLength)

            var details: [UInt8]?
            if detailLength == 0 {
                details = nil
            } else if detailLength < 0 || detailLength > maxDetailLength {
                warnings.append("sequence detail length invalid; stopped")
                stopped = true
                break
            } else if detailLength > reader.remaining {
                warnings.append("sequence details exceed remaining data; stopped")
                stopped = true
                break
            } else {
                details = try reader.read(detailLength)
            }

            records.append(Record(startTime: startTime, endTime: endTime, dataVersion: dataVersion,
                                  summaryType: summaryType, summary: summary, details: details))
        }
        if !stopped && reader.remaining > 0 {
            warnings.append("sequence data has \(reader.remaining) trailing bytes")
        }
        return FileData(dataSize: dataSize, dictId: dictId, fileType: fileType, fileVersion: fileVersion,
                        records: records, warnings: warnings)
    }
}

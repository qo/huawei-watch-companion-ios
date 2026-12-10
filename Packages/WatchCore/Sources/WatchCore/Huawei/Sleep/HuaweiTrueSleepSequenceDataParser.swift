// Port of Gadgetbridge HuaweiTrueSleepSequenceDataParser.java (Copyright (C) 2025 Me7c7), AGPL-3.0.
// This Swift port is distributed under AGPL-3.0 as well. Foundation only.
//
// Only the summary fields that the sleep session needs are ported: fall-asleep, bed, rising and wake-up times, validData
// and sleepScore. The other Gadgetbridge summary fields (HRV, SpO2, breathing, heart-rate baselines, RDI, ...) have no
// place in the SyncBatch contract and are not decoded.
//
// Java "-1" (not present) is modelled as nil. Gadgetbridge's `>= 0` checks are kept, plus an upper bound of Int32.max on
// epoch-second fields, so an impossible time never reaches the store.

import Foundation

enum HuaweiTrueSleepSequenceDataParser {
    static let dictFallAsleepTime: Int32 = 700013686
    static let dictBedTime: Int32 = 700013298
    static let dictRisingTime: Int32 = 700013973
    static let dictWakeupTime: Int32 = 700013156
    static let dictValidData: Int32 = 700013786
    static let dictSleepScore: Int32 = 700013245

    struct SleepSummary: Equatable {
        var fallAsleepTime: Int64?
        var bedTime: Int64?
        var risingTime: Int64?
        var wakeupTime: Int64?
        var validData: Int?
        var sleepScore: Int?
    }

    /// One per-minute stage record from the details block: `time` epoch seconds, `status` the raw Huawei stage code.
    struct DetailStage: Equatable {
        let time: Int64
        let status: Int
    }

    static func parseSummary(_ tlv: [UInt8]) throws -> SleepSummary {
        var summary = SleepSummary()
        for entry in try HuaweiSequenceDataParserBase.entries(fromSummary: tlv) {
            fill(&summary, dictId: entry.dictId, dataType: entry.dataType, value: entry.value)
        }
        return summary
    }

    static func fill(_ s: inout SleepSummary, dictId: Int32, dataType: Int32, value: [UInt8]) {
        func time(_ def: Int64 = -1) -> Int64? {
            let v = HuaweiSequenceDataParserBase.valueAsLong(dataType: dataType, value: value, def: def)
            return (v >= 0 && v <= Int64(Int32.max)) ? v : nil
        }
        func count() -> Int? {
            let v = HuaweiSequenceDataParserBase.valueAsLong(dataType: dataType, value: value, def: -1)
            return (v >= 0 && v <= Int64(Int32.max)) ? Int(v) : nil
        }
        switch dictId {
        case dictFallAsleepTime: s.fallAsleepTime = time() ?? s.fallAsleepTime
        case dictBedTime: s.bedTime = time() ?? s.bedTime
        case dictRisingTime: s.risingTime = time() ?? s.risingTime
        case dictWakeupTime: s.wakeupTime = time() ?? s.wakeupTime
        case dictValidData: s.validData = count() ?? s.validData
        case dictSleepScore: s.sleepScore = count() ?? s.sleepScore
        default: break
        }
    }

    /// Java correctSummary: when validData is absent the watch's bed/rising times and score are not trustworthy.
    static func correctSummary(_ s: inout SleepSummary) {
        if s.validData == nil {
            s.bedTime = 0
            s.risingTime = 0
            s.sleepScore = nil
        }
    }

    /// Java adjustTimeToMinute: floors to a whole minute (Java `/` truncates toward zero, Swift matches).
    static func adjustTimeToMinute(_ time: Int64) -> Int64 {
        time % 60 != 0 ? (time / 60) * 60 : time
    }

    /// Base time of the per-minute stages: fall-asleep time, or bed time when the device supports it and validData exists.
    static func getTime(fallAsleepTime: Int64, bedTime: Int64, validData: Int?, supportsBedTime: Bool) -> Int64 {
        if !supportsBedTime || validData == nil {
            return adjustTimeToMinute(fallAsleepTime)
        }
        return adjustTimeToMinute(bedTime)
    }

    /// Java parseSleepDetails. The block is 8-byte records: duration (int32 LE, seconds), status (int8), 3 unknown bytes.
    /// Returns nil when the length is not a multiple of 4 (Gadgetbridge then stores no stages). A trailing partial record
    /// is ignored. A record is skipped when duration is 0, not a multiple of 60, or the status is 0; durations over a day
    /// are skipped. Each record expands to one stage per minute.
    static func parseSleepDetails(_ data: [UInt8], time: Int64) -> [DetailStage]? {
        guard data.count % 4 == 0 else { return nil }
        var reader = ByteReader(data, littleEndian: true)
        var out: [DetailStage] = []
        var t = time
        while reader.remaining >= 4 {
            guard let duration = try? reader.i32(),
                  let statusByte = try? reader.i8(),
                  (try? reader.skip(3)) != nil else { break }
            let status = Int(statusByte)
            if duration == 0 || status == 0 || duration % 60 != 0 { continue }
            let minutes = Int(duration) / 60
            if minutes > 1440 { continue }
            var i = 0
            while i < minutes {
                out.append(DetailStage(time: t, status: status))
                t += 60
                i += 1
            }
        }
        return out
    }
}

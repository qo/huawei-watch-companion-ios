import Foundation

// Ported from Gadgetbridge (AGPL-3.0, Copyright (C) 2024 Damien Gaignon, Martin.JM):
//   service/devices/huawei/requests/GetSleepDataRequest.java (timestamp and duration decoding, lines 67-94)
//   devices/huawei/HuaweiSleepSessionProvider.kt (sleepStageToActivityKind, lines 67-76)
//   devices/huawei/packets/FitnessData.java (MessageData.SleepResponse.parseTlv, lines 299-312)
// This file is a derivative of AGPL-3.0 source and is distributed under the same license.
//
// Scope: LEGACY sleep (service 0x07 cmd 0x0C/0x0D) only. It is not TruSleep (service 0x07 cmd 0x16, another module).
// Gadgetbridge builds its sleep sessions from a separate stats table; the watch's legacy packets carry only segments,
// so sessions here are formed by grouping segments with gaps (see `legacySleepSessions`). That grouping is our
// choice, not Gadgetbridge's.
// Legacy sleep carries no score, so SleepSession.score is always nil.

/// One legacy sleep segment, before it is grouped into a session.
public struct LegacySleepSegment: Equatable, Sendable {
    public var stage: SleepStage
    public var start: Date
    public var end: Date
    /// The watch reported this segment with the nap type (5).
    public var isNap: Bool

    public init(stage: SleepStage, start: Date, end: Date, isNap: Bool) {
        self.stage = stage
        self.start = start
        self.end = end
        self.isNap = isNap
    }
}

/// Result of one SleepData page.
public struct LegacySleepPage: Equatable, Sendable {
    /// The 0x81/0x02 number echoed by the watch (see MotionDataPage.number).
    public var number: Int
    public var segments: [LegacySleepSegment]
    /// Structure-only messages (no values), safe for logs.
    public var warnings: [String]

    public init(number: Int, segments: [LegacySleepSegment], warnings: [String]) {
        self.number = number
        self.segments = segments
        self.warnings = warnings
    }
}

extension FitnessParser {
    /// Legacy sleep stage code to canonical stage (HuaweiSleepSessionProvider.sleepStageToActivityKind).
    /// 1 light, 2 REM, 3 deep, 4 awake, 5 nap (mapped to light, flagged as a nap). Anything else is unknown: nil.
    static func legacySleepStage(code: Int) -> (stage: SleepStage, isNap: Bool)? {
        switch code {
        case 1: return (.light, false)
        case 2: return (.rem, false)
        case 3: return (.deep, false)
        case 4: return (.awake, false)
        case 5: return (.light, true)
        default: return nil
        }
    }

    /// SleepData (0x0D) page.
    ///
    /// Layout (MessageData.SleepResponse.parseTlv, lines 301-311):
    ///   0x81 { 0x02: short number, 0x83 x N { 0x04: byte type, 0x05: 6 bytes } }
    /// Bytes 0-3 of 0x05 are the big-endian epoch seconds (a Java int: read as signed 32-bit, line 80-84 of
    /// GetSleepDataRequest). Bytes 4-5 are the duration in minutes, unsigned (lines 86-88). Gadgetbridge then
    /// computes `duration = (short)(minutes * 60)` (line 89), so durations of 547 minutes and above wrap negative.
    /// That wrap is mirrored, and the resulting negative span is dropped with a warning.
    public static func sleepData(body: [UInt8]) throws -> LegacySleepPage {
        let c = try container(body)
        let number = signedBE(try requireWidth(c, 0x02, 2))

        var segments: [LegacySleepSegment] = []
        var warnings: [String] = []
        for (index, raw) in c.all(0x83).enumerated() {
            guard let sub = try? WireTLV(parsing: raw),
                  let typeBytes = exact(sub, 0x04, 1),
                  let ts = exact(sub, 0x05, 6) else {
                warnings.append("sleep sub-container \(index): malformed, skipped")
                continue
            }
            let epoch = Int(Int32(bitPattern: UInt32(ts[0]) << 24 | UInt32(ts[1]) << 16 | UInt32(ts[2]) << 8 | UInt32(ts[3])))
            let minutes = Int(ts[4]) << 8 | Int(ts[5])
            // (short)(durationInt * 60): truncate to a signed 16-bit value, as Java does.
            let durationSeconds = Int(Int16(truncatingIfNeeded: minutes * 60))
            let end = epoch + durationSeconds

            // Java's type is a signed byte, but every valid code is 1...5, so a plain Int8 read is enough.
            let code = Int(Int8(bitPattern: typeBytes[0]))
            guard epoch > 0 else {
                warnings.append("sleep sub-container \(index): non-positive timestamp, skipped")
                continue
            }
            guard let mapped = legacySleepStage(code: code) else {
                warnings.append("sleep sub-container \(index): unknown stage code, skipped")
                continue
            }
            guard end > epoch else {
                warnings.append("sleep sub-container \(index): zero or wrapped negative duration, skipped")
                continue
            }
            segments.append(LegacySleepSegment(
                stage: mapped.stage,
                start: Date(timeIntervalSince1970: TimeInterval(epoch)),
                end: Date(timeIntervalSince1970: TimeInterval(end)),
                isNap: mapped.isNap
            ))
        }
        return LegacySleepPage(number: number, segments: segments, warnings: warnings)
    }
}

/// Groups legacy segments into sessions. Segments are sorted by start. A segment starts a new session when it begins
/// more than `maxGap` after the latest end seen so far (overlaps join the current session). `maxGap` is our default,
/// not a Gadgetbridge value.
public func legacySleepSessions(
    segments: [LegacySleepSegment],
    device: DeviceRef,
    maxGap: TimeInterval = 30 * 60
) -> [SleepSession] {
    let sorted = segments.sorted { a, b in
        a.start != b.start ? a.start < b.start : a.end < b.end
    }
    var groups: [[LegacySleepSegment]] = []
    var groupEnd: Date?
    for segment in sorted {
        if let current = groupEnd, segment.start.timeIntervalSince(current) <= maxGap {
            groups[groups.count - 1].append(segment)
            groupEnd = max(current, segment.end)
        } else {
            groups.append([segment])
            groupEnd = segment.end
        }
    }

    return groups.compactMap { group in
        guard let start = group.map(\.start).min(), let end = group.map(\.end).max() else { return nil }
        return SleepSession(
            start: start,
            end: end,
            segments: group.map { SleepSegment(stage: $0.stage, start: $0.start, end: $0.end) },
            score: nil,
            isNap: group.allSatisfy(\.isNap),
            origin: "fitness.sleep",
            device: device
        )
    }
}

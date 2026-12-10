// Port of the sleep-session conversion from Gadgetbridge HuaweiSleepSessionProvider.kt (Copyright (C) Gadgetbridge
// contributors), SleepSessionProvider.sanitizeStages, and the persistence step in HuaweiSupportProvider.java
// (downloadDictTrueSleepData). AGPL-3.0; this Swift port is distributed under AGPL-3.0 as well. Foundation only.
//
// Gadgetbridge stores one stats row per sleep summary and one stage row per minute of the details block, then builds
// sessions from the rows inside each stats row's [fall-asleep, wake-up] window. This parser does the same for the rows
// decoded from one file, instead of the app database.
//
// Deliberate differences from Gadgetbridge, all to honour the "never fabricate" rule:
//  - Gadgetbridge fills a gap before the first stage, and a session with no stages at all, with LIGHT sleep. Here the
//    fill is `asleepUnspecified`: the watch reported sleep but no stage.
//  - Huawei stage codes outside 1...5 are Gadgetbridge's UNKNOWN; here they are `asleepUnspecified`.
//  - Summaries without a fall-asleep or wake-up time are dropped before the overlap check. Gadgetbridge would
//    store them with a -1 second timestamp, and such a record could hide valid ones.
//  - The sleep score is kept only when it is 1...100 (Gadgetbridge's score provider also ignores 0).

import Foundation

public struct HuaweiSleepSessionOutput: Equatable, Sendable {
    public var sessions: [SleepSession]
    /// Structure only, no values, for the sync log
    public var warnings: [String]

    public init(sessions: [SleepSession], warnings: [String]) {
        self.sessions = sessions
        self.warnings = warnings
    }
}

public enum HuaweiSleepSessionParser {
    /// Gadgetbridge HuaweiSleepSessionProvider.LOOK_BACK_SECONDS
    static let lookBackSeconds = 12 * 60 * 60
    public static let origin = "file.sleep_details"

    /// Huawei stage code to SleepStage, as in Gadgetbridge HuaweiSleepSessionProvider.sleepStageToActivityKind:
    /// 1 light, 2 REM, 3 deep, 4 awake, 5 nap (mapped to light, as Gadgetbridge does; isNap stays false).
    public static func sleepStage(forHuaweiCode code: Int) -> SleepStage {
        switch code {
        case 1: return .light
        case 2: return .rem
        case 3: return .deep
        case 4: return .awake
        case 5: return .light
        default: return .asleepUnspecified
        }
    }

    /// Parses one sleep-details file (dictionary-based SLEEP_DETAILS sequence file).
    /// - Parameters:
    ///   - fileBytes: the downloaded file.
    ///   - windowFrom: tsFrom, epoch seconds (inclusive). Gadgetbridge looks back `lookBackSeconds` before it for stats rows.
    ///   - windowTo: tsTo, epoch seconds (exclusive for session starts).
    ///   - supportsBedTime: the device capability that selects bed time as the stage base (HuaweiSupportProvider).
    ///   - device: the watch, for the deterministic sync IDs.
    public static func parse(fileBytes: [UInt8], windowFrom: Int, windowTo: Int, supportsBedTime: Bool,
                             device: DeviceRef) -> HuaweiSleepSessionOutput {
        let file: HuaweiSequenceDataFileParser.FileData
        do {
            file = try HuaweiSequenceDataFileParser.parse(fileBytes)
        } catch {
            return HuaweiSleepSessionOutput(sessions: [], warnings: ["sleep file header invalid"])
        }
        var warnings = file.warnings

        // Stats rows (one per summary) and the stage pool (every minute from every details block), both in file order.
        var stats: [StatsRow] = []
        var stagePool: [StageRow] = []
        for record in file.records {
            // Gadgetbridge parseData: only version 1 records, summary type 2, and fileType != 2 yield a summary
            guard file.fileType != 2, record.dataVersion == 1, record.summaryType == 2, let summaryBytes = record.summary else {
                continue
            }
            var summary: HuaweiTrueSleepSequenceDataParser.SleepSummary
            do {
                summary = try HuaweiTrueSleepSequenceDataParser.parseSummary(summaryBytes)
            } catch {
                warnings.append("sleep summary skipped: malformed TLV")
                continue
            }
            HuaweiTrueSleepSequenceDataParser.correctSummary(&summary)
            guard let fallAsleep = summary.fallAsleepTime, let wakeup = summary.wakeupTime else {
                warnings.append("sleep summary without fall-asleep or wake-up time skipped")
                continue
            }

            let baseTime = HuaweiTrueSleepSequenceDataParser.getTime(
                fallAsleepTime: fallAsleep,
                bedTime: summary.bedTime ?? -1,
                validData: summary.validData,
                supportsBedTime: supportsBedTime)
            let minutes = HuaweiTrueSleepSequenceDataParser.parseSleepDetails(record.details ?? [], time: baseTime) ?? []
            for stage in minutes {
                stagePool.append(StageRow(timeMs: stage.time * 1000, status: stage.status))
            }

            let score: Int? = summary.sleepScore.flatMap { (1...100).contains($0) ? $0 : nil }
            stats.append(StatsRow(startMs: fallAsleep * 1000, endMs: wakeup * 1000, score: score))
        }

        // Gadgetbridge getSleepSamples: a row counts when its fall-asleep or its wake-up is inside the look-back window.
        let fromMs = Int64(windowFrom - lookBackSeconds) * 1000
        let toMs = Int64(windowTo) * 1000
        let inWindow = stats.filter {
            ($0.startMs >= fromMs && $0.startMs <= toMs) || ($0.endMs >= fromMs && $0.endMs <= toMs)
        }
        let ordered = stableSorted(inWindow) { $0.startMs < $1.startMs }

        // Longest rows first. A row lying inside an accepted one is a partial record and is dropped.
        let longestFirst = stableSorted(ordered) { ($0.endMs - $0.startMs) > ($1.endMs - $1.startMs) }
        var accepted: [StatsRow] = []
        var built: [(startMs: Int64, session: SleepSession)] = []
        for row in longestFirst {
            if accepted.contains(where: { $0.startMs <= row.startMs && row.endMs <= $0.endMs }) { continue }
            accepted.append(row)

            let rowStages = stableSorted(stagePool.filter { $0.timeMs >= row.startMs && $0.timeMs <= row.endMs }) {
                $0.timeMs < $1.timeMs
            }
            guard let segments = sanitize(rowStages, startMs: row.startMs, endMs: row.endMs),
                  let first = segments.first, let last = segments.last else { continue }
            let session = SleepSession(
                start: date(ms: first.startMs),
                end: date(ms: last.endMs),
                segments: segments.map {
                    SleepSegment(stage: $0.stage, start: date(ms: $0.startMs), end: date(ms: $0.endMs))
                },
                score: row.score,
                isNap: false,
                origin: origin,
                device: device)
            built.append((first.startMs, session))
        }

        // Gadgetbridge: keep sessions whose start second is in [tsFrom, tsTo), sorted by start
        let kept = built.filter { $0.startMs / 1000 >= Int64(windowFrom) && $0.startMs / 1000 < Int64(windowTo) }
        let sessions = stableSorted(kept) { $0.startMs < $1.startMs }.map(\.session)
        return HuaweiSleepSessionOutput(sessions: sessions, warnings: warnings)
    }

    // MARK: internals

    private struct StatsRow {
        let startMs: Int64
        let endMs: Int64
        let score: Int?
    }

    private struct StageRow {
        let timeMs: Int64
        let status: Int
    }

    private struct Segment {
        let stage: SleepStage
        let startMs: Int64
        let endMs: Int64
    }

    /// Gadgetbridge SleepSessionProvider.sanitizeStages. Stage end times are the next stage's start (the last one ends at
    /// endMs). Overlaps are cut, touching equal stages merge, and an empty result becomes one segment for the window.
    /// Returns nil when the window is empty or inverted.
    private static func sanitize(_ stages: [StageRow], startMs: Int64, endMs: Int64) -> [Segment]? {
        guard endMs > startMs else { return nil }
        var out: [Segment] = []

        if let first = stages.first, first.timeMs > startMs {
            out.append(Segment(stage: .asleepUnspecified, startMs: startMs, endMs: first.timeMs))
        }
        for (index, sample) in stages.enumerated() {
            let end = index < stages.count - 1 ? stages[index + 1].timeMs : endMs
            let start = max(sample.timeMs, out.last?.endMs ?? sample.timeMs)
            if start >= end { continue }

            let stage = sleepStage(forHuaweiCode: sample.status)
            if let last = out.last, last.stage == stage, last.endMs == start {
                out[out.count - 1] = Segment(stage: stage, startMs: last.startMs, endMs: end)
            } else {
                out.append(Segment(stage: stage, startMs: start, endMs: end))
            }
        }
        if out.isEmpty {
            out.append(Segment(stage: .asleepUnspecified, startMs: startMs, endMs: endMs))
        }
        return out
    }

    /// Stable sort: equal keys keep file order, as Kotlin's sortedBy does.
    private static func stableSorted<T>(_ items: [T], by areInIncreasingOrder: (T, T) -> Bool) -> [T] {
        items.enumerated().sorted { a, b in
            if areInIncreasingOrder(a.element, b.element) { return true }
            if areInIncreasingOrder(b.element, a.element) { return false }
            return a.offset < b.offset
        }.map(\.element)
    }

    private static func date(ms: Int64) -> Date {
        Date(timeIntervalSince1970: Double(ms) / 1000.0)
    }
}

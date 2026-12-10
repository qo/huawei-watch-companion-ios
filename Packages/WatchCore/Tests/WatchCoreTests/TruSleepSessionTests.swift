// Tests for the sleep-session conversion (Huawei/Sleep/HuaweiSleepSessionParser.swift) on hand-built sequence files
// that follow the layout of Gadgetbridge's HuaweiSequenceDataFileParser, HuaweiTrueSleepSequenceDataParser and the
// session provider (AGPL-3.0). No device data is used.
import XCTest
@testable import WatchCore

final class TruSleepSessionTests: XCTestCase {
    private let device = DeviceRef(model: "HUAWEI WATCH GT 7", firmware: "6.1.0.125",
                                   deviceKey: DeviceRef.key(forSerial: "TEST-SERIAL"))

    /// A whole-minute epoch second, so minute flooring does not move it
    private let t: Int64 = 1_800_000_000
    private let day: Int64 = 86_400

    // MARK: builders

    private struct Field {
        let dictId: UInt32
        let dataType: UInt8
        let value: [UInt8]
    }

    private func int64Field(_ id: UInt32, _ v: Int64) -> Field {
        Field(dictId: id, dataType: 3, value: Bytes.bigEndian(v))
    }

    private func int32Field(_ id: UInt32, _ v: Int32) -> Field {
        Field(dictId: id, dataType: 1, value: Bytes.bigEndian(v))
    }

    /// Summary TLV: container 0x81 holding one container 0x82 per field, each holding 0x03 dictId, 0x04 dataType, 0x05 value.
    private func summary(_ fields: [Field]) -> [UInt8] {
        var wrap = WireTLV()
        for f in fields {
            let leaf = WireTLV().with(0x03, u32: f.dictId).with(0x04, byte: f.dataType).with(0x05, f.value)
            wrap = wrap.with(0x82, nested: leaf)
        }
        return WireTLV().with(0x81, nested: wrap).serialize()
    }

    /// Detail record: duration (int32 little-endian, seconds), status (int8), 3 unknown bytes
    private func stage(_ seconds: Int32, _ status: UInt8) -> [UInt8] {
        Bytes.bigEndian(seconds.byteSwapped) + [status, 0, 0, 0]
    }

    /// Sequence record: 32-byte big-endian header, then summary, then details
    private func record(start: Int64, end: Int64, summary: [UInt8], details: [UInt8],
                        version: UInt8 = 1, summaryType: UInt8 = 2, detailLength: Int? = nil) -> [UInt8] {
        let header = Bytes.bigEndian(Int32(start)) + Bytes.bigEndian(Int32(end))
            + [version, summaryType] + Bytes.bigEndian(Int16(summary.count))
            + Bytes.bigEndian(Int32(detailLength ?? details.count)) + [UInt8](repeating: 0, count: 16)
        return header + summary + details
    }

    /// File: 32-byte big-endian header (fileType 1 unless given), then records
    private func file(_ records: [[UInt8]], fileType: Int16 = 1) -> [UInt8] {
        let header = Bytes.bigEndian(Int32(0)) + Bytes.bigEndian(Int32(0x1234))
            + Bytes.bigEndian(fileType) + Bytes.bigEndian(Int16(1)) + [UInt8](repeating: 0, count: 20)
        return records.reduce(header) { $0 + $1 }
    }

    private func parse(_ bytes: [UInt8], from: Int? = nil, to: Int? = nil, supportsBedTime: Bool = false)
        -> HuaweiSleepSessionOutput {
        let lo = from ?? Int(t - 60)
        let hi = to ?? Int(t + 10 * day)
        return HuaweiSleepSessionParser.parse(fileBytes: bytes, windowFrom: lo, windowTo: hi,
                                              supportsBedTime: supportsBedTime, device: device)
    }

    private func date(_ s: Int64) -> Date { Date(timeIntervalSince1970: TimeInterval(s)) }

    private func seg(_ stage: SleepStage, _ start: Int64, _ end: Int64) -> SleepSegment {
        SleepSegment(stage: stage, start: date(start), end: date(end))
    }

    // MARK: sessions

    func testSessionWithScoreAndStages() {
        let summary = summary([
            int64Field(700013686, t),                 // fall asleep
            int64Field(700013156, t + 3600),          // wake up
            int32Field(700013786, 1),                 // validData present
            int32Field(700013245, 82),                // sleep score
        ])
        // 10 min deep, 20 min light, 10 min REM, 20 min awake
        let details = stage(600, 3) + stage(1200, 1) + stage(600, 2) + stage(1200, 4)
        let result = parse(file([record(start: t, end: t + 3600, summary: summary, details: details)]))

        XCTAssertEqual(result.warnings, [])
        XCTAssertEqual(result.sessions.count, 1)
        let session = result.sessions[0]
        XCTAssertEqual(session.start, date(t))
        XCTAssertEqual(session.end, date(t + 3600))
        XCTAssertEqual(session.score, 82)
        XCTAssertFalse(session.isNap)
        XCTAssertEqual(session.origin, "file.sleep_details")
        XCTAssertEqual(session.segments, [
            seg(.deep, t, t + 600),
            seg(.light, t + 600, t + 1800),
            seg(.rem, t + 1800, t + 2400),
            seg(.awake, t + 2400, t + 3600),
        ])
        XCTAssertFalse(session.syncID.isEmpty)
    }

    func testSessionWithoutValidDataHasNilScore() {
        // validData carries the float -1 bit pattern (no value): Gadgetbridge correctSummary drops the score
        let start = t + 90_000
        let summary = summary([
            int64Field(700013686, start),
            int64Field(700013156, start + 1200),
            Field(dictId: 700013786, dataType: 1, value: [0xBF, 0x80, 0x00, 0x00]),
            int32Field(700013245, 70),
        ])
        let result = parse(file([record(start: start, end: start + 1200, summary: summary, details: stage(1200, 1))]))

        XCTAssertEqual(result.sessions.count, 1)
        XCTAssertNil(result.sessions[0].score)
        XCTAssertEqual(result.sessions[0].segments, [seg(.light, start, start + 1200)])
    }

    func testOutOfRangeScoreIsDropped() {
        // 0 is "no reading" and 150 is outside 0...100; neither may become a score
        for score: Int32 in [0, 150] {
            let summary = summary([
                int64Field(700013686, t),
                int64Field(700013156, t + 600),
                int32Field(700013786, 1),
                int32Field(700013245, score),
            ])
            let result = parse(file([record(start: t, end: t + 600, summary: summary, details: stage(600, 1))]))
            XCTAssertEqual(result.sessions.count, 1, "score \(score)")
            XCTAssertNil(result.sessions[0].score, "score \(score)")
        }
    }

    func testSessionWithNoStagesIsOneAsleepSegment() {
        let summary = summary([
            int64Field(700013686, t),
            int64Field(700013156, t + 1200),
            int32Field(700013786, 1),
            int32Field(700013245, 90),
        ])
        let result = parse(file([record(start: t, end: t + 1200, summary: summary, details: [])]))
        XCTAssertEqual(result.sessions.count, 1)
        XCTAssertEqual(result.sessions[0].score, 90)
        XCTAssertEqual(result.sessions[0].segments, [seg(.asleepUnspecified, t, t + 1200)])
    }

    func testStageCodesAndInvalidDetailRecords() {
        let summary = summary([
            int64Field(700013686, t),
            int64Field(700013156, t + 420),
            int32Field(700013786, 1),
        ])
        // Invalid records are skipped without moving time: duration 0, duration 30 (not whole minutes), status 0.
        // Codes: 1 light, 2 REM, 3 deep, 4 awake, 5 nap (light), 9 and 0x80 (unknown -> asleepUnspecified, merged).
        let details = stage(0, 1) + stage(60, 1) + stage(30, 2) + stage(60, 0) + stage(60, 2)
            + stage(60, 3) + stage(60, 4) + stage(60, 5) + stage(60, 9) + stage(60, 0x80)
        let result = parse(file([record(start: t, end: t + 420, summary: summary, details: details)]))

        XCTAssertEqual(result.sessions.count, 1)
        XCTAssertEqual(result.sessions[0].segments, [
            seg(.light, t, t + 60),
            seg(.rem, t + 60, t + 120),
            seg(.deep, t + 120, t + 180),
            seg(.awake, t + 180, t + 240),
            seg(.light, t + 240, t + 300),
            seg(.asleepUnspecified, t + 300, t + 420),
        ])
    }

    func testStageCodeMapping() {
        XCTAssertEqual(HuaweiSleepSessionParser.sleepStage(forHuaweiCode: 1), .light)
        XCTAssertEqual(HuaweiSleepSessionParser.sleepStage(forHuaweiCode: 2), .rem)
        XCTAssertEqual(HuaweiSleepSessionParser.sleepStage(forHuaweiCode: 3), .deep)
        XCTAssertEqual(HuaweiSleepSessionParser.sleepStage(forHuaweiCode: 4), .awake)
        XCTAssertEqual(HuaweiSleepSessionParser.sleepStage(forHuaweiCode: 5), .light)
        XCTAssertEqual(HuaweiSleepSessionParser.sleepStage(forHuaweiCode: 0), .asleepUnspecified)
        XCTAssertEqual(HuaweiSleepSessionParser.sleepStage(forHuaweiCode: -128), .asleepUnspecified)
    }

    func testGapBeforeFirstStageUsesAsleepUnspecified() {
        // Fall asleep at T+30 is floored to T for the stage base. The first stage inside the session is T+60.
        let start = t + 30
        let summary = summary([
            int64Field(700013686, start),
            int64Field(700013156, t + 600),
            int32Field(700013786, 1),
        ])
        let result = parse(file([record(start: start, end: t + 600, summary: summary, details: stage(600, 1))]))
        XCTAssertEqual(result.sessions.count, 1)
        XCTAssertEqual(result.sessions[0].start, date(start))
        XCTAssertEqual(result.sessions[0].segments, [
            seg(.asleepUnspecified, start, t + 60),
            seg(.light, t + 60, t + 600),
        ])
    }

    func testSecondSessionOutsideWindowIsExcluded() {
        let first = summary([int64Field(700013686, t), int64Field(700013156, t + 600), int32Field(700013786, 1)])
        let second = summary([int64Field(700013686, t + day), int64Field(700013156, t + day + 600), int32Field(700013786, 1)])
        let bytes = file([
            record(start: t, end: t + 600, summary: first, details: stage(600, 1)),
            record(start: t + day, end: t + day + 600, summary: second, details: stage(600, 2)),
        ])
        let result = parse(bytes, from: Int(t + day - 60), to: Int(t + 2 * day))
        XCTAssertEqual(result.sessions.map(\.start), [date(t + day)])
    }

    func testAbsentOrSentinelFallAsleepDropsRecord() {
        let noFallAsleep = summary([int64Field(700013156, t + 600), int32Field(700013786, 1)])
        let sentinelFallAsleep = summary([
            int32Field(700013686, -1),                 // 0xFFFFFFFF reads as -1: not present
            int64Field(700013156, t + 600),
            int32Field(700013786, 1),
        ])
        let result = parse(file([
            record(start: t, end: t + 600, summary: noFallAsleep, details: stage(600, 1)),
            record(start: t, end: t + 600, summary: sentinelFallAsleep, details: stage(600, 1)),
        ]))
        XCTAssertEqual(result.sessions, [])
        XCTAssertEqual(result.warnings.count, 2)
    }

    func testTruncatedRecordKeepsEarlierSessions() {
        let good = summary([int64Field(700013686, t), int64Field(700013156, t + 600), int32Field(700013786, 1),
                            int32Field(700013245, 77)])
        // Second record claims 100 detail bytes but none follow: parsing stops, the first session survives
        let bytes = file([
            record(start: t, end: t + 600, summary: good, details: stage(600, 1)),
            record(start: t, end: t + 600, summary: good, details: [], detailLength: 100),
        ])
        let result = parse(bytes)
        XCTAssertEqual(result.sessions.count, 1)
        XCTAssertEqual(result.sessions[0].score, 77)
        XCTAssertFalse(result.warnings.isEmpty)
    }

    func testUnsupportedRecordVersionStops() {
        let good = summary([int64Field(700013686, t), int64Field(700013156, t + 600), int32Field(700013786, 1)])
        let result = parse(file([record(start: t, end: t + 600, summary: good, details: stage(600, 1), version: 2)]))
        XCTAssertEqual(result.sessions, [])
        XCTAssertFalse(result.warnings.isEmpty)
    }

    func testFileShorterThanHeaderYieldsNothing() {
        let result = parse([0, 1, 2, 3, 4])
        XCTAssertEqual(result.sessions, [])
        XCTAssertEqual(result.warnings, ["sleep file header invalid"])
    }
}

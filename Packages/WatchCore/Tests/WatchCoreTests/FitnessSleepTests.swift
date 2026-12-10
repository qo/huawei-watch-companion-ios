import XCTest
@testable import WatchCore

// Legacy sleep (service 0x07, cmd 0x0C/0x0D). Layout: FitnessData.java 301-311 (SleepResponse.parseTlv) and
// GetSleepDataRequest.java 67-94 (timestamp, duration, and the (short)(minutes*60) cast).
final class FitnessSleepTests: XCTestCase {

    private let device = DeviceRef(model: "HUAWEI WATCH GT 7", firmware: "6.1.0.125(SP8C00M00)",
                                   deviceKey: DeviceRef.key(forSerial: "TEST-SERIAL"))
    private let t = 1_796_000_000

    private func date(_ epoch: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(epoch)) }

    /// 0x81 { 0x02 short number, 0x83 x N { 0x04 byte type, 0x05 (4 bytes BE epoch, 2 bytes BE minutes) } }
    private func sleepBody(_ subs: [(type: UInt8, epoch: UInt32, minutes: UInt16)]) -> [UInt8] {
        var outer = WireTLV().with(0x02, u16: UInt16(subs.count))
        for s in subs {
            let value = Bytes.bigEndian(s.epoch) + Bytes.bigEndian(s.minutes)
            outer = outer.with(0x83, nested: WireTLV().with(0x04, [s.type]).with(0x05, value))
        }
        return WireTLV().with(0x81, nested: outer).serialize()
    }

    func testStageCodesMatchHuaweiSleepSessionProvider() {
        // HuaweiSleepSessionProvider.kt 67-76: 1 light, 2 REM, 3 deep, 4 awake, 5 nap (light, flagged). Others unknown.
        XCTAssertEqual(FitnessParser.legacySleepStage(code: 1)?.stage, .light)
        XCTAssertEqual(FitnessParser.legacySleepStage(code: 2)?.stage, .rem)
        XCTAssertEqual(FitnessParser.legacySleepStage(code: 3)?.stage, .deep)
        XCTAssertEqual(FitnessParser.legacySleepStage(code: 4)?.stage, .awake)
        XCTAssertEqual(FitnessParser.legacySleepStage(code: 5)?.stage, .light)
        XCTAssertEqual(FitnessParser.legacySleepStage(code: 5)?.isNap, true)
        XCTAssertNil(FitnessParser.legacySleepStage(code: 0))
        XCTAssertNil(FitnessParser.legacySleepStage(code: 6))
    }

    func testSleepSegmentsDecodeAndDropInvalidValues() throws {
        let body = sleepBody([
            (type: 3, epoch: UInt32(t), minutes: 60),              // deep, [t, t+3600)
            (type: 1, epoch: UInt32(t + 3600), minutes: 546),      // 546*60 = 32760 fits in signed 16 bits: light
            (type: 2, epoch: UInt32(t + 40_000), minutes: 547),    // 547*60 = 32820 wraps to -32716: dropped
            (type: 9, epoch: UInt32(t + 100), minutes: 10),        // unknown stage code: dropped
            (type: 5, epoch: UInt32(t + 100_000), minutes: 30),    // nap, mapped to light with isNap
            (type: 3, epoch: 0, minutes: 10),                      // non-positive timestamp: dropped
        ])
        let page = try FitnessParser.sleepData(body: body)
        XCTAssertEqual(page.number, 6)
        XCTAssertEqual(page.segments, [
            LegacySleepSegment(stage: .deep, start: date(t), end: date(t + 3600), isNap: false),
            LegacySleepSegment(stage: .light, start: date(t + 3600), end: date(t + 3600 + 32760), isNap: false),
            LegacySleepSegment(stage: .light, start: date(t + 100_000), end: date(t + 101_800), isNap: true),
        ])
        XCTAssertEqual(page.warnings.count, 3, "wrapped duration, unknown code and zero epoch each produce one warning")
    }

    func testDurationWrapBoundaryIsExactlySignedShort() throws {
        // 546 min = 32760 (last positive). 547 min = 32820 -> (short) -> -32716. The first is kept, the second dropped.
        let kept = try FitnessParser.sleepData(body: sleepBody([(type: 3, epoch: UInt32(t), minutes: 546)]))
        XCTAssertEqual(kept.segments.first?.end, date(t + 32760))
        let dropped = try FitnessParser.sleepData(body: sleepBody([(type: 3, epoch: UInt32(t), minutes: 547)]))
        XCTAssertEqual(dropped.segments, [])
    }

    func testSegmentsGroupIntoSessionsByGap() {
        let segments = [
            LegacySleepSegment(stage: .deep, start: date(t), end: date(t + 3600), isNap: false),
            LegacySleepSegment(stage: .light, start: date(t + 3600), end: date(t + 36_360), isNap: false),
            LegacySleepSegment(stage: .light, start: date(t + 100_000), end: date(t + 101_800), isNap: true),
        ]
        let sessions = legacySleepSessions(segments: segments, device: device)
        XCTAssertEqual(sessions.count, 2, "a gap of 63640 s exceeds the 30 min default, so the nap is its own session")

        let night = sessions[0]
        XCTAssertEqual(night.start, date(t))
        XCTAssertEqual(night.end, date(t + 36_360))
        XCTAssertEqual(night.segments.map(\.stage), [.deep, .light])
        XCTAssertFalse(night.isNap)
        XCTAssertNil(night.score, "legacy sleep carries no score")
        XCTAssertEqual(night.origin, "fitness.sleep")

        let nap = sessions[1]
        XCTAssertTrue(nap.isNap, "a session of only nap segments is flagged as a nap")
        XCTAssertEqual(nap.start, date(t + 100_000))
        XCTAssertEqual(nap.end, date(t + 101_800))
    }

    func testOverlappingSegmentsJoinTheCurrentSession() {
        let segments = [
            LegacySleepSegment(stage: .light, start: date(t), end: date(t + 600), isNap: false),
            LegacySleepSegment(stage: .deep, start: date(t + 300), end: date(t + 900), isNap: false),
        ]
        let sessions = legacySleepSessions(segments: segments, device: device)
        XCTAssertEqual(sessions.count, 1)
        XCTAssertEqual(sessions.first?.end, date(t + 900))
    }

    func testSleepSessionSyncIDIsDeterministic() {
        let segments = [LegacySleepSegment(stage: .deep, start: date(t), end: date(t + 3600), isNap: false)]
        let a = legacySleepSessions(segments: segments, device: device)
        let b = legacySleepSessions(segments: segments, device: device)
        XCTAssertEqual(a.first?.syncID, b.first?.syncID)
        XCTAssertEqual(a.first?.syncID.count, 32)
    }
}

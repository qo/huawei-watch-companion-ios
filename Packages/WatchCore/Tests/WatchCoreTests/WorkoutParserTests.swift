import XCTest
@testable import WatchCore

/// Response bodies are built by hand from the Java layouts in Workout.java. Each parser is checked on a full body,
/// on the error path (root tag 0x7F), on missing optional tags and on the required-tag and length failures.
final class WorkoutParserTests: XCTestCase {

    private func bodyWith(_ container: UInt8, _ inner: WireTLV) -> [UInt8] {
        WireTLV().with(container, nested: inner).serialize()
    }

    // MARK: Count (0x07)

    func testCountParsesEntriesAndSkipsTheEmptyTrailingEntry() throws {
        let entry = WireTLV()
            .with(0x06, u16: 7).with(0x07, u16: 120).with(0x08, u16: 3)
            .with(0x09, u16: 1).with(0x0c, u16: 2).with(0x0d, u16: 4)
            .with(0x0e, byte: 1).with(0x0f, byte: 0)
        let empty = WireTLV().with(0x06, u16: 0).with(0x07, u16: 0).with(0x08, u16: 0)
        let inner = WireTLV().with(0x02, u16: 1).with(0x85, nested: entry).with(0x85, nested: empty)
        let parsed = try HuaweiWorkoutCountResponse(body: bodyWith(0x81, inner))
        XCTAssertNil(parsed.error)
        XCTAssertEqual(parsed.count, 1)
        XCTAssertEqual(parsed.workouts.count, 1)
        let w = try XCTUnwrap(parsed.workouts.first)
        XCTAssertEqual(w.workoutNumber, 7)
        XCTAssertEqual(w.dataCount, 120)
        XCTAssertEqual(w.paceCount, 3)
        XCTAssertEqual(w.segmentsCount, 1)
        XCTAssertEqual(w.spO2Count, 2)
        XCTAssertEqual(w.sectionsCount, 4)
        XCTAssertEqual(w.trajectoriesData, 1)
        XCTAssertEqual(w.divingData, 0)
    }

    func testCountErrorPathReturnsCodeAndNoWorkouts() throws {
        let body = WireTLV().with(0x7F, u32: 0x0001E079).serialize()
        let parsed = try HuaweiWorkoutCountResponse(body: body)
        XCTAssertEqual(parsed.error, 0x0001E079)
        XCTAssertEqual(parsed.count, 0)
        XCTAssertTrue(parsed.workouts.isEmpty)
    }

    func testCountRequiresPaceCountInEntry() {
        let entry = WireTLV().with(0x06, u16: 7).with(0x07, u16: 1)
        let body = bodyWith(0x81, WireTLV().with(0x02, u16: 1).with(0x85, nested: entry))
        XCTAssertThrowsError(try HuaweiWorkoutCountResponse(body: body))
    }

    // MARK: Totals (0x08)

    private func totalsBody() -> [UInt8] {
        let inner = WireTLV()
            .with(0x02, u16: 7)                       // workout number
            .with(0x03, byte: 0)                      // status
            .with(0x04, u32: 1_800_000_000)           // start, epoch seconds
            .with(0x05, u32: 1_800_003_600)           // end
            .with(0x06, u32: 300)                     // kcal
            .with(0x07, u32: 5000)                    // meters
            .with(0x08, u32: 6000)                    // steps
            .with(0x12, u32: 3300)                    // active seconds
            .with(0x14, byte: 1)                      // RUNNING
            .with(0x0b, u32: 1234)                    // elevation gain, decimeters
            .with(0x1b, u32: 0xFFFF_FFFF)             // elevation loss -1 (sentinel)
            .with(0x0c, [0x30, 0xB4])                 // min 48, max 180
            .with(0x10, u32: 937_000)                 // maxMET (fixed point)
            .with(0x5b, u32: 9)                       // longest streak, AsInteger 4 bytes
            .with(0xe7, nested: WireTLV().with(0x68, u32: 300_010_027).with(0x69, string: "2"))
        return bodyWith(0x81, inner)
    }

    func testTotalsParsesFullBody() throws {
        let t = try HuaweiWorkoutTotals(body: totalsBody())
        XCTAssertNil(t.error)
        XCTAssertEqual(t.number, 7)
        XCTAssertEqual(t.status, 0)
        XCTAssertEqual(t.startTime, 1_800_000_000)
        XCTAssertEqual(t.endTime, 1_800_003_600)
        XCTAssertEqual(t.calories, 300)
        XCTAssertEqual(t.distance, 5000)
        XCTAssertEqual(t.stepCount, 6000)
        XCTAssertEqual(t.duration, 3300)
        XCTAssertEqual(t.sportType, 1)
        XCTAssertEqual(t.elevationGain, 1234)
        XCTAssertEqual(t.elevationLoss, -1)
        XCTAssertEqual(t.minHeartRatePeak, 48)
        XCTAssertEqual(t.maxHeartRatePeak, 180)
        XCTAssertEqual(t.maxMET, 937_000)
        XCTAssertEqual(t.longestStreak, 9)
        XCTAssertEqual(t.additionalValues["waterType"], 2)
    }

    func testTotalsErrorPath() throws {
        let t = try HuaweiWorkoutTotals(body: WireTLV().with(0x7F, u32: 4).serialize())
        XCTAssertEqual(t.error, 4)
        XCTAssertEqual(t.number, 0)
    }

    func testTotalsMissingStartTimeThrows() {
        let inner = WireTLV().with(0x02, u16: 7).with(0x05, u32: 1)
        XCTAssertThrowsError(try HuaweiWorkoutTotals(body: bodyWith(0x81, inner)))
    }

    func testTotalsShortHeartRatePeakIsAnError() {
        let inner = WireTLV().with(0x02, u16: 7).with(0x04, u32: 1).with(0x05, u32: 2).with(0x0c, [0x30])
        XCTAssertThrowsError(try HuaweiWorkoutTotals(body: bodyWith(0x81, inner)))
    }

    // MARK: Data (0x0a)

    /// Header is 14 bytes: wn short, dn short, timestamp int, interval byte, count short, length byte, bitmap short.
    private func dataHeader(workout: UInt16, data: UInt16, timestamp: UInt32, interval: UInt8, count: UInt16,
                            length: UInt8, bitmap: UInt16) -> [UInt8] {
        Bytes.bigEndian(workout) + Bytes.bigEndian(data) + Bytes.bigEndian(timestamp) + [interval]
            + Bytes.bigEndian(count) + [length] + Bytes.bigEndian(bitmap)
    }

    func testDataPageHeartRateAndAltitudeWithSentinels() throws {
        // bitmap 0x21: heart rate (1 byte) and altitude (4 bytes). 3 samples, 5 bytes each.
        let header = dataHeader(workout: 7, data: 0, timestamp: 1_800_000_000, interval: 2, count: 3, length: 5, bitmap: 0x21)
        let raw: [UInt8] = [0x50, 0x00, 0x00, 0x30, 0x39,      // HR 80, altitude 12345 dm
                            0xFF, 0x00, 0x00, 0x00, 0x10,      // HR 0xFF (no reading), altitude 16 dm
                            0x00, 0xFF, 0xFF, 0xFF, 0xFB]      // HR 0 (no reading), altitude -5 dm
        let inner = WireTLV().with(0x02, u16: 7).with(0x03, u16: 0).with(0x04, header).with(0x05, raw)
        let page = try HuaweiWorkoutDataPage(body: bodyWith(0x81, inner))
        XCTAssertNil(page.error)
        XCTAssertEqual(page.workoutNumber, 7)
        XCTAssertEqual(page.dataNumber, 0)
        XCTAssertEqual(page.header?.timestamp, 1_800_000_000)
        XCTAssertEqual(page.header?.interval, 2)
        XCTAssertEqual(page.samples.map(\.timestamp), [1_800_000_000, 1_800_000_002, 1_800_000_004])
        XCTAssertEqual(page.samples.map(\.heartRate), [80, 0xFF, 0])
        XCTAssertEqual(page.samples.map(\.altitude), [12345, 16, -5])
    }

    func testDataPageInnerBlockSpO2() throws {
        // bitmap 0x41: heart rate + inner block (tag 0x08 = 1 byte). Inner bitmap bit 18 = SpO2 (1 byte).
        let header = dataHeader(workout: 7, data: 1, timestamp: 100, interval: 1, count: 2, length: 2, bitmap: 0x41)
        let raw: [UInt8] = [0x4B, 0x5A, 0x00, 0xFF]
        let inner = WireTLV()
            .with(0x02, u16: 7).with(0x03, u16: 1).with(0x04, header).with(0x05, raw)
            .with(0x08, u32: 1).with(0x09, u32: 1 << 18)
        let page = try HuaweiWorkoutDataPage(body: bodyWith(0x81, inner))
        XCTAssertEqual(page.samples.map(\.heartRate), [75, 0])
        XCTAssertEqual(page.samples.map(\.spo2), [90, 255])
        XCTAssertEqual(page.samples.map(\.hasUndecodedInnerBytes), [false, false])
    }

    func testDataPageInnerBlockWithUndecodedBytesIsFlagged() throws {
        // inner length 2, inner bitmap bit 18 only (1 byte used): the second byte is left over
        let header = dataHeader(workout: 7, data: 0, timestamp: 100, interval: 1, count: 1, length: 2, bitmap: 0x40)
        let raw: [UInt8] = [0x5A, 0x00]
        let inner = WireTLV()
            .with(0x02, u16: 7).with(0x03, u16: 0).with(0x04, header).with(0x05, raw)
            .with(0x08, u32: 2).with(0x09, u32: 1 << 18)
        let page = try HuaweiWorkoutDataPage(body: bodyWith(0x81, inner))
        XCTAssertEqual(page.samples.first?.spo2, 90)
        XCTAssertEqual(page.samples.first?.hasUndecodedInnerBytes, true)
    }

    func testDataPageLengthMismatchThrows() {
        let header = dataHeader(workout: 7, data: 0, timestamp: 100, interval: 1, count: 3, length: 5, bitmap: 0x21)
        let inner = WireTLV().with(0x02, u16: 7).with(0x03, u16: 0).with(0x04, header).with(0x05, [0x01, 0x02])
        XCTAssertThrowsError(try HuaweiWorkoutDataPage(body: bodyWith(0x81, inner)))
    }

    func testDataPageHeaderMustBe14Bytes() {
        let inner = WireTLV().with(0x02, u16: 7).with(0x03, u16: 0).with(0x04, [0x00, 0x01]).with(0x05, [])
        XCTAssertThrowsError(try HuaweiWorkoutDataPage(body: bodyWith(0x81, inner)))
    }

    func testDataPageErrorPath() throws {
        let page = try HuaweiWorkoutDataPage(body: WireTLV().with(0x7F, u32: 0x0001E079).serialize())
        XCTAssertEqual(page.error, 0x0001E079)
        XCTAssertTrue(page.samples.isEmpty)
    }

    // MARK: Pace (0x0c), swim (0x0e), SpO2 (0x14), sections (0x16), capability (0x15)

    func testPaceBlocksWithOptionalCorrection() throws {
        let block = WireTLV().with(0x04, u16: 1000).with(0x05, byte: 0).with(0x06, u32: 330)
            .with(0x07, u16: 3).with(0x09, u16: 0xFFFB)   // correction -5
        let bare = WireTLV().with(0x04, u16: 1000).with(0x05, byte: 1).with(0x06, u32: 500)
        let inner = WireTLV().with(0x02, u16: 7).with(0x08, u16: 1).with(0x83, nested: block).with(0x83, nested: bare)
        let p = try HuaweiWorkoutPaceResponse(body: bodyWith(0x81, inner))
        XCTAssertEqual(p.workoutNumber, 7)
        XCTAssertEqual(p.paceNumber, 1)
        XCTAssertEqual(p.blocks.count, 2)
        XCTAssertEqual(p.blocks[0], HuaweiWorkoutPaceBlock(distance: 1000, unitType: 0, pace: 330, pointIndex: 3, correction: -5))
        XCTAssertEqual(p.blocks[1], HuaweiWorkoutPaceBlock(distance: 1000, unitType: 1, pace: 500, pointIndex: 0, correction: nil))
    }

    func testPaceMissingPaceValueThrows() {
        let block = WireTLV().with(0x04, u16: 1000).with(0x05, byte: 0)
        let inner = WireTLV().with(0x02, u16: 7).with(0x08, u16: 1).with(0x83, nested: block)
        XCTAssertThrowsError(try HuaweiWorkoutPaceResponse(body: bodyWith(0x81, inner)))
    }

    func testSwimSegmentParsesAllFields() throws {
        let block = WireTLV().with(0x04, u16: 25).with(0x05, byte: 0).with(0x06, u32: 2000)
            .with(0x07, u16: 1).with(0x09, u16: 2).with(0x0a, byte: 4).with(0x0b, u16: 18)
            .with(0x0c, u16: 36).with(0x0d, u32: 41)
        let inner = WireTLV().with(0x02, u16: 7).with(0x08, u16: 2).with(0x83, nested: block)
        let s = try HuaweiWorkoutSwimResponse(body: bodyWith(0x81, inner))
        XCTAssertEqual(s.segmentNumber, 2)
        XCTAssertEqual(s.blocks.first?.distance, 25)
        XCTAssertEqual(s.blocks.first?.pace, 2000)
        XCTAssertEqual(s.blocks.first?.swimType, 4)
        XCTAssertEqual(s.blocks.first?.strokes, 18)
        XCTAssertEqual(s.blocks.first?.avgSwolf, 36)
        XCTAssertEqual(s.blocks.first?.timeSeconds, 41)
    }

    func testSpO2ParsesRootNumbersAndBlocks() throws {
        let block = WireTLV().with(0x05, u32: 60).with(0x06, byte: 97)
        let body = WireTLV().with(0x01, u16: 1).with(0x02, u16: 2).with(0x83, nested: WireTLV().with(0x84, nested: block))
        let s = try HuaweiWorkoutSpO2Response(body: body.serialize())
        XCTAssertEqual(s.number1, 1)
        XCTAssertEqual(s.number2, 2)
        XCTAssertEqual(s.blocks, [HuaweiWorkoutSpO2Block(interval: 60, value: 97)])
    }

    func testSectionsParsesAndLeavesAbsentFieldsNil() throws {
        let block = WireTLV().with(0x05, u32: 1).with(0x06, u32: 300).with(0x09, u32: 150)
        let body = WireTLV().with(0x01, u16: 7).with(0x02, u16: 2).with(0x83, nested: WireTLV().with(0x84, nested: block))
        let s = try HuaweiWorkoutSectionsResponse(body: body.serialize())
        XCTAssertEqual(s.workoutId, 7)
        XCTAssertEqual(s.number, 2)
        XCTAssertEqual(s.blocks.first?.num, 1)
        XCTAssertEqual(s.blocks.first?.timeSeconds, 300)
        XCTAssertEqual(s.blocks.first?.heartRate, 150)
        XCTAssertNil(s.blocks.first?.cadence)
    }

    func testCapabilityNewStepsFlag() throws {
        XCTAssertTrue(try HuaweiWorkoutCapabilityResponse(body: WireTLV().with(0x01, u32: 2).serialize()).supportsNewSteps)
        XCTAssertFalse(try HuaweiWorkoutCapabilityResponse(body: WireTLV().with(0x01, u32: 1).serialize()).supportsNewSteps)
        XCTAssertFalse(try HuaweiWorkoutCapabilityResponse(body: []).supportsNewSteps)
    }
}

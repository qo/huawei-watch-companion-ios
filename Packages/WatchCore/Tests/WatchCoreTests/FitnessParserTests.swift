import XCTest
@testable import WatchCore

// Bodies are built following the Gadgetbridge response layouts. Line numbers refer to
// devices/huawei/packets/FitnessData.java unless noted.
final class FitnessParserTests: XCTestCase {

    private let device = DeviceRef(model: "HUAWEI WATCH GT 7", firmware: "6.1.0.125(SP8C00M00)",
                                   deviceKey: DeviceRef.key(forSerial: "TEST-SERIAL"))
    private let base = 1_796_000_000

    private func date(_ epoch: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(epoch)) }

    /// MotionData response: 0x81 { 0x02 short number, 0x03 int base, 0x84 x N { 0x05 byte offset, 0x06 features } }
    /// (FitnessData.java 400-413).
    private func motionBody(number: Int, base: Int, subs: [(offset: UInt8, data: [UInt8])]) -> [UInt8] {
        var outer = WireTLV()
            .with(0x02, u16: UInt16(bitPattern: Int16(number)))
            .with(0x03, u32: UInt32(truncatingIfNeeded: base))
        for s in subs {
            outer = outer.with(0x84, nested: WireTLV().with(0x05, [s.offset]).with(0x06, s.data))
        }
        return WireTLV().with(0x81, nested: outer).serialize()
    }

    // MARK: count

    func testCountDecodesSignedShort() throws {
        // MessageCount.Response: getObject(0x81).getShort(0x02) (lines 240-251). 81 04 | 02 02 00 03 -> 3.
        XCTAssertEqual(try FitnessParser.count(body: [0x81, 0x04, 0x02, 0x02, 0x00, 0x03]), 3)
        // 02 02 FF FF -> -1: no paging (pageIndices returns []).
        let negative = try FitnessParser.count(body: [0x81, 0x04, 0x02, 0x02, 0xFF, 0xFF])
        XCTAssertEqual(negative, -1)
        XCTAssertEqual(FitnessRequest.pageIndices(count: negative), [])
    }

    func testCountWithoutContainerThrows() {
        XCTAssertThrowsError(try FitnessParser.count(body: [0x02, 0x02, 0x00, 0x01]))
    }

    // MARK: motion data

    func testLiteralMotionBodyDecodesOneSteps() throws {
        // Hand-encoded full body, one minute, steps 100 at 0x01020304 (16909060).
        //   81 14                  0x81, 20 bytes
        //     02 02 00 01          number = 1
        //     03 04 01 02 03 04    base epoch
        //     84 08                sub-container, 8 bytes
        //       05 01 00           minute offset 0
        //       06 03 02 00 64     features: bitmap 0x02 (steps), steps = 0x0064
        let body: [UInt8] = [0x81, 0x14, 0x02, 0x02, 0x00, 0x01, 0x03, 0x04, 0x01, 0x02, 0x03, 0x04,
                             0x84, 0x08, 0x05, 0x01, 0x00, 0x06, 0x03, 0x02, 0x00, 0x64]
        let page = try FitnessParser.motionData(body: body, device: device)
        XCTAssertEqual(page.number, 1)
        XCTAssertEqual(page.warnings, [])
        XCTAssertEqual(page.samples.count, 1)
        let s = try XCTUnwrap(page.samples.first)
        XCTAssertEqual(s.kind, .steps)
        XCTAssertEqual(s.value, 100)
        XCTAssertEqual(s.start, date(0x01020304))
        XCTAssertEqual(s.end, date(0x01020304 + 60), "steps are cumulative over [t, t+60)")
        XCTAssertEqual(s.origin, "fitness.motion")
    }

    func testFeaturesMapToCanonicalKindsAndDropSentinels() throws {
        let body = motionBody(number: 2, base: base, subs: [
            // A: bitmap 0x4E = 0x02 steps | 0x04 calories | 0x08 distance | 0x40 HR.
            //    steps 0x0064=100, calories 0x0005=5, distance 0x01F4=500, HR 0x4B=75. Bytes follow the Java
            //    order (ascending bit): steps, calories, distance, then the 1-byte HR (parseData 440-476).
            (0x00, [0x4E, 0x00, 0x64, 0x00, 0x05, 0x01, 0xF4, 0x4B]),
            // B: same bitmap, offset +1. steps -1 (0xFFFF), calories 0 (valid zero), distance -1, HR 0xFF.
            //    Gadgetbridge zero-fills the -1 values (GetStepDataRequest 89-94); here they are dropped.
            (0x01, [0x4E, 0xFF, 0xFF, 0x00, 0x00, 0xFF, 0xFF, 0xFF]),
            // C: offset -1 (0xFF). bitmap1 0xA1 = 0x80 (bitmap2 follows) | 0x20 (1 byte) | 0x01 (2 bytes),
            //    bitmap2 0x03 = spo | restingHR. Values: 0x01 -> 0x0007, 0x20 -> 0x55, spo 0x62=98, rhr 0xFF (dropped).
            (0xFF, [0xA1, 0x03, 0x00, 0x07, 0x55, 0x62, 0xFF]),
            // D: truncated. 0x02 needs 2 value bytes, only 1 present: the whole sub-container is skipped (parsedData = null).
            (0x02, [0x02, 0x00]),
            // E: bitmap2 spo 0x80 = 128, outside 1...100, dropped. No samples, no warning.
            (0x03, [0x80, 0x01, 0x80]),
            // G: bitmap2 restingHR 0x3C = 60 at offset +5.
            (0x05, [0x80, 0x02, 0x3C]),
        ])

        let page = try FitnessParser.motionData(body: body, device: device)
        XCTAssertEqual(page.number, 2)
        XCTAssertEqual(page.warnings.count, 1, "only the truncated sub-container D warns")

        func samples(_ kind: MetricKind) -> [HealthSample] { page.samples.filter { $0.kind == kind } }

        // A: cumulative metrics over [base, base+60), HR instantaneous at base.
        let steps = samples(.steps)
        XCTAssertEqual(steps.map(\.value), [100])
        XCTAssertEqual(steps.first?.start, date(base))
        XCTAssertEqual(steps.first?.end, date(base + 60))

        let energy = samples(.activeEnergy)
        XCTAssertEqual(energy.map(\.value), [5, 0], "calories 5 at A, valid 0 at B")

        let distance = samples(.distance)
        XCTAssertEqual(distance.map(\.value), [500], "distance in metres (1:1 raw), -1 at B dropped")
        XCTAssertEqual(distance.first?.start, date(base))
        XCTAssertEqual(distance.first?.end, date(base + 60))

        let hr = samples(.heartRate)
        XCTAssertEqual(hr.map(\.value), [75], "HR 0xFF at B dropped, not emitted as 255 or 0")
        XCTAssertEqual(hr.first?.start, date(base))
        XCTAssertEqual(hr.first?.end, date(base), "heart rate is instantaneous: end == start")

        // C: offset -1 minute, SpO2 98; the RHR 0xFF is dropped.
        let spo2 = samples(.oxygenSaturation)
        XCTAssertEqual(spo2.map(\.value), [98])
        XCTAssertEqual(spo2.first?.start, date(base - 60), "minute offset is signed: 0xFF = -1 minute")
        XCTAssertEqual(spo2.first?.end, date(base - 60))

        // G: resting HR 60 at offset +5 (instantaneous).
        let rhr = samples(.restingHeartRate)
        XCTAssertEqual(rhr.map(\.value), [60])
        XCTAssertEqual(rhr.first?.start, date(base + 300))

        // Nothing was emitted as a zero for a missing or sentinel reading.
        XCTAssertFalse(page.samples.contains { $0.value == 0 && $0.kind != .activeEnergy })
        XCTAssertEqual(page.samples.count, 7, "A(4) + B(1) + C(1) + G(1); D and E contribute nothing")
    }

    func testNegativeStepsOtherThanSentinelAreDropped() throws {
        // 0xFFFE = -2 is not a count either. Dropped, consistent with the -1 rule.
        let body = motionBody(number: 1, base: base, subs: [(0x00, [0x02, 0xFF, 0xFE])])
        let page = try FitnessParser.motionData(body: body, device: device)
        XCTAssertEqual(page.samples, [])
    }

    func testEmptyFeatureBitmapEmitsNothing() throws {
        // A minute with no feature bits (Gadgetbridge would still write a row of -1 values and zero-fill it).
        let body = motionBody(number: 1, base: base, subs: [(0x00, [0x00])])
        let page = try FitnessParser.motionData(body: body, device: device)
        XCTAssertEqual(page.samples, [])
        XCTAssertEqual(page.warnings, [])
    }

    func testStructurallyBrokenSubContainerWarnsWithoutValues() throws {
        // A sub-container with a 2-byte minute offset is rejected by the exact-width check (structure only warning).
        let outer = WireTLV()
            .with(0x02, u16: 1)
            .with(0x03, u32: UInt32(base))
            .with(0x84, nested: WireTLV().with(0x05, [0x00, 0x00]).with(0x06, [0x01, 0x00]))
        let body = WireTLV().with(0x81, nested: outer).serialize()
        let page = try FitnessParser.motionData(body: body, device: device)
        XCTAssertEqual(page.samples, [])
        XCTAssertEqual(page.warnings, ["motion sub-container 0: malformed, skipped"])
    }

    // MARK: totals

    func testFitnessTotalsSumsContainersAndIgnoresMinusOne() throws {
        // FitnessTotals.Response (lines 537-549): 0x81 { 0x83 x N { 0x05 int steps, 0x06 short calories, 0x07 int distance } }
        // and Gadgetbridge sums each container. Container 2's calories is -1 (0xFFFF) and its distance is absent.
        let c1 = WireTLV().with(0x05, u32: 1000).with(0x06, u16: 50).with(0x07, u32: 800)
        let c2 = WireTLV().with(0x05, u32: 500).with(0x06, u16: 0xFFFF)
        let body = WireTLV().with(0x81, nested: WireTLV().with(0x83, nested: c1).with(0x83, nested: c2)).serialize()

        let totals = try FitnessParser.fitnessTotals(body: body)
        XCTAssertEqual(totals, FitnessTotals(steps: 1500, calories: 50, distanceMeters: 800))
    }

    func testFitnessTotalsAbsentFieldsAreNilNotZero() throws {
        let empty = WireTLV().with(0x81).serialize()
        XCTAssertEqual(try FitnessParser.fitnessTotals(body: empty), FitnessTotals(steps: nil, calories: nil, distanceMeters: nil))

        let onlyBad = WireTLV().with(0x81, nested: WireTLV().with(0x83, nested: WireTLV().with(0x05, u32: 0xFFFF_FFFF))).serialize()
        XCTAssertEqual(try FitnessParser.fitnessTotals(body: onlyBad).steps, nil, "-1 steps total is not a count")
    }
}

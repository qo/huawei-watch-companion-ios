import XCTest
@testable import WatchCore

final class WorkoutRecordTests: XCTestCase {

    private let device = DeviceRef(model: "HUAWEI WATCH GT 7", firmware: "6.1.0.125(SP8C00M00)",
                                   deviceKey: "0123456789abcdef")

    private func totals(sport: Int? = 1, maxMET: Int? = nil) -> HuaweiWorkoutTotals {
        var t = try! HuaweiWorkoutTotals(body: WireTLV().with(0x81, nested: WireTLV()
            .with(0x02, u16: 7).with(0x04, u32: 1_800_000_000).with(0x05, u32: 1_800_003_600)).serialize())
        t.sportType = sport
        t.maxMET = maxMET
        return t
    }

    func testRecordCarriesReportedValuesAndExactConversions() {
        var t = totals(sport: 1, maxMET: 937_000)
        t.calories = 300
        t.distance = 5000
        t.stepCount = 6000
        t.duration = 3300
        t.elevationGain = 1234          // decimeters
        t.elevationLoss = -1            // sentinel
        t.maxHeartRatePeak = 180
        t.minHeartRatePeak = 48
        let samples: [HuaweiWorkoutDataSample] = [
            hr(1_800_000_000, 80), hr(1_800_000_002, 0xFF), hr(1_800_000_004, 0), hr(1_800_000_006, 140)
        ]
        let r = HuaweiWorkoutRecordBuilder.record(totals: t, samples: samples, device: device)

        XCTAssertEqual(r.watchWorkoutId, 7)
        XCTAssertEqual(r.huaweiSportType, 1)
        XCTAssertEqual(r.activity, .running)
        XCTAssertEqual(r.start, Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(r.end, Date(timeIntervalSince1970: 1_800_003_600))
        XCTAssertEqual(r.activeDuration, 3300)
        XCTAssertEqual(r.distanceMeters, 5000)
        XCTAssertEqual(r.activeEnergyKcal, 300)
        XCTAssertEqual(r.steps, 6000)
        XCTAssertNil(r.averageHeartRate, "average is a Gadgetbridge derivation, not reported by the watch")
        XCTAssertEqual(r.maxHeartRate, 180)
        XCTAssertEqual(try XCTUnwrap(r.vo2Max), 937_000 * 3.5 / 65536, accuracy: 1e-9)
        XCTAssertEqual(r.totalAscentMeters, 123.4)
        XCTAssertNil(r.totalDescentMeters, "-1 is the sentinel, so no descent")
        XCTAssertEqual(r.origin, "workout.totals")
        XCTAssertTrue(r.route.isEmpty)

        // Heart rate samples: 80 and 140 kept; 0xFF and 0 are no reading and produce nothing
        let hrValues = r.samples.filter { $0.kind == .heartRate }.map(\.value)
        XCTAssertEqual(hrValues, [80, 140])
        XCTAssertEqual(r.samples.first?.start, Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(r.samples.first?.end, Date(timeIntervalSince1970: 1_800_000_000))
    }

    func testAltitudeAndSpO2SamplesAreConvertedAndValidated() {
        var a = hr(1_800_000_000, nil)
        a.altitude = 12345                  // decimeters
        var b = hr(1_800_000_002, nil)
        b.spo2 = 96
        var c = hr(1_800_000_004, nil)
        c.spo2 = 0xFF                       // no reading
        let r = HuaweiWorkoutRecordBuilder.record(totals: totals(), samples: [a, b, c], device: device)
        let altitude = r.samples.filter { $0.kind == .altitude }
        XCTAssertEqual(altitude.map(\.value), [1234.5])
        let spo2 = r.samples.filter { $0.kind == .oxygenSaturation }
        XCTAssertEqual(spo2.map(\.value), [96])
    }

    func testStepsAreNotReportedForJumpRope() {
        var t = totals(sport: HuaweiSportType.jumpRoping)
        t.stepCount = 500
        let r = HuaweiWorkoutRecordBuilder.record(totals: t, samples: [], device: device)
        XCTAssertNil(r.steps)
        XCTAssertEqual(r.activity, .other)
        XCTAssertEqual(r.huaweiSportType, 21)
    }

    func testAbsentSportTypeKeepsRawMinusOneAndOther() {
        let r = HuaweiWorkoutRecordBuilder.record(totals: totals(sport: nil), samples: [], device: device)
        XCTAssertEqual(r.huaweiSportType, -1)
        XCTAssertEqual(r.activity, .other)
    }

    func testNoVo2WhenWatchReportsNoMaxMET() {
        let r = HuaweiWorkoutRecordBuilder.record(totals: totals(maxMET: nil), samples: [], device: device)
        XCTAssertNil(r.vo2Max)
        XCTAssertNil(HuaweiWorkoutRecordBuilder.vo2MaxSample(r, device: device))
    }

    func testVo2MaxGating() {
        XCTAssertNil(HuaweiWorkoutRecordBuilder.vo2Max(fromMaxMET: 0))
        XCTAssertNil(HuaweiWorkoutRecordBuilder.vo2Max(fromMaxMET: -1))
        // Below 1 mL/kg/min Gadgetbridge stores 0, which it treats as no value
        XCTAssertNil(HuaweiWorkoutRecordBuilder.vo2Max(fromMaxMET: 1000))
        // 1 MET (65536 raw) is 3.5 mL/kg/min
        XCTAssertEqual(try XCTUnwrap(HuaweiWorkoutRecordBuilder.vo2Max(fromMaxMET: 65536)), 3.5, accuracy: 1e-12)
    }

    func testSportTypeTable() {
        let expected: [(Int?, ActivityKind)] = [
            (1, .running), (2, .walking), (3, .cycling), (4, .hiking), (5, .running), (6, .swimmingPool),
            (7, .indoorCycling), (8, .swimmingOpenWater), (11, .running), (13, .walking), (14, .hiking),
            (21, .other), (134, .elliptical), (135, .indoorRowing), (137, .yoga), (140, .strength),
            (141, .indoorCycling), (143, .crossTraining), (145, .crossTraining), (146, .crossTraining),
            (200, .rowing), (210, .climbing), (255, .other), (999, .other), (nil, .other)
        ]
        for (raw, kind) in expected {
            XCTAssertEqual(HuaweiSportType.activityKind(for: raw), kind, "sport \(String(describing: raw))")
        }
    }

    // MARK: VO2 max provider semantics (Gadgetbridge WorkoutVo2MaxSampleProviderTest)

    /// Walking at 49 (WALK_START), cycling at 50 (RIDE_START), and a later workout without a VO2 max.
    private func providerRecords() -> [WorkoutRecord] {
        let walkStart = 1_791_027_145.0
        let rideStart = 1_791_113_889.0
        func rec(_ id: Int, _ start: Double, vo2: Double?) -> WorkoutRecord {
            WorkoutRecord(watchWorkoutId: id, huaweiSportType: 2, activity: .walking,
                          start: Date(timeIntervalSince1970: start), end: Date(timeIntervalSince1970: start + 60),
                          vo2Max: vo2, origin: "test", device: device)
        }
        return [
            rec(1, walkStart, vo2: 49),
            rec(2, rideStart, vo2: 50),
            rec(3, rideStart + 86_400, vo2: nil)
        ]
    }

    func testVo2AllSamplesInRangeOldestFirst() {
        let records = providerRecords()
        let samples = HuaweiWorkoutRecordBuilder.vo2MaxSamples(records, from: .distantPast, to: .distantFuture,
                                                              device: device)
        XCTAssertEqual(samples.map(\.value), [49, 50])
        XCTAssertEqual(samples.map(\.kind), [.vo2Max, .vo2Max])
    }

    func testVo2LatestSkipsWorkoutsWithoutVo2Max() {
        let records = providerRecords()
        let rideStart = Date(timeIntervalSince1970: 1_791_113_889)
        let walkStart = Date(timeIntervalSince1970: 1_791_027_145)

        let latest = HuaweiWorkoutRecordBuilder.latestVo2Max(records, device: device)
        XCTAssertEqual(latest?.start, rideStart)
        XCTAssertEqual(latest?.value, 50)

        let beforeRide = HuaweiWorkoutRecordBuilder.latestVo2Max(records, until: rideStart.addingTimeInterval(-1),
                                                                 device: device)
        XCTAssertEqual(beforeRide?.value, 49)

        XCTAssertNil(HuaweiWorkoutRecordBuilder.latestVo2Max(records, until: walkStart.addingTimeInterval(-1),
                                                             device: device))
    }

    func testVo2FirstSample() {
        let first = HuaweiWorkoutRecordBuilder.firstVo2Max(providerRecords(), device: device)
        XCTAssertEqual(first?.start, Date(timeIntervalSince1970: 1_791_027_145))
    }

    func testVo2SamplesRespectExclusiveBounds() {
        let records = providerRecords()
        let walkStart = Date(timeIntervalSince1970: 1_791_027_145)
        // from is exclusive: the walk starts exactly at `from`, so only the ride is inside
        let samples = HuaweiWorkoutRecordBuilder.vo2MaxSamples(records, from: walkStart, to: .distantFuture,
                                                              device: device)
        XCTAssertEqual(samples.map(\.value), [50])
    }

    // MARK: helpers

    private func hr(_ timestamp: Int, _ heartRate: Int?) -> HuaweiWorkoutDataSample {
        var s = HuaweiWorkoutDataSample(timestamp: timestamp)
        s.heartRate = heartRate
        return s
    }
}

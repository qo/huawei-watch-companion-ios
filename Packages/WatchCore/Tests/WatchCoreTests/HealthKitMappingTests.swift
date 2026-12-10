import XCTest
@testable import WatchCore

final class HealthKitMappingTests: XCTestCase {
    func testEveryMetricHasADecision() {
        for kind in MetricKind.allCases {
            switch HealthKitMapping.target(for: kind) {
            case .quantity(let id, let unit, let factor):
                XCTAssertTrue(id.hasPrefix("HKQuantityTypeIdentifier"), "\(kind)")
                XCTAssertFalse(unit.isEmpty)
                XCTAssertGreaterThan(factor, 0)
            case .localOnly(let reason):
                XCTAssertFalse(reason.isEmpty)
            }
        }
    }

    func testMeasuresWithoutAnEquivalentHealthKitTypeStayLocal() {
        // Writing these into a look-alike HealthKit type would misreport the measurement
        for kind: MetricKind in [.hrvRMSSD, .skinTemperature, .stress, .sleepScore, .altitude] {
            XCTAssertFalse(HealthKitMapping.exportedKinds.contains(kind), "\(kind) must stay in SQLite only")
        }
        XCTAssertTrue(HealthKitMapping.exportedKinds.isSuperset(of: [.steps, .activeEnergy, .distance, .heartRate, .oxygenSaturation, .vo2Max]))
    }

    func testOxygenSaturationIsAFractionInHealthKit() {
        guard case .quantity(_, let unit, let factor) = HealthKitMapping.target(for: .oxygenSaturation) else { return XCTFail() }
        XCTAssertEqual(unit, "%")
        XCTAssertEqual(97 * factor, 0.97, accuracy: 1e-12)
    }

    func testSleepStagesMapToDistinctAppleValues() {
        let values = SleepStage.allCases.map(HealthKitMapping.sleepValue(for:))
        XCTAssertEqual(Set(values).count, SleepStage.allCases.count)
        XCTAssertEqual(HealthKitMapping.sleepValue(for: .light), 3, "light = asleepCore")
        XCTAssertEqual(HealthKitMapping.sleepValue(for: .deep), 4)
        XCTAssertEqual(HealthKitMapping.sleepValue(for: .rem), 5)
        XCTAssertEqual(HealthKitMapping.sleepValue(for: .asleepUnspecified), 1)
    }

    func testWorkoutActivityRawValues() {
        XCTAssertEqual(HealthKitMapping.workoutActivity(for: .running).activityType, 37)
        XCTAssertEqual(HealthKitMapping.workoutActivity(for: .treadmill).indoor, true)
        XCTAssertEqual(HealthKitMapping.workoutActivity(for: .walking).activityType, 52)
        XCTAssertEqual(HealthKitMapping.workoutActivity(for: .cycling).activityType, 13)
        XCTAssertEqual(HealthKitMapping.workoutActivity(for: .swimmingPool).activityType, 46)
        XCTAssertEqual(HealthKitMapping.workoutActivity(for: .other).activityType, 3000)
    }

    func testLaterExportsHaveGreaterSyncVersions() {
        let a = HealthKitMapping.syncVersion(exportedAt: Date(timeIntervalSince1970: 1_800_000_000))
        let b = HealthKitMapping.syncVersion(exportedAt: Date(timeIntervalSince1970: 1_800_000_001))
        XCTAssertLessThan(a, b)
    }
}

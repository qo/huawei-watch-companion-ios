import Foundation

// Where each normalized record goes in Apple Health, as plain data so the decisions are unit-tested on any platform.
// The iOS app turns the identifier strings into HKQuantityTypeIdentifier(rawValue:) etc.; they are HealthKit's stable
// public raw values.
//
// Rules (see Records.swift):
//  - Only a type that means the same thing is used. Huawei RMSSD is not SDNN, wrist skin temperature is not body
//    temperature, and Huawei stress or sleep score have no HealthKit type: those stay local-only (SQLite + exports).
//  - Values are converted only by exact unit factors (SpO2 percent to a fraction); nothing is estimated.

public enum HealthKitTarget: Equatable, Sendable {
    /// HKQuantityTypeIdentifier raw value, HKUnit unit string, factor applied to the stored value
    case quantity(identifier: String, unit: String, factor: Double)
    /// Kept in SQLite and the exports only
    case localOnly(reason: String)
}

public enum HealthKitMapping {
    public static func target(for kind: MetricKind) -> HealthKitTarget {
        switch kind {
        case .steps: return .quantity(identifier: "HKQuantityTypeIdentifierStepCount", unit: "count", factor: 1)
        case .activeEnergy: return .quantity(identifier: "HKQuantityTypeIdentifierActiveEnergyBurned", unit: "kcal", factor: 1)
        case .distance: return .quantity(identifier: "HKQuantityTypeIdentifierDistanceWalkingRunning", unit: "m", factor: 1)
        case .floorsClimbed: return .quantity(identifier: "HKQuantityTypeIdentifierFlightsClimbed", unit: "count", factor: 1)
        case .heartRate: return .quantity(identifier: "HKQuantityTypeIdentifierHeartRate", unit: "count/min", factor: 1)
        case .restingHeartRate: return .quantity(identifier: "HKQuantityTypeIdentifierRestingHeartRate", unit: "count/min", factor: 1)
        // HealthKit stores SpO2 as a fraction (HKUnit.percent(): 0.97 = 97 %)
        case .oxygenSaturation: return .quantity(identifier: "HKQuantityTypeIdentifierOxygenSaturation", unit: "%", factor: 0.01)
        case .hrvSDNN: return .quantity(identifier: "HKQuantityTypeIdentifierHeartRateVariabilitySDNN", unit: "ms", factor: 1)
        case .bodyTemperature: return .quantity(identifier: "HKQuantityTypeIdentifierBodyTemperature", unit: "degC", factor: 1)
        case .respiratoryRate: return .quantity(identifier: "HKQuantityTypeIdentifierRespiratoryRate", unit: "count/min", factor: 1)
        case .vo2Max: return .quantity(identifier: "HKQuantityTypeIdentifierVO2Max", unit: "ml/kg*min", factor: 1)
        case .hrvRMSSD: return .localOnly(reason: "HealthKit has HRV as SDNN only; RMSSD is a different measure")
        case .skinTemperature: return .localOnly(reason: "wrist skin temperature is not body temperature; Apple's wrist temperature type is not writable by apps")
        case .stress: return .localOnly(reason: "no HealthKit type for a stress score")
        case .sleepScore: return .localOnly(reason: "no HealthKit type for a sleep score")
        case .altitude: return .localOnly(reason: "no HealthKit sample type for altitude")
        }
    }

    public static var exportedKinds: Set<MetricKind> {
        Set(MetricKind.allCases.filter { if case .quantity = target(for: $0) { return true } else { return false } })
    }

    /// HKCategoryValueSleepAnalysis raw values (iOS 16+): inBed 0, asleepUnspecified 1, awake 2, asleepCore 3,
    /// asleepDeep 4, asleepREM 5. Huawei "light" sleep is Apple's "core" sleep (both are N1/N2).
    public static func sleepValue(for stage: SleepStage) -> Int {
        switch stage {
        case .inBed: return 0
        case .asleepUnspecified: return 1
        case .awake: return 2
        case .light: return 3
        case .deep: return 4
        case .rem: return 5
        }
    }

    /// HKWorkoutActivityType raw value and whether the workout was indoors
    public static func workoutActivity(for kind: ActivityKind) -> (activityType: UInt, indoor: Bool?) {
        switch kind {
        case .running: return (37, false)
        case .treadmill: return (37, true)
        case .walking: return (52, nil)
        case .cycling: return (13, false)
        case .indoorCycling: return (13, true)
        case .hiking: return (24, false)
        case .swimmingPool: return (46, true)
        case .swimmingOpenWater: return (46, false)
        case .rowing: return (35, false)
        case .indoorRowing: return (35, true)
        case .elliptical: return (16, true)
        case .strength: return (50, nil)
        case .yoga: return (57, nil)
        case .crossTraining: return (11, nil)
        case .climbing: return (9, nil)
        case .skiing: return (61, false)
        case .other: return (3000, nil)
        }
    }

    /// HealthKit sync version for a record exported at `date`: a later export always has a greater version, so a
    /// corrected record replaces the earlier copy (HKMetadataKeySyncVersion) instead of adding a duplicate.
    public static func syncVersion(exportedAt date: Date) -> Int {
        Int(date.timeIntervalSince1970)
    }
}

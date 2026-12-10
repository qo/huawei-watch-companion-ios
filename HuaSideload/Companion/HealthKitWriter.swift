import CoreLocation
import Foundation
import HealthKit
import WatchCore

// Writes synced records to Apple Health. What goes where is decided in WatchCore's HealthKitMapping (unit-tested):
// only types that mean the same thing, exact unit factors, nothing estimated. Every object carries
// HKMetadataKeySyncIdentifier = the record's syncID, so a re-export replaces the earlier copy instead of duplicating
// it (the sync version is the export time, so a later export always wins).
//
// Workouts: no energy or distance samples are attached. The per-minute activity samples already contain the workout
// minutes, and adding the workout totals as samples too would count them twice in Apple Health's daily totals.
// The totals stay in the local database and in the JSON/CSV/FIT exports.
final class HealthKitWriter {
    private let store = HKHealthStore()
    /// Metadata key tying sleep stage samples to their night, so a corrected night replaces its stages as a whole
    static let sleepSessionKey = "WatchCompanionSleepSession"

    static var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    private var quantityTypes: [MetricKind: (HKQuantityType, HKUnit, Double)] {
        var out: [MetricKind: (HKQuantityType, HKUnit, Double)] = [:]
        for kind in HealthKitMapping.exportedKinds {
            if case .quantity(let id, let unit, let factor) = HealthKitMapping.target(for: kind) {
                out[kind] = (HKQuantityType(HKQuantityTypeIdentifier(rawValue: id)), HKUnit(from: unit), factor)
            }
        }
        return out
    }

    private var sleepType: HKCategoryType { HKCategoryType(.sleepAnalysis) }

    var shareTypes: Set<HKSampleType> {
        var types = Set<HKSampleType>(quantityTypes.values.map(\.0))
        types.insert(sleepType)
        types.insert(HKObjectType.workoutType())
        types.insert(HKSeriesType.workoutRoute())
        return types
    }

    /// Write access only: the app never reads from Apple Health
    func requestAuthorization() async throws {
        try await store.requestAuthorization(toShare: shareTypes, read: [])
    }

    func canWrite(_ type: HKObjectType) -> Bool {
        store.authorizationStatus(for: type) == .sharingAuthorized
    }

    var anyWriteAllowed: Bool { shareTypes.contains { canWrite($0) } }

    func canWrite(kind: MetricKind) -> Bool {
        guard let entry = quantityTypes[kind] else { return false }
        return canWrite(entry.0)
    }

    private func device(_ ref: DeviceRef) -> HKDevice {
        // Model and firmware only; never the serial number
        HKDevice(name: ref.model, manufacturer: "Huawei", model: ref.model, hardwareVersion: nil,
                 firmwareVersion: ref.firmware, softwareVersion: nil, localIdentifier: nil, udiDeviceIdentifier: nil)
    }

    private func metadata(_ syncID: String, version: Int, extra: [String: Any] = [:]) -> [String: Any] {
        var m: [String: Any] = [HKMetadataKeySyncIdentifier: syncID, HKMetadataKeySyncVersion: version]
        m.merge(extra) { $1 }
        return m
    }

    // MARK: Samples

    /// Saves the samples HealthKit has a matching, authorized type for. Returns the syncIDs written.
    func save(samples: [HealthSample], device ref: DeviceRef) async throws -> [String] {
        let version = HealthKitMapping.syncVersion(exportedAt: Date())
        let types = quantityTypes
        let hkDevice = device(ref)
        var objects: [HKObject] = []
        var ids: [String] = []
        for s in samples {
            guard let entry = types[s.kind], canWrite(entry.0) else { continue }
            let quantity = HKQuantity(unit: entry.1, doubleValue: s.value * entry.2)
            objects.append(HKQuantitySample(type: entry.0, quantity: quantity, start: s.start, end: s.end, device: hkDevice,
                                            metadata: metadata(s.syncID, version: version)))
            ids.append(s.syncID)
        }
        var written: [String] = []
        for start in stride(from: 0, to: objects.count, by: 500) {
            let end = min(start + 500, objects.count)
            try await store.save(Array(objects[start..<end]))
            written += ids[start..<end]
        }
        return written
    }

    // MARK: Sleep

    func save(sleep sessions: [SleepSession], device ref: DeviceRef) async throws -> [String] {
        guard canWrite(sleepType) else { return [] }
        let version = HealthKitMapping.syncVersion(exportedAt: Date())
        let hkDevice = device(ref)
        var written: [String] = []
        for session in sessions where !session.segments.isEmpty {
            // Our earlier copy of this night (a re-sync may have more or corrected stages) goes first
            let earlier = HKQuery.predicateForObjects(withMetadataKey: Self.sleepSessionKey, allowedValues: [session.syncID])
            try await deleteObjects(of: sleepType, predicate: earlier)
            let samples: [HKObject] = session.segments.enumerated().map { index, segment in
                HKCategorySample(type: sleepType, value: HealthKitMapping.sleepValue(for: segment.stage),
                                 start: segment.start, end: segment.end, device: hkDevice,
                                 metadata: metadata("\(session.syncID)-\(index)", version: version,
                                                    extra: [Self.sleepSessionKey: session.syncID]))
            }
            try await store.save(samples)
            written.append(session.syncID)
        }
        return written
    }

    private func deleteObjects(of type: HKObjectType, predicate: NSPredicate) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            store.deleteObjects(of: type, predicate: predicate) { _, _, error in
                if let error { c.resume(throwing: error) } else { c.resume() }
            }
        }
    }

    // MARK: Workouts

    func save(workout w: WorkoutRecord, device ref: DeviceRef) async throws {
        guard canWrite(HKObjectType.workoutType()) else { return }
        let version = HealthKitMapping.syncVersion(exportedAt: Date())
        let hkDevice = device(ref)
        let configuration = HKWorkoutConfiguration()
        let mapped = HealthKitMapping.workoutActivity(for: w.activity)
        configuration.activityType = HKWorkoutActivityType(rawValue: mapped.activityType) ?? .other
        if let indoor = mapped.indoor { configuration.locationType = indoor ? .indoor : .outdoor }
        if w.activity == .swimmingPool { configuration.swimmingLocationType = .pool }
        if w.activity == .swimmingOpenWater { configuration.swimmingLocationType = .openWater }

        let builder = HKWorkoutBuilder(healthStore: store, configuration: configuration, device: hkDevice)
        try await builder.beginCollection(at: w.start)
        // Heart rate measured during the workout (discrete samples: no double counting)
        if let entry = quantityTypes[.heartRate], canWrite(entry.0) {
            let hr: [HKSample] = w.samples.filter { $0.kind == .heartRate }.map { s in
                HKQuantitySample(type: entry.0, quantity: HKQuantity(unit: entry.1, doubleValue: s.value), start: s.start, end: s.end,
                                 device: hkDevice, metadata: metadata(s.syncID, version: version))
            }
            if !hr.isEmpty { try await builder.addSamples(hr) }
        }
        var extra: [String: Any] = ["WatchCompanionHuaweiSportType": w.huaweiSportType]
        if let kcal = w.activeEnergyKcal { extra["WatchCompanionActiveEnergyKcal"] = kcal }
        if let meters = w.distanceMeters { extra["WatchCompanionDistanceMeters"] = meters }
        if let steps = w.steps { extra["WatchCompanionSteps"] = steps }
        if let indoor = mapped.indoor { extra[HKMetadataKeyIndoorWorkout] = indoor }
        try await builder.addMetadata(metadata(w.syncID, version: version, extra: extra))
        try await builder.endCollection(at: w.end)
        guard let workout = try await builder.finishWorkout() else { return }

        // Route: only points the watch timestamped. Huawei files carry no accuracy: 0 is CoreLocation's "valid"
        // marker here, not a claim; altitude is marked invalid (vertical accuracy -1) when the watch gave none.
        let locations: [CLLocation] = w.route.compactMap { p in
            guard let time = p.time else { return nil }
            return CLLocation(coordinate: CLLocationCoordinate2D(latitude: p.latitude, longitude: p.longitude),
                              altitude: p.altitude ?? 0, horizontalAccuracy: p.horizontalAccuracy ?? 0,
                              verticalAccuracy: p.altitude == nil ? -1 : 0, timestamp: time)
        }
        if locations.count >= 2, canWrite(HKSeriesType.workoutRoute()) {
            let route = HKWorkoutRouteBuilder(healthStore: store, device: hkDevice)
            try await route.insertRouteData(locations)
            _ = try await route.finishRoute(with: workout, metadata: metadata(w.syncID + "-route", version: version))
        }
    }
}

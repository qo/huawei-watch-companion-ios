import Foundation

// Workout totals and data pages to WorkoutRecord (Gadgetbridge HuaweiWorkoutGbParser.updateBaseSummary and
// HuaweiWorkoutSyncManager.addWorkoutTotalsDataToDb, AGPL-3.0). Only values the watch reports, or exact unit
// conversions of them, are carried over. Gadgetbridge derivations that estimate or average are NOT ported:
//   - average heart rate (mean of samples), average/max speed and pace (distance over duration),
//   - heart rate zones (computed from the configured zone model, not from the watch),
//   - ascent/descent summed from altitude samples when the watch did not report them,
//   - max heart rate fallback to the sample maximum when the watch reports no peak,
//   - step rate and cadence averages, swolf/stroke averages, cycling power statistics.
// Sentinels are dropped: -1 for totals and 0xFF / 0 for heart rate and SpO2 (no record, not zero).

public enum HuaweiWorkoutRecordBuilder {

    /// Builds the record. `samples` are the data pages flattened in data-number order.
    public static func record(totals: HuaweiWorkoutTotals, samples: [HuaweiWorkoutDataSample],
                              device: DeviceRef) -> WorkoutRecord {
        let sport = totals.sportType
        let activity = HuaweiSportType.activityKind(for: sport)

        var seriesSamples: [HealthSample] = []
        seriesSamples.reserveCapacity(samples.count)
        for s in samples {
            let when = Date(timeIntervalSince1970: TimeInterval(s.timestamp))
            if let hr = s.heartRate, hr != 0, hr != 0xFF {
                seriesSamples.append(HealthSample(kind: .heartRate, start: when, value: Double(hr),
                                                  origin: "workout.data", device: device))
            }
            if let altitude = s.altitude {
                // Decimeters to meters: an exact conversion
                seriesSamples.append(HealthSample(kind: .altitude, start: when, value: Double(altitude) / 10.0,
                                                  origin: "workout.data", device: device))
            }
            if let spo2 = s.spo2, (1...100).contains(spo2) {
                seriesSamples.append(HealthSample(kind: .oxygenSaturation, start: when, value: Double(spo2),
                                                  origin: "workout.data", device: device))
            }
        }

        let start = Date(timeIntervalSince1970: TimeInterval(totals.startTime))
        let end = Date(timeIntervalSince1970: TimeInterval(totals.endTime))

        var steps: Int?
        if let count = totals.stepCount, count >= 0, sport != HuaweiSportType.jumpRoping {
            steps = count
        }
        var maxHR: Double?
        if let peak = totals.maxHeartRatePeak, peak != 0, peak != 0xFF {
            maxHR = Double(peak)
        }
        var ascent: Double?
        if let gain = totals.elevationGain, gain >= 0 { ascent = Double(gain) / 10.0 }
        var descent: Double?
        if let loss = totals.elevationLoss, loss >= 0 { descent = Double(loss) / 10.0 }

        return WorkoutRecord(
            watchWorkoutId: totals.number,
            huaweiSportType: sport ?? -1,
            activity: activity,
            start: start,
            end: end,
            activeDuration: totals.duration.flatMap { $0 >= 0 ? Double($0) : nil },
            distanceMeters: totals.distance.flatMap { $0 >= 0 ? Double($0) : nil },
            activeEnergyKcal: totals.calories.flatMap { $0 >= 0 ? Double($0) : nil },
            steps: steps,
            averageHeartRate: nil,
            maxHeartRate: maxHR,
            vo2Max: totals.maxMET.flatMap(vo2Max(fromMaxMET:)),
            totalAscentMeters: ascent,
            totalDescentMeters: descent,
            samples: seriesSamples,
            route: [],
            origin: "workout.totals",
            device: device
        )
    }

    /// The watch's maxMET to VO2 max in mL/(kg*min). Gadgetbridge reads the field as a 16.16 fixed-point MET count
    /// and multiplies by 3.5 (the definition of 1 MET). The fixed-point reading is inferred from its /65536, not
    /// verified against a capture. Gadgetbridge truncates to an integer; this keeps the fraction. Values below 1 are
    /// dropped (Gadgetbridge would store 0, which it treats as no value).
    public static func vo2Max(fromMaxMET raw: Int) -> Double? {
        guard raw > 0 else { return nil }
        let value = Double(raw) * 3.5 / 65536.0
        return value >= 1 ? value : nil
    }

    // MARK: VO2 max samples (Gadgetbridge WorkoutVo2MaxSampleProvider, test WorkoutVo2MaxSampleProviderTest)

    /// The VO2 max of one workout as a sample at its start, or nil when the watch reported none.
    public static func vo2MaxSample(_ record: WorkoutRecord, device: DeviceRef) -> HealthSample? {
        guard let value = record.vo2Max else { return nil }
        return HealthSample(kind: .vo2Max, start: record.start, value: value, origin: "workout.totals", device: device)
    }

    /// Samples with start strictly inside (from, to), oldest first. Workouts without a VO2 max are skipped.
    public static func vo2MaxSamples(_ records: [WorkoutRecord], from: Date, to: Date,
                                     device: DeviceRef) -> [HealthSample] {
        records
            .filter { $0.start > from && $0.start < to }
            .sorted { $0.start < $1.start }
            .compactMap { vo2MaxSample($0, device: device) }
    }

    /// The newest sample with start <= `until` (all when nil), skipping workouts without a VO2 max.
    public static func latestVo2Max(_ records: [WorkoutRecord], until: Date? = nil,
                                    device: DeviceRef) -> HealthSample? {
        records
            .filter { until == nil || $0.start <= until! }
            .sorted { $0.start > $1.start }
            .lazy
            .compactMap { vo2MaxSample($0, device: device) }
            .first
    }

    /// The oldest sample, skipping workouts without a VO2 max.
    public static func firstVo2Max(_ records: [WorkoutRecord], device: DeviceRef) -> HealthSample? {
        records
            .sorted { $0.start < $1.start }
            .lazy
            .compactMap { vo2MaxSample($0, device: device) }
            .first
    }
}

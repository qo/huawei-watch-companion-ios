import Foundation

// Normalized health records: the single contract between the watch parsers, the SQLite store, HealthKit and the
// exporters.
//
// Rules every producer must follow (see docs/DATA-RULES.md):
//  1. Never fabricate. A value the watch did not send, or sent as an invalid/sentinel value (0xFF, 0, -1 where the
//     protocol uses those for "no reading"), produces NO record. No interpolation, no zero-filling, no defaults.
//  2. Preserve original timestamps: start/end are the instants the watch reported, converted 1:1 from its epoch
//     seconds (UTC). Never rounded, shifted to "now" or re-bucketed.
//  3. Canonical units per MetricKind (see `unit`), converted exactly (e.g. distance dm -> m), never estimated.
//  4. Every record carries `origin` (which packet/file it came from) for provenance and `syncID` for deduplication.

public struct DeviceRef: Codable, Hashable, Sendable {
    /// Product name as the watch reports it, e.g. "HUAWEI WATCH GT 7"
    public var model: String
    /// Firmware version string, e.g. "6.1.0.125(SP8C00M00)"
    public var firmware: String
    /// Stable, non-reversible key for this watch: first 16 hex chars of SHA-256 of its serial number. Never the
    /// serial, MAC or UDID themselves (those are personal identifiers and must not reach exports, logs or HealthKit).
    public var deviceKey: String

    public init(model: String, firmware: String, deviceKey: String) {
        self.model = model
        self.firmware = firmware
        self.deviceKey = deviceKey
    }

    public static func key(forSerial serial: String) -> String {
        String(SHA256Digest.hex("watch-serial:" + serial).prefix(16))
    }
}

public enum MetricKind: String, Codable, CaseIterable, Sendable {
    case steps                  // count over [start, end)
    case activeEnergy           // kcal over [start, end)
    case distance               // m over [start, end)
    case floorsClimbed          // count over [start, end)
    case heartRate              // count/min, instantaneous (start == end) or interval average
    case restingHeartRate       // count/min
    case oxygenSaturation       // percent 0...100
    case hrvRMSSD               // ms
    case hrvSDNN                // ms
    case stress                 // Huawei stress score 0...100 (no HealthKit type: SQLite/export only)
    case skinTemperature        // degrees Celsius, absolute wrist/skin temperature as measured
    case bodyTemperature        // degrees Celsius
    case respiratoryRate        // breaths/min
    case vo2Max                 // mL/(kg*min)
    case sleepScore             // Huawei sleep score 0...100 (SQLite/export only)
    case altitude               // m (SQLite/export only)

    public var unit: String {
        switch self {
        case .steps, .floorsClimbed: return "count"
        case .activeEnergy: return "kcal"
        case .distance, .altitude: return "m"
        case .heartRate, .restingHeartRate: return "count/min"
        case .oxygenSaturation: return "%"
        case .hrvRMSSD, .hrvSDNN: return "ms"
        case .stress, .sleepScore: return "score"
        case .skinTemperature, .bodyTemperature: return "degC"
        case .respiratoryRate: return "count/min"
        case .vo2Max: return "mL/kg/min"
        }
    }

    /// Additive quantities are summed when aggregated; the others are averaged/min/max'd.
    public var isCumulative: Bool {
        switch self {
        case .steps, .activeEnergy, .distance, .floorsClimbed: return true
        default: return false
        }
    }
}

public struct HealthSample: Codable, Hashable, Sendable {
    public var kind: MetricKind
    public var start: Date
    public var end: Date
    public var value: Double
    /// Provenance, e.g. "fitness.motion" (0x07/0x0B), "file.sleep_state", "p2p.dict.hrv"
    public var origin: String
    public var syncID: String

    public init(kind: MetricKind, start: Date, end: Date? = nil, value: Double, origin: String, device: DeviceRef) {
        self.kind = kind
        self.start = start
        self.end = end ?? start
        self.value = value
        self.origin = origin
        self.syncID = SyncID.sample(device: device, kind: kind, start: start, end: end ?? start)
    }
}

public enum SleepStage: String, Codable, CaseIterable, Sendable {
    case awake, light, deep, rem
    /// The watch reported sleep but no stage
    case asleepUnspecified
    /// In bed / not yet asleep, when the watch distinguishes it
    case inBed
}

public struct SleepSegment: Codable, Hashable, Sendable {
    public var stage: SleepStage
    public var start: Date
    public var end: Date
    public init(stage: SleepStage, start: Date, end: Date) {
        self.stage = stage
        self.start = start
        self.end = end
    }
}

public struct SleepSession: Codable, Hashable, Sendable {
    public var start: Date
    public var end: Date
    public var segments: [SleepSegment]
    /// Only when the watch computed one
    public var score: Int?
    public var isNap: Bool
    public var origin: String
    public var syncID: String

    public init(start: Date, end: Date, segments: [SleepSegment], score: Int? = nil, isNap: Bool = false,
                origin: String, device: DeviceRef) {
        self.start = start
        self.end = end
        self.segments = segments
        self.score = score
        self.isNap = isNap
        self.origin = origin
        self.syncID = SyncID.sleep(device: device, start: start, end: end)
    }
}

public struct RoutePoint: Codable, Hashable, Sendable {
    public var time: Date?
    public var latitude: Double
    public var longitude: Double
    public var altitude: Double?
    /// m/s
    public var speed: Double?
    public var horizontalAccuracy: Double?

    public init(time: Date?, latitude: Double, longitude: Double, altitude: Double? = nil, speed: Double? = nil,
                horizontalAccuracy: Double? = nil) {
        self.time = time
        self.latitude = latitude
        self.longitude = longitude
        self.altitude = altitude
        self.speed = speed
        self.horizontalAccuracy = horizontalAccuracy
    }
}

/// Activity categories the app maps to HealthKit/FIT/GPX; the raw Huawei sport type is kept alongside.
public enum ActivityKind: String, Codable, CaseIterable, Sendable {
    case running, walking, cycling, indoorCycling, treadmill, hiking, swimmingPool, swimmingOpenWater, rowing,
         indoorRowing, elliptical, strength, yoga, crossTraining, climbing, skiing, other
}

public struct WorkoutRecord: Codable, Hashable, Sendable {
    /// The watch's own workout number (for incremental sync and dedup)
    public var watchWorkoutId: Int
    /// Raw Huawei sport type from the watch
    public var huaweiSportType: Int
    public var activity: ActivityKind
    public var start: Date
    public var end: Date
    /// Seconds of activity excluding pauses, when the watch reports it
    public var activeDuration: Double?
    public var distanceMeters: Double?
    public var activeEnergyKcal: Double?
    public var steps: Int?
    public var averageHeartRate: Double?
    public var maxHeartRate: Double?
    public var vo2Max: Double?
    public var totalAscentMeters: Double?
    public var totalDescentMeters: Double?
    /// Time series recorded during the workout (heart rate, cadence, ...), each a HealthSample
    public var samples: [HealthSample]
    public var route: [RoutePoint]
    public var origin: String
    public var syncID: String

    public init(watchWorkoutId: Int, huaweiSportType: Int, activity: ActivityKind, start: Date, end: Date,
                activeDuration: Double? = nil, distanceMeters: Double? = nil, activeEnergyKcal: Double? = nil,
                steps: Int? = nil, averageHeartRate: Double? = nil, maxHeartRate: Double? = nil, vo2Max: Double? = nil,
                totalAscentMeters: Double? = nil, totalDescentMeters: Double? = nil, samples: [HealthSample] = [],
                route: [RoutePoint] = [], origin: String, device: DeviceRef) {
        self.watchWorkoutId = watchWorkoutId
        self.huaweiSportType = huaweiSportType
        self.activity = activity
        self.start = start
        self.end = end
        self.activeDuration = activeDuration
        self.distanceMeters = distanceMeters
        self.activeEnergyKcal = activeEnergyKcal
        self.steps = steps
        self.averageHeartRate = averageHeartRate
        self.maxHeartRate = maxHeartRate
        self.vo2Max = vo2Max
        self.totalAscentMeters = totalAscentMeters
        self.totalDescentMeters = totalDescentMeters
        self.samples = samples
        self.route = route
        self.origin = origin
        self.syncID = SyncID.workout(device: device, watchWorkoutId: watchWorkoutId, start: start)
    }
}

/// Everything one sync run produced. Producers append; the store and HealthKit writer consume.
public struct SyncBatch: Codable, Sendable {
    public var device: DeviceRef
    public var samples: [HealthSample] = []
    public var sleep: [SleepSession] = []
    public var workouts: [WorkoutRecord] = []
    /// Non-fatal parser problems (structure only, no values): surfaced in the app's log
    public var warnings: [String] = []

    public init(device: DeviceRef) { self.device = device }

    public mutating func merge(_ other: SyncBatch) {
        samples += other.samples
        sleep += other.sleep
        workouts += other.workouts
        warnings += other.warnings
    }
}

/// Deterministic identifiers: the same measurement fetched twice (overlapping sync windows, reconnects, app
/// reinstall with re-download) gets the same ID, so the SQLite UPSERT and HealthKit's HKMetadataKeySyncIdentifier
/// replace instead of duplicating.
public enum SyncID {
    public static func sample(device: DeviceRef, kind: MetricKind, start: Date, end: Date) -> String {
        id("s|\(device.deviceKey)|\(kind.rawValue)|\(ms(start))|\(ms(end))")
    }

    public static func sleep(device: DeviceRef, start: Date, end: Date) -> String {
        id("sl|\(device.deviceKey)|\(ms(start))|\(ms(end))")
    }

    public static func workout(device: DeviceRef, watchWorkoutId: Int, start: Date) -> String {
        id("w|\(device.deviceKey)|\(watchWorkoutId)|\(ms(start))")
    }

    static func ms(_ d: Date) -> Int64 { Int64((d.timeIntervalSince1970 * 1000).rounded()) }

    static func id(_ key: String) -> String { String(SHA256Digest.hex(key).prefix(32)) }
}

/// Per-stream high-water marks for incremental sync (persisted by WatchStore). A sync asks the watch for
/// [lastEnd - overlap, now]; the overlap re-fetches a margin and dedup absorbs it.
public struct SyncCursor: Codable, Hashable, Sendable {
    public enum Stream: String, Codable, CaseIterable, Sendable {
        case motion, sleepLegacy, truSleep, stress, rri, workouts, dictionary, temperature, spo2
    }
    public var stream: Stream
    public var lastEnd: Date
    public var lastWatchId: Int?
    public init(stream: Stream, lastEnd: Date, lastWatchId: Int? = nil) {
        self.stream = stream
        self.lastEnd = lastEnd
        self.lastWatchId = lastWatchId
    }
}

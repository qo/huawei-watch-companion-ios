import Foundation

/// Versioned JSON export:
/// `{"format":"watchcore-export","version":1,"device":{…},"samples":[…],"sleep":[…],"workouts":[…]}`.
/// Keys are sorted and timestamps are ISO-8601 UTC with milliseconds, so the bytes are deterministic. Optional values that
/// the watch did not report are omitted, never written as zero or null.
public enum JSONExporter {
    public static let format = "watchcore-export"
    public static let version = 1

    public static func export(_ bundle: ExportBundle) throws -> Data {
        let document = Document(
            format: format,
            version: version,
            device: DeviceDTO(model: bundle.device.model, firmware: bundle.device.firmware, deviceKey: bundle.device.deviceKey),
            samples: try bundle.samples.map(SampleDTO.init),
            sleep: try bundle.sleep.map(SleepDTO.init),
            workouts: try bundle.workouts.map(WorkoutDTO.init))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(document)
    }

    // MARK: DTOs (explicit keys; Date never goes through the default Codable strategy)

    private struct Document: Encodable {
        let format: String
        let version: Int
        let device: DeviceDTO
        let samples: [SampleDTO]
        let sleep: [SleepDTO]
        let workouts: [WorkoutDTO]
    }

    private struct DeviceDTO: Encodable {
        let model: String
        let firmware: String
        let deviceKey: String
    }

    private struct SampleDTO: Encodable {
        let kind: String
        let start: String
        let end: String
        let value: Double
        let unit: String
        let origin: String
        let syncID: String

        init(_ s: HealthSample) throws {
            guard s.value.isFinite else { throw ExportError.nonFiniteValue("sample \(s.syncID)") }
            kind = s.kind.rawValue
            start = UTCTimestamp.string(s.start)
            end = UTCTimestamp.string(s.end)
            value = s.value
            unit = s.kind.unit
            origin = s.origin
            syncID = s.syncID
        }
    }

    private struct SegmentDTO: Encodable {
        let stage: String
        let start: String
        let end: String
    }

    private struct SleepDTO: Encodable {
        let syncID: String
        let start: String
        let end: String
        let isNap: Bool
        let score: Int?
        let origin: String
        let segments: [SegmentDTO]

        init(_ s: SleepSession) throws {
            syncID = s.syncID
            start = UTCTimestamp.string(s.start)
            end = UTCTimestamp.string(s.end)
            isNap = s.isNap
            score = s.score
            origin = s.origin
            segments = s.segments.map { SegmentDTO(stage: $0.stage.rawValue, start: UTCTimestamp.string($0.start),
                                                   end: UTCTimestamp.string($0.end)) }
        }
    }

    private struct RoutePointDTO: Encodable {
        let time: String?
        let latitude: Double
        let longitude: Double
        let altitude: Double?
        let speed: Double?
        let horizontalAccuracy: Double?

        init(_ p: RoutePoint) throws {
            for (name, v) in [("latitude", p.latitude), ("longitude", p.longitude)] where !v.isFinite {
                throw ExportError.nonFiniteValue("route \(name)")
            }
            time = p.time.map { UTCTimestamp.string($0) }
            latitude = p.latitude
            longitude = p.longitude
            altitude = p.altitude
            speed = p.speed
            horizontalAccuracy = p.horizontalAccuracy
        }
    }

    private struct WorkoutDTO: Encodable {
        let syncID: String
        let origin: String
        let watchWorkoutId: Int
        let huaweiSportType: Int
        let activity: String
        let start: String
        let end: String
        let activeDurationSeconds: Double?
        let distanceMeters: Double?
        let activeEnergyKcal: Double?
        let steps: Int?
        let averageHeartRate: Double?
        let maxHeartRate: Double?
        let vo2Max: Double?
        let totalAscentMeters: Double?
        let totalDescentMeters: Double?
        let samples: [SampleDTO]
        let route: [RoutePointDTO]

        init(_ w: WorkoutRecord) throws {
            syncID = w.syncID
            origin = w.origin
            watchWorkoutId = w.watchWorkoutId
            huaweiSportType = w.huaweiSportType
            activity = w.activity.rawValue
            start = UTCTimestamp.string(w.start)
            end = UTCTimestamp.string(w.end)
            activeDurationSeconds = w.activeDuration
            distanceMeters = w.distanceMeters
            activeEnergyKcal = w.activeEnergyKcal
            steps = w.steps
            averageHeartRate = w.averageHeartRate
            maxHeartRate = w.maxHeartRate
            vo2Max = w.vo2Max
            totalAscentMeters = w.totalAscentMeters
            totalDescentMeters = w.totalDescentMeters
            samples = try w.samples.sorted { ($0.start.utcMilliseconds, $0.syncID) < ($1.start.utcMilliseconds, $1.syncID) }
                .map(SampleDTO.init)
            route = try w.route.map(RoutePointDTO.init)
        }
    }
}

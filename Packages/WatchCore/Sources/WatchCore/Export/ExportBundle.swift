import Foundation

/// The input of every exporter: one device's normalized records. Records are sorted on construction (start time in
/// integer milliseconds, then sync ID), so the same records always produce the same bytes regardless of the order they
/// were read from the store.
public struct ExportBundle: Sendable {
    public var device: DeviceRef
    public var samples: [HealthSample]
    public var sleep: [SleepSession]
    public var workouts: [WorkoutRecord]

    public init(device: DeviceRef, samples: [HealthSample] = [], sleep: [SleepSession] = [], workouts: [WorkoutRecord] = []) {
        self.device = device
        self.samples = samples.sorted { ($0.start.utcMilliseconds, $0.syncID) < ($1.start.utcMilliseconds, $1.syncID) }
        self.sleep = sleep.sorted { ($0.start.utcMilliseconds, $0.syncID) < ($1.start.utcMilliseconds, $1.syncID) }
        self.workouts = workouts.sorted { ($0.start.utcMilliseconds, $0.syncID) < ($1.start.utcMilliseconds, $1.syncID) }
    }
}

public enum ExportError: Error, Equatable, CustomStringConvertible {
    /// A value that cannot be written in the target format (NaN, infinity, or outside the format's range).
    case nonFiniteValue(String)
    case outOfRange(String)

    public var description: String {
        switch self {
        case .nonFiniteValue(let s): return "non-finite value in \(s)"
        case .outOfRange(let s): return "value out of range in \(s)"
        }
    }
}

extension Date {
    /// Milliseconds since the Unix epoch, rounded the same way as `SyncID` (so exports and dedup agree).
    public var utcMilliseconds: Int64 { Int64((timeIntervalSince1970 * 1000).rounded()) }
}

/// Timestamps in text exports: ISO-8601 in UTC with milliseconds, e.g. `2026-12-10T15:13:58.123Z`.
/// Computed arithmetically (no locale, no time zone database), so the output is identical on every platform.
public enum UTCTimestamp {
    public static func string(_ date: Date) -> String { string(milliseconds: date.utcMilliseconds) }

    public static func string(milliseconds ms: Int64) -> String {
        let secs = floorDiv(ms, 1000)
        let millis = Int(ms - secs * 1000)
        let days = floorDiv(secs, 86_400)
        let secOfDay = Int(secs - days * 86_400)
        let (year, month, day) = civilFromDays(days)
        let hour = secOfDay / 3600
        let minute = secOfDay % 3600 / 60
        let second = secOfDay % 60
        return "\(pad(year, 4))-\(pad(month, 2))-\(pad(day, 2))T\(pad(hour, 2)):\(pad(minute, 2)):\(pad(second, 2))"
            + ".\(pad(millis, 3))Z"
    }

    private static func floorDiv(_ a: Int64, _ b: Int64) -> Int64 {
        let q = a / b
        return (a % b != 0 && (a < 0) != (b < 0)) ? q - 1 : q
    }

    /// Howard Hinnant's civil_from_days: days since 1970-01-01 to (year, month, day), proleptic Gregorian.
    private static func civilFromDays(_ days: Int64) -> (Int, Int, Int) {
        let z = days + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let day = doy - (153 * mp + 2) / 5 + 1
        let month = mp < 10 ? mp + 3 : mp - 9
        let year = yoe + era * 400 + (month <= 2 ? 1 : 0)
        return (Int(year), Int(month), Int(day))
    }

    private static func pad(_ value: Int, _ width: Int) -> String {
        let s = String(abs(value))
        let body = s.count >= width ? s : String(repeating: "0", count: width - s.count) + s
        return value < 0 ? "-" + body : body
    }
}

/// Locale-independent number text for CSV: integral values without a fraction, otherwise the shortest round-trip form.
enum NumberText {
    static func format(_ value: Double) -> String {
        if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
        return String(value)
    }
}

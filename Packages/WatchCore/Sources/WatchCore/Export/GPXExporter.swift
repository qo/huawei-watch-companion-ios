import Foundation

/// GPX 1.1 track for one workout's route.
///
/// - `<time>` is the point's own time, ISO-8601 UTC with milliseconds. Points without a time have no `<time>`.
/// - `<ele>` only when the watch reported an altitude for that point.
/// - Heart rate goes in Garmin TrackPointExtension v1 (`gpxtpx:hr`) only when a heart-rate sample matches the point:
///   the nearest heart-rate sample within ±2 s (exact time preferred, ties go to the earlier sample). Nothing is
///   interpolated. The bpm value is written as an integer, the type the extension schema requires.
/// - Returns nil when the workout has no route, so callers never write an empty track file.
public enum GPXExporter {
    public static let heartRateToleranceMilliseconds: Int64 = 2_000

    public static func export(_ workout: WorkoutRecord) throws -> String? {
        guard !workout.route.isEmpty else { return nil }
        let heartRates = workout.samples
            .filter { $0.kind == .heartRate }
            .sorted { ($0.start.utcMilliseconds, $0.syncID) < ($1.start.utcMilliseconds, $1.syncID) }

        var out = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="WatchCore" \
        xmlns="http://www.topografix.com/GPX/1/1" \
        xmlns:gpxtpx="http://www.garmin.com/xmlschemas/TrackPointExtension/v1" \
        xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" \
        xsi:schemaLocation="http://www.topografix.com/GPX/1/1 http://www.topografix.com/GPX/1/1/gpx.xsd \
        http://www.garmin.com/xmlschemas/TrackPointExtension/v1 \
        http://www.garmin.com/xmlschemas/TrackPointExtensionv1.xsd">

        """
        out += "  <metadata><time>\(UTCTimestamp.string(workout.start))</time></metadata>\n"
        out += "  <trk>\n"
        out += "    <name>\(escape("\(workout.activity.rawValue) \(UTCTimestamp.string(workout.start))"))</name>\n"
        out += "    <trkseg>\n"
        for point in workout.route {
            guard point.latitude.isFinite, point.longitude.isFinite,
                  (-90...90).contains(point.latitude), (-180...180).contains(point.longitude) else {
                throw ExportError.outOfRange("route coordinate \(point.latitude),\(point.longitude)")
            }
            out += "      <trkpt lat=\"\(String(point.latitude))\" lon=\"\(String(point.longitude))\">"
            if let altitude = point.altitude {
                guard altitude.isFinite else { throw ExportError.nonFiniteValue("route altitude") }
                out += "<ele>\(String(altitude))</ele>"
            }
            var hr: Int?
            if let time = point.time {
                out += "<time>\(UTCTimestamp.string(time))</time>"
                hr = matchedHeartRate(at: time.utcMilliseconds, in: heartRates)
            }
            if let hr {
                out += "<extensions><gpxtpx:TrackPointExtension><gpxtpx:hr>\(hr)</gpxtpx:hr>"
                    + "</gpxtpx:TrackPointExtension></extensions>"
            }
            out += "</trkpt>\n"
        }
        out += "    </trkseg>\n  </trk>\n</gpx>\n"
        return out
    }

    /// Nearest heart-rate sample within the tolerance (binary search over the start-sorted samples); nil when none
    /// matches or the value is not a valid bpm (1...255).
    static func matchedHeartRate(at ms: Int64, in sorted: [HealthSample]) -> Int? {
        var lo = 0
        var hi = sorted.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if sorted[mid].start.utcMilliseconds < ms { lo = mid + 1 } else { hi = mid }
        }
        // sorted[lo - 1] is the closest sample before ms, sorted[lo] the first at or after it.
        var best: HealthSample?
        var bestDelta = Int64.max
        for index in [lo - 1, lo] where sorted.indices.contains(index) {
            let delta = abs(sorted[index].start.utcMilliseconds - ms)
            if delta < bestDelta { best = sorted[index]; bestDelta = delta }
        }
        guard let best, bestDelta <= heartRateToleranceMilliseconds, best.value.isFinite else { return nil }
        let bpm = best.value.rounded()
        guard (1...255).contains(Int(exactly: bpm) ?? 0) else { return nil }
        return Int(bpm)
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}

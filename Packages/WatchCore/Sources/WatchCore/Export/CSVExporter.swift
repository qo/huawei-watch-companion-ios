import Foundation

/// CSV exports per RFC 4180: CRLF line endings, a header row, fields quoted when they contain a comma, quote, CR or LF,
/// embedded quotes doubled. Three tables, each a separate string so callers can write one file per table.
public enum CSVExporter {
    /// Long format, one row per sample: `kind,start,end,value,unit,origin,sync_id`
    public static func samples(_ bundle: ExportBundle) throws -> String {
        var rows = [["kind", "start", "end", "value", "unit", "origin", "sync_id"]]
        for s in bundle.samples {
            guard s.value.isFinite else { throw ExportError.nonFiniteValue("sample \(s.syncID)") }
            rows.append([s.kind.rawValue, UTCTimestamp.string(s.start), UTCTimestamp.string(s.end),
                         NumberText.format(s.value), s.kind.unit, s.origin, s.syncID])
        }
        return table(rows)
    }

    /// One row per sleep segment, repeating the session columns so each row stands alone.
    public static func sleepSegments(_ bundle: ExportBundle) -> String {
        var rows = [["session_sync_id", "session_start", "session_end", "is_nap", "score", "stage",
                     "segment_start", "segment_end"]]
        for session in bundle.sleep {
            for seg in session.segments {
                rows.append([session.syncID, UTCTimestamp.string(session.start), UTCTimestamp.string(session.end),
                             session.isNap ? "true" : "false", session.score.map(String.init) ?? "",
                             seg.stage.rawValue, UTCTimestamp.string(seg.start), UTCTimestamp.string(seg.end)])
            }
        }
        return table(rows)
    }

    /// One row per workout summary. Unreported values are empty fields.
    public static func workouts(_ bundle: ExportBundle) throws -> String {
        var rows = [["sync_id", "start", "end", "activity", "huawei_sport_type", "watch_workout_id",
                     "active_duration_s", "distance_m", "active_energy_kcal", "steps", "average_heart_rate",
                     "max_heart_rate", "vo2_max", "total_ascent_m", "total_descent_m", "origin"]]
        for w in bundle.workouts {
            rows.append([
                w.syncID, UTCTimestamp.string(w.start), UTCTimestamp.string(w.end), w.activity.rawValue,
                String(w.huaweiSportType), String(w.watchWorkoutId),
                try optional(w.activeDuration, "workout active duration"),
                try optional(w.distanceMeters, "workout distance"),
                try optional(w.activeEnergyKcal, "workout energy"),
                w.steps.map(String.init) ?? "",
                try optional(w.averageHeartRate, "workout average heart rate"),
                try optional(w.maxHeartRate, "workout max heart rate"),
                try optional(w.vo2Max, "workout VO2max"),
                try optional(w.totalAscentMeters, "workout ascent"),
                try optional(w.totalDescentMeters, "workout descent"),
                w.origin,
            ])
        }
        return table(rows)
    }

    /// RFC 4180 field quoting.
    public static func field(_ text: String) -> String {
        let needsQuotes = text.contains { $0 == "," || $0 == "\"" || $0 == "\r" || $0 == "\n" }
        guard needsQuotes else { return text }
        return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    private static func optional(_ value: Double?, _ name: String) throws -> String {
        guard let value else { return "" }
        guard value.isFinite else { throw ExportError.nonFiniteValue(name) }
        return NumberText.format(value)
    }

    private static func table(_ rows: [[String]]) -> String {
        rows.map { $0.map(field).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
    }
}

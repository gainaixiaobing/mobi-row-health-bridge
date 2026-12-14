import Foundation

/// CSV export for one stored session. Column names embed their units and are stable.
public enum RowingCSV {
    public static let header = "session_id,recorded_at_utc,elapsed_s,duration_s,cadence_spm,strokes,distance_m,pace_s_per_500m,speed_mps,power_w,kcal,heart_rate_bpm"

    public static func export(session: RowingSession, samples: [StoredRowingSample]) -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        let posix = Locale(identifier: "en_US_POSIX")

        var lines = [header]
        for item in samples {
            let s = item.sample
            let fields: [String] = [
                session.id.uuidString,
                iso.string(from: item.recordedAt),
                String(format: "%.3f", locale: posix, item.elapsedS),
                String(s.durationS),
                String(format: "%.1f", locale: posix, s.cadenceSpm),
                String(s.strokes),
                String(s.distanceM),
                String(s.paceSecPer500m),
                String(format: "%.2f", locale: posix, s.speedMps),
                String(s.powerW),
                String(s.kcal),
                s.heartRateBpm.map(String.init) ?? ""
            ]
            lines.append(fields.map(escape).joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// A local-time, filesystem-safe name such as mobirow-2026-12-14-2113.csv.
    public static func fileName(for session: RowingSession) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd-HHmm"
        let suffix = session.id.uuidString.prefix(8).lowercased()
        return "mobirow-\(formatter.string(from: session.startedAt))-\(suffix).csv"
    }

    /// RFC 4180 field escaping: quote fields that contain comma, quote or newline.
    public static func escape(_ field: String) -> String {
        guard field.contains(",") || field.contains("\"") || field.contains("\n") || field.contains("\r") else {
            return field
        }
        return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

import Foundation

/// What to put in an exported file.
public enum HistoryExport: CaseIterable, Sendable {
    case readings, daily, events
}

extension HistoryStore {
    /// Comma-separated values, oldest first, in local time.
    public func csv(drive: String, _ export: HistoryExport = .readings) throws -> String {
        switch export {
        case .readings:
            // One reading a minute, for as long as those are kept.
            try table(drive, [
                "Time", "Temperature (°C)", "Life remaining (%)", "Total written (bytes)", "Read (bytes/s)",
                "Written (bytes/s)", "Reads per second", "Writes per second",
            ], """
                SELECT datetime(time, 'unixepoch', 'localtime'), celsius, life,
                       CAST(bytes_written AS INTEGER), CAST(read_rate AS INTEGER),
                       CAST(write_rate AS INTEGER), round(read_iops, 1), round(write_iops, 1)
                FROM samples WHERE drive = ?1 ORDER BY time
                """)
        case .daily:
            try table(drive, [
                "Date", "Average temperature (°C)", "Lowest temperature (°C)", "Highest temperature (°C)",
                "Life remaining (%)", "Total written (bytes)", "Average read (bytes/s)",
                "Average written (bytes/s)",
            ], """
                SELECT date(time, 'unixepoch', 'localtime'), round(SUM(celsius_total) / SUM(samples), 1),
                       MIN(celsius_low), MAX(celsius_high), MIN(life), CAST(MAX(written_high) AS INTEGER),
                       CAST(SUM(read_total) / NULLIF(SUM(rated), 0) AS INTEGER),
                       CAST(SUM(write_total) / NULLIF(SUM(rated), 0) AS INTEGER)
                FROM history WHERE drive = ?1 GROUP BY 1 ORDER BY 1
                """)
        case .events: try eventTable(drive)
        }
    }

    private func table(_ drive: String, _ titles: [String], _ sql: String) throws -> String {
        var text = Self.line(titles)
        try database.query(sql, [.text(drive)]) { row in
            // These values are dates and numbers, so none of them need quoting.
            text += titles.indices.map { row.text(Int32($0)) }.joined(separator: ",") + "\n"
        }
        return text
    }

    private func eventTable(_ drive: String) throws -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return try events(drive: drive).reversed().reduce(
            into: Self.line(["First time", "Last time", "Times", "Event"])
        ) { text, event in
            text += Self.line([
                format.string(from: event.started), format.string(from: event.latest), "\(event.count)",
                event.message,
            ])
        }
    }

    private static func line(_ fields: [String]) -> String {
        fields.map(field).joined(separator: ",") + "\n"
    }

    /// Events can hold text that came from a drive, so it is quoted, and marked as text when a
    /// spreadsheet would run it as a formula.
    static func field(_ text: String) -> String {
        let isFormula = text.first.map { "=+-@\t\r\n".contains($0) } == true
        let safe = isFormula ? "'" + text : text
        guard safe.contains(where: { ",\"".contains($0) || $0.isNewline }) else { return safe }
        return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

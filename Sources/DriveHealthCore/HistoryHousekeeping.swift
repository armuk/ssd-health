import Foundation

/// How long each kind of history is kept. Daily summaries and events are kept for good.
public struct HistoryLimits: Sendable {
    /// Every reading is kept for this many days, the length of the longest month.
    public var readingDays = 31
    /// Hourly summaries are kept for this many months.
    public var hourlyMonths = 13
    /// Above this size, readings are summarised sooner.
    public var bytes: Int64 = 100_000_000

    public init() {}
}

/// What the history file holds.
public struct HistoryInfo: Equatable, Sendable {
    public let bytes: Int64
    /// Nil when there is no history.
    public let since: Date?
    /// The drives in it, by their permanent IDs.
    public let drives: [String]
}

extension HistoryStore {
    /// Moves old readings into summaries, and hands the space back to the disk.
    ///
    /// Returns how many days of readings were kept, which is fewer than usual if the file was too large.
    @discardableResult
    public func housekeep(now: Date = .now, limits: HistoryLimits = HistoryLimits()) throws -> Int {
        try housekeep(now: now, limits: limits, beforeSaving: {})
    }

    /// `beforeSaving` lets a test interrupt the work.
    @discardableResult
    func housekeep(now: Date, limits: HistoryLimits, beforeSaving: () throws -> Void) throws -> Int {
        var kept = limits.readingDays
        try summarise(now: now, readingDays: kept, hourlyMonths: limits.hourlyMonths, beforeSaving)
        for days in [14, 7, 3, 1] where days < kept {
            guard try usedBytes() > limits.bytes else { break }
            kept = days
            try summarise(now: now, readingDays: kept, hourlyMonths: limits.hourlyMonths, beforeSaving)
        }
        try thinSpace(now: now, hourlyMonths: limits.hourlyMonths)
        // At most 8 MB each time, so that this never takes long.
        try database.execute("PRAGMA incremental_vacuum(2000)")
        removeOldBackup(now: now)
        return kept
    }

    /// Keeps only the last reading of each day once the hourly ones are too old.
    private func thinSpace(now: Date, hourlyMonths: Int) throws {
        let limit = Calendar.current.startOfDay(
            for: Calendar.current.date(byAdding: .month, value: -hourlyMonths, to: now) ?? .distantPast)
        try database.run("""
            DELETE FROM free_space WHERE time < ?1 AND (drive, volume, time) NOT IN (
                SELECT drive, volume, MAX(time) FROM free_space WHERE time < ?1
                GROUP BY drive, volume, date(time, 'unixepoch', 'localtime'))
            """, [.date(limit)])
        try database.run("DELETE FROM slowdowns WHERE time < ?", [.date(limit)])
    }

    private func summarise(
        now: Date, readingDays: Int, hourlyMonths: Int, _ beforeSaving: () throws -> Void
    ) throws {
        // Both limits fall on whole hours or days, so that no summary covers only part of one.
        let oldestReading = (Int64(now.timeIntervalSince1970) - Int64(readingDays) * HistorySchema.day)
            / HistorySchema.hour * HistorySchema.hour
        let calendar = Calendar.current
        let months = calendar.date(byAdding: .month, value: -hourlyMonths, to: now) ?? .distantPast
        let oldestHour = Int64(calendar.startOfDay(for: months).timeIntervalSince1970)

        try database.transaction {
            let before = try totals()
            try fold("samples", olderThan: oldestReading, span: HistorySchema.hour,
                     time: "time / \(HistorySchema.hour) * \(HistorySchema.hour)")
            // Days follow the Mac's time zone, as the charts do.
            try fold("summaries", olderThan: oldestHour, span: HistorySchema.day,
                     time: "CAST(strftime('%s', time, 'unixepoch', 'localtime', 'start of day', 'utc') AS INTEGER)")
            guard try totals() == before else {
                throw Database.Failure(description: "The summaries of old history did not add up")
            }
            try beforeSaving()
        }
    }

    /// Replaces the rows of `table` that are older than `limit` with one summary for each `span`.
    private func fold(_ table: String, olderThan limit: Int64, span: Int64, time: String) throws {
        let old = table == "samples"
            ? "span = 60 AND time < ?1" : "span = \(HistorySchema.hour) AND time < ?1"
        try database.run("""
            INSERT INTO summaries
            SELECT drive, \(span), \(time), SUM(samples), SUM(celsius_total), MIN(celsius_low),
                   MAX(celsius_high), MIN(life), MIN(written_low), MAX(written_high), SUM(rated),
                   SUM(read_total), SUM(write_total), SUM(read_iops_total), SUM(write_iops_total)
            FROM history WHERE \(old) GROUP BY 1, 3
            ON CONFLICT (drive, span, time) DO UPDATE SET
                samples = samples + excluded.samples,
                celsius_total = celsius_total + excluded.celsius_total,
                celsius_low = MIN(celsius_low, excluded.celsius_low),
                celsius_high = MAX(celsius_high, excluded.celsius_high),
                life = MIN(life, excluded.life),
                written_low = MIN(written_low, excluded.written_low),
                written_high = MAX(written_high, excluded.written_high),
                rated = rated + excluded.rated,
                read_total = read_total + excluded.read_total,
                write_total = write_total + excluded.write_total,
                read_iops_total = read_iops_total + excluded.read_iops_total,
                write_iops_total = write_iops_total + excluded.write_iops_total
            """, [.integer(limit)])
        try database.run(table == "samples"
            ? "DELETE FROM samples WHERE time < ?1"
            : "DELETE FROM summaries WHERE \(old)", [.integer(limit)])
    }

    /// Whole numbers only, so that they can be compared exactly.
    private func totals() throws -> [Int64] {
        var totals: [Int64] = []
        try database.query("""
            SELECT SUM(samples), SUM(CAST(celsius_total AS INTEGER)), MIN(celsius_low), MAX(celsius_high),
                   MIN(life), SUM(rated) FROM history
            """) { row in totals = (0..<6).map { row.integer($0) } }
        return totals
    }

    private func usedBytes() throws -> Int64 {
        let pages = try database.integer("PRAGMA page_count") - database.integer("PRAGMA freelist_count")
        return try pages * database.integer("PRAGMA page_size")
    }

    private func removeOldBackup(now: Date) {
        guard let backup,
              let made = try? FileManager.default.attributesOfItem(atPath: backup.path)[.modificationDate] as? Date,
              now.timeIntervalSince(made) > 30 * 86_400
        else { return }
        try? FileManager.default.removeItem(at: backup)
    }

    public func info() throws -> HistoryInfo {
        var bytes = try database.integer("PRAGMA page_count") * database.integer("PRAGMA page_size")
        if let backup,
           let size = try? FileManager.default.attributesOfItem(atPath: backup.path)[.size] as? Int64 {
            bytes += size
        }
        var since: Date?
        try database.query("SELECT MIN(time) FROM history") { if !$0.isNull(0) { since = $0.date(0) } }
        var drives: [String] = []
        try database.query("""
            SELECT drive FROM samples UNION SELECT drive FROM summaries
            UNION SELECT drive FROM events UNION SELECT drive FROM drive_states ORDER BY 1
            """) { drives.append($0.text(0)) }
        return HistoryInfo(bytes: bytes, since: since, drives: drives)
    }

    /// Removes everything about one drive, or about all of them. The backup goes too, because it can't
    /// be changed for one drive alone.
    public func delete(drive: String?) throws {
        try database.transaction {
            for table in ["samples", "summaries", "events", "drive_states", "free_space", "slowdowns"] {
                if let drive {
                    try database.run("DELETE FROM \(table) WHERE drive = ?", [.text(drive)])
                } else {
                    try database.run("DELETE FROM \(table)")
                }
            }
        }
        if let backup, FileManager.default.fileExists(atPath: backup.path) {
            try FileManager.default.removeItem(at: backup)
        }
        try database.execute("PRAGMA incremental_vacuum")
    }
}

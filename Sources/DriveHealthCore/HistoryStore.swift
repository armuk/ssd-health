import Foundation

public struct HistorySample: Equatable, Sendable {
    public let time: Date
    public let temperatureCelsius: Int
    public let lifeRemainingPercent: Int
    public let bytesWritten: Double
    /// Average since the previous sample. Nil for the first sample after the app starts.
    public let rate: IORate?

    public init(time: Date, health: HealthLog, rate: IORate?) {
        self.time = time
        temperatureCelsius = health.temperatureCelsius
        lifeRemainingPercent = health.lifeRemainingPercent
        bytesWritten = health.bytesWritten
        self.rate = rate
    }
}

/// A summary of the samples in one stretch of time.
public struct HistoryPoint: Equatable, Sendable {
    public let time: Date
    public let averageCelsius: Double
    public let highestCelsius: Double
    public let lifeRemainingPercent: Double
    public let bytesWritten: Double
    public let readBytesPerSecond: Double?
    public let writtenBytesPerSecond: Double?

    public init(
        time: Date, averageCelsius: Double, lifeRemainingPercent: Double, bytesWritten: Double,
        readBytesPerSecond: Double?, writtenBytesPerSecond: Double?, highestCelsius: Double? = nil
    ) {
        self.time = time
        self.averageCelsius = averageCelsius
        self.highestCelsius = highestCelsius ?? averageCelsius
        self.lifeRemainingPercent = lifeRemainingPercent
        self.bytesWritten = bytesWritten
        self.readBytesPerSecond = readBytesPerSecond
        self.writtenBytesPerSecond = writtenBytesPerSecond
    }
}

/// Keeps drive history in an SQLite file.
public actor HistoryStore {
    let database: Database
    /// The copy made before an older file was converted.
    let backup: URL?

    /// The history file of the app, in Application Support.
    public static func standard() throws -> HistoryStore {
        let folder = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("SSD Health", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try HistoryStore(path: folder.appendingPathComponent("history.sqlite").path)
    }

    public init(path: String) throws {
        let backup = path == ":memory:" ? nil : URL(fileURLWithPath: path)
            .deletingPathExtension().appendingPathExtension("backup.sqlite")
        let database = try Database(path: path)
        try HistorySchema.prepare(database, backup: backup)
        self.database = database
        self.backup = backup
    }

    public func add(_ sample: HistorySample, drive: String) throws {
        try database.run("INSERT OR REPLACE INTO samples VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)", [
            .text(drive), .date(sample.time), .integer(Int64(sample.temperatureCelsius)),
            .integer(Int64(sample.lifeRemainingPercent)), .real(sample.bytesWritten),
            .optional(sample.rate?.bytesRead), .optional(sample.rate?.bytesWritten),
            .optional(sample.rate?.reads), .optional(sample.rate?.writes),
        ])
    }

    /// History since `start`, summarised into stretches of `bucket` seconds, oldest first.
    public func points(drive: String, since start: Date, bucket: Int) throws -> [HistoryPoint] {
        var points: [HistoryPoint] = []
        try database.query("""
            SELECT time / ?1 * ?1, SUM(celsius_total) / SUM(samples), MIN(life), MAX(written_high),
                   SUM(read_total) / NULLIF(SUM(rated), 0), SUM(write_total) / NULLIF(SUM(rated), 0),
                   MAX(celsius_high)
            FROM history WHERE drive = ?2 AND time >= ?3 GROUP BY 1 ORDER BY 1
            """, [.integer(Int64(bucket)), .text(drive), .date(start)]) { row in
            points.append(HistoryPoint(
                time: row.date(0), averageCelsius: row.real(1), lifeRemainingPercent: row.real(2),
                bytesWritten: row.real(3), readBytesPerSecond: row.optionalReal(4),
                writtenBytesPerSecond: row.optionalReal(5), highestCelsius: row.real(6)))
        }
        return points
    }

    /// The amount written on each recorded day, oldest first.
    public func dailyWrites(drive: String, since start: Date) throws -> [DailyWrites] {
        var days: [(time: Date, lowest: Double, highest: Double)] = []
        try database.query("""
            SELECT MIN(time), MIN(written_low), MAX(written_high) FROM history
            WHERE drive = ?1 AND time >= ?2
            GROUP BY date(time, 'unixepoch', 'localtime') ORDER BY 1
            """, [.text(drive), .date(start)]) { row in
            days.append((row.date(0), row.real(1), row.real(2)))
        }
        return DailyWrites.from(days)
    }

    /// The average since `start`. The drive counts its own writes, so this includes any made while
    /// the app wasn't running. Nil with fewer than two samples.
    public func writePace(drive: String, since start: Date) throws -> WritePace? {
        var pace: WritePace?
        try database.query("""
            SELECT MAX(time) - MIN(time), MAX(written_high) - MIN(written_low)
            FROM history WHERE drive = ?1 AND time >= ?2
            """, [.text(drive), .date(start)]) { row in
            let days = row.real(0) / 86_400
            if days > 0 { pace = WritePace(days: days, bytesPerDay: row.real(1) / days) }
        }
        return pace
    }
}

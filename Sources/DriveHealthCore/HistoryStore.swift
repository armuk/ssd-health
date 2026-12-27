import Foundation
import SQLite3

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
    public let lifeRemainingPercent: Double
    public let bytesWritten: Double
    public let readBytesPerSecond: Double?
    public let writtenBytesPerSecond: Double?

    public init(
        time: Date, averageCelsius: Double, lifeRemainingPercent: Double, bytesWritten: Double,
        readBytesPerSecond: Double?, writtenBytesPerSecond: Double?
    ) {
        self.time = time
        self.averageCelsius = averageCelsius
        self.lifeRemainingPercent = lifeRemainingPercent
        self.bytesWritten = bytesWritten
        self.readBytesPerSecond = readBytesPerSecond
        self.writtenBytesPerSecond = writtenBytesPerSecond
    }
}

/// Keeps drive history in an SQLite file.
public actor HistoryStore {
    public struct DatabaseError: LocalizedError, CustomStringConvertible {
        public let description: String
        public var errorDescription: String? { description }
    }

    private let database: OpaquePointer

    /// The history file of the app, in Application Support.
    public static func standard() throws -> HistoryStore {
        let folder = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("SSD Health", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try HistoryStore(path: folder.appendingPathComponent("history.sqlite").path)
    }

    public init(path: String) throws {
        var handle: OpaquePointer?
        let opened = sqlite3_open(path, &handle)
        guard opened == SQLITE_OK, let handle else {
            sqlite3_close(handle)
            throw DatabaseError(description: "Could not open the history file")
        }
        let created = sqlite3_exec(handle, """
            CREATE TABLE IF NOT EXISTS samples (
                drive TEXT NOT NULL,
                time INTEGER NOT NULL,
                celsius INTEGER NOT NULL,
                life INTEGER NOT NULL,
                bytes_written REAL NOT NULL,
                read_rate REAL,
                write_rate REAL,
                read_iops REAL,
                write_iops REAL,
                PRIMARY KEY (drive, time)
            ) WITHOUT ROWID
            """, nil, nil, nil)
        guard created == SQLITE_OK else {
            let message = String(cString: sqlite3_errmsg(handle))
            sqlite3_close(handle)
            throw DatabaseError(description: message)
        }
        database = handle
    }

    deinit { sqlite3_close(database) }

    public func add(_ sample: HistorySample, drive: String) throws {
        let statement = try prepare("INSERT OR REPLACE INTO samples VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)")
        defer { sqlite3_finalize(statement) }
        bind(drive, at: 1, in: statement)
        sqlite3_bind_int64(statement, 2, Int64(sample.time.timeIntervalSince1970))
        sqlite3_bind_int64(statement, 3, Int64(sample.temperatureCelsius))
        sqlite3_bind_int64(statement, 4, Int64(sample.lifeRemainingPercent))
        sqlite3_bind_double(statement, 5, sample.bytesWritten)
        // Unbound parameters are stored as NULL.
        if let rate = sample.rate {
            sqlite3_bind_double(statement, 6, rate.bytesRead)
            sqlite3_bind_double(statement, 7, rate.bytesWritten)
            sqlite3_bind_double(statement, 8, rate.reads)
            sqlite3_bind_double(statement, 9, rate.writes)
        }
        guard sqlite3_step(statement) == SQLITE_DONE else { throw lastError() }
    }

    /// Samples since `start`, summarised into stretches of `bucket` seconds, oldest first.
    public func points(drive: String, since start: Date, bucket: Int) throws -> [HistoryPoint] {
        let statement = try prepare("""
            SELECT time / ?1 * ?1, AVG(celsius), MIN(life), MAX(bytes_written),
                   AVG(read_rate), AVG(write_rate)
            FROM samples WHERE drive = ?2 AND time >= ?3 GROUP BY 1 ORDER BY 1
            """)
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(bucket))
        bind(drive, at: 2, in: statement)
        sqlite3_bind_int64(statement, 3, Int64(start.timeIntervalSince1970))

        func optional(_ column: Int32) -> Double? {
            sqlite3_column_type(statement, column) == SQLITE_NULL
                ? nil : sqlite3_column_double(statement, column)
        }
        var points: [HistoryPoint] = []
        try forEachRow(of: statement) {
            points.append(HistoryPoint(
                time: Date(timeIntervalSince1970: sqlite3_column_double(statement, 0)),
                averageCelsius: sqlite3_column_double(statement, 1),
                lifeRemainingPercent: sqlite3_column_double(statement, 2),
                bytesWritten: sqlite3_column_double(statement, 3),
                readBytesPerSecond: optional(4),
                writtenBytesPerSecond: optional(5)))
        }
        return points
    }

    /// The amount written on each recorded day, oldest first.
    public func dailyWrites(drive: String, since start: Date) throws -> [DailyWrites] {
        let statement = try prepare("""
            SELECT MIN(time), MIN(bytes_written), MAX(bytes_written) FROM samples
            WHERE drive = ?1 AND time >= ?2
            GROUP BY date(time, 'unixepoch', 'localtime') ORDER BY 1
            """)
        defer { sqlite3_finalize(statement) }
        bind(drive, at: 1, in: statement)
        sqlite3_bind_int64(statement, 2, Int64(start.timeIntervalSince1970))
        var days: [(time: Date, lowest: Double, highest: Double)] = []
        try forEachRow(of: statement) {
            days.append((
                Date(timeIntervalSince1970: sqlite3_column_double(statement, 0)),
                sqlite3_column_double(statement, 1), sqlite3_column_double(statement, 2)))
        }
        return DailyWrites.from(days)
    }

    /// The average since `start`. The drive counts its own writes, so this includes any made while
    /// the app wasn't running. Nil with fewer than two samples.
    public func writePace(drive: String, since start: Date) throws -> WritePace? {
        let statement = try prepare("""
            SELECT MAX(time) - MIN(time), MAX(bytes_written) - MIN(bytes_written)
            FROM samples WHERE drive = ?1 AND time >= ?2
            """)
        defer { sqlite3_finalize(statement) }
        bind(drive, at: 1, in: statement)
        sqlite3_bind_int64(statement, 2, Int64(start.timeIntervalSince1970))
        var pace: WritePace?
        try forEachRow(of: statement) {
            let days = sqlite3_column_double(statement, 0) / 86_400
            if days > 0 {
                pace = WritePace(days: days, bytesPerDay: sqlite3_column_double(statement, 1) / days)
            }
        }
        return pace
    }

    /// Every sample of a drive as comma-separated values, oldest first, in local time.
    public func csv(drive: String) throws -> String {
        let statement = try prepare("""
            SELECT datetime(time, 'unixepoch', 'localtime'), celsius, life,
                   CAST(bytes_written AS INTEGER), CAST(read_rate AS INTEGER),
                   CAST(write_rate AS INTEGER), round(read_iops, 1), round(write_iops, 1)
            FROM samples WHERE drive = ?1 ORDER BY time
            """)
        defer { sqlite3_finalize(statement) }
        bind(drive, at: 1, in: statement)
        var text = "Time,Temperature (°C),Life remaining (%),Total written (bytes),"
            + "Read (bytes/s),Written (bytes/s),Reads per second,Writes per second\n"
        try forEachRow(of: statement) {
            // The values are dates and numbers, so none of them need quoting.
            text += (0..<8).map { column in
                sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
            }.joined(separator: ",") + "\n"
        }
        return text
    }

    private func forEachRow(of statement: OpaquePointer, _ body: () -> Void) throws {
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: body()
            case SQLITE_DONE: return
            default: throw lastError()
            }
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement
        else { throw lastError() }
        return statement
    }

    private func bind(_ text: String, at index: Int32, in statement: OpaquePointer) {
        // SQLITE_TRANSIENT, which makes SQLite copy the text.
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, index, text, -1, transient)
    }

    private func lastError() -> DatabaseError {
        DatabaseError(description: String(cString: sqlite3_errmsg(database)))
    }
}

import Foundation

/// The layout of the history file.
///
/// `samples` holds one reading a minute. Older readings move into `summaries`, first by the hour and then
/// by the day, so each moment is in exactly one place. `history` shows all of them in one shape.
enum HistorySchema {
    static let version: Int64 = 2
    static let hour: Int64 = 3600
    static let day: Int64 = 86_400

    static let version1 = """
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
        ) WITHOUT ROWID;

        -- Totals rather than averages, so that summaries can be added together without losing accuracy.
        CREATE TABLE summaries (
            drive TEXT NOT NULL,
            span INTEGER NOT NULL,
            time INTEGER NOT NULL,
            samples INTEGER NOT NULL,
            celsius_total REAL NOT NULL,
            celsius_low INTEGER NOT NULL,
            celsius_high INTEGER NOT NULL,
            life INTEGER NOT NULL,
            written_low REAL NOT NULL,
            written_high REAL NOT NULL,
            rated INTEGER NOT NULL,
            read_total REAL NOT NULL,
            write_total REAL NOT NULL,
            read_iops_total REAL NOT NULL,
            write_iops_total REAL NOT NULL,
            PRIMARY KEY (drive, span, time)
        ) WITHOUT ROWID;

        CREATE VIEW history AS
            SELECT drive, 60 AS span, time, 1 AS samples, CAST(celsius AS REAL) AS celsius_total,
                   celsius AS celsius_low, celsius AS celsius_high, life,
                   bytes_written AS written_low, bytes_written AS written_high,
                   read_rate IS NOT NULL AS rated, ifnull(read_rate, 0) AS read_total,
                   ifnull(write_rate, 0) AS write_total, ifnull(read_iops, 0) AS read_iops_total,
                   ifnull(write_iops, 0) AS write_iops_total
            FROM samples
            UNION ALL
            SELECT drive, span, time, samples, celsius_total, celsius_low, celsius_high, life,
                   written_low, written_high, rated, read_total, write_total, read_iops_total,
                   write_iops_total
            FROM summaries;

        CREATE TABLE events (
            id INTEGER PRIMARY KEY,
            drive TEXT NOT NULL,
            kind TEXT NOT NULL,
            detail TEXT NOT NULL,
            before TEXT NOT NULL,
            after TEXT NOT NULL,
            started INTEGER NOT NULL,
            latest INTEGER NOT NULL,
            count INTEGER NOT NULL
        );
        CREATE INDEX events_by_drive ON events (drive, latest);

        -- What each drive last reported, to notice changes that happen while the app isn't running.
        CREATE TABLE drive_states (
            drive TEXT PRIMARY KEY,
            media_errors INTEGER NOT NULL,
            unsafe_shutdowns INTEGER NOT NULL,
            error_entries INTEGER NOT NULL,
            life INTEGER NOT NULL,
            spare INTEGER NOT NULL,
            firmware TEXT NOT NULL,
            issues TEXT NOT NULL
        ) WITHOUT ROWID;

        PRAGMA user_version = 1;
        """

    private static let version2 = """
        -- One row an hour for each volume.
        CREATE TABLE free_space (
            drive TEXT NOT NULL,
            volume TEXT NOT NULL,
            time INTEGER NOT NULL,
            free INTEGER NOT NULL,
            total INTEGER NOT NULL,
            PRIMARY KEY (drive, volume, time)
        ) WITHOUT ROWID;

        -- The minutes in which a drive slowed down because of heat. Uncertain ones are worked out.
        CREATE TABLE slowdowns (
            drive TEXT NOT NULL,
            time INTEGER NOT NULL,
            certain INTEGER NOT NULL,
            PRIMARY KEY (drive, time)
        ) WITHOUT ROWID;

        -- NULL until the drive is next read.
        ALTER TABLE drive_states ADD COLUMN heat_slowdowns INTEGER;
        ALTER TABLE drive_states ADD COLUMN heat_seconds INTEGER;

        PRAGMA user_version = 2;
        """

    /// Creates the tables, or converts the file of an older version after copying it to `backup`.
    static func prepare(_ database: Database, backup: URL?) throws {
        // Deleted readings are overwritten, and their space can be handed back a little at a time.
        try database.execute("PRAGMA secure_delete = ON; PRAGMA auto_vacuum = INCREMENTAL")
        let found = try database.integer("PRAGMA user_version")
        if found == version { return }
        guard found == 0 || found == 1 else {
            throw Database.Failure(description: "The history file was made by a newer version of SSD Health")
        }
        let isOlderFile = try database.integer(
            "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'samples'") > 0
        let needsRebuild = isOlderFile && found == 0
        if isOlderFile, let backup {
            // A copy left by an attempt that didn't finish. The original is still complete.
            try? FileManager.default.removeItem(at: backup)
            try database.run("VACUUM INTO ?", [.text(backup.path)])
        }
        try database.transaction {
            if found == 0 { try database.execute(version1) }
            try database.execute(version2)
        }
        // An existing file only starts handing back space after it is rebuilt. Without that it still works.
        if needsRebuild { try? database.execute("VACUUM") }
    }
}

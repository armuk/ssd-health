import Foundation

/// Something worth remembering about a drive. Events are never removed by housekeeping.
public struct HistoryEvent: Equatable, Identifiable, Sendable {
    /// The raw values are saved, so don't rename them.
    public enum Kind: String, Sendable {
        case issue, cleared, mediaErrors, unsafeShutdowns, errorEntries, life, spare, firmware, enclosure
        case dropped, removed, returned, space, heat, likelyHeat
    }

    public let id: Int64
    public let kind: Kind
    /// The issue for `issue` and `cleared`, and the whole message for `enclosure` and `space`.
    let detail: String
    let before: String
    let after: String
    /// When it first happened, and when it last did.
    public let started: Date
    public let latest: Date
    public let count: Int

    public var message: String {
        switch kind {
        case .issue: issueMessage
        case .cleared: "No longer reported: \(issueMessage)"
        case .mediaErrors: "Data errors rose from \(before) to \(after)."
        case .unsafeShutdowns: "Unsafe shutdowns rose from \(before) to \(after)."
        case .errorEntries: "Error log entries rose from \(before) to \(after)."
        case .life: "Life remaining fell from \(before)% to \(after)%."
        case .spare: "Spare storage fell from \(before)% to \(after)%."
        case .firmware: "Firmware changed from \(before) to \(after)."
        case .enclosure, .space: detail
        case .dropped:
            detail == "asleep"
                ? "Disconnected without being ejected while the Mac slept or was waking."
                : "Disconnected without being ejected."
        case .removed: "Disconnected after being ejected."
        case .returned:
            "Came back after \(Self.duration(after))."
                + (detail == "lostPower" ? " The drive counted an unsafe shutdown." : "")
        case .heat: "Slowed itself down because of heat. Its count rose from \(before) to \(after)."
        case .likelyHeat: "May have slowed down because of heat."
        }
    }

    private static func duration(_ seconds: String) -> String {
        let seconds = Int(seconds) ?? 0
        guard seconds >= 60 else { return "less than a minute" }
        return Duration.seconds(seconds).formatted(
            .units(allowed: [.days, .hours, .minutes], width: .wide, maximumUnitCount: 1))
    }

    private var issueMessage: String { HealthIssue(rawValue: detail)?.message ?? detail }
}

/// A change before it is saved.
struct DriveChange: Equatable {
    let kind: HistoryEvent.Kind
    var detail = ""
    var before = ""
    var after = ""
}

/// The parts of a drive's health where any change matters.
struct DriveState: Equatable {
    var mediaErrors: UInt64
    var unsafeShutdowns: UInt64
    var errorEntries: UInt64
    var life: Int
    var spare: Int
    var firmware: String
    var issues: Set<HealthIssue>
    /// Nil when they were saved by a version that didn't read them.
    var heatSlowdowns: UInt64?
    var heatSeconds: UInt64?

    /// `previous` lets a hot drive cool a little before it stops counting as hot, as alerts do.
    init(
        health: HealthLog, controller: ControllerInfo?, temperatureLimit: Int?, previous: DriveState?
    ) {
        mediaErrors = health.mediaErrors
        unsafeShutdowns = health.unsafeShutdowns
        errorEntries = health.errorLogEntries
        life = health.lifeRemainingPercent
        spare = health.availableSparePercent
        heatSlowdowns = health.heatSlowdowns
        heatSeconds = health.heatSlowdownSeconds
        firmware = controller?.firmware ?? previous?.firmware ?? ""
        var tracker = AlertTracker(announced: previous.map { ["": $0.issues] } ?? [:])
        _ = tracker.update(
            drive: "", health: health, controller: controller, temperatureLimit: temperatureLimit)
        issues = tracker.announced[""] ?? []
    }

    init(row: Database.Row) {
        mediaErrors = UInt64(clamping: row.integer(0))
        unsafeShutdowns = UInt64(clamping: row.integer(1))
        errorEntries = UInt64(clamping: row.integer(2))
        life = Int(row.integer(3))
        spare = Int(row.integer(4))
        firmware = row.text(5)
        issues = Set(row.text(6).split(separator: ",").compactMap { HealthIssue(rawValue: String($0)) })
        heatSlowdowns = row.isNull(7) ? nil : UInt64(clamping: row.integer(7))
        heatSeconds = row.isNull(8) ? nil : UInt64(clamping: row.integer(8))
    }

    var values: [Database.Value] {
        [
            .integer(Int64(clamping: mediaErrors)), .integer(Int64(clamping: unsafeShutdowns)),
            .integer(Int64(clamping: errorEntries)), .integer(Int64(life)), .integer(Int64(spare)),
            .text(firmware), .text(issues.map(\.rawValue).sorted().joined(separator: ",")),
            heatSlowdowns.map { .integer(Int64(clamping: $0)) } ?? .null,
            heatSeconds.map { .integer(Int64(clamping: $0)) } ?? .null,
        ]
    }

    /// Whether the drive spent time slowed down by heat since `old`.
    func slowedDown(since old: DriveState?) -> Bool {
        guard let old, let count = old.heatSlowdowns, let seconds = old.heatSeconds else { return false }
        return (heatSlowdowns ?? 0) > count || (heatSeconds ?? 0) > seconds
    }

    /// What changed since `old`. A drive seen for the first time only reports the issues it has.
    func changes(since old: DriveState?) -> [DriveChange] {
        let known = old?.issues ?? []
        var changes = HealthIssue.allCases.compactMap { issue -> DriveChange? in
            if issues.contains(issue), !known.contains(issue) { return DriveChange(kind: .issue, detail: issue.rawValue) }
            if known.contains(issue), !issues.contains(issue) { return DriveChange(kind: .cleared, detail: issue.rawValue) }
            return nil
        }
        guard let old else { return changes }
        func rise(_ kind: HistoryEvent.Kind, _ value: KeyPath<DriveState, UInt64>) {
            // Compared as saved, where the largest values are cut off.
            let before = Int64(clamping: old[keyPath: value]), after = Int64(clamping: self[keyPath: value])
            if after > before { changes.append(DriveChange(kind: kind, before: "\(before)", after: "\(after)")) }
        }
        rise(.mediaErrors, \.mediaErrors)
        rise(.unsafeShutdowns, \.unsafeShutdowns)
        rise(.errorEntries, \.errorEntries)
        if let before = old.heatSlowdowns, let after = heatSlowdowns, after > before {
            changes.append(DriveChange(kind: .heat, before: "\(before)", after: "\(after)"))
        }
        if life < old.life { changes.append(DriveChange(kind: .life, before: "\(old.life)", after: "\(life)")) }
        if spare < old.spare { changes.append(DriveChange(kind: .spare, before: "\(old.spare)", after: "\(spare)")) }
        if firmware != old.firmware, !old.firmware.isEmpty {
            changes.append(DriveChange(kind: .firmware, before: old.firmware, after: firmware))
        }
        return changes
    }
}

extension HistoryStore {
    /// Compares a reading with the one before and saves what changed. Returns whether the drive has just
    /// slowed itself down because of heat.
    @discardableResult
    public func recordChanges(
        drive: String, health: HealthLog, controller: ControllerInfo?, temperatureLimit: Int?, at time: Date
    ) throws -> Bool {
        var old: DriveState?
        try database.query("""
            SELECT media_errors, unsafe_shutdowns, error_entries, life, spare, firmware, issues,
                   heat_slowdowns, heat_seconds
            FROM drive_states WHERE drive = ?
            """, [.text(drive)]) { old = DriveState(row: $0) }
        let new = DriveState(
            health: health, controller: controller, temperatureLimit: temperatureLimit, previous: old)
        guard new != old else { return false }
        let isSlow = try new.slowedDown(since: old) && wasReadJustBefore(time, drive: drive)
        try database.transaction {
            for change in new.changes(since: old) { try save(change, drive: drive, at: time) }
            try database.run(
                "INSERT OR REPLACE INTO drive_states VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                [.text(drive)] + new.values)
            if isSlow { try addSlowdown(drive: drive, at: time, isCertain: true) }
        }
        return isSlow
    }

    public func recordSlowEnclosure(_ message: String, drive: String, at time: Date) throws {
        try save(DriveChange(kind: .enclosure, detail: message), drive: drive, at: time)
    }

    /// An event that repeats within a day of its first time is counted rather than saved again, so a
    /// faulty drive can't fill the file.
    func save(_ change: DriveChange, drive: String, at time: Date) throws {
        var repeated: Int64?
        // Going back and forth between two firmware versions is worth seeing as it happened.
        let sameValues = change.kind == .firmware ? "AND before = ?5 AND after = ?6" : ""
        var match: [Database.Value] = [
            .text(drive), .text(change.kind.rawValue), .text(change.detail),
            .date(time.addingTimeInterval(-86_400)),
        ]
        if change.kind == .firmware { match += [.text(change.before), .text(change.after)] }
        try database.query("""
            SELECT id FROM events WHERE drive = ?1 AND kind = ?2 AND detail = ?3 AND started > ?4
            \(sameValues) ORDER BY id DESC LIMIT 1
            """, match) { repeated = $0.integer(0) }
        if let repeated {
            try database.run(
                "UPDATE events SET latest = ?, count = count + 1, after = ? WHERE id = ?",
                [.date(time), .text(change.after), .integer(repeated)])
        } else {
            try database.run("""
                INSERT INTO events (drive, kind, detail, before, after, started, latest, count)
                VALUES (?, ?, ?, ?, ?, ?, ?, 1)
                """, [
                    .text(drive), .text(change.kind.rawValue), .text(change.detail), .text(change.before),
                    .text(change.after), .date(time), .date(time),
                ])
        }
    }

    /// Newest first. `limit` below zero means all of them.
    public func events(drive: String, limit: Int = -1) throws -> [HistoryEvent] {
        var events: [HistoryEvent] = []
        try database.query("""
            SELECT id, kind, detail, before, after, started, latest, count FROM events
            WHERE drive = ?1 ORDER BY latest DESC, id DESC LIMIT ?2
            """, [.text(drive), .integer(Int64(limit))]) { row in
            guard let kind = HistoryEvent.Kind(rawValue: row.text(1)) else { return }
            events.append(HistoryEvent(
                id: row.integer(0), kind: kind, detail: row.text(2), before: row.text(3),
                after: row.text(4), started: row.date(5), latest: row.date(6), count: Int(row.integer(7))))
        }
        return events
    }
}

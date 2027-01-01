import Foundation

/// A minute in which a drive slowed down because of heat.
public struct HeatSlowdown: Equatable, Sendable {
    public let time: Date
    /// True when the drive counted it. False when the app worked it out from the speed.
    public let isCertain: Bool

    public init(time: Date, isCertain: Bool) {
        self.time = time
        self.isCertain = isCertain
    }

    /// Whether heat may explain a drop in speed. The drive must be near its warning temperature, have been
    /// busy, and have slowed to less than half while work was still waiting.
    public static func isLikely(from old: HistorySample, to new: HistorySample, warningTemperature: Int?) -> Bool {
        guard let warningTemperature, let before = old.rate, let after = new.rate,
              new.time.timeIntervalSince(old.time) < 180,
              max(old.temperatureCelsius, new.temperatureCelsius) >= warningTemperature - 5
        else { return false }
        let speed = before.bytesRead + before.bytesWritten
        return speed >= 200e6 && after.bytesRead + after.bytesWritten < speed / 2
            && after.readQueue + after.writeQueue >= 1
    }
}

extension HistoryStore {
    public func slowdowns(drive: String, since start: Date) throws -> [HeatSlowdown] {
        var found: [HeatSlowdown] = []
        try database.query(
            "SELECT time, certain FROM slowdowns WHERE drive = ? AND time >= ? ORDER BY time",
            [.text(drive), .date(start)]
        ) { found.append(HeatSlowdown(time: $0.date(0), isCertain: $0.integer(1) == 1)) }
        return found
    }

    public func recordLikelySlowdown(drive: String, at time: Date) throws {
        try save(DriveChange(kind: .likelyHeat), drive: drive, at: time)
        try addSlowdown(drive: drive, at: time, isCertain: false)
    }

    func addSlowdown(drive: String, at time: Date, isCertain: Bool) throws {
        try database.run("INSERT OR REPLACE INTO slowdowns VALUES (?, ?, ?)", [
            .text(drive), .date(time), .integer(isCertain ? 1 : 0),
        ])
    }

    /// Whether the app has been reading the drive, so that a change happened just now rather than while
    /// the app was closed.
    func wasReadJustBefore(_ time: Date, drive: String) throws -> Bool {
        try database.integer(
            "SELECT COUNT(*) FROM samples WHERE drive = ? AND time < ? AND time > ?",
            [.text(drive), .date(time), .date(time.addingTimeInterval(-300))]) > 0
    }

    public func recordDisconnect(_ change: DisconnectTracker.Change, at time: Date) throws {
        switch change {
        case .dropped(let drive, _, let duringSleep, _):
            try save(DriveChange(kind: .dropped, detail: duringSleep ? "asleep" : ""), drive: drive, at: time)
        case .removed(let drive):
            try save(DriveChange(kind: .removed), drive: drive, at: time)
        case .returned(let drive, let seconds, let lostPower):
            try save(
                DriveChange(kind: .returned, detail: lostPower ? "lostPower" : "", after: "\(Int(seconds))"),
                drive: drive, at: time)
        }
    }
}

import Foundation

/// Free space that one or more volumes draw on. APFS volumes in the same container share theirs.
public struct SpacePool: Equatable, Identifiable, Sendable {
    /// The permanent ID of the first volume.
    public let id: String
    public let names: [String]
    public let totalBytes: Int64
    public let freeBytes: Int64

    public init(id: String, names: [String], totalBytes: Int64, freeBytes: Int64) {
        self.id = id
        self.names = names
        self.totalBytes = totalBytes
        self.freeBytes = freeBytes
    }

    public var name: String { names.formatted() }
    public var freePercent: Double { totalBytes > 0 ? Double(freeBytes) / Double(totalBytes) * 100 : 100 }

    /// Leaves out volumes that nothing can be added to, and those too small to matter.
    public static func pools(of volumes: [Volume]) -> [SpacePool] {
        let usable = volumes.filter { $0.uuid != nil && !$0.isReadOnly && $0.totalBytes >= 1_000_000_000 }
        return Dictionary(grouping: usable) { $0.container ?? $0.id }.values
            .compactMap { group -> SpacePool? in
                let group = group.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
                guard let first = group.first, let id = first.uuid else { return nil }
                return SpacePool(
                    id: id, names: group.map(\.name), totalBytes: first.totalBytes, freeBytes: first.freeBytes)
            }
            .sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }
}

/// Decides when low space is news: once below the limit, and again below half of it.
public struct SpaceWatch: Equatable, Sendable {
    /// This many percentage points must come free before the same warning can repeat.
    static let margin = 2.0

    /// The stage announced for each volume, by drive.
    public private(set) var announced: [String: [String: Int]]

    public init(announced: [String: [String: Int]] = [:]) { self.announced = announced }

    /// Returns a warning for each pool that got worse. `limit` is a percentage, and 0 turns this off.
    public mutating func update(drive: String, pools: [SpacePool], limit: Int) -> [String] {
        guard limit > 0 else { return [] }
        return pools.compactMap { pool in
            let known = announced[drive]?[pool.id] ?? 0
            // The limits of stages 1 and 2.
            let limits = [Double(limit), Double(limit) / 2]
            let stage = limits.filter { pool.freePercent < $0 }.count
            let cooled = limits.prefix(known).filter { pool.freePercent < $0 + Self.margin }.count
            let new = max(stage, cooled)
            if new != known { announced[drive, default: [:]][pool.id] = new == 0 ? nil : new }
            guard stage > known else { return nil }
            let percent = limits[stage - 1].formatted(.number.precision(.fractionLength(0...1)))
            return "\(pool.name) has less than \(percent)% of its space free."
        }
    }
}

/// How much space was free at one moment.
public struct SpacePoint: Equatable, Sendable {
    public let time: Date
    public let freeBytes: Double

    public init(time: Date, freeBytes: Double) {
        self.time = time
        self.freeBytes = freeBytes
    }
}

public enum SpaceForecast {
    /// Less history than this says too little about how the space is used.
    static let minimumDays = 14.0

    /// Days until the space runs out at the recent pace. Nil when it isn't clearly shrinking, or would
    /// last more than a year.
    public static func daysLeft(_ points: [SpacePoint], totalBytes: Int64) -> Double? {
        guard let first = points.first, let last = points.last, totalBytes > 0 else { return nil }
        let span = last.time.timeIntervalSince(first.time) / 86_400
        guard span >= minimumDays else { return nil }
        // The slope of the straight line that fits all of the points best.
        let days = points.map { $0.time.timeIntervalSince(first.time) / 86_400 }
        let count = Double(points.count)
        let middleDay = days.reduce(0, +) / count
        let middleFree = points.reduce(0) { $0 + $1.freeBytes } / count
        var together = 0.0, spread = 0.0
        for (day, point) in zip(days, points) {
            together += (day - middleDay) * (point.freeBytes - middleFree)
            spread += (day - middleDay) * (day - middleDay)
        }
        guard spread > 0 else { return nil }
        let perDay = -together / spread
        // Losing under 1% of the volume is within everyday ups and downs.
        guard perDay * span >= Double(totalBytes) / 100 else { return nil }
        let left = last.freeBytes / perDay
        return left <= 365 ? left : nil
    }
}

extension HistoryStore {
    /// Saves the space of each volume once an hour. The last reading of the hour stands.
    public func addSpace(_ volumes: [Volume], drive: String, at time: Date) throws {
        let hour = Int64(time.timeIntervalSince1970) / HistorySchema.hour * HistorySchema.hour
        for volume in volumes {
            guard let uuid = volume.uuid, !volume.isReadOnly else { continue }
            try database.run("INSERT OR REPLACE INTO free_space VALUES (?, ?, ?, ?, ?)", [
                .text(drive), .text(uuid), .integer(hour), .integer(volume.freeBytes), .integer(volume.totalBytes),
            ])
        }
    }

    /// Averaged over stretches of `bucket` seconds, oldest first.
    public func space(drive: String, volume: String, since start: Date, bucket: Int) throws -> [SpacePoint] {
        var points: [SpacePoint] = []
        try database.query("""
            SELECT time / ?1 * ?1, AVG(free) FROM free_space
            WHERE drive = ?2 AND volume = ?3 AND time >= ?4 GROUP BY 1 ORDER BY 1
            """, [.integer(Int64(bucket)), .text(drive), .text(volume), .date(start)]) {
            points.append(SpacePoint(time: $0.date(0), freeBytes: $0.real(1)))
        }
        return points
    }

    public func recordLowSpace(_ message: String, drive: String, at time: Date) throws {
        try save(DriveChange(kind: .space, detail: message), drive: drive, at: time)
    }
}

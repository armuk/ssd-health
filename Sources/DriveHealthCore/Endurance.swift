import Foundation

/// How much has been written on one day.
public struct DailyWrites: Equatable, Sendable {
    /// The start of the day.
    public let day: Date
    public let bytes: Double

    public init(day: Date, bytes: Double) {
        self.day = day
        self.bytes = bytes
    }

    /// Turns the lowest and highest total of each recorded day into the amount written that day.
    ///
    /// Writes between two readings count towards the later day, but only when the days are next to
    /// each other. After a longer gap there is no telling which day they belong to.
    static func from(
        _ days: [(time: Date, lowest: Double, highest: Double)], calendar: Calendar = .current
    ) -> [DailyWrites] {
        var result: [DailyWrites] = []
        var previous: (day: Date, highest: Double)?
        for entry in days {
            let day = calendar.startOfDay(for: entry.time)
            var start = entry.lowest
            if let previous, calendar.date(byAdding: .day, value: 1, to: previous.day) == day {
                start = previous.highest
            }
            result.append(DailyWrites(day: day, bytes: max(0, entry.highest - start)))
            previous = (day, entry.highest)
        }
        return result
    }
}

/// The average amount written over a stretch of recorded history.
public struct WritePace: Equatable, Sendable {
    public let days: Double
    public let bytesPerDay: Double

    public init(days: Double, bytesPerDay: Double) {
        self.days = days
        self.bytesPerDay = bytesPerDay
    }
}

/// How much of a drive's rated writes are used, and how long the rest should last.
public struct Endurance: Equatable, Sendable {
    /// Less history than this says too little about how the drive is normally used.
    public static let minimumDays = 7.0

    public let writtenBytes: Double
    public let ratedBytes: Double
    /// False when the rating is worked out from the drive's own wear reading.
    public let isPublishedRating: Bool
    public let pace: WritePace?

    /// Nil when there is no way to tell how much the drive can take.
    public init?(model: String, health: HealthLog, pace: WritePace?) {
        if let published = Self.publishedRating(of: model) {
            ratedBytes = published
            isPublishedRating = true
        } else if health.percentageUsed >= 5 {
            // Wear is a whole percentage, so below 5% the rounding would swamp the result.
            ratedBytes = health.bytesWritten / (Double(health.percentageUsed) / 100)
            isPublishedRating = false
        } else {
            return nil
        }
        writtenBytes = health.bytesWritten
        self.pace = pace
    }

    public var usedFraction: Double { writtenBytes / ratedBytes }

    /// Nil until there is enough history, or when nothing is being written.
    public var daysLeft: Double? {
        guard let pace, pace.days >= Self.minimumDays, pace.bytesPerDay > 0 else { return nil }
        return max(0, ratedBytes - writtenBytes) / pace.bytesPerDay
    }

    /// From SANDISK's product page for the Optimus GX 7100.
    private static func publishedRating(of model: String) -> Double? {
        let terabytes: [String: Double] = [
            "Sandisk Optimus GX 7100 500GB": 300, "Sandisk Optimus GX 7100 1TB": 600,
            "Sandisk Optimus GX 7100 2TB": 1200, "Sandisk Optimus GX 7100 4TB": 2400,
        ]
        return terabytes[model].map { $0 * 1e12 }
    }
}

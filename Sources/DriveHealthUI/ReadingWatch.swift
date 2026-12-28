import DriveHealthCore
import Foundation

/// Notices when a drive stops giving readings. Time spent asleep doesn't count.
struct ReadingWatch {
    static let limit = Duration.seconds(600)

    private var lastRead: SuspendingClock.Instant
    /// Only drives that have given a reading, because some never can.
    private var lastHealth: [DriveSnapshot.ID: (model: String, time: SuspendingClock.Instant)] = [:]

    init(now: SuspendingClock.Instant) { lastRead = now }

    /// Call after every reading of the drives that worked. Drives that were unplugged drop out.
    mutating func read(_ drives: [DriveSnapshot], at now: SuspendingClock.Instant) {
        lastRead = now
        let previous = lastHealth
        lastHealth = [:]
        for drive in drives {
            if drive.health != nil {
                lastHealth[drive.id] = (drive.model, now)
            } else if let known = previous[drive.id] {
                lastHealth[drive.id] = known
            }
        }
    }

    /// What to tell the person, or nil while all is well.
    func problem(at now: SuspendingClock.Instant) -> String? {
        if now - lastRead >= Self.limit { return "Drives haven't been read for over 10 minutes" }
        let silent = lastHealth.values.filter { now - $0.time >= Self.limit }.map(\.model).sorted()
        return silent.first.map { "\($0) hasn't given a reading for over 10 minutes" }
    }
}

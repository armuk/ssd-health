import Foundation

/// Notices when an external drive goes away and comes back, and whether it was ejected first.
public struct DisconnectTracker: Sendable {
    public enum Change: Equatable, Sendable {
        /// Went away while its volumes were in use.
        case dropped(drive: String, model: String, duringSleep: Bool, isBack: Bool)
        /// Went away after its volumes were ejected, or without any.
        case removed(drive: String)
        /// Came back after it dropped out.
        case returned(drive: String, seconds: TimeInterval, lostPower: Bool)
    }

    /// A drive that dropped out and hasn't come back.
    public struct Missing: Hashable, Sendable {
        public let model: String
        public let since: Date
        let duringSleep: Bool
        let unsafeShutdowns: UInt64?
        var isReported = false
    }

    private struct Known {
        let key: String
        let model: String
        var mounted: Set<String> = []
        /// Volumes that vanished without being ejected. macOS can remove them just before the drive.
        var lost: [String: Date] = [:]
        var unsafeShutdowns: UInt64?
    }

    /// How long drives get to come back after the Mac wakes.
    static let settlingTime: TimeInterval = 60

    /// By permanent ID.
    public private(set) var missing: [String: Missing] = [:]
    private var known: [UInt64: Known] = [:]
    /// Volumes that macOS said it was about to unmount, by path.
    private var ejected: [String: Date] = [:]
    private var isAsleep = false
    private var wokeAt: Date?

    public init() {}

    /// macOS announces an eject beforehand, but can't do so when a drive is simply cut off.
    public mutating func willUnmount(_ path: String, at time: Date) { ejected[path] = time }

    public mutating func willSleep() { isAsleep = true }

    public mutating func didWake(at time: Date) {
        isAsleep = false
        wokeAt = time
    }

    /// Call after every reading of the drives that worked.
    public mutating func update(_ drives: [DriveSnapshot], at time: Date) -> [Change] {
        remember(drives, at: time)
        let isSettling = isAsleep || wokeAt.map { time.timeIntervalSince($0) < Self.settlingTime } == true
        var changes: [Change] = []

        let present = Set(drives.map(\.id))
        for (id, drive) in known where !present.contains(id) {
            known[id] = nil
            if drive.lost.isEmpty, drive.mounted.allSatisfy({ ejected[$0] != nil }) {
                changes.append(.removed(drive: drive.key))
            } else {
                missing[drive.key] = Missing(
                    model: drive.model, since: time, duringSleep: isSettling,
                    unsafeShutdowns: drive.unsafeShutdowns)
            }
        }

        let back = Dictionary(known.values.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        for (key, drive) in missing.sorted(by: { $0.key < $1.key }) {
            let returned = back[key]
            if !drive.isReported, returned != nil || !isSettling {
                changes.append(.dropped(
                    drive: key, model: drive.model, duringSleep: drive.duringSleep, isBack: returned != nil))
                missing[key]?.isReported = true
            }
            if let returned {
                var lostPower = false
                if let before = drive.unsafeShutdowns, let now = returned.unsafeShutdowns { lostPower = now > before }
                changes.append(.returned(
                    drive: key, seconds: time.timeIntervalSince(drive.since), lostPower: lostPower))
                missing[key] = nil
            }
        }
        return changes
    }

    private mutating func remember(_ drives: [DriveSnapshot], at time: Date) {
        let paths = Set(drives.flatMap(\.volumes).map(\.path))
        // An eject can be refused, and a volume can be mounted again.
        ejected = ejected.filter { time.timeIntervalSince($0.value) < (paths.contains($0.key) ? 30 : 600) }

        for drive in drives where drive.isExternal {
            // A drive that can't be read for a moment is still the same drive.
            guard let key = drive.permanentID ?? known[drive.id]?.key else { continue }
            var entry = known[drive.id] ?? Known(key: key, model: drive.model)
            let mounted = Set(drive.volumes.map(\.path))
            for path in entry.mounted.subtracting(mounted) where ejected[path] == nil { entry.lost[path] = time }
            entry.lost = entry.lost.filter { !mounted.contains($0.key) && time.timeIntervalSince($0.value) < 60 }
            entry.mounted = mounted
            if let health = drive.health { entry.unsafeShutdowns = health.unsafeShutdowns }
            known[drive.id] = entry
        }
    }
}

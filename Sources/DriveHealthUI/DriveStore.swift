import AppKit
import DriveHealthCore
import Foundation
import Observation

struct ActivityPoint: Equatable, Sendable {
    let time: Date
    let rate: IORate
}

@MainActor @Observable
public final class DriveStore {
    static let activityWindow: TimeInterval = 5 * 60

    public private(set) var drives: [DriveSnapshot] = []
    public private(set) var problem: String?
    public private(set) var lastUpdated: Date?
    /// Why history isn't being saved, if it isn't.
    private(set) var historyProblem: String?
    /// Set when the history had to be shortened to stay within its size limit.
    private(set) var historyNotice: String?
    /// Set when drives have stopped giving readings.
    public private(set) var watchProblem: String?
    /// Goes up when events may have changed.
    private(set) var historyVersion = 0
    /// The last few minutes of activity, by drive id. Only recorded while a window is open.
    private(set) var activity: [DriveSnapshot.ID: [ActivityPoint]] = [:]

    /// How long each drive should last, by drive id.
    private(set) var endurance: [DriveSnapshot.ID: Endurance] = [:]
    /// The enclosure of each Thunderbolt drive, by drive id.
    private(set) var enclosures: [DriveSnapshot.ID: EnclosureStatus] = [:]

    /// Drives that dropped out and haven't come back.
    public private(set) var missing: [DisconnectTracker.Missing] = []
    /// Days until a volume is full at the recent pace, by its permanent ID.
    private(set) var spaceForecasts: [String: Double] = [:]

    let firmware = FirmwareChecker()
    public let updates = UpdateChecker()

    @ObservationIgnored private var history: HistoryStore?
    @ObservationIgnored private var historyMeter = RateMeter()
    @ObservationIgnored private var liveMeter = RateMeter()
    @ObservationIgnored private var background: Task<Void, Never>?
    @ObservationIgnored private var onlineChecks: Task<Void, Never>?
    @ObservationIgnored private var housekeeping: Task<Void, Never>?
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var readingWatch = ReadingWatch(now: .now)
    @ObservationIgnored private var slowEnclosures: Set<DriveSnapshot.ID> = []
    @ObservationIgnored private var disconnects = DisconnectTracker()
    @ObservationIgnored private var arrivals: DriveArrivals?
    @ObservationIgnored private var lastSamples: [DriveSnapshot.ID: HistorySample] = [:]
    @ObservationIgnored private var refreshing: Task<Void, Never>?
    @ObservationIgnored private let alerts = AlertCenter()

    public init() {}

    /// Records history and checks for problems every minute, for as long as the app runs.
    public func start() {
        guard background == nil else { return }
        do {
            history = try HistoryStore.standard()
        } catch {
            historyProblem = "History can't be saved: \(error.localizedDescription)"
        }
        alerts.requestPermission()
        watchForDisconnects()
        // Stops macOS from slowing the timer down when no window is open.
        let token = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep, reason: "Recording drive health")
        background = Task {
            defer { ProcessInfo.processInfo.endActivity(token) }
            while !Task.isCancelled {
                await refresh()
                await record()
                await updateEndurance()
                await updateEnclosures()
                await updateSpace()
                try? await Task.sleep(for: .seconds(60))
            }
        }
        housekeeping = Task {
            // Leaves the first few minutes after launch alone.
            try? await Task.sleep(for: .seconds(180))
            while !Task.isCancelled {
                await tidyHistory()
                try? await Task.sleep(for: .seconds(24 * 3600))
            }
        }
        // Kept apart, so that it still notices when a reading never comes back.
        watchdog = Task {
            while !Task.isCancelled {
                watchProblem = readingWatch.problem(at: .now)
                try? await Task.sleep(for: .seconds(30))
            }
        }
        // Kept apart, so that a slow server can't hold up history or alerts.
        onlineChecks = Task {
            await refresh()
            while !Task.isCancelled {
                await checkOnline()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    /// Lets the app notice a drive that drops out at once, and tell that apart from an eject.
    private func watchForDisconnects() {
        arrivals = DriveArrivals { [weak self] in
            MainActor.assumeIsolated { self?.drivesChanged() }
        }
        let center = NSWorkspace.shared.notificationCenter
        func on(_ name: Notification.Name, _ body: @escaping @MainActor (DriveStore, String?) -> Void) {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notice in
                let path = (notice.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL)?.path
                MainActor.assumeIsolated {
                    if let self { body(self, path) }
                }
            }
        }
        on(NSWorkspace.willUnmountNotification) { store, path in
            if let path { store.disconnects.willUnmount(path, at: .now) }
        }
        on(NSWorkspace.didUnmountNotification) { store, _ in store.drivesChanged() }
        on(NSWorkspace.didMountNotification) { store, _ in store.drivesChanged() }
        on(NSWorkspace.willSleepNotification) { store, _ in store.disconnects.willSleep() }
        on(NSWorkspace.didWakeNotification) { store, _ in store.disconnects.didWake(at: .now) }
    }

    private func drivesChanged() {
        Task {
            // A reading that is already under way may have started before the change.
            if refreshing != nil { await refresh() }
            await refresh()
            // A drive that was just attached may need a moment before it answers.
            if drives.contains(where: { $0.isExternal && $0.health == nil }) {
                try? await Task.sleep(for: .seconds(3))
                await refresh()
            }
        }
    }

    private func checkDisconnects(at time: Date) async {
        let changes = disconnects.update(drives, at: time)
        let gone = disconnects.missing.values.sorted { ($0.since, $0.model) < ($1.since, $1.model) }
        if gone != missing { missing = gone }
        guard !changes.isEmpty else { return }
        for change in changes {
            alerts.announce(change, at: time)
            try? await history?.recordDisconnect(change, at: time)
        }
        historyVersion += 1
    }

    private func checkOnline() async {
        await firmware.checkIfDue(for: drives)
        for drive in drives {
            if let version = firmware.status(of: drive)?.availableUpdate {
                alerts.announceFirmware(version, for: drive)
            }
        }
        await updates.checkIfDue()
        if let version = updates.available { alerts.announceUpdate(version) }
    }

    /// Reads every drive. Calls that overlap share one reading.
    public func refresh() async {
        if let refreshing { return await refreshing.value }
        let task = Task { await readDrives() }
        refreshing = task
        await task.value
        refreshing = nil
    }

    private func readDrives() async {
        // Reading talks to the drives and can take a moment, so it stays off the main thread.
        let result = await Task.detached { Result { try DriveSnapshot.readAll() } }.value
        switch result {
        case .success(let drives):
            let changed = self.drives.map(\.id) != drives.map(\.id)
            self.drives = drives
            // Don't leave a newly attached drive waiting for the next minute.
            if changed, lastUpdated != nil {
                Task {
                    await updateEndurance()
                    await updateEnclosures()
                }
            }
            problem = nil
            lastUpdated = .now
            readingWatch.read(drives, at: .now)
            watchProblem = readingWatch.problem(at: .now)
            alerts.check(drives)
            await checkDisconnects(at: .now)
        case .failure(let error):
            problem = "The drives could not be read: \(error.localizedDescription)"
        }
    }

    /// Keeps the figures on screen fresh until the task is cancelled.
    func watch() async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                while !Task.isCancelled {
                    await self.refresh()
                    try? await Task.sleep(for: .seconds(10))
                }
            }
            group.addTask {
                while !Task.isCancelled {
                    await self.sampleActivity()
                    try? await Task.sleep(for: .seconds(2))
                }
            }
        }
    }

    func points(for drive: DriveSnapshot, range: HistoryRange) async -> [HistoryPoint] {
        guard let history, let key = drive.permanentID else { return [] }
        do {
            return try await history.points(
                drive: key, since: .now - range.duration, bucket: range.bucket)
        } catch {
            historyProblem = "History can't be read: \(error.localizedDescription)"
            return []
        }
    }

    /// The free space of each group of volumes on a drive.
    func space(for drive: DriveSnapshot, range: HistoryRange) async -> [SpaceHistory] {
        guard let history, let key = drive.permanentID else { return [] }
        var result: [SpaceHistory] = []
        for pool in SpacePool.pools(of: drive.volumes) {
            let points = (try? await history.space(
                drive: key, volume: pool.id, since: .now - range.duration, bucket: range.bucket)) ?? []
            if !points.isEmpty { result.append(SpaceHistory(pool: pool, points: points)) }
        }
        return result
    }

    func slowdowns(for drive: DriveSnapshot, range: HistoryRange) async -> [HeatSlowdown] {
        guard let history, let key = drive.permanentID else { return [] }
        return (try? await history.slowdowns(drive: key, since: .now - range.duration)) ?? []
    }

    func writes(for drive: DriveSnapshot, range: HistoryRange) async -> [DailyWrites] {
        guard let history, let key = drive.permanentID else { return [] }
        // Start at midnight, so that the first day is whole.
        let start = Calendar.current.startOfDay(for: .now - range.duration)
        return (try? await history.dailyWrites(drive: key, since: start)) ?? []
    }

    func csv(for drive: DriveSnapshot, _ export: HistoryExport) async throws -> String? {
        guard let history, let key = drive.permanentID else { return nil }
        return try await history.csv(drive: key, export)
    }

    /// The newest events of a drive.
    func events(for drive: DriveSnapshot) async -> [HistoryEvent] {
        guard let history, let key = drive.permanentID else { return [] }
        return (try? await history.events(drive: key, limit: 200)) ?? []
    }

    func historyInfo() async -> HistoryInfo? { try? await history?.info() }

    /// Deletes the history of one drive by its permanent ID, or of all drives.
    func deleteHistory(of drive: String?) async throws {
        try await history?.delete(drive: drive)
        alerts.forget(drive)
        historyVersion += 1
        await updateEndurance()
    }

    private func tidyHistory() async {
        guard let history else { return }
        let limits = HistoryLimits()
        do {
            let days = try await history.housekeep(limits: limits)
            historyNotice = days < limits.readingDays
                ? "The history file reached its size limit, so every reading is kept for \(days) days for now."
                : nil
        } catch {
            historyNotice = "Old history could not be summarised: \(error.localizedDescription)"
        }
    }

    private func updateEndurance() async {
        var result: [DriveSnapshot.ID: Endurance] = [:]
        for drive in drives {
            guard let health = drive.health, let controller = drive.controller else { continue }
            var pace: WritePace?
            if let history, let key = drive.permanentID {
                pace = try? await history.writePace(drive: key, since: .now - HistoryRange.month.duration)
            }
            result[drive.id] = Endurance(model: controller.model, health: health, pace: pace)
        }
        endurance = result
    }

    private func updateSpace() async {
        guard let history, problem == nil else { return }
        var forecasts: [String: Double] = [:]
        for drive in drives {
            guard let key = drive.permanentID else { continue }
            try? await history.addSpace(drive.volumes, drive: key, at: .now)
            let pools = SpacePool.pools(of: drive.volumes)
            for warning in alerts.checkSpace(pools, of: drive, key: key) {
                try? await history.recordLowSpace(warning, drive: key, at: .now)
                historyVersion += 1
            }
            for pool in pools {
                let points = (try? await history.space(
                    drive: key, volume: pool.id, since: .now - HistoryRange.month.duration, bucket: 3600)) ?? []
                forecasts[pool.id] = SpaceForecast.daysLeft(points, totalBytes: pool.totalBytes)
            }
        }
        spaceForecasts = forecasts
    }

    private func updateEnclosures() async {
        guard drives.contains(where: { $0.isExternal && $0.thunderboltBus != nil }) else {
            enclosures = [:]
            return
        }
        // Without an answer, the last known speeds stand.
        guard let links = await Task.detached(operation: { EnclosureLink.readAll() }).value else { return }
        let memory = FastestLinks(defaults: .standard)
        enclosures = drives.reduce(into: [:]) { result, drive in
            guard drive.isExternal, let link = drive.thunderboltBus.flatMap({ links[$0] }) else { return }
            result[drive.id] = memory.status(of: link)
        }
        for drive in drives {
            alerts.checkEnclosure(enclosures[drive.id], of: drive)
            await recordEnclosure(of: drive)
        }
    }

    /// Saves a slow connection once, until it recovers or the drive is reconnected.
    private func recordEnclosure(of drive: DriveSnapshot) async {
        guard let status = enclosures[drive.id], status.isSlow else {
            slowEnclosures.remove(drive.id)
            return
        }
        guard let history, let key = drive.permanentID, slowEnclosures.insert(drive.id).inserted else { return }
        try? await history.recordSlowEnclosure(status.warning, drive: key, at: .now)
        historyVersion += 1
    }

    private func sampleActivity() async {
        let counters = await Task.detached { (try? Drive.allCounters()) ?? [:] }.value
        let now = Date.now
        // Drives that were unplugged drop out.
        activity = counters.reduce(into: [:]) { result, entry in
            var points = (activity[entry.key] ?? []).filter {
                now.timeIntervalSince($0.time) <= Self.activityWindow
            }
            if let rate = liveMeter.rate(drive: entry.key, counters: entry.value, at: now) {
                points.append(ActivityPoint(time: now, rate: rate))
            }
            result[entry.key] = points
        }
    }

    private func record() async {
        guard let history, let time = lastUpdated, problem == nil else { return }
        for drive in drives {
            let rate = drive.counters.flatMap {
                historyMeter.rate(drive: drive.id, counters: $0, at: time)
            }
            guard let health = drive.health, let key = drive.permanentID else { continue }
            do {
                let sample = HistorySample(time: time, health: health, rate: rate)
                try await history.add(sample, drive: key)
                let isSlow = try await history.recordChanges(
                    drive: key, health: health, controller: drive.controller,
                    temperatureLimit: alerts.temperatureLimit, at: time)
                if isSlow {
                    alerts.announceSlowdown(of: drive, at: time)
                } else if let last = lastSamples[drive.id], HeatSlowdown.isLikely(
                    from: last, to: sample, warningTemperature: drive.controller?.warningTemperatureCelsius) {
                    try await history.recordLikelySlowdown(drive: key, at: time)
                }
                lastSamples[drive.id] = sample
                historyProblem = nil
            } catch {
                historyProblem = "History can't be saved: \(error.localizedDescription)"
            }
        }
        historyVersion += 1
    }
}

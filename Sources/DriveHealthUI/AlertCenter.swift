import DriveHealthCore
import Foundation
import UserNotifications

public enum AlertSettings {
    public static let enabledKey = "alertsEnabled"
    /// In Celsius. 0 means the drive's own limit.
    public static let temperatureLimitKey = "alertTemperatureLimit"
    /// Warn below this percentage of free space. 0 means never.
    public static let spaceLimitKey = "alertFreeSpaceLimit"
    static let announcedSpaceKey = "announcedLowSpace"
    static let announcedKey = "announcedIssues"
    static let announcedFirmwareKey = "announcedFirmware"
    static let announcedUpdateKey = "announcedUpdate"
}

/// Sends a notification when a drive develops a new problem.
@MainActor
final class AlertCenter: NSObject, UNUserNotificationCenterDelegate {
    private let defaults: UserDefaults
    private var tracker: AlertTracker
    private var slowEnclosures: Set<UInt64> = []
    private var space: SpaceWatch
    /// When each drive was last reported, so that a loose cable or a hot day doesn't flood the screen.
    private var lastDisconnect: [String: Date] = [:]
    private var lastSlowdown: [DriveSnapshot.ID: Date] = [:]

    /// Notifications need an app bundle, which `swift run` and the tests don't have.
    private let center = Bundle.main.bundleURL.pathExtension == "app"
        ? UNUserNotificationCenter.current() : nil

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [AlertSettings.enabledKey: true, AlertSettings.spaceLimitKey: 10])
        space = SpaceWatch(
            announced: defaults.dictionary(forKey: AlertSettings.announcedSpaceKey) as? [String: [String: Int]] ?? [:])
        let saved = defaults.dictionary(forKey: AlertSettings.announcedKey) as? [String: [String]] ?? [:]
        tracker = AlertTracker(
            announced: saved.mapValues { Set($0.compactMap(HealthIssue.init(rawValue:))) })
        super.init()
        center?.delegate = self
    }

    /// The limit chosen in Settings. Nil means the drive's own.
    var temperatureLimit: Int? {
        let limit = defaults.integer(forKey: AlertSettings.temperatureLimitKey)
        return limit > 0 ? limit : nil
    }

    /// Removes what was saved about a drive by its permanent ID, or about all drives.
    func forget(_ drive: String?) {
        tracker = AlertTracker(announced: drive.map { key in tracker.announced.filter { $0.key != key } } ?? [:])
        space = SpaceWatch(announced: drive.map { key in space.announced.filter { $0.key != key } } ?? [:])
        for key in [AlertSettings.announcedKey, AlertSettings.announcedSpaceKey, AlertSettings.announcedFirmwareKey] {
            let saved = defaults.dictionary(forKey: key) ?? [:]
            defaults.set(drive.map { name in saved.filter { $0.key != name } } ?? [:], forKey: key)
        }
    }

    func requestPermission() {
        center?.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func check(_ drives: [DriveSnapshot]) {
        // While alerts are off nothing is marked as announced, so turning them on reports it.
        guard defaults.bool(forKey: AlertSettings.enabledKey) else { return }
        let before = tracker
        for drive in drives {
            guard let health = drive.health, let key = drive.permanentID else { continue }
            let new = tracker.update(
                drive: key, health: health, controller: drive.controller,
                temperatureLimit: temperatureLimit)
            for issue in new { send(issue, for: drive, health: health) }
        }
        if tracker != before {
            defaults.set(
                tracker.announced.mapValues { $0.map(\.rawValue) }, forKey: AlertSettings.announcedKey)
        }
    }

    /// Announces each firmware version once per drive.
    func announceFirmware(_ version: String, for drive: DriveSnapshot) {
        guard defaults.bool(forKey: AlertSettings.enabledKey), let key = drive.permanentID else { return }
        var announced = defaults.dictionary(forKey: AlertSettings.announcedFirmwareKey) ?? [:]
        guard announced[key] as? String != version else { return }
        announced[key] = version
        defaults.set(announced, forKey: AlertSettings.announcedFirmwareKey)
        send("Firmware update available: \(version)", for: drive)
    }

    /// Announces each new version of the app once.
    func announceUpdate(_ version: AppVersion) {
        guard defaults.bool(forKey: AlertSettings.enabledKey),
              defaults.string(forKey: AlertSettings.announcedUpdateKey) != version.description
        else { return }
        defaults.set(version.description, forKey: AlertSettings.announcedUpdateKey)
        send("Version \(version) is available. Open it from the menu bar.", title: "SSD Health")
    }

    /// Announces a slow link once, until the link recovers or the drive is reconnected.
    func checkEnclosure(_ status: EnclosureStatus?, of drive: DriveSnapshot) {
        guard defaults.bool(forKey: AlertSettings.enabledKey), let status, status.isSlow else {
            slowEnclosures.remove(drive.id)
            return
        }
        if slowEnclosures.insert(drive.id).inserted { send(status.warning, for: drive) }
    }

    /// Returns the warnings that are new, which belong in the history whether or not alerts are on.
    func checkSpace(_ pools: [SpacePool], of drive: DriveSnapshot, key: String) -> [String] {
        let before = space
        let warnings = space.update(
            drive: key, pools: pools, limit: defaults.integer(forKey: AlertSettings.spaceLimitKey))
        if space != before { defaults.set(space.announced, forKey: AlertSettings.announcedSpaceKey) }
        if defaults.bool(forKey: AlertSettings.enabledKey) { warnings.forEach { send($0, for: drive) } }
        return warnings
    }

    /// Reports a drive that dropped out, at most once an hour. Nobody needs telling about one that was
    /// ejected, or that came straight back when the Mac woke.
    func announce(_ change: DisconnectTracker.Change, at time: Date) {
        guard defaults.bool(forKey: AlertSettings.enabledKey),
              case .dropped(let key, let model, let duringSleep, let isBack) = change, !(duringSleep && isBack)
        else { return }
        if let last = lastDisconnect[key], time.timeIntervalSince(last) < 3600 { return }
        lastDisconnect[key] = time
        send(isBack
            ? "The drive disconnected for a moment without being ejected. Check its cable."
            : duringSleep
                ? "The drive disconnected while the Mac slept and hasn't come back."
                : "The drive disconnected without being ejected. Check its cable and power.", title: model)
    }

    /// At most once a day.
    func announceSlowdown(of drive: DriveSnapshot, at time: Date) {
        guard defaults.bool(forKey: AlertSettings.enabledKey) else { return }
        if let last = lastSlowdown[drive.id], time.timeIntervalSince(last) < 86_400 { return }
        lastSlowdown[drive.id] = time
        send("The drive slowed itself down because of heat.", for: drive)
    }

    private func send(_ issue: HealthIssue, for drive: DriveSnapshot, health: HealthLog) {
        var text = issue.message
        if issue == .hot {
            let unit = defaults.string(forKey: TemperatureUnit.key)
                .flatMap(TemperatureUnit.init(rawValue:)) ?? .celsius
            text += " It is at \(unit.format(health.temperatureCelsius))."
        }
        send(text, for: drive)
    }

    private func send(_ text: String, for drive: DriveSnapshot) { send(text, title: drive.model) }

    private func send(_ text: String, title: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = text
        content.sound = .default
        center?.add(UNNotificationRequest(
            identifier: UUID().uuidString, content: content, trigger: nil))
    }

    /// Shows alerts even while the app is in front.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}

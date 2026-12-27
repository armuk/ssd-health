import DriveHealthCore
import Foundation
import Observation

/// Looks for a newer version of the app once a day. It never downloads or installs anything.
@MainActor @Observable
public final class UpdateChecker {
    public static let enabledKey = "checksAppUpdates"
    private static let interval: TimeInterval = 24 * 3600
    private static let retryInterval: TimeInterval = 3600

    /// A newer version than this one, if there is one.
    public private(set) var available: AppVersion?
    /// How the last check went, for people.
    public private(set) var result: String?
    public private(set) var isChecking = false
    @ObservationIgnored private var lastAttempt: Date?
    @ObservationIgnored private var failed = false
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let current: AppVersion?
    @ObservationIgnored private let latest: @Sendable () async throws -> AppVersion?

    init(
        defaults: UserDefaults = .standard,
        // Missing under `swift run` and in tests, which have no app bundle.
        current: AppVersion? = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)
            .flatMap(AppVersion.init),
        latest: @escaping @Sendable () async throws -> AppVersion? = { try await AppRelease.latestVersion() }
    ) {
        self.defaults = defaults
        self.current = current
        self.latest = latest
        defaults.register(defaults: [Self.enabledKey: true])
    }

    func checkIfDue() async {
        guard defaults.bool(forKey: Self.enabledKey), current != nil else { return }
        let wait = failed ? Self.retryInterval : Self.interval
        if let lastAttempt, Date.now.timeIntervalSince(lastAttempt) < wait { return }
        await check()
    }

    public func check() async {
        guard !isChecking else { return }
        guard let current else {
            result = "This copy has no version number to compare."
            return
        }
        isChecking = true
        defer { isChecking = false }
        lastAttempt = .now
        do {
            let newest = try await latest()
            failed = false
            available = newest.flatMap { $0 > current ? $0 : nil }
            result = if let available {
                "Version \(available) is available. You have \(current)."
            } else if newest == nil {
                "No releases have been published yet."
            } else {
                "Version \(current) is up to date."
            }
        } catch {
            failed = true
            result = "Updates could not be checked: \(error.localizedDescription)"
        }
    }
}

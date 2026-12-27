import DriveHealthCore
import Foundation
import Observation

/// Looks up the newest firmware once a day. It never downloads or installs firmware.
@MainActor @Observable
public final class FirmwareChecker {
    public static let enabledKey = "checksFirmware"
    private static let interval: TimeInterval = 24 * 3600
    private static let retryInterval: TimeInterval = 3600

    private(set) var catalog: FirmwareCatalog?
    private(set) var checked: Date?
    private(set) var problem: String?
    @ObservationIgnored private var lastAttempt: Date?
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [Self.enabledKey: true])
    }

    /// Fetches the list if it is due and a drive could be in it.
    func checkIfDue(for drives: [DriveSnapshot]) async {
        guard defaults.bool(forKey: Self.enabledKey),
              drives.contains(where: { $0.controller.map(FirmwareCatalog.covers) == true })
        else { return }
        let wait = problem == nil ? Self.interval : Self.retryInterval
        if let lastAttempt, Date.now.timeIntervalSince(lastAttempt) < wait { return }
        lastAttempt = .now
        do {
            catalog = try await FirmwareCatalog.download()
            checked = .now
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }

    /// Nil when the drive can't be in the list, or the list has not been fetched.
    func status(of drive: DriveSnapshot) -> FirmwareStatus? {
        guard let catalog, let controller = drive.controller, FirmwareCatalog.covers(controller)
        else { return nil }
        return catalog.status(model: controller.model, firmware: controller.firmware)
    }

    /// What to show for a drive. Nil when checks are off or the drive can't be in the list.
    func notice(for drive: DriveSnapshot) -> FirmwareNotice? {
        guard defaults.bool(forKey: Self.enabledKey), let controller = drive.controller,
              FirmwareCatalog.covers(controller)
        else { return nil }
        if let status = status(of: drive) {
            return FirmwareNotice(status: status, installed: controller.firmware, checked: checked)
        }
        return problem.map { FirmwareNotice(problem: $0) }
    }
}

struct FirmwareNotice: Equatable {
    let title: String
    let detail: String
    let isUpdate: Bool
    var checked: Date?

    init(problem: String) {
        title = "Firmware updates could not be checked"
        detail = problem
        isUpdate = false
    }

    init(status: FirmwareStatus, installed: String, checked: Date?) {
        self.checked = checked
        isUpdate = status.availableUpdate != nil
        switch status {
        case .listed(let newest, .listIsNewer):
            title = "Firmware update available: \(newest)"
            detail = "This drive has \(installed). SANDISK's list has no release notes. "
                + "Updates are installed with SANDISK Dashboard on Windows."
        case .listed(_, .same):
            title = "Firmware is up to date"
            detail = "\(installed) is the newest version SANDISK lists for this model."
        case .listed(let newest, .driveIsNewer):
            title = "Firmware is newer than SANDISK's list"
            detail = "This drive has \(installed). The newest version listed is \(newest)."
        case .listed(let newest, .unclear):
            title = "Firmware can't be compared"
            detail = "This drive has \(installed). SANDISK lists \(newest), which is numbered differently."
        case .notListed(let sibling):
            title = "No firmware listed for this model"
            let unknown = "SANDISK's list doesn't include this drive, so an update can't be ruled out."
            detail = sibling.map { "\(unknown) \(Self.describe($0, installed: installed))" } ?? unknown
        }
    }

    private static func describe(_ sibling: FirmwareStatus.Sibling, installed: String) -> String {
        let drive = "The \(sibling.model), which this model replaced,"
        return switch sibling.comparison {
        case .same: "\(drive) is listed with \(sibling.newest), the same version as yours."
        case .listIsNewer:
            "\(drive) has newer firmware, \(sibling.newest). Yours is \(installed)."
        case .driveIsNewer, .unclear: "\(drive) is listed with \(sibling.newest). Yours is \(installed)."
        }
    }
}

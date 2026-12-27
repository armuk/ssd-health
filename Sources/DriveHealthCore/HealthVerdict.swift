import Foundation

/// Something wrong with a drive. The raw values are saved, so don't rename them.
public enum HealthIssue: String, CaseIterable, Sendable {
    case readOnly, unreliable, backupFailed, spareLow, hot, endOfLife, mediaErrors

    public var isCritical: Bool {
        switch self {
        case .readOnly, .unreliable, .backupFailed, .spareLow: true
        case .hot, .endOfLife, .mediaErrors: false
        }
    }

    public var message: String {
        switch self {
        case .readOnly: "The drive has become read-only. Copy your data off it now."
        case .unreliable: "The drive reports that it is no longer reliable."
        case .backupFailed: "The drive's power-loss protection has failed."
        case .spareLow: "The drive is running out of spare storage blocks."
        case .hot: "The drive is too hot."
        case .endOfLife: "The drive is close to the end of its rated life."
        case .mediaErrors: "The drive has recorded data errors."
        }
    }

    /// Issues in order of importance.
    static func all(in health: HealthLog, warningTemperature: Int?) -> [HealthIssue] {
        allCases.filter { issue in
            switch issue {
            case .readOnly: health.criticalWarning.contains(.readOnly)
            case .unreliable: health.criticalWarning.contains(.reliabilityDegraded)
            case .backupFailed: health.criticalWarning.contains(.backupFailed)
            case .spareLow:
                health.criticalWarning.contains(.spareLow)
                    || health.availableSparePercent < health.availableSpareThresholdPercent
            case .hot:
                health.criticalWarning.contains(.temperature)
                    || warningTemperature.map { health.temperatureCelsius >= $0 } == true
            case .endOfLife: health.lifeRemainingPercent <= 10
            case .mediaErrors: health.mediaErrors > 0
            }
        }
    }
}

/// An overall judgement of a drive, with the issues behind it.
public enum HealthVerdict: Equatable, Sendable {
    case healthy
    case attention([HealthIssue])
    case critical([HealthIssue])

    public var issues: [HealthIssue] {
        switch self {
        case .healthy: []
        case .attention(let issues), .critical(let issues): issues
        }
    }

    public init(health: HealthLog, controller: ControllerInfo?) {
        let issues = HealthIssue.all(
            in: health, warningTemperature: controller?.warningTemperatureCelsius)
        if issues.isEmpty {
            self = .healthy
        } else {
            self = issues.contains(where: \.isCritical) ? .critical(issues) : .attention(issues)
        }
    }
}
